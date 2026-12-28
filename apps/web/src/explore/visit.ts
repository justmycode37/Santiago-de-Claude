// When a place can be visited on a day, by OpenStreetMap's opening hours.
import { openState, publicHoliday, readHours } from '../opening-hours.ts';
import { swissWallDate } from '../swiss-time.ts';
import { hoursOn } from './seasonal-hours.ts';
/** `from` "10:00": it opens later that day; none: open when one gets there. `until` "17:00"; none: all day. */
export interface Visit {
  from?: string;
  until?: string;
}
/** 'closed': shut that day, or within the hour. 'unknown': the hours cannot be read, or say nothing of the holiday it is. */
export type Answer = Visit | 'closed' | 'unknown';
const weekday = (d: Date) => (d.getUTCDay() + 6) % 7,
  minutesOf = (t: string) => +t.slice(0, 2) * 60 + +t.slice(3);
/** Not on a day that is a holiday, if only in some cantons (26 December), where the hours say nothing of holidays: many places are shut then. Nor on 24 December, a holiday
 * nowhere, unless holidays change nothing at the place or it names the day before one. */
function isSaid(hours: string, day: Date): boolean {
  const h = readHours(hours);
  if (!h || h.week.every((d) => d.length === 1 && d[0][0] === 0 && d[0][1] === 1440)) return true;
  if (day.getUTCMonth() === 11 && day.getUTCDate() === 24)
    return !!h.eve || JSON.stringify(h.holiday) === JSON.stringify(h.week[weekday(day)]);
  return !publicHoliday(day) || !!h.holiday;
}
/** The time in "Open · Closes 17:00"; undefined where another day is named before it. */
const time = (text: string, word: string) => new RegExp(`${word} (\\d\\d:\\d\\d)$`).exec(text)?.[1];
export function askVisit(value: string, arrival: number): Answer {
  const at = swissWallDate(arrival),
    on = hoursOn(value, at);
  if (typeof on === 'string') return on;
  const { hours } = on;
  // (shut on that weekday anyway)
  if (!isSaid(hours, at)) return readHours(hours)?.week[weekday(at)].length === 0 ? 'closed' : 'unknown';
  let state = openState(hours, at),
    now = at.getUTCHours() * 60 + at.getUTCMinutes();
  if (!state || state.open === null) return 'unknown';
  const visit: Visit = {};
  if (!state.open) {
    const opens = time(state.text, 'Opens');
    // (not hours of standing at the door)
    if (!opens || minutesOf(opens) - now > 180) return 'closed';
    visit.from = opens;
    now = minutesOf(opens);
    state = openState(hours, new Date(Date.UTC(at.getUTCFullYear(), at.getUTCMonth(), at.getUTCDate(), 0, now)));
    if (!state?.open) return 'unknown';
  }
  if (state.text === 'Open 24 hours') return visit;
  const closes = time(state.text, 'Closes');
  if (!closes) return 'unknown';
  // (after midnight)
  if (minutesOf(closes) + (minutesOf(closes) < now ? 1440 : 0) - now < 60) return 'closed';
  return { ...visit, until: closes };
}
