// The vehicle the traveller sits in, for the page (../own.ts): fed with the fixes and the vehicles that the map has anyway, and drawn where the phone is.
// The followed journey (own-ride.ts) tells it which ride it may be.
import { lngLat } from '../geo.ts';
import { onFix, onForgotten, syncWatch, takenFix, wantFixes } from './geo-core.ts';
import { CLOCK, engineNow } from '../now.ts';
import { OwnVehicle } from '../own.ts';
import { loadRules, rulesNow } from '../rules.ts';
import type { Line } from '../kante-api.ts';
import { map } from './map.ts';

/** For everybody who lets the page know where they are. `?own=0` leaves it out for a visit, to look for a fault: then nobody is asked, nothing is drawn and nothing said (docs/own-vehicle.md). */
export const ownOn = new URLSearchParams(globalThis.location?.search).get('own') !== '0';

/** Metres from end to end of what runs on a line, where the map does not know which vehicle it is. */
const lineLength = (line: Partial<Line> | null | undefined): number =>
  rulesNow()?.<{ length: number }>('formation', { fleet: { make: { line: line ?? {} } } })?.length ?? 12;
const placeOf = (told: string | undefined): LngLat | null => (told ? lngLat(JSON.parse(told) as number[]) : null);
/** Where the map has the traveller's dot, in its vehicle or as the camera goes along with them; else it is where the fixes are. */
export const dotOnMap = (): LngLat | null => placeOf(map.hit('along', 0, 0));
export const OWN = new OwnVehicle(rulesNow, () => ({ engine: engineNow(), device: Date.now() / 1000 }), {
  near: (at) => map.hit('vehicles.near', ...(at ?? ([NaN, NaN] as const))),
  shown: () => map.hit('vehicles.shown', 0, 0),
  lay: (plan) => map.tellLive({ plan: plan && { id: plan.id, hops: plan.hops } }),
  plan: () => map.hit('vehicles.plan', 0, 0),
  dot: () => dotOnMap() ?? takenFix()?.ll ?? null,
  carry: (told) => map.carry(told),
  length(key, line) {
    const known = map.hit(`vehicles.${key}`, 0, 0);
    return known ? (JSON.parse(known) as { length: number }).length : lineLength(line);
  },
});

/** As fast as this (m/s) nobody walks: from here on it is worth knowing which vehicle it is. */
const RIDES = 3;
export const ownKey = () => OWN.status?.id ?? null;

let era = CLOCK.era();
export function start() {
  if (!ownOn) return;
  // (which one it is shows only in good ones)
  const wants = () => !!OWN.status?.wantsGps;
  wantFixes(() => (wants() ? ['vehicle'] : []));
  /** Something may have come of it: others are wanted on the map, and theirs moves. */
  const heard = () => {
    map.tellLive({ goes: !!OWN.status?.isGoing });
    if (ownKey()) map.wake();
  };
  onForgotten(() => {
    OWN.reset();
    heard();
    map.wake();
  });
  map.hear('draws', () => OWN.draw());
  map.hear('vehicles', () => {
    OWN.know();
    heard();
  });
  onFix((fix) => {
    if (era !== CLOCK.era()) (era = CLOCK.era()), OWN.reset();
    if (!rulesNow()) return void ((fix.speed ?? 0) > RIDES && loadRules().catch(() => {}));
    const did = wants();
    OWN.fix(fix);
    heard();
    if (wants() !== did) syncWatch();
  });
}
