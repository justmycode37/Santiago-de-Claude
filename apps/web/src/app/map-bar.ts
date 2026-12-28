// Bottom map bar gestures: tab scrub, settings peek, and hold/pull-up topic drawer.
const [menu, satellite, maps, settings, page, topics] = [
  'menu',
  'barSatellite',
  'menuBtn',
  'settingsBtn',
  'settingsPage',
  'mapTopics',
].map((id) => document.getElementById(id)!);
const HOLD_MS = 300,
  tabs = [satellite, maps, settings],
  pages = ['satellite', 'map', 'settings'] as const;
type BarPage = (typeof pages)[number];
const cursor = menu.querySelector<HTMLElement>('.bar-cursor')!,
  hint = cursor.querySelector<HTMLElement>('.bar-hint')!;
const has = (el: Element, c: string) => el.classList.contains(c),
  isBar = () => has(document.body, 'map-bar'),
  current = () => (has(page, 'open') ? settings : selected);
const prop = (el: HTMLElement, k: string, v: string | null) =>
  v == null ? el.style.removeProperty(k) : el.style.setProperty(k, v);
let selected = maps;
export const mapBarSpace = () =>
  isBar() ? parseFloat(getComputedStyle(document.body).getPropertyValue('--bar-space')) || 0 : 0;
function pointAt(tab: HTMLElement, position = tabs.indexOf(tab)) {
  prop(cursor, '--bar-x', `${position * 100}%`);
  tabs.forEach((b) => b.classList.toggle('selected', b === tab));
  const label = tab.getAttribute('aria-label');
  if (hint.textContent !== label) hint.textContent = label;
}
export const showBarView = (aerial: boolean) =>
  void (satellite.setAttribute('aria-pressed', String(aerial)),
  (selected = aerial ? satellite : maps),
  !has(menu, 'dragging') && pointAt(current()));
interface Drag {
  id: number;
  tab: HTMLElement;
  x: number;
  y: number;
  left: number;
  step: number;
  axis: 'pending' | 'across' | 'up' | 'ignore';
  target: BarPage | 'topics' | null;
  held: boolean;
}
export function startMapBar(actions: {
  preview: (view: 'satellite' | 'map' | null) => void;
  select: (target: BarPage | 'topics') => void;
  dismissTopics: () => void;
}) {
  let drag: Drag | null = null,
    suppressClick = false,
    madeInert = false,
    lastX = 0,
    lastY = 0;
  let holdTimer: ReturnType<typeof setTimeout> | undefined,
    aimed: HTMLElement | null = null;
  const aim = (at: HTMLElement | null) => {
    if (at !== aimed) aimed?.classList.remove('aimed'), (aimed = at)?.classList.add('aimed');
  };
  const clearEl = (el: HTMLElement, p: string, ...cls: string[]) => (el.classList.remove(...cls), prop(el, p, null));
  function settle() {
    clearTimeout(holdTimer);
    aim(null);
    drag = null;
    clearEl(menu, '--pull', 'dragging', 'pulling');
    topics.inert = !has(menu, 'open');
    clearEl(page, '--reveal', 'bar-preview');
    if (madeInert) [page.inert, madeInert] = [false, false];
    return (actions.preview(null), pointAt(current()));
  }
  function revealSettings(amount: number) {
    if (amount === 0 && !has(page, 'open') && !has(page, 'bar-preview')) return;
    if (!has(page, 'bar-preview')) {
      if (!has(page, 'open')) (page.scrollTop = 0), !page.inert && ([page.inert, madeInert] = [true, true]);
      page.classList.add('bar-preview');
    }
    prop(page, '--reveal', String(amount));
  }
  function pullTopics(d: Drag, x: number, y: number) {
    const pull = d.held ? 1 : Math.max(0, Math.min(1, (d.y - y) / 64));
    topics.inert = false;
    menu.classList.add('pulling');
    prop(menu, '--pull', String(pull));
    if (has(page, 'open')) revealSettings(1 - pull);
    d.target = pull >= 0.5 ? 'topics' : null;
    if (d.held)
      aim(document.elementFromPoint(x, y)?.closest<HTMLElement>('#mapTopics :is(.topic-row, .topic-manage)') ?? null);
  }
  function move(d: Drag, e: PointerEvent) {
    [lastX, lastY] = [e.clientX, e.clientY];
    const dx = e.clientX - d.x,
      dy = e.clientY - d.y;
    if (d.held && d.axis !== 'up') {
      if (dy < -14) (d.axis = 'up'), menu.classList.remove('dragging'), actions.preview(null), pointAt(maps);
      else if (d.axis === 'pending' && Math.abs(dx) < 38 && dy < 20) return;
    }
    if (d.axis === 'pending') {
      if (Math.hypot(dx, dy) < 8) return;
      suppressClick = true;
      d.axis = Math.abs(dx) > Math.abs(dy) ? 'across' : d.tab === maps && dy < 0 ? 'up' : 'ignore';
      if (d.axis !== 'up') clearTimeout(holdTimer);
      if (d.axis === 'across') aim(null), menu.classList.remove('pulling'), menu.classList.add('dragging');
      else if (d.axis === 'ignore') actions.preview(null);
    }
    if (d.axis === 'up') pullTopics(d, e.clientX, e.clientY);
    if (d.axis !== 'across') return;
    const position = Math.max(0, Math.min(2, (e.clientX - d.left) / d.step - 0.5)),
      i = Math.round(position);
    pointAt(tabs[i], position);
    revealSettings(Math.max(0, position - 1));
    actions.preview((d.target = pages[i]) === 'settings' ? null : d.target);
  }
  for (const tab of tabs) {
    const cancel = (e: PointerEvent) => drag?.id === e.pointerId && (drag.held && actions.dismissTopics(), settle());
    for (const [ev, fn] of [
      [
        'pointerdown',
        (e: PointerEvent) => {
          if (!isBar() || e.button !== 0 || !e.isPrimary || drag) return;
          suppressClick = false;
          const { left, width } = menu.getBoundingClientRect();
          drag = {
            id: e.pointerId,
            tab,
            x: e.clientX,
            y: e.clientY,
            left,
            step: width / 3,
            axis: 'pending',
            target: null,
            held: false,
          };
          tab.setPointerCapture(e.pointerId);
          pointAt(tab);
          if (tab === satellite && current() !== satellite) actions.preview('satellite');
          if (tab === maps) {
            [lastX, lastY] = [e.clientX, e.clientY];
            holdTimer = setTimeout(
              () => drag && ((drag.held = suppressClick = true), pullTopics(drag, lastX, lastY)),
              HOLD_MS,
            );
          }
        },
      ],
      ['pointermove', (e: PointerEvent) => drag?.id === e.pointerId && move(drag, e)],
      [
        'pointerup',
        (e: PointerEvent) => {
          if (drag?.id !== e.pointerId) return;
          move(drag, e);
          if (drag.held && drag.axis !== 'across')
            return ((choice) => (actions.dismissTopics(), settle(), choice?.click()))(aimed);
          if (drag.target) actions.select(drag.target);
          else if (drag.axis === 'pending' && (e.pointerType === 'touch' || tab === satellite))
            (suppressClick = true), tab.click();
          settle();
        },
      ],
      ['lostpointercapture', cancel],
      ['pointercancel', cancel],
    ] as const)
      tab.addEventListener(ev as string, fn as EventListener);
    tab.addEventListener('click', (e) => suppressClick && e.detail && isBar() && e.stopImmediatePropagation(), true);
  }
  maps.addEventListener('contextmenu', (e) => isBar() && e.preventDefault());
  satellite.addEventListener('click', () => actions.select(current() === satellite ? 'map' : 'satellite'));
  return settle;
}
