// Reads a station's model and makes of it what the map draws of its levels (scene.ts), away from the page: the largest take half a second.
import { loadRulesFrom } from '../../rules.ts';
import { decodeLayout, type LayoutPack } from '../../station-layout-decode.ts';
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
  window: unknown;
  STATION3D?: Record<string, StationModel>;
  STATION3D_SOLID?: Record<string, StationSolid>;
  importScripts(...urls: string[]): void;
  postMessage(a: LevelsAnswer, move: Transferable[]): void;
  onmessage: ((e: MessageEvent<LevelsAsk>) => void) | null;
}
const own = globalThis as unknown as Self;
own.window = own;
async function read({ key, urls }: LevelsAsk): Promise<{ model: StationModel; solid: StationSolid }> {
  if (key.startsWith('rail-')) {
    const r = await fetch(urls[0]);
    if (!r.ok) throw new Error(`${urls[0]}: ${r.status}`);
    return decodeLayout((await r.json()) as LayoutPack, key.slice(5));
  }
  own.importScripts(...urls);
  const [model, solid] = [own.STATION3D?.[key], own.STATION3D_SOLID?.[key]];
  if (!model || !solid) throw new Error(`No model for ${key}`);
  // (read once: the page has its own)
  delete own.STATION3D![key];
  delete own.STATION3D_SOLID![key];
  return { model, solid };
}
own.onmessage = async ({ data }) => {
  try {
    const [{ model, solid }] = await Promise.all([read(data), loadRulesFrom(data.rules)]),
      scene = sceneOf(model, solid);
    own.postMessage(
      { id: data.id, scene },
      scene ? [scene.vertices, scene.indices.buffer as ArrayBuffer, scene.masks.buffer as ArrayBuffer] : [],
    );
  } catch (e) {
    own.postMessage({ id: data.id, error: String(e) }, []);
  }
};
