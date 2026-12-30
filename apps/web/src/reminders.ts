// Local decisions only. No place names, positions or journey data are needed for a warning.
import { rulesNow } from './rules.ts';

export interface HomeTimes {
  leave: number;
  ride: number;
}
interface HomeReminder {
  gone: boolean;
  minutes: number | null;
  start: number | null;
  refresh: number;
  news: 'by' | 'left' | null;
  told: HomeTimes;
}
export const homeReminder = (
  leave: number,
  ride: number,
  now: number,
  extra: { told?: HomeTimes; moved?: number } = {},
) => rulesNow()?.<HomeReminder>('reminders', { home: { leave, ride, now, ...extra } });

export const minutesTo = (leave: number, now: number) =>
  rulesNow()?.<number | null>('reminders', { minutes: { leave, now } }) ?? null;

export const quietAtHome = (metres: number, destination: number | null, speed: number, following: boolean) =>
  rulesNow()?.<boolean>('reminders', { quiet: { metres, destination, speed, following } }) ?? true;
