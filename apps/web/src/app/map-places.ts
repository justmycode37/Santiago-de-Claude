import { map } from './map.ts';
import { publicMap } from './search-map.ts';
import { publicPoint } from '../public-points.ts';
import { reloadAction, showToast } from '../toast.ts';
import { showDestinationJourney } from './trip-ends.ts';
import { platformPopup } from './platforms.ts';
import { mk } from '../dom.ts';
import { popup } from './state.ts';
import { SLOTS } from '../extensions/slots.ts';
import { MAP_LAYERS, type MapColorName, type MapGroupKey } from '../map-layers.ts';
import { boxAround } from '../geo.ts';
import { openState, todayLine, weekLines } from '../opening-hours.ts';
import { firstValue, rowsOfTile, telHref, tileFileName } from '../places.ts';

export interface PlaceDotProps {
  i: number;
  g: MapGroupKey;
  gl: string;
  c: MapColorName;
  o: number;
  n?: string;
}
export type Box = [number, number, number, number];
export let PLACES: MapPlaces | null = null;
export const PLACES_NEAR_KM = 2,
  GROUP_BY_KEY = Object.fromEntries(MAP_LAYERS.GROUPS.map((g) => [g.key, g]));
const GROUP_ORDER = Object.fromEntries(MAP_LAYERS.GROUPS.map((g, i) => [g.key, i]));
const WHEELCHAIR = {
  yes: 'Wheelchair accessible',
  limited: 'Partly wheelchair accessible',
  no: 'Not wheelchair accessible',
};
const ACCESS = {
  customers: 'Customers only',
  private: 'Private',
  permit: 'Permit needed',
  key: 'Key needed',
  permissive: 'Open to the public',
  wheelchair: 'Wheelchair users only',
  unsure: 'May be closed or locked',
};
let TILES: MapPlaceTile[] = [],
  VERSION = '',
  indexLoading: Promise<boolean> | null = null,
  failedToast = 0,
  updatedToast = false;
const tileRows = new Map<string, [number, number]>(),
  tileLoading = new Map<string, Promise<boolean>>();
const tileFeatures = new Map<string, GeoJSON.Feature<GeoJSON.Point, PlaceDotProps>[]>();
const boxKm = (ll: LngLat, km: number): Box => boxAround(ll, km * 1000);
function appendEl<K extends keyof HTMLElementTagNameMap>(tag: K, cls: string | null, ...kids: (Node | string)[]) {
  const n = mk(tag, cls);
  n.append(...kids);
  return n;
}
function hoursRow(value: string): HTMLElement | null {
  const week = weekLines(value),
    open = openState(value),
    today = todayLine(week);
  return week.length
    ? appendEl(
        'li',
        null,
        appendEl(
          'details',
          'pl-hours',
          appendEl('summary', null, mk('small', null, 'Opening hours'), ...(open ? [mk('span', null, open.text)] : [])),
          appendEl('ul', null, ...week.map((line, i) => mk('li', i === today ? 'today' : null, line))),
        ),
      )
    : null;
}
const loadIndex = (): Promise<boolean> =>
  (indexLoading ||= fetch('map-places/index.json', { cache: 'no-cache' })
    .then((r) => (r.ok ? (r.json() as Promise<MapPlacesIndex>) : Promise.reject(new Error(`HTTP ${r.status}`))))
    .then(
      ({ generated, sources, cats, tiles, version }) =>
        !!(PLACES = { generated, sources, cats, items: [] }) && !!([TILES, VERSION] = [tiles, version]),
      () => {
        indexLoading = null;
        showToast('Places could not be loaded.');
        return false;
      },
    ));
function loadTile(key: string): Promise<boolean> {
  if (tileRows.has(key)) return Promise.resolve(true);
  return (
    tileLoading.get(key) ??
    tileLoading
      .set(
        key,
        fetch(`map-places/${tileFileName(key)}`, { cache: 'no-cache' })
          .then(async (res) => {
            if (res.status === 404) return 'updated';
            if (!res.ok) throw new Error(`HTTP ${res.status}`);
            const file = (await res.json()) as MapPlaceTileFile,
              rows = file.v === VERSION ? rowsOfTile(file) : null;
            if (!rows) return 'updated';
            const items = PLACES!.items,
              first = items.length;
            for (const r of rows) items.push(r);
            return tileRows.set(key, [first, items.length]) && 'loaded';
          })
          .catch(() => 'failed')
          .then((got) => {
            if (got === 'updated' && !updatedToast && (updatedToast = true))
              showToast('Places have been updated: reload the page to see them.', 8000, reloadAction());
            if (got === 'failed' && Date.now() - failedToast > 30000 && (failedToast = Date.now()))
              showToast('Some places could not be loaded.');
            return got === 'loaded';
          })
          .finally(() => tileLoading.delete(key)),
      )
      .get(key)!
  );
}
export async function loadBox(box: Box): Promise<string[]> {
  const mayLoad = publicMap();
  if (mayLoad && !(await loadIndex())) return [];
  const cx = (box[0] + box[2]) / 2,
    cy = (box[1] + box[3]) / 2,
    away = (t: MapPlaceTile) => Math.hypot(Math.max(t[1] - cx, 0, cx - t[3]), Math.max(t[2] - cy, 0, cy - t[4]));
  const keys = TILES.filter((t) => t[1] < box[2] && t[3] > box[0] && t[2] < box[3] && t[4] > box[1])
    .sort((a, b) => away(a) - away(b))
    .map((t) => t[0]);
  if (!mayLoad || !publicMap()) return keys.filter((key) => tileRows.has(key));
  return Promise.all(keys.map(loadTile)).then(() => keys);
}
export const ensurePlacesNear = (ll: LngLat, km: number): Promise<boolean> =>
  loadBox(boxKm(ll, km)).then(() => !!PLACES);
export function loadPlaces(area?: Box): Promise<boolean> {
  const c = map.getCenter().toArray() as LngLat,
    near = boxKm(c, area ? 30 : 15),
    b = map.getBounds();
  const a: Box = area || [b.getWest(), b.getSouth(), b.getEast(), b.getNorth()];
  const view: Box = [
    Math.max(a[0], near[0]),
    Math.max(a[1], near[1]),
    Math.min(a[2], near[2]),
    Math.min(a[3], near[3]),
  ];
  return Promise.all([area ? null : loadBox(boxKm(c, PLACES_NEAR_KM)), loadBox(view), loadBox(boxKm(c, 10))]).then(
    () => !!PLACES,
  );
}
export function prefetchPlaces(): void {
  const net = (navigator as Navigator & { connection?: { saveData?: boolean; effectiveType?: string } }).connection;
  if (net && (net.saveData || /^(slow-2g|2g|3g)$/.test(net.effectiveType || ''))) return void loadIndex();
  const whenIdle = (f: () => void) =>
    typeof requestIdleCallback === 'function' ? requestIdleCallback(f, { timeout: 5000 }) : setTimeout(f, 0);
  setTimeout(
    () => whenIdle(() => (map.loaded() ? void loadPlaces() : void map.once('idle', () => void loadPlaces()))),
    2000,
  );
}
export const tileLoaded = (key: string): boolean => tileRows.has(key);
export function featuresOf(key: string): GeoJSON.Feature<GeoJSON.Point, PlaceDotProps>[] {
  return (
    tileFeatures.get(key) ??
    tileFeatures
      .set(
        key,
        Array.from({ length: tileRows.get(key)![1] - tileRows.get(key)![0] }, (_, k) => {
          const i = tileRows.get(key)![0] + k,
            [lon, lat, ci, name] = PLACES!.items[i],
            [g, gl, rank] = PLACES!.cats[ci];
          const properties: PlaceDotProps = {
            i,
            g,
            gl,
            c: GROUP_BY_KEY[g].color,
            o: rank * 100 + GROUP_ORDER[g] * 2 + (name ? 0 : 1),
            ...(name ? { n: name } : {}),
          };
          return { type: 'Feature', geometry: { type: 'Point', coordinates: [lon, lat] }, properties };
        }),
      )
      .get(key)!
  );
}
SLOTS.onChange(
  'place.actions',
  () =>
    popup.place &&
    platformPopup.isOpen() &&
    ([popup.req, popup.place] = [popup.req + 1, null]) &&
    platformPopup.remove(),
);
export function openPlace(i: number) {
  const row = PLACES?.items[i];
  if (!row) return;
  const [lon, lat, ci, name, x = {}] = row,
    [g, glyph, , label] = PLACES!.cats[ci],
    group = GROUP_BY_KEY[g],
    dest = { title: name || label, lngLat: publicPoint([lon, lat]) };
  [popup.req, popup.place] = [popup.req + 1, g];
  const dot = Object.assign(mk('span', 'pl-dot'), {
    innerHTML: `<svg viewBox="0 0 24 24" aria-hidden="true"><path d="${MAP_LAYERS.GLYPHS[glyph]}"/></svg>`,
  });
  dot.style.setProperty('--c', `var(--${group.color})`);
  if (group.color === 'sun') dot.style.setProperty('--f', '#344D77');
  const body = appendEl(
    'div',
    'pl-body',
    appendEl(
      'div',
      'pf-head',
      dot,
      appendEl('div', 'pf-name', mk('b', null, name || label), ...(name ? [mk('small', null, label)] : [])),
    ),
  );
  const tags = [
    x.f === 'no' && 'Free',
    x.f === 'yes' && (x.pr ? `Fee ${x.pr}` : 'Fee'),
    x.f === 'mixed' && 'Partly free',
    (x.w || (x.tw && x.tw !== 'yes')) && WHEELCHAIR[x.w || x.tw!],
    x.tw === 'yes' && 'Wheelchair toilet',
    x.tw === 'no' && x.w && x.w !== 'no' && 'No wheelchair toilet',
    x.e && 'Eurokey',
    x.c && 'Baby changing',
    x.k && ACCESS[x.k],
  ].filter(Boolean) as string[];
  if (tags.length) body.append(appendEl('div', 'pl-tags', ...tags.map((s) => mk('span', null, s))));
  const link = (href: string, text: string) =>
    Object.assign(mk('a', null, text), {
      href,
      ...(/^https?:/.test(href) ? { target: '_blank', rel: 'noopener noreferrer' } : {}),
    });
  const hostOf = (u: string) => {
    try {
      return new URL(u).hostname.replace(/^www\./, '');
    } catch {
      return u;
    }
  };
  const rows = (
    [
      ['Address', x.a],
      ['Open' + (x.h === '24/7' ? '' : 'ing hours'), x.h && (x.h === '24/7' ? 'Day and night' : x.h)],
      ['Fee', x.ft || (x.f === 'mixed' && x.pr ? `${x.pr} for some of the toilets` : '')],
      ['Floor', x.l],
      ['About', x.d],
      ['Run by', x.o],
      ['Phone', x.p && telHref(x.p) && link(telHref(x.p), firstValue(x.p))],
      ['Website', x.u && link(x.u, hostOf(x.u))],
    ] as [string, Node | string | false | undefined][]
  )
    .filter(([, v]) => v)
    .map(
      ([w, v]) =>
        (w === 'Opening hours' && hoursRow(x.h!)) || appendEl('li', null, mk('small', null, w), v as Node | string),
    );
  if (rows.length) body.append(appendEl('ul', 'pl-rows', ...rows));
  const go = Object.assign(mk('button', 'pl-go', 'Directions'), { type: 'button' });
  go.addEventListener('click', () => {
    popup.place = null;
    platformPopup.remove();
    showDestinationJourney(dest);
  });
  body.append(
    go,
    ...SLOTS.render('place.actions', (fn) => fn({ ...dest, where: 'popup' })),
    mk('p', 'pl-src', 'Source: ' + PLACES!.sources[x.s || 0]),
  );
  platformPopup.setLngLat([lon, lat]).setDOMContent(body).addTo(map);
}
