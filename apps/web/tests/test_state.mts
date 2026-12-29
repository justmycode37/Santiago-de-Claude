import assert from 'node:assert/strict';
import { describe, it } from 'node:test';
import { create } from '@bufbuild/protobuf';
import {
  AppStore,
  STORAGE_KEYS,
  placeFromProto,
  savedJourneyFromJourney,
  walkSpeedMetersPerSec,
  type PlaceItem,
  type StorageLike,
} from '../src/state.ts';
import {
  CoordSchema,
  JourneySchema,
  LegSchema,
  LineSchema,
  Mode,
  PlaceKind,
  PlaceSchema,
  QuaySchema,
  RideLegSchema,
  StopCallSchema,
} from '../src/gen/kante/v1/engine_pb.js';

function createMemoryStorage(initial: Record<string, string> = {}): StorageLike & { data: Map<string, string> } {
  const data = new Map<string, string>(Object.entries(initial));
  return {
    data,
    getItem: (k) => data.get(k) ?? null,
    setItem: (k, v) => {
      data.set(k, v);
    },
    removeItem: (k) => {
      data.delete(k);
    },
  };
}

const BERN: PlaceItem = { id: 'st:8507000', name: 'Bern', lat: 46.9488, lon: 7.4391, kind: PlaceKind.STATION };
const ZURICH: PlaceItem = { id: 'st:8503000', name: 'Zürich HB', lat: 47.3778, lon: 8.5402, kind: PlaceKind.STATION };
const OLTEN: PlaceItem = { id: 'st:8500218', name: 'Olten', lat: 47.3519, lon: 7.9077, kind: PlaceKind.STATION };

function makeJourney(id: string, dep: number, line = 'IC8') {
  return create(JourneySchema, {
    id,
    dep,
    arr: dep + 3400,
    durationS: 3400,
    transfers: 0,
    legs: [
      create(LegSchema, {
        kind: {
          case: 'ride',
          value: create(RideLegSchema, {
            line: create(LineSchema, { name: line, mode: Mode.RAIL }),
            from: create(StopCallSchema, {
              aimedDep: dep,
              dep,
              quay: create(QuaySchema, { stationId: BERN.id, stationName: BERN.name }),
            }),
            to: create(StopCallSchema, {
              arr: dep + 3400,
              quay: create(QuaySchema, { stationId: ZURICH.id, stationName: ZURICH.name }),
            }),
          }),
        },
      }),
    ],
  });
}

describe('AppStore state transitions and persistence', () => {
  it('manages origin, destination, via stops, swap, and mode filters', () => {
    const store = new AppStore(createMemoryStorage(), 'en');
    let notifications = 0;
    const unsub = store.subscribe(() => notifications++);

    store.setOrigin(BERN);
    store.setDestination(ZURICH);
    store.addVia(OLTEN);
    assert.equal(store.getState().origin?.id, BERN.id);
    assert.equal(store.getState().destination?.id, ZURICH.id);
    assert.equal(store.getState().via.length, 1);

    store.swapEndpoints();
    assert.equal(store.getState().origin?.id, ZURICH.id);
    assert.equal(store.getState().destination?.id, BERN.id);

    store.toggleMode(Mode.RAIL);
    store.toggleMode(Mode.TRAM);
    assert.deepEqual(store.getState().options.modes, [Mode.RAIL, Mode.TRAM]);
    store.toggleMode(Mode.RAIL);
    assert.deepEqual(store.getState().options.modes, [Mode.TRAM]);

    store.removeVia(0);
    assert.equal(store.getState().via.length, 0);
    assert.ok(notifications >= 6);
    unsub();
  });

  it('paginates earlier and later journeys without duplicates', () => {
    const store = new AppStore(createMemoryStorage(), 'en');
    const j1 = makeJourney('j1', 1767000000);
    const j2 = makeJourney('j2', 1767001800);
    const j0 = makeJourney('j0', 1766998200);
    const j3 = makeJourney('j3', 1767003600);

    store.setPlanResult({
      journeys: [j1, j2],
      walkOnly: null,
      earlier: 'cur-early-1',
      later: 'cur-late-1',
      realtime: true,
    });
    assert.equal(store.getState().selectedJourneyId, 'j1');

    store.setPlanResult({
      journeys: [j0, j1],
      walkOnly: null,
      earlier: 'cur-early-2',
      later: 'ignored-later',
      realtime: true,
      appendMode: 'earlier',
    });
    assert.deepEqual(
      store.getState().journeys.map((j) => j.id),
      ['j0', 'j1', 'j2'],
    );
    assert.equal(store.getState().earlierCursor, 'cur-early-2');
    assert.equal(store.getState().laterCursor, 'cur-late-1');

    store.setPlanResult({
      journeys: [j2, j3],
      walkOnly: null,
      earlier: 'ignored-early',
      later: 'cur-late-2',
      realtime: true,
      appendMode: 'later',
    });
    assert.deepEqual(
      store.getState().journeys.map((j) => j.id),
      ['j0', 'j1', 'j2', 'j3'],
    );
    assert.equal(store.getState().laterCursor, 'cur-late-2');
  });

  it('persists saved places, saved journeys, history, and settings across reloads', () => {
    const storage = createMemoryStorage();
    const store1 = new AppStore(storage, 'en');

    store1.savePlace(BERN, 'home');
    store1.savePlace(ZURICH, 'work');
    store1.recordHistory(OLTEN);

    const journey = makeJourney('j1', 1767000000, 'IC1');
    const saved = savedJourneyFromJourney(journey, BERN, ZURICH, [OLTEN], 1767000000000);
    store1.saveJourney(saved);
    assert.equal(store1.isJourneySaved(journey), true);

    store1.updateSettings({ theme: 'dark', lang: 'de', walkSpeed: 'fast', stepFree: true, showVehicles: true });

    const store2 = new AppStore(storage, 'en');
    assert.equal(store2.getState().savedPlaces.length, 2);
    assert.equal(store2.getState().savedPlaces.find((p) => p.label === 'home')?.id, BERN.id);
    assert.equal(store2.getState().savedJourneys.length, 1);
    assert.equal(store2.getState().savedJourneys[0].lines[0], 'IC1');
    assert.equal(store2.getState().history[0].id, OLTEN.id);
    assert.equal(store2.getState().settings.theme, 'dark');
    assert.equal(store2.getState().settings.lang, 'de');
    assert.equal(store2.getState().settings.walkSpeed, 'fast');
    assert.equal(store2.getState().options.stepFree, true);

    store2.removeSavedPlace(BERN);
    assert.equal(store2.isPlaceSaved(BERN), false);
    store2.removeSavedJourney(saved.id);
    assert.equal(store2.getState().savedJourneys.length, 0);
    store2.clearHistory();
    assert.equal(store2.getState().history.length, 0);
    store2.resetSettings();
    assert.equal(store2.getState().settings.theme, 'system');
  });

  it('recovers cleanly from corrupt or partial JSON in localStorage', () => {
    const storage = createMemoryStorage({
      [STORAGE_KEYS.savedPlaces]: '{corrupt json',
      [STORAGE_KEYS.savedJourneys]: JSON.stringify([null, { bad: true }, { from: BERN, to: ZURICH, dep: 100 }]),
      [STORAGE_KEYS.history]: JSON.stringify([
        { name: '', lat: 47, lon: 8 },
        { name: 'Valid', lat: 47, lon: 8 },
      ]),
      [STORAGE_KEYS.settings]: JSON.stringify({ theme: 'neon', lang: 'zz', walkSpeed: 'warp', engineUrl: 'ftp://bad' }),
    });

    const store = new AppStore(storage, 'fr');
    assert.deepEqual(store.getState().savedPlaces, []);
    assert.equal(store.getState().savedJourneys.length, 1);
    assert.equal(store.getState().history.length, 1);
    assert.equal(store.getState().history[0].name, 'Valid');
    assert.equal(store.getState().settings.theme, 'system');
    assert.equal(store.getState().settings.lang, 'fr');
    assert.equal(store.getState().settings.walkSpeed, 'normal');
    assert.ok(store.getState().settings.engineUrl.startsWith('https://'));
  });

  it('converts proto Place and walk speed presets accurately', () => {
    const proto = create(PlaceSchema, {
      id: 'st:8507000',
      name: 'Bern',
      detail: 'BE',
      kind: PlaceKind.STATION,
      pos: create(CoordSchema, { latE7: 469488000, lonE7: 74391000 }),
      modes: [Mode.RAIL, Mode.TRAM],
    });
    const item = placeFromProto(proto);
    assert.equal(item.name, 'Bern');
    assert.equal(item.detail, 'BE');
    assert.deepEqual(item.modes, [Mode.RAIL, Mode.TRAM]);
    assert.equal(walkSpeedMetersPerSec('slow'), 0.9);
    assert.equal(walkSpeedMetersPerSec('normal'), 1.25);
    assert.equal(walkSpeedMetersPerSec('fast'), 1.5);
  });
});
