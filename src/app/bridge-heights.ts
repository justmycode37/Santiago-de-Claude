// ---------- The real deck heights of the base map's bridges (bridges/, docs/map-terrain.md) ----------
// bridges/ has every bridge's deck, measured (swissTLM3D), in web-Mercator tiles of zoom 12 (bridges/index.json lists
// those that have a file). As bridge-3d.ts collects the base map's bridges, the tiles around them are loaded (each
// once, kept), and each bridge is matched to the real ones (bridge-decks.ts matchReal); when a tile comes in, they are
// matched again and the map drawn again. vehicle-3d.ts deckOf draws a matched bridge at its real heights.
import { map } from './map.ts';
import { decodeBridges, matchReal, type Bridge, type RealBridge, type RealBridgeFile } from '../bridge-decks.ts';
import { tilesInBox } from '../geo.ts';
import { setBridges } from './vehicle-3d.ts';

const Z = 12, RETRY_MS = 30000;
type Box = [number, number, number, number];
let index: Set<string> | null = null;
const tiles = new Map<string, RealBridge[]>(), loading = new Set<string>(), failed = new Map<string, number>();
/** The bridges last given, and the tiles around them. */
let last: Bridge[] = [], around: string[] = [], retry = 0;

const retryLater = (key: string) => (Date.now() - (failed.get(key) ?? -Infinity) < RETRY_MS);
function load(key: string, url: string, got: (json: unknown) => void) {
  if (loading.has(key) || retryLater(key)) return;
  loading.add(key);
  fetch(url, { cache: 'no-cache' }).then((res) => {
    if (!res.ok) throw new Error(`HTTP ${res.status}`);
    return res.json();
  }).then((json) => { got(json); failed.delete(key); }).catch(() => {
    failed.set(key, Date.now());
    retrySoon();
  })
    .finally(() => loading.delete(key));
}
/** One timer for all that failed; asked again only while the bridges still need them (kick()), and again while one
 *  that failed after the timer was set is still waiting. */
function retrySoon() {
  if (!retry) retry = window.setTimeout(() => {
    retry = 0;
    kick();
    if (last.length && [...failed.keys()].some((k) => !loading.has(k) && (k === 'index' || around.includes(k)))) retrySoon();
  }, RETRY_MS + 100);
}

/** Matches each bridge to the real ones of the tiles loaded, and asks for the tiles of `boxes` (the base map's tiles
 *  the bridges are from) not yet there. */
export function realHeights(bridges: Bridge[], boxes: Box[]) {
  last = bridges;
  // (each box a hair smaller: its edges lie on zoom-12 tiles' edges, and would take in the tiles beyond)
  const in1 = (b: Box): Box => [b[0] + 1e-9, b[1] + 1e-9, b[2] - 1e-9, b[3] - 1e-9];
  around = [...new Set(boxes.flatMap((b) => tilesInBox(in1(b), Z).map((k) => k.replace('/', '-'))))];
  kick();
  match();
}
/** Asks for what is not there yet (again after a failure, without waiting for the map to move). */
function kick() {
  if (!last.length) return;
  if (index) fetchTiles();
  else load('index', 'bridges/index.json', (json) => { index = new Set((json as { tiles: string[] }).tiles); fetchTiles(); });
}
function fetchTiles() {
  for (const k of around) if (index!.has(k) && !tiles.has(k)) load(k, `bridges/${Z}-${k}.json`, (json) => {
    tiles.set(k, decodeBridges(json as RealBridgeFile));
    match();
    setBridges(last); // (their decks changed: what was made from them is made again)
    map.triggerRepaint();
  });
}
function match() {
  const reals = new Map<number, RealBridge>();
  for (const k of around) for (const r of tiles.get(k) ?? []) reals.set(r.i, r);
  const list = [...reals.values()];
  for (const b of last) matchReal(b, list);
}
