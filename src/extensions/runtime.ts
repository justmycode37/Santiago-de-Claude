import { load } from '../lazy.ts';
import { createHost, EXTENSIONS_KEY, type ExtensionManifest } from './host.ts';
import { KANTE } from '../engine.ts';
import { showToast } from '../toast.ts';
import { LAYERS } from '../layers.ts';
import { ONBOARDING_KEY } from '../onboarding.ts';
import { askedFor, startWhen } from './start-time.ts';

const CATALOG: readonly ExtensionManifest[] = [
  {
    id: 'station-3d', name: '3D stations', version: '1.0.0',
    summary: 'Explore Swiss station layouts in 3D and follow your journey through the station floor by floor.',
    description: 'Open a layout from a railway platform or a journey walk or change. See mapped tracks, platforms and station access. Journey walks show their routed path, steps and floor changes. Detailed stations including Bern and Zürich HB also show coaches.',
    icon: { path: 'M12 3l8 4.5v9L12 21l-8-4.5v-9zM4 7.5l8 4.5 8-4.5M12 12v9', color: 'var(--navy)' },
    requires: { webgl: true },
    kante: { uses: [{ feature: 'formation', for: 'the train’s coaches and how full they are' }] },
    load: () => load(import.meta.url, () => import('./station-3d/index.ts')),
  },
  {
    id: 'ar', name: 'AR camera', version: '1.0.0',
    summary: 'Your stop, your bus and the way, through the camera.',
    description: 'One “AR” button per journey that travels with you: it finds the stop and the vehicle of your next ride by reading signs and displays, says where to get off, and points the last walk to the door. The camera picture stays on your phone; the detection models (about 15 MB) are downloaded the first time it opens.',
    icon: { path: 'M4 8V6a2 2 0 0 1 2-2h2M16 4h2a2 2 0 0 1 2 2v2M20 16v2a2 2 0 0 1-2 2h-2M8 20H6a2 2 0 0 1-2-2v-2M12 9a3 3 0 1 0 0 6 3 3 0 1 0 0-6z', color: 'var(--rose)' },
    requires: { camera: true },
    kante: { uses: [{ feature: 'due', for: 'which vehicles are about to stop, to tell yours from the others' }] },
    load: () => load(import.meta.url, () => import('./ar/index.ts')),
  },
  {
    id: 'events', name: 'Community events', version: '1.0.0',
    summary: 'Language cafés, free meals, workshops and meetups on the map.',
    description: 'Community events and programmes across Switzerland as cards on the map, with their own page and a journey there. Adds “Language courses” to the search for newcomers and event filters to Add-ons. Shown with the ••• menu’s button.',
    icon: { path: 'M3.5 5h17v15.5h-17zM3.5 10h17M8 3v4M16 3v4', color: 'var(--tang)' },
    assets: { scripts: ['swiss-workshops.js', 'bern-events.js', 'community-programmes.js'] },
    links: ['#event/'],
    load: () => load(import.meta.url, () => import('./events/index.ts')),
  },
  {
    id: 'places', name: 'Places on the map', version: '1.0.0',
    summary: 'Toilets, drinking water, help, health and more as map icons.',
    description: 'Public toilets (with fees, wheelchair access and Eurokey), drinking water, pharmacies, help and advice, benches and more across Switzerland, as icons on the map with a card each. Pick which kinds under Places on the map › Map layers; shown with the ••• menu’s button. The search finds places without it.',
    icon: { path: 'M12 21s-6.5-6-6.5-11a6.5 6.5 0 0 1 13 0c0 5-6.5 11-6.5 11zM12 7.7a2.3 2.3 0 1 0 0 4.6 2.3 2.3 0 1 0 0-4.6z', color: 'var(--rose)' },
    load: () => load(import.meta.url, () => import('./places/index.ts')),
  },
  {
    id: 'fares', name: 'Fare optimizer', version: '1.0.0',
    summary: 'Which travelcard or saver ticket would pay off for you.',
    description: 'Confirm the trips you take and keep them on this device (Trip history); the fare suggestions then compare what they cost with a GA, a Half Fare Travelcard, a regional pass and saver day passes.',
    icon: { path: 'M2.5 5h19v14h-19zM3 10h18M6 15h4', color: 'var(--navy)' },
    assets: { styles: ['pricing.css'] },
    load: () => load(import.meta.url, () => import('./fares/index.ts')),
  },
  {
    id: 'hiking', name: 'Hiking', version: '1.0.0',
    summary: 'Swiss hiking routes and your GPX hikes, with the journey to the start.',
    description: 'Switzerland’s signed hiking routes (SchweizMobil, through swisstopo) and hikes you import from GPX files. Each shows its trail on the map with its start and end, its length, climb, walking time and height profile, and plans the journey to its start. Find them under “Hikes” in the search.',
    icon: { path: 'M2.5 19.5l6.5-11 4.5 7 2.5-3.5 5.5 7.5zM9 8.5V3.5l3.5 1.5L9 6.5', color: 'var(--sun)', ink: '#344D77' },
    assets: { styles: ['hiking.css'] },
    links: ['#hikes', '#hike/'],
    load: () => load(import.meta.url, () => import('./hiking/index.ts')),
  },
  {
    id: 'ski', name: 'Ski areas', version: '1.0.0',
    summary: 'Pistes, lifts and the quickest way on skis to a hut or a lift.',
    description: 'In a Swiss ski area the map shows its runs (blue, red, black, ski routes), its lifts and its restaurants. Tap a restaurant or a lift, or Ski route on a place’s card, for the quickest way there down the runs and up the lifts from where you are, at your own speed and on the runs you take. With Lift busyness on, lifts also say whether they are open and about how long the wait is. Switched on in its settings, it measures how fast you ski on blue, red and black runs from your location, kept only on this device, and can plan with that speed. In the biggest areas, Piste map opens the area’s own piste map with you on it.',
    icon: { path: 'M3 20l6.5-10 3.5 5 2.5-3.5L21 20zM3 7l18-4M9 5.7v3M15 4.4v3', color: 'var(--navy)' },
    assets: { styles: ['ski.css'] },
    load: () => load(import.meta.url, () => import('./ski/index.ts')),
  },
  {
    id: 'mtb', name: 'Mountain biking', version: '1.0.0',
    summary: 'Bike trails, the lifts that carry bikes and the quickest way by bike to a hut, a shop or a lift.',
    description: 'In a Swiss bike area the map shows its trails by difficulty (S0 to S5), the lifts that take bikes, and its restaurants, bike shops, rental and repair stations. Tap one, or Bike route on a place’s card, for the quickest way there on the trails and up the lifts from where you are, at your own speed and on the trails you ride, with the metres up and down. Switched on in its settings, it measures how fast you ride and climb from your location, kept only on this device, and can plan with that speed.',
    icon: { path: 'M2 16a3.5 3.5 0 1 0 7 0a3.5 3.5 0 1 0-7 0M15 16a3.5 3.5 0 1 0 7 0a3.5 3.5 0 1 0-7 0M5.5 16l4-7.5h6l3 7.5M9.5 8.5L12 16H5.5M12 16l3.5-7.5M15.5 8.5l-.8-3h2.3M8 8.5h3', color: 'var(--navy)' },
    assets: { styles: ['mtb.css'] },
    load: () => load(import.meta.url, () => import('./mtb/index.ts')),
  },
];

const at = (file: string) => new URL(file, document.baseURI).href;

async function downloadAssets(m: ExtensionManifest): Promise<void> {
  const files = [...(m.assets?.scripts || []), ...(m.assets?.styles || [])];
  const came = (f: string, r: Response) => r.ok && !(/\.js$/.test(f) && /^text\/html/i.test(r.headers.get('content-type') || ''));
  const answers = await Promise.all(files.map((f) => fetch(at(f)).then((r) => came(f, r), () => false)));
  const bad = files.filter((_, i) => !answers[i]);
  if (bad.length) throw new Error('Could not download ' + bad.join(', '));
}

const ran = new Map<string, Promise<void>>();
function runScript(src: string): Promise<void> {
  if (!ran.has(src)) {
    ran.set(src, new Promise<void>((resolve) => {
      const s = document.createElement('script');
      s.src = src;
      s.onload = () => resolve();
      s.onerror = () => { console.warn('Add-on data did not load: ' + src); s.remove(); ran.delete(src); resolve(); };
      document.head.append(s);
    }));
  }
  return ran.get(src)!;
}

async function attachAssets(m: ExtensionManifest): Promise<() => void> {
  const links = (m.assets?.styles || []).map((href) => {
    const l = Object.assign(document.createElement('link'), { rel: 'stylesheet', href });
    l.dataset.addon = m.id;
    return l;
  });
  const styled = Promise.all(links.map((l) => new Promise<void>((resolve) => { l.onload = l.onerror = () => resolve(); document.head.append(l); })));
  await Promise.all([styled, ...(m.assets?.scripts || []).map(runScript)]);
  return () => links.forEach((l) => l.remove());
}

let webgl: boolean | null = null;
export const EXTENSIONS = createHost({
  catalog: [...CATALOG],
  existingDevice: () => ONBOARDING_KEY.get() === 'done',
  kante: KANTE,
  onKanteMeta: (fn) => KANTE.onMeta(fn),
  device: {
    webgl: () => (webgl ??= (() => { try { return !!document.createElement('canvas').getContext('webgl2'); } catch { return false; } })()),
    camera: () => !!navigator.mediaDevices?.getUserMedia,
    secureContext: () => window.isSecureContext,
  },
  downloadAssets,
  attachAssets,
  layers: LAYERS,
});

let resume: { id: string; hash: string } | null = null;
function offerLinkOwner(hash: string) {
  const m = EXTENSIONS.linkOwner(hash);
  if (!m) return;
  const s = EXTENSIONS.get(m.id)!;
  if (s.status === 'on' || s.status === 'starting' || s.status === 'downloading') return;
  resume = { id: m.id, hash };
  showToast(`This link opens with the “${m.name}” add-on.`, 6000);
  LAYERS.openAddress('#settings/addons');
}

function resumeLink() {
  if (!resume || !EXTENSIONS.isOn(resume.id)) return;
  const { hash } = resume;
  resume = null;
  LAYERS.of('settings').close();
  LAYERS.openAddress(hash);
}

export function startExtensions(firstView: Promise<void>): void {
  LAYERS.onUnclaimed(offerLinkOwner);
  const settle = () => { const left = LAYERS.settle(); if (left) offerLinkOwner(left); };
  EXTENSIONS.onChange(resumeLink);
  EXTENSIONS_KEY.onChange((elsewhere) => { if (elsewhere) EXTENSIONS.sync(); });
  startWhen({
    asked: askedFor(location.hash, location.search, history.state),
    firstView, target: window,
    idle: 'requestIdleCallback' in window ? (fn, o) => requestIdleCallback(fn, o) : undefined,
    setTimeout: (fn, ms) => setTimeout(fn, ms),
  }, () => { EXTENSIONS.start().then(settle); setTimeout(settle, 20000); });
}
