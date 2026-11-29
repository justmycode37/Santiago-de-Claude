import { load } from '../../lazy.ts';
import type { ExtensionManifest } from '../api.ts';

export const manifest: ExtensionManifest = {
  id: 'events',
  name: 'Community events',
  version: '1.0.0',
  summary: 'Language cafés, free meals, workshops and meetups on the map.',
  description: 'Community events and programmes across Switzerland as cards on the map, with their own page and a '
    + 'journey there. Adds “Language courses” to the search for newcomers and “Events for you” to Settings. '
    + 'Shown with the ••• menu’s button.',
  icon: { path: 'M3.5 5h17v15.5h-17zM3.5 10h17M8 3v4M16 3v4', color: 'var(--tang)' },
  assets: { scripts: ['swiss-workshops.js', 'bern-events.js', 'community-programmes.js'] },
  links: ['#event/'],
  load: () => load(import.meta.url, () => import('./index.ts')),
};
