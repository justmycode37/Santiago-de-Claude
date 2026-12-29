(() => {
  const root = document.documentElement,
    probe = document.createElement('span');
  probe.setAttribute('aria-hidden', 'true');
  probe.style.cssText = 'position:fixed;left:-200px;top:0;visibility:hidden;pointer-events:none;font-size:16px';
  probe.textContent = '0';
  const set = () => {
    // (the new look's letters follow the browser's own size, the old look's only a zoom of all text)
    if (root.dataset.look !== undefined) probe.style.fontSize = '1rem';
    const f = parseFloat(getComputedStyle(probe).fontSize) / 16;
    const tz = f > 0 && isFinite(f) ? Math.round(f * 100) / 100 : 1;
    const cur = root.style.getPropertyValue('--tz');
    if (tz !== 1 || cur) {
      if (cur !== String(tz)) root.style.setProperty('--tz', String(tz));
    }
    root.classList.toggle('big-text', tz >= 1.15);
    root.toggleAttribute('data-big-text', tz >= 1.5);
  };
  (document.body || document.head || root).append(probe);
  set();
  const watch = () => {
    document.body.append(probe);
    if (typeof ResizeObserver === 'function') new ResizeObserver(set).observe(probe);
    else {
      set();
      addEventListener('resize', set);
    }
    document.addEventListener('visibilitychange', () => {
      if (!document.hidden) set();
    });
  };
  if (document.body) watch();
  else document.addEventListener('DOMContentLoaded', watch);
})();
