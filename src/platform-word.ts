// ---------- The word for a boarding point: "Platform 7", "Bay C", "Pier 2" ----------
// The one rule for it, wherever the page writes that word: on a journey's stops, on a board's rows and card, in what
// is said and what is notified. The engine says what a boarding point is (Quay.noun): a track, a bay, a pier. That
// is the word, in every country: an underground's platform is a platform ("Platform 2" at Wien Hauptbahnhof, U1),
// though its line is drawn as a tram's. Where the engine gives no such noun (a boarding point it knows only as the
// stop, an edge without a name, a stop of the Swiss file before any departure is known), the kind of vehicle says it:
// a platform for trains and cable cars, a pier for boats, a bay for everything on the road.
import { QuayNoun } from './gen/kante/v1/engine_api.js';

export type PlatformWord = 'Platform' | 'Bay' | 'Pier';
export type VehicleKind = 'train' | 'tram' | 'bus' | 'boat' | 'cable';

/** The word by the kind of vehicle alone. */
export const kindWord = (kind: VehicleKind): PlatformWord => (kind === 'train' || kind === 'cable' ? 'Platform' : kind === 'boat' ? 'Pier' : 'Bay');

/** The word for a boarding point: by the engine's noun of it, else by the kind of vehicle that stops there. */
export function platformWordOf(quay: { noun?: QuayNoun | null } | null | undefined, kind: VehicleKind): PlatformWord {
  const noun = quay?.noun;
  return noun === QuayNoun.TRACK ? 'Platform' : noun === QuayNoun.PIER ? 'Pier' : noun === QuayNoun.BAY ? 'Bay' : kindWord(kind);
}
