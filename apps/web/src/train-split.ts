import { Mode, type RideLeg } from './kante-api.ts';
import { rulesNow } from './rules.ts';

export const destinationKey = (s: string) => rulesNow()?.<string>('formation', { destination: s }) ?? '';

export function trainSplit(legs: RideLeg[]) {
  if (legs.length < 2) return null;
  const split = rulesNow()?.<{ next: number; at: string; destination: string } | null>('formation', {
    split: legs.map((leg) => ({
      rail: leg.line?.mode === Mode.RAIL,
      stay: !!leg.stayOnBoard,
      from: leg.from?.quay?.stationId ?? '',
      to: leg.to?.quay?.stationId ?? '',
      station: leg.from?.quay?.stationName ?? '',
      headsign: leg.headsign,
    })),
  });
  return split ? { ...split, next: legs[split.next] } : null;
}
