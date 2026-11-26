import { Readable } from 'node:stream';
import { pipeline } from 'node:stream/promises';
import type { Request, Response } from 'express';
import { getPool } from '../db/pool';
import { HttpError } from '../middleware/errorHandler';
import { ensureChannelPlaybackHeaderColumns } from '../db/channelPlaybackHeaders';
import { isTokenizedCdnUrl, playbackHeadersForStreamUrl, withChannelRequestHeaders } from '../lib/cdnTokenHeaders';
import { logger } from '../lib/logger';
import { BROWSER_UA } from '../lib/universalPlayback';
import { normalizeStreamUrl } from '../lib/streamUrl';

const RELAY_TIMEOUT_MS = 120_000;

function normalizeUpstreamUrl(raw: string): string {
  const u = normalizeStreamUrl(raw);
  if (!u) throw new HttpError(404, 'Channel stream URL is not configured', 'NO_STREAM_URL');
  return u;
}

async function loadChannelStream(channelId: number): Promise<{
  url: string;
  referer: string;
  origin: string;
  userAgent: string;
}> {
  const pool = getPool();
  if (!pool) {
    throw new HttpError(503, 'DATABASE_URL is not configured on the API service', 'NO_DATABASE');
  }
  await ensureChannelPlaybackHeaderColumns(pool);
  const res = await pool.query<{
    stream_url: string;
    enabled: boolean;
    referer: string;
    origin: string;
    user_agent: string;
  }>(
    `SELECT stream_url, enabled, referer, origin, user_agent FROM channels WHERE id = $1`,
    [channelId],
  );
  const row = res.rows[0];
  if (!row?.enabled) {
    throw new HttpError(404, 'Channel not found or disabled', 'CHANNEL_NOT_FOUND');
  }
  return {
    url: normalizeUpstreamUrl(row.stream_url),
    referer: String(row.referer ?? ''),
    origin: String(row.origin ?? ''),
    userAgent: String(row.user_agent ?? ''),
  };
}

function upstreamBaseForManifest(upstream: string): string {
  const idx = upstream.lastIndexOf('/');
  return idx > 0 ? upstream.slice(0, idx + 1) : `${upstream}/`;
}

function resolveRelayTarget(upstream: string, suffix: string): string {
  const clean = suffix.replace(/^\/+/, '');
  if (!clean || clean === 'manifest' || clean === 'master.mpd') {
    return upstream;
  }
  const base = upstreamBaseForManifest(upstream);
  try {
    return new URL(clean, base).toString();
  } catch {
    return `${base}${clean}`;
  }
}

function rewriteMpdForRelay(mpd: string, relayBase: string): string {
  const base = relayBase.endsWith('/') ? relayBase : `${relayBase}/`;
  return mpd.replace(
    /((?:initialization|media|sourceURL)=")(?!https?:\/\/)([^"]+)"/gi,
    (_m, prefix: string, rel: string) => `${prefix}${base}${rel.replace(/^\//, '')}"`,
  );
}

export function relayPlaybackUrl(apiOrigin: string, channelId: number, upstream: string): string | null {
  if (!isTokenizedCdnUrl(upstream)) return null;
  const origin = apiOrigin.replace(/\/$/, '');
  return `${origin}/api/v1/public/relay/${channelId}/manifest`;
}

export async function proxyRelayRequest(
  channelId: number,
  suffix: string,
  req: Request,
  res: Response,
): Promise<void> {
  const channel = await loadChannelStream(channelId);
  const upstream = channel.url;
  const target = resolveRelayTarget(upstream, suffix);
  const headers = withChannelRequestHeaders(playbackHeadersForStreamUrl(upstream), channel);
  const range = req.header('range');
  if (range) headers.Range = range;

  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), RELAY_TIMEOUT_MS);
  const pull = (requestHeaders: Record<string, string>) =>
    fetch(target, {
      method: 'GET',
      headers: requestHeaders,
      signal: controller.signal,
      redirect: 'follow',
    });

  try {
    let upstreamRes = await pull(headers);
    if (upstreamRes.status === 403) {
      await upstreamRes.arrayBuffer().catch(() => undefined);
      upstreamRes = await pull({ ...headers, 'User-Agent': BROWSER_UA });
    }

    res.status(upstreamRes.status);
    const contentType = upstreamRes.headers.get('content-type');
    if (contentType) res.setHeader('Content-Type', contentType);
    const acceptRanges = upstreamRes.headers.get('accept-ranges');
    if (acceptRanges) res.setHeader('Accept-Ranges', acceptRanges);
    const contentRange = upstreamRes.headers.get('content-range');
    if (contentRange) res.setHeader('Content-Range', contentRange);
    res.setHeader('Cache-Control', 'no-store');

    if (!upstreamRes.ok) {
      const errBody = await upstreamRes.text();
      logger.warn({ status: upstreamRes.status, target: target.slice(0, 96) }, 'Relay upstream error');
      res.send(errBody.slice(0, 2000));
      return;
    }

    const isMpd =
      target.toLowerCase().includes('.mpd') ||
      suffix === 'manifest' ||
      suffix === 'master.mpd' ||
      (contentType?.includes('dash+xml') ?? false);

    if (isMpd) {
      const mpd = await upstreamRes.text();
      const relayBase = `${req.protocol}://${req.get('host')}/api/v1/public/relay/${channelId}/`;
      res.send(rewriteMpdForRelay(mpd, relayBase));
      return;
    }

    if (!upstreamRes.body) {
      res.end();
      return;
    }
    const nodeStream = Readable.fromWeb(upstreamRes.body as import('node:stream/web').ReadableStream);
    nodeStream.on('error', (err) => {
      logger.warn({ err }, 'Relay upstream stream error');
      if (!res.writableEnded) res.destroy();
    });
    res.on('close', () => {
      if (!res.writableEnded) controller.abort();
    });
    await pipeline(nodeStream, res);
  } catch (err) {
    logger.error({ err }, 'Relay failed');
    if (!res.headersSent) {
      res.status(502).json({ ok: false, error: 'Relay failed' });
    } else if (!res.writableEnded) {
      res.destroy();
    }
  } finally {
    clearTimeout(timer);
  }
}
