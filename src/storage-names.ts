// The names of the keys that the <head> scripts (src/inline/) read before the page's modules have loaded. Those
// scripts read the raw values themselves; the modules define the same keys (store.ts) with these names, so a name
// is written once. It imports nothing: it is written into the page with the script that uses it.

/** The theme picked in Settings, 'light' or 'dark' (theme.ts); none: the system's. */
export const THEME = 'theme';
/** The introduction: 'started' until it has been finished, then 'done' (onboarding.ts). */
export const ONBOARDING = 'onboarding';
/** The settings (settings-store.ts). */
export const SETTINGS = 'app-settings';
/** The event choices from before the settings had them; read once, into the settings (settings-store.ts). */
export const EVENT_PREFERENCES = 'event-preferences';
/** The language the app is shown in (translate.ts). */
export const LANGUAGE = 'app-language';
/** Where the map was last centred on you (app/map.ts). */
export const LAST_LOCATION = 'lastLocation';
/** Any of these kept: the device has used the app before (src/inline/first-visit.ts). */
export const USED_BEFORE = [SETTINGS, LANGUAGE, LAST_LOCATION, THEME, EVENT_PREFERENCES];
/** sessionStorage, + a file's address: the page was reloaded once because that file was gone (src/inline/updated.ts). */
export const RELOADED_FOR = 'reloaded-for ';

/** Pages previews share the production origin. Isolate preferences, history and all early reads. */
export const storageName = (key: string) =>
  (globalThis as { location?: { pathname: string } }).location?.pathname?.includes('/preview/') ? 'santiago-preview:' + key : key;
