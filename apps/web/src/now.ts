import { defineKey } from './store.ts';
import { fromSwiss } from './swiss-time.ts';
export const SKEW_MIN_MS = 20000;
const SKEW_STEP_MS = 5000,
  ENGINE_SAMPLES = 20;
const SIM_KEY = defineKey<number | null>('clock', {
  area: 'session',
  parse: (raw) => (Number.isFinite(Number(raw)) ? Number(raw) : undefined),
  serialize: (ms) => (ms == null ? null : String(ms)),
  default: () => null,
});
export function parseClock(
  q: string | null | undefined,
  parseSwiss: (date: string, time: string) => number,
): number | 'off' | null {
  // (a "+" in an address arrives as a space: "2026-11-23T08:00 01:00")
  const v = (q || '')
    .trim()
    .replace(/^(\d{4}-\d\d-\d\d) /, '$1T')
    .replace(/(T\S+) (\d\d:?\d\d)$/, '$1+$2');
  if (!v) return null;
  if (/^(off|stop|none|0)$/i.test(v)) return 'off';
  if (/T.*([zZ]|[+-]\d\d:?\d\d)$/.test(v)) return Number.isFinite(Date.parse(v)) ? Date.parse(v) : null;
  const m = /^(\d{4}-\d{2}-\d{2})(?:T(\d{1,2}:\d{2}(?::\d{2})?))?$/.exec(v),
    t = m ? parseSwiss(m[1], m[2] || '00:00') : NaN;
  return Number.isFinite(t) ? t : null;
}
export interface ClockEnv {
  now: () => number;
  perf: () => number;
  param: string | null;
  fromSwiss: (date: string, time: string) => number;
}
export function makeClock(env: ClockEnv) {
  let sim: number | null = null,
    skew = 0,
    least = Infinity,
    given = -Infinity,
    era = 0;
  const asked = parseClock(env.param, env.fromSwiss);
  if (asked === 'off') SIM_KEY.set(null);
  else if (asked != null) SIM_KEY.set((sim = asked - env.now()));
  else sim = SIM_KEY.get();
  const delays: number[] = [],
    listeners = new Set<() => void>();
  const changed = () =>
    listeners.forEach((f) => {
      try {
        f();
      } catch (e) {
        console.warn(e);
      }
    });
  const nowMs = () => env.now() + (sim ?? skew),
    engineAt = (perfMs: number) => (Number.isFinite(least) ? perfMs / 1000 - least : NaN);
  const setSim = (next: number | null) => {
    SIM_KEY.set((sim = next));
    [delays.length, least, given, era] = [0, Infinity, -Infinity, era + 1];
    changed();
  };
  function noteT(t: number | null | undefined, perfMs: number, sentIn = era) {
    if (t == null || !Number.isFinite(t) || !Number.isFinite(perfMs) || sentIn !== era) return;
    if (delays.push(perfMs / 1000 - t) > ENGINE_SAMPLES) delays.shift();
    least = Math.min(...delays);
    const e = sim == null ? engineAt(env.perf()) : NaN;
    if (!Number.isFinite(e)) return;
    const s = e * 1000 - env.now(),
      next = Math.abs(s) > SKEW_MIN_MS - (skew ? SKEW_STEP_MS : 0) ? s : 0; // (once corrected, not dropped at the same edge)
    if (Math.abs(next - skew) <= SKEW_STEP_MS) return;
    skew = next;
    changed();
  }
  return {
    nowMs,
    nowS: () => Math.floor(nowMs() / 1000),
    offset: () => sim ?? skew,
    simulated: () => sim != null,
    era: () => era,
    noteT,
    simS: (): number | undefined => (sim == null ? undefined : Math.floor(nowMs() / 1000)),
    engineNow: (): number =>
      ((e) => (Number.isFinite(e) ? (given = Math.max(given, e)) : nowMs() / 1000))(engineAt(env.perf())),
    start: (atMs: number) => {
      if (Number.isFinite(atMs)) setSim(atMs - env.now());
    },
    stop: () => {
      if (sim != null) setSim(null);
    },
    noteDate: (header: string | null | undefined, perfMs: number, sentIn = era) => {
      const ms = sim == null && header ? Date.parse(header) : NaN;
      if (Number.isFinite(ms)) noteT(ms / 1000, perfMs, sentIn);
    },
    onChange: (fn: () => void) => (listeners.add(fn), () => listeners.delete(fn)),
  };
}
export type Clock = ReturnType<typeof makeClock>;
const page = globalThis as {
  location?: { search: string; href: string };
  history?: { state: unknown; replaceState(s: unknown, u: string, url: string): void };
};
const param = page.location && page.history ? new URLSearchParams(page.location.search).get('clock') : null;
if (param?.trim() && parseClock(param, fromSwiss) == null) console.warn('?clock= is not a time; ignored', param);
if (param != null)
  try {
    const u = new URL(page.location!.href);
    u.searchParams.delete('clock');
    page.history!.replaceState(page.history!.state, '', u.pathname + u.search + u.hash);
  } catch {}
export const CLOCK = makeClock({ now: () => Date.now(), perf: () => performance.now(), param, fromSwiss });
export const nowMs = () => CLOCK.nowMs(),
  nowS = () => CLOCK.nowS();
export const engineNow = () => CLOCK.engineNow(),
  toNow = (phoneMs: number) => phoneMs + CLOCK.offset();
