// Idle home sheet combining the search field, saved shortcuts, and live nearby departures.
import { LAYERS } from '../layers.ts';
import { KANTE_BOARD, nearbyServices, type BoardDeparture } from '../engine-departures.ts';
import { platformWord } from './live-vehicles.ts';
import { followDeparture } from './vehicle-follow.ts';
import { nowMs } from '../now.ts';
import { distM } from '../geo.ts';
import { fmtDist, type Detent } from '../util.ts';
import { SAVED_PLACES } from '../saved-places.ts';
import { map } from './map.ts';
import { publicMap } from './search-map.ts';
import { homeView } from './state.ts';
import { gpsOn, userLngLat } from './location.ts';
import { PLATFORMS, nearestStops, openBoardById, startPlatforms } from './platforms.ts';
import { fmtTime } from './journey-steps.ts';
import { shortcuts } from './saved-places-ui.ts';
import { lastWay } from './last-way-home.ts';
import { bindSheet, chainIcon, enterSheet, h, kBadge, kBtn, kIcon, kSaid, moveSheet } from './sheet.ts';
import { wrap } from './search.ts';
import { layoutTop } from './trip-ends.ts';
type Stop = { id: string; name: string; distance: number; board: BoardDeparture[] | null | undefined; asOf?: number };
type CloseWatcherCtor = new () => EventTarget & { destroy(): void };
const HOME_HIDE =
  '.plan-open,.searching,.journey-mode,.places-open,.pin-armed,.vehicle-following,.sim-mode,.hikes-open,.skiday-open';
const noTr = <T extends HTMLElement>(el: T) => Object.assign(el, { translate: false });
const svcBtn = (cls: string, svc: string, fn: () => void, ...kids: Parameters<typeof kBtn>[3][]) =>
  ((b) => ((b.dataset.service = svc), b))(kBtn(cls, null, fn, ...kids));
function stopRow(stop: Stop, now: number) {
  const open = () => void openBoardById(stop.id),
    services = nearbyServices(stop.board || [], now);
  const section = h(
    'section',
    'home-stop',
    svcBtn(
      'home-station',
      stop.id,
      open,
      noTr(h('strong', null, stop.name)),
      h('small', null, fmtDist(stop.distance)),
      kIcon('right', 15),
    ),
  );
  for (const [key, d] of services) {
    const min = Math.round((d.time - now) / 60000),
      live = d.live && !d.cancelled && !stop.asOf,
      time = d.cancelled ? 'Cancelled' : min >= 60 ? fmtTime(d.time) : min < 1 ? 'Now' : `${min} min`;
    const board = h(
      'span',
      'home-boarding',
      noTr(h('span', 'home-direction', d.headsign || d.towards)),
      d.label &&
        h(
          'small',
          d.plannedLabel ? 'changed' : null,
          platformWord(d.shown),
          ' ',
          d.plannedLabel && d.plannedLabel !== d.label ? `${d.plannedLabel} → ` : null,
          d.label,
        ),
    );
    section.append(
      svcBtn(
        'home-line',
        stop.id + key,
        d.cancelled || !d.tripId ? open : () => followDeparture(d),
        kBadge(d.shown, 'lg', chainIcon(d.shown)),
        board,
        h('b', d.cancelled ? 'late' : live ? 'home-live' : null, live ? kSaid('Live ') : null, time),
      ),
    );
  }
  if (stop.board === undefined) section.setAttribute('aria-busy', 'true'), section.append(h('div', 'skeleton'));
  else if (!services.size)
    section.append(
      h('p', null, stop.board && !stop.asOf ? 'No departures in the next hours.' : 'Departures unavailable'),
    );
  else if (stop.asOf)
    section.append(
      h(
        'p',
        null,
        `${navigator.onLine === false ? 'No connection · departures' : 'Departures'} as of ${fmtTime(stop.asOf)}`,
      ),
    );
  else if ([...services.values()].some((d) => d.isPlanOnly))
    section.append(h('p', null, 'Timetable only, no live data'));
  return section;
}
export function start() {
  const body = document.body,
    list = h('div', 'home-list kj'),
    saved = h('div', 'home-saved', shortcuts('to', true), lastWay),
    wide = () => innerWidth >= 700;
  const grip = kBtn(
    'home-grip',
    null,
    () => settle(S.detent === 'full' ? 'low' : S.detent === 'mid' ? 'full' : 'mid'),
    h('span'),
  );
  SAVED_PLACES.KEY.onChange(() => saved.replaceChildren(shortcuts('to', true), lastWay));
  wrap.prepend(grip);
  wrap.append(saved, list);
  const Watcher = (window as Window & { CloseWatcher?: CloseWatcherCtor }).CloseWatcher;
  const S = {
    detent: 'low' as Detent,
    visible: false,
    version: 0,
    refreshed: 0,
    fullTop: 0,
    timer: 0,
    stops: [] as Stop[],
    last: '',
    anchor: null as LngLat | null,
    busy: false,
    previous: undefined as
      | { center: LngLat; zoom: number; bearing: number; pitch: number; nearMe: boolean }
      | undefined,
    firstBack: undefined as InstanceType<CloseWatcherCtor> | undefined,
  };
  // The last board of each stop, shown while its refresh fails
  const kept = new Map<string, { board: BoardDeparture[]; at: number; failed?: boolean }>();
  const keep = (id: string, board: BoardDeparture[]) => (
    kept.delete(id), kept.set(id, { board, at: nowMs() }), kept.size > 20 && kept.delete(kept.keys().next().value!)
  );
  const lastKnown = (id: string) =>
    ((k) => (k?.failed && k.board.some((d) => d.time >= nowMs()) ? { board: k.board, asOf: k.at } : null))(
      kept.get(id),
    );
  const home = LAYERS.kind('home', {
    close: () => (motion.reset(), settle('low')),
    reopen: ({ d }) => (settle(d === 'full' ? 'full' : 'mid'), true),
  });
  const active = () => S.visible && (S.detent !== 'low' || wide()) && !document.hidden;
  function draw() {
    if (!active() || !S.anchor || (S.busy && !S.stops.length)) return;
    const now = nowMs(),
      heading = h(
        'h2',
        null,
        gpsOn() && userLngLat && distM(S.anchor, userLngLat) < 100 ? 'Nearby departures' : 'Departures near map centre',
      );
    const rows = S.stops.map((s) => stopRow(s, now)),
      key = heading.textContent + !PLATFORMS.size + rows.map((r) => r.outerHTML).join('');
    if (key === S.last) return;
    S.last = key;
    const focus = document.activeElement,
      service = focus instanceof HTMLElement && list.contains(focus) ? focus.dataset.service : null;
    if (rows.length && rows.length === list.querySelectorAll('.home-stop').length) {
      list.firstElementChild?.replaceWith(heading);
      list
        .querySelectorAll('.home-stop')
        .forEach((el, i) => el.outerHTML !== rows[i].outerHTML && el.replaceWith(rows[i]));
      list.querySelector(':scope > .pill-btn')?.remove();
    } else list.replaceChildren(heading, ...rows);
    if (!rows.length)
      list.append(
        h('p', null, PLATFORMS.size ? 'No stops nearby. Move the map or search for a stop.' : 'Departures unavailable'),
      );
    if (!PLATFORMS.size || S.stops.some((s) => s.board === null || s.asOf))
      list.append(kBtn('pill-btn', null, () => void refresh(true), 'Try again'));
    if (service && !focus?.isConnected)
      (
        [...list.querySelectorAll<HTMLElement>('[data-service]')].find((el) => el.dataset.service === service) || grip
      ).focus({ preventScroll: true });
  }
  async function refresh(force = false, target?: LngLat) {
    if (!active() || (!target && map.isMoving())) return;
    const ll = target ?? (map.getCenter().toArray() as LngLat),
      moved = !S.anchor || distM(S.anchor, ll) > 65;
    if (!moved && (S.busy || (!force && Date.now() - S.refreshed < 30000))) return draw();
    const request = ++S.version,
      loadBoard = !target && publicMap() ? KANTE_BOARD.load : KANTE_BOARD.nearby;
    Object.assign(S, { busy: true, anchor: ll });
    if (moved)
      Object.assign(S, { last: '', stops: [] }),
        list.replaceChildren(h('p', null, 'Loading departures…')),
        (list.scrollTop = 0);
    await startPlatforms(!force);
    if (request !== S.version || !active())
      return void (request === S.version && Object.assign(S, { busy: false, refreshed: 0 }));
    S.stops = nearestStops(ll, 3).map((id) =>
      ((st) => ({
        id,
        name: st.name,
        distance: Math.min(...st.edges.map((e) => distM(ll, e.ll))),
        ...(lastKnown(id) ?? { board: KANTE_BOARD.recent(id, st) ?? undefined }),
      }))(PLATFORMS.get(id)!),
    );
    draw();
    await Promise.all(
      S.stops.map(async (stop) => {
        const board = await loadBoard(stop.id, PLATFORMS.get(stop.id)!).catch(() => null);
        if (board) keep(stop.id, board);
        if (request !== S.version) return;
        if (!board && kept.has(stop.id)) kept.get(stop.id)!.failed = true;
        Object.assign(stop, { asOf: undefined }, (!board && lastKnown(stop.id)) || { board });
        draw();
      }),
    );
    if (request === S.version) Object.assign(S, { busy: false, refreshed: Date.now() }), draw();
  }
  function positions() {
    const full = wrap.offsetTop,
      bottom = full + wrap.offsetHeight,
      low = Math.max(full, bottom - grip.offsetHeight - 68 - parseFloat(getComputedStyle(wrap).paddingBottom));
    return { low, mid: Math.min(low, Math.max(full, bottom - Math.max(310, Math.min(innerHeight * 0.56, 540)))), full };
  }
  function fit(enter = false) {
    if (!S.visible || motion.dragging()) return void (S.visible && motion.remeasure());
    const side = wide(),
      pos = positions();
    S.fullTop = pos.full;
    if (!side && S.detent === 'mid' && pos.mid === pos.full) S.detent = 'full';
    const bottom = innerHeight - pos[S.detent],
      pad = { top: 0, left: side ? 444 : 0, right: 0, bottom: side ? 0 : bottom },
      prev = map.getPadding();
    saved.inert = list.inert = !side && S.detent === 'low';
    wrap.dataset.detent = side ? 'full' : S.detent;
    grip.setAttribute('aria-expanded', String(S.detent === 'full'));
    grip.setAttribute('aria-label', S.detent === 'full' ? 'Show more of the map' : 'Show nearby departures');
    side ? (wrap.style.transform = '') : (enter ? enterSheet : moveSheet)(wrap, pos[S.detent] - S.fullTop);
    body.style.setProperty('--home-bottom', `${bottom}px`);
    if (prev.bottom !== pad.bottom || prev.left !== pad.left) map.setPadding(pad);
  }
  const settle = (d: Detent) => (
    d !== S.detent && (list.scrollTop = 0),
    (S.detent = d),
    d === 'low' ? home.out() : home.open({ d }),
    fit(),
    void refresh()
  );
  const motion = bindSheet({
    el: wrap,
    grip,
    scroll: () => list,
    enabled: () => S.visible && !wide(),
    current: () => S.detent,
    positions,
    drag: (y) => moveSheet(wrap, y - S.fullTop, false),
    settle,
    hideAt: () => 150,
  });
  list.addEventListener(
    'focusin',
    (e) => S.visible && S.detent !== 'full' && (e.target as HTMLElement).matches(':focus-visible') && settle('full'),
  );
  function sync() {
    const layer = LAYERS.top();
    if (layer === 'home' && wide()) home.close();
    const show =
      (!layer || layer === 'home' || layer === 'menu' || layer === 'views') &&
      !body.matches(HOME_HIDE) &&
      !document.documentElement.dataset.onboarding;
    if (Watcher && show && layer === 'home' && !wide() && !navigator.userActivation?.hasBeenActive) {
      if (!S.firstBack)
        (S.firstBack = new Watcher()).addEventListener('close', () => LAYERS.top() === 'home' && home.close());
    } else S.firstBack?.destroy(), (S.firstBack = undefined);
    if (show === S.visible) return;
    body.classList.toggle('home-open', (S.visible = show));
    if (show) {
      list.scrollTop = 0;
      fit(true);
      const center = homeView.returning
        ? ((!S.previous || S.previous.nearMe) && userLngLat) || S.previous?.center
        : undefined;
      homeView.returning = false;
      if (center)
        map.flyTo({
          center,
          zoom: S.previous?.zoom ?? 15,
          bearing: S.previous?.bearing ?? 0,
          pitch: S.previous?.pitch ?? 0,
          duration: 550,
        });
      void refresh(false, center);
    } else {
      const center = map.getCenter().toArray() as LngLat,
        pad = map.getPadding();
      S.previous = {
        center,
        zoom: map.getZoom(),
        bearing: map.getBearing(),
        pitch: map.getPitch(),
        nearMe: !!userLngLat && distM(center, userLngLat) < 100,
      };
      motion.reset();
      wrap.style.transform = wrap.style.transition = '';
      delete wrap.dataset.detent;
      if (pad.left === 444 || pad.bottom === parseFloat(body.style.getPropertyValue('--home-bottom')))
        map.setPadding({ top: 0, bottom: 0, left: 0, right: 0 }, { vehicleFollow: true });
    }
    layoutTop();
  }
  LAYERS.onChange(sync);
  const observer = new MutationObserver(sync),
    queue = () => (clearTimeout(S.timer), void (S.timer = window.setTimeout(() => void refresh(), 300)));
  (
    [
      [body, 'class'],
      [document.documentElement, 'data-onboarding'],
    ] as const
  ).forEach(([el, a]) => observer.observe(el, { attributes: true, attributeFilter: [a] }));
  new ResizeObserver(() => fit()).observe(wrap);
  addEventListener('resize', () => (sync(), fit()));
  map.on('moveend', queue);
  document.addEventListener('visibilitychange', queue);
  addEventListener('online', () => void refresh(true));
  setInterval(() => void refresh(), 10000);
  return !wide() ? home.kind : undefined;
}
