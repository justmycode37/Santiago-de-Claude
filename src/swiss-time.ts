// Swiss time. Timetables, departure boards and tickets are in Swiss time, so the app shows and takes times in it
// whatever time zone the phone is set to: a visitor whose phone is still on New York time sees "08:12" for the
// train that leaves at 08:12, and "Tomorrow" means tomorrow in Switzerland. Times are ms (Date.now()'s); nothing
// here reads the clock (src/clock.ts does), so every function can be tested with a time of its own.
// (Germany and Austria keep the same time, CET/CEST on the same days: "Swiss" time here is theirs too)
export const SWISS_TZ = 'Europe/Zurich';

// The Swiss wall clock is worked out from the rules (CET, and CEST from the last Sunday of March to the last Sunday of
// October, both at 01:00 UTC; so since 1996), not with Intl: the page's first Intl formatter costs ~40 ms of its
// start at 4x CPU slowdown (the browser loads its time zone and locale data then). Intl still answers outside those
// years, and checkSwissRules() compares the two once the page is up: should the zone's rules ever change (and the
// browser's time zone data with them), Intl answers from then on.
let fParts: Intl.DateTimeFormat | null = null;
const parts = () => (fParts ||= new Intl.DateTimeFormat('en-CA', {
  timeZone: SWISS_TZ, year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit', second: '2-digit',
  weekday: 'short', hourCycle: 'h23',
}));
let fDay: Intl.DateTimeFormat | null = null;
const WEEKDAYS = ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'];
/** The years the rules give the Swiss time of (before: other rules; after: as far as anyone plans timetables). */
const RULES_FROM = 1996, RULES_TO = 2099;
let rulesHold = true;

const H = 3600e3;
/** The last Sunday of a month (0-based) of 31 days, at 01:00 UTC: when the clocks change in the EU. */
function lastSunday(year: number, month: number): number {
  const last = Date.UTC(year, month, 31, 1);
  return last - new Date(last).getUTCDay() * 24 * H;
}
/** Switzerland's offset from UTC at `ms` (ms), by the rules; null outside their years. */
function offsetByRules(ms: number): number | null {
  if (!rulesHold || !Number.isFinite(ms)) return null;
  const year = new Date(ms).getUTCFullYear();
  // NaN year (beyond Date's range) also falls to Intl, which throws RangeError as before
  if (!(year >= RULES_FROM && year <= RULES_TO)) return null;
  return ms >= lastSunday(year, 2) && ms < lastSunday(year, 9) ? 2 * H : H;
}
const pad = (n: number) => String(n).padStart(2, '0');

/** A moment as a Swiss wall clock shows it. date "2026-11-23", time "08:05", weekday 0 = Sunday. */
export interface SwissParts { date: string; time: string; year: number; month: number; day: number; hour: number; minute: number; second: number; weekday: number }
export function swissParts(ms: number): SwissParts {
  const offset = offsetByRules(ms);
  if (offset != null) {
    const w = new Date(ms + offset); // (its UTC fields are the Swiss wall clock)
    const year = w.getUTCFullYear(), month = w.getUTCMonth() + 1, day = w.getUTCDate(), hour = w.getUTCHours(), minute = w.getUTCMinutes();
    return {
      date: `${year}-${pad(month)}-${pad(day)}`, time: `${pad(hour)}:${pad(minute)}`,
      year, month, day, hour, minute, second: w.getUTCSeconds(), weekday: w.getUTCDay(),
    };
  }
  return intlParts(ms);
}
function intlParts(ms: number): SwissParts {
  const p: Record<string, string> = {};
  for (const x of parts().formatToParts(ms)) p[x.type] = x.value;
  return {
    date: `${p.year}-${p.month}-${p.day}`, time: `${p.hour}:${p.minute}`,
    year: +p.year, month: +p.month, day: +p.day, hour: +p.hour, minute: +p.minute, second: +p.second,
    weekday: WEEKDAYS.indexOf(p.weekday),
  };
}
/**
 * Compares the rules with the browser's time zone data (Intl) around now: this year's and the next two years' clock
 * changes, and New Year. Where they differ (the zone's rules changed), Intl answers from then on. Returns whether
 * the rules held. Called once the page is up (main.ts), where Intl's first use costs nothing that is waited for.
 */
export function checkSwissRules(now: number): boolean {
  const year = new Date(now).getUTCFullYear();
  const at = [now];
  for (let y = year; y <= year + 2; y++) {
    if (y < RULES_FROM || y > RULES_TO) continue;
    for (const t of [lastSunday(y, 2), lastSunday(y, 9), Date.UTC(y, 0, 1) - H]) at.push(t - 1e3, t, t + 1e3);
  }
  const same = at.every((ms) => {
    const a = swissParts(ms), b = intlParts(ms);
    return a.date === b.date && a.time === b.time && a.second === b.second && a.weekday === b.weekday;
  });
  if (!same) rulesHold = false;
  return same;
}

/** "08:05" in Swiss time. */
export const swissHm = (ms: number) => swissParts(ms).time;
/** "2026-11-23", the Swiss date of a moment. */
export const swissDate = (ms: number) => swissParts(ms).date;

/**
 * The moment a Swiss wall clock shows date ("2026-11-23") and time ("08:05", or "08:05:30"), in ms; NaN when
 * either cannot be read. In the hour that is skipped in spring the time is read on the winter clock (02:30 is
 * 03:30 summer time), and in the hour that comes twice in autumn as the first of the two, unless `at` (ms), the
 * moment they were read from, still reads as them: then that one.
 */
export function fromSwiss(date: string, time: string, at?: number): number {
  if (at !== undefined && Number.isFinite(at)) {
    const p = swissParts(at);
    if (p.date === date && p.time === time) return Math.floor(at / 60000) * 60000;
  }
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

/** "Today", "Tomorrow", "Yesterday", "Mon 23 Nov", or "Wed 1 Jan 2020" in another year: the Swiss day of `ms`, seen at `now`. */
export function swissDayLabel(ms: number, now: number): string {
  const a = swissDate(ms);
  if (a === swissDate(now)) return 'Today';
  if (a === nextDay(swissDate(now), 1)) return 'Tomorrow';
  if (a === nextDay(swissDate(now), -1)) return 'Yesterday';
  // (the browser's names of days and months: Intl; another year appends the year so distant dates aren't misread)
  const day = (fDay ||= new Intl.DateTimeFormat('en-GB', { timeZone: SWISS_TZ, weekday: 'short', day: 'numeric', month: 'short' })).format(ms);
  const year = swissParts(ms).year;
  return year !== swissParts(now).year ? `${day} ${year}` : day;
}
/** The date `n` days after a date ("2026-11-23" → "2026-11-24"). */
export function nextDay(date: string, n: number): string {
  const [y, m, d] = date.split('-').map(Number);
  return new Date(Date.UTC(y, m - 1, d + n)).toISOString().slice(0, 10);
}

/**
 * A Date whose UTC fields (getUTCHours(), getUTCDay(), getUTCDate(), …) are the Swiss wall clock at `ms`: for the
 * code that works in wall-clock time (opening hours, "lunch time"), so it works in Swiss time on a phone set to
 * another zone (UTC, not local fields: those skip an hour in the phone zone's DST gap). Its getTime() is not `ms`:
 * use it for its fields only.
 */
export function swissWallDate(ms: number): Date {
  const p = swissParts(ms);
  return new Date(Date.UTC(p.year, p.month - 1, p.day, p.hour, p.minute, p.second));
}
