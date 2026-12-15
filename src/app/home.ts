// The idle search field and nearby departures share one sheet. Opening any other
// layer hands the same field back to search and stops polling for departures.
import { LAYERS } from '../layers.ts';
import { nearbyServices } from '../nearby.ts';
import { platformWord } from './live-vehicles.ts';
import { followDeparture } from './vehicle-follow.ts';
import { nowMs } from '../now.ts';
import { distM } from '../geo.ts';
import { fmtDist } from '../util.ts';
import { SAVED_PLACES } from '../saved-places.ts';
import { KANTE_BOARD, type BoardDeparture } from '../engine-departures.ts';
import { map } from './map.ts';
import { homeView } from './state.ts';
import { gpsOn, userLngLat } from './location.ts';
import { PLATFORMS, nearestStops, openBoardById, platformsReady, startPlatforms } from './platforms.ts';
import { fmtTime } from './journey-steps.ts';
import { shortcuts } from './saved-places-ui.ts';
import { chainIcon, h, kBadge, kBtn, kIcon, kSaid } from './sheet.ts';
import { bindSheet, enterSheet, moveSheet, type Detent } from './sheet-motion.ts';
import { wrap } from './search.ts';
import { layoutTop } from './trip-ends.ts';

type Stop = { id: string; name: string; distance: number; board: BoardDeparture[] | null | undefined };
const destination = (d: BoardDeparture) => d.headsign || d.towards;
function stopRow(stop: Stop, now: number) {
  const name = h('strong', null, stop.name);
  name.translate = false;
  const open = () => { void openBoardById(stop.id); };
  const header = kBtn('home-station', null, open, name, h('small', null, fmtDist(stop.distance)), kIcon('right', 15));
  header.dataset.service = stop.id;
  const section = h('section', 'home-stop', header);
  const services = nearbyServices(stop.board || [], now);
  for (const [key, d] of services) {
    const min = Math.round((d.time - now) / 60000);
    const time = d.cancelled ? 'Cancelled' : min >= 60 ? fmtTime(d.time) : min < 1 ? 'Now' : `${min} min`;
    const to = h('span', 'home-direction', destination(d));
    to.translate = false;
    const when = h('b', d.cancelled ? 'late' : d.live ? 'home-live' : null,
      !d.cancelled && d.live ? kSaid('Live ') : null, time);
    const board = h('span', 'home-boarding', to);
    if (d.label) board.append(h('small', d.plannedLabel ? 'changed' : null, platformWord(d.shown), ' ',
      d.plannedLabel && d.plannedLabel !== d.label ? d.plannedLabel + ' → ' : null, d.label));
    const show = d.cancelled || !d.tripId ? open : () => followDeparture(d);
    const row = kBtn('home-line', null, show, kBadge(d.shown, 'lg', chainIcon(d.shown)), board, when);
    row.dataset.service = stop.id + key;
    section.append(row);
  }
  if (stop.board === undefined) {
    section.setAttribute('aria-busy', 'true');
    section.append(h('div', 'skeleton'));
  } else if (!services.size) section.append(h('p', null, stop.board ? 'No departures in the next hours.' : 'Departures unavailable'));
  return section;
}

export function start() {
  const body = document.body;
  const list = h('div', 'home-list kj');
  const saved = h('div', 'home-saved', shortcuts('to', true));
  SAVED_PLACES.KEY.onChange(() => saved.replaceChildren(shortcuts('to', true)));
  const grip = kBtn('home-grip', null, () => settle(detent === 'full' ? 'low' : detent === 'mid' ? 'full' : 'mid'), h('span'));
  wrap.prepend(grip);
  wrap.append(saved, list);
  let detent: Detent = 'low';
  const home = LAYERS.kind('home', {
    close: () => { motion.reset(); settle('low'); },
    reopen: ({ d }) => { settle(d === 'full' ? 'full' : 'mid'); return true; },
  });
  let previous: { center: LngLat; zoom: number; bearing: number; pitch: number; nearMe: boolean } | undefined;
  let visible = false, version = 0, refreshed = 0;
  let stops: Stop[] = [], last = '', anchor: LngLat | null = null, busy = false;
  const active = () => visible && (detent !== 'low' || innerWidth >= 700) && !document.hidden;
  function draw() {
    if (!active() || !anchor || (busy && !stops.length)) return;
    const now = nowMs();
    const heading = h('h2', null, gpsOn() && userLngLat && distM(anchor, userLngLat) < 100 ? 'Nearby departures' : 'Departures near map centre');
    const rows = stops.map(s => stopRow(s, now));
    const key = heading.textContent + rows.map(row => row.outerHTML).join('');
    if (key === last) return;
    last = key;
    const focus = document.activeElement;
    const service = focus instanceof HTMLElement && list.contains(focus) ? focus.dataset.service : null;
    // Don't detach a departure under someone's finger just because
    // a different station finished loading.
    if (rows.length && rows.length === list.querySelectorAll('.home-stop').length) {
      list.firstElementChild?.replaceWith(heading);
      list.querySelectorAll('.home-stop').forEach((el, i) => {
        if (el.outerHTML !== rows[i].outerHTML) el.replaceWith(rows[i]);
      });
      list.querySelector(':scope > .pill-btn')?.remove();
    } else list.replaceChildren(heading, ...rows);
    if (!rows.length) list.append(h('p', null, PLATFORMS.size ? 'No stops nearby. Move the map or search for a stop.' : 'Departures unavailable'));
    if (stops.some(s => s.board === null)) list.append(kBtn('pill-btn', null, () => void refresh(true), 'Try again'));
    if (service && !focus?.isConnected) (Array.from(list.querySelectorAll<HTMLElement>('[data-service]')).find(el => el.dataset.service === service) || grip).focus({ preventScroll: true });
  }
  async function refresh(force = false, target?: LngLat) {
    if (!active() || (!target && map.isMoving())) return;
    const ll = target ?? (map.getCenter().toArray() as LngLat);
    const moved = !anchor || distM(anchor, ll) > 65;
    if (!moved && (busy || (!force && Date.now() - refreshed < 30000))) { draw(); return; }
    const request = ++version;
    busy = true;
    anchor = ll;
    if (moved) {
      last = '';
      stops = [];
      list.replaceChildren(h('p', null, 'Loading departures…'));
      list.scrollTop = 0;
    }
    startPlatforms();
    await platformsReady;
    if (request !== version || !active()) {
      if (request === version) { busy = false; refreshed = 0; }
      return;
    }
    // The local index already knows the nearest stops. Make them tappable
    // immediately, keep recent boards visible and fill each one independently.
    const result: Stop[] = nearestStops(ll, 3).map(id => {
      const station = PLATFORMS.get(id)!;
      const distance = Math.min(...station.edges.map(e => distM(ll, e.ll)));
      const board = KANTE_BOARD.recent(id, station) ?? undefined;
      return { id, name: station.name, distance, board };
    });
    stops = result;
    draw();
    await Promise.all(result.map(async stop => {
      const board = await KANTE_BOARD.load(stop.id, PLATFORMS.get(stop.id)!).catch(() => null);
      if (request !== version) return;
      stop.board = board;
      draw();
    }));
    if (request !== version) return;
    busy = false;
    refreshed = Date.now();
    draw();
  }
  function positions() {
    const full = wrap.offsetTop;
    const bottom = full + wrap.offsetHeight;
    const inset = parseFloat(getComputedStyle(wrap).paddingBottom);
    const low = Math.max(full, bottom - grip.offsetHeight - 54 - 14 - inset);
    const mid = Math.min(low, Math.max(full, bottom - Math.max(310, Math.min(innerHeight * .56, 540))));
    return { low, mid, full };
  }
  let fullTop = 0;
  function fit(enter = false) {
    if (!visible) return;
    if (motion.dragging()) { motion.remeasure(); return; }
    const side = innerWidth >= 700;
    const pos = positions();
    fullTop = pos.full;
    if (!side && detent === 'mid' && pos.mid === pos.full) detent = 'full';
    const bottom = innerHeight - pos[detent];
    const collapsed = !side && detent === 'low';
    saved.inert = list.inert = collapsed;
    wrap.dataset.detent = side ? 'full' : detent;
    grip.setAttribute('aria-expanded', String(detent === 'full'));
    grip.setAttribute('aria-label', detent === 'full' ? 'Show more of the map' : 'Show nearby departures');
    if (side) wrap.style.transform = '';
    else (enter ? enterSheet : moveSheet)(wrap, pos[detent] - fullTop);
    body.style.setProperty('--home-bottom', bottom + 'px');
    const padding = { top: 0, left: side ? 444 : 0, right: 0, bottom: side ? 0 : bottom };
    const prev = map.getPadding();
    if (prev.bottom !== padding.bottom || prev.left !== padding.left) map.setPadding(padding);
  }
  function settle(d: Detent) {
    if (d !== detent) list.scrollTop = 0;
    detent = d;
    if (d === 'low') home.out();
    else home.open({ d });
    fit();
    void refresh();
  }
  const motion = bindSheet({
    el: wrap, grip, scroll: () => list,
    enabled: () => visible && innerWidth < 700, current: () => detent, positions,
    drag: y => moveSheet(wrap, y - fullTop, false), settle, hideAt: () => 150,
  });
  list.addEventListener('focusin', e => {
    if (visible && detent !== 'full' && (e.target as HTMLElement).matches(':focus-visible')) settle('full');
  });
  // Chromium can skip history created before the first interaction.
  // Cover that one case with a native close request while home is on top.
  const Watcher = (window as Window & { CloseWatcher?: new () => EventTarget & { destroy(): void } }).CloseWatcher;
  let firstBack: InstanceType<NonNullable<typeof Watcher>> | undefined;
  function sync() {
    const layer = LAYERS.top();
    if (layer === 'home' && innerWidth >= 700) home.close();
    const show = (!layer || layer === 'home' || layer === 'menu' || layer === 'views') && !body.matches('.plan-open,.searching,.journey-mode,.places-open,.pin-armed,.vehicle-following,.sim-mode,.hikes-open') && !document.documentElement.dataset.onboarding;
    if (Watcher && show && layer === 'home' && innerWidth < 700 && !navigator.userActivation?.hasBeenActive) {
      if (!firstBack) {
        firstBack = new Watcher();
        firstBack.addEventListener('close', () => { if (LAYERS.top() === 'home') home.close(); });
      }
    } else {
      firstBack?.destroy();
      firstBack = undefined;
    }
    if (show === visible) return;
    visible = show;
    body.classList.toggle('home-open', show);
    if (show) {
      list.scrollTop = 0;
      fit(true);
      // Setting padding stops MapLibre's camera animation. Restore the view
      // only after fit(), and request boards at the destination immediately.
      const restore = homeView.returning;
      homeView.returning = false;
      const here = !previous || previous.nearMe;
      const center = restore ? (here && userLngLat) || previous?.center : undefined;
      if (center) map.flyTo({
        center, zoom: previous?.zoom ?? 15, bearing: previous?.bearing ?? 0,
        pitch: previous?.pitch ?? 0, duration: 550,
      });
      void refresh(false, center);
    } else {
      const center = map.getCenter().toArray() as LngLat;
      previous = { center, zoom: map.getZoom(), bearing: map.getBearing(), pitch: map.getPitch(),
        nearMe: !!userLngLat && distM(center, userLngLat) < 100 };
      motion.reset();
      wrap.style.transform = wrap.style.transition = '';
      delete wrap.dataset.detent;
      // Releasing the home inset is a layout change. Let a selected vehicle keep its camera.
      const pad = map.getPadding();
      if (pad.left === 444 || pad.bottom === parseFloat(body.style.getPropertyValue('--home-bottom')))
        map.setPadding({ top: 0, bottom: 0, left: 0, right: 0 }, { vehicleFollow: true });
    }
    layoutTop();
  }
  LAYERS.onChange(sync);
  const observer = new MutationObserver(sync);
  observer.observe(body, { attributes: true, attributeFilter: ['class'] });
  observer.observe(document.documentElement, { attributes: true, attributeFilter: ['data-onboarding'] });
  new ResizeObserver(() => fit()).observe(wrap);
  addEventListener('resize', () => { sync(); fit(); });
  let timer = 0;
  const queue = () => { clearTimeout(timer); timer = window.setTimeout(() => void refresh(), 300); };
  map.on('moveend', queue);
  document.addEventListener('visibilitychange', queue);
  addEventListener('online', () => void refresh(true));
  setInterval(() => void refresh(), 10000);
  return innerWidth < 700 ? home.kind : undefined;
}
