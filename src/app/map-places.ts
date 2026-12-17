// Tiled local map-places loader, feature cache, and place detail popup.
import { map } from './map.ts';
import { showToast } from '../toast.ts';
import { showDestinationJourney } from './trip-ends.ts';
import { platformPopup } from './platforms.ts';
import { mk } from '../dom.ts';
import { popup } from './state.ts';
import { SLOTS } from '../extensions/slots.ts';
import { MAP_LAYERS, type MapColorName, type MapGroupKey } from '../map-layers.ts';
import { boxAround } from '../geo.ts';
import { rowsOfTile, tileFileName } from '../map-places-file.ts';

export interface PlaceDotProps { i: number; g: MapGroupKey; gl: string; c: MapColorName; o: number; n?: string }
export type Box = [number, number, number, number];

export let PLACES: MapPlaces | null = null;
export const PLACES_NEAR_KM = 2;
export const GROUP_BY_KEY = Object.fromEntries(MAP_LAYERS.GROUPS.map((g) => [g.key, g]));

const GROUP_ORDER = Object.fromEntries(MAP_LAYERS.GROUPS.map((g, i) => [g.key, i]));
const PREFETCH_AFTER = 2000;
const WHEELCHAIR = { yes: 'Wheelchair accessible', limited: 'Partly wheelchair accessible', no: 'Not wheelchair accessible' };
const ACCESS = {
  customers: 'Customers only', private: 'Private', permit: 'Permit needed', key: 'Key needed',
  permissive: 'Open to the public', wheelchair: 'Wheelchair users only', unsure: 'May be closed or locked',
};

let TILES: MapPlaceTile[] = [];
let VERSION = '';
let indexLoading: Promise<boolean> | null = null;
let failedToast = 0;
let updatedToast = false;
const tileRows = new Map<string, [number, number]>();
const tileLoading = new Map<string, Promise<boolean>>();
const tileFeatures = new Map<string, GeoJSON.Feature<GeoJSON.Point, PlaceDotProps>[]>();

const boxAroundKm = (ll: LngLat, km: number): Box => boxAround(ll, km * 1000);

function loadIndex(): Promise<boolean> {
  indexLoading ||= fetch('map-places/index.json', { cache: 'no-cache' }).then((res) => {
    if (!res.ok) throw new Error(`HTTP ${res.status}`);
    return res.json() as Promise<MapPlacesIndex>;
  }).then((index) => {
    PLACES = { generated: index.generated, sources: index.sources, cats: index.cats, items: [] };
    TILES = index.tiles;
    VERSION = index.version;
    return true;
  }, () => {
    indexLoading = null;
    showToast('Places could not be loaded.');
    return false;
  });
  return indexLoading;
}

function loadTile(key: string): Promise<boolean> {
  if (tileRows.has(key)) return Promise.resolve(true);
  let loading = tileLoading.get(key);
  if (!loading) {
    loading = fetch(`map-places/${tileFileName(key)}`, { cache: 'no-cache' }).then(async (res) => {
      if (res.status === 404) return 'updated';
      if (!res.ok) throw new Error(`HTTP ${res.status}`);
      const file = await res.json() as MapPlaceTileFile;
      const rows = file.v === VERSION ? rowsOfTile(file) : null;
      if (!rows) return 'updated';
      const items = PLACES!.items;
      const first = items.length;
      for (const r of rows) items.push(r);
      tileRows.set(key, [first, items.length]);
      return 'loaded';
    }).catch(() => 'failed').then((got) => {
      if (got === 'updated' && !updatedToast) { updatedToast = true; showToast('Places have been updated: reload the page to see them.'); }
      if (got === 'failed' && Date.now() - failedToast > 30000) { failedToast = Date.now(); showToast('Some places could not be loaded.'); }
      return got === 'loaded';
    }).finally(() => tileLoading.delete(key));
    tileLoading.set(key, loading);
  }
  return loading;
}

export async function loadBox(box: Box): Promise<string[]> {
  if (!await loadIndex()) return [];
  const cx = (box[0] + box[2]) / 2;
  const cy = (box[1] + box[3]) / 2;
  const away = (t: MapPlaceTile) => Math.hypot(Math.max(t[1] - cx, 0, cx - t[3]), Math.max(t[2] - cy, 0, cy - t[4]));
  const keys = TILES.filter((t) => t[1] < box[2] && t[3] > box[0] && t[2] < box[3] && t[4] > box[1])
    .sort((a, b) => away(a) - away(b))
    .map((t) => t[0]);
  await Promise.all(keys.map(loadTile));
  return keys;
}

export async function ensurePlacesNear(ll: LngLat, km: number): Promise<boolean> {
  await loadBox(boxAroundKm(ll, km));
  return !!PLACES;
}

export async function loadPlaces(area?: Box): Promise<boolean> {
  const c = map.getCenter().toArray() as LngLat;
  const near = boxAroundKm(c, area ? 30 : 15);
  const b = map.getBounds();
  const a: Box = area || [b.getWest(), b.getSouth(), b.getEast(), b.getNorth()];
  const view: Box = [Math.max(a[0], near[0]), Math.max(a[1], near[1]), Math.min(a[2], near[2]), Math.min(a[3], near[3])];
  await Promise.all([area ? null : loadBox(boxAroundKm(c, PLACES_NEAR_KM)), loadBox(view), loadBox(boxAroundKm(c, 10))]);
  return !!PLACES;
}

export function prefetchPlaces(): void {
  const net = (navigator as Navigator & { connection?: { saveData?: boolean; effectiveType?: string } }).connection;
  if (net && (net.saveData || /^(slow-2g|2g|3g)$/.test(net.effectiveType || ''))) { void loadIndex(); return; }
  const whenIdle = (f: () => void) => (typeof requestIdleCallback === 'function' ? requestIdleCallback(f, { timeout: 5000 }) : setTimeout(f, 0));
  setTimeout(() => whenIdle(() => {
    if (map.loaded()) void loadPlaces();
    else map.once('idle', () => { void loadPlaces(); });
  }), PREFETCH_AFTER);
}

export const tileLoaded = (key: string): boolean => tileRows.has(key);

export function featuresOf(key: string): GeoJSON.Feature<GeoJSON.Point, PlaceDotProps>[] {
  let features = tileFeatures.get(key);
  if (features) return features;
  const [first, end] = tileRows.get(key)!;
  features = [];
  for (let i = first; i < end; i++) {
    const [lon, lat, ci, name] = PLACES!.items[i];
    const [g, gl, rank] = PLACES!.cats[ci];
    const properties: PlaceDotProps = { i, g, gl, c: GROUP_BY_KEY[g].color, o: rank * 100 + GROUP_ORDER[g] * 2 + (name ? 0 : 1) };
    if (name) properties.n = name;
    features.push({ type: 'Feature', geometry: { type: 'Point', coordinates: [lon, lat] }, properties });
  }
  tileFeatures.set(key, features);
  return features;
}

SLOTS.onChange('place.actions', () => {
  if (popup.place && platformPopup.isOpen()) { popup.req++; popup.place = null; platformPopup.remove(); }
});

export function openPlace(i: number) {
  const row = PLACES?.items[i];
  if (!row) return;
  popup.req++;
  const [lon, lat, ci, name, x = {}] = row;
  const [g, glyph, , label] = PLACES!.cats[ci];
  const group = GROUP_BY_KEY[g];
  popup.place = g;

  const dot = mk('span', 'pl-dot');
  dot.style.setProperty('--c', `var(--${group.color})`);
  if (group.color === 'sun') dot.style.setProperty('--f', '#344D77');
  dot.innerHTML = `<svg viewBox="0 0 24 24" aria-hidden="true"><path d="${MAP_LAYERS.GLYPHS[glyph]}"/></svg>`;
  const title = mk('div', 'pf-name');
  title.append(mk('b', null, name || label));
  if (name) title.append(mk('small', null, label));
  const head = mk('div', 'pf-head');
  head.append(dot, title);
  const body = mk('div', 'pl-body');
  body.append(head);

  const tags: string[] = [];
  if (x.f === 'no') tags.push('Free');
  if (x.f === 'yes') tags.push(x.pr ? `Fee ${x.pr}` : 'Fee');
  if (x.f === 'mixed') tags.push('Partly free');
  if (x.w || (x.tw && x.tw !== 'yes')) tags.push(WHEELCHAIR[x.w || x.tw!]);
  if (x.tw === 'yes') tags.push('Wheelchair toilet');
  if (x.tw === 'no' && x.w && x.w !== 'no') tags.push('No wheelchair toilet');
  if (x.e) tags.push('Eurokey');
  if (x.c) tags.push('Baby changing');
  if (x.k && ACCESS[x.k]) tags.push(ACCESS[x.k]);
  if (tags.length) {
    const t = mk('div', 'pl-tags');
    t.append(...tags.map((s) => mk('span', null, s)));
    body.append(t);
  }

  const rows = mk('ul', 'pl-rows');
  const addRow = (what: string, content: Node) => {
    const li = mk('li');
    li.append(mk('small', null, what), content);
    rows.append(li);
  };
  const link = (href: string, text: string) => {
    const a = mk('a', null, text);
    a.href = href;
    if (/^https?:/.test(href)) { a.target = '_blank'; a.rel = 'noopener noreferrer'; }
    return a;
  };
  if (x.a) addRow('Address', document.createTextNode(x.a));
  if (x.h) addRow(x.h === '24/7' ? 'Open' : 'Opening hours', document.createTextNode(x.h === '24/7' ? 'Day and night' : x.h));
  if (x.ft || (x.f === 'mixed' && x.pr)) addRow('Fee', document.createTextNode(x.ft || `${x.pr} for some of the toilets`));
  if (x.l) addRow('Floor', document.createTextNode(x.l));
  if (x.d) addRow('About', document.createTextNode(x.d));
  if (x.o) addRow('Run by', document.createTextNode(x.o));
  if (x.p) addRow('Phone', link('tel:' + x.p.replace(/[^\d+]/g, ''), x.p));
  if (x.u) {
    let host = x.u;
    try { host = new URL(x.u).hostname.replace(/^www\./, ''); } catch { /* show raw URL */ }
    addRow('Website', link(x.u, host));
  }
  if (rows.children.length) body.append(rows);

  const go = mk('button', 'pl-go', 'Directions');
  go.type = 'button';
  go.addEventListener('click', () => {
    popup.place = null;
    platformPopup.remove();
    showDestinationJourney({ title: name || label, lngLat: [lon, lat] });
  });
  const more = SLOTS.render('place.actions', (fn) => fn({ title: name || label, lngLat: [lon, lat], where: 'popup' }));
  body.append(go, ...more, mk('p', 'pl-src', 'Source: ' + PLACES!.sources[x.s || 0]));
  platformPopup.setLngLat([lon, lat]).setDOMContent(body).addTo(map);
}
