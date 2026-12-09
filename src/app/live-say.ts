// ---- What a screen reader is told of the live data of the journey open or followed (live-engine.ts polls it every
//      30 s). Not every update: only a change that matters, said once, politely. A ride that is now 2 min or more later
//      or earlier than last said, a platform that has changed, a ride cancelled. The rest the sheet shows as before. ----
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
 *  them): what is said later is what changes from there. */
export function seeLive(conn: Journey) {
  if (conn !== saidFor) { saidFor = conn; said.length = 0; }
  conn.parts.filter(isRide).forEach((s, i) => {
    if (!said[i]) said[i] = { late: lateMin(s.from, 'dep'), plat: platformOf(s.from), cancelled: s.legs.some((l) => l.cancelled) };
  });
}

/** After a poll: says what changed since the last time for the rides still to board. cancelled(s, n): trip n of the
 *  ride is cancelled by its live data. */
export function sayLiveChanges(conn: Journey, cancelled: (s: JourneyRide, n: number) => boolean) {
  if (conn !== saidFor) return; // (another journey since the poll began)
  const now = nowMs(), news: string[] = [];
  conn.parts.filter(isRide).forEach((s, i) => {
    const dep = liveMs(s.from, 'dep');
    const late = lateMin(s.from, 'dep'), plat = platformOf(s.from);
    const off = s.legs.some((l, n) => l.cancelled || cancelled(s, n));
    const last = said[i];
    if (!last) return;
    if (dep == null || dep < now - 60000) { said[i] = { late, plat, cancelled: off }; return; } // boarded or gone
    const name = rideName(s);
    if (off && !last.cancelled) news.push(`${name} is cancelled.`);
    else if (!off) {
      if (plat !== last.plat && plat !== '–') news.push(`${name} now leaves from ${platformWord(s.line).toLowerCase()} ${plat}.`);
      if (Math.abs(late - last.late) >= 2) {
        news.push(late >= 1 ? `${name} is ${late} min late, leaves at ${fmtTime(dep)}.`
          : late <= -1 ? `${name} leaves ${-late} min early, at ${fmtTime(dep)}.` : `${name} is on time again, leaves at ${fmtTime(dep)}.`);
        last.late = late;
      }
    }
    last.plat = plat;
    last.cancelled = off;
  });
  // only for a journey opened or followed (not the one under the list's rows), and not in a tab out of sight
  if (news.length && !journey.list && !document.hidden) announce(news.join(' '));
}
