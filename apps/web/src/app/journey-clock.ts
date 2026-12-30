// Names and text stay in the view. Only timing and availability cross into Rust.
import { rulesNow } from '../rules.ts';
import { kDur } from '../util.ts';
import { swissDate } from '../swiss-time.ts';

type Departure = { kind: 'clock' | 'aboard' | 'cancelled' | 'left' | 'now' | 'soon'; seconds: number };
export interface RowState {
  text: string;
  kind: 'cancelled' | 'gone' | 'soon' | '';
}

export function rowState(
  seconds: number,
  walk: boolean,
  flags: { cancelled?: boolean; aboard?: boolean; blocked?: boolean } = {},
): RowState {
  // While the rules load, keep the absolute times and any cancellation.
  const result = Number.isFinite(seconds)
    ? rulesNow()?.<Departure>('journey', { departure: { seconds, ...flags } })
    : null;
  const { kind, seconds: duration } = result ?? {
    kind: flags.cancelled ? 'cancelled' : flags.aboard ? 'aboard' : 'clock',
    seconds: 0,
  };
  switch (kind) {
    case 'cancelled':
      return { text: 'Cancelled', kind: 'cancelled' };
    case 'aboard':
      return { text: 'On board', kind: 'soon' };
    case 'left':
      return { text: `Left ${kDur(duration)} ago`, kind: 'gone' };
    case 'now':
      return { text: walk ? 'Leave now' : 'Leaves now', kind: 'soon' };
    case 'soon':
      return { text: `${walk ? 'Leave' : 'Leaves'} in ${kDur(duration)}`, kind: 'soon' };
    case 'clock':
      return { text: '', kind: '' };
  }
}

interface Summary {
  nights: number;
  showDay: boolean;
  sectors: string;
  gapS: number | null;
  minimum: boolean;
  warnings: ('longWalk' | 'platform')[];
}
interface SummaryInput {
  sectors?: string;
  changes?: { arr?: number; dep?: number; stayS?: number }[];
  missed?: boolean;
  longWalk?: boolean;
  changedWalk?: boolean;
}
export function journeySummary(now: number, start: number, end: number, input: SummaryInput = {}) {
  // Index the local dates, even on days with only 23 hours.
  const day = (at: number) => Date.parse(swissDate(at)) / 86400000;
  const summary = { today: day(now), startDay: day(start), endDay: day(end), ...input };
  return rulesNow()?.<Summary>('journey', { summary });
}
