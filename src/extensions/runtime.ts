// The page's add-on host (host.ts): the catalog, the Kante engine's client, what the device can do, and
// how an add-on's files besides its code are downloaded and attached. main.ts starts it once the page's own parts
// have started, so the add-ons find every extension point ready.
import { createHost, EXTENSIONS_KEY } from './host.ts';
import { manifest as station3d } from './station-3d/manifest.ts';
import { manifest as ar } from './ar/manifest.ts';
import { manifest as events } from './events/manifest.ts';
import { manifest as places } from './places/manifest.ts';
import { manifest as fares } from './fares/manifest.ts';
import { KANTE } from '../engine.ts';
import { showToast } from '../toast.ts';
import { LAYERS } from '../layers.ts';
import type { ExtensionManifest } from './api.ts';
import { ONBOARDING_KEY } from '../onboarding.ts';

// The add-ons this version of the app has, in the order the Add-ons page lists them. A new add-on is a folder of
// src/extensions/ with its manifest.ts and index.ts (docs/extensions.md), and one line here.
const CATALOG: readonly ExtensionManifest[] = [station3d, ar, events, places, fares];

const at = (file: string) => new URL(file, document.baseURI).href;

// "Get": an add-on's data and stylesheets are fetched with its code, so it starts at once (from the browser's cache)
async function downloadAssets(m: ExtensionManifest): Promise<void> {
  const files = [...(m.assets?.scripts || []), ...(m.assets?.styles || [])];
  // (a page instead of a script: a server's fallback for a file that is not there)
  const came = (f: string, r: Response) => r.ok && !(/\.js$/.test(f) && /^text\/html/i.test(r.headers.get('content-type') || ''));
  const answers = await Promise.all(files.map((f) => fetch(at(f)).then((r) => came(f, r), () => false)));
  const bad = files.filter((_, i) => !answers[i]);
  if (bad.length) throw new Error('Could not download ' + bad.join(', '));
}

// A data script runs once per page (it puts its data on window); one that does not load leaves out only its own data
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
// Stylesheets are linked while the add-on is on (waited for, so its first drawing is styled; a failure does not stop it)
async function attachAssets(m: ExtensionManifest): Promise<() => void> {
  const links = (m.assets?.styles || []).map((href) => {
    const l = document.createElement('link');
    l.rel = 'stylesheet';
    l.href = href;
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
  // a device the introduction was done on (or skipped because it had used the app before: src/inline/first-visit.ts)
  existingDevice: () => ONBOARDING_KEY.get() === 'done',
  kante: KANTE,
  onKanteMeta: (fn) => KANTE.onMeta(fn),
  device: {
    webgl: () => (webgl ??= (() => { try { return !!document.createElement('canvas').getContext('webgl2'); } catch { return false; } })()),
    camera: () => !!(navigator.mediaDevices && navigator.mediaDevices.getUserMedia),
    secureContext: () => window.isSecureContext,
  },
  downloadAssets,
  attachAssets,
  layers: LAYERS,
});

/** Opens Settings › Add-ons (the menu's button, an add-on's link while it is not on). */
const openAddons = (): void => { LAYERS.openAddress('#settings/addons'); };

// A page address an add-on answers (#event/…) while that add-on is not on (no layer took it: src/layers.ts): say so,
// and offer it. Once that add-on is on (Get, or switched on), the page goes on to the address.
let resume: { id: string; hash: string } | null = null;
function offerLinkOwner(hash: string) {
  const m = EXTENSIONS.linkOwner(hash);
  if (!m) return;
  const s = EXTENSIONS.get(m.id)!;
  if (s.status === 'on' || s.status === 'starting' || s.status === 'downloading') return;
  resume = { id: m.id, hash };
  showToast(`This link opens with the “${m.name}” add-on.`, 6000);
  openAddons();
}
function resumeLink() {
  if (!resume || !EXTENSIONS.isOn(resume.id)) return;
  const { hash } = resume;
  resume = null;
  // (the add-on's layer goes where Settings was: Back from it goes to the map)
  LAYERS.of('settings').close();
  LAYERS.openAddress(hash);
}

// When the add-ons start. Their code, data and map layers would compete with the first map view (on a slow phone a
// fifth longer until it shows), and what they add is not on the screen yet: their buttons are in the ••• menu, the
// journey and the popups. So on a plain visit they start once that view has drawn and the page is idle. They start
// at once when the page's address asks for more than the map (a link, a layer open before a reload, the demo walk),
// and as soon as the page is touched, scrolled, clicked or a key pressed, so whatever is opened next has them.
// (wheel: a desktop zoom; click and focusin: a screen reader's tap, which may send no pointer event)
const FIRST_INPUT = ['pointerdown', 'keydown', 'wheel', 'click', 'focusin'] as const;
const IDLE_WAIT = 1000; // ms, at most, for the page to be idle after the first view
const LATEST = 8000; // ms after start, however the map does
// (a link's tracking parameters alone, utm_… or fbclid, ask for nothing)
const TRACKING = /^(utm_|fbclid$|gclid$|mc_)/;
const askedFor = () => location.hash.length > 1 || [...new URLSearchParams(location.search).keys()].some((k) => !TRACKING.test(k))
  || !!(history.state && history.state.layers && history.state.layers.layers && history.state.layers.layers.length);

/** Starts the add-ons (main.ts, after the page's own parts): once `firstView` (the first map view has drawn) and the
 *  page is idle, or sooner (above). */
export function startExtensions(firstView: Promise<void>): void {
  LAYERS.onUnclaimed(offerLinkOwner);
  // the add-ons that are on have started (or wait for the engine): a layer of the address the page was opened with,
  // or of its entry before a reload, that is still not theirs is given up
  const settle = () => { const left = LAYERS.settle(); if (left) offerLinkOwner(left); };
  let begun = false;
  const begin = () => {
    if (begun) return;
    begun = true;
    for (const type of FIRST_INPUT) removeEventListener(type, begin, true);
    EXTENSIONS.start().then(settle);
    setTimeout(settle, 20000);
  };
  EXTENSIONS.onChange(resumeLink);
  // an add-on got, switched or removed in another tab: this one follows
  EXTENSIONS_KEY.onChange((elsewhere) => { if (elsewhere) EXTENSIONS.sync(); });
  if (askedFor()) { begin(); return; }
  for (const type of FIRST_INPUT) addEventListener(type, begin, { capture: true, passive: true });
  firstView.then(() => {
    if ('requestIdleCallback' in window) requestIdleCallback(begin, { timeout: IDLE_WAIT }); // (not in Safari)
    else setTimeout(begin, 0);
  });
  setTimeout(begin, LATEST);
}
