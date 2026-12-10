// ---- A short tick of the phone's vibration, as Android's own long press gives one: where the page can vibrate (the
//      Android app's WebView, Chrome on Android); elsewhere (Safari, a computer) nothing happens. ----
/** One tick: a long press that opened something, a pin picked up. */
export function tick(ms = 12) {
  const nav = (globalThis as { navigator?: { vibrate?: (pattern: number) => boolean } }).navigator;
  try { if (nav && typeof nav.vibrate === 'function') nav.vibrate(ms); } catch { /* (not allowed here) */ }
}
