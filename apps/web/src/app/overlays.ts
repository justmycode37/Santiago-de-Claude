// Map view switching (map/satellite), overlays and menu controls.
import { map, mapBox } from './map.ts';
import { revealPhotos } from '../map-style.ts';
import { currentTheme, onThemeChange, pageBg, root, setTheme, themeChoice, themeMeta } from '../theme.ts';
import { defineKey, flagKey } from '../store.ts';
import { showBarView, startMapBar } from './map-bar.ts';
import { showLoadFailed, showToast } from '../toast.ts';
import { startPlatforms, startPlatformsIfKept } from './platforms.ts';
import { journey } from './state.ts';
import { SETTINGS } from '../settings.ts';
import { SLOTS, type MapOverlay } from '../extensions/slots.ts';
import { MAP_LAYERS, type MapGroupKey } from '../map-layers.ts';
import { vehUpdate } from './live-vehicles.ts';
import { renderFoot } from './sheet-content.ts';
import { startJourney } from './pill.ts';
import { planChanged } from './journey-actions.ts';
import { LAYERS } from '../layers.ts';
import { lookIs13 } from '../shell/look.ts';
import { load, orWithout } from '../lazy.ts';
import { mk } from '../dom.ts';
import { followPicture, keepPicture } from './map-picture.ts';

export type MapView = 'map' | 'satellite';
export const OVERLAY_MIN_ZOOM = 12.5;
const byId = (id: string) => document.getElementById(id)!;
export const [menu, menuBtn, eventsBtn, viewsBtn] = ['menu', 'menuBtn', 'eventsBtn', 'viewsBtn'].map(byId);
export const viewOptions = document.querySelectorAll<HTMLButtonElement>('#viewPick button');
const [settingsBtn, topics, viewPick] = ['settingsBtn', 'mapTopics', 'viewPick'].map(byId);
const menuItems = () => [...menu.querySelectorAll<HTMLElement>('.menu-item')];
const attr = (el: Element, k: string, v: string | null) => (v == null ? el.removeAttribute(k) : el.setAttribute(k, v));
const menuLayer = LAYERS.kind('menu', { close: () => setMenu(false) });
const viewsLayer = LAYERS.kind('views', { within: ['menu'], close: () => (setViewPick(false), viewsBtn.focus()) });
const togglePart = (open: boolean, layer: { open(): void; closed(): void }, cls: string, btn: Element) => (
  (open ? layer.open : layer.closed)(), menu.classList.toggle(cls, open), attr(btn, 'aria-expanded', String(open))
);
const setViewPick = (open: boolean) => (
  togglePart(open, viewsLayer, 'views-open', viewsBtn),
  viewOptions.forEach((b) => (b.tabIndex = open ? 0 : -1)),
  (viewPick.inert = !open)
);
export const setMenu = (open: boolean) => (
  togglePart(open, menuLayer, 'open', menuBtn),
  (topics.inert = !open || !document.body.classList.contains('map-bar')),
  menuItems().forEach((b) => Object.assign(b, { tabIndex: open && !b.hidden ? 0 : -1, inert: !open })),
  !open && setViewPick(false)
);
export const layoutMenu = () => {
  let slot = 0;
  menuItems().forEach((b) =>
    b.hidden
      ? delete b.dataset.slot
      : ((b.dataset.slot = String(++slot)), b === viewsBtn && (viewPick.style.top = `${slot * 54}px`)),
  );
};
const VIEW_KEY = defineKey<MapView>('mapView', {
  parse: (r) => (r === 'satellite' ? 'satellite' : 'map'),
  serialize: (v) => v,
  default: () => 'map',
});
const ON_KEY = flagKey('eventsOn'),
  GROUP_ORDER = MAP_LAYERS.GROUPS.map((g) => g.key);
export let mapView: MapView = VIEW_KEY.get();
const S = {
  displayView: mapView,
  viewRequest: 0,
  preview: null as MapView | null,
  previewTimer: 0,
  reveals: null as { controller: AbortController; ready: Promise<void> } | null,
  overlaysOn: false,
  syncTopics: () => {},
};
let drawn!: () => void;
export const firstView = new Promise<void>((resolve) => {
  drawn = resolve;
});
const satClass = (on: boolean) => mapBox.classList.toggle('satellite-loading', on);
const look13 = lookIs13();
/** The new look's part of the map; without it, where it could not be had, the map lies flat: rather that than none. */
const loadLook = (): Promise<unknown> =>
  !look13
    ? Promise.resolve()
    : orWithout(
        load(import.meta.url, () => import('./map13.ts')),
        (e) => showLoadFailed(e, 'to see it', 'The map could not be loaded.'),
      ).then((m) => m?.start());
const showView = () => (
  (root.dataset.mapView = mapView),
  showBarView(mapView === 'satellite'),
  viewsBtn.classList.toggle('active', mapView === 'satellite'),
  viewOptions.forEach((b) => attr(b, 'aria-pressed', String(b.dataset.view === mapView)))
);
const draw = (view = S.displayView) => map.setStyle((S.displayView = view) === 'satellite' ? view : currentTheme());
const cancelReveal = () => (S.reveals?.controller.abort(), (S.reveals = null), satClass(false));
function revealSatellite() {
  if (S.reveals) return S.reveals.ready;
  if (S.displayView === 'satellite') return Promise.resolve();
  const controller = new AbortController();
  satClass(true);
  map.once('whole', () => S.reveals?.controller === controller && satClass(false));
  const ready = revealPhotos(map, () => draw('satellite'), controller.signal)
    .catch((e: unknown) => (draw('map'), Promise.reject(e)))
    .finally(() => S.reveals?.controller === controller && ((S.reveals = null), satClass(false)));
  return (S.reveals = { controller, ready }).ready;
}
export function previewMapView(view: MapView | null) {
  const next = view === mapView ? null : view;
  if (next === S.preview) return;
  clearTimeout(S.previewTimer);
  if (S.preview === 'satellite') cancelReveal();
  if (!(S.preview = next)) return void (!S.reveals && draw(mapView));
  if (next === 'satellite')
    satClass(true), (S.previewTimer = window.setTimeout(() => void revealSatellite().catch(() => {}), 1500));
  else S.previewTimer = window.setTimeout(() => S.preview === 'map' && !S.reveals && draw('map'), 65);
}
export async function setMapView(view: MapView): Promise<void> {
  const request = ++S.viewRequest,
    before = mapView,
    staged = view === 'satellite' && document.body.classList.contains('map-bar');
  clearTimeout(S.previewTimer);
  [S.preview, mapView] = [null, view];
  showView();
  if (!staged) cancelReveal();
  else
    try {
      await revealSatellite();
    } catch (e) {
      if (request === S.viewRequest) (mapView = before), showView(), draw(before);
      throw e;
    }
  if (request === S.viewRequest) VIEW_KEY.set(view), draw(view);
}
export const overlayGroups = (): MapGroupKey[] =>
  !S.overlaysOn || journey.dest
    ? []
    : ((avail) => SETTINGS.mapGroups().filter((g) => avail.has(g)))(
        new Set(SLOTS.list('map.overlays').flatMap((o) => o.groups)),
      );
export const refreshOverlays = (): void => void SLOTS.render('map.overlays', (o) => o.update());
const setOverlaysOn = (on: boolean): void =>
  void ((S.overlaysOn = on),
  ON_KEY.set(on),
  attr(eventsBtn, 'aria-pressed', String(on)),
  eventsBtn.classList.toggle('active', on),
  S.syncTopics(),
  refreshOverlays());
export const restoreOverlays = (): void => (ON_KEY.get() && !S.overlaysOn ? setOverlaysOn(true) : refreshOverlays());
const rank = (o: MapOverlay) =>
  Math.min(...o.groups.map((g) => GROUP_ORDER.indexOf(g)).filter((i) => i >= 0), GROUP_ORDER.length);
function syncButton() {
  const overlays = SLOTS.list('map.overlays').sort((a, b) => rank(a) - rank(b));
  const name = overlays.map((o, i) => (i ? o.label.toLowerCase() : o.label)).join(' and ') || 'Events and places';
  [eventsBtn.hidden, eventsBtn.querySelector('.menu-label')!.textContent] = [!overlays.length, name];
  return (attr(eventsBtn, 'aria-label', `Show ${name.toLowerCase()}`), S.syncTopics(), layoutMenu());
}
function toggleOverlays(on: boolean) {
  if ((setOverlaysOn(on), !on)) return;
  const name = eventsBtn.querySelector('.menu-label')!.textContent!;
  const msg = journey.dest
    ? `${name} come back when you end the journey.`
    : !overlayGroups().length
      ? 'Nothing is switched on under “Events and places” in Settings.'
      : map.zoom < OVERLAY_MIN_ZOOM
        ? `Zoom into a town or neighbourhood to see ${name.toLowerCase()}.`
        : '';
  if (msg) showToast(msg);
}
function startTopics() {
  const list = document.querySelector<HTMLElement>('#mapTopics .topic-list')!,
    rows: (() => void)[] = [];
  const add = (icon: Element, label: string, change: (on: boolean) => void) => {
    const row = mk('label', 'topic-row'),
      title = Object.assign(mk('span', null, label), { id: 'topicLabel' + list.childElementCount });
    const input = Object.assign(mk('input', 'switch'), { type: 'checkbox' });
    for (const [k, v] of [
      ['role', 'switch'],
      ['aria-labelledby', title.id],
    ])
      attr(input, k, v);
    input.addEventListener('change', () => change(input.checked));
    return (row.append(icon.cloneNode(true), title, input), list.append(row), { row, title, input });
  };
  const master = add(eventsBtn.querySelector('svg')!, '', toggleOverlays);
  const sel =
    '#settingsPage :is([data-setting="liveVehicles"], [data-setting="stations3dMap"], [data-setting="buildings3d"], [data-layer])';
  for (const source of document.querySelectorAll<HTMLInputElement>(sel)) {
    const setting = source.closest<HTMLElement>('.set-row')!;
    const { row, input } = add(setting.querySelector('.set-ic')!, setting.querySelector('b')!.textContent!, () =>
      source.click(),
    );
    rows.push(
      () =>
        ([row.hidden, input.checked] = [setting.hidden || (!!source.dataset.layer && !S.overlaysOn), source.checked]),
    );
  }
  S.syncTopics = () => (
    ([master.row.hidden, master.title.textContent, master.input.checked] = [
      eventsBtn.hidden,
      eventsBtn.querySelector('.menu-label')!.textContent,
      S.overlaysOn,
    ]),
    rows.forEach((u) => u())
  );
  SETTINGS.onChange(S.syncTopics);
}
const GROUND_MS = 3000;
export function startMapView() {
  followPicture();
  map.hear('failed', () => showToast('Map could not be loaded'));
  onThemeChange(() => draw());
  showView();
  draw();
  attr(themeMeta, 'content', pageBg());
  void loadLook().then(() => {
    startPlatformsIfKept();
    let isOver = false;
    const end = () => {
      if (isOver) return;
      isOver = true;
      if (!map.failed) void keepPicture(currentTheme(), S.displayView).catch(() => {});
      restoreOverlays();
      startPlatforms();
      drawn();
    };
    // (the first picture is there, but some tile takes its time)
    map.once('drawn', () => void setTimeout(end, GROUND_MS));
    map.whenWhole(end);
  });
  (window.matchMedia as typeof matchMedia | undefined)?.('(prefers-color-scheme: dark)').addEventListener(
    'change',
    (e) => !themeChoice() && setTheme(e.matches ? 'dark' : 'light', false),
  );
}
/** The old look's bar in place of its menu; the new look has tabs of its own there. */
const barOn = () => !look13 && SETTINGS.prefs().alternativeSettings;
export function start() {
  const chooseView = (view: MapView) =>
    setMapView(view).catch(() =>
      showToast(view === 'satellite' ? 'The satellite view could not be loaded.' : 'The map could not be loaded.'),
    );
  const openSettings = (tab?: string) => (setMenu(false), SETTINGS.open('', tab));
  const settle = startMapBar({
    preview: previewMapView,
    dismissTopics: () => setMenu(false),
    select: (t) =>
      t === 'settings'
        ? openSettings()
        : (t !== 'topics' && t !== mapView && chooseView(t), SETTINGS.close(), setMenu(t === 'topics')),
  });
  function layout() {
    const bar = barOn();
    settle();
    document.body.classList.toggle('map-bar', bar);
    for (const [k, v] of [
      ['aria-label', bar ? 'Maps' : 'More'],
      ['aria-describedby', bar ? 'setBarD' : null],
      ['aria-controls', bar ? topics.id : null],
    ] as const)
      attr(menuBtn, k, v);
    viewsBtn.hidden = bar;
    settingsBtn.classList.toggle('menu-item', !bar);
    Object.assign(settingsBtn, { tabIndex: bar ? 0 : -1, inert: !bar });
    layoutMenu();
    setMenu(false);
  }
  layout();
  const addons = byId('addonsBtn'),
    manage = byId('topicAddons');
  manage.append(addons.querySelector('svg')!.cloneNode(true));
  for (const [el, fn] of [
    [
      menuBtn,
      () =>
        menu.classList.contains('open')
          ? setMenu(false)
          : document.body.classList.contains('map-bar') && (LAYERS.top() === 'settings' || mapView === 'satellite')
            ? (mapView === 'satellite' && chooseView('map'), SETTINGS.close())
            : setMenu(true),
    ],
    [settingsBtn, () => openSettings()],
    [addons, () => openSettings('addons')],
    [manage, () => openSettings('addons')],
    [
      viewsBtn,
      () => ((open) => (setViewPick(open), open && viewOptions[0].focus()))(!menu.classList.contains('views-open')),
    ],
    [eventsBtn, () => (toggleOverlays(!S.overlaysOn), setMenu(false), menuBtn.focus())],
    ...[...viewOptions].map((b): [Element, () => void] => [
      b,
      () => (setMenu(false), chooseView(b.dataset.view as MapView), menuBtn.focus()),
    ]),
  ] as [Element, () => void][])
    el.addEventListener('click', fn);
  SETTINGS.onChange((patch) => ('alternativeSettings' in patch && layout(), vehUpdate(), refreshOverlays()));
  SETTINGS.onOpen(settle);
  SETTINGS.onClose(
    (ch) => (
      settle(),
      journey.conn && renderFoot(),
      ch && journey.dest
        ? (planChanged(), startJourney(journey.dest, true))
        : (look13
            ? (document.querySelector<HTMLElement>('.look-menu-btn') ?? menuBtn)
            : barOn()
              ? settingsBtn
              : menuBtn
          ).focus()
    ),
  );
  startTopics();
  syncButton();
  SLOTS.onChange('map.overlays', () => {
    syncButton();
    refreshOverlays();
  });
}
