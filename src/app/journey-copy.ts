// Offline fallback copy of the active journey, saved on pagehide/hide and shown when reopening offline.
import { jsonKey } from '../store.ts';
import { journey } from './state.ts';
import { fmtTime, journeyEnd, lineLabel, stopName, type JourneyRideStep } from './journey-steps.ts';
import { cap, platformOf, platformWord } from './live-vehicles.ts';
import { categoryMode } from '../line-colors.ts';
import { nowMs } from '../now.ts';

const AFTER_END = 30 * 60e3;
const MAX_AGE = 12 * 3600e3;

export interface CopyRide { dep: string; line: string; from: string; fromAt: string; arr: string; to: string; toAt: string }
export interface JourneyCopy { to: string; at: number; end: number; rides: CopyRide[] }

const str = (v: unknown) => (typeof v === 'string' && v.length <= 200 ? v : null);

function cleanRide(v: unknown): CopyRide | null {
  const o = v as Record<string, unknown> | null;
  if (!o || typeof o !== 'object') return null;
  const r = { dep: str(o.dep), line: str(o.line), from: str(o.from), fromAt: str(o.fromAt), arr: str(o.arr), to: str(o.to), toAt: str(o.toAt) };
  return Object.values(r).every((x) => x != null) ? (r as CopyRide) : null;
}

const KEPT = jsonKey<JourneyCopy | null>('journey-copy', {
  clean(saved) {
    const o = saved as Partial<JourneyCopy> | null;
    if (!o || typeof o.to !== 'string' || typeof o.at !== 'number' || typeof o.end !== 'number' || !Array.isArray(o.rides)) return undefined;
    const rides = o.rides.slice(0, 12).map(cleanRide).filter((r): r is CopyRide => !!r);
    return rides.length ? { to: o.to, at: o.at, end: o.end, rides } : null;
  },
  default: () => null,
  empty: (k) => !k,
});

function at(st: JourneyRideStep, end: 'from' | 'to') {
  const p = platformOf(st.s[end]);
  return p === '–' ? '' : `${platformWord(st.s.line)} ${p}`;
}

function lineName(st: JourneyRideStep) {
  const label = lineLabel(st.s.line);
  return /^\d/.test(label) ? `${cap(categoryMode(st.s.line.category))} ${label}` : label;
}

const rideOf = (st: JourneyRideStep): CopyRide => ({
  dep: fmtTime(st.t0), line: lineName(st), from: stopName(st.s.from), fromAt: at(st, 'from'),
  arr: fmtTime(st.t1), to: stopName(st.s.to), toAt: at(st, 'to'),
});

function keep() {
  if (!journey.dest || !journey.conn) return;
  const rides = journey.steps.filter((st): st is JourneyRideStep => st.type === 'ride');
  KEPT.set(rides.length ? { to: journey.dest.title, at: Date.now(), end: journeyEnd(), rides: rides.map(rideOf) } : null);
}

let reopened: string | null = null;
export function reopening(to: string) { reopened = to; }
export function copyLoaded() { reopened = null; }
export function planChanged() { reopened = null; }
export function copyGone() { reopened = null; KEPT.set(null); }

export function copyFor(to: string): JourneyCopy | null {
  const c = KEPT.get();
  if (!c || c.to !== to || reopened !== to) return null;
  if (Date.now() - c.at > MAX_AGE || nowMs() - c.end > AFTER_END) return null;
  return c;
}

export function start() {
  addEventListener('pagehide', keep);
  const keepIfHidden = () => { if (document.visibilityState === 'hidden') keep(); };
  document.addEventListener('visibilitychange', keepIfHidden);
  addEventListener('app:live-changed', keepIfHidden);
}
