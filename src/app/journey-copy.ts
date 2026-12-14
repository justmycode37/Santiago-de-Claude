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
export interface CopyRide {
  dep: string; line: string; from: string; fromAt: string; arr: string; to: string; toAt: string;
  /** The countries of the two stops, for the word of their boarding points (src/platform-word.ts); '' when not known
   *  (and in a copy kept by an older build). */
  fromCc?: string; toCc?: string;
}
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
  return Object.values(r).every((x) => x != null) ? { ...(r as CopyRide), fromCc: str(o.fromCc) ?? '', toCc: str(o.toCc) ?? '' } : null;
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

/** "Platform 49", "Bay B" ('' where the stop names none), and the stop's country. */
function at(st: JourneyRideStep, end: 'from' | 'to') {
  const p = platformOf(st.s[end]);
  if (p === '–') return { text: '', country: '' };
  const w = platformWord(st.s.line, st.s[end].quay);
  return { text: `${w.word} ${p}`, country: w.country || '' };
}
/** The line as the badge reads it, with what it is where that is only a number ("Bus 8", "Tram 6", "S1", "IC 8"). */
function lineName(st: JourneyRideStep) {
  const label = lineLabel(st.s.line);
  return /^\d/.test(label) ? `${cap(categoryMode(st.s.line.category))} ${label}` : label;
}
const rideOf = (st: JourneyRideStep): CopyRide => {
  const from = at(st, 'from'), to = at(st, 'to');
  return { dep: fmtTime(st.t0), line: lineName(st), from: stopName(st.s.from), fromAt: from.text,
    arr: fmtTime(st.t1), to: stopName(st.s.to), toAt: to.text, fromCc: from.country, toCc: to.country };
};

/** Keeps the journey on show. None on show (a trip still being planned again, or waiting for your position first:
 *  journey-nav.ts) keeps the copy it had; it goes with the journey (copyGone()). */
function keep() {
  if (!journey.dest || !journey.conn) return;
  const rides = journey.steps.filter((st): st is JourneyRideStep => st.type === 'ride');
  KEPT.set(rides.length ? { to: journey.dest.title, at: Date.now(), end: journeyEnd(), rides: rides.map(rideOf) } : null);
}

/** The trip planned again from its history entry in this visit (a reload, the app started again: journey-nav.ts),
 *  by its destination: only its own copy is shown, not one left of another trip there. */
let reopened: string | null = null;
export function reopening(to: string) { reopened = to; }
/** A journey has come (journey-nav.ts journeyShown()): the trip opened again was shown, so the copy is not offered
 *  for what is planned next (another start or time to the same place, offline): only the next visit's reopening. */
export function copyLoaded() { reopened = null; }
/** Another start, time or setting asked for (time-picker.ts, trip-ends.ts, menu.ts), or another trip: what comes is no
 *  longer the trip opened again, so its copy is not shown for it (offline it would be the old trip's rides). */
export function planChanged() { reopened = null; }
/** The journey closed (endJourney(), by journey-nav.ts planClosed()): its copy goes. */
export function copyGone() {
  reopened = null;
  KEPT.set(null);
}

/** The copy of the journey to `to`, if this visit opened that trip again, one is kept, and the journey has not long
 *  ended. */
export function copyFor(to: string): JourneyCopy | null {
  const c = KEPT.get();
  if (!c || c.to !== to || reopened !== to) return null;
  if (Date.now() - c.at > MAX_AGE || nowMs() - c.end > AFTER_END) return null;
  return c;
}

/** What this part of the page does when it starts (main.ts calls it, in the order the parts start). */
export function start() {
  addEventListener('pagehide', keep);
  document.addEventListener('visibilitychange', () => { if (document.visibilityState === 'hidden') keep(); });
  // (a change the live data brings while out of sight, as a notification says it: in the copy too, should Android
  // end the app now)
  addEventListener('app:live-changed', () => { if (document.visibilityState === 'hidden') keep(); });
}
