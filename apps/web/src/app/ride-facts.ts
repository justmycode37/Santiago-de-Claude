import type { Line, RideLeg, StopCall } from '../kante-api.ts';

export const tripKey = (x: { tripId: string; serviceDate: string }) => `${x.tripId}|${x.serviceDate}`;
export const lineKey = (l: Line | null | undefined) => `${l?.mode}|${l?.category}|${l?.name}`;
export const rideFacts = (r: { legs: RideLeg[]; stops: StopCall[] }, got = false) => ({
  keys: r.legs.map(tripKey),
  exit: r.legs[0].to?.seq ?? 0,
  line: lineKey(r.legs[0].line),
  stations: r.stops.filter((c) => !c.skipped).map((c) => c.quay?.stationId || ''),
  got,
});
