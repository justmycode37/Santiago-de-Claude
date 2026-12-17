// Measured bridge deck heights loaded from zoom-12 tiles in bridges/
import { map } from './map.ts';
import { decodeBridges, matchReal, type Bridge, type RealBridge, type RealBridgeFile } from '../bridge-decks.ts';
import { tilesInBox } from '../geo.ts';
import { setBridges } from './vehicle-3d.ts';

const Z = 12, RETRY_MS = 30000;
type Box = [number, number, number, number];
let index: Set<string> | null = null, last: Bridge[] = [], around: string[] = [], retry = 0;
const tiles = new Map<string, RealBridge[]>(), loading = new Set<string>(), failed = new Map<string, number>();

const retrySoon = () => { if (!retry) retry = window.setTimeout(() => { retry = 0; kick(); }, RETRY_MS + 100); };

function load(key: string, url: string, got: (json: unknown) => void) {
  if (loading.has(key)) return;
  if (Date.now() - (failed.get(key) ?? -Infinity) < RETRY_MS) { retrySoon(); return; }
  loading.add(key);
  fetch(url, { cache: 'no-cache' })
    .then((res) => { if (!res.ok) throw new Error(`HTTP ${res.status}`); return res.json(); })
    .then((json) => { got(json); failed.delete(key); })
    .catch(() => { failed.set(key, Date.now()); retrySoon(); })
    .finally(() => loading.delete(key));
}

function match() {
  const reals = new Map<number, RealBridge>();
  for (const k of around) for (const r of tiles.get(k) ?? []) reals.set(r.i, r);
  const list = [...reals.values()];
  for (const b of last) matchReal(b, list);
}

function kick() {
  if (!last.length) return;
  if (!index) { load('index', 'bridges/index.json', (json) => { index = new Set((json as { tiles: string[] }).tiles); kick(); }); return; }
  for (const k of around) {
    if (!index.has(k) || tiles.has(k)) continue;
    load(k, `bridges/${Z}-${k}.json`, (json) => {
      tiles.set(k, decodeBridges(json as RealBridgeFile));
      match();
      setBridges(last);
      map.triggerRepaint();
    });
  }
}

export function realHeights(bridges: Bridge[], boxes: Box[]) {
  last = bridges;
  around = [...new Set(boxes.flatMap((b) => tilesInBox([b[0] + 1e-9, b[1] + 1e-9, b[2] - 1e-9, b[3] - 1e-9], Z).map((k) => k.replace('/', '-'))))];
  kick();
  match();
}
