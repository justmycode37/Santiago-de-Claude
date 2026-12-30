// The boards of "From here" kept for the next visit, so that the page has something to show while the place, the stops and the network are still coming
// (NearbyKept.swift). Only while searches are remembered: they tell where you were.
import type { BoardDeparture } from '../engine-departures.ts';
import { rulesNow } from '../rules.ts';
import { jsonKey } from '../store.ts';
import { boardNext, type NearbyBoard } from './now-rules.ts';
export interface KeptStop {
  id: string;
  name: string;
  ll: LngLat;
  /** When its board was read: each stop's own, as one may answer and the next not. */
  at: number;
  departures: BoardDeparture[];
}
export interface KeptBoards {
  stops: KeptStop[];
}
const text = (v: unknown): v is string => typeof v === 'string',
  num = (v: unknown): v is number => typeof v === 'number' && Number.isFinite(v);
const isDeparture = (v: unknown): v is BoardDeparture => {
  const d = v as BoardDeparture | null;
  return (
    !!d &&
    num(d.time) &&
    num(d.seq) &&
    (d.label == null || text(d.label)) &&
    [d.headsign, d.tripId, d.serviceDate, d.shown?.name, d.shown?.category, d.shown?.number].every(text)
  );
};
export function cleanBoards(v: unknown): KeptBoards | undefined {
  const { stops } = (v ?? {}) as Partial<KeptBoards>;
  if (!Array.isArray(stops)) return;
  const good = stops.filter(
    (s) =>
      s &&
      text(s.id) &&
      text(s.name) &&
      num(s.at) &&
      Array.isArray(s.ll) &&
      num(s.ll[0]) &&
      num(s.ll[1]) &&
      Array.isArray(s.departures) &&
      s.departures.every(isDeparture),
  );
  return { stops: good };
}
export const BOARDS_KEY = jsonKey<KeptBoards>('now-boards-v1', {
  clean: cleanBoards,
  default: () => ({ stops: [] }),
  empty: (v) => !v.stops.length,
});
function kept(board: Pick<KeptStop, 'at' | 'departures'>, now: number) {
  const times = board.departures.map((d) => d.time / 1000);
  return rulesNow()!<number[]>('board', { kept: { now, at: board.at, times } });
}
/** What is worth keeping at `now` (s): what leaves next at each stop, without what is live about it. One that did not answer keeps its board of before, with its time. */
export const boardsToKeep = (
  stops: readonly { id: string; name: string; ll: LngLat }[],
  boardOf: (id: string) => NearbyBoard | undefined,
  now: number,
): KeptBoards => ({
  stops: stops.flatMap(({ id, name, ll }) => {
    const b = boardOf(id),
      next = b ? kept(b, now).map((i) => b.departures[i]) : [];
    return next.length ? [{ id, name, ll, at: b!.at, departures: next.map((d) => ({ ...d, live: false })) }] : [];
  }),
});
/** Those that still tell something at `now` (s). */
export const boardsStillGood = ({ stops }: KeptBoards, now: number): KeptStop[] =>
  stops.filter((s) => kept(s, now).length > 0);
/** The boards by stop, and which of them are kept for the next visit. */
export function boardsHeld({ isOn, now }: { isOn: () => boolean; now: () => number }) {
  const boards = new Map<string, NearbyBoard>(),
    askedIn = new Map<string, number>();
  let era = 0; // (a new one begins as the history is cleared: what was asked before is still shown, but not kept any more)
  return {
    of: (id: string) => boards.get(id),
    era: () => era,
    /** `asked`: the era it was asked in; none: not to keep. */
    put(id: string, board: NearbyBoard, asked?: number) {
      boards.set(id, board);
      asked == null ? askedIn.delete(id) : askedIn.set(id, asked);
    },
    drop: (id: string) => void boards.delete(id),
    /** The stops of the last visit, with their boards. */
    last(): KeptStop[] {
      const stops = isOn() ? boardsStillGood(BOARDS_KEY.get(), now()) : [];
      if (!stops.length) BOARDS_KEY.remove();
      for (const { id, departures, at } of stops) this.put(id, { departures, at, isKept: true }, era);
      return stops;
    },
    /** Those of these stops whose board still has a departure to come. */
    telling: <S extends { id: string }>(stops: readonly S[]): S[] =>
      stops.filter(({ id }) => ((b) => !!b && boardNext(b, now()).length > 0)(boards.get(id))),
    save(stops: Parameters<typeof boardsToKeep>[0]) {
      if (!isOn()) return;
      const kept = boardsToKeep(stops, (id) => (askedIn.get(id) === era ? boards.get(id) : undefined), now());
      if (kept.stops.length) BOARDS_KEY.set(kept); // (where nothing answered, those of before stay)
    },
    forget() {
      era++;
      BOARDS_KEY.remove();
    },
    /** Not more than 20, and those on show. */
    trim(stops: readonly { id: string }[]) {
      for (const id of boards.keys()) if (boards.size > 20 && !stops.some((s) => s.id === id)) boards.delete(id);
    },
  };
}
