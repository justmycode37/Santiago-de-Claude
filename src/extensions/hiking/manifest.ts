import { load } from '../../lazy.ts';
import type { ExtensionManifest } from '../api.ts';

export const manifest: ExtensionManifest = {
  id: 'hiking',
  name: 'Hiking',
  version: '1.0.0',
  summary: 'Swiss hiking routes and your GPX hikes, with the journey to the start.',
  description: 'Switzerland’s signed hiking routes (SchweizMobil, through swisstopo) and hikes you import from GPX '
    + 'files. Each shows its trail on the map with its start and end, its length, climb, walking time and height '
    + 'profile, and plans the journey to its start. Find them under “Hikes” in the search.',
  icon: { path: 'M2.5 19.5l6.5-11 4.5 7 2.5-3.5 5.5 7.5zM9 8.5V3.5l3.5 1.5L9 6.5', color: 'var(--sun)', ink: '#344D77' },
  assets: { styles: ['hiking.css'] },
  links: ['#hikes', '#hike/'],
  load: () => load(import.meta.url, () => import('./index.ts')),
};
