import { logger } from '../lib/logger';
import { sendPushToRawTopic } from './pushNotifications';

const LIVESCORE_BASE = 'https://prod-public-api.livescore.com/v1/api/app';
const TEAM_ICON_BASE = 'https://storage.livescore.com/images/team/medium/';
const COMP_BADGE_BASE = 'https://storage.livescore.com/images/competition/high/';
const FLAG_BASE = 'https://storage.livescore.com/images/flag/';
/** East Africa Time (Tanzania = UTC+3). */
const EAT_OFFSET_HOURS = 3;
const FETCH_TIMEOUT_MS = 10_000;

export type RatibaMatchStatus = 'live' | 'upcoming' | 'finished' | 'postponed';

export type RatibaTeam = {
  id: string;
  name: string;
  shortName: string;
  logoUrl: string;
  colorHex: string;
};

export type RatibaMatch = {
  id: string;
  leagueId: string;
  leagueName: string;
  countryName: string;
  countryCode: string;
  leagueBadgeUrl: string;
  countryFlagUrl: string;
  isTanzania: boolean;
  priority: number;
  dateKey: string; // YYYY-MM-DD (EAT)
  kickoffTime: string; // HH:mm (EAT)
  startEpochMs: number;
  status: RatibaMatchStatus;
  statusText: string; // "67'", "HT", "FT", "NS", "PST"
  homeTeam: RatibaTeam;
  awayTeam: RatibaTeam;
  homeScore: number | null;
  awayScore: number | null;
  halfTimeHome: number | null;
  halfTimeAway: number | null;
};

export type RatibaLeagueGroup = {
  id: string;
  name: string;
  countryName: string;
  countryCode: string;
  badgeUrl: string;
  flagUrl: string;
  isTanzania: boolean;
  priority: number;
  liveCount: number;
  matches: RatibaMatch[];
};

export type RatibaIncident = {
  minute: string;
  teamSide: 'home' | 'away';
  type: 'goal' | 'penalty' | 'own_goal' | 'yellow' | 'red' | 'missed_penalty';
  playerName: string;
  assistName: string;
  scoreAfter: string;
};

export type RatibaDayResponse = {
  date: string;
  serverNowMs: number;
  liveCount: number;
  totalMatches: number;
  leagues: RatibaLeagueGroup[];
  tanzaniaUpcoming: RatibaMatch[];
  tanzaniaRecent: RatibaMatch[];
};

type RawTeam = {
  ID?: string | number;
  Nm?: string;
  Abr?: string;
  Img?: string;
  Fc?: string;
};

type RawEvent = {
  Eid?: string | number;
  Esd?: string | number;
  Eps?: string;
  Esid?: number;
  Tr1?: string | number;
  Tr2?: string | number;
  Trh1?: string | number;
  Trh2?: string | number;
  T1?: RawTeam[];
  T2?: RawTeam[];
};

type RawStage = {
  Sid?: string | number;
  Snm?: string;
  Scd?: string;
  Cnm?: string;
  Ccd?: string;
  CompN?: string;
  badgeUrl?: string;
  Events?: RawEvent[];
};

type RawScoreboard = {
  Stages?: RawStage[];
};

type RawIncidentItem = {
  Min?: number;
  MinEx?: number;
  Nm?: number; // 1 = home, 2 = away
  Pn?: string;
  Fn?: string;
  Ln?: string;
  IT?: number;
  Sc?: [number, number];
  Incs?: RawIncidentItem[];
};

type RawIncidentsResponse = {
  Eid?: string | number;
  Tr1?: string | number;
  Tr2?: string | number;
  Incs?: Record<string, RawIncidentItem[]>;
};

export function todayDateKeyEat(nowMs = Date.now()): string {
  const eat = new Date(nowMs + EAT_OFFSET_HOURS * 3600_000);
  const y = eat.getUTCFullYear();
  const m = String(eat.getUTCMonth() + 1).padStart(2, '0');
  const d = String(eat.getUTCDate()).padStart(2, '0');
  return `${y}-${m}-${d}`;
}

export function normalizeDateKey(raw?: string): string {
  const trimmed = String(raw ?? '').trim();
  if (/^\d{4}-\d{2}-\d{2}$/.test(trimmed)) return trimmed;
  if (/^\d{8}$/.test(trimmed)) {
    return `${trimmed.slice(0, 4)}-${trimmed.slice(4, 6)}-${trimmed.slice(6, 8)}`;
  }
  return todayDateKeyEat();
}

function resolveTeamLogoUrl(img?: string): string {
  const clean = String(img ?? '').trim();
  if (!clean) return '';
  if (/^https?:\/\//i.test(clean)) return clean;
  return `${TEAM_ICON_BASE}${clean.replace(/^\/+/, '')}`;
}

function resolveCompBadgeUrl(badgeUrl?: string): string {
  const clean = String(badgeUrl ?? '').trim();
  if (!clean) return '';
  if (/^https?:\/\//i.test(clean)) return clean;
  return `${COMP_BADGE_BASE}${clean.replace(/^\/+/, '')}`;
}

function resolveFlagUrl(countryCode?: string): string {
  const clean = String(countryCode ?? '')
    .trim()
    .toLowerCase()
    .replace(/[^a-z0-9\-_]/g, '');
  if (!clean) return '';
  return `${FLAG_BASE}${clean}.png`;
}

function parseIntOrNull(val: string | number | undefined): number | null {
  if (val === undefined || val === null || val === '') return null;
  const n = Number.parseInt(String(val), 10);
  return Number.isFinite(n) ? n : null;
}

export function parseLiveScoreTimestampEat(esd: string | number | undefined): {
  dateKey: string;
  kickoffTime: string;
  startEpochMs: number;
} {
  const s = String(esd ?? '').replace(/\D/g, '');
  if (s.length >= 12) {
    const y = Number.parseInt(s.slice(0, 4), 10);
    const mo = Number.parseInt(s.slice(4, 6), 10);
    const d = Number.parseInt(s.slice(6, 8), 10);
    const hh = Number.parseInt(s.slice(8, 10), 10);
    const mm = Number.parseInt(s.slice(10, 12), 10);
    const dateKey = `${String(y).padStart(4, '0')}-${String(mo).padStart(2, '0')}-${String(d).padStart(2, '0')}`;
    const kickoffTime = `${String(hh).padStart(2, '0')}:${String(mm).padStart(2, '0')}`;
    // Convert EAT (UTC+3) to UTC epoch ms
    const startEpochMs = Date.UTC(y, mo - 1, d, hh - EAT_OFFSET_HOURS, mm, 0);
    return { dateKey, kickoffTime, startEpochMs };
  }
  return { dateKey: todayDateKeyEat(), kickoffTime: '--:--', startEpochMs: Date.now() };
}

export function classifyMatchStatus(esid?: number, epsRaw?: string): {
  status: RatibaMatchStatus;
  statusText: string;
} {
  const eps = String(epsRaw ?? '').trim();
  const upper = eps.toUpperCase();

  if (
    upper === 'PST' ||
    upper === 'POSTP.' ||
    upper === 'CANC.' ||
    upper === 'CANC' ||
    upper === 'ABD' ||
    upper === 'ABAND.' ||
    upper === 'SUSP.' ||
    upper === 'INT.' ||
    esid === 9 ||
    esid === 12 ||
    esid === 13 ||
    esid === 14
  ) {
    return { status: 'postponed', statusText: eps || 'PST' };
  }

  if (
    upper === 'FT' ||
    upper === 'AET' ||
    upper === 'AP' ||
    upper === 'AWD' ||
    upper === 'WO' ||
    esid === 6 ||
    esid === 7 ||
    esid === 8 ||
    esid === 15
  ) {
    return { status: 'finished', statusText: eps || 'FT' };
  }

  if (
    eps.includes("'") ||
    upper === 'HT' ||
    upper === 'ET' ||
    upper === 'PEN' ||
    upper === 'LIVE' ||
    upper === 'BREAK' ||
    esid === 2 ||
    esid === 3 ||
    esid === 4 ||
    esid === 5 ||
    esid === 10 ||
    esid === 11
  ) {
    return { status: 'live', statusText: eps || 'LIVE' };
  }

  return { status: 'upcoming', statusText: eps || 'NS' };
}

export function computeLeaguePriority(stage: {
  countryCode: string;
  countryName: string;
  leagueName: string;
  stageCode?: string;
}): { isTanzania: boolean; priority: number } {
  const ccd = stage.countryCode.toLowerCase();
  const cnm = stage.countryName.toLowerCase();
  const snm = stage.leagueName.toLowerCase();
  const scd = (stage.stageCode ?? '').toLowerCase();

  const isTanzania =
    ccd === 'tanzania' ||
    cnm.includes('tanzania') ||
    snm.includes('ligi kuu') ||
    snm.includes('tanzania');
  if (isTanzania) {
    return { isTanzania: true, priority: 1 };
  }

  // CAF / African competitions & East Africa
  if (
    snm.includes('caf champions') ||
    snm.includes('caf confederation') ||
    snm.includes('africa cup of nations') ||
    snm.includes('afcon') ||
    snm.includes('cecafa') ||
    scd.includes('caf-')
  ) {
    return { isTanzania: false, priority: 2 };
  }

  if (ccd === 'kenya' || ccd === 'uganda' || ccd === 'rwanda') {
    return { isTanzania: false, priority: 3 };
  }

  // Top Global Leagues & UEFA Champions League
  if (
    (ccd === 'england' && (scd === 'premier-league' || snm === 'premier league')) ||
    (snm.includes('champions league') &&
      (ccd === 'champions-league' || cnm.includes('uefa') || cnm.includes('champions')))
  ) {
    return { isTanzania: false, priority: 3 };
  }

  if (
    (ccd === 'spain' && (scd.includes('laliga') || snm.includes('laliga') || snm === 'la liga')) ||
    (ccd === 'italy' && (scd === 'serie-a' || snm === 'serie a')) ||
    (ccd === 'germany' && (scd === 'bundesliga' || snm === 'bundesliga')) ||
    (ccd === 'france' && (scd === 'ligue-1' || snm === 'ligue 1'))
  ) {
    return { isTanzania: false, priority: 4 };
  }

  if (
    snm.includes('europa league') ||
    snm.includes('conference league') ||
    (ccd === 'england' && (snm.includes('fa cup') || snm.includes('efl cup') || snm.includes('carabao'))) ||
    snm.includes('world cup') ||
    snm.includes('copa del rey')
  ) {
    return { isTanzania: false, priority: 5 };
  }

  if (
    ccd === 'south-africa' ||
    ccd === 'egypt' ||
    ccd === 'morocco' ||
    ccd === 'saudi-arabia' ||
    (ccd === 'england' && snm === 'championship') ||
    ccd === 'netherlands' ||
    ccd === 'portugal'
  ) {
    return { isTanzania: false, priority: 6 };
  }

  return { isTanzania: false, priority: 20 };
}

function parseTeam(raw?: RawTeam): RatibaTeam {
  const name = String(raw?.Nm ?? 'Timu').trim() || 'Timu';
  const shortName =
    String(raw?.Abr ?? '')
      .trim()
      .toUpperCase() || name.slice(0, 3).toUpperCase();
  const colorRaw = String(raw?.Fc ?? '').trim().replace(/^#/, '');
  const colorHex = /^[0-9a-fA-F]{6}$/.test(colorRaw) ? `#${colorRaw.toUpperCase()}` : '#38BDF8';
  return {
    id: String(raw?.ID ?? ''),
    name,
    shortName,
    logoUrl: resolveTeamLogoUrl(raw?.Img),
    colorHex,
  };
}

function parseStagesToMatches(stages: RawStage[]): RatibaMatch[] {
  const out: RatibaMatch[] = [];
  for (const st of stages) {
    const leagueId = String(st.Sid ?? '').trim();
    const countryName = String(st.Cnm ?? '').trim();
    const countryCode = String(st.Ccd ?? '').trim().toLowerCase();
    const rawLeagueName = String(st.CompN || st.Snm || 'League').trim();
    const stageCode = String(st.Scd ?? '').trim();
    const { isTanzania, priority } = computeLeaguePriority({
      countryCode,
      countryName,
      leagueName: rawLeagueName,
      stageCode,
    });
    const leagueName = isTanzania && rawLeagueName.toLowerCase() === 'premier league'
      ? 'NBC Premier League (Ligi Kuu)'
      : rawLeagueName;
    const leagueBadgeUrl = resolveCompBadgeUrl(st.badgeUrl);
    const countryFlagUrl = resolveFlagUrl(countryCode);

    for (const ev of st.Events ?? []) {
      const id = String(ev.Eid ?? '').trim();
      if (!id) continue;
      const { dateKey, kickoffTime, startEpochMs } = parseLiveScoreTimestampEat(ev.Esd);
      const { status, statusText } = classifyMatchStatus(ev.Esid, ev.Eps);
      out.push({
        id,
        leagueId: leagueId || `${countryCode}:${stageCode}`,
        leagueName,
        countryName: countryName || (isTanzania ? 'Tanzania' : 'World'),
        countryCode,
        leagueBadgeUrl,
        countryFlagUrl,
        isTanzania,
        priority,
        dateKey,
        kickoffTime,
        startEpochMs,
        status,
        statusText,
        homeTeam: parseTeam(ev.T1?.[0]),
        awayTeam: parseTeam(ev.T2?.[0]),
        homeScore: parseIntOrNull(ev.Tr1),
        awayScore: parseIntOrNull(ev.Tr2),
        halfTimeHome: parseIntOrNull(ev.Trh1),
        halfTimeAway: parseIntOrNull(ev.Trh2),
      });
    }
  }
  return out;
}

function groupMatchesByLeague(matches: RatibaMatch[]): RatibaLeagueGroup[] {
  const map = new Map<string, RatibaLeagueGroup>();
  for (const m of matches) {
    const key = `${m.countryCode}::${m.leagueName.toLowerCase()}`;
    let group = map.get(key);
    if (!group) {
      group = {
        id: m.leagueId,
        name: m.leagueName,
        countryName: m.countryName,
        countryCode: m.countryCode,
        badgeUrl: m.leagueBadgeUrl,
        flagUrl: m.countryFlagUrl,
        isTanzania: m.isTanzania,
        priority: m.priority,
        liveCount: 0,
        matches: [],
      };
      map.set(key, group);
    }
    group.matches.push(m);
    if (m.status === 'live') group.liveCount += 1;
  }

  const groups = Array.from(map.values());
  for (const g of groups) {
    g.matches.sort((a, b) => {
      const rank = (s: RatibaMatchStatus) =>
        s === 'live' ? 0 : s === 'upcoming' ? 1 : s === 'finished' ? 2 : 3;
      const rDiff = rank(a.status) - rank(b.status);
      if (rDiff !== 0) return rDiff;
      return a.startEpochMs - b.startEpochMs;
    });
  }

  groups.sort((a, b) => {
    if (a.isTanzania !== b.isTanzania) return a.isTanzania ? -1 : 1;
    if (a.priority !== b.priority) return a.priority - b.priority;
    if ((a.liveCount > 0) !== (b.liveCount > 0)) return a.liveCount > 0 ? -1 : 1;
    return a.name.localeCompare(b.name);
  });

  return groups;
}

async function fetchJsonWithTimeout<T>(url: string, timeoutMs = FETCH_TIMEOUT_MS): Promise<T> {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), timeoutMs);
  try {
    const res = await fetch(url, {
      signal: controller.signal,
      headers: {
        'User-Agent': 'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 Chrome/125.0 Safari/537.36',
        Accept: 'application/json',
      },
    });
    if (!res.ok) {
      throw new Error(`HTTP ${res.status} from upstream`);
    }
    return (await res.json()) as T;
  } finally {
    clearTimeout(timer);
  }
}

// ─── Caches ──────────────────────────────────────────────────────────────────

type CacheEntry<T> = { data: T; expiresAt: number };

const dayCache = new Map<string, CacheEntry<RatibaMatch[]>>();
let liveCache: CacheEntry<RatibaMatch[]> | null = null;
let tanzaniaSeasonCache: CacheEntry<RatibaMatch[]> | null = null;
const incidentsCache = new Map<string, CacheEntry<RatibaIncident[]>>();

async function fetchTanzaniaSeasonMatches(): Promise<RatibaMatch[]> {
  const now = Date.now();
  if (tanzaniaSeasonCache && tanzaniaSeasonCache.expiresAt > now) {
    return tanzaniaSeasonCache.data;
  }
  try {
    const url = `${LIVESCORE_BASE}/stage/soccer/tanzania/premier-league/${EAT_OFFSET_HOURS}?locale=en`;
    const json = await fetchJsonWithTimeout<RawScoreboard>(url);
    const matches = parseStagesToMatches(json.Stages ?? []);
    const hasLiveOrToday = matches.some(
      (m) => m.status === 'live' || m.dateKey === todayDateKeyEat(now),
    );
    tanzaniaSeasonCache = {
      data: matches,
      expiresAt: now + (hasLiveOrToday ? 45_000 : 10 * 60_000),
    };
    return matches;
  } catch (err) {
    logger.warn(
      { err: err instanceof Error ? err.message : String(err) },
      'ratiba_tanzania_stage_fetch_failed',
    );
    return tanzaniaSeasonCache?.data ?? [];
  }
}

async function fetchDayMatchesRaw(dateKey: string): Promise<RatibaMatch[]> {
  const now = Date.now();
  const cached = dayCache.get(dateKey);
  if (cached && cached.expiresAt > now) {
    return cached.data;
  }

  const compact = dateKey.replace(/-/g, '');
  const url = `${LIVESCORE_BASE}/date/soccer/${compact}/${EAT_OFFSET_HOURS}?locale=en&MD=1`;
  const json = await fetchJsonWithTimeout<RawScoreboard>(url);
  const matches = parseStagesToMatches(json.Stages ?? []);
  const isToday = dateKey === todayDateKeyEat(now);

  // Trim cache if it ever grows large
  if (dayCache.size > 24) {
    const oldestKey = dayCache.keys().next().value;
    if (oldestKey) dayCache.delete(oldestKey);
  }
  dayCache.set(dateKey, {
    data: matches,
    expiresAt: now + (isToday ? 25_000 : 5 * 60_000),
  });
  return matches;
}

export async function fetchLiveMatches(): Promise<RatibaMatch[]> {
  const now = Date.now();
  if (liveCache && liveCache.expiresAt > now) {
    return liveCache.data;
  }
  const url = `${LIVESCORE_BASE}/live/soccer/${EAT_OFFSET_HOURS}?locale=en`;
  const [liveJson, tzMatches] = await Promise.all([
    fetchJsonWithTimeout<RawScoreboard>(url),
    fetchTanzaniaSeasonMatches(),
  ]);
  const byId = new Map<string, RatibaMatch>();
  for (const m of parseStagesToMatches(liveJson.Stages ?? [])) {
    byId.set(m.id, m);
  }
  for (const tz of tzMatches) {
    if (tz.status === 'live') {
      byId.set(tz.id, tz);
    }
  }
  const list = Array.from(byId.values());
  liveCache = { data: list, expiresAt: now + 15_000 };
  return list;
}

export async function getRatibaForDate(dateParam?: string): Promise<RatibaDayResponse> {
  const now = Date.now();
  const dateKey = normalizeDateKey(dateParam);
  const [dayMatches, tzAll] = await Promise.all([
    fetchDayMatchesRaw(dateKey).catch((err) => {
      logger.warn(
        { dateKey, err: err instanceof Error ? err.message : String(err) },
        'ratiba_day_fetch_failed',
      );
      return dayCache.get(dateKey)?.data ?? [];
    }),
    fetchTanzaniaSeasonMatches(),
  ]);

  // Merge any Tanzania Premier League matches happening on [dateKey]
  const byId = new Map<string, RatibaMatch>();
  for (const m of dayMatches) {
    byId.set(m.id, m);
  }
  for (const tz of tzAll) {
    if (tz.dateKey === dateKey) {
      byId.set(tz.id, tz);
    }
  }

  const merged = Array.from(byId.values());
  const leagues = groupMatchesByLeague(merged);
  const liveCount = merged.reduce((acc, m) => acc + (m.status === 'live' ? 1 : 0), 0);

  // Also include upcoming & recent Tanzania NBC Premier League fixtures
  // so the dedicated Ligi Kuu TZ filter ALWAYS has rich real matches.
  const tanzaniaUpcoming = tzAll
    .filter((m) => m.status === 'live' || m.status === 'upcoming')
    .sort((a, b) => a.startEpochMs - b.startEpochMs)
    .slice(0, 24);

  const tanzaniaRecent = tzAll
    .filter((m) => m.status === 'finished')
    .sort((a, b) => b.startEpochMs - a.startEpochMs)
    .slice(0, 20);

  return {
    date: dateKey,
    serverNowMs: now,
    liveCount,
    totalMatches: merged.length,
    leagues,
    tanzaniaUpcoming,
    tanzaniaRecent,
  };
}

function incidentTypeFromCode(code?: number): RatibaIncident['type'] | null {
  switch (code) {
    case 36:
      return 'goal';
    case 37:
      return 'penalty';
    case 39:
      return 'own_goal';
    case 38:
    case 40:
      return 'missed_penalty';
    case 43:
      return 'yellow';
    case 44:
    case 45:
      return 'red';
    default:
      return null;
  }
}

function formatPlayerName(item: RawIncidentItem): string {
  const pn = String(item.Pn ?? '').trim();
  if (pn) return pn;
  return [item.Fn, item.Ln].map((s) => String(s ?? '').trim()).filter(Boolean).join(' ');
}

function formatMinute(item: RawIncidentItem): string {
  const min = item.Min;
  if (typeof min !== 'number') return '';
  if (typeof item.MinEx === 'number' && item.MinEx > 0) {
    return `${min}+${item.MinEx}'`;
  }
  return `${min}'`;
}

export function parseIncidentsPayload(json: RawIncidentsResponse): RatibaIncident[] {
  const incidents: RatibaIncident[] = [];
  const buckets = json.Incs ?? {};
  const keys = Object.keys(buckets).sort((a, b) => Number(a) - Number(b));

  for (const k of keys) {
    for (const raw of buckets[k] ?? []) {
      const side: 'home' | 'away' = raw.Nm === 2 ? 'away' : 'home';
      const scoreAfter =
        Array.isArray(raw.Sc) && raw.Sc.length === 2 ? `${raw.Sc[0]} - ${raw.Sc[1]}` : '';

      if (Array.isArray(raw.Incs) && raw.Incs.length > 0) {
        const primary = raw.Incs[0];
        const assist = raw.Incs[1];
        const type = incidentTypeFromCode(primary?.IT ?? raw.IT);
        if (!type) continue;
        incidents.push({
          minute: formatMinute(primary ?? raw),
          teamSide: side,
          type,
          playerName: formatPlayerName(primary ?? raw),
          assistName: assist ? formatPlayerName(assist) : '',
          scoreAfter,
        });
      } else {
        const type = incidentTypeFromCode(raw.IT);
        if (!type) continue;
        incidents.push({
          minute: formatMinute(raw),
          teamSide: side,
          type,
          playerName: formatPlayerName(raw),
          assistName: '',
          scoreAfter,
        });
      }
    }
  }
  return incidents;
}

export async function getMatchIncidents(matchId: string): Promise<RatibaIncident[]> {
  const cleanId = String(matchId ?? '').trim().replace(/[^a-zA-Z0-9_-]/g, '');
  if (!cleanId) return [];
  const now = Date.now();
  const cached = incidentsCache.get(cleanId);
  if (cached && cached.expiresAt > now) {
    return cached.data;
  }

  const url = `${LIVESCORE_BASE}/incidents/soccer/${encodeURIComponent(cleanId)}?locale=en`;
  const json = await fetchJsonWithTimeout<RawIncidentsResponse>(url, 6_000);
  const parsed = parseIncidentsPayload(json);

  if (incidentsCache.size > 120) {
    const oldest = incidentsCache.keys().next().value;
    if (oldest) incidentsCache.delete(oldest);
  }
  incidentsCache.set(cleanId, {
    data: parsed,
    expiresAt: now + 20_000,
  });
  return parsed;
}

// ─── Real-time Goal Notification Poller ──────────────────────────────────────

type TrackedScore = {
  homeScore: number;
  awayScore: number;
  lastSeenMs: number;
};

const trackedLiveScores = new Map<string, TrackedScore>();
let goalPollerSeeded = false;
let goalPollerRunning = false;

export const GOAL_ALERTS_ALL_TOPIC = 'goal_alerts_all';
export const GOAL_ALERTS_TANZANIA_TOPIC = 'goal_alerts_tanzania';

export function matchGoalTopic(matchId: string): string {
  const clean = matchId.trim().replace(/[^a-zA-Z0-9_-]/g, '_');
  return `match_goal_${clean}`;
}

export function isMajorLeagueForGlobalGoalPush(match: RatibaMatch): boolean {
  return match.isTanzania || match.priority <= 5;
}

async function notifyGoalScored(
  match: RatibaMatch,
  scoringSide: 'home' | 'away',
): Promise<void> {
  const homeScore = match.homeScore ?? 0;
  const awayScore = match.awayScore ?? 0;
  const scoringTeam = scoringSide === 'home' ? match.homeTeam.name : match.awayTeam.name;

  // Try to fetch the latest scorer name quickly (3.5s budget)
  let scorerLine = '';
  try {
    const incidents = await getMatchIncidents(match.id);
    const goalEvents = incidents.filter(
      (i) =>
        i.teamSide === scoringSide &&
        (i.type === 'goal' || i.type === 'penalty' || i.type === 'own_goal'),
    );
    const latest = goalEvents[goalEvents.length - 1];
    if (latest && latest.playerName) {
      const tag =
        latest.type === 'penalty'
          ? ' (Penalti)'
          : latest.type === 'own_goal'
            ? ' (Goli la Kujifunga)'
            : '';
      const minText = latest.minute || match.statusText;
      scorerLine = `${minText ? `${minText} · ` : ''}${latest.playerName}${tag}`;
    }
  } catch {
    // Fallback cleanly without scorer name
  }

  const title = `⚽ GOLI! ${match.homeTeam.name} ${homeScore} - ${awayScore} ${match.awayTeam.name}`;
  const body = scorerLine
    ? `${scorerLine} · ${match.leagueName}`
    : `${match.statusText ? `${match.statusText} · ` : ''}${scoringTeam} wamefunga goli! (${match.leagueName})`;

  const payloadData: Record<string, string> = {
    type: 'goal_alert',
    matchId: match.id,
    league: match.leagueName,
    homeTeam: match.homeTeam.name,
    awayTeam: match.awayTeam.name,
    score: `${homeScore}-${awayScore}`,
    openTab: 'ratiba',
  };

  const topics: string[] = [matchGoalTopic(match.id)];
  if (match.isTanzania) {
    topics.push(GOAL_ALERTS_TANZANIA_TOPIC);
  }
  if (isMajorLeagueForGlobalGoalPush(match)) {
    topics.push(GOAL_ALERTS_ALL_TOPIC);
  }

  await Promise.all(
    topics.map((topic) =>
      sendPushToRawTopic({
        topic,
        title,
        body,
        data: payloadData,
        ttlMs: 10 * 60 * 1000,
      }).catch((err) => {
        logger.warn(
          { topic, matchId: match.id, err: err instanceof Error ? err.message : String(err) },
          'ratiba_goal_push_failed',
        );
      }),
    ),
  );

  logger.info(
    {
      matchId: match.id,
      league: match.leagueName,
      score: `${homeScore}-${awayScore}`,
      topics,
    },
    'ratiba_goal_push_sent',
  );
}

export async function runGoalNotificationSweep(): Promise<{
  liveCount: number;
  goalsDetected: number;
}> {
  if (goalPollerRunning) return { liveCount: 0, goalsDetected: 0 };
  goalPollerRunning = true;
  let goalsDetected = 0;

  try {
    const liveMatches = await fetchLiveMatches();
    const now = Date.now();

    for (const match of liveMatches) {
      const h = match.homeScore ?? 0;
      const a = match.awayScore ?? 0;
      const prev = trackedLiveScores.get(match.id);

      if (!prev) {
        trackedLiveScores.set(match.id, { homeScore: h, awayScore: a, lastSeenMs: now });
        // Only notify on a brand-new live match if poller is already warmed up
        // and the match just kicked off with a first goal (0-1 or 1-0).
        if (goalPollerSeeded && h + a === 1) {
          goalsDetected += 1;
          void notifyGoalScored(match, h > a ? 'home' : 'away');
        }
        continue;
      }

      const homeScored = h > prev.homeScore;
      const awayScored = a > prev.awayScore;
      trackedLiveScores.set(match.id, { homeScore: h, awayScore: a, lastSeenMs: now });

      if (goalPollerSeeded && (homeScored || awayScored)) {
        goalsDetected += 1;
        void notifyGoalScored(match, homeScored ? 'home' : 'away');
      }
    }

    goalPollerSeeded = true;

    // Prune matches no longer live for > 30 minutes
    for (const [id, entry] of trackedLiveScores.entries()) {
      if (now - entry.lastSeenMs > 30 * 60_000) {
        trackedLiveScores.delete(id);
      }
    }

    return { liveCount: liveMatches.length, goalsDetected };
  } catch (err) {
    logger.warn(
      { err: err instanceof Error ? err.message : String(err) },
      'ratiba_goal_sweep_error',
    );
    return { liveCount: 0, goalsDetected: 0 };
  } finally {
    goalPollerRunning = false;
  }
}
