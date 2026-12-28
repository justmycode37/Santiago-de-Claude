// The search strip "Where to?" at the foot of the pages, and what it opens: the search (search-page.ts), the timetable (search-trip.ts), and trip (trip.ts), with search13.css.
import { wrap } from '../app/search-dom.ts';
import { h, kBtn } from '../app/ui-bits.ts';
import { ensureApp, getAppActions, stillHere } from '../app/app-bridge.ts';
import { LAYERS } from '../layers.ts';
import { load } from '../lazy.ts';
import { reloadAction, showToast } from '../toast.ts';
import { icon } from './icons.ts';
import { failed } from './failed.ts';

type TripMods = readonly [
  typeof import('./search-page.ts'),
  typeof import('./search-trip.ts'),
  typeof import('./trip.ts'),
];
let hostEl: HTMLElement | null = null;
let pageMod: typeof import('./search-page.ts') | null = null;
let modsP: Promise<TripMods> | null = null;
let started = false,
  taps = 0;

export function preloadSearchTrip(): Promise<TripMods> {
  return (modsP ??= Promise.all([
    load(import.meta.url, () => import('./search-page.ts')),
    load(import.meta.url, () => import('./search-trip.ts')),
    load(import.meta.url, () => import('./trip.ts')),
  ]).catch((e) => {
    modsP = null;
    throw e;
  }));
}

export function ensureSearchTrip(): Promise<void> {
  if (started) return Promise.resolve();
  return preloadSearchTrip().then(([p, tt, tr]) => {
    if (started) return;
    started = true;
    pageMod = p;
    p.start(openSearchFrom);
    if (hostEl) tt.start(hostEl);
    tr.start();
  });
}

const warnFailed = (e: unknown) => {
  const say = failed(e);
  showToast(say.text, 6000, say.reload ? reloadAction() : undefined);
};

/** Now, or once the app and the search have come (the strip says so meanwhile): a tap before that is kept, and only the last one. */
function whenReady(run: () => void) {
  if (pageMod && getAppActions()) return run();
  const tap = ++taps,
    here = stillHere(),
    last = () => tap === taps;
  const strip = document.querySelector('.look-strip');
  strip?.setAttribute('aria-busy', 'true');
  void Promise.all([ensureApp(), ensureSearchTrip()])
    .then(
      () => {
        if (last() && getAppActions() && here()) run();
      },
      (e) => {
        if (last()) warnFailed(e);
      },
    )
    .finally(() => {
      if (last()) strip?.removeAttribute('aria-busy');
    });
}

export function openSearch() {
  const from = document.activeElement;
  whenReady(() => {
    pageMod!.openedFrom(from);
    getAppActions()!.uncoverSearch();
    getAppActions()!.openField('to');
  });
}

/** The timetable with nothing in it yet: another start than where you are, or a time first. */
export function openSearchFrom() {
  if (document.body.matches('.plan-open, .following')) return openSearch(); // (the button would swap that trip's ends)
  whenReady(() => wrap.querySelector<HTMLButtonElement>('#tripBtn')!.click());
}

export function start(host: HTMLElement) {
  hostEl = host;
  wrap.addEventListener('keydown', (e) => {
    if (e.key === 'Escape' && !e.isComposing) e.preventDefault(), LAYERS.of('search').close();
  });
  host.append(
    h(
      'div',
      'look-strip look-glass',
      kBtn('look-strip-go', null, openSearch, icon('pin', 26), h('span', null, 'Where to?')),
      kBtn('look-strip-from', 'Choose where the trip starts', openSearchFrom, icon('turn', 24)),
    ),
  );
}
