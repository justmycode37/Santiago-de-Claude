// The vehicle the traveller sits in, for the page (../own.ts): fed with the fixes and the vehicles that the page has anyway, and drawn where the phone is.
// The map (live-vehicles.ts) and the followed journey (own-ride.ts) tell it what they know; it knows neither of them.
import { fixAge, onFix, takenFix } from './geo-core.ts';
import { CLOCK, engineNow } from '../now.ts';
import { OwnVehicle, lngLat, tripKey, type OwnShown, type OwnVehicleHop } from '../own.ts';
import { loadRules, rulesNow } from '../rules.ts';
import type { KanteShownVehicle } from '../live.ts';
import { distM } from '../geo.ts';

/** All of it is off but for tests, until it has proven itself: `?own=1` turns it on for a visit. Off, nobody is asked, nothing is drawn and nothing said (docs/own-vehicle.md). */
export const ownOn = new URLSearchParams(globalThis.location?.search).get('own') === '1';

export const OWN = new OwnVehicle(rulesNow, () => ({ engine: engineNow(), device: Date.now() / 1000 }));

/** What the map knows: how far along its hop each vehicle is drawn, where the dot is, and what goes on with each frame in which the own one is drawn. */
export const ownMap = {
  shown: (): Record<string, [seq: number, share: number]> => ({}),
  isDrawn: (_key: string): boolean => false,
  dot: (): LngLat | null => null,
  moved: (_at: LngLat): void => {},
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
export function ownDrawn<V extends OwnVehicleHop>(v: V, ms: number): KanteShownVehicle<V> | null {
  if (!ownKey() || tripKey(v) !== ownKey()) return null;
  const on = ownShown(ms),
    drawn = on && OWN.drawn(v, on, ms);
  if (drawn && on.dot && !isElsewhere(lngLat(on.dot))) ownMap.moved(lngLat(on.dot));
  return drawn;
}
/** A fresh fix is further from there than it can be wrong: they are where the phone is. */
function isElsewhere(at: LngLat) {
  const fix = fixAge() < 15000 ? takenFix() : null;
  return !!fix && distM(fix.ll, at) > Math.max(150, 3 * fix.acc);
}
/** Where they are in the vehicle, while the map has it: else the dot is where the fixes are. */
export function ownDot(): LngLat | null {
  const key = ownKey(),
    on = key && ownMap.isDrawn(key) ? ownShown() : null;
  const at = on?.dot ? lngLat(on.dot) : null;
  return at && !isElsewhere(at) ? at : null;
}

let era = CLOCK.era();
export function start() {
  if (!ownOn) return;
  onFix((fix) => {
    if (era !== CLOCK.era()) (era = CLOCK.era()), OWN.reset();
    if (!rulesNow()) return void ((fix.speed ?? 0) > RIDES && loadRules().catch(() => {}));
    OWN.fix(fix, ownMap.shown(), ownMap.dot());
  });
}
