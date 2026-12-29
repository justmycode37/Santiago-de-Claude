// The page Explore, as the iPhone app's: what is good for today and for the weekend, each with why, when to leave and how long the way is, and the lists behind large
// tiles. docs/explore.md
import { hereLately, whenLocated, fixComing } from '../app/location.ts';
import { map } from '../app/map.ts';
import { h, kBtn } from '../app/sheet.ts';
import { EXTENSIONS } from '../extensions/runtime.ts';
import { LAYERS } from '../layers.ts';
import { nowMs } from '../now.ts';
import { loadRules } from '../rules.ts';
import { SETTINGS } from '../settings.ts';
import { icon } from '../shell/icons.ts';
import { currentPage, onPage } from '../shell/pages.ts';
import { showToast } from '../toast.ts';
import { Cover } from './cover.ts';
import { FILES, NO_DATA, readData, type Data } from './data.ts';
import { LISTS, type List } from './find.ts';
import { ideaScreen } from './idea.ts';
import { HIKES_BY, listScreen, NAME, PLACES_BY } from './list.ts';
import { ADDON, ask, eventsOn, happenings, isRefused, locate, openEvents, ready, settingsWord } from './open.ts';
import {
  credits,
  ofKind,
  ofTile,
  ownPhotos,
  pageOf,
  picks,
  picturedTrips,
  SHELF,
  titleOf,
  underSidebar,
  type Photo,
  type Photos,
  type Pick,
} from './photos.ts';
import { Card, fitName, LOST, named, Poster } from './poster.ts';
import { isSkiSeason, type Kind, type Suggestion } from './rules.ts';
import { ExploreStore } from './store.ts';
import { isOver } from './words.ts';
type Tile = List | 'events';
const MINUTE = 60_000,
  TILE_KIND: Record<Tile, string> = { ski: 'ski', mtb: 'mtb', hikes: 'hike', events: 'event', trips: 'trip' },
  NO_PHOTOS: Photos = { activities: {}, places: {} };
const TILE_ADDON: Partial<Record<Tile, string>> = { ski: 'ski', mtb: 'mtb', hikes: 'hiking', events: 'events' };
async function file<T>(name: string): Promise<T> {
  const r = await fetch(new URL(`explore/${name}.json`, document.baseURI));
  if (!r.ok) throw new Error(`explore/${name}.json: ${r.status}`);
  return r.json() as Promise<T>;
}
export function start(host: HTMLElement) {
  const root = document.documentElement,
    isWide = matchMedia('(min-width: 1000px)'),
    store = new ExploreStore(NO_DATA);
  let photos = NO_PHOTOS,
    loading: Promise<boolean> | null = null,
    made = new Map<string, Pick>(),
    run: AbortController | null = null,
    timer = 0,
    frame = 0;
  const load = () =>
    (loading ??= Promise.all([
      loadRules(),
      file<Photos>('photos'),
      ...FILES.map((f) => file<(string | number)[][]>(f)),
    ]).then(
      ([, p, ...rows]) => {
        photos = p as Photos;
        store.data = readData(Object.fromEntries(FILES.map((f, i) => [f, rows[i] as (string | number)[][]])));
        return true;
      },
      (e) => (console.warn(e), (loading = null), false),
    ));
  const here = (): LngLat => hereLately() ?? (map.getCenter().toArray() as LngLat);

  // The page
  const cover = new Cover((c) => openIdea(c.s, c.el)),
    notes = h('div', 'ex-notes'),
    tiles = h('div', 'ex-tiles'),
    more = shelf('More ideas near you', 'more'),
    later = shelf('For the weekend', 'later');
  const sources = h('div', 'ex-foot'),
    page = h('div', 'ex-page', cover.el, notes, tiles, more.el, later.el, sources),
    over = Object.assign(h('div', 'ex-over'), { hidden: true });
  const tileOf = new Map<Tile, { el: HTMLElement; poster: Poster }>();
  cover.onFront = (id) => {
    store.inFront = id;
  };
  function shelf(title: string, cls: string) {
    const head = h('h2', null, title),
      row = h('div', 'ex-shelf-row'),
      el = Object.assign(h('section', 'ex-shelf ' + cls, head, row), { hidden: true }),
      cards = new Map<string, Card>();
    new ResizeObserver(() => cards.forEach((c) => fitName(c.el))).observe(row);
    return {
      el,
      show(name: string, list: Suggestion[], now: number) {
        head.textContent = name;
        el.hidden = !list.length;
        const ids = new Set(list.map((s) => s.id));
        for (const id of cards.keys()) if (!ids.has(id)) cards.delete(id);
        const els = list.map((s) => {
          const card = cards.get(s.id) ?? new Card(cls, (c) => openIdea(c.s, c.el));
          cards.set(s.id, card);
          card.show(s, made.get(s.id), store.data, now, { sizes: '(min-width: 1000px) 30vw, 300px' });
          return card.el;
        });
        if (els.length !== row.children.length || els.some((e, i) => e !== row.children[i]))
          row.replaceChildren(...els), els.forEach(fitName);
      },
    };
  }
  const tileKinds = (now: number): Tile[] => [isSkiSeason(now) ? 'ski' : 'mtb', 'hikes', 'events', 'trips'];
  const besides = () => new Set(isWide.matches ? underSidebar(photos) : []);
  const opening = (now: number): Photo | null => ofKind(photos, isSkiSeason(now) ? 'ski' : 'hike', now, 0, besides());
  function drawTiles(now: number): Set<string> {
    const first = opening(now),
      used = new Set<string>(),
      kinds = tileKinds(now),
      els = kinds.map((t, i) => {
        const own =
          tileOf.get(t) ??
          ((name, poster = new Poster(name)) => ({
            poster,
            el: kBtn('ex-tile', null, () => void tap(t), poster.el, name),
          }))(h('span', 'ex-tile-name', t === 'events' ? 'Events' : NAME[t]));
        const photo = ofTile(photos, TILE_KIND[t], now, new Set(first ? [first.name] : []));
        tileOf.set(t, own);
        own.poster.show(photo, photo, {
          sizes: '(min-width: 1000px) 25vw, (min-width: 700px) 46vw, 92vw',
          height: i ? 0.5 : 0.3,
        });
        if (photo) used.add(photo.name);
        return own.el;
      });
    if (els.some((e, i) => e !== tiles.children[i])) tiles.replaceChildren(...els);
    return used;
  }
  async function tap(t: Tile) {
    if (t === 'events') return openEvents();
    const addon = TILE_ADDON[t];
    if (!addon || (await ready(addon))) void openList(t);
  }
  function drawNotes() {
    const some = store.cover.length + store.more.length + store.later.length,
      lines: HTMLElement[] = [];
    if (store.isReady && store.isUnanswered && some)
      lines.push(
        h(
          'p',
          null,
          navigator.onLine ? 'How long it takes could not be updated.' : 'Offline: how long it takes is not known.',
        ),
      );
    if (store.isReady && store.isAroundMap)
      lines.push(
        h('p', null, 'From the middle of the map, as your location is not known.'),
        kBtn('ex-locate', null, locate, 'Use my location'),
      );
    if (lines.map((l) => l.textContent).join() !== [...notes.children].map((l) => l.textContent).join())
      notes.replaceChildren(...lines);
    notes.classList.toggle('some', lines.length > 0);
  }
  function draw() {
    const now = nowMs(),
      used = drawTiles(now),
      all = [...store.cover, ...store.more, ...store.later],
      kinds = new Set(all.map((s) => s.kind));
    made = picks(photos, all, now, { before: made, without: new Set([...used, ...besides()]) });
    cover.draw({
      list: store.cover,
      picks: made,
      opening: opening(now),
      data: store.data,
      lack: store.lack,
      isTodayOver: store.isTodayOver,
      now,
      isShown: isShown(),
    });
    drawNotes();
    more.show('More ideas near you', store.more, now);
    later.show(store.isLaterWeekend ? 'For the weekend' : 'Good for tomorrow', store.later, now);
    const by = [
      ...(['ski', 'bike', 'trip'].some((k) => kinds.has(k as Kind)) ? [PLACES_BY] : []),
      ...(kinds.has('hike') ? [HIKES_BY] : []),
    ];
    under();
    if (sources.dataset.by !== by.join())
      sources.replaceChildren(
        ...by.map((b) => h('p', null, b)),
        kBtn('ex-credits-btn', null, openCredits, 'Photo credits'),
      ),
        (sources.dataset.by = by.join());
  }
  const redraw = () => {
    frame ||= requestAnimationFrame(() => {
      frame = 0;
      draw();
    });
  };
  isWide.addEventListener('change', redraw);
  store.onChange = redraw;
  LOST.on = redraw;

  // What lies over it: a list, a suggestion, whose the photos are
  type Over = { el: HTMLElement; focus: () => void; tick?: () => void };
  const stack: { over: Over; from: HTMLElement | null; top: number }[] = [];
  let top = 0;
  function put(next: Over, from = document.activeElement as HTMLElement | null) {
    if (!stack.length) top = host.scrollTop;
    else stack.at(-1)!.top = host.scrollTop;
    stack.push({ over: next, from, top: 0 });
    show();
    next.focus();
  }
  function show() {
    const now = stack.at(-1);
    over.replaceChildren(...(now ? [now.over.el] : []));
    over.hidden = !now;
    page.hidden = !!now;
    over.classList.toggle('is-idea', !!now?.over.el.matches('.ex-idea'));
    host.scrollTop = now ? now.top : top;
    under();
  }
  function pop() {
    const gone = stack.pop();
    show();
    if (gone?.from?.isConnected) gone.from.focus({ preventScroll: true });
  }
  const listLayer = LAYERS.kind('explore-list', {
    within: ['page'],
    close: pop,
    reopen: ({ d }) => LISTS.includes(d as List) && (void openList(d as List, true), true),
  });
  const ideaLayer = LAYERS.kind('explore-idea', {
    within: ['page'],
    close: pop,
    reopen: ({ d }) => {
      const at = d as { s: Suggestion; opened: number } | undefined;
      return (
        !!at?.s?.id && !!at.s.why && !isOver(at.s, at.opened, nowMs()) && (void showIdea(at.s, at.opened, null), true)
      );
    },
  });
  const creditsLayer = LAYERS.kind('explore-credits', {
    within: ['page', 'explore-list'],
    close: pop,
    reopen: () => (void showCredits(), true),
  });
  async function openList(list: List, isAgain = false) {
    const from = document.activeElement as HTMLElement | null;
    if (!(await load())) return void showToast('The list could not be loaded. Check the connection and try again.');
    put(
      listScreen({
        list,
        data: store.data,
        photos,
        here,
        now: nowMs,
        isFree: !!SETTINGS.prefs().stepFree,
        back: () => listLayer.close(),
        credits: openCredits,
      }),
      from,
    );
    if (!isAgain) listLayer.open({ d: list });
  }
  function openIdea(s: Suggestion, from: HTMLElement) {
    const { isAsked: _, ...plain } = s,
      opened = nowMs();
    void showIdea(plain, opened, from);
    ideaLayer.open({ d: { s: plain, opened } });
  }
  async function showIdea(s: Suggestion, opened: number, from: HTMLElement | null) {
    if (!photos.places || photos === NO_PHOTOS) await load();
    const pick = made.get(s.id) ?? picks(photos, [s], nowMs()).get(s.id),
      screen = ideaScreen(s, { data: store.data, pick, now: nowMs, back: () => ideaLayer.close() });
    // (it is for its day: today's goes at midnight)
    put({ ...screen, tick: () => (isOver(s, opened, nowMs()) ? ideaLayer.close() : screen.tick()) }, from);
  }
  function openCredits() {
    void showCredits();
    creditsLayer.open();
  }
  async function showCredits() {
    await load();
    const back = kBtn('ex-back dark', 'Back', () => creditsLayer.close(), icon('back', 24)),
      link = (text: string, href: string) =>
        named(Object.assign(h('a', null, text), { href, target: '_blank', rel: 'noopener noreferrer' }));
    put({
      focus: () => back.focus({ preventScroll: true }),
      el: h(
        'section',
        'ex-credits',
        h('div', 'ex-bar', back, h('h1', null, 'Photo credits')),
        h('p', null, 'All photos are from Wikimedia Commons, cropped and darkened under the words.'),
        h(
          'ul',
          null,
          credits(photos).map((p) =>
            h('li', null, link(titleOf(p), pageOf(p)), named(h('span', null, p.author)), link(p.licence, p.licenceURL)),
          ),
        ),
      ),
    });
  }
  onPage((p) => {
    if (p === 'explore' || !stack.length) return;
    stack.length = 0;
    show();
  });

  // Up to date: as it comes to the front and every minute, things begin and close, and one moves on. What is over it ends the questions to the engine.
  const isShown = () =>
    !document.hidden && currentPage() === 'explore' && !root.hasAttribute('data-busy') && !stack.length;
  async function choose() {
    const mine = (run = new AbortController()),
      { signal } = mine;
    clearTimeout(timer);
    store.turnDay(nowMs());
    redraw();
    if (!(await load()))
      return void (
        signal.aborted ||
        (showToast('The list could not be loaded. Check the connection and try again.'),
        (timer = window.setTimeout(again, 20_000)))
      );
    redraw();
    if (fixComing()) await whenLocated(3000);
    const events = eventsOn() ? await happenings().catch(() => []) : [];
    if (signal.aborted) return;
    const at = hereLately(),
      prefs = SETTINGS.prefs(),
      kinds = new Set<Kind>([
        'trip',
        ...(Object.entries(ADDON) as [Kind, string][]).filter(([, id]) => EXTENSIONS.isOn(id)).map(([k]) => k),
      ]);
    SHELF.isOnline = navigator.onLine && !(navigator as { connection?: { saveData?: boolean } }).connection?.saveData;
    await store.update(
      {
        here: at ?? here(),
        isPosition: !!at,
        kinds,
        isFree: !!(prefs.stepFree || prefs.wheelchair),
        tags: new Set(SETTINGS.eventTags()),
        events,
        options: settingsWord(),
        pictured: (day) => picturedTrips(photos, store.data.trips, day),
        own: (day) => ownPhotos(photos, store.data.trips, day),
      },
      nowMs(),
      { ask, signal, isRefused },
    );
    if (signal.aborted) return;
    redraw();
    timer = window.setTimeout(again, MINUTE);
  }
  /** The round button at the top stands on a photo or on the page, and its glass follows. */
  let underFrame = 0;
  const under = () => {
    underFrame ||= requestAnimationFrame(() => {
      underFrame = 0;
      const b = document.querySelector('.look-menu-btn')?.getBoundingClientRect();
      if (currentPage() === 'explore' && b)
        root.dataset.under = document
          .elementsFromPoint(b.x + b.width / 2, b.y + b.height / 2)
          .some((e) => e.matches('.look-explore .ex-photo'))
          ? 'photo'
          : 'page';
      // (the sidebar asks at every scroll what is under it: here something else has come there)
      host.dispatchEvent(new CustomEvent('scroll', { detail: 'under' }));
    });
  };
  host.addEventListener(
    'scroll',
    (e) => {
      if (!(e instanceof CustomEvent)) under();
    },
    { passive: true },
  );
  document.addEventListener('keydown', (e) => {
    if (
      e.key === 'Escape' &&
      !e.defaultPrevented &&
      stack.length &&
      currentPage() === 'explore' &&
      !root.hasAttribute('data-busy')
    )
      return void over.querySelector<HTMLElement>('.ex-back')?.click();
    if (
      (e.key === 'ArrowLeft' || e.key === 'ArrowRight') &&
      !e.altKey &&
      !e.metaKey &&
      !e.ctrlKey &&
      !e.defaultPrevented &&
      document.activeElement === document.body &&
      isShown()
    )
      cover.by(e.key === 'ArrowRight' ? 1 : -1);
  });
  const again = () => {
    run?.abort();
    if (isShown()) void choose();
  };
  let was = false;
  function look() {
    stack.at(-1)?.over.tick?.();
    const now = isShown();
    under();
    if (now === was) return;
    was = now;
    clearTimeout(timer);
    if (now) {
      // (another try for those photos that could not be had)
      SHELF.missing.clear();
      again();
    } else run?.abort(), store.leave();
  }
  new MutationObserver(look).observe(root, { attributes: true, attributeFilter: ['data-busy', 'data-page'] });
  new MutationObserver(look).observe(over, { attributes: true, attributeFilter: ['hidden'] });
  document.addEventListener('visibilitychange', look);
  // (another language comes into the words later: they are fitted once more)
  new MutationObserver((l) =>
    new Set(l.map((m) => m.target.parentElement?.closest<HTMLElement>('.ex-card, .ex-hero'))).forEach(
      (c) => c && fitName(c),
    ),
  ).observe(host, { subtree: true, characterData: true });
  setInterval(() => stack.at(-1)?.over.tick?.(), 20_000);
  host.append(page, over);
  look();
}
