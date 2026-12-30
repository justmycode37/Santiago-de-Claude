// Browser resources only. A retired watch can still receive queued events
// after clearWatch, including the result of the initial cache probe.
import { dispatch } from '../application.ts';
import type { Demand } from '../types/application.d.ts';

export function browserWatch(browser: Geolocation, receive: PositionCallback, failed: PositionErrorCallback) {
  let active: { id?: number; high: boolean } | null = null;
  const stop = () => {
    const old = active;
    active = null;
    if (old?.id != null) {
      try {
        browser.clearWatch(old.id);
      } catch {
        /* Permission may have been revoked. */
      }
    }
  };
  function apply(location: Demand, restart = false) {
    const plan = dispatch({ location });
    if (!plan.runs) {
      stop();
      return false;
    }
    const high = plan.accuracy !== 'hundredMetres';
    if (!restart && active?.high === high) return true;
    stop();
    const watch: NonNullable<typeof active> = { high };
    active = watch;
    const fix: PositionCallback = (p) => {
      if (active === watch) receive(p);
    };
    const error: PositionErrorCallback = (e) => {
      if (active === watch) failed(e);
    };
    try {
      watch.id = browser.watchPosition(fix, error, { enableHighAccuracy: high, maximumAge: 5000, timeout: 20000 });
    } catch {
      stop();
      return null;
    }
    if (!location.hasFix && active === watch) {
      // A cached marker is optional. Its absence does not end the watch.
      try {
        browser.getCurrentPosition(fix, () => {}, { enableHighAccuracy: false, maximumAge: 600000, timeout: 4000 });
      } catch {}
    }
    return active === watch;
  }
  return { apply, stop };
}
