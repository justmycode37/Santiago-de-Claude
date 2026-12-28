import { isRailLayout } from '../station-layout.ts';
import { loadRailLayout } from '../station-route.ts';
// data scripts, then the module
(() => {
  const key = new URLSearchParams(location.search).get('key') || 'zurich';
  const load = (src: string) =>
    new Promise((ok, fail) => {
      const s = Object.assign(document.createElement('script'), {
        src,
        onload: ok,
        onerror: () => fail(new Error('missing ' + src)),
      });
      document.head.appendChild(s);
    });
  window.SOLID_READY = isRailLayout(key)
    ? loadRailLayout(key).then(() => key)
    : Promise.all([load(`stations3d/${key}.js`), load(`stations3d/${key}.solid.js`)]).then(() => key);
})();
