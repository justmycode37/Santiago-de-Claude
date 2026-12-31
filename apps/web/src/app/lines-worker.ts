import { DrawnLines, railTunnels, RAIL_CLASSES, tileLines } from '../live-lines.ts';
import { HOP_PRECISION, decodePath } from '../kante-api.ts';
import { RoadDesk, type RoadsAnswer, type RoadsAsk } from '../roads.ts';
import { loadRulesFrom } from '../rules.ts';
import { RailDesk, type RailAnswer, type RailAsk } from './rail-desk.ts';

export type LinesAsk = { type: 'lay'; path: string; gen: number } | RoadsAsk | RailAsk;
export type LinesAnswer =
  | { type: 'laid'; path: string; cum: Float64Array; tunnel: Uint8Array | null; complete: boolean; gen: number }
  | RoadsAnswer
  | RailAnswer;

let rails = new DrawnLines();

const scope = self as unknown as {
  postMessage(m: LinesAnswer, transfer?: Transferable[]): void;
  onmessage: ((e: MessageEvent<LinesAsk>) => void) | null;
};

const desk = new RailDesk({
  post: (m, transfer) => scope.postMessage(m, transfer),
  fetch: (url) => fetch(url),
  pause: () => new Promise((done) => setTimeout(done, 0)),
});
const roads = new RoadDesk(
  (m) => scope.postMessage(m),
  ([x, y], file) => rails.add(`${x}/${y}`, tileLines(file, 14, x, y, 'transportation', RAIL_CLASSES)),
);
scope.onmessage = ({ data: m }) => {
  if (m.type === 'roadTiles' || m.type === 'layRoads') {
    if (m.type === 'roadTiles' && m.tiles.drop.length) rails = rails.without(m.tiles.drop.map((t) => t.join('/')));
    void loadRulesFrom(m.rules)
      .catch(() => null)
      .then((ask) => roads.take(m, ask));
    return;
  }
  if (m.type !== 'lay') return void desk.take(m);
  const raw = decodePath(m.path, HOP_PRECISION),
    res = raw.length < 2 ? null : railTunnels(raw, rails),
    cum = Float64Array.from(res?.cum ?? []),
    tunnel = res?.tunnel ?? null;
  scope.postMessage(
    { type: 'laid', path: m.path, cum, tunnel, complete: res?.complete ?? true, gen: m.gen },
    [cum.buffer, tunnel?.buffer].filter((b): b is ArrayBuffer => !!b),
  );
};
