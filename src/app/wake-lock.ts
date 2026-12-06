// ---- The screen stays on while a journey is followed (after Start) ----
// The browser lets the lock go whenever the page is hidden (another app, the phone locked): it is taken again when the
// page comes back, for as long as the journey is still followed. Without the Screen Wake Lock API, nothing happens.
let wanted = false, lock: WakeLockSentinel | null = null, busy = false;

async function take() {
  if (lock || busy || !wanted || document.visibilityState !== 'visible' || !('wakeLock' in navigator)) return;
  busy = true;
  try {
    lock = await navigator.wakeLock.request('screen');
    lock.addEventListener('release', () => { lock = null; });
  } catch (e) { lock = null; } // (refused: low battery, or not allowed here)
  busy = false;
  if (!wanted) letGo(); // following ended while it was being taken
}
function letGo() {
  const l = lock;
  lock = null;
  if (l) l.release().catch(() => {});
}

/** on: keep the screen on (a journey is being followed); off: let it sleep again. */
export function keepScreenOn(on: boolean) {
  wanted = on;
  if (on) void take();
  else letGo();
}
document.addEventListener('visibilitychange', () => { void take(); });
