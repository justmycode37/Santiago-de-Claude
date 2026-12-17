import { fmtTime, isRide, lateMin, lineLabel, liveMs, modeOf } from './journey-steps.ts';
import { platformOf, platformWord } from './live-vehicles.ts';
import { journey } from './state.ts';
import { announce } from '../announce.ts';
import { nowMs } from '../now.ts';
import type { Journey, JourneyRide } from '../engine-journey.ts';

interface Said { late: number; plat: string; cancelled: boolean }
const MODE_NAME: Record<string, string> = { tram: 'Tram', bus: 'Bus', boat: 'Boat', cable: 'Cable car' };
let saidFor: Journey | null = null;
const said: Said[] = [];

const rideName = (s: JourneyRide) => {
  const mode = modeOf(s.line.category), label = lineLabel(s.line);
  return mode === 'train' ? label : `${MODE_NAME[mode] || 'Bus'} ${label}`;
};

export function seeLive(conn: Journey) {
  if (conn !== saidFor) { saidFor = conn; said.length = 0; }
  conn.parts.filter(isRide).forEach((s, i) => {
    if (!said[i]) said[i] = { late: lateMin(s.from, 'dep'), plat: platformOf(s.from), cancelled: s.legs.some((l, n) => l.cancelled || !!s.live[n]?.trip?.cancelled) };
  });
}

export function sayLiveChanges(conn: Journey, cancelled: (s: JourneyRide, n: number) => boolean | null) {
  if (conn !== saidFor) return;
  const now = nowMs(), news: string[] = [];
  conn.parts.filter(isRide).forEach((s, i) => {
    const last = said[i];
    if (!last) return;
    const dep = liveMs(s.from, 'dep'), late = lateMin(s.from, 'dep'), plat = platformOf(s.from);
    const off = s.legs.some((l, n) => l.cancelled || cancelled(s, n) === true);
    const unsure = !off && s.legs.some((_, n) => cancelled(s, n) == null);
    if (dep == null || dep < now - 60000) { said[i] = { late, plat, cancelled: off }; return; }
    const name = rideName(s);
    if (off && !last.cancelled) news.push(`${name} is cancelled.`);
    else if (!off && !(unsure && last.cancelled)) {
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
  if (news.length && !journey.list && !document.hidden) announce(news.join(' '));
}
