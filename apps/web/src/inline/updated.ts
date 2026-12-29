import { RELOADED_FOR } from '../storage-names.ts';
import { STATION_INDEX } from '../sw/names.ts';

const html = document.documentElement;
const reloadOnce = (key: string) => {
  try {
    if (sessionStorage.getItem(key)) return false;
    sessionStorage.setItem(key, '1');
    location.reload();
    return true;
  } catch {
    return false;
  }
};

const offlineBuild = html.getAttribute('data-offline-copy');
if (offlineBuild !== null) navigator.serviceWorker?.controller?.postMessage({ offlineTab: offlineBuild || '?' });

// While it finds out whether a reload helps, data-recovering keeps start-guard.ts quiet; without a reload the guard is told.
// Not for the stations' index scripts: the app starts without them, so they neither show nor hold back its message,
// and reload it once at most, whatever the reason.
window.scriptFailed = (src) => {
  const needed = !STATION_INDEX.test(src);
  if (needed) html.setAttribute('data-recovering', '');
  const files = [
    src,
    ...[...document.querySelectorAll<HTMLLinkElement>('link[rel="modulepreload"]')].map((l) => l.href),
  ];
  Promise.all(
    files.map((f) =>
      fetch(f, { method: 'HEAD', cache: 'no-store' }).then(
        (r) => (r.status === 404 || r.status === 410 ? f : null),
        () => null,
      ),
    ),
  )
    .then((gone) => {
      const missing = gone.find(Boolean);
      if (missing) return reloadOnce(RELOADED_FOR + (needed ? missing : src));
      if (!navigator.serviceWorker?.controller) return false;
      return Promise.all(
        files.map((f) =>
          fetch(f, { cache: 'reload' }).then(
            (r) => r.ok,
            () => false,
          ),
        ),
      ).then((ok) => ok[0] && reloadOnce(RELOADED_FOR + (needed ? 'again:' : '') + src));
    })
    .catch(() => false)
    .then((reloading) => {
      if (reloading || !needed) return;
      html.removeAttribute('data-recovering');
      window.startGaveUp?.();
    });
};
