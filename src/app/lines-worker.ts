import { tileLines } from '../vector-lines.ts';
import { DrawnLines, layRoad, railTunnels, RAIL_CLASSES, ROAD_CLASSES } from '../live-lines.ts';
import { HOP_PRECISION, decodePath } from '../polyline.ts';

export type LinesAsk =
  | { type: 'tiles'; url: string; tiles: string[]; gen: number }
  | { type: 'reset' }
  | { type: 'lay'; kind: 'road' | 'rail'; path: string; gen: number };
export type LinesAnswer =
  | { type: 'tiles'; done: string[]; failed: string[]; gen: number }
  | { type: 'laid'; kind: 'road' | 'rail'; path: string; pts: Float64Array | null; cum: Float64Array; tunnel: Uint8Array | null; complete: boolean; gen: number };

const CLASSES = new Set([...ROAD_CLASSES, ...RAIL_CLASSES]);
let roads = new DrawnLines(), rails = new DrawnLines();
const scope = self as unknown as { postMessage(m: LinesAnswer, transfer?: Transferable[]): void; onmessage: ((e: MessageEvent<LinesAsk>) => void) | null };

scope.onmessage = ({ data: m }) => {
  if (m.type === 'reset') { roads = new DrawnLines(); rails = new DrawnLines(); return; }
  if (m.type === 'tiles') { void takeTiles(m.url, m.tiles, m.gen); return; }
  const raw = decodePath(m.path, HOP_PRECISION);
  if (raw.length < 2) {
    scope.postMessage({ type: 'laid', kind: m.kind, path: m.path, pts: null, cum: new Float64Array(0), tunnel: null, complete: true, gen: m.gen });
    return;
  }
  const road = m.kind === 'road', res = road ? layRoad(raw, roads) : railTunnels(raw, rails);
  const pts = road ? Float64Array.from((res as ReturnType<typeof layRoad>).pts.flat()) : null;
  const cum = Float64Array.from(res.cum);
  const tunnel = res.tunnel ? (road ? Uint8Array.from(res.tunnel) : res.tunnel) : null;
  const xfer = [pts?.buffer, cum.buffer, tunnel?.buffer].filter((b): b is ArrayBuffer => !!b);
  scope.postMessage({ type: 'laid', kind: m.kind, path: m.path, pts, cum, tunnel, complete: res.complete, gen: m.gen }, xfer);
};

async function takeTiles(url: string, tiles: string[], gen: number) {
  const done: string[] = [], failed: string[] = [];
  let next = 0;
  const one = async (): Promise<void> => {
    const t = tiles[next++];
    if (!t) return;
    if (roads.tiles.has(t)) { done.push(t); return one(); }
    const [x, y] = t.split('/').map(Number), mine = roads;
    try {
      const r = await fetch(url.replace('{z}', '14').replace('{x}', String(x)).replace('{y}', String(y)));
      if (!r.ok) throw new Error(String(r.status));
      const all = tileLines(new Uint8Array(await r.arrayBuffer()), 14, x, y, 'transportation', CLASSES);
      if (mine !== roads) return one();
      roads.add(t, all.filter((l) => ROAD_CLASSES.has(l.cls)));
      rails.add(t, all.filter((l) => RAIL_CLASSES.has(l.cls)));
      done.push(t);
    } catch { failed.push(t); }
    return one();
  };
  await Promise.all([one(), one(), one(), one()]);
  scope.postMessage({ type: 'tiles', done, failed, gen });
}
