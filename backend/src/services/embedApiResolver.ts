import { isEmbedApiPlayer, normalizeStreamUrl } from '../lib/streamUrl';
import { logger } from '../lib/logger';

/**
 * Resolves embed.php?app=<n>&key=<k> players (e.g. sokamax.live) via
 * player.php?app=&key=&api=1 → { mpdPath, licenseUrl, authXmlToken }.
 *
 * authXmlToken must be sent as HTTP header `nv-authorizations` on the Widevine
 * license request.
 */

export type EmbedApiResolved = {
  streamUrl: string;
  streamType: 'DASH' | 'HLS';
  licenseUrl: string;
  drmType: 'WIDEVINE' | null;
  headers: Record<string, string>;
};

export { isEmbedApiPlayer };

const PACKAGE_NAME =
  process.env.EMBED_PACKAGE_NAME || process.env.APP_PACKAGE_NAME || 'com.ayubu.supasoka';

const CACHE_TTL_MS = 60_000;
const cache = new Map<string, { value: EmbedApiResolved; expiresAt: number }>();

export async function resolveEmbedApi(playerUrl: string): Promise<EmbedApiResolved | null> {
  const url = normalizeStreamUrl(playerUrl);
  if (!isEmbedApiPlayer(url)) return null;

  const now = Date.now();
  const hit = cache.get(url);
  if (hit && hit.expiresAt > now) return hit.value;

  let parsed: URL;
  try {
    parsed = new URL(url);
  } catch {
    return null;
  }

  const origin = `${parsed.protocol}//${parsed.host}`;
  const app = parsed.searchParams.get('app')!.trim();
  const key = parsed.searchParams.get('key')!.trim();
  const apiUrl = `${origin}/player.php?app=${encodeURIComponent(app)}&key=${encodeURIComponent(key)}&api=1`;

  const hdrs: Record<string, string> = {
    'User-Agent':
      'Mozilla/5.0 (Linux; Android 11; Pixel 5) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/90.0.4430.91 Mobile Safari/537.36',
    Accept: 'application/json',
    'X-Requested-With': PACKAGE_NAME,
    Referer: `${origin}/`,
  };

  logger.info({ playerUrl: url.slice(0, 96) }, 'Resolving PHP embed API player');

  let data: Record<string, unknown> | null = null;
  let status = 0;
  try {
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), 15_000);
    const resp = await fetch(apiUrl, { headers: hdrs, redirect: 'follow', signal: controller.signal });
    clearTimeout(timer);
    status = resp.status;
    if (resp.status === 200) {
      data = (await resp.json()) as Record<string, unknown>;
    } else {
      try {
        data = (await resp.json()) as Record<string, unknown>;
      } catch {
        data = null;
      }
    }
  } catch (e) {
    logger.error({ err: e }, 'Embed API resolver failed');
    return null;
  }

  const mpdPath = String(data?.mpdPath ?? '').trim();
  if (!data || data.success !== true || !mpdPath) {
    const err = String(data?.error ?? data?.message ?? '').slice(0, 120);
    logger.error(
      { status, err },
      'Embed API resolver: no stream in response (upstream may be rate-limiting)',
    );
    return null;
  }

  const licenseUrl = String(data.licenseUrl ?? '').trim();
  const authXmlToken = String(data.authXmlToken ?? '').trim();
  const headers: Record<string, string> = {
    'User-Agent': 'ExoPlayer',
    Referer: `${origin}/`,
  };
  if (authXmlToken) {
    headers['nv-authorizations'] = authXmlToken;
  }

  const resolved: EmbedApiResolved = {
    streamUrl: mpdPath,
    streamType: mpdPath.toLowerCase().includes('.m3u8') ? 'HLS' : 'DASH',
    licenseUrl,
    drmType: licenseUrl ? 'WIDEVINE' : null,
    headers,
  };
  cache.set(url, { value: resolved, expiresAt: now + CACHE_TTL_MS });
  logger.info({ streamUrl: mpdPath.slice(0, 96) }, '✅ Embed API resolved');
  return resolved;
}
