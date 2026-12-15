// OpenStreetMap's opening_hours, the common part of it: whether a place is open now, and until when.
//
//   openState('Mo-Fr 08:00-18:30; Sa 09:00-16:00; Su,PH off', date) → { open: true, text: 'Open · Closes 18:30' }
//
// Understood: '24/7'; rules separated by ';' (a later rule replaces an earlier one for the days it names) or by
// ',' before a day (Mo-Fr 08:00-12:00, Sa 09:00-16:00: it adds to the days it names), each with days (Mo-Fr, Sa,Su,
// Mo-Su, PH, also none = every day) and times (08:00-12:00,13:30-18:00; past midnight as 18:00-02:00 or
// 18:00-26:00) or 'off'/'closed'; a rule for the school holidays ('SH Mo-Fr 09:00-12:00', 'SH off': the days it
// names that are in them). Months, weeks, sunrise, open ends (18:00+) and the like are not: then null, and the card shows the hours as mapped without saying open or closed. The days before and after
// public holidays ('Sa,PH -1 day 07:30-17:00') are: their own line on the card, and their hours on the day before
// (after) a holiday there.
//
// Public holidays ('PH off', 'Su,PH 10:00-17:00') are those of the canton or state the place is in, by its position
// (src/holidays.ts, where the caller passes it; without, those of every area the engine knows). The PH rule is used on
// a day that is a holiday in the whole of the place's areas; on one that is a holiday in part of them only (some
// municipalities, a cell on a border), or while the holidays are not known, nothing is said (null) unless the place
// keeps that weekday's hours on holidays anyway; every other day follows the week. Where the value can be read two
// ways (a weekday named again after the holidays, hours past midnight into a holiday), nothing is said either.
// The school holidays are the area's the same way: their hours on a day in the school holidays of the whole of the
// place's areas, nothing said on one in part of them, or on one that is also a public holiday where both name other
// hours than the week. weekLines() writes the week out ('Monday: 08:00–18:30', 'Public holidays: Closed', 'Monday in
// school holidays: 09:00–12:00') for the card, from the same rules.

import { nowMs } from './now.ts';
import { swissWallDate } from './swiss-time.ts';
import { holidayAreasAt, holidayKind } from './holidays.ts';

/** Open or closed now, and the line the card and the list show ('Open · Closes 22:00', 'Closed · Opens Mon 08:00'). */
export interface OpenState { open: boolean; text: string }

const DAYS = ['Mo', 'Tu', 'We', 'Th', 'Fr', 'Sa', 'Su'];
const DAY_NAMES = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];
const SHORT = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
/** An open interval in minutes from its day's midnight (the end may pass 1440). */
type Span = [number, number];
/** Per weekday (0 = Monday): the open intervals. */
type Week = Span[][];
/**
 * The week, and the hours on public holidays where the value names them (`PH`); `later` are the weekdays on which
 * a holiday is not said to follow them: those a rule after the holidays' names again ('Su,PH 10:00-20:00; Sa
 * 08:00-20:00' is read both ways), and all of them where the holidays come in a rule after a comma.
 */
interface Hours { week: Week; holiday?: Span[]; later: Set<number>; eve?: Span[]; morrow?: Span[]; school?: Week }

const DAY = '(?:Mo|Tu|We|Th|Fr|Sa|Su)';
/** A day, a range of days, the public holidays, or the day before or after them ('PH -1 day'). */
const DAY_ITEM = `(?:${DAY}(?:-${DAY})?|PH(?: [+-]1 days?)?)`;
const DAY_LIST = new RegExp(`^(${DAY_ITEM}(?:,${DAY_ITEM})*)?\\s*(.*)$`);
const STARTS_WITH_DAY = new RegExp(`^(?:${DAY}|PH)\\b`);

/** The weekdays of a day list, and whether it names public holidays. */
function parseDays(s: string): { days: number[]; holiday: boolean; eve: boolean; morrow: boolean } {
  const out = new Set<number>();
  let holiday = false, eve = false, morrow = false;
  for (const part of s.split(',')) {
    if (part === 'PH') { holiday = true; continue; }
    if (part.startsWith('PH ')) { if (part[3] === '-') eve = true; else morrow = true; continue; }
    const [from, to = from] = part.split('-');
    const a = DAYS.indexOf(from), b = DAYS.indexOf(to);
    for (let d = a; ; d = (d + 1) % 7) { out.add(d); if (d === b) break; }
  }
  return { days: [...out], holiday, eve, morrow };
}
function parseTimes(s: string): Span[] | null {
  const out: Span[] = [];
  for (const part of s.split(',')) {
    const m = /^(\d{1,2}):(\d{2})-(\d{1,2}):(\d{2})\+?$/.exec(part.trim());
    if (!m) return null;
    const a = +m[1] * 60 + +m[2];
    let b = +m[3] * 60 + +m[4];
    if (+m[2] > 59 || +m[4] > 59 || a >= 24 * 60 || b > 48 * 60) return null;
    if (b <= a) b += 24 * 60; // 18:00-02:00: into the next day
    out.push([a, b]);
  }
  return merged(out);
}
/** Spans in order, those that overlap or touch as one (07:30-19:00 and 07:30-21:00: until 21:00). */
function merged(spans: Span[]): Span[] {
  const out: Span[] = [];
  for (const [a, b] of [...spans].sort((x, y) => x[0] - y[0])) {
    const last = out[out.length - 1];
    if (last && a <= last[1]) last[1] = Math.max(last[1], b); else out.push([a, b]);
  }
  return out;
}
/** A ';' part as its rules: 'Mo-Fr 08:00-12:00,14:00-18:00, Sa,Su 09:00-16:00' is two, the second one adding. */
function splitRules(part: string): string[] {
  const rules: string[] = [];
  let cur = '';
  for (const piece of part.split(',').map((p) => p.trim())) {
    if (!piece) throw new Error(part);
    // a comma before a day starts a rule once the one before it has its times; before that it lists days (Sa,Su)
    if (cur && STARTS_WITH_DAY.test(piece) && /\d|off|closed/i.test(cur)) { rules.push(cur); cur = piece; } else cur = cur ? `${cur},${piece}` : piece;
  }
  if (cur) rules.push(cur);
  return rules;
}
function parse(value: string | null | undefined): Hours | null {
  const v = (value || '').trim().replace(/\s+/g, ' ');
  if (!v) return null;
  if (v === '24/7') return { week: Array.from({ length: 7 }, (): Span[] => [[0, 24 * 60]]), later: new Set() };
  const hours: Hours = { week: Array.from({ length: 7 }, () => []), later: new Set() };
  let any = false;
  for (const part of v.split(';')) {
    splitRules(part).forEach((whole, i) => {
      // a rule for the school holidays: its days in them ('SH Mo-Fr 09:00-12:00'), every day of them without days
      const sh = /^SH(?: |$)/.exec(whole), rule = sh ? whole.slice(sh[0].length) : whole;
      const m = DAY_LIST.exec(rule)!;
      // times without days after another rule ('Mo-Fr 09:00-12:00; 13:00-16:00'): every day, or the days before? Not read
      if (!m[1] && any && !sh) throw new Error(rule);
      const { days, holiday, eve, morrow } = m[1] ? parseDays(m[1]) : { days: [0, 1, 2, 3, 4, 5, 6], holiday: false, eve: false, morrow: false };
      const what = m[2].trim();
      const times = /^(off|closed)$/i.test(what) ? [] : parseTimes(what);
      if (!times) throw new Error(rule);
      // after ';' a rule replaces what its days had; after ',' it adds to it
      const set = (had: Span[] | undefined): Span[] => (i > 0 && times.length ? merged([...(had || []), ...times]) : times);
      if (sh) {
        // in the school holidays only; the public holidays within them: not read
        if (holiday || eve || morrow) throw new Error(rule);
        hours.school ??= hours.week.map((d) => [...d]);
        for (const d of days) hours.school[d] = set(hours.school[d]);
        any = true;
        return;
      }
      if (hours.school) for (const d of days) hours.school[d] = set(hours.school[d]); // the rest of the week: in them too
      if (holiday && i === 0) hours.later.clear(); // the holidays named last: they count
      for (const d of days) {
        hours.week[d] = set(hours.week[d]);
        if (holiday) hours.later.delete(d); else if (hours.holiday) hours.later.add(d);
      }
      if (eve) hours.eve = [...set(hours.eve)];
      if (morrow) hours.morrow = [...set(hours.morrow)];
      if (holiday) {
        hours.holiday = [...set(hours.holiday)]; // its own list: openState() tells the holidays' hours by it
        // 'Mo-Sa 06:00-20:30, Su,PH 07:00-20:30': on a holiday these hours alone, or added to the weekday's? Not said
        if (i > 0) for (let d = 0; d < 7; d++) hours.later.add(d);
      }
      any = true;
    });
  }
  return any ? hours : null;
}
function parsed(value: string | null | undefined): Hours | null {
  try { return parse(value); } catch { return null; }
}
/** The week of a value, or null when it has more than this file understands. */
export function parseOpeningHours(value: string | null | undefined): Week | null {
  return parsed(value)?.week ?? null;
}


const same = (a: Span[], b: Span[]) => a.length === b.length && a.every((s, i) => s[0] === b[i][0] && s[1] === b[i][1]);
/**
 * The hours of a date, or null when the place's holiday hours differ from the weekday's and it is a holiday in some
 * cantons (states) only, or one everywhere on a weekday that a rule after the holidays' names again; the same for the
 * day before or after a holiday where the place names those.
 */
function spansOn(hours: Hours, date: Date, areas: number[] | null): Span[] | null {
  const weekday = (date.getUTCDay() + 6) % 7;
  const school = hours.school && !same(hours.school[weekday], hours.week[weekday]) ? holidayKind(date, areas, true) : '';
  if (school === 'some') return null;
  const usual = school ? hours.school![weekday] : hours.week[weekday];
  if (hours.holiday && !same(hours.holiday, usual)) {
    const kind = holidayKind(date, areas);
    if (kind) return kind === 'all' && !school && !hours.later.has(weekday) ? hours.holiday : null;
  }
  for (const [spans, offset] of [[hours.eve, 1], [hours.morrow, -1]] as const) {
    if (!spans || same(spans, usual)) continue;
    const kind = holidayKind(new Date(Date.UTC(date.getUTCFullYear(), date.getUTCMonth(), date.getUTCDate() + offset)), areas);
    if (kind) return kind === 'all' && !school ? spans : null;
  }
  return usual;
}

const hhmm = (min: number) => `${String(Math.floor(min / 60) % 24).padStart(2, '0')}:${String(min % 60).padStart(2, '0')}`;

/** Open or closed at `now` (its UTC fields are read: swissWallDate(); left out: the wall clock now of Switzerland,
 *  Germany and Austria, one zone, whatever zone the phone is set to), or null. `where`: the place, whose holidays
 *  are its canton's or state's (src/holidays.ts); left out: every area's. */
export function openState(value: string | null | undefined, now = swissWallDate(nowMs()), where?: LngLat | null): OpenState | null {
  const hours = parsed(value);
  if (!hours) return null;
  const areas = holidayAreasAt(where);
  const { week } = hours;
  const always = (d: Span[]) => d.length === 1 && d[0][0] === 0 && d[0][1] >= 24 * 60;
  if (week.every(always) && (!hours.holiday || always(hours.holiday)) && (!hours.school || hours.school.every(always))) return { open: true, text: 'Open 24 hours' };
  const weekday = (now.getUTCDay() + 6) % 7;
  /** The hours `offset` days from today (null: see spansOn). */
  const on = (offset: number) => spansOn(hours, new Date(Date.UTC(now.getUTCFullYear(), now.getUTCMonth(), now.getUTCDate() + offset)), areas);
  const t = now.getUTCHours() * 60 + now.getUTCMinutes();
  const today = on(0);
  if (!today) return null;
  // yesterday's hours that run past midnight; not known which (a holiday in some cantons): only if none could reach now
  const late = (spans: Span[]) => spans.map(([a, b]): Span => [a - 1440, b - 1440]);
  let yesterday = on(-1);
  if (!yesterday) {
    if ([...late(week[(weekday + 6) % 7]), ...late(hours.holiday || []), ...late(hours.school?.[(weekday + 6) % 7] || [])].some(([, b]) => b > t)) return null;
    yesterday = [];
  }
  /** Whether a day follows the holidays' rule where the day before or after it follows the week. */
  const holidays = (spans: Span[]) => spans === hours.holiday;
  const covers = ([a, b]: Span) => t >= a && t < b;
  const fromToday = today.find(covers), fromYesterday = late(yesterday).find(covers);
  if (fromToday || fromYesterday) {
    const unsure: OpenState = { open: true, text: 'Open' };
    // hours running past midnight into a holiday, or out of one: whether they end at midnight is read both ways
    if (fromYesterday && holidays(yesterday) !== holidays(today)) return fromToday ? unsure : null;
    // what follows without a gap, the same day or after midnight (Fr 18:00-24:00; Sa 00:00-03:00), runs on
    let end = Math.max(fromToday ? fromToday[1] : 0, fromYesterday ? fromYesterday[1] : 0), before = today;
    for (let day = 0; day <= 7 && end >= day * 1440; day++) {
      const spans = day ? on(day) : today;
      if (!spans) return unsure; // maybe a holiday there: what happens at midnight is not known
      if (end > day * 1440 && holidays(spans) !== holidays(before)) return unsure;
      const next = spans.find(([a, b]) => day * 1440 + a <= end && day * 1440 + b > end);
      if (next) end = day * 1440 + next[1];
      before = spans;
    }
    if (end - t >= 7 * 1440) return { open: true, text: 'Open 24 hours' };
    // a day or more from now: with its day ('Closes Mon 00:00')
    return { open: true, text: `Open · Closes ${end - t >= 1440 ? SHORT[(weekday + Math.floor(end / 1440)) % 7] + ' ' : ''}${hhmm(end)}` };
  }
  // the next opening: later today, or on one of the seven days after (a place open one day a week, after it closed)
  for (let day = 0; day <= 7; day++) {
    const spans = on(day);
    if (!spans) break; // maybe a holiday there: closed now, and no promise for when it opens
    const next = spans.map(([a]) => a).filter((a) => day > 0 || a > t)[0];
    if (next != null) return { open: false, text: `Closed · Opens ${day === 0 ? '' : day === 1 ? 'tomorrow ' : SHORT[(weekday + day) % 7] + ' '}${hhmm(next)}` };
  }
  return { open: false, text: 'Closed' };
}

/**
 * Which of weekLines()'s lines is today's: the weekday's (0 = Monday); for a place that names the holidays with
 * other hours, theirs on a day that is a public holiday everywhere (and the day before's or after's on the day before or
 * after one), and none (-1) where that holiday is one in some cantons only.
 */
export function todayLine(lines: string[], now = swissWallDate(nowMs()), where?: LngLat | null): number {
  const weekday = (now.getUTCDay() + 6) % 7;
  const areas = holidayAreasAt(where);
  const hoursOf = (line: string) => line.slice(line.indexOf(': '));
  // the weekday's line in the school holidays, where the place names other hours for them
  const inSchool = lines.findIndex((line) => line.startsWith(`${DAY_NAMES[weekday]} in school holidays: `));
  const school = inSchool >= 0 ? holidayKind(now, areas, true) : '';
  if (school === 'some') return -1;
  const usual = school ? inSchool : weekday;
  for (const [name, offset] of [['Public holidays', 0], ['Day before a public holiday', 1], ['Day after a public holiday', -1]] as const) {
    const i = lines.findIndex((line) => line.startsWith(`${name}: `));
    if (i < 0 || hoursOf(lines[i]) === hoursOf(lines[usual])) continue;
    const kind = holidayKind(new Date(Date.UTC(now.getUTCFullYear(), now.getUTCMonth(), now.getUTCDate() + offset)), areas);
    if (kind) return kind === 'all' && !school ? i : -1;
  }
  return usual;
}

/**
 * The week written out for the card ('Monday: 08:00–12:00, 13:30–18:00', 'Sunday: Closed'), and after it the public
 * holidays where the place names them, the days before and after them, and the weekdays whose hours in the school
 * holidays differ ('Monday in school holidays: 09:00–12:00'); [] when not understood.
 */
export function weekLines(value: string | null | undefined): string[] {
  const hours = parsed(value);
  if (!hours) return [];
  const line = (name: string, spans: Span[]) => `${name}: ${spans.length
    ? spans.map(([a, b]) => (a === 0 && b >= 1440 ? 'Open 24 hours' : `${hhmm(a)}–${hhmm(b)}`)).join(', ') : 'Closed'}`;
  return [...hours.week.map((spans, d) => line(DAY_NAMES[d], spans)), ...(hours.holiday ? [line('Public holidays', hours.holiday)] : []),
    ...(hours.eve ? [line('Day before a public holiday', hours.eve)] : []), ...(hours.morrow ? [line('Day after a public holiday', hours.morrow)] : []),
    ...(hours.school || []).flatMap((spans, d) => (same(spans, hours.week[d]) ? [] : [line(`${DAY_NAMES[d]} in school holidays`, spans)]))];
}
