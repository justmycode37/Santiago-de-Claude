import { LiveState, type LiveInfo, type Position, type StopCall } from './kante-api.ts';
import type * as LiveWire from './live-wire.ts';

export const liveArr = (c: StopCall | null | undefined) => (c ? (c.arr ?? c.dep ?? null) : null);
export const liveDep = (c: StopCall | null | undefined) => (c ? (c.dep ?? c.arr ?? null) : null);
export const isLive = (info: LiveInfo | null | undefined) =>
  !!info && (info.state === LiveState.OBSERVED || info.state === LiveState.PREDICTED);
export const isLiveTrip = (trip: { liveInfo?: LiveInfo | null }) => isLive(trip.liveInfo);
/** The position of a trip, and its calls, as the shared rules take them. `stops`: which of a ride's stops has that number. */
export const enginePosition = (p: Position): LiveWire.Position => ({
  state: p.state,
  seq: p.seq,
  nextSeq: p.nextSeq,
  frac: Number(p.frac) || 0,
  dep: p.dep,
  arr: p.arr,
  t: p.t,
  motion: p.way?.motion,
});
export const passings = (
  calls: StopCall[] | null | undefined,
  stops?: (seq: number) => number | undefined,
): LiveWire.Passing[] =>
  (calls || []).map((c) => ({
    seq: c.seq,
    arr: liveArr(c),
    dep: liveDep(c),
    skipped: c.skipped,
    stop: stops?.(c.seq),
  }));
