import { randomUUID } from 'crypto';
import type { PoolClient } from 'pg';
import { getPool } from '../db/pool';
import { HttpError } from '../middleware/errorHandler';
import { logger } from '../lib/logger';
import { noteWithAdminGrant } from './premiumGrantNote';
import {
  isValidPublicUserId,
  listExpiredPublicUserIds,
  registerPublicUser,
} from './userDirectory';
import { sendPushToMany, sendPushToTopic } from './pushNotifications';

export type OfferType = 'free' | 'discount';
export type OfferStatus = 'active' | 'closed' | 'expired';

export type PromotionalOfferRow = {
  id: string;
  title: string;
  subtitle: string;
  offer_type: OfferType;
  discount_price_tzs: string | number;
  original_price_tzs: string | number;
  grant_duration_minutes: number;
  expires_at: Date | string;
  max_claims: number;
  claimed_count: number;
  status: OfferStatus;
  solid_color: string;
  created_at: Date | string;
  closed_at: Date | string | null;
  updated_at: Date | string;
};

export type PromotionalOfferDto = {
  id: string;
  title: string;
  subtitle: string;
  offerType: OfferType;
  discountPriceTzs: number;
  originalPriceTzs: number;
  grantDurationMinutes: number;
  expiresAtMs: number;
  maxClaims: number;
  claimedCount: number;
  remainingClaims: number;
  status: OfferStatus;
  solidColor: string;
  createdAtMs: number;
  closedAtMs: number | null;
};

const OFFER_PLAN_PREFIX = 'offer:';
const HEX_COLOR_RE = /^#[0-9A-Fa-f]{6}$/;
const DEFAULT_SOLID_COLOR = '#E63900';

export function offerPlanId(offerId: string): string {
  return `${OFFER_PLAN_PREFIX}${offerId.trim()}`;
}

export function extractOfferIdFromPlanId(planId: string | null | undefined): string | null {
  const s = String(planId ?? '').trim();
  if (!s.startsWith(OFFER_PLAN_PREFIX)) return null;
  const id = s.slice(OFFER_PLAN_PREFIX.length).trim();
  return id.length > 0 ? id : null;
}

function toMs(v: Date | string | null | undefined): number {
  if (!v) return 0;
  if (v instanceof Date) return v.getTime();
  const ms = Date.parse(String(v));
  return Number.isFinite(ms) ? ms : 0;
}

export function serializeOffer(row: PromotionalOfferRow, nowMs = Date.now()): PromotionalOfferDto {
  const maxClaims = Math.max(1, Number(row.max_claims) || 1);
  const claimedCount = Math.max(0, Number(row.claimed_count) || 0);
  const remainingClaims = Math.max(0, maxClaims - claimedCount);
  const expiresAtMs = toMs(row.expires_at);

  let status: OfferStatus = row.status;
  if (status === 'active') {
    if (remainingClaims <= 0) {
      status = 'closed';
    } else if (expiresAtMs <= nowMs) {
      status = 'expired';
    }
  }

  return {
    id: row.id,
    title: row.title,
    subtitle: row.subtitle ?? '',
    offerType: row.offer_type === 'discount' ? 'discount' : 'free',
    discountPriceTzs: Math.max(0, Math.trunc(Number(row.discount_price_tzs) || 0)),
    originalPriceTzs: Math.max(0, Math.trunc(Number(row.original_price_tzs) || 0)),
    grantDurationMinutes: Math.max(1, Math.trunc(Number(row.grant_duration_minutes) || 1440)),
    expiresAtMs,
    maxClaims,
    claimedCount,
    remainingClaims,
    status,
    solidColor: HEX_COLOR_RE.test(String(row.solid_color ?? '').trim())
      ? String(row.solid_color).trim().toUpperCase()
      : DEFAULT_SOLID_COLOR,
    createdAtMs: toMs(row.created_at),
    closedAtMs: row.closed_at ? toMs(row.closed_at) : null,
  };
}

let offersSchemaReady: Promise<void> | null = null;

export function ensurePromotionalOffersTables(): Promise<void> {
  if (!offersSchemaReady) {
    offersSchemaReady = ensurePromotionalOffersTablesOnce().catch((err) => {
      offersSchemaReady = null;
      throw err;
    });
  }
  return offersSchemaReady;
}

async function ensurePromotionalOffersTablesOnce(): Promise<void> {
  const pool = getPool();
  if (!pool) return;
  await pool.query(`
    CREATE TABLE IF NOT EXISTS promotional_offers (
      id TEXT PRIMARY KEY,
      title TEXT NOT NULL,
      subtitle TEXT NOT NULL DEFAULT '',
      offer_type TEXT NOT NULL CHECK (offer_type IN ('free', 'discount')),
      discount_price_tzs BIGINT NOT NULL DEFAULT 0,
      original_price_tzs BIGINT NOT NULL DEFAULT 0,
      grant_duration_minutes INT NOT NULL CHECK (grant_duration_minutes > 0),
      expires_at TIMESTAMPTZ NOT NULL,
      max_claims INT NOT NULL CHECK (max_claims > 0),
      claimed_count INT NOT NULL DEFAULT 0 CHECK (claimed_count >= 0),
      status TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'closed', 'expired')),
      solid_color TEXT NOT NULL DEFAULT '#E63900',
      created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
      closed_at TIMESTAMPTZ,
      updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
    )
  `);
  await pool.query(`
    CREATE INDEX IF NOT EXISTS idx_promotional_offers_active
      ON promotional_offers (status, expires_at DESC, created_at DESC)
  `);
  await pool.query(`
    CREATE TABLE IF NOT EXISTS promotional_offer_claims (
      id BIGSERIAL PRIMARY KEY,
      offer_id TEXT NOT NULL REFERENCES promotional_offers(id) ON DELETE CASCADE,
      public_id TEXT NOT NULL,
      claim_type TEXT NOT NULL CHECK (claim_type IN ('free', 'discount')),
      order_id TEXT,
      amount_tzs BIGINT NOT NULL DEFAULT 0,
      premium_until_ms BIGINT NOT NULL,
      claimed_at TIMESTAMPTZ NOT NULL DEFAULT now(),
      UNIQUE (offer_id, public_id)
    )
  `);
  await pool.query(`
    CREATE INDEX IF NOT EXISTS idx_promotional_offer_claims_offer
      ON promotional_offer_claims (offer_id, claimed_at DESC)
  `);
}

/** Closes any active offers whose quota is full or whose deadline has passed. */
async function sweepStaleOffers(): Promise<void> {
  const pool = getPool();
  if (!pool) return;
  await pool.query(`
    UPDATE promotional_offers
    SET status = CASE
          WHEN claimed_count >= max_claims THEN 'closed'
          ELSE 'expired'
        END,
        closed_at = COALESCE(closed_at, now()),
        updated_at = now()
    WHERE status = 'active'
      AND (claimed_count >= max_claims OR expires_at <= now())
  `);
}

export async function getOfferById(offerId: string): Promise<PromotionalOfferDto | null> {
  const pool = getPool();
  const id = String(offerId ?? '').trim();
  if (!pool || !id) return null;
  await ensurePromotionalOffersTables();
  const res = await pool.query<PromotionalOfferRow>(
    `SELECT * FROM promotional_offers WHERE id = $1`,
    [id],
  );
  const row = res.rows[0];
  return row ? serializeOffer(row) : null;
}

export async function listAdminOffers(): Promise<{
  offers: PromotionalOfferDto[];
  serverNowMs: number;
}> {
  const pool = getPool();
  if (!pool) {
    throw new HttpError(503, 'DATABASE_URL is not configured', 'NO_DATABASE');
  }
  await ensurePromotionalOffersTables();
  await sweepStaleOffers();
  const res = await pool.query<PromotionalOfferRow>(
    `SELECT *
     FROM promotional_offers
     ORDER BY
       CASE WHEN status = 'active' THEN 0 ELSE 1 END,
       created_at DESC
     LIMIT 60`,
  );
  const now = Date.now();
  return {
    offers: res.rows.map((r) => serializeOffer(r, now)),
    serverNowMs: now,
  };
}

export type CreateOfferInput = {
  title: string;
  subtitle?: string;
  offerType: OfferType;
  discountPriceTzs?: number;
  originalPriceTzs?: number;
  grantDurationMinutes: number;
  offerExpiresInMinutes: number;
  maxClaims: number;
  solidColor?: string;
  replaceActive?: boolean;
  notifyUsers?: boolean;
};

function dispatchOfferPushInBackground(offer: PromotionalOfferDto, subtitle: string): void {
  void (async () => {
    try {
      const pushBody =
        subtitle ||
        (offer.offerType === 'free'
          ? `Wahi sasa! Ofa ya bure kwa watumiaji ${offer.maxClaims} wa kwanza pekee.`
          : `Wahi punguzo maalum la TZS ${offer.discountPriceTzs.toLocaleString()} kwa watumiaji ${offer.maxClaims} pekee.`);

      const topicTask = sendPushToTopic({
        title: offer.title,
        body: pushBody,
        target: 'free',
      }).catch((err) => {
        logger.warn({ err, offerId: offer.id }, 'offer_create_topic_push_failed');
      });

      const expiredTask = (async () => {
        const expiredIds = await listExpiredPublicUserIds();
        if (expiredIds.length === 0) return { sent: 0, failed: 0 };
        return sendPushToMany({
          publicIds: expiredIds,
          title: offer.title,
          body: pushBody,
        });
      })().catch((err) => {
        logger.warn({ err, offerId: offer.id }, 'offer_create_expired_push_failed');
        return { sent: 0, failed: 0 };
      });

      const [, expiredResult] = await Promise.all([topicTask, expiredTask]);
      logger.info(
        {
          offerId: offer.id,
          expiredSent: expiredResult.sent,
          expiredFailed: expiredResult.failed,
        },
        'offer_create_push_complete',
      );
    } catch (e) {
      logger.warn({ err: e, offerId: offer.id }, 'offer_create_push_failed');
    }
  })();
}

export async function createAdminOffer(input: CreateOfferInput): Promise<{
  offer: PromotionalOfferDto;
  pushSent: boolean;
  pushQueued: boolean;
  serverNowMs: number;
}> {
  const pool = getPool();
  if (!pool) {
    throw new HttpError(503, 'DATABASE_URL is not configured', 'NO_DATABASE');
  }
  await ensurePromotionalOffersTables();

  const title = String(input.title ?? '').trim();
  if (title.length < 2 || title.length > 140) {
    throw new HttpError(400, 'Title must be between 2 and 140 characters', 'BAD_TITLE');
  }
  const subtitle = String(input.subtitle ?? '').trim().slice(0, 260);
  const offerType: OfferType = input.offerType === 'discount' ? 'discount' : 'free';

  const discountPriceTzs =
    offerType === 'discount' ? Math.trunc(Number(input.discountPriceTzs ?? 0)) : 0;
  const originalPriceTzs =
    offerType === 'discount'
      ? Math.max(0, Math.trunc(Number(input.originalPriceTzs ?? 0)))
      : 0;
  if (offerType === 'discount' && (!Number.isFinite(discountPriceTzs) || discountPriceTzs < 100)) {
    throw new HttpError(
      400,
      'Discount price must be at least 100 TZS',
      'BAD_DISCOUNT_PRICE',
    );
  }

  const grantDurationMinutes = Math.trunc(Number(input.grantDurationMinutes ?? 0));
  if (
    !Number.isFinite(grantDurationMinutes) ||
    grantDurationMinutes < 15 ||
    grantDurationMinutes > 365 * 24 * 60
  ) {
    throw new HttpError(
      400,
      'Offer duration must be between 15 minutes and 365 days',
      'BAD_GRANT_DURATION',
    );
  }

  const offerExpiresInMinutes = Math.trunc(Number(input.offerExpiresInMinutes ?? 0));
  if (
    !Number.isFinite(offerExpiresInMinutes) ||
    offerExpiresInMinutes < 5 ||
    offerExpiresInMinutes > 90 * 24 * 60
  ) {
    throw new HttpError(
      400,
      'Offer expiry window must be between 5 minutes and 90 days',
      'BAD_EXPIRY_WINDOW',
    );
  }

  const maxClaims = Math.trunc(Number(input.maxClaims ?? 0));
  if (!Number.isFinite(maxClaims) || maxClaims < 1 || maxClaims > 1_000_000) {
    throw new HttpError(400, 'Max users must be between 1 and 1,000,000', 'BAD_MAX_CLAIMS');
  }

  const rawColor = String(input.solidColor ?? '').trim();
  const solidColor = HEX_COLOR_RE.test(rawColor)
    ? rawColor.toUpperCase()
    : DEFAULT_SOLID_COLOR;

  const id = `ofr_${randomUUID().replace(/-/g, '').slice(0, 16)}`;
  const now = Date.now();
  const expiresAt = new Date(now + offerExpiresInMinutes * 60_000);
  const replaceActive = input.replaceActive !== false;

  const client = await pool.connect();
  let createdRow: PromotionalOfferRow;
  try {
    await client.query('BEGIN');
    if (replaceActive) {
      await client.query(`
        UPDATE promotional_offers
        SET status = 'closed',
            closed_at = COALESCE(closed_at, now()),
            updated_at = now()
        WHERE status = 'active'
      `);
    }
    const inserted = await client.query<PromotionalOfferRow>(
      `INSERT INTO promotional_offers
        (id, title, subtitle, offer_type, discount_price_tzs, original_price_tzs,
         grant_duration_minutes, expires_at, max_claims, claimed_count, status, solid_color)
       VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, 0, 'active', $10)
       RETURNING *`,
      [
        id,
        title,
        subtitle,
        offerType,
        discountPriceTzs,
        originalPriceTzs,
        grantDurationMinutes,
        expiresAt,
        maxClaims,
        solidColor,
      ],
    );
    createdRow = inserted.rows[0]!;
    await client.query('COMMIT');
  } catch (err) {
    await client.query('ROLLBACK');
    throw err;
  } finally {
    client.release();
  }

  const offer = serializeOffer(createdRow, Date.now());
  const pushQueued = input.notifyUsers === true;

  if (pushQueued) {
    // Dispatch FCM pushes in the background so saving the offer returns immediately
    // instead of blocking on per-user FCM requests for all expired accounts.
    dispatchOfferPushInBackground(offer, subtitle);
  }

  return { offer, pushSent: pushQueued, pushQueued, serverNowMs: Date.now() };
}

export async function closeAdminOffer(offerId: string): Promise<PromotionalOfferDto | null> {
  const pool = getPool();
  if (!pool) {
    throw new HttpError(503, 'DATABASE_URL is not configured', 'NO_DATABASE');
  }
  await ensurePromotionalOffersTables();
  const res = await pool.query<PromotionalOfferRow>(
    `UPDATE promotional_offers
     SET status = 'closed',
         closed_at = COALESCE(closed_at, now()),
         updated_at = now()
     WHERE id = $1
     RETURNING *`,
    [String(offerId ?? '').trim()],
  );
  const row = res.rows[0];
  return row ? serializeOffer(row) : null;
}

export async function deleteAdminOffer(offerId: string): Promise<boolean> {
  const pool = getPool();
  if (!pool) {
    throw new HttpError(503, 'DATABASE_URL is not configured', 'NO_DATABASE');
  }
  await ensurePromotionalOffersTables();
  const res = await pool.query(`DELETE FROM promotional_offers WHERE id = $1`, [
    String(offerId ?? '').trim(),
  ]);
  return (res.rowCount ?? 0) > 0;
}

/**
 * Checks whether [publicId] is eligible (free or expired, never active premium)
 * and returns the currently active offer with live remaining slots and server clock.
 */
export async function getActiveOfferForUser(publicIdRaw: string): Promise<{
  eligible: boolean;
  reason?: string;
  offer: PromotionalOfferDto | null;
  serverNowMs: number;
}> {
  const pool = getPool();
  const now = Date.now();
  if (!pool) {
    return { eligible: false, reason: 'NO_DATABASE', offer: null, serverNowMs: now };
  }
  await ensurePromotionalOffersTables();
  await sweepStaleOffers();

  const publicId = String(publicIdRaw ?? '').trim();

  // Only free users (no premium_until_ms) and expired users (premium_until_ms <= now)
  // are eligible to see or claim promotional offers.
  if (publicId && isValidPublicUserId(publicId)) {
    const uRes = await pool.query<{ premium_until_ms: string | null }>(
      `SELECT premium_until_ms FROM users WHERE id = $1`,
      [publicId],
    );
    const until = Number(uRes.rows[0]?.premium_until_ms ?? 0);
    if (Number.isFinite(until) && until > now) {
      return {
        eligible: false,
        reason: 'ACTIVE_PREMIUM',
        offer: null,
        serverNowMs: now,
      };
    }
  }

  const offerRes = await pool.query<PromotionalOfferRow>(
    `SELECT *
     FROM promotional_offers
     WHERE status = 'active'
       AND expires_at > now()
       AND claimed_count < max_claims
     ORDER BY created_at DESC
     LIMIT 1`,
  );
  const row = offerRes.rows[0];
  if (!row) {
    return { eligible: false, reason: 'NO_ACTIVE_OFFER', offer: null, serverNowMs: now };
  }

  if (publicId && isValidPublicUserId(publicId)) {
    const claimedRes = await pool.query<{ id: string }>(
      `SELECT id FROM promotional_offer_claims WHERE offer_id = $1 AND public_id = $2 LIMIT 1`,
      [row.id, publicId],
    );
    if (claimedRes.rows.length > 0) {
      return {
        eligible: false,
        reason: 'ALREADY_CLAIMED',
        offer: null,
        serverNowMs: now,
      };
    }
  }

  return {
    eligible: true,
    offer: serializeOffer(row, now),
    serverNowMs: now,
  };
}

/**
 * Verifies user + offer eligibility before launching a discount mobile-money checkout.
 */
export async function assertEligibleForDiscountOffer(args: {
  offerId: string;
  publicId: string;
}): Promise<PromotionalOfferDto> {
  const pool = getPool();
  if (!pool) {
    throw new HttpError(503, 'DATABASE_URL is not configured', 'NO_DATABASE');
  }
  await ensurePromotionalOffersTables();
  await sweepStaleOffers();

  const offerId = String(args.offerId ?? '').trim();
  const publicId = String(args.publicId ?? '').trim();
  if (!isValidPublicUserId(publicId)) {
    throw new HttpError(400, 'Kitambulisho cha akaunti si sahihi.', 'BAD_PUBLIC_ID');
  }

  const now = Date.now();
  const uRes = await pool.query<{ premium_until_ms: string | null }>(
    `SELECT premium_until_ms FROM users WHERE id = $1`,
    [publicId],
  );
  const until = Number(uRes.rows[0]?.premium_until_ms ?? 0);
  if (Number.isFinite(until) && until > now) {
    throw new HttpError(
      403,
      'Ofa hii ni kwa watumiaji wa bure na walioisha muda pekee.',
      'OFFER_FREE_OR_EXPIRED_ONLY',
    );
  }

  const res = await pool.query<PromotionalOfferRow>(
    `SELECT * FROM promotional_offers WHERE id = $1`,
    [offerId],
  );
  const row = res.rows[0];
  if (!row) {
    throw new HttpError(404, 'Ofa haipatikani.', 'OFFER_NOT_FOUND');
  }
  const offer = serializeOffer(row, now);
  if (offer.offerType !== 'discount') {
    throw new HttpError(400, 'Ofa hii ni ya bure, bonyeza kuchukua bure.', 'OFFER_IS_FREE');
  }
  if (offer.status !== 'active' || offer.remainingClaims <= 0 || offer.expiresAtMs <= now) {
    throw new HttpError(410, 'Pole! Ofa hii imekwisha muda au nafasi zimejaa.', 'OFFER_CLOSED');
  }

  const claimedRes = await pool.query(
    `SELECT id FROM promotional_offer_claims WHERE offer_id = $1 AND public_id = $2 LIMIT 1`,
    [offerId, publicId],
  );
  if (claimedRes.rows.length > 0) {
    throw new HttpError(409, 'Tayari umeshachukua ofa hii.', 'OFFER_ALREADY_CLAIMED');
  }

  return offer;
}

/**
 * Atomically claims a totally-free offer for an eligible (free/expired) user.
 * Automatically closes the offer once the final slot is claimed.
 */
export async function claimFreeOfferForUser(args: {
  offerId: string;
  publicId: string;
  phone?: string;
}): Promise<{
  offer: PromotionalOfferDto;
  premiumUntilMs: number;
  publicId: string;
  serverNowMs: number;
}> {
  const pool = getPool();
  if (!pool) {
    throw new HttpError(503, 'DATABASE_URL is not configured', 'NO_DATABASE');
  }
  await ensurePromotionalOffersTables();

  const offerId = String(args.offerId ?? '').trim();
  let publicId = String(args.publicId ?? '').trim();
  if (!isValidPublicUserId(publicId)) {
    throw new HttpError(400, 'Kitambulisho cha akaunti si sahihi.', 'BAD_PUBLIC_ID');
  }

  const registered = await registerPublicUser({
    publicId,
    profileUsername: publicId,
    phone: args.phone,
  });
  publicId = registered.publicId;

  const client = await pool.connect();
  try {
    await client.query('BEGIN');
    const now = Date.now();

    // Lock offer row first to guarantee zero over-claiming under concurrency.
    const offerRes = await client.query<PromotionalOfferRow>(
      `SELECT * FROM promotional_offers WHERE id = $1 FOR UPDATE`,
      [offerId],
    );
    const offerRow = offerRes.rows[0];
    if (!offerRow) {
      throw new HttpError(404, 'Ofa haipatikani.', 'OFFER_NOT_FOUND');
    }
    if (offerRow.offer_type !== 'free') {
      throw new HttpError(
        400,
        'Ofa hii ina punguzo la bei. Tumia kitufe cha kulipa.',
        'OFFER_REQUIRES_PAYMENT',
      );
    }

    const expiresAtMs = toMs(offerRow.expires_at);
    if (offerRow.status !== 'active' || expiresAtMs <= now) {
      if (offerRow.status === 'active' && expiresAtMs <= now) {
        await client.query(
          `UPDATE promotional_offers
           SET status = 'expired', closed_at = COALESCE(closed_at, now()), updated_at = now()
           WHERE id = $1`,
          [offerId],
        );
      }
      throw new HttpError(410, 'Pole! Muda wa ofa hii umekwisha.', 'OFFER_EXPIRED');
    }

    if (offerRow.claimed_count >= offerRow.max_claims) {
      await client.query(
        `UPDATE promotional_offers
         SET status = 'closed', closed_at = COALESCE(closed_at, now()), updated_at = now()
         WHERE id = $1`,
        [offerId],
      );
      throw new HttpError(
        410,
        'Pole! Nafasi zote za ofa hii zimekwisha chukuliwa.',
        'OFFER_EXHAUSTED',
      );
    }

    // Lock user row and enforce free/expired-only rule.
    const userRes = await client.query<{
      premium_until_ms: string | null;
      note: string | null;
    }>(`SELECT premium_until_ms, note FROM users WHERE id = $1 FOR UPDATE`, [publicId]);
    const existingUntil = Number(userRes.rows[0]?.premium_until_ms ?? 0);
    if (Number.isFinite(existingUntil) && existingUntil > now) {
      throw new HttpError(
        403,
        'Ofa hii ni kwa watumiaji wa bure na walioisha muda pekee.',
        'OFFER_FREE_OR_EXPIRED_ONLY',
      );
    }

    const existingClaim = await client.query(
      `SELECT id FROM promotional_offer_claims WHERE offer_id = $1 AND public_id = $2 LIMIT 1`,
      [offerId, publicId],
    );
    if (existingClaim.rows.length > 0) {
      throw new HttpError(409, 'Tayari umeshachukua ofa hii.', 'OFFER_ALREADY_CLAIMED');
    }

    const durationMs = Math.max(1, offerRow.grant_duration_minutes) * 60_000;
    const premiumUntilMs = Math.trunc(now + durationMs);
    const updatedNote = appendOfferNote(
      noteWithAdminGrant(userRes.rows[0]?.note ?? '', premiumUntilMs),
      offerId,
    );

    await client.query(
      `UPDATE users
       SET premium_until_ms = $2,
           note = $3,
           updated_at = now()
       WHERE id = $1`,
      [publicId, premiumUntilMs, updatedNote],
    );

    await client.query(
      `INSERT INTO promotional_offer_claims
        (offer_id, public_id, claim_type, amount_tzs, premium_until_ms)
       VALUES ($1, $2, 'free', 0, $3)`,
      [offerId, publicId, premiumUntilMs],
    );

    const updatedOffer = await incrementAndMaybeCloseOffer(client, offerId);

    await client.query('COMMIT');
    logger.info(
      {
        offerId,
        publicId,
        premiumUntilMs,
        claimedCount: updatedOffer.claimed_count,
        maxClaims: updatedOffer.max_claims,
        status: updatedOffer.status,
      },
      'promotional_offer_free_claimed',
    );
    return {
      offer: serializeOffer(updatedOffer, Date.now()),
      premiumUntilMs,
      publicId,
      serverNowMs: Date.now(),
    };
  } catch (err) {
    await client.query('ROLLBACK');
    throw err;
  } finally {
    client.release();
  }
}

/**
 * Called automatically when a paid discount offer order completes.
 * Idempotent per (offer_id, public_id) and closes the offer once max_claims is reached.
 */
export async function recordPaidOfferClaim(args: {
  offerId: string;
  publicId: string;
  orderId: string;
  amountTzs: number;
  premiumUntilMs: number;
}): Promise<void> {
  const pool = getPool();
  if (!pool) return;
  await ensurePromotionalOffersTables();

  const client = await pool.connect();
  try {
    await client.query('BEGIN');
    const offerRes = await client.query<PromotionalOfferRow>(
      `SELECT * FROM promotional_offers WHERE id = $1 FOR UPDATE`,
      [args.offerId],
    );
    if (offerRes.rows.length === 0) {
      await client.query('COMMIT');
      return;
    }

    const ins = await client.query(
      `INSERT INTO promotional_offer_claims
        (offer_id, public_id, claim_type, order_id, amount_tzs, premium_until_ms)
       VALUES ($1, $2, 'discount', $3, $4, $5)
       ON CONFLICT (offer_id, public_id) DO NOTHING
       RETURNING id`,
      [
        args.offerId,
        args.publicId,
        args.orderId,
        Math.max(0, Math.trunc(args.amountTzs)),
        Math.trunc(args.premiumUntilMs),
      ],
    );

    if (ins.rows.length > 0) {
      await incrementAndMaybeCloseOffer(client, args.offerId);
    }

    await client.query('COMMIT');
  } catch (err) {
    await client.query('ROLLBACK');
    logger.warn({ err, offerId: args.offerId, orderId: args.orderId }, 'record_paid_offer_claim_failed');
  } finally {
    client.release();
  }
}

async function incrementAndMaybeCloseOffer(
  client: PoolClient,
  offerId: string,
): Promise<PromotionalOfferRow> {
  const res = await client.query<PromotionalOfferRow>(
    `UPDATE promotional_offers
     SET claimed_count = claimed_count + 1,
         status = CASE
           WHEN claimed_count + 1 >= max_claims THEN 'closed'
           ELSE status
         END,
         closed_at = CASE
           WHEN claimed_count + 1 >= max_claims THEN COALESCE(closed_at, now())
           ELSE closed_at
         END,
         updated_at = now()
     WHERE id = $1
     RETURNING *`,
    [offerId],
  );
  return res.rows[0]!;
}

function appendOfferNote(note: string, offerId: string): string {
  const marker = `offer:${offerId}`;
  if (note.includes(marker)) return note;
  return note ? `${note} | ${marker}` : marker;
}
