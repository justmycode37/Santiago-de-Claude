// ---------- The kind of vehicle: train, tram, bus, boat, cable car ----------
// The one list the page draws, names and words a line or a stop by (its icon, its colour's fallback, "Platform" or
// "Bay"), and the one rule that makes it of the engine's mode. An underground is drawn as a tram, as the Swiss file
// has its metro stops and as a timetable's "M" or "U" reads (categoryMode(), src/line-colors.ts); the word for its
// boarding point is the engine's noun of it all the same (src/platform-word.ts).
import { Mode } from './gen/kante/v1/engine_api.js';

export type VehicleKind = 'train' | 'tram' | 'bus' | 'boat' | 'cable';

const KIND: Partial<Record<Mode, VehicleKind>> = {
  [Mode.RAIL]: 'train', [Mode.RACK]: 'train', [Mode.TRAM]: 'tram', [Mode.METRO]: 'tram', [Mode.BOAT]: 'boat',
  [Mode.FUNICULAR]: 'cable', [Mode.CABLEWAY]: 'cable', [Mode.LIFT]: 'cable',
};
/** The kind of vehicle of an engine's mode; a bus for one on the road, for one not said and for one not known. */
export const kindOfMode = (mode: Mode | number | null | undefined): VehicleKind => (mode != null && KIND[mode as Mode]) || 'bus';
