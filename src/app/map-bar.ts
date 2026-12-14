// The experimental bottom bar. Only a release can change the saved view or the Back stack.
const menu = document.getElementById('menu')!;
const satellite = document.getElementById('barSatellite')!;
const maps = document.getElementById('menuBtn')!;
const settings = document.getElementById('settingsBtn')!;
const page = document.getElementById('settingsPage')!;
const tabs = [satellite, maps, settings];
const pages = ['satellite', 'map', 'settings'] as const;
type BarPage = typeof pages[number];
const cursor = menu.querySelector<HTMLElement>('.bar-cursor')!;
const hint = cursor.querySelector<HTMLElement>('.bar-hint')!;
let selected = maps;

/** Space for the bottom controls when fitting the map and the phone's sheets. */
export function mapBarSpace() {
  if (!document.body.classList.contains('map-bar')) return 0;
  return parseFloat(getComputedStyle(document.body).getPropertyValue('--bar-space')) || 0;
}

function pointAt(tab: HTMLElement, position = tabs.indexOf(tab)) {
  cursor.style.setProperty('--bar-x', `${position * 100}%`);
  for (const b of tabs) b.classList.toggle('selected', b === tab);
  const label = tab.getAttribute('aria-label');
  if (hint.textContent !== label) hint.textContent = label;
}
const current = () => page.classList.contains('open') ? settings : selected;

/** Also called for a restored view, a choice made in the original menu, or a failed style load. */
export function showBarView(aerial: boolean) {
  satellite.setAttribute('aria-pressed', String(aerial));
  selected = aerial ? satellite : maps;
  if (!menu.classList.contains('dragging')) pointAt(current());
}

interface Drag {
  id: number;
  tab: HTMLElement;
  x: number;
  y: number;
  left: number;
  step: number;
  axis: 'pending' | 'across' | 'up' | 'ignore';
  target: BarPage | 'topics' | null;
}

export function startMapBar(actions: {
  preview: (view: 'satellite' | 'map' | null) => void;
  select: (target: BarPage | 'topics') => void;
}) {
  let drag: Drag | null = null;
  let suppressClick = false;
  let madeInert = false;
  function settle() {
    drag = null;
    menu.classList.remove('dragging', 'pulling');
    menu.style.removeProperty('--pull');
    page.classList.remove('bar-preview');
    page.style.removeProperty('--reveal');
    if (madeInert) { page.inert = false; madeInert = false; }
    actions.preview(null);
    pointAt(current());
  }
  // The actual Settings page, without opening it, focusing it, or losing the scroll position
  // when peeking back at the map from an already-open Settings page.
  function revealSettings(amount: number) {
    if (amount === 0 && !page.classList.contains('open') && !page.classList.contains('bar-preview')) return;
    if (!page.classList.contains('bar-preview')) {
      if (!page.classList.contains('open')) {
        page.scrollTop = 0;
        if (!page.inert) { page.inert = true; madeInert = true; }
      }
      page.classList.add('bar-preview');
    }
    page.style.setProperty('--reveal', String(amount));
  }
  function move(d: Drag, e: PointerEvent) {
    const dx = e.clientX - d.x, dy = e.clientY - d.y;
    if (d.axis === 'pending') {
      if (Math.hypot(dx, dy) < 8) return;
      suppressClick = true;
      d.axis = Math.abs(dx) > Math.abs(dy) ? 'across' : d.tab === maps && dy < 0 ? 'up' : 'ignore';
      if (d.axis === 'across') menu.classList.add('dragging');
      if (d.axis === 'up') menu.classList.add('pulling');
    }
    if (d.axis === 'up') {
      const pull = Math.max(0, Math.min(1, -dy / 64));
      menu.style.setProperty('--pull', String(pull));
      if (page.classList.contains('open')) revealSettings(1 - pull);
      d.target = pull >= .5 ? 'topics' : null;
    }
    if (d.axis !== 'across') return;
    // Re-evaluate the absolute position on every move, including the release. Crossing a tab
    // on the way out does not latch it when the finger comes back.
    const position = Math.max(0, Math.min(2, (e.clientX - d.left) / d.step - .5));
    const i = Math.round(position);
    pointAt(tabs[i], position);
    d.target = pages[i];
    revealSettings(Math.max(0, position - 1));
    actions.preview(d.target === 'settings' ? null : d.target);
  }
  for (const tab of tabs) {
    tab.addEventListener('pointerdown', (e) => {
      if (!document.body.classList.contains('map-bar') || e.button !== 0 || !e.isPrimary || drag) return;
      suppressClick = false;
      const { left, width } = menu.getBoundingClientRect();
      drag = { id: e.pointerId, tab, x: e.clientX, y: e.clientY, left, step: width / 3, axis: 'pending', target: null };
      tab.setPointerCapture(e.pointerId);
      pointAt(tab);
    });
    tab.addEventListener('pointermove', (e) => { if (drag?.id === e.pointerId) move(drag, e); });
    tab.addEventListener('pointerup', (e) => {
      if (drag?.id !== e.pointerId) return;
      move(drag, e);
      const target = drag.target;
      if (target) actions.select(target);
      else if (drag.axis === 'pending' && e.pointerType === 'touch') {
        // Android can omit the compatibility click after reversing a swipe. Activate once
        // on lift and ignore the compatibility click if it does follow.
        suppressClick = true;
        tab.click();
      }
      settle();
    });
    const cancel = (e: PointerEvent) => { if (drag?.id === e.pointerId) settle(); };
    tab.addEventListener('lostpointercapture', cancel);
    tab.addEventListener('pointercancel', cancel);
    // The browser can still click the captured button after a drag. Keep keyboard and TalkBack activation.
    tab.addEventListener('click', (e) => {
      if (suppressClick && e.detail && document.body.classList.contains('map-bar')) e.stopImmediatePropagation();
    }, true);
  }
  satellite.addEventListener('click', () => actions.select(current() === satellite ? 'map' : 'satellite'));
  return settle;
}
