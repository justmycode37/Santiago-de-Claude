import { defineKey } from './store.ts';

export const SKEW_MIN_MS = 20000;
const SKEW_STEP_MS = 5000;
const ENGINE_SAMPLES = 20;

const SIM_KEY = defineKey<number | null>('clock', {
  area: 'session',
  parse: (raw) => (Number.isFinite(Number(raw)) ? Number(raw) : undefined),
  serialize: (ms) => (ms == null ? null : String(ms)),
  default: () => null,
});

export function parseClock(q: string | null | undefined, fromSwiss: (date: string, time: string) => number): number | 'off' | null {
  const v = (q || '').trim();
  if (!v) return null;
  if (/^(off|stop|none|0)$/i.test(v)) return 'off';
  if (/T.*([zZ]|[+-]\d\d:?\d\d)$/.test(v)) { const t = Date.parse(v); return Number.isFinite(t) ? t : null; }
  const m = /^(\d{4}-\d{2}-\d{2})(?:[T ](\d{1,2}:\d{2}(?::\d{2})?))?$/.exec(v);
  if (!m) return null;
  const t = fromSwiss(m[1], m[2] || '00:00');
  return Number.isFinite(t) ? t : null;
}

export interface ClockEnv {
  now: () => number;
  perf: () => number;
  param: string | null;
  fromSwiss: (date: string, time: string) => number;
}

export function makeClock(env: ClockEnv) {
  let sim: number | null = null;
  const asked = parseClock(env.param, env.fromSwiss);
  if (asked === 'off') SIM_KEY.set(null);
  else if (asked != null) { sim = asked - env.now(); SIM_KEY.set(sim); }
  if (sim == null && asked !== 'off') sim = SIM_KEY.get();

  let skew = 0, least = Infinity, given = -Infinity, era = 0;
  const delays: number[] = [];
  const listeners = new Set<() => void>();
  const forget = () => { delays.length = 0; least = Infinity; given = -Infinity; era++; };
  const changed = () => listeners.forEach((f) => { try { f(); } catch (e) { console.warn(e); } });
  const nowMs = () => env.now() + (sim ?? skew);
  const engineAt = (perfMs: number) => (Number.isFinite(least) ? perfMs / 1000 - least : NaN);

  const setSkew = () => {
    if (sim != null) return;
    const e = engineAt(env.perf());
    if (!Number.isFinite(e)) return;
    const s = e * 1000 - env.now(), next = Math.abs(s) > SKEW_MIN_MS ? s : 0;
    if (Math.abs(next - skew) <= SKEW_STEP_MS) return;
    skew = next;
    changed();
  };

  function noteT(t: number | null | undefined, perfMs: number, sentIn = era) {
    if (t == null || !Number.isFinite(t) || !Number.isFinite(perfMs) || sentIn !== era) return;
    delays.push(perfMs / 1000 - t);
    if (delays.length > ENGINE_SAMPLES) delays.shift();
    least = Math.min(...delays);
    setSkew();
  }

  return {
    nowMs,
    nowS: () => Math.floor(nowMs() / 1000),
    engineNow(): number {
      const e = engineAt(env.perf());
      if (!Number.isFinite(e)) return nowMs() / 1000;
      given = Math.max(given, e);
      return given;
    },
    offset: () => sim ?? skew,
    simulated: () => sim != null,
    simS: (): number | undefined => (sim == null ? undefined : Math.floor(nowMs() / 1000)),
    start(atMs: number) {
      if (!Number.isFinite(atMs)) return;
      sim = atMs - env.now();
      SIM_KEY.set(sim);
      forget();
      changed();
    },
    stop() {
      if (sim == null) return;
      sim = null;
      SIM_KEY.set(null);
      forget();
      changed();
    },
    era: () => era,
    noteT,
    noteDate(header: string | null | undefined, perfMs: number, sentIn = era) {
      if (sim != null || !header) return;
      const ms = Date.parse(header);
      if (Number.isFinite(ms)) noteT(ms / 1000, perfMs, sentIn);
    },
    onChange(fn: () => void) { listeners.add(fn); return () => listeners.delete(fn); },
  };
}
export type Clock = ReturnType<typeof makeClock>;
