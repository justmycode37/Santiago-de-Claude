// The page's script could not be loaded (index.html: <script type="module" onerror="scriptFailed(this.src)">): its
// file, or one of the files it imports (the page names them all: <link rel="modulepreload">). If one of them is
// gone, the site has been updated since this copy of the page was cached: the files are named by their content and
// each deploy replaces them all, so a page cached before then asks for files that are no longer there. A reload
// brings the new page (a browser asks for the page itself again on a reload). Once for each file that was missing,
// in case it does not: a later deploy in the same tab is recovered from too. Without a connection there is nothing
// to do here (on a first visit the cover goes anyway: early.ts).
// If none is gone, a copy the service worker gave may be what failed (src/sw/sw.ts keeps the app's files): all of the
// page's files are fetched again from the server (cache 'reload': the worker replaces its copies with the answers),
// and the page reloads once for the failed one.
import { RELOADED_FOR, storageName } from '../storage-names.ts';

const once = (key: string) => {
  try {
    if (sessionStorage.getItem(storageName(key))) return false;
    sessionStorage.setItem(storageName(key), '1');
    return true;
  } catch (e) { return false; } // nothing can be remembered: better no reload than one after another
};

(function () {
  // started from the service worker's copy of the page, without a connection: the worker is told which tab this is
  // and of which build (its script's name), so that the site's files it fetches later are of that build
  // (src/sw/sw.ts markCopy(), forOfflineTab())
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
