// A station whose levels can be looked at on the map, ready to be drawn: made once from the station's model, in a worker (worker.ts), after the iPhone's LevelScene.swift.
// Everything is in metres round the model's origin as the map measures them, and over the station's level 0.
import { platformKey } from '../../station-identity.ts';
import { LEVEL_NUMBERS, MEASURED, offered, placed, Plan } from './plan.ts';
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
  /** All the levels the model has, and the places one walks on a floor that shares its number. */
  levels: { id: number; z: number; number: number; places?: Float32Array }[];
  /** The level of each platform trains stop at, and where everything else stops. */
  platforms: Record<string, number>;
  others: { mode: string; xy: P; level: number }[];
  /** The numbers (UIC) of the stops whose platforms these are. */
  stops: string[];
}

/** @returns null: it has no levels to choose from */
export function sceneOf(from: StationModel, own: StationSolid, cell?: number): Scene | null {
  const { model, solid } = placed(from, own),
    some = offered(solid);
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
    const off = some.map((l) => Math.abs(l.z - 0.5 - t.z)),
      floor = off.indexOf(Math.min(...off));
    return off[floor] < 1.6 ? [{ line: t.line.map(on), up: t.z, floor }] : [];
  });
  const tracks = solid.tracks.flatMap((t) => {
    if (t.kind === 'tram' || plan.trackLevel(t) < 0) return [];
    return t.line.slice(1).flatMap((b, i) => {
      const a = t.line[i],
        n = Math.max(1, Math.floor(Math.hypot(b[0] - a[0], b[1] - a[1]) / 10));
      return Array.from({ length: n }, (_, k) => {
        const f = (k + 0.5) / n;
        return [...on([a[0] + (b[0] - a[0]) * f, a[1] + (b[1] - a[1]) * f]), t.z];
      }).flat();
    });
  });
  const known = plan.levels.map((l) => {
    const isShared = plan.levels.filter((o) => o.number === l.number).length > 1;
    return {
      ...{ id: l.id, z: l.z, number: l.number },
      ...(isShared && {
        places: Float32Array.from(model.graph.nodes.filter((n) => n[2] === l.id).flatMap((n) => [...on(n)])),
      }),
    };
  });
  const z = (l: number) => known.find((k) => k.id === l)?.z ?? 0,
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
    doors: Float32Array.from(model.entrances.flatMap((e) => [...on(e.xy), z(e.level)])),
    street: MEASURED[solid.key]?.street ?? null,
    levels: known,
    platforms,
    others: model.stops
      .filter((s) => s.mode !== 'train' || !s.ref)
      .map((s) => ({ mode: s.mode, xy: on(s.xy), level: s.level })),
    stops: [...new Set(model.stops.filter((s) => s.mode === 'train').map((s) => s.uic))],
  };
}
export const isNumbered = (key: string) => key in LEVEL_NUMBERS;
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
/** Metres over level 0 of a level of the model, or of a place on the stairs between two. */
export function upOf(s: Pick<Scene, 'levels'>, l: number): number {
  const n = s.levels.findIndex((x) => x.id >= l);
  if (n < 0) return s.levels.at(-1)?.z ?? 0;
  if (!n || s.levels[n].id === l) return s.levels[n].z;
  const [a, b] = [s.levels[n - 1], s.levels[n]];
  return a.z + ((b.z - a.z) * (l - a.id)) / (b.id - a.id);
}
/** Which of its floors a level of the model belongs to: the nearest. */
export const floorOf = (s: Pick<Scene, 'floors'>, l: number): number =>
  s.floors.reduce((best, f, n) => (Math.abs(f.id - l) < Math.abs(s.floors[best].id - l) ? n : best), 0);
/** The model's level for a level of the journey, which counts them as OpenStreetMap does, at a place on the way. */
export function levelAt(s: Pick<Scene, 'levels'>, number: number, p: P): number {
  if (s.levels.every((l) => l.number === l.id)) return number;
  const whole = (n: number): number => {
    const same = s.levels.filter((l) => l.number === n);
    if (same.length < 2) return same[0]?.id ?? n;
    const off = same.map(({ places = new Float32Array() }) => {
      let d = Infinity;
      for (let k = 0; k < places.length; k += 2) d = Math.min(d, Math.hypot(places[k] - p[0], places[k + 1] - p[1]));
      return d;
    });
    return same[off.indexOf(Math.min(...off))]?.id ?? n;
  };
  const [low, up] = [Math.floor(number), Math.ceil(number)],
    a = whole(low);
  return low === up ? a : a + (whole(up) - a) * (number - low);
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
