export const SWISS_TZ = 'Europe/Zurich';

let fParts: Intl.DateTimeFormat | null = null;
const parts = () => (fParts ||= new Intl.DateTimeFormat('en-CA', {
  timeZone: SWISS_TZ, year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit', second: '2-digit',
  weekday: 'short', hourCycle: 'h23',
}));
let fDay: Intl.DateTimeFormat | null = null;
const WEEKDAYS = ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'];
const RULES_FROM = 1996, RULES_TO = 2099, H = 3600e3;
let rulesHold = true;

function lastSunday(year: number, month: number): number {
  const last = Date.UTC(year, month, 31, 1);
  return last - new Date(last).getUTCDay() * 24 * H;
}

function offsetByRules(ms: number): number | null {
  if (!rulesHold || !Number.isFinite(ms)) return null;
  const year = new Date(ms).getUTCFullYear();
  if (!(year >= RULES_FROM && year <= RULES_TO)) return null;
  return ms >= lastSunday(year, 2) && ms < lastSunday(year, 9) ? 2 * H : H;
}

const pad = (n: number) => String(n).padStart(2, '0');

export interface SwissParts { date: string; time: string; year: number; month: number; day: number; hour: number; minute: number; second: number; weekday: number }

export function swissParts(ms: number): SwissParts {
  const offset = offsetByRules(ms);
  if (offset != null) {
    const w = new Date(ms + offset);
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

export const swissHm = (ms: number) => swissParts(ms).time;
export const swissDate = (ms: number) => swissParts(ms).date;

export function fromSwiss(date: string, time: string, at?: number): number {
  if (at !== undefined && Number.isFinite(at)) {
    const p = swissParts(at);
    if (p.date === date && p.time === time) return Math.floor(at / 60000) * 60000;
  }
  const d = /^(\d{4})-(\d{2})-(\d{2})$/.exec(date), t = /^(\d{1,2}):(\d{2})(?::(\d{2}))?$/.exec(time);
  if (!d || !t) return NaN;
  const wall = Date.UTC(+d[1], +d[2] - 1, +d[3], +t[1], +t[2], +(t[3] || 0));
  const w = new Date(wall);
  if (!Number.isFinite(wall) || w.getUTCMonth() !== +d[2] - 1 || w.getUTCDate() !== +d[3] || w.getUTCHours() !== +t[1] || w.getUTCMinutes() !== +t[2]) return NaN;
  for (const h of [2, 1]) {
    const ms = wall - h * H, p = swissParts(ms);
    if (Date.UTC(p.year, p.month - 1, p.day, p.hour, p.minute, p.second) === wall) return ms;
  }
  return wall - H;
}

export function swissDayLabel(ms: number, now: number): string {
  const a = swissDate(ms), today = swissDate(now);
  if (a === today) return 'Today';
  if (a === nextDay(today, 1)) return 'Tomorrow';
  if (a === nextDay(today, -1)) return 'Yesterday';
  const day = (fDay ||= new Intl.DateTimeFormat('en-GB', { timeZone: SWISS_TZ, weekday: 'short', day: 'numeric', month: 'short' })).format(ms);
  const year = swissParts(ms).year;
  return year !== swissParts(now).year ? `${day} ${year}` : day;
}

export function nextDay(date: string, n: number): string {
  const [y, m, d] = date.split('-').map(Number);
  return new Date(Date.UTC(y, m - 1, d + n)).toISOString().slice(0, 10);
}

export function swissWallDate(ms: number): Date {
  const p = swissParts(ms);
  return new Date(Date.UTC(p.year, p.month - 1, p.day, p.hour, p.minute, p.second));
}
