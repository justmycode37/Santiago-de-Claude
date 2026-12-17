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
  (document.body || document.head || root).append(probe);
  set();
  const watch = () => {
    document.body.append(probe);
    set();
    if (typeof ResizeObserver === 'function') new ResizeObserver(set).observe(probe);
    else addEventListener('resize', set);
    document.addEventListener('visibilitychange', () => { if (!document.hidden) set(); });
  };
  if (document.body) watch(); else document.addEventListener('DOMContentLoaded', watch);
})();
