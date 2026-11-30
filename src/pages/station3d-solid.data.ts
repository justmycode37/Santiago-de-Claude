import { isRailLayout, loadRailLayout } from '../station-layout.ts';
// data scripts, then the module
(function () {
  const q = new URLSearchParams(location.search);
  const key = q.get('key') || 'zurich';
  const load = (src: string) => new Promise((ok, fail) => { const s = document.createElement('script'); s.src = src; s.onload = ok; s.onerror = () => fail(new Error('missing ' + src)); document.head.appendChild(s); });
  window.SOLID_READY = isRailLayout(key) ? loadRailLayout(key).then(() => key) : Promise.all([load('stations3d/' + key + '.js'), load('stations3d/' + key + '.solid.js')]).then(() => key);
})();
