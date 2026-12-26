// The round glass buttons on the map: where I am and north are the app's own (#locateBtn, #northBtn), the layers' card is new.
import { eventsBtn, mapView, setMapView, type MapView } from '../app/overlays.ts';
import { h, kBtn } from '../app/sheet.ts';
import { LAYERS } from '../layers.ts';
import { SETTINGS } from '../settings.ts';
import { showToast } from '../toast.ts';
import { icon } from './icons.ts';
export function start(host: HTMLElement) {
  const card = Object.assign(h('div', 'look-layers look-glass'), { hidden: true, id: 'lookLayers' });
  const layer = LAYERS.kind('look-layers', { close: () => set(false) });
  const button = kBtn('look-round look-glass look-layers-btn', 'Map layers', () => (card.hidden ? (set(true), layer.open()) : layer.close()), icon('layers', 23));
  const row = (role: string, text: string, on: boolean, run: () => void) => {
    const b = kBtn('look-layer', null, () => (run(), draw()), h('span', null, text), role === 'radio' ? icon('check', 20) : h('i'));
    b.setAttribute('role', role);
    b.setAttribute('aria-checked', String(on));
    return b;
  };
  const view = (v: MapView, text: string) => row('radio', text, mapView === v, () => void setMapView(v)
    .catch(() => showToast(v === 'satellite' ? 'The satellite view could not be loaded.' : 'The map could not be loaded.')).finally(draw));
  function draw() {
    const focus = [...card.querySelectorAll('button')].indexOf(document.activeElement as HTMLButtonElement);
    const views = h('div', null, view('map', 'Normal'), view('satellite', 'Satellite'));
    views.setAttribute('role', 'radiogroup');
    views.setAttribute('aria-label', 'Map view');
    card.replaceChildren(views, h('hr'),
      row('switch', 'Live vehicles', SETTINGS.prefs().liveVehicles, () => SETTINGS.set({ liveVehicles: !SETTINGS.prefs().liveVehicles })),
      ...(eventsBtn.hidden ? [] : [row('switch', 'Events and places', eventsBtn.getAttribute('aria-pressed') === 'true', () => eventsBtn.click())]));
    card.querySelectorAll('button')[focus]?.focus();
  }
  function set(open: boolean) {
    if (open) draw();
    card.hidden = !open;
    button.setAttribute('aria-expanded', String(open));
    if (!open && card.contains(document.activeElement)) button.focus();
  }
  button.setAttribute('aria-expanded', 'false');
  button.setAttribute('aria-controls', card.id);
  addEventListener('pointerdown', (e) => { if (!card.hidden && !card.contains(e.target as Node) && !button.contains(e.target as Node)) layer.close(); });
  card.addEventListener('keydown', (e) => { if (e.key === 'Escape') layer.close(); });
  host.append(button, card);
}
