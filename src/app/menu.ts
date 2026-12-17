import { showToast } from '../toast.ts';
import { mapView, previewMapView, setMapView, type MapView } from './overlays.ts';
import { vehUpdate } from './live-vehicles.ts';
import { renderFoot } from './sheet-content.ts';
import { startJourney } from './pill.ts';
import { journey } from './state.ts';
import { SETTINGS } from '../settings.ts';
import { LAYERS } from '../layers.ts';
import { planChanged } from './journey-copy.ts';
import { startMapBar } from './map-bar.ts';

export const menu = document.getElementById('menu')!;
export const menuBtn = document.getElementById('menuBtn')!;
export const eventsBtn = document.getElementById('eventsBtn')!;
export const viewsBtn = document.getElementById('viewsBtn')!;
export const viewOptions = document.querySelectorAll<HTMLButtonElement>('#viewPick button');

const settingsBtn = document.getElementById('settingsBtn')!;
const topics = document.getElementById('mapTopics')!;
const viewPick = document.getElementById('viewPick')!;
const menuItems = () => [...menu.querySelectorAll<HTMLElement>('.menu-item')];
const menuLayer = LAYERS.kind('menu', { close: () => setMenu(false) });

function setViewPick(open: boolean) {
  menu.classList.toggle('views-open', open);
  viewsBtn.setAttribute('aria-expanded', String(open));
  viewOptions.forEach((b) => (b.tabIndex = open ? 0 : -1));
  viewPick.inert = !open;
}

export function setMenu(open: boolean) {
  if (open) menuLayer.open(); else menuLayer.closed();
  menu.classList.toggle('open', open);
  menuBtn.setAttribute('aria-expanded', String(open));
  topics.inert = !open || !document.body.classList.contains('map-bar');
  menuItems().forEach((b) => { b.tabIndex = open && !b.hidden ? 0 : -1; b.inert = !open; });
  if (!open) setViewPick(false);
}

export function layoutMenu() {
  let slot = 0;
  for (const b of menuItems()) {
    if (b.hidden) { delete b.dataset.slot; continue; }
    b.dataset.slot = String(++slot);
    if (b === viewsBtn) viewPick.style.top = `${slot * 54}px`;
  }
}

function chooseView(view: MapView) {
  setMapView(view).catch(() => showToast(view === 'satellite' ? 'The satellite view could not be loaded.' : 'The map could not be loaded.'));
}

export function start() {
  const settle = startMapBar({
    preview: previewMapView,
    dismissTopics: () => setMenu(false),
    select(target) {
      if (target === 'settings') { setMenu(false); SETTINGS.open(); return; }
      if (target !== 'topics' && target !== mapView) chooseView(target);
      SETTINGS.close();
      setMenu(target === 'topics');
    },
  });
  function layout() {
    const bar = SETTINGS.prefs().alternativeSettings;
    settle();
    document.body.classList.toggle('map-bar', bar);
    menuBtn.setAttribute('aria-label', bar ? 'Maps' : 'More');
    if (bar) {
      menuBtn.setAttribute('aria-describedby', 'setBarD');
      menuBtn.setAttribute('aria-controls', topics.id);
    } else {
      menuBtn.removeAttribute('aria-describedby');
      menuBtn.removeAttribute('aria-controls');
    }
    viewsBtn.hidden = bar;
    settingsBtn.classList.toggle('menu-item', !bar);
    settingsBtn.tabIndex = bar ? 0 : -1;
    settingsBtn.inert = !bar;
    layoutMenu();
    setMenu(false);
  }
  layout();
  menuBtn.addEventListener('click', () => {
    if (menu.classList.contains('open')) { setMenu(false); return; }
    if (document.body.classList.contains('map-bar') && (LAYERS.top() === 'settings' || mapView === 'satellite')) {
      if (mapView === 'satellite') chooseView('map');
      SETTINGS.close();
    } else setMenu(true);
  });
  settingsBtn.addEventListener('click', () => { setMenu(false); SETTINGS.open(); });
  const addons = document.getElementById('addonsBtn')!;
  const manage = document.getElementById('topicAddons')!;
  manage.append(addons.querySelector('svg')!.cloneNode(true));
  const openAddons = () => { setMenu(false); SETTINGS.open('', 'addons'); };
  addons.addEventListener('click', openAddons);
  manage.addEventListener('click', openAddons);
  SETTINGS.onChange((patch) => { if ('alternativeSettings' in patch) layout(); vehUpdate(); });
  SETTINGS.onOpen(settle);
  SETTINGS.onClose((journeyChanged) => {
    settle();
    if (journey.conn) renderFoot();
    if (journeyChanged && journey.dest) { planChanged(); startJourney(journey.dest, true); }
    else (SETTINGS.prefs().alternativeSettings ? settingsBtn : menuBtn).focus();
  });
  viewsBtn.addEventListener('click', () => {
    const open = !menu.classList.contains('views-open');
    setViewPick(open);
    if (open) viewOptions[0].focus();
  });
  viewOptions.forEach((b) => b.addEventListener('click', () => {
    setMenu(false);
    chooseView(b.dataset.view as MapView);
    menuBtn.focus();
  }));
}
