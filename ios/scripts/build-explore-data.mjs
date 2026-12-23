#!/usr/bin/env node
// What the Explore page can suggest without asking anybody: Santiago/Resources/Data/Explore/explore-{ski,mtb,hikes,trips}.json,
// worked out from data the app and the web app use already. By rules only, nothing is picked by hand (ios/docs/explore.md):
//   ski, mtb   the areas of ski/ and mtb/: how many lifts, how many kilometres of runs or trails, and the lift (or trail) to go to
//   hikes      SchweizMobil's signed routes by stage, as swisstopo publishes them: length, climb, walking time, highest point
//   trips      museums, castles, zoos … of data/ch/osm-places.json.gz with opening hours, a website and a Wikidata item
// Usage (Node 24): node ios/scripts/build-explore-data.mjs [wanderland_2056.gpkg]
// Without the file (130 MB) it is fetched into data/raw/ (git-ignored) from data.geo.admin.ch.
import { existsSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { DatabaseSync } from 'node:sqlite';
import { gunzipSync } from 'node:zlib';
import vm from 'node:vm';
import { joinParts } from '../../src/extensions/hiking/hikes.ts';

const root = join(dirname(fileURLToPath(import.meta.url)), '..', '..');
const read = (p) => readFileSync(join(root, p));
const json = (p) => JSON.parse(read(p));
const out = join(root, 'ios/Santiago/Resources/Data/Explore');
const r5 = (x) => Math.round(x * 1e5) / 1e5;

// MARK: Distances and stops

const DEG = 111195, metres = (a, b) => Math.hypot((a[0] - b[0]) * Math.cos((a[1] + b[1]) / 2 * Math.PI / 180), a[1] - b[1]) * DEG;
const length = (c) => c.reduce((s, p, i) => (i ? s + metres(c[i - 1], p) : 0), 0);

const window = {};
vm.runInNewContext(read('platforms.js').toString(), { window });
const CELL = 0.02, cells = new Map(), key = (x, y) => `${Math.floor(x / CELL)},${Math.floor(y / CELL)}`;
for (const [, mode, edges] of Object.values(window.PLATFORM_DATA.stops)) {
  const [x, y] = edges[0], k = key(x / 1e5, y / 1e5);
  cells.set(k, [...(cells.get(k) ?? []), [x / 1e5, y / 1e5, mode]]);
}
/** Metres to the nearest stop of the timetable (`where`: of those with these modes); Infinity where there is none within a kilometre or two. */
function toStop([x, y], where = () => true) {
  let best = Infinity;
  for (let dx = -1; dx <= 1; dx++) for (let dy = -1; dy <= 1; dy++) {
    for (const s of cells.get(key(x + dx * CELL, y + dy * CELL)) ?? []) if (where(s[2])) best = Math.min(best, metres([x, y], s));
  }
  return best;
}
/** This near a stop one can get there by public transport. */
const NEAR = 1000;

// MARK: Ski and bike areas

// The lift to go to: one from a stop of trains, buses or boats before one that starts at a lift's own station (often up the mountain
// already), and one that carries people up before a drag lift.
const RANK = { gondola: 0, cable_car: 0, mixed_lift: 0, funicular: 0, chair_lift: 1 };
function areas(sport) {
  return json(`${sport}/areas.json`).map(({ id, n }) => {
    const d = json(`${sport}/${id}.json`), lifts = d.lifts.filter((l) => !l.j), ways = d.pistes ?? d.trails;
    const km = ways.reduce((s, w) => s + length(w.c), 0) / 1000;
    // Trails without a lift (Bern's) are reached at either end of one.
    const doors = lifts.length ? lifts.filter((l) => l.k !== 'magic_carpet').map((l) => ({ at: l.c[0], rank: RANK[l.k] ?? 2 }))
      : ways.flatMap((w) => [w.c[0], w.c.at(-1)]).map((at) => ({ at, rank: 0 }));
    const near = doors.map((x) => {
      const valley = toStop(x.at, (mode) => mode !== 'c');
      return { ...x, up: valley <= NEAR ? 0 : 1, stop: Math.min(valley, toStop(x.at)) };
    }).filter((x) => x.stop <= NEAR);
    const door = near.sort((a, b) => a.up - b.up || a.rank - b.rank || a.stop - b.stop)[0];
    // [id, name, lifts, km, latitude and longitude of the lift]; without those there is no stop near
    return [id, n, lifts.length, Math.round(km), ...(door ? [r5(door.at[1]), r5(door.at[0])] : [])];
  });
}

// MARK: Hikes

/** The parts of a GeoPackage's line, each as its points [east, north, height]. */
function parts(blob) {
  const b = Buffer.from(blob), all = [];
  let at = 8 + [0, 32, 48, 48, 64][(b[3] >> 1) & 7];
  (function geometry() {
    const le = b[at] === 1, u32 = (o) => (le ? b.readUInt32LE(o) : b.readUInt32BE(o)), f64 = (o) => (le ? b.readDoubleLE(o) : b.readDoubleBE(o));
    const type = u32(at + 1), n = u32(at + 5), line = [];
    if (type !== 1002 && type !== 1005) throw new Error(`a geometry of type ${type}`);
    at += 9;
    for (let i = 0; i < n; i++) {
      if (type === 1005) geometry();
      else { line.push([f64(at), f64(at + 8), f64(at + 16)]); at += 24; }
    }
    if (line.length) all.push(line);
  })();
  return all;
}

/** LV95 → [longitude, latitude] (swisstopo's approximation, within a metre). */
function wgs84([e, n]) {
  const y = (e - 2600000) / 1e6, x = (n - 1200000) / 1e6;
  const l = 2.6779094 + 4.728982 * y + 0.791484 * y * x + 0.1306 * y * x * x - 0.0436 * y ** 3;
  const p = 16.9023892 + 3.238272 * x - 0.270978 * y * y - 0.002528 * x * x - 0.0447 * y * y * x - 0.014 * x ** 3;
  return [l * 100 / 36, p * 100 / 36];
}

async function hikes() {
  let file = process.argv[2] ?? join(root, 'data/raw/wanderland_2056.gpkg');
  if (!existsSync(file)) {
    const a = await fetch('https://data.geo.admin.ch/ch.astra.wanderland/wanderland/wanderland_2056.gpkg');
    if (!a.ok) throw new Error(`swisstopo: HTTP ${a.status}`);
    mkdirSync(dirname(file), { recursive: true });
    writeFileSync(file, Buffer.from(await a.arrayBuffer()));
  }
  const db = new DatabaseSync(file, { readOnly: true }), LEVEL = { easy: 0, medium: 1, difficult: 2 };
  // (a stage whose way back is another one is there twice; a route in one piece is its stage 0)
  const rows = db.prepare(`SELECT e.*, r.NameR, r.Typ_TR FROM Etappe e JOIN Route r ON r.NrR = e.NrR AND r.Abwicklung <> 'Rückweg'
    WHERE e.Abwicklung <> 'Rückweg' ORDER BY CAST(e.NrR AS INTEGER), e.NrEtappe`).all().map((s) => {
    // (joined as the app joins it, so that it starts where the hike's own page starts it)
    const line = joinParts(parts(s.geom)), start = wgs84(line[0]), end = wgs84(line.at(-1)), top = Math.round(Math.max(...line.map((p) => p[2])));
    const id = `${s.NrR}.${String(s.NrEtappe).padStart(2, '0')}`;
    if (!(LEVEL[s.TechnikE] >= 0) || !(s.ZeitStZiE > 0) || !(top > 100)) throw new Error(`route ${id} has no difficulty, time or height`);
    // [id, name, from, to, km, metres up, minutes, highest point, difficulty, barrier-free (its difficulty is then one for wheelchairs), both ends near a stop, latitude, longitude]
    return [id, s.NameR, s.NameS, s.NameZ, s.DistanzE, s.HoeheAufE, Math.round(s.ZeitStZiE * 60), top, LEVEL[s.TechnikE], s.Typ_TR === 'handicap' ? 1 : 0,
      toStop(start) <= NEAR && toStop(end) <= NEAR ? 1 : 0, r5(start[1]), r5(start[0])];
  });
  const twice = rows.filter((r, i) => rows.findIndex((x) => x[0] === r[0]) !== i);
  if (twice.length) throw new Error(`there twice: ${twice.map((r) => r[0]).join(', ')}`);
  return rows;
}

// MARK: Day trips

const KINDS = ['museum', 'castle', 'zoo', 'aquarium', 'theme_park', 'attraction', 'viewpoint', 'tower'];
function trips() {
  const items = JSON.parse(gunzipSync(read('data/ch/osm-places.json.gz'))).groups.attractions_culture.items;
  const seen = new Set();
  return items.filter((i) => KINDS.includes(i.category) && i.opening_hours && i.website && i.wikidata && toStop([i.lon, i.lat]) <= NEAR)
    // (one place mapped twice has one Wikidata item)
    .filter((i) => !seen.has(i.wikidata) && seen.add(i.wikidata))
    // [id, kind, name, town, opening hours, website, wheelchair, latitude, longitude]
    .map((i) => [i.id, i.category, i.name, i.city ?? '', i.opening_hours, i.website, i.wheelchair ?? '', r5(i.lat), r5(i.lon)])
    .sort((a, b) => (a[0] < b[0] ? -1 : 1));
}

const files = { ski: areas('ski'), mtb: areas('mtb'), hikes: await hikes(), trips: trips() };
for (const [name, least] of Object.entries({ ski: 200, mtb: 100, hikes: 900, trips: 250 })) {
  if (files[name].length < least) throw new Error(`only ${files[name].length} ${name}`);
}
mkdirSync(out, { recursive: true });
for (const [name, rows] of Object.entries(files)) {
  const text = `[\n${rows.map((r) => JSON.stringify(r)).join(',\n')}\n]\n`;
  writeFileSync(join(out, `explore-${name}.json`), text);
  console.log(`explore-${name}.json: ${rows.length}, ${Math.round(text.length / 1000)} kB`);
}
