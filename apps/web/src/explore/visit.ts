// The native place reader knows the weekly clock and holidays. Rust resolves date
// selectors in one batch, then chooses a visit from the day's opening intervals.
import { openState, publicHoliday, readHours } from '../opening-hours.ts';
import { rulesNow } from '../rules.ts';
import type { Trip } from './data.ts';

export interface Visit {
  from?: string;
  until?: string;
}

type Spans = [number, number][];
/** No entry means uncertain. An empty array means explicitly closed. */
export function intervals(hours: string, day: Date): Spans | undefined {
  const h = readHours(hours);
  if (!h) return;
  const usual = h.week[(day.getUTCDay() + 6) % 7];
  if (!h.week.every((d) => d.length === 1 && d[0][0] === 0 && d[0][1] === 1440)) {
    const eve = day.getUTCMonth() === 11 && day.getUTCDate() === 24;
    if (eve ? !h.eve && JSON.stringify(h.holiday) !== JSON.stringify(usual) : publicHoliday(day) && !h.holiday)
      return usual.length ? undefined : [];
  }
  const spans: Spans = [],
    at = new Date(day);
  for (let minute = 0; minute < 1440; ) {
    at.setUTCHours(0, minute, 0, 0);
    const state = openState(hours, at);
    if (!state || state.open === null) return;
    if (state.text === 'Open 24 hours') return [[0, 2880]];
    const clock = /(?:Opens|Closes) (\d\d):(\d\d)$/.exec(state.text);
    if (!clock) return state.open ? undefined : spans;
    let next = +clock[1] * 60 + +clock[2];
    if (state.open) {
      if (next <= minute) next += 1440;
      spans.push([minute, next]);
    } else if (next <= minute) return;
    minute = next;
  }
  return spans;
}

export function openingHours(trips: Trip[], date: string) {
  const day = new Date(date),
    hours: Record<string, Spans> = {},
    seasonal: Record<string, string> = {};
  const put = (id: string, text: string) => {
    const spans = intervals(text, day);
    if (spans) hours[id] = spans;
  };
  for (const t of trips) {
    if (t.isOutside) continue;
    const id = 'trip:' + t.id,
      value = t.hours || '24/7';
    if (readHours(value)) put(id, value);
    else seasonal[id] = value;
  }
  if (Object.keys(seasonal).length) {
    const [year, month, d] = date.split('-').map(Number);
    const weeks = rulesNow()!<Record<string, string>>('explore', { year, month, day: d, hours: seasonal });
    for (const [id, text] of Object.entries(weeks)) {
      if (text === 'off') hours[id] = [];
      else put(id, text);
    }
  }
  return hours;
}
