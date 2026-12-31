// What the page says when it cannot start (src/inline/start-guard.ts): the browser is too old to read the page's
// script, it cannot draw the map (no WebGL 2, which its engine needs), or the script (main.ts) did not finish its start-up. Plain data and functions,
// so a test can read them (tests/test_start_failure.mts); the guard script does the DOM.

export type Failure = 'outdated' | 'no-webgl' | 'crashed';

/** The languages the messages are written in: the app's own, as in shared/i18n. Any other language sees English. */
export type MessageLanguage = 'en' | 'de' | 'fr' | 'it';

export interface Message {
  title: string;
  /** What to try. */
  hint: string;
  /** The Reload button of a crash; none for a browser that is too old or cannot draw the map (reloading does not help it). */
  reload?: string;
}

export const MESSAGES: Record<Failure, Record<MessageLanguage, Message>> = {
  outdated: {
    en: {
      title: 'This browser is too old for the app',
      hint: 'Update your system or browser, then open the page again. On an iPhone or iPad, Santiago needs iOS 16.4 or later.',
    },
    de: {
      title: 'Dieser Browser ist zu alt für die App',
      hint: 'Aktualisiere das System oder den Browser und öffne die Seite dann erneut. Auf iPhone und iPad braucht Santiago iOS 16.4 oder neuer.',
    },
    fr: {
      title: "Ce navigateur est trop ancien pour l'application",
      hint: "Mettez à jour le système ou le navigateur, puis rouvrez la page. Sur iPhone et iPad, Santiago a besoin d'iOS 16.4 ou plus récent.",
    },
    it: {
      title: "Questo browser è troppo vecchio per l'app",
      hint: 'Aggiorna il sistema o il browser, poi riapri la pagina. Su iPhone e iPad Santiago richiede iOS 16.4 o successivo.',
    },
  },
  'no-webgl': {
    en: {
      title: 'This browser cannot draw the map',
      hint: "Santiago needs WebGL 2. Update your browser or system, or switch on hardware acceleration in the browser's settings, then open the page again.",
    },
    de: {
      title: 'Dieser Browser kann die Karte nicht darstellen',
      hint: 'Santiago braucht WebGL 2. Aktualisiere den Browser oder das System oder schalte die Hardwarebeschleunigung in den Browsereinstellungen ein und öffne die Seite dann erneut.',
    },
    fr: {
      title: 'Ce navigateur ne peut pas afficher la carte',
      hint: "Santiago a besoin de WebGL 2. Mettez à jour le navigateur ou le système, ou activez l'accélération matérielle dans les réglages du navigateur, puis rouvrez la page.",
    },
    it: {
      title: 'Questo browser non riesce a disegnare la mappa',
      hint: "Santiago richiede WebGL 2. Aggiorna il browser o il sistema, oppure attiva l'accelerazione hardware nelle impostazioni del browser, poi riapri la pagina.",
    },
  },
  crashed: {
    en: {
      title: 'Something went wrong',
      hint: 'The app could not start. Reloading the page usually fixes it.',
      reload: 'Reload',
    },
    de: {
      title: 'Etwas ist schiefgelaufen',
      hint: 'Die App konnte nicht starten. Meist hilft es, die Seite neu zu laden.',
      reload: 'Neu laden',
    },
    fr: {
      title: "Une erreur s'est produite",
      hint: "L'application n'a pas pu démarrer. Recharger la page suffit en général.",
      reload: 'Recharger',
    },
    it: {
      title: 'Qualcosa è andato storto',
      hint: "L'app non è riuscita ad avviarsi. Di solito basta ricaricare la pagina.",
      reload: 'Ricarica',
    },
  },
};

/** The language of the messages: the app's own setting if it is one of ours, else the browser's, else English. */
export function messageLanguage(
  saved: string | null | undefined,
  browser: readonly string[] | string | null | undefined,
): MessageLanguage {
  const base = (tag: string | null | undefined) => (tag ?? '').toLowerCase().split('-')[0];
  const ours = (tag: string | null | undefined): MessageLanguage | null => {
    const b = base(tag);
    return b === 'de' || b === 'fr' || b === 'it' || b === 'en' ? b : null;
  };
  if (saved) return ours(saved) ?? 'en'; // a chosen language we do not have (Google's): English, not the browser's
  for (const tag of typeof browser === 'string' ? [browser] : (browser ?? [])) {
    const l = ours(tag);
    if (l) return l;
  }
  return 'en';
}

/** When the guard decides: `load` as it runs in the <head> (before anything else), `ready` at DOMContentLoaded (the
 *  page's script, a module, has run by then, or failed: it has no top-level await, scripts/build.mts checks that it
 *  sets data-started), `gave-up` when src/inline/updated.ts could not recover a script that did not load. */
export type StartEvent = 'load' | 'ready' | 'gave-up';

/** What the page knows then: `modern`, whether the browser reads the syntax the page's script is written in; `started` is set by main.ts once its start-up has run; `recovering` while
 *  src/inline/updated.ts is finding out whether a reload brings the page's script (it reloads, or it gives up);
 *  `shown` is what the page already shows. */
export interface StartState {
  modern: boolean;
  webgl2: boolean;
  started: boolean;
  recovering: boolean;
  shown: Failure | null;
}

/** What to show at an event, or null for none. Errors as such are not looked at: an extension's, a cross-origin
 *  script's or one after the start says nothing about whether the page started. */
export function failureFor(state: StartState, event: StartEvent): Failure | null {
  if (state.shown) return null; // one message, and it stays
  if (!state.modern) return 'outdated'; // (before WebGL 2, which the oldest lack too: updating is what helps)
  if (!state.webgl2) return 'no-webgl';
  if (state.started || event === 'load') return null;
  if (event === 'ready' && state.recovering) return null; // updated.ts reloads, or says when it gives up
  return 'crashed';
}
