import { load } from '../../lazy.ts';
import type { ExtensionManifest } from '../api.ts';

export const manifest: ExtensionManifest = {
  id: 'mtb',
  name: 'Mountain biking',
  version: '1.0.0',
  summary: 'Bike trails, the lifts that carry bikes and the quickest way by bike to a hut, a shop or a lift.',
  description: 'In a Swiss bike area the map shows its trails by difficulty (S0 to S5), the lifts that take bikes, '
    + 'and its restaurants, bike shops, rental and repair stations. Tap one, or Bike route on a place’s card, for the '
    + 'quickest way there on the trails and up the lifts from where you are, at your own speed and on the trails you '
    + 'ride, with the metres up and down. Switched on in its settings, it measures how fast you ride and climb from '
    + 'your location, kept only on this device, and can plan with that speed.',
  icon: { path: 'M2 16a3.5 3.5 0 1 0 7 0a3.5 3.5 0 1 0-7 0M15 16a3.5 3.5 0 1 0 7 0a3.5 3.5 0 1 0-7 0M5.5 16l4-7.5h6l3 7.5M9.5 8.5L12 16H5.5M12 16l3.5-7.5M15.5 8.5l-.8-3h2.3M8 8.5h3', color: 'var(--navy)' },
  assets: { styles: ['mtb.css'] },
  load: () => load(import.meta.url, () => import('./index.ts')),
};
