// Settings: a page of its own (URL #settings, so the back gesture closes it).
// The journey options are the ones from the Kante app (niknal357's branch): accessibility, walking speed,
// change time, maximum walk and transport types. "Map and display" has dark mode, the live vehicles on the map
// (live.ts) and, folded behind one row, "Events and places": what the menu's button shows of the add-ons that draw
// on the map (map-layers.ts groups; app/overlays.ts). "Add-ons" opens its own page (#settings/addons).
// Add-ons put their own rows and sections into the page ('settings.parts', src/extensions/slots.ts: the 3D view's
// first-person switch, "Events for you", the fare optimizer's Trip history); their values are saved with the rest.
// "Adjust to how I walk" lets the app move the walking speed by itself (walk-pace.ts); "Developer options" at the very
// bottom shows diagnostics and tools to test that.
// "Search history" switches off (or clears) what the search remembers of your searches (search-history.ts).
// Everything is saved on this device only (settings-store.ts: what is kept, and how two tabs share it).
import { PRICING_HISTORY } from './pricing-history.ts';
import { NETWORKS, networkById } from './ticket-options.ts';
import { SEARCH_HISTORY, rememberWhen } from './search-history.ts';
import { MAP_LAYERS, type MapGroupKey } from './map-layers.ts';
import { SLOTS } from './extensions/slots.ts';
import { followSystem, onThemeChange, setTheme, themeChoice } from './theme.ts';
import { LAYERS } from './layers.ts';
import { resetKeys } from './store.ts';
import {
  DEFAULTS, EVENT_TAGS, LAYER_KEYS, MODES, SETTINGS_KEY, SPEED_PRESETS, STEPPERS, nearestPreset, settingsCopy,
  type EventKey, type FlagKey, type Settings, type StepperKey, type TransportMode,
} from './settings-store.ts';
export type { Settings, SpeedPreset, TransportMode } from './settings-store.ts';

/** Who changed a setting: 'auto' = the app itself (walk-pace.ts); 'tab' = another tab of the app (you or the app
 *  there: what follows from it was done there already, to what both keep); nothing = you. */
export type SettingsChangedBy = 'auto' | 'tab';
/** Called after every change: what was changed, by whom, and the saved settings as they were before. */
export type SettingsChangeListener = (patch: Partial<Settings>, by: SettingsChangedBy | undefined, before: Settings) => void;
/** The journey options the 3D station view's router takes (station-route.ts). */
export type JourneySettings = Pick<Settings, 'stepFree' | 'fewerStairs' | 'noEscalators' | 'wheelchair' | 'walkKmh'>;

const JOURNEY_KEYS: (keyof Settings)[] = ['stepFree', 'fewerStairs', 'noEscalators', 'wheelchair', 'walkKmh', 'avoidHills', 'ignoreHills', 'flatterChanges', 'extraChangeMin', 'maxWalkMin', 'lessOutside', 'modes'];
// this tab's copy of the settings; `state` is it as it is now
const copy = settingsCopy();
let state = copy.get();

function effective() {
  const stepFree = state.stepFree || state.wheelchair;
  // avoiding hills walks the flatter way at changes anyway; not minding them, never
  const flatterChanges = state.avoidHills || (state.flatterChanges && !state.ignoreHills);
  return { ...state, stepFree, fewerStairs: state.fewerStairs || stepFree, noEscalators: state.noEscalators || stepFree, flatterChanges };
}
// ---- What the settings change ----
const eventTags = () => (Object.keys(EVENT_TAGS) as EventKey[]).filter((k) => state[k]).flatMap((k) => EVENT_TAGS[k]);
// Map groups the events button shows, e.g. ['events', 'toilets', …]
const mapGroups = () => LAYER_KEYS.filter((k) => !state.mapHidden.includes(k));

// The transport types to travel with, or [] for all (engine-journey.ts turns them into the engine's modes)
const transportations = () => state.modes || [];

// ---- Page ----
const page = document.getElementById('settingsPage')!;
const mapMenu = document.getElementById('menu')!;
const closeBtn = document.getElementById('settingsClose')!;
// "Events and places": one switch per group in map-layers.ts
const { GROUPS, GLYPHS } = MAP_LAYERS;
const layerGroup = document.getElementById('setMapGroup')!;
const eventLayerGroup = document.getElementById('eventLayerGroup')!;
const layerAll = document.getElementById('setMapAll')!;
// The switches stay folded away behind one row that says how many are on
const layerMore = document.getElementById('setMapMore')!;
const layerBox = document.getElementById('setMapBox')!;
const layerCount = document.getElementById('setMapCount')!;
layerMore.addEventListener('click', () => {
  layerBox.hidden = !layerBox.hidden;
  layerMore.setAttribute('aria-expanded', String(!layerBox.hidden));
});
// Dark mode: like your device (the system's setting, followed as it changes: src/app/map-view.ts), off or on
// (setTheme is the page's own, in src/app)
const darkChoice = document.getElementById('setDark') as HTMLSelectElement;
const darkShown = () => { darkChoice.value = themeChoice() ?? 'system'; };
const accessChoice = document.getElementById('accessChoice') as HTMLSelectElement;
const hillChoice = document.getElementById('hillChoice') as HTMLSelectElement;
for (const g of GROUPS) {
  const row = document.createElement('label');
  row.className = 'set-row';
  const ic = document.createElement('span');
  ic.className = 'set-ic';
  ic.setAttribute('aria-hidden', 'true');
  ic.style.setProperty('--c', `var(--${g.color})`);
  if (g.color === 'sun') ic.style.setProperty('--f', '#344D77');
  ic.innerHTML = `<svg viewBox="0 0 24 24"><path d="${GLYPHS[g.glyph]}" /></svg>`;
  const text = document.createElement('span');
  text.className = 'set-text';
  const b = document.createElement('b');
  b.id = 'setLayer-' + g.key;
  // (the events' switch sits under the add-on's own name, "Community events": it says what it switches)
  b.textContent = g.key === 'events' ? 'Events on the map' : g.label;
  text.append(b);
  if (g.note) {
    const small = document.createElement('small');
    small.textContent = g.note;
    text.append(small);
  }
  const input = document.createElement('input');
  input.className = 'switch';
  input.type = 'checkbox';
  input.setAttribute('role', 'switch');
  input.dataset.layer = g.key;
  input.setAttribute('aria-labelledby', b.id);
  row.append(ic, text, input);
  (g.key === 'events' ? eventLayerGroup : layerGroup).append(row);
}
const pricingHalfFare = document.getElementById('pricingHalfFare') as HTMLInputElement;
const pricingGA = document.getElementById('pricingGA') as HTMLInputElement;
const pricingRegional = document.getElementById('pricingRegional') as HTMLSelectElement;
const pricingClearPaused = document.getElementById('pricingClearPaused')!;
const pricingStorageStatus = document.getElementById('pricingStorageStatus')!;
const searchHistoryClear = document.getElementById('searchHistoryClear')!;
const searchHistoryStatus = document.getElementById('searchHistoryStatus')!;
const layerSwitches = [...page.querySelectorAll<HTMLInputElement>('input[data-layer]')];
const modeSwitches = [...page.querySelectorAll<HTMLInputElement>('input[data-mode]')];
const slider = document.getElementById('speedSlider')!;
const speedLabel = document.getElementById('speedName')!;
const LAST = SPEED_PRESETS.length - 1;
const themeMeta = document.querySelector<HTMLMetaElement>('meta[name="theme-color"]')!;
const changeListeners: SettingsChangeListener[] = [];
const openListeners: (() => void)[] = [];
const closeListeners: ((journeyChanged: boolean) => void)[] = [];
let isOpen = false;
let scrollTo = ''; // id of the heading to open the page at
let journeyBefore = '';
let madeInert: HTMLElement[] = [];
let themeBefore = '';

// ---- Walking speed slider: moves freely while dragged, snaps to the nearest of five stops ----
let dragging = false;
let dragAt = 0; // stop the thumb is nearest to while dragging
function drawSlider(pos: number, snap: boolean) {
  slider.classList.toggle('snap', snap);
  slider.style.setProperty('--f', String(pos / LAST));
  speedLabel.textContent = SPEED_PRESETS[Math.round(pos)].label;
}
// The knob's centre runs from h/2 to width − h/2 (h = the pill's height, --h in the CSS)
const posAt = (e: PointerEvent) => {
  const r = slider.getBoundingClientRect();
  const h = parseFloat(getComputedStyle(slider).getPropertyValue('--h')) || 0;
  return Math.min(LAST, Math.max(0, ((e.clientX - r.left - h / 2) / (r.width - h)) * LAST));
};
slider.addEventListener('pointerdown', (e) => {
  if (e.button) return;
  slider.setPointerCapture(e.pointerId);
  dragging = true;
  slider.classList.add('dragging');
  const pos = posAt(e);
  dragAt = Math.round(pos);
  drawSlider(pos, true); // a tap glides the thumb to the finger
});
slider.addEventListener('pointermove', (e) => {
  if (!dragging) return;
  const pos = posAt(e);
  if (Math.round(pos) !== dragAt) {
    dragAt = Math.round(pos);
    if (navigator.vibrate) navigator.vibrate(6);
  }
  drawSlider(pos, false);
});
const endDrag = () => {
  if (!dragging) return;
  dragging = false;
  slider.classList.remove('dragging');
  update({ walkKmh: SPEED_PRESETS[dragAt].kmh });
};
slider.addEventListener('pointerup', endDrag);
slider.addEventListener('pointercancel', endDrag);
slider.addEventListener('keydown', (e) => {
  pull();
  const i = nearestPreset(state.walkKmh);
  const to = ({ ArrowRight: i + 1, ArrowUp: i + 1, PageUp: i + 1, ArrowLeft: i - 1, ArrowDown: i - 1, PageDown: i - 1, Home: 0, End: LAST } as Record<string, number | undefined>)[e.key];
  if (to === undefined) return;
  e.preventDefault();
  update({ walkKmh: SPEED_PRESETS[Math.min(LAST, Math.max(0, to))].kmh });
});

// "Tickets and travelcards": the Half Fare switch (the price a journey shows), and a way to clear trips kept for the
// fare suggestions whenever they are not being kept (the fare optimizer add-on off, or its Trip history off)
function renderPricing() {
  pricingHalfFare.checked = PRICING_HISTORY.profile().hasHalfFare === true;
  pricingGA.checked = PRICING_HISTORY.profile().hasGA === true;
  pricingRegional.value = networkById(PRICING_HISTORY.profile().regionalPass)?.id ?? '';
  pricingClearPaused.hidden = PRICING_HISTORY.keeping() || !PRICING_HISTORY.list().length;
}

pricingHalfFare.addEventListener('change', () => {
  const saved = PRICING_HISTORY.setHalfFare(pricingHalfFare.checked);
  pricingStorageStatus.hidden = saved;
  if (!saved) pricingStorageStatus.textContent = 'Could not save your ticket preference.';
  renderPricing(); // (the others hear of it: PRICING_HISTORY.onChange)
});
pricingGA.addEventListener('change', () => {
  const saved = PRICING_HISTORY.setGA(pricingGA.checked);
  pricingStorageStatus.hidden = saved;
  if (!saved) pricingStorageStatus.textContent = 'Could not save your ticket preference.';
  renderPricing();
});
// the networks of ticket-options.ts, after "None": a regional travelcard names its fare network
// (their names stay as they are: "Arcobaleno", "Ostwind" are names, not words to translate)
pricingRegional.append(...NETWORKS.map((n) => Object.assign(document.createElement('option'), { value: n.id, textContent: n.name, translate: false })));
pricingRegional.addEventListener('change', () => {
  const saved = PRICING_HISTORY.setRegionalPass(pricingRegional.value);
  pricingStorageStatus.hidden = saved;
  if (!saved) pricingStorageStatus.textContent = 'Could not save your ticket preference.';
  renderPricing();
});
// "Clear search history": there whenever something is kept, also with the switch off
function renderSearchHistory() {
  const n = SEARCH_HISTORY.count();
  searchHistoryClear.hidden = !n;
  if (n && searchHistoryStatus.textContent === 'Search history cleared.') searchHistoryStatus.hidden = true; // kept again since
}
searchHistoryClear.addEventListener('click', () => {
  if (!window.confirm('Clear your recent and frequent searches on this device? Your saved places and journeys stay.')) return;
  const cleared = SEARCH_HISTORY.clear();
  searchHistoryStatus.hidden = false;
  searchHistoryStatus.textContent = cleared ? 'Search history cleared.' : 'Could not clear the search history.';
  renderSearchHistory();
});

pricingClearPaused.addEventListener('click', () => {
  if (!window.confirm('Clear all confirmed trips saved on this device?')) return;
  const cleared = PRICING_HISTORY.clear();
  const status = document.getElementById('fareClearStatus')!;
  status.hidden = false;
  status.textContent = cleared ? 'Trip history cleared.' : 'Could not clear trip history.';
  renderPricing();
});

// The add-ons' parts of the page, each in its place (data-ext-slot="settings.<where>" in index.html)
const mounted = new Set<HTMLElement>();
function mountParts() {
  const parts = SLOTS.list('settings.parts');
  for (const el of mounted) if (!parts.some((p) => p.element === el)) { el.remove(); mounted.delete(el); }
  for (const p of parts) {
    if (mounted.has(p.element)) continue;
    const box = page.querySelector(`[data-ext-slot="settings.${p.where}"]`);
    if (!box) continue;
    box.append(p.element);
    mounted.add(p.element);
  }
  render();
}

function render() {
  const eff = effective();
  if (isOpen) syncMapBar();
  document.documentElement.classList.toggle('dev-mode', state.devOptions);
  accessChoice.value = state.wheelchair ? 'wheelchair' : state.stepFree ? 'stepFree'
    : state.noEscalators ? (state.fewerStairs ? 'both' : 'noEsc') : state.fewerStairs ? 'fewer' : 'any';
  document.getElementById('accessNotice')!.hidden = !eff.stepFree;
  hillChoice.value = state.avoidHills ? 'avoid' : state.ignoreHills ? 'ignore' : state.flatterChanges ? 'changes' : 'balanced';
  renderPricing();
  renderSearchHistory();
  SLOTS.render('settings.parts', (p) => p.render && p.render());
  for (const input of page.querySelectorAll<HTMLInputElement>('input[data-setting]')) {
    const k = input.dataset.setting as FlagKey;
    input.checked = eff[k];
  }
  const on = state.modes || MODES;
  for (const input of modeSwitches) {
    input.checked = on.includes(input.dataset.mode as TransportMode);
    input.disabled = input.checked && on.length === 1; // keep at least one
  }
  // only the groups of the add-ons that are on (events, places); none: the row goes
  const available = new Set(SLOTS.list('map.overlays').flatMap((o) => o.groups));
  const shown = LAYER_KEYS.filter((k) => k !== 'events' && available.has(k));
  for (const input of layerSwitches) {
    input.checked = !state.mapHidden.includes(input.dataset.layer as MapGroupKey);
    input.closest<HTMLElement>('.set-row')!.hidden = !available.has(input.dataset.layer as MapGroupKey);
  }
  layerMore.hidden = !shown.length;
  if (!shown.length) layerBox.hidden = true;
  const hiddenShown = shown.filter((k) => state.mapHidden.includes(k));
  layerAll.textContent = hiddenShown.length ? 'Show all' : 'Hide all';
  layerCount.textContent = `${shown.length - hiddenShown.length} of ${shown.length}`;
  darkShown();
  const speed = nearestPreset(state.walkKmh);
  if (!dragging) drawSlider(speed, true);
  slider.setAttribute('aria-valuenow', String(speed));
  slider.setAttribute('aria-valuetext', SPEED_PRESETS[speed].label);
  for (const k in STEPPERS) {
    const r = STEPPERS[k as StepperKey];
    document.getElementById(k + 'Val')!.textContent = `${state[k as StepperKey]} min`;
    page.querySelector<HTMLButtonElement>(`[data-stepper="${k}"][data-dir="-1"]`)!.disabled = state[k as StepperKey] <= r.min;
    page.querySelector<HTMLButtonElement>(`[data-stepper="${k}"][data-dir="1"]`)!.disabled = state[k as StepperKey] >= r.max;
  }
}

// by: 'auto' when the app changed the setting itself (walk-pace.ts), otherwise it was you
function update(patch: Partial<Settings>, by?: SettingsChangedBy) {
  pull(); // first what another tab changed, so this tab's save does not write its old copy of it back
  if ('fareTracking' in patch) pricingStorageStatus.hidden = true;
  if ('searchHistory' in patch) searchHistoryStatus.hidden = true;
  const before = copy.set(patch);
  state = copy.get();
  render();
  changeListeners.forEach((fn) => fn(patch, by, before));
}

// Settings changed in another tab: this one takes them over, setting by setting (settings-store.ts), and tells the
// listeners as for any change (by 'tab')
function pull() {
  const changed = copy.pull();
  if (!changed) return;
  const { patch, before } = changed;
  state = copy.get();
  // Trip history paused there: the fare suggestions close here too
  if (patch.fareTracking === false) document.querySelector<HTMLDialogElement>('dialog[data-fare-suggestions][open]')?.close();
  render();
  changeListeners.forEach((fn) => fn(patch, 'tab', before));
  if ('fareTracking' in patch) PRICING_HISTORY.keepingChanged();
}
SETTINGS_KEY.onChange((elsewhere) => { if (elsewhere) pull(); });

// The browser bar takes the settings page's colour while it is open, and the map's again when it closes. Any new
// theme (chosen here, the device's while it is followed, another tab's) comes through here: setTheme() has just put
// the map's colour in the bar, which is the one to give back on closing.
function themeChanged() {
  if (isOpen) {
    themeBefore = themeMeta.getAttribute('content')!;
    themeMeta.setAttribute('content', getComputedStyle(page).getPropertyValue('--sp-bg').trim());
  }
  darkShown();
}
onThemeChange(themeChanged);
// A change worked out from the settings (a list, a step) takes over first what another tab changed, if that tab's
// storage event has not come yet: otherwise a list switched here would switch back what was switched there. (What
// was clicked is read before: taking over draws the switches again.)
page.addEventListener('change', (e) => {
  const t = e.target as HTMLInputElement;
  if (e.target === darkChoice) {
    const v = darkChoice.value;
    if (v === 'dark' || v === 'light') setTheme(v, true);
    else followSystem();
  }
  else if (e.target === accessChoice) {
    const choice = accessChoice.value;
    update({ wheelchair: choice === 'wheelchair', stepFree: choice === 'stepFree',
      fewerStairs: choice === 'fewer' || choice === 'both', noEscalators: choice === 'noEsc' || choice === 'both' });
  } else if (e.target === hillChoice) {
    const choice = hillChoice.value;
    update({ avoidHills: choice === 'avoid', ignoreHills: choice === 'ignore', flatterChanges: choice === 'changes' });
  } else if (t.dataset.setting) update({ [t.dataset.setting]: t.checked });
  else if (t.dataset.layer) {
    const on = t.checked;
    pull();
    const hidden = state.mapHidden.filter((k) => k !== t.dataset.layer);
    if (!on) hidden.push(t.dataset.layer as MapGroupKey);
    update({ mapHidden: LAYER_KEYS.filter((k) => hidden.includes(k)) });
  }
  else if (t.dataset.mode) {
    const on = t.checked;
    pull();
    const cur = new Set(state.modes || MODES);
    on ? cur.add(t.dataset.mode as TransportMode) : cur.delete(t.dataset.mode as TransportMode);
    if (!cur.size) return render(); // the other tab switched off the others: this one stays, the last
    update({ modes: cur.size === MODES.length || !cur.size ? null : MODES.filter((m) => cur.has(m)) });
  }
});
page.addEventListener('click', (e) => {
  const step = (e.target as HTMLElement).closest<HTMLElement>('[data-stepper]');
  if (step) {
    const k = step.dataset.stepper as StepperKey, r = STEPPERS[k];
    pull();
    return update({ [k]: Math.min(r.max, Math.max(r.min, state[k] + r.step * +step.dataset.dir!)) });
  }
  if ((e.target as HTMLElement).closest('#setMapAll')) {
    // all or none of the groups shown (those of the add-ons that are on); the others stay as they are
    const available = new Set(SLOTS.list('map.overlays').flatMap((o) => o.groups));
    available.delete('events');
    const anyHidden = state.mapHidden.some((k) => available.has(k)); // (what the button said: Show all)
    pull();
    const others = state.mapHidden.filter((k) => !available.has(k));
    return update({ mapHidden: LAYER_KEYS.filter((k) => others.includes(k) || (!anyHidden && available.has(k))) });
  }
  if ((e.target as HTMLElement).closest('#settingsReset')) {
    if (!window.confirm('Reset all settings? Your saved places, journeys and search history stay.')) return;
    if (PRICING_HISTORY.profile().hasHalfFare) PRICING_HISTORY.setHalfFare(false); // (as stored: the fare suggestions can set it too)
    if (PRICING_HISTORY.profile().hasGA) PRICING_HISTORY.setGA(false);
    if (PRICING_HISTORY.profile().regionalPass) PRICING_HISTORY.setRegionalPass('');
    // the developer options go off, so their dummy trips go with them (your own trips stay)
    if (PRICING_HISTORY.hasDummy()) PRICING_HISTORY.setDummy(false);
    // the theme follows the system again, and the time sheet opens on Departure (time-picker.ts)
    resetKeys();
    followSystem();
    update({ ...DEFAULTS });
    PRICING_HISTORY.keepingChanged(); // (Trip history off)
  }
});

const journeySnapshot = () => JSON.stringify(JOURNEY_KEYS.map((k) => state[k]));

// The experimental bar belongs to the root Settings dialog while it is open. Leave a menu
// that was already inaccessible (e.g. behind the 3D viewer) alone.
function syncMapBar() {
  if (!madeInert.includes(mapMenu)) return;
  mapMenu.inert = !state.alternativeSettings;
  if (state.alternativeSettings) page.setAttribute('aria-owns', mapMenu.id);
  else page.removeAttribute('aria-owns');
}

function show() {
  isOpen = true;
  journeyBefore = journeySnapshot();
  render();
  // (the walking-speed notice stays usable: it can show on top of this page; what a screen reader is told, #srSay and
  // the toast, is still said: inert would silence them)
  madeInert = ([...document.body.children] as HTMLElement[]).filter((el) => el !== page && el.id !== 'paceNote' && el.id !== 'srSay' && el.id !== 'toast' && el.tagName !== 'SCRIPT' && !el.inert);
  madeInert.forEach((el) => { el.inert = true; });
  syncMapBar();
  // (opened from code over the 3D view, which has made this page inert behind it: this page is the one to use now;
  // the 3D view is hidden under it meanwhile, index.html, and back as Settings closes)
  page.inert = false;
  themeBefore = themeMeta.getAttribute('content')!;
  themeMeta.setAttribute('content', getComputedStyle(page).getPropertyValue('--sp-bg').trim());
  page.scrollTop = 0;
  layerBox.hidden = true;
  layerMore.setAttribute('aria-expanded', 'false');
  reveal();
  if (window.ResizeObserver) {
    topRO?.disconnect();
    const top = page.querySelector<HTMLElement>('.set-top');
    if (top) { topRO = new ResizeObserver(syncScrollPad); topRO.observe(top); }
  }
  page.classList.add('open');
  page.setAttribute('aria-hidden', 'false');
  openListeners.forEach((fn) => fn());
  closeBtn.focus({ preventScroll: true });
}

function hide() {
  isOpen = false;
  topRO?.disconnect();
  topRO = null;
  page.style.scrollPaddingTop = '';
  page.classList.remove('open');
  page.setAttribute('aria-hidden', 'true');
  page.removeAttribute('aria-owns');
  madeInert.forEach((el) => { el.inert = false; });
  madeInert = [];
  themeMeta.setAttribute('content', themeBefore);
  const journeyChanged = journeySnapshot() !== journeyBefore;
  closeListeners.forEach((fn) => fn(journeyChanged));
}

// A layer of the Back stack (src/layers.ts) at #settings; its own pages are layers above it: the language list
// (translate.ts) at #settings/language, Add-ons (extensions/addons-page.ts) at #settings/addons. An address with
// one of them opens it.
const settingsLayer = LAYERS.kind('settings', { close: () => { if (isOpen) hide(); }, reopen: () => { if (!isOpen) show(); return true; } });
const languageLayer = LAYERS.kind('language', {
  close: () => window.APP_LANG?.picker.hide(),
  reopen: () => { if (!isOpen || !window.APP_LANG) return false; window.APP_LANG.picker.show(); return true; },
});
const SUBPAGES: Record<string, string> = { '#settings/language': 'language', '#settings/addons': 'addons' };
LAYERS.readAddress(20, (url) => (url.hash === '#settings' || url.hash.startsWith('#settings/')
  ? [{ k: 'settings', part: { h: 'settings' } }, ...(SUBPAGES[url.hash] ? [{ k: SUBPAGES[url.hash], part: { h: url.hash.slice(1) } }] : [])] : []));
if (window.APP_LANG) {
  window.APP_LANG.picker.onOpen = () => languageLayer.open({ h: 'settings/language' });
  window.APP_LANG.picker.onClose = () => languageLayer.closed();
}

let topRO: ResizeObserver | null = null;
function syncScrollPad() {
  const top = page.querySelector<HTMLElement>('.set-top');
  if (!top) return;
  const h = Math.ceil(top.getBoundingClientRect().bottom - page.getBoundingClientRect().top + 8);
  if (h > 0) page.style.scrollPaddingTop = `${h}px`;
}

function reveal() {
  syncScrollPad();
  const el = scrollTo && document.getElementById(scrollTo);
  scrollTo = '';
  if (el) el.scrollIntoView({ block: 'start' });
}

// anchor: id of a heading on the page to open it at (optional); sub: one of its own pages ('addons', 'language')
function open(anchor?: string, sub?: string) {
  scrollTo = anchor || '';
  if (isOpen) reveal();
  else {
    show();
    settingsLayer.open({ h: 'settings' });
  }
  if (sub) LAYERS.openAddress('#settings/' + sub); // (above it: Back goes to Settings, then to the map)
}

function close() {
  settingsLayer.close();
}
// the trips or the travel profile changed (here or in another tab), or whether trips are kept: the Half Fare switch
// and Clear follow (the fare suggestions set Half Fare too)
PRICING_HISTORY.onChange(renderPricing);
// the search history changed in another tab: Clear follows (here, the page's own Clear draws it)
SEARCH_HISTORY.KEY.onChange((elsewhere) => { if (elsewhere) renderSearchHistory(); });
closeBtn.addEventListener('click', close);
page.addEventListener('keydown', (e) => { if (e.key === 'Escape') close(); });

// searches are remembered while "Search history" is on (search-history.ts)
rememberWhen(() => state.searchHistory);

export const SETTINGS = {
  /** Opens the Settings page (URL #settings); `anchor` = id of a heading on the page to open it at; `sub`: one of
   *  its own pages ('addons': #settings/addons). */
  open,
  /** Draws the page's switches again (an add-on's part changed what it shows). */
  render: (): void => render(),
  close,
  /** The event tags switched on under "About you" and "Events"; none = show every event. */
  eventTags,
  /** The map groups the events button shows, in the order of MAP_LAYERS.GROUPS. */
  mapGroups,
  /** The transport types to travel with (KanteJourney.options() turns them into the engine's modes); [] = all. */
  transportations,
  /** The settings with the accessibility options worked out (wheelchair → step-free → fewer stairs, no escalators). */
  prefs: (): Settings => ({ ...effective() }), // walking speed, extra change time, step-free…
  // the journey options as the 3D station view's router wants them (station-route.ts)
  journey: (): JourneySettings => { const s = effective(); return { stepFree: s.stepFree, fewerStairs: s.fewerStairs, noEscalators: s.noEscalators, wheelchair: s.wheelchair, walkKmh: s.walkKmh }; },
  /** The five stops of the walking speed slider, slow to fast (a copy). */
  speedPresets: SPEED_PRESETS.map((p) => ({ ...p })),
  /** Changes settings, saves them and tells the listeners. `by`: 'auto' when the app changes a setting by itself. */
  set: (patch: Partial<Settings>, by?: SettingsChangedBy): void => update(patch, by),
  /** `fn` is called after every change of a setting. Returns the number of listeners. */
  onChange: (fn: SettingsChangeListener): number => changeListeners.push(fn), // fn(patch, by, settingsBefore)
  onOpen: (fn: () => void): number => openListeners.push(fn),
  /** `fn` is called when the page closes, with whether a journey option was changed while it was open. */
  onClose: (fn: (journeyChanged: boolean) => void): number => closeListeners.push(fn),
};

SLOTS.onChange(['settings.parts', 'map.overlays'], mountParts);
render();
