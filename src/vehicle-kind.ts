import { Mode } from './gen/kante/v1/engine_api.js';

export type VehicleKind = 'train' | 'tram' | 'bus' | 'boat' | 'cable';
const KIND: Partial<Record<Mode, VehicleKind>> = {
  [Mode.RAIL]: 'train', [Mode.RACK]: 'train', [Mode.TRAM]: 'tram', [Mode.METRO]: 'tram', [Mode.BOAT]: 'boat',
  [Mode.FUNICULAR]: 'cable', [Mode.CABLEWAY]: 'cable', [Mode.LIFT]: 'cable',
};
export const kindOfMode = (mode: Mode | number | null | undefined): VehicleKind => (mode != null && KIND[mode as Mode]) || 'bus';
