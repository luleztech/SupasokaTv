import { Router } from 'express';
import { fetchPublicConfig, fetchPublicConfigMeta } from '../../services/publicConfig';
import {
  buildAppUpdatePayload,
  fetchAppUpdateSettings,
  readClientAppIdentity,
  redactPlaybackSecretsFromConfig,
  stripCatalogForForcedUpdate,
} from '../../services/appUpdatePolicy';
import { isPlayableChannelId } from '../../lib/streamUrl';
import { assertSupportedAppClient, resolvePlaybackForChannel } from '../../services/playbackAccess';
import { proxyRelayRequest } from '../../services/streamRelay';
import { serveChannelManifest } from '../../services/manifestProxy';
import {
  handleLicenseRelayOptions,
  proxyLicenseRequest,
} from '../../services/licenseRelay';
import {
  registerPublicUser,
  getUserPremiumRecord,
  isPremiumUntilActive,
  ensurePublicUserRow,
  isValidPublicUserId,
  deleteOwnedAccount,
} from '../../services/userDirectory';
import {
  checkDevice,
  deviceMayUseAccount,
  deviceTokenFromRequest,
} from '../../services/deviceBinding';
import { checkNameAvailability, restoreAccountByNameAndPhone } from '../../services/accountRestore';
import { logger } from '../../lib/logger';
import {
  ensurePaymentIntentsTable,
  getIntent,
  markIntentVerified,
  updateIntentStatus,
  upsertPendingIntent,
} from '../../services/paymentIntents';
import { getSelectedPaymentProvider, PAYMENT_PROVIDERS } from '../../services/paymentProviderSettings';
import {
  confirmPremiumForOrder,
  ensurePremiumActivatedForPaidOrder,
  metadataFromProviderPayload,
  parseStartPaymentFromLegacyBody,
  pollUnifiedPaymentStatus,
  providerHealthSnapshot,
  reconcilePremiumForUser,
  startPaymentSuccessJson,
  startUnifiedPayment,
} from '../../services/unifiedPayments';
import {
  ensureSonicPesaConfigured,
  extractSonicWebhookPaid,
  verifySonicPesaWebhookHmac,
} from '../../services/sonicPesa';
import {
  ensureAuraxConfigured,
  extractAuraxWebhookPaid,
  isAuraxConfigured,
  verifyAuraxWebhookHmac,
} from '../../services/auraxPay';
import {
  assertEligibleForDiscountOffer,
  claimFreeOfferForUser,
  getActiveOfferForUser,
  offerPlanId,
} from '../../services/promotionalOffers';
import {
  fetchLiveMatches,
  getMatchIncidents,
  getRatibaForDate,
} from '../../services/ratibaMatches';

export const publicRouter = Router();

function sendUpdateRequired(
  res: import('express').Response,
  appUpdate: ReturnType<typeof buildAppUpdatePayload>,
): void {
  res.status(426).json({
    ok: false,
    updateRequired: true,
    appUpdate,
    minVersion: appUpdate.minVersion,
    latestVersion: appUpdate.latestVersion,
    error: 'App update required before using Supasoka',
  });
}

publicRouter.get('/config', async (req, res, next) => {
  try {
    const [config, updateSettings] = await Promise.all([
      fetchPublicConfig(),
      fetchAppUpdateSettings(),
    ]);
    const client = readClientAppIdentity(req);
    const appUpdate = buildAppUpdatePayload(updateSettings, client);
    res.setHeader('Cache-Control', 'no-store, no-cache, must-revalidate, proxy-revalidate');
    res.setHeader('Pragma', 'no-cache');
    res.setHeader('Expires', '0');
    const catalog = appUpdate.updateRequired
      ? stripCatalogForForcedUpdate(config)
      : redactPlaybackSecretsFromConfig(config);
    const body = {
      ok: true,
      ...catalog,
      appUpdate,
      updateRequired: appUpdate.updateRequired,
      minVersion: appUpdate.minVersion,
      latestVersion: appUpdate.latestVersion,
    };
    res.json(body);
  } catch (e) {
    next(e);
  }
});

/** Lightweight update gate — always safe for older/newer app builds to poll. */
publicRouter.get('/app-update', async (req, res, next) => {
  try {
    const updateSettings = await fetchAppUpdateSettings();
    const client = readClientAppIdentity(req);
    const appUpdate = buildAppUpdatePayload(updateSettings, client);
    res.setHeader('Cache-Control', 'no-store, no-cache, must-revalidate, proxy-revalidate');
    res.setHeader('Pragma', 'no-cache');
    res.setHeader('Expires', '0');
    res.json({
      ok: true,
      appUpdate,
      updateRequired: appUpdate.updateRequired,
      minVersion: appUpdate.minVersion,
      latestVersion: appUpdate.latestVersion,
    });
  } catch (e) {
    next(e);
  }
});

/** Live playback session — server verifies app build + premium before returning stream URLs. */
publicRouter.get('/playback/:channelId', async (req, res, next) => {
  try {
    const channelId = Number(req.params.channelId);
    if (!isPlayableChannelId(channelId)) {
      res.status(400).json({ ok: false, error: 'Invalid channel id' });
      return;
    }
    const userId = String(req.query.userId ?? req.query.publicId ?? '').trim();
    const out = await resolvePlaybackForChannel(channelId, userId, req);
    res.setHeader('Cache-Control', 'no-store, no-cache, must-revalidate, proxy-revalidate');
    res.setHeader('Pragma', 'no-cache');
    res.setHeader('Expires', '0');

    if (!out.ok) {
      if (out.code === 'UPDATE_REQUIRED') {
        const { appUpdate } = await assertSupportedAppClient(req);
        sendUpdateRequired(res, appUpdate);
        return;
      }
      if (out.code === 'STREAM_UNRESOLVED') {
        res.status(out.transient ? 503 : 404).json({
          ok: false,
          error: 'STREAM_UNRESOLVED',
        });
        return;
      }
      if (out.code === 'PREMIUM_REQUIRED') {
        res.status(403).json({
          ok: false,
          premiumRequired: true,
          deviceMismatch: out.deviceMismatch === true,
          error: 'Premium subscription required',
        });
        return;
      }
      res.status(404).json({ ok: false, error: out.code });
      return;
    }

    res.json({ ok: true, ...out.session });
  } catch (e) {
    next(e);
  }
});

/** Widevine license relay — adds nv-authorizations server-side (WebView/Shaka CORS). */
publicRouter.options('/relay/license/:token', handleLicenseRelayOptions);
publicRouter.post('/relay/license/:token', async (req, res, next) => {
  try {
    const token = String(req.params.token ?? '').trim();
    if (!token) {
      res.status(400).json({ ok: false, error: 'Missing token' });
      return;
    }
    res.setHeader('Cache-Control', 'no-store');
    await proxyLicenseRequest(token, req, res);
  } catch (e) {
    next(e);
  }
});

/**
 * Rewritten DASH/HLS manifests. No app-version check: ExoPlayer segment and
 * manifest requests do not send X-App-Version. Segment URLs inside the body
 * stay on the CDN.
 */
publicRouter.get('/channels/:channelId/play.mpd', async (req, res, next) => {
  try {
    const channelId = Number(req.params.channelId);
    if (!isPlayableChannelId(channelId)) {
      res.status(400).json({ ok: false, error: 'Invalid channel id' });
      return;
    }
    await serveChannelManifest(channelId, 'mpd', res);
  } catch (e) {
    next(e);
  }
});

publicRouter.get('/channels/:channelId/play.m3u8', async (req, res, next) => {
  try {
    const channelId = Number(req.params.channelId);
    if (!isPlayableChannelId(channelId)) {
      res.status(400).json({ ok: false, error: 'Invalid channel id' });
      return;
    }
    await serveChannelManifest(channelId, 'm3u8', res);
  } catch (e) {
    next(e);
  }
});

/** Proxies token-bound CDN manifests/segments (Azam/Nagra `tok_` URLs). */
publicRouter.get('/relay/:channelId/*path', async (req, res, next) => {
  try {
    const channelId = Number(req.params.channelId);
    if (!isPlayableChannelId(channelId)) {
      res.status(400).json({ ok: false, error: 'Invalid channel id' });
      return;
    }
    const prefix = `/relay/${channelId}/`;
    const path = req.path.startsWith(prefix) ? req.path.slice(prefix.length) : '';
    const suffix = path.length > 0 ? path : 'manifest';
    res.setHeader('Cache-Control', 'no-store');
    await proxyRelayRequest(channelId, suffix, req, res);
  } catch (e) {
    next(e);
  }
});

/** Lightweight viewer poll: same sync cursor as full `/config` without heavy joins. */
publicRouter.get('/config-meta', async (req, res, next) => {
  try {
    const [meta, updateSettings] = await Promise.all([
      fetchPublicConfigMeta(),
      fetchAppUpdateSettings(),
    ]);
    const client = readClientAppIdentity(req);
    const appUpdate = buildAppUpdatePayload(updateSettings, client);
    res.setHeader('Cache-Control', 'no-store, no-cache, must-revalidate, proxy-revalidate');
    res.setHeader('Pragma', 'no-cache');
    res.setHeader('Expires', '0');
    res.json({
      ok: true,
      ...meta,
      appUpdate,
      updateRequired: appUpdate.updateRequired,
      minVersion: appUpdate.minVersion,
      latestVersion: appUpdate.latestVersion,
    });
  } catch (e) {
    next(e);
  }
});

/** Viewer app: register stable `User-xxxxx` id on first open (and heartbeat on return).
 *  If phone matches an account that still has active premium, returns that old publicId
 *  so updates/reinstalls never orphan a paid subscription onto a brand-new id. */
publicRouter.post('/register-user', async (req, res, next) => {
  try {
    const out = await registerPublicUser(req.body, { deviceToken: deviceTokenFromRequest(req) });
    res.json({
      ok: true,
      publicId: out.publicId,
      recovered: out.recovered,
      premiumUntilMs: out.premiumUntilMs,
      profileUsername: out.profileUsername,
      nameTaken: out.nameTaken,
      deviceMismatch: out.deviceMismatch,
      // Lets the handset judge expiry on the server's clock, not its own.
      serverNowMs: Date.now(),
    });
  } catch (e) {
    next(e);
  }
});

/** Permanently delete this viewer account and its associated account/payment records.
 *  Requires the handset secret currently bound to the account.
 */
publicRouter.post('/delete-account', async (req, res, next) => {
  try {
    const b = (req.body ?? {}) as Record<string, unknown>;
    const publicId = String(b.publicId ?? '').trim();
    if (!isValidPublicUserId(publicId)) {
      res.status(400).json({ ok: false, error: 'Invalid publicId' });
      return;
    }
    const deleted = await deleteOwnedAccount(publicId, deviceTokenFromRequest(req));
    res.setHeader('Cache-Control', 'no-store');
    res.json({ ok: true, deleted });
  } catch (e) {
    next(e);
  }
});

/** Does this name already belong to another account? (Restore starts here.) */
publicRouter.post('/name-check', async (req, res, next) => {
  try {
    const b = (req.body ?? {}) as Record<string, unknown>;
    const publicId = String(b.publicId ?? '').trim();
    if (!isValidPublicUserId(publicId)) {
      res.status(400).json({ ok: false, error: 'Invalid publicId' });
      return;
    }
    const out = await checkNameAvailability({
      publicId,
      name: String(b.name ?? ''),
      deviceToken: deviceTokenFromRequest(req),
    });
    res.setHeader('Cache-Control', 'no-store');
    res.json({ ok: true, status: out.status, activeSubscription: out.activeSubscription });
  } catch (e) {
    next(e);
  }
});

/**
 * Restore an existing account with its name + the phone number used before.
 * Only an account whose own records contain that phone AND which still has an active
 * subscription is handed over; the restoring device becomes its only device.
 */
publicRouter.post('/restore-account', async (req, res, next) => {
  try {
    const b = (req.body ?? {}) as Record<string, unknown>;
    const out = await restoreAccountByNameAndPhone({
      publicId: String(b.publicId ?? '').trim(),
      name: String(b.name ?? ''),
      phone: String(b.phone ?? ''),
      deviceToken: deviceTokenFromRequest(req),
      // Behind Railway's proxy `req.ip` is the proxy; the client is the first forwarded hop.
      ip: String(req.headers['x-forwarded-for'] ?? req.ip ?? '').split(',')[0]!.trim(),
    });
    res.setHeader('Cache-Control', 'no-store');
    if (out.result === 'throttled') {
      res.status(429).json({ ok: false, result: 'throttled' });
      return;
    }
    res.json({ ok: true, ...out, serverNowMs: Date.now() });
  } catch (e) {
    next(e);
  }
});

/** Viewer app: get premium status for a user (reconciles paid orders before read). */
publicRouter.get('/user-premium/:userId', async (req, res, next) => {
  try {
    const userId = String(req.params.userId ?? '').trim();
    const deviceState = await checkDevice(userId, deviceTokenFromRequest(req));
    const deviceMismatch = !deviceMayUseAccount(deviceState);
    let out = await getUserPremiumRecord(userId);
    if (!deviceMismatch && !isPremiumUntilActive(out.premiumUntilMs)) {
      await reconcilePremiumForUser(userId);
      out = await getUserPremiumRecord(userId);
    }
    // A different device never receives this account's subscription.
    const premiumUntilMs =
      !deviceMismatch && isPremiumUntilActive(out.premiumUntilMs) ? out.premiumUntilMs : null;
    res.setHeader('Cache-Control', 'no-store, no-cache, must-revalidate, proxy-revalidate');
    res.setHeader('Pragma', 'no-cache');
    res.setHeader('Expires', '0');
    res.json({
      ok: true,
      premiumUntilMs,
      userExists: out.userExists,
      deviceMismatch,
      serverNowMs: Date.now(),
    });
  } catch (e) {
    next(e);
  }
});

/** Public: SonicPesa gateway health for the mobile app. */
publicRouter.get('/settings/payment-provider', async (_req, res, next) => {
  try {
    res.setHeader('Cache-Control', 'private, no-store, max-age=0');
    await getSelectedPaymentProvider();
    res.json({ ok: true, ...providerHealthSnapshot() });
  } catch (e) {
    next(e);
  }
});

async function handleConfirmPremium(req: import('express').Request, res: import('express').Response, next: import('express').NextFunction) {
  try {
    const b = (req.body ?? {}) as Record<string, unknown>;
    const orderId = String(b.orderId ?? '').trim();
    const publicId = String(b.publicId ?? '').trim();
    const planId = String(b.planId ?? '').trim();
    const phone = String(b.phone ?? '').trim();

    if (!orderId || !publicId || !planId) {
      logger.warn({ orderId, publicId, planId }, 'payment_confirm_missing_fields');
      res.status(400).json({ ok: false, error: 'Missing orderId/publicId/planId' });
      return;
    }

    const out = await confirmPremiumForOrder({ orderId, publicId, planId, phone });
    logger.info({ orderId, publicId, planId, premiumUntilMs: out.premiumUntilMs }, 'payment_confirm_activated');
    res.json({ ok: true, premiumUntilMs: out.premiumUntilMs });
  } catch (e) {
    if (e && typeof e === 'object' && 'statusCode' in e) {
      const he = e as { statusCode: number; message: string; code?: string };
      res.status(he.statusCode).json({
        ok: false,
        error: { message: he.message, code: he.code ?? 'HTTP_ERROR' },
      });
      return;
    }
    next(e);
  }
}

/**
 * Viewer app: verify SonicPesa payment on the server, then activate premium.
 */
publicRouter.post('/confirm-premium', handleConfirmPremium);

/** Backward-compatible alias for older app builds. */
publicRouter.post('/confirm-zeno-premium', handleConfirmPremium);

async function handleUnifiedPaymentStart(
  req: import('express').Request,
  res: import('express').Response,
  next: import('express').NextFunction,
): Promise<void> {
  try {
    const body = (req.body ?? {}) as Record<string, unknown>;
    const parsed = parseStartPaymentFromLegacyBody(body);
    if (!parsed) {
      res.status(400).json({ ok: false, error: 'Missing publicId, planId, phone, or amount' });
      return;
    }

    // Payments are only started by the device that owns the account.
    if (isValidPublicUserId(parsed.publicId)) {
      await ensurePublicUserRow(parsed.publicId);
      const deviceState = await checkDevice(parsed.publicId, deviceTokenFromRequest(req));
      if (!deviceMayUseAccount(deviceState)) {
        res.status(403).json({
          ok: false,
          deviceMismatch: true,
          error: {
            message: 'Akaunti hii inatumika kwenye simu nyingine. Rejesha kwa jina na namba ya simu.',
            code: 'DEVICE_MISMATCH',
          },
        });
        return;
      }
    }

    const out = await startUnifiedPayment(parsed);
    logger.info(
      {
        orderId: out.orderId,
        publicId: parsed.publicId,
        planId: parsed.planId,
        provider: out.provider,
        phone: parsed.phone,
      },
      'payment_start',
    );
    res.json({ ...startPaymentSuccessJson(out), status: out.status });
  } catch (e) {
    next(e);
  }
}

/** SonicPesa checkout — all mobile money networks (M-Pesa, Tigo/Yas, Airtel, Halopesa). */
publicRouter.post('/payments/start', handleUnifiedPaymentStart);

/** Legacy path aliases — all route to SonicPesa checkout. */
publicRouter.post('/zeno/create-order', handleUnifiedPaymentStart);
publicRouter.post('/create-order', handleUnifiedPaymentStart);
publicRouter.post('/payments/mobile_money_tanzania', handleUnifiedPaymentStart);

async function handleUnifiedPaymentStatus(
  req: import('express').Request,
  res: import('express').Response,
  next: import('express').NextFunction,
): Promise<void> {
  try {
    const orderId = String(req.query.orderId ?? req.query.order_id ?? '').trim();
    if (!orderId) {
      res.status(400).json({ resultcode: '400', status: 'error', message: 'orderId required' });
      return;
    }
    const out = await pollUnifiedPaymentStatus(orderId);
    const row =
      out.raw && typeof out.raw === 'object' && 'data' in (out.raw as object)
        ? (out.raw as { data: unknown[] }).data?.[0]
        : out.raw;
    res.json({
      resultcode: out.resultcode ?? (out.status === 'COMPLETED' ? '000' : '200'),
      status: out.status === 'COMPLETED' ? 'success' : 'success',
      data: row != null ? (Array.isArray((out.raw as { data?: unknown[] })?.data) ? (out.raw as { data: unknown[] }).data : [row]) : [],
      paymentStatus: out.status,
      serverNowMs: Date.now(),
      ...(out.intentPublicId ? { intentPublicId: out.intentPublicId } : {}),
      ...(out.intentPlanId ? { intentPlanId: out.intentPlanId, planId: out.intentPlanId } : {}),
      ...(out.activated ? { activated: true, premiumUntilMs: out.premiumUntilMs ?? null } : {}),
      ...(out.consumed ? { consumed: true } : {}),
    });
  } catch (e) {
    next(e);
  }
}

/** Payment status poll — SonicPesa order status. */
publicRouter.get('/payments/status', handleUnifiedPaymentStatus);
publicRouter.get('/payments/order-status', handleUnifiedPaymentStatus);
publicRouter.get('/order-status', handleUnifiedPaymentStatus);
publicRouter.get('/zeno/order-status', handleUnifiedPaymentStatus);

/** SonicPesa webhook — configure in SonicPesa dashboard (same account as EaMax). */
publicRouter.post('/sonicpesa/webhook', async (req, res, next) => {
  try {
    ensureSonicPesaConfigured();
    const rawBodyString =
      (req as import('express').Request & { rawBody?: string }).rawBody ??
      JSON.stringify(req.body ?? {});
    const sigHeader =
      (req.headers['x-sonicpesa-signature'] as string | undefined) ??
      (req.headers['x-webhook-signature'] as string | undefined) ??
      (req.headers['x-signature'] as string | undefined);
    const signatureValid = verifySonicPesaWebhookHmac(rawBodyString, sigHeader);
    const payload = (req.body ?? {}) as Record<string, unknown>;
    const { orderId, paid } = extractSonicWebhookPaid(payload);

    if (!orderId) {
      res.status(400).json({ ok: false, error: 'Missing order reference' });
      return;
    }

    let tracked = await getIntent(orderId);

    // A bad/missing signature used to drop every callback (the secret or header name
    // not matching what the gateway sends is a common setup slip), and the customer
    // stayed locked until they happened to re-open the app. A callback we cannot
    // verify is never trusted to prove payment, but when it names an order WE created
    // we still act on it — and confirm the payment with the gateway before unlocking.
    // Only a callback signed with OUR secret is believed. With no secret configured, or a
    // bad signature, the callback is just a hint and the gateway is asked directly.
    const secretConfigured = Boolean(process.env.SONICPESA_WEBHOOK_SECRET?.trim());
    const trustCallback = secretConfigured && signatureValid;
    if (!trustCallback && !tracked) {
      res.status(401).json({ ok: false, error: 'Invalid webhook signature' });
      return;
    }

    if (!paid) {
      res.json({ ok: true, received: true, activated: false });
      return;
    }

    if (!trustCallback && tracked) {
      // Unverified callback for one of our own orders: let the gateway's status API decide.
      logger.warn({ orderId, hasSignature: Boolean(sigHeader) }, 'payment_sonic_webhook_unsigned_verifying');
      const verified = await ensurePremiumActivatedForPaidOrder(
        orderId,
        {
          publicId: tracked.public_id ?? undefined,
          planId: tracked.plan_id ?? undefined,
          phone: tracked.buyer_phone ?? undefined,
        },
        { trustPaid: false },
      );
      res.json({
        ok: true,
        received: true,
        activated: verified.activated,
        premiumUntilMs: verified.premiumUntilMs ?? null,
      });
      return;
    }

    const meta = metadataFromProviderPayload(payload);

    // Always persist COMPLETED when webhook says paid — even if activate fails (missing meta).
    // Sweep / poll / confirm can finish unlock once publicId+planId exist.
    await ensurePaymentIntentsTable();
    if (meta.publicId || meta.planId || !tracked) {
      await upsertPendingIntent({
        orderId,
        publicId: meta.publicId || tracked?.public_id || undefined,
        planId: meta.planId || tracked?.plan_id || undefined,
        buyerPhone: tracked?.buyer_phone || undefined,
        provider: PAYMENT_PROVIDERS.SONICPESA,
        providerPayload: payload,
      });
      tracked = await getIntent(orderId);
    }
    await updateIntentStatus({
      orderId,
      providerStatus: 'COMPLETED',
      providerPayload: payload,
    });
    await markIntentVerified(orderId);

    const act = await ensurePremiumActivatedForPaidOrder(
      orderId,
      {
        publicId: tracked?.public_id ?? (meta.publicId || undefined),
        planId: tracked?.plan_id ?? (meta.planId || undefined),
        phone: tracked?.buyer_phone ?? undefined,
      },
      // Webhook already confirmed payment — activate immediately (don't wait on status API lag).
      { trustPaid: true },
    );
    if (!act.activated) {
      logger.warn(
        {
          orderId,
          publicId: tracked?.public_id ?? meta.publicId,
          planId: tracked?.plan_id ?? meta.planId,
        },
        'payment_sonic_webhook_activate_failed',
      );
      res.json({ ok: true, received: true, activated: false, reason: 'Activation pending reconcile' });
      return;
    }
    logger.info(
      {
        orderId,
        publicId: tracked?.public_id ?? meta.publicId,
        planId: tracked?.plan_id ?? meta.planId,
        premiumUntilMs: act.premiumUntilMs,
      },
      'payment_webhook_activated',
    );
    res.json({ ok: true, received: true, activated: true, premiumUntilMs: act.premiumUntilMs ?? null });
  } catch (e) {
    next(e);
  }
});

/** Aurax Pay webhook — used when Sonic cannot deliver Vodacom M-Pesa or Halopesa STK. */
publicRouter.post('/aurax/webhook', async (req, res, next) => {
  try {
    if (!isAuraxConfigured()) {
      ensureAuraxConfigured();
    }
    const rawBodyString =
      (req as import('express').Request & { rawBody?: string }).rawBody ??
      JSON.stringify(req.body ?? {});
    const sigHeader =
      (req.headers['x-aurax-signature'] as string | undefined) ??
      (req.headers['x-webhook-signature'] as string | undefined) ??
      (req.headers['x-signature'] as string | undefined);
    const signatureValid = verifyAuraxWebhookHmac(rawBodyString, sigHeader);
    const payload = (req.body ?? {}) as Record<string, unknown>;
    const { orderId, allRefs, paid } = extractAuraxWebhookPaid(payload);

    if (!orderId && allRefs.length === 0) {
      res.status(400).json({ ok: false, error: 'Missing transaction reference' });
      return;
    }

    const refs = allRefs.length ? allRefs : [orderId];
    let tracked = null as Awaited<ReturnType<typeof getIntent>>;
    for (const ref of refs) {
      tracked = await getIntent(ref);
      if (tracked) break;
    }
    const primaryId = tracked?.order_id || orderId || refs[0]!;

    // Same rule as the Sonic callback: an unverifiable signature never proves payment,
    // but a callback naming an order we created is confirmed with the gateway instead of
    // being thrown away. A callback for an order we never created is rejected.
    const auraxSecretConfigured = Boolean(process.env.AURAXPAY_WEBHOOK_SECRET?.trim());
    const auraxTrusted = auraxSecretConfigured && signatureValid;
    if (!tracked && !auraxTrusted) {
      res.status(401).json({ ok: false, error: 'Webhook not verified' });
      return;
    }

    if (!paid) {
      res.json({ ok: true, received: true, activated: false });
      return;
    }

    if (!auraxTrusted && tracked) {
      logger.warn({ orderId: primaryId, hasSignature: Boolean(sigHeader) }, 'payment_aurax_webhook_unsigned_verifying');
      const verified = await ensurePremiumActivatedForPaidOrder(
        primaryId,
        {
          publicId: tracked.public_id ?? undefined,
          planId: tracked.plan_id ?? undefined,
          phone: tracked.buyer_phone ?? undefined,
        },
        { trustPaid: false },
      );
      res.json({
        ok: true,
        received: true,
        activated: verified.activated,
        premiumUntilMs: verified.premiumUntilMs ?? null,
      });
      return;
    }

    const meta = metadataFromProviderPayload(payload);
    await ensurePaymentIntentsTable();
    await upsertPendingIntent({
      orderId: primaryId,
      publicId: meta.publicId || tracked?.public_id || undefined,
      planId: meta.planId || tracked?.plan_id || undefined,
      buyerPhone: tracked?.buyer_phone || undefined,
      provider: PAYMENT_PROVIDERS.AURAX,
      providerPayload: payload,
    });
    tracked = await getIntent(primaryId);
    await updateIntentStatus({
      orderId: primaryId,
      providerStatus: 'COMPLETED',
      providerPayload: payload,
    });
    await markIntentVerified(primaryId);

    const act = await ensurePremiumActivatedForPaidOrder(
      primaryId,
      {
        publicId: tracked?.public_id ?? (meta.publicId || undefined),
        planId: tracked?.plan_id ?? (meta.planId || undefined),
        phone: tracked?.buyer_phone ?? undefined,
      },
      { trustPaid: true },
    );
    res.json({
      ok: true,
      received: true,
      activated: act.activated,
      premiumUntilMs: act.premiumUntilMs ?? null,
    });
  } catch (e) {
    next(e);
  }
});

/** Live active promotional offer for free & expired users (null for active premium users). */
publicRouter.get('/offers/active', async (req, res, next) => {
  try {
    const publicId = String(req.query.publicId ?? req.query.userId ?? '').trim();
    const out = await getActiveOfferForUser(publicId);
    res.setHeader('Cache-Control', 'no-store, no-cache, must-revalidate, proxy-revalidate');
    res.setHeader('Pragma', 'no-cache');
    res.setHeader('Expires', '0');
    res.json({ ok: true, ...out });
  } catch (e) {
    next(e);
  }
});

/** Instant claim for a totally-free promotional offer (free & expired users only). */
publicRouter.post('/offers/:id/claim', async (req, res, next) => {
  try {
    const b = (req.body ?? {}) as Record<string, unknown>;
    const publicId = String(b.publicId ?? b.userId ?? '').trim();
    const phone = String(b.phone ?? '').trim();
    const out = await claimFreeOfferForUser({
      offerId: String(req.params.id ?? ''),
      publicId,
      phone,
    });
    res.setHeader('Cache-Control', 'no-store');
    res.json({ ok: true, ...out });
  } catch (e) {
    next(e);
  }
});

/** Starts mobile-money checkout for a discounted promotional offer. */
publicRouter.post('/offers/:id/checkout', async (req, res, next) => {
  try {
    const b = (req.body ?? {}) as Record<string, unknown>;
    const publicId = String(b.publicId ?? b.userId ?? '').trim();
    const phone = String(b.phone ?? '').trim();
    const forceNew = b.forceNew === true;
    const offer = await assertEligibleForDiscountOffer({
      offerId: String(req.params.id ?? ''),
      publicId,
    });
    const out = await startUnifiedPayment({
      publicId,
      planId: offerPlanId(offer.id),
      amountTzs: offer.discountPriceTzs,
      phone,
      buyerName: String(b.buyer_name ?? b.buyerName ?? publicId).trim() || 'Mteja',
      buyerEmail: String(b.buyer_email ?? b.buyerEmail ?? `${publicId}@supasoka.app`).trim(),
      forceNew,
    });
    res.setHeader('Cache-Control', 'no-store');
    res.json({
      ...startPaymentSuccessJson(out),
      offer,
      serverNowMs: Date.now(),
    });
  } catch (e) {
    next(e);
  }
});

/** Live football schedule & scores (LiveScore + Tanzania NBC Premier League). */
publicRouter.get('/ratiba', async (req, res, next) => {
  try {
    const dateParam = typeof req.query.date === 'string' ? req.query.date : undefined;
    const out = await getRatibaForDate(dateParam);
    res.setHeader('Cache-Control', 'no-store, no-cache, must-revalidate');
    res.json({ ok: true, ...out });
  } catch (e) {
    next(e);
  }
});

/** Live-only football matches right now across all leagues + Tanzania Premier League. */
publicRouter.get('/ratiba/live', async (_req, res, next) => {
  try {
    const matches = await fetchLiveMatches();
    res.setHeader('Cache-Control', 'no-store, no-cache, must-revalidate');
    res.json({
      ok: true,
      serverNowMs: Date.now(),
      liveCount: matches.length,
      matches,
    });
  } catch (e) {
    next(e);
  }
});

/** Live match events (goals, scorers, assists, penalties, cards) for a single match. */
publicRouter.get('/ratiba/matches/:id/incidents', async (req, res, next) => {
  try {
    const incidents = await getMatchIncidents(String(req.params.id ?? ''));
    res.setHeader('Cache-Control', 'no-store, no-cache, must-revalidate');
    res.json({
      ok: true,
      matchId: String(req.params.id ?? ''),
      incidents,
    });
  } catch (e) {
    next(e);
  }
});
