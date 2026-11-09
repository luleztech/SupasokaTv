import { createHmac, timingSafeEqual } from 'crypto';
import { env } from '../config/env';
import { HttpError } from '../middleware/errorHandler';
import { logger } from '../lib/logger';
import {
  isInvalidPhonePaymentError,
  isMobileMoneyStkSendFailure,
  isPaymentApiThrottleError,
  isPaymentRateLimitError,
  isWalletRoutingPaymentError,
  paymentBusyUserMessage,
  paymentRateLimitUserMessage,
} from '../lib/paymentProviderErrors';
import {
  detectTzMobileNetwork,
  formatPhoneToIntl255,
  isHalotelLocalPhone,
  isSupportedSonicPushWallet,
  isVodacomMpesaLocalPhone,
  phoneCandidatesForSonicPesaApi,
  sonicDispatchChannel,
  sonicIntlPhoneFallback,
  toLocal0Digits,
  walletLabelForLocalPhone,
} from '../lib/tzPhone';
import { markPaymentStartSent } from './paymentStartCooldown';

const SONIC_API_BASE = 'https://api.sonicpesa.com/api/v1';
/**
 * Docs: Push USSD via create_order — gateway auto-detects wallet from MSISDN.
 * Keep under ~16s so Vodacom can fall through to Aurax without a long hang.
 */
const SONIC_CREATE_ORDER_TIMEOUT_MS = 16_000;

const SONIC_PAID_STATUSES = new Set([
  'SUCCESS',
  'COMPLETED',
  'PAID',
  'COMPLETE',
  'SUCCEEDED',
  'APPROVED',
  'CONFIRMED',
  'SETTLED',
  'SUCCESSFUL',
]);

export function getSonicPesaRequestHeaders(): Record<string, string> {
  const headers: Record<string, string> = {
    'Content-Type': 'application/json',
    'X-API-KEY': env.sonicPesaApiKey,
    Accept: 'application/json',
  };
  const secret = env.sonicPesaSecretKey.trim();
  if (secret) {
    // Sonic dashboard / error text vary: accept both header names.
    headers['X-SECRET-KEY'] = secret;
    headers['X-API-SECRET'] = secret;
  }
  return headers;
}

export function ensureSonicPesaConfigured(): void {
  if (!env.sonicPesaApiKey.trim()) {
    throw new HttpError(
      500,
      'SONICPESA_API_KEY is not configured on the server',
      'SONIC_KEY_MISSING',
    );
  }
}

async function gatewayFetchJson(
  url: string,
  init: RequestInit,
  timeoutMs = SONIC_CREATE_ORDER_TIMEOUT_MS,
): Promise<{ response: Response; data: Record<string, unknown> }> {
  const ctrl = new AbortController();
  const t = setTimeout(() => ctrl.abort(), timeoutMs);
  try {
    const res = await fetch(url, { ...init, signal: ctrl.signal });
    const text = await res.text();
    let data: Record<string, unknown> = {};
    try {
      data = (JSON.parse(text) as Record<string, unknown>) ?? {};
    } catch {
      data = { status: 'error', message: text.slice(0, 200) };
    }
    return { response: res, data };
  } finally {
    clearTimeout(t);
  }
}

export function extractSonicResponseMessage(data: Record<string, unknown>): string {
  const nest = data.data;
  const row =
    nest && typeof nest === 'object' && !Array.isArray(nest)
      ? (nest as Record<string, unknown>)
      : Array.isArray(nest) && nest.length > 0 && typeof nest[0] === 'object'
        ? (nest[0] as Record<string, unknown>)
        : null;
  for (const v of [
    data.message,
    data.error,
    data.detail,
    row?.message,
    row?.error,
  ]) {
    const s = String(v ?? '').trim();
    if (s) return s;
  }
  return '';
}

export function extractSonicResponseCode(data: Record<string, unknown>): string {
  const nest = data.data;
  const row =
    nest && typeof nest === 'object' && !Array.isArray(nest)
      ? (nest as Record<string, unknown>)
      : null;
  return String(
    data.resultcode ??
      data.result_code ??
      data.code ??
      row?.resultcode ??
      row?.result_code ??
      row?.code ??
      '',
  ).trim();
}

export function isSonicPushUssdSentMessage(message: string): boolean {
  const m = String(message ?? '').toLowerCase();
  return (
    /push ussd sent|ussd sent|sent to your phone|payment order created successfully/i.test(m) ||
    /you will receive a prompt|prompt sent|waiting for customer/i.test(m)
  );
}

export function isSonicInitiateSuccess(
  sonicData: Record<string, unknown> | null | undefined,
  httpResponse: Response,
): boolean {
  if (!sonicData || typeof sonicData !== 'object') return false;
  const responseMessage = extractSonicResponseMessage(sonicData);
  const responseCode = extractSonicResponseCode(sonicData);
  const orderId = extractSonicOrderId(sonicData);
  const st = String(sonicData.status ?? '')
    .toLowerCase()
    .trim();

  if (orderId && isSonicPushUssdSentMessage(responseMessage)) return true;

  // Explicit gateway failure — do not treat as started.
  if (st === 'error' || st === 'failed') return false;

  // "success" + order id is not enough when Sonic says the push itself was not sent.
  // HaloPesa / Yas were taking this path and the handset never got a prompt.
  if (isSonicStkSendFailure(responseMessage, responseCode) && !isSonicPushUssdSentMessage(responseMessage)) {
    return false;
  }

  // EaMax-compatible: status success / success:true + order_id means Push was accepted.
  // Do not reject solely on nested result codes (9009 etc.) when Sonic already minted an order —
  // that pattern was blocking Vodacom 079 after a real create.
  if (st === 'success' && orderId) return true;
  if (sonicData.success === true && orderId) return true;

  if (orderId && httpResponse.ok && isSonicPushUssdSentMessage(responseMessage)) return true;
  if (orderId && httpResponse.ok && st !== 'error' && st !== 'failed') return true;
  return false;
}

export function extractSonicOrderId(sonicData: Record<string, unknown>): string {
  const nest = sonicData.data;
  const row =
    nest && typeof nest === 'object' && !Array.isArray(nest)
      ? (nest as Record<string, unknown>)
      : Array.isArray(nest) && nest.length > 0 && typeof nest[0] === 'object'
        ? (nest[0] as Record<string, unknown>)
        : sonicData;
  return String(row.order_id ?? row.orderId ?? sonicData.order_id ?? sonicData.orderId ?? '').trim();
}

/**
 * Words that describe the API CALL ("the request worked"), not the payment. A
 * pending order answers `{ status: 'success', resultcode: '000', data: [{ payment_status:
 * 'PENDING' }] }` — reading that top-level word as "paid" unlocked channels for users
 * who had only tried to pay.
 */
const SONIC_API_CALL_WORDS = new Set(['SUCCESS', 'OK', 'TRUE', '1', 'ERROR', 'FALSE', '0']);

/**
 * The PAYMENT state of an order. Only fields that belong to the payment are read. A
 * top-level `status` counts only when the body has no payment row and the word is
 * not a generic "call succeeded" word.
 */
export function extractSonicPaymentStatus(statusData: Record<string, unknown>): string {
  const d = statusData.data;
  const nest = Array.isArray(d) ? d[0] : d && typeof d === 'object' ? d : null;
  const nestObj = nest && typeof nest === 'object' ? (nest as Record<string, unknown>) : null;
  const pick = (candidates: unknown[]): string => {
    for (const c of candidates) {
      if (c != null && typeof c !== 'object') {
        const s = String(c).toUpperCase().trim();
        if (s) return s;
      }
    }
    return '';
  };

  const fromRow = pick([
    nestObj?.payment_status,
    nestObj?.paymentStatus,
    nestObj?.transaction_status,
    nestObj?.transactionStatus,
    nestObj?.order_status,
    nestObj?.orderStatus,
  ]);
  if (fromRow) return fromRow;

  const fromTop = pick([
    statusData.payment_status,
    statusData.paymentStatus,
    statusData.transaction_status,
    statusData.transactionStatus,
    statusData.order_status,
    statusData.orderStatus,
  ]);
  if (fromTop) return fromTop;

  // A row-level generic `status` is still the order's own state.
  const rowStatus = pick([nestObj?.status]);
  if (rowStatus && !SONIC_API_CALL_WORDS.has(rowStatus)) return rowStatus;
  if (rowStatus === 'SUCCESS' && nestObj && (nestObj.order_id != null || nestObj.orderId != null)) {
    // Some gateways label a settled order's own row `success`.
    return 'SUCCESS';
  }

  // No payment row at all: a flat body whose `status` is a real payment word.
  if (!nestObj) {
    const flat = pick([statusData.status]);
    if (flat && !SONIC_API_CALL_WORDS.has(flat)) return flat;
  }
  return '';
}

/** A payment state that means the money arrived. Generic words (OK, TRUE, 1) never qualify. */
export function isSonicPaymentCompleted(rawUpper: string): boolean {
  if (!rawUpper) return false;
  return SONIC_PAID_STATUSES.has(String(rawUpper).toUpperCase().trim());
}

/**
 * Paid only when the order's own payment state says so. `success: true`, result code
 * 000 and a top-level "success" describe the API call and are deliberately ignored.
 */
export function isSonicRawPaymentCompleted(data: Record<string, unknown>): boolean {
  return isSonicPaymentCompleted(extractSonicPaymentStatus(data));
}
/**
 * SonicPesa requires the international 255XXXXXXXXX MSISDN for every supported
 * Tanzanian wallet. Keeping one canonical format prevents 061 HaloPesa and 079
 * M-Pesa requests from being mis-routed or retried as a second charge attempt.
 */
export function sonicBuyerPhonesForApi(localPhone: string): string[] {
  return phoneCandidatesForSonicPesaApi(localPhone);
}

/** Canonical SonicPesa API MSISDN: 255XXXXXXXXX. */
export function formatPhoneForSonicPesaApi(local0: string): string {
  return formatPhoneToIntl255(local0);
}

export function sonicPhoneCandidatesForApi(local0: string): string[] {
  return phoneCandidatesForSonicPesaApi(local0);
}

type SonicCreateStep = {
  endpoint: 'payment/create_order' | 'payment/create_order_simple';
  buyer_phone: string;
  timeoutMs: number;
  label: string;
  channel?: string;
};

/**
 * One SonicPesa create_order per Lipia sasa tap, with the wallet channel set so
 * the PIN prompt is actually pushed.
 * HaloPesa and Mixx/Yas: national `0…` + channel. A second step (international
 * `255…`, same channel) runs only when Sonic rejects that national number.
 * Vodacom and Airtel: international `255…` + MPESA / AIRTELMONEY. A second step
 * without a channel runs only when Sonic rejects the channel name.
 */
function buildSonicCreateSteps(localPhone: string): SonicCreateStep[] {
  const local0 = toLocal0Digits(localPhone);
  const network = detectTzMobileNetwork(local0);
  const phones = phoneCandidatesForSonicPesaApi(local0);
  const buyerPhone = phones[0] ?? formatPhoneToIntl255(local0);
  const channel = sonicDispatchChannel(local0);
  const primary: SonicCreateStep = {
    endpoint: 'payment/create_order',
    buyer_phone: buyerPhone,
    timeoutMs: SONIC_CREATE_ORDER_TIMEOUT_MS,
    label: channel ? `${network}/${channel}` : `${network}/auto`,
    ...(channel ? { channel } : {}),
  };
  if (network === 'halotel' || network === 'tigo_yas') {
    const intl = sonicIntlPhoneFallback(local0);
    if (!channel || !intl || intl === buyerPhone) return [primary];
    return [
      primary,
      {
        endpoint: 'payment/create_order',
        buyer_phone: intl,
        timeoutMs: SONIC_CREATE_ORDER_TIMEOUT_MS,
        label: `intl/${network}/${channel}`,
        channel,
      },
    ];
  }
  if (channel && (network === 'vodacom' || network === 'mo_mobile' || network === 'airtel')) {
    return [
      primary,
      {
        endpoint: 'payment/create_order',
        buyer_phone: buyerPhone,
        timeoutMs: SONIC_CREATE_ORDER_TIMEOUT_MS,
        label: `${network}/auto`,
      },
    ];
  }
  return [primary];
}

/** Test hook — mirrors production step builder without hitting SonicPesa API. */
export function buildSonicCreateStepsForTest(localPhone: string): SonicCreateStep[] {
  return buildSonicCreateSteps(localPhone);
}

function isSonicUssdBusy(responseMessage: string, responseCode: string): boolean {
  const code = String(responseCode ?? '').trim();
  const msg = String(responseMessage ?? '').toLowerCase();
  return code === '103' || /ongoing ussd|ussd session|session busy/i.test(msg);
}

async function postSonicCreateOrder(
  step: SonicCreateStep,
  args: {
    buyerEmail: string;
    buyerName: string;
    amountTzs: number;
    publicId?: string;
    planId?: string;
  },
): Promise<{ response: Response; data: Record<string, unknown> }> {
  const publicId = String(args.publicId ?? '').trim();
  const planId = String(args.planId ?? '').trim();
  const amount = Math.max(1, Math.trunc(Number(args.amountTzs) || 0));
  const payload: Record<string, unknown> = {
    buyer_email: args.buyerEmail,
    buyer_name: args.buyerName,
    buyer_phone: step.buyer_phone,
    amount,
    currency: 'TZS',
  };
  if (step.channel) {
    // Only set Sonic's documented channel field — do not also stamp provider/network/operator
    // with the same string (some gateways reject unknown operator enums and block Halopesa/Airtel).
    payload.channel = step.channel;
  }
  // Attach identity so webhooks can recover premium even if local intent insert raced.
  if (publicId || planId) {
    payload.metadata = {
      ...(publicId ? { external_id: publicId, public_id: publicId } : {}),
      ...(planId ? { plan_id: planId } : {}),
    };
  }
  return gatewayFetchJson(
    `${SONIC_API_BASE}/${step.endpoint}`,
    {
      method: 'POST',
      headers: getSonicPesaRequestHeaders(),
      body: JSON.stringify(payload),
    },
    step.timeoutMs,
  );
}


export function isSonicStkSendFailure(rawMessage: string, rawCode: string): boolean {
  return isMobileMoneyStkSendFailure(rawMessage, rawCode);
}

/** Swahili user-facing message for SonicPesa checkout failures — all TZ networks. */
export function mapSonicInitiateUserError(
  localPhone: string,
  rawMessage: string,
  rawCode: string,
): string {
  const code = String(rawCode ?? '').trim();
  const msg = String(rawMessage || '').trim();
  const hayajatumika = /hayajatumika|hayajaweza kutumika|hayajaweza kutuma/i.test(msg);
  const wallet = walletLabelForLocalPhone(localPhone);
  if (isPaymentRateLimitError(msg, code)) {
    return paymentRateLimitUserMessage();
  }
  if (isPaymentApiThrottleError(msg, code)) {
    return paymentBusyUserMessage();
  }
  if (code === '103' || /ongoing ussd/i.test(msg)) {
    return 'Simu yako ina USSD nyingine zinazoendelea. Funga dirisha la malipo/USSD kwenye simu, subiri sekunde 30, kisha jaribu tena.';
  }
  if (isSonicStkSendFailure(msg, code) || hayajatumika) {
    if (isHalotelLocalPhone(localPhone)) {
      return 'Halopesa (061–063) haikupokea ombi. Hakikisha nambari ni sahihi, una salio, na mtandao wa Halopesa unafanya kazi, kisha jaribu tena.';
    }
    const network = detectTzMobileNetwork(toLocal0Digits(localPhone));
    if (network === 'airtel') {
      return 'Hatukuweza kutuma ombi la Airtel Money kwenye simu yako. Hakikisha nambari ni sahihi (066/068/069/078), una salio, na Airtel Money inafanya kazi, kisha jaribu tena.';
    }
    if (network === 'tigo_yas') {
      return 'Hatukuweza kutuma ombi la TigoPesa/Mixx (Yas) kwenye simu yako. Hakikisha nambari ni sahihi (065/067/070/071/077), una salio, na TigoPesa inafanya kazi, kisha jaribu tena.';
    }
    if (network === 'vodacom' || isVodacomMpesaLocalPhone(localPhone)) {
      return 'Hatukuweza kutuma ombi la M-Pesa (Vodacom) kwenye simu yako. Hakikisha nambari 074, 075, 076 au 079 ni sahihi, una salio, na M-Pesa inafanya kazi, kisha jaribu tena.';
    }
    if (network === 'ttcl' || network === 'smile' || network === 'cootel') {
      return `Hatukuweza kutuma ombi la ${wallet} kwenye simu yako. Hakikisha nambari ni sahihi, una salio, na mtandao wa pesa unafanya kazi, kisha jaribu tena.`;
    }
    return `Hatukuweza kutuma ombi la ${wallet} kwenye simu yako. Hakikisha nambari ni sahihi, una salio, na mtandao wa pesa unafanya kazi, kisha jaribu tena.`;
  }
  if (
    /invalid phone|invalid msisdn|wrong number|invalid.*msisdn|nambari.*si sahihi|si sahihi.*nambari/i.test(
      `${msg} ${code}`,
    )
  ) {
    return 'Hatukuweza kutuma ombi kwa nambari hii. Hakikisha unaandika nambari yako kamili ya simu ukianza na 0 (mfano 0712345678), una M-Pesa/Tigo/Airtel/Halopesa, na jaribu tena.';
  }
  if (!isSupportedSonicPushWallet(localPhone)) {
    return `Nambari hii (${wallet}) huenda isitumie Push USSD. Tumia M-Pesa (074–079), Tigo/Yas (065/067/070/071/077), Airtel (066/068/069/078) au Halopesa (061–063).`;
  }
  return msg || 'Malipo hayajatumika. Jaribu tena baada ya muda mfupi.';
}

export type SonicCreateResult = {
  ok: boolean;
  orderId: string;
  message: string;
  raw: Record<string, unknown>;
  errorMessage?: string;
  errorCode?: string;
};

export async function tryCreateSonicOrder(args: {
  buyerEmail: string;
  buyerName: string;
  localPhone: string;
  amountTzs: number;
  publicId?: string;
  planId?: string;
}): Promise<SonicCreateResult> {
  ensureSonicPesaConfigured();
  const local0 = toLocal0Digits(args.localPhone);
  const network = detectTzMobileNetwork(local0);
  const amountTzs = Math.max(1, Math.trunc(Number(args.amountTzs) || 0));
  const steps: SonicCreateStep[] = buildSonicCreateSteps(local0);
  let last: { response: Response; data: Record<string, unknown> } = {
    response: new Response(null, { status: 500 }),
    data: { status: 'error', message: 'Failed to start SonicPesa payment' },
  };

  logger.info(
    { network, wallet: walletLabelForLocalPhone(local0), steps: steps.map((s) => s.label) },
    'sonic_create_begin',
  );

  for (let i = 0; i < steps.length; i++) {
    const step = steps[i]!;
    try {
      last = await postSonicCreateOrder(step, { ...args, amountTzs });
      const responseMessage = extractSonicResponseMessage(last.data);
      const responseCode = extractSonicResponseCode(last.data);

      // Do not auto-retry USSD-busy — a second create_order burns Sonic quota.
      if (isSonicUssdBusy(responseMessage, responseCode)) {
        return {
          ok: false,
          orderId: '',
          message: responseMessage,
          raw: last.data,
          errorMessage: mapSonicInitiateUserError(args.localPhone, responseMessage, responseCode),
          errorCode: responseCode || '103',
        };
      }

      if (isSonicInitiateSuccess(last.data, last.response)) {
        const orderId = extractSonicOrderId(last.data);
        // Trust gateway success + order id (same as EaMax). Push-sent wording is ideal
        // but not required — rejecting here left Vodacom 079 stuck after a valid create.
        if (orderId) {
          logger.info(
            { orderId, network, step: step.label, phone: step.buyer_phone, channel: step.channel ?? 'auto' },
            'sonic_create_ok',
          );
          markPaymentStartSent(local0, orderId, 'sonicpesa');
          return {
            ok: true,
            orderId,
            message: String(
              last.data.message ??
                'Payment order created successfully! Push USSD sent to your phone.',
            ),
            raw: last.data,
          };
        }
      }

      const errorMessage = responseMessage || 'Failed to start SonicPesa payment';
      const errorCode = responseCode;
      logger.warn(
        { network, step: step.label, errorMessage, errorCode, phone: step.buyer_phone },
        'sonic_create_step_failed',
      );
      if (isPaymentRateLimitError(errorMessage, errorCode)) {
        return {
          ok: false,
          orderId: '',
          message: paymentRateLimitUserMessage(),
          raw: last.data,
          errorMessage: paymentRateLimitUserMessage(),
          errorCode: 'PAYMENT_RATE_LIMIT',
        };
      }
      if (isPaymentApiThrottleError(errorMessage, errorCode)) {
        return {
          ok: false,
          orderId: '',
          message: paymentBusyUserMessage(),
          raw: last.data,
          errorMessage: paymentBusyUserMessage(),
          errorCode: 'PAYMENT_BUSY',
        };
      }
      // Second step only when the number or the wallet name was rejected.
      // An STK/PIN failure stops here so we do not open a second charge.
      if (
        i === 0 &&
        i < steps.length - 1 &&
        (isInvalidPhonePaymentError(errorMessage, errorCode) ||
          isWalletRoutingPaymentError(errorMessage, errorCode))
      ) {
        continue;
      }
      break;
    } catch (e) {
      const msg = e instanceof Error ? e.message : String(e);
      // Abort means the request was already in flight — the PIN may be on the phone.
      const aborted = /abort|timeout|timed out/i.test(msg);
      // Connect/DNS failures happen before the gateway accepts the order.
      const unreachable = /fetch failed|econnreset|econnrefused|enotfound|network/i.test(msg);
      const code = aborted ? 'GATEWAY_TIMEOUT' : unreachable ? 'GATEWAY_UNREACHABLE' : 'GATEWAY_ERROR';
      last = {
        response: new Response(null, { status: aborted || unreachable ? 504 : 502 }),
        data: {
          status: 'error',
          message: aborted ? 'SonicPesa gateway timeout' : msg,
          code,
        },
      };
      logger.warn(
        { network, step: step.label, err: msg, aborted, unreachable },
        'sonic_create_step_exception',
      );
      if (aborted || unreachable) {
        return {
          ok: false,
          orderId: '',
          message: aborted ? 'SonicPesa gateway timeout' : msg,
          raw: last.data,
          errorMessage: aborted
            ? 'Ombi la PIN linaweza kuwa limetumwa kwenye simu yako. Angalia dirisha la PIN.'
            : paymentBusyUserMessage(),
          errorCode: code,
        };
      }
      break;
    }
  }

  const errorMessage = extractSonicResponseMessage(last.data) || 'Failed to start SonicPesa payment';
  const errorCode = extractSonicResponseCode(last.data) || String(last.data.code ?? '');
  if (isPaymentRateLimitError(errorMessage, errorCode)) {
    return {
      ok: false,
      orderId: '',
      message: paymentRateLimitUserMessage(),
      raw: last.data,
      errorMessage: paymentRateLimitUserMessage(),
      errorCode: 'PAYMENT_RATE_LIMIT',
    };
  }
  if (
    isPaymentApiThrottleError(errorMessage, errorCode) ||
    errorCode === 'GATEWAY_TIMEOUT' ||
    /gateway timeout|timed out|abort/i.test(errorMessage)
  ) {
    return {
      ok: false,
      orderId: '',
      message: paymentBusyUserMessage(),
      raw: last.data,
      errorMessage: paymentBusyUserMessage(),
      errorCode: errorCode === 'GATEWAY_TIMEOUT' ? 'GATEWAY_TIMEOUT' : 'PAYMENT_BUSY',
    };
  }
  logger.warn({ network, errorMessage, errorCode }, 'sonic_create_failed');
  return {
    ok: false,
    orderId: '',
    message: errorMessage,
    raw: last.data,
    errorMessage: mapSonicInitiateUserError(args.localPhone, errorMessage, errorCode),
    errorCode,
  };
}

export async function createSonicOrder(args: {
  buyerEmail: string;
  buyerName: string;
  localPhone: string;
  amountTzs: number;
}): Promise<{
  orderId: string;
  message: string;
  raw: Record<string, unknown>;
}> {
  const out = await tryCreateSonicOrder(args);
  if (!out.ok) {
    throw new HttpError(400, out.errorMessage ?? 'Failed to start SonicPesa payment', 'SONIC_CREATE_FAILED');
  }
  return { orderId: out.orderId, message: out.message, raw: out.raw };
}

export async function fetchSonicOrderStatus(orderId: string): Promise<{
  ok: boolean;
  paymentStatus: string;
  raw: Record<string, unknown>;
}> {
  ensureSonicPesaConfigured();
  const { response, data } = await gatewayFetchJson(`${SONIC_API_BASE}/payment/order_status`, {
    method: 'POST',
    headers: getSonicPesaRequestHeaders(),
    body: JSON.stringify({ order_id: orderId }),
  });
  const ps = extractSonicPaymentStatus(data);
  return { ok: response.ok, paymentStatus: ps, raw: data };
}

function timingSafeEqualHexOrString(a: string, b: string): boolean {
  const x = a.trim().toLowerCase();
  const y = b.trim().toLowerCase();
  const xa = x.includes('=') ? (x.split('=').pop()?.trim() ?? x) : x;
  const yb = y.includes('=') ? (y.split('=').pop()?.trim() ?? y) : y;
  if (xa.length !== yb.length) return false;
  try {
    const bx = Buffer.from(xa, 'hex');
    const by = Buffer.from(yb, 'hex');
    if (bx.length > 0 && bx.length === by.length && bx.length === xa.length / 2) {
      return timingSafeEqual(bx, by);
    }
  } catch {
    /* fall through */
  }
  const bufA = Buffer.from(xa, 'utf8');
  const bufB = Buffer.from(yb, 'utf8');
  if (bufA.length !== bufB.length) return false;
  return timingSafeEqual(bufA, bufB);
}

export function verifySonicPesaWebhookHmac(rawBodyString: string, headerValue: string | undefined): boolean {
  const secret = env.sonicPesaWebhookSecret.trim();
  if (!secret || typeof headerValue !== 'string' || !headerValue.trim()) return false;
  if (!rawBodyString.length) return false;
  const expected = createHmac('sha256', secret).update(rawBodyString, 'utf8').digest('hex');
  return (
    timingSafeEqualHexOrString(headerValue, expected) ||
    timingSafeEqualHexOrString(headerValue, `sha256=${expected}`)
  );
}

export function extractSonicWebhookPaid(payload: Record<string, unknown>): {
  orderId: string | null;
  paid: boolean;
} {
  const d = payload.data;
  const nest =
    d && typeof d === 'object' && !Array.isArray(d)
      ? (d as Record<string, unknown>)
      : Array.isArray(d) && d.length > 0 && typeof d[0] === 'object'
        ? (d[0] as Record<string, unknown>)
        : null;
  const orderId = String(
    payload.order_id ??
      payload.orderId ??
      nest?.order_id ??
      nest?.orderId ??
      payload.reference ??
      payload.reference_id ??
      payload.invoice_id ??
      nest?.reference ??
      '',
  ).trim();

  // Payment-level fields only. A bare top-level "success" (or result code 000 with a
  // "success" message) only says the callback itself was well formed.
  const st = extractSonicPaymentStatus(payload);
  const ev = String(payload.event ?? payload.type ?? '')
    .toLowerCase()
    .trim();
  let paid = isSonicPaymentCompleted(st);
  if (!paid && !st && ev) {
    paid =
      ev === 'payment.success' ||
      ev === 'payment.completed' ||
      ev === 'payment_completed' ||
      ev === 'payment.paid' ||
      ev === 'order.paid' ||
      ev === 'order.completed' ||
      ev === 'invoice.paid' ||
      ev === 'charge.succeeded' ||
      ev === 'transaction.success';
  }  return { orderId: orderId || null, paid };
}
