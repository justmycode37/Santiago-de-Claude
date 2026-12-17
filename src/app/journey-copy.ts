// Offline fallback copy of the active journey, saved on pagehide/hide and shown when reopening offline.
import { jsonKey } from '../store.ts';
import { journey } from './state.ts';
import { fmtTime, journeyEnd, lineLabel, stopName, type JourneyRideStep } from './journey-steps.ts';
import { cap, platformOf, platformWord } from './live-vehicles.ts';
import { categoryMode } from '../line-colors.ts';
import { nowMs } from '../now.ts';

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
  default: () => null, empty: (k) => !k,
});

const at = (st: JourneyRideStep, end: 'from' | 'to') => (platformOf(st.s[end]) === '–' ? '' : `${platformWord(st.s.line)} ${platformOf(st.s[end])}`);
const lineName = (st: JourneyRideStep) => (/^\d/.test(lineLabel(st.s.line)) ? `${cap(categoryMode(st.s.line.category))} ${lineLabel(st.s.line)}` : lineLabel(st.s.line));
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
export const reopening = (to: string) => { reopened = to; };
export const copyLoaded = () => { reopened = null; };
export const planChanged = () => { reopened = null; };
export function copyGone() {
  reopened = null;
  KEPT.set(null);
}
export function copyFor(to: string): JourneyCopy | null {
  const c = KEPT.get();
  return !c || c.to !== to || reopened !== to || Date.now() - c.at > 12 * 3600e3 || nowMs() - c.end > 30 * 60e3 ? null : c;
}
export function start() {
  addEventListener('pagehide', keep);
  const keepIfHidden = () => { if (document.visibilityState === 'hidden') keep(); };
  document.addEventListener('visibilitychange', keepIfHidden);
  addEventListener('app:live-changed', keepIfHidden);
}
