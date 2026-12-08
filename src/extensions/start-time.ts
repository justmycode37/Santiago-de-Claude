// When the add-ons start (runtime.ts startExtensions()). Their code, data and map layers would compete with the first
// map view (on a slow phone a fifth longer until it shows), and what they add is not on the screen yet: their buttons
// are in the ••• menu, the journey and the popups. So on a plain visit they start once that view has drawn and the
// page is idle. They start at once when the page's address asks for more than the map (a link, a layer open before a
// reload, the demo walk), and as soon as the page is touched, scrolled, clicked or a key pressed, so whatever is
// opened next has them. Nothing here touches the page itself (it gets what it needs in `deps`), so the tests run it.

// (wheel: a desktop zoom; click and focusin: a screen reader's tap, which may send no pointer event)
export const FIRST_INPUT = ['pointerdown', 'keydown', 'wheel', 'click', 'focusin'] as const;
export const IDLE_WAIT = 1000; // ms, at most, for the page to be idle after the first view
export const LATEST = 8000; // ms after start, however the map does
// (a link's tracking parameters alone, utm_… or fbclid, ask for nothing)
const TRACKING = /^(utm_|fbclid$|gclid$|mc_)/;

/** Whether the page's address (or its history entry before a reload) asks for more than the map. */
export function askedFor(hash: string, search: string, state: unknown): boolean {
  const layers = (state as { layers?: { layers?: unknown[] } } | null)?.layers?.layers;
  return hash.length > 1 || [...new URLSearchParams(search).keys()].some((k) => !TRACKING.test(k)) || !!(layers && layers.length);
}

export interface StartDeps {
  /** askedFor() of this page. */
  asked: boolean;
  /** Resolved once the first map view has drawn. */
  firstView: Promise<void>;
  /** The window: its first input starts them. */
  target: Pick<EventTarget, 'addEventListener' | 'removeEventListener'>;
  /** requestIdleCallback where there is one (not in Safari). */
  idle?: (fn: () => void, options: { timeout: number }) => void;
  setTimeout: (fn: () => void, ms: number) => unknown;
}

/** Calls `begin` once: at once when asked for, else at the first input, after the first view once the page is idle,
 *  or after LATEST, whichever comes first. */
export function startWhen(deps: StartDeps, begin: () => void): void {
  let begun = false;
  const go = () => {
    if (begun) return;
    begun = true;
    for (const type of FIRST_INPUT) deps.target.removeEventListener(type, go, true);
    begin();
  };
  if (deps.asked) { go(); return; }
  for (const type of FIRST_INPUT) deps.target.addEventListener(type, go, { capture: true, passive: true });
  deps.firstView.then(() => {
    if (deps.idle) deps.idle(go, { timeout: IDLE_WAIT });
    else deps.setTimeout(go, 0);
  });
  deps.setTimeout(go, LATEST);
}
