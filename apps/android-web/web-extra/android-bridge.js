// The APK's WebView lacks a few things Chrome gives the web app: the share sheet (navigator.share), keeping the screen
// on (navigator.wakeLock) and a status bar in the page's colour. This fills them in through the AppBridge plugin
// (AppBridgePlugin.java). assets.mjs copies it into the APK and loads it first thing in index.html; the
// app itself is unchanged and uses the same web APIs as in Chrome.
// (the engine in the browser is for the website: assets.mjs leaves its program out)
window.APP_CONFIG = { appUrl: 'https://justmycode37.github.io/Santiago-de-Claude/', kanteInBrowser: false };
(function () {
  var plugin = function () {
    return window.Capacitor && window.Capacitor.Plugins && window.Capacitor.Plugins.AppBridge;
  };
  var nav = navigator;

  if (!nav.share) {
    nav.share = function (data) {
      var p = plugin();
      if (!p) return Promise.reject(new DOMException('Sharing is not available', 'NotAllowedError'));
      data = data || {};
      return p.share({ title: data.title || '', text: data.text || '', url: data.url || '' }).then(function () {});
    };
    nav.canShare = function (data) {
      return !(data && data.files && data.files.length);
    };
  }

  // Modern Android System WebView exposes navigator.wakeLock on https://localhost but AwPermissionManager denies
  // WAKE_LOCK_SCREEN with NotAllowedError. Override unconditionally in the APK to bridge to FLAG_KEEP_SCREEN_ON.
  try {
    (function () {
      var held = [];
      var set = function () {
        var p = plugin();
        if (p) p.keepAwake({ on: held.length > 0 }).catch(function () {});
      };
      var sentinel = function () {
        var t = new EventTarget();
        t.type = 'screen';
        t.released = false;
        t.onrelease = null;
        t.release = function () {
          if (t.released) return Promise.resolve();
          t.released = true;
          held = held.filter(function (x) {
            return x !== t;
          });
          set();
          var e = new Event('release');
          if (typeof t.onrelease === 'function') t.onrelease(e);
          t.dispatchEvent(e);
          return Promise.resolve();
        };
        return t;
      };
      Object.defineProperty(nav, 'wakeLock', {
        configurable: true,
        value: {
          request: function (type) {
            if (type && type !== 'screen') return Promise.reject(new TypeError('Only "screen"'));
            if (document.visibilityState !== 'visible')
              return Promise.reject(new DOMException('The page is hidden', 'NotAllowedError'));
            var t = sentinel();
            held.push(t);
            set();
            return Promise.resolve(t);
          },
        },
      });
      // as in Chrome: a hidden page lets go of its locks (the app takes it again when it comes back)
      document.addEventListener('visibilitychange', function () {
        if (document.visibilityState !== 'visible')
          held.slice().forEach(function (t) {
            t.release();
          });
      });
    })();
  } catch (e) {}

  // The bars in the page's theme-color (apps/web/src/theme.ts changes it with dark mode and over sheets)
  var last = '';
  var paint = function () {
    var m = document.querySelector('meta[name="theme-color"]');
    var c = m && m.getAttribute('content');
    var p = plugin();
    if (!c || c === last || !p) return;
    last = c;
    p.bars({ color: c }).catch(function () {
      last = '';
    });
  };
  var watch = function () {
    paint();
    new MutationObserver(paint).observe(document.head, {
      subtree: true,
      childList: true,
      attributes: true,
      attributeFilter: ['content'],
    });
  };
  // (once the page's head has run: its theme script puts the dark colour in theme-color before the first paint,
  // where the head's first theme-color is the light one; until then the bars and window keep the app's own colours)
  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', watch);
  else watch();
  window.addEventListener('pageshow', function () {
    last = '';
    paint();
  });
})();
