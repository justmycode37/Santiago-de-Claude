// The line of a walk in a station takes the shared rules up to some hundred milliseconds: worked out here, so the page does not stand still.
import { openRules, type Rules } from './rules-door.ts';

/** `station`: a number for each station's model; `load`: its records, with the first question about it. */
export interface WaysAsk {
  id: number;
  rules: string;
  station: number;
  load?: object;
  query: object;
}
export interface WaysAnswer {
  id: number;
  reply?: unknown;
}

const scope = globalThis as unknown as {
  postMessage(m: WaysAnswer): void;
  onmessage: ((e: { data: WaysAsk }) => void) | null;
};
const loaded = new Map<number, number>();
let rules: Promise<Rules> | undefined;

async function answer({ id, rules: url, station, load, query }: WaysAsk): Promise<WaysAnswer> {
  const ask = await (rules ??= openRules(url));
  if (load) loaded.set(station, ask<{ id: number }>('ways', { load }).id);
  const at = loaded.get(station);
  return at === undefined ? { id } : { id, reply: ask('ways', { ask: { ...query, id: at } }) };
}
scope.onmessage = ({ data }) =>
  void answer(data).then(
    (a) => scope.postMessage(a),
    // (no answer in it: the line of the graph stays. Rules that did not come are asked for again)
    () => ((rules = undefined), loaded.clear(), scope.postMessage({ id: data.id })),
  );
