// The page Explore: one large photo, a tile for each kind of outing, and a plain list behind each. P2 goes on from here.
import { nowMs } from '../now.ts';
import { LAYERS } from '../layers.ts';
import { showToast } from '../toast.ts';
import { fmtDist } from '../util.ts';
import { hereLately, userLngLat } from '../app/location.ts';
import { map } from '../app/map.ts';
import { h, kBtn } from '../app/sheet.ts';
import { showDestinationJourney, startHere } from '../app/trip-ends.ts';
import { icon } from '../shell/icons.ts';
import { showEvents } from '../shell/menu.ts';
import { onPage } from '../shell/pages.ts';
import { isWinter, nearestIdeas, type Idea } from './ideas.ts';
import { PHOTOS, type PhotoName } from './photos.ts';
type Kind = 'ski' | 'mtb' | 'hikes' | 'trips';
const NAME: Record<Kind, string> = { ski: 'Skiing', mtb: 'Mountain biking', hikes: 'Hiking', trips: 'Day trips' };
function photo(name: PhotoName, sizes: string, eager = false) {
  const p = PHOTOS[name], img = Object.assign(h('img'), { alt: '', width: p.width, height: p.height, decoding: 'async', loading: eager ? 'eager' : 'lazy' });
  const src = (ext: string) => p.widths.map((w) => `explore/${name}-${w}.${ext} ${w}w`).join(', ');
  Object.assign(img, { sizes, srcset: src('jpg'), src: `explore/${name}-${p.widths[0]}.jpg` });
  img.style.objectPosition = p.focus.map((f) => `${Math.round(f * 100)}%`).join(' ');
  const el = h('picture', null, Object.assign(h('source'), { type: 'image/avif', sizes, srcset: src('avif') }), img);
  el.style.background = p.tone;
  return el;
}
const lists = new Map<Kind, Promise<Idea[]>>();
async function fetchList(kind: Kind): Promise<Idea[]> {
  const r = await fetch(new URL(`explore/${kind}.json`, document.baseURI));
  if (!r.ok) throw new Error(`explore/${kind}.json: ${r.status}`);
  return r.json() as Promise<Idea[]>;
}
function load(kind: Kind) {
  const known = lists.get(kind) ?? fetchList(kind);
  lists.set(kind, known);
  known.catch(() => lists.delete(kind));
  return known;
}
export function start(host: HTMLElement) {
  const winter = isWinter(nowMs()), season: Kind = winter ? 'ski' : 'mtb', all = h('div', 'look-explore-in'), list = Object.assign(h('div', 'look-list'), { hidden: true });
  const layer = LAYERS.kind('explore-list', { within: ['page'], close: () => close(), reopen: ({ d }) => d as string in NAME && (void open(d as Kind), true) });
  let from: HTMLElement | null = null, asked = 0;
  function close() {
    asked++;
    list.hidden = true;
    all.hidden = false;
    from?.focus();
  }
  async function open(kind: Kind) {
    const mine = ++asked, back = kBtn('look-back', null, () => layer.close(), icon('back', 20), h('span', null, 'Explore')), rows = h('div', 'look-ideas', h('p', null, 'Loading…'));
    from = document.activeElement as HTMLElement | null;
    list.replaceChildren(back, h('h1', null, NAME[kind]), rows);
    list.hidden = false;
    all.hidden = true;
    host.scrollTop = 0;
    back.focus({ preventScroll: true });
    layer.open({ d: kind });
    try {
      const ideas = nearestIdeas(await load(kind), hereLately() ?? userLngLat ?? (map.getCenter().toArray() as LngLat), 60);
      if (mine === asked) rows.replaceChildren(...ideas.map(({ x: [name, sub, lat, lng], d }) => kBtn('look-card', null, () => (startHere(), void showDestinationJourney({ title: name, lngLat: [lng, lat] })),
        h('span', 'look-card-text', Object.assign(h('strong', null, name), { translate: false }), sub && Object.assign(h('small', null, sub), { translate: false })), h('small', 'far', fmtDist(d)))));
    } catch {
      if (mine !== asked) return;
      layer.close();
      showToast('The list could not be loaded. Check the connection and try again.');
    }
  }
  const tile = (name: PhotoName, text: string, run: () => void, cls = '') => kBtn('look-tile ' + cls, null, run, photo(name, '(min-width: 1000px) 25vw, (min-width: 700px) 50vw, 100vw'), h('span', null, text));
  const credits = Object.entries(PHOTOS).map(([, p]) => h('li', null, Object.assign(h('a', null, p.title), { href: p.source, target: '_blank', rel: 'noopener noreferrer', translate: false }), ' · ',
    Object.assign(h('span', null, p.author), { translate: false }), ' · ', Object.assign(h('a', null, p.licence), { href: p.licenceURL, target: '_blank', rel: 'noopener noreferrer', translate: false })));
  function draw() {
    all.replaceChildren(
      h('header', 'look-cover', photo(winter ? 'cover-winter' : 'cover-summer', '100vw', true), h('div', 'look-cover-soft'),
        h('div', 'look-cover-text', h('h1', null, 'Today'), h('p', null, 'The ideas near you are further down.'))),
      h('div', 'look-tiles', tile(season, NAME[season], () => void open(season), 'season'), tile('hikes', NAME.hikes, () => void open('hikes')), tile('events', 'Events', showEvents), tile('trips', NAME.trips, () => void open('trips'), 'last')),
      h('details', 'look-credits', h('summary', null, 'Photo credits'), h('ul', null, credits)));
  }
  host.append(all, list);
  const off = onPage((p) => { if (p === 'explore') (off(), draw()); });
}
