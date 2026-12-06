// ---------- Top-right menu: the ••• button fans out into the buttons below it ----------
// Events and places (app/overlays.ts; there while an add-on that draws on the map is on), Add-ons, Settings, Views.
import { showToast } from '../toast.ts';
import { setMapView, type MapView } from './map-view.ts';
import { vehUpdate } from './live-vehicles.ts';
import { renderFoot } from './sheet-content.ts';
import { startJourney } from './pill.ts';
import { journey } from './state.ts';
import { SETTINGS } from '../settings.ts';
import { LAYERS } from '../layers.ts';
export const menu = document.getElementById('menu')!;
export const menuBtn = document.getElementById('menuBtn')!;
const menuItems = () => [...menu.querySelectorAll<HTMLElement>('.menu-item')];
export function setMenu(open: boolean) {
  if (open) menuLayer.open(); else menuLayer.closed();
  menu.classList.toggle('open', open);
  menuBtn.setAttribute('aria-expanded', String(open));
  menuItems().forEach((b) => (b.tabIndex = open && !b.hidden ? 0 : -1));
  if (!open) setViewPick(false);
}
// The menu is a layer of the Back stack (src/layers.ts): Back closes it
const menuLayer = LAYERS.kind('menu', { close: () => setMenu(false) });
// Views: the Normal / Satellite choice beside the Views button
function setViewPick(open: boolean) {
  menu.classList.toggle('views-open', open);
  viewsBtn.setAttribute('aria-expanded', String(open));
  viewOptions.forEach((b) => (b.tabIndex = open ? 0 : -1));
}
export const eventsBtn = document.getElementById('eventsBtn')!;
export const viewsBtn = document.getElementById('viewsBtn')!;
export const viewOptions = document.querySelectorAll<HTMLButtonElement>('#viewPick button');
const viewPick = document.getElementById('viewPick')!;
/** The buttons that are there fan out one below the other (data-slot 1, 2, …), the Views choice beside its button. */
export function layoutMenu() {
  let slot = 0;
  for (const b of menuItems()) {
    if (b.hidden) { delete b.dataset.slot; continue; }
    b.dataset.slot = String(++slot);
    if (b === viewsBtn) viewPick.style.top = `${slot * 54}px`;
  }
}

/** iOS Safari: the compass has to be asked for, from a tap. */
export type DeviceOrientationAsk = typeof DeviceOrientationEvent & { requestPermission?: () => Promise<'granted' | 'denied'> };

export function start() {
  layoutMenu();
  menuBtn.addEventListener('click', () => setMenu(!menu.classList.contains('open')));
  document.getElementById('settingsBtn')!.addEventListener('click', () => {
    setMenu(false);
    SETTINGS.open();
  });
  // Add-ons: Settings › Add-ons (src/extensions/addons-page.ts)
  document.getElementById('addonsBtn')!.addEventListener('click', () => {
    setMenu(false);
    SETTINGS.open('', 'addons');
  });
  SETTINGS.onChange(() => { vehUpdate(); });
  // Accessibility options changed during a journey → plan it again with them
  SETTINGS.onClose((journeyChanged) => {
    if (journey.conn) renderFoot();
    if (journeyChanged && journey.dest) startJourney(journey.dest, true);
    else menuBtn.focus();
  });
  // Views: Normal (the plain map) or Satellite (aerial photos with roads and names)
  viewsBtn.addEventListener('click', () => {
    const open = !menu.classList.contains('views-open');
    setViewPick(open);
    if (open) viewOptions[0].focus();
  });
  viewOptions.forEach((b) => b.addEventListener('click', () => {
    setMenu(false);
    menuBtn.focus();
    const view = b.dataset.view as MapView;
    setMapView(view).catch(() => showToast(view === 'satellite' ? 'The satellite view could not be loaded.' : 'The map could not be loaded.'));
  }));
}
