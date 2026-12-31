import { uicOf } from '../station-identity.ts';
import { incomingLink } from '../incoming.ts';
import { mapSpace } from './map-space.ts';
import { publicPoint } from '../public-points.ts';
import * as maplibregl from 'maplibre-gl';
import { map } from './map.ts';
import { pinTap } from './pins.ts';
import { prefetchPlaces } from './map-places.ts';
import { showStops, transit, transitHit, transitTaps } from './transit.ts';
import { SLOTS } from '../extensions/slots.ts';
import { fmtTime, icon, mapWords } from './journey-steps.ts';
import { lateMark, mk } from '../dom.ts';
import { platformKey } from '../util.ts';
import { badge, levelShort, nounOf } from './live-vehicles.ts';
import { placeView, popup } from './state.ts';
import { showDestinationJourney } from './trip-ends.ts';
import { RefreshFlow } from '../refresh-flow.ts';
import { loadRules, rulesNow } from '../rules.ts';
import { KANTE_BOARD, type BoardDeparture } from '../engine-departures.ts';
import { KANTE } from '../engine.ts';
import { nowMs } from '../now.ts';
import { WALK_PACE } from '../walk-pace.ts';
import { LAYERS, popupLayer } from '../layers.ts';
import { load } from '../lazy.ts';
import { showToast } from '../toast.ts';
import { viewChosen } from './location.ts';
import type { PlatformMode } from '../platform-pack.ts';
import {
  NEAREST_M,
  PLATFORMS,
  engineFailure,
  engineMessage,
  getPlatformFailures,
  nearestStops,
  onPlatformsLoaded,
  platformDetail,
  platformsReady,
  startPlatforms,
  startPlatformsIfKept,
} from './platform-store.ts';
export {
  PLATFORMS,
  engineFailure,
  engineMessage,
  nearestStops,
  platformDetail,
  platformsReady,
  startPlatforms,
  startPlatformsIfKept,
};

type PlatformTap = { properties: { id: string; i: number | null } };
type Child = Node | string | false | null | undefined;
const el = <K extends keyof HTMLElementTagNameMap>(tag: K, cls?: string | null, ...kids: Child[]) =>
  ((n) => (kids.forEach((k) => k && n.append(k)), n))(mk(tag, cls));
const mkBtn = (cls: string, onClick: () => void, html?: string | null, ...kids: Child[]) => {
  const b = Object.assign(mk('button', cls), { type: 'button', ...(html ? { innerHTML: html } : {}) });
  return (
    kids.forEach((k) => k && b.append(k)), b.addEventListener('click', (e) => (e.stopPropagation(), onClick())), b
  );
};
const GO_SVG =
  '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M5.5 20v-6.5a4 4 0 0 1 4-4h9" /><path d="M14.5 5.5l4 4-4 4" /></svg>';
const WARN_SVG =
  '<svg class="pf-pl-ic" viewBox="0 0 24 24" aria-hidden="true"><path d="M12 4l9.3 16H2.7L12 4zM12 10v4.5"/><path d="M12 17.3h.01" stroke-width="2.6"/></svg>';
export const nearbyBoards = (hash: string) => incomingLink(hash)?.kind === 'departures';
export function boardOf(hash: string): string | null {
  const link = incomingLink(hash);
  return link?.kind === 'board' ? link.id : null;
}
export { platformKey };
const BOTTOM_ROOM = 30,
  OTHERS = 3;
const MODE_WORD: Record<PlatformMode, string> = {
  train: 'Train',
  tram: 'Tram',
  bus: 'Bus',
  boat: 'Boat',
  cable: 'Cable car',
};
let boardAsks = 0;
const base64 = (file: ArrayBuffer) => {
  let text = '';
  const bytes = new Uint8Array(file);
  for (let i = 0; i < bytes.length; i += 32768) text += String.fromCharCode(...bytes.subarray(i, i + 32768));
  return btoa(text);
};
const edgeCentre = (edges: { ll: LngLat }[]): LngLat =>
  edges.reduce<LngLat>((s, e) => [s[0] + e.ll[0] / edges.length, s[1] + e.ll[1] / edges.length], [0, 0]);
onPlatformsLoaded((file) => {
  transit('words', mapWords());
  transit('pack', base64(file));
  prefetchPlaces();
});
export const platformPopup = new maplibregl.Popup({
  closeButton: false,
  closeOnClick: false,
  className: 'pf-pop',
  maxWidth: 'none',
  offset: 16,
});
popupLayer(platformPopup, 'popup');
const topUiPx = () => (parseFloat(getComputedStyle(document.documentElement).getPropertyValue('--top-ui')) || 0) + 8;
const panDelta = (lo: number, hi: number, min: number, max: number) =>
  lo < min ? lo - min : hi > max ? Math.min(hi - max, lo - min) : 0;
platformPopup.on('open', () =>
  requestAnimationFrame(function fit() {
    if (!platformPopup.isOpen() || document.body.matches('.following, .vehicle-following')) return;
    if (map.isMoving()) return void map.once('moveend', fit);
    const r = platformPopup.getElement()?.getBoundingClientRect();
    if (r)
      ((dx, dy) => (dx || dy) && map.panBy([dx, dy]))(
        panDelta(r.left, r.right, mapSpace.side - 40, innerWidth - 8),
        panDelta(r.top, r.bottom, topUiPx(), innerHeight - 8 - mapSpace.foot),
      );
  }),
);
let under: { req: number; show: (stay: boolean) => void } | null = null;
export const closeBoard = () => (
  ([popup.req, popup.place, under] = [popup.req + 1, null, null]), platformPopup.remove()
);
const showUnder = (stay = false) =>
  ((u) => ((under = null), u && u.req === popup.req && platformPopup.isOpen() && u.show(stay)))(under);
LAYERS.onChange(() => under && LAYERS.top() === 'popup' && showUnder());
const directionsButton = (id: string, st: { name: string; mode: PlatformMode; edges: { ll: LngLat }[] }) =>
  mkBtn(
    'pf-go',
    () =>
      ((kanteId) =>
        showDestinationJourney({
          title: st.name,
          subtitle: MODE_WORD[st.mode],
          lngLat: publicPoint(edgeCentre(st.edges)),
          ...(kanteId ? { kanteId, origin: 'kante' } : {}),
        }))(KANTE?.stationIdOf(id) || undefined),
    GO_SVG,
    'Directions',
  );
const followFromBoard = (d: BoardDeparture) =>
  void load(import.meta.url, () => import('./vehicle-follow.ts')).then(
    (m) => (m.followDeparture(d), LAYERS.top() === 'popup' && showUnder(true)),
    (e: unknown) => (console.warn(e), showUnder()),
  );
export async function openPlatform(f: PlatformTap) {
  const had = under;
  [popup.place, under] = [null, null];
  if (had && LAYERS.top() !== 'popup') LAYERS.of(LAYERS.top()!).close();
  const uic = String(f.properties.id),
    st = PLATFORMS.get(uic),
    whole = !!st && f.properties.i == null;
  const edge = whole ? { ref: '', level: null, ll: edgeCentre(st.edges) } : st?.edges[f.properties.i!];
  if (!st || !edge) return;
  const req = ++popup.req,
    word = edge.ref ? nounOf(st.mode) : st.mode === 'train' || st.mode === 'cable' ? 'Station' : 'Stop';
  const dot = Object.assign(mk('span', 'pf-dot', edge.ref), edge.ref ? {} : { innerHTML: icon(st.mode) });
  let limit = KANTE_BOARD.turn()?.few ?? 6,
    last: BoardDeparture[] = [],
    drawn = '',
    askedAt = nowMs(),
    handMoved = false,
    wide = map.getContainer().clientWidth,
    turnT = 0;
  const head = el(
    'div',
    'pf-head',
    dot,
    el(
      'div',
      'pf-name',
      mk('b', null, st.name),
      mk(
        'small',
        null,
        (edge.ref ? `${word} ${edge.ref}` : word) + (edge.level ? ` · Level ${levelShort(edge.level)}` : ''),
      ),
    ),
  );
  const note = mk('p', 'pf-note', 'Loading departures…'),
    list = mk('ul', 'pf-list'),
    stale = mk('p', 'pf-note pf-stale');
  const acts = el(
    'div',
    'pf-acts',
    directionsButton(uic, st),
    ...SLOTS.render('platform.views', (v) =>
      v({ uic, edge: { ll: edge.ll, ref: edge.ref, level: edge.level ?? null }, whole }),
    ),
  );
  const box = el('div', 'pf-box', head, note, list, stale, acts);
  platformPopup.setLngLat(edge.ll).setDOMContent(box).addTo(map);
  showStops({ open: uic, platform: edge.ref });
  const noun = nounOf(st.mode),
    selected = whole ? undefined : { key: platformKey(edge.ref), points: [f.properties.i!] };
  let shown = new Map<string, { li: HTMLElement; sig: string }>();
  const alive = () => req === popup.req && platformPopup.isOpen(),
    anchor = () => platformPopup.setLngLat(edge.ll);
  const resetList = () => ((drawn = ''), list.replaceChildren(), shown.clear()),
    placeCard = (asked = false) => (anchor(), keepOnScreen(asked));
  const keepUnder = (row: HTMLElement) => {
    const cam = {
      center: map.getCenter(),
      zoom: map.getZoom(),
      bearing: map.getBearing(),
      pitch: map.getPitch(),
      padding: map.getPadding(),
    };
    suspended();
    platformPopup.getElement()?.classList.add('pf-under');
    under = {
      req,
      show: (stay) => (
        platformPopup.getElement()?.classList.remove('pf-under'),
        stay && void refresh(),
        !stay &&
          (map.easeTo({ ...cam, duration: 600 }),
          anchor(),
          (row.isConnected ? row : list.querySelector<HTMLElement>('button'))?.focus({ preventScroll: true }),
          void refresh())
      ),
    };
  };
  const rowOf = (d: BoardDeparture, place: string, changed: boolean) => {
    const isCh = !!place && changed,
      chip = place ? mk('span', isCh ? 'pf-pl changed' : 'pf-pl') : null;
    if (chip)
      isCh && Object.assign(chip, { innerHTML: WARN_SVG, title: `${noun} ${place}, not ${d.plannedLabel}` }),
        chip.append(
          mk('span', 'sr-only', `${noun} `),
          place,
          ...(isCh ? [mk('span', 'sr-only', `, not ${d.plannedLabel}`)] : []),
        );
    const row = mkBtn(
      d.cancelled ? 'pf-row cancelled' : 'pf-row',
      () => (keepUnder(row), followFromBoard(d)),
      null,
      mk('time', null, fmtTime(d.time)),
      badge(d.shown),
      mk('span', 'pf-to', d.headsign || d.towards || ''),
      d.cancelled ? mk('span', 'pf-cx', 'Cancelled') : d.late > 0 && lateMark(d.late, 'j-delay'),
      chip,
    );
    return el('li', null, row);
  };
  const keepOnScreen = (asked: boolean, done?: () => void, again = false) => {
    if (!alive()) return;
    if (map.isMoving()) return void map.once('moveend', () => keepOnScreen(asked, done, again));
    const card = platformPopup.getElement()?.getBoundingClientRect();
    if (!card || (!asked && handMoved) || card.bottom <= 0 || card.top >= window.innerHeight) return done?.();
    const below = card.bottom + BOTTOM_ROOM + mapSpace.foot - window.innerHeight,
      above = topUiPx() - card.top;
    const want = below > 0 ? below : above > 0 ? above : 0,
      by = want > 0 ? Math.max(0, Math.min(want, below > 0 ? -above : -below)) : 0;
    if (by > 0) map.panBy([0, below > 0 ? by : -by], { duration: 250 });
    if (want - by > 0) {
      const floor = window.innerHeight < 480 || document.documentElement.hasAttribute('data-big-text') ? 64 : 120;
      list.style.maxHeight = `${Math.max(Math.min(floor, list.clientHeight), list.clientHeight - (want - by))}px`;
      if (!again) return void requestAnimationFrame(() => keepOnScreen(asked, done, true));
    }
    done?.();
  };
  const laterRow = () =>
    el(
      'li',
      'pf-later',
      mkBtn(
        'pf-later-btn',
        () => {
          const from = limit;
          [limit, drawn] = [limit + KANTE_BOARD.turn()!.few, ''];
          draw(last);
          anchor();
          const first = list.querySelectorAll<HTMLElement>('.pf-row')[from];
          first?.focus({ preventScroll: true });
          keepOnScreen(
            true,
            () =>
              first?.isConnected &&
              ((lr, rr) => rr.bottom > lr.bottom && (list.scrollTop += rr.top - lr.top))(
                list.getBoundingClientRect(),
                first.getBoundingClientRect(),
              ),
          );
        },
        null,
        'Later departures',
      ),
    );
  const draw = (board: BoardDeparture[]): boolean => {
    last = board;
    const page = KANTE_BOARD.page(board, nowMs(), selected, limit);
    if (!page) return false;
    const rows = page.rows.map(({ index, repeat, show, changed }) => {
      const d = board[index],
        place = show ? d.label : '',
        key = JSON.stringify([d.tripId || [d.time, d.shown, d.headsign || d.towards], d.serviceDate, d.seq, repeat]),
        sig = JSON.stringify([
          key,
          d.time,
          d.shown,
          d.headsign || d.towards,
          d.late,
          d.cancelled,
          place,
          changed,
          d.plannedLabel,
        ]);
      return { d, key, place, changed, sig };
    });
    const text = !page.active ? 'No departures in the next hours.' : page.others ? 'From other platforms:' : '';
    const sig = text + rows.map((r) => r.sig).join('|') + (page.more ? '+' : '');
    if (sig === drawn) return false;
    [drawn, note.textContent] = [sig, text];
    const active = list.contains(document.activeElement) ? (document.activeElement as HTMLElement) : null;
    const buttons = () => [...list.querySelectorAll<HTMLElement>('button')],
      activeAt = active ? buttons().indexOf(active) : -1;
    const activeKey =
      active &&
      ([...shown].find(([, r]) => r.li.contains(active))?.[0] ?? (active.closest('.pf-later') ? 'later' : null));
    const next = new Map<string, { li: HTMLElement; sig: string }>(),
      lis = rows.map(({ d, key, place, changed, sig }) => {
        const had = shown.get(key),
          li = had && had.sig === sig ? had.li : rowOf(d, place, changed);
        return (next.set(key, { li, sig }), li);
      });
    shown = next;
    if (page.more) lis.push(list.querySelector<HTMLElement>(':scope > .pf-later') ?? laterRow());
    for (const c of [...list.children]) if (!lis.includes(c as HTMLElement)) c.remove();
    lis.forEach((li, i) => list.children[i] !== li && list.insertBefore(li, list.children[i] ?? null));
    if (active && document.activeElement !== active) {
      const again =
          activeKey === 'later'
            ? list.querySelector<HTMLElement>('.pf-later-btn')
            : activeKey && next.get(activeKey)?.li.querySelector('button'),
        allBtns = buttons();
      (again || allBtns[Math.min(activeAt, allBtns.length - 1)])?.focus({ preventScroll: true });
    }
    return true;
  };
  const flow = new RefreshFlow('board');
  let timer = 0;
  const hidden = () => document.hidden || !!under;
  const suspended = () => {
    clearTimeout(timer);
    flow.cancel();
  };
  const showStale = () => {
    stale.textContent =
      navigator.onLine === false
        ? `No connection · departures as of ${fmtTime(askedAt)}`
        : `Departures as of ${fmtTime(askedAt)}`;
  };
  const byHand = (e: { originalEvent?: unknown }) => e.originalEvent && (handMoved = true);
  const onTurn = () => {
    if (!alive()) return void map.off('resize', onTurn);
    const w = map.getContainer().clientWidth;
    if (w !== wide)
      (wide = w),
        clearTimeout(turnT),
        (turnT = window.setTimeout(
          () => alive() && ((list.style.maxHeight = ''), anchor(), requestAnimationFrame(() => keepOnScreen(true))),
          150,
        ));
  };
  const refresh = async (force = true) => {
    if (!alive()) return stop();
    if (hidden()) return suspended();
    if (!rulesNow()) {
      await loadRules().catch(() => null);
      if (!alive() || hidden()) return;
      if (!rulesNow()) {
        note.textContent = 'Departures could not be loaded.';
        if (!box.querySelector('.pf-retry'))
          note.after(mkBtn('pf-3d pf-retry', () => void refresh(), null, 'Try again'));
        return;
      }
    }
    const request = flow.start({ force });
    if (!request) return;
    clearTimeout(timer);
    box.querySelector('.pf-retry')?.remove();
    if (!drawn) {
      const recent = KANTE_BOARD.recentSnapshot(uic, st, f.properties.i);
      if (recent) {
        askedAt = recent.at;
        draw(recent.rows);
        anchor();
      } else {
        note.textContent = 'Loading departures…';
        resetList();
      }
    }
    try {
      const board = await KANTE_BOARD.load(uic, st, f.properties.i, false, request.signal);
      if (!request.finish(true)?.replace || !alive()) return;
      askedAt = nowMs();
      stale.textContent = '';
      draw(board);
    } catch (error) {
      const failure = request.finish(false, { kept: !!drawn });
      if (!failure?.accepted || !alive()) return;
      if (failure.stale) showStale();
      else {
        resetList();
        const why = engineFailure(error);
        note.textContent = why ? engineMessage(why, 'Departures') : 'Departures could not be loaded.';
        if (why !== 'off') note.after(mkBtn('pf-3d pf-retry', () => void refresh(), null, 'Try again'));
      }
    }
    placeCard();
    const wait = flow.view({ hidden: hidden() })?.wait;
    if (wait != null) timer = window.setTimeout(() => void refresh(), wait * 1000);
  };
  const onShow = () => (hidden() ? suspended() : void refresh());
  const onMap = (ev: 'movestart' | 'resize', fn: (e: never) => void) => (
    map.on(ev as never, fn), () => map.off(ev as never, fn)
  );
  const onDom = (t: EventTarget, ev: string, fn: () => void) => (
    t.addEventListener(ev, fn), () => t.removeEventListener(ev, fn)
  );
  const tick = window.setInterval(
    () => (!alive() ? stop() : !document.hidden && drawn && draw(last) && placeCard()),
    5000,
  );
  const offs = [
    () => clearInterval(tick),
    suspended,
    onMap('movestart', byHand),
    onMap('resize', onTurn),
    onDom(document, 'visibilitychange', onShow),
    onDom(globalThis, 'online', onShow),
  ];
  const stop = () => {
    offs.forEach((fn) => fn());
    if (req === popup.req || !platformPopup.isOpen()) showStops({ open: '', platform: '' });
  };
  platformPopup.once('close', stop);
  void refresh();
}
async function openStopBoard(id: string, near: string[]) {
  const st = PLATFORMS.get(id);
  if (!st) return;
  viewChosen();
  const c = map.getContainer(),
    side = c.clientWidth >= 700 && (document.body.classList.contains('journey-mode') || placeView.side) ? 222 : 0;
  map.flyTo({
    center: edgeCentre(st.edges),
    zoom: Math.max(map.getZoom(), 17),
    bearing: 0,
    pitch: 0,
    offset: [side, -Math.round(c.clientHeight * 0.22)],
    padding: { top: 0, bottom: 0, left: 0, right: 0 },
    maxDuration: 2500,
  });
  const opening = openPlatform({ properties: { id, i: null } }),
    req = popup.req;
  await opening;
  if (req !== popup.req) return;
  const card = platformPopup.getElement(),
    head = card?.querySelector('.pf-head'),
    name = card?.querySelector<HTMLElement>('.pf-name b');
  const others = near
    .filter((o) => o !== id)
    .flatMap((o) => ((ost) => (ost ? [[o, ost] as const] : []))(PLATFORMS.get(o)));
  if (head && others.length)
    head.after(
      el(
        'div',
        'pf-near',
        mk('span', 'pf-near-label', 'Also near:'),
        ...others.map(([o, ost]) =>
          mkBtn(
            'pf-near-btn',
            () => void openStopBoard(o, near),
            null,
            Object.assign(mk('span', null, ost.name), { translate: false }),
            mk('small', null, MODE_WORD[ost.mode]),
          ),
        ),
      ),
    );
  if (name) Object.assign(name, { tabIndex: -1 }).classList.add('sr-focus'), name.focus({ preventScroll: true });
}
/** False: no such stop. Platforms that did not load are said here. */
async function openBoardWith(pick: () => { id: string; ll: LngLat } | null): Promise<boolean> {
  const ask = ++boardAsks,
    req = popup.req;
  await startPlatforms();
  const target = ask === boardAsks && req === popup.req ? pick() : undefined;
  if (target === null) return !PLATFORMS.size && (showToast('Departures could not be loaded.'), true);
  if (target)
    await openStopBoard(
      target.id,
      [target.id, ...nearestStops(target.ll, 1 + OTHERS).filter((o) => o !== target.id)].slice(0, 1 + OTHERS),
    );
  return true;
}
export const openNearestBoard = (ll: LngLat, reachM = NEAREST_M) =>
  openBoardWith(() => ((id) => (id ? { id, ll } : null))(nearestStops(ll, 1, reachM)[0]));
export const openBoardById = (id: string) =>
  openBoardWith(() => ((st) => (st ? { id, ll: edgeCentre(st.edges) } : null))(PLATFORMS.get(id)));
export type MapTap = { d: number; open: () => void };
const mapTaps: ((p: maplibregl.Point) => MapTap | null)[] = [];
export const addMapTap = (fn: (p: maplibregl.Point) => MapTap | null) => (
  mapTaps.push(fn), () => ((i) => i >= 0 && mapTaps.splice(i, 1))(mapTaps.indexOf(fn))
);
export function start() {
  map.once('idle', () => void startPlatforms(true));
  setTimeout(() => startPlatforms(true), 8000);
  addEventListener('online', () => getPlatformFailures() && void startPlatforms());
  map.on('click', (e) => {
    if (WALK_PACE.drawing() || pinTap(e.lngLat.toArray())) return;
    const hit = transitHit(e.point),
      other = mapTaps
        .map((fn) => fn(e.point))
        .filter((t): t is MapTap => !!t)
        .sort((a, b) => a.d - b.d)[0];
    if (other && (!hit || other.d < hit.distance)) other.open();
    else if (hit && hit.kind !== 'zoom') transitTaps[hit.kind]?.(hit);
    else {
      if (!under) closeBoard();
      if (hit) map.easeTo({ zoom: map.getZoom() + 1, around: e.lngLat, duration: 350 });
    }
  });
  transitTaps.stop = ({ id, edge }) =>
    edge === null ? void openBoardById(id) : void openPlatform({ properties: { id, i: edge } });
  // (a stop of the trip: its platform's departures)
  transitTaps.call = ({ id: station, platform }) => {
    const id = uicOf(station) || station,
      i = PLATFORMS.get(id)?.edges.findIndex((e) => e.key === platformKey(platform)) ?? -1;
    void (i < 0 ? openBoardById(id) : openPlatform({ properties: { id, i } }));
  };
  SLOTS.onChange(
    'platform.views',
    () => !popup.place && platformPopup.isOpen() && (popup.req++, platformPopup.remove()),
  );
}
