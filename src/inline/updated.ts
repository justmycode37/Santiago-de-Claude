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
// Until it knows, <html> has data-recovering, so that src/inline/start-guard.ts does not show "Something went wrong"
// at DOMContentLoaded for a page about to reload; when it does not reload, it tells the guard (startGaveUp()), which
// shows it unless the page had started (a file of the bundle loaded later: src/engine.ts).
import { RELOADED_FOR } from '../storage-names.ts';

const once = (key: string) => {
  try {
    if (sessionStorage.getItem(key)) return false;
    sessionStorage.setItem(key, '1');
    return true;
  } catch (e) { return false; } // nothing can be remembered: better no reload than one after another
};

(function () {
  // started from the service worker's copy of the page, without a connection: the worker is told which tab this is
  // and of which build (its script's name), so that the site's files it fetches later are of that build
  // (src/sw/sw.ts markCopy(), forOfflineTab())
  const offlineBuild = document.documentElement.getAttribute('data-offline-copy');
  if (offlineBuild !== null) navigator.serviceWorker?.controller?.postMessage({ offlineTab: offlineBuild || '?' });
  const html = document.documentElement;
  window.scriptFailed = (src) => {
    html.setAttribute('data-recovering', '');
    const reload = () => { location.reload(); return true; };
    const files = [src, ...[...document.querySelectorAll('link[rel="modulepreload"]')].map((l) => (l as HTMLLinkElement).href)];
    Promise.all(files.map((f) => fetch(f, { method: 'HEAD', cache: 'no-store' }).then((r) => (r.status === 404 || r.status === 410 ? f : null), () => null)))
      .then((gone) => {
        const missing = gone.find(Boolean);
        if (missing) return once(RELOADED_FOR + missing) && reload();
        if (!navigator.serviceWorker?.controller) return false;
        return Promise.all(files.map((f) => fetch(f, { cache: 'reload' }).then((r) => r.ok, () => false)))
          .then((ok) => ok[0] && once(RELOADED_FOR + 'again:' + src) && reload());
      }, () => false)
      .then((reloading) => {
        if (reloading) return;
        html.removeAttribute('data-recovering');
        window.startGaveUp?.();
      }).catch(() => {});
  };
})();
