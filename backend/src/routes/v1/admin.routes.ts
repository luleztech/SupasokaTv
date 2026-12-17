import { randomUUID } from 'crypto';
import { Router } from 'express';
import { getPool } from '../../db/pool';
import { fetchAdminExportConfig } from '../../services/adminExport';
import { importAppConfig } from '../../services/adminImport';
import {
  deleteChannelFast,
  deleteLiveMatchFast,
  deleteMalipoPlanFast,
  reorderChannelsFast,
  replaceCarouselFast,
  setCustomerCareWhatsappFast,
  upsertChannelFast,
  upsertLiveMatchFast,
  upsertMalipoPlanFast,
} from '../../services/adminCatalog';
import { importAppUpdateSettings } from '../../services/appUpdateSettingsImport';
import { HttpError } from '../../middleware/errorHandler';
import { requireAdmin } from '../../middleware/adminAuth';
import { clearDeviceBinding } from '../../services/deviceBinding';
import { logger } from '../../lib/logger';
import { applyAdminPremiumUpdate, deleteUserById, isValidPublicUserId, listExpiredPublicUserIds, listUsersForAdmin } from '../../services/userDirectory';
import {
  checkEamaxBridgeConfiguration,
  mirrorPushToEamax,
} from '../../services/eamaxPushBridge';
import { checkPushConfiguration, sendPushToMany, sendPushToTopic, sendPushToUser } from '../../services/pushNotifications';
import {
  getSelectedPaymentProvider,
  isSonicPesaConfigured,
  PAYMENT_PROVIDERS,
  setPaymentProvider,
} from '../../services/paymentProviderSettings';
import { providerHealthSnapshot } from '../../services/unifiedPayments';
import { revokeAllActivePremium, revokePremiumWithoutVerifiedPayment, capOverlongPremiumFromPayments } from '../../services/premiumCleanup';
import { fetchPaymentHealth } from '../../services/paymentHealth';
import {
  approveAdminPayment,
  getAdminPayment,
  listAdminPayments,
  refreshAdminPayment,
  rejectAdminPayment,
  type AdminPaymentFilter,
} from '../../services/adminPayments';
import {
  closeAdminOffer,
  createAdminOffer,
  deleteAdminOffer,
  listAdminOffers,
} from '../../services/promotionalOffers';

export const adminRouter = Router();

/** Full config from Postgres (channels, users, etc.) — SupaAdmin should load this on startup. */
adminRouter.get('/export', requireAdmin, async (_req, res, next) => {
  try {
    const config = await fetchAdminExportConfig();
    res.json({ ok: true, ...config });
  } catch (e) {
    next(e);
  }
});

adminRouter.post('/import', requireAdmin, async (req, res, next) => {
  try {
    await importAppConfig(req.body);
    res.json({ ok: true });
  } catch (e) {
    next(e);
  }
});

adminRouter.put('/channels/:id', requireAdmin, async (req, res, next) => {
  try {
    const id = Number(req.params.id);
    const body = { ...(req.body as Record<string, unknown>), id };
    await upsertChannelFast(body);
    res.json({ ok: true });
  } catch (e) {
    next(e);
  }
});

adminRouter.post('/channels', requireAdmin, async (req, res, next) => {
  try {
    await upsertChannelFast(req.body);
    res.json({ ok: true });
  } catch (e) {
    next(e);
  }
});

adminRouter.delete('/channels/:id', requireAdmin, async (req, res, next) => {
  try {
    const deleted = await deleteChannelFast(Number(req.params.id));
    res.json({ ok: true, deleted });
  } catch (e) {
    next(e);
  }
});

adminRouter.put('/channels/reorder', requireAdmin, async (req, res, next) => {
  try {
    const ids = (req.body as { ids?: unknown })?.ids;
    if (!Array.isArray(ids)) {
      res.status(400).json({ ok: false, error: 'ids array required' });
      return;
    }
    await reorderChannelsFast(ids.map((x) => Number(x)).filter((n) => Number.isFinite(n)));
    res.json({ ok: true });
  } catch (e) {
    next(e);
  }
});

adminRouter.put('/carousel', requireAdmin, async (req, res, next) => {
  try {
    const slides = (req.body as { slides?: unknown })?.slides;
    await replaceCarouselFast(Array.isArray(slides) ? slides : []);
    res.json({ ok: true });
  } catch (e) {
    next(e);
  }
});

adminRouter.put('/malipo-plans/:id', requireAdmin, async (req, res, next) => {
  try {
    const id = String(req.params.id ?? '').trim();
    const body = { ...(req.body as Record<string, unknown>), id };
    await upsertMalipoPlanFast(body);
    res.json({ ok: true });
  } catch (e) {
    next(e);
  }
});

adminRouter.delete('/malipo-plans/:id', requireAdmin, async (req, res, next) => {
  try {
    const deleted = await deleteMalipoPlanFast(String(req.params.id ?? ''));
    res.json({ ok: true, deleted });
  } catch (e) {
    next(e);
  }
});

adminRouter.put('/live-matches/:id', requireAdmin, async (req, res, next) => {
  try {
    const id = Number(req.params.id);
    const body = { ...(req.body as Record<string, unknown>), id };
    await upsertLiveMatchFast(body);
    res.json({ ok: true });
  } catch (e) {
    next(e);
  }
});

adminRouter.delete('/live-matches/:id', requireAdmin, async (req, res, next) => {
  try {
    const deleted = await deleteLiveMatchFast(Number(req.params.id));
    res.json({ ok: true, deleted });
  } catch (e) {
    next(e);
  }
});

adminRouter.put('/settings/customer-care', requireAdmin, async (req, res, next) => {
  try {
    const raw = (req.body as { customerCareWhatsapp?: unknown })?.customerCareWhatsapp;
    await setCustomerCareWhatsappFast(raw);
    res.json({ ok: true });
  } catch (e) {
    next(e);
  }
});

/** Fast settings save — app update policy only (no full catalog re-import). */
async function handleAppUpdateSettingsSave(
  req: import('express').Request,
  res: import('express').Response,
  next: import('express').NextFunction,
): Promise<void> {
  try {
    const b = (req.body ?? {}) as Record<string, unknown>;
    await importAppUpdateSettings({
      forceUpdateEnabled: b.forceUpdateEnabled === true,
      minAndroidBuild: Number(b.minAndroidBuild),
      minAndroidVersion: String(b.minAndroidVersion ?? ''),
      latestAndroidVersion: String(b.latestAndroidVersion ?? ''),
      latestAndroidBuild: Number(b.latestAndroidBuild),
      playStoreUrl: String(b.playStoreUrl ?? ''),
    });
    res.json({ ok: true });
  } catch (e) {
    next(e);
  }
}

adminRouter.put('/settings/app-update', requireAdmin, handleAppUpdateSettingsSave);
adminRouter.post('/settings/app-update', requireAdmin, handleAppUpdateSettingsSave);

adminRouter.get('/users', requireAdmin, async (_req, res, next) => {
  try {
    const users = await listUsersForAdmin();
    res.json({ ok: true, users });
  } catch (e) {
    next(e);
  }
});

adminRouter.get('/settings/payment-provider', requireAdmin, async (_req, res, next) => {
  try {
    res.setHeader('Cache-Control', 'private, no-store, max-age=0');
    await getSelectedPaymentProvider();
    res.json({ ok: true, ...providerHealthSnapshot() });
  } catch (e) {
    next(e);
  }
});

adminRouter.put('/settings/payment-provider', requireAdmin, async (_req, res, next) => {
  try {
    if (!isSonicPesaConfigured()) {
      res.status(400).json({
        ok: false,
        error: {
          message:
            'SonicPesa haijasanidi: weka SONICPESA_API_KEY (na SONICPESA_SECRET_KEY ikiwa inahitajika) kwenye Railway — tumia thamani sawa na EaMax.',
          code: 'SONIC_NOT_CONFIGURED',
        },
        paymentProvider: PAYMENT_PROVIDERS.SONICPESA,
        configured: false,
      });
      return;
    }
    await setPaymentProvider(PAYMENT_PROVIDERS.SONICPESA);
    res.json({ ok: true, paymentProvider: PAYMENT_PROVIDERS.SONICPESA, configured: true });
  } catch (e) {
    next(e);
  }
});

adminRouter.get('/payment-health', requireAdmin, async (_req, res, next) => {
  try {
    const pool = getPool();
    if (!pool) {
      throw new HttpError(503, 'DATABASE_URL is not configured', 'NO_DATABASE');
    }

    const { summary, recent, dailyRevenue, revenueTodayDay } = await fetchPaymentHealth(pool);

    res.json({
      ok: true,
      summary,
      recent,
      dailyRevenue,
      revenueTodayDay,
      revenueTimezone: 'Africa/Dar_es_Salaam',
      updatedAtMs: Date.now(),
    });
  } catch (e) {
    const msg = e instanceof Error ? e.message : String(e);
    if (msg.toLowerCase().includes('relation "payment_intents" does not exist')) {
      next(new HttpError(503, 'payment_intents table is missing. Run migrations first.', 'PAYMENT_TABLE_MISSING'));
      return;
    }
    next(e);
  }
});

/** Every payment attempt with SonicPesa id, status, payer name + number, newest first. */
adminRouter.get('/payments', requireAdmin, async (req, res, next) => {
  try {
    const rawFilter = String(req.query.filter ?? 'all').toLowerCase();
    const filter = (['all', 'paid', 'pending', 'attention', 'failed'] as const).includes(rawFilter as never)
      ? (rawFilter as AdminPaymentFilter)
      : 'all';
    const out = await listAdminPayments({
      filter,
      q: String(req.query.q ?? ''),
      limit: Number(req.query.limit ?? 40),
      offset: Number(req.query.offset ?? 0),
    });
    res.setHeader('Cache-Control', 'no-store');
    res.json({ ok: true, ...out, serverNowMs: Date.now() });
  } catch (e) {
    next(e);
  }
});

adminRouter.get('/payments/:orderId', requireAdmin, async (req, res, next) => {
  try {
    const payment = await getAdminPayment(String(req.params.orderId ?? '').trim());
    if (!payment) {
      res.status(404).json({ ok: false, error: 'Payment not found' });
      return;
    }
    res.json({ ok: true, payment });
  } catch (e) {
    next(e);
  }
});

/** Admin confirms the money arrived — upgrades the user for the package's duration (once). */
adminRouter.post('/payments/:orderId/approve', requireAdmin, async (req, res, next) => {
  try {
    const note = String(((req.body ?? {}) as Record<string, unknown>).note ?? '');
    const out = await approveAdminPayment(String(req.params.orderId ?? ''), note);
    res.json({ ok: true, ...out });
  } catch (e) {
    next(e);
  }
});

adminRouter.post('/payments/:orderId/reject', requireAdmin, async (req, res, next) => {
  try {
    const reason = String(((req.body ?? {}) as Record<string, unknown>).reason ?? '');
    const payment = await rejectAdminPayment(String(req.params.orderId ?? ''), reason);
    res.json({ ok: true, payment });
  } catch (e) {
    next(e);
  }
});

/** Re-check the order with SonicPesa now; unlocks the user if the gateway says it is paid. */
adminRouter.post('/payments/:orderId/refresh', requireAdmin, async (req, res, next) => {
  try {
    const out = await refreshAdminPayment(String(req.params.orderId ?? ''));
    res.json({ ok: true, ...out });
  } catch (e) {
    next(e);
  }
});

adminRouter.delete('/users/:id', requireAdmin, async (req, res, next) => {
  try {
    const ok = await deleteUserById(String(req.params.id ?? ''));
    res.json({ ok: true, deleted: ok });
  } catch (e) {
    next(e);
  }
});

/** Forget the bound device so the owner can sign in on a new phone. */
adminRouter.post('/users/:id/reset-device', requireAdmin, async (req, res, next) => {
  try {
    const ok = await clearDeviceBinding(String(req.params.id ?? ''));
    res.json({ ok: true, reset: ok });
  } catch (e) {
    next(e);
  }
});

adminRouter.put('/users/:id/premium', requireAdmin, async (req, res, next) => {
  try {
    const userId = String(req.params.id ?? '').trim();
    if (!userId) {
      res.status(400).json({ ok: false, error: 'user id is required' });
      return;
    }
    const b = (req.body ?? {}) as Record<string, unknown>;
    const raw = b.premiumUntilMs;
    let premiumUntilMs: number | null = null;
    if (raw !== null && raw !== undefined && raw.toString().trim().length > 0) {
      const n = Number(raw);
      if (!Number.isFinite(n) || n < 0) {
        res.status(400).json({ ok: false, error: 'premiumUntilMs must be null or a valid timestamp' });
        return;
      }
      premiumUntilMs = Math.trunc(n);
    }
    const result = await applyAdminPremiumUpdate(userId, premiumUntilMs);
    if (!result.updated) {
      res.status(404).json({ ok: false, error: 'user not found' });
      return;
    }
    const effectiveMs = premiumUntilMs == null ? Date.now() : premiumUntilMs;
    if (premiumUntilMs != null && premiumUntilMs > Date.now()) {
      for (const id of result.userIds) {
        void sendPushToUser({
          publicId: id,
          title: 'Akaunti yako imewashwa',
          body: 'Sasa unaweza kutazama. Fungua programu.',
        }).catch((err: unknown) => {
          logger.warn(
            { userId: id, err: err instanceof Error ? err.message : String(err) },
            'admin_grant_push_skipped',
          );
        });
      }
    }
    res.json({ ok: true, userId, premiumUntilMs: effectiveMs, userIds: result.userIds });
  } catch (e) {
    next(e);
  }
});

/** Revoke active premium for users with no verified payment on record (system mistake cleanup). */
adminRouter.post('/maintenance/revoke-mistaken-premium', requireAdmin, async (_req, res, next) => {
  try {
    const out = await revokePremiumWithoutVerifiedPayment();
    res.json({ ok: true, ...out });
  } catch (e) {
    next(e);
  }
});

/**
 * Cap active premium to stacked windows from verified payments and backfill
 * one-shot grant markers (fixes "pay once, watch forever" re-grants).
 */
adminRouter.post('/maintenance/cap-overlong-premium', requireAdmin, async (req, res, next) => {
  try {
    const dryRun = Boolean((req.body as { dryRun?: unknown } | undefined)?.dryRun);
    const out = await capOverlongPremiumFromPayments({ dryRun, limit: 5000 });
    res.json({ ok: true, dryRun, ...out });
  } catch (e) {
    next(e);
  }
});

/**
 * Revoke active premium for EVERY user, including ones with a verified
 * payment. Irreversible bulk action — only ever triggered from an explicit,
 * typed-confirmation admin action.
 */
adminRouter.post('/maintenance/revoke-all-premium', requireAdmin, async (_req, res, next) => {
  try {
    const out = await revokeAllActivePremium();
    res.json({ ok: true, ...out });
  } catch (e) {
    next(e);
  }
});

adminRouter.post('/notify', requireAdmin, async (req, res, next) => {
  try {
    const b = (req.body ?? {}) as Record<string, unknown>;
    const title = String(b.title ?? '').trim();
    const body = String(b.body ?? '').trim();
    const target = String(b.target ?? 'all').trim();
    if (!title) {
      res.status(400).json({ ok: false, error: 'title is required' });
      return;
    }
    const [out, eamaxMirror] = await Promise.all([
      sendPushToTopic({ title, body, target }),
      mirrorPushToEamax({ title, body, scope: 'broadcast', target, kind: 'broadcast' }),
    ]);
    const pool = getPool();
    let savedNotification: Record<string, unknown> | null = null;
    let notificationPersistError: string | undefined;
    if (pool) {
      try {
        const id = randomUUID();
        const saved = await pool.query(
          `INSERT INTO notifications (id, title, body, target, created_at)
           VALUES ($1, $2, $3, $4, now())
           RETURNING id, title, body, target, created_at AS "createdAt", scheduled_for AS "scheduledFor"`,
          [id, title, body, target || 'all'],
        );
        const row = saved.rows[0] as Record<string, unknown> | undefined;
        if (row != null) {
          savedNotification = row;
        }
      } catch (dbErr) {
        const dm = dbErr instanceof Error ? dbErr.message : String(dbErr);
        notificationPersistError = dm;
      }
    }
    res.json({
      ok: true,
      ...out,
      eamaxMirror,
      notification: savedNotification,
      ...(notificationPersistError ? { notificationPersistError } : {}),
    });
  } catch (e) {
    const msg = e instanceof Error ? e.message : String(e);
    if (msg.toLowerCase().includes('fcm credentials missing')) {
      next(new HttpError(503, 'Push is not configured on server. Set FCM credentials env vars.', 'PUSH_NOT_CONFIGURED'));
      return;
    }
    next(new HttpError(502, `Push send failed: ${msg}`, 'PUSH_SEND_FAILED'));
  }
});

adminRouter.delete('/notifications', requireAdmin, async (_req, res, next) => {
  try {
    const pool = getPool();
    if (!pool) {
      throw new HttpError(503, 'DATABASE_URL is not configured', 'NO_DATABASE');
    }
    const out = await pool.query(`DELETE FROM notifications`);
    res.json({ ok: true, deleted: out.rowCount ?? 0 });
  } catch (e) {
    next(e);
  }
});

adminRouter.delete('/notifications/:id', requireAdmin, async (req, res, next) => {
  try {
    const pool = getPool();
    if (!pool) {
      throw new HttpError(503, 'DATABASE_URL is not configured', 'NO_DATABASE');
    }
    const idRaw = String(req.params.id ?? '').trim();
    if (!idRaw) {
      throw new HttpError(400, 'Notification id is required', 'BAD_NOTIFICATION_ID');
    }
    const out = await pool.query(`DELETE FROM notifications WHERE id = $1`, [idRaw]);
    res.json({ ok: true, deleted: (out.rowCount ?? 0) > 0 });
  } catch (e) {
    next(e);
  }
});

adminRouter.get('/notify-health', requireAdmin, async (_req, res, next) => {
  try {
    checkPushConfiguration();
    const eamaxBridge = checkEamaxBridgeConfiguration();
    res.json({
      ok: true,
      message: 'Push configuration looks valid.',
      eamaxBridge,
    });
  } catch (e) {
    const msg = e instanceof Error ? e.message : String(e);
    if (msg.toLowerCase().includes('fcm credentials missing')) {
      next(new HttpError(503, 'Push is not configured on server. Set FCM credentials env vars.', 'PUSH_NOT_CONFIGURED'));
      return;
    }
    next(new HttpError(502, `Push health check failed: ${msg}`, 'PUSH_HEALTH_FAILED'));
  }
});

const defaultExpiredTitle = 'Kifurushi chako kimeisha';
const defaultExpiredBody =
  'Mpendwa mteja, kifurushi chako kimeisha muda wake. Tafadhali lipia uendelee kufurahia vipindi vyetu bora sana.';

adminRouter.post('/notify-user/:id', requireAdmin, async (req, res, next) => {
  try {
    const publicId = decodeURIComponent(String(req.params.id ?? '').trim());
    const b = (req.body ?? {}) as Record<string, unknown>;
    const title = String(b.title ?? '').trim();
    const body = String(b.body ?? '').trim();
    if (!publicId) {
      res.status(400).json({ ok: false, error: 'publicId is required' });
      return;
    }
    if (!isValidPublicUserId(publicId)) {
      res.status(400).json({
        ok: false,
        error: 'publicId must match User-XXXXX (5 chars A–Z, a–z, 2–9)',
      });
      return;
    }
    if (!title) {
      res.status(400).json({ ok: false, error: 'title is required' });
      return;
    }

    const out = await sendPushToUser({ publicId, title, body });
    const pool = getPool();
    let savedNotification: Record<string, unknown> | null = null;
    let notificationPersistError: string | undefined;
    if (pool) {
      try {
        const id = randomUUID();
        const saved = await pool.query(
          `INSERT INTO notifications (id, title, body, target, created_at)
           VALUES ($1, $2, $3, $4, now())
           RETURNING id, title, body, target, created_at AS "createdAt", scheduled_for AS "scheduledFor"`,
          [id, title, body, `user:${publicId}`],
        );
        const row = saved.rows[0] as Record<string, unknown> | undefined;
        if (row != null) savedNotification = row;
      } catch (dbErr) {
        const dm = dbErr instanceof Error ? dbErr.message : String(dbErr);
        notificationPersistError = dm;
      }
    }
    res.json({
      ok: true,
      ...out,
      notification: savedNotification,
      ...(notificationPersistError ? { notificationPersistError } : {}),
    });
  } catch (e) {
    const msg = e instanceof Error ? e.message : String(e);
    next(new HttpError(502, `Push send failed: ${msg}`, 'PUSH_SEND_FAILED'));
  }
});

/** Reminders for every expired viewer. Loaded from the database so a partial admin list cannot stop early. */
adminRouter.post('/notify-expired-batch', requireAdmin, async (req, res, next) => {
  try {
    const b = (req.body ?? {}) as Record<string, unknown>;
    const title = String(b.title ?? defaultExpiredTitle).trim() || defaultExpiredTitle;
    const bodyText = String(b.body ?? defaultExpiredBody).trim() || defaultExpiredBody;
    const allExpired = b.allExpired === true;
    const rawIds = b.ids;

    let ids: string[] = [];
    if (allExpired || !Array.isArray(rawIds) || rawIds.length === 0) {
      ids = await listExpiredPublicUserIds();
    } else {
      ids = rawIds.map((raw) => String(raw ?? '').trim()).filter((id) => isValidPublicUserId(id));
    }
    ids = [...new Set(ids)];

    const { sent, failed } = await sendPushToMany({ publicIds: ids, title, body: bodyText });

    const pool = getPool();
    let notificationPersistError: string | undefined;
    if (pool && ids.length > 0) {
      try {
        await pool.query(
          `INSERT INTO notifications (id, title, body, target, created_at)
           VALUES ($1, $2, $3, $4, now())`,
          [randomUUID(), title, bodyText, `expired:${ids.length};sent:${sent};failed:${failed}`],
        );
      } catch (dbErr) {
        notificationPersistError = dbErr instanceof Error ? dbErr.message : String(dbErr);
      }
    }

    res.json({
      ok: true,
      sent,
      failed,
      total: ids.length,
      ...(notificationPersistError ? { notificationPersistError } : {}),
    });
  } catch (e) {
    const msg = e instanceof Error ? e.message : String(e);
    if (msg.toLowerCase().includes('fcm credentials missing')) {
      next(new HttpError(503, 'Push is not configured on server. Set FCM credentials env vars.', 'PUSH_NOT_CONFIGURED'));
      return;
    }
    next(new HttpError(502, `Batch push failed: ${msg}`, 'PUSH_BATCH_FAILED'));
  }
});

/** List all promotional offers with live claim counts and server clock. */
adminRouter.get('/offers', requireAdmin, async (_req, res, next) => {
  try {
    const out = await listAdminOffers();
    res.setHeader('Cache-Control', 'no-store');
    res.json({ ok: true, ...out });
  } catch (e) {
    next(e);
  }
});

/** Create a new promotional offer targeted strictly to free & expired users. */
adminRouter.post('/offers', requireAdmin, async (req, res, next) => {
  try {
    const b = (req.body ?? {}) as Record<string, unknown>;
    const out = await createAdminOffer({
      title: String(b.title ?? ''),
      subtitle: String(b.subtitle ?? ''),
      offerType: String(b.offerType ?? b.offer_type ?? 'free') === 'discount' ? 'discount' : 'free',
      discountPriceTzs: Number(b.discountPriceTzs ?? b.discount_price_tzs ?? 0),
      originalPriceTzs: Number(b.originalPriceTzs ?? b.original_price_tzs ?? 0),
      grantDurationMinutes: Number(b.grantDurationMinutes ?? b.grant_duration_minutes ?? 1440),
      offerExpiresInMinutes: Number(b.offerExpiresInMinutes ?? b.offer_expires_in_minutes ?? 1440),
      maxClaims: Number(b.maxClaims ?? b.max_claims ?? 50),
      solidColor: String(b.solidColor ?? b.solid_color ?? '#E63900'),
      replaceActive: b.replaceActive !== false,
      notifyUsers: b.notifyUsers === true,
    });
    res.status(201).json({ ok: true, ...out });
  } catch (e) {
    next(e);
  }
});

/** Close an active promotional offer immediately. */
adminRouter.post('/offers/:id/close', requireAdmin, async (req, res, next) => {
  try {
    const offer = await closeAdminOffer(String(req.params.id ?? ''));
    if (!offer) {
      res.status(404).json({ ok: false, error: 'Offer not found' });
      return;
    }
    res.json({ ok: true, offer, serverNowMs: Date.now() });
  } catch (e) {
    next(e);
  }
});

/** Delete a promotional offer. */
adminRouter.delete('/offers/:id', requireAdmin, async (req, res, next) => {
  try {
    const deleted = await deleteAdminOffer(String(req.params.id ?? ''));
    res.json({ ok: true, deleted });
  } catch (e) {
    next(e);
  }
});
