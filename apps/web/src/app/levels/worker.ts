// Reads a station's model and makes of it what the map draws of its levels (scene.ts), away from the page: the largest take half a second.
import { loadRulesFrom } from '../../rules.ts';
import { decodeLayout, stationFile, stationText } from '../../station-layout-decode.ts';
import { sceneOf, type Scene } from './scene.ts';

export interface LevelsAsk {
  id: number;
  key: string;
  /** Its model and its solid, or its plan. */
  urls: string[];
  rules: string;
}
export type LevelsAnswer = { id: number; scene: Scene | null } | { id: number; error: string };
interface Self {
  postMessage(a: LevelsAnswer, move: Transferable[]): void;
  onmessage: ((e: MessageEvent<LevelsAsk>) => void) | null;
}
const own = globalThis as unknown as Self;
async function read({ key, urls, rules }: LevelsAsk): Promise<{ model: StationModel; solid: StationSolid }> {
  const [ask, files] = await Promise.all([loadRulesFrom(rules), Promise.all(urls.map((url) => stationText(url)))]);
  if (key.startsWith('rail-')) return decodeLayout(ask, files[0], key.slice(5));
  return { model: stationFile(ask, files[0], key, 'model'), solid: stationFile(ask, files[1], key, 'solid') };
}
own.onmessage = async ({ data }) => {
  try {
    const { model, solid } = await read(data),
      scene = sceneOf(model, solid);
    own.postMessage(
      { id: data.id, scene },
      scene ? [scene.vertices, scene.indices.buffer as ArrayBuffer, scene.masks.buffer as ArrayBuffer] : [],
    );
  } catch (e) {
    own.postMessage({ id: data.id, error: String(e) }, []);
  }
};
