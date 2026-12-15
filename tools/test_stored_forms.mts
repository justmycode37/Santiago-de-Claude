// Nothing saved breaks (docs/storage.md, "Links and saved journeys across timetables"): what earlier builds of the app wrote still opens with
// today's code, and what is written from now on can hold a station of Germany or Austria. The earlier builds' forms
// are in tools/fixtures/stored-forms.json, made by their own code (tools/fixtures/stored-forms.mts make): the shared links
// ('#journey=', '#r=', the journey the engine keeps for '#s='), the search history, the saved places and the saved
// journeys. Offline; exit code 1 on any failure.
//
//   node tools/test_stored_forms.mts
import fs from 'node:fs';
import { create, fromBinary, toBinary } from '@bufbuild/protobuf';
import { SharedJourneySchema } from '../src/gen/kante/v1/engine_pb.js';
import * as H from '../src/search-history.ts';
import * as S from '../src/saved-places.ts';
import { recentOf, recentShortcuts } from '../src/recent-shortcuts.ts';
import { useBackend } from '../src/store.ts';
import { countryOf, engineIdOf, isStationId, sameStation, stopKeyOf, uicOf } from '../src/station-id.ts';

// (by their addresses, as test_shared_journey.mts: the type checks would follow their types into the page's modules)
const L = await import(new URL('../src/shared-journey.ts', import.meta.url).href);
const J = await import(new URL('../src/saved-journeys.ts', import.meta.url).href);
const { boardOf } = await import(new URL('../src/board-link.ts', import.meta.url).href);

let passed = 0, failed = 0;
const check = (ok: unknown, what: string) => { if (ok) passed++; else failed++; if (!ok) console.log(`  FAIL  ${what}`); };
const eq = (a: unknown, b: unknown, what: string) => check(JSON.stringify(a) === JSON.stringify(b), `${what}: ${JSON.stringify(a)} is not ${JSON.stringify(b)}`);

type Form = { form: string; commit: string; what: string; value: string };
const kept: { page: string; at: number; now: number; rides: string; forms: Form[] } = JSON.parse(fs.readFileSync(new URL('./fixtures/stored-forms.json', import.meta.url), 'utf8'));
const of = (form: string) => kept.forms.filter((f) => f.form === form);

class MemoryStorage {
  data = new Map<string, string>();
  getItem(k: string) { return this.data.has(k) ? this.data.get(k)! : null; }
  setItem(k: string, v: string) { this.data.set(k, String(v)); }
  removeItem(k: string) { this.data.delete(k); }
}
const holding = (name: string, value: string) => { const s = new MemoryStorage(); s.setItem(name, value); useBackend(s); H.rememberWhen(() => true); return s; };

// The places of the forms: what each is known by. A station's id is the reference engine's, and goes back to the
// engine as it is kept (engineIdOf(): test_station_requests.mts has the requests).
const STATION: Record<string, string | undefined> = {
  'Bern': 'st:Parentch:1:sloid:7000', 'Zürich HB': 'st:Parentch:1:sloid:3000', 'Bern, Zytglogge': 'st:Parentch:1:sloid:7110',
  'Konstanz': 'st:Parent8014586', 'Konstanz, Bahnhof': 'st:Parentch:1:sloid:1101535', 'Basel Bad Bf': 'st:Parentch:1:sloid:90',
};
const OTHER: Record<string, string | undefined> = { 'Bundesplatz 3': 'addr:3891522', 'Kunsthaus': 'poi:15072510', 'Bad': 'poi:1306031280485316371', 'Kramgasse 49': undefined };
const idOf = (title: string) => STATION[title] ?? OTHER[title];
/** What the trip planner sends for a kept place: a station's id, nothing for any other place (its position goes). */
const sent = (id: string | undefined) => engineIdOf(id) ?? undefined;
for (const [title, id] of Object.entries(STATION)) eq(sent(id), id, `${title}: its kept id goes to the engine as it is`);
for (const [title, id] of Object.entries(OTHER)) eq(sent(id), undefined, `${title}: no station, no id sent`);
eq([uicOf(STATION.Bern), uicOf(STATION.Konstanz), uicOf(STATION['Konstanz, Bahnhof']), uicOf(STATION['Basel Bad Bf'])], ['8507000', null, null, '8500090'],
  'the Swiss services\' number: only of a station with one');
eq([countryOf(STATION.Bern), countryOf(STATION.Konstanz)], ['ch', 'de'], 'the country an id says');

// ---------------------------------------------------------------- shared links
console.log('shared links');
check(of('#journey=').length === 6 && of('#r=').length === 12 && of('#s= record').length === 4, 'the forms are all there');
for (const f of [...of('#journey='), ...of('#r=')]) {
  const s = L.readSharedJourney(f.value);
  const name = `${f.form} of ${f.commit}, ${f.what}`;
  check(s, `${name}: opens`);
  if (!s) continue;
  // the first links held the place's id whatever it was; '#r=' holds a station's only
  const want = f.form === '#journey=' ? idOf(s.to.title) : STATION[s.to.title];
  eq(s.to.kanteId, want, `${name}: the destination's id`);
  eq(sent(s.to.kanteId), STATION[s.to.title], `${name}: what is asked of the engine`);
  eq([s.mode, s.at], ['dep', kept.at], `${name}: when`);
  check(f.form === '#journey=' ? s.rides === kept.rides : s.rides === L.ridesKey(kept.rides) && L.sameRides(kept.rides, s.rides), `${name}: the same rides are found again`);
  check(Math.abs(s.to.lngLat[0]) > 7 && Math.abs(s.to.lngLat[1]) > 46 && s.from.title, `${name}: both ends, with their positions`);
  // written again today, a '#r=' link is the same link (the first ones had coordinates to a metre: the same digits)
  if (f.form === '#r=') eq(new URL(L.sharedJourneyUrl(kept.page, s)).hash, f.value, `${name}: written again, the same link`);
  // and it can be saved as a journey of yours
}
for (const f of of('#s= record')) {
  const s = L.sharedFromRecord(fromBinary(SharedJourneySchema, Buffer.from(f.value, 'base64')));
  const name = `the engine's record of ${f.commit}, ${f.what}`;
  check(s, `${name}: opens`);
  if (!s) continue;
  eq(s.to.kanteId, idOf(s.to.title), `${name}: the destination's id`);
  eq(s.from.kanteId, idOf(s.from.title), `${name}: the start's id`);
  eq(sent(s.to.kanteId), STATION[s.to.title], `${name}: what is asked of the engine`);
  eq(Buffer.from(toBinary(SharedJourneySchema, create(SharedJourneySchema, L.shareRecord(s)))).toString('base64'), f.value, `${name}: kept again, the same record`);
}

// ---- a station of Germany or Austria in a link written from now on
const BERLIN = { title: 'Berlin Hbf', subtitle: 'Train', lngLat: [13.369545, 52.525592] as [number, number], kanteId: 'st:de:11000:900003201' };
const WIEN = { title: 'Wien Hbf', subtitle: 'Train', lngLat: [16.375864, 48.185507] as [number, number], kanteId: 'st:at:49:1349' };
const BERN = { title: 'Bern', subtitle: 'Train', lngLat: [7.439129, 46.948831] as [number, number], kanteId: 'st:Parentch:1:sloid:7000' };
// (ids of the forms docs/engine-contract.md ("Station ids") allows: a registry key, a feed's prefix before an id that is none, and
// what a feed may put into an id)
const IDS = ['st:de:11000:900003201', 'st:at:49:1349', 'st:de:09162:6', 'st:de:08335:6554', 'st:delfi:000320009527', 'st:oebb:Pat:49:1349',
  'st:de:14625:7001_G', 'st:delfi:NL:S:8400058', 'st:wl:60 20 1', 'st:delfi:a~b+c%d/e&f#g'];
for (const id of IDS) {
  const j = { from: BERN, to: { ...BERLIN, kanteId: id }, mode: 'arr', at: kept.at, rides: kept.rides };
  const link = new URL(L.sharedJourneyUrl(kept.page, j)).hash;
  const s = L.readSharedJourney(link);
  // (an id with a space in it names no station to station-id.ts: the trip goes to the place, as to an address)
  const station = isStationId(id);
  eq(s?.to.kanteId, station ? id : undefined, `'#r=' with ${id}`);
  check(!/\s/.test(link) && link.split('~').length === 11, `'#r=' with ${id}: one word of eleven fields`);
  eq(L.sharedFromRecord(fromBinary(SharedJourneySchema, toBinary(SharedJourneySchema, create(SharedJourneySchema, L.shareRecord(j)))))?.to.kanteId, id, `the engine's record with ${id}`);
  check(id.length <= 80, `${id}: within what the history keeps of an id (80), and the engine of a shared journey's (120)`);
  if (station) eq(sent(id), id, `${id}: asked of the engine as it is`);
}
eq(L.readSharedJourney(new URL(L.sharedJourneyUrl(kept.page, { from: BERLIN, to: WIEN, mode: 'dep', at: kept.at, rides: '' })).hash),
  { from: { title: 'Berlin Hbf', lngLat: BERLIN.lngLat, subtitle: 'Train' }, to: { title: 'Wien Hbf', lngLat: WIEN.lngLat, kanteId: WIEN.kanteId, subtitle: 'Train' }, mode: 'dep', at: kept.at, rides: '' },
  'Berlin to Wien: the whole link');

// ---------------------------------------------------------------- the search history
console.log('the search history');
const place = (p: { title: string; subtitle?: string; lngLat: [number, number]; kanteId?: string }): H.HistoryPlace =>
  ({ title: p.title, sub: p.subtitle || '', kind: 'train', origin: 'kante', ll: p.lngLat, ...(p.kanteId ? { kanteId: p.kanteId } : {}) });
for (const f of of('search-history-v1')) {
  const name = `search-history-v1 of ${f.commit}`;
  const s = holding('search-history-v1', f.value);
  const was = JSON.parse(f.value).items as H.HistoryEntry[];
  const list = H.list();
  eq(list.length, 13, `${name}: every entry`);
  eq(list.map((e) => e.id).sort(), was.map((e) => e.id).sort(), `${name}: the same entries`);
  for (const e of list) {
    for (const p of e.k === 'p' ? [e.p] : e.k === 'j' ? [e.from, e.to] : []) {
      eq(p.kanteId, idOf(p.title), `${name}: ${p.title} with its id`);
      eq(sent(p.kanteId), STATION[p.title], `${name}: ${p.title}, what is asked of the engine`);
    }
  }
  eq(H.entryTitle(H.frequent(3, [], undefined, kept.now + 2 * 3600e3)[0]), 'Bern', `${name}: what was used twice is frequent`);
  eq(s.getItem('search-history-v1'), f.value, `${name}: reading leaves it as it was`);
  // the Android app's shortcuts name an entry by its id
  const cut = recentShortcuts();
  check(cut.length === 2 && cut.every((c) => recentOf(c.link) === c.id && list.some((e) => e.id === c.id)), `${name}: a shortcut's link names its entry`);
  // a place picked again is the entry it was (also under another spelling of its station), not a second one
  H.record({ k: 'p', p: place(BERN) }, kept.now + 5 * 3600e3);
  H.record({ k: 'p', p: { ...place(BERN), kanteId: 'st:8507000' } }, kept.now + 6 * 3600e3);
  eq(H.list().length, 13, `${name}: Bern picked again is the entry it was`);
  eq(H.list()[0].k === 'p' && (H.list()[0] as { p: H.HistoryPlace }).p.kanteId, 'st:8507000', `${name}: with the id it was picked by`);
  // stations of Germany and Austria beside them
  H.record({ k: 'p', p: place(BERLIN) }, kept.now + 7 * 3600e3);
  H.record({ k: 'j', from: place(BERLIN), to: place(WIEN) }, kept.now + 8 * 3600e3);
  const now = H.list();
  eq(now.length, 15, `${name}: two more entries`);
  check(now[0].k === 'j' && now[0].from.kanteId === BERLIN.kanteId && now[0].to.kanteId === WIEN.kanteId, `${name}: Berlin to Wien kept with both ids`);
  // what is written is the form it was: the same fields, nothing an earlier build would not read
  const written = JSON.parse(s.getItem('search-history-v1')!);
  eq(Object.keys(written), ['v', 'items'], `${name}: the same envelope`);
  eq(written.v, 1, `${name}: the same version`);
  check(written.items.every((e: Record<string, unknown>) => Object.keys(e).every((k) => ['k', 'p', 'from', 'to', 'key', 'label', 'query', 'id', 't', 's'].includes(k))), `${name}: the same fields`);
  const before = new Map(was.map((e) => [e.id, e]));
  check(written.items.filter((e: H.HistoryEntry) => before.has(e.id) && e.id !== list[0].id).every((e: H.HistoryEntry) => JSON.stringify(e) === JSON.stringify(before.get(e.id))),
    `${name}: the entries not touched are as they were, byte for byte`);
}
// (an id longer than the history keeps: the place stays, found by its position, without the id)
holding('search-history-v1', '{"v":1,"items":[]}');
H.record({ k: 'p', p: { ...place(BERLIN), kanteId: 'st:' + 'x'.repeat(90) } }, kept.now);
check(H.list().length === 1 && H.list()[0].k === 'p' && !(H.list()[0] as { p: H.HistoryPlace }).p.kanteId, 'an id of more than 80 characters: the place is kept, by its position');

// ---------------------------------------------------------------- saved places
console.log('saved places');
for (const f of of('saved-places-v1')) {
  const name = `saved-places-v1 of ${f.commit}`;
  const s = holding('saved-places-v1', f.value);
  const list = S.list();
  eq(list.map((e) => [e.role, e.p.title, e.p.kanteId]), [['home', 'Kramgasse 49', undefined], ['work', 'Zürich HB', STATION['Zürich HB']], ['fav', 'Konstanz', STATION.Konstanz],
    ['fav', 'Bern, Zytglogge', STATION['Bern, Zytglogge']], ['fav', 'Kunsthaus', OTHER.Kunsthaus], ['fav', 'Bundesplatz 3', OTHER['Bundesplatz 3']]], `${name}: Home, Work and the starred`);
  eq(s.getItem('saved-places-v1'), f.value, `${name}: reading leaves it as it was`);
  // a search result of the same station is known as the saved one, in any spelling of its id
  check(S.find({ title: 'Zürich HB', ll: [8.54021, 47.37818], kanteId: 'st:Parentch:1:sloid:3000' })?.role === 'work', `${name}: Zürich HB is Work`);
  check(S.find({ title: 'Zurich main station', ll: [8.6, 47.4], kanteId: 'st:8503000' })?.role === 'work', `${name}: also by its number`);
  check(S.find({ title: 'Konstanz', ll: [9.17731, 47.65875], kanteId: 'st:Parent8014586' })?.role === 'fav', `${name}: Konstanz is starred`);
  check(!S.find({ title: 'Konstanz', ll: [9.2, 47.7], kanteId: 'st:de:08335:6554' }), `${name}: another id of another place is not`);
  // Home moves to Berlin, Wien is starred: kept beside the others, in the form it was
  check(S.setRole('home', place(BERLIN), kept.now + 1000) && S.addFav(place(WIEN), kept.now + 2000), `${name}: Home in Berlin, Wien starred`);
  eq([S.get('home')?.p.kanteId, S.get('work')?.p.kanteId, S.list().length], [BERLIN.kanteId, STATION['Zürich HB'], 7], `${name}: and Work as it was`);
  const written = JSON.parse(s.getItem('saved-places-v1')!);
  check(written.v === 1 && written.items.every((e: Record<string, unknown>) => Object.keys(e).every((k) => ['id', 'role', 'p', 'name', 't'].includes(k))), `${name}: the same form`);
}

// ---------------------------------------------------------------- saved journeys
console.log('saved journeys');
for (const f of of('saved-journeys-v1')) {
  const name = `saved-journeys-v1 of ${f.commit}`;
  const s = holding('saved-journeys-v1', f.value);
  const list = J.list(kept.now) as { id: string; j: { from: { title: string; kanteId?: string }; to: { title: string; kanteId?: string }; rides: string; description?: string } }[];
  eq(list.length, 6, `${name}: every journey`);
  for (const e of list) {
    eq([e.j.from.kanteId, e.j.to.kanteId], [idOf(e.j.from.title), idOf(e.j.to.title)], `${name}: ${e.j.from.title} to ${e.j.to.title}, both ids`);
    eq(sent(e.j.to.kanteId), STATION[e.j.to.title], `${name}: to ${e.j.to.title}, what is asked of the engine`);
    check(e.j.rides.includes('|') && e.j.description, `${name}: its rides and what it was`);
    // the journey on show is known as the saved one: by its rides and ends, the start a station in any spelling
    check(J.find({ ...e.j, from: { ...e.j.from, lngLat: [0, 0], kanteId: e.j.from.kanteId && stopKeyOf(e.j.from.kanteId) !== e.j.from.kanteId ? 'st:' + stopKeyOf(e.j.from.kanteId) : e.j.from.kanteId } }, kept.now)?.id === e.id
      || !isStationId(e.j.from.kanteId), `${name}: ${e.j.from.title} to ${e.j.to.title} is found again from another spelling of its start`);
  }
  eq(s.getItem('saved-journeys-v1'), f.value, `${name}: reading leaves it as it was`);
  const trip = { from: BERLIN, to: WIEN, mode: 'dep', at: kept.at, rides: 'delfi:2714_3|2026-12-10|0|9', description: '10:01 – 18:02 · ICE 93\n10:01 Berlin Hbf → 18:02 Wien Hbf · ICE 93' };
  check(J.add(trip, kept.at, kept.at + 8 * 3600, kept.now), `${name}: Berlin to Wien saved beside them`);
  eq((J.list(kept.now) as typeof list).length, 7, `${name}: seven now`);
  eq(J.find(trip, kept.now)?.j.to.kanteId, WIEN.kanteId, `${name}: with its station`);
  const written = JSON.parse(s.getItem('saved-journeys-v1')!);
  const was = new Map((JSON.parse(f.value).items as { id: string }[]).map((e) => [e.id, e]));
  check(written.v === 1 && written.items.filter((e: { id: string }) => was.has(e.id)).every((e: { id: string }) => JSON.stringify(e) === JSON.stringify(was.get(e.id))), `${name}: those kept before are as they were, byte for byte`);
}
check(sameStation('st:Parentch:1:sloid:7000', 'st:8507000') && !sameStation('st:Parent8014586', 'st:Parentch:1:sloid:1101535'), 'Konstanz and its bus stop are two stations');

// ---------------------------------------------------------------- links into the app
console.log('links into the app');
eq(boardOf('#go=board&id=8507000'), '8507000', 'a widget placed before: its stop by number');
eq(boardOf('#go=board&id=8591187'), '8591187', 'any Swiss number');
eq(boardOf('#go=board&id=st:de:11000:900003201'), 'st:de:11000:900003201', 'a German station by its id');
eq(boardOf('#go=board&id=st%3Ade%3A11000%3A900003201'), 'st:de:11000:900003201', 'the same, escaped');
eq(boardOf('#go=board&id=st:at:49:1349'), 'st:at:49:1349', 'an Austrian one');
eq(boardOf('#go=board&id=st:Parent8014586'), 'st:Parent8014586', 'a station abroad of the Swiss timetable');
eq(boardOf('#go=board&id=st:Parentch:1:sloid:7000'), '8507000', 'a Swiss station by its engine id: the stop the number names');
eq(boardOf('#go=board&id=st%3Adelfi%3Aa~b%2Bc'), 'st:delfi:a~b+c', 'whatever a feed puts in an id');
for (const bad of ['#go=board', '#go=board&id=', '#go=board&id=850700', '#go=board&id=addr:1', '#go=board&id=st:', '#go=board&id=st:a%20b', '#go=board&id=st:%E0%A4%A', '#go=board&id=8507000&x=1',
  '#go=board&id=st:' + 'x'.repeat(200)]) eq(boardOf(bad), null, bad);

console.log(`\n${passed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
