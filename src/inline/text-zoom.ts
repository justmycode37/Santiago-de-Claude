// The text's zoom as --tz on the page's root: 2 where text is drawn at twice its size, as the Android app's WebView
// does at Android's 200 % font size (its text zoom, set by MainActivity), or a browser's text scaling. The few sizes
// in px that must hold their text (a time's column, a card's width) grow with it: calc(42px * var(--tz, 1)). (The
// WebView's text zoom makes the text grow but not px or em; ch and lh grow with it, but by the font that has loaded,
// so not to the pixel.) Measured on a probe of 16 px, as it comes out: a browser's larger default font size, which the
// page's px text does not follow, does not count. Kept up to date when the zoom changes while the page is open (the
// phone's font size changed): the probe's size changes with it. From 115 % the root has the class big-text, for a
// few crowded rows that give way (index.html); from 150 % also data-big-text, for what needs a second line then (a
// trip's "Leave in 5 min +1 min" beside its changes).
(function () {
  const root = document.documentElement;
  const probe = document.createElement('span');
  probe.setAttribute('aria-hidden', 'true');
  probe.style.cssText = 'position:fixed;left:-200px;top:0;visibility:hidden;pointer-events:none;font-size:16px';
  probe.textContent = '0';
  const set = () => {
    const f = parseFloat(getComputedStyle(probe).fontSize) / 16;
    const tz = f > 0 && isFinite(f) ? Math.round(f * 100) / 100 : 1;
    if (root.style.getPropertyValue('--tz') !== String(tz)) root.style.setProperty('--tz', String(tz));
    root.classList.toggle('big-text', tz >= 1.15);
    root.toggleAttribute('data-big-text', tz >= 1.5);
  };
  // (in the head until the body is there: its size is worked out all the same, for the first paint)
  (document.body || document.head || root).append(probe);
  set();
  const watch = () => {
    document.body.append(probe);
    set();
    if (typeof ResizeObserver === 'function') new ResizeObserver(set).observe(probe);
    else addEventListener('resize', set); // (the Android app also sends 'resize' when the font size changes)
    // (and as the page comes back in sight: the font size may have been changed in the phone's settings meanwhile)
    document.addEventListener('visibilitychange', () => { if (!document.hidden) set(); });
  };
  if (document.body) watch(); else document.addEventListener('DOMContentLoaded', watch);
})();
