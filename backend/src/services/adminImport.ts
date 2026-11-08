import { DatabaseError } from 'pg';

import { ensureChannelPlaybackHeaderColumns } from '../db/channelPlaybackHeaders';
import { getPool } from '../db/pool';
import { logger } from '../lib/logger';
import { resolveStoredStreamUrl } from '../lib/streamUrl';
import { HttpError } from '../middleware/errorHandler';
import { noteWithAdminGrant } from './premiumWindow';
import {
  accentRgbFromDartColor,
  asBool,
  asInt,
  asString,
  digitsWhatsapp,
  normalizeChannelAudioLanguage,
} from './adminImportHelpers';

type ChannelIn = {
  id: number;
  name: string;
  cat: string;
  img: string;
  free: boolean;
  viewers: string;
  url?: string;
  streamUrl?: string;
  stream_url?: string;
  enabled?: boolean;
  drm?: string;
  clearKeyKidKey?: string;
  audioLanguage?: string;
  referer?: string;
  origin?: string;
  userAgent?: string;
  user_agent?: string;
};

function importErrorMessage(e: unknown): string {
  if (e instanceof DatabaseError) {
    const parts = [e.message];
    if (e.detail) parts.push(e.detail);
    if (e.hint) parts.push(`Hint: ${e.hint}`);
    return parts.join(' ');
  }
  if (e instanceof Error) return e.message;
  return String(e);
}

export async function importAppConfig(body: unknown): Promise<void> {
  const pool = getPool();
  if (!pool) {
    throw new HttpError(503, 'DATABASE_URL is not configured', 'NO_DATABASE');
  }
  if (!body || typeof body !== 'object') {
    throw new HttpError(400, 'Invalid JSON body', 'BAD_REQUEST');
  }
  const b = body as Record<string, unknown>;

  await ensureChannelPlaybackHeaderColumns(pool);
  const client = await pool.connect();
  try {
    await client.query('BEGIN');

    // Pre-load existing channels' stream URLs so catalog imports never drop URLs
    const existingChannels = await client.query<{
      id: number;
      stream_url: string | null;
      referer: string | null;
      origin: string | null;
      user_agent: string | null;
    }>(
      `SELECT id, stream_url, referer, origin, user_agent FROM channels`,
    );
    const existingChannelsById = new Map<number, {
      streamUrl: string;
      referer: string;
      origin: string;
      userAgent: string;
    }>();
    for (const r of existingChannels.rows) {
      existingChannelsById.set(Number(r.id), {
        streamUrl: resolveStoredStreamUrl([r.stream_url], '', false),
        referer: String(r.referer ?? '').trim(),
        origin: String(r.origin ?? '').trim(),
        userAgent: String(r.user_agent ?? '').trim(),
      });
    }

    const channels = (b.channels as unknown[]) ?? [];
    if (channels.length === 0 && existingChannelsById.size > 0) {
      throw new HttpError(
        400,
        'Refusing to replace the catalog with zero channels',
        'EMPTY_CATALOG',
      );
    }

    // Row-level DELETE / upsert, NOT TRUNCATE. TRUNCATE takes an ACCESS EXCLUSIVE lock
    // that lasts until COMMIT, so for the whole import every /playback, /config and
    // payment-plan query queued behind it. Viewers hit the 6s client timeout and were
    // told "this channel has no stream link yet", and payments could not read plans.
    // With MVCC, readers keep seeing the previous catalog until the commit lands.
    await client.query(`DELETE FROM carousel_slides`);
    await client.query(`DELETE FROM live_matches`);
    await client.query(`DELETE FROM malipo_plans`);
    await client.query(`DELETE FROM premium_packages`);

    const channelIds = new Set<number>();
    let sort = 0;
    for (const c of channels) {
      const ch = c as ChannelIn;
      const channelId = asInt(ch.id);
      if (channelId === null) {
        throw new HttpError(400, 'Channel id must be a number', 'BAD_CHANNEL_ID');
      }
      channelIds.add(channelId);
      const rawC = (c && typeof c === 'object') ? (c as Record<string, unknown>) : {};
      const existingChannel = existingChannelsById.get(channelId);
      const clearRequested = rawC.clearStreamUrl === true || rawC.clear_stream_url === true;
      const streamUrl = resolveStoredStreamUrl(
        [ch.streamUrl, ch.url, ch.stream_url, rawC.stream_url],
        existingChannel?.streamUrl,
        clearRequested,
      );
      const referer = [ch.referer, rawC.referer, rawC.Referer]
        .map((v) => asString(v, '').trim())
        .find((s) => s.length > 0) ?? existingChannel?.referer ?? '';
      const origin = [ch.origin, rawC.origin, rawC.Origin]
        .map((v) => asString(v, '').trim())
        .find((s) => s.length > 0) ?? existingChannel?.origin ?? '';
      const userAgent = [ch.userAgent, ch.user_agent, rawC.userAgent, rawC.user_agent, rawC['User-Agent']]
        .map((v) => asString(v, '').trim())
        .find((s) => s.length > 0) ?? existingChannel?.userAgent ?? '';
      await client.query(
        `INSERT INTO channels (id, name, cat, img, free, viewers, stream_url, enabled, drm, clear_key_kid_key, audio_language, referer, origin, user_agent, sort_order, updated_at)
         VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13,$14,$15,now())
         ON CONFLICT (id) DO UPDATE SET
           name = EXCLUDED.name, cat = EXCLUDED.cat, img = EXCLUDED.img, free = EXCLUDED.free,
           viewers = EXCLUDED.viewers, stream_url = EXCLUDED.stream_url, enabled = EXCLUDED.enabled,
           drm = EXCLUDED.drm, clear_key_kid_key = EXCLUDED.clear_key_kid_key,
           audio_language = EXCLUDED.audio_language, referer = EXCLUDED.referer,
           origin = EXCLUDED.origin, user_agent = EXCLUDED.user_agent,
           sort_order = EXCLUDED.sort_order, updated_at = now()`,
        [
          channelId,
          asString(ch.name, ''),
          asString(ch.cat, 'movies'),
          asString(ch.img, ''),
          asBool(ch.free, true),
          asString(ch.viewers, ''),
          streamUrl,
          asBool(ch.enabled, true),
          asString(ch.drm, 'none'),
          asString(ch.clearKeyKidKey, ''),
          normalizeChannelAudioLanguage(ch.audioLanguage),
          referer,
          origin,
          userAgent,
          sort,
        ],
      );
      sort += 1;
    }
    // Channels removed in the admin app (carousel / live rows were already cleared above).
    await client.query(`DELETE FROM channels WHERE id <> ALL($1::int[])`, [[...channelIds]]);
    await client.query(
      `SELECT setval(pg_get_serial_sequence('channels','id'), (SELECT COALESCE(MAX(id),1) FROM channels))`,
    );

    const fallbackChannelId =
      channels.length > 0 ? (channels[0] as ChannelIn).id : null;

    const carousel = (b.carousel as unknown[]) ?? [];
    if (carousel.length > 0 && fallbackChannelId === null) {
      throw new HttpError(400, 'Carousel slides require at least one channel.', 'NO_CHANNELS');
    }
    sort = 0;
    for (const s of carousel) {
      const x = s as Record<string, unknown>;
      const rawCid = asInt(x.channelId);
      const channelId =
        rawCid !== null && channelIds.has(rawCid) ? rawCid : fallbackChannelId!;
      await client.query(
        `INSERT INTO carousel_slides (badge, badge_icon, title, channel_id, img, sort_order)
         VALUES ($1,$2,$3,$4,$5,$6)`,
        [asString(x.badge, ''), asString(x.badgeIcon, ''), asString(x.title, ''), channelId, asString(x.img, ''), sort],
      );
      sort += 1;
    }

    const lives = (b.liveMatches as unknown[]) ?? [];
    sort = 0;
    for (const m of lives) {
      const x = m as Record<string, unknown>;
      const rawId = asInt(x.id);
      const rawLc = asInt(x.channelId);
      const liveChannelId = rawLc !== null && channelIds.has(rawLc) ? rawLc : null;
      if (rawId === null) {
        throw new HttpError(400, 'Live match id must be a number', 'BAD_LIVE_ID');
      }
      await client.query(
        `INSERT INTO live_matches (id, title, sport, sport_icon, img, channel_id, live_badge, sort_order, match_time)
         VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9)`,
        [
          rawId,
          asString(x.title, ''),
          asString(x.sport, ''),
          asString(x.sportIcon, ''),
          asString(x.img, ''),
          liveChannelId,
          asBool(x.liveBadge, true),
          sort,
          asString(x.matchTime, ''),
        ],
      );
      sort += 1;
    }
    await client.query(
      `SELECT setval(pg_get_serial_sequence('live_matches','id'), (SELECT COALESCE(MAX(id),1) FROM live_matches))`,
    );

    const mal = (b.malipoPlans as unknown[]) ?? [];
    sort = 0;
    for (const m of mal) {
      const x = m as Record<string, unknown>;
      await client.query(
        `INSERT INTO malipo_plans (id, label, price_lines, amount, period, popular, accent1, accent2, badge, sort_order)
         VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10)`,
        [
          asString(x.id, ''),
          asString(x.label, ''),
          asString(x.priceLines, ''),
          asString(x.amount, ''),
          asString(x.period, ''),
          asBool(x.popular, false),
          accentRgbFromDartColor(x.accent1),
          accentRgbFromDartColor(x.accent2),
          asString(x.badge, ''),
          sort,
        ],
      );
      sort += 1;
    }

    const pkgs = (b.premiumPackages as unknown[]) ?? [];
    sort = 0;
    for (const p of pkgs) {
      const x = p as Record<string, unknown>;
      const features = Array.isArray(x.features) ? x.features : [];
      await client.query(
        `INSERT INTO premium_packages (id, name, price, period, features, popular, sort_order)
         VALUES ($1,$2,$3,$4,$5::jsonb,$6,$7)`,
        [
          asString(x.id, ''),
          asString(x.name, ''),
          asString(x.price, ''),
          asString(x.period, ''),
          JSON.stringify(features),
          asBool(x.popular, false),
          sort,
        ],
      );
      sort += 1;
    }

    const wa = digitsWhatsapp(b.customerCareWhatsapp);
    await client.query(
      `INSERT INTO app_settings (key, value) VALUES ('customerCareWhatsapp', $1)
       ON CONFLICT (key) DO UPDATE SET value = EXCLUDED.value, updated_at = now()`,
      [wa],
    );

    const minBuildRaw = Number((b as Record<string, unknown>).minAndroidBuild);
    const minBuild =
      Number.isFinite(minBuildRaw) && minBuildRaw > 0 ? Math.trunc(minBuildRaw) : 0;
    await client.query(
      `INSERT INTO app_settings (key, value) VALUES ('minAndroidBuild', $1)
       ON CONFLICT (key) DO UPDATE SET value = EXCLUDED.value, updated_at = now()`,
      [String(minBuild)],
    );

    const minVer = String((b as Record<string, unknown>).minAndroidVersion ?? '').trim();
    await client.query(
      `INSERT INTO app_settings (key, value) VALUES ('minAndroidVersion', $1)
       ON CONFLICT (key) DO UPDATE SET value = EXCLUDED.value, updated_at = now()`,
      [minVer],
    );

    const latestVer = String((b as Record<string, unknown>).latestAndroidVersion ?? '').trim();
    await client.query(
      `INSERT INTO app_settings (key, value) VALUES ('latestAndroidVersion', $1)
       ON CONFLICT (key) DO UPDATE SET value = EXCLUDED.value, updated_at = now()`,
      [latestVer],
    );

    const latestBuildRaw = Number((b as Record<string, unknown>).latestAndroidBuild);
    const latestBuild =
      Number.isFinite(latestBuildRaw) && latestBuildRaw > 0 ? Math.trunc(latestBuildRaw) : 0;
    await client.query(
      `INSERT INTO app_settings (key, value) VALUES ('latestAndroidBuild', $1)
       ON CONFLICT (key) DO UPDATE SET value = EXCLUDED.value, updated_at = now()`,
      [String(latestBuild)],
    );

    const forceUpdate = (b as Record<string, unknown>).forceUpdateEnabled === true ? 'true' : 'false';
    await client.query(
      `INSERT INTO app_settings (key, value) VALUES ('forceUpdateEnabled', $1)
       ON CONFLICT (key) DO UPDATE SET value = EXCLUDED.value, updated_at = now()`,
      [forceUpdate],
    );

    const playUrl = String((b as Record<string, unknown>).playStoreUrl ?? '').trim();
    await client.query(
      `INSERT INTO app_settings (key, value) VALUES ('playStoreUrl', $1)
       ON CONFLICT (key) DO UPDATE SET value = EXCLUDED.value, updated_at = now()`,
      [
        playUrl || 'https://play.google.com/store/apps/details?id=com.ayubu.supasoka',
      ],
    );

    const verRow = await client.query(`SELECT value FROM app_settings WHERE key = 'configVersion'`);
    let nextVer = 1;
    const rawV = verRow.rows[0]?.value;
    if (rawV != null && rawV !== '') {
      const n = parseInt(String(rawV), 10);
      if (Number.isFinite(n) && n > 0) nextVer = n + 1;
    }
    await client.query(
      `INSERT INTO app_settings (key, value) VALUES ('configVersion', $1)
       ON CONFLICT (key) DO UPDATE SET value = EXCLUDED.value, updated_at = now()`,
      [String(nextVer)],
    );

    const syncedMs = String(Date.now());
    await client.query(
      `INSERT INTO app_settings (key, value) VALUES ('configSyncedAt', $1)
       ON CONFLICT (key) DO UPDATE SET value = EXCLUDED.value, updated_at = now()`,
      [syncedMs],
    );

    const appUsers = (b.users as unknown[]) ?? [];
    for (const u of appUsers) {
      const x = u as Record<string, unknown>;
      const uid = String(x.id ?? '').trim();
      if (!uid) continue;
      const premiumRaw = x.premiumUntilMs;
      const premiumUntilMs =
        premiumRaw === null || premiumRaw === undefined ? null : Number(premiumRaw);
      const profileUser = String(x.username ?? '').trim();
      const displayName = profileUser.length > 0 ? profileUser : uid;
      const legacyUserId = x.userNumber != null
        ? String(x.userNumber)
        : x.legacyUserId != null
          ? String(x.legacyUserId)
          : null;
      const now = Date.now();
      const nextUntil =
        premiumUntilMs != null && Number.isFinite(premiumUntilMs) ? Math.trunc(premiumUntilMs) : null;
      let nextNote = String(x.note ?? '');
      if (nextUntil != null && nextUntil > now) {
        nextNote = noteWithAdminGrant(nextNote, nextUntil);
      }
      // The database is the only authority on a viewer's subscription. SupaAdmin sends
      // its whole local user list with every catalog save, and that list is only as
      // fresh as the admin's last load. Overwriting `premium_until_ms` / `note` from it
      // reset customers who had renewed since (paid, but locked again) and erased the
      // markers that protect a paid window. Existing accounts are therefore never
      // touched here: premium changes only go through PUT /admin/users/:id/premium or
      // a confirmed payment. Unknown ids (restoring a backup) are inserted.
      const inserted = await client.query(
        `INSERT INTO users (id, profile_username, legacy_user_id, premium_until_ms, note, updated_at)
         VALUES ($1, $2, $3, $4, $5, now())
         ON CONFLICT (id) DO NOTHING`,
        [uid, displayName, legacyUserId, nextUntil, nextNote],
      );
      if ((inserted.rowCount ?? 0) === 0 && legacyUserId) {
        await client.query(
          `UPDATE users
           SET legacy_user_id = $2, updated_at = now()
           WHERE id = $1 AND (legacy_user_id IS NULL OR TRIM(legacy_user_id) = '')`,
          [uid, legacyUserId],
        );
      }
    }

    /** Do not delete viewers registered via `POST /public/register-user` — only remove users with `DELETE /admin/users/:id`. */

    await client.query('COMMIT');
  } catch (e) {
    try {
      await client.query('ROLLBACK');
    } catch {
      /* ignore */
    }
    if (e instanceof HttpError) {
      throw e;
    }
    logger.error({ err: e }, 'admin_import_failed');
    throw new HttpError(500, importErrorMessage(e), 'IMPORT_FAILED');
  } finally {
    client.release();
  }
}
