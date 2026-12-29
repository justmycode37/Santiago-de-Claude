// ---- Noticing a new version of the app: the page's script is named by its content (main-<hash>.js), so a server whose
//      page names another script has a newer build. Pure, so that tests/test_app_update.mts can test it; the service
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

/** What watchForNewVersion() needs of the page (a fake in tests/test_app_update.mts). */
export interface UpdateWatchEnv {
  /** The running build (buildOf() of its script): '' without one (a dev server), then nothing is watched. */
  running: string;
  hidden(): boolean;
  following(): boolean;
  now(): number;
  /** The server's page, not from the cache ('' if it did not answer well); rejects without a connection. */
  fetchPage(): Promise<string>;
  /** Offers the traveller a reload. */
  offer(): void;
}

/**
 * Asks the server for a newer build when the app comes back to the foreground (`visible()`, from visibilitychange; call
 * `hide()` when it goes away), and offers a reload at most once for a build: not while a journey is followed (before
 * asking nor when the answer is there), nor if the app has gone to the background meanwhile, nor twice for one answer
 * (also not after `workerSaysNewer()`, the service worker's word for a tab started offline, which is kept for the next
 * `visible()` if it comes at such a moment).
 */
export function updateWatcher(env: UpdateWatchEnv) {
  let hiddenAt: number | null = null,
    asking = false,
    offered = '',
    pending = false;
  const offer = (build: string) => {
    offered = build;
    env.offer();
  };
  return {
    hide() {
      hiddenAt = env.now();
    },
    visible() {
      if (pending && !offered && !env.hidden() && !env.following()) return offer('*');
      if (!env.running || asking || !updateCheckDue(hiddenAt, env.now(), env.following())) return;
      hiddenAt = null;
      asking = true;
      env
        .fetchPage()
        .then((html) => {
          const served = buildOf(html);
          if (
            isNewBuild(env.running, served) &&
            offered !== served &&
            offered !== '*' &&
            !env.hidden() &&
            !env.following()
          )
            offer(served);
        })
        .catch(() => {})
        .finally(() => {
          asking = false;
        });
    },
    workerSaysNewer() {
      if (!env.running || offered) return;
      if (env.hidden() || env.following()) return void (pending = true); // (it says so once only)
      offer('*'); // (its build is not known: no other offer follows)
    },
  };
}
