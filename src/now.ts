// The page's clock (src/clock.ts): now for the timetable, a simulated clock from developer mode or ?clock=, set right
// by the engine's; and the engine's time, for moving things on by.
import { makeClock, type ClockEnv } from './clock.ts';
import { fromSwiss } from './swiss-time.ts';

// The page, as far as the clock needs it. Also loaded by the tests in node, which have no page: the real clock then
// (and checked by tools/tsconfig.json, which has no DOM types).
const page = globalThis as {
  location?: { search: string; href: string };
  history?: { state: unknown; replaceState(state: unknown, unused: string, url: string): void };
  sessionStorage?: ClockEnv['storage'];
};
const param = page.location && page.history ? new URLSearchParams(page.location.search).get('clock') : null;
// read once: the address goes on without it, so a reload goes on with the clock as it runs (kept for the tab)
if (param != null) {
  try {
    const u = new URL(page.location!.href);
    u.searchParams.delete('clock');
    page.history!.replaceState(page.history!.state, '', u.pathname + u.search + u.hash);
  } catch (e) { /* the address keeps it */ }
}
let storage: ClockEnv['storage'] = null;
try { storage = page.location ? page.sessionStorage || null : null; } catch (e) { storage = null; }

export const CLOCK = makeClock({ now: () => Date.now(), perf: () => performance.now(), storage, param, fromSwiss });
/** Now in ms, for anything timed against the timetable (src/clock.ts). */
export const nowMs = () => CLOCK.nowMs();
/** Now in unix seconds. */
export const nowS = () => CLOCK.nowS();
/** The engine's time now (unix s, fractional): smooth and never going back, for moving a vehicle on along its way. */
export const engineNow = () => CLOCK.engineNow();
/** A time measured on the phone's clock (a GPS fix's), on the page's clock. */
export const toNow = (phoneMs: number) => phoneMs + CLOCK.offset();
