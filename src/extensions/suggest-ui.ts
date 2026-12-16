// Suggested add-ons, on the page: the small card (suggest.css) and where each context is seen. The rules, what is
// kept and the contexts as plain functions are suggest.ts (tested in tools/test_suggest.mts); this part only looks at
// the page and calls them, and "Get" is the add-on host's install, as on the Add-ons page.
//
// Core reaches the page's parts through the extension points, so it does here too (it contributes an item to
// 'journey.planned' as an add-on would; an item that throws is left out, slots.ts). A board's opening is heard through
// platforms.ts' onBoardOpened, which only reads (an item of 'platform.views' would close the board on show). Nothing
// here is an add-on: it works with none installed, which is when it is wanted.
import { announce } from '../announce.ts';
import { journey } from '../app/state.ts';
import { journeyProgress } from '../app/tracking.ts';
import { map } from '../app/map.ts';
import { onBoardOpened, platformPopup } from '../app/platforms.ts';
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
  type Answer, type Area, type Following, type Offer, type SuggestId,
} from './suggest.ts';
import type { createHost } from './host.ts';

type Host = ReturnType<typeof createHost>;
/** Where a card's moment came from, and so what ends it: a stop's board (it closes), a journey (it ends), a trip
 *  followed (the following ends). The others (the map in an area, a search, a setting) have no end of their own. */
type Source = 'board' | 'journey' | 'following' | null;

/** A card left alone this long goes, counted as a ✕. */
const LEFT_MS = 20_000;
/** While a card is on show, how often it is asked whether its moment is still quiet (a trip followed moves on). */
const RECHECK_MS = 2000;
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
  let settingsOpen = false;

  function show(offer: Offer, done: (answer: Answer) => void): () => boolean {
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
    let seen = false;
    /** Where the focus was before it came into the card: it goes back there as the card goes. */
    let cameFrom: HTMLElement | null = null;
    const arm = () => { clearTimeout(timer); timer = setTimeout(() => answer('ignored'), LEFT_MS); };
    const remove = () => {
      clearTimeout(timer);
      const had = el.contains(document.activeElement);
      el.classList.add('leaving');
      setTimeout(() => el.remove(), 260);
      if (had && cameFrom?.isConnected && !cameFrom.closest('[inert]')) cameFrom.focus({ preventScroll: true });
      else if (had) (document.activeElement as HTMLElement | null)?.blur();
      return seen;
    };
    const answer = (a: Answer) => { remove(); done(a); };
    get.addEventListener('click', () => answer('get'));
    later.addEventListener('click', () => answer('not-now'));
    never.addEventListener('click', () => answer('never'));
    x.addEventListener('click', () => answer('x'));
    // read at its own pace: the clock waits while a finger or the focus is on the card
    el.addEventListener('pointerdown', () => clearTimeout(timer));
    const fingerUp = () => { if (!el.contains(document.activeElement)) arm(); };
    el.addEventListener('pointerup', fingerUp);
    el.addEventListener('pointercancel', fingerUp);
    el.addEventListener('focusin', (e) => {
      clearTimeout(timer);
      const from = e.relatedTarget as HTMLElement | null;
      if (from && !el.contains(from)) cameFrom = from;
    });
    el.addEventListener('focusout', (e) => { if (!el.contains(e.relatedTarget as Node | null)) arm(); });
    // Escape is the ✕ of this card only: not also of the board under it (platforms.ts closes one on Escape)
    el.addEventListener('keydown', (e) => {
      if (e.key !== 'Escape') return;
      e.preventDefault();
      e.stopPropagation();
      answer('x');
    });

    document.body.append(el);
    void loadCss().then(() => {
      if (!el.isConnected || el.classList.contains('leaving')) return;
      el.hidden = false;
      seen = true;
      announce(['Suggestion.', offer.title, offer.text]);
      arm();
    });
    return remove;
  }

  async function get(id: SuggestId): Promise<void> {
    try {
      await host.install(id);
    } catch (e) {
      showToast('The add-on could not be downloaded.', 5000);
      throw e;
    }
    // installed; whether it started is the host's to say (the same words as the Add-ons page)
    const status = host.get(id)?.status;
    if (status === 'on' || status === 'starting') showToast('The add-on is on. Settings › Add-ons switches it off.', 5000);
    else if (status === 'waiting') showToast('The add-on is installed. It starts once the Kante engine answers.', 5000);
    else showToast('The add-on is installed but could not start. Settings › Add-ons says why.', 6000);
  }

  const suggester = createSuggester({
    now: nowMs,
    unavailable: (id) => {
      const x = host.get(id);
      return !x || x.installed || x.status === 'unsupported';
    },
    // the introduction (and the visit it came in), Settings open, a trip's boarding and getting off; following a
    // trip, only the AR camera's card, which is for that
    quiet: (id) => {
      if (introVisit || !!html.dataset.onboarding || settingsOpen) return true;
      const f = following();
      return critical(f) || (!!f && id !== 'ar');
    },
    show,
    get,
  });
  /** What ends the card on show. */
  let source: Source = null;
  const offer = (id: SuggestId, from: Source = null): boolean => {
    const shown = suggester.offer(id);
    if (shown) source = from;
    return shown;
  };
  /** That moment is over: the card that came from it goes (not the user's answer). */
  const over = (from: Exclude<Source, null>) => { if (suggester.current && source === from) suggester.withdraw(); };
  /** The map is on its own: no journey on show, no board, search, Settings or other layer over it. */
  const idle = () => !body.classList.contains('journey-mode') && !LAYERS.top();

  // ---- 3D stations: a journey that changes in a modelled station, or the board of one ----
  let counted: string | null = null;
  SLOTS.add('journey.planned', ({ steps }) => {
    // the fare optimizer, after a few journeys: each destination counts once, in a row
    const dest = journey.dest?.title ?? null;
    if (dest && dest !== counted) {
      counted = dest;
      const n = suggester.planned();
      if (faresReady(n)) offer('fares', 'journey');
    }
    if (steps.some((st) => st.type === 'change' && s3Plan(st))) offer('station-3d', 'journey');
  });
  // (a board opened: heard as it is, read only; an item of the 'platform.views' slot would close the board on show)
  onBoardOpened((uic) => {
    if (source === 'board') over('board'); // (another stop's board took its place)
    if (Station3D.has(uic)) offer('station-3d', 'board');
  });
  platformPopup.on('close', () => over('board'));

  // ---- Ski areas and mountain biking: the map is in an area, in its season, close up ----
  // (each list, 11 kB for the bikes and 19 kB for skiing, is fetched once a visit, and only when the map is idle, close
  // up and a card could show; the browser keeps it. A list that did not come is asked for again next time.)
  const areas = new Map<'ski' | 'mtb', Promise<Area[]>>();
  const areasOf = (id: 'ski' | 'mtb') => {
    if (!areas.has(id)) {
      areas.set(id, fetch(new URL(`${id}/areas.json`, document.baseURI)).then((r) => {
        if (!r.ok) throw new Error(String(r.status));
        return r.json() as Promise<Area[]>;
      }).catch(() => { areas.delete(id); return []; }));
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
  // (the form's submit, heard first: a phone's keyboard sends the form, with no Enter key; trip-ends.ts searches on it)
  const q = document.getElementById('q') as HTMLInputElement | null;
  const form = document.getElementById('searchForm');
  const searched = () => {
    const a = document.activeElement;
    const text = a instanceof HTMLInputElement && form?.contains(a) ? a.value : q?.value ?? '';
    if (isHikeTerm(text)) offer('hiking');
  };
  form?.addEventListener('submit', searched, true);
  q?.addEventListener('keydown', (e) => { if (e.key === 'Enter' && !form) searched(); });

  // ---- AR camera: following a trip on a phone, while there is time ----
  // The page's class changes are heard once each: following started or ended, a journey on show or not. A card on
  // show is asked again as they change, and every few seconds while it is there (the trip moves on by itself).
  const coarse = () => !!window.matchMedia && matchMedia('(pointer: coarse)').matches;
  let wasFollowing = body.classList.contains('following');
  let wasJourney = body.classList.contains('journey-mode');
  let arTimer: ReturnType<typeof setTimeout> | undefined;
  new MutationObserver(() => {
    const now = body.classList.contains('following');
    if (now !== wasFollowing) {
      wasFollowing = now;
      clearTimeout(arTimer);
      if (now && coarse()) arTimer = setTimeout(() => { if (body.classList.contains('following')) offer('ar', 'following'); }, 2000);
      if (!now) over('following');
    }
    const jm = body.classList.contains('journey-mode');
    if (jm !== wasJourney) { wasJourney = jm; if (!jm) over('journey'); }
    suggester.recheck();
  }).observe(body, { attributes: true, attributeFilter: ['class'] });
  // the introduction opened again (Settings › Show the introduction again)
  new MutationObserver(() => suggester.recheck()).observe(html, { attributes: true, attributeFilter: ['data-onboarding'] });
  setInterval(() => { if (suggester.current) suggester.recheck(); }, RECHECK_MS);

  // ---- Settings: no card over it (it makes the page behind it inert); its own switch is answered as it closes ----
  let newcomerSwitched = false;
  SETTINGS.onOpen(() => { settingsOpen = true; suggester.withdraw(); });
  SETTINGS.onClose(() => {
    settingsOpen = false;
    if (newcomerSwitched) { newcomerSwitched = false; if (SETTINGS.prefs().newcomer) setTimeout(() => offer('events'), 600); }
  });

  // ---- Community events: "New to Switzerland" is on ----
  SETTINGS.onChange((patch) => {
    if (patch.newcomer !== true) return;
    if (settingsOpen) newcomerSwitched = true;
    else offer('events');
  });
  if (SETTINGS.prefs().newcomer) setTimeout(() => offer('events'), 4000);
}
