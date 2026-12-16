// ---- A push message from the engine as the notification the service worker shows (src/sw/sw.ts; docs/notifications.md).
//      The engine sends only { title, body, tag, url } (kante/engine/crates/server/src/push.rs); anything else, or
//      a message that is not that, still makes a notification (a browser may stop delivering to a site whose push
//      shows none), with the app's name. Pure: the tests import it (tools/test_push.mts). ----

export interface PushNote {
  title: string;
  options: {
    body: string;
    /** One a trip: a newer message replaces the one before instead of piling up. */
    tag: string;
    /** Sound and vibration again for a replacement (Chrome; others ignore it). */
    renotify: boolean;
    icon: string;
    badge: string;
    /** Where a tap leads: within the app's scope. */
    data: { url: string };
    /** Where the browser shows buttons (Chrome, Edge): one to open the trip. */
    actions?: { action: string; title: string }[];
  };
}

/** The button's words in the browser's language (the service worker has no translations of the page's): the
 *  words SBB uses. */
const SHOW: Record<string, string> = { en: 'Show the trip', de: 'Reise anzeigen', fr: 'Afficher le trajet', it: 'Mostra il viaggio' };

const text = (v: unknown, max: number) => (typeof v === 'string' ? v.replace(/\p{Cc}/gu, ' ').trim().slice(0, max) : '');

/** The notification for a push message's text (`raw`), for the service worker at `scope` (its registration's, with
 *  a trailing slash). `actions`: the browser shows buttons; `lang`: the browser's language ("de-CH"). */
export function pushNote(raw: string | null | undefined, scope: string, actions = false, lang = 'en'): PushNote {
  let m: Record<string, unknown> = {};
  try {
    const v: unknown = JSON.parse(raw || '{}');
    if (v && typeof v === 'object' && !Array.isArray(v)) m = v as Record<string, unknown>;
  } catch { /* not JSON: the app's name alone */ }
  const tag = text(m.tag, 64);
  const link = text(m.url, 2000);
  return {
    title: text(m.title, 200) || 'Santiago',
    options: {
      body: text(m.body, 1000),
      tag: /^trip-[0-9A-Za-z]{1,40}$/.test(tag) ? tag : 'trip',
      renotify: true,
      icon: scope + 'icons/icon-192.png',
      badge: scope + 'icons/icon-192.png',
      // only a link within the app (its hash: a journey's '#r=…'), never another address
      data: { url: link.startsWith('#') && !/\s/.test(link) ? scope + link : scope },
      ...(actions ? { actions: [{ action: 'open', title: SHOW[lang.slice(0, 2).toLowerCase()] ?? SHOW.en }] } : {}),
    },
  };
}

/** Of the app's windows (their addresses), the one a tap should bring forward: the one on that trip, else any of the
 *  app's; -1: none, so a new one opens. */
export function windowFor(urls: string[], url: string, scope: string): number {
  const exact = urls.indexOf(url);
  return exact >= 0 ? exact : urls.findIndex((u) => u.startsWith(scope));
}
