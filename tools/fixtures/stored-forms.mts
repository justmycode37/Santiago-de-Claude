// What earlier builds of the app wrote, made by their own code (docs/storage.md, "Links and saved journeys across timetables"): the shared
// links and what the browser keeps, so that tools/test_station_storage.mts can hold today's readers against them. And the
// other way round: what today's code writes, read by the earlier builds' code, as a build the service worker still
// serves would read it.
//
//   node tools/fixtures/stored-forms.mts make --work <a folder outside the repository>
//       takes src/ of each commit below out of git into <work>/<commit>/, runs its writers on the places below (as the
//       reference engine names them) and writes tools/fixtures/stored-forms.json
//   node tools/fixtures/stored-forms.mts back --work <the same folder>
//       today's writers (a German and an Austrian station among the places), then each earlier build's readers on
//       what they wrote: every entry must come back as it was kept. Exit code 1 when one does not.
//
// The commits (git log -S of each form's key or prefix):
//   373e7a21  2026-11-27  the search history's first build ('search-history-v1')
//   ce0e2d22  2026-11-29  saved places' first ('saved-places-v1')
//   3c712103  2026-12-02  the first shared links ('#journey=' and the journey as JSON)
//   8510459e  2026-12-03  the first '#r=' links
//   cc27700a  2026-12-14  the last build before stations abroad were kept by the engine's id: '#r=', the journey the engine keeps ('#s='), saved journeys
//                         ('saved-journeys-v1', since d6f0ba73), the history and the places through src/store.ts
import { execFileSync, spawnSync } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import { pathToFileURL } from 'node:url';

const args = process.argv.slice(2);
const cmd = args[0];
const work = path.resolve(args[args.indexOf('--work') + 1] || '');
if (!['make', 'back'].includes(cmd) || !args.includes('--work')) { console.error('usage: stored-forms.mts make|back --work <folder>'); process.exit(2); }
const OUT = new URL('./stored-forms.json', import.meta.url);

const COMMITS = { history: '373e7a21', places: 'ce0e2d22', journeyLink: '3c712103', shortLink: '8510459e', before: 'cc27700a' } as const;

class MemoryStorage {
  data = new Map<string, string>();
  getItem(k: string) { return this.data.has(k) ? this.data.get(k)! : null; }
  setItem(k: string, v: string) { this.data.set(k, String(v)); }
  removeItem(k: string) { this.data.delete(k); }
}
/** One storage for everything a build keeps, as the browser's localStorage is. */
function storage(): MemoryStorage {
  const s = new MemoryStorage();
  (globalThis as { localStorage?: unknown }).localStorage = s;
  return s;
}

/** src/ of a commit, taken out of git once; its modules find the repository's packages through a link. */
function sourceOf(commit: string): string {
  const dir = path.join(work, commit);
  if (!fs.existsSync(path.join(dir, 'src'))) {
    fs.mkdirSync(dir, { recursive: true });
    const tar = execFileSync('git', ['archive', '--format=tar', commit, 'src'], { maxBuffer: 1 << 28 });
    const r = spawnSync('tar', ['-x'], { input: tar, cwd: dir }); // (in the folder: a tar of Git's takes "C:\\…" for a host)
    if (r.status !== 0) throw new Error('tar: ' + r.stderr);
  }
  const link = path.join(work, 'node_modules');
  if (!fs.existsSync(link)) fs.symlinkSync(path.resolve('node_modules'), link, 'junction');
  return path.join(dir, 'src');
}
// eslint-disable-next-line @typescript-eslint/no-explicit-any
const load = (commit: string, file: string): Promise<any> => import(pathToFileURL(path.join(sourceOf(commit), file)).href);
// eslint-disable-next-line @typescript-eslint/no-explicit-any
const today = (file: string): Promise<any> => import(new URL('../../src/' + file, import.meta.url).href);

// ---- The places, as the reference engine names them (Search, 2026-12-14), and two the joined timetable will ----
type Place = { title: string; subtitle?: string; lngLat: [number, number]; kanteId?: string; kind: string; origin: string };
const P = {
  bern: { title: 'Bern', subtitle: 'Train', lngLat: [7.4391285, 46.9488311], kanteId: 'st:Parentch:1:sloid:7000', kind: 'train', origin: 'kante' },
  zurich: { title: 'Zürich HB', subtitle: 'Train', lngLat: [8.5402115, 47.3781762], kanteId: 'st:Parentch:1:sloid:3000', kind: 'train', origin: 'kante' },
  zytglogge: { title: 'Bern, Zytglogge', subtitle: 'Tram · Bus', lngLat: [7.4475008, 46.9478376], kanteId: 'st:Parentch:1:sloid:7110', kind: 'tram', origin: 'kante' },
  // a station abroad in the Swiss timetable, by its UIC number; a stop abroad with a Swiss SLOID of more than 5 digits
  konstanz: { title: 'Konstanz', subtitle: 'Train · Bus', lngLat: [9.1773147, 47.6587524], kanteId: 'st:Parent8014586', kind: 'train', origin: 'kante' },
  konstanzBus: { title: 'Konstanz, Bahnhof', subtitle: 'Bus', lngLat: [9.1769913, 47.6593454], kanteId: 'st:Parentch:1:sloid:1101535', kind: 'bus', origin: 'kante' },
  baselBad: { title: 'Basel Bad Bf', subtitle: 'Train · Bus', lngLat: [7.6069159, 47.5673091], kanteId: 'st:Parentch:1:sloid:90', kind: 'train', origin: 'kante' },
  address: { title: 'Bundesplatz 3', subtitle: '3011 Bern', lngLat: [7.4441967, 46.9467733], kanteId: 'addr:3891522', kind: 'address', origin: 'kante' },
  museum: { title: 'Kunsthaus', subtitle: 'Museum · Heimplatz 1, Zürich', lngLat: [8.547983, 47.3702911], kanteId: 'poi:15072510', kind: 'museum', origin: 'kante' },
  hamlet: { title: 'Bad', subtitle: 'Hamlet · 4464 Maisprach', lngLat: [7.8467756, 47.5201522], kanteId: 'poi:1306031280485316371', kind: 'city', origin: 'kante' },
  // from the federal address search and a pin: no engine id
  house: { title: 'Kramgasse 49', subtitle: '3011 Bern', lngLat: [7.45118, 46.94797], kind: 'address', origin: 'address' },
  // what the joined timetable names (docs/engine-contract.md, "Station ids"): written from now on
  berlin: { title: 'Berlin Hbf', subtitle: 'Train', lngLat: [13.369545, 52.525592], kanteId: 'st:de:11000:900003201', kind: 'train', origin: 'kante' },
  wien: { title: 'Wien Hbf', subtitle: 'Train', lngLat: [16.375864, 48.185507], kanteId: 'st:at:49:1349', kind: 'train', origin: 'kante' },
  muenchen: { title: 'München Hbf', subtitle: 'Train', lngLat: [11.558339, 48.140229], kanteId: 'st:de:09162:6', kind: 'train', origin: 'kante' },
} satisfies Record<string, Place>;
const dest = ({ title, subtitle, lngLat, kanteId }: Place) => ({ title, subtitle, lngLat, kanteId });
const kept = ({ title, subtitle, lngLat, kanteId, kind, origin }: Place) => ({ title, sub: subtitle || '', kind, origin, ll: lngLat, ...(kanteId ? { kanteId } : {}) });

const AT = Date.UTC(2026, 11, 10, 9, 1) / 1000; // 10:01 in Zurich
const RIDES = '1.TA.91-8-B-j26-1.1.H|2026-12-10|3|5 1.TA.31-6-j26-1.12.R|2026-12-10|14|22';
const DESCRIPTION = '10:01 – 11:22 · IC 8 → Tram 6\n10:01 Bern → 10:58 Zürich HB · IC 8\n11:05 Zürich HB → 11:22 Kunsthaus · Tram 6';
const PAGE = 'https://justmycode37.github.io/Santiago-de-Claude/';
const trip = (from: Place, to: Place, extra: object = {}) => ({ from: dest(from), to: dest(to), mode: 'dep', at: AT, rides: RIDES, ...extra });
const TRIPS: [string, Place, Place][] = [
  ['to a Swiss station', P.zytglogge, P.zurich], ['to a station abroad the Swiss timetable has by number', P.bern, P.konstanz],
  ['to a stop abroad with a Swiss id', P.bern, P.konstanzBus], ['to an address', P.zurich, P.address], ['to a place', P.bern, P.museum],
  ['to a house without an engine id', P.zurich, P.house],
];
const NOW = Date.UTC(2026, 11, 10, 8, 0); // when it was kept (before the journeys leave)

type Form = { form: string; commit: string; what: string; value: string };

async function make() {
  const forms: Form[] = [];
  const hash = (url: string) => new URL(url).hash;

  // ---- links ----
  // (as each build's Share button called its writer, src/app/journey-actions.ts shareJourney(): the first with the
  // rides in full and the description, the start without an id; the second with the rides' key)
  const start = ({ title, subtitle, lngLat }: Place) => ({ title, lngLat, subtitle }) as Place;
  { const c = COMMITS.journeyLink, S = await load(c, 'shared-journey.ts');
    for (const [what, from, to] of TRIPS) forms.push({ form: '#journey=', commit: c, what, value: hash(S.sharedJourneyUrl(PAGE, { ...trip(start(from), to), description: DESCRIPTION })) }); }
  { const c = COMMITS.shortLink, S = await load(c, 'shared-journey.ts');
    for (const [what, from, to] of TRIPS) forms.push({ form: '#r=', commit: c, what, value: hash(S.sharedJourneyUrl(PAGE, { ...trip(start(from), to), rides: S.ridesKey(RIDES) })) }); }
  { const c = COMMITS.before, S = await load(c, 'shared-journey.ts');
    for (const [what, from, to] of TRIPS) forms.push({ form: '#r=', commit: c, what, value: hash(S.sharedJourneyUrl(PAGE, trip(from, to, { description: DESCRIPTION }))) });
    // the journey the engine keeps for a '#s=' link: its message, as SaveShare sends it
    const { create, toBinary } = await import('@bufbuild/protobuf');
    const { SharedJourneySchema } = await load(c, 'gen/kante/v1/engine_pb.js');
    for (const [what, from, to] of TRIPS.slice(0, 4)) {
      forms.push({ form: '#s= record', commit: c, what, value: Buffer.from(toBinary(SharedJourneySchema, create(SharedJourneySchema, S.shareRecord(trip(from, to, { description: DESCRIPTION }))))).toString('base64') });
    } }

  // ---- the search history ----
  for (const c of [COMMITS.history, COMMITS.before]) {
    const s = storage(), H = await load(c, 'search-history.ts');
    let t = NOW;
    for (const p of [P.bern, P.zurich, P.zytglogge, P.konstanz, P.konstanzBus, P.baselBad, P.address, P.museum, P.hamlet, P.house]) H.record({ k: 'p', p: kept(p) }, t += 60e3);
    H.record({ k: 'c', key: 'restaurants', label: 'Restaurants' }, t += 60e3);
    H.record({ k: 'j', from: kept(P.bern), to: kept(P.konstanz) }, t += 60e3);
    H.record({ k: 'j', from: kept(P.house), to: kept(P.zurich) }, t += 60e3);
    H.record({ k: 'p', p: kept(P.bern) }, t += 3600e3); // (used twice)
    forms.push({ form: 'search-history-v1', commit: c, what: 'ten places, a category, two trips', value: s.getItem('search-history-v1')! });
  }
  // ---- saved places ----
  for (const c of [COMMITS.places, COMMITS.before]) {
    const s = storage(), S = await load(c, 'saved-places.ts');
    S.setRole('home', kept(P.house), NOW);
    S.setRole('work', kept(P.zurich), NOW + 1);
    for (const [i, p] of [P.konstanz, P.zytglogge, P.museum, P.address].entries()) S.addFav(kept(p), NOW + 2 + i);
    forms.push({ form: 'saved-places-v1', commit: c, what: 'Home a house, Work a station, four starred', value: s.getItem('saved-places-v1')! });
  }
  // ---- saved journeys ----
  { const c = COMMITS.before, s = storage(), J = await load(c, 'saved-journeys.ts');
    for (const [i, [, from, to]] of TRIPS.entries()) {
      const rides = RIDES.replace('1.12.R', `1.${12 + i}.R`);
      if (!J.add({ ...trip(from, to, { description: DESCRIPTION }), rides, at: AT + i * 600 }, AT + i * 600, AT + i * 600 + 4860, NOW)) throw new Error('not saved: ' + to.title);
    }
    forms.push({ form: 'saved-journeys-v1', commit: c, what: 'six journeys', value: s.getItem('saved-journeys-v1')! }); }

  fs.writeFileSync(OUT, JSON.stringify({
    note: 'Made by tools/fixtures/stored-forms.mts (make) with the code of each commit: what earlier builds wrote. Not edited by hand.',
    page: PAGE, at: AT, now: NOW, rides: RIDES, forms,
  }, null, 1) + '\n');
  console.log(`${forms.length} forms written to tools/fixtures/stored-forms.json`);
}

async function back() {
  let bad = 0;
  const check = (ok: unknown, what: string) => { if (!ok) bad++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };
  const all = [P.bern, P.berlin, P.wien, P.muenchen, P.konstanz, P.address, P.house];
  // today's writers
  const s = storage();
  const H = await today('search-history.ts'), S = await today('saved-places.ts'), J = await today('saved-journeys.ts'), L = await today('shared-journey.ts');
  let t = NOW;
  for (const p of all) H.record({ k: 'p', p: kept(p) }, t += 60e3);
  H.record({ k: 'j', from: kept(P.bern), to: kept(P.berlin) }, t += 60e3);
  H.record({ k: 'j', from: kept(P.muenchen), to: kept(P.wien) }, t += 60e3);
  S.setRole('home', kept(P.berlin), NOW);
  S.setRole('work', kept(P.zurich), NOW + 1);
  S.addFav(kept(P.wien), NOW + 2);
  const trips: [Place, Place][] = [[P.bern, P.berlin], [P.muenchen, P.wien], [P.wien, P.zurich], [P.berlin, P.house]];
  for (const [i, [from, to]] of trips.entries()) J.add({ ...trip(from, to, { description: DESCRIPTION }), rides: RIDES.replace('1.12.R', `1.${12 + i}.R`) }, AT, AT + 4860 + i, NOW);
  const wrote = { history: H.list().length, places: S.list().length, journeys: J.list(NOW).length };
  check(wrote.history === all.length + 2 && wrote.places === 3 && wrote.journeys === trips.length, `today's build kept ${JSON.stringify(wrote)}`);
  const links = trips.map(([from, to]) => new URL(L.sharedJourneyUrl(PAGE, trip(from, to))).hash);
  const ids = (list: { p?: { kanteId?: string }; from?: { kanteId?: string }; to?: { kanteId?: string } }[]) =>
    list.map((e) => [e.p?.kanteId, e.from?.kanteId, e.to?.kanteId].filter(Boolean).join('>')).sort().join(' ');
  const raw = new Map(s.data);
  for (const [name, c] of Object.entries(COMMITS)) {
    // (each build on a copy: one that tidied what it read would not spoil the next one's reading)
    const mine = storage();
    for (const [k, v] of raw) mine.setItem(k, v);
    const has = (f: string) => fs.existsSync(path.join(sourceOf(c), f));
    console.log(`${c} (${name})`);
    if (has('search-history.ts')) {
      const h = await load(c, 'search-history.ts');
      check(h.list().length === wrote.history && ids(h.list()) === ids(H.list()), 'the search history: every entry, with its station');
    }
    if (has('saved-places.ts')) {
      const p = await load(c, 'saved-places.ts');
      check(p.list().length === wrote.places && ids(p.list()) === ids(S.list()) && p.get('home')?.p.kanteId === P.berlin.kanteId, 'saved places: Home in Berlin, Work, the star');
    }
    if (has('saved-journeys.ts')) {
      const j = await load(c, 'saved-journeys.ts');
      const l = j.list(NOW);
      check(l.length === wrote.journeys && l.map((e: { j: { to: { kanteId?: string } } }) => e.j.to.kanteId).join() === J.list(NOW).map((e: { j: { to: { kanteId?: string } } }) => e.j.to.kanteId).join(), 'saved journeys: all four, their ends');
    }
    if (has('shared-journey.ts')) {
      const l = await load(c, 'shared-journey.ts');
      const read = links.map((h) => l.readSharedJourney(h));
      if (name === 'journeyLink') check(read.every((r) => r === null), "'#r=' links: not known to this build yet (it opens the map)");
      else check(read.every((r, i) => r && r.to.kanteId === (trips[i][1].kanteId?.startsWith('st:') ? trips[i][1].kanteId : undefined) && r.to.title === trips[i][1].title), "'#r=' links: the trip, to the station by its id");
    }
    // and it left what it read as it was (nothing rewritten that today's build could not read again)
    check([...raw].every(([k, v]) => mine.getItem(k) === v), 'what is kept is as it was');
  }
  console.log(bad ? `${bad} failed` : 'every earlier build reads what today\'s writes');
  process.exit(bad ? 1 : 0);
}

await (cmd === 'make' ? make() : back());
