import { Mode, type RideLeg } from './kante-api.ts';

// Swiss headsigns list coupled destinations with "|". The formation can omit the country marker.
export const destinationKey = (s: string) =>
  s
    .normalize()
    .trim()
    .replace(/\s+\((I|D|F|A)\)$/, '')
    .replace(/\s+/g, ' ')
    .toLowerCase();

export function trainSplit(legs: RideLeg[]) {
  for (let i = 1; i < legs.length; i++) {
    const before = legs[i - 1],
      next = legs[i],
      at = next.from?.quay;
    if (
      !next.stayOnBoard ||
      before.line?.mode !== Mode.RAIL ||
      next.line?.mode !== Mode.RAIL ||
      !at?.stationId ||
      at.stationId !== before.to?.quay?.stationId ||
      !at.stationName
    )
      continue;
    const parts = before.headsign.split('|').map(destinationKey),
      branch = destinationKey(next.headsign);
    if (parts.length >= 2 && parts.every(Boolean) && new Set(parts).size === parts.length && parts.includes(branch))
      return { next, at: at.stationName, destination: next.headsign.trim() };
  }
  return null;
}
