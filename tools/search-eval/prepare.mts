// Prepares search-eval targets, extra suites, and cases.
//   node tools/search-eval/prepare.mts --targets [--batches 10] [--out <dir>]
//   node tools/search-eval/prepare.mts --suites --osm <osm-points.json.gz>
//   node tools/search-eval/prepare.mts --cases
import fs from 'node:fs';
import { fileURLToPath } from 'node:url';
import { distKm } from '../../apps/web/src/geo.ts';
import { countBy, die, fold, groupBy, kv, loadPlatforms, opt, readJson, sum } from '../lib.mts';
import type { EvalCase, KindCase, PinCase, PlacesModule } from './eval.mts';

export interface Target {
  id: string;
  type: 'stop' | 'station' | 'platform' | 'address' | 'place' | 'category' | 'town' | 'postcode';
  facts: Record<string, string>;
  ll: LngLat[];
  m: number;
  near: LngLat;
  far: LngLat;
  src: string;
}
const HERE = new URL('./', import.meta.url),
  ROOT = new URL('../../', import.meta.url),
  args = process.argv.slice(2);
const MODE = kv('t:train station|m:tram stop|b:bus stop|s:boat landing|c:cable car station');
const r5 = (p: LngLat): LngLat => [+p[0].toFixed(5), +p[1].toFixed(5)];
const centroid = (pts: LngLat[]): LngLat => [
  sum(pts.map((p) => p[0])) / pts.length,
  sum(pts.map((p) => p[1])) / pts.length,
];
export const distM = (a: LngLat, b: LngLat) => distKm(a, b) * 1000;
const nearestOf = <T extends { ll: LngLat }>(pts: T[], p: LngLat) =>
  pts.reduce((a, b) => (distM(a.ll, p) <= distM(b.ll, p) ? a : b));
const writeJsonLine = (name: string, val: unknown) => fs.writeFileSync(new URL(name, HERE), JSON.stringify(val) + '\n');
function makeRng(seed: number) {
  const rand = () => {
    seed = (seed + 0x6d2b79f5) | 0;
    let t = Math.imul(seed ^ (seed >>> 15), 1 | seed);
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
  const pick = <T,>(a: readonly T[]): T => a[Math.floor(rand() * a.length)];
  const some = <T,>(a: readonly T[], n: number): T[] => {
    const b = a.slice();
    for (let i = b.length - 1; i > 0; i--) {
      const j = Math.floor(rand() * (i + 1));
      [b[i], b[j]] = [b[j], b[i]];
    }
    return b.slice(0, n);
  };
  const around = (p: LngLat, maxM: number, minM = 0): LngLat => {
    const d = minM + Math.sqrt(rand()) * (maxM - minM),
      a = rand() * 2 * Math.PI;
    return r5([
      p[0] + (d * Math.cos(a)) / (111195 * Math.cos((p[1] * Math.PI) / 180)),
      p[1] + (d * Math.sin(a)) / 111195,
    ]);
  };
  return { rand, pick, some, around };
}
const loadStops = () =>
  Object.entries(loadPlatforms(new URL('data/stops/platforms.js', ROOT)).stops).map(([uic, [name, mode, edges]]) => {
    const pts = edges.map(([x, y, ref]) => ({ ll: [x / 1e5, y / 1e5] as LngLat, ref: ref ? String(ref) : '' }));
    return { uic, name, mode, edges: pts, ll: r5(centroid(pts.map((p) => p.ll))) };
  });
function runTargets() {
  const { rand, pick, around } = makeRng(20261124),
    STOPS = loadStops(),
    stopByName = new Map(STOPS.map((s) => [s.name, s]));
  type OsmRow = {
    id: string;
    lat: number;
    lon: number;
    name: string | null;
    address: string | null;
    postcode: string | null;
    city: string | null;
  };
  const osm = readJson<{ categories: Record<string, OsmRow[]> }>(
    fileURLToPath(new URL('data/places/ch/osm-amenities.json.gz', ROOT)),
  ).categories;
  const KINDS: Record<string, OsmRow[]> = Object.fromEntries(
    Object.keys(osm)
      .filter((k) => k !== 'toilets_on_site')
      .sort()
      .map((k) => [k, osm[k]]),
  );
  KINDS.toilets = readJson<{ items: OsmRow[] }>(fileURLToPath(new URL('data/places/ch/toilets-ch.json', ROOT))).items;
  const ALL = Object.values(KINDS).flat();
  const TOWNS = (
    'Bern:de|Zürich HB:de|Basel SBB:de|Genève:fr|Lausanne:fr|Luzern:de|St. Gallen:de|Lugano:it|Winterthur:de|Biel/Bienne:de|Thun:de|' +
    'Fribourg/Freiburg:fr|Chur:de|Sion:fr|Neuchâtel:fr|Schaffhausen:de|Zug:de|Aarau:de|Olten:de|Solothurn:de|Bellinzona:it|Interlaken Ost:de|' +
    'Montreux:fr|Yverdon-les-Bains:fr|Baden:de|Burgdorf:de|La Chaux-de-Fonds:fr|Uster:de|Wil SG:de|Locarno:it|Vevey:fr|Brig:de|Rapperswil SG:de|Frauenfeld:de'
  )
    .split('|')
    .map((x) => x.split(':'));
  const ANCHORS = TOWNS.flatMap(([name, lang]) =>
    stopByName.has(name) ? [{ name, lang, ll: stopByName.get(name)!.ll }] : [],
  );
  const langAt = (p: LngLat) => (distM(nearestOf(ANCHORS, p).ll, p) < 40000 ? nearestOf(ANCHORS, p).lang : 'de');
  const farFrom = (p: LngLat): LngLat => around(pick(ANCHORS.filter((a) => distM(a.ll, p) > 30000)).ll, 1500);
  const targets: Target[] = [];
  const add = (t: Omit<Target, 'id' | 'near' | 'far'> & { near?: LngLat; far?: LngLat }) =>
    !targets.some((x) => x.type === t.type && JSON.stringify(x.facts) === JSON.stringify(t.facts)) &&
    Boolean(
      targets.push({
        id: `T${String(targets.length + 1).padStart(3, '0')}`,
        near: around(t.ll[0], 1500, 150),
        far: farFrom(t.ll[0]),
        ...t,
        ll: t.ll.map(r5),
        m: Math.round(t.m),
      }),
    );
  const fill = (n: number, make: () => boolean) => {
    for (let made = 0, i = 0; made < n && i < n * 50; i++) if (make()) made++;
  };
  const RADIUS: Record<string, number> = { t: 250, m: 120, b: 120, s: 150, c: 150 };
  const byMode = (m: string) => STOPS.filter((s) => s.mode === m && s.name.length >= 3);
  const inTown = (s: (typeof STOPS)[number]) => distM(nearestOf(ANCHORS, s.ll).ll, s.ll) < 8000;
  const stopLl = (s: (typeof STOPS)[number]) => [s.ll, ...s.edges.map((e) => e.ll)];
  for (const [mode, n] of [
    ['b', 55],
    ['m', 40],
    ['t', 25],
    ['s', 10],
    ['c', 10],
  ] as const)
    fill(n, () => {
      const s = pick(byMode(mode).filter((x) => mode === 's' || mode === 'c' || rand() < 0.25 || inTown(x)));
      const town = s.name.includes(',') ? s.name.split(',')[0].trim() : '';
      return add({
        type: 'stop',
        facts: { name: s.name, kind: MODE[s.mode], ...(town && { town }), lang: langAt(s.ll) },
        ll: stopLl(s),
        m: RADIUS[mode],
        src: `ATLAS ${s.uic}`,
      });
    });
  for (const a of ANCHORS) {
    const s = stopByName.get(a.name)!;
    add({
      type: 'station',
      facts: { name: s.name, kind: 'main train station of the town', lang: a.lang },
      ll: stopLl(s),
      m: 300,
      src: `ATLAS ${s.uic}`,
    });
  }
  fill(10, () => {
    const s = pick(byMode('t').filter((x) => !x.name.includes(',')));
    return add({
      type: 'station',
      facts: { name: s.name, kind: 'train station', lang: langAt(s.ll) },
      ll: stopLl(s),
      m: 300,
      src: `ATLAS ${s.uic}`,
    });
  });
  fill(40, () => {
    const train = rand() < 0.55;
    const pool = train
      ? byMode('t').filter((x) => x.edges.length >= 3 && inTown(x))
      : STOPS.filter((x) => (x.mode === 'b' || x.mode === 'm') && x.edges.length >= 2 && inTown(x));
    const s = pick(pool),
      okRef = (r: string) => (train ? /^\d+$/.test(r) : /^[A-Z]$/.test(r));
    const edges = s.edges.filter(
      (e) => okRef(e.ref) && s.edges.every((o) => o === e || o.ref === e.ref || distM(o.ll, e.ll) >= 25),
    );
    if (!edges.length) return false;
    const e = pick(edges),
      gap = Math.min(...s.edges.filter((o) => o.ref !== e.ref).map((o) => distM(o.ll, e.ll)));
    const kind = train ? 'train platform (Gleis / voie / binario)' : 'bus or tram stop edge (Kante)';
    return add({
      type: 'platform',
      facts: { stop: s.name, platform: e.ref, lang: langAt(s.ll), kind },
      ll: [e.ll],
      m: Math.max(15, Math.min(40, gap / 2)),
      src: `ATLAS ${s.uic} ${e.ref}`,
    });
  });
  const ADDRS = ALL.filter((r) => r.address && r.city && r.postcode && /^\D.*\s\d{1,4}[a-zA-Z]?$/.test(r.address));
  fill(60, () => {
    const r = pick(ADDRS);
    return add({
      type: 'address',
      facts: { street_and_number: r.address!, postcode: r.postcode!, town: r.city!, lang: langAt([r.lon, r.lat]) },
      ll: [[r.lon, r.lat]],
      m: 75,
      src: `osm ${r.id}`,
    });
  });
  const NAMED_KINDS = kv(
    'pharmacy:pharmacy|supermarket:supermarket|library:library|hospital:hospital|police:police station|' +
      'post_office:post office|community_centre:community centre|clinic:clinic|social_facility:social facility',
  );
  const NAMED = Object.keys(NAMED_KINDS).flatMap((k) =>
    KINDS[k]
      .filter((r) => r.name && r.name.length >= 4 && /\p{L}{3}/u.test(r.name) && r.city)
      .map((r) => ({ ...r, kind: k })),
  );
  fill(60, () => {
    const r = pick(
      NAMED.filter((x) => rand() < 0.3 || distM(nearestOf(ANCHORS, [x.lon, x.lat]).ll, [x.lon, x.lat]) < 8000),
    );
    const p: LngLat = [r.lon, r.lat],
      near = around(p, 1500, 100);
    const twins = NAMED.filter(
      (t) =>
        fold(t.name!, true) === fold(r.name!, true) &&
        (t.city === r.city || distM([t.lon, t.lat], near) <= distM(p, near)),
    );
    return add({
      type: 'place',
      facts: {
        name: r.name!,
        kind: NAMED_KINDS[r.kind],
        town: r.city!,
        ...(r.address && { address: r.address }),
        lang: langAt(p),
      },
      ll: twins.map((t) => [t.lon, t.lat] as LngLat),
      m: 100,
      near,
      src: `osm ${r.id}`,
    });
  });
  const CATEGORY = kv(
    'pharmacy:pharmacy|toilets:public toilet|atm:cash machine (ATM)|supermarket:supermarket|hospital:hospital|police:police station|post_office:post office|' +
      'drinking_water:drinking water fountain|library:library|playground:playground|doctors:doctor (GP)|dentist:dentist|aed:defibrillator (AED)|shelter:shelter|' +
      'social_facility:social services / help centre',
  );
  fill(50, () => {
    const k = pick(Object.keys(CATEGORY)),
      a = pick(ANCHORS),
      at = around(a.ll, 2500);
    const nearest = KINDS[k]
      .map((r) => [r, distM([r.lon, r.lat], at)] as const)
      .sort((x, y) => x[1] - y[1])
      .slice(0, 10);
    if (!nearest.length || nearest[0][1] > 4000) return false;
    return add({
      type: 'category',
      facts: { kind: CATEGORY[k], town: a.name.replace(/ (HB|SBB|Ost)$/, ''), lang: a.lang },
      ll: nearest.map(([r]) => [r.lon, r.lat] as LngLat),
      m: 60,
      near: at,
      far: at,
      src: `osm-${k}`,
    });
  });
  for (const [n, type, field, minN, m] of [
    [20, 'town', 'city', 15, 3000],
    [10, 'postcode', 'postcode', 8, 2500],
  ] as const) {
    const pool = [
      ...groupBy(
        ADDRS.filter((r) => r[field]),
        (r) => r[field]!,
      ),
    ]
      .filter(([, rs]) => rs.length >= minN)
      .map(([k, rs]) => ({ k, n: rs.length, ll: centroid(rs.map((r) => [r.lon, r.lat])) }));
    fill(n, () => {
      const t = pick(pool);
      return add({ type, facts: { [type]: t.k, lang: langAt(t.ll) }, ll: [t.ll], m, src: `osm addresses (${t.n})` });
    });
  }
  writeJsonLine('targets.json', targets);
  console.log(
    `${targets.length} targets:`,
    countBy(targets, (t) => t.type),
  );
  const out = opt('--out', '', args);
  if (out) {
    const n = Number(opt('--batches', '10', args));
    fs.mkdirSync(out, { recursive: true });
    for (let b = 0; b < n; b++) {
      const rows = targets
        .filter((_, i) => i % n === b)
        .map((t) => JSON.stringify({ id: t.id, type: t.type, ...t.facts }))
        .join('\n');
      fs.writeFileSync(`${out}/batch-${String(b + 1).padStart(2, '0')}.jsonl`, rows + '\n');
    }
    console.log(`${n} batches → ${out}`);
  }
}
async function runSuites() {
  const osmFile = opt('--osm', '', args);
  if (!osmFile) die('usage: prepare.mts --suites --osm <osm-points.json.gz>', 2);
  const { pick, some, around } = makeRng(20261209);
  type Town = { id: string; name: string; place: string; pop: string; ll: LngLat; li: boolean };
  type Addr = { id: string; street: string; hn: string; pc: string; city: string; ll: LngLat; li: boolean };
  type Poi = { id: string; name: string; tag: string; ll: LngLat; li: boolean };
  const osm = readJson<{ places: Town[]; addrs: Addr[]; pois: Poi[] }>(osmFile);
  const src = (id: string) => `osm ${kv('N:node|W:way|R:relation')[id[0]]}/${id.slice(1)}`;
  const sorted = <T extends { id: string }>(a: T[]) => a.slice().sort((x, y) => x.id.localeCompare(y.id));
  const towns = sorted(osm.places),
    addrs = sorted(osm.addrs),
    pois = sorted(osm.pois);
  (globalThis as unknown as { window: object }).window = {};
  const { withRules } = await import('../../apps/web/tests/test-util.mts');
  withRules();
  await (await import('../../apps/web/src/rules.ts')).loadRules();
  const { CATEGORIES, PlaceSearch }: PlacesModule = await import(new URL('apps/web/src/places.ts', ROOT).href);
  const MORE = new Set(['Cash machines', 'Toilets', 'Parking', 'Charging stations', 'Town halls & migration offices']);
  const chUnique = (kind: string) => towns.filter((t) => !t.li && t.place === kind);
  const spots = [
    ...some(chUnique('city'), 15),
    ...some(chUnique('town'), 35),
    ...some(chUnique('village'), 40),
    ...some(
      towns.filter((t) => t.li),
      15,
    ),
  ];
  const kinds: KindCase[] = [];
  for (const t of spots) {
    const chosen = new Set<string>();
    while (chosen.size < 3)
      chosen.add(
        pick(CATEGORIES.flatMap((c) => (chosen.has(c.label) ? [] : MORE.has(c.label) ? [c, c, c] : [c]))).label,
      );
    for (const label of chosen) {
      const c = CATEGORIES.find((x) => x.label === label)!;
      const query = label.startsWith('Town halls')
        ? 'immigration office'
        : c.words.find((w) => PlaceSearch.matchCategory(w) === c.label);
      if (!query) throw new Error(`no word names ${label}`);
      kinds.push({
        id: `kinds/K${String(kinds.length + 1).padStart(3, '0')}`,
        group: t.li ? 'li' : t.place,
        place: t.name,
        src: src(t.id),
        at: r5(t.ll),
        label,
        query,
      });
    }
  }
  const pins: PinCase[] = [];
  const pin = (group: string, at: LngLat, poi?: PinCase['poi']) =>
    pins.push({ id: `reverse/R${String(pins.length + 1).padStart(3, '0')}`, group, at, ...(poi && { poi }) });
  for (const a of some(
    addrs.filter((x) => !x.li),
    420,
  ))
    pin('built', around(a.ll, 60, 5));
  for (const a of some(
    addrs.filter((x) => x.li),
    30,
  ))
    pin('li', around(a.ll, 60, 5));
  const DEST = new RegExp(
    '^(' +
      [
        'amenity:(restaurant|cafe|bar|pub|fast_food|pharmacy|bank|post_office|library|townhall|police|cinema|theatre|school|kindergarten|doctors|dentist|place_of_worship)',
        'amenity:(community_centre|ice_cream)|shop:.+|tourism:(hotel|museum|attraction|guest_house|hostel|information)',
        'leisure:(fitness_centre|sports_centre)|office:.+|craft:.+|healthcare:.+',
      ].join('|') +
      ')$',
  );
  const named = pois.filter((p) => p.id.startsWith('N') && DEST.test(p.tag) && p.name.length >= 3);
  for (const p of [
    ...some(
      named.filter((x) => !x.li),
      45,
    ),
    ...some(
      named.filter((x) => x.li),
      5,
    ),
  ])
    pin('poi', r5(p.ll), { name: p.name, tag: p.tag, src: src(p.id) });
  const STOPS = loadStops(),
    liTowns = towns.filter((t) => t.li),
    LI_NAMES = new Set(liTowns.map((t) => t.name));
  const ELSEWHERE = ['Zürich HB', 'Bern', 'St. Gallen', 'Chur', 'Luzern', 'Winterthur'].map(
    (n) => STOPS.find((s) => s.name === n)!.ll,
  );
  const li: EvalCase[] = [];
  let target = 0;
  const add = (
    group: string,
    want: string,
    ll: LngLat[],
    m: number,
    from: string,
    queries: [string, string, boolean][],
  ) => {
    const id = `L${String(++target).padStart(3, '0')}`,
      near = around(ll[0], 1500, 150),
      far = around(pick(ELSEWHERE), 1500);
    queries.forEach(([q, style, local], i) =>
      li.push({
        id: `${group}/${id}-${i + 1}`,
        group,
        style,
        q,
        at: local ? near : far,
        viewKm: 1.5,
        ll: ll.map(r5),
        m,
        local,
        want,
        target: id,
        src: from,
      }),
    );
  };
  const casual = (s: string) => s.toLowerCase().replace(/,/g, '').replace(/\s+/g, ' ');
  const partial = (s: string) => s.slice(0, Math.max(5, Math.ceil(s.length * 0.7))).replace(/[\s,-]+$/, '');
  const liStops = STOPS.filter(
    (s) => LI_NAMES.has(s.name.split(/[,-]/)[0].trim()) && distM(nearestOf(liTowns, s.ll).ll, s.ll) < 5000,
  );
  for (const s of some(liStops, 14))
    add(
      'stop',
      `${MODE[s.mode]} "${s.name}"`,
      [s.ll, ...s.edges.map((e) => e.ll)],
      s.mode === 't' ? 250 : 120,
      `ATLAS ${s.uic}`,
      [
        [s.name, 'exact', false],
        [casual(s.name), 'casual', false],
        [partial(s.name), 'partial', true],
      ],
    );
  for (const a of some(
    addrs.filter((x) => x.li && x.city && /^\d+[a-zA-Z]?$/.test(x.hn)),
    12,
  ))
    add('address', `the address ${a.street} ${a.hn}, ${a.pc} ${a.city}`, [a.ll], 75, src(a.id), [
      [`${a.street} ${a.hn}, ${a.pc} ${a.city}`, 'exact', false],
      [casual(`${a.street} ${a.hn} ${a.city}`), 'casual', false],
    ]);
  const PLACE_TAGS = new RegExp(
    '^(' +
      [
        'amenity:(pharmacy|townhall|library|post_office|police|hospital|bank|cinema|theatre|restaurant|cafe)',
        'tourism:(museum|hotel)|shop:supermarket|leisure:(sports_centre|swimming_pool|stadium)',
      ].join('|') +
      ')$',
  );
  for (const p of some(
    pois.filter((x) => x.li && PLACE_TAGS.test(x.tag) && x.name.length >= 4),
    12,
  )) {
    const town = nearestOf(liTowns, p.ll).name,
      twins = pois.filter((t) => t.li && t.name === p.name).map((t) => t.ll);
    add(
      'place',
      `the ${p.tag.split(':')[1].replace(/_/g, ' ')} "${p.name}" in ${town}, or a nearer one of the same name`,
      twins,
      100,
      src(p.id),
      [
        [p.name, 'exact', true],
        [`${p.name} ${town}`, 'casual', false],
      ],
    );
  }
  const byPc = groupBy(
    addrs.filter((x) => x.li && /^94(8[5-9]|9[0-8])$/.test(x.pc)),
    (a) => a.pc,
  );
  for (const [pc, list] of [...byPc].sort().filter(([, l]) => l.length >= 3)) {
    const city =
      Object.entries(
        countBy(
          list.filter((a) => a.city),
          (a) => a.city,
        ),
      ).sort((x, y) => y[1] - x[1])[0]?.[0] || '';
    const queries: [string, string, boolean][] = [
      [pc, 'exact', false],
      ...(city ? [[`${pc} ${city}`, 'casual', false] as [string, string, boolean]] : []),
    ];
    add(
      'postcode',
      `the area of postcode ${pc}`,
      [centroid(list.map((a) => a.ll))],
      2500,
      `osm addresses (${list.length})`,
      queries,
    );
  }
  for (const t of some(liTowns, 12))
    add('town', `the town ${t.name}`, [t.ll], 3000, src(t.id), [
      [t.name, 'exact', false],
      [casual(`${t.name} Liechtenstein`), 'casual', false],
    ]);
  li.sort((a, b) => a.group.localeCompare(b.group) || a.id.localeCompare(b.id, 'en', { numeric: true }));
  for (const [f, v] of [
    ['cases-kinds.json', kinds],
    ['cases-reverse.json', pins],
    ['cases-li.json', li],
  ] as const)
    writeJsonLine(f, v);
  console.log(
    `kinds: ${kinds.length} pairs`,
    countBy(kinds, (k) => k.group),
    `${new Set(kinds.map((k) => k.label)).size} kinds`,
  );
  console.log(
    `reverse: ${pins.length} pins`,
    countBy(pins, (p) => p.group),
  );
  console.log(
    `li: ${li.length} cases`,
    countBy(li, (c) => c.group),
  );
}
function runCases() {
  const STYLES = new Set(['exact', 'casual', 'partial', 'typo', 'alias', 'descriptive']);
  const targets = new Map(readJson<Target[]>(fileURLToPath(new URL('targets.json', HERE))).map((t) => [t.id, t]));
  const WANT: Record<Target['type'], (f: Record<string, string>) => string> = {
    stop: (f) => `${f.kind} "${f.name}"`,
    station: (f) => `${f.kind} "${f.name}"`,
    platform: (f) => `${f.kind} ${f.platform} at "${f.stop}"`,
    address: (f) => `the address ${f.street_and_number}, ${f.postcode} ${f.town}`,
    place: (f) =>
      `the ${f.kind} "${f.name}" in ${f.town}${f.address ? ` (${f.address})` : ''}, or a nearer one of the same name`,
    category: (f) => `the nearest ${f.kind} to where they are (in ${f.town})`,
    town: (f) => `the town ${f.town}`,
    postcode: (f) => `the area of postcode ${f.postcode}`,
  };
  const cases: EvalCase[] = [],
    bad: string[] = [],
    seen = new Set<string>(),
    perTarget = new Map<string, number>();
  for (const [n, line] of fs.readFileSync(new URL('queries.jsonl', HERE), 'utf8').split('\n').entries()) {
    if (!line.trim()) continue;
    let r: { t?: unknown; q?: unknown; style?: unknown; local?: unknown };
    try {
      r = JSON.parse(line);
    } catch {
      bad.push(`queries.jsonl:${n + 1} not JSON`);
      continue;
    }
    const t = typeof r.t === 'string' ? targets.get(r.t) : undefined,
      q = typeof r.q === 'string' ? r.q.trim() : '';
    if (!t || !q || q.length > 80 || typeof r.local !== 'boolean') {
      bad.push(`queries.jsonl:${n + 1} ${line.slice(0, 80)}`);
      continue;
    }
    const style = typeof r.style === 'string' && STYLES.has(r.style) ? r.style : 'other',
      key = `${t.id}|${q.toLowerCase()}`;
    if (seen.has(key) || !seen.add(key)) continue;
    const i = (perTarget.get(t.id) || 0) + 1;
    perTarget.set(t.id, i);
    cases.push({
      id: `${t.type}/${t.id}-${i}`,
      group: t.type,
      style,
      q,
      at: r.local ? t.near : t.far,
      viewKm: 1.5,
      ll: t.ll,
      m: t.m,
      local: r.local,
      want: WANT[t.type](t.facts),
      target: t.id,
      src: t.src,
    });
  }
  cases.sort((a, b) => a.group.localeCompare(b.group) || a.id.localeCompare(b.id, 'en', { numeric: true }));
  writeJsonLine('cases.json', cases);
  console.log(`${cases.length} cases, ${perTarget.size} of ${targets.size} targets`);
  console.log(
    '  by group:',
    countBy(cases, (c) => c.group),
  );
  console.log(
    '  by style:',
    countBy(cases, (c) => c.style),
  );
  const without = [...targets.keys()].filter((id) => !perTarget.has(id));
  if (without.length)
    console.log(
      `  targets without queries: ${without.length} (${without.slice(0, 10).join(', ')}${without.length > 10 ? ', …' : ''})`,
    );
  if (bad.length) {
    console.log(`  ${bad.length} lines left out:`);
    for (const b of bad.slice(0, 10)) console.log(`    ${b}`);
  }
}
if (args.includes('--targets')) runTargets();
else if (args.includes('--suites')) await runSuites();
else if (args.includes('--cases')) runCases();
else die('usage: node tools/search-eval/prepare.mts <--targets|--suites|--cases> [options]', 2);
