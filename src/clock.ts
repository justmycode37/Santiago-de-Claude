// What time it is now, for everything that is timed against the timetable: journeys, countdowns, departures, where
// a vehicle is. Two things can set it apart from the phone's own clock:
//
//   - A simulated clock, for trying the app at another time of day. Developer mode (Settings) starts it at a moment,
//     and so does opening the page with ?clock=2026-11-23T08:00 (Swiss time; a time with Z or an offset is read as
//     written); it runs on from there, and every request to the engine asks for that time (src/engine.ts). It is
//     kept for the tab (sessionStorage), so a reload goes on with it; ?clock=off, developer mode or the chip on the
//     map (src/app/map-controls.ts) ends it.
//   - The engine's clock. A phone whose clock is off by a few minutes would count down to the wrong moment; every
//     answer of the engine carries its Date header, and when the phone is more than SKEW_MIN_MS off, the engine's
//     time is taken instead.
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

/**
 * How far the phone's clock is behind the engine's (ms; negative: ahead), from an answer's Date header and when the
 * request was sent and its answer came in (phone ms); null when the header cannot be read. The header has whole
 * seconds: the engine's time was half a second past it on average, and it was taken halfway along the way.
 */
export function serverSkew(header: string | null | undefined, sentAt: number, receivedAt: number): number | null {
  const server = header ? Date.parse(header) : NaN;
  if (!Number.isFinite(server) || !(receivedAt >= sentAt)) return null;
  return server + 500 - (sentAt + receivedAt) / 2;
}

interface StorageLike { getItem(k: string): string | null; setItem(k: string, v: string): void; removeItem(k: string): void }
export interface ClockEnv {
  /** The phone's clock (ms). */
  now: () => number;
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
  const listeners = new Set<() => void>();
  const changed = () => listeners.forEach((f) => { try { f(); } catch (e) { console.warn(e); } });
  const nowMs = () => env.now() + (sim ?? skew);
  return {
    /** Now, in ms: the simulated clock while it runs, else the phone's (set right by the engine's when it is off). */
    nowMs,
    /** Now, in whole seconds (the engine's unix times). */
    nowS: () => Math.floor(nowMs() / 1000),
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
      changed();
    },
    /** Ends the simulated clock: back to the real time. */
    stop() {
      if (sim == null) return;
      sim = null;
      put(null);
      changed();
    },
    /** An answer of the engine came in: its Date header, when the request was sent and when the answer came (phone ms). */
    noteServerDate(header: string | null | undefined, sentAt: number, receivedAt: number) {
      if (sim != null) return;
      const s = serverSkew(header, sentAt, receivedAt);
      if (s == null) return;
      const next = Math.abs(s) > SKEW_MIN_MS ? s : 0;
      if (Math.abs(next - skew) <= SKEW_STEP_MS) return;
      skew = next;
      changed();
    },
    /** fn() is called when now jumps: the simulated clock ended, or the phone's clock was found to be off. */
    onChange(fn: () => void) { listeners.add(fn); return () => listeners.delete(fn); },
  };
}
export type Clock = ReturnType<typeof makeClock>;
