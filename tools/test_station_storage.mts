// Tests for src/station-id.ts and compatibility with stored forms (tools/fixtures/stored-forms.json).
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { create, fromBinary, toBinary } from '@bufbuild/protobuf';
import { SharedJourneySchema } from '../src/gen/kante/v1/engine_pb.js';
import * as H from '../src/search-history.ts';
import * as S from '../src/saved-places.ts';
import { recentOf, recentShortcuts } from '../src/recent-shortcuts.ts';
import {
  boardOf, countryOf, engineIdOf, engineIdsOf, isStation, isStationId, registryKeyOf,
  sameStation, spellingsOf, stationId, stationOfUic, stopKeyOf, uicOf,
} from '../src/station-id.ts';
import { BERLIN_ID, BERN_ID, WIEN_ID, checkDeep, checkEq, checkFn, checkFnN, memStore } from './dach-test-helpers.mts';

// (by their addresses, as test_shared_journey.mts: the type checks would follow their types into the page's modules)
const L = await import(new URL('../src/shared-journey.ts', import.meta.url).href);
const J = await import(new URL('../src/saved-journeys.ts', import.meta.url).href);

// ---- station-id.ts ----
{
  for (const [want, list] of [
    [BERN_ID, [BERN_ID, 'st:8507000', '8507000', 8507000, 'ch:1:sloid:7000', 'st:ch:1:sloid:7000', 'Parentch:1:sloid:7000', 'ch:1:sloid:7000:4:7', 'ch:1:sloid:7000_gen:missingSLOID_pf:1', ' 8507000 ', '08507000']],
    [BERLIN_ID, [BERLIN_ID, 'de:11000:900003201', 'de:11000:900003201:2:8', 'de:11000:900003201::1', 'de:11000:900003201_G', 'st:de:11000:900003201_G']],
    [WIEN_ID, [WIEN_ID, 'at:49:1349', 'at:49:1349:0:1', 'Pat:49:1349', 'st:Pat:49:1349']],
    ['st:Parent8014584', ['st:Parent8014584', '8014584', 'st:8014584']], ['st:someFeedsOwnId_17', ['st:someFeedsOwnId_17']],
    [null, [null, undefined, '', '  ', 'addr:123', 'poi:n42', '46.9,7.4', 'Bern', 'de:11000', 123, 'st:', 'st: x', 85070000]],
  ] as const) for (const raw of list) assert.strictEqual(stationId(raw), want, `stationId(${JSON.stringify(raw)})`);

  for (const id of [BERN_ID, 'st:ch:1:sloid:91187', 'st:Parent8014586', 'st:Parentch:1:sloid:1101535', BERLIN_ID, WIEN_ID, 'st:Pat:49:1349', 'st:someFeedsOwnId_17', 'st:test']) assert.strictEqual(engineIdOf(id), id, `engineIdOf(${id})`);
  for (const raw of [null, undefined, '', 'addr:123', 'poi:n42', 'st:', 'st: x', 'Bern']) checkEq([[engineIdOf(raw), null, `engineIdOf(${raw})`], [isStation(raw), false, `isStation(${raw})`]]);
  for (const x of [BERN_ID, 'st:test', 8507000, BERLIN_ID]) assert.strictEqual(isStation(x), true, `isStation(${JSON.stringify(x)})`);

  checkFn(uicOf, [[BERN_ID, '8507000'], ['st:8507000', '8507000'], [8507000, '8507000'], ['ch:1:sloid:7000', '8507000'], [BERLIN_ID, null], [WIEN_ID, null], ['8014584', null]], 'uicOf');
  checkFn(stationOfUic, [['8507000', BERN_ID], [8507000, BERN_ID], ['8014584', null], ['x', null], [null, null]], 'stationOfUic');
  checkFnN(sameStation, [[['st:8507000', BERN_ID], true], [[8507000, 'ch:1:sloid:7000'], true], [[BERN_ID, 'st:Parentch:1:sloid:7001'], false], [[null, null], false], [['x', 'x'], false]], 'sameStation');
  checkFn(countryOf, [[8507000, 'ch'], [BERLIN_ID, 'de'], ['at:49:1349:0:1', 'at'], ['8014584', 'de'], ['st:Parent8101236', 'at'], [8727100, 'fr'], [8300046, 'it'], ['st:someFeedsOwnId_17', null]], 'countryOf');
  checkFn(registryKeyOf, [['st:8507000', 'ch:1:sloid:7000'], [BERLIN_ID, 'de:11000:900003201'], ['at:49:1349:0:1', 'at:49:1349'], ['8014584', null], ['st:someFeedsOwnId_17', null]], 'registryKeyOf');
  checkFn(engineIdOf, [['st:8507000', BERN_ID], ['8507000', BERN_ID], [8507000, BERN_ID], ['ch:1:sloid:7000', BERN_ID], ['de:11000:900003201:2:8', BERLIN_ID], ['st:8014584', 'st:Parent8014584']], 'engineIdOf');
  checkFn(isStationId, [[BERN_ID, true], [BERLIN_ID, true], ['st:ch:1:sloid:91187', true], ['ch:1:sloid:7000', false], ['addr:1', false], ['st:', false], [undefined, false]], 'isStationId');
  checkFn(stopKeyOf, [[BERN_ID, '8507000'], ['st:8507000', '8507000'], ['8507000', '8507000'], ['st:ch:1:sloid:91187', '8591187'], [BERLIN_ID, BERLIN_ID], ['st:Parent8014586', 'st:Parent8014586'], ['st:Parentch:1:sloid:1101535', 'st:Parentch:1:sloid:1101535'], [null, ''], ['', ''], ['x1', 'x1']], 'stopKeyOf');
  checkFn(spellingsOf, [['8507000', [BERN_ID, 'st:8507000', '8507000']], [BERLIN_ID, [BERLIN_ID]], ['', []]], 'spellingsOf');
  checkFn(engineIdsOf, [['8507000', [BERN_ID, 'st:ch:1:sloid:7000']], [8507000, [BERN_ID, 'st:ch:1:sloid:7000']], [BERLIN_ID, [BERLIN_ID]], ['st:Parent8014586', ['st:Parent8014586']], ['st:ch:1:sloid:91187', ['st:ch:1:sloid:91187']], ['', []], ['addr:1', []], [null, []]], 'engineIdsOf');

  const oldUic = (s: string | null | undefined) => { const m = /^st:Parentch:1:sloid:(\d{1,5})$/.exec(s || ''); return m ? String(8500000 + Number(m[1])) : null; };
  const oldId = (u: string | number) => { const n = Number(u); return n > 8500000 && n < 8600000 ? 'st:Parentch:1:sloid:' + (n - 8500000) : null; };
  for (const id of [BERN_ID, 'st:Parentch:1:sloid:1', 'st:Parentch:1:sloid:99999', 'st:Parent8014584', 'st:ch:1:sloid:91187', BERLIN_ID, WIEN_ID, 'addr:123', 'poi:n1', '', null, undefined]) {
    if (oldUic(id) !== null) assert.strictEqual(uicOf(id), oldUic(id), `legacy uicOf ${id}`);
    else if (!String(id).startsWith('st:ch:1:sloid:')) assert.strictEqual(uicOf(id), null, `legacy uicOf null ${String(id)}`);
  }
  for (const u of [8507000, '8503000', 8500001, 8599999, 8014584, 8600000, 8500000, 'x', 0]) assert.strictEqual(stationOfUic(u), oldId(u), `legacy stationIdOf ${u}`);
  for (const id of [BERN_ID, BERLIN_ID, WIEN_ID, 'st:Parent8014586']) checkEq([[sameStation(stopKeyOf(id), id), true, `stopKeyOf round-trip ${id}`], [engineIdsOf(stopKeyOf(id))[0], id, `engineIdsOf(${id})[0]`]]);
}

// ---- stored forms compatibility ----
type Form = { form: string; commit: string; what: string; value: string };
const kept: { page: string; at: number; now: number; rides: string; forms: Form[] } = JSON.parse(fs.readFileSync(new URL('./fixtures/stored-forms.json', import.meta.url), 'utf8'));
const ofForm = (form: string) => kept.forms.filter((f) => f.form === form);
const hold = (k: string, v: string) => { const s = memStore({ [k]: v }); H.rememberWhen(() => true); return s; };

const STATION: Record<string, string | undefined> = { Bern: BERN_ID, 'Zürich HB': 'st:Parentch:1:sloid:3000', 'Bern, Zytglogge': 'st:Parentch:1:sloid:7110', Konstanz: 'st:Parent8014586', 'Konstanz, Bahnhof': 'st:Parentch:1:sloid:1101535', 'Basel Bad Bf': 'st:Parentch:1:sloid:90' };
const OTHER: Record<string, string | undefined> = { 'Bundesplatz 3': 'addr:3891522', Kunsthaus: 'poi:15072510', Bad: 'poi:1306031280485316371', 'Kramgasse 49': undefined };
const idOf = (t: string) => STATION[t] ?? OTHER[t], sent = (id?: string) => engineIdOf(id) ?? undefined;
for (const [t, id] of Object.entries(STATION)) assert.strictEqual(sent(id), id, `${t}: verbatim`);
for (const [t, id] of Object.entries(OTHER)) assert.strictEqual(sent(id), undefined, `${t}: undefined`);
checkEq([
  [uicOf(STATION.Bern), '8507000', 'uicOf Bern'], [uicOf(STATION.Konstanz), null, 'uicOf Konstanz'], [uicOf(STATION['Konstanz, Bahnhof']), null, 'uicOf 6-digit sloid'],
  [uicOf(STATION['Basel Bad Bf']), '8500090', 'uicOf Basel Bad Bf'], [countryOf(STATION.Bern), 'ch', 'countryOf Bern'], [countryOf(STATION.Konstanz), 'de', 'countryOf Konstanz'],
  [ofForm('#journey=').length, 6, '6 #journey='], [ofForm('#r=').length, 12, '12 #r='], [ofForm('#s= record').length, 4, '4 #s= record'],
  [sameStation(BERN_ID, 'st:8507000'), true, 'Bern spellings match'], [sameStation(STATION.Konstanz, STATION['Konstanz, Bahnhof']), false, 'Konstanz & bus stop distinct'],
]);

const BERN = { title: 'Bern', subtitle: 'Train', lngLat: [7.439129, 46.948831] as [number, number], kanteId: BERN_ID };
const BERLIN = { title: 'Berlin Hbf', subtitle: 'Train', lngLat: [13.369545, 52.525592] as [number, number], kanteId: BERLIN_ID };
const WIEN = { title: 'Wien Hbf', subtitle: 'Train', lngLat: [16.375864, 48.185507] as [number, number], kanteId: WIEN_ID };
const historyPlace = (p: typeof BERN): H.HistoryPlace => ({ title: p.title, sub: p.subtitle, kind: 'train', origin: 'kante', ll: p.lngLat, kanteId: p.kanteId });

for (const f of [...ofForm('#journey='), ...ofForm('#r=')]) {
  const name = `${f.form} ${f.commit} ${f.what}`, s = L.readSharedJourney(f.value);
  assert.ok(s, `${name}: opens`);
  checkEq([
    [s.to.kanteId, f.form === '#journey=' ? idOf(s.to.title) : STATION[s.to.title], `${name}: to.kanteId`], [sent(s.to.kanteId), STATION[s.to.title], `${name}: sent id`],
    [s.mode, 'dep', `${name}: mode`], [s.at, kept.at, `${name}: timestamp`], [Math.abs(s.to.lngLat[0]) > 7 && Math.abs(s.to.lngLat[1]) > 46 && !!s.from.title, true, `${name}: endpoints`],
    ...(f.form === '#journey=' ? [[s.rides, kept.rides, `${name}: rides`] as const] : [[s.rides, L.ridesKey(kept.rides), `${name}: ridesKey`] as const, [L.sameRides(kept.rides, s.rides), true, `${name}: sameRides`] as const, [new URL(L.sharedJourneyUrl(kept.page, s)).hash, f.value, `${name}: #r= round-trip`] as const]),
  ]);
}
for (const f of ofForm('#s= record')) {
  const name = `#s= ${f.commit} ${f.what}`, s = L.sharedFromRecord(fromBinary(SharedJourneySchema, Buffer.from(f.value, 'base64')));
  assert.ok(s, `${name}: opens`);
  checkEq([
    [s.from.kanteId, idOf(s.from.title), `${name}: from.kanteId`], [s.to.kanteId, idOf(s.to.title), `${name}: to.kanteId`], [sent(s.to.kanteId), STATION[s.to.title], `${name}: sent id`],
    [Buffer.from(toBinary(SharedJourneySchema, create(SharedJourneySchema, L.shareRecord(s)))).toString('base64'), f.value, `${name}: record round-trip`],
  ]);
}
for (const id of [BERLIN_ID, WIEN_ID, 'st:de:09162:6', 'st:de:08335:6554', 'st:delfi:000320009527', 'st:oebb:Pat:49:1349', 'st:de:14625:7001_G', 'st:delfi:NL:S:8400058', 'st:wl:60 20 1', 'st:delfi:a~b+c%d/e&f#g']) {
  const j = { from: BERN, to: { ...BERLIN, kanteId: id }, mode: 'arr', at: kept.at, rides: kept.rides }, link = new URL(L.sharedJourneyUrl(kept.page, j)).hash, st = isStationId(id);
  checkEq([
    [L.readSharedJourney(link)?.to.kanteId, st ? id : undefined, `#r= ${id}`], [!/\s/.test(link) && link.split('~').length === 11 && id.length <= 80, true, `#r= format ${id}`],
    [L.sharedFromRecord(fromBinary(SharedJourneySchema, toBinary(SharedJourneySchema, create(SharedJourneySchema, L.shareRecord(j)))))?.to.kanteId, id, `#s= ${id}`],
    ...(st ? [[sent(id), id, `sent(${id})`] as const] : []),
  ]);
}
assert.deepStrictEqual(
  L.readSharedJourney(new URL(L.sharedJourneyUrl(kept.page, { from: BERLIN, to: WIEN, mode: 'dep', at: kept.at, rides: '' })).hash),
  { from: { title: 'Berlin Hbf', lngLat: BERLIN.lngLat, kanteId: undefined, subtitle: 'Train' }, to: { title: 'Wien Hbf', lngLat: WIEN.lngLat, kanteId: WIEN_ID, subtitle: 'Train' }, mode: 'dep', at: kept.at, rides: '', description: undefined, options: undefined, core: undefined },
  'Berlin -> Wien full link round-trip',
);

for (const f of ofForm('search-history-v1')) {
  const name = `search-history-v1 ${f.commit}`, s = hold('search-history-v1', f.value);
  const was = JSON.parse(f.value).items as H.HistoryEntry[], list = H.list(), cut = recentShortcuts();
  assert.strictEqual(s.getItem('search-history-v1'), f.value, `${name}: read leaves storage untouched`);
  for (const e of list) for (const p of e.k === 'p' ? [e.p] : e.k === 'j' ? [e.from, e.to] : []) checkEq([[p.kanteId, idOf(p.title), `${name}: ${p.title}`], [sent(p.kanteId), STATION[p.title], `${name}: ${p.title} sent`]]);
  H.record({ k: 'p', p: historyPlace(BERN) }, kept.now + 5 * 3600e3);
  H.record({ k: 'p', p: { ...historyPlace(BERN), kanteId: 'st:8507000' } }, kept.now + 6 * 3600e3);
  const afterDup = H.list();
  H.record({ k: 'p', p: historyPlace(BERLIN) }, kept.now + 7 * 3600e3);
  H.record({ k: 'j', from: historyPlace(BERLIN), to: historyPlace(WIEN) }, kept.now + 8 * 3600e3);
  const nowList = H.list(), written = JSON.parse(s.getItem('search-history-v1')!), before = new Map(was.map((e) => [e.id, e]));
  checkDeep([[list.map((e) => e.id).sort(), was.map((e) => e.id).sort(), `${name}: same ids`], [Object.keys(written), ['v', 'items'], `${name}: envelope`]]);
  checkEq([
    [list.length, 13, `${name}: 13 entries`], [H.entryTitle(H.frequent(3, [], undefined, kept.now + 2 * 3600e3)[0]), 'Bern', `${name}: frequent top`],
    [cut.length, 2, `${name}: 2 shortcuts`], [cut.every((c) => recentOf(c.link) === c.id && list.some((e) => e.id === c.id)), true, `${name}: shortcuts resolve`],
    [afterDup.length, 13, `${name}: deduplicates Bern`], [afterDup[0].k, 'p', `${name}: top place`], [(afterDup[0] as { p: H.HistoryPlace }).p.kanteId, 'st:8507000', `${name}: latest spelling`],
    [nowList.length, 15, `${name}: 2 DACH added`], [nowList[0].k, 'j', `${name}: top journey`],
    [nowList[0].k === 'j' ? nowList[0].from.kanteId : undefined, BERLIN_ID, `${name}: from Berlin`], [nowList[0].k === 'j' ? nowList[0].to.kanteId : undefined, WIEN_ID, `${name}: to Wien`],
    [written.v, 1, `${name}: v1`], [written.items.every((e: Record<string, unknown>) => Object.keys(e).every((k) => ['k', 'p', 'from', 'to', 'key', 'label', 'query', 'id', 't', 's'].includes(k))), true, `${name}: keys`],
    [written.items.filter((e: H.HistoryEntry) => before.has(e.id) && e.id !== list[0].id).every((e: H.HistoryEntry) => JSON.stringify(e) === JSON.stringify(before.get(e.id))), true, `${name}: untouched byte-identical`],
  ]);
}
hold('search-history-v1', '{"v":1,"items":[]}');
H.record({ k: 'p', p: { ...historyPlace(BERLIN), kanteId: 'st:' + 'x'.repeat(90) } }, kept.now);
checkEq([[H.list().length, 1, 'keeps entry when id > 80'], [H.list()[0].k, 'p', 'overlong entry is place'], [(H.list()[0] as { p: H.HistoryPlace }).p.kanteId, undefined, 'overlong id stripped']]);

for (const f of ofForm('saved-places-v1')) {
  const name = `saved-places-v1 ${f.commit}`, s = hold('saved-places-v1', f.value);
  assert.deepStrictEqual(S.list().map((e) => [e.role, e.p.title, e.p.kanteId]), [['home', 'Kramgasse 49', undefined], ['work', 'Zürich HB', STATION['Zürich HB']], ['fav', 'Konstanz', STATION.Konstanz], ['fav', 'Bern, Zytglogge', STATION['Bern, Zytglogge']], ['fav', 'Kunsthaus', OTHER.Kunsthaus], ['fav', 'Bundesplatz 3', OTHER['Bundesplatz 3']]], `${name}: loaded`);
  checkEq([
    [s.getItem('saved-places-v1'), f.value, `${name}: read untouched`], [S.find({ title: 'Zürich HB', ll: [8.54021, 47.37818], kanteId: STATION['Zürich HB'] })?.role, 'work', `${name}: work`],
    [S.find({ title: 'Zurich main station', ll: [8.6, 47.4], kanteId: 'st:8503000' })?.role, 'work', `${name}: work by UIC`],
    [S.find({ title: 'Konstanz', ll: [9.17731, 47.65875], kanteId: STATION.Konstanz })?.role, 'fav', `${name}: Konstanz`],
    [S.find({ title: 'Konstanz', ll: [9.2, 47.7], kanteId: 'st:de:08335:6554' }), null, `${name}: distinct id`],
    [!!(S.setRole('home', historyPlace(BERLIN), kept.now + 1000) && S.addFav(historyPlace(WIEN), kept.now + 2000)), true, `${name}: adds DACH`],
    [S.get('home')?.p.kanteId, BERLIN_ID, `${name}: home`], [S.get('work')?.p.kanteId, STATION['Zürich HB'], `${name}: work kept`], [S.list().length, 7, `${name}: 7 places`],
  ]);
  const written = JSON.parse(s.getItem('saved-places-v1')!);
  checkEq([[written.v, 1, `${name}: v1`], [written.items.every((e: Record<string, unknown>) => Object.keys(e).every((k) => ['id', 'role', 'p', 'name', 't'].includes(k))), true, `${name}: keys`]]);
}

for (const f of ofForm('saved-journeys-v1')) {
  const name = `saved-journeys-v1 ${f.commit}`, s = hold('saved-journeys-v1', f.value);
  const list = J.list(kept.now) as { id: string; j: { from: { title: string; kanteId?: string }; to: { title: string; kanteId?: string }; rides: string; description?: string } }[];
  checkEq([[list.length, 6, `${name}: 6 journeys`], [s.getItem('saved-journeys-v1'), f.value, `${name}: read untouched`]]);
  for (const e of list) {
    checkEq([[e.j.from.kanteId, idOf(e.j.from.title), `${name}: from`], [e.j.to.kanteId, idOf(e.j.to.title), `${name}: to`], [sent(e.j.to.kanteId), STATION[e.j.to.title], `${name}: sent`], [e.j.rides.includes('|') && !!e.j.description, true, `${name}: rides & desc`]]);
    if (isStationId(e.j.from.kanteId)) {
      const altId = stopKeyOf(e.j.from.kanteId) !== e.j.from.kanteId ? 'st:' + stopKeyOf(e.j.from.kanteId) : e.j.from.kanteId;
      assert.strictEqual(J.find({ ...e.j, from: { ...e.j.from, lngLat: [0, 0], kanteId: altId } }, kept.now)?.id, e.id, `${name}: alternate start spelling`);
    }
  }
  const trip = { from: BERLIN, to: WIEN, mode: 'dep', at: kept.at, rides: 'delfi:2714_3|2026-12-10|0|9', description: '10:01 – 18:02 · ICE 93\n10:01 Berlin Hbf → 18:02 Wien Hbf · ICE 93' };
  assert.ok(J.add(trip, kept.at, kept.at + 8 * 3600, kept.now), `${name}: adds Berlin->Wien`);
  const written = JSON.parse(s.getItem('saved-journeys-v1')!), was = new Map((JSON.parse(f.value).items as { id: string }[]).map((e) => [e.id, e]));
  checkEq([[(J.list(kept.now) as typeof list).length, 7, `${name}: 7 journeys`], [J.find(trip, kept.now)?.j.to.kanteId, WIEN_ID, `${name}: finds Berlin->Wien`], [written.v, 1, `${name}: v1`], [written.items.filter((e: { id: string }) => was.has(e.id)).every((e: { id: string }) => JSON.stringify(e) === JSON.stringify(was.get(e.id))), true, `${name}: prior byte-identical`]]);
}

checkFn(boardOf, [
  ['#go=board&id=8507000', '8507000'], ['#go=board&id=8591187', '8591187'], ['#go=board&id=st:de:11000:900003201', BERLIN_ID], ['#go=board&id=st%3Ade%3A11000%3A900003201', BERLIN_ID],
  ['#go=board&id=st:at:49:1349', WIEN_ID], ['#go=board&id=st:Parent8014586', 'st:Parent8014586'], ['#go=board&id=st:Parentch:1:sloid:7000', '8507000'], ['#go=board&id=st%3Adelfi%3Aa~b%2Bc', 'st:delfi:a~b+c'],
  ['#go=board', null], ['#go=board&id=', null], ['#go=board&id=850700', null], ['#go=board&id=addr:1', null], ['#go=board&id=st:', null],
  ['#go=board&id=st:a%20b', null], ['#go=board&id=st:%E0%A4%A', null], ['#go=board&id=8507000&x=1', null], ['#go=board&id=st:' + 'x'.repeat(200), null],
], 'boardOf');

console.log('station storage: ok');
