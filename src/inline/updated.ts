import { RELOADED_FOR } from '../storage-names.ts';

const once = (key: string) => {
  try {
    if (sessionStorage.getItem(key)) return false;
    sessionStorage.setItem(key, '1');
    return true;
  } catch { return false; }
};

(function () {
  const offlineBuild = document.documentElement.getAttribute('data-offline-copy');
  if (offlineBuild !== null) navigator.serviceWorker?.controller?.postMessage({ offlineTab: offlineBuild || '?' });
  window.scriptFailed = (src) => {
    const files = [src, ...[...document.querySelectorAll('link[rel="modulepreload"]')].map((l) => (l as HTMLLinkElement).href)];
    Promise.all(files.map((f) => fetch(f, { method: 'HEAD', cache: 'no-store' }).then((r) => (r.status === 404 || r.status === 410 ? f : null), () => null)))
      .then((gone) => {
        const missing = gone.find(Boolean);
        if (missing) { if (once(RELOADED_FOR + missing)) location.reload(); return; }
        if (!navigator.serviceWorker?.controller) return;
        return Promise.all(files.map((f) => fetch(f, { cache: 'reload' }).then((r) => r.ok, () => false))).then((ok) => {
          if (ok[0] && once(RELOADED_FOR + 'again:' + src)) location.reload();
        });
      }).catch(() => {});
  };
})();
