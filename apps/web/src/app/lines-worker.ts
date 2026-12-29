import { tileLines } from '../live-lines.ts';
import { DrawnLines, layRoad, railTunnels, RAIL_CLASSES, ROAD_CLASSES } from '../live-lines.ts';
import { HOP_PRECISION, decodePath } from '../kante-api.ts';
import { RailDesk, type RailAnswer, type RailAsk } from './rail-desk.ts';

export type LinesAsk =
  | { type: 'keep'; tiles: string[] }
  | { type: 'tiles'; url: string; tiles: string[]; gen: number }
  | { type: 'lay'; kind: 'road' | 'rail'; path: string; gen: number }
  | RailAsk;
export type LinesAnswer =
  | { type: 'tiles'; done: string[]; failed: string[]; gen: number }
  | {
      type: 'laid';
      kind: 'road' | 'rail';
      path: string;
      pts: Float64Array | null;
      cum: Float64Array;
      tunnel: Uint8Array | null;
      complete: boolean;
      gen: number;
    }
  | RailAnswer;

const CLASSES = new Set([...ROAD_CLASSES, ...RAIL_CLASSES]);
let [roads, rails] = [new DrawnLines(), new DrawnLines()];

const scope = self as unknown as {
  postMessage(m: LinesAnswer, transfer?: Transferable[]): void;
  onmessage: ((e: MessageEvent<LinesAsk>) => void) | null;
};

const desk = new RailDesk({
  post: (m, transfer) => scope.postMessage(m, transfer),
  fetch: (url) => fetch(url),
  pause: () => new Promise((done) => setTimeout(done, 0)),
  now: () => performance.now(),
});
scope.onmessage = ({ data: m }) => {
  if (m.type === 'keep') {
    [roads, rails] = [roads.only(m.tiles), rails.only(m.tiles)];
    return;
  }
  if (m.type === 'tiles') {
    void takeTiles(m.url, m.tiles, m.gen);
    return;
  }
  if (m.type !== 'lay') return void desk.take(m);
  const raw = decodePath(m.path, HOP_PRECISION),
    road = m.kind === 'road';
  const res = raw.length < 2 ? null : road ? layRoad(raw, roads) : railTunnels(raw, rails);
  const pts = res && road ? Float64Array.from((res as ReturnType<typeof layRoad>).pts.flat()) : null;
  const cum = Float64Array.from(res?.cum ?? []),
    tunnel = res?.tunnel ? (road ? Uint8Array.from(res.tunnel) : res.tunnel) : null;
  scope.postMessage(
    { type: 'laid', kind: m.kind, path: m.path, pts, cum, tunnel, complete: res?.complete ?? true, gen: m.gen },
    [pts?.buffer, cum.buffer, tunnel?.buffer].filter((b): b is ArrayBuffer => !!b),
  );
};

async function takeTiles(url: string, tiles: string[], gen: number) {
  const done: string[] = [],
    failed: string[] = [],
    base = url.replace('{z}', '14'),
    queue = tiles.slice(),
    mine = roads;
  await Promise.all(
    Array.from({ length: 4 }, async () => {
      for (let t; mine === roads && (t = queue.shift()); ) {
        const [x, y] = t.split('/').map(Number);
        const ok =
          roads.tiles.has(t) ||
          (await fetch(base.replace('{x}', String(x)).replace('{y}', String(y)))
            .then((r) => (r.ok ? r.arrayBuffer() : Promise.reject(r.status)))
            .then((b) => {
              if (mine !== roads) return null;
              const all = tileLines(new Uint8Array(b), 14, x, y, 'transportation', CLASSES);
              for (const [d, c] of [
                [roads, ROAD_CLASSES],
                [rails, RAIL_CLASSES],
              ] as const)
                d.add(
                  t,
                  all.filter((l) => c.has(l.cls)),
                );
              return true;
            })
            .catch(() => false));
        if (ok !== null) (ok ? done : failed).push(t);
      }
    }),
  );
  scope.postMessage({ type: 'tiles', done, failed, gen });
}
