// The vehicle the traveller sits in, for the page (../own.ts): fed with the fixes and the vehicles that the page has anyway, and drawn where the phone is.
// The map (live-vehicles.ts) and the followed journey (own-ride.ts) tell it what they know; it knows neither of them.
import { lngLat } from '../geo.ts';
import { onFix, onForgotten, syncWatch, wantFixes } from './geo-core.ts';
import { CLOCK, engineNow } from '../now.ts';
import { OwnVehicle, tripKey, type OwnShown, type OwnVehicleHop } from '../own.ts';
import { loadRules, rulesNow } from '../rules.ts';
import type { Line } from '../kante-api.ts';
import { lengthOf, makeOf, type OwnDrawn } from '../live.ts';

/** For everybody who lets the page know where they are. `?own=0` leaves it out for a visit, to look for a fault: then nobody is asked, nothing is drawn and nothing said (docs/own-vehicle.md). */
export const ownOn = new URLSearchParams(globalThis.location?.search).get('own') !== '0';

export const OWN = new OwnVehicle(rulesNow, () => ({ engine: engineNow(), device: Date.now() / 1000 }));

/** One run of a line. */
export type OwnRun = Pick<OwnVehicleHop, 'tripId' | 'serviceDate'> & { line: Partial<Line> };
/** What the map knows: how far along its hop each vehicle is drawn, where the dot is, and what goes on with each frame in which the own one is drawn. */
export const ownMap = {
  shown: (): Record<string, [seq: number, share: number]> => ({}),
  isDrawn: (_key: string): boolean => false,
  dot: (): LngLat | null => null,
  moved: (_at: LngLat): void => {},
  /** How long what runs as `v` is, as the map draws it: the operator's own vehicle where that is known. `at`: where it runs. */
  lengthOf: (v: OwnRun, _at: LngLat): number => lengthOf(makeOf(v.line)),
};

/** As fast as this (m/s) nobody walks: from here on it is worth knowing which vehicle it is. */
const RIDES = 3;
let at = -Infinity,
  last: OwnShown | null = null;
/** Where it is now; asked for once in a frame. */
export function ownShown(ms = performance.now()): OwnShown | null {
  if (ms !== at) [at, last] = [ms, OWN.show()];
  return last;
}
export const ownKey = () => OWN.status?.id ?? null;
/** `v` where the phone has it, if it is theirs; null: where its times have it. */
export function ownDrawn<V extends OwnVehicleHop>(v: V, ms: number): OwnDrawn<V> | null {
  if (!ownKey() || tripKey(v) !== ownKey()) return null;
  const on = ownShown(ms),
    drawn = on && OWN.drawn(v, on);
  if (drawn && on.dot && !on.elsewhere) ownMap.moved(lngLat(on.dot));
  return drawn;
}
/** Where they are in the vehicle, while the map has it: else the dot is where the fixes are. */
export function ownDot(): LngLat | null {
  const key = ownKey(),
    on = key && ownMap.isDrawn(key) ? ownShown() : null;
  const at = on?.dot ? lngLat(on.dot) : null;
  return at && !on?.elsewhere ? at : null;
}

let era = CLOCK.era();
export function start() {
  if (!ownOn) return;
  // (which one it is shows only in good ones)
  const wants = () => !!OWN.status?.wantsGps;
  wantFixes(() => (wants() ? ['vehicle'] : []));
  onForgotten(() => {
    OWN.reset();
    [at, last] = [-Infinity, null];
  });
  onFix((fix) => {
    if (era !== CLOCK.era()) (era = CLOCK.era()), OWN.reset();
    if (!rulesNow()) return void ((fix.speed ?? 0) > RIDES && loadRules().catch(() => {}));
    const did = wants();
    OWN.fix(fix, ownMap.shown(), ownMap.dot());
    if (wants() !== did) syncWatch();
  });
}
