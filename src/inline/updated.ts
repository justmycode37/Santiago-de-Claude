import { RELOADED_FOR } from '../storage-names.ts';

const reloadOnce = (key: string) => {
  try {
    if (sessionStorage.getItem(key)) return;
    sessionStorage.setItem(key, '1');
    location.reload();
  } catch {}
};

const offlineBuild = document.documentElement.getAttribute('data-offline-copy');
if (offlineBuild !== null) navigator.serviceWorker?.controller?.postMessage({ offlineTab: offlineBuild || '?' });

window.scriptFailed = (src) => {
  const files = [src, ...[...document.querySelectorAll<HTMLLinkElement>('link[rel="modulepreload"]')].map((l) => l.href)];
  Promise.all(files.map((f) => fetch(f, { method: 'HEAD', cache: 'no-store' }).then((r) => (r.status === 404 || r.status === 410 ? f : null), () => null)))
    .then((gone) => {
      const missing = gone.find(Boolean);
      if (missing) return reloadOnce(RELOADED_FOR + missing);
      if (!navigator.serviceWorker?.controller) return;
      return Promise.all(files.map((f) => fetch(f, { cache: 'reload' }).then((r) => r.ok, () => false)))
        .then((ok) => { if (ok[0]) reloadOnce(RELOADED_FOR + 'again:' + src); });
    }).catch(() => {});
};
