// Timetables kept for offline use (Settings › "Keep timetables for offline use", on by default): the next few hours of
// departures at your stops (src/favourite-stops.ts) and the stop nearest to where you last were, and the next
// connections of each saved journey (src/saved-journeys.ts). They are asked of the engine while the app is open and
// online, and shown when it cannot be reached (offline, or the engine down) as the timetable: the times planned, no
// delays, no platform changes, labelled with when they were asked. docs/offline.md has the rules.
//
// This module is the rules alone: what is kept of an answer, what is due to be asked again, what is still to come, what
// has expired, and how much is kept at most. It does nothing as it loads and touches no part of the page; the page's
// side (src/app/offline-timetables.ts) asks the engine and keeps the records in IndexedDB. Node tests it
// (tools/test_offline_timetables.mts).
import type { LngLat } from './geo.ts';

/** How far ahead a board or a trip is kept (s): what is asked for, and what is kept of the answer. */
export const WINDOW_S = 3 * 3600;
/** A stop or a journey is asked again no sooner than this after it was last asked (ms), answered or not. */
export const REFRESH_MS = 15 * 60e3;
/** A record is kept no longer than this after it was asked (ms), whatever it still holds: a timetable that old could
 *  be another day's, and the phone's clock may have been set back. */
export const MAX_AGE_MS = 6 * 3600e3;
/** At most this many departures of one stop (a busy station's three hours hold some 500; the first are the ones that
 *  matter). */
export const MAX_DEPS = 300;
/** At most this many connections of one journey. */
export const MAX_CONNS = 12;
/** All records together take at most this much, as JSON text (bytes, about): the oldest asked go first. */
export const MAX_BYTES = 512 * 1024;

/** A departure as it is kept: its timetabled time and what the board shows of it, without anything live. */
export interface KeptDep {
  /** When it leaves as timetabled, Unix s. */
  t: number;
  /** Its line as the badges read it: category ("IC", "B") and number ("8", "10"); the train number; its operator. */
  c: string;
  n: string;
  nm?: string;
  op?: string;
  /** Where it goes. */
  to: string;
  /** The timetabled boarding point's name ("7", "B"); '' when the engine names none. */
  pl: string;
  /** The edges of the stop it leaves from (indices into the stop's edges in the platform data). */
  e?: number[];
  /** The trip, its day and its stop in it (a departure's key on the board). */
  trip?: string;
  day?: string;
  seq?: number;
}
/** A ride of a kept connection: its line as the badges read it, and where it leaves from as timetabled: the word
 *  ("Platform", "Bay", "Pier": translated as a word of the app) and the platform's name as written ("7", "B"; '' when
 *  the engine names none). */
export interface KeptRide { line: string; w: string; pl: string }
/** A connection as it is kept (Unix s): when you leave, the walk to the first ride included, as timetabled, and when
 *  you arrive, the walk after the last ride included; and its rides. */
export interface KeptConn { dep: number; arr: number; rides: KeptRide[] }

interface Common {
  /** 'stop:<uic>' or 'trip:<saved journey id>'. */
  key: string;
  /** When it was asked (ms). */
  at: number;
}
/** A stop's departures: its UIC number and name, `near` when it is kept as the stop nearest to you (not starred). */
export interface KeptBoard extends Common { kind: 'stop'; id: string; name: string; near?: boolean; deps: KeptDep[] }
/** A saved journey's next connections: its id, its two ends (to find it by them) and their names. */
export interface KeptTrip extends Common { kind: 'trip'; id: string; from: LngLat; to: LngLat; title: string; conns: KeptConn[] }
export type KeptRecord = KeptBoard | KeptTrip;

/** What the page keeps up to date: your stops, the nearest stop, your saved journeys. */
export type Target =
  | { kind: 'stop'; key: string; id: string; name: string; near?: boolean }
  | { kind: 'trip'; key: string; id: string; from: LngLat; to: LngLat; title: string };
export const stopKey = (uic: string) => `stop:${uic}`;
export const tripKey = (id: string) => `trip:${id}`;

// ---- Reading what was kept: every value checked, what is not right left out ----
const str = (v: unknown, max = 200): v is string => typeof v === 'string' && v.length <= max;
const secs = (v: unknown): v is number => Number.isSafeInteger(v) && (v as number) > 0;
const point = (v: unknown): v is LngLat => Array.isArray(v) && v.length === 2 && v.every((x) => typeof x === 'number' && Number.isFinite(x));
function cleanDep(v: unknown): KeptDep | null {
  const o = v as Record<string, unknown> | null;
  if (!o || typeof o !== 'object' || !secs(o.t) || !str(o.c, 20) || !str(o.n, 40) || !str(o.to) || !str(o.pl, 20)) return null;
  const d: KeptDep = { t: o.t, c: o.c, n: o.n, to: o.to, pl: o.pl };
  if (str(o.nm, 40) && o.nm) d.nm = o.nm;
  if (str(o.op, 80) && o.op) d.op = o.op;
  if (Array.isArray(o.e) && o.e.length <= 64 && o.e.every((i) => Number.isSafeInteger(i) && i >= 0)) d.e = o.e as number[];
  if (str(o.trip) && o.trip) d.trip = o.trip;
  if (str(o.day, 20) && o.day) d.day = o.day;
  if (Number.isSafeInteger(o.seq) && (o.seq as number) >= 0) d.seq = o.seq as number;
  return d;
}
function cleanConn(v: unknown): KeptConn | null {
  const o = v as Record<string, unknown> | null;
  if (!o || typeof o !== 'object' || !secs(o.dep) || !secs(o.arr) || (o.arr as number) < (o.dep as number) || !Array.isArray(o.rides)) return null;
  const rides = o.rides.slice(0, 12).filter((r): r is KeptRide => !!r && typeof r === 'object' && str(r.line, 20) && !!r.line && str(r.w, 20) && str(r.pl, 20));
  return rides.length ? { dep: o.dep, arr: o.arr, rides: rides.map((r) => ({ line: r.line, w: r.w, pl: r.pl })) } : null;
}
/** A record as read from storage, checked; null when it is not right (it is then dropped). */
export function clean(v: unknown): KeptRecord | null {
  const o = v as Record<string, unknown> | null;
  if (!o || typeof o !== 'object' || !str(o.key, 80) || !str(o.id, 40) || !o.id || typeof o.at !== 'number' || !Number.isFinite(o.at) || o.at <= 0) return null;
  if (o.kind === 'stop' && o.key === stopKey(o.id) && /^\d{1,9}$/.test(o.id) && str(o.name, 120) && Array.isArray(o.deps)) {
    const deps = o.deps.slice(0, MAX_DEPS).map(cleanDep).filter((d): d is KeptDep => !!d);
    return { kind: 'stop', key: o.key, id: o.id, name: o.name, at: o.at, ...(o.near === true ? { near: true } : {}), deps };
  }
  if (o.kind === 'trip' && o.key === tripKey(o.id) && point(o.from) && point(o.to) && str(o.title) && Array.isArray(o.conns)) {
    const conns = o.conns.slice(0, MAX_CONNS).map(cleanConn).filter((c): c is KeptConn => !!c);
    return { kind: 'trip', key: o.key, id: o.id, from: o.from, to: o.to, title: o.title, at: o.at, conns };
  }
  return null;
}

// ---- What an answer becomes ----
/** A journey of the engine's answer, as timetabled (Unix s): `dep`, `arr` the journey's own times (live, walks
 *  included), `first`, `last` its first ride's departure and last ride's arrival (live) and `aimedFirst`, `aimedLast`
 *  those as timetabled. When you leave and arrive as timetabled: the walks before the first ride and after the last
 *  as long as the answer has them, around the timetabled rides. */
export function connSpan(j: { dep: number; arr: number; first: number; last: number; aimedFirst?: number; aimedLast?: number }): { dep: number; arr: number } {
  // (a time the answer does not have, 0, or one on the wrong side of the ride's: no walk counted)
  const before = j.dep > 0 ? Math.max(0, j.first - j.dep) : 0, after = j.arr > 0 ? Math.max(0, j.arr - j.last) : 0;
  return { dep: (j.aimedFirst ?? j.first) - before, arr: (j.aimedLast ?? j.last) + after };
}
/** The departures to keep of a board asked at `atMs`: those not cancelled that leave (as timetabled) from then to
 *  WINDOW_S later, soonest first, the same departure once, at most MAX_DEPS. */
export function keepDeps(deps: KeptDep[], atMs: number): KeptDep[] {
  const from = Math.floor(atMs / 1000) - 60, until = from + 60 + WINDOW_S;
  const seen = new Set<string>();
  return deps
    .filter((d) => d.t >= from && d.t <= until)
    .sort((a, b) => a.t - b.t)
    .filter((d) => {
      const k = d.trip ? `${d.trip}|${d.day}|${d.seq}` : `${d.t}|${d.c}|${d.n}|${d.to}`;
      return !seen.has(k) && !!seen.add(k);
    })
    .slice(0, MAX_DEPS);
}
/** The connections to keep of a plan asked at `atMs`: those that leave (as timetabled) from then to WINDOW_S later,
 *  soonest first, the same one once, at most MAX_CONNS. */
export function keepConns(conns: KeptConn[], atMs: number): KeptConn[] {
  const from = Math.floor(atMs / 1000) - 60, until = from + 60 + WINDOW_S;
  const seen = new Set<string>();
  return conns
    .filter((c) => c.dep >= from && c.dep <= until)
    .sort((a, b) => a.dep - b.dep || a.arr - b.arr)
    .filter((c) => {
      const k = `${c.dep}|${c.arr}|${c.rides.map((r) => r.line).join(' ')}`;
      return !seen.has(k) && !!seen.add(k);
    })
    .slice(0, MAX_CONNS);
}

// ---- Using what is kept ----
/** The departures still to come at `nowMs`: as the live board has them (platforms.ts draw()), one gone once its
 *  minute has begun. */
export const upcomingDeps = (deps: KeptDep[], nowMs: number) => deps.filter((d) => d.t * 1000 >= nowMs);
/** The connections still to come at `nowMs`: those you can still leave for (`dep`, the walk to the first ride
 *  included). */
export const upcomingConns = (conns: KeptConn[], nowMs: number) => conns.filter((c) => c.dep * 1000 >= nowMs);
/** What a record still holds at `nowMs`. */
export const upcoming = (r: KeptRecord, nowMs: number) => (r.kind === 'stop' ? upcomingDeps(r.deps, nowMs) : upcomingConns(r.conns, nowMs)).length;
/** The last time a record covers (ms): its last departure or connection; its `at` when it holds none. */
export const until = (r: KeptRecord) => 1000 * (r.kind === 'stop' ? r.deps.at(-1)?.t ?? r.at / 1000 : r.conns.at(-1)?.dep ?? r.at / 1000);
/** Whether a record has expired at `nowMs`: all it held has gone by, it is older than MAX_AGE_MS, or it was asked
 *  later than now (the clock was set back). */
export const expired = (r: KeptRecord, nowMs: number) => !upcoming(r, nowMs) || nowMs - r.at > MAX_AGE_MS || r.at > nowMs + 60e3;

/** Whether a target last asked at `askedMs` (0: never) is due to be asked again at `nowMs`. */
export const due = (askedMs: number, nowMs: number) => !askedMs || nowMs - askedMs >= REFRESH_MS || nowMs < askedMs;
/** The targets due at `nowMs`, in their order, by when each was last asked (`asked`: key → ms). */
export const dueTargets = (targets: Target[], asked: ReadonlyMap<string, number>, nowMs: number) => targets.filter((t) => due(asked.get(t.key) ?? 0, nowMs));

/** What the connection allows (navigator.connection, where the browser has it): nothing with the data saver on or on
 *  a 2G connection; a connection the browser says nothing about is taken as normal. */
export function connectionOk(c: { saveData?: boolean; effectiveType?: string } | null | undefined): boolean {
  if (!c) return true;
  return !c.saveData && c.effectiveType !== 'slow-2g' && c.effectiveType !== '2g';
}

/** About how much a record takes, as JSON text. */
export const sizeOf = (r: KeptRecord) => JSON.stringify(r).length;
/**
 * The records to keep at `nowMs`: only those of a target (the others were unstarred, removed, or are no longer the
 * nearest stop), none expired, and together at most MAX_BYTES: the ones asked longest ago go first. Returns those
 * kept and the keys of those dropped.
 */
export function prune(records: KeptRecord[], wanted: ReadonlySet<string>, nowMs: number, maxBytes = MAX_BYTES): { keep: KeptRecord[]; drop: string[] } {
  const drop: KeptRecord[] = [];
  const live: KeptRecord[] = [];
  for (const r of records) (wanted.has(r.key) && !expired(r, nowMs) ? live : drop).push(r);
  // newest first: they fill the room, and the oldest are what is left out
  live.sort((a, b) => b.at - a.at);
  const keep: KeptRecord[] = [];
  let bytes = 0;
  for (const r of live) {
    const n = sizeOf(r);
    if (bytes + n > maxBytes) { drop.push(r); continue; }
    bytes += n;
    keep.push(r);
  }
  return { keep, drop: drop.map((r) => r.key) };
}

/** What Settings says is kept at `nowMs`: how many stops and journeys hold something still to come, and until when
 *  (ms; 0: nothing). */
export function summary(records: Iterable<KeptRecord>, nowMs: number): { stops: number; journeys: number; until: number } {
  let stops = 0, journeys = 0, last = 0;
  for (const r of records) {
    if (expired(r, nowMs)) continue;
    if (r.kind === 'stop') stops++; else journeys++;
    last = Math.max(last, until(r));
  }
  return { stops, journeys, until: last };
}

/** The same place, within some 10 m (as saved journeys match their ends). */
export const near = (a: LngLat, b: LngLat) => Math.abs(a[0] - b[0]) < 1e-4 && Math.abs(a[1] - b[1]) < 1e-4;
/** The kept trip between these two ends at `nowMs`: of those not expired, the one asked last; else null. */
export const tripBetween = (records: Iterable<KeptRecord>, from: LngLat, to: LngLat, nowMs: number): KeptTrip | null => {
  let best: KeptTrip | null = null;
  for (const r of records) {
    if (r.kind === 'trip' && near(r.from, from) && near(r.to, to) && !expired(r, nowMs) && (!best || r.at > best.at)) best = r;
  }
  return best;
};
/** The targets with each journey once: saved journeys with the same two ends are asked once, as the first of them
 *  (their connections are the same). */
export function uniqueTargets(targets: Target[]): Target[] {
  const trips: Extract<Target, { kind: 'trip' }>[] = [];
  return targets.filter((t) => {
    if (t.kind !== 'trip') return true;
    if (trips.some((o) => near(o.from, t.from) && near(o.to, t.to))) return false;
    trips.push(t);
    return true;
  });
}
/** The keys of the records to keep: those of the targets, and the stop that was the nearest while the one nearest now
 *  is not kept yet (you moved on, and the new one could not be asked, or not yet). */
export function wantedKeys(targets: Target[], records: Iterable<KeptRecord>): Set<string> {
  const keys = new Set(targets.map((t) => t.key));
  const all = [...records];
  const nearNow = targets.find((t) => t.kind === 'stop' && t.near);
  if (nearNow && !all.some((r) => r.key === nearNow.key)) for (const r of all) if (r.kind === 'stop' && r.near) keys.add(r.key);
  return keys;
}
/** When a record says its target was last asked, by the wall clock (`wallMs`, Date.now()) as the app's clock (`nowMs`)
 *  goes: its `at`; 0 (never) when that is later than now (the clock set back, or a ?clock= of the past). */
export const askedFrom = (r: KeptRecord, nowMs: number, wallMs: number) => (r.at <= nowMs ? wallMs - (nowMs - r.at) : 0);

// ---- Shared by the app's tabs (one localStorage key): when each target was last asked (Date.now()), how many times
//      all was removed (a tab's answer to a request made before a removal is not kept, and the other tabs forget what
//      they hold), and how many times a tab changed what is kept (the others read it again) ----
export interface Shared { removed: number; kept: number; asked: Record<string, number> }
/** The shared value as read, checked: entries not right left out. */
export function cleanShared(v: unknown): Shared | undefined {
  const o = v as Record<string, unknown> | null;
  if (!o || typeof o !== 'object' || !Number.isSafeInteger(o.removed) || (o.removed as number) < 0) return undefined;
  const asked: Record<string, number> = {};
  if (o.asked && typeof o.asked === 'object') {
    for (const [k, t] of Object.entries(o.asked as Record<string, unknown>).slice(0, 200)) {
      if (k && str(k, 80) && typeof t === 'number' && Number.isFinite(t) && t > 0) asked[k] = t;
    }
  }
  const kept = Number.isSafeInteger(o.kept) && (o.kept as number) >= 0 ? o.kept as number : 0;
  return { removed: o.removed as number, kept, asked };
}

export const OFFLINE_TIMETABLES = { clean, cleanShared, connSpan, keepDeps, keepConns, upcomingDeps, upcomingConns, expired, due, dueTargets, connectionOk, prune, summary, tripBetween, uniqueTargets, wantedKeys, askedFrom };
