import type { Response } from 'express';
import { ensureChannelPlaybackHeaderColumns } from '../db/channelPlaybackHeaders';
import { getPool } from '../db/pool';
import { logger } from '../lib/logger';
import { normalizeStreamUrl } from '../lib/streamUrl';
import { playbackHeadersForStreamUrl, withChannelRequestHeaders } from '../lib/cdnTokenHeaders';
import { BROWSER_UA, rewriteHlsForPhone, rewriteMpdForPhone } from '../lib/universalPlayback';
import { HttpError } from '../middleware/errorHandler';
import { resolveUniversal } from './universalResolver';

const MANIFEST_TIMEOUT_MS = 20_000;

type ManifestMode = 'clearkey' | 'widevine' | 'none';

async function loadChannel(channelId: number): Promise<{
  url: string;
  referer: string;
  origin: string;
  userAgent: string;
  clearKey: string;
}> {
  const pool = getPool();
  if (!pool) {
    throw new HttpError(503, 'DATABASE_URL is not configured on the API service', 'NO_DATABASE');
  }
  await ensureChannelPlaybackHeaderColumns(pool);
  const result = await pool.query<{
    stream_url: string;
    enabled: boolean;
    referer: string;
    origin: string;
    user_agent: string;
    clear_key_kid_key: string;
  }>(
    `SELECT stream_url, enabled, referer, origin, user_agent, clear_key_kid_key
     FROM channels WHERE id = $1`,
    [channelId],
  );
  const row = result.rows[0];
  if (!row?.enabled) {
    throw new HttpError(404, 'Channel not found or disabled', 'CHANNEL_NOT_FOUND');
  }
  const url = normalizeStreamUrl(row.stream_url);
  if (!url) throw new HttpError(404, 'Channel stream URL is not configured', 'NO_STREAM_URL');
  return {
    url,
    referer: String(row.referer ?? ''),
    origin: String(row.origin ?? ''),
    userAgent: String(row.user_agent ?? ''),
    clearKey: String(row.clear_key_kid_key ?? '').trim(),
  };
}

async function fetchManifest(
  url: string,
  headers: Record<string, string>,
): Promise<{ status: number; body: string; contentType: string } | null> {
  const run = async (requestHeaders: Record<string, string>) => {
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), MANIFEST_TIMEOUT_MS);
    try {
      const resp = await fetch(url, {
        method: 'GET',
        headers: requestHeaders,
        redirect: 'follow',
        signal: controller.signal,
      });
      const body = await resp.text();
      return {
        status: resp.status,
        body,
        contentType: resp.headers.get('content-type') ?? '',
      };
    } finally {
      clearTimeout(timer);
    }
  };

  try {
    const first = await run(headers);
    if (first.status !== 403) return first;
    // Some CDNs (mpilali/Azam on cdn77) 403 any request that carries the gateway page's
    // Referer/Origin, yet serve the same manifest to a bare player request.
    const bare: Record<string, string> = {};
    for (const [k, v] of Object.entries(headers)) {
      const key = k.toLowerCase();
      if (key === 'referer' || key === 'origin') continue;
      bare[k] = v;
    }
    const second = await run(bare);
    if (second.status !== 403) return second;
    return await run({ ...bare, 'User-Agent': BROWSER_UA });
  } catch (err) {
    logger.error({ err }, 'Manifest fetch failed');
    return null;
  }
}

/**
 * Manifest-only proxy. The phone receives a rewritten playlist whose segment
 * URLs still point at the CDN, so segment traffic does not pass through the API.
 * No app-version gate: ExoPlayer does not send X-App-Version.
 */
export async function serveChannelManifest(
  channelId: number,
  ext: 'mpd' | 'm3u8',
  res: Response,
): Promise<void> {
  const channel = await loadChannel(channelId);
  const outcome = await resolveUniversal(channel.url);
  const media = outcome.kind === 'resolved' ? outcome.media : null;
  const upstream = media?.streamUrl || channel.url;
  const mode: ManifestMode = media?.clearKey
    ? 'clearkey'
    : media?.drm === 'widevine'
      ? 'widevine'
      : channel.clearKey && ext === 'mpd'
        ? 'clearkey'
        : 'none';

  const headers = withChannelRequestHeaders(playbackHeadersForStreamUrl(upstream), {
    referer: channel.referer,
    origin: channel.origin,
    userAgent: channel.userAgent,
  });
  if (media) Object.assign(headers, media.mediaHeaders);

  const fetched = await fetchManifest(upstream, headers);
  if (!fetched) {
    res.status(502).json({ ok: false, error: 'Manifest fetch failed' });
    return;
  }
  if (fetched.status >= 400) {
    logger.warn({ status: fetched.status, upstream: upstream.slice(0, 96) }, 'Manifest upstream error');
    res.status(fetched.status).type('text/plain').send(fetched.body.slice(0, 2000));
    return;
  }

  const body =
    ext === 'mpd'
      ? rewriteMpdForPhone(fetched.body, upstream, mode)
      : rewriteHlsForPhone(fetched.body, upstream);
  res.status(200);
  res.setHeader('Content-Type', ext === 'mpd' ? 'application/dash+xml' : 'application/vnd.apple.mpegurl');
  res.setHeader('Cache-Control', 'no-store');
  res.send(body);
}
