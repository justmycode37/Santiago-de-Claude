// ---- Timetables kept for offline use (the rules: src/offline-timetables.ts; docs/offline.md) ----
// While the app is open and online, with Settings › "Keep timetables for offline use" on (the default), the next three
// hours of departures at your stops (src/favourite-stops.ts) and at the stop nearest to where you last were, and the
// next connections of each saved journey (src/saved-journeys.ts), are asked of the engine and kept on the device
// (IndexedDB, 'santiago-offline'). Each one at most every 15 minutes (REFRESH_MS), one after the other, as the app
// starts, as the page is shown again and as the phone comes back online, and not with the data saver on or on 2G.
// Nothing is sent anywhere but the engine's usual requests, and nothing leaves the device.
//
// When the engine cannot be reached (offline, or down), a stop's departure board (platforms.ts), Your stops in the
// search (favourite-stops-ui.ts) and a saved journey's trip (sheet-content.ts) show what is kept, filtered to what has
// not left yet, labelled "Timetable from HH:MM — no live data": the times as timetabled, the platforms as planned, no
// delays, no cancellations. Settings › Offline says how much is kept, and removes it.
import { KANTE } from '../engine.ts';
import { KANTE_BOARD, type BoardDeparture } from '../engine-departures.ts';
import { KanteJourney } from '../engine-journey.ts';
import { FAV_STOPS } from '../favourite-stops.ts';
import { SAVED_JOURNEYS } from '../saved-journeys.ts';
import { SETTINGS } from '../settings.ts';
import { platformKey } from '../util.ts';
import { nowMs } from '../now.ts';
import { coord, type PlanResponse, type RideLeg } from '../kante-api.ts';
import { lineLabel, fmtTime } from './journey-steps.ts';
import { LAST_LOCATION_KEY } from './map.ts';
import { userLngLat } from './location.ts';
import { PLATFORMS, nearestStops, platformsReady } from './platforms.ts';
import { platformWord } from './live-vehicles.ts';
import type { LngLat } from '../geo.ts';
import {
  OFFLINE_TIMETABLES as O, WINDOW_S, clean, stopKey, tripKey, upcomingConns, upcomingDeps,
  type KeptBoard, type KeptConn, type KeptDep, type KeptRecord, type KeptTrip, type Target,
} from '../offline-timetables.ts';

/** The nearest stop is kept only within this distance of where you last were (m). */
const NEAR_M = 1000;
/** While the page is shown, what is due is looked for this often (each target is asked at most every REFRESH_MS). */
const LOOK_MS = 5 * 60e3;

// ---- On the device: IndexedDB, mirrored in memory (the readers below are synchronous) ----
const records = new Map<string, KeptRecord>();
/** When each target was last asked (Date.now()), answered or not: in memory, seeded from what is kept. */
const asked = new Map<string, number>();
let dbP: Promise<IDBDatabase | null> | null = null;
function db(): Promise<IDBDatabase | null> {
  dbP ||= new Promise((resolve) => {
    try {
      const req = indexedDB.open('santiago-offline', 1);
      req.onupgradeneeded = () => { req.result.createObjectStore('timetables', { keyPath: 'key' }); };
      req.onsuccess = () => resolve(req.result);
      req.onerror = () => resolve(null);
      req.onblocked = () => resolve(null);
    } catch { resolve(null); } // (no IndexedDB: a private window in some browsers; kept for this visit only)
  });
  return dbP;
}
/** Puts and deletes records, in one transaction; quietly nothing when the database cannot be had. */
async function write(put: KeptRecord[], del: string[]): Promise<void> {
  const d = await db();
  if (!d || (!put.length && !del.length)) return;
  await new Promise<void>((done) => {
    try {
      const tx = d.transaction('timetables', 'readwrite');
      const store = tx.objectStore('timetables');
      for (const r of put) store.put(r);
      for (const k of del) store.delete(k);
      tx.oncomplete = tx.onerror = tx.onabort = () => done();
    } catch { done(); }
  });
}
/** What is kept, read once as the app starts (and after another tab may have changed it: never mind, it is asked
 *  again in its turn). */
async function read(): Promise<void> {
  const d = await db();
  if (!d) return;
  const all = await new Promise<unknown[]>((done) => {
    try {
      const req = d.transaction('timetables').objectStore('timetables').getAll();
      req.onsuccess = () => done(req.result as unknown[]);
      req.onerror = () => done([]);
    } catch { done([]); }
  });
  const bad: string[] = [];
  for (const v of all) {
    const r = clean(v);
    if (!r) { const k = (v as { key?: unknown })?.key; if (typeof k === 'string') bad.push(k); continue; }
    records.set(r.key, r);
    // (asked then, by the wall clock: due again REFRESH_MS after it)
    asked.set(r.key, Date.now() - Math.max(0, nowMs() - r.at));
  }
  if (bad.length) void write([], bad);
}
const loaded = typeof indexedDB === 'undefined' ? Promise.resolve() : read();

// ---- Who hears of a change (Settings' line, an open board or list) ----
const listeners = new Set<() => void>();
/** `fn` is called after what is kept changed. Returns what stops it. */
export function onKept(fn: () => void): () => void { listeners.add(fn); return () => listeners.delete(fn); }
const changed = () => { for (const fn of [...listeners]) { try { fn(); } catch (e) { console.error(e); } } };

// ---- Reading: what is kept and still to come ----
const on = () => SETTINGS.prefs().offlineTimetables;
/** The label of what is kept, asked at `at` (ms). */
export const timetableLabel = (at: number) => `Timetable from ${fmtTime(at)} — no live data`;
/** A stop's kept departures still to come (none: null): when they were asked, and the departures. */
export function keptBoard(uic: string): { at: number; deps: KeptDep[] } | null {
  const r = on() ? records.get(stopKey(uic)) : undefined;
  if (!r || r.kind !== 'stop' || O.expired(r, nowMs())) return null;
  const deps = upcomingDeps(r.deps, nowMs());
  return deps.length ? { at: r.at, deps } : null;
}
/** A kept departure as the board draws one: the timetabled time and platform, nothing live. */
export function asBoardDeparture(d: KeptDep): BoardDeparture {
  return {
    $typeName: 'kante.v1.Departure', headsign: d.to, number: d.nm, tripId: d.trip ?? '', serviceDate: d.day ?? '', seq: d.seq ?? 0,
    dep: d.t, aimedDep: d.t, live: false, cancelled: false, quayId: '',
    shown: { category: d.c, number: d.n, name: d.nm ?? '', operator: d.op ?? '', to: d.to },
    time: d.t * 1000, late: 0, edges: d.e ?? [], label: d.pl,
  } as BoardDeparture;
}
/** The kept connections still to come between these two ends (a saved journey's), else null. */
export function keptTrip(from: LngLat, to: LngLat): { at: number; conns: KeptConn[] } | null {
  if (!on()) return null;
  const r = O.tripBetween(records.values(), from, to, nowMs());
  if (!r) return null;
  const conns = upcomingConns(r.conns, nowMs());
  return conns.length ? { at: r.at, conns } : null;
}

// ---- Asking the engine ----
/** What is kept up to date now: your stops, the stop nearest to where you last were, your saved journeys. */
function targets(): Target[] {
  const out: Target[] = [];
  const stops = FAV_STOPS.list();
  for (const s of stops) out.push({ kind: 'stop', key: stopKey(s.id), id: s.id, name: s.name });
  const where = userLngLat ?? LAST_LOCATION_KEY.get();
  const nearest = where ? nearestStops(where, 1, NEAR_M)[0] : undefined;
  if (nearest && !stops.some((s) => s.id === nearest)) {
    const st = PLATFORMS.get(nearest);
    if (st) out.push({ kind: 'stop', key: stopKey(nearest), id: nearest, name: st.name, near: true });
  }
  for (const j of SAVED_JOURNEYS.list(nowMs())) {
    // (two saved journeys with the same two ends: asked once, uniqueTargets() below)
    out.push({ kind: 'trip', key: tripKey(j.id), id: j.id, from: j.j.from.lngLat, to: j.j.to.lngLat, title: `${j.j.from.title} → ${j.j.to.title}` });
  }
  return O.uniqueTargets(out);
}
/** A departure of the board as it is kept: as timetabled (a platform changed today: the planned one, and no edge). */
function keptDep(d: BoardDeparture): KeptDep {
  const moved = !!d.plannedLabel && platformKey(d.plannedLabel) !== platformKey(d.label);
  const k: KeptDep = { t: d.aimedDep ?? d.dep, c: d.shown.category, n: d.shown.number, to: d.headsign || d.towards || '', pl: moved ? d.plannedLabel! : d.label };
  if (d.shown.name) k.nm = d.shown.name;
  if (d.shown.operator) k.op = d.shown.operator;
  if (!moved && d.edges.length) k.e = d.edges;
  if (d.tripId) { k.trip = d.tripId; k.day = d.serviceDate; k.seq = d.seq; }
  return k;
}
async function askStop(t: Extract<Target, { kind: 'stop' }>): Promise<KeptBoard> {
  const at = nowMs();
  const st = PLATFORMS.get(t.id) ?? { name: t.name, edges: [] };
  let board = await KANTE_BOARD.load(t.id, st);
  // a busy stop: the board's 200 departures end before the three hours do; once more from where they end
  const last = board.at(-1)?.dep;
  const station = KANTE_BOARD.stationId(t.id);
  if (board.length >= 150 && last && last < at / 1000 + WINDOW_S && station) {
    const more = await KANTE.departures({ at: { case: 'station', value: station }, time: last, limit: 200 }).catch(() => null);
    if (more) board = [...board, ...KANTE_BOARD.toBoard(st, more)];
  }
  const deps = O.keepDeps(board.filter((d) => !d.cancelled).map(keptDep), at);
  return { kind: 'stop', key: t.key, id: t.id, name: t.name, at, ...(t.near ? { near: true } : {}), deps };
}
/** The connections of a plan's answer as they are kept: each with its rides, timetabled, and when you leave and arrive,
 *  the walks before the first ride and after the last included (connSpan()); none with a ride cancelled. */
function keptConns(res: PlanResponse): KeptConn[] {
  const out: KeptConn[] = [];
  for (const j of res.journeys) {
    const rides = j.legs.flatMap((l) => (l.kind.case === 'ride' ? [l.kind.value as RideLeg] : []));
    if (!rides.length || rides.some((r) => r.cancelled)) continue;
    const first = rides[0].from, end = rides[rides.length - 1].to;
    const firstAt = first?.dep ?? first?.aimedDep, lastAt = end?.arr ?? end?.aimedArr;
    if (!firstAt || !lastAt) continue;
    const { dep, arr } = O.connSpan({ dep: j.dep, arr: j.arr, first: firstAt, last: lastAt, aimedFirst: first?.aimedDep, aimedLast: end?.aimedArr });
    out.push({ dep, arr, rides: rides.map((r) => {
      const line = KanteJourney.line(r.line, r.headsign), pl = r.from?.plannedLabel || r.from?.quay?.label || '';
      // (the word and the platform's name apart: the word is the app's, translated; the name is as written)
      return { line: lineLabel(line), w: pl ? platformWord(line) : '', pl };
    }) });
  }
  return out;
}
async function askTrip(t: Extract<Target, { kind: 'trip' }>): Promise<KeptTrip | null> {
  const at = nowMs();
  const e = SAVED_JOURNEYS.list(at).find((x) => x.id === t.id);
  if (!e) return null;
  const ref = (p: { lngLat: LngLat; kanteId?: string }) => ({ pos: coord(p.lngLat), ...(p.kanteId?.startsWith('st:') ? { id: p.kanteId } : {}) });
  const req = { start: { case: 'from' as const, value: ref(e.j.from) }, to: ref(e.j.to), options: KanteJourney.options() };
  let res: PlanResponse;
  try { res = await KANTE.plan(req); } catch (err) {
    if (KANTE.failure(err) === 'refused') return null; // (no route, or the day not in the timetable: nothing to keep)
    throw err;
  }
  let conns = keptConns(res);
  // the next page once, when the answer ends before the three hours do
  if (res.later && (conns.at(-1)?.dep ?? 0) < at / 1000 + WINDOW_S) {
    const more = await KANTE.plan({ ...req, page: res.later }).catch(() => null);
    if (more) conns = [...conns, ...keptConns(more)];
  }
  return { kind: 'trip', key: t.key, id: t.id, from: t.from, to: t.to, title: t.title, at, conns: O.keepConns(conns, at) };
}

/** May it ask now: switched on, online, an engine, and a connection that allows it (navigator.connection). */
function allowed() {
  const c = (navigator as Navigator & { connection?: { saveData?: boolean; effectiveType?: string } }).connection;
  return on() && navigator.onLine !== false && !!KANTE.base && O.connectionOk(c);
}
let busy = false;
/** Counts the removals of everything (removeAll()): an answer to a request made before one is not kept. */
let generation = 0;
/** One round: what is due is asked, one after the other; what is no longer wanted or has expired goes. */
async function round(): Promise<void> {
  if (busy) return;
  busy = true;
  try {
    // (the platform data first: it knows the stop nearest to you, which would otherwise be dropped as not wanted)
    await Promise.all([loaded, platformsReady]);
    const want = targets(), gen = generation;
    const put: KeptRecord[] = [];
    const online = allowed();
    if (online) {
      for (const t of O.dueTargets(want, asked, Date.now())) {
        if (document.hidden || !allowed() || gen !== generation) break;
        asked.set(t.key, Date.now());
        try {
          const r = t.kind === 'stop' ? await askStop(t) : await askTrip(t);
          if (r && gen === generation && on()) { records.set(r.key, r); put.push(r); }
        } catch (e) {
          // the engine cannot be reached (or is off): the rest is not asked now; what is kept stays
          if (KANTE.failure(e) !== 'refused') break;
        }
      }
    }
    if (gen !== generation || !on()) return;
    // (offline, the stop that was nearest stays: you moved on, but the new one could not be asked)
    const wanted = new Set(want.map((t) => t.key));
    if (!online) for (const r of records.values()) if (r.kind === 'stop' && r.near) wanted.add(r.key);
    tidy(wanted, put);
  } finally { busy = false; }
}
/** Drops what is not wanted any more, has expired, or is over the size cap; writes what changed. */
function tidy(wanted: Set<string>, put: KeptRecord[] = []) {
  const { keep, drop } = O.prune([...records.values()], wanted, nowMs());
  for (const k of drop) { records.delete(k); asked.delete(k); }
  const kept = new Set(keep.map((r) => r.key));
  void write(put.filter((r) => kept.has(r.key)), drop);
  if (put.length || drop.length) changed();
}
/** Removes everything kept (Settings › Remove, or the switch turned off). */
export async function removeAll(): Promise<void> {
  generation++;
  const keys = [...records.keys()];
  records.clear();
  asked.clear();
  await loaded;
  const d = await db();
  if (d) await new Promise<void>((done) => {
    try {
      const tx = d.transaction('timetables', 'readwrite');
      tx.objectStore('timetables').clear();
      tx.oncomplete = tx.onerror = tx.onabort = () => done();
    } catch { done(); }
  });
  if (keys.length) changed();
}

// ---- Settings › Offline ----
const setStatus = document.getElementById('offlineKept');
const setClear = document.getElementById('offlineClear') as HTMLButtonElement | null;
/** "Stops: 3 · Journeys: 2 · Until 18:40", or that nothing is kept (one sentence of the app's own: translated whole,
 *  its numbers and time as they are). */
function renderSettings() {
  if (!setStatus || !setClear) return;
  const s = O.summary(records.values(), nowMs());
  const none = !s.stops && !s.journeys;
  setStatus.textContent = none ? (on() ? 'Nothing kept yet.' : 'Nothing is kept.') : `Stops: ${s.stops} · Journeys: ${s.journeys} · Until ${fmtTime(s.until)}`;
  setClear.hidden = none;
}

/** What this part of the page does when it starts (main.ts calls it, in the order the parts start). */
export function start() {
  let timer = 0;
  const go = () => { void round(); };
  const watch = () => {
    clearInterval(timer);
    timer = 0;
    if (document.hidden || !on()) return;
    timer = window.setInterval(go, LOOK_MS);
    go();
  };
  // (after the platform data, which knows the stops' edges and the nearest stop, and after the first map)
  void Promise.all([loaded, platformsReady]).then(() => { renderSettings(); watch(); });
  document.addEventListener('visibilitychange', watch);
  addEventListener('online', go);
  // a stop starred or removed, a journey saved or removed: what is new is asked, what is gone goes
  FAV_STOPS.KEY.onChange(go);
  SAVED_JOURNEYS.KEY.onChange(go);
  SETTINGS.onChange((patch) => {
    if (!('offlineTimetables' in patch)) return;
    if (patch.offlineTimetables) watch();
    else { clearInterval(timer); timer = 0; void removeAll(); } // (off: nothing kept any more)
    renderSettings();
  });
  setClear?.addEventListener('click', () => {
    if (!window.confirm('Remove the timetables kept for offline use? They are kept again the next time you are online, while the switch is on.')) return;
    void removeAll().then(renderSettings);
  });
  onKept(renderSettings);
  SETTINGS.onOpen(renderSettings);
}
