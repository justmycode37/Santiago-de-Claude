// Makes the cases of the suites besides the search bar's (eval.mts --suite kinds | reverse | li) from points read
// out of the engine's OpenStreetMap extract (osm-points.py): towns and villages, addresses and named places of
// Switzerland and Liechtenstein. Seeded: the same points give the same cases.
//   node tools/search-eval/make-suites.mts --osm <osm-points.json.gz>
// → cases-kinds.json (a kind of place × a town), cases-reverse.json (dropped pins), cases-li.json (Liechtenstein's
// stops, addresses, places, postcodes and villages, typed by rule: no subagents' queries).
// See tools/search-eval/README.md.
import fs from 'node:fs';
import vm from 'node:vm';
import zlib from 'node:zlib';
import type { EvalCase } from './build-cases.mts';
import type { KindCase, PinCase, PlacesModule } from './suites.mts';

const HERE = new URL('./', import.meta.url);
const ROOT = new URL('../../', import.meta.url);
const args = process.argv.slice(2);
const osmFile = args[args.indexOf('--osm') + 1];
if (!args.includes('--osm') || !osmFile) { console.error('usage: make-suites.mts --osm <osm-points.json.gz>'); process.exit(2); }

// ---- seeded randomness, geometry (as make-targets.mts) ----
let seed = 20261209;
const rand = () => { seed |= 0; seed = (seed + 0x6D2B79F5) | 0; let t = Math.imul(seed ^ (seed >>> 15), 1 | seed); t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t; return ((t ^ (t >>> 14)) >>> 0) / 4294967296; };
const pick = <T,>(a: readonly T[]): T => a[Math.floor(rand() * a.length)];
/** n of `a`, each once, in a random order */
const some = <T,>(a: readonly T[], n: number): T[] => { const b = a.slice(); for (let i = b.length - 1; i > 0; i--) { const j = Math.floor(rand() * (i + 1)); [b[i], b[j]] = [b[j], b[i]]; } return b.slice(0, n); };
const distM = (a: LngLat, b: LngLat) => {
  const r = Math.PI / 180, dLat = (b[1] - a[1]) * r, dLng = (b[0] - a[0]) * r;
  const h = Math.sin(dLat / 2) ** 2 + Math.cos(a[1] * r) * Math.cos(b[1] * r) * Math.sin(dLng / 2) ** 2;
  return 12742000 * Math.asin(Math.sqrt(h));
};
const r5 = (p: LngLat): LngLat => [+p[0].toFixed(5), +p[1].toFixed(5)];
const around = (p: LngLat, maxM: number, minM = 0): LngLat => {
  const d = minM + Math.sqrt(rand()) * (maxM - minM), a = rand() * 2 * Math.PI;
  return r5([p[0] + (d * Math.cos(a)) / (111195 * Math.cos((p[1] * Math.PI) / 180)), p[1] + (d * Math.sin(a)) / 111195]);
};

// ---- the points (osm-points.py) ----
interface Town { id: string; name: string; place: string; pop: string; ll: LngLat; li: boolean }
interface Addr { id: string; street: string; hn: string; pc: string; city: string; ll: LngLat; li: boolean }
interface Poi { id: string; name: string; tag: string; ll: LngLat; li: boolean }
const osm: { places: Town[]; addrs: Addr[]; pois: Poi[] } = JSON.parse(zlib.gunzipSync(fs.readFileSync(osmFile)).toString('utf8'));
const src = (id: string) => `osm ${({ N: 'node', W: 'way', R: 'relation' } as Record<string, string>)[id[0]]}/${id.slice(1)}`;
const sorted = <T extends { id: string }>(a: T[]) => a.slice().sort((x, y) => x.id.localeCompare(y.id));
const towns = sorted(osm.places), addrs = sorted(osm.addrs), pois = sorted(osm.pois);

// the app's categories (src/places.ts), and a word that names each
(globalThis as unknown as { window: object }).window = {};
const { CATEGORIES, PlaceSearch }: PlacesModule = await import(new URL('src/places.ts', ROOT).href);
const wordOf = (c: (typeof CATEGORIES)[number]) => c.words.find((w) => PlaceSearch.matchCategory(w) === c.label);

// ---- kinds: about 100 towns and villages, three kinds each; the ones a newcomer or a driver looks for weigh more ----
const MORE = new Set(['Cash machines', 'Toilets', 'Parking', 'Charging stations', 'Town halls & migration offices']);
const chUnique = (kind: string) => towns.filter((t) => !t.li && t.place === kind);
const spots = [...some(chUnique('city'), 15), ...some(chUnique('town'), 35), ...some(chUnique('village'), 40), ...some(towns.filter((t) => t.li), 15)];
const kinds: KindCase[] = [];
for (const t of spots) {
  const chosen = new Set<string>();
  while (chosen.size < 3) {
    const weighted = CATEGORIES.flatMap((c) => (chosen.has(c.label) ? [] : MORE.has(c.label) ? [c, c, c] : [c]));
    chosen.add(pick(weighted).label);
  }
  for (const label of chosen) {
    const c = CATEGORIES.find((x) => x.label === label)!;
    const query = label.startsWith('Town halls') ? 'immigration office' : wordOf(c); // (the chip's word: src/app/categories.ts)
    if (!query) throw new Error(`no word names ${label}`);
    kinds.push({ id: `kinds/K${String(kinds.length + 1).padStart(3, '0')}`, group: t.li ? 'li' : t.place, place: t.name, src: src(t.id), at: r5(t.ll), label, query });
  }
}

// ---- reverse: pins among houses (a few metres off an address), and right on named places ----
const pins: PinCase[] = [];
const pin = (group: string, at: LngLat, poi?: PinCase['poi']) => pins.push({ id: `reverse/R${String(pins.length + 1).padStart(3, '0')}`, group, at, ...(poi ? { poi } : {}) });
for (const a of some(addrs.filter((x) => !x.li), 420)) pin('built', around(a.ll, 60, 5));
for (const a of some(addrs.filter((x) => x.li), 30)) pin('li', around(a.ll, 60, 5));
// a node (its point is the place), of a kind a pin is put on
const DEST = /^(amenity:(restaurant|cafe|bar|pub|fast_food|pharmacy|bank|post_office|library|townhall|police|cinema|theatre|school|kindergarten|doctors|dentist|place_of_worship|community_centre|ice_cream)|shop:.+|tourism:(hotel|museum|attraction|guest_house|hostel|information)|leisure:(fitness_centre|sports_centre)|office:.+|craft:.+|healthcare:.+)$/;
const named = pois.filter((p) => p.id.startsWith('N') && DEST.test(p.tag) && p.name.length >= 3);
for (const p of [...some(named.filter((x) => !x.li), 45), ...some(named.filter((x) => x.li), 5)]) pin('poi', r5(p.ll), { name: p.name, tag: p.tag, src: src(p.id) });

// ---- Liechtenstein's cases, for the search bar (as the main ones: build-cases.mts) ----
const sandbox: { window: { PLATFORM_DATA?: PlatformData } } = { window: {} };
vm.runInNewContext(fs.readFileSync(new URL('platforms.js', ROOT), 'utf8'), sandbox);
const STOPS = Object.entries(sandbox.window.PLATFORM_DATA!.stops).map(([uic, [name, mode, edges]]) => {
  const pts = edges.map(([x, y]) => [x / 1e5, y / 1e5] as LngLat);
  return { uic, name, mode, edges: pts, ll: r5([pts.reduce((s, p) => s + p[0], 0) / pts.length, pts.reduce((s, p) => s + p[1], 0) / pts.length]) };
});
const liTowns = towns.filter((t) => t.li);
const LI_NAMES = new Set(liTowns.map((t) => t.name));
const nearestLiTown = (p: LngLat) => liTowns.reduce((a, b) => (distM(a.ll, p) <= distM(b.ll, p) ? a : b));
// the map in another town: at a big station elsewhere
const ELSEWHERE = ['Zürich HB', 'Bern', 'St. Gallen', 'Chur', 'Luzern', 'Winterthur'].map((n) => STOPS.find((s) => s.name === n)!.ll);
const li: EvalCase[] = [];
let target = 0;
function add(group: string, want: string, ll: LngLat[], m: number, from: string, queries: [q: string, style: string, local: boolean][]) {
  const id = `L${String(++target).padStart(3, '0')}`, near = around(ll[0], 1500, 150), far = around(pick(ELSEWHERE), 1500);
  queries.forEach(([q, style, local], i) => li.push({ id: `${group}/${id}-${i + 1}`, group, style, q, at: local ? near : far, viewKm: 1.5, ll: ll.map(r5), m, local, want, target: id, src: from }));
}
const casual = (s: string) => s.toLowerCase().replace(/,/g, '').replace(/\s+/g, ' ');
const partial = (s: string) => s.slice(0, Math.max(5, Math.ceil(s.length * 0.7))).replace(/[\s,-]+$/, '');
const MODE: Record<string, string> = { t: 'train station', m: 'tram stop', b: 'bus stop', s: 'boat landing', c: 'cable car station' };
// stops named after a town or village of Liechtenstein ("Vaduz, Post", "Schaan-Vaduz")
const liStops = STOPS.filter((s) => LI_NAMES.has(s.name.split(/[,-]/)[0].trim()) && distM(nearestLiTown(s.ll).ll, s.ll) < 5000);
for (const s of some(liStops, 14)) {
  add('stop', `${MODE[s.mode]} "${s.name}"`, [s.ll, ...s.edges], s.mode === 't' ? 250 : 120, `ATLAS ${s.uic}`,
    [[s.name, 'exact', false], [casual(s.name), 'casual', false], [partial(s.name), 'partial', true]]);
}
for (const a of some(addrs.filter((x) => x.li && x.city && /^\d+[a-zA-Z]?$/.test(x.hn)), 12)) {
  add('address', `the address ${a.street} ${a.hn}, ${a.pc} ${a.city}`, [a.ll], 75, src(a.id),
    [[`${a.street} ${a.hn}, ${a.pc} ${a.city}`, 'exact', false], [casual(`${a.street} ${a.hn} ${a.city}`), 'casual', false]]);
}
const PLACE_TAGS = /^(amenity:(pharmacy|townhall|library|post_office|police|hospital|bank|cinema|theatre|restaurant|cafe)|tourism:(museum|hotel)|shop:supermarket|leisure:(sports_centre|swimming_pool|stadium))$/;
for (const p of some(pois.filter((x) => x.li && PLACE_TAGS.test(x.tag) && x.name.length >= 4), 12)) {
  const town = nearestLiTown(p.ll).name;
  const twins = pois.filter((t) => t.li && t.name === p.name).map((t) => t.ll);
  add('place', `the ${p.tag.split(':')[1].replace(/_/g, ' ')} "${p.name}" in ${town}, or a nearer one of the same name`, twins, 100, src(p.id),
    [[p.name, 'exact', true], [`${p.name} ${town}`, 'casual', false]]);
}
const byPc = new Map<string, Addr[]>();
for (const a of addrs.filter((x) => x.li && /^94(8[5-9]|9[0-8])$/.test(x.pc))) byPc.set(a.pc, [...(byPc.get(a.pc) || []), a]);
for (const [pc, list] of [...byPc].sort().filter(([, l]) => l.length >= 3)) {
  const c: LngLat = [list.reduce((s, a) => s + a.ll[0], 0) / list.length, list.reduce((s, a) => s + a.ll[1], 0) / list.length];
  const city = [...list.reduce((m, a) => m.set(a.city, (m.get(a.city) || 0) + 1), new Map<string, number>())].filter(([k]) => k).sort((x, y) => y[1] - x[1])[0]?.[0] || '';
  add('postcode', `the area of postcode ${pc}`, [c], 2500, `osm addresses (${list.length})`, [[pc, 'exact', false], ...(city ? [[`${pc} ${city}`, 'casual', false] as [string, string, boolean]] : [])]);
}
for (const t of some(liTowns, 12)) add('town', `the town ${t.name}`, [t.ll], 3000, src(t.id), [[t.name, 'exact', false], [casual(`${t.name} Liechtenstein`), 'casual', false]]);
li.sort((a, b) => a.group.localeCompare(b.group) || a.id.localeCompare(b.id, 'en', { numeric: true }));

fs.writeFileSync(new URL('cases-kinds.json', HERE), JSON.stringify(kinds) + '\n');
fs.writeFileSync(new URL('cases-reverse.json', HERE), JSON.stringify(pins) + '\n');
fs.writeFileSync(new URL('cases-li.json', HERE), JSON.stringify(li) + '\n');
const tally = <T,>(a: T[], f: (x: T) => string) => Object.fromEntries([...a.reduce((m, x) => m.set(f(x), (m.get(f(x)) || 0) + 1), new Map<string, number>())]);
console.log(`kinds: ${kinds.length} pairs`, tally(kinds, (k) => k.group), `${new Set(kinds.map((k) => k.label)).size} kinds`);
console.log(`reverse: ${pins.length} pins`, tally(pins, (p) => p.group));
console.log(`li: ${li.length} cases`, tally(li, (c) => c.group));
