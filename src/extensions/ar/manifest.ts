import { load } from '../../lazy.ts';
import type { ExtensionManifest } from '../api.ts';

export const manifest: ExtensionManifest = {
  id: 'ar',
  name: 'AR camera',
  version: '1.0.0',
  summary: 'Your stop, your bus and the way, through the camera.',
  description: 'One “AR” button per journey that travels with you: it finds the stop and the vehicle of your next ride '
    + 'by reading signs and displays, says where to get off, and points the last walk to the door. The camera picture '
    + 'stays on your phone; the detection models (about 15 MB) are downloaded the first time it opens.',
  icon: { path: 'M4 8V6a2 2 0 0 1 2-2h2M16 4h2a2 2 0 0 1 2 2v2M20 16v2a2 2 0 0 1-2 2h-2M8 20H6a2 2 0 0 1-2-2v-2M12 9a3 3 0 1 0 0 6 3 3 0 1 0 0-6z', color: 'var(--rose)' },
  requires: { camera: true },
  kante: { uses: [{ feature: 'due', for: 'which vehicles are about to stop, to tell yours from the others' }] },
  load: () => load(import.meta.url, () => import('./index.ts')),
};
