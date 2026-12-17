// Builds map-places/ (index.json + columnar quad-tree tiles) from Bern + CH data/*.json & data/ch/*.
// Usage: node tools/build-map-places.mts
import { mkdirSync, rmSync, writeFileSync } from 'node:fs';
import { gzipSync } from 'node:zlib';
import { createHash } from 'node:crypto';
import { fileURLToPath } from 'node:url';
import { MAP_LAYERS, type MapGroupKey, type PlaceClass } from '../src/map-layers.ts';
import { tileFile, tileFileName } from '../src/map-places-file.ts';
import { groupBy, readJson, spatialGrid, type LatLon } from './lib.mts';

type R = Record<string, any>;
type PlaceDetails = { [K in keyof MapPlaceDetails]: MapPlaceDetails[K] | null };
type PlaceAccess = NonNullable<MapPlaceDetails['k']>;
interface Place extends LatLon { id: string; src: number; kind: string; cat: PlaceClass; name: string | null; x: PlaceDetails }

const read = <T,>(f: string) => readJson<T>(fileURLToPath(new URL(`../${f}`, import.meta.url)));
const { classify, GROUPS, GLYPHS } = MAP_LAYERS;
const amenities = read<{ generated: string; items: R[] }>('data/amenities.json');
const places = read<{ generated: string; items: R[] }>('data/places.json');
const official = read<{ generated: string; items: R[] }>('data/official-places.json');
const toilets = read<{ generated: string; items: R[] }>('data/ch/toilets-ch.json');
const bernToilets = read<{ generated: string; items: { id: string; notes: string | null }[] }>('data/toilets.json');
const osmCh = read<{ generated: string; categories: Record<string, R[]> }>('data/ch/osm-amenities.json.gz');
const placesCh = read<{ generated: string; groups: Record<string, { items: R[] }> }>('data/ch/osm-places.json.gz');
const officialCh = read<{ generated: string; items: R[] }>('data/ch/official-ch.json');

const SOURCES = ['OpenStreetMap', 'Stadt Bern', 'Kanton Bern', 'SBB', 'Velospot'];
const OFFICIAL_CH_KINDS = new Set('drinking_water aed ticket_machine waiting_room wifi pharmacy post_office library'.split(' '));
const OFFICIAL_CH_SOURCES: Record<string, string> = {
  zh: 'Stadt Zürich', bs: 'Kanton Basel-Stadt', ge: 'Canton de Genève', lu: 'Stadt Luzern', sg: 'Stadt St.Gallen',
  zg: 'Stadt Zug', biel: 'Stadt Biel', kantonbern: 'Kanton Bern', bl: 'Kanton Basel-Landschaft', sbb: 'SBB',
};
const OFFICIAL_NEAR_M: Record<string, number> = { pharmacy: 75, post_office: 75, library: 75 };
const TOILET_SOURCES: Record<string, string> = {
  osm: 'OpenStreetMap', 'osm-place': 'OpenStreetMap', nette: 'Stadt Bern',
  atlas: 'opentransportdata.swiss', 'atlas.toilet': 'opentransportdata.swiss',
  'zh.zueriwc': 'Stadt Zürich', 'bs.wc': 'Kanton Basel-Stadt', 'ge.wc': 'Ville de Genève',
  'lu.wc': 'Stadt Luzern', 'sg.wc': 'Stadt St.Gallen', 'zg.stadtmobiliar': 'Stadt Zug',
};
const SAME: Record<string, string> = {
  bike_share: 'bicycle_rental', sports: 'sports_centre', doctor: 'doctors', charging_station: 'ev_charging',
};
const GENERIC_NAME = /^(Aufmerksamkeitsfeld|akustisches Uebergangssignal.*|Billetautomat .*|Billetentwerter .*)$/i;
const sourceId = (label: string) => (SOURCES.includes(label) ? SOURCES.indexOf(label) : SOURCES.push(label) - 1);
const sourceIndex = (k: string) =>
  k.startsWith('stadtbern') ? 1 : k.startsWith('kantonbern') ? 2 : k.startsWith('sbb') ? 3 : k === 'velospot' ? 4 : 0;

function clip(s: string | null | undefined, n = 180) {
  if (s == null) return null;
  const t = String(s).replace(/\s+/g, ' ').trim();
  return !t ? null : t.length > n ? t.slice(0, n - 1).trimEnd() + '…' : t;
}
const yesNo = (v: string | null | undefined) =>
  v == null ? null : /^(yes|designated|only|ja)\b/i.test(v) ? 'yes'
    : /^(no|nein)\b/i.test(v) ? 'no' : /^limited\b/i.test(v) ? 'limited' : null;
const fee = (v: string | null | undefined) =>
  v == null ? null : /^no$/i.test(v) ? 'no' : /^yes$/i.test(v) || /\d/.test(v) ? 'yes' : null;
function url(v: string | null | undefined) {
  const s = clip(v, 300), u = s && (/^https?:\/\//i.test(s) ? s : /^www\./i.test(s) ? 'https://' + s : null);
  return u ? u.split(/[\s;]/)[0] : null;
}
const fold = (t: string) => String(t).toLowerCase().normalize('NFD').replace(/[\u0300-\u036f]/g, '').replace(/[^a-z0-9]+/g, ' ').trim();
const metres = (a: LatLon, b: LatLon) =>
  Math.hypot((a.lon - b.lon) * 111320 * Math.cos((a.lat * Math.PI) / 180), (a.lat - b.lat) * 110540);
const addressOf = (i: R) => clip(
  i.address || [[i.street, i.housenumber].filter(Boolean).join(' '), [i.postcode, i.city].filter(Boolean).join(' ')].filter(Boolean).join(', '),
  120,
);

const fromOsm = (i: R, placeGroup?: string): Place => ({
  id: i.id, lon: i.lon, lat: i.lat, src: 0, kind: SAME[i.category] || i.category,
  cat: classify(i.category, placeGroup), name: clip(i.name, 90),
  x: {
    a: addressOf(i), h: clip(i.opening_hours, 120), w: yesNo(i.wheelchair), f: fee(i.fee), p: clip(i.phone, 40),
    u: url(i.website), l: clip(i.level, 12), d: clip(i.description),
    k: i.access && /^(customers|private|permissive|permit)$/.test(i.access) ? (i.access as PlaceAccess) : null,
    c: yesNo(i.changing_table) === 'yes' ? 1 : null, tw: yesNo(i.toilets_wheelchair),
  },
});

const NETTE_NOTE = /^nette toilette\b/i, NETTE_NAME = /^nette toilette( im restaurant)?$/i, FEE_NOTE = /^fee \([^)]*\):\s*/;
const DROP_NOTES = [NETTE_NOTE, /^position is the station centre\b/i, FEE_NOTE, /^(OSM|atlas) (says\b|[\w:]+=)/, /^\S+ *@ *customers$/i];
const LOCKED_NOTE = new RegExp(
  'nicht öffentlich|non ouverte au public|schl[üu]s+el|clé à disposition'
    + '|vorübergehend geschlossen|momentan (wegen .* )?(ab)?geschlossen|ist geschlossen|abgeschlossen',
  'i',
);
const TOILET_ACCESS: Record<string, PlaceAccess> = {
  customers: 'customers', guests: 'customers', permissive: 'permissive',
  permit: 'permit', key: 'key', centralkey: 'key', wheelchair: 'wheelchair',
};

function fromToilet(t: R, extraNotes: string[] = []): Place | null {
  const keys = [...new Set((t.sources as string[]).map((s) => s.split(/[:/]/)[0]).filter((k) => TOILET_SOURCES[k]))];
  const offKind = keys.some((k) => /^(zh|bs|ge|lu|sg|zg)\./.test(k)) ? 'city' : keys.some((k) => /^atlas/.test(k)) ? 'station' : null;
  const shut = /^(private|no|military|employees)$/.test(t.access || '');
  if (shut && !offKind) return null;
  const notes = String(t.notes || '').split(/;\s+/).filter(Boolean);
  for (const n of extraNotes) if (!notes.some((m) => m.toLowerCase() === n.toLowerCase())) notes.push(n);
  const nette = keys.includes('nette') || notes.some((n) => NETTE_NOTE.test(n)) || NETTE_NOTE.test(t.name || '');
  const about = notes.filter((n) => !DROP_NOTES.some((re) => re.test(n)));
  const locked = about.some((n) => LOCKED_NOTE.test(n) && !/euro-?\s?key|eurokey|euroschlüssel|chiave europea/i.test(n));
  const access: PlaceAccess | null = nette || offKind === 'city' ? null : shut ? 'unsure'
    : TOILET_ACCESS[t.access] || (t.wheelchair === 'only' || t.toilets_wheelchair === 'only' ? 'wheelchair' : null)
    || (locked ? 'unsure' : null);
  if (nette) about.unshift('Anyone may use this toilet without buying anything while the business is open.');
  if (/^atlas/.test(keys[0])) about.push('Shown at the middle of the station, the exact spot is not recorded.');
  const fees = notes.filter((n) => FEE_NOTE.test(n)).map((n) => n.replace(FEE_NOTE, '').replace(/\.+$/, '.'));
  if (!nette && /\bOSM (fee:conditional|charge)=.*customers/i.test(t.notes || '')) fees.push('Free for customers.');
  const town = [t.postcode, t.city].filter(Boolean).join(' ');
  const street = t.city && (t.address || '').endsWith(`, ${t.city}`) ? t.address.slice(0, -t.city.length - 2) : (t.address || '');
  const address = !town || (t.postcode && street.includes(t.postcode)) ? street : [street, town].filter(Boolean).join(', ');
  const name = nette && (!t.name || NETTE_NAME.test(t.name)) ? t.operator || t.name : t.name;
  return {
    id: t.id, lon: t.lon, lat: t.lat, src: sourceId([...new Set(keys.map((k) => TOILET_SOURCES[k]))].join(', ')), kind: 'toilets',
    cat: classify(nette ? 'toilets_nette' : access === 'customers' ? 'toilets_customers' : 'toilets'), name: clip(name, 90),
    x: {
      a: clip(address, 120), h: clip(/^24 ?h$/i.test(t.opening_hours || '') ? '24/7' : t.opening_hours, 120), w: yesNo(t.wheelchair),
      f: nette || t.paid === 'free' ? 'no' : t.paid === 'paid' ? 'yes' : t.paid === 'mixed' ? 'mixed' : null,
      pr: nette || t.paid === 'free' ? null : clip(t.price, 12), ft: clip(fees.join(' '), 300), l: clip(t.level, 12),
      d: clip(about.join(' · '), 400), k: access, c: /^(yes|room)$/.test(t.changing_table || '') ? 1 : null,
      tw: yesNo(t.toilets_wheelchair), e: yesNo(t.eurokey) === 'yes' ? 1 : null,
      o: t.operator && fold(t.operator) !== fold(name || '') ? clip(t.operator, 60) : null,
    },
  };
}

function fromOfficial(i: R, ch = false): Place {
  const acc = ch ? i.wheelchair : i.wheelchair_or_accessibility;
  const note = !ch && acc && /;/.test(acc) ? acc.split(';').slice(1).join(';').trim() : null;
  const town = ch ? [i.postcode, i.city].filter(Boolean).join(' ') : '';
  const hasZip = i.address && i.postcode && i.address.includes(i.postcode);
  const address = ch ? [i.address, hasZip ? '' : town].filter(Boolean).join(', ') || null : i.address;
  return {
    id: i.id, lon: i.lon, lat: i.lat,
    src: ch ? sourceId(OFFICIAL_CH_SOURCES[i.source.split('.')[0]] || i.source) : sourceIndex(i.source),
    kind: SAME[i.category] || i.category, cat: classify(i.category),
    name: GENERIC_NAME.test(i.name || '') ? null : clip(i.name, 90),
    x: {
      a: clip(address, 120), h: clip(i.opening_hours, 120), w: yesNo(acc), p: clip(i.phone, 40), u: url(i.website),
      d: clip(ch ? null : [i.description !== i.name ? i.description : null, note].filter(Boolean).join(' · ')),
    },
  };
}

const byId = new Map<string, Place>(), osmToilets = new Map<string, R>();
function merge(into: Place, from: Place) {
  for (const k in from.x) if ((into.x as R)[k] == null && (from.x as R)[k] != null) (into.x as R)[k] = (from.x as R)[k];
  if (!into.name) into.name = from.name;
}
function add(p: Place) {
  const had = byId.get(p.id);
  if (had) merge(had, p);
  else byId.set(p.id, p);
}

for (const i of amenities.items) {
  if (i.category === 'toilets') osmToilets.set(i.id, i);
  else byId.set(i.id, fromOsm(i));
}
for (const i of places.items) add(fromOsm(i, i.group));
let chAmenities = 0, chPlaces = 0, mergedTwins = 0, toiletsHidden = 0, mergedOfficial = 0, officialChKept = 0;
for (const [category, list] of Object.entries(osmCh.categories).sort(([a], [b]) => (a < b ? -1 : 1))) {
  if (category === 'toilets' || category === 'toilets_on_site') continue;
  for (const i of list) {
    const town = [i.postcode, i.city].filter(Boolean).join(' ');
    add(fromOsm({ ...i, category, address: [i.address, town].filter(Boolean).join(', ') || null }));
    chAmenities++;
  }
}
for (const g of Object.keys(placesCh.groups).sort()) {
  for (const i of placesCh.groups[g].items) {
    if (i.category === 'toilets') continue;
    add(fromOsm(i, i.group));
    if (i.group) chPlaces++;
    else chAmenities++;
  }
}

const items: Place[] = [], byName = new Map<string, Place[]>();
for (const it of byId.values()) {
  if (it.name) {
    const key = it.kind + '|' + fold(it.name), list = byName.get(key) ?? byName.set(key, []).get(key)!;
    const twin = list.find((o) => metres(o, it) <= 60);
    if (twin) {
      merge(twin, it);
      mergedTwins++;
      continue;
    }
    list.push(it);
  }
  items.push(it);
}

const bernNotes = new Map(
  bernToilets.items.map((t) => [t.id.replace(/^atlas\//, 'atlas.toilet/'), (t.notes || '').split(/;\s+/).filter(Boolean)]),
);
for (const i of osmCh.categories.toilets) if (!osmToilets.has(i.id)) osmToilets.set(i.id, i);
const toiletIds = new Set<string>();
for (const t of toilets.items) {
  toiletIds.add(t.id);
  const it = fromToilet(t, bernNotes.get(t.id));
  if (!it) {
    toiletsHidden++;
    continue;
  }
  const osm = osmToilets.get(t.id);
  if (osm) {
    const o = fromOsm(osm);
    for (const k of ['p', 'u'] as const) if (it.x[k] == null) it.x[k] = o.x[k];
  }
  items.push(it);
}
const lost = [...bernNotes.keys()].filter((id) => !toiletIds.has(id));
if (lost.length) throw new Error(`data/toilets.json has toilets that data/ch/toilets-ch.json lacks: ${lost.join(', ')}`);

const grid = spatialGrid(items, 0.0005, (p) => [p.lon, p.lat]);
function mergeOfficial(o: Place, m: number, any: boolean) {
  const twin = grid.query(o.lon, o.lat, Math.ceil(m / 40)).find((it) => (any || it.src === 0) && it.kind === o.kind && metres(it, o) <= m);
  if (twin) {
    merge(twin, o);
    mergedOfficial++;
    return false;
  }
  items.push(o);
  grid.add(o);
  return true;
}
for (const i of official.items) if (i.lat != null && i.lon != null) mergeOfficial(fromOfficial(i), 25, false);
for (const i of officialCh.items) {
  if (!OFFICIAL_CH_KINDS.has(i.category) || i.lat == null || i.lon == null) continue;
  const o = fromOfficial(i, true);
  if (mergeOfficial(o, OFFICIAL_NEAR_M[o.kind] || 25, true)) officialChKept++;
}

const groupKeys = new Set(GROUPS.map((g) => g.key)), cats: PlaceClass[] = [], catIndex = new Map<string, number>(), out: MapPlaceRow[] = [];
for (const it of items) {
  const [group, glyph, rank, label] = it.cat;
  if (!groupKeys.has(group) || !GLYPHS[glyph] || ![1, 2, 3, 4, 5].includes(rank)) {
    throw new Error(`Invalid class ${group}/${glyph}/${rank} for ${it.id}`);
  }
  const ck = `${group}|${glyph}|${rank}|${label}`;
  if (!catIndex.has(ck)) {
    catIndex.set(ck, cats.length);
    cats.push([group, glyph, rank, label]);
  }
  const x: MapPlaceDetails = {};
  for (const k in it.x) if ((it.x as R)[k] != null) (x as R)[k] = (it.x as R)[k];
  if (it.src) x.s = it.src;
  const row: MapPlaceRow = [+it.lon.toFixed(6), +it.lat.toFixed(6), catIndex.get(ck)!, it.name || 0];
  if (Object.keys(x).length) row.push(x);
  out.push(row);
}
out.sort((a, b) => a[2] - b[2] || a[1] - b[1] || a[0] - b[0]);

const tiles: { key: string; level: number; x: number; y: number; rows: MapPlaceRow[] }[] = [];
function cut(rows: MapPlaceRow[], level: number, x: number, y: number) {
  if (rows.length <= 5000 || level >= 7) {
    tiles.push({ key: `${level}-${x}-${y}`, level, x, y, rows });
    return;
  }
  const n = 2 ** (level + 1);
  for (const [k, kidRows] of groupBy(rows, (r) => `${Math.floor(r[0] * n)},${Math.floor(r[1] * n)}`)) {
    const [kx, ky] = k.split(',').map(Number);
    cut(kidRows, level + 1, kx, ky);
  }
}
for (const [k, rows] of groupBy(out, (r) => `${Math.floor(r[0] * 8)},${Math.floor(r[1] * 8)}`)) {
  const [x, y] = k.split(',').map(Number);
  cut(rows, 3, x, y);
}
tiles.sort((a, b) => (a.key < b.key ? -1 : 1));

const generated = [
  amenities.generated, places.generated, official.generated, toilets.generated,
  officialCh.generated, osmCh.generated, placesCh.generated,
].sort().pop()!;
const about = `Generated by tools/build-map-places.mts (${generated}). Do not edit. `
  + 'Sources: OSM (ODbL), Stadt/Kanton Bern, SBB, Velospot, ZH/BS/BL/GE/LU/SG/ZG/Biel, ATLAS, swisstopo GWR. '
  + 'Details: a/h/w/f/pr/ft/p/u/l/d/k/c/tw/e/o/s.';
const dir = new URL('../map-places/', import.meta.url);
rmSync(dir, { recursive: true, force: true });
mkdirSync(dir, { recursive: true });
const version = createHash('sha1').update(JSON.stringify([cats, SOURCES])).digest('hex').slice(0, 10);
let bytes = 0, gz = 0, biggest = 0;
function save(name: string, json: string) {
  writeFileSync(new URL(name, dir), json);
  bytes += Buffer.byteLength(json);
  gz += gzipSync(json).length;
}
for (const t of tiles) {
  const json = JSON.stringify(tileFile(version, t.rows));
  biggest = Math.max(biggest, Buffer.byteLength(json));
  save(tileFileName(t.key), json);
}
save('index.json', JSON.stringify({
  generated, version, about, sources: SOURCES, cats,
  tiles: tiles.map((t) => {
    const n = 2 ** t.level;
    return [t.key, t.x / n, t.y / n, (t.x + 1) / n, (t.y + 1) / n, t.rows.length];
  }),
} satisfies MapPlacesIndex));
rmSync(new URL('../map-places.js', import.meta.url), { force: true });

const perGroup: Partial<Record<MapGroupKey, number>> = {}, kCounts: Partial<Record<PlaceAccess, number>> = {};
for (const r of out) {
  const g = cats[r[2]][0];
  perGroup[g] = (perGroup[g] || 0) + 1;
  if (g === 'toilets' && r[4]?.k) kCounts[r[4].k] = (kCounts[r[4].k] || 0) + 1;
}
console.log(
  `map-places/: ${out.length} places (${mergedTwins} OSM doubles, ${mergedOfficial} official merged, ${officialChKept} CH kept),`
    + ` ${tiles.length} tiles, ${(bytes / 1e6).toFixed(1)} MB (${(gz / 1e6).toFixed(1)} MB gz), biggest ${(biggest / 1e6).toFixed(2)} MB`,
);
console.log(
  `CH: ${chAmenities} amenities, ${chPlaces} places; toilets ${toilets.items.length - toiletsHidden} (${toiletsHidden} hidden)`,
  perGroup, 'limited access:', kCounts,
);
