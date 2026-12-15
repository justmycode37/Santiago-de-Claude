// ---------- The word for a boarding point: "Platform 7", "Bay C", "Pier 2" ----------
// The one rule for it, wherever the page writes that word: on a journey's stops, on a board's rows and card, in what
// is said and what is notified. The engine says what a boarding point is (Quay.noun): a track, a bay, a pier. That
// is the word, in every country: an underground's platform is a platform ("Platform 2" at Wien Hauptbahnhof, U1),
// though its line is drawn as a tram's. Where the engine gives no such noun (a boarding point it knows only as the
// stop, an edge without a name, a stop of the Swiss file before any departure is known), the kind of vehicle says it:
// a platform for trains and cable cars, a pier for boats, a bay for everything on the road.
// The word comes with the country of its stop: in German it is that country's ("Gleis 5" in Germany, "Bahnsteig 5" in
// Austria, "Kante C" in Switzerland), whichever German the app is read in (src/translate.ts). What is shown is marked
// with it (markStopCountry()); what is only said passes it to the translation (src/announce.ts).
import { QuayNoun } from './gen/kante/v1/engine_api.js';
import { countryOfQuay, type CallLike } from './regions.ts';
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
