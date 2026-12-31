// A station whose levels can be looked at on the map, ready to be drawn: made once from the station's model, in a worker (worker.ts), after the iPhone's LevelScene.swift.
// Everything is in metres round the model's origin as the map measures them, and over the station's level 0.
import { platformKey } from '../../station-identity.ts';
import { StationRoute, z } from '../../station-route.ts';
import { offered, Plan } from './plan.ts';
import { levelMesh, type Floor } from './mesh.ts';
import { leadOut, type Rail } from './rails.ts';
import { levelName, signed, signsOf, trainStops, type Sign } from './signs.ts';
import type { Grid, P } from './field.ts';

/** The model's metres are 111 320 and 110 540 to a degree (stations3d/SCHEMA.md), the map's those of MapLibre's globe. */
const DEGREE = (2 * Math.PI * 6371008.8) / 360,
  SCALE: P = [DEGREE / 111320, DEGREE / 110540];

export interface SceneFloor extends Omit<Floor, 'field' | 'room' | 'near'> {
  number: number;
  /** "−1", and what it is called in a list. */
  tag: string;
  name: string;
  /** Which pictures of `masks` are its outline, where it has no ground beside its floor (0: everywhere), and how far it is to the next thing that stands there. */
  field: number;
  room: number;
  near: number;
  rings: { points: P[]; inwards: P[] }[];
}
export interface Scene {
  key: string;
  name: string;
  origin: LngLat;
  /** The lowest first. */
  floors: SceneFloor[];
  vertices: ArrayBuffer;
  indices: Uint32Array;
  /** One picture after the other, a byte a cell of `grid`; the first is empty. */
  masks: Uint8Array;
  grid: Grid;
  signs: Sign[];
  rails: Rail[];
  onward: Rail[];
  /** Where the station stands on the land: places of its tracks and doors there, x, y, metres over level 0; or how high its street is known to be, metres above the sea. */
  tracks: Float32Array;
  doors: Float32Array;
  street: number | null;
  /** The ways of a station whose floors have other numbers on its signs than in its model: the rules tell them apart. */
  survey: StationModel | null;
  /** The level of each platform trains stop at, and where everything else stops. */
  platforms: Record<string, number>;
  others: { mode: string; xy: P; level: number }[];
  /** The numbers (UIC) of the stops whose platforms these are. */
  stops: string[];
}

/** (only its ways and floors: the page has no use for the rest) */
const surveyOf = ({ key, name, origin, bbox, heights, levels, graph }: StationModel): StationModel => ({
  ...{ key, name, origin, bbox, heights, levels, graph },
  ...{
    built: '',
    attribution: [],
    uics: [],
    areas: [],
    tracks: [],
    connectors: [],
    stops: [],
    entrances: [],
    pois: [],
  },
});

/** @returns null: it has no levels to choose from */
export function sceneOf(model: StationModel, solid: StationSolid, cell?: number): Scene | null {
  const some = offered(solid);
  if (!some.length) return null;
  const plan = new Plan(model, solid),
    mesh = levelMesh(plan, some, SCALE, cell);
  if (!mesh || mesh.floors.length !== some.length) return null;
  const on = (p: P): P => [p[0] * SCALE[0], p[1] * SCALE[1]],
    { floors } = mesh,
    grid = floors[0].field.g,
    pictures: Uint8Array[] = [new Uint8Array(grid.width * grid.height)],
    add = (bytes?: Uint8Array) => (bytes ? pictures.push(bytes) - 1 : 0);
  const out = floors.map(
    ({ field, room, near, ...f }, n): SceneFloor => ({
      ...f,
      number: some[n].number,
      tag: signed(some[n].number),
      name: levelName(some[n], model),
      field: add(field.bytes),
      room: add(room?.bytes),
      near: add(near.bytes),
      rings: field.rings(),
    }),
  );
  const masks = new Uint8Array(pictures.length * grid.width * grid.height);
  pictures.forEach((p, n) => masks.set(p, n * grid.width * grid.height));

  const rails = solid.tracks.flatMap((t): Rail[] => {
    if (t.kind === 'tram' || t.line.length < 2) return [];
    // (a track lies up to a metre under its platforms)
    const floor = some.findIndex((l) => l.id === t.level);
    return floor >= 0 && Math.abs(some[floor].z - 0.5 - t.z) < 1.6 ? [{ line: t.line.map(on), up: t.z, floor }] : [];
  });
  const tracks = solid.tracks.flatMap((t) => {
    if (t.kind === 'tram' || t.level < 0) return [];
    return t.line.slice(1).flatMap((b, i) => {
      const a = t.line[i],
        n = Math.max(1, Math.floor(Math.hypot(b[0] - a[0], b[1] - a[1]) / 10));
      return Array.from({ length: n }, (_, k) => {
        const f = (k + 0.5) / n;
        return [...on([a[0] + (b[0] - a[0]) * f, a[1] + (b[1] - a[1]) * f]), t.z];
      }).flat();
    });
  });
  const isPlain = plan.levels.every((l) => l.number === l.id),
    trains = trainStops(model),
    platforms: Record<string, number> = {};
  for (const t of trains) platforms[t.ref] ??= t.level;
  return {
    key: solid.key,
    name: solid.name,
    origin: model.origin,
    floors: out,
    ...{ vertices: mesh.vertices, indices: mesh.indices, masks, grid },
    // (what lies beside it, a square in front of the station, has its name from the map)
    signs: signsOf(model, solid, (l) => some.findIndex((s) => s.id === l))
      .map((s) => ({ ...s, xy: on(s.xy) as XY }))
      .filter((s) => floors[s.floor].field.at(s.xy[0], s.xy[1]) > (s.kind === 'exit' ? -5 : 0)),
    rails,
    onward: leadOut(rails, (f, p) => floors[f].field.holds(p[0], p[1])),
    tracks: Float32Array.from(tracks),
    doors: Float32Array.from(model.entrances.flatMap((e) => [...on(e.xy), z(solid, e.level)])),
    street: solid.street ?? null,
    survey: isPlain ? null : surveyOf(model),
    platforms,
    others: model.stops
      .filter((s) => s.mode !== 'train' || !s.ref)
      .map((s) => ({ mode: s.mode, xy: on(s.xy), level: s.level })),
    stops: [...new Set(model.stops.filter((s) => s.mode === 'train').map((s) => s.uic))],
  };
}
type XY = [number, number];

// Asked on the page

/** The middle of those that lie closest together. */
export function most(some: readonly number[]): number | null {
  const s = [...some].sort((a, b) => a - b),
    half = (s.length + 1) >> 1;
  if (!s.length) return null;
  let i = 0;
  for (let k = 1; k <= s.length - half; k++) if (s[k + half - 1] - s[k] < s[i + half - 1] - s[i]) i = k;
  return s[i + (half >> 1)];
}
/** Metres above the sea of its level 0. The model only knows how far apart its floors are: its tracks over the ground lie on the land, a bed of a hand's breadth under them; without any, its doors to the street do.
 *  @param land its height, metres above the sea; undefined: it has not come yet */
export function seaOf(s: Scene, land: (x: number, y: number) => number | undefined): number | null {
  if (s.street !== null) return s.street;
  const at = (from: Float32Array, less: number) => {
    const out: number[] = [];
    for (let k = 0; k < from.length; k += 3) {
      const h = land(from[k], from[k + 1]);
      if (h) out.push(h - from[k + 2] - less);
    }
    return out;
  };
  const rails = at(s.tracks, 0);
  // (a station under another has land over it: only heights many agree on count)
  return rails.length >= 5 ? most(rails) : most(at(s.doors, 0));
}
/** Which of its floors a level of the model belongs to: the nearest. */
export const floorOf = (s: Pick<Scene, 'floors'>, l: number): number =>
  s.floors.reduce((best, f, n) => (Math.abs(f.id - l) < Math.abs(s.floors[best].id - l) ? n : best), 0);
/** The model's levels of places on a way, whose levels a journey counts as the signs do. null: not known. */
export function levelsAt({ survey }: Pick<Scene, 'survey'>, places: { number: number; at: P }[]): (number | null)[] {
  if (!survey) return places.map((p) => p.number);
  const own = places.map(({ number, at }) => ({ number, xy: [at[0] / SCALE[0], at[1] / SCALE[1]] as XY }));
  return StationRoute.floors(survey, own);
}
/** The level of a platform: "41", "41/42", "7 AB". */
export const platformLevel = (s: Pick<Scene, 'platforms'>, label: string): number | null =>
  s.platforms[label] ?? s.platforms[platformKey(label)] ?? null;
/** The level a ride is boarded or left at. A train's is that of its platform; is that not known, the one its walk has there, or that of all its trains. Any other's is that of the stop nearest to it.
 *  @returns null: a train's that nobody knows */
export function boardingLevel(s: Scene, mode: string | undefined, label: string, p: P, walk: number | null) {
  if (mode === 'train') {
    const all = new Set(Object.values(s.platforms)),
      own = platformLevel(s, label) ?? walk ?? (all.size === 1 ? [...all][0] : null);
    if (own !== null) return own;
  }
  const near = s.others
    .map((o) => ({ ...o, away: Math.hypot(o.xy[0] - p[0], o.xy[1] - p[1]) }))
    .filter((o) => o.away < 60)
    .sort((a, b) => a.away - b.away);
  return (near.find((o) => o.mode === mode) ?? near[0])?.level ?? (mode === 'train' ? null : 0);
}
