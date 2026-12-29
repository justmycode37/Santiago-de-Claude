import { nowMs } from './now.ts';
import { swissWallDate } from './swiss-time.ts';
export interface OpenState {
  open: boolean | null;
  text: string;
}
export type Span = [number, number];
type Week = Span[][];
export interface Hours {
  week: Week;
  holiday?: Span[];
  later: Set<number>;
  eve?: Span[];
  morrow?: Span[];
}
const DAY_NAMES = 'Monday Tuesday Wednesday Thursday Friday Saturday Sunday'.split(' '),
  DAYS = DAY_NAMES.map((d) => d.slice(0, 2));
const DAY = '(?:Mo|Tu|We|Th|Fr|Sa|Su)',
  DAY_ITEM = `(?:${DAY}(?:-${DAY})?|PH(?: [+-]1 days?)?)`;
const DAY_LIST = new RegExp(`^(${DAY_ITEM}(?:,${DAY_ITEM})*)?\\s*(.*)$`),
  STARTS_WITH_DAY = new RegExp(`^(?:${DAY}|PH)\\b`);
const EVERYWHERE = new Set([101, 801, 1225]),
  BY_EASTER = [-2, 0, 1, 49, 50, 60];
const SOMEWHERE = new Set([102, 106, 301, 319, 501, 623, 629, 815, 922, 925, 1101, 1208, 1226, 1231]);
const SPECIAL = [
  ['Public holidays', 0, 'holiday'],
  ['Day before a public holiday', 1, 'eve'],
  ['Day after a public holiday', -1, 'morrow'],
] as const;
const dow = (d: Date) => (d.getUTCDay() + 6) % 7,
  shiftDate = (d: Date, days: number) => new Date(Date.UTC(d.getUTCFullYear(), d.getUTCMonth(), d.getUTCDate() + days));
const sameSpans = (a: Span[], b: Span[]) =>
  a.length === b.length && a.every((s, i) => s[0] === b[i][0] && s[1] === b[i][1]);
const hhmm = (min: number) =>
  `${String(Math.floor(min / 60) % 24).padStart(2, '0')}:${String(min % 60).padStart(2, '0')}`;
function parseDays(s: string) {
  const out = new Set<number>(),
    flags = { holiday: false, eve: false, morrow: false };
  for (const part of s.split(',')) {
    if (part.startsWith('PH')) flags[part === 'PH' ? 'holiday' : part[3] === '-' ? 'eve' : 'morrow'] = true;
    else
      for (let [from, to = from] = part.split('-'), b = DAYS.indexOf(to), d = DAYS.indexOf(from); ; d = (d + 1) % 7) {
        out.add(d);
        if (d === b) break;
      }
  }
  return { days: [...out], ...flags };
}
function merged(spans: Span[]): Span[] {
  const out: Span[] = [];
  for (const [a, b] of [...spans].sort((x, y) => x[0] - y[0]))
    ((last) => (last && a <= last[1] ? (last[1] = Math.max(last[1], b)) : out.push([a, b])))(out.at(-1));
  return out;
}
function parseTimes(s: string): Span[] | null {
  const out: Span[] = [];
  for (const part of s.split(',')) {
    const m = /^(\d{1,2}):(\d{2})-(\d{1,2}):(\d{2})\+?$/.exec(part.trim());
    const a = m ? +m[1] * 60 + +m[2] : -1,
      b0 = m ? +m[3] * 60 + +m[4] : -1;
    if (!m || +m[2] > 59 || +m[4] > 59 || a >= 1440 || b0 > 2880) return null;
    out.push([a, b0 <= a ? b0 + 1440 : b0]);
  }
  return merged(out);
}
function splitRules(part: string): string[] {
  const rules: string[] = [];
  let cur = '';
  for (const piece of part.split(',').map((p) => p.trim())) {
    if (!piece) throw new Error(part);
    cur && STARTS_WITH_DAY.test(piece) && /\d|off|closed/i.test(cur)
      ? [rules.push(cur), (cur = piece)]
      : (cur = cur ? `${cur},${piece}` : piece);
  }
  return cur ? [...rules, cur] : rules;
}
function parse(value: string | null | undefined): Hours | null {
  const v = (value || '')
      .trim()
      .replace(/\s+/g, ' ')
      .replace(/(PH )? ?[-–] ?/g, '$1-'),
    mkWeek = (f: () => Span[]) => Array.from({ length: 7 }, f);
  if (!v) return null;
  if (v === '24/7') return { week: mkWeek(() => [[0, 1440]]), later: new Set() };
  const hours: Hours = { week: mkWeek(() => []), later: new Set() };
  let any = false;
  for (const part of v.split(';'))
    splitRules(part).forEach((rule, i) => {
      const m = DAY_LIST.exec(rule)!,
        got = m[1] ? parseDays(m[1]) : { days: [0, 1, 2, 3, 4, 5, 6], holiday: false, eve: false, morrow: false };
      const what = m[2].trim(),
        times = /^(off|closed)$/i.test(what) ? [] : parseTimes(what);
      if ((!m[1] && any) || !times) throw new Error(rule);
      const set = (had: Span[] | undefined): Span[] =>
        i > 0 && times.length ? merged([...(had || []), ...times]) : times;
      if (got.holiday && i === 0) hours.later.clear();
      for (const d of got.days) {
        hours.week[d] = set(hours.week[d]);
        got.holiday ? hours.later.delete(d) : hours.holiday && hours.later.add(d);
      }
      for (const k of ['holiday', 'eve', 'morrow'] as const) if (got[k]) hours[k] = [...set(hours[k])];
      if (got.holiday && i > 0) for (let d = 0; d < 7; d++) hours.later.add(d);
      any = true;
    });
  return any ? hours : null;
}
const parsed = (value: string | null | undefined): Hours | null => {
  try {
    return parse(value);
  } catch {
    return null;
  }
};
export { parsed as readHours };
export const parseOpeningHours = (value: string | null | undefined): Week | null => parsed(value)?.week ?? null;
export function easter(y: number): [number, number] {
  const a = y % 19,
    b = Math.floor(y / 100),
    c = y % 100;
  const h = (19 * a + b - Math.floor(b / 4) - Math.floor((b - Math.floor((b + 8) / 25) + 1) / 3) + 15) % 30;
  const l = (32 + 2 * (b % 4) + 2 * Math.floor(c / 4) - h - (c % 4)) % 7,
    n = h + l - 7 * Math.floor((a + 11 * h + 22 * l) / 451) + 114;
  return [Math.floor(n / 31) - 1, (n % 31) + 1];
}
export function publicHoliday(date: Date): 'all' | 'some' | '' {
  const y = date.getUTCFullYear(),
    month = date.getUTCMonth(),
    day = date.getUTCDate(),
    key = (month + 1) * 100 + day;
  const [em, ed] = easter(y),
    fromEaster = Math.round((Date.UTC(y, month, day) - Date.UTC(y, em, ed)) / 86400000);
  if (EVERYWHERE.has(key) || fromEaster === 39) return 'all';
  if (SOMEWHERE.has(key) || BY_EASTER.includes(fromEaster)) return 'some';
  const firstDow = (m: number, target: number) => 1 + ((target - new Date(Date.UTC(y, m, 1)).getUTCDay() + 7) % 7),
    fahrt = firstDow(3, 4);
  return (month === 3 && day === (em === 3 && ed - 3 === fahrt ? fahrt + 7 : fahrt)) ||
    (month === 8 && [4, 14, 15].includes(day - firstDow(8, 0)))
    ? 'some'
    : '';
}
const holidayUnsaid = (hours: Hours, date: Date) => !hours.holiday && publicHoliday(date) === 'all';
function spansOn(hours: Hours, date: Date): Span[] | null {
  if (holidayUnsaid(hours, date)) return null;
  const weekday = dow(date),
    usual = hours.week[weekday];
  for (const [, offset, key] of SPECIAL) {
    const spans = hours[key],
      kind = spans && !sameSpans(spans, usual) ? publicHoliday(offset ? shiftDate(date, offset) : date) : '';
    if (kind) return kind === 'all' && (offset !== 0 || !hours.later.has(weekday)) ? spans! : null;
  }
  return usual;
}
export function openState(value: string | null | undefined, now = swissWallDate(nowMs())): OpenState | null {
  const hours = parsed(value);
  if (!hours) return null;
  const { week } = hours,
    always = (d: Span[]) => d.length === 1 && d[0][0] === 0 && d[0][1] >= 1440;
  if (week.every(always) && (!hours.holiday || always(hours.holiday))) return { open: true, text: 'Open 24 hours' };
  const weekday = dow(now),
    on = (offset: number) => spansOn(hours, shiftDate(now, offset)),
    t = now.getUTCHours() * 60 + now.getUTCMinutes(),
    today = on(0);
  const late = (spans: Span[]) => spans.map(([a, b]): Span => [a - 1440, b - 1440]);
  const yesterday = today
    ? (on(-1) ?? ([...late(week[(weekday + 6) % 7]), ...late(hours.holiday || [])].some(([, b]) => b > t) ? null : []))
    : null;
  if (holidayUnsaid(hours, now)) return { open: null, text: 'Public holiday · hours may differ' };
  if (!today || !yesterday) return null;
  const covers = ([a, b]: Span) => t >= a && t < b,
    fromToday = today.find(covers),
    fromYesterday = late(yesterday).find(covers);
  if (fromToday || fromYesterday) {
    const unsure: OpenState = { open: true, text: 'Open' };
    if (fromYesterday && (yesterday === hours.holiday) !== (today === hours.holiday)) return fromToday ? unsure : null;
    let end = Math.max(fromToday?.[1] ?? 0, fromYesterday?.[1] ?? 0),
      before = today;
    for (let day = 0; day <= 7 && end >= day * 1440; day++) {
      const spans = day ? on(day) : today;
      if (!spans || (end > day * 1440 && (spans === hours.holiday) !== (before === hours.holiday))) return unsure;
      const next = spans.find(([a, b]) => day * 1440 + a <= end && day * 1440 + b > end);
      if (next) end = day * 1440 + next[1];
      before = spans;
    }
    return end - t >= 7 * 1440
      ? { open: true, text: 'Open 24 hours' }
      : {
          open: true,
          text: `Open · Closes ${end - t >= 1440 ? DAY_NAMES[(weekday + Math.floor(end / 1440)) % 7].slice(0, 3) + ' ' : ''}${hhmm(end)}`,
        };
  }
  for (let day = 0; day <= 7; day++) {
    const spans = on(day),
      next = spans?.find(([a]) => day > 0 || a > t)?.[0];
    if (!spans) break;
    if (next != null)
      return {
        open: false,
        text: `Closed · Opens ${day === 0 ? '' : day === 1 ? 'tomorrow ' : DAY_NAMES[(weekday + day) % 7].slice(0, 3) + ' '}${hhmm(next)}`,
      };
  }
  return { open: false, text: 'Closed' };
}
export function todayLine(lines: string[], now = swissWallDate(nowMs())): number {
  const weekday = dow(now),
    hoursOf = (line: string) => line.slice(line.indexOf(': '));
  if (
    publicHoliday(now) === 'all' &&
    !lines.some((line) => line.startsWith('Public holidays: ')) &&
    !lines.every((line) => hoursOf(line) === ': Open 24 hours')
  )
    return -1;
  for (const [name, offset] of SPECIAL) {
    const i = lines.findIndex((line) => line.startsWith(`${name}: `));
    const kind = i >= 0 && hoursOf(lines[i]) !== hoursOf(lines[weekday]) ? publicHoliday(shiftDate(now, offset)) : '';
    if (kind) return kind === 'all' ? i : -1;
  }
  return weekday;
}
export function weekLines(value: string | null | undefined): string[] {
  const hours = parsed(value),
    fmt = ([a, b]: Span) => (a === 0 && b >= 1440 ? 'Open 24 hours' : `${hhmm(a)}–${hhmm(b)}`);
  const line = (name: string, spans: Span[]) => `${name}: ${spans.length ? spans.map(fmt).join(', ') : 'Closed'}`;
  return !hours
    ? []
    : [
        ...hours.week.map((s, d) => line(DAY_NAMES[d], s)),
        ...SPECIAL.flatMap(([name, , key]) => (hours[key] ? [line(name, hours[key]!)] : [])),
      ];
}
