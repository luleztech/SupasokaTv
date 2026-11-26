import { logger } from '../lib/logger';
import { classifyStreamUrl, normalizeStreamUrl, type StreamClass } from '../lib/streamUrl';
import {
  BROWSER_UA,
  clearKeyFromRecord,
  isBlockedGatewayBody,
  packageCandidates,
  type ResolvedMedia,
} from '../lib/universalPlayback';
import { resolveEmbedApiDetailed, type EmbedApiResolved } from './embedApiResolver';

export type ResolveOutcome =
  | { kind: 'passthrough' }
  | { kind: 'resolved'; media: ResolvedMedia }
  | { kind: 'unresolved'; transient: boolean };

const SUCCESS_TTL_MS = 120_000;
const FAILURE_TTL_MS = 12_000;

type GatewayCache =
  | { kind: 'resolved'; media: ResolvedMedia; expiresAt: number }
  | { kind: 'passthrough'; expiresAt: number };

const gatewayCache = new Map<string, GatewayCache>();
const inflight = new Map<string, Promise<ResolveOutcome>>();

function fromEmbed(value: EmbedApiResolved): ResolvedMedia {
  const clearKey = value.clearKey.trim();
  const drm = clearKey ? 'clearkey' : value.drmType === 'WIDEVINE' ? 'widevine' : 'none';
  const licenseHeaders: Record<string, string> = {};
  const auth = value.headers['nv-authorizations'];
  if (auth) licenseHeaders['nv-authorizations'] = auth;
  const mediaHeaders: Record<string, string> = {};
  for (const [name, header] of Object.entries(value.headers)) {
    if (!header || name.toLowerCase() === 'nv-authorizations') continue;
    mediaHeaders[name] = header;
  }
  return {
    streamUrl: value.streamUrl,
    drm,
    clearKey,
    licenseUrl: drm === 'widevine' ? value.licenseUrl : '',
    licenseHeaders,
    mediaHeaders,
    rewrite: 'none',
  };
}

function mediaFromFields(
  data: Record<string, unknown>,
  pageUrl: string,
): ResolvedMedia | null {
  const streamUrl = String(
    data.mpdPath ?? data.stream_url ?? data.streamUrl ?? data.url ?? data.playbackUrl ?? '',
  ).trim();
  if (!/^https?:\/\//i.test(streamUrl)) return null;
  const clearKey = clearKeyFromRecord(data);
  const licenseUrl = String(data.licenseUrl ?? data.license_url ?? '').trim();
  let origin = '';
  try {
    const parsed = new URL(pageUrl);
    origin = `${parsed.protocol}//${parsed.host}/`;
  } catch {
    origin = '';
  }
  const drm = clearKey ? 'clearkey' : licenseUrl ? 'widevine' : 'none';
  return {
    streamUrl,
    drm,
    clearKey,
    licenseUrl: drm === 'widevine' ? licenseUrl : '',
    licenseHeaders: {},
    mediaHeaders: origin ? { 'User-Agent': 'ExoPlayer', Referer: origin } : { 'User-Agent': 'ExoPlayer' },
    rewrite: 'none',
  };
}

function parseJsonMedia(text: string, pageUrl: string): ResolvedMedia | null {
  try {
    const data = JSON.parse(text) as Record<string, unknown>;
    if (!data || typeof data !== 'object') return null;
    return mediaFromFields(data, pageUrl);
  } catch {
    return null;
  }
}

function parseBootstrap(text: string, pageUrl: string): ResolvedMedia | null {
  const match = /window\.__PLAYBACK_BOOTSTRAP__\s*=\s*(\{[\s\S]*?\})\s*;/.exec(text);
  if (!match?.[1]) return null;
  return parseJsonMedia(match[1], pageUrl);
}

function parseStreamAssignment(text: string, pageUrl: string): ResolvedMedia | null {
  const match = /(?:var|let|const)\s+streamUrl\s*=\s*["'](https?:\/\/[^"']+)["']/.exec(text);
  const streamUrl = match?.[1]?.trim() ?? '';
  if (!streamUrl) return null;
  return mediaFromFields({ streamUrl }, pageUrl);
}

function extractApiUrl(text: string, pageUrl: string): string | null {
  const match = /window\.__API_URL__\s*=\s*["']([^"']+)["']/.exec(text);
  const raw = match?.[1]?.trim() ?? '';
  if (!raw) return null;
  try {
    return new URL(raw, pageUrl).toString();
  } catch {
    return null;
  }
}

function playlistMedia(pageUrl: string): ResolvedMedia {
  let origin = '';
  try {
    const parsed = new URL(pageUrl);
    origin = `${parsed.protocol}//${parsed.host}/`;
  } catch {
    origin = '';
  }
  return {
    streamUrl: pageUrl,
    drm: 'none',
    clearKey: '',
    licenseUrl: '',
    licenseHeaders: {},
    mediaHeaders: origin ? { 'User-Agent': 'ExoPlayer', Referer: origin } : { 'User-Agent': 'ExoPlayer' },
    rewrite: 'm3u8',
  };
}

async function fetchText(
  url: string,
  pkg: string,
): Promise<{ status: number; text: string } | { error: true }> {
  let referer = url;
  try {
    const parsed = new URL(url);
    referer = `${parsed.protocol}//${parsed.host}/`;
  } catch {
    referer = url;
  }
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), 6_000);
  try {
    const resp = await fetch(url, {
      headers: {
        'User-Agent': BROWSER_UA,
        Accept: 'application/json,text/html,application/vnd.apple.mpegurl,*/*',
        'X-Requested-With': pkg,
        Referer: referer,
      },
      redirect: 'follow',
      signal: controller.signal,
    });
    const text = await resp.text();
    return { status: resp.status, text };
  } catch (err) {
    logger.error({ err }, 'Gateway resolver failed');
    return { error: true };
  } finally {
    clearTimeout(timer);
  }
}

function parseDocument(text: string, pageUrl: string, streamClass: StreamClass): ResolvedMedia | null {
  const json = parseJsonMedia(text, pageUrl);
  if (json) return json;
  const bootstrap = parseBootstrap(text, pageUrl);
  if (bootstrap) return bootstrap;
  const assigned = parseStreamAssignment(text, pageUrl);
  if (assigned) return assigned;
  if (streamClass === 'stream-php' && text.trim().startsWith('#EXTM3U')) return playlistMedia(pageUrl);
  return null;
}

async function resolveGatewayPage(url: string, streamClass: StreamClass): Promise<ResolveOutcome> {
  for (const pkg of packageCandidates()) {
    const fetched = await fetchText(url, pkg);
    if ('error' in fetched) break;
    if (fetched.status === 429 || fetched.status >= 500) break;
    if (isBlockedGatewayBody(fetched.text)) continue;
    const parsed = parseDocument(fetched.text, url, streamClass);
    if (parsed) return finishGateway(url, { kind: 'resolved', media: parsed });
    const apiUrl = extractApiUrl(fetched.text, url);
    if (!apiUrl) continue;
    const api = await fetchText(apiUrl, pkg);
    if ('error' in api || api.status >= 500) break;
    const fromApi = parseDocument(api.text, apiUrl, streamClass);
    if (fromApi) return finishGateway(url, { kind: 'resolved', media: fromApi });
    if (apiUrl.includes('/v1/')) {
      const v2 = apiUrl.replace('/v1/', '/v2/');
      const retry = await fetchText(v2, pkg);
      if (!('error' in retry) && retry.status < 500) {
        const fromV2 = parseDocument(retry.text, v2, streamClass);
        if (fromV2?.clearKey) return finishGateway(url, { kind: 'resolved', media: fromV2 });
      }
    }
  }
  // A gateway we could not read keeps its stored URL, so the current app can
  // still open it. embed.php is the exception: that one fails closed upstream.
  return finishGateway(url, { kind: 'passthrough' });
}

function finishGateway(url: string, outcome: ResolveOutcome): ResolveOutcome {
  if (outcome.kind === 'resolved') {
    gatewayCache.set(url, { kind: 'resolved', media: outcome.media, expiresAt: Date.now() + SUCCESS_TTL_MS });
  } else if (outcome.kind === 'passthrough') {
    gatewayCache.set(url, { kind: 'passthrough', expiresAt: Date.now() + FAILURE_TTL_MS });
  }
  return outcome;
}

async function resolveUncached(url: string): Promise<ResolveOutcome> {
  const streamClass = classifyStreamUrl(url);
  if (streamClass === 'direct') return { kind: 'passthrough' };
  if (streamClass === 'embed-api') {
    const result = await resolveEmbedApiDetailed(url);
    if (!result.ok) return { kind: 'unresolved', transient: result.transient };
    return { kind: 'resolved', media: fromEmbed(result.value) };
  }
  return resolveGatewayPage(url, streamClass);
}

/** Classify and resolve a stored channel URL. Direct media is not fetched. */
export async function resolveUniversal(rawUrl: string): Promise<ResolveOutcome> {
  const url = normalizeStreamUrl(rawUrl);
  if (!url) return { kind: 'passthrough' };
  if (classifyStreamUrl(url) === 'direct') return { kind: 'passthrough' };

  const now = Date.now();
  const cached = gatewayCache.get(url);
  if (cached && cached.expiresAt > now) {
    return cached.kind === 'resolved'
      ? { kind: 'resolved', media: cached.media }
      : { kind: 'passthrough' };
  }

  const pending = inflight.get(url);
  if (pending) return pending;
  const job = resolveUncached(url).finally(() => {
    inflight.delete(url);
  });
  inflight.set(url, job);
  return job;
}
