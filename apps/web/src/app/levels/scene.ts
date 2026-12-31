// A station whose levels can be looked at on the map, ready to be drawn. The rules make it from the station's model (docs/shared-logic.md, "The level map"), here in a worker (worker.ts), and answer
// what a map asks of it. Everything is in metres round the model's origin as MapLibre's globe measures them, and over the station's level 0.
import { scenePacket } from '../../rules-door.ts';
import { openStation } from '../../station-route.ts';
import type { Grid, P } from './field.ts';

/** `island`: two platforms with one floor between their tracks, as they are written on site ("41/42"). `up`: a flight from under the street that comes out there. */
export type SignKind =
  | ('platform' | 'island' | 'sector' | 'passage' | 'shop' | 'exit' | 'up')
  | ('toilets' | 'lockers' | 'info' | 'meeting-point' | 'tickets');
export interface Sign {
  /** Which of the floors. */
  floor: number;
  kind: SignKind;
  text: string;
  xy: [number, number];
  /** Of a platform: the number of its stop (UIC). */
  stop?: string;
  /** The zooms it is read from and to. */
  from: number;
  to?: number;
}
export interface Rail {
  line: P[];
  up: number;
  floor: number;
}
interface Floor {
  id: number;
  z: number;
  number: number;
  /** "−1". */
  tag: string;
  /** The ground between its corridors: under its floor, or under its tracks. */
  soil: number;
  /** How high the ground goes on beside the floor: a man's height over it, cut through there as the walls are; on the street to its foot. */
  top: number;
  /** Its triangles, of what is solid and of what is glass: the first of `indices`, and how many. */
  solid: [from: number, count: number];
  glass: [from: number, count: number];
  /** Which pictures of `masks` are its outline, where it has no ground beside its floor (0: everywhere), and how far it is to the next thing that stands there. */
  field: number;
  room: number;
  near: number;
  /** The floors its stairs lead down to, from the lowest on; of one above the street all between that and it. */
  under: number[];
  /** The middles of squares of 24 m that lie in its outline. */
  cover: P[];
}
export interface SceneFloor extends Floor {
  /** What it is called in a list. */
  name: string;
  /** Its outline: how many points each ring has; x, y and the way inwards at each, and three places at each where its cut asks for the land. */
  rings: { sizes: number[]; points: Float32Array; asked: Float32Array };
}
interface Head {
  key: string;
  name: string;
  grid: Grid;
  signs: Sign[];
  rails: Rail[];
  onward: Rail[];
  /** How high its street is known to be, metres above the sea. */
  street: number | null;
  /** Where which platform is, and what else stops there, as `boardingLevel` hands it back. */
  standing: string;
  /** The numbers (UIC) of the stops whose platforms these are. */
  stops: string[];
}
export interface Scene extends Head {
  origin: LngLat;
  /** The lowest first. */
  floors: SceneFloor[];
  vertices: Uint8Array<ArrayBuffer>;
  indices: Uint32Array;
  /** One picture after the other, a byte a cell of `grid`; the first is empty. */
  masks: Uint8Array;
  /** Where the station stands on the land: places of its tracks and doors there, x, y, metres over level 0. */
  tracks: Float32Array;
  doors: Float32Array;
  /** The ways of a station whose floors have other numbers on its signs than in its model: the rules tell them apart. */
  survey: StationModel | null;
}
interface Packed extends Head {
  floors: (Floor & { name: { kind: keyof typeof WORDS; text: string }; rings: number[] })[];
  plain: boolean;
  vertices: number;
  indices: number;
  ringed: number;
  tracks: number;
  doors: number;
  masks: number;
}
/** (words.ts knows them) */
const WORDS = { platform: 'Platform ', platforms: 'Platforms ', level: 'Level ', place: '' };

/** (only its ways and floors: the page has no use for the rest) */
const surveyOf = ({ key, name, origin, bbox, heights, levels, graph }: StationModel): StationModel => ({
  ...{ key, name, origin, bbox, heights, levels, graph },
  ...{ built: '', attribution: [], uics: [], areas: [], tracks: [], connectors: [] },
  ...{ stops: [], entrances: [], pois: [] },
});

/** All that is packed lies in one buffer, that of its `vertices`.
 *  @returns null: it has no levels to choose from */
export function sceneOf(model: StationModel, solid: StationSolid, cell?: number): Scene | null {
  const ask = { scene: { station: openStation(model, solid).id, cell } },
    { result, data, from } = scenePacket<Packed | null>(131, ask);
  if (!result) return null;
  let at = from;
  const bytes = (n: number) => new Uint8Array(data, (at += n) - n, n),
    floats = (n: number) => new Float32Array(data, (at += 4 * n) - 4 * n, n);
  const { plain, ...head } = result,
    vertices = bytes(head.vertices),
    indices = new Uint32Array(data, (at += 4 * head.indices) - 4 * head.indices, head.indices),
    points = floats(4 * head.ringed),
    asked = floats(6 * head.ringed),
    tracks = floats(3 * head.tracks),
    doors = floats(3 * head.doors);
  let ring = 0;
  const floors = head.floors.map((f): SceneFloor => {
    const own = ring;
    ring += f.rings.reduce((a, b) => a + b, 0);
    return {
      ...f,
      name: WORDS[f.name.kind] + f.name.text,
      rings: { sizes: f.rings, points: points.subarray(4 * own, 4 * ring), asked: asked.subarray(6 * own, 6 * ring) },
    };
  });
  return {
    ...head,
    ...{ origin: model.origin, floors, vertices, indices, tracks, doors, masks: bytes(head.masks) },
    survey: plain ? null : surveyOf(model),
  };
}

// Asked on the page

export const answer = <T>(command: object) => scenePacket<T>(131, command).result;
/** Metres above the sea of its level 0; null: nobody knows yet.
 *  @param land its height, metres above the sea; undefined: it has not come yet */
export function seaOf(s: Scene, land: (x: number, y: number) => number | undefined): number | null {
  const on = (places: Float32Array) =>
    s.street !== null
      ? []
      : Array.from({ length: places.length / 3 }, (_, k) => {
          const [x, y, up] = places.subarray(3 * k, 3 * k + 3);
          return [up, land(x, y) ?? null];
        });
  return answer({ sea: { street: s.street, tracks: on(s.tracks), doors: on(s.doors) } });
}
/** The level a ride is boarded or left at. @returns null: a train's that nobody knows */
export const boardingLevel = (
  { standing }: Pick<Scene, 'standing'>,
  mode: string | undefined,
  platform: string,
  at: P,
  walk: number | null,
) => answer<number | null>({ board: { standing, mode, platform, at, walk } });
