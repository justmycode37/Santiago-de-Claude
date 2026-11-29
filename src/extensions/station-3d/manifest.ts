import { load } from '../../lazy.ts';
import type { ExtensionManifest } from '../api.ts';

export const manifest: ExtensionManifest = {
  id: 'station-3d',
  name: '3D stations',
  version: '1.0.0',
  summary: 'Walk through big stations in 3D, floor by floor.',
  description: 'Bern, Zürich HB, Basel SBB, Luzern, Lausanne, Genève and more as one building at true heights: your '
    + 'walk to the platform step by step, where you are inside, and the train at the platform with the coach to board. '
    + 'Adds “3D view” to walks in those stations and to their platforms on the map.',
  icon: { path: 'M12 3l8 4.5v9L12 21l-8-4.5v-9zM4 7.5l8 4.5 8-4.5M12 12v9', color: 'var(--navy)' },
  requires: { webgl: true },
  kante: { uses: [{ feature: 'formation', for: 'the train’s coaches and how full they are' }] },
  load: () => load(import.meta.url, () => import('./index.ts')),
};
