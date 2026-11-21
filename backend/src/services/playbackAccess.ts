import { ensureChannelPlaybackHeaderColumns } from '../db/channelPlaybackHeaders';
import { getPool } from '../db/pool';
import { HttpError } from '../middleware/errorHandler';
import { playbackHeadersForStreamUrl, withChannelRequestHeaders } from '../lib/cdnTokenHeaders';
import { isEmbedApiPlayer, normalizeStreamUrl } from '../lib/streamUrl';
import {
  buildAppUpdatePayload,
  fetchAppUpdateSettings,
  readClientAppIdentity,
} from './appUpdatePolicy';
import { checkDevice, deviceMayUseAccount, DEVICE_HEADER } from './deviceBinding';
import { ensurePublicUserRow, getUserPremiumRecord, isValidPublicUserId, isPremiumUntilActive } from './userDirectory';
import { reconcilePremiumForUser } from './unifiedPayments';
import { resolveEmbedApi } from './embedApiResolver';
import { createLicenseRelay } from './licenseRelay';

export type PlaybackSessionPayload = {
  streamUrl: string;
  drm: string;
  clearKeyKidKey: string;
  licenseUrl: string;
  free: boolean;
  audioLanguage: string;
  playbackHeaders: Record<string, string>;
};

export type PlaybackResolveResult =
  | { ok: true; session: PlaybackSessionPayload }
  | {
      ok: false;
      code: 'UPDATE_REQUIRED' | 'PREMIUM_REQUIRED' | 'CHANNEL_NOT_FOUND' | 'CHANNEL_DISABLED';
      updateRequired?: boolean;
      premiumRequired?: boolean;
      deviceMismatch?: boolean;
    };

function isPremiumActive(premiumUntilMs: number | null): boolean {
  return isPremiumUntilActive(premiumUntilMs);
}

function normalizeChannelAudioLanguage(raw: unknown): string {
  const r = String(raw ?? '').trim().toLowerCase();
  if (r === 'en' || r.startsWith('en-') || r === 'english' || r === 'eng') return 'en';
  if (r === 'sw' || r.startsWith('sw-') || r === 'swahili' || r === 'kiswahili' || r === 'swa') return 'sw';
  return 'sw';
}

/** Authoritative live playback — never expose stream URLs in public config. */
export async function resolvePlaybackForChannel(
  channelId: number,
  userId: string,
  req: { query: Record<string, unknown>; headers: Record<string, unknown> },
): Promise<PlaybackResolveResult> {
  const updateSettings = await fetchAppUpdateSettings();
  const client = readClientAppIdentity(req);
  const appUpdate = buildAppUpdatePayload(updateSettings, client);
  if (appUpdate.updateRequired) {
    return { ok: false, code: 'UPDATE_REQUIRED', updateRequired: true };
  }

  const pool = getPool();
  if (!pool) {
    throw new HttpError(503, 'DATABASE_URL is not configured on the API service', 'NO_DATABASE');
  }
  await ensureChannelPlaybackHeaderColumns(pool);

  const chRes = await pool.query<{
    id: number;
    free: boolean;
    enabled: boolean;
    stream_url: string;
    drm: string;
    clear_key_kid_key: string;
    audio_language: string;
    referer: string;
    origin: string;
    user_agent: string;
  }>(
    `SELECT id, free, enabled, stream_url, drm, clear_key_kid_key, audio_language,
            referer, origin, user_agent
     FROM channels WHERE id = $1`,
    [channelId],
  );
  const row = chRes.rows[0];
  if (!row) {
    return { ok: false, code: 'CHANNEL_NOT_FOUND' };
  }
  if (!row.enabled) {
    return { ok: false, code: 'CHANNEL_DISABLED' };
  }

  const streamUrl = normalizeStreamUrl(row.stream_url);
  if (!streamUrl) {
    return { ok: false, code: 'CHANNEL_DISABLED' };
  }

  if (!row.free) {
    const trimmedUser = String(userId ?? '').trim();
    if (!trimmedUser) {
      return { ok: false, code: 'PREMIUM_REQUIRED', premiumRequired: true };
    }
    if (isValidPublicUserId(trimmedUser)) {
      await ensurePublicUserRow(trimmedUser);
    }
    // One account, one device: a premium account only plays on the device that owns it.
    const rawDevice = req.headers[DEVICE_HEADER];
    const deviceToken = Array.isArray(rawDevice) ? String(rawDevice[0] ?? '') : String(rawDevice ?? '');
    const deviceState = await checkDevice(trimmedUser, deviceToken);
    if (!deviceMayUseAccount(deviceState)) {
      return { ok: false, code: 'PREMIUM_REQUIRED', premiumRequired: true, deviceMismatch: true };
    }
    const premium = await getUserPremiumRecord(trimmedUser);
    if (!isPremiumActive(premium.premiumUntilMs)) {
      // Always attempt reconcile — paid intents unlock via trustPaid even if a
      // stale premium_revoked note remains from a previous admin action.
      const reconciled = await reconcilePremiumForUser(trimmedUser);
      if (!isPremiumActive(reconciled)) {
        return { ok: false, code: 'PREMIUM_REQUIRED', premiumRequired: true };
      }
    }
  }

  // Serve the CDN URL directly with required Referer/Origin headers.
  // Relaying every DASH segment through Railway trips the edge IP rate limit
  // (429 "rate limited"), which then breaks admin login and other API calls.
  let playbackUrl = streamUrl;
  let drm = String(row.drm ?? 'none');
  let licenseUrl = '';
  let playbackHeaders = withChannelRequestHeaders(playbackHeadersForStreamUrl(streamUrl), {
    referer: row.referer,
    origin: row.origin,
    userAgent: row.user_agent,
  });

  // embed.php?app=&key= (sokamax) — resolve mpdPath + Widevine license + nv-authorizations.
  if (isEmbedApiPlayer(streamUrl)) {
    const resolved = await resolveEmbedApi(streamUrl);
    if (resolved) {
      playbackUrl = resolved.streamUrl;
      if (resolved.drmType) drm = resolved.drmType.toLowerCase();
      playbackHeaders = {
        ...playbackHeadersForStreamUrl(resolved.streamUrl),
        ...withChannelRequestHeaders({}, {
          referer: row.referer,
          origin: row.origin,
          userAgent: row.user_agent,
        }),
      };
      // Media headers only — keep nv-authorizations server-side for the license relay
      // (WebView/Shaka cannot send custom headers cross-origin).
      for (const [k, v] of Object.entries(resolved.headers)) {
        if (!v) continue;
        if (k.toLowerCase() === 'nv-authorizations') continue;
        playbackHeaders[k] = v;
      }
      if (resolved.drmType && resolved.licenseUrl) {
        const drmHdrs: Record<string, string> = {};
        for (const [k, v] of Object.entries(resolved.headers)) {
          if (k.toLowerCase() === 'nv-authorizations' && v) drmHdrs[k] = v;
        }
        licenseUrl = Object.keys(drmHdrs).length
          ? createLicenseRelay(resolved.licenseUrl, drmHdrs)
          : resolved.licenseUrl;
      }
    }
  }

  return {
    ok: true,
    session: {
      streamUrl: playbackUrl,
      drm,
      clearKeyKidKey: String(row.clear_key_kid_key ?? ''),
      licenseUrl,
      free: row.free === true,
      audioLanguage: normalizeChannelAudioLanguage(row.audio_language),
      playbackHeaders,
    },
  };
}

export async function assertSupportedAppClient(req: {
  query: Record<string, unknown>;
  headers: Record<string, unknown>;
}): Promise<{ updateRequired: boolean; appUpdate: ReturnType<typeof buildAppUpdatePayload> }> {
  const updateSettings = await fetchAppUpdateSettings();
  const client = readClientAppIdentity(req);
  const appUpdate = buildAppUpdatePayload(updateSettings, client);
  return { updateRequired: appUpdate.updateRequired, appUpdate };
}
