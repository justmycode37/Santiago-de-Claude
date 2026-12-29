// The map's credit in the new look (?look=13), as on the iPhone: it fades once the map was seen for five seconds, or at the first touch.
// It stays to be found in Settings, "Map sources & licences", with its links (docs/look-13.md).
import { firstView } from './overlays.ts';
import { map } from './map.ts';
import { h } from './sheet.ts';
const SEEN_MS = 5000,
  root = document.documentElement;
/** Whose data and software the map is made of. */
export const SOURCES: [name: string, use: string, url: string][] = [
  ['© swisstopo', 'Map, aerial photos, buildings, trees and terrain', 'https://www.swisstopo.admin.ch/en'],
  ['© OpenStreetMap contributors', 'Paths, places and stops', 'https://www.openstreetmap.org/copyright'],
  ['© Mapterhorn', 'Terrain in 3D, from swissALTI3D of swisstopo', 'https://mapterhorn.com/attribution'],
  ['MapLibre', 'Draws the map', 'https://maplibre.org'],
];
/** Whether the map is what is looked at now. */
export const mapIsSeen = (d: { page?: string; size?: string; busy?: string }, hidden: boolean) =>
  !hidden && (d.page === 'map' || d.busy != null || (d.size === 'desktop' && d.page !== 'explore'));
function fade() {
  let left = SEEN_MS,
    since = 0,
    timer = 0;
  const count = () => {
    clearTimeout(timer);
    if (since) left -= performance.now() - since;
    since = mapIsSeen(root.dataset, document.hidden) ? performance.now() : 0;
    if (since) timer = window.setTimeout(gone, Math.max(0, left));
  };
  const watch = new MutationObserver(count),
    box = map.getCanvasContainer(),
    touch = () => mapIsSeen(root.dataset, document.hidden) && gone();
  const gone = () => {
    clearTimeout(timer);
    watch.disconnect();
    document.removeEventListener('visibilitychange', count);
    for (const e of ['pointerdown', 'wheel', 'keydown']) box.removeEventListener(e, touch);
    root.setAttribute('data-credit-read', '');
  };
  watch.observe(root, { attributes: true, attributeFilter: ['data-page', 'data-size', 'data-busy'] });
  document.addEventListener('visibilitychange', count);
  for (const e of ['pointerdown', 'wheel', 'keydown']) box.addEventListener(e, touch, { passive: true });
  count();
}
function inSettings() {
  const before = document.getElementById('settingsReset')?.closest('.set-group'),
    head = Object.assign(h('h2', 'set-head', 'Map sources & licences'), { id: 'mapSourcesHead' });
  if (!before) return;
  const group = h(
    'div',
    'set-group',
    ...SOURCES.map(([name, use, url]) => {
      const a = Object.assign(
        h(
          'a',
          'set-row',
          h('span', 'set-text', Object.assign(h('b', null, name), { translate: false }), h('small', null, use)),
        ),
        { href: url, target: '_blank', rel: 'noopener noreferrer' },
      );
      return a;
    }),
  );
  group.setAttribute('role', 'group');
  group.setAttribute('aria-labelledby', head.id);
  before.before(head, group);
}
export function start() {
  inSettings();
  void firstView.then(fade);
}
