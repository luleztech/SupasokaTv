import { createHash } from 'node:crypto';
import type { Request } from 'express';
import { getPool } from '../db/pool';

/**
 * One account = one device.
 *
 * The app creates a random secret the first time it runs and sends it in the
 * `X-Supasoka-Device` header. The server stores only a SHA-256 of it on the account the
 * first time the account is used (or restored). From then on, only the device that holds
 * that secret is treated as the owner: anyone else who knows the `User-xxxxx` id, the typed
 * name or the phone number gets no premium from it.
 *
 * Accounts that existed before this feature have no bound device yet. They are bound by the
 * first request that carries a token (grandfathered), so nobody who already paid is locked out.
 */

export const DEVICE_HEADER = 'x-supasoka-device';

const deviceTokenRe = /^[A-Za-z0-9_-]{24,128}$/;

export type DeviceState =
  /** Token matches the bound device. */
  | 'ok'
  /** Account had no device; this request bound it (first claim). */
  | 'bound'
  /** Account has no device and the request carried no usable token (old app). */
  | 'unverified'
  /** Account is bound to a different device. */
  | 'mismatch'
  /** No such account. */
  | 'new';

export function hashDeviceToken(raw: unknown): string | null {
  const token = String(raw ?? '').trim();
  if (!deviceTokenRe.test(token)) return null;
  return createHash('sha256').update(`supasoka-device:${token}`).digest('hex');
}

export function deviceTokenFromRequest(req: Request): string {
  const v = req.headers[DEVICE_HEADER];
  const raw = Array.isArray(v) ? v[0] : v;
  return String(raw ?? '').trim();
}

let columnsReady: Promise<void> | null = null;

export function ensureDeviceColumns(): Promise<void> {
  if (columnsReady) return columnsReady;
  columnsReady = (async () => {
    const pool = getPool();
    if (!pool) return;
    await pool.query(`ALTER TABLE users ADD COLUMN IF NOT EXISTS device_hash TEXT`);
    await pool.query(`ALTER TABLE users ADD COLUMN IF NOT EXISTS device_bound_at TIMESTAMPTZ`);
  })().catch((e) => {
    columnsReady = null;
    throw e;
  });
  return columnsReady;
}

/** Whether this request may use the account's subscription. */
export function deviceMayUseAccount(state: DeviceState): boolean {
  return state !== 'mismatch';
}

/**
 * Compare (and, for an unbound account, claim) the device for an account.
 * Claiming is a single conditional UPDATE, so two devices racing for the same
 * unbound account cannot both win.
 */
export async function checkDevice(userId: string, rawToken: unknown): Promise<DeviceState> {
  const pool = getPool();
  const id = String(userId ?? '').trim();
  if (!pool || !id) return 'new';
  await ensureDeviceColumns();

  const res = await pool.query<{ device_hash: string | null }>(
    `SELECT device_hash FROM users WHERE id = $1`,
    [id],
  );
  const row = res.rows[0];
  if (!row) return 'new';

  const hash = hashDeviceToken(rawToken);
  const bound = row.device_hash && row.device_hash.trim() ? row.device_hash.trim() : null;

  if (bound) {
    return hash && hash === bound ? 'ok' : 'mismatch';
  }
  if (!hash) return 'unverified';

  const claim = await pool.query(
    `UPDATE users
     SET device_hash = $2, device_bound_at = now()
     WHERE id = $1 AND (device_hash IS NULL OR device_hash = '')
     RETURNING id`,
    [id, hash],
  );
  if (claim.rowCount && claim.rowCount > 0) return 'bound';

  // Lost the race: somebody bound it between our read and write.
  const again = await pool.query<{ device_hash: string | null }>(
    `SELECT device_hash FROM users WHERE id = $1`,
    [id],
  );
  return again.rows[0]?.device_hash === hash ? 'ok' : 'mismatch';
}

/** Hand the account to this device (used only after a verified restore). */
export async function rebindDevice(userId: string, rawToken: unknown): Promise<boolean> {
  const pool = getPool();
  const hash = hashDeviceToken(rawToken);
  const id = String(userId ?? '').trim();
  if (!pool || !hash || !id) return false;
  await ensureDeviceColumns();
  const res = await pool.query(
    `UPDATE users SET device_hash = $2, device_bound_at = now(), updated_at = now() WHERE id = $1`,
    [id, hash],
  );
  return (res.rowCount ?? 0) > 0;
}

/**
 * Admin escape hatch: forget the bound device so the owner can restore on a new phone
 * without having to remember the phone number.
 */
export async function clearDeviceBinding(userId: string): Promise<boolean> {
  const pool = getPool();
  const id = String(userId ?? '').trim();
  if (!pool || !id) return false;
  await ensureDeviceColumns();
  const res = await pool.query(
    `UPDATE users SET device_hash = NULL, device_bound_at = NULL, updated_at = now() WHERE id = $1`,
    [id],
  );
  return (res.rowCount ?? 0) > 0;
}

/** Tiny in-memory failure limiter (per process) for restore guesses. */
const failures = new Map<string, { count: number; firstMs: number }>();
const WINDOW_MS = 15 * 60 * 1000;
const MAX_FAILS = 6;

export function restoreThrottled(keys: string[]): boolean {
  const now = Date.now();
  for (const k of keys) {
    const f = failures.get(k);
    if (!f) continue;
    if (now - f.firstMs > WINDOW_MS) {
      failures.delete(k);
      continue;
    }
    if (f.count >= MAX_FAILS) return true;
  }
  return false;
}

export function noteRestoreFailure(keys: string[]): void {
  const now = Date.now();
  for (const k of keys) {
    const f = failures.get(k);
    if (!f || now - f.firstMs > WINDOW_MS) failures.set(k, { count: 1, firstMs: now });
    else f.count += 1;
  }
  if (failures.size > 5000) {
    for (const [k, f] of failures) if (now - f.firstMs > WINDOW_MS) failures.delete(k);
  }
}

export function clearRestoreFailures(keys: string[]): void {
  for (const k of keys) failures.delete(k);
}
