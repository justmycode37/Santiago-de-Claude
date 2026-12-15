// Tests for src/station-id.ts and compatibility with stored forms (tools/fixtures/stored-forms.json).
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { create, fromBinary, toBinary } from '@bufbuild/protobuf';
import { SharedJourneySchema } from '../src/gen/kante/v1/engine_pb.js';
import * as H from '../src/search-history.ts';
import * as S from '../src/saved-places.ts';
import { recentOf, recentShortcuts } from '../src/recent-shortcuts.ts';
import { useBackend } from '../src/store.ts';
import {
  boardOf,
  countryOf,
  engineIdOf,
  engineIdsOf,
  isStation,
  isStationId,
  registryKeyOf,
  sameStation,
  spellingsOf,
  stationId,
  stationOfUic,
  stopKeyOf,
  uicOf,
} from '../src/station-id.ts';

const L = await import(new URL('../src/shared-journey.ts', import.meta.url).href);
const J = await import(new URL('../src/saved-journeys.ts', import.meta.url).href);

// ---- station-id.ts ----
const BERN_ID = 'st:Parentch:1:sloid:7000';
const BERLIN_ID = 'st:de:11000:900003201';
const WIEN_ID = 'st:at:49:1349';

{
  for (const raw of [
    BERN_ID,
    'st:8507000',
    '8507000',
    8507000,
    'ch:1:sloid:7000',
    'st:ch:1:sloid:7000',
    'Parentch:1:sloid:7000',
    'ch:1:sloid:7000:4:7',
    'ch:1:sloid:7000_gen:missingSLOID_pf:1',
    ' 8507000 ',
    '08507000',
  ]) {
    assert.strictEqual(stationId(raw), BERN_ID, `CH spelling ${JSON.stringify(raw)} -> Bern`);
  }
  for (const raw of [
    BERLIN_ID,
    'de:11000:900003201',
    'de:11000:900003201:2:8',
    'de:11000:900003201::1',
    'de:11000:900003201_G',
    'st:de:11000:900003201_G',
  ]) {
    assert.strictEqual(stationId(raw), BERLIN_ID, `DE spelling ${JSON.stringify(raw)} -> Berlin Hbf`);
  }
  for (const raw of [WIEN_ID, 'at:49:1349', 'at:49:1349:0:1', 'Pat:49:1349', 'st:Pat:49:1349']) {
    assert.strictEqual(stationId(raw), WIEN_ID, `AT spelling ${JSON.stringify(raw)} -> Wien`);
  }

  for (const x of [BERN_ID, 'st:8507000', 8507000, 'ch:1:sloid:7000']) {
    assert.strictEqual(uicOf(x), '8507000', `uicOf(${JSON.stringify(x)}) === 8507000`);
  }
  assert.strictEqual(registryKeyOf('st:8507000'), 'ch:1:sloid:7000', 'registryKeyOf Swiss UIC');
  assert.strictEqual(countryOf(8507000), 'ch', 'countryOf Swiss UIC');
  assert.strictEqual(stationOfUic('8507000'), BERN_ID, 'stationOfUic string');
  assert.strictEqual(stationOfUic(8507000), BERN_ID, 'stationOfUic number');
  assert.strictEqual(stationOfUic('8014584'), null, 'stationOfUic rejects foreign UIC with exact null');
  assert.strictEqual(stationOfUic('x'), null, 'stationOfUic rejects non-numeric with exact null');
  assert.strictEqual(stationOfUic(null), null, 'stationOfUic rejects null with exact null');

  assert.strictEqual(sameStation('st:8507000', BERN_ID), true, 'sameStation Bern UIC vs engine id');
  assert.strictEqual(sameStation(8507000, 'ch:1:sloid:7000'), true, 'sameStation Bern number vs sloid');
  assert.strictEqual(sameStation(BERN_ID, 'st:Parentch:1:sloid:7001'), false, 'sameStation distinct stations');
  assert.strictEqual(sameStation(null, null), false, 'sameStation(null, null) is false');
  assert.strictEqual(sameStation('x', 'x'), false, 'sameStation invalid ids is false');

  assert.strictEqual(uicOf(BERLIN_ID), null, 'uicOf German station is null');
  assert.strictEqual(uicOf(WIEN_ID), null, 'uicOf Austrian station is null');
  assert.strictEqual(countryOf(BERLIN_ID), 'de', 'countryOf Berlin');
  assert.strictEqual(countryOf('at:49:1349:0:1'), 'at', 'countryOf Austrian quay');
  assert.strictEqual(registryKeyOf(BERLIN_ID), 'de:11000:900003201', 'registryKeyOf Berlin');
  assert.strictEqual(registryKeyOf('at:49:1349:0:1'), 'at:49:1349', 'registryKeyOf Austrian quay');

  assert.strictEqual(stationId('st:Parent8014584'), 'st:Parent8014584', 'Konstanz-Petershausen engine id');
  assert.strictEqual(stationId('8014584'), 'st:Parent8014584', 'Konstanz-Petershausen bare UIC');
  assert.strictEqual(stationId('st:8014584'), 'st:Parent8014584', 'Konstanz-Petershausen st: UIC');
  assert.strictEqual(countryOf('8014584'), 'de', 'DE country from 80* UIC');
  assert.strictEqual(countryOf('st:Parent8101236'), 'at', 'AT country from 81* UIC');
  assert.strictEqual(countryOf(8727100), 'fr', 'FR country from 87* UIC');
  assert.strictEqual(countryOf(8300046), 'it', 'IT country from 83* UIC');
  assert.strictEqual(uicOf('8014584'), null, 'foreign UIC is not a Swiss uicOf (exact null)');
  assert.strictEqual(registryKeyOf('8014584'), null, 'foreign UIC has no registryKeyOf (exact null)');
  assert.strictEqual(stationId('st:someFeedsOwnId_17'), 'st:someFeedsOwnId_17', 'opaque engine id kept verbatim');
  assert.strictEqual(countryOf('st:someFeedsOwnId_17'), null, 'opaque engine id country is exact null');
  assert.strictEqual(registryKeyOf('st:someFeedsOwnId_17'), null, 'opaque engine id registryKey is exact null');

  assert.deepStrictEqual(spellingsOf('8507000'), [BERN_ID, 'st:8507000', '8507000'], 'spellingsOf Swiss UIC');
  assert.deepStrictEqual(spellingsOf(BERLIN_ID), [BERLIN_ID], 'spellingsOf German id');
  assert.deepStrictEqual(spellingsOf(''), [], 'spellingsOf empty string');

  const oldUic = (s: string | null | undefined) => {
    const m = /^st:Parentch:1:sloid:(\d{1,5})$/.exec(s || '');
    return m ? String(8500000 + Number(m[1])) : null;
  };
  const oldId = (u: string | number) => {
    const n = Number(u);
    return n > 8500000 && n < 8600000 ? 'st:Parentch:1:sloid:' + (n - 8500000) : null;
  };
  const probe = [
    BERN_ID,
    'st:Parentch:1:sloid:1',
    'st:Parentch:1:sloid:99999',
    'st:Parent8014584',
    'st:ch:1:sloid:91187',
    BERLIN_ID,
    WIEN_ID,
    'addr:123',
    'poi:n1',
    '',
    null,
    undefined,
  ];
  for (const id of probe) {
    if (oldUic(id) !== null) {
      assert.strictEqual(uicOf(id), oldUic(id), `legacy uicOf parity for ${id}`);
    } else if (!String(id).startsWith('st:ch:1:sloid:')) {
      assert.strictEqual(uicOf(id), null, `legacy uicOf null parity for ${String(id)}`);
    }
  }
  for (const u of [8507000, '8503000', 8500001, 8599999, 8014584, 8600000, 8500000, 'x', 0]) {
    assert.strictEqual(stationOfUic(u), oldId(u), `legacy stationIdOf parity for ${u}`);
  }

  for (const raw of [null, undefined, '', '  ', 'addr:123', 'poi:n42', '46.9,7.4', 'Bern', 'de:11000', 123, 'st:', 'st: x', 85070000]) {
    assert.strictEqual(stationId(raw), null, `stationId rejects ${JSON.stringify(raw)}`);
  }
  for (const id of [
    BERN_ID,
    'st:ch:1:sloid:91187',
    'st:Parent8014586',
    'st:Parentch:1:sloid:1101535',
    BERLIN_ID,
    WIEN_ID,
    'st:Pat:49:1349',
    'st:someFeedsOwnId_17',
    'st:test',
  ]) {
    assert.strictEqual(engineIdOf(id), id, `engineIdOf preserves ${id}`);
  }
  for (const x of ['st:8507000', '8507000', 8507000, 'ch:1:sloid:7000']) {
    assert.strictEqual(engineIdOf(x), BERN_ID, `engineIdOf normalizes ${JSON.stringify(x)}`);
  }
  assert.strictEqual(engineIdOf('de:11000:900003201:2:8'), BERLIN_ID, 'engineIdOf strips German quay suffix');
  assert.strictEqual(engineIdOf('st:8014584'), 'st:Parent8014584', 'engineIdOf expands foreign st: UIC');
  for (const raw of [null, undefined, '', 'addr:123', 'poi:n42', 'st:', 'st: x', 'Bern']) {
    assert.strictEqual(engineIdOf(raw), null, `engineIdOf rejects ${JSON.stringify(raw)}`);
    assert.strictEqual(isStation(raw), false, `isStation rejects ${JSON.stringify(raw)}`);
  }
  for (const x of [BERN_ID, 'st:test', 8507000, BERLIN_ID]) {
    assert.strictEqual(isStation(x), true, `isStation accepts ${JSON.stringify(x)}`);
  }
  assert.strictEqual(isStationId(BERN_ID), true, 'isStationId Bern');
  assert.strictEqual(isStationId(BERLIN_ID), true, 'isStationId Berlin');
  assert.strictEqual(isStationId('st:ch:1:sloid:91187'), true, 'isStationId Swiss non-parent');
  assert.strictEqual(isStationId('ch:1:sloid:7000'), false, 'isStationId rejects bare sloid');
  assert.strictEqual(isStationId('addr:1'), false, 'isStationId rejects addr');
  assert.strictEqual(isStationId('st:'), false, 'isStationId rejects empty st:');
  assert.strictEqual(isStationId(undefined), false, 'isStationId rejects undefined');

  for (const x of [BERN_ID, 'st:8507000', '8507000']) {
    assert.strictEqual(stopKeyOf(x), '8507000', `stopKeyOf(${JSON.stringify(x)}) -> 8507000`);
  }
  assert.strictEqual(stopKeyOf('st:ch:1:sloid:91187'), '8591187', 'stopKeyOf Swiss non-parent');
  assert.strictEqual(stopKeyOf(BERLIN_ID), BERLIN_ID, 'stopKeyOf Berlin');
  assert.strictEqual(stopKeyOf('st:Parent8014586'), 'st:Parent8014586', 'stopKeyOf Konstanz');
  assert.strictEqual(stopKeyOf('st:Parentch:1:sloid:1101535'), 'st:Parentch:1:sloid:1101535', 'stopKeyOf 6-digit sloid abroad');
  assert.strictEqual(stopKeyOf(null), '', 'stopKeyOf null');
  assert.strictEqual(stopKeyOf(''), '', 'stopKeyOf empty');
  assert.strictEqual(stopKeyOf('x1'), 'x1', 'stopKeyOf unknown key kept');
  for (const id of [BERN_ID, BERLIN_ID, WIEN_ID, 'st:Parent8014586']) {
    assert.strictEqual(sameStation(stopKeyOf(id), id), true, `stopKeyOf round-trip sameStation for ${id}`);
    assert.strictEqual(engineIdsOf(stopKeyOf(id))[0], id, `engineIdsOf(stopKeyOf(${id}))[0]`);
  }

  assert.deepStrictEqual(engineIdsOf('8507000'), [BERN_ID, 'st:ch:1:sloid:7000'], 'engineIdsOf Swiss string UIC');
  assert.deepStrictEqual(engineIdsOf(8507000), [BERN_ID, 'st:ch:1:sloid:7000'], 'engineIdsOf Swiss number UIC');
  assert.deepStrictEqual(engineIdsOf(BERLIN_ID), [BERLIN_ID], 'engineIdsOf Berlin');
  assert.deepStrictEqual(engineIdsOf('st:Parent8014586'), ['st:Parent8014586'], 'engineIdsOf Konstanz');
  assert.deepStrictEqual(engineIdsOf('st:ch:1:sloid:91187'), ['st:ch:1:sloid:91187'], 'engineIdsOf Swiss non-parent');
  assert.deepStrictEqual(engineIdsOf(''), [], 'engineIdsOf empty');
  assert.deepStrictEqual(engineIdsOf('addr:1'), [], 'engineIdsOf address');
  assert.deepStrictEqual(engineIdsOf(null), [], 'engineIdsOf null');
}

// ---- stored forms compatibility ----
type Form = { form: string; commit: string; what: string; value: string };
const kept: { page: string; at: number; now: number; rides: string; forms: Form[] } = JSON.parse(
  fs.readFileSync(new URL('./fixtures/stored-forms.json', import.meta.url), 'utf8'),
);
const ofForm = (form: string) => kept.forms.filter((f) => f.form === form);

class MemStore {
  data = new Map<string, string>();
  getItem(k: string) {
    return this.data.has(k) ? this.data.get(k)! : null;
  }
  setItem(k: string, v: string) {
    this.data.set(k, String(v));
  }
  removeItem(k: string) {
    this.data.delete(k);
  }
}

function hold(k: string, v: string): MemStore {
  const s = new MemStore();
  s.setItem(k, v);
  useBackend(s);
  H.rememberWhen(() => true);
  return s;
}

const STATION: Record<string, string | undefined> = {
  Bern: BERN_ID,
  'Zürich HB': 'st:Parentch:1:sloid:3000',
  'Bern, Zytglogge': 'st:Parentch:1:sloid:7110',
  Konstanz: 'st:Parent8014586',
  'Konstanz, Bahnhof': 'st:Parentch:1:sloid:1101535',
  'Basel Bad Bf': 'st:Parentch:1:sloid:90',
};
const OTHER: Record<string, string | undefined> = {
  'Bundesplatz 3': 'addr:3891522',
  Kunsthaus: 'poi:15072510',
  Bad: 'poi:1306031280485316371',
  'Kramgasse 49': undefined,
};
const idOf = (t: string) => STATION[t] ?? OTHER[t];
const sent = (id?: string) => engineIdOf(id) ?? undefined;

for (const [title, id] of Object.entries(STATION)) {
  assert.strictEqual(sent(id), id, `${title}: station id sent verbatim`);
}
for (const [title, id] of Object.entries(OTHER)) {
  assert.strictEqual(sent(id), undefined, `${title}: non-station sends undefined`);
}
assert.strictEqual(uicOf(STATION.Bern), '8507000', 'uicOf Bern');
assert.strictEqual(uicOf(STATION.Konstanz), null, 'uicOf Konstanz is null');
assert.strictEqual(uicOf(STATION['Konstanz, Bahnhof']), null, 'uicOf 6-digit sloid Konstanz, Bahnhof is null');
assert.strictEqual(uicOf(STATION['Basel Bad Bf']), '8500090', 'uicOf Basel Bad Bf');
assert.strictEqual(countryOf(STATION.Bern), 'ch', 'countryOf Bern');
assert.strictEqual(countryOf(STATION.Konstanz), 'de', 'countryOf Konstanz');

const BERN = { title: 'Bern', subtitle: 'Train', lngLat: [7.439129, 46.948831] as [number, number], kanteId: BERN_ID };
const BERLIN = { title: 'Berlin Hbf', subtitle: 'Train', lngLat: [13.369545, 52.525592] as [number, number], kanteId: BERLIN_ID };
const WIEN = { title: 'Wien Hbf', subtitle: 'Train', lngLat: [16.375864, 48.185507] as [number, number], kanteId: WIEN_ID };
const historyPlace = (p: typeof BERN): H.HistoryPlace => ({
  title: p.title,
  sub: p.subtitle,
  kind: 'train',
  origin: 'kante',
  ll: p.lngLat,
  kanteId: p.kanteId,
});

// Shared links (#journey=, #r=, #s=)
assert.strictEqual(ofForm('#journey=').length, 6, '6 #journey= fixtures');
assert.strictEqual(ofForm('#r=').length, 12, '12 #r= fixtures');
assert.strictEqual(ofForm('#s= record').length, 4, '4 #s= record fixtures');

for (const f of [...ofForm('#journey='), ...ofForm('#r=')]) {
  const name = `${f.form} ${f.commit} ${f.what}`;
  const s = L.readSharedJourney(f.value);
  assert.ok(s, `${name}: opens`);
  assert.strictEqual(s.to.kanteId, f.form === '#journey=' ? idOf(s.to.title) : STATION[s.to.title], `${name}: to.kanteId`);
  assert.strictEqual(sent(s.to.kanteId), STATION[s.to.title], `${name}: sent engine id`);
  assert.strictEqual(s.mode, 'dep', `${name}: mode`);
  assert.strictEqual(s.at, kept.at, `${name}: timestamp`);
  if (f.form === '#journey=') {
    assert.strictEqual(s.rides, kept.rides, `${name}: rides preserved`);
  } else {
    assert.strictEqual(s.rides, L.ridesKey(kept.rides), `${name}: ridesKey`);
    assert.strictEqual(L.sameRides(kept.rides, s.rides), true, `${name}: sameRides`);
    assert.strictEqual(new URL(L.sharedJourneyUrl(kept.page, s)).hash, f.value, `${name}: #r= round-trip`);
  }
  assert.ok(Math.abs(s.to.lngLat[0]) > 7 && Math.abs(s.to.lngLat[1]) > 46 && s.from.title, `${name}: endpoints`);
}

for (const f of ofForm('#s= record')) {
  const name = `#s= ${f.commit} ${f.what}`;
  const s = L.sharedFromRecord(fromBinary(SharedJourneySchema, Buffer.from(f.value, 'base64')));
  assert.ok(s, `${name}: opens`);
  assert.strictEqual(s.from.kanteId, idOf(s.from.title), `${name}: from.kanteId`);
  assert.strictEqual(s.to.kanteId, idOf(s.to.title), `${name}: to.kanteId`);
  assert.strictEqual(sent(s.to.kanteId), STATION[s.to.title], `${name}: sent id`);
  assert.strictEqual(
    Buffer.from(toBinary(SharedJourneySchema, create(SharedJourneySchema, L.shareRecord(s)))).toString('base64'),
    f.value,
    `${name}: record round-trip`,
  );
}

for (const id of [
  BERLIN_ID,
  WIEN_ID,
  'st:de:09162:6',
  'st:de:08335:6554',
  'st:delfi:000320009527',
  'st:oebb:Pat:49:1349',
  'st:de:14625:7001_G',
  'st:delfi:NL:S:8400058',
  'st:wl:60 20 1',
  'st:delfi:a~b+c%d/e&f#g',
]) {
  const j = { from: BERN, to: { ...BERLIN, kanteId: id }, mode: 'arr', at: kept.at, rides: kept.rides };
  const link = new URL(L.sharedJourneyUrl(kept.page, j)).hash;
  const s = L.readSharedJourney(link);
  const st = isStationId(id);
  assert.strictEqual(s?.to.kanteId, st ? id : undefined, `#r= with ${id}`);
  assert.ok(!/\s/.test(link) && link.split('~').length === 11, `#r= link format for ${id}`);
  assert.ok(id.length <= 80, `id length <= 80 for ${id}`);
  assert.strictEqual(
    L.sharedFromRecord(fromBinary(SharedJourneySchema, toBinary(SharedJourneySchema, create(SharedJourneySchema, L.shareRecord(j)))))?.to.kanteId,
    id,
    `#s= record round-trip for ${id}`,
  );
  if (st) assert.strictEqual(sent(id), id, `sent(${id})`);
}

assert.deepStrictEqual(
  L.readSharedJourney(new URL(L.sharedJourneyUrl(kept.page, { from: BERLIN, to: WIEN, mode: 'dep', at: kept.at, rides: '' })).hash),
  {
    from: { title: 'Berlin Hbf', lngLat: BERLIN.lngLat, kanteId: undefined, subtitle: 'Train' },
    to: { title: 'Wien Hbf', lngLat: WIEN.lngLat, kanteId: WIEN_ID, subtitle: 'Train' },
    mode: 'dep',
    at: kept.at,
    rides: '',
    description: undefined,
    options: undefined,
    core: undefined,
  },
  'Berlin -> Wien full link round-trip',
);

// Search history
for (const f of ofForm('search-history-v1')) {
  const name = `search-history-v1 ${f.commit}`;
  const s = hold('search-history-v1', f.value);
  const was = JSON.parse(f.value).items as H.HistoryEntry[];
  const list = H.list();
  assert.strictEqual(list.length, 13, `${name}: 13 entries`);
  assert.deepStrictEqual(list.map((e) => e.id).sort(), was.map((e) => e.id).sort(), `${name}: same entry ids`);
  assert.strictEqual(H.entryTitle(H.frequent(3, [], undefined, kept.now + 2 * 3600e3)[0]), 'Bern', `${name}: frequent top entry`);
  assert.strictEqual(s.getItem('search-history-v1'), f.value, `${name}: read leaves storage untouched`);
  for (const e of list) {
    for (const p of e.k === 'p' ? [e.p] : e.k === 'j' ? [e.from, e.to] : []) {
      assert.strictEqual(p.kanteId, idOf(p.title), `${name}: ${p.title} kanteId`);
      assert.strictEqual(sent(p.kanteId), STATION[p.title], `${name}: ${p.title} sent id`);
    }
  }
  const cut = recentShortcuts();
  assert.strictEqual(cut.length, 2, `${name}: 2 shortcuts`);
  assert.ok(cut.every((c) => recentOf(c.link) === c.id && list.some((e) => e.id === c.id)), `${name}: shortcuts resolve to entries`);

  H.record({ k: 'p', p: historyPlace(BERN) }, kept.now + 5 * 3600e3);
  H.record({ k: 'p', p: { ...historyPlace(BERN), kanteId: 'st:8507000' } }, kept.now + 6 * 3600e3);
  assert.strictEqual(H.list().length, 13, `${name}: deduplicates Bern across spellings`);
  const topBern = H.list()[0];
  assert.strictEqual(topBern.k, 'p', `${name}: top entry is place`);
  assert.strictEqual((topBern as { p: H.HistoryPlace }).p.kanteId, 'st:8507000', `${name}: updates to latest spelling`);

  H.record({ k: 'p', p: historyPlace(BERLIN) }, kept.now + 7 * 3600e3);
  H.record({ k: 'j', from: historyPlace(BERLIN), to: historyPlace(WIEN) }, kept.now + 8 * 3600e3);
  const nowList = H.list();
  assert.strictEqual(nowList.length, 15, `${name}: 2 DACH entries appended`);
  assert.strictEqual(nowList[0].k, 'j', `${name}: top entry is Berlin->Wien journey`);
  assert.strictEqual(nowList[0].k === 'j' ? nowList[0].from.kanteId : undefined, BERLIN_ID, `${name}: journey from Berlin id`);
  assert.strictEqual(nowList[0].k === 'j' ? nowList[0].to.kanteId : undefined, WIEN_ID, `${name}: journey to Wien id`);

  const written = JSON.parse(s.getItem('search-history-v1')!);
  const before = new Map(was.map((e) => [e.id, e]));
  assert.strictEqual(written.v, 1, `${name}: envelope version 1`);
  assert.deepStrictEqual(Object.keys(written), ['v', 'items'], `${name}: envelope keys`);
  assert.ok(
    written.items.every((e: Record<string, unknown>) =>
      Object.keys(e).every((k) => ['k', 'p', 'from', 'to', 'key', 'label', 'query', 'id', 't', 's'].includes(k)),
    ),
    `${name}: allowed item keys only`,
  );
  assert.ok(
    written.items
      .filter((e: H.HistoryEntry) => before.has(e.id) && e.id !== list[0].id)
      .every((e: H.HistoryEntry) => JSON.stringify(e) === JSON.stringify(before.get(e.id))),
    `${name}: untouched entries preserved byte-for-byte`,
  );
}

hold('search-history-v1', '{"v":1,"items":[]}');
H.record({ k: 'p', p: { ...historyPlace(BERLIN), kanteId: 'st:' + 'x'.repeat(90) } }, kept.now);
assert.strictEqual(H.list().length, 1, 'history keeps entry when id exceeds 80 chars');
assert.strictEqual(H.list()[0].k, 'p', 'overlong-id entry is a place');
assert.strictEqual((H.list()[0] as { p: H.HistoryPlace }).p.kanteId, undefined, 'overlong id (>80 chars) stripped');

// Saved places
for (const f of ofForm('saved-places-v1')) {
  const name = `saved-places-v1 ${f.commit}`;
  const s = hold('saved-places-v1', f.value);
  assert.deepStrictEqual(
    S.list().map((e) => [e.role, e.p.title, e.p.kanteId]),
    [
      ['home', 'Kramgasse 49', undefined],
      ['work', 'Zürich HB', STATION['Zürich HB']],
      ['fav', 'Konstanz', STATION.Konstanz],
      ['fav', 'Bern, Zytglogge', STATION['Bern, Zytglogge']],
      ['fav', 'Kunsthaus', OTHER.Kunsthaus],
      ['fav', 'Bundesplatz 3', OTHER['Bundesplatz 3']],
    ],
    `${name}: loaded roles, titles, and kanteIds (preserving undefined)`,
  );
  assert.strictEqual(s.getItem('saved-places-v1'), f.value, `${name}: read leaves storage untouched`);
  assert.strictEqual(S.find({ title: 'Zürich HB', ll: [8.54021, 47.37818], kanteId: STATION['Zürich HB'] })?.role, 'work', `${name}: finds work by engine id`);
  assert.strictEqual(S.find({ title: 'Zurich main station', ll: [8.6, 47.4], kanteId: 'st:8503000' })?.role, 'work', `${name}: finds work by UIC spelling`);
  assert.strictEqual(S.find({ title: 'Konstanz', ll: [9.17731, 47.65875], kanteId: STATION.Konstanz })?.role, 'fav', `${name}: finds Konstanz fav`);
  assert.strictEqual(S.find({ title: 'Konstanz', ll: [9.2, 47.7], kanteId: 'st:de:08335:6554' }), null, `${name}: does not confuse distinct id`);
  assert.ok(S.setRole('home', historyPlace(BERLIN), kept.now + 1000), `${name}: sets Berlin home`);
  assert.ok(S.addFav(historyPlace(WIEN), kept.now + 2000), `${name}: adds Wien fav`);
  assert.strictEqual(S.get('home')?.p.kanteId, BERLIN_ID, `${name}: home kanteId`);
  assert.strictEqual(S.get('work')?.p.kanteId, STATION['Zürich HB'], `${name}: work preserved`);
  assert.strictEqual(S.list().length, 7, `${name}: 7 saved places`);
  const written = JSON.parse(s.getItem('saved-places-v1')!);
  assert.strictEqual(written.v, 1, `${name}: envelope version 1`);
  assert.ok(
    written.items.every((e: Record<string, unknown>) => Object.keys(e).every((k) => ['id', 'role', 'p', 'name', 't'].includes(k))),
    `${name}: allowed item keys only`,
  );
}

// Saved journeys
for (const f of ofForm('saved-journeys-v1')) {
  const name = `saved-journeys-v1 ${f.commit}`;
  const s = hold('saved-journeys-v1', f.value);
  const list = J.list(kept.now) as {
    id: string;
    j: { from: { title: string; kanteId?: string }; to: { title: string; kanteId?: string }; rides: string; description?: string };
  }[];
  assert.strictEqual(list.length, 6, `${name}: 6 saved journeys`);
  assert.strictEqual(s.getItem('saved-journeys-v1'), f.value, `${name}: read leaves storage untouched`);
  for (const e of list) {
    assert.strictEqual(e.j.from.kanteId, idOf(e.j.from.title), `${name}: ${e.j.from.title} from.kanteId`);
    assert.strictEqual(e.j.to.kanteId, idOf(e.j.to.title), `${name}: ${e.j.to.title} to.kanteId`);
    assert.strictEqual(sent(e.j.to.kanteId), STATION[e.j.to.title], `${name}: ${e.j.to.title} sent id`);
    assert.ok(e.j.rides.includes('|') && e.j.description, `${name}: rides and description present`);
    if (isStationId(e.j.from.kanteId)) {
      const altId = stopKeyOf(e.j.from.kanteId) !== e.j.from.kanteId ? 'st:' + stopKeyOf(e.j.from.kanteId) : e.j.from.kanteId;
      assert.strictEqual(
        J.find({ ...e.j, from: { ...e.j.from, lngLat: [0, 0], kanteId: altId } }, kept.now)?.id,
        e.id,
        `${name}: finds journey under alternate start spelling`,
      );
    }
  }
  const trip = {
    from: BERLIN,
    to: WIEN,
    mode: 'dep',
    at: kept.at,
    rides: 'delfi:2714_3|2026-12-10|0|9',
    description: '10:01 – 18:02 · ICE 93\n10:01 Berlin Hbf → 18:02 Wien Hbf · ICE 93',
  };
  assert.ok(J.add(trip, kept.at, kept.at + 8 * 3600, kept.now), `${name}: adds Berlin->Wien journey with two-line description`);
  assert.strictEqual((J.list(kept.now) as typeof list).length, 7, `${name}: 7 saved journeys`);
  assert.strictEqual(J.find(trip, kept.now)?.j.to.kanteId, WIEN_ID, `${name}: finds saved Berlin->Wien journey`);
  const written = JSON.parse(s.getItem('saved-journeys-v1')!);
  const was = new Map((JSON.parse(f.value).items as { id: string }[]).map((e) => [e.id, e]));
  assert.strictEqual(written.v, 1, `${name}: envelope version 1`);
  assert.ok(
    written.items
      .filter((e: { id: string }) => was.has(e.id))
      .every((e: { id: string }) => JSON.stringify(e) === JSON.stringify(was.get(e.id))),
    `${name}: prior saved journeys preserved byte-for-byte`,
  );
}

assert.strictEqual(sameStation(BERN_ID, 'st:8507000'), true, 'Bern spellings match');
assert.strictEqual(sameStation(STATION.Konstanz, STATION['Konstanz, Bahnhof']), false, 'Konstanz and bus stop are distinct');

// Board deep links
const boardCases: readonly [string, string | null][] = [
  ['#go=board&id=8507000', '8507000'],
  ['#go=board&id=8591187', '8591187'],
  ['#go=board&id=st:de:11000:900003201', BERLIN_ID],
  ['#go=board&id=st%3Ade%3A11000%3A900003201', BERLIN_ID],
  ['#go=board&id=st:at:49:1349', WIEN_ID],
  ['#go=board&id=st:Parent8014586', 'st:Parent8014586'],
  ['#go=board&id=st:Parentch:1:sloid:7000', '8507000'],
  ['#go=board&id=st%3Adelfi%3Aa~b%2Bc', 'st:delfi:a~b+c'],
  ['#go=board', null],
  ['#go=board&id=', null],
  ['#go=board&id=850700', null],
  ['#go=board&id=addr:1', null],
  ['#go=board&id=st:', null],
  ['#go=board&id=st:a%20b', null],
  ['#go=board&id=st:%E0%A4%A', null],
  ['#go=board&id=8507000&x=1', null],
  ['#go=board&id=st:' + 'x'.repeat(200), null],
];
for (const [hash, want] of boardCases) {
  assert.strictEqual(boardOf(hash), want, `boardOf(${hash})`);
}

console.log('station storage: ok');
