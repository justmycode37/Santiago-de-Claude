// What the AR camera reads, matched with the stops and departures around by the rules shared with the phones (docs/ar-matching.md).
import type { Rules } from './rules.ts';

/** x, y, width, height: shares of the picture from its top left. */
export type SightBox = [number, number, number, number];
/** A text, how sure the reader is of it (0–1), and its box. */
export type SightText = [text: string, score: number, x: number, y: number, w: number, h: number];
export const sightText = (t: { text: string; score: number; box: SightBox }): SightText => [t.text, t.score, ...t.box];

export interface SightStop {
  name: string;
  /** Metres. */
  distance: number;
  /** What stands on the post of each edge. */
  edges: string[];
  services: { edge: number | null; lines: string[]; destinations: string[] }[];
}
export interface SightHit {
  /** Its place in the list of stops, or in the country's where the position is not known. */
  stop: number;
  score: number;
  distinctive: boolean;
  at: SightBox;
  name: string;
}
export interface SightSign {
  stop: SightHit | null;
  /** Enough to say that it is this stop. */
  sure: boolean;
  others: SightHit[];
  plate: SightBox | null;
  /** `destination` null: the edge's label was read. */
  edge: { edge: number; destination: string | null; maybe: boolean } | null;
  lines: number;
  /** A stop far away, by its place in the country's list. */
  elsewhere: { hit: SightHit; distance: number } | null;
}
export interface SightDeparture {
  line: string;
  destination: string;
  vias?: string[];
}
/** What stands on one vehicle's display in one picture. It can be compared again when the departures change. */
export interface SightDisplay {
  texts: SightText[];
  quality: number;
}
export interface SightReading {
  shows: 'nothing' | 'outOfService' | 'wanted' | 'other' | 'unlisted' | 'unclear';
  sure: number;
  /** For each display it can be, all departures that have it. */
  departures: number[][];
  /** The stop on the way where the wanted line ends too early. */
  endsBefore?: number | null;
}

export interface SightTracks {
  visibleUntil: number | null;
  tracks: { id: number; index: number; reason?: string; answer?: SightReading; frames?: number; until?: number }[];
  gyro: { on: boolean; better: number; worse: number };
}

let cameras = 0;
/** One camera's stops, country and departures are kept until `close`. */
export function openSight(ask: Rules) {
  const camera = ++cameras,
    q = <T>(what: string, given: object) => ask<T>('sight', { camera, ask: what, with: given });
  return {
    /** How far away a stop can be, by how exact the position is: both in metres. */
    reach: (accuracy: number) => q<{ metres: number }>('reach', { accuracy }).metres,
    /** Those around, the nearest first. */
    stops: (stops: SightStop[]) => void q('stops', { stops }),
    /** Every stop of the country, once: its name, and longitude and latitude of all, one after the other. */
    country: (names: string[], at: number[]) => void q('country', { names, at }),
    /** `likely`: the stop taken for the one here while no name is read. */
    sign: (texts: SightText[], aspect: number, position: [number, number] | null, likely: number | null) =>
      q<SightSign>('sign', { texts, aspect, position, likely }),
    /** A name for the display of each: the same for all that look alike, and as good for another list. */
    departures: (departures: SightDeparture[], wanted: number | null, before: string[] = []) =>
      q<{ displays: (string | null)[] }>('departures', {
        departures,
        wanted,
        before,
      }).displays,
    display: (texts: SightText[], vehicle: SightBox, score: number, others: SightBox[]) =>
      q<SightDisplay>('display', { texts, vehicle, score, others }),
    compare: (seen: SightDisplay) => q<SightReading>('compare', seen),
    // The display board changes much less often than the detections or the text.
    board: (at: number, departures: SightDeparture[], before: string[] = []) =>
      q<SightTracks & { displays: (string | null)[] }>('departures', { at, departures, wanted: 0, before }),
    frame: (
      at: number,
      dets: { box: SightBox; score: number }[],
      shift: { dx: number; dy: number } | null,
      pan: number | null,
    ) => q<SightTracks>('frame', { at, dets, shift, pan }),
    words: (at: number, capturedAt: number, texts: SightText[], remember: boolean) =>
      q<SightTracks>('words', { at, capturedAt, texts, remember }),
    target: (at: number) => q<{ index: number | null }>('target', { at, road: true }).index,
    close: () => void q('forget', {}),
  };
}
export type Sight = ReturnType<typeof openSight>;
