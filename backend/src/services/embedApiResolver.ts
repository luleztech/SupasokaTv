import { logger } from '../lib/logger';
import { isEmbedApiPlayer, normalizeStreamUrl } from '../lib/streamUrl';
import {
  BROWSER_UA,
  clearKeyFromRecord,
  isBlockedGatewayBody,
  packageCandidates,
} from '../lib/universalPlayback';

/**
 * Resolves embed.php?app=<n>&key=<k> players (e.g. sokamax.live) via
 * player.php?app=&key=&api=1 → { mpdPath, licenseUrl, authXmlToken, clear_key }.
 *
 * The gateway is warmed with X-Requested-With set to a known player package
 * (com.washatv first). That header is never forwarded to the phone.
 * authXmlToken is kept for the Widevine license relay only.
 */

export type EmbedApiResolved = {
  streamUrl: string;
  streamType: 'DASH' | 'HLS';
  licenseUrl: string;
  drmType: 'WIDEVINE' | 'CLEARKEY' | null;
  clearKey: string;
  headers: Record<string, string>;
};

export type EmbedResolveResult =
  | { ok: true; value: EmbedApiResolved }
  | { ok: false; transient: boolean };

export { isEmbedApiPlayer };

const SUCCESS_TTL_MS = 120_000;
const FAILURE_TTL_MS = 12_000;

type CacheEntry = { result: EmbedResolveResult; expiresAt: number };

const cache = new Map<string, CacheEntry>();
const inflight = new Map<string, Promise<EmbedResolveResult>>();

function readSetCookie(headers: Headers): string {
  const extended = headers as Headers & { getSetCookie?: () => string[] };
  const lines = extended.getSetCookie?.() ?? [];
  const source = lines.length > 0 ? lines : (headers.get('set-cookie') ?? '').split(/,(?=[^;]+?=)/);
  return source
    .map((line) => line.split(';')[0]?.trim() ?? '')
    .filter(Boolean)
    .join('; ');
}

async function fetchGateway(
  url: string,
  headers: Record<string, string>,
): Promise<{ status: number; text: string; cookie: string } | { error: true }> {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), 15_000);
  try {
    const resp = await fetch(url, { headers, redirect: 'follow', signal: controller.signal });
    const text = await resp.text();
    return { status: resp.status, text, cookie: readSetCookie(resp.headers) };
  } catch (err) {
    logger.error({ err }, 'Embed API resolver failed');
    return { error: true };
  } finally {
    clearTimeout(timer);
  }
}

function fromPlayerJson(
  data: Record<string, unknown>,
  origin: string,
): EmbedApiResolved | null {
  const mpdPath = String(data.mpdPath ?? data.stream_url ?? data.streamUrl ?? '').trim();
  if (data.success !== true || !mpdPath) return null;
  const licenseUrl = String(data.licenseUrl ?? '').trim();
  const authXmlToken = String(data.authXmlToken ?? '').trim();
  const clearKey = clearKeyFromRecord(data);
  const headers: Record<string, string> = {
    'User-Agent': 'ExoPlayer',
    Referer: `${origin}/`,
  };
  if (!clearKey && authXmlToken) headers['nv-authorizations'] = authXmlToken;
  const drmType = clearKey ? 'CLEARKEY' : licenseUrl ? 'WIDEVINE' : null;
  return {
    streamUrl: mpdPath,
    streamType: mpdPath.toLowerCase().includes('.m3u8') ? 'HLS' : 'DASH',
    licenseUrl: clearKey ? '' : licenseUrl,
    drmType,
    clearKey,
    headers,
  };
}

async function attemptPackage(
  playerUrl: string,
  apiUrl: string,
  origin: string,
  pkg: string,
): Promise<'blocked' | 'transient' | 'miss' | EmbedApiResolved> {
  const headers: Record<string, string> = {
    'User-Agent': BROWSER_UA,
    Accept: 'application/json,text/html,*/*',
    'X-Requested-With': pkg,
    Referer: `${origin}/`,
  };
  let fetched = await fetchGateway(apiUrl, headers);
  if ('error' in fetched) return 'transient';
  if (fetched.status === 429 || fetched.status === 502 || fetched.status === 503 || fetched.status === 504) {
    return 'transient';
  }
  if (isBlockedGatewayBody(fetched.text)) {
    const warmed = await fetchGateway(playerUrl, headers);
    if ('error' in warmed) return 'transient';
    if (isBlockedGatewayBody(warmed.text) && !warmed.cookie) return 'blocked';
    if (warmed.cookie) headers.Cookie = warmed.cookie;
    fetched = await fetchGateway(apiUrl, headers);
    if ('error' in fetched) return 'transient';
    if (isBlockedGatewayBody(fetched.text)) return 'blocked';
  }
  if (fetched.status !== 200) return 'miss';
  try {
    const data = JSON.parse(fetched.text) as Record<string, unknown>;
    return fromPlayerJson(data, origin) ?? 'miss';
  } catch {
    if (isBlockedGatewayBody(fetched.text)) return 'blocked';
    return 'miss';
  }
}

async function resolveEmbedApiUncached(playerUrl: string): Promise<EmbedResolveResult> {
  let parsed: URL;
  try {
    parsed = new URL(playerUrl);
  } catch {
    return { ok: false, transient: false };
  }
  const origin = `${parsed.protocol}//${parsed.host}`;
  const app = parsed.searchParams.get('app')?.trim() ?? '';
  const key = parsed.searchParams.get('key')?.trim() ?? '';
  if (!app || !key) return { ok: false, transient: false };
  const apiUrl = `${origin}/player.php?app=${encodeURIComponent(app)}&key=${encodeURIComponent(key)}&api=1`;

  logger.info({ playerUrl: playerUrl.slice(0, 96) }, 'Resolving PHP embed API player');

  let sawTransient = false;
  let networkFailures = 0;
  for (const pkg of packageCandidates()) {
    const attempt = await attemptPackage(playerUrl, apiUrl, origin, pkg);
    if (attempt === 'transient') {
      sawTransient = true;
      networkFailures += 1;
      if (networkFailures >= 2) break;
      continue;
    }
    if (attempt === 'blocked' || attempt === 'miss') continue;
    cache.set(playerUrl, { result: { ok: true, value: attempt }, expiresAt: Date.now() + SUCCESS_TTL_MS });
    logger.info({ streamUrl: attempt.streamUrl.slice(0, 96), pkg, drm: attempt.drmType }, 'Embed API resolved');
    return { ok: true, value: attempt };
  }

  const result: EmbedResolveResult = { ok: false, transient: sawTransient };
  cache.set(playerUrl, { result, expiresAt: Date.now() + FAILURE_TTL_MS });
  logger.error({ transient: sawTransient }, 'Embed API resolver: no stream in response');
  return result;
}

export async function resolveEmbedApiDetailed(playerUrl: string): Promise<EmbedResolveResult> {
  const url = normalizeStreamUrl(playerUrl);
  if (!isEmbedApiPlayer(url)) return { ok: false, transient: false };

  const now = Date.now();
  const hit = cache.get(url);
  if (hit && hit.expiresAt > now) return hit.result;

  const pending = inflight.get(url);
  if (pending) return pending;

  const job = resolveEmbedApiUncached(url).finally(() => {
    inflight.delete(url);
  });
  inflight.set(url, job);
  return job;
}

export async function resolveEmbedApi(playerUrl: string): Promise<EmbedApiResolved | null> {
  const result = await resolveEmbedApiDetailed(playerUrl);
  return result.ok ? result.value : null;
}
