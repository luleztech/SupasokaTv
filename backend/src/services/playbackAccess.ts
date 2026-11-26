import { ensureChannelPlaybackHeaderColumns } from '../db/channelPlaybackHeaders';
import { getPool } from '../db/pool';
import { HttpError } from '../middleware/errorHandler';
import { isTokenizedCdnUrl, playbackHeadersForStreamUrl, withChannelRequestHeaders } from '../lib/cdnTokenHeaders';
import { normalizeStreamUrl } from '../lib/streamUrl';
import { env } from '../config/env';
import { playerPolicy, presentResolvedMedia, sessionAliases } from '../lib/universalPlayback';
import { resolveUniversal } from './universalResolver';
import {
  buildAppUpdatePayload,
  fetchAppUpdateSettings,
  readClientAppIdentity,
} from './appUpdatePolicy';
import { checkDevice, deviceMayUseAccount, DEVICE_HEADER } from './deviceBinding';
import { ensurePublicUserRow, getUserPremiumRecord, isValidPublicUserId, isPremiumUntilActive } from './userDirectory';
import { reconcilePremiumForUser } from './unifiedPayments';
import { createLicenseRelay } from './licenseRelay';

export type PlaybackSessionPayload = {
  streamUrl: string;
  url: string;
  stream_url: string;
  drm: string;
  drmType: string;
  clearKeyKidKey: string;
  drmClearKey: string;
  licenseUrl: string;
  free: boolean;
  audioLanguage: string;
  playbackHeaders: Record<string, string>;
  headers: Record<string, string>;
  playerPolicy: ReturnType<typeof playerPolicy>;
};

export type PlaybackResolveResult =
  | { ok: true; session: PlaybackSessionPayload }
  | {
      ok: false;
      code:
        | 'UPDATE_REQUIRED'
        | 'PREMIUM_REQUIRED'
        | 'CHANNEL_NOT_FOUND'
        | 'CHANNEL_DISABLED'
        | 'STREAM_UNRESOLVED';
      updateRequired?: boolean;
      premiumRequired?: boolean;
      deviceMismatch?: boolean;
      transient?: boolean;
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

  const channelHeaders = {
    referer: row.referer,
    origin: row.origin,
    userAgent: row.user_agent,
  };
  const audioLanguage = normalizeChannelAudioLanguage(row.audio_language);
  const free = row.free === true;

  // Direct CDN URLs stay on the CDN. Proxying every segment through this API
  // rate-limits the service (429) and knocks out login and payments.
  // Gateway URLs are resolved here. The phone only receives a playable URL.
  const outcome = await resolveUniversal(streamUrl);
  if (outcome.kind === 'unresolved') {
    return { ok: false, code: 'STREAM_UNRESOLVED', transient: outcome.transient };
  }
  if (outcome.kind === 'resolved') {
    const upstream = outcome.media.streamUrl;
    const presented = presentResolvedMedia({
      channelId,
      apiOrigin: env.publicBaseUrl,
      media: outcome.media,
      tokenized: isTokenizedCdnUrl(upstream),
      baseHeaders: {
        ...playbackHeadersForStreamUrl(upstream),
        ...withChannelRequestHeaders({}, channelHeaders),
      },
    });
    const licenseUrl = presented.licenseRelay
      ? createLicenseRelay(presented.licenseRelay.licenseUrl, presented.licenseRelay.headers)
      : '';
    const session = {
      streamUrl: presented.streamUrl,
      drm: presented.drm,
      clearKeyKidKey: presented.clearKeyKidKey,
      licenseUrl,
      free,
      audioLanguage,
      playbackHeaders: presented.playbackHeaders,
    };
    return { ok: true, session: { ...session, ...sessionAliases(session) } };
  }

  const playbackHeaders = withChannelRequestHeaders(playbackHeadersForStreamUrl(streamUrl), channelHeaders);
  const session = {
    streamUrl,
    drm: String(row.drm ?? 'none'),
    clearKeyKidKey: String(row.clear_key_kid_key ?? ''),
    licenseUrl: '',
    free,
    audioLanguage,
    playbackHeaders,
  };
  return { ok: true, session: { ...session, ...sessionAliases(session) } };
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
