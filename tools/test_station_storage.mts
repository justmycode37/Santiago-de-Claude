// Tests for src/station-id.ts and compatibility with stored forms (tools/fixtures/stored-forms.json).
import fs from 'node:fs';
import { create, fromBinary, toBinary } from '@bufbuild/protobuf';
import { SharedJourneySchema } from '../src/gen/kante/v1/engine_pb.js';
import * as H from '../src/search-history.ts';
import * as S from '../src/saved-places.ts';
import { recentOf, recentShortcuts } from '../src/recent-shortcuts.ts';
import { useBackend } from '../src/store.ts';
import { boardOf, countryOf, engineIdOf, engineIdsOf, isStation, isStationId, registryKeyOf, sameStation, spellingsOf, stationId, stationOfUic, stopKeyOf, uicOf } from '../src/station-id.ts';

const L = await import(new URL('../src/shared-journey.ts', import.meta.url).href);
const J = await import(new URL('../src/saved-journeys.ts', import.meta.url).href);
let passed = 0, failed = 0;
const check = (ok: unknown, what: string) => { if (ok) passed++; else failed++; if (!ok) console.log(`  FAIL  ${what}`); };
const eq = (a: unknown, b: unknown, what: string) => check(JSON.stringify(a) === JSON.stringify(b), `${what}: ${JSON.stringify(a)} !== ${JSON.stringify(b)}`);

// ---- station-id.ts ----
const BERN_ID = 'st:Parentch:1:sloid:7000', BERLIN_ID = 'st:de:11000:900003201', WIEN_ID = 'st:at:49:1349';
for (const raw of [BERN_ID, 'st:8507000', '8507000', 8507000, 'ch:1:sloid:7000', 'st:ch:1:sloid:7000', 'Parentch:1:sloid:7000', 'ch:1:sloid:7000:4:7', 'ch:1:sloid:7000_gen:missingSLOID_pf:1', ' 8507000 ', '08507000']) eq(stationId(raw), BERN_ID, `CH ${raw}`);
for (const raw of [BERLIN_ID, 'de:11000:900003201', 'de:11000:900003201:2:8', 'de:11000:900003201::1', 'de:11000:900003201_G', 'st:de:11000:900003201_G']) eq(stationId(raw), BERLIN_ID, `DE ${raw}`);
for (const raw of [WIEN_ID, 'at:49:1349', 'at:49:1349:0:1', 'Pat:49:1349', 'st:Pat:49:1349']) eq(stationId(raw), WIEN_ID, `AT ${raw}`);
check([BERN_ID, 'st:8507000', 8507000, 'ch:1:sloid:7000'].every((x) => uicOf(x) === '8507000')
  && registryKeyOf('st:8507000') === 'ch:1:sloid:7000' && countryOf(8507000) === 'ch'
  && stationOfUic('8507000') === BERN_ID && stationOfUic(8507000) === BERN_ID && !stationOfUic('8014584') && !stationOfUic('x') && !stationOfUic(null)
  && sameStation('st:8507000', BERN_ID) && sameStation(8507000, 'ch:1:sloid:7000') && !sameStation(BERN_ID, 'st:Parentch:1:sloid:7001') && !sameStation(null, null) && !sameStation('x', 'x')
  && uicOf(BERLIN_ID) === null && uicOf(WIEN_ID) === null && countryOf(BERLIN_ID) === 'de' && countryOf('at:49:1349:0:1') === 'at'
  && registryKeyOf(BERLIN_ID) === 'de:11000:900003201' && registryKeyOf('at:49:1349:0:1') === 'at:49:1349'
  && stationId('st:Parent8014584') === 'st:Parent8014584' && stationId('8014584') === 'st:Parent8014584' && stationId('st:8014584') === 'st:Parent8014584'
  && countryOf('8014584') === 'de' && countryOf('st:Parent8101236') === 'at' && countryOf(8727100) === 'fr' && countryOf(8300046) === 'it'
  && !uicOf('8014584') && !registryKeyOf('8014584') && stationId('st:someFeedsOwnId_17') === 'st:someFeedsOwnId_17' && !countryOf('st:someFeedsOwnId_17') && !registryKeyOf('st:someFeedsOwnId_17'), 'station-id core');
eq([spellingsOf('8507000'), spellingsOf(BERLIN_ID), spellingsOf('')], [[BERN_ID, 'st:8507000', '8507000'], [BERLIN_ID], []], 'spellingsOf');
const oldUic = (s: string | null | undefined) => { const m = /^st:Parentch:1:sloid:(\d{1,5})$/.exec(s || ''); return m ? String(8500000 + Number(m[1])) : null; };
const oldId = (u: string | number) => { const n = Number(u); return n > 8500000 && n < 8600000 ? 'st:Parentch:1:sloid:' + (n - 8500000) : null; };
const probe = [BERN_ID, 'st:Parentch:1:sloid:1', 'st:Parentch:1:sloid:99999', 'st:Parent8014584', 'st:ch:1:sloid:91187', BERLIN_ID, WIEN_ID, 'addr:123', 'poi:n1', '', null, undefined];
check(probe.every((id) => oldUic(id) !== null ? uicOf(id) === oldUic(id) : String(id).startsWith('st:ch:1:sloid:') || uicOf(id) === null)
  && [8507000, '8503000', 8500001, 8599999, 8014584, 8600000, 8500000, 'x', 0].every((u) => stationOfUic(u) === oldId(u)), 'matches legacy uicOf/stationIdOf');
check([null, undefined, '', '  ', 'addr:123', 'poi:n42', '46.9,7.4', 'Bern', 'de:11000', 123, 'st:', 'st: x', 85070000].every((r) => stationId(r) === null)
  && [BERN_ID, 'st:ch:1:sloid:91187', 'st:Parent8014586', 'st:Parentch:1:sloid:1101535', BERLIN_ID, WIEN_ID, 'st:Pat:49:1349', 'st:someFeedsOwnId_17', 'st:test'].every((id) => engineIdOf(id) === id)
  && ['st:8507000', '8507000', 8507000, 'ch:1:sloid:7000'].every((x) => engineIdOf(x) === BERN_ID)
  && engineIdOf('de:11000:900003201:2:8') === BERLIN_ID && engineIdOf('st:8014584') === 'st:Parent8014584'
  && [null, undefined, '', 'addr:123', 'poi:n42', 'st:', 'st: x', 'Bern'].every((r) => engineIdOf(r) === null && !isStation(r))
  && isStation(BERN_ID) && isStation('st:test') && isStation(8507000) && isStation(BERLIN_ID)
  && isStationId(BERN_ID) && isStationId(BERLIN_ID) && isStationId('st:ch:1:sloid:91187') && !isStationId('ch:1:sloid:7000') && !isStationId('addr:1') && !isStationId('st:') && !isStationId(undefined), 'engineIdOf/isStation/isStationId');
check([BERN_ID, 'st:8507000', '8507000'].every((x) => stopKeyOf(x) === '8507000') && stopKeyOf('st:ch:1:sloid:91187') === '8591187'
  && stopKeyOf(BERLIN_ID) === BERLIN_ID && stopKeyOf('st:Parent8014586') === 'st:Parent8014586' && stopKeyOf('st:Parentch:1:sloid:1101535') === 'st:Parentch:1:sloid:1101535'
  && stopKeyOf(null) === '' && stopKeyOf('') === '' && stopKeyOf('x1') === 'x1'
  && [BERN_ID, BERLIN_ID, WIEN_ID, 'st:Parent8014586'].every((id) => sameStation(stopKeyOf(id), id) && engineIdsOf(stopKeyOf(id))[0] === id), 'stopKeyOf');
eq([engineIdsOf('8507000'), engineIdsOf(8507000), engineIdsOf(BERLIN_ID), engineIdsOf('st:Parent8014586'), engineIdsOf('st:ch:1:sloid:91187'), engineIdsOf(''), engineIdsOf('addr:1'), engineIdsOf(null)],
  [[BERN_ID, 'st:ch:1:sloid:7000'], [BERN_ID, 'st:ch:1:sloid:7000'], [BERLIN_ID], ['st:Parent8014586'], ['st:ch:1:sloid:91187'], [], [], []], 'engineIdsOf');

// ---- stored forms compatibility ----
type Form = { form: string; commit: string; what: string; value: string };
const kept: { page: string; at: number; now: number; rides: string; forms: Form[] } = JSON.parse(fs.readFileSync(new URL('./fixtures/stored-forms.json', import.meta.url), 'utf8'));
const of = (form: string) => kept.forms.filter((f) => f.form === form);
class MemStore { data = new Map<string, string>(); getItem(k: string) { return this.data.get(k) ?? null; } setItem(k: string, v: string) { this.data.set(k, String(v)); } removeItem(k: string) { this.data.delete(k); } }
const hold = (k: string, v: string) => { const s = new MemStore(); s.setItem(k, v); useBackend(s); H.rememberWhen(() => true); return s; };
const ST: Record<string, string | undefined> = { Bern: BERN_ID, 'Zürich HB': 'st:Parentch:1:sloid:3000', 'Bern, Zytglogge': 'st:Parentch:1:sloid:7110', Konstanz: 'st:Parent8014586', 'Konstanz, Bahnhof': 'st:Parentch:1:sloid:1101535', 'Basel Bad Bf': 'st:Parentch:1:sloid:90' };
const OT: Record<string, string | undefined> = { 'Bundesplatz 3': 'addr:3891522', Kunsthaus: 'poi:15072510', Bad: 'poi:1306031280485316371', 'Kramgasse 49': undefined };
const idOf = (t: string) => ST[t] ?? OT[t], sent = (id?: string) => engineIdOf(id) ?? undefined;
const BERN = { title: 'Bern', subtitle: 'Train', lngLat: [7.439129, 46.948831] as [number, number], kanteId: BERN_ID };
const BERLIN = { title: 'Berlin Hbf', subtitle: 'Train', lngLat: [13.369545, 52.525592] as [number, number], kanteId: BERLIN_ID };
const WIEN = { title: 'Wien Hbf', subtitle: 'Train', lngLat: [16.375864, 48.185507] as [number, number], kanteId: WIEN_ID };
const hp = (p: typeof BERN): H.HistoryPlace => ({ title: p.title, sub: p.subtitle, kind: 'train', origin: 'kante', ll: p.lngLat, kanteId: p.kanteId });

check(of('#journey=').length === 6 && of('#r=').length === 12 && of('#s= record').length === 4, 'fixture counts');
for (const f of [...of('#journey='), ...of('#r=')]) {
  const s = L.readSharedJourney(f.value); check(s, `${f.form} ${f.commit} ${f.what}`); if (!s) continue;
  eq(s.to.kanteId, f.form === '#journey=' ? idOf(s.to.title) : ST[s.to.title], 'to.kanteId');
  eq([sent(s.to.kanteId), s.mode, s.at], [ST[s.to.title], 'dep', kept.at], 'sent/when');
  check((f.form === '#journey=' ? s.rides === kept.rides : s.rides === L.ridesKey(kept.rides) && L.sameRides(kept.rides, s.rides)) && Math.abs(s.to.lngLat[0]) > 7 && Math.abs(s.to.lngLat[1]) > 46 && s.from.title, 'rides/ends');
  if (f.form === '#r=') eq(new URL(L.sharedJourneyUrl(kept.page, s)).hash, f.value, '#r= roundtrip');
}
for (const f of of('#s= record')) {
  const s = L.sharedFromRecord(fromBinary(SharedJourneySchema, Buffer.from(f.value, 'base64'))); check(s, `#s= ${f.commit}`); if (!s) continue;
  eq([s.from.kanteId, s.to.kanteId, sent(s.to.kanteId)], [idOf(s.from.title), idOf(s.to.title), ST[s.to.title]], '#s= ids');
  eq(Buffer.from(toBinary(SharedJourneySchema, create(SharedJourneySchema, L.shareRecord(s)))).toString('base64'), f.value, '#s= roundtrip');
}
for (const id of [BERLIN_ID, WIEN_ID, 'st:de:09162:6', 'st:de:08335:6554', 'st:delfi:000320009527', 'st:oebb:Pat:49:1349', 'st:de:14625:7001_G', 'st:delfi:NL:S:8400058', 'st:wl:60 20 1', 'st:delfi:a~b+c%d/e&f#g']) {
  const j = { from: BERN, to: { ...BERLIN, kanteId: id }, mode: 'arr', at: kept.at, rides: kept.rides };
  const link = new URL(L.sharedJourneyUrl(kept.page, j)).hash, s = L.readSharedJourney(link), st = isStationId(id);
  eq(s?.to.kanteId, st ? id : undefined, `#r= ${id}`); check(!/\s/.test(link) && link.split('~').length === 11 && id.length <= 80, `link shape ${id}`);
  eq(L.sharedFromRecord(fromBinary(SharedJourneySchema, toBinary(SharedJourneySchema, create(SharedJourneySchema, L.shareRecord(j)))))?.to.kanteId, id, `#s= ${id}`);
  if (st) eq(sent(id), id, `sent ${id}`);
}
eq(L.readSharedJourney(new URL(L.sharedJourneyUrl(kept.page, { from: BERLIN, to: WIEN, mode: 'dep', at: kept.at, rides: '' })).hash),
  { from: { title: 'Berlin Hbf', lngLat: BERLIN.lngLat, subtitle: 'Train' }, to: { title: 'Wien Hbf', lngLat: WIEN.lngLat, kanteId: WIEN_ID, subtitle: 'Train' }, mode: 'dep', at: kept.at, rides: '' }, 'Berlin→Wien link');

for (const f of of('search-history-v1')) {
  const s = hold('search-history-v1', f.value), was = JSON.parse(f.value).items as H.HistoryEntry[], list = H.list(), cut = recentShortcuts();
  eq([list.length, list.map((e) => e.id).sort(), H.entryTitle(H.frequent(3, [], undefined, kept.now + 2 * 3600e3)[0]), s.getItem('search-history-v1')],
    [13, was.map((e) => e.id).sort(), 'Bern', f.value], 'history load');
  for (const e of list) for (const p of e.k === 'p' ? [e.p] : e.k === 'j' ? [e.from, e.to] : []) eq([p.kanteId, sent(p.kanteId)], [idOf(p.title), ST[p.title]], `hist ${p.title}`);
  check(cut.length === 2 && cut.every((c) => recentOf(c.link) === c.id && list.some((e) => e.id === c.id)), 'shortcuts');
  H.record({ k: 'p', p: hp(BERN) }, kept.now + 5 * 3600e3); H.record({ k: 'p', p: { ...hp(BERN), kanteId: 'st:8507000' } }, kept.now + 6 * 3600e3);
  eq([H.list().length, H.list()[0].k === 'p' && (H.list()[0] as { p: H.HistoryPlace }).p.kanteId], [13, 'st:8507000'], 'dedup CH spellings');
  H.record({ k: 'p', p: hp(BERLIN) }, kept.now + 7 * 3600e3); H.record({ k: 'j', from: hp(BERLIN), to: hp(WIEN) }, kept.now + 8 * 3600e3);
  const w = JSON.parse(s.getItem('search-history-v1')!), before = new Map(was.map((e) => [e.id, e]));
  check(H.list().length === 15 && H.list()[0].k === 'j' && w.v === 1 && JSON.stringify(Object.keys(w)) === '["v","items"]'
    && w.items.every((e: Record<string, unknown>) => Object.keys(e).every((k) => ['k', 'p', 'from', 'to', 'key', 'label', 'query', 'id', 't', 's'].includes(k)))
    && w.items.filter((e: H.HistoryEntry) => before.has(e.id) && e.id !== list[0].id).every((e: H.HistoryEntry) => JSON.stringify(e) === JSON.stringify(before.get(e.id))), 'history preserve & DACH');
}
hold('search-history-v1', '{"v":1,"items":[]}'); H.record({ k: 'p', p: { ...hp(BERLIN), kanteId: 'st:' + 'x'.repeat(90) } }, kept.now);
check(H.list().length === 1 && !(H.list()[0] as { p: H.HistoryPlace }).p.kanteId, 'history drops >80-char id');

for (const f of of('saved-places-v1')) {
  const s = hold('saved-places-v1', f.value);
  eq(S.list().map((e) => [e.role, e.p.title, e.p.kanteId]), [['home', 'Kramgasse 49', undefined], ['work', 'Zürich HB', ST['Zürich HB']], ['fav', 'Konstanz', ST.Konstanz], ['fav', 'Bern, Zytglogge', ST['Bern, Zytglogge']], ['fav', 'Kunsthaus', OT.Kunsthaus], ['fav', 'Bundesplatz 3', OT['Bundesplatz 3']]], 'saved places');
  eq(s.getItem('saved-places-v1'), f.value, 'saved places untouched on read');
  check(S.find({ title: 'Zürich HB', ll: [8.54021, 47.37818], kanteId: ST['Zürich HB'] })?.role === 'work' && S.find({ title: 'Zurich main station', ll: [8.6, 47.4], kanteId: 'st:8503000' })?.role === 'work'
    && S.find({ title: 'Konstanz', ll: [9.17731, 47.65875], kanteId: ST.Konstanz })?.role === 'fav' && !S.find({ title: 'Konstanz', ll: [9.2, 47.7], kanteId: 'st:de:08335:6554' })
    && S.setRole('home', hp(BERLIN), kept.now + 1000) && S.addFav(hp(WIEN), kept.now + 2000), 'saved places find/add');
  const w = JSON.parse(s.getItem('saved-places-v1')!);
  check(S.get('home')?.p.kanteId === BERLIN_ID && S.get('work')?.p.kanteId === ST['Zürich HB'] && S.list().length === 7 && w.v === 1 && w.items.every((e: Record<string, unknown>) => Object.keys(e).every((k) => ['id', 'role', 'p', 'name', 't'].includes(k))), 'saved places write shape');
}

for (const f of of('saved-journeys-v1')) {
  const s = hold('saved-journeys-v1', f.value), list = J.list(kept.now) as { id: string; j: { from: { title: string; kanteId?: string }; to: { title: string; kanteId?: string }; rides: string; description?: string } }[];
  eq([list.length, s.getItem('saved-journeys-v1')], [6, f.value], 'saved journeys load');
  for (const e of list) {
    eq([e.j.from.kanteId, e.j.to.kanteId, sent(e.j.to.kanteId)], [idOf(e.j.from.title), idOf(e.j.to.title), ST[e.j.to.title]], 'saved journey ids');
    check(e.j.rides.includes('|') && e.j.description && (!isStationId(e.j.from.kanteId) || J.find({ ...e.j, from: { ...e.j.from, lngLat: [0, 0], kanteId: e.j.from.kanteId && stopKeyOf(e.j.from.kanteId) !== e.j.from.kanteId ? 'st:' + stopKeyOf(e.j.from.kanteId) : e.j.from.kanteId } }, kept.now)?.id === e.id), 'saved journey find');
  }
  const trip = { from: BERLIN, to: WIEN, mode: 'dep', at: kept.at, rides: 'delfi:2714_3|2026-12-10|0|9', description: '10:01 – 18:02 · ICE 93' };
  check(J.add(trip, kept.at, kept.at + 8 * 3600, kept.now) && (J.list(kept.now) as typeof list).length === 7 && J.find(trip, kept.now)?.j.to.kanteId === WIEN_ID, 'saved journey DACH');
  const w = JSON.parse(s.getItem('saved-journeys-v1')!), was = new Map((JSON.parse(f.value).items as { id: string }[]).map((e) => [e.id, e]));
  check(w.v === 1 && w.items.filter((e: { id: string }) => was.has(e.id)).every((e: { id: string }) => JSON.stringify(e) === JSON.stringify(was.get(e.id))), 'saved journeys byte-identical');
}
check(sameStation(BERN_ID, 'st:8507000') && !sameStation(ST.Konstanz, ST['Konstanz, Bahnhof']), 'Konstanz vs bus stop');

for (const [h, want] of [['#go=board&id=8507000', '8507000'], ['#go=board&id=8591187', '8591187'], ['#go=board&id=st:de:11000:900003201', BERLIN_ID], ['#go=board&id=st%3Ade%3A11000%3A900003201', BERLIN_ID],
  ['#go=board&id=st:at:49:1349', WIEN_ID], ['#go=board&id=st:Parent8014586', 'st:Parent8014586'], ['#go=board&id=st:Parentch:1:sloid:7000', '8507000'], ['#go=board&id=st%3Adelfi%3Aa~b%2Bc', 'st:delfi:a~b+c'],
  ['#go=board', null], ['#go=board&id=', null], ['#go=board&id=850700', null], ['#go=board&id=addr:1', null], ['#go=board&id=st:', null], ['#go=board&id=st:a%20b', null], ['#go=board&id=st:%E0%A4%A', null], ['#go=board&id=8507000&x=1', null], ['#go=board&id=st:' + 'x'.repeat(200), null]] as [string, string | null][]) {
  eq(boardOf(h), want, `boardOf ${h}`);
}
console.log(`\n${passed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
