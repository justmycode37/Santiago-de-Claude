// Suggested add-ons, on the page: the small card (suggest.css) and where each context is seen. The rules, what is
// kept and the contexts as plain functions are suggest.ts (tested in tools/test_suggest.mts); this part only looks at
// the page and calls them, and "Get" is the add-on host's install, as on the Add-ons page.
//
// Core reaches the page's parts through the extension points, so it does here too (it contributes the items of
// 'journey.planned' and 'platform.views' as an add-on would; an item that throws is left out, slots.ts). Nothing here
// is an add-on: it works with none installed, which is when it is wanted.
import { announce } from '../announce.ts';
import { journey } from '../app/state.ts';
import { journeyProgress } from '../app/tracking.ts';
import { map } from '../app/map.ts';
import { s3Plan } from '../app/station-walk.ts';
import type { JourneyStep } from '../app/journey-steps.ts';
import { mk } from '../dom.ts';
import { LAYERS } from '../layers.ts';
import { nowMs } from '../now.ts';
import { SETTINGS } from '../settings.ts';
import { Station3D } from '../station3d.ts';
import { showToast } from '../toast.ts';
import { setIcon } from './settings-ui.ts';
import { SLOTS } from './slots.ts';
import {
  areaContext, createSuggester, critical, faresReady, isHikeTerm, skiMonth,
  type Area, type Following, type Offer, type SuggestId,
} from './suggest.ts';
import type { createHost } from './host.ts';

type Host = ReturnType<typeof createHost>;
type Answer = 'get' | 'not-now' | 'never' | 'x' | 'ignored';

/** A card left alone this long goes, counted as a ✕. */
const LEFT_MS = 20_000;
const body = document.body;
const html = document.documentElement;
// The visit the introduction was shown on (the <head> marked the page before this module ran): the app has just been
// met, and what it opens by itself (the nearest board) is no place for a suggestion on top. The next visit may have one.
const introVisit = !!html.dataset.onboarding;

const X_ICON = '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M6 6l12 12M18 6L6 18" /></svg>';
let cssPromise: Promise<unknown> | null = null;
function loadCss(): Promise<unknown> {
  if (!cssPromise) cssPromise = new Promise((resolve) => {
    const link = document.createElement('link');
    link.rel = 'stylesheet';
    link.href = 'suggest.css'; // next to index.html
    link.onload = link.onerror = resolve; // (a card without its styles is still a card: it is just plain)
    document.head.append(link);
  });
  return cssPromise;
}

/** The trip being followed, as suggest.ts' critical() asks for it: null when none is. */
function following(): Following | null {
  if (!body.classList.contains('following') && !body.classList.contains('vehicle-following')) return null;
  const p = journeyProgress();
  const st: JourneyStep | undefined = p ? journey.steps[p.i] : undefined;
  if (!st || st.type === 'ride') return { on: 'ride', toDeparture: null };
  const dep = st.nextRide?.t0;
  return { on: 'foot', toDeparture: dep == null ? null : dep - nowMs() };
}

/** Starts the suggestions (runtime.ts, once the add-ons have started). */
export function startSuggestions(host: Host): void {
  let card: HTMLElement | null = null;

  function show(offer: Offer, done: (answer: Answer) => void): () => void {
    const m = host.get(offer.id)!.manifest;
    const el = mk('section', 'sg');
    el.hidden = true; // (until its styles are there)
    el.setAttribute('role', 'region');
    el.setAttribute('aria-label', 'Suggested add-on');
    const text = mk('div', 'sg-text');
    text.append(mk('b', null, offer.title), mk('span', null, offer.text));
    const x = mk('button', 'sg-x');
    x.type = 'button';
    x.setAttribute('aria-label', 'Close');
    x.innerHTML = X_ICON;
    const acts = mk('div', 'sg-acts');
    const get = mk('button', 'sg-get', 'Get');
    const later = mk('button', 'sg-quiet', 'Not now');
    const never = mk('button', 'sg-quiet', 'Never');
    for (const b of [get, later, never]) b.type = 'button';
    acts.append(get, later, never);
    el.append(setIcon(m.icon), text, x, acts);

    let timer: ReturnType<typeof setTimeout> | undefined;
    const arm = () => { clearTimeout(timer); timer = setTimeout(() => answer('ignored'), LEFT_MS); };
    const remove = () => {
      clearTimeout(timer);
      if (card === el) card = null;
      el.classList.add('leaving');
      setTimeout(() => el.remove(), 260);
    };
    const answer = (a: Answer) => { remove(); done(a); };
    get.addEventListener('click', () => answer('get'));
    later.addEventListener('click', () => answer('not-now'));
    never.addEventListener('click', () => answer('never'));
    x.addEventListener('click', () => answer('x'));
    // read at its own pace: the clock waits while a finger or the focus is on the card
    el.addEventListener('pointerdown', () => clearTimeout(timer));
    el.addEventListener('focusin', () => clearTimeout(timer));
    el.addEventListener('focusout', arm);
    el.addEventListener('keydown', (e) => { if (e.key === 'Escape') answer('x'); });

    card = el;
    document.body.append(el);
    void loadCss().then(() => {
      if (card !== el) return;
      el.hidden = false;
      announce(['Suggestion.', offer.title, offer.text]);
      arm();
    });
    return remove;
  }

  async function get(id: SuggestId): Promise<void> {
    try {
      await host.install(id);
      showToast('The add-on is on. Settings › Add-ons switches it off.', 5000);
    } catch (e) {
      showToast('The add-on could not be downloaded.', 5000);
      throw e;
    }
  }

  const suggester = createSuggester({
    now: nowMs,
    unavailable: (id) => {
      const x = host.get(id);
      return !x || x.installed || x.status === 'unsupported';
    },
    // the introduction (and the visit it came in), or a trip's boarding and getting off
    quiet: () => introVisit || !!html.dataset.onboarding || critical(following()),
    show,
    get,
  });
  /** What the card on show is for, to take it away when that is over. */
  let forContext: SuggestId | null = null;
  const offer = (id: SuggestId): boolean => {
    const shown = suggester.offer(id);
    if (shown) forContext = id;
    return shown;
  };
  const contextOver = (id: SuggestId) => { if (forContext === id) suggester.withdraw(); };
  const idle = () => !body.classList.contains('journey-mode');

  // ---- 3D stations: a journey that changes in a modelled station, or the board of one ----
  let counted: string | null = null;
  SLOTS.add('journey.planned', ({ steps }) => {
    // the fare optimizer, after a few journeys: each destination counts once, in a row
    const dest = journey.dest?.title ?? null;
    if (dest && dest !== counted) {
      counted = dest;
      const n = suggester.planned();
      if (faresReady(n)) offer('fares');
    }
    if (steps.some((st) => st.type === 'change' && s3Plan(st))) offer('station-3d');
  });
  SLOTS.add('platform.views', ({ uic }) => {
    // (drawn as a board opens: an item that draws nothing, but sees that a modelled station's is open)
    if (Station3D.has(uic)) offer('station-3d');
    return null;
  });
  LAYERS.onChange(() => { if (LAYERS.top() !== 'popup') contextOver('station-3d'); });

  // ---- Ski areas and mountain biking: the map is in an area, in its season, close up ----
  const areas = new Map<'ski' | 'mtb', Promise<Area[]>>();
  const areasOf = (id: 'ski' | 'mtb') => {
    if (!areas.has(id)) {
      areas.set(id, fetch(new URL(`${id}/areas.json`, document.baseURI)).then((r) => (r.ok ? r.json() : []), () => []).catch(() => []));
    }
    return areas.get(id)!;
  };
  let looking: ReturnType<typeof setTimeout> | undefined;
  map.on('moveend', () => {
    clearTimeout(looking);
    looking = setTimeout(async () => {
      const id = skiMonth(nowMs()) ? 'ski' : 'mtb';
      if (!idle() || map.isMoving() || !suggester.can(id) || map.getZoom() < 13) return; // (the list is fetched only for a card that could show)
      const list = await areasOf(id);
      const c = map.getCenter();
      const found = areaContext([c.lng, c.lat], map.getZoom(), nowMs(), id === 'ski' ? list : [], id === 'mtb' ? list : []);
      if (found && idle() && !map.isMoving()) offer(found);
    }, 1500);
  });

  // ---- Hiking: a search that asks for a hike ----
  const q = document.getElementById('q') as HTMLInputElement | null;
  q?.addEventListener('keydown', (e) => { if (e.key === 'Enter' && isHikeTerm(q.value)) offer('hiking'); });

  // ---- AR camera: following a trip on a phone, while there is time ----
  const coarse = () => !!window.matchMedia && matchMedia('(pointer: coarse)').matches;
  new MutationObserver(() => {
    if (body.classList.contains('following')) { if (coarse()) setTimeout(() => { if (body.classList.contains('following')) offer('ar'); }, 2000); }
    else contextOver('ar');
  }).observe(body, { attributes: true, attributeFilter: ['class'] });

  // ---- Community events: "New to Switzerland" is on ----
  SETTINGS.onChange((patch) => { if (patch.newcomer === true) offer('events'); });
  if (SETTINGS.prefs().newcomer) setTimeout(() => offer('events'), 4000);

}
