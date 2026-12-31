// The ski and bike add-ons on the map, as the iPhone's SportMapLayer has them: their places are the small white signs of all places, from near and never one
// over the other; a street of a bike area is there only while the add-on's own sheet is open; and all of it steps back while a journey or a way of its own
// lies over it.
import { ink, type Shape, type Sign } from './shape.ts';
export type SportOver = 'nothing' | 'journey' | 'way';
const PLACES = 13.2,
  NAMED = 14,
  FROM = 10,
  GLYPH: Record<string, string> = {
    restaurant: 'fork',
    cafe: 'cup',
    bar: 'glass',
    pub: 'glass',
    alpine_hut: 'shelter',
    bicycle: 'bike',
    bicycle_rental: 'bike',
    bicycle_repair_station: 'wrench',
  };
/** Whose sign stays where two would lie on each other: what there is one of before what there are many of. */
const FIRST = ['bicycle', 'bicycle_rental', 'bicycle_repair_station', 'alpine_hut', 'restaurant', 'cafe'];
export const placeSign = (kind: string) => ({
  glyph: GLYPH[kind] ?? 'bag',
  order: (FIRST.indexOf(kind) + 1 || FIRST.length + 1) - 1,
});
/** Part of a bike area for getting about only: a street, a farm track. A trail is a path, or has a grade or a name that says so. */
export const isStreet = (t: { k?: string; d?: number; n?: string; r?: string }) =>
  t.d === undefined &&
  !['', 'path', 'bridleway'].includes(t.k ?? '') &&
  !/trail|flow|downhill|pumptrack|bikepark/i.test(t.n || t.r || '');

/** A run or a trail. */
export interface SportWay {
  line: LngLat[];
  name: string;
  /** #rrggbb */
  colour: string;
  /** Hard ones are dashed; those without a grade are thin, and streets thinner still. */
  look: 'plain' | 'hard' | 'thin' | 'street';
}
/** How strong each part is; `open`: its own sheet is. */
export function sportStrength(over: SportOver, open: boolean) {
  const now = over === 'journey' && open ? 'nothing' : over,
    lines = { nothing: 1, journey: 0.35, way: 0.25 }[now],
    signs = now === 'nothing' ? 1 : 0.45,
    names = now === 'nothing';
  return {
    lines,
    streets: open ? 0.5 * lines : 0,
    signs,
    placeNames: now !== 'journey',
    names,
    areas: now === 'way' ? 0 : signs,
  };
}
export type Strength = ReturnType<typeof sportStrength>;
const between = (near: number, far: number): [number, number][] => [
  [10, far],
  [15, near],
];
export const sportInk = (dark: boolean) => (dark ? '#D1D1D6' : '#2C2C2E');
export function sportLines(ways: SportWay[], strong: Strength): Shape[] {
  const looks = {
    street: { width: between(1, 0.5), alpha: strong.streets, order: 0 },
    thin: { width: between(2, 0.6), alpha: 0.8 * strong.lines, order: 0 },
    plain: { width: between(4, 1.2), alpha: strong.lines, order: 1 },
    hard: { width: between(4, 1.2), alpha: strong.lines, order: 2, dash: [2, 1.2], butt: true },
  };
  // (many lines of one look are one shape)
  const kinds = new Map<string, { look: SportWay['look']; colour: string; lines: LngLat[][] }>();
  for (const { look, colour, line } of ways) {
    const key = look + colour,
      kind = kinds.get(key) ?? { look, colour, lines: [] };
    kind.lines.push(line);
    kinds.set(key, kind);
  }
  return [...kinds.values()].flatMap(({ look, colour, lines }): Shape[] => {
    const { alpha, ...how } = looks[look];
    return alpha ? [{ ...how, lines, stroke: ink(colour, alpha), zooms: [FROM, 99] }] : [];
  });
}
export const liftShape = (line: LngLat[], closed: boolean, strong: Strength, dark: boolean, tap: unknown): Shape => ({
  lines: [line],
  stroke: ink(dark ? '#8E8E8E' : '#767676', strong.lines * (closed ? 0.3 : 1)),
  width: between(2, 0.8),
  butt: true,
  lift: closed ? 'closed' : 'open',
  zooms: [FROM, 99],
  order: 3,
  tap,
});
export const lineName = (name: string, along: LngLat[]): Sign => ({ name, along, named: NAMED, zooms: [NAMED, 99] });
export const placeAt = (id: string, at: LngLat, name: string, kind: string, strong: Strength): Sign => ({
  ...placeSign(kind),
  id,
  at,
  name: strong.placeNames ? name : '',
  named: NAMED,
  zooms: [PLACES, 99],
  alpha: strong.signs,
});
/** A leg of a way across the area: `kind` of the leg, or that it is another way than the one chosen. */
export function routeShapes(line: LngLat[], kind: string, colour: string, dark: boolean, other?: unknown): Shape[] {
  const at = { lines: [line] };
  if (other !== undefined)
    return [{ ...at, stroke: ink(dark ? '#8e8e93' : '#9a9aa0', 0.8), width: between(8, 4), order: 4, tap: other }];
  return [
    { ...at, stroke: ink(dark ? '#0B0D10' : '#FFFFFF'), width: between(10, 5.5), order: 5 },
    kind === 'lift'
      ? { ...at, stroke: ink(sportInk(dark)), width: between(5, 2.5), order: 6, dash: [1.5, 1], butt: true }
      : { ...at, stroke: ink(kind === 'walk' ? '#8e8e93' : colour), width: between(5, 2.5), order: 6 },
  ];
}
export const routeEnd = (dot: LngLat, dark: boolean): Shape => ({
  dot,
  radius: [
    [10, 5],
    [16, 8],
  ],
  fill: ink(dark ? '#F2F3F5' : '#14161A'),
  stroke: ink(dark ? '#1c1c1e' : '#ffffff'),
  width: 2.5,
  order: 7,
});
/** From afar an area is one sign with its name: the larger ones first, and none nearer than `gap` points to another (SportAreas.signs). In steps of half a zoom, or they would come and go all the time. */
export function areaSigns13<A extends { id: string; b: readonly [number, number, number, number] }>(
  areas: readonly A[],
  zoom: number,
  gap = 58,
): { area: A; at: [number, number] }[] {
  const points = 512 * 2 ** (Math.floor(zoom * 2) / 2),
    taken: [number, number][] = [],
    y = (lat: number) => 0.5 - Math.log(Math.tan(Math.PI / 4 + (lat * Math.PI) / 360)) / (2 * Math.PI);
  const size = ({ b }: A) => (b[2] - b[0]) * Math.cos((((b[1] + b[3]) / 2) * Math.PI) / 180) * (b[3] - b[1]);
  return [...areas]
    .sort((a, b) => size(b) - size(a) || (a.id < b.id ? -1 : 1))
    .flatMap((area) => {
      const at: [number, number] = [(area.b[0] + area.b[2]) / 2, (area.b[1] + area.b[3]) / 2],
        p: [number, number] = [(at[0] / 360) * points, y(at[1]) * points];
      return taken.some((t) => Math.hypot(t[0] - p[0], t[1] - p[1]) < gap) ? [] : (taken.push(p), [{ area, at }]);
    });
}
export const AREAS13: { from: number; to: number } = { from: 8.5, to: 12.5 };
/** Down a slope, bent forward, a pole behind. */
export const SKIER =
  '<path d="M2.5 15.5L20.5 21.8M12.4 9L8 11.4L12.6 14.2L10.6 18.2M12.4 9L15.4 11.6L19 11.6M8 11.4L3.4 9.6"/><circle cx="14.8" cy="4.2" r="1.6"/>';
