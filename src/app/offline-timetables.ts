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
import { jsonKey } from '../store.ts';
import type { LngLat } from '../geo.ts';
import {
  OFFLINE_TIMETABLES as O, WINDOW_S, clean, stopKey, tripKey, upcomingConns, upcomingDeps,
  type KeptBoard, type KeptConn, type KeptDep, type KeptRecord, type KeptTrip, type Shared, type Target,
} from '../offline-timetables.ts';

/** The nearest stop is kept only within this distance of where you last were (m). */
const NEAR_M = 1000;
/** While the page is shown, what is due is looked for this often (each target is asked at most every REFRESH_MS). */
const LOOK_MS = 5 * 60e3;

// ---- Who hears of a change (Settings' line, an open board or list) ----
const listeners = new Set<() => void>();
/** `fn` is called after what is kept changed. Returns what stops it. */
export function onKept(fn: () => void): () => void { listeners.add(fn); return () => listeners.delete(fn); }
const changed = () => { for (const fn of [...listeners]) { try { fn(); } catch (e) { console.error(e); } } };

/** Whether the switch is on (Settings › Offline). */
const on = () => SETTINGS.prefs().offlineTimetables;

// ---- On the device: IndexedDB, mirrored in memory (the readers below are synchronous) ----
const STORE = 'timetables';
const records = new Map<string, KeptRecord>();
/** Shared by the app's tabs (src/store.ts; Shared in src/offline-timetables.ts): when each target was last asked, so
 *  that two tabs do not ask the same; the removals, so that what one removes another does not keep again; and a count
 *  of changes, so that the others read what is kept again. */
const SHARED = jsonKey<Shared>('offline-timetables', { clean: O.cleanShared, default: () => ({ removed: 0, kept: 0, asked: {} }) });
/** When each target was last asked (Date.now()), in this tab: seeded from what is kept, and what storage could not
 *  keep (blocked, full). askedMap() takes the later of this and the shared one. */
const askedHere = new Map<string, number>();
/** The removals this tab has taken in (SHARED.removed as it last saw it), and the changes of the others it has read. */
let removedSeen = SHARED.get().removed, keptSeen = SHARED.get().kept;
/** Counts the removals taken in, here or in another tab: an answer to a request made before one is not kept. */
let generation = 0;
/** Counts the changes this tab made to what it holds: a read of IndexedDB that began before one is made again. */
let localChanges = 0;
/** Whether what is kept may still be kept: no removal since `gen` (here, or in another tab, whose storage event may
 *  not have come yet), and the switch on. */
const current = (gen: number) => gen === generation && SHARED.get().removed === removedSeen && on();
/** The last write to IndexedDB failed (full, blocked, closed): what is kept is kept for this visit only. Settings says so. */
let unsaved = false;

let dbP: Promise<IDBDatabase | null> | null = null;
function db(): Promise<IDBDatabase | null> {
  if (dbP) return dbP;
  const p: Promise<IDBDatabase | null> = new Promise((resolve) => {
    let settled = false;
    // (a failure: opened again when next needed, not never again this visit; an answer after one, the handle let go)
    const settle = (d: IDBDatabase | null) => {
      if (settled) { d?.close(); return; }
      settled = true;
      if (!d) queueMicrotask(() => { if (dbP === p) dbP = null; });
      resolve(d);
    };
    try {
      const req = indexedDB.open('santiago-offline', 1);
      req.onupgradeneeded = () => { if (!req.result.objectStoreNames.contains(STORE)) req.result.createObjectStore(STORE, { keyPath: 'key' }); };
      req.onsuccess = () => {
        const d = req.result;
        // another version of the page wants it (a newer app in another tab), or the browser closed it (storage cleared,
        // a disk error): let go of it, and opened again when next needed
        const forget = () => { if (dbP === p) dbP = null; };
        d.onversionchange = () => { d.close(); forget(); };
        d.onclose = forget;
        settle(d);
      };
      req.onerror = () => settle(null);
      req.onblocked = () => settle(null);
    } catch { resolve(null); } // (no IndexedDB: a private window in some browsers; kept for this visit only)
  });
  dbP = p;
  return p;
}
/** One transaction on the store: whether it completed (false: no database, or it failed or was aborted, full). Not
 *  when `gen` is given and a removal came meanwhile. */
async function inStore(mode: IDBTransactionMode, fn: (store: IDBObjectStore) => void, gen?: number): Promise<boolean> {
  const d = await db();
  if (!d || (gen !== undefined && !current(gen))) return false;
  return new Promise<boolean>((done) => {
    try {
      const tx = d.transaction(STORE, mode);
      fn(tx.objectStore(STORE));
      tx.oncomplete = () => done(true);
      tx.onerror = tx.onabort = () => done(false);
    } catch {
      // (closed under it without a word: opened again next time)
      dbP = null;
      done(false);
    }
  });
}
/** Puts and deletes records, in one transaction, unless a removal came since `gen`. Whether it could; the other tabs
 *  are told to read what is kept again. */
async function write(put: KeptRecord[], del: string[], gen: number): Promise<boolean> {
  if (!put.length && !del.length) return true;
  const ok = await inStore('readwrite', (store) => {
    for (const r of put) store.put(r);
    for (const k of del) store.delete(k);
  }, gen);
  if (ok) {
    const sh = SHARED.get();
    if (sh.removed === removedSeen && SHARED.set({ ...sh, kept: sh.kept + 1 })) keptSeen = sh.kept + 1;
  }
  return ok;
}
/** What is kept, read as the app starts, and again when another tab changed it: what is held in memory becomes what
 *  IndexedDB has. Not when a removal comes meanwhile, nor with the switch off; read again when this tab changed what
 *  it holds meanwhile. Those who listen hear of it when it changed what is held. */
async function read(): Promise<void> {
  for (;;) {
    const gen = generation, changes = localChanges;
    if (!on()) return;
    const d = await db();
    if (!d) return;
    const all = await new Promise<unknown[]>((done) => {
      try {
        const req = d.transaction(STORE).objectStore(STORE).getAll();
        req.onsuccess = () => done(req.result as unknown[]);
        req.onerror = () => done([]);
      } catch { dbP = null; done([]); }
    });
    if (!current(gen)) return;
    if (changes !== localChanges) continue;
    const before = [...records.values()].map((r) => `${r.key}@${r.at}`).sort().join();
    const bad: string[] = [];
    records.clear();
    for (const v of all) {
      const r = clean(v);
      if (!r) { const k = (v as { key?: unknown })?.key; if (typeof k === 'string') bad.push(k); continue; }
      records.set(r.key, r);
      // (asked then, by the wall clock: due again REFRESH_MS after it; one asked "later" than now, never)
      const t = O.askedFrom(r, nowMs(), Date.now());
      if (t > (askedHere.get(r.key) ?? 0)) askedHere.set(r.key, t);
    }
    if (bad.length) void write([], bad, gen);
    if ([...records.values()].map((r) => `${r.key}@${r.at}`).sort().join() !== before) changed();
    return;
  }
}
const loaded = typeof indexedDB === 'undefined' ? Promise.resolve() : read();

/** When each target was last asked (Date.now()): the later of this tab's and the one the tabs share. */
function askedMap(): Map<string, number> {
  const m = new Map(askedHere);
  for (const [k, t] of Object.entries(SHARED.get().asked)) m.set(k, Math.max(m.get(k) ?? 0, t));
  return m;
}
/** `key` is asked now: for this tab, and for the others (which then do not ask it too). */
function markAsked(key: string, t: number) {
  askedHere.set(key, t);
  const sh = SHARED.get();
  if (sh.removed === removedSeen) SHARED.set({ ...sh, asked: { ...sh.asked, [key]: t } });
}
/** What is no longer a target (unstarred, removed, no longer the nearest) is forgotten as asked: asked again at once
 *  should it come back. Written only when that changes anything. */
function forgetAsked(keep: ReadonlySet<string>) {
  for (const k of [...askedHere.keys()]) if (!keep.has(k)) askedHere.delete(k);
  const sh = SHARED.get();
  const left = Object.entries(sh.asked).filter(([k]) => keep.has(k));
  if (left.length !== Object.keys(sh.asked).length && sh.removed === removedSeen) SHARED.set({ ...sh, asked: Object.fromEntries(left) });
}

// ---- Reading: what is kept and still to come ----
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
/** A round is at work; `again`: something asked for one meanwhile (a stop starred, a journey saved, back online), and
 *  it goes round once more when it is done. */
let busy = false, again = false;
/** Rounds, one at a time: what is due is asked, and what is no longer wanted or has expired goes. */
async function round(): Promise<void> {
  if (busy) { again = true; return; }
  busy = true;
  try {
    // (the platform data first: it knows the stop nearest to you, which would otherwise be dropped as not wanted)
    await Promise.all([loaded, platformsReady]);
    do { again = false; await once(); } while (again);
  } finally { busy = false; again = false; }
}
/** One round. The targets are read again before each request and before what is kept is tidied: a stop unstarred or
 *  a journey removed meanwhile is neither asked nor kept. */
async function once(): Promise<void> {
  const gen = generation;
  const put: KeptRecord[] = [];
  for (;;) {
    if (document.hidden || !allowed() || !current(gen)) break;
    const t = O.dueTargets(targets(), askedMap(), Date.now())[0];
    if (!t) break;
    markAsked(t.key, Date.now());
    try {
      const r = t.kind === 'stop' ? await askStop(t) : await askTrip(t);
      if (r && current(gen) && targets().some((x) => x.key === r.key)) { records.set(r.key, r); put.push(r); localChanges++; }
    } catch (e) {
      // the engine cannot be reached (or is off): the rest is not asked now; what is kept stays
      if (KANTE.failure(e) !== 'refused') break;
    }
  }
  if (current(gen)) tidy(put, gen);
}
/** Drops what is not wanted any more, has expired, or is over the size cap, and writes what changed; nothing written
 *  nor told when nothing did. The stop that was the nearest stays until the one nearest now is kept (wantedKeys()). */
function tidy(put: KeptRecord[], gen: number) {
  const want = targets();
  forgetAsked(new Set(want.map((t) => t.key)));
  const { keep, drop } = O.prune([...records.values()], O.wantedKeys(want, records.values()), nowMs());
  for (const k of drop) records.delete(k);
  const kept = new Set(keep.map((r) => r.key));
  const puts = put.filter((r) => kept.has(r.key));
  if (!puts.length && !drop.length) return;
  localChanges++;
  changed();
  // (what could not be put is held for this visit only: Settings says so, until a write succeeds again)
  void write(puts, drop, gen).then((ok) => {
    if (!puts.length || !current(gen) || unsaved === !ok) return;
    unsaved = !ok;
    changed();
  });
}
/** Forgets what this tab holds (memory only). */
function forget() {
  const had = records.size > 0;
  records.clear();
  askedHere.clear();
  localChanges++;
  return had;
}
/** Removes everything kept (Settings › Remove, or the switch turned off), in every tab. */
export async function removeAll(): Promise<void> {
  generation++;
  const sh = SHARED.get();
  SHARED.set({ removed: sh.removed + 1, kept: sh.kept, asked: {} });
  removedSeen = SHARED.get().removed; // (storage blocked: as it is, and only this tab is concerned)
  forget();
  // (the first read may still be at work: what it brings back is left out, as it began before the removal; once more
  // after it all the same)
  await loaded;
  forget();
  if (!await inStore('readwrite', (store) => store.clear()) && typeof indexedDB !== 'undefined') {
    // (the clear could not be made: the whole database goes instead; the other tabs let go of theirs, onversionchange)
    const d = await (dbP ?? Promise.resolve(null));
    d?.close();
    dbP = null;
    try { indexedDB.deleteDatabase('santiago-offline'); } catch { /* none to delete */ }
  }
  unsaved = false; // (nothing held: nothing to say)
  changed();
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
  const line = document.createElement('span');
  line.textContent = none ? (on() ? 'Nothing kept yet.' : 'Nothing is kept.') : `Stops: ${s.stops} · Journeys: ${s.journeys} · Until ${fmtTime(s.until)}`;
  // (the device would not keep them: full, or its storage blocked; a sentence of its own, translated whole)
  const lost = document.createElement('span');
  lost.textContent = 'They could not be saved on this device: kept until the app is closed.';
  setStatus.replaceChildren(...(unsaved && !none ? [line, ' ', lost] : [line]));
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
  // Another tab removed everything: what this one holds goes too, and what it is asking is not kept. Another tab kept
  // something, or let it go: read again.
  SHARED.onChange((elsewhere) => {
    if (!elsewhere) return;
    const sh = SHARED.get();
    if (sh.removed !== removedSeen) {
      removedSeen = sh.removed;
      keptSeen = sh.kept;
      generation++;
      if (forget()) changed();
      void read();
    } else if (sh.kept !== keptSeen) {
      keptSeen = sh.kept;
      void read();
    }
  });
}
