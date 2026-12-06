// Swiss time. Timetables, departure boards and tickets are in Swiss time, so the app shows and takes times in it
// whatever time zone the phone is set to: a visitor whose phone is still on New York time sees "08:12" for the
// train that leaves at 08:12, and "Tomorrow" means tomorrow in Switzerland. Times are ms (Date.now()'s); nothing
// here reads the clock (src/clock.ts does), so every function can be tested with a time of its own.
export const SWISS_TZ = 'Europe/Zurich';

const fParts = new Intl.DateTimeFormat('en-CA', {
  timeZone: SWISS_TZ, year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit', second: '2-digit',
  weekday: 'short', hourCycle: 'h23',
});
const fDay = new Intl.DateTimeFormat('en-GB', { timeZone: SWISS_TZ, weekday: 'short', day: 'numeric', month: 'short' });
const WEEKDAYS = ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'];

/** A moment as a Swiss wall clock shows it. date "2026-11-23", time "08:05", weekday 0 = Sunday. */
export interface SwissParts { date: string; time: string; year: number; month: number; day: number; hour: number; minute: number; second: number; weekday: number }
export function swissParts(ms: number): SwissParts {
  const p: Record<string, string> = {};
  for (const x of fParts.formatToParts(ms)) p[x.type] = x.value;
  return {
    date: `${p.year}-${p.month}-${p.day}`, time: `${p.hour}:${p.minute}`,
    year: +p.year, month: +p.month, day: +p.day, hour: +p.hour, minute: +p.minute, second: +p.second,
    weekday: WEEKDAYS.indexOf(p.weekday),
  };
}
/** "08:05" in Swiss time. */
export const swissHm = (ms: number) => swissParts(ms).time;
/** "2026-11-23", the Swiss date of a moment. */
export const swissDate = (ms: number) => swissParts(ms).date;

/**
 * The moment a Swiss wall clock shows date ("2026-11-23") and time ("08:05", or "08:05:30"), in ms; NaN when
 * either cannot be read. In the hour that is skipped in spring the time is read on the winter clock (02:30 is
 * 03:30 summer time), and in the hour that comes twice in autumn as the first of the two.
 */
export function fromSwiss(date: string, time: string): number {
  const d = /^(\d{4})-(\d{2})-(\d{2})$/.exec(date), t = /^(\d{1,2}):(\d{2})(?::(\d{2}))?$/.exec(time);
  if (!d || !t) return NaN;
  const wall = Date.UTC(+d[1], +d[2] - 1, +d[3], +t[1], +t[2], +(t[3] || 0));
  // (a day or time that does not exist, "2026-02-30" or "25:00", is not rolled over into another)
  const w = new Date(wall);
  if (!Number.isFinite(wall) || w.getUTCMonth() !== +d[2] - 1 || w.getUTCDate() !== +d[3] || w.getUTCHours() !== +t[1] || w.getUTCMinutes() !== +t[2]) return NaN;
  // Switzerland is one or two hours ahead of UTC: the first of those offsets that reads back as this wall time
  for (const h of [2, 1]) {
    const ms = wall - h * 3600e3, p = swissParts(ms);
    if (Date.UTC(p.year, p.month - 1, p.day, p.hour, p.minute, p.second) === wall) return ms;
  }
  return wall - 3600e3; // the skipped hour: as if the clocks had not gone forward yet (02:30 is 03:30 summer time)
}

/** "Today", "Tomorrow", "Yesterday" or "Mon 23 Nov": the Swiss day of `ms`, seen at `now`. */
export function swissDayLabel(ms: number, now: number): string {
  const a = swissDate(ms);
  if (a === swissDate(now)) return 'Today';
  if (a === nextDay(swissDate(now), 1)) return 'Tomorrow';
  if (a === nextDay(swissDate(now), -1)) return 'Yesterday';
  return fDay.format(ms);
}
/** The date `n` days after a date ("2026-11-23" → "2026-11-24"). */
export function nextDay(date: string, n: number): string {
  const [y, m, d] = date.split('-').map(Number);
  return new Date(Date.UTC(y, m - 1, d + n)).toISOString().slice(0, 10);
}

/**
 * A Date whose local fields (getHours(), getDay(), getDate(), …) are the Swiss wall clock at `ms`: for the code
 * that works in wall-clock time (opening hours, "lunch time"), so it works in Swiss time on a phone set to another
 * zone. Its getTime() is not `ms`: use it for its fields only.
 */
export function swissWallDate(ms: number): Date {
  const p = swissParts(ms);
  return new Date(p.year, p.month - 1, p.day, p.hour, p.minute, p.second);
}
