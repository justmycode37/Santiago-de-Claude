// Boarding-point noun ("Platform", "Bay", "Pier") from Quay.noun or vehicle kind, paired with stop country for German variants.
import { QuayNoun } from './gen/kante/v1/engine_api.js';
import { countryOfQuay, type CallLike } from './stop-region.ts';
import type { VehicleKind } from './vehicle-kind.ts';

export type PlatformWord = 'Platform' | 'Bay' | 'Pier';
export interface StopWord { word: PlatformWord; country: string | null }
export const kindWord = (kind: VehicleKind): PlatformWord => (kind === 'train' || kind === 'cable' ? 'Platform' : kind === 'boat' ? 'Pier' : 'Bay');

export function platformWordOf(quay: ({ noun?: QuayNoun | null } & NonNullable<CallLike['quay']>) | null | undefined, kind: VehicleKind,
  country: string | null = countryOfQuay(quay)): StopWord {
  const n = quay?.noun;
  return { word: n === QuayNoun.TRACK ? 'Platform' : n === QuayNoun.PIER ? 'Pier' : n === QuayNoun.BAY ? 'Bay' : kindWord(kind), country };
}

export function markStopCountry<T extends { setAttribute(name: string, value: string): void }>(el: T, country: string | null | undefined): T {
  if (country) el.setAttribute('data-cc', country);
  return el;
}
