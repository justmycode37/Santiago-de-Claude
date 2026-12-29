import type { Line, StopCall } from './kante-api.ts';

/** What a ride is called wherever it is kept or sent: a new timetable does not change it, as it does a trip's number (docs/shared-trips.md). */
export const rideName = (r: { from?: StopCall; to?: StopCall; line?: Pick<Line, 'name' | 'category'> }): string =>
  [
    r.from?.quay?.stationId,
    r.from?.aimedDep,
    r.to?.quay?.stationId,
    (r.line?.name || r.line?.category || '').replace(/[\s|]/g, ''),
  ].join('|');
