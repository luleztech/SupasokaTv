import { randomUUID } from 'crypto';
import type { Request, Response } from 'express';
import { env } from '../config/env';
import { logger } from '../lib/logger';

type LicenseSession = {
  licenseUrl: string;
  drmHeaders: Record<string, string>;
  expiresAt: number;
};

const SESSION_TTL_MS = 15 * 60_000;
const sessions = new Map<string, LicenseSession>();

function pruneExpired(now = Date.now()): void {
  for (const [token, s] of sessions) {
    if (s.expiresAt <= now) sessions.delete(token);
  }
}

/** Store Nagra license URL + nv-authorizations server-side; return HTTPS relay URL. */
export function createLicenseRelay(
  licenseUrl: string,
  drmHeaders: Record<string, string>,
): string {
  pruneExpired();
  const token = randomUUID().replace(/-/g, '');
  sessions.set(token, {
    licenseUrl,
    drmHeaders: { ...drmHeaders },
    expiresAt: Date.now() + SESSION_TTL_MS,
  });
  const base = env.publicBaseUrl.replace(/\/$/, '');
  // Must be https — http POST redirects drop the body; Android refuses cleartext.
  return `${base}/api/v1/public/relay/license/${token}`;
}

export async function proxyLicenseRequest(
  token: string,
  req: Request,
  res: Response,
): Promise<void> {
  pruneExpired();
  const session = sessions.get(token);
  if (!session) {
    res.status(404).json({ ok: false, error: 'Session not found' });
    return;
  }
  if (session.expiresAt < Date.now()) {
    sessions.delete(token);
    res.status(401).json({ ok: false, error: 'Session expired' });
    return;
  }

  const headers: Record<string, string> = {
    'Content-Type': 'application/octet-stream',
  };
  for (const [k, v] of Object.entries(session.drmHeaders)) {
    if (v) headers[k] = v;
  }

  logger.info({ token: token.slice(0, 8) }, 'RELAY LICENSE | drm=widevine');

  const body = Buffer.isBuffer(req.body)
    ? req.body
    : Buffer.from(typeof req.body === 'string' ? req.body : '');

  try {
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), 15_000);
    const upstream = await fetch(session.licenseUrl, {
      method: 'POST',
      headers,
      body,
      signal: controller.signal,
    });
    clearTimeout(timer);
    const buf = Buffer.from(await upstream.arrayBuffer());
    if (upstream.status >= 400) {
      logger.warn(
        { status: upstream.status, body: buf.subarray(0, 300).toString('utf8') },
        'License relay upstream error',
      );
    }
    res.status(upstream.status);
    res.setHeader('Content-Type', 'application/octet-stream');
    res.setHeader('Access-Control-Allow-Origin', '*');
    res.setHeader('Access-Control-Expose-Headers', '*');
    res.send(buf);
  } catch (e) {
    logger.error({ err: e }, 'License relay failed');
    res.status(502).json({ ok: false, error: 'License relay failed' });
  }
}

export function handleLicenseRelayOptions(_req: Request, res: Response): void {
  res.setHeader('Access-Control-Allow-Origin', '*');
  res.setHeader('Access-Control-Allow-Headers', '*');
  res.setHeader('Access-Control-Allow-Methods', 'POST, OPTIONS');
  res.status(204).end();
}
