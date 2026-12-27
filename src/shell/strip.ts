// The search strip "Where to?" at the foot of the pages, and what it opens: the search (search-page.ts), the timetable (search-trip.ts), and trip (trip.ts), with search13.css.
import { clears, form, inputs, list, searchPage, wrap } from '../app/search-dom.ts';
import { searchState } from '../app/state.ts';
import { h, kBtn } from '../app/ui-bits.ts';
import { ensureApp, getAppActions } from '../app/app-bridge.ts';
import { LAYERS } from '../layers.ts';
import { load } from '../lazy.ts';
import { SAVED_PLACES } from '../saved-places.ts';
import { recent as recentHistory } from '../search-history.ts';
import { reloadAction, showToast } from '../toast.ts';
import { icon } from './icons.ts';
import { failed } from './failed.ts';

type TripMods = readonly [typeof import('./search-page.ts'), typeof import('./search-trip.ts'), typeof import('./trip.ts')];
let hostEl: HTMLElement | null = null;
let pageMod: typeof import('./search-page.ts') | null = null;
let modsP: Promise<TripMods> | null = null;
let started = false;
let earlyOpen = false;
let earlyOpener: Element | null = null;
let earlySavedPlaceholder: string | null = null;
const earlySearchLayer = LAYERS.kind('early-search', { close: () => closeEarlySearch() });

export function preloadSearchTrip(): Promise<TripMods> {
  return modsP ??= Promise.all([
    load(import.meta.url, () => import('./search-page.ts')),
    load(import.meta.url, () => import('./search-trip.ts')),
    load(import.meta.url, () => import('./trip.ts')),
  ]).catch((e) => {
    modsP = null;
    throw e;
  });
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
  closeEarlySearch();
  const say = failed(e);
  showToast(say.text, 6000, say.reload ? reloadAction() : undefined);
};

function closeEarlySearch() {
  if (!earlyOpen) return;
  earlyOpen = false;
  earlySearchLayer.closed();
  searchPage.held = null;
  document.body.classList.remove('searching');
  list.classList.remove('open');
  list.replaceChildren();
  if (earlySavedPlaceholder !== null) {
    inputs.to.placeholder = earlySavedPlaceholder;
    earlySavedPlaceholder = null;
  }
  inputs.to.blur();
  if (earlyOpener instanceof HTMLElement && earlyOpener.isConnected) earlyOpener.focus({ preventScroll: true });
  earlyOpener = null;
}

function renderEarlyRows() {
  const frag = document.createDocumentFragment();
  const saved = SAVED_PLACES.list();
  if (saved.length) {
    const bar = h('li', 'saved-chips');
    for (const s of saved) {
      const label = s.role === 'home' ? 'Home' : s.role === 'work' ? 'Work' : s.name || s.p.title;
      bar.append(kBtn('', null, () => {
        closeEarlySearch();
        void Promise.all([ensureApp(), ensureSearchTrip()]).then(() => {
          getAppActions()?.showDestinationJourney({
            title: s.p.title, subtitle: s.p.sub, lngLat: s.p.ll, ...(s.p.kanteId && { kanteId: s.p.kanteId }),
          });
        }, warnFailed);
      }, label));
    }
    frag.append(bar);
  }
  const recents = recentHistory(5);
  for (const r of recents) {
    if (r.k !== 'p') continue;
    const p = r.p;
    const li = h('li', 'look-here-row', h('span', 'title', h('span', null, p.title)));
    li.setAttribute('role', 'option');
    li.addEventListener('click', () => {
      closeEarlySearch();
      void Promise.all([ensureApp(), ensureSearchTrip()]).then(() => {
        getAppActions()?.showDestinationJourney({
          title: p.title, subtitle: p.sub, lngLat: p.ll, ...(p.kanteId && { kanteId: p.kanteId }),
        });
      }, warnFailed);
    });
    frag.append(li);
  }
  list.replaceChildren(frag);
  list.classList.add('open');
}

function openEarlySearch(from: Element | null) {
  if (!wrap.querySelector('.look-search-head')) {
    const head = h('div', 'look-search-head', h('h1', null, 'Where to?'),
      kBtn('look-round look-glass', 'Close the search', closeEarlySearch, icon('close', 22)));
    head.dataset.early = '1';
    wrap.prepend(head);
  }
  if (!form.querySelector('.look-field-pin')) {
    const p = h('span', 'look-field-pin', icon('search', 20));
    p.dataset.early = '1';
    form.prepend(p);
  }
  earlyOpen = true;
  earlySearchLayer.open();
  earlyOpener = from instanceof HTMLElement && from !== document.body ? from : document.querySelector<HTMLElement>('.look-strip-go');
  wrap.dataset.field = 'to';
  wrap.dataset.as = 'strip';
  searchState.field = 'to';
  searchPage.held = 'to';
  if (earlySavedPlaceholder === null) earlySavedPlaceholder = inputs.to.placeholder;
  inputs.to.placeholder = 'Stop, place or address';
  document.body.classList.add('searching');
  renderEarlyRows();
  inputs.to.focus();
}

export function openSearch() {
  const from = document.activeElement;
  const actions = getAppActions();
  if (pageMod && actions) {
    pageMod.openedFrom(from);
    actions.uncoverSearch();
    actions.openField('to');
    return;
  }
  openEarlySearch(from);
  void Promise.all([ensureApp(), ensureSearchTrip()]).then(() => {
    const a = getAppActions();
    if (!earlyOpen || !document.body.classList.contains('searching')) {
      earlyOpen = false;
      return;
    }
    const typed = inputs.to.value;
    earlyOpen = false;
    earlySearchLayer.out();
    if (earlySavedPlaceholder !== null) {
      inputs.to.placeholder = earlySavedPlaceholder;
      earlySavedPlaceholder = null;
    }
    pageMod?.openedFrom(earlyOpener ?? from);
    earlyOpener = null;
    a?.uncoverSearch();
    // Blur first if #q is already focused so openField('to') fires the real focus handler (searchLayer.open + render).
    if (document.activeElement === inputs.to) inputs.to.blur();
    a?.openField('to');
    if (typed) {
      inputs.to.value = typed;
      clears.to.classList.add('show');
      inputs.to.setSelectionRange(typed.length, typed.length);
      inputs.to.dispatchEvent(new Event('input', { bubbles: true }));
    }
  }, warnFailed);
}

/** The timetable with nothing in it yet: another start than where you are, or a time first. */
export function openSearchFrom() {
  if (document.body.matches('.plan-open, .following')) return openSearch(); // (the button would swap that trip's ends)
  const run = () => wrap.querySelector<HTMLButtonElement>('#tripBtn')!.click();
  if (pageMod && getAppActions()) return run();
  void Promise.all([ensureApp(), ensureSearchTrip()]).then(run, warnFailed);
}

export function start(host: HTMLElement) {
  hostEl = host;
  wrap.addEventListener('keydown', (e) => {
    if (e.key === 'Escape' && !e.isComposing) {
      e.preventDefault();
      if (earlyOpen) earlySearchLayer.close();
      else LAYERS.of('search').close();
    }
  });
  host.append(h('div', 'look-strip look-glass',
    kBtn('look-strip-go', null, openSearch, icon('pin', 26), h('span', null, 'Where to?')),
    kBtn('look-strip-from', 'Choose where the trip starts', openSearchFrom, icon('turn', 24))));
}
