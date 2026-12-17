export const FIRST_INPUT = ['pointerdown', 'keydown', 'wheel', 'click', 'focusin'] as const;
export const IDLE_WAIT = 1000;
export const LATEST = 8000;
const TRACKING = /^(utm_|fbclid$|gclid$|mc_)/;

export function askedFor(hash: string, search: string, state: unknown): boolean {
  const layers = (state as { layers?: { layers?: unknown[] } } | null)?.layers?.layers;
  return hash.length > 1 || [...new URLSearchParams(search).keys()].some((k) => !TRACKING.test(k)) || !!layers?.length;
}

export interface StartDeps {
  asked: boolean;
  firstView: Promise<void>;
  target: Pick<EventTarget, 'addEventListener' | 'removeEventListener'>;
  idle?: (fn: () => void, options: { timeout: number }) => void;
  setTimeout: (fn: () => void, ms: number) => unknown;
}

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
  deps.firstView.then(() => { if (deps.idle) deps.idle(go, { timeout: IDLE_WAIT }); else deps.setTimeout(go, 0); });
  deps.setTimeout(go, LATEST);
}
