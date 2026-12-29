import { loadRules } from '../rules.ts';
import { load } from '../lazy.ts';
import { createHost, EXTENSIONS_KEY, type ExtensionManifest } from './host.ts';
import { KANTE } from '../engine.ts';
import { showToast } from '../toast.ts';
import { LAYERS } from '../layers.ts';
import { ONBOARDING_KEY } from '../onboarding-key.ts';
import { askedFor, startWhen } from './start-time.ts';
type Extra = Pick<ExtensionManifest, 'requires' | 'engine' | 'assets' | 'links'>;
const ext = (
  id: string,
  name: string,
  summary: string,
  description: string,
  icon: ExtensionManifest['icon'],
  loadMod: ExtensionManifest['load'],
  extra?: Extra,
): ExtensionManifest => ({ id, name, version: '1.0.0', summary, description, icon, load: loadMod, ...extra });
const CATALOG: readonly ExtensionManifest[] = [
  ext(
    'station-3d',
    '3D stations',
    'Explore Swiss station layouts in 3D and follow your journey through the station floor by floor.',
    'Open a layout from a railway platform or a journey walk or change. See mapped tracks, platforms and station access. Journey walks show their routed path, steps and floor changes. Detailed stations including Bern and Zürich HB also show coaches.',
    { path: 'M12 3l8 4.5v9L12 21l-8-4.5v-9zM4 7.5l8 4.5 8-4.5M12 12v9', color: 'var(--navy)' },
    () => load(import.meta.url, () => import('./station-3d/index.ts')),
    {
      requires: { webgl: true },
      engine: 'the train’s coaches and how full they are',
    },
  ),
  ext(
    'ar',
    'AR camera',
    'Your stop, your bus and the way, through the camera.',
    'One “AR” button per journey that travels with you: it finds the stop and the vehicle of your next ride by reading signs and displays, says where to get off, and points the last walk to the door. The camera picture stays on your phone; the detection models (about 15 MB) are downloaded the first time it opens.',
    {
      path: 'M4 8V6a2 2 0 0 1 2-2h2M16 4h2a2 2 0 0 1 2 2v2M20 16v2a2 2 0 0 1-2 2h-2M8 20H6a2 2 0 0 1-2-2v-2M12 9a3 3 0 1 0 0 6 3 3 0 1 0 0-6z',
      color: 'var(--rose)',
    },
    () => load(import.meta.url, () => import('./ar/index.ts')),
    {
      requires: { camera: true },
      engine: 'which vehicles are about to stop, to tell yours from the others',
    },
  ),
  ext(
    'events',
    'Community events',
    'Language cafés, free meals, workshops and meetups on the map.',
    'Community events and programmes across Switzerland as cards on the map, with their own page and a journey there. Adds “Language courses” to the search for newcomers and event filters to Add-ons. Shown with the ••• menu’s button.',
    { path: 'M3.5 5h17v15.5h-17zM3.5 10h17M8 3v4M16 3v4', color: 'var(--tang)' },
    () => load(import.meta.url, () => import('./events/index.ts')),
    { assets: { scripts: ['swiss-workshops.js', 'bern-events.js', 'community-programmes.js'] }, links: ['#event/'] },
  ),
  ext(
    'places',
    'Places on the map',
    'Toilets, drinking water, help, health and more as map icons.',
    'Public toilets (with fees, wheelchair access and Eurokey), drinking water, pharmacies, help and advice, benches and more across Switzerland, as icons on the map with a card each. Pick which kinds under Places on the map › Map layers; shown with the ••• menu’s button. The search finds places without it.',
    {
      path: 'M12 21s-6.5-6-6.5-11a6.5 6.5 0 0 1 13 0c0 5-6.5 11-6.5 11zM12 7.7a2.3 2.3 0 1 0 0 4.6 2.3 2.3 0 1 0 0-4.6z',
      color: 'var(--rose)',
    },
    () => load(import.meta.url, () => import('./places/index.ts')),
  ),
  ext(
    'fares',
    'Fare optimizer',
    'Which travelcard or saver ticket would pay off for you.',
    'Confirm the trips you take and keep them on this device (Trip history); the fare suggestions then compare what they cost with a GA, a Half Fare Travelcard, a regional pass and saver day passes.',
    { path: 'M2.5 5h19v14h-19zM3 10h18M6 15h4', color: 'var(--navy)' },
    () => load(import.meta.url, () => import('./fares/index.ts')),
    { assets: { styles: ['pricing.css'] } },
  ),
  ext(
    'hiking',
    'Hiking',
    'Swiss hiking routes and your GPX hikes, with the journey to the start.',
    'Switzerland’s signed hiking routes (SchweizMobil, through swisstopo) and hikes you import from GPX files. Each shows its trail on the map with its start and end, its length, climb, walking time and height profile, and plans the journey to its start. Find them under “Hikes” in the search.',
    { path: 'M2.5 19.5l6.5-11 4.5 7 2.5-3.5 5.5 7.5zM9 8.5V3.5l3.5 1.5L9 6.5', color: 'var(--sun)', ink: '#344D77' },
    () => load(import.meta.url, () => import('./hiking/index.ts')),
    { assets: { styles: ['hiking.css'] }, links: ['#hikes', '#hike/'] },
  ),
  ext(
    'ski',
    'Ski areas',
    'Pistes, lifts and the quickest way on skis to a hut or a lift.',
    'In a Swiss ski area the map shows its runs (blue, red, black, ski routes), its lifts and its restaurants. Tap a restaurant or a lift, or Ski route on a place’s card, for the quickest way there down the runs and up the lifts from where you are, at your own speed and on the runs you take. With Lift busyness on, lifts also say whether they are open and about how long the wait is. Switched on in its settings, it measures how fast you ski on blue, red and black runs from your location, kept only on this device, and can plan with that speed. In the biggest areas, Piste map opens the area’s own piste map with you on it.',
    { path: 'M3 20l6.5-10 3.5 5 2.5-3.5L21 20zM3 7l18-4M9 5.7v3M15 4.4v3', color: 'var(--navy)' },
    () => Promise.all([load(import.meta.url, () => import('./ski/index.ts')), loadRules()]).then(([mod]) => mod),
    { assets: { styles: ['ski.css'] } },
  ),
  ext(
    'mtb',
    'Mountain biking',
    'Bike trails, the lifts that carry bikes and the quickest way by bike to a hut, a shop or a lift.',
    'In a Swiss bike area the map shows its trails by difficulty (S0 to S5), the lifts that take bikes, and its restaurants, bike shops, rental and repair stations. Tap one, or Bike route on a place’s card, for the quickest way there on the trails and up the lifts from where you are, at your own speed and on the trails you ride, with the metres up and down. Switched on in its settings, it measures how fast you ride and climb from your location, kept only on this device, and can plan with that speed.',
    {
      path: 'M2 16a3.5 3.5 0 1 0 7 0a3.5 3.5 0 1 0-7 0M15 16a3.5 3.5 0 1 0 7 0a3.5 3.5 0 1 0-7 0M5.5 16l4-7.5h6l3 7.5M9.5 8.5L12 16H5.5M12 16l3.5-7.5M15.5 8.5l-.8-3h2.3M8 8.5h3',
      color: 'var(--navy)',
    },
    () => Promise.all([load(import.meta.url, () => import('./mtb/index.ts')), loadRules()]).then(([mod]) => mod),
    { assets: { styles: ['mtb.css'] } },
  ),
];
async function downloadAssets(m: ExtensionManifest): Promise<void> {
  const files = [...(m.assets?.scripts || []), ...(m.assets?.styles || [])];
  const got = await Promise.all(
    files.map((f) =>
      fetch(new URL(f, document.baseURI).href).then(
        (r) => r.ok && !(/\.js$/.test(f) && /^text\/html/i.test(r.headers.get('content-type') || '')),
        () => false,
      ),
    ),
  );
  const bad = files.filter((_, i) => !got[i]);
  if (bad.length) throw new Error('Could not download ' + bad.join(', '));
}
const ran = new Map<string, Promise<void>>();
const runScript = (src: string): Promise<void> =>
  ran.get(src) ??
  ran
    .set(
      src,
      new Promise<void>((resolve) => {
        const s = Object.assign(document.createElement('script'), {
          src,
          onload: () => resolve(),
          onerror: () => {
            console.warn('Add-on data did not load: ' + src);
            s.remove();
            ran.delete(src);
            resolve();
          },
        });
        document.head.append(s);
      }),
    )
    .get(src)!;
async function attachAssets(m: ExtensionManifest): Promise<() => void> {
  const links = (m.assets?.styles || []).map((href) =>
    Object.assign(document.createElement('link'), { rel: 'stylesheet', href }),
  );
  await Promise.all([
    ...links.map(
      (l) =>
        new Promise<void>((resolve) => {
          l.dataset.addon = m.id;
          l.onload = l.onerror = () => resolve();
          document.head.append(l);
        }),
    ),
    ...(m.assets?.scripts || []).map(runScript),
  ]);
  return () => links.forEach((l) => l.remove());
}
let webgl: boolean | null = null,
  resume: { id: string; hash: string } | null = null;
export const EXTENSIONS = createHost({
  catalog: [...CATALOG],
  existingDevice: () => ONBOARDING_KEY.get() === 'done',
  kante: KANTE,
  downloadAssets,
  attachAssets,
  layers: LAYERS,
  device: {
    webgl: () =>
      (webgl ??= (() => {
        try {
          return !!document.createElement('canvas').getContext('webgl2');
        } catch {
          return false;
        }
      })()),
    camera: () => !!navigator.mediaDevices?.getUserMedia,
    secureContext: () => window.isSecureContext,
  },
});
function offerLinkOwner(hash: string) {
  const m = EXTENSIONS.linkOwner(hash),
    s = m && EXTENSIONS.get(m.id);
  if (!m || !s || s.status === 'on' || s.status === 'starting' || s.status === 'downloading') return;
  resume = { id: m.id, hash };
  showToast(`This link opens with the “${m.name}” add-on.`, 6000);
  LAYERS.openAddress('#settings/addons');
}
export function startExtensions(firstView: Promise<void>): void {
  LAYERS.onUnclaimed(offerLinkOwner);
  const settle = () => offerLinkOwner(LAYERS.settle() || '');
  EXTENSIONS.onChange(() => {
    if (!resume || !EXTENSIONS.isOn(resume.id)) return;
    const { hash } = resume;
    resume = null;
    LAYERS.of('settings').close();
    LAYERS.openAddress(hash);
  });
  addEventListener('online', () => void EXTENSIONS.online());
  EXTENSIONS_KEY.onChange((elsewhere) => {
    if (elsewhere) EXTENSIONS.sync();
  });
  startWhen(
    {
      asked: askedFor(location.hash, location.search, history.state),
      firstView,
      target: window,
      idle: 'requestIdleCallback' in window ? (fn, o) => requestIdleCallback(fn, o) : undefined,
      setTimeout: (fn, ms) => setTimeout(fn, ms),
    },
    () => {
      EXTENSIONS.start().then(settle);
      setTimeout(settle, 20000);
    },
  );
}
