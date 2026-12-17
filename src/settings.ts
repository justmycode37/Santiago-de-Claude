// Settings dialog UI, walking speed slider, add-on slot mounting, and multi-tab sync.
import { PRICING_HISTORY } from './pricing-history.ts';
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

export type SettingsChangedBy = 'auto' | 'tab';
export type SettingsChangeListener = (patch: Partial<Settings>, by: SettingsChangedBy | undefined, before: Settings) => void;
export type JourneySettings = Pick<Settings, 'stepFree' | 'fewerStairs' | 'noEscalators' | 'wheelchair' | 'walkKmh'>;

const JOURNEY_KEYS: (keyof Settings)[] = [
  'stepFree', 'fewerStairs', 'noEscalators', 'wheelchair', 'walkKmh',
  'avoidHills', 'ignoreHills', 'flatterChanges', 'extraChangeMin', 'maxWalkMin', 'lessOutside', 'modes',
];
const copy = settingsCopy();
let state = copy.get();

function effective() {
  const stepFree = state.stepFree || state.wheelchair;
  const flatterChanges = state.avoidHills || (state.flatterChanges && !state.ignoreHills);
  return { ...state, stepFree, fewerStairs: state.fewerStairs || stepFree, noEscalators: state.noEscalators || stepFree, flatterChanges };
}

const eventTags = () => (Object.keys(EVENT_TAGS) as EventKey[]).filter((k) => state[k]).flatMap((k) => EVENT_TAGS[k]);
const mapGroups = () => LAYER_KEYS.filter((k) => !state.mapHidden.includes(k));
const transportations = () => state.modes || [];

const $id = <T extends HTMLElement = HTMLElement>(id: string) => document.getElementById(id) as T;
const page = $id('settingsPage');
const mapMenu = $id('menu');
const closeBtn = $id('settingsClose');
const layerGroup = $id('setMapGroup');
const eventLayerGroup = $id('eventLayerGroup');
const layerAll = $id('setMapAll');
const layerMore = $id('setMapMore');
const layerBox = $id('setMapBox');
const layerCount = $id('setMapCount');
const darkChoice = $id<HTMLSelectElement>('setDark');
const accessChoice = $id<HTMLSelectElement>('accessChoice');
const hillChoice = $id<HTMLSelectElement>('hillChoice');
const pricingHalfFare = $id<HTMLInputElement>('pricingHalfFare');
const pricingClearPaused = $id('pricingClearPaused');
const pricingStorageStatus = $id('pricingStorageStatus');
const searchHistoryClear = $id('searchHistoryClear');
const searchHistoryStatus = $id('searchHistoryStatus');
const slider = $id('speedSlider');
const speedLabel = $id('speedName');
const themeMeta = document.querySelector<HTMLMetaElement>('meta[name="theme-color"]')!;
const LAST = SPEED_PRESETS.length - 1;

layerMore.addEventListener('click', () => {
  layerBox.hidden = !layerBox.hidden;
  layerMore.setAttribute('aria-expanded', String(!layerBox.hidden));
});

const darkShown = () => { darkChoice.value = themeChoice() ?? 'system'; };

for (const g of MAP_LAYERS.GROUPS) {
  const row = document.createElement('label');
  row.className = 'set-row';
  const ic = document.createElement('span');
  ic.className = 'set-ic';
  ic.setAttribute('aria-hidden', 'true');
  ic.style.setProperty('--c', `var(--${g.color})`);
  if (g.color === 'sun') ic.style.setProperty('--f', '#344D77');
  ic.innerHTML = `<svg viewBox="0 0 24 24"><path d="${MAP_LAYERS.GLYPHS[g.glyph]}" /></svg>`;
  const text = document.createElement('span');
  text.className = 'set-text';
  const b = document.createElement('b');
  b.id = 'setLayer-' + g.key;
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

const layerSwitches = [...page.querySelectorAll<HTMLInputElement>('input[data-layer]')];
const modeSwitches = [...page.querySelectorAll<HTMLInputElement>('input[data-mode]')];
const changeListeners: SettingsChangeListener[] = [];
const openListeners: (() => void)[] = [];
const closeListeners: ((journeyChanged: boolean) => void)[] = [];
const mounted = new Set<HTMLElement>();

let isOpen = false;
let scrollTo = '';
let journeyBefore = '';
let madeInert: HTMLElement[] = [];
let themeBefore = '';
let dragging = false;
let dragAt = 0;
let topRO: ResizeObserver | null = null;

function drawSlider(pos: number, snap: boolean) {
  slider.classList.toggle('snap', snap);
  slider.style.setProperty('--f', String(pos / LAST));
  speedLabel.textContent = SPEED_PRESETS[Math.round(pos)].label;
}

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
  drawSlider(pos, true);
});
slider.addEventListener('pointermove', (e) => {
  if (!dragging) return;
  const pos = posAt(e);
  if (Math.round(pos) !== dragAt) {
    dragAt = Math.round(pos);
    navigator.vibrate?.(6);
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

function renderPricing() {
  pricingHalfFare.checked = PRICING_HISTORY.profile().hasHalfFare === true;
  pricingClearPaused.hidden = PRICING_HISTORY.keeping() || !PRICING_HISTORY.list().length;
}

pricingHalfFare.addEventListener('change', () => {
  const saved = PRICING_HISTORY.setHalfFare(pricingHalfFare.checked);
  pricingStorageStatus.hidden = saved;
  if (!saved) pricingStorageStatus.textContent = 'Could not save your ticket preference.';
  renderPricing();
});

function renderSearchHistory() {
  const n = SEARCH_HISTORY.count();
  searchHistoryClear.hidden = !n;
  if (n && searchHistoryStatus.textContent === 'Search history cleared.') searchHistoryStatus.hidden = true;
}

searchHistoryClear.addEventListener('click', () => {
  if (!window.confirm('Clear your recent and frequent searches on this device? Your saved places and journeys stay.')) return;
  searchHistoryStatus.hidden = false;
  searchHistoryStatus.textContent = SEARCH_HISTORY.clear() ? 'Search history cleared.' : 'Could not clear the search history.';
  renderSearchHistory();
});

pricingClearPaused.addEventListener('click', () => {
  if (!window.confirm('Clear all confirmed trips saved on this device?')) return;
  const status = $id('fareClearStatus');
  status.hidden = false;
  status.textContent = PRICING_HISTORY.clear() ? 'Trip history cleared.' : 'Could not clear trip history.';
  renderPricing();
});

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
  $id('accessNotice').hidden = !eff.stepFree;
  hillChoice.value = state.avoidHills ? 'avoid' : state.ignoreHills ? 'ignore' : state.flatterChanges ? 'changes' : 'balanced';
  renderPricing();
  renderSearchHistory();
  SLOTS.render('settings.parts', (p) => p.render?.());
  for (const input of page.querySelectorAll<HTMLInputElement>('input[data-setting]')) input.checked = eff[input.dataset.setting as FlagKey];
  const on = state.modes || MODES;
  for (const input of modeSwitches) {
    input.checked = on.includes(input.dataset.mode as TransportMode);
    input.disabled = input.checked && on.length === 1;
  }
  const available = new Set(SLOTS.list('map.overlays').flatMap((o) => o.groups));
  const shown = LAYER_KEYS.filter((k) => k !== 'events' && available.has(k));
  for (const input of layerSwitches) {
    const key = input.dataset.layer as MapGroupKey;
    input.checked = !state.mapHidden.includes(key);
    input.closest<HTMLElement>('.set-row')!.hidden = !available.has(key);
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
    const key = k as StepperKey;
    const r = STEPPERS[key];
    $id(k + 'Val').textContent = `${state[key]} min`;
    page.querySelector<HTMLButtonElement>(`[data-stepper="${k}"][data-dir="-1"]`)!.disabled = state[key] <= r.min;
    page.querySelector<HTMLButtonElement>(`[data-stepper="${k}"][data-dir="1"]`)!.disabled = state[key] >= r.max;
  }
}

function update(patch: Partial<Settings>, by?: SettingsChangedBy) {
  pull();
  if ('fareTracking' in patch) pricingStorageStatus.hidden = true;
  if ('searchHistory' in patch) searchHistoryStatus.hidden = true;
  const before = copy.set(patch);
  state = copy.get();
  render();
  changeListeners.forEach((fn) => fn(patch, by, before));
}

function pull() {
  const changed = copy.pull();
  if (!changed) return;
  const { patch, before } = changed;
  state = copy.get();
  if (patch.fareTracking === false) document.querySelector<HTMLDialogElement>('dialog[data-fare-suggestions][open]')?.close();
  render();
  changeListeners.forEach((fn) => fn(patch, 'tab', before));
  if ('fareTracking' in patch) PRICING_HISTORY.keepingChanged();
}
SETTINGS_KEY.onChange((elsewhere) => { if (elsewhere) pull(); });

onThemeChange(() => {
  if (isOpen) {
    themeBefore = themeMeta.getAttribute('content')!;
    themeMeta.setAttribute('content', getComputedStyle(page).getPropertyValue('--sp-bg').trim());
  }
  darkShown();
});

page.addEventListener('change', (e) => {
  const t = e.target as HTMLInputElement;
  if (e.target === darkChoice) {
    const v = darkChoice.value;
    if (v === 'dark' || v === 'light') setTheme(v, true);
    else followSystem();
  } else if (e.target === accessChoice) {
    const c = accessChoice.value;
    update({ wheelchair: c === 'wheelchair', stepFree: c === 'stepFree', fewerStairs: c === 'fewer' || c === 'both', noEscalators: c === 'noEsc' || c === 'both' });
  } else if (e.target === hillChoice) {
    const c = hillChoice.value;
    update({ avoidHills: c === 'avoid', ignoreHills: c === 'ignore', flatterChanges: c === 'changes' });
  } else if (t.dataset.setting) {
    update({ [t.dataset.setting]: t.checked });
  } else if (t.dataset.layer) {
    const on = t.checked;
    pull();
    const hidden = state.mapHidden.filter((k) => k !== t.dataset.layer);
    if (!on) hidden.push(t.dataset.layer as MapGroupKey);
    update({ mapHidden: LAYER_KEYS.filter((k) => hidden.includes(k)) });
  } else if (t.dataset.mode) {
    const on = t.checked;
    pull();
    const cur = new Set(state.modes || MODES);
    if (on) cur.add(t.dataset.mode as TransportMode);
    else cur.delete(t.dataset.mode as TransportMode);
    if (!cur.size) return render();
    update({ modes: cur.size === MODES.length ? null : MODES.filter((m) => cur.has(m)) });
  }
});

page.addEventListener('click', (e) => {
  const target = e.target as HTMLElement;
  const step = target.closest<HTMLElement>('[data-stepper]');
  if (step) {
    const k = step.dataset.stepper as StepperKey;
    const r = STEPPERS[k];
    pull();
    return update({ [k]: Math.min(r.max, Math.max(r.min, state[k] + r.step * +step.dataset.dir!)) });
  }
  if (target.closest('#setMapAll')) {
    const available = new Set(SLOTS.list('map.overlays').flatMap((o) => o.groups));
    available.delete('events');
    const anyHidden = state.mapHidden.some((k) => available.has(k));
    pull();
    const others = state.mapHidden.filter((k) => !available.has(k));
    return update({ mapHidden: LAYER_KEYS.filter((k) => others.includes(k) || (!anyHidden && available.has(k))) });
  }
  if (target.closest('#settingsReset')) {
    if (!window.confirm('Reset all settings? Your saved places, journeys and search history stay.')) return;
    if (PRICING_HISTORY.profile().hasHalfFare) PRICING_HISTORY.setHalfFare(false);
    if (PRICING_HISTORY.hasDummy()) PRICING_HISTORY.setDummy(false);
    resetKeys();
    followSystem();
    update({ ...DEFAULTS });
    PRICING_HISTORY.keepingChanged();
  }
});

const journeySnapshot = () => JSON.stringify(JOURNEY_KEYS.map((k) => state[k]));

function syncMapBar() {
  if (!madeInert.includes(mapMenu)) return;
  mapMenu.inert = !state.alternativeSettings;
  if (state.alternativeSettings) page.setAttribute('aria-owns', mapMenu.id);
  else page.removeAttribute('aria-owns');
}

function syncScrollPad() {
  const top = page.querySelector<HTMLElement>('.set-top');
  if (!top) return;
  const h = Math.ceil(top.getBoundingClientRect().bottom - page.getBoundingClientRect().top + 8);
  if (h > 0) page.style.scrollPaddingTop = `${h}px`;
}

function reveal() {
  syncScrollPad();
  const el = scrollTo ? document.getElementById(scrollTo) : null;
  scrollTo = '';
  el?.scrollIntoView({ block: 'start' });
}

function show() {
  isOpen = true;
  journeyBefore = journeySnapshot();
  render();
  madeInert = ([...document.body.children] as HTMLElement[]).filter(
    (el) => el !== page && el.id !== 'paceNote' && el.id !== 'srSay' && el.id !== 'toast' && el.tagName !== 'SCRIPT' && !el.inert,
  );
  for (const el of madeInert) el.inert = true;
  syncMapBar();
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
  for (const el of madeInert) el.inert = false;
  madeInert = [];
  themeMeta.setAttribute('content', themeBefore);
  const journeyChanged = journeySnapshot() !== journeyBefore;
  closeListeners.forEach((fn) => fn(journeyChanged));
}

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

function open(anchor?: string, sub?: string) {
  scrollTo = anchor || '';
  if (isOpen) reveal();
  else { show(); settingsLayer.open({ h: 'settings' }); }
  if (sub) LAYERS.openAddress('#settings/' + sub);
}

const close = () => settingsLayer.close();

PRICING_HISTORY.onChange(renderPricing);
SEARCH_HISTORY.KEY.onChange((elsewhere) => { if (elsewhere) renderSearchHistory(); });
closeBtn.addEventListener('click', close);
page.addEventListener('keydown', (e) => { if (e.key === 'Escape') close(); });
rememberWhen(() => state.searchHistory);

export const SETTINGS = {
  open,
  render: (): void => render(),
  close,
  eventTags,
  mapGroups,
  transportations,
  prefs: (): Settings => ({ ...effective() }),
  journey: (): JourneySettings => {
    const s = effective();
    return { stepFree: s.stepFree, fewerStairs: s.fewerStairs, noEscalators: s.noEscalators, wheelchair: s.wheelchair, walkKmh: s.walkKmh };
  },
  speedPresets: SPEED_PRESETS.map((p) => ({ ...p })),
  set: (patch: Partial<Settings>, by?: SettingsChangedBy): void => update(patch, by),
  onChange: (fn: SettingsChangeListener): number => changeListeners.push(fn),
  onOpen: (fn: () => void): number => openListeners.push(fn),
  onClose: (fn: (journeyChanged: boolean) => void): number => closeListeners.push(fn),
};

SLOTS.onChange(['settings.parts', 'map.overlays'], mountParts);
render();
