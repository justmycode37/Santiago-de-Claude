// The page Now: the saved places with when to leave, the last way home, and what leaves from here. P1 goes on from here.
import { KANTE_BOARD, nearbyServices, type BoardDeparture } from '../engine-departures.ts';
import { KanteJourney, runs, type Journey, type JourneyRide } from '../engine-journey.ts';
import { distM } from '../geo.ts';
import { MOVED_M, inMinutes, planIsOld } from './now-times.ts';
import { nowMs } from '../now.ts';
import { SAVED_PLACES, type SavedPlace } from '../saved-places.ts';
import { fmtDist } from '../util.ts';
import { fmtTime } from '../app/journey-steps.ts';
import { lastWay } from '../app/last-way-home.ts';
import { platformWord } from '../app/live-vehicles.ts';
import { hereLately, onFix, userLngLat } from '../app/location.ts';
import { map } from '../app/map.ts';
import { PLATFORMS, nearestStops, openBoardById, startPlatforms } from '../app/platforms.ts';
import { openShortcut } from '../app/saved-places-ui.ts';
import { chainIcon, h, kBadge, kBtn, kSaid } from '../app/sheet.ts';
import { showDestinationJourney, startHere } from '../app/trip-ends.ts';
import { followDeparture } from '../app/vehicle-follow.ts';
import { icon } from './icons.ts';
import { currentPage, currentSize, go, onPage } from './pages.ts';
const TICK_MS = 10_000, BOARD_MS = 30_000, CARDS = 6;
interface Plan { at: number; from: LngLat; best: Journey | null; failed?: boolean; busy?: boolean }
interface Stop { id: string; name: string; dist: number; board: BoardDeparture[] | null | undefined }
const plain = <T extends HTMLElement>(el: T) => Object.assign(el, { translate: false });
const nameOf = (e: SavedPlace) => (e.role === 'home' ? h('strong', null, 'Home') : e.role === 'work' ? h('strong', null, 'Work') : plain(h('strong', null, SAVED_PLACES.label(e))));
const openPlace = (e: SavedPlace) => {
  if (e.role !== 'fav') return openShortcut(e.role);
  startHere();
  showDestinationJourney({ title: SAVED_PLACES.label(e), lngLat: e.p.ll, kanteId: e.p.kanteId });
};
export function start(host: HTMLElement) {
  const cards = h('div', 'look-cards'), quiet = h('div', 'look-quiet'), here = h('section', 'look-here kj');
  host.append(h('div', 'look-now-in', h('h1', null, 'Now'), cards, quiet, lastWay, here));
  const plans = new Map<string, Plan>(), seen = () => currentPage() === 'now' && !document.hidden && !document.documentElement.hasAttribute('data-busy');
  let stops: Stop[] | null = null, asked = 0, askedAt: LngLat | null = null, request = 0, drawnHere = '', drawnCards = '';
  const you = () => hereLately() ?? userLngLat;
  function card(e: SavedPlace, now: number) {
    const p = plans.get(e.id), j = p?.best, ride = j?.parts.find((x): x is JourneyRide => x.type === 'ride');
    const quay = ride?.from.quay?.label, lines = !j ? [h('small', null, p?.failed ? 'Connections could not be loaded' : p && !p.busy ? 'No connection found right now' : you() ? 'Loading…' : 'Shows the way there')]
      : [ride ? h('small', null, plain(h('span', null, ride.line.name)), quay && [' · ', h('span', null, platformWord(ride.line), ' ', quay)]) : h('small', null, 'On foot'),
        h('small', null, `there ${fmtTime(j.t1)}`)];
    const min = j && Math.round((j.t0 - now) / 60000), when = j ? inMinutes(j.t0, now, fmtTime) : null;
    return kBtn('look-card', null, () => openPlace(e), icon(e.role === 'home' ? 'now' : e.role === 'work' ? 'work' : 'star', 24),
      h('span', 'look-card-text', nameOf(e), ...lines),
      when && h('span', 'look-when', h('small', null, min! < 1 ? 'Leave' : min! < 60 ? 'Leave in' : 'Leave at'), h('b', null, when)));
  }
  function drawCards() {
    const now = nowMs(), list = SAVED_PLACES.list(), rank = { home: 0, work: 1, fav: 2 };
    const shown = [...list].sort((a, b) => rank[a.role] - rank[b.role]).slice(0, CARDS), made = shown.map((e) => card(e, now)), key = made.map((c) => c.outerHTML).join('');
    if (key !== drawnCards) {
      const at = [...cards.children].indexOf(document.activeElement!);
      cards.replaceChildren(...made);
      drawnCards = key;
      (cards.children[at] as HTMLElement | undefined)?.focus({ preventScroll: true });
    }
    const home = list.some((e) => e.role === 'home'), work = list.some((e) => e.role === 'work');
    const rows = (['home', 'work'] as const).filter((r) => (r === 'home' ? !home : !work));
    if (quiet.dataset.rows === rows.join()) return;
    quiet.dataset.rows = rows.join();
    quiet.replaceChildren(...rows.map((r) => kBtn('look-row', null, () => openShortcut(r), icon(r === 'home' ? 'now' : 'work', 22), h('span', null, `Set ${r}`), icon('right', 18, 'end'))));
  }
  function plan() {
    const from = you(), now = nowMs();
    if (!from) return;
    for (const e of SAVED_PLACES.list().slice(0, CARDS)) {
      const was = plans.get(e.id);
      if (was?.busy || !planIsOld(was, from, now) || distM(from, e.p.ll) < 100) continue;
      const mine: Plan = { at: Date.now(), from, best: was && distM(was.from, from) < MOVED_M ? was.best : null, busy: true };
      plans.set(e.id, mine);
      void KanteJourney.plans(from, { lngLat: e.p.ll, kanteId: e.p.kanteId }).then(
        (o) => { mine.best = o ? [o.best, ...o.list].find((j) => runs(j) && j.t0 > nowMs() - 60_000) ?? o.walk : null; }, () => { mine.failed = !mine.best; },
      ).then(() => ((mine.busy = false), drawCards()));
    }
  }
  const openStop = (id: string) => (currentSize() !== 'desktop' && go('map'), void openBoardById(id));
  function stopRows(s: Stop, now: number) {
    const rows = [...nearbyServices(s.board || [], now)].slice(0, 5).map(([, d]) => {
      const live = d.live && !d.cancelled, on = d.cancelled || !d.tripId ? () => openStop(s.id) : () => followDeparture(d);
      return kBtn('look-dep', null, on, kBadge(d.shown, 'lg', chainIcon(d.shown)), h('span', 'look-card-text', plain(h('strong', null, d.headsign || d.towards)),
        d.label && h('small', d.plannedLabel && d.plannedLabel !== d.label ? 'changed' : null, platformWord(d.shown), ' ', d.label)),
      h('b', d.cancelled ? 'off' : live ? 'live' : null, live && kSaid('Live '), d.cancelled ? 'Cancelled' : inMinutes(d.time, now, fmtTime)));
    });
    return [kBtn('look-stop', null, () => openStop(s.id), plain(h('strong', null, s.name)), h('small', null, fmtDist(s.dist)), icon('right', 16)), ...rows,
      !rows.length && h('p', null, s.board === undefined ? 'Loading departures…' : s.board ? 'No departures in the next hours.' : 'Departures unavailable')];
  }
  function drawHere() {
    const now = nowMs(), next = h('div', null, h('h2', null, you() ? 'From here' : 'Departures near map centre'),
      stops ? (stops.length ? stops.map((s) => h('div', 'look-stop-in', stopRows(s, now))) : h('p', null, PLATFORMS.size ? 'No stops nearby. Move the map or search for a stop.' : 'Departures unavailable'))
        : h('p', null, 'Loading departures…'));
    if (next.outerHTML === drawnHere) return;
    drawnHere = next.outerHTML;
    const at = [...here.querySelectorAll('button')].indexOf(document.activeElement as HTMLButtonElement);
    here.replaceChildren(...next.childNodes);
    here.querySelectorAll('button')[at]?.focus({ preventScroll: true });
  }
  async function boards() {
    const ll = you() ?? (map.getCenter().toArray() as LngLat);
    if (askedAt && distM(askedAt, ll) < 65 && Date.now() - asked < BOARD_MS) return;
    const mine = ++request;
    [asked, askedAt] = [Date.now(), ll];
    await startPlatforms();
    if (mine !== request) return;
    const old = new Map(stops?.map((s) => [s.id, s.board]));
    stops = nearestStops(ll, 3).map((id) => ((st) => ({ id, name: st.name, dist: Math.min(...st.edges.map((e) => distM(ll, e.ll))), board: old.get(id) ?? KANTE_BOARD.recent(id, st) ?? undefined }))(PLATFORMS.get(id)!));
    if (!PLATFORMS.size) asked = 0;
    drawHere();
    await Promise.all(stops.map(async (s) => {
      const board = await KANTE_BOARD.load(s.id, PLATFORMS.get(s.id)!).catch(() => null);
      if (mine === request) ((s.board = board ?? s.board ?? null), drawHere());
    }));
  }
  const tick = () => { if (seen()) (plan(), drawCards(), drawHere(), void boards()); };
  drawCards();
  drawHere();
  SAVED_PLACES.KEY.onChange(() => (drawCards(), tick()));
  onPage(() => queueMicrotask(tick));
  onFix(tick);
  map.on('moveend', () => !you() && tick());
  for (const ev of ['visibilitychange', 'online']) (ev === 'online' ? window : document).addEventListener(ev, tick);
  new MutationObserver(tick).observe(document.documentElement, { attributes: true, attributeFilter: ['data-busy'] });
  setInterval(tick, TICK_MS);
  tick();
}
