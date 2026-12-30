// Rust expands surveys and the requested member of a compact rail layout pack.
import type { Rules } from './rules-door.ts';
import { file } from './station-wire.ts';

const notes = {
  outline: 'Mapped platform outlines',
  kerb: 'Platform edges shown at schematic width',
  axis: 'Mapped platform lines shown at schematic width',
  length: 'ATLAS platform length · Position and width schematic',
  paving: 'Trackside paving traced from aerial imagery · Platform boundary unknown',
  none: 'Platform outlines unavailable · Boarding locations shown',
  swissTLM3D: 'Includes swissTLM3D',
  heights: 'Heights are schematic',
  construction: 'Includes track mapped under construction',
};

export function decodeLayout(rules: Rules, text: string, key: string): { model: StationModel; solid: StationSolid } {
  const pair: { model: StationModel & { layout: (keyof typeof notes)[] }; solid: StationSolid } = JSON.parse(
    file(rules, { kind: 'layout', key, text }),
  );
  pair.model.layoutNote = pair.model.layout.map((tag) => notes[tag]).join(' · ');
  return pair;
}

export function stationFile<T extends 'model' | 'solid'>(
  rules: Rules,
  text: string,
  key: string,
  kind: T,
): T extends 'model' ? StationModel : StationSolid {
  return JSON.parse(file(rules, { kind, key, text }));
}

export async function stationText(url: string, low = false): Promise<string> {
  const response = await fetch(url, low ? ({ priority: 'low' } as RequestInit) : undefined);
  if (!response.ok) throw new Error(`${url}: ${response.status}`);
  return response.text();
}
