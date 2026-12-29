#!/usr/bin/env node
// What the Explore page can suggest without asking anybody: Santiago/Resources/Data/Explore/explore-{ski,mtb,hikes,trips,sights}.json,
// worked out from data the app and the web app use already. By rules only, nothing is picked by hand (apps/ios/docs/explore.md):
//   ski, mtb   the areas of data/ski/ and data/mtb/: how many lifts, how many kilometres of runs or trails, and the lift (or trail) to go to
//   hikes      SchweizMobil's signed routes by stage, as swisstopo publishes them: length, climb, walking time, highest point
//   trips      museums, castles, zoos … of data/places/ch/osm-places.json.gz with opening hours, a website and a Wikidata item
//   sights     what lies in the open and has no door: the historic towns of the federal inventory of townscapes (ISOS), and the viewpoints,
//              parks, bridges and fountains of data/places/ch/osm-places.json.gz that Wikipedia writes about in several languages (Wikidata knows)
// Usage (Node 24): node apps/ios/scripts/build-explore-data.mjs [ski mtb hikes trips sights: only these] [wanderland_2056.gpkg]
// Without the file (130 MB) it is fetched into data/raw/ (git-ignored) from data.geo.admin.ch, as is the inventory (4 MB).
import { execFileSync } from 'node:child_process';
import { existsSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { basename, dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { DatabaseSync } from 'node:sqlite';
import { gunzipSync } from 'node:zlib';
import vm from 'node:vm';
import { joinParts } from '../../web/src/extensions/hiking/hikes.ts';
import { fold } from '../../web/src/search-history.ts';

const root = join(dirname(fileURLToPath(import.meta.url)), '..', '..', '..');
const read = (p) => readFileSync(join(root, p));
const json = (p) => JSON.parse(read(p));
const out = join(root, 'apps/ios/Santiago/Resources/Data/Explore');
const r5 = (x) => Math.round(x * 1e5) / 1e5;

// MARK: Distances and stops

const DEG = 111195,
  metres = (a, b) => Math.hypot((a[0] - b[0]) * Math.cos((((a[1] + b[1]) / 2) * Math.PI) / 180), a[1] - b[1]) * DEG;
const length = (c) => c.reduce((s, p, i) => (i ? s + metres(c[i - 1], p) : 0), 0);

const window = {};
vm.runInNewContext(read('data/stops/platforms.js').toString(), { window });
const CELL = 0.02,
  cells = new Map(),
  key = (x, y) => `${Math.floor(x / CELL)},${Math.floor(y / CELL)}`;
for (const [, mode, edges] of Object.values(window.PLATFORM_DATA.stops)) {
  const [x, y] = edges[0],
    k = key(x / 1e5, y / 1e5);
  cells.set(k, [...(cells.get(k) ?? []), [x / 1e5, y / 1e5, mode]]);
}
/** Metres to the nearest stop of the timetable (`where`: of those with these modes); Infinity where there is none within a kilometre or two. */
function toStop([x, y], where = () => true) {
  let best = Infinity;
  for (let dx = -1; dx <= 1; dx++)
    for (let dy = -1; dy <= 1; dy++) {
      for (const s of cells.get(key(x + dx * CELL, y + dy * CELL)) ?? [])
        if (where(s[2])) best = Math.min(best, metres([x, y], s));
    }
  return best;
}
/** This near a stop one can get there by public transport. */
const NEAR = 1000;

// MARK: Ski and bike areas

// The lift to go to: one from a stop of trains, buses or boats before one that starts at a lift's own station (often up the mountain
// already), and one that carries people up before a drag lift.
// What an area is also looked for by (`findAreas` of apps/web/src/extensions/ski/day.ts): the towns with a stop in it, "Davos Platz", and what no stop is named
// after, by the area's id: a valley, and a village a little way off.
const plain = (s) => fold(s).replace(/[^a-z0-9]+/g, '');
const stops = Object.values(window.PLATFORM_DATA.stops).map(([name, , edges]) => ({
  town: plain(name.split(',')[0]),
  at: edges.map(([x, y]) => [x / 1e5, y / 1e5]),
}));
const ENGADIN = ['engadin', 'engadine', 'engadina'],
  ALSO = {
    'corviglia-corvatsch-furtschellas': ENGADIN,
    'diavolezza-lagalb': [...ENGADIN, 'pontresina'],
    'scuol-motta-naluns': ENGADIN,
    'st-moritz-zuoz': ENGADIN,
  };
const townsOf = (id, [w, s, e, n], m = 0.01) =>
  [
    ...new Set([
      ...(ALSO[id] ?? []),
      ...stops
        .filter((x) => x.at.some(([a, b]) => a >= w - m && a <= e + m && b >= s - m && b <= n + m))
        .map((x) => x.town),
    ]),
  ]
    .filter(Boolean)
    .sort()
    .join(' ');
const RANK = { gondola: 0, cable_car: 0, mixed_lift: 0, funicular: 0, chair_lift: 1 };
function areas(sport) {
  return json(`data/${sport}/areas.json`).map(({ id, n, b }) => {
    const d = json(`data/${sport}/${id}.json`),
      lifts = d.lifts.filter((l) => !l.j),
      ways = d.pistes ?? d.trails;
    const km = ways.reduce((s, w) => s + length(w.c), 0) / 1000;
    // Trails without a lift (Bern's) are reached at either end of one.
    const doors = lifts.length
      ? lifts.filter((l) => l.k !== 'magic_carpet').map((l) => ({ at: l.c[0], rank: RANK[l.k] ?? 2 }))
      : ways.flatMap((w) => [w.c[0], w.c.at(-1)]).map((at) => ({ at, rank: 0 }));
    const near = doors
      .map((x) => {
        const valley = toStop(x.at, (mode) => mode !== 'c');
        return { ...x, up: valley <= NEAR ? 0 : 1, stop: Math.min(valley, toStop(x.at)) };
      })
      .filter((x) => x.stop <= NEAR);
    const door = near.sort((a, b) => a.up - b.up || a.rank - b.rank || a.stop - b.stop)[0];
    // [id, name, lifts, km, its towns, latitude and longitude of the lift]; without those there is no stop near
    return [id, n, lifts.length, Math.round(km), townsOf(id, b), ...(door ? [r5(door.at[1]), r5(door.at[0])] : [])];
  });
}

// MARK: Hikes

/** The parts of a GeoPackage's line, each as its points [east, north, height]. */
function parts(blob) {
  const b = Buffer.from(blob),
    all = [];
  let at = 8 + [0, 32, 48, 48, 64][(b[3] >> 1) & 7];
  (function geometry() {
    const le = b[at] === 1,
      u32 = (o) => (le ? b.readUInt32LE(o) : b.readUInt32BE(o)),
      f64 = (o) => (le ? b.readDoubleLE(o) : b.readDoubleBE(o));
    const type = u32(at + 1),
      n = u32(at + 5),
      line = [];
    if (type !== 1002 && type !== 1005) throw new Error(`a geometry of type ${type}`);
    at += 9;
    for (let i = 0; i < n; i++) {
      if (type === 1005) geometry();
      else {
        line.push([f64(at), f64(at + 8), f64(at + 16)]);
        at += 24;
      }
    }
    if (line.length) all.push(line);
  })();
  return all;
}

/** LV95 → [longitude, latitude] (swisstopo's approximation, within a metre). */
function wgs84([e, n]) {
  const y = (e - 2600000) / 1e6,
    x = (n - 1200000) / 1e6;
  const l = 2.6779094 + 4.728982 * y + 0.791484 * y * x + 0.1306 * y * x * x - 0.0436 * y ** 3;
  const p = 16.9023892 + 3.238272 * x - 0.270978 * y * y - 0.002528 * x * x - 0.0447 * y * y * x - 0.014 * x ** 3;
  return [(l * 100) / 36, (p * 100) / 36];
}

/** A file of data.geo.admin.ch, fetched into data/raw/ once. */
async function raw(path) {
  const file = join(root, 'data/raw', basename(path));
  if (!existsSync(file)) {
    const a = await fetch(`https://data.geo.admin.ch/${path}`);
    if (!a.ok) throw new Error(`${path}: HTTP ${a.status}`);
    mkdirSync(dirname(file), { recursive: true });
    writeFileSync(file, Buffer.from(await a.arrayBuffer()));
  }
  return file;
}

async function hikes() {
  const file =
    process.argv.find((a) => a.endsWith('.gpkg')) ?? (await raw('ch.astra.wanderland/wanderland/wanderland_2056.gpkg'));
  const db = new DatabaseSync(file, { readOnly: true }),
    LEVEL = { easy: 0, medium: 1, difficult: 2 };
  // (a stage whose way back is another one is there twice; a route in one piece is its stage 0)
  const rows = db
    .prepare(`SELECT e.*, r.NameR, r.Typ_TR FROM Etappe e JOIN Route r ON r.NrR = e.NrR AND r.Abwicklung <> 'Rückweg'
    WHERE e.Abwicklung <> 'Rückweg' ORDER BY CAST(e.NrR AS INTEGER), e.NrEtappe`)
    .all()
    .map((s) => {
      // (joined as the app joins it, so that it starts where the hike's own page starts it)
      const line = joinParts(parts(s.geom)),
        start = wgs84(line[0]),
        end = wgs84(line.at(-1)),
        top = Math.round(Math.max(...line.map((p) => p[2])));
      const id = `${s.NrR}.${String(s.NrEtappe).padStart(2, '0')}`;
      if (!(LEVEL[s.TechnikE] >= 0) || !(s.ZeitStZiE > 0) || !(top > 100))
        throw new Error(`route ${id} has no difficulty, time or height`);
      // [id, name, from, to, km, metres up, minutes, highest point, difficulty, barrier-free (its difficulty is then one for wheelchairs), both ends near a stop, latitude, longitude]
      return [
        id,
        s.NameR,
        s.NameS,
        s.NameZ,
        s.DistanzE,
        s.HoeheAufE,
        Math.round(s.ZeitStZiE * 60),
        top,
        LEVEL[s.TechnikE],
        s.Typ_TR === 'handicap' ? 1 : 0,
        toStop(start) <= NEAR && toStop(end) <= NEAR ? 1 : 0,
        r5(start[1]),
        r5(start[0]),
      ];
    });
  const twice = rows.filter((r, i) => rows.findIndex((x) => x[0] === r[0]) !== i);
  if (twice.length) throw new Error(`there twice: ${twice.map((r) => r[0]).join(', ')}`);
  return rows;
}

// MARK: Day trips

/** Of these the hours are not those of a door: the Staubbach falls all year, and is seen from the village. */
const NO_HOURS = ['node/948595022'];
/** In the open, besides viewpoints, towers and what is open day and night: the lift and the path of Hammetschwand, a path among treetops, two gardens. */
const OPEN_AIR = ['node/2314702789', 'node/5422373661', 'way/29995256', 'relation/8224276', ...NO_HOURS];
const isOpenAir = (i) =>
  ['viewpoint', 'tower'].includes(i.category) || i.opening_hours === '24/7' || OPEN_AIR.includes(i.id);
const KINDS = ['museum', 'castle', 'zoo', 'aquarium', 'theme_park', 'attraction', 'viewpoint', 'tower'];
const places = () => JSON.parse(gunzipSync(read('data/places/ch/osm-places.json.gz'))).groups;
function trips() {
  const items = places().attractions_culture.items;
  const seen = new Set();
  return (
    items
      .filter(
        (i) =>
          KINDS.includes(i.category) && i.opening_hours && i.website && i.wikidata && toStop([i.lon, i.lat]) <= NEAR,
      )
      // (Bern's Mattelift, a public lift, is mapped as a viewpoint)
      .filter((i) => !(i.category === 'viewpoint' && /lift$/i.test(i.name)))
      // (one place mapped twice has one Wikidata item)
      .filter((i) => !seen.has(i.wikidata) && seen.add(i.wikidata))
      // [id, kind, name, town, opening hours, website, wheelchair, latitude, longitude, 1 where it lies in the open]
      .map((i) => [
        i.id,
        i.category,
        i.name,
        i.city ?? '',
        NO_HOURS.includes(i.id) ? '' : i.opening_hours,
        i.website,
        i.wheelchair ?? '',
        r5(i.lat),
        r5(i.lon),
        ...(isOpenAir(i) ? [1] : []),
      ])
      .sort((a, b) => (a[0] < b[0] ? -1 : 1))
  );
}

// MARK: Sights in the open

/** The historic towns: "Stadt" and "Kleinstadt/Flecken" in the inventory. */
async function towns() {
  const zip = await raw(
    'ch.bak.bundesinventar-schuetzenswerte-ortsbilder/bundesinventar-schuetzenswerte-ortsbilder/bundesinventar-schuetzenswerte-ortsbilder_2056.xtf.zip',
  );
  const text = execFileSync('unzip', ['-p', zip, '*.xtf'], { maxBuffer: 2 ** 29 }).toString();
  return [
    ...text.matchAll(/<ISOS_V2\.ISOS(?:Base)?\.Ortsbild TID[\s\S]*?<\/ISOS_V2\.ISOS(?:Base)?\.Ortsbild>/g),
  ].flatMap(([o]) => {
    const field = (n) => o.match(new RegExp(`<${n}>([^<]*)`))?.[1] ?? '';
    if (!['stadt', 'kleinstadt_flecken'].includes(field('siedlungskategorie'))) return [];
    // "Rapperswil (Rapperswil-Jona)", "Landeron, Le", "Baden/Ennetbaden"
    const name = o
      .match(/<Text>([^<]*)/)[1]
      .trim()
      .replace(/ \(.*/, '')
      .replace(/^(.*), (Le|La|Les|L')$/, '$2 $1')
      .replace('/Ennetbaden', '');
    const [lon, lat] = wgs84([+field('C1'), +field('C2')]);
    return [{ id: `isos/${field('id')}`, kind: 'town', name, town: '', lat, lon }];
  });
}

/** What each kind is mapped as, its class in Wikidata, and in how many Wikipedias it has to be. */
const OPEN = {
  viewpoint: { mapped: ['viewpoint'], links: 2 },
  park: { mapped: ['park'], is: 'Q22698', links: 2 },
  bridge: { mapped: ['attraction', 'bridge', 'memorial'], is: 'Q12280', links: 3 },
  fountain: { mapped: ['artwork', 'attraction', 'fountain', 'drinking_fountain'], is: 'Q483453', links: 3 },
};
/** Not in the open: towers are often locked or cost something. */
const INDOOR = ['Q12518'],
  TOWER = /turm\b|turm |\btour\b|\btorre\b|ruine|château/i;

async function wikidata(query) {
  const a = await fetch('https://query.wikidata.org/sparql', {
    method: 'POST',
    body: new URLSearchParams({ query }),
    headers: { accept: 'application/sparql-results+json', 'user-agent': 'build-explore-data/1.0 (Node.js)' },
  });
  if (!a.ok) throw new Error(`Wikidata: HTTP ${a.status}`);
  return (await a.json()).results.bindings.map((b) => b.i.value.split('/').pop());
}

/** The height of a place (m), by swisstopo. */
async function height([lon, lat]) {
  const p = (lat * 3600 - 169028.66) / 1e4,
    l = (lon * 3600 - 26782.5) / 1e4;
  const e = 2600072.37 + 211455.93 * l - 10938.51 * l * p - 0.36 * l * p * p - 44.54 * l ** 3;
  const n = 1200147.07 + 308807.95 * p + 3745.25 * l * l + 76.63 * p * p - 194.56 * l * l * p + 119.79 * p ** 3;
  const a = await fetch(
    `https://api3.geo.admin.ch/rest/services/height?easting=${e.toFixed(1)}&northing=${n.toFixed(1)}&sr=2056`,
  );
  if (!a.ok) throw new Error(`height: HTTP ${a.status}`);
  return Math.round(+(await a.json()).height);
}

async function sights() {
  const { attractions_culture: a, leisure_sport: b } = places(),
    found = [];
  for (const [kind, { mapped, is, links }] of Object.entries(OPEN)) {
    // (what has opening hours has a door or a gate)
    const items = [...a.items, ...b.items].filter(
      (i) =>
        mapped.includes(i.category) &&
        !i.opening_hours &&
        !TOWER.test(i.name) &&
        /^Q\d+$/.test(i.wikidata ?? '') &&
        toStop([i.lon, i.lat]) <= NEAR,
    );
    const known = new Set(
      await wikidata(`SELECT DISTINCT ?i WHERE { VALUES ?i { ${[...new Set(items.map((i) => `wd:${i.wikidata}`))].join(' ')} } ?i wikibase:sitelinks ?n. FILTER(?n >= ${links})
      ${is ? `?i wdt:P31/wdt:P279* wd:${is}.` : INDOOR.map((q) => `FILTER NOT EXISTS { ?i wdt:P31/wdt:P279* wd:${q} }`).join(' ')} }`),
    );
    // (one place mapped twice has one Wikidata item)
    for (const i of items)
      if (known.delete(i.wikidata))
        found.push({ id: i.id, kind, name: i.name.split(' / ')[0], town: i.city ?? '', lat: i.lat, lon: i.lon });
  }
  const rows = [];
  for (const s of [...(await towns()).filter((t) => toStop([t.lon, t.lat]) <= NEAR), ...found]) {
    const at = [s.lon, s.lat];
    // [id, kind, name, town, latitude, longitude, its height where one walks up to it (0: it is at a stop, or no viewpoint)]
    rows.push([
      s.id,
      s.kind,
      s.name,
      s.town,
      r5(s.lat),
      r5(s.lon),
      s.kind === 'viewpoint' && toStop(at) > 300 ? await height(at) : 0,
    ]);
  }
  return rows.sort((x, y) => (x[0] < y[0] ? -1 : 1));
}

const make = { ski: () => areas('ski'), mtb: () => areas('mtb'), hikes, trips, sights },
  least = { ski: 200, mtb: 100, hikes: 900, trips: 250, sights: 150 };
const only = process.argv.slice(2).filter((a) => a in make),
  files = {};
for (const name of only.length ? only : Object.keys(make)) {
  files[name] = await make[name]();
  if (files[name].length < least[name]) throw new Error(`only ${files[name].length} ${name}`);
}
mkdirSync(out, { recursive: true });
for (const [name, rows] of Object.entries(files)) {
  const text = `[\n${rows.map((r) => JSON.stringify(r)).join(',\n')}\n]\n`;
  writeFileSync(join(out, `explore-${name}.json`), text);
  console.log(`explore-${name}.json: ${rows.length}, ${Math.round(text.length / 1000)} kB`);
}
