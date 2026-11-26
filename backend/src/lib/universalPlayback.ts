/** ClearKey scheme the phone already understands. Widevine/PlayReady stay off this manifest. */
export const CLEARKEY_SCHEME = 'urn:uuid:1077efec-c0b2-4d02-ace3-3c1e52e2fb4b';

const STRIP_ON_CLEARKEY = [
  'edef8ba9-79d6-4ace-a3c8-27dcd51d21ed',
  '9a04f079-9840-4286-ab92-e65be0885f95',
  'widevine',
  'playready',
  'wiseplay',
];

const STRIP_ON_WIDEVINE = ['9a04f079-9840-4286-ab92-e65be0885f95', 'playready', 'wiseplay'];

export const BROWSER_UA =
  'Mozilla/5.0 (Linux; Android 11; Pixel 5) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/90.0.4430.91 Mobile Safari/537.36';

export type ResolvedMedia = {
  streamUrl: string;
  drm: 'none' | 'clearkey' | 'widevine';
  clearKey: string;
  licenseUrl: string;
  licenseHeaders: Record<string, string>;
  /** Headers for the CDN media. Secrets (nv-authorizations, package) are not included. */
  mediaHeaders: Record<string, string>;
  /** Manifest needs a server rewrite. Segments stay on the CDN. */
  rewrite: 'none' | 'mpd' | 'm3u8';
};

export type PresentedPlayback = {
  streamUrl: string;
  upstreamUrl: string;
  drm: string;
  clearKeyKidKey: string;
  playbackHeaders: Record<string, string>;
  licenseRelay: { licenseUrl: string; headers: Record<string, string> } | null;
};

function intEnv(name: string, fallback: number): number {
  const n = Number.parseInt(process.env[name] ?? '', 10);
  return Number.isFinite(n) && n >= 144 && n <= 2160 ? n : fallback;
}

export function packageCandidatesFrom(primaryRaw: string, fallbacksRaw: string): string[] {
  const primary = primaryRaw.trim() || 'com.washatv';
  const fallbacks = fallbacksRaw
    .split(',')
    .map((s) => s.trim())
    .filter(Boolean);
  const out: string[] = [];
  for (const name of [primary, ...fallbacks]) {
    if (!out.includes(name)) out.push(name);
  }
  return out;
}

/**
 * Packages tried against embed/gateway hosts.
 * The package that already works for this app is first, so a washa outage
 * cannot stall channels that play today. com.washatv is next, for gateways
 * that answer "App Haijatambuliwa" to the real app id.
 * Set EMBED_PACKAGE_NAME to force a different first package.
 */
export function packageCandidates(): string[] {
  const configured = (process.env.EMBED_PACKAGE_NAME || '').trim();
  if (configured) {
    return packageCandidatesFrom(
      configured,
      process.env.EMBED_PACKAGE_FALLBACKS || 'com.washatv,com.nurhd.tv,com.ayubu.supasoka',
    );
  }
  return packageCandidatesFrom('com.ayubu.supasoka', 'com.washatv,com.nurhd.tv');
}

export function playerPolicy(): {
  appPackageHeader: string;
  clearKeyMaxHeight: number;
  widevineMaxHeight: number;
  segmentProxy: false;
} {
  return {
    appPackageHeader: (process.env.EMBED_PACKAGE_NAME || '').trim() || 'com.washatv',
    clearKeyMaxHeight: intEnv('CLEARKEY_MAX_HEIGHT', 720),
    widevineMaxHeight: intEnv('WIDEVINE_MAX_HEIGHT', 480),
    segmentProxy: false,
  };
}

export function isBlockedGatewayBody(body: string): boolean {
  return /app haijatambuliwa/i.test(body);
}

export function normalizeClearKey(raw: unknown): string {
  if (typeof raw === 'string') return raw.trim();
  if (Array.isArray(raw)) {
    return raw.map((item) => normalizeClearKey(item)).filter(Boolean).join(';');
  }
  if (!raw || typeof raw !== 'object') return '';
  const record = raw as Record<string, unknown>;
  const kid = record.kid ?? record.kidHex ?? record.keyId;
  const key = record.key ?? record.keyHex ?? record.k;
  if (typeof kid === 'string' && typeof key === 'string' && kid.trim() && key.trim()) {
    return `${kid.trim()}:${key.trim()}`;
  }
  const parts: string[] = [];
  for (const [name, value] of Object.entries(record)) {
    if (typeof value === 'string' && /^[0-9a-f]+$/i.test(name) && value.trim()) {
      parts.push(`${name}:${value.trim()}`);
    }
  }
  return parts.join(';');
}

export function clearKeyFromRecord(data: Record<string, unknown>): string {
  for (const name of ['clear_key', 'clearKey', 'drmClearKey', 'clearkey', 'keys']) {
    const value = normalizeClearKey(data[name]);
    if (value) return value;
  }
  return '';
}

export function looksLikeDash(url: string): boolean {
  const lower = url.toLowerCase();
  if (lower.includes('.m3u8')) return false;
  return lower.includes('.mpd') || lower.includes('manifest.php');
}

export function manifestDirectory(url: string): string {
  const parsed = new URL(url);
  const path = parsed.pathname.endsWith('/')
    ? parsed.pathname
    : parsed.pathname.replace(/[^/]*$/, '');
  return `${parsed.origin}${path}`;
}

export function absolutizeUrl(ref: string, base: string): string {
  const value = ref.trim();
  if (!value || /^https?:\/\//i.test(value) || value.startsWith('data:')) return value;
  try {
    return new URL(value, base).toString();
  } catch {
    return value;
  }
}

function attrHeight(fragment: string): number | null {
  const match = /\bheight="(\d+)"/i.exec(fragment);
  if (!match?.[1]) return null;
  const height = Number.parseInt(match[1], 10);
  return Number.isFinite(height) ? height : null;
}

function capRepresentations(inner: string, maxHeight: number): string {
  const paired = inner.replace(
    /<Representation\b([^>]*)>([\s\S]*?)<\/Representation>/gi,
    (full, attrs: string) => {
      const height = attrHeight(attrs) ?? attrHeight(full);
      if (height != null && height > maxHeight) return '';
      return full;
    },
  );
  return paired.replace(/<Representation\b([^>]*?)\/>/gi, (full, attrs: string) => {
    const height = attrHeight(attrs);
    if (height != null && height > maxHeight) return '';
    return full;
  });
}

/** Drop video rungs above [maxHeight]. If that would leave no video, keep the original. */
export function capMpdVideoHeight(mpd: string, maxHeight: number): string {
  const capped = mpd.replace(
    /<AdaptationSet\b([^>]*)>([\s\S]*?)<\/AdaptationSet>/gi,
    (full, attrs: string, inner: string) => {
      const setHeight = attrHeight(attrs);
      if (setHeight != null && setHeight > maxHeight) return '';
      const nextInner = capRepresentations(inner, maxHeight);
      const hadReps = /<Representation\b/i.test(inner);
      const hasReps = /<Representation\b/i.test(nextInner);
      if (hadReps && !hasReps) return '';
      return `<AdaptationSet${attrs}>${nextInner}</AdaptationSet>`;
    },
  );
  if (/<Representation\b/i.test(mpd) && !/<Representation\b/i.test(capped)) return mpd;
  return capped;
}

function stripContentProtection(mpd: string, markers: string[]): string {
  const drop = (attrs: string) => markers.some((marker) => attrs.toLowerCase().includes(marker));
  const paired = mpd.replace(
    /<ContentProtection\b([^>]*)>([\s\S]*?)<\/ContentProtection>/gi,
    (full, attrs: string) => (drop(attrs) ? '' : full),
  );
  return paired.replace(/<ContentProtection\b([^>]*?)\/>/gi, (full, attrs: string) =>
    drop(attrs) ? '' : full,
  );
}

function ensureClearKeyProtection(mpd: string): string {
  if (mpd.toLowerCase().includes(CLEARKEY_SCHEME)) return mpd;
  const tag = `<ContentProtection schemeIdUri="${CLEARKEY_SCHEME}" value="ClearKey1.0"/>`;
  if (/<Period\b[^>]*>/i.test(mpd)) {
    return mpd.replace(/<Period\b[^>]*>/i, (open) => `${open}${tag}`);
  }
  return mpd.replace(/<MPD\b[^>]*>/i, (open) => `${open}${tag}`);
}

function ensureCdnBaseUrl(mpd: string, manifestUrl: string): string {
  if (/<BaseURL>\s*https?:\/\//i.test(mpd)) return mpd;
  const dir = manifestDirectory(manifestUrl);
  const tag = `<BaseURL>${dir}</BaseURL>`;
  if (/<Period\b[^>]*>/i.test(mpd)) {
    return mpd.replace(/<Period\b[^>]*>/i, (open) => `${open}${tag}`);
  }
  return mpd.replace(/<MPD\b[^>]*>/i, (open) => `${open}${tag}`);
}

function absolutizeManifestRefs(mpd: string, manifestUrl: string): string {
  const withBase = mpd.replace(/<BaseURL>\s*([^<]+?)\s*<\/BaseURL>/gi, (full, ref: string) => {
    const value = ref.trim();
    if (/^https?:\/\//i.test(value)) return full;
    return `<BaseURL>${absolutizeUrl(value, manifestUrl)}</BaseURL>`;
  });
  return withBase.replace(
    /\b(initialization|media|sourceURL)="([^"]+)"/gi,
    (full, name: string, ref: string) => {
      if (/^https?:\/\//i.test(ref) || ref.includes('$')) return full;
      return `${name}="${absolutizeUrl(ref, manifestUrl)}"`;
    },
  );
}

/**
 * Rewrite a DASH manifest for the phone.
 * Segment URLs stay on the CDN (absolute, or relative to a CDN BaseURL).
 * They are not pointed at this API.
 */
export function rewriteMpdForPhone(
  mpd: string,
  upstreamUrl: string,
  mode: 'clearkey' | 'widevine' | 'none',
): string {
  const policy = playerPolicy();
  const maxHeight = mode === 'clearkey' ? policy.clearKeyMaxHeight : mode === 'widevine' ? policy.widevineMaxHeight : null;
  let next = maxHeight == null ? mpd : capMpdVideoHeight(mpd, maxHeight);
  next = ensureCdnBaseUrl(next, upstreamUrl);
  next = absolutizeManifestRefs(next, upstreamUrl);
  if (mode === 'clearkey') {
    next = stripContentProtection(next, STRIP_ON_CLEARKEY);
    next = ensureClearKeyProtection(next);
  } else if (mode === 'widevine') {
    next = stripContentProtection(next, STRIP_ON_WIDEVINE);
  }
  return next;
}

/** Rewrite an HLS playlist so relative URIs point at the CDN, not this API. */
export function rewriteHlsForPhone(playlist: string, upstreamUrl: string): string {
  return playlist
    .split(/\r?\n/)
    .map((line) => {
      const trimmed = line.trim();
      if (!trimmed) return line;
      if (trimmed.startsWith('#')) {
        return line.replace(/URI="([^"]+)"/gi, (_match, uri: string) => {
          return `URI="${absolutizeUrl(uri, upstreamUrl)}"`;
        });
      }
      return absolutizeUrl(trimmed, upstreamUrl);
    })
    .join('\n');
}

export function stripAppFacingSecrets(headers: Record<string, string>): Record<string, string> {
  const out: Record<string, string> = {};
  for (const [name, value] of Object.entries(headers)) {
    if (!value) continue;
    const key = name.toLowerCase();
    if (key === 'nv-authorizations' || key === 'x-requested-with' || key === 'cookie') continue;
    out[name] = value;
  }
  return out;
}

export function ourPlayUrl(apiOrigin: string, channelId: number, ext: 'mpd' | 'm3u8', cacheBust: boolean): string {
  const origin = apiOrigin.replace(/\/$/, '');
  const url = `${origin}/api/v1/public/channels/${channelId}/play.${ext}`;
  return cacheBust ? `${url}?ck=1` : url;
}

function mediaRewrite(
  upstream: string,
  drm: ResolvedMedia['drm'],
  requested: ResolvedMedia['rewrite'],
  tokenized: boolean,
): ResolvedMedia['rewrite'] {
  if (requested === 'm3u8') return 'm3u8';
  if (tokenized) return 'none';
  if (drm === 'clearkey' && looksLikeDash(upstream)) return 'mpd';
  return requested === 'mpd' ? 'mpd' : 'none';
}

/**
 * What the installed app should open.
 * Direct CDN URLs stay direct. ClearKey DASH is a manifest on this API so the
 * MPD can be rewritten, while segments remain on the CDN.
 * [baseHeaders] is the CDN header set; secrets are stripped here.
 */
export function presentResolvedMedia(args: {
  channelId: number;
  apiOrigin: string;
  media: ResolvedMedia;
  baseHeaders: Record<string, string>;
  tokenized: boolean;
}): PresentedPlayback {
  const upstream = args.media.streamUrl.trim();
  const clearKey = args.media.clearKey.trim();
  const drm: ResolvedMedia['drm'] = clearKey ? 'clearkey' : args.media.drm === 'widevine' ? 'widevine' : 'none';
  const rewrite = mediaRewrite(upstream, drm, args.media.rewrite, args.tokenized);
  const streamUrl =
    rewrite === 'mpd'
      ? ourPlayUrl(args.apiOrigin, args.channelId, 'mpd', drm === 'clearkey')
      : rewrite === 'm3u8'
        ? ourPlayUrl(args.apiOrigin, args.channelId, 'm3u8', false)
        : upstream;

  const playbackHeaders = stripAppFacingSecrets({
    ...args.baseHeaders,
    ...args.media.mediaHeaders,
  });

  const licenseRelay =
    drm === 'widevine' && args.media.licenseUrl.trim()
      ? { licenseUrl: args.media.licenseUrl.trim(), headers: { ...args.media.licenseHeaders } }
      : null;

  return {
    streamUrl,
    upstreamUrl: upstream,
    drm,
    clearKeyKidKey: drm === 'clearkey' ? clearKey : '',
    playbackHeaders,
    licenseRelay,
  };
}

export function drmTypeLabel(drm: string): string {
  const value = drm.trim().toLowerCase();
  if (value === 'clearkey') return 'CLEARKEY';
  if (value.startsWith('widevine')) return 'WIDEVINE';
  return 'NONE';
}

export function sessionAliases(session: {
  streamUrl: string;
  drm: string;
  clearKeyKidKey: string;
  playbackHeaders: Record<string, string>;
}): {
  url: string;
  stream_url: string;
  drmType: string;
  drmClearKey: string;
  headers: Record<string, string>;
  playerPolicy: ReturnType<typeof playerPolicy>;
} {
  return {
    url: session.streamUrl,
    stream_url: session.streamUrl,
    drmType: drmTypeLabel(session.drm),
    drmClearKey: session.clearKeyKidKey,
    headers: session.playbackHeaders,
    playerPolicy: playerPolicy(),
  };
}
