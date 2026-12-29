// The new look's first picture, before the app runs: src/shell/still.ts, which the build writes in. Only where the page Now is what comes, and on the desktop not at all.
import { askedFor } from '../extensions/start-time.ts';
import { stylesCame } from '../shell/look.ts';
import { LANGUAGE } from '../storage-names.ts';
declare const __LOOK_STILL__: string, __LOOK_STILL_WORDS__: Record<string, string[]>;
const under = (px: number) => matchMedia(`(max-width: ${px - 0.02}px)`).matches; // (sizeOf() in src/shell/pages.ts)
const root = document.documentElement,
  script = document.currentScript!;
let language: string | null = null;
try {
  language = localStorage.getItem(LANGUAGE);
} catch {}
const words = __LOOK_STILL_WORDS__[language || 'en']; // (another language's words are fetched: no picture rather than an English one)
if (
  root.dataset.look &&
  words &&
  !root.dataset.startFailure &&
  !root.dataset.onboarding &&
  under(1000) &&
  !askedFor(location.hash, location.search, history.state) &&
  stylesCame()
) {
  root.dataset.page = 'now';
  root.dataset.size = under(700) ? 'phone' : 'between';
  script.insertAdjacentHTML('beforebegin', __LOOK_STILL__);
  const still = script.previousElementSibling!;
  still.querySelector('h1')!.textContent = words[0];
  still.querySelector('span:not(.look-pill)')!.textContent = words[1];
}
