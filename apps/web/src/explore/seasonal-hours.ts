// OpenStreetMap's opening hours with seasons, for one day: "Apr-Oct 09:00-18:00; Nov-Mar 10:00-16:00" on 14 January is "10:00-16:00", which opening-hours.ts reads.
// Understood before a rule: months, dates, days from Easter, lists and ranges of them, also over the turn of the year and with a year; the first, second … last weekday
// of a month; and remarks. What is not understood, or left to a phone call, a school's holidays or the sun, is 'unknown': a guess would send somebody to a closed door.
import { easter, readHours } from '../opening-hours.ts';
export type OnDay = { hours: string } | 'closed' | 'unknown';
const MONTHS = 'Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec'.split(' '),
  DAYS = 'Mo Tu We Th Fr Sa Su'.split(' '),
  WORDS = [...MONTHS, 'easter', 'SH', 'week', 'sun'];
const M = MONTHS.join('|'),
  D = DAYS.join('|'),
  STARTS_WITH_DATE = new RegExp(`^(?:\\d{4} )?(?:${M}|easter)\\b`);
const POINT = new RegExp(
  `^(?:(\\d{4}) )?(?:easter|(${M})(?: (\\d{1,2})(?!\\d|:\\d)| (${D})\\[(-?\\d)\\])?)(?: ?([+-]\\d+) days?)?`,
);
const DAYS_AT_FRONT = new RegExp(`^(?:(?:${D}|PH)(?:\\[[-\\d,]+\\]|-(?:${D}))?,?)+`);
const dayNumber = (d: Date) => Math.floor(d.getTime() / 864e5),
  civil = (y: number, m: number, d: number) => Date.UTC(y, m - 1, d) / 864e5;
const weekday = (d: Date) => (d.getUTCDay() + 6) % 7,
  length = (y: number, m: number) => civil(m === 12 ? y + 1 : y, m === 12 ? 1 : m + 1, 1) - civil(y, m, 1);
const isOff = (s: string) => /^(?:off|closed)$/i.test(s);

/** "Mar", "Mar 29", "2026 Apr 17", "Oct Su[-1]", "easter -7 days" (`month` undefined). */
interface Point {
  year?: number;
  month?: number;
  day?: number;
  nth?: [weekday: number, nth: number];
  plus: number;
}
interface Range {
  from: Point;
  to?: Point;
}
/** As a day's number, in a year; of a month its first or its last day. */
function numberOf(p: Point, y: number, isEnd: boolean): number {
  if (!p.month) return (([m, d]) => civil(y, m + 1, d) + p.plus)(easter(y));
  const n = length(y, p.month);
  if (!p.nth) return civil(y, p.month, Math.min(p.day ?? (isEnd ? n : 1), n)) + p.plus;
  const [want, nth] = p.nth,
    first = ((want - weekday(new Date(Date.UTC(y, p.month - 1, 1))) + 7) % 7) + 1;
  return (
    civil(y, p.month, nth > 0 ? first + 7 * (nth - 1) : first + 7 * (Math.floor((n - first) / 7) + 1 + nth)) + p.plus
  );
}
/** From a date (or a month) until another, both included. */
const contains = ({ from, to }: Range, day: Date) =>
  ((n, end) =>
    // (over the turn of the year it began last year)
    (from.year ? [from.year] : [day.getUTCFullYear() - 1, day.getUTCFullYear()]).some((y) => {
      const a = numberOf(from, y, false);
      let b = numberOf(end, to?.year ?? y, true);
      if (b < a && !to?.year) b = numberOf(end, y + 1, true);
      return a <= b && n >= a && n <= b;
    }))(dayNumber(day), to ?? from);
const valid = (p: Point) =>
  (p.day == null || (p.day >= 1 && p.day <= 31)) && (!p.nth || (p.nth[1] !== 0 && Math.abs(p.nth[1]) <= 5)) ? p : null;
/** One date off the front; `last`: whose month a day alone belongs to. */
function point(text: string, last?: Point): [Point, string] | null {
  const alone = last?.month ? /^(\d{1,2})(?!\d|:\d)/.exec(text) : null;
  if (alone)
    return ((p) => p && ([p, text.slice(alone[0].length)] as [Point, string]))(
      valid({ year: last!.year, month: last!.month, day: +alone[1], plus: 0 }),
    );
  const m = POINT.exec(text);
  if (!m) return null;
  const p = valid({
    year: m[1] ? +m[1] : undefined,
    month: m[2] ? MONTHS.indexOf(m[2]) + 1 : undefined,
    day: m[3] ? +m[3] : undefined,
    nth: m[4] ? [DAYS.indexOf(m[4]), +m[5]] : undefined,
    plus: +(m[6] ?? 0),
  });
  return p && [p, text.slice(m[0].length)];
}
/** Takes the dates off the front of a rule: "Mar,Apr,Sep,Oct: ", "Dec 25,26,31,Jan 01 ", "Dec 21-Mar 20: "; none: all year. null: begins like one, and is not. */
function dates(text: string): [Range[], string] | null {
  const all: Range[] = [];
  if (!STARTS_WITH_DATE.test(text)) return [all, text];
  for (;;) {
    const from = point(text, all.at(-1)?.to ?? all.at(-1)?.from);
    if (!from) return null;
    const range: Range = { from: from[0] };
    text = from[1];
    if (text.startsWith('-')) {
      const to = point(text.slice(1), range.from);
      if (!to) return null;
      [range.to, text] = to;
    }
    all.push(range);
    // ("Dec 25,26": another; "Aug 01,10:00": not a date)
    const next = text.slice(1);
    if (!text.startsWith(',') || !(STARTS_WITH_DATE.test(next) || /^\d{1,2}(?!\d|:\d)/.test(next))) break;
    text = next;
  }
  return [all, text.replace(/^:/, '').trimStart()];
}

/** "May-Oct: Tu-Su 10:00-17:00 "Führungen auf Anfrage"": when in the year, what then, and the remark. */
interface Rule {
  dates: Range[];
  text: string;
  remark: string;
}
const YEAR = 0,
  SEASON = 1,
  DAY = 2;
const applies = (r: Rule, day: Date) => !r.dates.length || r.dates.some((d) => contains(d, day));
/** How closely it names the day: always, by a season, or as this very day. */
const reach = (r: Rule, day: Date) =>
  !r.dates.length
    ? YEAR
    : r.dates.some((d) => !d.to && !(d.from.month && !d.from.day && !d.from.nth) && contains(d, day))
      ? DAY
      : SEASON;
const read = new Map<string, Rule[] | null>();
/** null: not to be read at all. */
function rules(value: string): Rule[] | null {
  const remarks: string[] = [];
  // (remarks have commas and semicolons of their own: each is a mark until the rules are apart)
  let text = value
    .split('"')
    .map((piece, i) => (i % 2 ? (remarks.push(piece), '\u0001') : piece))
    .join('');
  // "Apr 01 -Nov 01" is a range, "easter -7 days" is not
  text = text
    .split(/\s+/)
    .filter(Boolean)
    .join(' ')
    .replace(/ ?[-–] ?(?!\d+ days?\b)/g, '-')
    .replace(/ (?=[[:,;])/g, '')
    .replace(/, /g, ',');
  // (what follows "||" holds where the hours say nothing: mostly "or by appointment")
  text = text.split('||')[0];
  const out: Rule[] = [];
  for (const part of text.split(';').filter(Boolean)) {
    const pieces: string[] = [];
    for (const piece of part
      .split(',')
      .filter(Boolean)
      .map((p) => p.trim())) {
      const last = pieces.at(-1);
      // a comma before a date begins a rule once the one before has its hours; before that it lists dates
      if (last !== undefined && (!STARTS_WITH_DATE.test(piece) || !/\d:\d\d|off|closed/.test(last)))
        pieces[pieces.length - 1] = last + ',' + piece;
      else pieces.push(piece);
    }
    for (const piece of pieces) {
      const front = dates(piece),
        remark: string[] = [];
      if (!front) return null;
      let left = front[1];
      while (left.includes('\u0001')) {
        if (!remarks.length) return null;
        remark.push(remarks.shift()!);
        left = left.replace('\u0001', '');
      }
      out.push({ dates: front[0], text: left.trim(), remark: remark.join(' ') });
    }
  }
  return out;
}

/** What a remark makes of its rule: guided tours and the last entry change nothing, "geschlossen" closes it, and so does "nach Vereinbarung", where one cannot just go
 * (beside other hours it adds to them). Anything else has to be asked. */
function meaning({ remark, dates: when }: Rule, rest: string): 'nothing' | 'closed' | 'unsure' {
  if (
    !remark ||
    isOff(rest) ||
    /^(?:Führung|guided|visites? guidée|visite guidate|last entry|letzter Einlass|dernière entrée|ultima entrata|Sommerzeit|Winterzeit)/i.test(
      remark,
    )
  )
    return 'nothing';
  if (rest) return 'unsure';
  if (/geschlossen|closed|fermé|chius[oa]/i.test(remark)) return 'closed';
  if (
    !/vereinbarung|absprache|anfrage|anmeldung|nur mit einer führung|rendez-vous|sur demande|appointment|booking|appuntamento|prenotazione/i.test(
      remark,
    )
  )
    return 'unsure';
  return when.length ? 'closed' : 'nothing';
}
/** The first (1), second … or last (-1) of its weekday in the month. */
const isNth = (n: number, d: Date) =>
  n > 0
    ? Math.floor((d.getUTCDate() - 1) / 7) + 1 === n
    : n < 0 && Math.floor((length(d.getUTCFullYear(), d.getUTCMonth() + 1) - d.getUTCDate()) / 7) + 1 === -n;
/** "Tu,Su[1] 14:00-17:00" without those of its days that are another week's; empty: none is left. null: not understood. */
function nth(text: string, day: Date): string | null {
  if (/SH|week|sun|dawn|dusk|open/.test(text)) return null;
  if (!text.includes('[')) return text;
  const head = DAYS_AT_FRONT.exec(text)?.[0],
    rest = text.slice(head?.length ?? 0);
  if (!head || rest.includes('[')) return null;
  const days = [...head.matchAll(/([A-Z][a-zH])(?:\[([-\d,]+)\]|(-[A-Z][a-z]))?/g)].flatMap((m) =>
    !m[2]
      ? [m[0]]
      : DAYS.indexOf(m[1]) === weekday(day) && m[2].split(',').some((n) => isNth(+n || 0, day))
        ? [m[1]]
        : [],
  );
  return days.length ? days.join(',') + rest : '';
}
/** `day`: a Swiss wall date (swiss-time.ts). */
export function hoursOn(value: string, day: Date): OnDay {
  // (most have no season, and are read as they are)
  if (!/["[|]/.test(value) && !WORDS.some((w) => value.includes(w)))
    return readHours(value) ? { hours: value } : 'unknown';
  let all = read.get(value);
  if (all === undefined) read.set(value, (all = rules(value)));
  if (!all) return 'unknown';
  let kept: string[] = [],
    shut: number | null = null,
    isUnsure = false,
    namesYear = false;
  for (const rule of all) {
    if (rule.dates.some((d) => d.from.year || d.to?.year)) namesYear = true;
    if (!applies(rule, day)) continue;
    let rest = nth(rule.text, day);
    if (rest === null) {
      isUnsure = true;
      continue;
    }
    // (its days are another week's)
    if (!rest && rule.text) continue;
    const said = meaning(rule, rest);
    if (said === 'nothing' && !rest) continue;
    if (said === 'unsure') {
      isUnsure = true;
      continue;
    }
    if (said === 'closed') rest = 'off';
    if (isOff(rest)) {
      [kept, shut, isUnsure] = [[], Math.max(shut ?? YEAR, reach(rule, day)), false];
      continue;
    }
    // (what is shut on a day stays so where a season or the usual week is only named after it)
    if (shut !== null && reach(rule, day) < shut) continue;
    shut = null;
    if ([...DAYS, 'PH'].some((d) => rest.startsWith(d))) kept.push(rest);
    // (a holiday that is named has these hours, whatever others do)
    else [kept, isUnsure] = [[reach(rule, day) === DAY ? `Mo-Su,PH ${rest}` : rest], false];
  }
  if (isUnsure) return 'unknown';
  if (shut !== null) return 'closed';
  // (hours of a year that has gone by: nobody has said what holds since)
  if (!kept.some((k) => k.includes(':'))) return namesYear ? 'unknown' : 'closed';
  const text = kept.join('; ');
  return readHours(text) ? { hours: text } : 'unknown';
}
