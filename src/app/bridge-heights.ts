// Measured bridge deck heights loaded from zoom-12 tiles in bridges/
import { map } from './map.ts';
import { decodeBridges, matchReal, type Bridge, type RealBridge, type RealBridgeFile } from '../bridge-decks.ts';
import { tilesInBox } from '../geo.ts';
import { setBridges } from './vehicle-3d.ts';
const Z = 12, RETRY_MS = 30000, tiles = new Map<string, RealBridge[]>(), status = new Map<string, number>();
let index: Set<string> | null = null, last: Bridge[] = [], around: string[] = [], retry = 0;
function retrySoon(key?: string) {
  if (key) status.set(key, Date.now());
  retry ||= window.setTimeout(() => kick(true), RETRY_MS + 100);
}
function load<T>(key: string, url: string, onOk: (json: T) => void) {
  if (Date.now() - (status.get(key) ?? -Infinity) < RETRY_MS) return status.get(key)! < Infinity ? retrySoon() : undefined;
  status.set(key, Infinity);
  fetch(url, { cache: 'no-cache' }).then((r) => (r.ok ? (r.json() as Promise<T>) : Promise.reject(r.status))).then(onOk, () => retrySoon(key));
}
function apply(k?: string, file?: RealBridgeFile) {
  if (k && file) tiles.set(k, decodeBridges(file));
  const list = [...new Map(around.flatMap((id) => (tiles.get(id) ?? []).map((r) => [r.i, r] as const))).values()];
  for (const b of last) matchReal(b, list);
  if (k) setBridges(last);
  if (k) map.triggerRepaint();
}
function kick(next?: true | { tiles: string[] }) {
  if (next) next === true ? (retry = 0) : (index = new Set(next.tiles));
  if (!last.length) return;
  if (!index) return load<{ tiles: string[] }>('index', 'bridges/index.json', kick);
  for (const k of around) if (index.has(k) && !tiles.has(k)) load<RealBridgeFile>(k, `bridges/${Z}-${k}.json`, (j) => apply(k, j));
}
export function realHeights(bridges: Bridge[], boxes: [number, number, number, number][]) {
  last = bridges;
  around = [...new Set(boxes.flatMap((b) => tilesInBox([b[0] + 1e-9, b[1] + 1e-9, b[2] - 1e-9, b[3] - 1e-9], Z).map((k) => k.replace('/', '-'))))];
  kick();
  apply();
}
