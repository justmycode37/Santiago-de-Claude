// The round glass buttons on the map: where I am and north are the app's own (#locateBtn, #northBtn), the layers' sheet is after the iPhone's MapLayersSheet.swift.
import { getMapView, in3D, on3D, set3D, setMapView } from '../app/app-bridge.ts';
import type { MapView } from '../app/overlays.ts';
import { h, kBtn } from '../app/ui-bits.ts';
import { LAYERS } from '../layers.ts';
import { SETTINGS } from '../settings.ts';
import { showToast } from '../toast.ts';
import { icon } from './icons.ts';
const GLOBE =
  '<circle cx="12" cy="12" r="8.6"/><path d="M12 3.4C9.4 6 8.2 9 8.2 12S9.4 18 12 20.6C14.6 18 15.8 15 15.8 12S14.6 6 12 3.4ZM3.8 9.2H20.2M3.8 14.8H20.2"/>';
const NEEDLE =
  '<path d="M12 3.6Q12.5 3.6 12.8 4.3L18.6 18.7Q19.1 20.2 17.7 19.6L12 16.9 6.3 19.6Q4.9 20.2 5.4 18.7L11.2 4.3Q11.5 3.6 12 3.6Z" fill="currentColor"/>';
const drawing = (paths: string, size: number) =>
  Object.assign(document.createElement('span'), {
    className: 'map-sheet-glyph',
    innerHTML: `<svg width="${size}" height="${size}" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">${paths}</svg>`,
  });
export function start(host: HTMLElement) {
  document.querySelector('#northBtn svg')!.innerHTML = NEEDLE;
  const card = Object.assign(h('div', 'look-layers map-sheet'), { hidden: true, id: 'lookLayers', tabIndex: -1 }),
    title = Object.assign(h('h2', null, 'Map'), { id: 'lookLayersT' });
  const rows = h('div', 'map-sheet-in'),
    layer = LAYERS.kind('look-layers', { close: () => set(false) });
  const button = kBtn(
    'look-round look-glass look-layers-btn',
    'Map layers',
    () => (card.hidden ? (set(true), layer.open()) : layer.close()),
    icon('layers', 23),
  );
  card.append(
    h(
      'div',
      'map-sheet-head',
      title,
      kBtn('map-sheet-x', 'Close', () => layer.close(), h('span', null, icon('close', 18))),
    ),
    rows,
  );
  for (const [k, v] of [
    ['role', 'dialog'],
    ['aria-labelledby', title.id],
  ])
    card.setAttribute(k, v);
  const row = (text: string, on: boolean, run: () => void) => {
    const b = kBtn('look-layer', null, () => (run(), draw()), h('span', null, text), h('i'));
    b.setAttribute('role', 'switch');
    b.setAttribute('aria-checked', String(on));
    return b;
  };
  const view = (v: MapView, text: string, glyph: Node) => {
    const b = kBtn(
      'map-sheet-view',
      null,
      () => (
        void setMapView(v)
          .catch(() =>
            showToast(v === 'satellite' ? 'The satellite view could not be loaded.' : 'The map could not be loaded.'),
          )
          .finally(draw),
        draw()
      ),
      glyph,
      h('span', null, text),
    );
    const cur = getMapView();
    b.setAttribute('role', 'radio');
    b.setAttribute('aria-checked', String(cur === v));
    b.tabIndex = cur === v ? 0 : -1;
    return b;
  };
  function draw() {
    if (card.hidden) return;
    const eventsBtn = document.getElementById('eventsBtn')!;
    const focus = [...rows.querySelectorAll('button')].indexOf(document.activeElement as HTMLButtonElement),
      events = eventsBtn.getAttribute('aria-pressed') === 'true';
    const views = h(
      'div',
      'map-sheet-views',
      view('map', 'Normal', icon('map', 26)),
      view('satellite', 'Satellite', drawing(GLOBE, 26)),
    );
    views.setAttribute('role', 'radiogroup');
    views.setAttribute('aria-label', 'Map view');
    views.addEventListener('keydown', (e) => {
      if (!/^Arrow/.test(e.key)) return;
      e.preventDefault();
      const other = [...views.querySelectorAll('button')].find((b) => b.getAttribute('aria-checked') === 'false');
      other?.focus(), other?.click();
    });
    const groups = [...document.querySelectorAll<HTMLInputElement>('#settingsPage [data-layer]')].filter(
      (i) => !i.closest<HTMLElement>('.set-row')!.hidden,
    );
    rows.replaceChildren(
      views,
      row('Look across in 3D', in3D(), () => set3D(!in3D())),
      row('Live vehicles', SETTINGS.prefs().liveVehicles, () =>
        SETTINGS.set({ liveVehicles: !SETTINGS.prefs().liveVehicles }),
      ),
      ...(eventsBtn.hidden ? [] : [row('Events and places', events, () => eventsBtn.click())]),
      ...(events && !eventsBtn.hidden
        ? groups.map((i) => {
            const b = row(i.closest('.set-row')!.querySelector('b')!.textContent!, i.checked, () => i.click());
            b.classList.add('sub');
            return b;
          })
        : []),
    );
    rows.querySelectorAll('button')[focus]?.focus();
  }
  /** Beside a column the sheet hangs under its button; on a phone it comes up from the foot (map13.css). */
  function place() {
    if (card.hidden) return;
    const r = button.getBoundingClientRect(),
      w = card.offsetWidth;
    card.style.setProperty('--at-top', `${Math.round(r.bottom + 10)}px`);
    card.style.setProperty('--at-left', `${Math.round(Math.max(12, Math.min(r.left, innerWidth - w - 16)))}px`);
  }
  function set(open: boolean) {
    const inside = card.contains(document.activeElement);
    card.hidden = !open;
    button.setAttribute('aria-expanded', String(open));
    if (open) draw(), place(), card.focus({ preventScroll: true });
    else if (inside) button.focus({ preventScroll: true });
  }
  button.setAttribute('aria-expanded', 'false');
  button.setAttribute('aria-controls', card.id);
  on3D(draw);
  addEventListener('resize', place);
  addEventListener('pointerdown', (e) => {
    if (!card.hidden && !card.contains(e.target as Node) && !button.contains(e.target as Node)) layer.close();
  });
  card.addEventListener('keydown', (e) => {
    if (e.key === 'Escape') e.stopPropagation(), layer.close();
  });
  host.append(button, card);
}
