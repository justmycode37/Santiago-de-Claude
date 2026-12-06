// What time it is now, for everything that is timed against the timetable: journeys, countdowns, departures, where
// a vehicle is. This is the page's one estimate of the engine's time. Two things can set it apart from the phone's
// own clock:
//
//   - A simulated clock, for trying the app at another time of day. Developer mode (Settings) starts it at a moment,
//     and so does opening the page with ?clock=2026-11-23T08:00 (Swiss time; a time with Z or an offset is read as
//     written); it runs on from there, and every request to the engine asks for that time (src/engine.ts), so its
//     answers carry the simulated time. It is kept for the tab (sessionStorage), so a reload goes on with it;
//     ?clock=off, developer mode or the chip on the map (src/app/map-controls.ts) ends it.
//   - The engine's clock. Every answer of the engine says when it was worked out: its Date header, and the `t` of
//     those that carry one (/api/vehicles, /api/due, a trip's position), in whole seconds (src/engine.ts call() and
//     the live stream note them). Each arrives a little after its second, so the engine's time is set by the answer
//     that came soonest after its second (the least delay seen among the last ENGINE_SAMPLES), measured on the
//     page's monotonic clock (performance.now()), and never goes back: engineNow(), smooth enough to move vehicles
//     on the map by. A phone whose clock is off by a few minutes would count down to the wrong moment; when the
//     phone is more than SKEW_MIN_MS off that estimate, nowMs() takes it instead.
//
// Intervals measured on the phone (how old a GPS fix is, how long since the last request) stay on Date.now(): it
// is only the moment against the timetable that moves.

/** A difference to the engine's clock below this is the Date header's own uncertainty and the way there and back. */
export const SKEW_MIN_MS = 20000;
/** A skew is only replaced by one that differs by more than this (so it does not wobble from answer to answer). */
const SKEW_STEP_MS = 5000;
const KEY = 'clock';

/** "2026-11-23T08:00" (Swiss time) → that moment in ms; "off" → 'off'; anything that is not a time → null. */
export function parseClock(q: string | null | undefined, fromSwiss: (date: string, time: string) => number): number | 'off' | null {
  const v = (q || '').trim();
  if (!v) return null;
  if (/^(off|stop|none|0)$/i.test(v)) return 'off';
  // with a zone ("Z", "+01:00"): as written
  if (/T.*([zZ]|[+-]\d\d:?\d\d)$/.test(v)) { const t = Date.parse(v); return Number.isFinite(t) ? t : null; }
  const m = /^(\d{4}-\d{2}-\d{2})(?:[T ](\d{1,2}:\d{2}(?::\d{2})?))?$/.exec(v);
  if (!m) return null;
  const t = fromSwiss(m[1], m[2] || '00:00');
  return Number.isFinite(t) ? t : null;
}

/** How many answers the engine's time is worked out from: the least delay among them. */
const ENGINE_SAMPLES = 20;

interface StorageLike { getItem(k: string): string | null; setItem(k: string, v: string): void; removeItem(k: string): void }
export interface ClockEnv {
  /** The phone's clock (ms). */
  now: () => number;
  /** The page's monotonic clock (ms; performance.now()): what the engine's time is measured on. */
  perf: () => number;
  /** Where a simulated clock is kept for the tab (sessionStorage); null: this page only. */
  storage: StorageLike | null;
  /** The ?clock= of the page's address (null: none). */
  param: string | null;
  fromSwiss: (date: string, time: string) => number;
}

export function makeClock(env: ClockEnv) {
  const get = () => { try { return env.storage ? env.storage.getItem(KEY) : null; } catch (e) { return null; } };
  const put = (v: string | null) => {
    try { if (!env.storage) return; if (v == null) env.storage.removeItem(KEY); else env.storage.setItem(KEY, v); } catch (e) { /* this page only */ }
  };
  // the simulated clock: how far ahead of the phone's clock it is (ms), or null
  let sim: number | null = null;
  const asked = parseClock(env.param, env.fromSwiss);
  if (asked === 'off') put(null);
  else if (asked != null) { sim = asked - env.now(); put(String(sim)); }
  if (sim == null && asked !== 'off') { const v = Number(get()); sim = get() != null && Number.isFinite(v) ? v : null; }
  let skew = 0;
  // The engine's time: each answer's delay past its second (s on env.perf() less the engine's s), the least of the
  // last ENGINE_SAMPLES, and the latest time given (never back). `era` counts the simulated clock's starts and stops:
  // an answer to a request sent before one is about another time.
  const delays: number[] = [];
  let least = Infinity, given = -Infinity, era = 0;
  const forget = () => { delays.length = 0; least = Infinity; given = -Infinity; era++; };
  const listeners = new Set<() => void>();
  const changed = () => listeners.forEach((f) => { try { f(); } catch (e) { console.warn(e); } });
  const nowMs = () => env.now() + (sim ?? skew);
  /** The engine's time (unix s, fractional) at `perfMs`; NaN before any answer. */
  const engineAt = (perfMs: number) => (Number.isFinite(least) ? perfMs / 1000 - least : NaN);
  /** The phone's clock set right by the engine's, when it is off by more than SKEW_MIN_MS (not while simulated). */
  const setSkew = () => {
    if (sim != null) return;
    const e = engineAt(env.perf());
    if (!Number.isFinite(e)) return;
    const s = e * 1000 - env.now(), next = Math.abs(s) > SKEW_MIN_MS ? s : 0;
    if (Math.abs(next - skew) <= SKEW_STEP_MS) return;
    skew = next;
    changed();
  };
  // (noteT() below)
  function noteT(t: number | null | undefined, perfMs: number, sentIn = era) {
    if (t == null || !Number.isFinite(t) || !Number.isFinite(perfMs) || sentIn !== era) return;
    delays.push(perfMs / 1000 - t);
    if (delays.length > ENGINE_SAMPLES) delays.shift();
    least = Math.min(...delays);
    setSkew();
  }
  return {
    /** Now, in ms on the wall clock: the simulated clock while it runs, else the phone's (set right by the engine's
     *  when it is off). For anything shown, or compared with the timetable. */
    nowMs,
    /** Now, in whole seconds (the engine's unix times). */
    nowS: () => Math.floor(nowMs() / 1000),
    /** The engine's time now (unix s, fractional), smooth and never going back: for moving things on by (a vehicle
     *  along its way). The simulated time while it runs. Before any answer of the engine, nowMs()'s. */
    engineNow(): number {
      const e = engineAt(env.perf());
      if (!Number.isFinite(e)) return nowMs() / 1000;
      given = Math.max(given, e);
      return given;
    },
    /** How far now is ahead of the phone's clock (ms): to carry a time measured on the phone (a GPS fix) over. */
    offset: () => sim ?? skew,
    /** The clock is simulated (?clock=). */
    simulated: () => sim != null,
    /** The simulated clock, in unix seconds, for a request to the engine; undefined while the clock is real. */
    simS: (): number | undefined => (sim == null ? undefined : Math.floor(nowMs() / 1000)),
    /** Starts the simulated clock at `atMs` (it runs on from there); not a time: nothing changes. */
    start(atMs: number) {
      if (!Number.isFinite(atMs)) return;
      sim = atMs - env.now();
      put(String(sim));
      forget();
      changed();
    },
    /** Ends the simulated clock: back to the real time. */
    stop() {
      if (sim == null) return;
      sim = null;
      put(null);
      forget();
      changed();
    },
    /** What a request is sent in: an answer is only about now if the simulated clock did not start or stop meanwhile. */
    era: () => era,
    /** An answer of the engine came in at `perfMs` (env.perf()), worked out for second `t` (unix s) of the clock it
     *  was asked under (the simulated one, or the real one); `sentIn`: era() as the request went. */
    noteT,
    /** An answer's Date header (the real time, whole seconds), come in at `perfMs`: noted as noteT() is, unless the
     *  clock is simulated. */
    noteDate(header: string | null | undefined, perfMs: number, sentIn = era) {
      if (sim != null || !header) return;
      const ms = Date.parse(header);
      if (Number.isFinite(ms)) noteT(ms / 1000, perfMs, sentIn);
    },
    /** fn() is called when now jumps: the simulated clock ended, or the phone's clock was found to be off. */
    onChange(fn: () => void) { listeners.add(fn); return () => listeners.delete(fn); },
  };
}
export type Clock = ReturnType<typeof makeClock>;
