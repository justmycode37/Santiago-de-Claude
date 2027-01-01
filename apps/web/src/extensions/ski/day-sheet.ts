import { incomingLink } from '../../incoming.ts';
import { LIES, NO_ROOM, map } from '../../app/map.ts';
import { exitCategory } from '../../app/categories.ts';
import { openSaved, planLayer } from '../../app/journey-nav.ts';
import { stopName, fmtTime } from '../../app/journey-steps.ts';
import { fixComing, hereLately, onFix, whenLocated } from '../../app/location.ts';
import { mapBarSpace } from '../../app/map-bar.ts';
import { fitEnds } from '../../app/pill.ts';
import { engineFailure, engineMessage, PLATFORMS, startPlatforms } from '../../app/platforms.ts';
import { endJourney } from '../../app/routing.ts';
import { startMarker } from '../../app/search.ts';
import { Search } from '../../app/search-session.ts';
import { connEnd, connStart } from '../../app/sheet-content.ts';
import {
  bindSheet,
  dismissSheet,
  enterSheet,
  h,
  kBtn,
  kIcon,
  kSaid,
  moveSheet,
  nameSpan,
  restoreSheet,
} from '../../app/sheet.ts';
import { searchState, type JourneyDest } from '../../app/state.ts';
import { sameEnds, setField, setStart, showDestinationJourney, topUiBottom } from '../../app/trip-ends.ts';
import { mk } from '../../dom.ts';
import { KanteJourney, noTimetable, ridesOf, runs, type Journey } from '../../engine-journey.ts';
import { distKm } from '../../geo.ts';
import { lastConnection, type LastConnection } from '../../last-connection.ts';
import { LAYERS } from '../../layers.ts';
import { nowMs } from '../../now.ts';
import { loadRules, rulesNow } from '../../rules.ts';
import { SETTINGS } from '../../settings.ts';
import { sharedQuery } from '../../shared-journey.ts';
import { fromSwiss, nextDay, swissDate, swissHm } from '../../swiss-time.ts';
import { showToast } from '../../toast.ts';
import type { Detent } from '../../util.ts';
import { attrs, type ExtensionContext } from '../host.ts';
import { badges, CLOSE_ICON, fmtMin, type AreaInfo } from '../sport-area.ts';
import { lastStop } from '../sport-core.ts';
import { comparison, findAreas, openToday, plain, usualDay, valleys, type Trip, type Valley } from './day.ts';
import { distM, inBox, type LngLat, type SkiArea } from './route.ts';
import { TRIP } from '../../shell/trip-seam.ts';
/** By lift of the area. `open`: null: no status for it; `at`: when that was (ms), `own`: by the resort's own time, else when LiftRadar read it; `updated`: the oldest of them. */
export interface LiftStatus {
  open: (boolean | null)[];
  at: number[];
  own: boolean[];
  updated: string;
}
export interface DayDeps {
  areas: () => AreaInfo[];
  load: (id: string) => Promise<SkiArea | null>;
  liftNames: Record<string, string>;
  /** Whether Lift busyness is on: else lift status is read only once asked for here. */
  busy: () => boolean;
  status: (id: string, a: SkiArea) => Promise<LiftStatus | null>;
}
type Choice = { v: Valley; trip: Trip; j: Journey | null; home?: LastConnection | 'failed' | null };
type Kept = { id: string; from: JourneyDest | null; day: string; by: string };
type Plan = {
  data: SkiArea;
  start: LngLat;
  day: string;
  by: number;
  soonest: boolean;
  list: Choice[];
  compare: ReturnType<typeof comparison>['compare'];
  picked: Choice | null;
  missed: boolean;
};
const ICON = '<path d="M3 20l6.5-10 3.5 5 2.5-3.5L21 20zM3 7l18-4"/>',
  SIZE_KM = 4;
const PIN =
  '<svg class="pin-art from" viewBox="-2 -2 30 38" aria-hidden="true"><path d="M13 34C10 25 0 20 0 13A13 13 0 0 1 26 13C26 20 16 25 13 34Z"/><circle cx="13" cy="13" r="5"/></svg>';
const BACK_ICON = '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M15 5l-7 7 7 7"/></svg>';
const centre = (a: AreaInfo): LngLat => [(a.b[0] + a.b[2]) / 2, (a.b[1] + a.b[3]) / 2];
export function startDay(ctx: ExtensionContext, deps: DayDeps): void {
  let area: AreaInfo | null = null,
    from: JourneyDest | null = null,
    plan: Plan | null = null,
    req = 0,
    told: Choice | null = null,
    lost = false;
  const asked = new Set<string>(),
    statuses = new Map<string, LiftStatus | null>(),
    mayAsk = (a: AreaInfo) => deps.busy() || asked.has(a.id);
  const statusOf = (a: AreaInfo | null) => (a && mayAsk(a) ? statuses.get(a.id) : undefined);
  const title = Object.assign(mk('b', null, 'Ski day'), { tabIndex: -1 }),
    sub = mk('small', null, 'Where to go up, when to leave, the last way home'),
    body = mk('div', 'ps-body');
  const back = Object.assign(
    kBtn('ps-btn', 'All ski areas', () => areaLayer.close()),
    { innerHTML: BACK_ICON },
  );
  const close = Object.assign(
    kBtn('ps-btn', 'Close', () => layer.close()),
    { innerHTML: CLOSE_ICON },
  );
  const handle = kBtn(
    'sheet-handle',
    null,
    () => settle(shown() === 'full' ? 'low' : detent === 'low' ? 'mid' : 'full'),
    mk('span'),
  );
  const top = h('div', 'ps-top', handle, h('div', 'ps-head', back, h('div', 'ps-title', title, sub), close));
  const sheet = attrs(h('section', 'kj psheet sd-sheet', top, body), { 'aria-label': 'Ski day' });
  const mapFoot = document.querySelector('body > .map-foot');
  if (mapFoot) sheet.prepend(mapFoot.cloneNode(true));
  document.getElementById('searchWrap')!.before(sheet);
  /** Where the day starts: only what is found goes there, as with a stop on the way. */
  const search = new Search(() => 'via');
  const isOpen = () => sheet.classList.contains('open'),
    startAt = () => from?.lngLat ?? hereLately();

  // Its height on a phone: as the place sheet's
  let detent: Detent = 'mid';
  const wide = () => innerWidth >= 700,
    fullTop = () => Math.min(innerHeight - 260, topUiBottom() + 10);
  function heights() {
    const full = fullTop(),
      low = Math.max(full, innerHeight - 168 - mapBarSpace());
    return { low, mid: Math.min(low, Math.max(full, Math.round(innerHeight * 0.4))), full };
  }
  const shown = (): Detent => (detent === 'mid' && ((p) => p.mid === p.full)(heights()) ? 'full' : detent);
  function settle(d: Detent = detent, enter = false) {
    if (d !== detent) body.scrollTop = 0;
    detent = d;
    if (!isOpen()) return;
    const y = heights()[d],
      full = shown() === 'full';
    sheet.dataset.detent = shown();
    handle.setAttribute('aria-label', full ? 'Show more of the map' : 'Show more of the list');
    document.body.classList.remove('sheet-high');
    document.body.classList.toggle('skiday-full', !wide() && y < 176);
    sheet.style.height = wide() ? '' : `${innerHeight - fullTop()}px`;
    if (wide()) sheet.style.transform = '';
    else (enter ? enterSheet : moveSheet)(sheet, y - fullTop());
  }
  const motion = bindSheet({
    el: sheet,
    grip: handle,
    scroll: () => body,
    enabled: () => isOpen() && !wide(),
    current: shown,
    positions: heights,
    drag: (y) => moveSheet(sheet, y - fullTop(), false),
    settle,
    hideAt: () => Math.max(176, topUiBottom() + 56),
  });
  ctx.listen(window, 'resize', () => (motion.dragging() ? motion.remeasure() : settle()));
  ctx.listen(body, 'focusin', (e) => {
    if (isOpen() && !wide() && shown() !== 'full' && (e.target as HTMLElement).matches(':focus-visible'))
      settle('full');
  });

  // The list of areas
  const find = attrs(Object.assign(mk('input', 'sd-search'), { type: 'search', placeholder: 'Search ski areas' }), {
      'aria-label': 'Search ski areas',
    }),
    found = mk('ul');
  const row = (name: string, line: string | Node | null, run: () => void, icon?: Node) =>
    h(
      'li',
      'ps-row',
      kBtn(
        'ps-row-btn',
        null,
        run,
        icon,
        h('span', 'ps-row-text', mk('b', 'ps-name', name), line && h('span', 'ps-line', line)),
      ),
    );
  const areaIcon = () =>
    Object.assign(mk('span', 'sd-row-icon'), {
      innerHTML: `<svg viewBox="0 0 24 24" aria-hidden="true">${ICON}</svg>`,
    });
  let stops: { n: string; at: LngLat[] }[] = [];
  /** The stops' names, for a village's: the areas are found by their own names until the stops are there. */
  const readStops = () =>
    void startPlatforms().then(() => {
      if (!stops.length) stops = [...PLATFORMS].map(([, s]) => ({ n: plain(s.name), at: s.edges.map((e) => e.ll) }));
      if (found.isConnected && plain(find.value)) drawAreas();
    });
  function drawAreas() {
    const q = plain(find.value),
      here = startAt() ?? map.center;
    if (q && !rulesNow()) {
      void loadRules().then(
        () => {
          if (found.isConnected && plain(find.value) === q) drawAreas();
        },
        () => {
          if (plain(find.value) === q) found.replaceChildren(mk('li', 'ps-empty', 'Could not be looked up right now.'));
        },
      );
      return;
    }
    const kmTo = (a: AreaInfo) => distKm(here, centre(a)),
      all = [...deps.areas()].sort((x, y) => kmTo(x) - kmTo(y));
    const list = q
      ? findAreas(all, q, stops).slice(0, 20)
      : all.filter((a) => distKm([a.b[0], a.b[1]], [a.b[2], a.b[3]]) > SIZE_KM).slice(0, 10);
    found.replaceChildren(
      ...(list.length
        ? list.map((a) => row(a.n, `${Math.round(kmTo(a))} km away`, () => openArea(a), areaIcon()))
        : [mk('li', 'ps-empty', 'No ski area by that name.')]),
    );
  }
  find.addEventListener('input', drawAreas);

  // One area: from where, which day, by when
  const field = (label: string, input: HTMLInputElement) => h('label', 'sd-field', mk('span', null, label), input);
  const fromIn = attrs(Object.assign(mk('input', 'sd-search'), { type: 'search', autocomplete: 'off' }), {
      'aria-label': 'From',
    }),
    hits = attrs(mk('ul', 'sd-hits'), { 'aria-live': 'polite' });
  const dayIn = Object.assign(mk('input'), { type: 'date' }),
    byIn = Object.assign(mk('input'), { type: 'time' }),
    said = attrs(mk('div'), { role: 'status' }),
    out = mk('div', 'sd-out');
  const planView = [
    h(
      'div',
      'sd-form',
      Object.assign(mk('div', 'sd-from'), { innerHTML: PIN }),
      hits,
      h('div', 'sd-when', field('Day', dayIn), field('At the lift by', byIn)),
    ),
    said,
    out,
  ];
  planView[0].firstElementChild!.append(fromIn);
  const showFrom = () => {
    Object.assign(fromIn, { value: from?.title ?? '', placeholder: hereLately() ? 'Your location' : 'Where from?' });
    hits.replaceChildren();
  };
  const setFrom = (r: JourneyDest | null) => {
    search.step({ leave: true });
    from = r;
    if (r) title.focus({ preventScroll: true }); // (and a phone's keyboard goes)
    showFrom();
    settle('mid');
    note();
    void compare();
  };
  fromIn.addEventListener('input', () => {
    const text = fromIn.value.trim();
    if (text) return void search.step({ typed: text });
    search.step({ leave: true });
    from || (lost && hereLately()) ? setFrom(null) : hits.replaceChildren();
  });
  search.heard = (go) => {
    const { rows, show } = search,
      pick = (r: JourneyDest) => setFrom({ title: r.title, lngLat: r.lngLat, kanteId: r.kanteId });
    if (!isOpen() || !fromIn.value.trim() || (show.busy && !rows.length)) return;
    if (go) return void (go.of === 'row' && pick(rows[go.i]));
    hits.replaceChildren(
      ...rows.slice(0, 5).map((r) => row(r.title, r.subtitle ? nameSpan(r.subtitle) : null, () => pick(r))),
      ...(rows.length
        ? []
        : [
            mk(
              'li',
              'ps-empty',
              show.say === 'noResults' ? 'No place by that name.' : 'The search does not answer right now.',
            ),
          ]),
    );
  };
  fromIn.addEventListener('keydown', (e) => {
    if (e.key === 'Enter') search.step({ typed: fromIn.value, enter: true });
  });
  for (const x of [dayIn, byIn])
    x.addEventListener('change', () => {
      if (dayIn.value && byIn.value) showFrom(), note(), void compare();
    });

  const say = (text: string, ...more: Node[]) => {
    told = null;
    said.replaceChildren(mk('p', 'sd-say', text));
    out.replaceChildren(...more);
  };
  function stopAt(data: SkiArea) {
    if (!PLATFORMS.size) return () => null;
    const near = [...PLATFORMS].flatMap(([, s]) =>
      s.mode === 'cable'
        ? []
        : s.edges.filter((e) => inBox(e.ll, data.b, 0.01)).map((e) => ({ ll: e.ll, train: s.mode === 'train' })),
    );
    return (p: LngLat) =>
      near.reduce(
        (b, s) => ((m) => ({ m: Math.min(b.m, m), train: b.train || (s.train && m <= 800) }))(distM(s.ll, p)),
        { m: Infinity, train: false },
      );
  }
  const readStatus = (a: AreaInfo, data: SkiArea) => deps.status(a.id, data).then((s) => void statuses.set(a.id, s));
  async function compare(soonest = false) {
    const a = area,
      my = ++req,
      stale = () => my !== req || !isOpen() || ctx.signal.aborted;
    if (!a) return;
    [plan, lost] = [null, false];
    say('Comparing the valley stations…');
    const [data, rules] = await Promise.all([
      deps.load(a.id),
      loadRules().catch(() => null),
      startPlatforms(),
      !from && fixComing() && whenLocated(),
    ]);
    if (stale()) return;
    if (!rules) return say('Could not be looked up right now.');
    const needsDay = !dayIn.value || dayIn.value < swissDate(nowMs());
    if (needsDay || !byIn.value) {
      const [day, by] = usualDay(nowMs());
      if (needsDay) dayIn.value = day;
      byIn.value = by;
      note();
    }
    if (!from && !fromIn.value) showFrom();
    if (!data) return say('The ski area could not be loaded. Check your connection.');
    const start = startAt(),
      day = soonest ? swissDate(nowMs()) : dayIn.value;
    const stations = valleys(data, stopAt(data), undefined, start);
    if (!stations.length) return say('No valley station is known here.');
    if ((lost = !start) || !start) return say('Enter where you start from.');
    const now = nowMs() / 1000,
      by = (soonest ? fromSwiss(nextDay(day, 1), '00:00') : fromSwiss(day, byIn.value)) / 1000,
      morning = Math.max(now, fromSwiss(day, '03:00') / 1000);
    const query = soonest
      ? { mode: 'dep' as const, date: day, time: swissHm(nowMs()) }
      : { mode: 'arr' as const, date: day, time: byIn.value };
    const known = mayAsk(a) ? readStatus(a, data) : null;
    const errors: unknown[] = [],
      got = await Promise.all(
        (by > now ? stations : []).map(async (v) => {
          const o = await KanteJourney.plans(start, { lngLat: v.ll }, query).catch((e) => void errors.push(e));
          const trips =
            o?.list.filter(
              (j) =>
                runs(j) &&
                j.parts.some((p) => p.type === 'ride') &&
                !j.said?.rides.some((r) => r.board?.leftOut || r.alight?.leftOut),
            ) ?? [];
          return { v, trips, walk: o?.walk?.durationS || undefined };
        }),
      );
    if (known) await Promise.race([known, new Promise((r) => setTimeout(r, 3000))]);
    if (stale()) return;
    const { choices: list, compare: rank } = comparison(
      data,
      got,
      morning,
      by,
      SETTINGS.prefs().maxWalkMin * 60,
      soonest,
    );
    if (!list.length) {
      const why = errors.length ? engineFailure(errors[0]) : null;
      if (errors.some(noTimetable)) return say('There is no timetable for that day yet.');
      if (why) return say(engineMessage(why, 'Journeys'));
      const late = day === swissDate(nowMs());
      return say(
        soonest ? 'No way there by public transport today.' : 'You cannot be there by then. Try a later time.',
        ...(late && !soonest
          ? [
              h(
                'div',
                'ps-actions',
                kBtn(
                  'ps-action primary',
                  null,
                  () => {
                    title.focus({ preventScroll: true });
                    void compare(true);
                  },
                  'Plan from now',
                ),
              ),
            ]
          : []),
      );
    }
    const p: Plan = (plan = {
      data,
      start,
      day,
      by,
      soonest,
      list,
      compare: rank,
      picked: null,
      missed: errors.length > 0,
    });
    draw();
    void known?.then(() => redraw(p));
  }

  // The answer
  const stat = (label: string, value: string) => h('div', null, mk('small', null, label), mk('b', null, value));
  const nameOf = (v: Valley, data: SkiArea) =>
    v.name ? nameSpan(v.name) : mk('span', null, deps.liftNames[data.lifts[v.lift].k] || 'Lift');
  /** Found again by `k` after a draw, to keep the focus on it. */
  const keyed = <E extends HTMLElement>(k: string, e: E) => ((e.dataset.k = k), e);
  const info = (icon: Node, ...kids: (Node | null)[]) => h('li', null, icon, h('div', null, ...kids));
  const tap = (k: string, icon: Node, name: string, line: string, run: () => void) =>
    h(
      'li',
      'sd-tap',
      keyed(
        k,
        kBtn(
          'ps-row-btn',
          null,
          run,
          icon,
          h('span', 'ps-row-text', mk('b', null, name), mk('small', null, line)),
          kIcon('right', 18),
        ),
      ),
    );
  const changes = (n: number) => (n === 0 ? 'direct' : n === 1 ? '1 change' : `${n} changes`);
  /** Opens the very journey said here, `j` (null: on foot), as a saved one. From where the plan started: a position too old by now would leave it to the map's centre, among the pistes. */
  let away = false;
  function goTo(from: JourneyDest, to: JourneyDest, j: Journey | null, mode: 'dep' | 'arr', atMs: number) {
    showFrom();
    if (sameEnds(to, from)) return void showToast("Start and destination can't be the same");
    const s = {
      from,
      to,
      mode,
      at: atMs / 1000,
      rides: j ? ridesOf(j) : '',
    };
    if (!(j ? openSaved(s) : setStart(from) && showDestinationJourney(to, false, undefined, { query: sharedQuery(s) })))
      return; // (one that is followed is kept)
    if (from.title === 'Your location') {
      // (no start picked: the field stays empty and says so in your language)
      searchState.tripStart = null;
      setField('from', '');
      startMarker.show(null);
    }
    fitEnds(from.lngLat, to.lngLat);
    away = true;
  }
  /** As the journeys say them: with the walk to the very platform, known a moment after the plan. */
  function timesOf(j: Journey, start: JourneyDest) {
    const was = searchState.tripStart;
    searchState.tripStart = start; // the walk to the first stop starts there; without a start picked in the search, it would at you
    try {
      return { dep: connStart(j), arr: connEnd(j) };
    } finally {
      searchState.tripStart = was;
    }
  }
  const tripOf = (p: Plan, c: Choice) => (c.j ? timesOf(c.j, startOf(p)) : c.trip);
  const saidTimes = (p: Plan) =>
    JSON.stringify(
      p.list.map((c) => [
        tripOf(p, c),
        c.home && c.home !== 'failed' && c.home.last && timesOf(c.home.last, stationOf(p, c)),
      ]),
    );
  let walks = 0;
  function whenWalksKnown(p: Plan) {
    // (nothing tells when: looked for, for 10 s)
    const was = saidTimes(p);
    let left = 20;
    clearInterval(walks);
    walks = window.setInterval(() => {
      if (plan !== p || !left--) return clearInterval(walks);
      if (saidTimes(p) !== was) redraw(p);
    }, 500);
  }
  function homeRow(p: Plan, c: Choice) {
    if (c.home === undefined) {
      c.home = null;
      lastConnection(c.v.ll, { lngLat: p.start, kanteId: from?.kanteId }, p.day)
        .then(
          (x) => {
            c.home = x;
          },
          () => {
            c.home = 'failed';
          },
        )
        .then(() => redraw(p));
    }
    const last = c.home && c.home !== 'failed' ? c.home.last : null;
    if (last && last.dep * 1000 > c.trip.arr)
      return ((t) =>
        tap(
          'home',
          kIcon('nav'),
          `Last way home: leave ${fmtTime(t.dep)}`,
          `home ${fmtTime(t.arr)} · ${fmtMin((t.arr - t.dep) / 1000)} · ${changes(last.transfers)}`,
          () => goTo(stationOf(p, c), startOf(p), last, 'dep', last.dep * 1000),
        ))(timesOf(last, stationOf(p, c)));
    return info(
      kIcon('nav'),
      mk('b', null, 'Last way home'),
      mk(
        'small',
        null,
        !c.home
          ? 'Looking it up…'
          : c.home === 'failed'
            ? 'Could not be looked up right now.'
            : c.home.walk
              ? 'You can walk home.'
              : 'None found that evening.',
      ),
    );
  }
  const startOf = (p: Plan): JourneyDest => from ?? { title: 'Your location', lngLat: p.start };
  const stationOf = (p: Plan, c: Choice): JourneyDest => ({
    title: c.v.name || deps.liftNames[p.data.lifts[c.v.lift].k] || 'Lift',
    lngLat: c.v.ll,
  });
  function liftRow(p: Plan, is: (boolean | null)[]) {
    const a = area!,
      s = statusOf(a),
      none = () =>
        info(
          kIcon('cable'),
          mk('b', null, 'Which lifts are open is not known here'),
          mk('small', null, 'Check with the resort before you go.'),
        );
    if (s === undefined) {
      if (mayAsk(a)) {
        void readStatus(a, p.data).then(() => redraw(p));
        return info(kIcon('cable'), mk('b', null, 'Which lifts are open'), mk('small', null, 'Looking it up…'));
      }
      return tap('lifts', kIcon('cable'), 'Check which lifts are open', 'Asks liftradar.eu.', () => {
        statuses.delete(a.id); // (one kept from before Lift busyness was switched off)
        asked.add(a.id);
        draw();
      });
    }
    if (!s || s.open.every((o) => o === null)) return none();
    const used = s.at.flatMap((t, i) => (is[i] !== null ? [t] : [])),
      today = p.day === swissDate(Date.now());
    const at = used.length ? Math.min(...used) : Date.parse(s.updated),
      credit = `infosnow via LiftRadar · ${s.at.some((t, i) => t === at && !s.own[i]) ? 'read ' : ''}${fmtTime(at)}`;
    if (!used.length)
      return info(
        kIcon('cable'),
        mk('b', null, 'Which lifts will be open is not known yet'),
        mk('small', null, credit),
      );
    const names = (open: boolean) => p.data.lifts.flatMap((l, i) => (is[i] === open && l.n && !l.j ? [l.n] : [])),
      [on, off] = [names(true), names(false)];
    const list = (head: string, ns: string[]) =>
      ns.length
        ? h('p', null, mk('small', null, head), ' ', attrs(mk('span', null, ns.join(' · ')), { translate: 'no' }))
        : null;
    return info(
      kIcon('cable'),
      h(
        'details',
        'sd-lifts',
        keyed(
          'lifts',
          h(
            'summary',
            null,
            mk('span', null, `${on.length} of ${on.length + off.length} lifts open${today ? '' : ' today'}`),
            kIcon('right', 18),
          ),
        ),
        list('Open:', on),
        list('Closed:', off),
      ),
      ...(today ? [] : [mk('small', null, 'What opens on the day you go is not known yet.')]),
      mk('small', null, credit),
    );
  }
  let pressed = false,
    owed = false,
    letGo = 0;
  /** Draws anew by itself, but not under a finger: its drag or tap would be lost with what it is on. */
  const redraw = (p: Plan) => {
    if (plan === p) pressed ? (owed = true) : draw();
  };
  ctx.listen(out, 'touchstart', () => (clearTimeout(letGo), (pressed = true)), { passive: true });
  for (const t of ['touchend', 'touchcancel'] as const)
    ctx.listen(out, t, () => {
      clearTimeout(letGo);
      letGo = window.setTimeout(() => {
        // (the click comes after)
        pressed = false;
        if (owed && plan) draw();
      }, 300);
    });
  function draw() {
    const p = plan;
    owed = false;
    if (!p) return;
    const status = statusOf(area),
      now = Date.now(),
      states = status ? openToday(status, now) : [],
      ranked = status && p.day === swissDate(now) ? p.compare(states) : null,
      list = ranked ? ranked.map(({ lift }) => p.list.find((x) => x.v.lift === lift)!) : p.list,
      c = p.picked ?? list[0],
      at = out.contains(document.activeElement) ? ((document.activeElement as HTMLElement).dataset.k ?? '') : null,
      { v, trip, j } = c,
      stop = j && lastStop(j),
      walkS = j?.parts.at(-1),
      t = tripOf(p, c),
      minutes = (t.arr - t.dep) / 1000;
    const open = !!out.querySelector('details[open]');
    out.replaceChildren(
      h(
        'div',
        'sd-card',
        h('small', null, c === list[0] ? 'Best station to go to' : 'Go to'),
        Object.assign(h('h2', 'ps-card-title', nameOf(v, p.data)), { tabIndex: -1 }),
        h(
          'div',
          'sd-stats',
          stat('Leave', fmtTime(t.dep)),
          stat('At the lift', fmtTime(t.arr)),
          stat(!j ? 'On foot' : trip.changes ? changes(trip.changes) : 'Direct', fmtMin(minutes)),
        ),
        j && h('p', 'sd-ride', ...badges(j).flatMap((b, i) => (i ? [kIcon('right', 14), b] : [b]))),
        stop &&
          h(
            'p',
            'ps-summary',
            nameSpan(stopName(stop)),
            ...(walkS?.type === 'walk' && walkS.durationS >= 60
              ? [' · ', mk('span', null, `then ${fmtMin(walkS.durationS)} on foot`)]
              : []),
          ),
        ranked?.some((x) => x.lift === v.lift && x.shut)
          ? ((s) => mk('p', 'sd-shut', `Closed ${s.own[v.lift] ? 'as of' : 'when read at'} ${fmtTime(s.at[v.lift])}.`))(
              statuses.get(area!.id)!,
            )
          : null,
      ),
      h(
        'div',
        'ps-actions',
        keyed(
          'go',
          kBtn(
            'ps-action primary',
            null,
            () => goTo(startOf(p), stationOf(p, c), j, p.soonest ? 'dep' : 'arr', p.soonest ? nowMs() : p.by * 1000),
            'Show the journey',
          ),
        ),
      ),
      h('ul', 'ps-info', liftRow(p, states), homeRow(p, c)),
      p.missed ? mk('p', 'sd-say', 'Not every station could be compared.') : '',
      ...(list.length > 1
        ? [
            mk('h2', 'sd-h', 'Other stations'),
            h(
              'ul',
              null,
              ...list.flatMap((x) =>
                x === c
                  ? []
                  : [
                      h(
                        'li',
                        'ps-row',
                        keyed(
                          `${x.v.lift}`,
                          kBtn(
                            'ps-row-btn',
                            null,
                            () => {
                              p.picked = x;
                              draw();
                              body.scrollTop = 0;
                            },
                            h(
                              'span',
                              'ps-row-text',
                              h('b', 'ps-name', nameOf(x.v, p.data)),
                              mk(
                                'span',
                                'ps-line',
                                `Leave ${fmtTime(tripOf(p, x).dep)} · at the lift ${fmtTime(tripOf(p, x).arr)} · ${x.j ? changes(x.trip.changes) : 'on foot'}`,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
              ),
            ),
          ]
        : []),
    );
    whenWalksKnown(p);
    if (told !== c) said.replaceChildren(h('span', 'sr-only', kSaid('Go to'), ' ', nameOf(v, p.data)));
    told = c;
    if (open) out.querySelector('details')?.setAttribute('open', '');
    if (at !== null)
      (out.querySelector<HTMLElement>(`[data-k="${at}"]`) ?? out.querySelector('h2'))?.focus({ preventScroll: true });
  }

  // Opening and closing
  const refill = (...kids: Node[]) => {
    const held = sheet.contains(document.activeElement);
    body.replaceChildren(...kids);
    if (held) title.focus({ preventScroll: true });
  };
  function showList() {
    [area, plan, req, title.textContent, title.translate, back.hidden, sub.hidden] = [
      null,
      null,
      req + 1,
      'Ski day',
      true,
      true,
      false,
    ];
    refill(h('div', 'sd-form', find), found);
    drawAreas();
    settle('mid');
  }
  const fitArea = (a: AreaInfo) =>
    map.fly(
      {
        ...map.fitting(
          [
            [a.b[0], a.b[1]],
            [a.b[2], a.b[3]],
          ],
          {
            free: wide()
              ? { top: 90, bottom: 40, left: 460, right: 60 }
              : { top: topUiBottom() + 16, left: 20, right: 20, bottom: innerHeight * 0.6 + 16 },
            room: NO_ROOM,
          },
        ),
        pitch: LIES,
      },
      700,
    );
  function showArea(a: AreaInfo) {
    [area, title.textContent, title.translate, back.hidden, sub.hidden, body.scrollTop] = [
      a,
      a.n,
      false,
      false,
      true,
      0,
    ];
    dayIn.min = swissDate(nowMs());
    showFrom();
    refill(...planView);
    settle('mid');
    fitArea(a);
    void compare();
  }
  function openArea(a: AreaInfo) {
    showArea(a);
    note();
  }
  const show = () => {
    away = false;
    restoreSheet(sheet);
    sheet.classList.add('open');
    document.body.classList.add('skiday-open');
    showList();
    readStops();
    settle('mid', true);
  };
  const layer = ctx.layer('skiday', {
    close() {
      req++;
      plan = null;
      search.step({ leave: true });
      motion.reset();
      dismissSheet(sheet, () => {});
      sheet.classList.remove('open');
      document.body.classList.remove('skiday-open', 'skiday-over', 'skiday-full', 'sheet-high');
    },
    reopen: () => (show(), true),
  });
  const areaLayer = ctx.layer('skiday-area', {
    within: ['skiday'],
    close: () => {
      if (layer.isOpen()) showList();
    },
    reopen(p) {
      const d = (p.d || {}) as Partial<Kept>,
        a = deps.areas().find((x) => x.id === d.id);
      if (!a) return false;
      [from, dayIn.value, byIn.value] = [d.from ?? null, d.day ?? '', d.by ?? ''];
      return (showArea(a), true);
    },
  });
  // (#skiday/<area>, or with a day of its own: #skiday/<area>/2027-01-16)
  ctx.readAddress(30, (url) => {
    const link = incomingLink(url.hash);
    return link?.kind === 'skiDay'
      ? [
          { k: 'skiday', part: {} },
          {
            k: 'skiday-area',
            part: { d: { id: link.id, from: searchState.tripStart, day: link.day ?? '', by: '' } satisfies Kept },
          },
        ]
      : [];
  });
  /** What a reload opens again. */
  const note = () => {
    if (area) areaLayer.open({ d: { id: area.id, from, day: dayIn.value, by: byIn.value } satisfies Kept });
  };
  ctx.contribute('search.categories', {
    key: 'skiday',
    label: 'Ski day',
    subtitle: 'Where to go up, when to leave, the last way home',
    icon: { color: 'var(--navy)', svg: ICON },
    enter() {
      exitCategory();
      from = searchState.tripStart;
      if (layer.isOpen()) layer.close(); // (and opened again, on top of Hikes)
      if (planLayer.isOpen() && !TRIP.look?.goesOn()) endJourney(); // (its layer would stay under this one: Back from a journey opened here comes back here)
      show();
      layer.open();
    },
  });
  // (left open over night: yesterday's lifts go, today's are read)
  ctx.listen(document, 'visibilitychange', () => {
    if (document.visibilityState !== 'visible' || !plan) return;
    const p = plan,
      a = area!;
    for (const c of p.list) if (c.home === 'failed') c.home = undefined;
    draw();
    if (mayAsk(a)) void readStatus(a, p.data).then(() => redraw(p));
  });
  // (it and Hikes: only the one opened last shows)
  ctx.onDispose(
    LAYERS.onChange(() =>
      ((top) => {
        if (/^(skiday|hike)/.test(top)) document.body.classList.toggle('skiday-over', top.startsWith('skiday'));
        if (top !== 'skiday-area' || !away) return;
        away = false; // (back from a journey: the map shows the area again, and the walks not known before are looked up again)
        if (area) fitArea(area);
        if (plan) redraw(plan);
      })(LAYERS.top() ?? ''),
    ),
  );
  // (after the listeners the position is kept; not while a start is being typed)
  ctx.onDispose(
    onFix(() =>
      setTimeout(() => {
        if (lost && !from && !fromIn.value.trim() && isOpen() && hereLately()) showFrom(), void compare();
      }),
    ),
  );
  ctx.onDispose(() => {
    search.step({ leave: true });
    clearInterval(walks);
    sheet.remove();
    document.body.classList.remove('skiday-open', 'skiday-over', 'skiday-full');
  });
}
