export const BUZZ = [180, 120, 180];
const buzzed = new WeakMap<object, Set<string>>();

export function buzzDue(trip: object, ride: string, following: boolean, on: boolean): boolean {
  if (!following || !on) return false;
  let done = buzzed.get(trip);
  if (!done) buzzed.set(trip, (done = new Set()));
  if (done.has(ride)) return false;
  done.add(ride);
  return true;
}

type VibHost = {
  document?: { visibilityState?: string };
  navigator?: { vibrate?: (pattern: number[]) => boolean };
  Capacitor?: { Plugins?: { AppBridge?: { vibrate?: (opts: { pattern: number[] }) => Promise<unknown> } } };
};

export function buzzAtStop(trip: object, ride: string, following: boolean, on: boolean): boolean {
  const g = globalThis as VibHost;
  if (g.document?.visibilityState === 'hidden' || !buzzDue(trip, ride, following, on)) return false;
  try { if (g.navigator?.vibrate?.(BUZZ)) return true; } catch {}
  const nativeVib = g.Capacitor?.Plugins?.AppBridge?.vibrate;
  if (typeof nativeVib !== 'function') return false;
  void nativeVib({ pattern: BUZZ }).catch(() => {});
  return true;
}
