// ---- The journey on show, kept as text as the page goes out of sight: shown when that journey has to be planned again
//      with no connection. Android may end the app while it is out of sight and opens it again where it was
//      (resume.ts), or a reload opens the journey of its history entry (journey-nav.ts); either plans it again,
//      which needs the engine. Offline, the sheet says so and plans again once the phone is online (pill.ts); until
//      then this copy shows what the journey was when last seen: each ride with its times, line and platforms. ----
import { jsonKey } from '../store.ts';
import { journey } from './state.ts';
import { fmtTime, journeyEnd, lineLabel, stopName, type JourneyRideStep } from './journey-steps.ts';
import { cap, platformOf, platformWord } from './live-vehicles.ts';
import { categoryMode } from '../line-colors.ts';
import { nowMs } from '../now.ts';

/** A copy for a journey that ended longer ago than this is not shown. */
const AFTER_END = 30 * 60e3;
/** Nor one kept longer ago than this. */
const MAX_AGE = 12 * 3600e3;

/** A ride of the copy, as the sheet shows it: its times, line, stops and platforms ("Platform 49", or ''). */
export interface CopyRide { dep: string; line: string; from: string; fromAt: string; arr: string; to: string; toAt: string }
export interface JourneyCopy {
  /** The destination's title (the journey planned again is to it). */
  to: string;
  /** When the copy was made, and when the journey ends, ms. */
  at: number;
  end: number;
  rides: CopyRide[];
}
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

/** "Platform 49", "Bay B"; '' where the stop names none. */
function at(st: JourneyRideStep, end: 'from' | 'to') {
  const p = platformOf(st.s[end]);
  return p === '–' ? '' : `${platformWord(st.s.line)} ${p}`;
}
/** The line as the badge reads it, with what it is where that is only a number ("Bus 8", "Tram 6", "S1", "IC 8"). */
function lineName(st: JourneyRideStep) {
  const label = lineLabel(st.s.line);
  return /^\d/.test(label) ? `${cap(categoryMode(st.s.line.category))} ${label}` : label;
}
const rideOf = (st: JourneyRideStep): CopyRide => ({
  dep: fmtTime(st.t0), line: lineName(st), from: stopName(st.s.from), fromAt: at(st, 'from'),
  arr: fmtTime(st.t1), to: stopName(st.s.to), toAt: at(st, 'to'),
});

/** Keeps the journey on show (none: the copy goes). */
function keep() {
  if (!journey.dest || !journey.conn) {
    if (!journey.dest) KEPT.set(null); // (a journey still being planned keeps the copy it had)
    return;
  }
  const rides = journey.steps.filter((st): st is JourneyRideStep => st.type === 'ride');
  KEPT.set(rides.length ? { to: journey.dest.title, at: Date.now(), end: journeyEnd(), rides: rides.map(rideOf) } : null);
}

/** The copy of the journey to `to`, if one is kept and the journey has not long ended. */
export function copyFor(to: string): JourneyCopy | null {
  const c = KEPT.get();
  if (!c || c.to !== to) return null;
  if (Date.now() - c.at > MAX_AGE || nowMs() - c.end > AFTER_END) return null;
  return c;
}

/** What this part of the page does when it starts (main.ts calls it, in the order the parts start). */
export function start() {
  addEventListener('pagehide', keep);
  document.addEventListener('visibilitychange', () => { if (document.visibilityState === 'hidden') keep(); });
}
