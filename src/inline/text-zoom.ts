// The text's zoom as --tz on the page's root: 2 where text is drawn at twice its size, as the Android app's WebView
// does at Android's 200 % font size (its text zoom, set by MainActivity), or with a browser's larger default font
// size. The few sizes in px that must hold their text (a time's column, a card's width) grow with it:
// calc(42px * var(--tz, 1)). (The WebView's text zoom makes the text grow but not px or em; ch and lh grow with it,
// but by the font that has loaded, so not to the pixel.) The root's font size is the browser's 16 px (index.html sets
// none), zoomed. Kept up to date when the zoom changes while the page is open (the phone's font size changed): a
// probe's size changes with it. From 150 % the root also has data-big-text, for what needs a second line then (a
// trip's "Leave in 5 min +1 min" beside its changes).
(function () {
  const root = document.documentElement;
  const set = () => {
    const f = parseFloat(getComputedStyle(root).fontSize) / 16;
    const tz = f > 0 && isFinite(f) ? Math.round(f * 100) / 100 : 1;
    if (root.style.getPropertyValue('--tz') !== String(tz)) root.style.setProperty('--tz', String(tz));
    root.toggleAttribute('data-big-text', tz >= 1.5);
  };
  set();
  if (typeof ResizeObserver !== 'function') return;
  const watch = () => {
    const probe = document.createElement('span');
    probe.setAttribute('aria-hidden', 'true');
    probe.style.cssText = 'position:fixed;left:-200px;top:0;visibility:hidden;pointer-events:none;font-size:16px';
    probe.textContent = '0';
    document.body.append(probe);
    new ResizeObserver(set).observe(probe);
  };
  if (document.body) watch(); else document.addEventListener('DOMContentLoaded', watch);
})();
