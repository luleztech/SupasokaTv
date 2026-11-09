import { getPool } from '../db/pool';
import { HttpError } from '../middleware/errorHandler';
import { logger } from '../lib/logger';
import { activatePremiumForUser } from './premiumActivation';
import { ensurePaymentIntentsTable, getIntent } from './paymentIntents';
import { pollUnifiedPaymentStatus } from './unifiedPayments';
import { sendPushToUser } from './pushNotifications';

/** Tanzania calendar day, same basis as the revenue cards. */
const TZ = 'Africa/Dar_es_Salaam';

const FAILED_STATUSES = ['FAILED', 'CANCELLED', 'EXPIRED', 'REJECTED', 'ERROR'];

/**
 * A paid order that never unlocked the viewer, or a pending order old enough that the
 * webhook may have been missed. These are the rows an admin should look at.
 */
function attentionSql(alias: string, statusExpr: string): string {
  return `(
  ${alias}.activated_at_ms IS NULL
  AND ${alias}.public_id IS NOT NULL
  AND ${statusExpr} NOT IN ('FAILED','CANCELLED','EXPIRED','REJECTED','ERROR')
  AND ${alias}.created_at > now() - interval '14 days'
  AND (${statusExpr} = 'COMPLETED' OR ${alias}.created_at < now() - interval '2 minutes')
)`;
}

const NEEDS_ATTENTION_SQL = attentionSql('pi', "UPPER(COALESCE(pi.status, 'PENDING'))");

export type AdminPaymentFilter = 'all' | 'paid' | 'pending' | 'attention' | 'failed';

export type AdminPaymentRow = {
  /** SonicPesa order / transaction id. */
  orderId: string;
  /** Extra reference found in the provider payload (receipt, reference, transaction id). */
  providerReference: string | null;
  publicId: string | null;
  userName: string | null;
  phone: string | null;
  userNumber: string | null;
  planId: string | null;
  planLabel: string | null;
  amountTzs: number;
  provider: string | null;
  status: string;
  providerStatus: string | null;
  /** True once this payment has upgraded the viewer. */
  unlocked: boolean;
  needsAttention: boolean;
  activatedAtMs: number | null;
  premiumGrantedUntilMs: number | null;
  userPremiumUntilMs: number | null;
  approvedByAdmin: boolean;
  createdAtMs: number;
  updatedAtMs: number;
};

type DbRow = {
  order_id: string;
  public_id: string | null;
  plan_id: string | null;
  amount_tzs: string | number | null;
  buyer_phone: string | null;
  payment_provider: string | null;
  status: string;
  provider_status: string | null;
  activated_at_ms: string | null;
  premium_granted_until_ms: string | null;
  provider_payload: unknown;
  created_at: Date;
  updated_at: Date;
  profile_username: string | null;
  legacy_user_id: string | null;
  user_premium_until_ms: string | null;
  plan_label: string | null;
  needs_attention: boolean;
};

const SELECT_COLUMNS = `
  pi.order_id, pi.public_id, pi.plan_id, pi.amount_tzs, pi.buyer_phone, pi.payment_provider,
  pi.status, pi.provider_status, pi.activated_at_ms, pi.premium_granted_until_ms,
  pi.provider_payload, pi.created_at, pi.updated_at,
  u.profile_username, u.legacy_user_id, u.premium_until_ms AS user_premium_until_ms,
  mp.label AS plan_label,
  ${NEEDS_ATTENTION_SQL} AS needs_attention`;

const FROM_SQL = `
  FROM payment_intents pi
  LEFT JOIN users u ON u.id = pi.public_id
  LEFT JOIN malipo_plans mp ON mp.id = pi.plan_id`;

function num(v: string | number | null | undefined): number | null {
  if (v == null) return null;
  const n = Number(v);
  return Number.isFinite(n) ? n : null;
}

function ms(d: Date | string | null | undefined): number {
  if (d instanceof Date) return d.getTime();
  if (typeof d === 'string') {
    const n = Date.parse(d);
    return Number.isFinite(n) ? n : 0;
  }
  return 0;
}

/** Best-effort receipt / reference from whatever the gateway stored. */
function referenceFromPayload(payload: unknown, orderId: string): string | null {
  if (!payload || typeof payload !== 'object') return null;
  const seen: Array<Record<string, unknown>> = [];
  const root = payload as Record<string, unknown>;
  seen.push(root);
  const data = root.data;
  if (data && typeof data === 'object') {
    if (Array.isArray(data)) {
      for (const d of data) if (d && typeof d === 'object') seen.push(d as Record<string, unknown>);
    } else {
      seen.push(data as Record<string, unknown>);
    }
  }
  const keys = [
    'transaction_id', 'transactionId', 'transid', 'trans_id', 'receipt', 'receipt_number',
    'mpesa_receipt', 'reference', 'reference_id', 'referenceId', 'payment_reference',
  ];
  for (const obj of seen) {
    for (const k of keys) {
      const v = obj[k];
      if (v != null && typeof v !== 'object') {
        const s = String(v).trim();
        if (s && s !== orderId) return s;
      }
    }
  }
  return null;
}

function mapRow(r: DbRow): AdminPaymentRow {
  const publicId = r.public_id;
  const typedName = String(r.profile_username ?? '').trim();
  const userName = typedName && typedName !== publicId ? typedName : null;
  const activatedAtMs = num(r.activated_at_ms);
  return {
    orderId: r.order_id,
    providerReference: referenceFromPayload(r.provider_payload, r.order_id),
    publicId,
    userName,
    phone: r.buyer_phone,
    userNumber: r.legacy_user_id,
    planId: r.plan_id,
    planLabel: r.plan_label,
    amountTzs: num(r.amount_tzs) ?? 0,
    provider: r.payment_provider,
    status: String(r.status ?? 'PENDING').toUpperCase(),
    providerStatus: r.provider_status,
    unlocked: activatedAtMs != null,
    needsAttention: r.needs_attention === true,
    activatedAtMs,
    premiumGrantedUntilMs: num(r.premium_granted_until_ms),
    userPremiumUntilMs: num(r.user_premium_until_ms),
    approvedByAdmin:
      String(r.provider_status ?? '').toUpperCase() === 'ADMIN_APPROVED' ||
      (r.provider_payload != null &&
        typeof r.provider_payload === 'object' &&
        (r.provider_payload as Record<string, unknown>).adminApprovedAtMs != null),
    createdAtMs: ms(r.created_at),
    updatedAtMs: ms(r.updated_at),
  };
}

function requirePool() {
  const pool = getPool();
  if (!pool) throw new HttpError(503, 'DATABASE_URL is not configured', 'NO_DATABASE');
  return pool;
}

export type AdminPaymentsSummary = {
  total: number;
  paid: number;
  pending: number;
  failed: number;
  attention: number;
  collectedTzs: number;
  todayTzs: number;
  todayCount: number;
  weekTzs: number;
  monthTzs: number;
};

export async function fetchAdminPaymentsSummary(): Promise<AdminPaymentsSummary> {
  const pool = requirePool();
  await ensurePaymentIntentsTable();
  const res = await pool.query<{
    total: string;
    paid: string;
    pending: string;
    failed: string;
    attention: string;
    collected: string;
    today_tzs: string;
    today_count: string;
    week_tzs: string;
    month_tzs: string;
  }>(
    `WITH base AS (
       SELECT pi.*,
              UPPER(COALESCE(pi.status, 'PENDING')) AS st,
              COALESCE(to_timestamp(pi.activated_at_ms / 1000.0), pi.updated_at) AS paid_at
       FROM payment_intents pi
     )
     SELECT
       COUNT(*)::text AS total,
       COUNT(*) FILTER (WHERE st = 'COMPLETED')::text AS paid,
       COUNT(*) FILTER (WHERE st NOT IN ('COMPLETED','FAILED','CANCELLED','EXPIRED','REJECTED','ERROR'))::text AS pending,
       COUNT(*) FILTER (WHERE st IN ('FAILED','CANCELLED','EXPIRED','REJECTED','ERROR'))::text AS failed,
       COUNT(*) FILTER (WHERE ${attentionSql('base', 'base.st')})::text AS attention,
       COALESCE(SUM(amount_tzs) FILTER (WHERE st = 'COMPLETED' AND amount_tzs > 0), 0)::text AS collected,
       COALESCE(SUM(amount_tzs) FILTER (WHERE st = 'COMPLETED' AND amount_tzs > 0
         AND DATE(timezone('${TZ}', paid_at)) = DATE(timezone('${TZ}', now()))), 0)::text AS today_tzs,
       COUNT(*) FILTER (WHERE st = 'COMPLETED' AND amount_tzs > 0
         AND DATE(timezone('${TZ}', paid_at)) = DATE(timezone('${TZ}', now())))::text AS today_count,
       COALESCE(SUM(amount_tzs) FILTER (WHERE st = 'COMPLETED' AND amount_tzs > 0
         AND paid_at > now() - interval '7 days'), 0)::text AS week_tzs,
       COALESCE(SUM(amount_tzs) FILTER (WHERE st = 'COMPLETED' AND amount_tzs > 0
         AND paid_at > now() - interval '30 days'), 0)::text AS month_tzs
     FROM base`,
  );
  const r = res.rows[0];
  const n = (v: string | undefined) => Number(v ?? '0') || 0;
  return {
    total: n(r?.total),
    paid: n(r?.paid),
    pending: n(r?.pending),
    failed: n(r?.failed),
    attention: n(r?.attention),
    collectedTzs: n(r?.collected),
    todayTzs: n(r?.today_tzs),
    todayCount: n(r?.today_count),
    weekTzs: n(r?.week_tzs),
    monthTzs: n(r?.month_tzs),
  };
}

function filterWhere(filter: AdminPaymentFilter): string {
  switch (filter) {
    case 'paid':
      return `UPPER(COALESCE(pi.status, 'PENDING')) = 'COMPLETED'`;
    case 'pending':
      return `UPPER(COALESCE(pi.status, 'PENDING')) NOT IN ('COMPLETED','FAILED','CANCELLED','EXPIRED','REJECTED','ERROR')`;
    case 'failed':
      return `UPPER(COALESCE(pi.status, 'PENDING')) IN ('FAILED','CANCELLED','EXPIRED','REJECTED','ERROR')`;
    case 'attention':
      return NEEDS_ATTENTION_SQL;
    default:
      return 'TRUE';
  }
}

export async function listAdminPayments(opts: {
  filter?: AdminPaymentFilter;
  q?: string;
  limit?: number;
  offset?: number;
}): Promise<{ items: AdminPaymentRow[]; total: number; summary: AdminPaymentsSummary }> {
  const pool = requirePool();
  await ensurePaymentIntentsTable();
  const filter = opts.filter ?? 'all';
  const limit = Math.max(1, Math.min(200, Math.trunc(opts.limit ?? 40)));
  const offset = Math.max(0, Math.trunc(opts.offset ?? 0));
  const q = String(opts.q ?? '').trim();

  const params: unknown[] = [];
  let search = '';
  if (q) {
    params.push(`%${q.replace(/[%_\\]/g, (c) => `\\${c}`)}%`);
    const digits = q.replace(/\D/g, '');
    let phoneClause = '';
    if (digits.length >= 6) {
      // 0712… / 255712… / +255712… all match the same tail.
      params.push(`%${digits.replace(/^(255|0)/, '')}%`);
      phoneClause = ` OR pi.buyer_phone ILIKE $2 OR u.legacy_user_id ILIKE $2`;
    }
    search = ` AND (pi.order_id ILIKE $1 OR pi.public_id ILIKE $1 OR u.profile_username ILIKE $1
      OR pi.buyer_phone ILIKE $1 OR u.legacy_user_id ILIKE $1${phoneClause})`;
  }
  const where = `WHERE ${filterWhere(filter)}${search}`;

  const [rows, count, summary] = await Promise.all([
    pool.query<DbRow>(
      `SELECT ${SELECT_COLUMNS} ${FROM_SQL} ${where}
       ORDER BY pi.created_at DESC
       LIMIT ${limit} OFFSET ${offset}`,
      params,
    ),
    pool.query<{ n: string }>(`SELECT COUNT(*)::text AS n ${FROM_SQL} ${where}`, params),
    fetchAdminPaymentsSummary(),
  ]);

  return {
    items: rows.rows.map(mapRow),
    total: Number(count.rows[0]?.n ?? '0') || 0,
    summary,
  };
}

export async function getAdminPayment(orderId: string): Promise<(AdminPaymentRow & { providerPayload: unknown }) | null> {
  const pool = requirePool();
  await ensurePaymentIntentsTable();
  const res = await pool.query<DbRow>(
    `SELECT ${SELECT_COLUMNS} ${FROM_SQL} WHERE pi.order_id = $1 LIMIT 1`,
    [orderId],
  );
  const row = res.rows[0];
  if (!row) return null;
  return { ...mapRow(row), providerPayload: row.provider_payload ?? null };
}

/**
 * Admin confirms the money arrived (for example it is in the SonicPesa dashboard but the
 * webhook never reached us). Upgrades the viewer for the plan's duration exactly once.
 */
export async function approveAdminPayment(orderId: string, adminNote?: string): Promise<{
  payment: AdminPaymentRow;
  premiumUntilMs: number;
  alreadyUnlocked: boolean;
}> {
  const pool = requirePool();
  const id = String(orderId ?? '').trim();
  if (!id) throw new HttpError(400, 'orderId is required', 'MISSING_ORDER_ID');

  const intent = await getIntent(id);
  if (!intent) throw new HttpError(404, 'Payment not found', 'PAYMENT_NOT_FOUND');
  if (!intent.public_id) {
    throw new HttpError(400, 'Payment has no user attached', 'PAYMENT_NO_USER');
  }
  if (!intent.plan_id) {
    throw new HttpError(400, 'Payment has no package attached', 'PAYMENT_NO_PLAN');
  }

  const alreadyUnlocked = intent.activated_at_ms != null || intent.premium_granted_until_ms != null;

  const note = (adminNote ?? '').trim();
  const out = await activatePremiumForUser({
    publicId: intent.public_id,
    planId: intent.plan_id,
    phone: intent.buyer_phone ?? undefined,
    orderId: id,
    amountTzs: intent.amount_tzs != null ? Number(intent.amount_tzs) : null,
    note: note ? `admin_approved:${note.slice(0, 80)}` : 'admin_approved',
  });

  await pool.query(
    `UPDATE payment_intents
     SET status = 'COMPLETED',
         payment_verified_at_ms = COALESCE(payment_verified_at_ms, $2::bigint),
         provider_status = CASE WHEN activated_at_ms IS NULL OR provider_status IS NULL OR provider_status = ''
           THEN 'ADMIN_APPROVED' ELSE provider_status END,
         provider_payload = COALESCE(provider_payload, '{}'::jsonb) || jsonb_build_object(
           'adminApprovedAtMs', $2::bigint, 'adminNote', $3::text),
         updated_at = now()
     WHERE order_id = $1`,
    [id, Date.now(), note],
  );

  logger.info({ orderId: id, publicId: out.publicId, premiumUntilMs: out.premiumUntilMs, alreadyUnlocked }, 'admin_payment_approved');

  if (!alreadyUnlocked) {
    void sendPushToUser({
      publicId: out.publicId,
      title: 'Malipo yamethibitishwa',
      body: 'Umefanikiwa kufungua channel zote. Karibu Supasoka!',
    }).catch((err: unknown) => {
      logger.warn({ orderId: id, err: err instanceof Error ? err.message : String(err) }, 'admin_approve_push_skipped');
    });
  }

  const payment = await getAdminPayment(id);
  if (!payment) throw new HttpError(500, 'Payment vanished after approval', 'PAYMENT_MISSING');
  return { payment, premiumUntilMs: out.premiumUntilMs, alreadyUnlocked };
}

/** Admin marks an order as not paid. Refuses once the viewer has already been upgraded. */
export async function rejectAdminPayment(orderId: string, reason?: string): Promise<AdminPaymentRow> {
  const pool = requirePool();
  const id = String(orderId ?? '').trim();
  const intent = await getIntent(id);
  if (!intent) throw new HttpError(404, 'Payment not found', 'PAYMENT_NOT_FOUND');
  if (intent.activated_at_ms != null || intent.premium_granted_until_ms != null) {
    throw new HttpError(409, 'Payment already upgraded the user — cannot reject', 'PAYMENT_ALREADY_UNLOCKED');
  }
  await pool.query(
    `UPDATE payment_intents
     SET status = 'REJECTED',
         provider_status = 'ADMIN_REJECTED',
         provider_payload = COALESCE(provider_payload, '{}'::jsonb) || jsonb_build_object(
           'adminRejectedAtMs', $2::bigint, 'adminNote', $3::text),
         updated_at = now()
     WHERE order_id = $1`,
    [id, Date.now(), String(reason ?? '').trim().slice(0, 120)],
  );
  logger.info({ orderId: id }, 'admin_payment_rejected');
  const payment = await getAdminPayment(id);
  if (!payment) throw new HttpError(500, 'Payment vanished', 'PAYMENT_MISSING');
  return payment;
}

/** Ask the gateway for the live status. Unlocks the viewer when SonicPesa says it is paid. */
export async function refreshAdminPayment(orderId: string): Promise<{
  payment: AdminPaymentRow;
  gatewayStatus: string;
}> {
  const id = String(orderId ?? '').trim();
  if (!id) throw new HttpError(400, 'orderId is required', 'MISSING_ORDER_ID');
  const before = await getIntent(id);
  if (!before) throw new HttpError(404, 'Payment not found', 'PAYMENT_NOT_FOUND');
  let gatewayStatus = '';
  try {
    const out = await pollUnifiedPaymentStatus(id);
    gatewayStatus = String(out.status ?? '').toUpperCase();
  } catch (e) {
    gatewayStatus = 'UNKNOWN';
    logger.warn({ orderId: id, err: e instanceof Error ? e.message : String(e) }, 'admin_payment_refresh_failed');
  }
  const payment = await getAdminPayment(id);
  if (!payment) throw new HttpError(500, 'Payment vanished', 'PAYMENT_MISSING');
  return { payment, gatewayStatus };
}

export { FAILED_STATUSES };
