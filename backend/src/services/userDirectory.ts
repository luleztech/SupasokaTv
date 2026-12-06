import { getPool } from '../db/pool';
import { HttpError } from '../middleware/errorHandler';
import { normalizePhoneToLocal0, toLocal0Digits } from '../lib/tzPhone';
import { checkDevice } from './deviceBinding';
import { enforcePaidPremiumWindow, adminGrantMs, noteWithAdminGrant, noteWithoutAdminGrant } from './premiumWindow';

const publicIdRe = /^User-[A-Za-z2-9]{5}$/;

export function isValidPublicUserId(id: string): boolean {
  return publicIdRe.test(id);
}

function timeMs(value: Date | string | null | undefined): number {
  if (value instanceof Date) {
    const n = value.getTime();
    return Number.isFinite(n) ? n : 0;
  }
  if (typeof value === 'string' && value.trim()) {
    const n = Date.parse(value);
    return Number.isFinite(n) ? n : 0;
  }
  return 0;
}

export async function listExpiredPublicUserIds(): Promise<string[]> {
  const pool = getPool();
  if (!pool) return [];
  const res = await pool.query<{ id: string }>(
    `SELECT id
     FROM users
     WHERE premium_until_ms IS NOT NULL
       AND premium_until_ms <= $1
       AND id ~ '^User-[A-Za-z2-9]{5}$'
     ORDER BY id`,
    [Date.now()],
  );
  return res.rows.map((row) => row.id);
}

export type RegisterPublicUserResult = {
  publicId: string;
  recovered: boolean;
  premiumUntilMs: number | null;
  profileUsername: string;
  /** The typed name belongs to another subscribed account, so it was not applied. */
  nameTaken: boolean;
  /** The account is bound to a different device: no premium is granted here. */
  deviceMismatch: boolean;
};

/** Phone shapes we may have stored on `users.legacy_user_id` / `payment_intents.buyer_phone`. */
export function phoneIdentityCandidates(rawPhone: string): string[] {
  const trimmed = String(rawPhone ?? '').trim();
  if (!trimmed) return [];

  const out = new Set<string>();
  out.add(trimmed);

  const digits = trimmed.replace(/\D/g, '');
  if (digits) out.add(digits);

  const norm = normalizePhoneToLocal0(trimmed);
  const local = norm.local ?? (toLocal0Digits(trimmed).length === 10 ? toLocal0Digits(trimmed) : '');
  if (local && /^0\d{9}$/.test(local)) {
    out.add(local);
    const intl = `255${local.slice(1)}`;
    out.add(intl);
    out.add(`+${intl}`);
  }

  return [...out].filter((s) => s.length > 0);
}

type CanonicalPhoneUser = {
  id: string;
  profileUsername: string;
  premiumUntilMs: number | null;
};

/**
 * Prefer the still-subscribed account for this phone so app updates / reinstalls
 * do not orphan an active premium onto a brand-new `User-xxxxx`.
 */
export async function findCanonicalUserByPhone(rawPhone: string): Promise<CanonicalPhoneUser | null> {
  const pool = getPool();
  if (!pool) return null;

  const candidates = phoneIdentityCandidates(rawPhone);
  if (candidates.length === 0) return null;

  const now = Date.now();
  const byLegacy = await pool.query<{
    id: string;
    profile_username: string;
    premium_until_ms: string | null;
  }>(
    `SELECT id, profile_username, premium_until_ms
     FROM users
     WHERE legacy_user_id = ANY($1::text[])
     ORDER BY
       CASE WHEN premium_until_ms IS NOT NULL AND premium_until_ms > $2 THEN 0 ELSE 1 END,
       COALESCE(premium_until_ms, 0) DESC,
       updated_at DESC
     LIMIT 5`,
    [candidates, now],
  );

  for (const row of byLegacy.rows) {
    const premiumUntilMs = row.premium_until_ms != null ? Number(row.premium_until_ms) : null;
    if (isPremiumUntilActive(premiumUntilMs)) {
      return {
        id: row.id,
        profileUsername: row.profile_username,
        premiumUntilMs,
      };
    }
  }

  try {
    const { ensurePaymentIntentsTable } = await import('./paymentIntents.js');
    await ensurePaymentIntentsTable();
    const byIntent = await pool.query<{
      public_id: string;
      profile_username: string | null;
      premium_until_ms: string | null;
    }>(
      `SELECT u.id AS public_id, u.profile_username, u.premium_until_ms
       FROM payment_intents pi
       INNER JOIN users u ON u.id = pi.public_id
       WHERE pi.buyer_phone = ANY($1::text[])
         AND pi.public_id IS NOT NULL
         AND pi.public_id <> ''
         AND u.premium_until_ms IS NOT NULL
         AND u.premium_until_ms > $2
       ORDER BY u.premium_until_ms DESC, pi.updated_at DESC
       LIMIT 1`,
      [candidates, now],
    );
    const hit = byIntent.rows[0];
    if (hit?.public_id) {
      return {
        id: hit.public_id,
        profileUsername: hit.profile_username || hit.public_id,
        premiumUntilMs: hit.premium_until_ms != null ? Number(hit.premium_until_ms) : null,
      };
    }
  } catch {
    /* payment_intents may be unavailable — legacy_user_id path is enough */
  }

  return null;
}

/** Lower-cased, single-spaced name used to compare typed names. */
export function nameKey(raw: string): string {
  return String(raw ?? '').replace(/\s+/g, ' ').trim().toLowerCase();
}

const NAME_KEY_SQL = `LOWER(REGEXP_REPLACE(TRIM(profile_username), '\\s+', ' ', 'g'))`;

/**
 * First open or returning viewer — upsert in `users` (no admin key).
 *
 * This never moves a device onto another account because a phone number or a name
 * matches. Getting an old account back is the separate, verified restore flow
 * (`accountRestore.ts`). The result only carries premium when the caller's device owns
 * the account.
 */
export async function registerPublicUser(
  body: unknown,
  opts: { deviceToken?: string } = {},
): Promise<RegisterPublicUserResult> {
  const pool = getPool();
  if (!pool) {
    throw new HttpError(503, 'DATABASE_URL is not configured', 'NO_DATABASE');
  }
  if (!body || typeof body !== 'object') {
    throw new HttpError(400, 'Invalid JSON body', 'BAD_REQUEST');
  }
  const b = body as Record<string, unknown>;
  const publicId = String(b.publicId ?? '').trim();
  if (!isValidPublicUserId(publicId)) {
    throw new HttpError(400, 'publicId must match User-XXXXX (5 chars A–Z, a–z, 2–9)', 'BAD_PUBLIC_ID');
  }
  let profileUsername = String(b.profileUsername ?? '').trim();
  if (profileUsername.length === 0) profileUsername = publicId;
  if (profileUsername.length > 160) profileUsername = profileUsername.slice(0, 160);
  // Name the viewer typed in the app ("Jina lako").
  let typedName = String(b.displayName ?? '').replace(/\s+/g, ' ').trim();
  if (typedName.length > 60) typedName = typedName.slice(0, 60).trim();
  if (typedName.length < 2 || publicIdRe.test(typedName)) typedName = '';

  // A name that belongs to a different, still-subscribed account cannot be taken over.
  let nameTaken = false;
  if (typedName) {
    const clash = await pool.query<{ id: string }>(
      `SELECT id FROM users
       WHERE ${NAME_KEY_SQL} = $1
         AND id <> $2
         AND id ~ '^User-[A-Za-z2-9]{5}$'
         AND premium_until_ms IS NOT NULL AND premium_until_ms > $3
       LIMIT 1`,
      [nameKey(typedName), publicId, Date.now()],
    );
    if (clash.rows.length > 0) {
      nameTaken = true;
      typedName = '';
    }
  }
  if (typedName) profileUsername = typedName;

  const rawPhone = String(b.legacyUserId ?? b.userNumber ?? b.phone ?? b.buyerPhone ?? '').trim();
  const phoneNorm = rawPhone ? normalizePhoneToLocal0(rawPhone) : { local: undefined as string | undefined };
  const legacyUserId = phoneNorm.local || rawPhone;

  // The first phone an account registers under is its recovery key. A later
  // number (paying with another SIM or for a friend) must not replace it while
  // the account is subscribed, or the paid window can no longer be matched at restore.
  await pool.query(
    `INSERT INTO users (id, profile_username, legacy_user_id, premium_until_ms, note, updated_at)
     VALUES ($1, $2, NULLIF($3, ''), NULL, '', now())
     ON CONFLICT (id) DO UPDATE SET
       profile_username = CASE
         WHEN $5::text <> '' THEN $5
         WHEN users.profile_username IS NULL OR TRIM(users.profile_username) = ''
           THEN EXCLUDED.profile_username
         ELSE users.profile_username
       END,
       legacy_user_id = CASE
         WHEN NULLIF(EXCLUDED.legacy_user_id, '') IS NULL THEN users.legacy_user_id
         WHEN users.legacy_user_id IS NULL OR TRIM(users.legacy_user_id) = '' THEN EXCLUDED.legacy_user_id
         WHEN users.premium_until_ms IS NOT NULL AND users.premium_until_ms > $4 THEN users.legacy_user_id
         ELSE EXCLUDED.legacy_user_id
       END,
       updated_at = now()`,
    [publicId, profileUsername, legacyUserId, Date.now(), typedName],
  );

  const device = await checkDevice(publicId, opts.deviceToken);
  const deviceMismatch = device === 'mismatch';

  let premiumUntilMs: number | null = null;
  if (!deviceMismatch) {
    const row = await getUserPremiumRecord(publicId);
    premiumUntilMs = isPremiumUntilActive(row.premiumUntilMs) ? row.premiumUntilMs : null;
  }
  const stored = await pool.query<{ profile_username: string | null }>(
    `SELECT profile_username FROM users WHERE id = $1`,
    [publicId],
  );
  profileUsername = String(stored.rows[0]?.profile_username ?? '').trim() || profileUsername;

  return {
    publicId,
    recovered: false,
    premiumUntilMs,
    profileUsername,
    nameTaken,
    deviceMismatch,
  };
}

/**
 * Cheap "make sure this viewer exists" for hot paths (playback). One insert that
 * does nothing when the row is there, instead of a full upsert on every request.
 */
export async function ensurePublicUserRow(publicId: string): Promise<void> {
  const pool = getPool();
  const id = String(publicId ?? '').trim();
  if (!pool || !isValidPublicUserId(id)) return;
  await pool.query(
    `INSERT INTO users (id, profile_username, legacy_user_id, premium_until_ms, note, updated_at)
     VALUES ($1, $1, NULL, NULL, '', now())
     ON CONFLICT (id) DO NOTHING`,
    [id],
  );
}

export type UserRow = {
  id: string;
  profile_username: string;
  legacy_user_id: string | null;
  premium_until_ms: string | null;
  note: string;
  created_at: Date;
  updated_at: Date;
};

export async function listUsersForAdmin(): Promise<
  {
    id: string;
    username: string;
    userNumber: string | null;
    premiumUntilMs: number | null;
    note: string;
    createdAtMs: number;
    paymentsCount: number;
    paidTzs: number;
  }[]
> {
  const pool = getPool();
  if (!pool) {
    throw new HttpError(503, 'DATABASE_URL is not configured', 'NO_DATABASE');
  }
  const { ensurePaymentIntentsTable } = await import('./paymentIntents.js');
  await ensurePaymentIntentsTable();
  const res = await pool.query<UserRow & { payments_count: string; paid_tzs: string }>(
    `SELECT u.id, u.profile_username, u.legacy_user_id, u.premium_until_ms, u.note, u.created_at, u.updated_at,
            COALESCE(p.cnt, 0)::text AS payments_count,
            COALESCE(p.paid, 0)::text AS paid_tzs
     FROM users u
     LEFT JOIN (
       SELECT public_id,
              COUNT(*) FILTER (WHERE activated_at_ms IS NOT NULL) AS cnt,
              COALESCE(SUM(amount_tzs) FILTER (WHERE activated_at_ms IS NOT NULL), 0) AS paid
       FROM payment_intents
       WHERE public_id IS NOT NULL
       GROUP BY public_id
     ) p ON p.public_id = u.id
     ORDER BY u.created_at DESC`,
  );
  return res.rows.map((r) => ({
    id: r.id,
    username: r.profile_username,
    userNumber: r.legacy_user_id ?? null,
    premiumUntilMs: r.premium_until_ms != null ? Number(r.premium_until_ms) : null,
    note: r.note ?? '',
    createdAtMs: timeMs(r.created_at),
    paymentsCount: Number(r.payments_count) || 0,
    paidTzs: Number(r.paid_tzs) || 0,
  }));
}

export async function deleteUserById(id: string): Promise<boolean> {
  const pool = getPool();
  if (!pool) {
    throw new HttpError(503, 'DATABASE_URL is not configured', 'NO_DATABASE');
  }
  const trimmed = id.trim();
  if (!trimmed) return false;

  // Void not-yet-activated intents. Do NOT stamp activated_at_ms — that made
  // real paid orders unrecoverable when the same User-xxxxx returned (paid but
  // forever locked). CANCELLED keeps them out of reconcile sweeps.
  const { ensurePaymentIntentsTable } = await import('./paymentIntents.js');
  await ensurePaymentIntentsTable();
  await pool.query(
    `UPDATE payment_intents
     SET status = 'CANCELLED',
         provider_status = 'ADMIN_DELETED',
         updated_at = now()
     WHERE public_id = $1 AND activated_at_ms IS NULL`,
    [trimmed],
  );

  const res = await pool.query(`DELETE FROM users WHERE id = $1`, [trimmed]);
  return (res.rowCount ?? 0) > 0;
}

export async function deleteOwnedAccount(
  id: string,
  deviceToken: string,
): Promise<boolean> {
  const pool = getPool();
  if (!pool) {
    throw new HttpError(503, 'DATABASE_URL is not configured', 'NO_DATABASE');
  }
  const trimmed = id.trim();
  if (!isValidPublicUserId(trimmed)) {
    throw new HttpError(400, 'Invalid publicId', 'BAD_PUBLIC_ID');
  }

  const deviceState = await checkDevice(trimmed, deviceToken);
  if (deviceState === 'mismatch') {
    throw new HttpError(403, 'This account is owned by another device', 'DEVICE_MISMATCH');
  }
  if (deviceState === 'new') {
    return false;
  }

  const { ensurePaymentIntentsTable } = await import('./paymentIntents.js');
  await ensurePaymentIntentsTable();
  const client = await pool.connect();
  try {
    await client.query('BEGIN');
    await client.query(`DELETE FROM payment_intents WHERE public_id = $1`, [trimmed]);
    const res = await client.query(`DELETE FROM users WHERE id = $1`, [trimmed]);
    await client.query('COMMIT');
    return (res.rowCount ?? 0) > 0;
  } catch (e) {
    await client.query('ROLLBACK');
    throw e;
  } finally {
    client.release();
  }
}

export function isPremiumUntilActive(premiumUntilMs: number | null | undefined): premiumUntilMs is number {
  return premiumUntilMs != null && Number.isFinite(premiumUntilMs) && premiumUntilMs > Date.now();
}

/** Expired premium stays on the row (past timestamp) so admin can list users as "walioisha". */
export async function clearExpiredPremiumForUser(_userId: string): Promise<void> {
  return;
}

/** Count users whose premium window has ended (playback still locked via isPremiumUntilActive). */
export async function clearAllExpiredPremiumInDatabase(): Promise<number> {
  const pool = getPool();
  if (!pool) return 0;
  const res = await pool.query<{ c: number }>(
    `SELECT COUNT(*)::int AS c
     FROM users
     WHERE premium_until_ms IS NOT NULL
       AND premium_until_ms <= $1`,
    [Date.now()],
  );
  return res.rows[0]?.c ?? 0;
}

export async function getUserPremiumStatus(userId: string): Promise<number | null> {
  const row = await getUserPremiumRecord(userId);
  const raw = row.premiumUntilMs;
  return isPremiumUntilActive(raw) ? raw : null;
}

export function isPremiumRevokeLocked(note: string | null | undefined): boolean {
  return String(note ?? '').includes('premium_revoked:');
}

type PremiumRow = {
  id: string;
  legacy_user_id: string | null;
  premium_until_ms: string | null;
  note: string | null;
};

/**
 * Rows an admin / payment update may touch. This used to include every account that shares
 * the phone number, which let one person's paid time leak onto other people. It is now only
 * the account itself: one account, one device, one subscription.
 */
async function samePhonePremiumRows(userId: string): Promise<PremiumRow[]> {
  const pool = getPool();
  if (!pool) return [];
  const self = await pool.query<PremiumRow>(
    `SELECT id, legacy_user_id, premium_until_ms, note FROM users WHERE id = $1`,
    [userId],
  );
  return self.rows.length > 0 ? [self.rows[0]!] : [];
}

/**
 * A paid order unlocks every account on that phone, not only the id that paid.
 * Never shortens a longer window, and never restores a sibling an admin revoked.
 */
export async function sharePaidPremiumWithPhone(
  userId: string,
  premiumUntilMs: number,
): Promise<void> {
  const pool = getPool();
  if (!pool) return;
  const until = Math.trunc(premiumUntilMs);
  if (!Number.isFinite(until) || until <= Date.now()) return;
  const rows = await samePhonePremiumRows(userId);
  for (const row of rows) {
    if (row.id !== userId && isPremiumRevokeLocked(row.note)) continue;
    const current = row.premium_until_ms != null ? Number(row.premium_until_ms) : 0;
    if (Number.isFinite(current) && current >= until) continue;
    await pool.query(
      `UPDATE users
       SET premium_until_ms = $2, updated_at = now()
       WHERE id = $1
         AND (premium_until_ms IS NULL OR premium_until_ms < $2)`,
      [row.id, until],
    );
  }
}

/**
 * The handset may be a different User id than the row the admin tapped.
 * Copy a live admin grant onto every account that shares the phone number.
 */
async function shareAdminGrantWithPhone(
  userId: string,
  authoritativeMs?: number,
): Promise<string[]> {
  const pool = getPool();
  if (!pool) return [];
  const rows = await samePhonePremiumRows(userId);
  if (rows.length === 0) return [];
  const now = Date.now();
  const self = rows.find((r) => r.id === userId) ?? rows[0]!;
  let grant = authoritativeMs != null && authoritativeMs > now ? Math.trunc(authoritativeMs) : 0;
  if (grant <= now && !isPremiumRevokeLocked(self.note)) {
    for (const row of rows) {
      const n = adminGrantMs(row.note);
      if (n > grant) grant = n;
    }
  }
  if (grant <= now) return rows.filter((r) => r.id === userId).map((r) => r.id);

  const touched: string[] = [];
  for (const row of rows) {
    const current = row.premium_until_ms != null ? Number(row.premium_until_ms) : 0;
    const marked = adminGrantMs(row.note);
    const nextUntil = row.id === userId && authoritativeMs != null ? grant : Math.max(current, grant);
    if (marked === grant && current === nextUntil) {
      touched.push(row.id);
      continue;
    }
    await pool.query(
      `UPDATE users
       SET premium_until_ms = $2, note = $3, updated_at = now()
       WHERE id = $1`,
      [row.id, nextUntil, noteWithAdminGrant(row.note, grant)],
    );
    touched.push(row.id);
  }
  return touched;
}

async function revokeAdminGrantOnPhone(userId: string, effectiveMs: number): Promise<string[]> {
  const pool = getPool();
  if (!pool) return [];
  const rows = await samePhonePremiumRows(userId);
  const touched: string[] = [];
  for (const row of rows) {
    const grant = adminGrantMs(row.note);
    const current = row.premium_until_ms != null ? Number(row.premium_until_ms) : 0;
    if (row.id !== userId && !(grant > Date.now())) continue;
    const nextUntil = row.id === userId ? effectiveMs : current > grant ? current : effectiveMs;
    await pool.query(
      `UPDATE users
       SET premium_until_ms = $2, note = $3, updated_at = now()
       WHERE id = $1`,
      [row.id, nextUntil, noteWithoutAdminGrant(row.note)],
    );
    touched.push(row.id);
  }
  return touched;
}

export async function applyAdminPremiumUpdate(
  userId: string,
  premiumUntilMs: number | null,
): Promise<{ updated: boolean; userIds: string[] }> {
  const pool = getPool();
  if (!pool) {
    throw new HttpError(503, 'DATABASE_URL is not configured', 'NO_DATABASE');
  }
  const trimmed = userId.trim();
  if (!trimmed) return { updated: false, userIds: [] };

  const now = Date.now();
  const revoke = premiumUntilMs == null || premiumUntilMs <= now;
  const effectiveMs = premiumUntilMs == null ? now : Math.trunc(premiumUntilMs);
  const current = await pool.query<{ note: string | null }>(
    `SELECT note FROM users WHERE id = $1`,
    [trimmed],
  );
  if (current.rows.length === 0) return { updated: false, userIds: [] };

  if (revoke) {
    const userIds = await revokeAdminGrantOnPhone(trimmed, effectiveMs);
    return { updated: userIds.length > 0, userIds };
  }

  const userIds = await shareAdminGrantWithPhone(trimmed, effectiveMs);
  return { updated: userIds.length > 0, userIds };
}

export async function isUserPremiumRevokeLocked(userId: string): Promise<boolean> {
  const pool = getPool();
  if (!pool) return false;
  const trimmed = userId.trim();
  if (!trimmed) return false;
  const res = await pool.query<{ note: string }>(`SELECT note FROM users WHERE id = $1`, [trimmed]);
  return isPremiumRevokeLocked(res.rows[0]?.note);
}

export async function setUserPremiumUntilMs(userId: string, premiumUntilMs: number | null): Promise<boolean> {
  const pool = getPool();
  if (!pool) {
    throw new HttpError(503, 'DATABASE_URL is not configured', 'NO_DATABASE');
  }
  const trimmed = userId.trim();
  if (!trimmed) return false;
  const res = await pool.query(
    `UPDATE users
     SET premium_until_ms = $2, updated_at = now()
     WHERE id = $1`,
    [trimmed, premiumUntilMs],
  );
  return (res.rowCount ?? 0) > 0;
}

export async function getUserPremiumRecord(userId: string): Promise<{
  userExists: boolean;
  premiumUntilMs: number | null;
  note: string;
}> {
  const pool = getPool();
  if (!pool) {
    throw new HttpError(503, 'DATABASE_URL is not configured', 'NO_DATABASE');
  }
  const trimmed = userId.trim();
  if (!trimmed) return { userExists: false, premiumUntilMs: null, note: '' };
  const peek = await pool.query<{ premium_until_ms: string | null; note: string | null; legacy_user_id: string | null }>(
    `SELECT premium_until_ms, note, legacy_user_id FROM users WHERE id = $1`,
    [trimmed],
  );
  const peeked = peek.rows[0];
  if (!peeked) return { userExists: false, premiumUntilMs: null, note: '' };
  const now = Date.now();
  let grant = adminGrantMs(peeked.note);
  let raw = peeked.premium_until_ms != null ? Number(peeked.premium_until_ms) : null;
  if (!(grant > now) && !isPremiumRevokeLocked(peeked.note) && String(peeked.legacy_user_id ?? '').trim()) {
    await shareAdminGrantWithPhone(trimmed);
    const again = await pool.query<{ premium_until_ms: string | null; note: string | null }>(
      `SELECT premium_until_ms, note FROM users WHERE id = $1`,
      [trimmed],
    );
    const row = again.rows[0];
    if (!row) return { userExists: false, premiumUntilMs: null, note: '' };
    grant = adminGrantMs(row.note);
    raw = row.premium_until_ms != null ? Number(row.premium_until_ms) : null;
    if (grant > now) {
      const until = raw != null && Number.isFinite(raw) ? Math.max(raw, grant) : grant;
      return { userExists: true, premiumUntilMs: until, note: String(row.note ?? '') };
    }
    await enforcePaidPremiumWindow(trimmed);
    const after = await pool.query<{ premium_until_ms: string | null; note: string | null }>(
      `SELECT premium_until_ms, note FROM users WHERE id = $1`,
      [trimmed],
    );
    const saved = after.rows[0];
    if (!saved) return { userExists: false, premiumUntilMs: null, note: '' };
    const savedRaw = saved.premium_until_ms != null ? Number(saved.premium_until_ms) : null;
    return {
      userExists: true,
      premiumUntilMs: savedRaw != null && Number.isFinite(savedRaw) ? savedRaw : null,
      note: String(saved.note ?? ''),
    };
  }
  if (grant > now) {
    const until = raw != null && Number.isFinite(raw) ? Math.max(raw, grant) : grant;
    if (raw == null || !Number.isFinite(raw) || raw < grant) {
      await pool.query(
        `UPDATE users SET premium_until_ms = $2, updated_at = now() WHERE id = $1 AND (premium_until_ms IS NULL OR premium_until_ms < $2)`,
        [trimmed, until],
      );
    }
    return { userExists: true, premiumUntilMs: until, note: String(peeked.note ?? '') };
  }
  await enforcePaidPremiumWindow(trimmed);
  const res = await pool.query<{ premium_until_ms: string | null; note: string | null }>(
    `SELECT premium_until_ms, note FROM users WHERE id = $1`,
    [trimmed],
  );
  const row = res.rows[0];
  if (!row) return { userExists: false, premiumUntilMs: null, note: '' };

  const savedUntil = row.premium_until_ms != null ? Number(row.premium_until_ms) : null;
  return {
    userExists: true,
    premiumUntilMs: savedUntil != null && Number.isFinite(savedUntil) ? savedUntil : null,
    note: String(row.note ?? ''),
  };
}
