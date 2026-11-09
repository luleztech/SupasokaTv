import { getPool } from '../db/pool';
import { HttpError } from '../middleware/errorHandler';
import { logger } from '../lib/logger';
import {
  checkDevice,
  clearRestoreFailures,
  deviceMayUseAccount,
  hashDeviceToken,
  noteRestoreFailure,
  rebindDevice,
  restoreThrottled,
} from './deviceBinding';
import { ensurePaymentIntentsTable } from './paymentIntents';
import {
  getUserPremiumRecord,
  isPremiumUntilActive,
  isValidPublicUserId,
  nameKey,
  phoneIdentityCandidates,
} from './userDirectory';

/**
 * Name + phone restore.
 *
 * A name alone is never enough to get an account (or its subscription) back — anybody can
 * type a name. The app first asks `name-check`; if the name already belongs to another
 * account it asks for the phone number that was used before and calls `restore`. The account
 * is handed over only when the phone matches that account's own records AND the account has
 * an active subscription. An expired or empty account is not handed over: the viewer has to
 * pay again.
 *
 * Handing it over moves the account's bound device to the restoring device, so the old
 * device immediately loses access: one account, one device.
 */

const NAME_KEY_SQL = `LOWER(REGEXP_REPLACE(TRIM(profile_username), '\\s+', ' ', 'g'))`;

export type NameCheckStatus =
  /** Nobody uses this name — go ahead. */
  | 'available'
  /** The name is this very device's own account. */
  | 'owned'
  /** Another account uses it — ask for the phone number to restore. */
  | 'exists';

export type NameCheckResult = {
  status: NameCheckStatus;
  /** Only meaningful for `exists`: the other account has a subscription that is still running. */
  activeSubscription: boolean;
};

function cleanName(raw: unknown): string {
  let n = String(raw ?? '').replace(/\s+/g, ' ').trim();
  if (n.length > 60) n = n.slice(0, 60).trim();
  return n;
}

type NamedAccount = {
  id: string;
  premium_until_ms: string | null;
  legacy_user_id: string | null;
};

async function accountsWithName(name: string): Promise<NamedAccount[]> {
  const pool = getPool();
  if (!pool) return [];
  const res = await pool.query<NamedAccount>(
    `SELECT id, premium_until_ms, legacy_user_id
     FROM users
     WHERE ${NAME_KEY_SQL} = $1
       AND id ~ '^User-[A-Za-z2-9]{5}$'
     ORDER BY COALESCE(premium_until_ms, 0) DESC, created_at ASC
     LIMIT 25`,
    [nameKey(name)],
  );
  return res.rows;
}

export async function checkNameAvailability(args: {
  publicId: string;
  name: string;
  deviceToken: string;
}): Promise<NameCheckResult> {
  const pool = getPool();
  if (!pool) throw new HttpError(503, 'DATABASE_URL is not configured', 'NO_DATABASE');
  const name = cleanName(args.name);
  if (name.length < 2) return { status: 'available', activeSubscription: false };

  const rows = await accountsWithName(name);
  if (rows.length === 0) return { status: 'available', activeSubscription: false };

  const own = rows.find((r) => r.id === args.publicId);
  if (own) {
    const state = await checkDevice(own.id, args.deviceToken);
    if (deviceMayUseAccount(state)) return { status: 'owned', activeSubscription: false };
  }

  const others = rows.filter((r) => r.id !== args.publicId);
  if (others.length === 0) return { status: 'available', activeSubscription: false };
  const now = Date.now();
  const active = others.some((r) => {
    const until = r.premium_until_ms != null ? Number(r.premium_until_ms) : 0;
    return Number.isFinite(until) && until > now;
  });
  return { status: 'exists', activeSubscription: active };
}

export type RestoreOutcome =
  | {
      result: 'restored';
      publicId: string;
      profileUsername: string;
      premiumUntilMs: number;
    }
  | {
      /** Phone matches but the subscription has run out: pay again. */
      result: 'expired';
      publicId: string;
      profileUsername: string;
    }
  | {
      /** The name exists but the phone does not match any record of it. */
      result: 'no_match';
      /** True when the other account is not subscribed, so the viewer may use the name as a new account. */
      mayContinueAsNew: boolean;
    }
  | { result: 'not_found' }
  | { result: 'throttled' };

async function accountMatchesPhone(accountId: string, candidates: string[]): Promise<boolean> {
  const pool = getPool();
  if (!pool || candidates.length === 0) return false;
  await ensurePaymentIntentsTable();
  const res = await pool.query<{ ok: boolean }>(
    `SELECT (
       EXISTS (SELECT 1 FROM users WHERE id = $1 AND legacy_user_id = ANY($2::text[]))
       OR EXISTS (
         SELECT 1 FROM payment_intents
         WHERE public_id = $1
           AND activated_at_ms IS NOT NULL
           AND buyer_phone = ANY($2::text[])
       )
     ) AS ok`,
    [accountId, candidates],
  );
  return res.rows[0]?.ok === true;
}

export async function restoreAccountByNameAndPhone(args: {
  publicId: string;
  name: string;
  phone: string;
  deviceToken: string;
  ip: string;
}): Promise<RestoreOutcome> {
  const pool = getPool();
  if (!pool) throw new HttpError(503, 'DATABASE_URL is not configured', 'NO_DATABASE');

  const name = cleanName(args.name);
  if (name.length < 2) throw new HttpError(400, 'Weka jina lako.', 'BAD_NAME');
  if (!isValidPublicUserId(args.publicId)) {
    throw new HttpError(400, 'publicId must match User-XXXXX', 'BAD_PUBLIC_ID');
  }
  const deviceHash = hashDeviceToken(args.deviceToken);
  if (!deviceHash) {
    throw new HttpError(400, 'Sasisha programu ili jaribu tena.', 'NO_DEVICE_TOKEN');
  }
  const candidates = phoneIdentityCandidates(args.phone);
  if (candidates.length === 0) throw new HttpError(400, 'Weka namba ya simu.', 'BAD_PHONE');

  const limiterKeys = [`name:${nameKey(name)}`, `dev:${deviceHash}`, `ip:${args.ip || 'unknown'}`];
  if (restoreThrottled(limiterKeys)) return { result: 'throttled' };

  const rows = await accountsWithName(name);
  if (rows.length === 0) return { result: 'not_found' };

  // Best candidate first: a still-running subscription, then the longest window.
  let match: NamedAccount | null = null;
  for (const row of rows) {
    if (await accountMatchesPhone(row.id, candidates)) {
      match = row;
      break;
    }
  }

  if (!match) {
    noteRestoreFailure(limiterKeys);
    const now = Date.now();
    const anyActive = rows.some((r) => {
      const until = r.premium_until_ms != null ? Number(r.premium_until_ms) : 0;
      return Number.isFinite(until) && until > now;
    });
    logger.info({ publicId: args.publicId, name }, 'restore_no_phone_match');
    return { result: 'no_match', mayContinueAsNew: !anyActive };
  }

  clearRestoreFailures(limiterKeys);

  // Read the real, reconciled state of that account — never trust what the client sends.
  const record = await getUserPremiumRecord(match.id);
  const active = isPremiumUntilActive(record.premiumUntilMs);
  const stored = await pool.query<{ profile_username: string | null }>(
    `SELECT profile_username FROM users WHERE id = $1`,
    [match.id],
  );
  const profileUsername = String(stored.rows[0]?.profile_username ?? '').trim() || name;

  if (!active) {
    // Nothing to give back. The account stays where it is; the viewer pays again.
    logger.info({ restoredId: match.id, byDevicePublicId: args.publicId }, 'restore_matched_but_expired');
    return { result: 'expired', publicId: match.id, profileUsername };
  }

  // Active subscription + matching phone: this device becomes the one device that owns it.
  await rebindDevice(match.id, args.deviceToken);
  logger.info({ restoredId: match.id, byDevicePublicId: args.publicId }, 'restore_account_rebound_to_device');
  return {
    result: 'restored',
    publicId: match.id,
    profileUsername,
    premiumUntilMs: record.premiumUntilMs as number,
  };
}
