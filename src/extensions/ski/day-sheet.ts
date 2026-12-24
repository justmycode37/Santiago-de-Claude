import { map } from '../../app/map.ts';
import { exitCategory } from '../../app/categories.ts';
import { planLayer } from '../../app/journey-nav.ts';
import { stopName, fmtTime } from '../../app/journey-steps.ts';
import { fixComing, hereLately, onFix, whenLocated } from '../../app/location.ts';
import { engineFailure, engineMessage, PLATFORMS, startPlatforms } from '../../app/platforms.ts';
import { endJourney } from '../../app/routing.ts';
import { searchKante, fold } from '../../app/search-places.ts';
import { h, kBtn, kIcon, kSaid, nameSpan } from '../../app/sheet.ts';
import { searchState, type JourneyDest } from '../../app/state.ts';
import { sameEnds, setStart, showDestinationJourney } from '../../app/trip-ends.ts';
import { mk } from '../../dom.ts';
import { KanteJourney, noTimetable, runs, type Journey } from '../../engine-journey.ts';
import { distKm } from '../../geo.ts';
import { lastConnection, type LastConnection } from '../../last-connection.ts';
import { LAYERS } from '../../layers.ts';
import { nowMs } from '../../now.ts';
import { SETTINGS } from '../../settings.ts';
import { fromSwiss, nextDay, swissDate, swissHm, swissParts } from '../../swiss-time.ts';
import { showToast } from '../../toast.ts';
import { attrs, type ExtensionContext } from '../host.ts';
import { badges, CLOSE_ICON, fmtMin, type AreaInfo } from '../sport-area.ts';
import { lastStop, liftHours } from '../sport-core.ts';
import { pickTrip, rankTrips, shutAt, valleys, type Trip, type Valley } from './day.ts';
import { distM, inBox, type LngLat, type SkiArea } from './route.ts';
/** By lift of the area. `open`: null: no status for it; `at`: when that was (ms); `updated`: the oldest of them. */
export interface LiftStatus { open: (boolean | null)[]; at: number[]; updated: string }
export interface DayDeps {
  areas: () => AreaInfo[]; load: (id: string) => Promise<SkiArea | null>; liftNames: Record<string, string>;
  /** Whether Lift busyness is on: else lift status is read only once asked for here. */
  busy: () => boolean; status: (id: string, a: SkiArea) => Promise<LiftStatus | null>;
}
type Choice = { v: Valley; trip: Trip; j: Journey | null; far: boolean; home?: LastConnection | 'failed' | null };
type Kept = { id: string; from: JourneyDest | null; day: string; by: string };
type Plan = { data: SkiArea; start: LngLat; day: string; soonest: boolean; list: Choice[]; picked: Choice | null; missed: boolean };
const ICON = '<path d="M3 20l6.5-10 3.5 5 2.5-3.5L21 20zM3 7l18-4"/>', SIZE_KM = 4;
const BACK_ICON = '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M15 5l-7 7 7 7"/></svg>';
const centre = (a: AreaInfo): LngLat => [(a.b[0] + a.b[2]) / 2, (a.b[1] + a.b[3]) / 2];
export function startDay(ctx: ExtensionContext, deps: DayDeps): void {
  let area: AreaInfo | null = null, from: JourneyDest | null = null, plan: Plan | null = null, req = 0, typing = 0, hitsFor = '', told: Choice | null = null, lost = false;
  const asked = new Set<string>(), statuses = new Map<string, LiftStatus | null>(), mayAsk = (a: AreaInfo) => deps.busy() || asked.has(a.id);
  const statusOf = (a: AreaInfo | null) => (a && mayAsk(a) ? statuses.get(a.id) : undefined);
  const title = Object.assign(mk('b', null, 'Ski day'), { tabIndex: -1 }), body = mk('div', 'ps-body');
  const back = Object.assign(kBtn('ps-btn', 'All ski areas', () => areaLayer.close()), { innerHTML: BACK_ICON });
  const close = Object.assign(kBtn('ps-btn', 'Close', () => layer.close()), { innerHTML: CLOSE_ICON });
  const sheet = attrs(h('section', 'kj psheet sd-sheet', h('div', 'ps-top', h('div', 'ps-head', back, h('div', 'ps-title', title), close)), body),
    { 'aria-label': 'Ski day' });
  const mapFoot = document.querySelector('body > .map-foot');
  if (mapFoot) sheet.prepend(mapFoot.cloneNode(true));
  document.getElementById('searchWrap')!.before(sheet);
  const isOpen = () => sheet.classList.contains('open'), startAt = () => from?.lngLat ?? hereLately();

  // The list of areas
  const find = attrs(Object.assign(mk('input', 'sd-search'), { type: 'search', placeholder: 'Search ski areas' }), { 'aria-label': 'Search ski areas' }), found = mk('ul');
  const row = (name: string, line: string | Node | null, run: () => void, ...more: (Node | null)[]) => h('li', 'ps-row', kBtn('ps-row-btn', null, run,
    h('span', 'ps-row-text', mk('b', 'ps-name', name), line && h('span', 'ps-line', line)), ...more));
  function drawAreas() {
    const q = fold(find.value.trim()), here = startAt() ?? map.getCenter().toArray() as LngLat;
    const list = deps.areas().filter((a) => (q ? fold(a.n).includes(q) : distKm([a.b[0], a.b[1]], [a.b[2], a.b[3]]) > SIZE_KM))
      .map((a) => ({ a, km: distKm(here, centre(a)) })).sort((x, y) => x.km - y.km).slice(0, q ? 20 : 10);
    found.replaceChildren(...(list.length ? list.map(({ a, km }) => row(a.n, `${Math.round(km)} km away`, () => openArea(a)))
      : [mk('li', 'ps-empty', 'No ski area by that name.')]));
  }
  find.addEventListener('input', drawAreas);

  // One area: from where, which day, by when
  const field = (label: string, input: HTMLInputElement) => h('label', 't-field', mk('span', null, label), input);
  const fromIn = Object.assign(mk('input'), { type: 'search', autocomplete: 'off' }), hits = attrs(mk('ul', 'sd-hits'), { 'aria-live': 'polite' });
  const dayIn = Object.assign(mk('input'), { type: 'date' }), byIn = Object.assign(mk('input'), { type: 'time' }), said = attrs(mk('div'), { role: 'status' }), out = mk('div', 'sd-out');
  const planView = [h('div', 'sd-form', field('From', fromIn), hits, h('div', 'sd-when', field('Day', dayIn), field('At the lift by', byIn))), said, out];
  const showFrom = () => { Object.assign(fromIn, { value: from?.title ?? '', placeholder: hereLately() ? 'Your location' : 'Where from?' }); hits.replaceChildren(); };
  const setFrom = (r: JourneyDest | null) => {
    clearTimeout(typing);
    from = r;
    if (hits.contains(document.activeElement)) fromIn.focus({ preventScroll: true });
    showFrom();
    note();
    void compare();
  };
  fromIn.addEventListener('input', () => {
    clearTimeout(typing);
    const text = fromIn.value.trim();
    if (!text) return void (from || (lost && hereLately()) ? setFrom(null) : hits.replaceChildren());
    typing = window.setTimeout(async () => {
      const got = await searchKante(text).catch(() => null);
      if (fromIn.value.trim() !== text || from?.title === text || !isOpen()) return;
      hitsFor = text;
      hits.replaceChildren(...(got?.length ? got.slice(0, 5).map((r) => row(r.title, r.subtitle ? nameSpan(r.subtitle) : null, () => setFrom({ title: r.title, lngLat: r.lngLat, kanteId: r.kanteId })))
        : [mk('li', 'ps-empty', got ? 'No place by that name.' : 'The search does not answer right now.')]));
    }, 250);
  });
  fromIn.addEventListener('keydown', (e) => { if (e.key === 'Enter' && hitsFor === fromIn.value.trim()) hits.querySelector('button')?.click(); });
  for (const x of [dayIn, byIn]) x.addEventListener('change', () => { if (dayIn.value && byIn.value) (showFrom(), note(), void compare()); });

  const say = (text: string, ...more: Node[]) => {
    told = null;
    said.replaceChildren(mk('p', 'sd-say', text));
    out.replaceChildren(...more);
  };
  function stopAt(data: SkiArea) {
    if (!PLATFORMS.size) return () => null;
    const near = [...PLATFORMS].flatMap(([, s]) => (s.mode === 'cable' ? [] : s.edges.filter((e) => inBox(e.ll, data.b, .01)).map((e) => ({ ll: e.ll, train: s.mode === 'train' }))));
    return (p: LngLat) => near.reduce((b, s) => ((m) => ({ m: Math.min(b.m, m), train: b.train || (s.train && m <= 800) }))(distM(s.ll, p)), { m: Infinity, train: false });
  }
  /** What each lift's status of today says: only one from while lifts run (before, all are closed). */
  const openToday = (s: LiftStatus) => s.open.map((o, i) => (liftHours(s.at[i]) && swissDate(s.at[i]) === swissDate(Date.now()) ? o : null));
  const readStatus = (a: AreaInfo, data: SkiArea) => deps.status(a.id, data).then((s) => void statuses.set(a.id, s));
  const shut = (p: Plan, c: Choice) => ((s) => !!s && p.day === swissDate(Date.now()) && shutAt(p.data, c.v, openToday(s)))(statusOf(area));
  async function compare(soonest = false) {
    const a = area, my = ++req, stale = () => my !== req || !isOpen() || ctx.signal.aborted;
    if (!a) return;
    [plan, lost] = [null, false];
    say('Comparing the valley stations…');
    const [data] = await Promise.all([deps.load(a.id), startPlatforms(), !from && fixComing() && whenLocated()]);
    if (stale()) return;
    if (!from && !fromIn.value) showFrom();
    if (!data) return say('The ski area could not be loaded. Check your connection.');
    const start = startAt(), day = soonest ? swissDate(nowMs()) : dayIn.value;
    const stations = valleys(data, stopAt(data));
    if (!stations.length) return say('No valley station is known here.');
    if ((lost = !start) || !start) return say('Enter where you start from.');
    const now = nowMs() / 1000, by = (soonest ? fromSwiss(nextDay(day, 1), '00:00') : fromSwiss(day, byIn.value)) / 1000, morning = Math.max(now, fromSwiss(day, '03:00') / 1000);
    const query = soonest ? { mode: 'dep' as const, date: day, time: swissHm(nowMs()) } : { mode: 'arr' as const, date: day, time: byIn.value };
    const known = mayAsk(a) ? readStatus(a, data) : null;
    const errors: unknown[] = [], got = await Promise.all((by > now ? stations : []).map(async (v): Promise<Choice[]> => {
      const o = await KanteJourney.plans(start, { lngLat: v.ll }, query).catch((e) => void errors.push(e));
      const t = o ? pickTrip(o.list.filter(runs), o.walk && (!o.list.length || o.walk.durationS <= SETTINGS.prefs().maxWalkMin * 60) ? o.walk.durationS : null, morning, by, soonest) : null;
      return t ? [{ v, ...t, far: !t.j && t.trip.arr - t.trip.dep > SETTINGS.prefs().maxWalkMin * 60_000 }] : [];
    }));
    if (known) await Promise.race([known, new Promise((r) => setTimeout(r, 3000))]);
    if (stale()) return;
    const all = got.flat(), list = all.some((c) => !c.far) ? all.filter((c) => !c.far) : all;
    if (!list.length) {
      const why = errors.length ? engineFailure(errors[0]) : null;
      if (errors.some(noTimetable)) return say('There is no timetable for that day yet.');
      if (why) return say(engineMessage(why, 'Journeys'));
      const late = day === swissDate(nowMs());
      return say(soonest ? 'No way there by public transport today.' : 'You cannot be there by then. Try a later time.', ...(late && !soonest ? [h('div', 'ps-actions', kBtn('ps-action primary', null, () => {
          title.focus({ preventScroll: true });
          void compare(true);
        }, 'Plan from now'))] : []));
    }
    const p: Plan = plan = { data, start, day, soonest, list, picked: null, missed: errors.length > 0 };
    draw();
    void known?.then(() => { if (plan === p) draw(); });
  }

  // The answer
  const nameOf = (v: Valley, data: SkiArea) => (v.name ? nameSpan(v.name) : mk('span', null, deps.liftNames[data.lifts[v.lift].k] || 'Lift'));
  /** Found again by `k` after a draw, to keep the focus on it. */
  const keyed = <E extends HTMLElement>(k: string, e: E) => ((e.dataset.k = k), e);
  const info = (icon: Node, ...kids: (Node | null)[]) => h('li', null, icon, h('div', null, ...kids));
  const changes = (n: number) => (n === 0 ? 'direct' : n === 1 ? '1 change' : `${n} changes`);
  function goTo(to: JourneyDest, start: JourneyDest | null, query: { mode: 'dep' | 'arr'; date: string; time: string }) {
    showFrom();
    if (start && sameEnds(to, start)) return void showToast("Start and destination can't be the same");
    if (searchState.tripStart !== start) setStart(start);
    showDestinationJourney(to, false, undefined, { query });
  }
  function homeRow(p: Plan, c: Choice) {
    if (c.home === undefined) {
      c.home = null;
      lastConnection(c.v.ll, { lngLat: p.start, kanteId: from?.kanteId }, p.day).then((x) => { c.home = x; }, () => { c.home = 'failed'; }).then(() => { if (plan === p) draw(); });
    }
    const last = c.home && c.home !== 'failed' ? c.home.last : null;
    if (last && last.dep * 1000 > c.trip.arr) return info(kIcon('nav'), mk('b', null, `Last way home: leave ${fmtTime(last.dep * 1000)}`),
      mk('small', null, `home ${fmtTime(last.arr * 1000)} · ${fmtMin(last.arr - last.dep)} · ${changes(last.transfers)}`),
      keyed('home', kBtn('sd-link', null, () => goTo(from ?? { title: 'Your location', lngLat: p.start }, stationOf(p, c),
        { mode: 'dep', date: swissDate(last.dep * 1000), time: swissHm(last.dep * 1000) }), 'Show the way home')));
    return info(kIcon('nav'), mk('b', null, 'Last way home'), mk('small', null, !c.home ? 'Looking it up…' : c.home === 'failed' ? 'Could not be looked up right now.'
      : c.home.walk ? 'You can walk home.' : 'None found that evening.'));
  }
  const stationOf = (p: Plan, c: Choice): JourneyDest => ({ title: c.v.name || deps.liftNames[p.data.lifts[c.v.lift].k] || 'Lift', lngLat: c.v.ll });
  function liftRow(p: Plan) {
    const a = area!, s = statusOf(a), none = () => info(kIcon('cable'), mk('b', null, 'Which lifts are open is not known here'), mk('small', null, 'Check with the resort before you go.'));
    if (s === undefined) {
      if (mayAsk(a)) {
        void readStatus(a, p.data).then(() => { if (plan === p) draw(); });
        return info(kIcon('cable'), mk('b', null, 'Which lifts are open'), mk('small', null, 'Looking it up…'));
      }
      return info(kIcon('cable'), keyed('lifts', kBtn('sd-link', null, () => {
        asked.add(a.id);
        draw();
      }, 'Check which lifts are open')), mk('small', null, 'Asks liftradar.eu.'));
    }
    if (!s || s.open.every((o) => o === null)) return none();
    const is = openToday(s), used = s.at.filter((_, i) => is[i] !== null), today = p.day === swissDate(Date.now()), credit = `infosnow via LiftRadar · ${fmtTime(used.length ? Math.min(...used) : Date.parse(s.updated))}`;
    if (!used.length) return info(kIcon('cable'), mk('b', null, 'Which lifts will be open is not known yet'), mk('small', null, credit));
    const names = (open: boolean) => p.data.lifts.flatMap((l, i) => (is[i] === open && l.n && !l.j ? [l.n] : [])), [on, off] = [names(true), names(false)];
    const list = (head: string, ns: string[]) => ns.length ? h('p', null, mk('small', null, head), ' ', attrs(mk('span', null, ns.join(' · ')), { translate: 'no' })) : null;
    return info(kIcon('cable'), h('details', 'sd-lifts', keyed('lifts', mk('summary', null, `${on.length} of ${on.length + off.length} lifts open${today ? '' : ' today'}`)), list('Open:', on), list('Closed:', off)),
      ...(today ? [] : [mk('small', null, 'What opens on the day you go is not known yet.')]), mk('small', null, credit));
  }
  /** Best first, those whose lift is closed last. */
  const ranked = (p: Plan) => [false, true].flatMap((is) => rankTrips(p.list.filter((c) => shut(p, c) === is), p.soonest));
  function draw() {
    const p = plan;
    if (!p) return;
    const list = ranked(p), c = p.picked ?? list[0], at = out.contains(document.activeElement) ? (document.activeElement as HTMLElement).dataset.k ?? '' : null, { v, trip, j } = c, stop = j && lastStop(j), walkS = j?.parts.at(-1), minutes = (trip.arr - trip.dep) / 1000;
    const open = !!out.querySelector('details[open]');
    out.replaceChildren(
      h('div', 'sd-card',
        h('small', null, c === list[0] ? 'Best station to go to' : 'Go to'), Object.assign(h('h2', 'ps-card-title', nameOf(v, p.data)), { tabIndex: -1 }),
        h('p', 'sd-times', mk('b', null, `Leave ${fmtTime(trip.dep)}`), mk('span', null, `at the lift ${fmtTime(trip.arr)}`)),
        h('p', 'ps-summary', j ? `${fmtMin(minutes)} · ${changes(trip.changes)}` : `${fmtMin(minutes)} on foot`),
        j && h('p', 'sd-ride', ...badges(j), stop && nameSpan(stopName(stop)), walkS?.type === 'walk' && walkS.durationS >= 60 ? mk('span', null, `then ${fmtMin(walkS.durationS)} on foot`) : null),
        shut(p, c) ? mk('p', 'sd-shut', `Closed as of ${fmtTime(statuses.get(area!.id)!.at[v.lift])}.`) : null),
      h('div', 'ps-actions', keyed('go', kBtn('ps-action primary', null, () => goTo(stationOf(p, c), from, p.soonest ? { mode: 'dep', date: '', time: '' }
        : { mode: 'arr', date: p.day, time: byIn.value }), 'Show the journey'))),
      h('ul', 'ps-info', liftRow(p), homeRow(p, c)),
      p.missed ? mk('p', 'sd-say', 'Not every station could be compared.') : '',
      ...(list.length > 1 ? [mk('h2', 'sd-h', 'Other stations'), h('ul', null, ...list.flatMap((x) => (x === c ? [] : [
        h('li', 'ps-row', keyed(`${x.v.lift}`, kBtn('ps-row-btn', null, () => {
          p.picked = x;
          draw();
          body.scrollTop = 0;
        }, h('span', 'ps-row-text', h('b', 'ps-name', nameOf(x.v, p.data)),
          mk('span', 'ps-line', `Leave ${fmtTime(x.trip.dep)} · at the lift ${fmtTime(x.trip.arr)} · ${x.j ? changes(x.trip.changes) : 'on foot'}`))))),
      ])))] : []));
    if (told !== c) said.replaceChildren(h('span', 'sr-only', kSaid('Go to'), ' ', nameOf(v, p.data)));
    told = c;
    if (open) out.querySelector('details')?.setAttribute('open', '');
    if (at !== null) (out.querySelector<HTMLElement>(`[data-k="${at}"]`) ?? out.querySelector('h2'))?.focus({ preventScroll: true });
  }

  // Opening and closing
  const refill = (...kids: Node[]) => {
    const held = body.contains(document.activeElement);
    body.replaceChildren(...kids);
    if (held) title.focus({ preventScroll: true });
  };
  function showList() {
    [area, plan, req, title.textContent, title.translate, back.hidden] = [null, null, req + 1, 'Ski day', true, true];
    refill(h('div', 'sd-form', find), found);
    drawAreas();
  }
  function showArea(a: AreaInfo) {
    [area, title.textContent, title.translate, back.hidden, body.scrollTop] = [a, a.n, false, false, 0];
    if (!dayIn.value || dayIn.value < swissDate(nowMs())) {
      const p = swissParts(nowMs());
      [dayIn.value, byIn.value] = [p.hour < 8 ? p.date : nextDay(p.date, 1), '09:00'];
    }
    dayIn.min = swissDate(nowMs());
    showFrom();
    refill(...planView);
    map.fitBounds(a.b, { padding: innerWidth >= 700 ? { top: 90, bottom: 40, left: 460, right: 60 } : { top: 40, left: 20, right: 20, bottom: innerHeight * .6 }, duration: 700 });
    void compare();
  }
  function openArea(a: AreaInfo) {
    showArea(a);
    note();
  }
  const show = () => {
    sheet.classList.add('open');
    document.body.classList.add('skiday-open');
    showList();
  };
  const layer = ctx.layer('skiday', {
    close() {
      req++;
      plan = null;
      clearTimeout(typing);
      sheet.classList.remove('open');
      document.body.classList.remove('skiday-open', 'skiday-over');
    },
    reopen: () => (show(), true),
  });
  const areaLayer = ctx.layer('skiday-area', {
    within: ['skiday'], close: () => { if (layer.isOpen()) showList(); },
    reopen(p) {
      const d = (p.d || {}) as Partial<Kept>, a = deps.areas().find((x) => x.id === d.id);
      if (!a) return false;
      [from, dayIn.value, byIn.value] = [d.from ?? null, d.day ?? '', d.by ?? '09:00'];
      return (showArea(a), true);
    },
  });
  /** What a reload opens again. */
  const note = () => { if (area) areaLayer.open({ d: { id: area.id, from, day: dayIn.value, by: byIn.value } satisfies Kept }); };
  ctx.contribute('search.categories', {
    key: 'skiday', label: 'Ski day', subtitle: 'Where to go up, when to leave, the last way home', icon: { color: 'var(--navy)', svg: ICON },
    words: ['ski', 'skiing', 'ski day', 'ski area', 'skigebiet', 'skifahren', 'skitag', 'snowboard', 'piste', 'domaine skiable', 'sciare'],
    enter() {
      exitCategory();
      from = searchState.tripStart;
      if (layer.isOpen()) layer.close(); // (and opened again, on top of Hikes)
      if (planLayer.isOpen()) endJourney(); // (its layer would stay under this one: Back from a journey opened here comes back here)
      show();
      layer.open();
    },
  });
  // (left open over night: yesterday's lifts go, today's are read)
  ctx.listen(document, 'visibilitychange', () => {
    if (document.visibilityState !== 'visible' || !plan) return;
    const p = plan, a = area!;
    draw();
    if (mayAsk(a)) void readStatus(a, p.data).then(() => { if (plan === p) draw(); });
  });
  // (it and Hikes: only the one opened last shows)
  ctx.onDispose(LAYERS.onChange(() => ((top) => { if (/^(skiday|hike)/.test(top)) document.body.classList.toggle('skiday-over', top.startsWith('skiday')); })(LAYERS.top() ?? '')));
  // (after the listeners the position is kept; not while a start is being typed)
  ctx.onDispose(onFix(() => setTimeout(() => { if (lost && !from && !fromIn.value.trim() && isOpen() && hereLately()) (showFrom(), void compare()); })));
  ctx.onDispose(() => {
    clearTimeout(typing);
    sheet.remove();
    document.body.classList.remove('skiday-open', 'skiday-over');
  });
}
