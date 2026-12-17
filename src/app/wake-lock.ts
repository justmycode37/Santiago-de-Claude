// Screen Wake Lock wrapper for active journey following.
let wanted = false;
let lock: WakeLockSentinel | null = null;
let busy = false;

async function take() {
  if (lock || busy || !wanted || document.visibilityState !== 'visible' || !('wakeLock' in navigator)) return;
  busy = true;
  try {
    lock = await navigator.wakeLock.request('screen');
    lock.addEventListener('release', () => { lock = null; });
  } catch { lock = null; }
  busy = false;
  if (!wanted) letGo();
}

function letGo() {
  const l = lock;
  lock = null;
  l?.release().catch(() => {});
}

export function keepScreenOn(on: boolean) {
  wanted = on;
  if (on) void take();
  else letGo();
}

document.addEventListener('visibilitychange', () => { void take(); });
