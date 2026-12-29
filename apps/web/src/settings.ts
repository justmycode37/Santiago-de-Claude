import { rememberWhen } from './search-history.ts';
import { LAYERS } from './layers.ts';
import { load } from './lazy.ts';
import { ensureApp, stillHere } from './app/app-bridge.ts';
import { failed } from './shell/failed.ts';
import { reloadAction, showToast } from './toast.ts';
import {
  EVENT_TAGS,
  LAYER_KEYS,
  SETTINGS_KEY,
  SPEED_PRESETS,
  settingsCopy,
  type EventKey,
  type Settings,
  type TransportMode,
} from './settings-store.ts';
import type { mountSettingsUI } from './settings-ui.ts';
export type { Settings, SpeedPreset, TransportMode } from './settings-store.ts';
export type SettingsChangedBy = 'auto' | 'tab';
export type SettingsChangeListener = (
  patch: Partial<Settings>,
  by: SettingsChangedBy | undefined,
  before: Settings,
) => void;
export type JourneySettings = Pick<Settings, 'stepFree' | 'fewerStairs' | 'noEscalators' | 'wheelchair' | 'walkKmh'>;

const JOURNEY_KEYS: (keyof Settings)[] = [
  'stepFree',
  'fewerStairs',
  'noEscalators',
  'wheelchair',
  'walkKmh',
  'avoidHills',
  'ignoreHills',
  'flatterChanges',
  'extraChangeMin',
  'maxWalkMin',
  'lessWalking',
  'fewerChanges',
  'lessOutside',
  'modes',
];
const copy = settingsCopy();
let state = copy.get();
const effective = () => {
  const stepFree = state.stepFree || state.wheelchair,
    flatterChanges = state.avoidHills || (state.flatterChanges && !state.ignoreHills);
  return {
    ...state,
    stepFree,
    fewerStairs: state.fewerStairs || stepFree,
    noEscalators: state.noEscalators || stepFree,
    flatterChanges,
  };
};
const eventTags = () => (Object.keys(EVENT_TAGS) as EventKey[]).filter((k) => state[k]).flatMap((k) => EVENT_TAGS[k]);
const mapGroups = () => LAYER_KEYS.filter((k) => !state.mapHidden.includes(k)),
  transportations = () => state.modes || [];
const changeListeners: SettingsChangeListener[] = [],
  openListeners: (() => void)[] = [],
  closeListeners: ((journeyChanged: boolean) => void)[] = [];

type SettingsUI = ReturnType<typeof mountSettingsUI>;
let ui: SettingsUI | null = null;
let uiP: Promise<SettingsUI> | null = null;
let wantOpen = false,
  wantAnchor = '',
  asks = 0;

function ensureUI(): Promise<SettingsUI> {
  if (ui) return Promise.resolve(ui);
  // (its styles and its rows come with the app)
  return (uiP ??= Promise.all([load(import.meta.url, () => import('./settings-ui.ts')), ensureApp()])
    .then(([m]) => {
      ui = m.mountSettingsUI({
        state: () => state,
        effective,
        pull,
        update,
        close,
        openListeners,
        closeListeners,
        journeyKeys: JOURNEY_KEYS,
      });
      return ui;
    })
    .catch((e) => {
      uiP = null;
      throw e;
    }));
}

function notOpened(e: unknown) {
  wantOpen = false;
  const say = failed(e);
  showToast(say.text, 6000, say.reload ? reloadAction() : undefined);
}

function update(patch: Partial<Settings>, by?: SettingsChangedBy) {
  pull();
  const before = copy.set(patch);
  state = copy.get();
  document.documentElement.classList.toggle('dev-mode', state.devOptions);
  ui?.onPatch(patch, false);
  changeListeners.forEach((fn) => fn(patch, by, before));
}

function pull() {
  const changed = copy.pull();
  if (!changed) return;
  state = copy.get();
  if (changed.patch.fareTracking === false)
    document.querySelector<HTMLDialogElement>('dialog[data-fare-suggestions][open]')?.close();
  document.documentElement.classList.toggle('dev-mode', state.devOptions);
  ui?.onPatch(changed.patch, true);
  changeListeners.forEach((fn) => fn(changed.patch, 'tab', changed.before));
}

SETTINGS_KEY.onChange((elsewhere) => {
  if (elsewhere) pull();
});

const settingsLayer = LAYERS.kind('settings', {
  close: () => {
    wantOpen = false;
    if (ui?.isOpen()) ui.setOpen(false);
  },
  reopen: () => {
    if (ui) return (!ui.isOpen() && ui.setOpen(true), true);
    wantOpen = true;
    void ensureUI().then((u) => {
      if (wantOpen && !u.isOpen()) u.setOpen(true);
    }, notOpened);
    return true;
  },
});
const languageLayer = LAYERS.kind('language', {
  close: () => window.APP_LANG?.picker.hide(),
  reopen: () => (!!ui?.isOpen() || wantOpen) && !!window.APP_LANG && (window.APP_LANG.picker.show(), true),
});
const SUBPAGES: Record<string, string> = {
  '#settings/language': 'language',
  '#settings/addons': 'addons',
  '#settings/privacy': 'privacy',
};
LAYERS.readAddress(20, (url) =>
  url.hash === '#settings' || url.hash.startsWith('#settings/')
    ? [
        { k: 'settings', part: { h: 'settings' } },
        ...(SUBPAGES[url.hash] ? [{ k: SUBPAGES[url.hash], part: { h: url.hash.slice(1) } }] : []),
      ]
    : [],
);
if (window.APP_LANG)
  Object.assign(window.APP_LANG.picker, {
    onOpen: () => languageLayer.open({ h: 'settings/language' }),
    onClose: () => languageLayer.closed(),
  });

function open(anchor?: string, sub?: string) {
  wantOpen = true;
  wantAnchor = anchor || '';
  if (ui) {
    ui.setScrollTo(wantAnchor);
    ui.isOpen() ? ui.reveal() : (ui.setOpen(true), settingsLayer.open({ h: 'settings' }));
    if (sub) LAYERS.openAddress('#settings/' + sub);
  } else {
    const here = stillHere(),
      ask = ++asks;
    void ensureUI().then((u) => {
      if (ask !== asks) return;
      if (!wantOpen || !here()) return void (wantOpen = false);
      u.setScrollTo(wantAnchor);
      u.isOpen() ? u.reveal() : (u.setOpen(true), settingsLayer.open({ h: 'settings' }));
      if (sub) LAYERS.openAddress('#settings/' + sub);
    }, notOpened);
  }
}
const close = () => settingsLayer.close();

rememberWhen(() => state.searchHistory);
document.documentElement.classList.toggle('dev-mode', state.devOptions);

export const SETTINGS = {
  open,
  render: (): void => ui?.render(),
  close,
  eventTags,
  mapGroups,
  transportations,
  prefs: (): Settings => ({ ...effective() }),
  journey: (): JourneySettings =>
    (({ stepFree, fewerStairs, noEscalators, wheelchair, walkKmh }) => ({
      stepFree,
      fewerStairs,
      noEscalators,
      wheelchair,
      walkKmh,
    }))(effective()),
  speedPresets: SPEED_PRESETS.map((p) => ({ ...p })),
  set: (patch: Partial<Settings>, by?: SettingsChangedBy): void => update(patch, by),
  onChange: (fn: SettingsChangeListener): number => changeListeners.push(fn),
  onOpen: (fn: () => void): number => openListeners.push(fn),
  /** Settings is open or about to be: a page of it can be opened again on it, once this has come. */
  opening: (): Promise<unknown> | null => (ui?.isOpen() || wantOpen ? ensureUI() : null),
  onClose: (fn: (journeyChanged: boolean) => void): number => closeListeners.push(fn),
};
