import { load } from '../../lazy.ts';
import type { ExtensionManifest } from '../api.ts';

export const manifest: ExtensionManifest = {
  id: 'cassie',
  name: 'Cassie, voice assistant',
  version: '1.0.0',
  summary: 'Ask for a trip out loud, in Swiss German, French, Italian or English.',
  description: 'A round button on the map opens Cassie: say where you want to go, ask for the next departures or how '
    + 'tickets, bikes or dogs work on Swiss trains, and she answers aloud with the times, platforms and lines from the '
    + 'timetable, then opens the journey in Santiago. She knows where you are and your saved Home and Work. Your voice '
    + 'goes to Cassie’s server (your own computer by default), not to the cloud; you can also type.',
  icon: { path: 'M12 3.5a3 3 0 0 0-3 3v5a3 3 0 0 0 6 0v-5a3 3 0 0 0-3-3zM5.5 11a6.5 6.5 0 0 0 13 0M12 17.5v3', color: '#1c1c1e', ink: '#ffffff' },
  assets: { styles: ['cassie.css'] },
  load: () => load(import.meta.url, () => import('./index.ts')),
};
