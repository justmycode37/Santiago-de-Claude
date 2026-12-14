// The optional bottom bar. A drag previews the choice, but only releasing it changes the (expensive) map style.
const menu = document.getElementById('menu')!;
const satellite = document.getElementById('barSatellite')!;
const maps = document.getElementById('menuBtn')!;
const settings = document.getElementById('settingsBtn')!;
const tabs = [satellite, maps, settings];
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
}

/** Also called for a restored view, a choice made in the original menu, or a failed style load. */
export function showBarView(aerial: boolean) {
  satellite.setAttribute('aria-pressed', String(aerial));
  selected = aerial ? satellite : maps;
  pointAt(selected);
}

/** A swipe from Maps works in either direction. Sliding back from the left icon also returns to Maps. */
export function startMapBar(toggle: () => void) {
  let drag: { id: number; tab: HTMLElement; x: number; y: number; step: number } | null = null;
  let moved = false;
  function settle() {
    drag = null;
    menu.classList.remove('dragging');
    pointAt(selected);
  }
  function preview(e: PointerEvent) {
    if (!drag) return false;
    const { tab, x, y, step } = drag;
    const dx = e.clientX - x, dy = e.clientY - y;
    if (!moved && Math.hypot(dx, dy) < 8) return false;
    moved = true;
    const horizontal = Math.abs(dx) > Math.abs(dy);
    const distance = horizontal ? Math.abs(dx) : 0;
    const change = tab === maps || (tab === satellite && dx > 0 && selected === satellite);
    const commit = change && distance >= Math.min(32, step * .36);
    const next = selected === maps ? satellite : maps;
    const target = commit ? next : tab;
    // Follow the finger between Satellite and Maps. Resist travel past Maps so a right swipe
    // still feels attached to the finger without ever suggesting the gear will open.
    const from = tabs.indexOf(tab);
    const offset = horizontal ? dx / step : 0;
    const position = tab === settings ? from : Math.max(-.1, Math.min(1, from + offset))
      + .26 * Math.tanh(Math.max(0, from + offset - 1) * 2);
    pointAt(target, position);
    const label = target.getAttribute('aria-label');
    if (hint.textContent !== label) hint.textContent = label;
    return commit;
  }
  for (const tab of tabs) {
    tab.addEventListener('pointerdown', (e) => {
      if (!document.body.classList.contains('map-bar') || e.button !== 0 || !e.isPrimary || drag) return;
      moved = false;
      drag = { id: e.pointerId, tab, x: e.clientX, y: e.clientY, step: tab.getBoundingClientRect().width };
      tab.setPointerCapture(e.pointerId);
      hint.textContent = tab.getAttribute('aria-label');
      pointAt(tab);
    });
    tab.addEventListener('pointermove', (e) => {
      if (drag?.id !== e.pointerId) return;
      preview(e);
      if (moved) menu.classList.add('dragging');
    });
    tab.addEventListener('pointerup', (e) => {
      if (drag?.id !== e.pointerId) return;
      const commit = preview(e);
      settle();
      if (commit) toggle();
    });
    tab.addEventListener('lostpointercapture', (e) => { if (drag?.id === e.pointerId) settle(); });
    tab.addEventListener('pointercancel', (e) => { if (drag?.id === e.pointerId) settle(); });
    // Pointer capture sends the synthetic click to the original button, even after a cancelled drag.
    // Keep keyboard and screen-reader clicks (detail 0).
    tab.addEventListener('click', (e) => {
      if (moved && e.detail && document.body.classList.contains('map-bar')) e.stopImmediatePropagation();
    }, true);
  }
  satellite.addEventListener('click', toggle);
  return settle;
}
