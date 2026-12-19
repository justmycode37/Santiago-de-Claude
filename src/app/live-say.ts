// ---- What a screen reader is told of the live data of the journey open or followed (live-engine.ts polls it every
//      30 s). Not every update: only a change that matters, said once, politely. A ride that is now 2 min or more later
//      or earlier than last said, a platform that has changed, a ride cancelled. The rest the sheet shows as before.
//      Also the journey's header line when it turns urgent ("Next stop · get off", "Off the route", "Missed …", "Not enough
//      time to change"): drawn in the header, which is not a live region, so said here once. ----
import { fmtTime, isRide, lateMin, lineLabel, liveMs, modeOf } from './journey-steps.ts';
import { platformOf, platformWord } from './live-vehicles.ts';
import { journey } from './state.ts';
import { announce } from '../announce.ts';
import { nowMs } from '../now.ts';
import type { Journey, JourneyRide } from '../engine-journey.ts';

interface Said { late: number; plat: string; cancelled: boolean }
let saidFor: Journey | null = null;
const said: Said[] = []; // a ride's (by its place among the journey's rides) last state said, or first seen

// "Tram 7", "S44" (as the line badges say it; sheet.ts's MODE_NAME, not imported: this module stays clear of the page)
const MODE_NAME: Record<string, string> = { tram: 'Tram', bus: 'Bus', boat: 'Boat', cable: 'Cable car' };
const rideName = (s: JourneyRide) => {
  const mode = modeOf(s.line.category), label = lineLabel(s.line);
  return mode === 'train' ? label : `${MODE_NAME[mode] || 'Bus'} ${label}`;
};

/** Before a poll: the rides not seen yet, as the journey has them now (as planned, or as the sheet already shows
 *  them, a cancellation the live data brought before too: a journey shown again): what is said later is what changes
 *  from there. */
export function seeLive(conn: Journey) {
  if (conn !== saidFor) { saidFor = conn; said.length = 0; }
  conn.parts.filter(isRide).forEach((s, i) => {
    if (!said[i]) said[i] = { late: lateMin(s.from, 'dep'), plat: platformOf(s.from), cancelled: s.legs.some((l, n) => l.cancelled || !!s.live[n]?.trip?.cancelled) };
  });
}

/** After a poll: says what changed since the last time for the rides still to board. cancelled(s, n): whether trip n
 *  of the ride is cancelled by its live data; null without a recent answer for it (then a cancellation said before
 *  stays said: not said again when the answers come back). A stop without a platform ('–', a poll that names none)
 *  keeps the one said: it coming back is no change. */
export function sayLiveChanges(conn: Journey, cancelled: (s: JourneyRide, n: number) => boolean | null) {
  if (conn !== saidFor) return; // (another journey since the poll began)
  const now = nowMs(), news: string[] = [];
  conn.parts.filter(isRide).forEach((s, i) => {
    const dep = liveMs(s.from, 'dep');
    const late = lateMin(s.from, 'dep'), plat = platformOf(s.from);
    const off = s.legs.some((l, n) => l.cancelled || cancelled(s, n) === true);
    const unsure = !off && s.legs.some((_, n) => cancelled(s, n) == null);
    const last = said[i];
    if (!last) return;
    if (dep == null || dep < now - 60000) { said[i] = { late, plat, cancelled: off }; return; } // boarded or gone
    const name = rideName(s);
    if (off && !last.cancelled) news.push(`${name} is cancelled.`);
    else if (!off && !(unsure && last.cancelled)) { // (a ride said to be cancelled, with no answer now: nothing else of it)
      if (plat !== last.plat && plat !== '–' && last.plat !== '–') news.push(`${name} now leaves from ${platformWord(s.line).toLowerCase()} ${plat}.`);
      if (Math.abs(late - last.late) >= 2) {
        news.push(late >= 1 ? `${name} is ${late} min late, leaves at ${fmtTime(dep)}.`
          : late <= -1 ? `${name} leaves ${-late} min early, at ${fmtTime(dep)}.` : `${name} is on time again, leaves at ${fmtTime(dep)}.`);
        last.late = late;
      }
    }
    if (plat !== '–') last.plat = plat;
    if (!unsure) last.cancelled = off;
  });
  // only for a journey opened or followed (not the one under the list's rows), and not in a tab out of sight
  if (news.length && !journey.list && !document.hidden) announce(news.join(' '));
}

let tripFor: Journey | null = null, tripAlight = '', tripOff = '';
/** The header's line of a journey followed or under way, as it is drawn (jHead is no live region): said once when it
 *  turns urgent, not at every redraw. state 'alight': your stop is next or here, said once a ride (its `key`:
 *  alightKey); 'off': off the route, a ride missed or cancelled, no time to change, said once a text (`key` is the
 *  part that stays, without the distance or times that move on); null: neither, so a later one is new again. `text`
 *  is the English line as the screen has it. */
export function sayTripState(conn: Journey, state: 'alight' | 'off' | null, key: string, text: string) {
  if (conn !== tripFor) { tripFor = conn; tripAlight = tripOff = ''; }
  if (state !== 'off') tripOff = '';
  if (!state) return;
  if (state === 'alight') { if (key === tripAlight) return; tripAlight = key; }
  else { if (key === tripOff) return; tripOff = key; }
  if (!document.hidden) announce(text);
}
