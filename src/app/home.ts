// The idle search field and nearby departures share one sheet. Opening any other
// layer hands the same field back to search and stops polling for departures.
import { LAYERS } from '../layers.ts';
import { nowMs } from '../now.ts';
import { distM } from '../geo.ts';
import { fmtDist } from '../util.ts';
import { SAVED_PLACES } from '../saved-places.ts';
import { KANTE_BOARD, type BoardDeparture } from '../engine-departures.ts';
import { map } from './map.ts';
import { gpsOn, userLngLat, onFix } from './location.ts';
import { PLATFORMS, nearestStops, openBoardById, platformsReady, startPlatforms } from './platforms.ts';
import { fmtTime } from './journey-steps.ts';
import { shortcuts } from './saved-places-ui.ts';
import { chainIcon, h, kBadge, kBtn, kIcon, kSaid } from './sheet.ts';
import { wrap } from './search.ts';
import { layoutTop } from './trip-ends.ts';

type Stop = { id: string; name: string; distance: number; board: BoardDeparture[] | null };
const destination = (d: BoardDeparture) => d.headsign || d.towards;
function stopRow(stop: Stop, now: number) {
  const name = h('strong', null, stop.name);
  name.translate = false;
  const open = () => { void openBoardById(stop.id); };
  const section = h('section', 'home-stop', kBtn('home-station', null, open,
    name, h('small', null, fmtDist(stop.distance)), kIcon('right', 15)));
  const seen = new Set<string>();
  for (const d of stop.board || []) {
    if (d.time < now) continue;
    const key = JSON.stringify([d.shown.category, d.shown.number, destination(d), d.cancelled]);
    if (seen.has(key)) continue;
    seen.add(key);
    const min = Math.floor((d.time - now) / 60000);
    const time = d.cancelled ? 'Cancelled' : min >= 60 ? fmtTime(d.time) : min < 1 ? 'Now' : `${min} min`;
    const to = h('span', 'home-direction', destination(d));
    to.translate = false;
    const when = h('b', d.cancelled ? 'late' : d.live ? 'home-live' : null,
      !d.cancelled && d.live ? kSaid('Live ') : null, time);
    const row = kBtn('home-line', null, open, kBadge(d.shown, 'lg', chainIcon(d.shown)), to, when);
    row.dataset.service = stop.id + key;
    section.append(row);
    if (seen.size === 4) break;
  }
  if (!seen.size) section.append(h('p', null, stop.board ? 'No departures in the next hours.' : 'Departures unavailable'));
  return section;
}

export function start() {
  const body = document.body;
  const list = h('div', 'home-list kj');
  const saved = h('div', 'home-saved', shortcuts('to', true));
  SAVED_PLACES.KEY.onChange(() => saved.replaceChildren(shortcuts('to', true)));
  const grip = kBtn('home-grip', null, () => toggle(!collapsed), h('span'));
  wrap.prepend(grip);
  wrap.append(saved, list);
  let visible = false, collapsed = false, version = 0, refreshed = 0;
  let stops: Stop[] = [], last = '', anchor: LngLat | null = null, busy = false;
  const active = () => visible && !collapsed && !document.hidden;
  function draw() {
    if (!active() || !anchor) return;
    const now = nowMs();
    const heading = h('h2', null, gpsOn() && userLngLat && distM(anchor, userLngLat) < 100 ? 'Nearby departures' : 'Departures near map centre');
    const rows = stops.map(s => stopRow(s, now));
    const key = heading.textContent + rows.map(row => row.outerHTML).join('');
    if (key === last) return;
    last = key;
    const focus = document.activeElement;
    const service = focus instanceof HTMLElement && list.contains(focus) ? focus.dataset.service : null;
    list.replaceChildren(heading, ...rows);
    if (!rows.length) list.append(h('p', null, 'No stops nearby. Move the map or search for a stop.'));
    if (service) (Array.from(list.querySelectorAll<HTMLElement>('[data-service]')).find(el => el.dataset.service === service) || grip).focus({ preventScroll: true });
  }
  async function refresh(force = false) {
    if (!active()) return;
    const ll = map.getCenter().toArray() as LngLat;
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
    const result = await Promise.all(nearestStops(ll, 3).map(async id => {
      const station = PLATFORMS.get(id)!;
      const distance = Math.min(...station.edges.map(e => distM(ll, e.ll)));
      const board = await KANTE_BOARD.load(id, station).catch(() => null);
      return { id, name: station.name, distance, board };
    }));
    if (request !== version) return;
    busy = false;
    refreshed = Date.now();
    stops = result;
    draw();
  }
  function fit() {
    if (!visible) return;
    const side = innerWidth >= 700;
    const bottom = Math.max(0, innerHeight - wrap.getBoundingClientRect().top);
    body.style.setProperty('--home-bottom', bottom + 'px');
    const padding = { top: 0, left: side ? 444 : 0, right: 0, bottom: side ? 0 : bottom };
    const prev = map.getPadding();
    if (prev.bottom !== padding.bottom || prev.left !== padding.left) map.setPadding(padding);
  }
  function toggle(value: boolean) {
    collapsed = value;
    body.classList.toggle('home-small', value);
    grip.setAttribute('aria-expanded', String(!value));
    grip.setAttribute('aria-label', value ? 'Show nearby departures' : 'Show more of the map');
    fit();
    void refresh();
  }
  let down = 0;
  grip.onpointerdown = e => { down = e.clientY; grip.setPointerCapture(e.pointerId); };
  grip.onpointerup = e => {
    if (Math.abs(e.clientY - down) < 10) return;
    toggle(e.clientY > down);
    grip.addEventListener('click', e => e.stopImmediatePropagation(), { capture: true, once: true });
  };
  function sync() {
    const layer = LAYERS.top();
    const show = (!layer || layer === 'menu') && !body.matches('.plan-open,.searching,.journey-mode,.places-open,.pin-armed,.vehicle-following,.sim-mode,.hikes-open') && !document.documentElement.dataset.onboarding;
    if (show === visible) return;
    visible = show;
    body.classList.toggle('home-open', show);
    if (show) toggle(collapsed);
    else {
      const pad = map.getPadding();
      if (pad.left === 444 || pad.bottom === parseFloat(body.style.getPropertyValue('--home-bottom')))
        map.setPadding({ top: 0, bottom: 0, left: 0, right: 0 });
    }
    layoutTop();
  }
  LAYERS.onChange(sync);
  const observer = new MutationObserver(sync);
  observer.observe(body, { attributes: true, attributeFilter: ['class'] });
  observer.observe(document.documentElement, { attributes: true, attributeFilter: ['data-onboarding'] });
  new ResizeObserver(fit).observe(wrap);
  addEventListener('resize', fit);
  let timer = 0;
  const queue = () => { clearTimeout(timer); timer = window.setTimeout(() => void refresh(), 300); };
  map.on('moveend', queue);
  onFix(queue);
  document.addEventListener('visibilitychange', queue);
  addEventListener('online', () => void refresh(true));
  setInterval(() => void refresh(), 10000);
  sync();
}
