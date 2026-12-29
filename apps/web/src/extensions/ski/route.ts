import {
  addWalkJoins,
  askedAt,
  beside,
  buildLegs,
  cosLat,
  dedupPoints,
  dijkstra,
  distM,
  downAt,
  inBox,
  JOIN_M,
  lengthM,
  liftRide,
  makeVertices,
  mergeLegs,
  pickRouteOptions,
  REACH_M,
  RIDE_DOWN,
  SKI_DIFFICULTIES,
  SKI_PACE,
  sortAreas,
  spatialGrid,
  STATION_M,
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
  dijkstra,
  distM,
  downAt,
  inBox,
  JOIN_M,
  lengthM,
  mergeLegs,
  REACH_M,
  RIDE_DOWN,
  sortAreas,
  spatialGrid,
  valleyStop,
  viaOnLifts,
  SKI_DIFFICULTIES as DIFFICULTIES,
  SKI_PACE as PACE,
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
interface Edge {
  to: number;
  s: number;
  m: number;
  f: number;
  c: LngLat[];
}
function graph(area: SkiArea, to: LngLat, prefs: Prefs) {
  const { pts, owner, vertex } = makeVertices(),
    out: Edge[][] = [],
    nl = area.lifts.length;
  const vtx = (p: LngLat, f: number) => ((i) => ((out[i] ||= []), i))(vertex(p, f));
  const goneOn = new Set(area.lifts.filter((l) => l.j).map((l) => [l.n, l.k, l.c[0]].join()));
  area.lifts.forEach((l, f) => {
    const wait = prefs.waits?.[f] ?? 120;
    if (l.c.length < 2 || wait === Infinity || outOfService(l)) return;
    const a = vtx(l.c[0], f),
      b = vtx(l.c.at(-1)!, f),
      m = lengthM(l.c),
      ride = liftRide(l, m);
    out[a].push({ to: b, s: ride + (l.j ? 0 : wait), m, f, c: l.c });
    if (RIDE_DOWN.has(l.k) && !prefs.skisDown)
      out[b].push({
        to: a,
        s: ride + (goneOn.has([l.n, l.k, l.c.at(-1)].join()) ? 0 : wait),
        m,
        f,
        c: [...l.c].reverse(),
      });
  });
  area.pistes.forEach((p, j) => {
    if (!takes(p, prefs.max)) return;
    const f = nl + j,
      ms = (prefs.kmh / 3.6) * SKI_PACE[diffOf(p)];
    for (let i = 1; i < p.c.length; i++) {
      const a = vtx(p.c[i - 1], f),
        b = vtx(p.c[i], f),
        m = distM(p.c[i - 1], p.c[i]);
      out[a].push({ to: b, s: m / ms, m, f, c: [p.c[i - 1], p.c[i]] });
      if (p.w) out[b].push({ to: a, s: m / ms, m, f, c: [p.c[i], p.c[i - 1]] });
    }
  });
  const n = pts.length,
    S = n,
    T = n + 1,
    FOOT = n + 2;
  const within = addWalkJoins(pts, owner, out, n, FOOT, (i, toV, m) => ({
    to: toV,
    s: m,
    m,
    f: -1,
    c: [pts[i], pts[toV - FOOT]],
  }));
  out.push([], []);
  within(to, REACH_M, (i, m) => out[i].push({ to: T, s: m, m, f: -1, c: [pts[i], to] }));
  for (let i = 0; i < n; i++) out.push(out[i].filter((e) => e.f >= 0 || e.to === T));
  return { pts, out, nl, S, T, within };
}
export function skiRoute(area: SkiArea, from: LngLat, to: LngLat, prefs: Prefs): Route | null {
  const { pts, out, nl, S, T, within } = graph(area, to, prefs),
    direct = distM(from, to);
  within(from, REACH_M, (i, m) => out[S].push({ to: i, s: m, m, f: -1, c: [from, pts[i]] }));
  if (direct <= REACH_M) out[S].push({ to: T, s: direct, m: direct, f: -1, c: [from, to] });
  if (!out[S].length) return null;
  const { best, via } = dijkstra(out, S, T);
  if (best[T] === Infinity) return null;
  let hardest: SkiDifficulty = 'easy';
  const legs = buildLegs<Edge, Leg>(via, S, T, (e) => {
    if (e.f < 0) return { kind: 'walk', name: '', m: e.m, s: e.s, c: [...e.c] };
    if (e.f < nl)
      return { kind: 'lift', name: area.lifts[e.f].n || '', what: area.lifts[e.f].k, m: e.m, s: e.s, c: [...e.c] };
    const p = area.pistes[e.f - nl],
      d = diffOf(p);
    if (SKI_DIFFICULTIES.indexOf(d) > SKI_DIFFICULTIES.indexOf(hardest)) hardest = d;
    return { kind: 'piste', name: p.n || p.r || '', what: p.d, m: e.m, s: e.s, c: [...e.c] };
  });
  return { s: best[T], m: legs.reduce((a, l) => a + l.m, 0), legs, hardest };
}
export const skiRouteOptions = (
  area: SkiArea,
  from: LngLat,
  to: LngLat,
  kmh: number,
  waits?: number[],
  skisDown?: boolean,
): Route[] =>
  pickRouteOptions(
    ['easy', 'intermediate', 'advanced', 'expert', 'freeride'] as SkiDifficulty[],
    (max) => skiRoute(area, from, to, { kmh, max, waits, skisDown }),
    (a, b) => a !== b,
  );
export function skiTimes(area: SkiArea, froms: LngLat[], to: LngLat, prefs: Prefs): number[] {
  const { out, T, within } = graph(area, to, prefs),
    back: Edge[][] = out.map(() => []);
  out.forEach((es, v) => es.forEach((e) => back[e.to].push({ ...e, to: v })));
  const { best } = dijkstra(back, T);
  return froms.map((from) => {
    let s = distM(from, to) <= REACH_M ? distM(from, to) : Infinity;
    within(from, REACH_M, (i, m) => {
      s = Math.min(s, m + best[i]);
    });
    return s;
  });
}
/** How much of the area each start gets to on skis and lifts: its runs in km, its lifts, and the km skied from there with no lift (a valley: about none). */
export function skiReach(
  area: SkiArea,
  froms: LngLat[],
  prefs: Prefs,
): { km: number; lifts: number[]; downKm: number }[] {
  const { pts, out, nl, S, within } = graph(area, area.b.slice(0, 2) as LngLat, prefs),
    n = pts.length,
    FOOT = n + 2;
  // At the top of a gondola or cable car, the next lift can be a short walk through the village away (Unterterzen, Weglosen, Betten).
  for (const l of area.lifts)
    if (RIDE_DOWN.has(l.k) && l.c.length > 1) {
      const top = l.c.at(-1)!;
      within(top, 1, (i) =>
        within(top, REACH_M, (j, m) => out[i].push({ to: FOOT + j, s: m, m, f: -1, c: [pts[i], pts[j]] })),
      );
    }
  const reached = (allow?: (e: Edge) => boolean) =>
    ((best) => {
      const lifts = new Set<number>();
      let m = 0;
      for (let v = 0; v < n; v++)
        if (Math.min(best[v], best[FOOT + v]) < Infinity)
          for (const e of out[v])
            if (e.f >= nl) m += e.m;
            else if (e.f >= 0) lifts.add(e.f);
      return { km: m / 1000, lifts: [...lifts] };
    })(dijkstra(out, S, -1, allow).best);
  return froms.map((from) => {
    out[S] = [];
    within(from, STATION_M, (i, m) => out[S].push({ to: i, s: m, m, f: -1, c: [from, pts[i]] }));
    return { ...reached(), downKm: reached((e) => e.f < 0 || e.f >= nl).km };
  });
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
  return dedupPoints(
    skiTimes(area, tops, to, prefs)
      .map((s, i) => ({ ll: tops[i], s }))
      .filter((x) => x.s < Infinity)
      .sort((a, b) => a.s - b.s),
    (x) => x.ll,
    n,
  );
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
const PEAK_MIN: Record<string, number> = {
  cable_car: 12,
  gondola: 10,
  mixed_lift: 10,
  funicular: 10,
  chair_lift: 7,
  drag_lift: 4,
  't-bar': 4,
  'j-bar': 4,
  platter: 4,
  rope_tow: 1,
  magic_carpet: 1,
};
const DAY: [number, number][] = [
  [8.25, 0.3],
  [9, 0.9],
  [10, 1],
  [10.5, 0.8],
  [11.5, 0.4],
  [12.5, 0.2],
  [13.5, 0.5],
  [14, 0.55],
  [15, 0.3],
  [16.5, 0.1],
];
export function estimateWait(kind: string, when: Date): number {
  const { hour, minute, month, day, weekday } = swissParts(when.getTime()),
    h = hour + minute / 60;
  if (h < DAY[0][0] || h > DAY.at(-1)![0]) return 0;
  const k = DAY.findIndex(([t]) => t >= h),
    [t1, f1] = DAY[k],
    [t0, f0] = DAY[Math.max(0, k - 1)];
  const share = t1 === t0 ? f1 : f0 + ((f1 - f0) * (h - t0)) / (t1 - t0);
  const peak = month === 2 || (month === 12 && day >= 24) || (month === 1 && day <= 6);
  const m = (PEAK_MIN[kind] ?? 5) * share * (weekday === 0 || weekday === 6 ? 1.6 : 1) * (peak ? 1.4 : 1);
  return Math.min(25, Math.max(1, Math.round(m)));
}
/** The wait a route counts: the estimate, else (outside the opening hours) the usual 2 minutes, not none, which would favour lifts at night. */
export const waitS = (kind: string, when: Date) => (estimateWait(kind, when) || 2) * 60;
