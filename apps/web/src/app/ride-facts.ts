import type { Line, Trip, RideLeg, StopCall } from '../kante-api.ts';

export const tripKey = (x: { tripId: string; serviceDate: string }) => `${x.tripId}|${x.serviceDate}`;
export const lineKey = (l: Line | null | undefined) => `${l?.mode}|${l?.category}|${l?.name}`;
export const rideFacts = (r: { legs: RideLeg[]; stops: StopCall[] }, got = false) => ({
  keys: r.legs.map(tripKey),
  exit: r.legs[0].to?.seq ?? 0,
  line: lineKey(r.legs[0].line),
  stations: r.stops.filter((c) => !c.skipped).map((c) => c.quay?.stationId || ''),
  got,
});
export const runFacts = (t: Trip) => ({
  key: tripKey(t),
  line: lineKey(t.line),
  cancelled: t.cancelled,
  calls: t.calls.filter((c) => !c.skipped).map((c) => ({ station: c.quay?.stationId || '', seq: c.seq })),
});
