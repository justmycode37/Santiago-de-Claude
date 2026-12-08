// The introduction for a first visit: a welcome page, the demo, two short questions, then the map
// (docs/onboarding.md). Whether it shows is decided in the <head> of index.html (localStorage 'onboarding', ?intro),
// which also holds back the location prompt until it is over. Settings › "Show the introduction again" opens it
// once more. Its pages and the demo (onboarding-pages.ts, with its stylesheet) are downloaded only when it opens:
// most visits never show it.
import { SETTINGS } from './settings.ts';
import { textKey } from './store.ts';
import { ONBOARDING } from './storage-names.ts';
import { load } from './lazy.ts';

/** 'started' until the introduction has been finished, then 'done' (set first in the <head>: src/inline/first-visit.ts). */
export const ONBOARDING_KEY = textKey(ONBOARDING);
const html = document.documentElement;

let cssPromise: Promise<unknown> | null = null;
/** Its stylesheet, linked the first time it opens. */
export function loadCss(): Promise<unknown> {
  if (!cssPromise) cssPromise = new Promise((resolve, reject) => {
    const link = document.createElement('link');
    link.rel = 'stylesheet';
    link.href = 'onboarding.css'; // next to index.html
    link.onload = resolve;
    link.onerror = reject;
    document.head.appendChild(link);
  });
  return cssPromise;
}

/** Shows the introduction (again): its pages and stylesheet are fetched together, then it opens. */
function open() {
  // at once, as the <head> expects of the page's script: the location prompt waits, the map stays covered
  if (window.EARLY_GEO) window.EARLY_GEO.held = true;
  if (!html.dataset.onboarding) html.dataset.onboarding = 'again';
  Promise.all([load(import.meta.url, () => import('./onboarding-pages.ts')), loadCss()]).then(([pages]) => pages.open(), () => {
    // they could not be loaded: the app must still start (as onboarding-pages.ts's release())
    delete html.dataset.onboarding;
    if (window.EARLY_GEO && window.EARLY_GEO.start) window.EARLY_GEO.start();
  });
}

// ---------- Settings › "Show the introduction again" ----------
let replay = false;
const reset = document.getElementById('settingsReset');
if (reset) {
  const b = document.createElement('button');
  b.className = 'set-reset';
  b.id = 'settingsIntro';
  b.type = 'button';
  b.textContent = 'Show the introduction again';
  reset.classList.add('set-line');
  reset.before(b);
  b.addEventListener('click', () => { replay = true; SETTINGS.close(); });
  SETTINGS.onClose(() => { if (replay) { replay = false; open(); } });
}

if (html.dataset.onboarding) open();
