import { load } from '../../lazy.ts';
import type { ExtensionManifest } from '../api.ts';

export const manifest: ExtensionManifest = {
  id: 'station-3d',
  name: '3D stations',
  version: '1.0.0',
  summary: 'Explore Swiss station layouts in 3D and follow your journey through the station floor by floor.',
  description: 'Open a layout from a railway platform or a journey walk or change. See mapped tracks, '
    + 'platforms and station access. Journey walks show their routed path, steps and floor changes. Detailed stations including Bern and Zürich HB also show coaches.',
  icon: { path: 'M12 3l8 4.5v9L12 21l-8-4.5v-9zM4 7.5l8 4.5 8-4.5M12 12v9', color: 'var(--navy)' },
  requires: { webgl: true },
  kante: { uses: [{ feature: 'formation', for: 'the train’s coaches and how full they are' }] },
  load: () => load(import.meta.url, () => import('./index.ts')),
};
