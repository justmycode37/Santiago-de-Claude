// The levels of the stations are the engine's (docs/map-engine.md, "Levels of a station"). This much is there from the start: which stations have some, and the first look
// whether the map is at one. Only then the rest is loaded (index.ts).
import { load } from '../../lazy.ts';
import { map } from '../map.ts';
import type { Place } from './matching.ts';

const told = <T>(part: string) => JSON.parse(map.hit(`levels.${part}`, 0, 0) ?? 'null') as T | null;
/** By name. */
export function stations(): Promise<Place[]> {
  return new Promise((done, failed) => {
    const look = () => {
        const all = told<Place[]>('places');
        if (!all && !map.failed) return;
        off.forEach((fn) => fn());
        if (all?.length) done(all);
        else failed(new Error('No list of stations'));
      },
      off = [map.hear('drawn', look), map.hear('failed', look)];
    look();
    map.wake();
  });
}
const all = () => load(import.meta.url, () => import('./index.ts'));
export function start() {
  map.update('levels', '{"on":true}');
  let isAsking = false;
  const off = map.hear('rests', async () => {
    if (isAsking || !told<{ station: unknown }>('state')?.station) return;
    isAsking = true;
    try {
      (await all()).start();
      off();
    } catch (e) {
      console.warn(e); // (without a connection: after the next movement again)
    } finally {
      isAsking = false;
    }
  });
}
/** Shows a station on the map, with its levels to choose from. */
export const showStation = async (key: string) => {
  const m = await all();
  m.start();
  await m.goTo(key);
};
