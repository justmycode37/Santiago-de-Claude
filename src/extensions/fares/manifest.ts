import { load } from '../../lazy.ts';
import type { ExtensionManifest } from '../api.ts';

export const manifest: ExtensionManifest = {
  id: 'fares',
  name: 'Fare optimizer',
  version: '1.0.0',
  summary: 'Which travelcard or saver ticket would pay off for you.',
  description: 'Confirm the trips you take and keep them on this device (Trip history); the fare suggestions then '
    + 'compare what they cost with a GA, a Half Fare Travelcard, a regional pass and saver day passes. Adds Trip '
    + 'history to Settings › Tickets and travelcards and a fare form to journeys. Nothing leaves your device.',
  icon: { path: 'M2.5 5h19v14h-19zM3 10h18M6 15h4', color: 'var(--navy)' },
  assets: { styles: ['pricing.css'] },
  load: () => load(import.meta.url, () => import('./index.ts')),
};
