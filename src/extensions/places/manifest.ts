import { load } from '../../lazy.ts';
import type { ExtensionManifest } from '../api.ts';

export const manifest: ExtensionManifest = {
  id: 'places',
  name: 'Places on the map',
  version: '1.0.0',
  summary: 'Toilets, drinking water, help, health and more as map icons.',
  description: 'Public toilets (with fees, wheelchair access and Eurokey), drinking water, pharmacies, help and '
    + 'advice, benches and more across Switzerland, as icons on the map with a card each. Pick which kinds under '
    + 'Places on the map › Map layers; shown with the ••• menu’s button. The search finds places without it.',
  icon: { path: 'M12 21s-6.5-6-6.5-11a6.5 6.5 0 0 1 13 0c0 5-6.5 11-6.5 11zM12 7.7a2.3 2.3 0 1 0 0 4.6 2.3 2.3 0 1 0 0-4.6z', color: 'var(--rose)' },
  load: () => load(import.meta.url, () => import('./index.ts')),
};
