import { liftInput, solveRoutes, sportRule } from '../sport-routing.ts';
import {
  askedAt,
  beside,
  cosLat,
  distM,
  downAt,
  inBox,
  JOIN_M,
  lengthM,
  REACH_M,
  RIDE_DOWN,
  SKI_DIFFICULTIES,
  sortAreas,
  swissParts,
  valleyStop,
  viaOnLifts,
  type Box,
  type LngLat,
  type SkiArea,
  type SkiDifficulty,
  type SkiLift,
  type SkiPiste,
  type SkiPlace,
} from '../sport-core.ts';
export {
  askedAt,
  beside,
  distM,
  downAt,
  inBox,
  JOIN_M,
  lengthM,
  REACH_M,
  RIDE_DOWN,
  sortAreas,
  valleyStop,
  viaOnLifts,
  SKI_DIFFICULTIES as DIFFICULTIES,
  type Box,
  type LngLat,
  type SkiArea,
  type SkiDifficulty as Difficulty,
  type SkiLift as Lift,
  type SkiPiste as Piste,
  type SkiPlace as Place,
};
export interface Prefs {
  kmh: number;
  max: SkiDifficulty;
  waits?: number[];
  skisDown?: boolean;
}
export interface Leg {
  kind: 'piste' | 'lift' | 'walk';
  name: string;
  what?: string;
  m: number;
  s: number;
  c: LngLat[];
}
export interface Route {
  s: number;
  m: number;
  legs: Leg[];
  hardest: SkiDifficulty;
}
export interface PisteMap {
  url: string;
  w: number;
  h: number;
  p: [number, number, number, number][];
}
export interface MapLink {
  url: string;
}
export type AreaMaps = PisteMap | MapLink | (PisteMap | MapLink)[];
export interface RadarResort {
  id: string;
  country: string;
  name: string;
  location: { lat: number; lon: number };
  linked_area?: string | null;
}
export interface RadarLift {
  name: string;
  type: string;
  status: string;
  capacity_per_hour?: number | null;
}
export const DEFAULT_PREFS: Prefs = { kmh: 25, max: 'advanced' };
const diffOf = (p: SkiPiste): SkiDifficulty => p.d || (p.w ? 'easy' : 'intermediate');
export const takes = (p: SkiPiste, max: SkiDifficulty) =>
  SKI_DIFFICULTIES.indexOf(diffOf(p)) <= SKI_DIFFICULTIES.indexOf(max);
export const STALE_MS = 12 * 3_600_000,
  RADAR_TTL = 3_600_000,
  RETRY_MS = 5 * 60_000;
/** When a resort's report is from: `updated_at`, else (Davos, Engelberg: null) when LiftRadar read it (`own` false: not the resort's time). */
export const reportTime = (d: { updated_at?: unknown; fetched_at?: unknown }) => ({
  at: (d.updated_at ?? d.fetched_at) as string,
  own: d.updated_at != null,
});
export const isFresh = (updated: unknown, now = Date.now()) =>
  typeof updated === 'string' && now - Date.parse(updated) < STALE_MS;
export const keepUntil = (now: number, updated: string[] | null) =>
  updated ? Math.min(now + RADAR_TTL, ...updated.map((u) => Date.parse(u) + STALE_MS)) : now + RETRY_MS;
/** Said in its name in OpenStreetMap ("Reusch - Oldenegg - Hors-service"): never ridden, and no station to go to. */
export const outOfService = (l: SkiLift) =>
  /hors[ -]service|au(ss|ß)er betrieb|stillgelegt|ehemalig|fuori servizio|dismess[ao]/i.test(l.n || '');
function input(area: SkiArea, prefs: Prefs) {
  return {
    kmh: prefs.kmh,
    limit: SKI_DIFFICULTIES.indexOf(prefs.max),
    noLiftDown: !!prefs.skisDown,
    lifts: area.lifts.map((l, i) => ({
      ...liftInput(l),
      wait: prefs.waits?.[i],
      closed: prefs.waits?.[i] === Infinity || outOfService(l),
    })),
    ways: area.pistes.map((p) => ({
      name: p.n || p.r || '',
      path: p.c,
      grade: p.d && SKI_DIFFICULTIES.indexOf(p.d),
      difficulty: SKI_DIFFICULTIES.indexOf(diffOf(p)),
      twoWay: !!p.w,
    })),
  };
}
function routes(area: SkiArea, from: LngLat, to: LngLat, prefs: Prefs, options: boolean) {
  return solveRoutes<Route>(options, { ...input(area, prefs), from, to }, (r) => ({
    s: r.s,
    m: r.m,
    hardest: SKI_DIFFICULTIES[r.hardest],
    legs: r.legs.map(({ f, m, s, c }): Leg => {
      if (f == null) return { kind: 'walk', name: '', m, s, c };
      const l = area.lifts[f];
      if (l) return { kind: 'lift', name: l.n || '', what: l.k, m, s, c };
      const p = area.pistes[f - area.lifts.length];
      return { kind: 'piste', name: p.n || p.r || '', what: p.d, m, s, c };
    }),
  }));
}
export const skiRoute = (area: SkiArea, from: LngLat, to: LngLat, prefs: Prefs): Route | null =>
  routes(area, from, to, prefs, false)[0] ?? null;
export const skiRouteOptions = (
  area: SkiArea,
  from: LngLat,
  to: LngLat,
  kmh: number,
  waits?: number[],
  skisDown?: boolean,
): Route[] => routes(area, from, to, { kmh, max: 'freeride', waits, skisDown }, true);

export function skiTimes(area: SkiArea, starts: LngLat[], to: LngLat, prefs: Prefs): number[] {
  return sportRule<(number | null)[]>('times', { ...input(area, prefs), starts, to }).map((s) => s ?? Infinity);
}
export function skiReach(area: SkiArea, starts: LngLat[], prefs: Prefs) {
  return sportRule<{ km: number; lifts: number[]; downKm: number }[]>('reach', { ...input(area, prefs), starts });
}
export const areasAt = <A extends { id: string; b: Box }>(
  list: A[],
  loaded: Map<string, SkiArea>,
  p: LngLat,
  m = 0,
): A[] =>
  ((k) =>
    sortAreas(list, p, m, (a) =>
      ((d) =>
        Math.min(
          Infinity,
          ...(d ? [...d.lifts, ...d.pistes] : []).flatMap((w) =>
            w.c.map((c) => ((c[0] - p[0]) * k) ** 2 + (c[1] - p[1]) ** 2),
          ),
        ))(loaded.get(a.id)),
    ))(cosLat(p[1]));
export function skiStations(area: SkiArea, to: LngLat, prefs: Prefs, n = 3): { ll: LngLat; s: number }[] {
  const tops = area.lifts
    .filter((l, f) => RIDE_DOWN.has(l.k) && l.c.length > 1 && prefs.waits?.[f] !== Infinity)
    .map((l) => l.c.at(-1)!);
  return sportRule<{ i: number; s: number }[]>('skiStations', { ...input(area, prefs), starts: tops, to })
    .slice(0, Math.max(0, n))
    .map(({ i, s }) => ({ ll: tops[i], s }));
}
export function mapPixel(m: PisteMap, p: LngLat): [number, number] {
  const pts = m.p,
    n = pts.length,
    N = n + 3,
    [lon0, lat0] = pts[0],
    k = cosLat(lat0);
  const basis = (lon: number, lat: number) =>
    ((u, v) => [...pts.map((q) => Math.hypot(u - (q[0] - lon0) * k, v - (q[1] - lat0))), 1, u, v])(
      (lon - lon0) * k,
      lat - lat0,
    );
  const a = pts.map(([lon, lat, x, y]) => [...basis(lon, lat), x, y]);
  for (let j = n; j < N; j++) a.push([...pts.map((_, i) => a[i][j]), 0, 0, 0, 0, 0]);
  for (let c = 0; c < N; c++) {
    let r = c;
    for (let i = c + 1; i < N; i++) if (Math.abs(a[i][c]) > Math.abs(a[r][c])) r = i;
    [a[c], a[r]] = [a[r], a[c]];
    if (!(Math.abs(a[c][c]) > 1e-10)) return [NaN, NaN];
    for (let i = 0; i < N; i++)
      if (i !== c) for (let f = a[i][c] / a[c][c], j = c; j < N + 2; j++) a[i][j] -= f * a[c][j];
  }
  const b = basis(p[0], p[1]);
  return [0, 1].map((col) => b.reduce((s, v, i) => s + (v * a[i][N + col]) / a[i][i], 0)) as [number, number];
}
export function onMap(m: PisteMap, p: LngLat): [number, number] | null {
  const k = cosLat(p[1]);
  if (!m.p.some((q) => Math.hypot((q[0] - p[0]) * k, q[1] - p[1]) <= 1.5 / 111.195)) return null;
  const [x, y] = mapPixel(m, p);
  return x >= 0 && x <= m.w && y >= 0 && y <= m.h ? [x, y] : null;
}
export function pickMap(
  maps: Record<string, AreaMaps>,
  ids: string[],
  p: LngLat,
): { id: string; m: PisteMap | MapLink } | null {
  if (!maps[ids[0]]) return null; // a practice lift (Bünda) is not on the big neighbour's painting
  let first: { id: string; m: PisteMap | MapLink } | null = null,
    best: { id: string; m: PisteMap | MapLink } | null = null,
    bd = Infinity;
  const k = cosLat(p[1]);
  for (const id of ids)
    if (!best)
      for (const m of [maps[id] ?? []].flat()) {
        if (id === ids[0]) first ??= { id, m };
        if (!('p' in m) || !onMap(m, p)) continue;
        const d = Math.min(...m.p.map((q) => ((q[0] - p[0]) * k) ** 2 + (q[1] - p[1]) ** 2));
        if (d < bd) [bd, best] = [d, { id, m }];
      }
  return best ?? first;
}
export function resortsFor(areaId: string, box: Box, resorts: RadarResort[]) {
  const dLat = 2000 / 111_195,
    dLon = dLat / cosLat((box[1] + box[3]) / 2);
  return resorts.filter(
    ({ linked_area, country, location: { lat, lon } }) =>
      linked_area === areaId ||
      (country === 'ch' &&
        lon >= box[0] - dLon &&
        lon <= box[2] + dLon &&
        lat >= box[1] - dLat &&
        lat <= box[3] + dLat),
  );
}
const GENERIC = new Set(
  (
    'bahn lift skilift sessellift sesselbahn gondelbahn gondel seilbahn luftseilbahn pendelbahn standseilbahn kabinenbahn ' +
    'funicular funi chairlift chair gondola cable car telesiege telecabine teleski telepherique tbar t bar de du la le les des d l und the'
  ).split(' '),
);
const KINDS: Record<string, string[]> = {
  chairlift: ['chair_lift'],
  drag_lift: ['drag_lift', 't-bar', 'j-bar', 'platter', 'rope_tow'],
  gondola: ['gondola', 'mixed_lift'],
  cable_car: ['cable_car'],
  funicular: ['funicular'],
};
const CLASS: Record<string, string> = {
  drag_lift: 'drag',
  't-bar': 'drag',
  'j-bar': 'drag',
  platter: 'drag',
  rope_tow: 'drag',
  magic_carpet: 'carpet',
  carpet: 'carpet',
  chair_lift: 'air',
  chairlift: 'air',
  gondola: 'air',
  mixed_lift: 'air',
  cable_car: 'air',
  funicular: 'rail',
};
const ROMAN: Record<string, string> = { i: '1', ii: '2', iii: '3', iv: '4' };
const words = (name: string) =>
  new Set(
    name
      .toLowerCase()
      .normalize('NFKD')
      .replace(/[\u0300-\u036f]/g, '')
      .replace(/^[^•]{1,5}•/, '')
      .split(/[^a-z0-9]+/)
      .filter((w) => w && !GENERIC.has(w))
      .map((w) => (/^\d+$/.test(w) ? String(+w) : (ROMAN[w] ?? w))),
  );
const numbers = (ws: Set<string>) =>
  [...ws]
    .filter((w) => /^\d+$/.test(w))
    .sort()
    .join();
/** The share of words two names have in common (Dice). */
const alike = (a: Set<string>, b: Set<string>) => (2 * [...a].filter((x) => b.has(x)).length) / (a.size + b.size);
export function matchLifts(ours: SkiLift[], theirs: RadarLift[]): number[] {
  const tw = theirs.map((t) => words(t.name)),
    pairs: { i: number; j: number; key: number[] }[] = [];
  ours.forEach((o, i) => {
    if (!o.n || o.j) return;
    const ow = words(o.n),
      on = numbers(ow);
    tw.forEach((w, j) => {
      const tn = numbers(w);
      if (on && tn && on !== tn) return;
      const both = [...ow].filter((x) => w.has(x)).length,
        dice = alike(ow, w);
      const kind = +!!KINDS[theirs[j].type]?.includes(o.k),
        a = CLASS[o.k],
        b = CLASS[theirs[j].type];
      if (dice >= 0.6 && !(a && b && a !== b))
        pairs.push({ i, j, key: [both / Math.min(ow.size, w.size), kind, dice] });
    });
  });
  pairs.sort((a, b) => b.key[0] - a.key[0] || b.key[1] - a.key[1] || b.key[2] - a.key[2]);
  const out = ours.map(() => -1),
    used = new Set<number>();
  for (const { i, j } of pairs) if (out[i] < 0 && !used.has(j)) used.add((out[i] = j));
  // "Zermatt - Furi (Matterhorn-Express)": our Matterhorn Express 1, which stands beside our cable car Zermatt - Furi (2 to 4 go on from there).
  theirs.forEach((t, j) => {
    const [, ends, own] = used.has(j) ? [] : (/^(.+?)\s*\(([^)]+)\)/.exec(t.name) ?? []);
    if (!own) return;
    const route = words(ends),
      brand = words(own),
      no = numbers(brand);
    const i = ours.findIndex(
      (o, k) =>
        out[k] < 0 &&
        o.n &&
        !o.j &&
        KINDS[t.type]?.includes(o.k) &&
        alike(words(o.n), brand) >= 0.6 &&
        (!no || no === numbers(words(o.n))) &&
        ours.some(
          (q) =>
            q !== o &&
            q.n &&
            alike(words(q.n), route) === 1 &&
            [0, -1].every((e) => distM(q.c.at(e)!, o.c.at(e)!) <= REACH_M),
        ),
    );
    if (i >= 0) used.add((out[i] = j));
  });
  for (let again = true; again; ) {
    again = false;
    ours.forEach((o, i) => {
      const from =
        o.j && out[i] < 0
          ? ours.findIndex((q) => q.n === o.n && q.k === o.k && q.c.at(-1)!.join() === o.c[0].join())
          : -1;
      if (from >= 0 && out[from] >= 0) [out[i], again] = [out[from], true];
    });
  }
  return out;
}
export function estimateWaits(kinds: string[], when: Date): number[] {
  const { hour, minute, month, day, weekday } = swissParts(when.getTime());
  return sportRule<number[]>('waits', { kinds, hour, minute, month, day, weekend: weekday === 0 || weekday === 6 });
}
export const estimateWait = (kind: string, when: Date) => estimateWaits([kind], when)[0];
/** The wait a route counts: the estimate, else (outside the opening hours) the usual 2 minutes, not none, which would favour lifts at night. */
export const waitS = (kind: string, when: Date) => (estimateWait(kind, when) || 2) * 60;
