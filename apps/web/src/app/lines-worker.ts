import { RoadDesk, type RoadsAnswer, type RoadsAsk } from '../roads.ts';
import { loadRulesFrom } from '../rules.ts';
import { RailDesk, type RailAnswer, type RailAsk } from './rail-desk.ts';

export type LinesAsk = RoadsAsk | RailAsk;
export type LinesAnswer = RoadsAnswer | RailAnswer;

const scope = self as unknown as {
  postMessage(m: LinesAnswer, transfer?: Transferable[]): void;
  onmessage: ((e: MessageEvent<LinesAsk>) => void) | null;
};

const desk = new RailDesk({
  post: (m, transfer) => scope.postMessage(m, transfer),
  fetch: (url) => fetch(url),
  pause: () => new Promise((done) => setTimeout(done, 0)),
});
const roads = new RoadDesk((m) => scope.postMessage(m));
scope.onmessage = ({ data: m }) => {
  if (m.type === 'roadTiles' || m.type === 'layRoads') {
    void loadRulesFrom(m.rules)
      .catch(() => null)
      .then((ask) => roads.take(m, ask));
    return;
  }
  void desk.take(m);
};
