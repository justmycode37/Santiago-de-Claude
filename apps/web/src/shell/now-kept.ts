// The boards of "From here" kept for the next visit, so that the page has something to show while the place, the stops and the network are still coming
// (NearbyKept.swift). Only while searches are remembered: they tell where you were.
import type { BoardDeparture } from '../engine-departures.ts';
import { jsonKey } from '../store.ts';
import type { NearbyBoard } from './now-rules.ts';
export interface KeptStop {
  id: string;
  name: string;
  ll: LngLat;
  departures: BoardDeparture[];
}
export interface KeptBoards {
  at: number;
  stops: KeptStop[];
}
const KEEP_S = 12 * 3600,
  MOST = 24; // (of each stop)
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
  const { at, stops } = (v ?? {}) as Partial<KeptBoards>;
  if (!num(at) || !Array.isArray(stops)) return;
  const good = stops.filter(
    (s) =>
      s &&
      text(s.id) &&
      text(s.name) &&
      Array.isArray(s.ll) &&
      num(s.ll[0]) &&
      num(s.ll[1]) &&
      Array.isArray(s.departures) &&
      s.departures.every(isDeparture),
  );
  return { at, stops: good };
}
export const BOARDS_KEY = jsonKey<KeptBoards>('now-boards-v1', {
  clean: cleanBoards,
  default: () => ({ at: 0, stops: [] }),
  empty: (v) => !v.stops.length,
});
/** What is worth keeping at `now` (s): what leaves next at each stop, without what is live about it. */
export const boardsToKeep = (
  stops: readonly { id: string; name: string; ll: LngLat }[],
  boardOf: (id: string) => NearbyBoard | undefined,
  now: number,
): KeptBoards => ({
  at: now,
  stops: stops.flatMap(({ id, name, ll }) => {
    const b = boardOf(id),
      next = b && !b.isKept ? b.departures.filter((d) => d.time / 1000 >= now).slice(0, MOST) : [];
    return next.length ? [{ id, name, ll, departures: next.map((d) => ({ ...d, live: false })) }] : [];
  }),
});
/** Those that still tell something at `now` (s). */
export const boardsStillGood = ({ at, stops }: KeptBoards, now: number): KeptStop[] =>
  Math.abs(now - at) < KEEP_S ? stops.filter((s) => s.departures.some((d) => d.time / 1000 >= now)) : [];
