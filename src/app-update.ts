// ---- Noticing a new version of the app: the page's script is named by its content (main-<hash>.js), so a server whose
//      page names another script has a newer build. Pure, so that tools/test_app_update.mts can test it; the service
//      worker (src/sw/sw.ts) tells a tab started offline the same way. ----

/** A page's build: the name of its script (main-<hash>.js), which differs from one build to the next ('' if none). */
export const buildOf = (html: string) => /\bmain-[A-Z2-7]{8}\.js\b/.exec(html)?.[0] ?? '';

/** The server's build (from its page) is another than the one running: both known, and not the same. */
export const isNewBuild = (running: string, served: string) => !!running && !!served && running !== served;

/** The app came back to the foreground after this long hidden: time to ask the server whether there is a newer build. */
export const CHECK_AFTER_HIDDEN_MS = 60 * 60 * 1000;

/**
 * Whether to ask the server now: the page has been hidden since `hiddenAt` (null: not known) for at least
 * CHECK_AFTER_HIDDEN_MS, and no journey is being followed (the toast must not cover it, and a reload not end it).
 */
export function updateCheckDue(hiddenAt: number | null, now: number, following: boolean): boolean {
  return hiddenAt !== null && !following && now - hiddenAt >= CHECK_AFTER_HIDDEN_MS;
}
