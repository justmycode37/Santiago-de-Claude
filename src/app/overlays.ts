// ---------- What the add-ons draw on the map, and the ••• menu's button that shows and hides it ----------
// The events' cards and the places' icons are add-ons (src/extensions/events/, places/): each puts a MapOverlay into
// the 'map.overlays' extension point (slots.ts). This part owns what they share: the one button that shows or hides
// them all (on again on the next visit), the groups switched on under Settings › "Events and places", and telling
// them when what should show may have changed (the button, Settings, a journey starting or ending, a category).
// The button is there only while one of them is on; its name says which ("Events", "Places", "Events and places").
import { eventsBtn, layoutMenu, menuBtn, setMenu } from './menu.ts';
import { restyle } from './map-view.ts';
import { map } from './map.ts';
import { showToast } from '../toast.ts';
import { journey } from './state.ts';
import { SETTINGS } from '../settings.ts';
import { SLOTS, type MapOverlay } from '../extensions/slots.ts';
import { MAP_LAYERS, type MapGroupKey } from '../map-layers.ts';
import { flagKey } from '../store.ts';

/** The zoom from which the overlays show (events and places alike). */
export const OVERLAY_MIN_ZOOM = 12.5;
const ON_KEY = flagKey('eventsOn'); // (its name from when the button was the events' own)
/** The button is on (whether or not anything is drawn now). */
let overlaysOn = false;

/** The groups the add-ons that are on can draw (map-layers.ts GROUPS keys). */
function overlayGroupsAvailable(): MapGroupKey[] {
  return [...new Set(SLOTS.list('map.overlays').flatMap((o) => o.groups))];
}
/** The groups to draw now: none while the button is off or a journey is on; else those switched on in Settings. */
export function overlayGroups(): MapGroupKey[] {
  if (!overlaysOn || journey.dest) return [];
  const available = overlayGroupsAvailable();
  return SETTINGS.mapGroups().filter((g) => available.includes(g));
}
/** Tells every overlay that what it should show may have changed. */
export function refreshOverlays(): void {
  SLOTS.render('map.overlays', (o) => o.update());
}
function setOverlaysOn(on: boolean): void {
  overlaysOn = on;
  ON_KEY.set(on); // (blocked: this visit only)
  eventsBtn.setAttribute('aria-pressed', String(on));
  eventsBtn.classList.toggle('active', on);
  syncTopics();
  refreshOverlays();
}
/** After the first map view has drawn: on again if it was on last time (not before: their data would compete with the map's). */
export function restoreOverlays(): void {
  const wasOn = ON_KEY.get();
  if (wasOn && !overlaysOn) setOverlaysOn(true);
  else refreshOverlays();
}

// The button: there while an overlay is on, named after them in the order of their groups ("Events and places",
// whichever add-on started first)
const GROUP_ORDER = MAP_LAYERS.GROUPS.map((g) => g.key);
const rank = (o: MapOverlay) => Math.min(...o.groups.map((g) => GROUP_ORDER.indexOf(g)).filter((i) => i >= 0), GROUP_ORDER.length);
function syncButton() {
  const overlays = SLOTS.list('map.overlays').sort((a, b) => rank(a) - rank(b));
  eventsBtn.hidden = !overlays.length;
  const name = overlays.map((o, i) => (i ? o.label.toLowerCase() : o.label)).join(' and ') || 'Events and places';
  eventsBtn.querySelector('.menu-label')!.textContent = name;
  eventsBtn.setAttribute('aria-label', `Show ${name.toLowerCase()}`);
  syncTopics();
  layoutMenu();
}

// The pin's switches mirror the same settings, including the optional groups supplied by add-ons.
// Keep the rows mounted so toggling several layers doesn't reset scroll or keyboard focus.
let syncTopics = () => {};
function startTopics() {
  const list = document.querySelector<HTMLElement>('#mapTopics .topic-list')!;
  const rows: (() => void)[] = [];
  function add(icon: Element, label: string, change: (on: boolean) => void) {
    const row = document.createElement('label');
    row.className = 'topic-row';
    const title = document.createElement('span');
    title.id = 'topicLabel' + list.childElementCount;
    title.textContent = label;
    const input = document.createElement('input');
    input.type = 'checkbox';
    input.className = 'switch';
    input.setAttribute('role', 'switch');
    input.setAttribute('aria-labelledby', title.id);
    input.addEventListener('change', () => change(input.checked));
    row.append(icon.cloneNode(true), title, input);
    list.append(row);
    return { row, title, input };
  }
  const switches = document.querySelectorAll<HTMLInputElement>(
    '#settingsPage :is([data-setting="liveVehicles"], [data-setting="stations3dMap"], [data-setting="buildings3d"], [data-layer])',
  );
  const master = add(eventsBtn.querySelector('svg')!, '', toggleOverlays);
  for (const source of switches) {
    const setting = source.closest<HTMLElement>('.set-row')!;
    // Let Settings handle the change, including a concurrent change in another tab.
    const { row, input } = add(setting.querySelector('.set-ic')!, setting.querySelector('b')!.textContent!, () => source.click());
    rows.push(() => {
      row.hidden = setting.hidden || (!!source.dataset.layer && !overlaysOn);
      input.checked = source.checked;
    });
  }
  syncTopics = () => {
    master.row.hidden = eventsBtn.hidden;
    master.title.textContent = eventsBtn.querySelector('.menu-label')!.textContent;
    master.input.checked = overlaysOn;
    for (const update of rows) update();
  };
  SETTINGS.onChange(syncTopics);
}

function toggleOverlays(on: boolean) {
  setOverlaysOn(on);
  if (!on) return;
  const name = eventsBtn.querySelector('.menu-label')!.textContent!;
  if (journey.dest) { showToast(`${name} come back when you end the journey.`); return; }
  const groups = overlayGroups();
  if (!groups.length) showToast(`Nothing is switched on under “Events and places” in Settings.`);
  else if (map.getZoom() < OVERLAY_MIN_ZOOM) showToast(`Zoom into a town or neighbourhood to see ${name.toLowerCase()}.`);
}

export function start() {
  startTopics();
  syncButton();
  eventsBtn.addEventListener('click', () => {
    toggleOverlays(!overlaysOn);
    setMenu(false);
    menuBtn.focus();
  });
  SETTINGS.onChange(refreshOverlays);
  // an overlay came or went (an add-on switched on or off): the button, the map's style and what is drawn follow.
  // The style is rebuilt only when the overlays with sources or layers changed (the events' cards have none:
  // rebuilding it costs ~40 ms at 4x CPU slowdown for nothing); ones only added after the others go into it as they are
  let styled: MapOverlay[] = [];
  SLOTS.onChange('map.overlays', () => {
    syncButton();
    const now = SLOTS.list('map.overlays').filter((o) => o.sources || o.layers);
    if (now.length !== styled.length || now.some((o, i) => o !== styled[i])) {
      restyle(now.length > styled.length && styled.every((o, i) => o === now[i]));
    }
    styled = now;
    refreshOverlays();
  });
}
