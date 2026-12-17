// Bottom map bar gestures: tab scrub, settings peek, and hold/pull-up topic drawer.
const menu = document.getElementById('menu')!;
const satellite = document.getElementById('barSatellite')!;
const maps = document.getElementById('menuBtn')!;
const settings = document.getElementById('settingsBtn')!;
const page = document.getElementById('settingsPage')!;
const topics = document.getElementById('mapTopics')!;
const HOLD_MS = 300;
const tabs = [satellite, maps, settings];
const pages = ['satellite', 'map', 'settings'] as const;
type BarPage = typeof pages[number];
const cursor = menu.querySelector<HTMLElement>('.bar-cursor')!;
const hint = cursor.querySelector<HTMLElement>('.bar-hint')!;
let selected = maps;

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

const current = () => (page.classList.contains('open') ? settings : selected);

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
  held: boolean;
}

export function startMapBar(actions: {
  preview: (view: 'satellite' | 'map' | null) => void;
  select: (target: BarPage | 'topics') => void;
  dismissTopics: () => void;
}) {
  let drag: Drag | null = null;
  let suppressClick = false;
  let madeInert = false;
  let holdTimer: ReturnType<typeof setTimeout> | undefined;
  let lastX = 0;
  let lastY = 0;
  let aimed: HTMLElement | null = null;

  const aim = (at: HTMLElement | null) => {
    if (at === aimed) return;
    aimed?.classList.remove('aimed');
    aimed = at;
    aimed?.classList.add('aimed');
  };

  function settle() {
    clearTimeout(holdTimer);
    aim(null);
    drag = null;
    menu.classList.remove('dragging', 'pulling');
    menu.style.removeProperty('--pull');
    topics.inert = !menu.classList.contains('open');
    page.classList.remove('bar-preview');
    page.style.removeProperty('--reveal');
    if (madeInert) { page.inert = false; madeInert = false; }
    actions.preview(null);
    pointAt(current());
  }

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

  function pullTopics(d: Drag, x: number, y: number) {
    const pull = d.held ? 1 : Math.max(0, Math.min(1, (d.y - y) / 64));
    topics.inert = false;
    menu.classList.add('pulling');
    menu.style.setProperty('--pull', String(pull));
    if (page.classList.contains('open')) revealSettings(1 - pull);
    d.target = pull >= 0.5 ? 'topics' : null;
    if (d.held) aim(document.elementFromPoint(x, y)?.closest<HTMLElement>('#mapTopics :is(.topic-row, .topic-manage)') ?? null);
  }

  function move(d: Drag, e: PointerEvent) {
    lastX = e.clientX;
    lastY = e.clientY;
    const dx = e.clientX - d.x;
    const dy = e.clientY - d.y;
    if (d.held && d.axis !== 'up') {
      if (dy < -14) {
        d.axis = 'up';
        menu.classList.remove('dragging');
        actions.preview(null);
        pointAt(maps);
      } else if (d.axis === 'pending' && Math.abs(dx) < 38 && dy < 20) {
        return;
      }
    }
    if (d.axis === 'pending') {
      if (Math.hypot(dx, dy) < 8) return;
      suppressClick = true;
      d.axis = Math.abs(dx) > Math.abs(dy) ? 'across' : d.tab === maps && dy < 0 ? 'up' : 'ignore';
      if (d.axis !== 'up') clearTimeout(holdTimer);
      if (d.axis === 'across') {
        aim(null);
        menu.classList.remove('pulling');
        menu.classList.add('dragging');
      }
      if (d.axis === 'ignore') actions.preview(null);
    }
    if (d.axis === 'up') pullTopics(d, e.clientX, e.clientY);
    if (d.axis !== 'across') return;
    const position = Math.max(0, Math.min(2, (e.clientX - d.left) / d.step - 0.5));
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
      drag = { id: e.pointerId, tab, x: e.clientX, y: e.clientY, left, step: width / 3, axis: 'pending', target: null, held: false };
      tab.setPointerCapture(e.pointerId);
      pointAt(tab);
      if (tab === satellite && current() !== satellite) actions.preview('satellite');
      if (tab === maps) {
        lastX = e.clientX;
        lastY = e.clientY;
        holdTimer = setTimeout(() => {
          if (!drag) return;
          drag.held = true;
          suppressClick = true;
          pullTopics(drag, lastX, lastY);
        }, HOLD_MS);
      }
    });
    tab.addEventListener('pointermove', (e) => { if (drag?.id === e.pointerId) move(drag, e); });
    tab.addEventListener('pointerup', (e) => {
      if (drag?.id !== e.pointerId) return;
      move(drag, e);
      if (drag.held && drag.axis !== 'across') {
        const choice = aimed;
        actions.dismissTopics();
        settle();
        choice?.click();
        return;
      }
      if (drag.target) actions.select(drag.target);
      else if (drag.axis === 'pending' && (e.pointerType === 'touch' || tab === satellite)) {
        suppressClick = true;
        tab.click();
      }
      settle();
    });
    const cancel = (e: PointerEvent) => {
      if (drag?.id !== e.pointerId) return;
      if (drag.held) actions.dismissTopics();
      settle();
    };
    tab.addEventListener('lostpointercapture', cancel);
    tab.addEventListener('pointercancel', cancel);
    tab.addEventListener('click', (e) => {
      if (suppressClick && e.detail && document.body.classList.contains('map-bar')) e.stopImmediatePropagation();
    }, true);
  }
  maps.addEventListener('contextmenu', (e) => { if (document.body.classList.contains('map-bar')) e.preventDefault(); });
  satellite.addEventListener('click', () => actions.select(current() === satellite ? 'map' : 'satellite'));
  return settle;
}
