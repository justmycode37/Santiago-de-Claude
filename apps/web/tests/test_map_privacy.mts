import {
  SRC_URL,
  eq,
  fakeEl,
  finish,
  loadMod,
  nothing,
  testAsync,
  withGlobals,
  withMocks,
  withRules,
} from './test-util.mts';
import { incomingLink, linkedStation, publicPoint, publicRoute } from '../src/public-points.ts';

withRules();
await (await import('../src/rules.ts')).loadRules();

await testAsync('saved points and copies of a linked station do not inherit provenance', async () => {
  const from = { title: 'A', kanteId: 'st:a', lngLat: publicPoint([7, 47]) };
  const to = { title: 'B', kanteId: 'st:b', lngLat: publicPoint([8, 47]) };
  eq(publicRoute(to.lngLat, from.lngLat), true);
  eq(publicRoute(to.lngLat, structuredClone(from.lngLat)), false);
  const trip = { from, to, rides: 'st:a|1|st:b|IC', at: 1800000000, mode: 'dep' as const };
  incomingLink(trip);
  eq(linkedStation(from.lngLat, to, null), 'st:a');
  eq(linkedStation(from.lngLat, structuredClone(to), null), undefined);
  eq(linkedStation(to.lngLat, from, null), undefined);
  const via = { title: 'Pin', kanteId: 'pl:x', lngLat: publicPoint([7, 46]), stayS: 0 };
  incomingLink({ ...trip, via });
  eq(linkedStation(from.lngLat, to, via), undefined);
});

await testAsync(
  'a trusted pan away from GPS can choose a public map, but never a private trip or a recenter',
  async () => {
    const events: Record<string, (e: object) => void> = {};
    const gps = [7.44, 46.95],
      center = [...gps];
    const journey = { via: null as object | null };
    const map = {
      on: (name: string, fn: (e: object) => void) => {
        events[name] = fn;
      },
      getCenter: () => ({ toArray: () => center }),
      getBounds: () => ({ contains: ([x]: number[]) => Math.abs(center[0] - x) < 0.1 }),
    };
    await withMocks(
      [
        ['map.ts', { map }],
        ['location.ts', { userLngLat: gps }],
        ['state.ts', { journey, searchState: {} }],
      ],
      async () => {
        const { publicMap } = await loadMod('search-map.ts?gps');
        function move(x: number, trusted?: boolean) {
          const e = { originalEvent: { isTrusted: trusted } };
          events.movestart(e);
          if (trusted !== undefined) events.dragstart(e);
          center[0] = x;
          events.moveend(e);
          return publicMap();
        }
        eq([publicMap(), move(7.46, true), move(8, false), move(8.5, true)], [false, false, false, true]);
        gps[0] = 8.51;
        eq(publicMap(), false, 'a new visible fix is used by line search');
        journey.via = {};
        eq(move(7.9, true), false);
        journey.via = null;
        eq([publicMap(), move(7.9, true), move(8.1, true), move(7.2)], [false, false, true, false]);
      },
    );
  },
);

await testAsync('Explore gives public coordinates only to the catalogue destination', async () => {
  const at: LngLat = [8, 47],
    origin = publicPoint([7.44, 46.95]);
  const routes: boolean[] = [];
  const choose = ({ lngLat }: { lngLat: LngLat }) => routes.push(publicRoute(origin, lngLat));
  await withMocks(
    [
      ['location.ts', { recoverWatch: nothing }],
      ['map.ts', { map: {} }],
      ['trip-ends.ts', { openPlaceResult: choose, showDestinationJourney: choose, startHere: () => true }],
      ['journey-steps.ts', { modeOf: nothing }],
      ['engine.ts', { KANTE: {} }, SRC_URL],
      ['engine-journey.ts', { KanteJourney: {}, runs: nothing }, SRC_URL],
      ['extensions/runtime.ts', { EXTENSIONS: {} }, SRC_URL],
      ['layers.ts', { LAYERS: {} }, SRC_URL],
      ['settings.ts', { SETTINGS: {} }, SRC_URL],
      ['toast.ts', { showToast: nothing }, SRC_URL],
      ['shell/menu.ts', { showEvents: nothing }, SRC_URL],
      ['shell/pages.ts', { go: nothing }, SRC_URL],
    ],
    async () => {
      const { openTrip, plan } = await loadMod('explore/open.ts', SRC_URL);
      openTrip({ kind: 'museum', at });
      plan({ kind: 'ski', at, why: {} }, {});
      eq(routes, [true, true]);
      eq(publicRoute(origin, at), false);
    },
  );
});

await testAsync('hikes keep a private view and a GPX without heights off the network', async () => {
  const requests: string[] = [];
  const layers = new Map<string, { reopen: (p: object) => void }>();
  const el = () => fakeEl({ dataset: {}, value: '', replaceChildren: nothing });
  const map = {
    getZoom: () => 13,
    getBounds: () => ({ getWest: () => 7, getEast: () => 8, getSouth: () => 46, getNorth: () => 47 }),
    getCanvas: () => ({ clientWidth: 400, clientHeight: 700 }),
    getLayer: nothing,
    getSource: nothing,
    setPadding: nothing,
    fitBounds: nothing,
  };
  let manual = false;
  await withMocks(
    [
      [
        'maplibre-gl',
        {
          LngLatBounds: class {
            extend() {
              return this;
            }
          },
        },
        'pkg',
      ],
      ['map.ts', { map }],
      ['search-map.ts', { publicMap: () => manual }],
      ['map-bar.ts', { mapBarSpace: nothing }],
      ['map-space.ts', { mapSpace: {} }],
      ['terrain.ts', { overDraped: nothing }],
      ['sheet.ts', { h: el, kBtn: el }],
      ['trip-ends.ts', { setField: nothing, showDestinationJourney: nothing, topUiBottom: nothing }],
      ['search.ts', { clears: {}, inputs: {} }],
      ['routing.ts', { endJourney: nothing }],
      ['journey-nav.ts', { planLayer: {} }],
      ['state.ts', { journey: {} }],
      ['categories.ts', { exitCategory: nothing }],
      ['location.ts', { hereNow: nothing, takenFix: nothing, whenLocated: nothing }],
      ['dom.ts', { mk: el }, SRC_URL],
      ['settings.ts', { SETTINGS: {} }, SRC_URL],
      ['toast.ts', { showToast: nothing }, SRC_URL],
      ['extensions/host.ts', { attrs: Object, dropMap: nothing, hashId: nothing, mapOn: nothing }, SRC_URL],
    ],
    async () =>
      withGlobals(
        {
          window: { innerWidth: 900 },
          document: { body: el(), querySelector: nothing, getElementById: () => ({ before: nothing }) },
          setInterval: nothing,
          fetch: async (url: string) => {
            requests.push(new URL(url).pathname);
            return { ok: true, json: async () => ({ results: [] }) };
          },
        },
        async () => {
          const { activate } = await loadMod('extensions/hiking/index.ts', SRC_URL);
          const hike = {
            id: 'g:mine',
            name: 'Mine',
            stretch: '',
            points: [
              [8, 47],
              [8.1, 47.1],
            ],
          };
          activate({
            signal: new AbortController().signal,
            storage: { get: () => JSON.stringify([hike]) },
            layer: (name: string, layer: { reopen: (p: object) => void }) => layers.set(name, layer),
            listen: nothing,
            readAddress: nothing,
            contribute: nothing,
            onDispose: nothing,
          });
          layers.get('hikes')!.reopen({});
          layers.get('hike')!.reopen({ d: hike.id });
          eq(requests, []);
          manual = true;
          layers.get('hikes')!.reopen({});
          eq(requests, ['/rest/services/api/MapServer/identify']);
        },
      ),
  );
});
finish();
