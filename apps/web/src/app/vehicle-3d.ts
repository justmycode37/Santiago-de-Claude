import * as maplibregl from 'maplibre-gl';
import { overlay as map } from './overlay.ts';
import * as BD from '../bridge-decks.ts';
import { clamp, lerpLL, pointAtKm, segAt } from '../geo.ts';
import { EXAGGERATION } from './terrain.ts';
export const TILTED = 3,
  BRIDGE_ZOOM = 14;
export interface View3D {
  m: ArrayLike<number>;
  ws: number;
  tileZoom: number;
}
type Fn = (s: number) => number;
type Height = (s: number, zs: number | null) => number | null;
type Profile = { at: number; gen: number; drawn: boolean; lifts: { b: BD.Bridge; l: number }[]; height: Height };
type DeckCache = {
  zA: number;
  zB: number;
  real?: Float64Array | null;
  deck: Fn | null;
  floor: Fn;
  at: Float64Array;
  g: Float64Array;
  full: boolean;
  gen: number;
  tz: number;
};
const LL = new maplibregl.LngLat(0, 0);
let terrainTiles = 0,
  bridgeGen = 0,
  railBridges: BD.Bridge[] = [],
  roadBridges: BD.Bridge[] = [];
let drawing = { on: () => false, lift: (_b: BD.Bridge) => 0 };
const profiles = new WeakMap<object, Map<string, Profile>>(),
  decks = new WeakMap<BD.Bridge, DeckCache>();
const memberDecks = new WeakMap<BD.Bridge, { own: Fn; spine: Fn; spineS: Float64Array; deck: Fn }>();
const setLL = (p: LngLat) => Object.assign(LL, { lng: p[0], lat: p[1] });
export function view3D(): View3D | null {
  type Cam = { pixelMatrix3D?: ArrayLike<number>; worldSize?: number; tileZoom?: number };
  const pc =
    map.getPitch() > TILTED && map.terrain
      ? (map as unknown as { _camera?: { projectedCamera?: Cam } })._camera?.projectedCamera
      : null;
  return pc?.pixelMatrix3D && pc.worldSize
    ? { m: pc.pixelMatrix3D, ws: pc.worldSize, tileZoom: pc.tileZoom ?? Math.floor(map.getZoom()) }
    : null;
}
export const groundAt = (view: View3D, p: LngLat): number =>
  map.terrain ? map.terrain.getElevationForLngLat(setLL(p), view.tileZoom) : 0;
export const terrainGen = () => terrainTiles;
export function drawBridgesWith(on: () => boolean, lift: (b: BD.Bridge) => number) {
  drawing = { on, lift };
  map.on('sourcedata', (e) => e.tile && e.source?.type === 'raster-dem' && terrainTiles++);
}
export function setBridges(b: BD.Bridge[]) {
  BD.groupBridges(b);
  [railBridges, roadBridges, bridgeGen] = [
    b.filter((x) => x.cls === 'rail' || x.cls === 'transit'),
    b.filter((x) => x.cls !== 'rail' && x.cls !== 'transit'),
    bridgeGen + 1,
  ];
}
function profileOf(view: View3D, spot: BD.TunnelSpot): Height {
  const runs = profiles.get(spot.pts) ?? profiles.set(spot.pts, new Map()).get(spot.pts)!;
  const key = `${spot.bridge ? 'b' : 't'}${spot.from}:${spot.to}`,
    now = Math.floor(performance.now() / 2000),
    hit = runs.get(key);
  if (
    hit &&
    hit.at === now &&
    hit.gen === bridgeGen &&
    hit.drawn === drawing.on() &&
    hit.lifts.every((x) => drawing.lift(x.b) === x.l)
  )
    return hit.height;
  const { pts, cum, level, from, to, mouthA, mouthB } = spot,
    lifts: Profile['lifts'] = [];
  const save = (height: Height) =>
    runs.set(key, { at: now, gen: bridgeGen, drawn: drawing.on(), lifts, height }).get(key)!.height;
  if (spot.bridge)
    return save(
      BD.bridgeProfile(
        (cum[to] - cum[from]) * 1000,
        mouthA ? groundAt(view, pts[from]) : null,
        mouthB ? groundAt(view, pts[to]) : null,
        mouthA && level[from] === 0,
        mouthB && level[to] === 0,
      ) ?? (() => null),
    );
  const ss: number[] = [],
    zs: (number | null)[] = [],
    k0 = cum[from],
    add = (q: LngLat, s: number, z = groundAt(view, q)) => ss.push(s) && zs.push(z > 0 ? z : null);
  for (let i = from, last = -Infinity; i <= to; i++) {
    const s = (cum[i] - k0) * 1000,
      s0 = i > from ? (cum[i - 1] - k0) * 1000 : s,
      n = i > from ? Math.min(200, Math.floor((s - s0) / 100)) : 0;
    for (let j = 1; j < n; j++) add(lerpLL(pts[i - 1], pts[i], j / n), s0 + ((s - s0) * j) / n);
    if (i === from || i === to || s - last >= 100) add(pts[i], (last = s));
  }
  const deckAt = (i: number) =>
    drawnDeck(
      view,
      pts[i],
      pts[Math.max(0, i - 1)],
      pts[Math.min(pts.length - 1, i + 1)],
      !!spot.road,
      groundAt(view, pts[i]),
      lifts,
    ) ??
    ((b) => (b?.bridge ? profileOf(view, b)((cum[i] - cum[b.from]) * 1000, null) : null))(
      BD.tunnelSpot(pts, cum, level, cum[i], i),
    );
  return save(
    BD.tunnelProfile(
      ss,
      zs,
      mouthA,
      mouthB,
      mouthA && level[from] === 2 ? deckAt(from) : null,
      mouthB && level[to] === 2 ? deckAt(to) : null,
    ),
  );
}
function ownDeck(view: View3D, b: BD.Bridge): Fn | null {
  const n = b.pts.length - 1,
    len = b.along[n],
    zA = groundAt(view, b.pts[0]),
    zB = groundAt(view, b.pts[n]),
    real = b.real,
    d = decks.get(b);
  const k = Math.max(1, Math.ceil(len / 5)),
    at = d?.at ?? Float64Array.from({ length: k + 1 }, (_, i) => (len * i) / k);
  const sample = (g = Float64Array.from(at, (s) => groundAt(view, pointAtKm(b.pts, b.along, s)))) => ({
    g,
    full:
      g.every((v) => v > 0) &&
      at.every((s) => map.terrain?.getDrawnElevationForLngLat(setLL(pointAtKm(b.pts, b.along, s)), true) !== undefined),
  });
  let sg: { g: Float64Array; full: boolean } | undefined;
  if (
    d &&
    d.zA === zA &&
    d.zB === zB &&
    d.real === real &&
    ((d.tz === view.tileZoom && (d.gen === terrainTiles || d.full)) ||
      BD.sameNumbers((sg = sample()).g, Object.assign(d, { gen: terrainTiles, tz: view.tileZoom, full: sg.full }).g))
  )
    return d.deck;
  const oA = real && b.solidA && zA > 0 ? zA - EXAGGERATION * real[0] : 0,
    oB = real && b.solidB && zB > 0 ? zB - EXAGGERATION * real[n] : 0;
  const base = real
    ? (s: number) => EXAGGERATION * BD.interp(b.along, real, s) + oA + (oB - oA) * (len > 0 ? clamp(s / len, 0, 1) : 0)
    : BD.bridgeProfile(len, zA, zB, b.solidA, b.solidB);
  const { g, full } = sg ?? sample(),
    floor = BD.deckFloor(at, g, 0.5),
    deck = base && ((s: number) => Math.max(base(s), floor(s)));
  return decks.set(b, { zA, zB, real, deck, floor, at, g, full, gen: terrainTiles, tz: view.tileZoom }).get(b)!.deck;
}
export function deckOf(view: View3D, b: BD.Bridge): Fn | null {
  const own = ownDeck(view, b),
    spineS = b.spineS,
    spine = own && b.group && b.group.spine !== b && spineS ? ownDeck(view, b.group.spine) : null,
    m = memberDecks.get(b);
  if (!own || !spine || !spineS) return own;
  if (m && m.own === own && m.spine === spine && BD.sameNumbers(m.spineS, spineS)) return m.deck;
  const deck = BD.memberDeck(b.along, spineS, own, spine),
    floor = decks.get(b)!.floor;
  return memberDecks.set(b, { own, spine, spineS, deck: (s) => Math.max(deck(s), floor(s)) }).get(b)!.deck;
}
function drawnDeck(
  view: View3D,
  p: LngLat,
  a: LngLat,
  b: LngLat,
  road: boolean,
  ground: number,
  lifts?: Profile['lifts'],
): number | null {
  const list = drawing.on() ? (road ? roadBridges : railBridges) : [],
    hit = list.length ? BD.nearestBridge(list, p, a, b) : null,
    deck = hit && deckOf(view, hit.bridge);
  if (!deck) return null;
  const z = deck(hit.s),
    l = drawing.lift(hit.bridge);
  if (ground > 0) lifts?.push({ b: hit.bridge, l });
  return ground > 0 ? ground + (z - ground) * l : z;
}
/** How high a way lies where it goes down to a tunnel, or `inside` one behind its front, and how much of that counts (map13-dug.ts, once that is there). `to`: a place further along. */
export let wayDown = (
  _p: LngLat,
  _to: LngLat,
  _inside: boolean,
  _by: { rail: boolean; road: boolean },
): { z: number; share: number } | undefined => undefined;
export const digsWays = (fn: typeof wayDown) => {
  wayDown = fn;
};
export function wayHeight(view: View3D, p: LngLat, spot: BD.TunnelSpot | null | undefined): number {
  const ground = groundAt(view, p),
    i = spot?.bridge ? clamp(segAt(spot.cum, spot.km) - 1, spot.from, spot.to - 1) : 0;
  return !spot
    ? ground
    : ((spot.bridge ? drawnDeck(view, p, spot.pts[i], spot.pts[i + 1], !!spot.road, ground) : null) ??
        profileOf(view, spot)((spot.km - spot.cum[spot.from]) * 1000, ground) ??
        ground);
}
