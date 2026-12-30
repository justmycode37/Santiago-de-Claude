import { nowMs } from './now.ts';
import { loadRules, rulesNow } from './rules.ts';
import { swissWallDate } from './swiss-time.ts';

export interface OpenState {
  open: boolean | null;
  text: string;
}

export type Span = [number, number];

const wall = (d: Date) => ({
  year: d.getUTCFullYear(),
  month: d.getUTCMonth() + 1,
  day: d.getUTCDate(),
  hour: d.getUTCHours(),
  minute: d.getUTCMinutes(),
});

function hours<T>(question: object): T | null {
  const ask = rulesNow();
  if (!ask) {
    void loadRules().catch(() => {});
    return null;
  }
  return ask<T>('hours', question);
}

export const parseOpeningHours = (value: string | null | undefined) =>
  value ? hours<Span[][]>({ week: value }) : null;

export const publicHoliday = (date: Date) => hours<'all' | 'some' | ''>({ holiday: wall(date) }) ?? '';

export function openState(value: string | null | undefined, now = swissWallDate(nowMs())): OpenState | null {
  if (!value) return null;
  const state = hours<OpenState>({ state: { value, now: wall(now) } });
  return state && { open: state.open, text: state.text };
}

export const weekLines = (value: string | null | undefined) => (value && hours<string[]>({ lines: value })) || [];

export const todayLine = (lines: string[], now = swissWallDate(nowMs())) =>
  hours<number>({ today: { lines, now: wall(now) } }) ?? -1;

export const visitIntervals = (values: Record<string, string>, date: Date) =>
  hours<Record<string, Span[]>>({ intervals: { values, now: wall(date) } }) ?? {};
