// ---- A buzz when your stop is next. While you follow a trip (Start), the phone vibrates once a ride as the live line
//      says "Next stop: … · get off" (or "Get off at …", when that came first): in a pocket the screen goes unseen,
//      a buzz is felt. Settings › Walking and accessibility › "Vibrate before your stop". Chrome on Android and the
//      app's Android WebView vibrate; where there is no vibration (Safari) nothing happens.
//      No imports: tools/test_alight_buzz.mts runs it in Node; app/sheet-content.ts calls it with each live line. ----

/** Short, pause, short: felt through a pocket, unlike the 6 ms tick of a switch. */
export const BUZZ = [180, 120, 180];

/** The rides already buzzed for, by the journey they are of (a new journey, or the same one planned again, starts
 *  afresh). */
const buzzed = new WeakMap<object, Set<string>>();

/** Whether to buzz now for the ride `ride` (a key naming it in its journey) of `trip`, whose stop is next: once a
 *  ride, only while the trip is followed and the switch is on. A ride seen while not followed is not marked, so
 *  pressing Start before the stop still buzzes. */
export function buzzDue(trip: object, ride: string, following: boolean, on: boolean): boolean {
  if (!following || !on) return false;
  let done = buzzed.get(trip);
  if (!done) buzzed.set(trip, (done = new Set()));
  if (done.has(ride)) return false;
  done.add(ride);
  return true;
}

/** Vibrates if `buzzDue()`; falls back to the Android wrapper's native vibrator when WebView blocks `navigator.vibrate`
 *  before a user tap (e.g. after `?resume=1`). */
export function buzzAtStop(trip: object, ride: string, following: boolean, on: boolean): boolean {
  // (as globalThis has it: Node's tsconfig for tools/ has no DOM lib)
  const g = globalThis as {
    document?: { visibilityState?: string };
    navigator?: { vibrate?: (pattern: number[]) => boolean };
    Capacitor?: { Plugins?: { AppBridge?: { vibrate?: (opts: { pattern: number[] }) => Promise<unknown> } } };
  };
  if (g.document?.visibilityState === 'hidden') return false;
  if (!buzzDue(trip, ride, following, on)) return false;
  try {
    if (g.navigator && typeof g.navigator.vibrate === 'function' && g.navigator.vibrate(BUZZ)) return true;
  } catch { /* fall through to native vibrator if available */ }
  const nativeVib = g.Capacitor?.Plugins?.AppBridge?.vibrate;
  if (typeof nativeVib === 'function') {
    void nativeVib({ pattern: BUZZ }).catch(() => {});
    return true;
  }
  return false;
}
