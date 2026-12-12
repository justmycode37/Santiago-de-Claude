import { load } from '../../lazy.ts';
import type { ExtensionManifest } from '../api.ts';

export const manifest: ExtensionManifest = {
  id: 'ski',
  name: 'Ski areas',
  version: '1.0.0',
  summary: 'Pistes and lifts on the map, the quickest way on skis to a hut or a lift, and, if you switch it on, how fast you ski.',
  description: 'In a Swiss ski area the map shows its runs (blue, red, black, ski routes), its lifts and its '
    + 'restaurants. Tap a restaurant or a lift, or Ski route on a place’s card, for the quickest way there down the '
    + 'runs and up the lifts from where you are, at your own speed and on the runs you take. With Lift busyness on, lifts '
    + 'also say whether they are open and about how long the wait is. Switched on in its settings, it measures how fast '
    + 'you ski on blue, red and black runs from your location, kept only on this device, and can plan with that speed. In the biggest areas, '
    + 'Piste map opens the area’s own piste map with you on it.',
  icon: { path: 'M3 20l6.5-10 3.5 5 2.5-3.5L21 20zM3 7l18-4M9 5.7v3M15 4.4v3', color: 'var(--navy)' },
  assets: { styles: ['ski.css'] },
  load: () => load(import.meta.url, () => import('./index.ts')),
};
