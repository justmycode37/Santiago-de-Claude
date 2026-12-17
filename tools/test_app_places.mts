// App places, search & location tests: category chip ordering & toast races (categories.ts),
// Enter-to-open-place race (trip-ends.ts), fixes outside Switzerland (location.ts), and
// swisstopo search label parsing (search.ts).
//
//   node --experimental-test-module-mocks tools/test_app_places.mts
import { APP_URL, SRC_URL, assert, defer, eq, finish, group, nothing, testAsync, withMocks } from './test-util.mts';

group('App places, search & location');

await testAsync('categories: time-of-day chip ordering & stale load toast isolation', async () => {
  interface El {
    children: unknown[];
    style: object;
    classList: { add(): void; remove(): void };
    append(...x: unknown[]): void;
    appendChild(x: unknown): void;
  }
  const el = (): El => {
    const e: El = {
      children: [],
      style: {},
      classList: { add: nothing, remove: nothing },
      append: (...x) => { e.children.push(...x); },
      appendChild: (x) => { e.children.push(x); },
    };
    return e;
  };
  (globalThis as Record<string, unknown>).document = { createElement: el };
  const list = el();
  const toast = { textContent: '', shown: false };
  let toastId = 0;
  let clock = 0;
  const showToast = (m: string) => {
    toast.textContent = m;
    toast.shown = true;
    return ++toastId;
  };
  const hideToast = (id: number) => {
    if (id === toastId) toast.shown = false;
  };
  const shows = (m: string | RegExp) =>
    toast.shown && (typeof m === 'string' ? toast.textContent === m : m.test(toast.textContent));
  let online = defer<{ results: unknown[] } | null>();
  let sheet = defer<object | null>();
  const searchState: { category: unknown; results: unknown[]; reqId: number } = {
    category: null, results: [], reqId: 0,
  };

  await withMocks([
    ['map.ts', {
      map: {
        getBounds: () => ({
          getWest: () => 0, getSouth: () => 0, getEast: () => 0, getNorth: () => 0, contains: () => true,
        }),
      },
    }],
    ['overlays.ts', { refreshOverlays: nothing }],
    ['toast.ts', { showToast, hideToast }, SRC_URL],
    ['search.ts', {
      KIND: new Proxy({}, { get: () => ({ color: '', svg: '' }) }),
      inputs: { to: { value: '' } },
      list,
    }],
    ['search-places.ts', {
      NEAR_PHRASE: /$^/,
      fold: (s: string) => s.toLowerCase(),
      searchOrigin: () => [7.44, 46.95],
      searchPlaces: () => ({ kinds: [] }),
      searchPlacesOnline: () => online.p,
    }],
    ['search-pins.ts', {
      areaChip: {}, clearPlacePins: nothing, loadPlaceSheet: () => sheet.p, onTap: nothing,
    }],
    ['trip-ends.ts', { closeSearch: nothing, setField: nothing }],
    ['map-places.ts', { loadPlaces: () => Promise.resolve() }],
    ['geo.ts', { distKm: () => 0 }, SRC_URL],
    ['routing.ts', { endJourney: nothing }],
    ['search-history-ui.ts', { rememberCategory: nothing }],
    ['state.ts', { journey: {}, searchState }],
    ['places.ts', {
      PlaceSearch: { wantsDetails: () => false, matchCategory: () => null },
      nearestPool: () => [],
    }, SRC_URL],
    ['settings.ts', { SETTINGS: { prefs: () => ({}) } }, SRC_URL],
    ['extensions/slots.ts', { SLOTS: { list: () => [] } }, SRC_URL],
    ['layers.ts', { LAYERS: { kind: () => ({ open: nothing, closed: nothing }) } }, SRC_URL],
    ['platforms.ts', { openNearestBoard: () => Promise.resolve(false) }],
    ['location.ts', { userLngLat: null }],
    ['now.ts', { nowMs: () => clock }, SRC_URL],
  ], async () => {
    const cats = await import(new URL('categories.ts?p1', APP_URL).href);
    const firstChips = (h: number) => {
      clock = Date.UTC(2026, 11, 10, h - 1, 30);
      list.children.length = 0;
      cats.renderCategories();
      return ((list.children[0] as El).children[1] as El).children
        .map((b) => (b as El).children[1])
        .filter((t) => t !== 'Departures')
        .slice(0, 3)
        .join(', ');
    };
    const NIGHT = 'Bars, Restaurants, Hotels';
    eq(firstChips(23), NIGHT);
    for (const h of [0, 1, 2, 3, 4]) eq(firstChips(h), NIGHT);
    eq(firstChips(5), 'Cafés, Bakeries, Supermarkets');
    eq(firstChips(12), 'Restaurants, Cafés, Supermarkets');

    type Cat = { key: string; label: string; query?: string };
    const A: Cat = { key: 'cafes', label: 'Cafés', query: 'cafe' };
    const B: Cat = { key: 'bars', label: 'Bars', query: 'bar' };
    const tick = () => new Promise((r) => setTimeout(r, 0));
    const load = (c: Cat) => {
      searchState.category = c;
      online = defer();
      sheet = defer();
      return { online, sheet, done: cats.loadCategory(c, false) };
    };
    const done = async (
      l: ReturnType<typeof load>,
      mod: object | null = {},
      res: { results: unknown[] } | null = { results: [] },
    ) => {
      l.online.res(res);
      l.sheet.res(mod);
      await l.done;
      await tick();
    };

    let a = load(A);
    const b = load(B);
    assert(shows('Finding the best bars here…'), 'bars loading');
    await done(a);
    assert(shows('Finding the best bars here…'), 'stale preserves newer');
    await done(b);

    a = load(A);
    load(B);
    showToast('Something went wrong.');
    await done(a);
    assert(shows('Something went wrong.'), 'stale preserves error');

    a = load(A);
    const a2 = load(A);
    toast.textContent = 'Suche die besten Cafés hier…';
    await done(a);
    assert(shows('Suche die besten Cafés hier…'), 'translated preserved');
    await done(a2);
    assert(!/Suche/.test(toast.textContent) || !toast.shown, 'current hides translated');

    a = load(A);
    a.online.res(null);
    showToast('The places could not be shown. Check the connection and try again.');
    a.sheet.res(null);
    await a.done;
    await tick();
    assert(shows(/could not be shown/), 'sheet error preserved');

    a = load(A);
    await done(a);
    assert(shows('No cafés found here.'), 'empty toast');

    a = load(A);
    cats.exitCategory();
    await done(a);
    assert(!toast.shown, 'exit clears toast');
  });
});

await testAsync('trip-ends: Enter opens single place card & ignores superseded requests', async () => {
  const any: unknown = new Proxy(function () {}, {
    get: (_t, k) => (k === 'then' ? undefined : k === Symbol.toPrimitive ? () => 0 : any),
    apply: () => any,
    construct: () => any as object,
  });
  const stub = (names: string[], extra: Record<string, unknown> = {}) => ({
    ...Object.fromEntries(names.map((n) => [n, any])),
    ...extra,
  });
  Object.assign(globalThis, { document: any, window: any, HTMLElement: class {}, ResizeObserver: any });
  let submit: ((e: object) => Promise<void>) | null = null;
  let sheet!: (mod: object | null) => void;
  const form = {
    addEventListener: (t: string, fn: (e: object) => Promise<void>) => {
      if (t === 'submit') submit = fn;
    },
  };
  const searchState: Record<string, unknown> = {
    field: 'to', reqId: 0, results: [], last: null, placeCategory: null,
  };
  const place = { title: 'Café Fédéral', origin: 'place' };

  await withMocks([
    ['map.ts', stub(['map'])],
    ['theme.ts', stub(['root']), SRC_URL],
    ['menu.ts', stub(['setMenu'])],
    ['location.ts', { userLngLat: null }],
    ['search.ts', stub(['clears', 'destMarker', 'list', 'startMarker', 'wrap'], {
      FIELDS: ['from', 'to'],
      form,
      inputs: { from: any, to: { value: 'cafe federal', blur: nothing, addEventListener: nothing } },
      isPlaceResult: (r: { origin?: string }) => r.origin === 'place',
    })],
    ['search-places.ts', stub(['search', 'searchKept', 'typeAhead', 'typeAheadOff'])],
    ['search-pins.ts', stub(['areaChip', 'clearPlacePins', 'filled', 'pins', 'render', 'showPlacesOnMap'], {
      loadPlaceSheet: () => new Promise((r) => { sheet = r; }),
    })],
    ['pins.ts', stub(['armPin', 'pinMenu'])],
    ['platforms.ts', stub(['closeBoard'])],
    ['categories.ts', stub(['enterCategory'], { categoryForText: () => null })],
    ['map-places.ts', stub(['loadPlaces'])],
    ['sheet.ts', stub(['overSearch', 'placeSheet', 'sheetDetent'])],
    ['sheet-content.ts', stub(['renderFoot', 'renderHead'])],
    ['pill.ts', stub(['startJourney'])],
    ['routing.ts', stub(['endJourney'])],
    ['follow-cam.ts', stub(['stopFollowCam'])],
    ['search-history-ui.ts', stub(['rememberChoice', 'rememberTrip'], { pickTypedHistory: () => false })],
    ['saved-places-ui.ts', stub(['endSetting', 'saveChoice'], { settingRole: () => null })],
    ['state.ts', stub(['placeView', 'planOrigin'], { journey: {}, searchState })],
    ['shared-journey.ts', stub(['sharedQuery']), SRC_URL],
    ['layers.ts', stub(['LAYERS']), SRC_URL],
    ['journey-nav.ts', stub(['followLayer'])],
    ['toast.ts', stub(['showToast']), SRC_URL],
    ['geo.ts', stub(['distKm']), SRC_URL],
    ['wake-lock.ts', stub(['keepScreenOn'])],
    ['engine.ts', stub(['KANTE']), SRC_URL],
    ['journey-copy.ts', stub(['planChanged'])],
    ['trip-reminders.ts', stub(['cancelReminders', 'startedFollowing'])],
  ], async () => {
    const ends = await import(new URL('trip-ends.ts?p2', APP_URL).href);
    ends.start();
    assert(!!submit, 'submit wired');
    const shown: unknown[] = [];
    const mod = { showPlace: (r: unknown) => shown.push(r) };
    const tick = () => new Promise((r) => setTimeout(r, 0));
    const enter = async () => {
      searchState.results = [place];
      searchState.last = { field: 'to', text: 'cafe federal' };
      await submit!({ preventDefault: nothing });
    };

    await enter();
    sheet(mod);
    await tick();
    assert(shown.length === 1 && shown[0] === place, 'opens card');

    await enter();
    (searchState.reqId as number)++;
    sheet(mod);
    await tick();
    eq(shown.length, 1);

    await enter();
    searchState.debounce = setTimeout(() => { (searchState.reqId as number)++; }, 0);
    await enter();
    await new Promise((r) => setTimeout(r, 5));
    sheet(mod);
    await tick();
    eq(shown.length, 2);
  });
});

await testAsync('location outside Switzerland & swisstopo search labels', async () => {
  const el = () => ({
    style: {},
    className: '',
    classList: { add: nothing, remove: nothing },
    setAttribute: nothing,
    querySelector: () => ({}),
  });
  (globalThis as Record<string, unknown>).document = { createElement: el, getElementById: el };
  const toasts: string[] = [];
  class Marker {
    _map: unknown = null;
    setLngLat() { return this; }
    addTo(m: unknown) { this._map = m; return this; }
    getLngLat() { return { toArray: () => [0, 0] }; }
  }

  await withMocks([
    ['maplibre-gl', { Marker }, 'pkg'],
    ['map.ts', {
      CH_BOUNDS: [[5.9, 45.8], [10.5, 47.9]],
      LAST_LOCATION_KEY: { set: nothing },
      map: { getZoom: () => 15, isZooming: () => false, jumpTo: nothing },
    }],
    ['toast.ts', { showToast: (m: string) => toasts.push(m), appSettingsAction: () => null }, SRC_URL],
    ['search.ts', { destMarker: {}, startMarker: {}, inputs: { from: {} } }],
    ['live-line.ts', { scheduleProgress: nothing }],
    ['state.ts', { journey: {} }],
    ['walk-pace.ts', { WALK_PACE: { attach: nothing } }, SRC_URL],
    ['extensions/slots.ts', { SLOTS: { emit: nothing } }, SRC_URL],
    ['heading.ts', { startHeading: nothing }],
  ], async () => {
    const loc = await import(new URL('location.ts?p3', APP_URL).href);
    let t = Date.now() - 60000;
    const fix = (lng: number, lat: number, simulated = false) => ({
      coords: { longitude: lng, latitude: lat, accuracy: 10 },
      timestamp: (t += 1000),
      simulated,
    });
    const PARIS = [2.35, 48.86] as const;
    const BERN = [7.44, 46.95] as const;
    const outside = () => toasts.filter((m) => /outside Switzerland/.test(m)).length;

    let released = false;
    let atOnce = false;
    const waited = loc.whenLocated(60000).then(() => { released = true; });
    loc.onPosition(fix(...PARIS));
    await Promise.race([waited, new Promise((r) => setTimeout(r, 50))]);
    assert(released && loc.userLngLat === null, 'whenLocated released');

    for (let i = 0; i < 5; i++) loc.onPosition(fix(...PARIS));
    eq(outside(), 1);
    toasts.push('other');
    loc.onPosition(fix(...PARIS));
    eq(toasts.at(-1), 'other');

    loc.whenLocated(60000).then(() => { atOnce = true; });
    await new Promise((r) => setTimeout(r, 0));
    assert(atOnce, 'immediate while outside');

    loc.onPosition(fix(...BERN));
    assert(Array.isArray(loc.userLngLat), 'inside CH');
    loc.onPosition(fix(...PARIS));
    eq(outside(), 2);

    loc.onPosition(fix(...BERN));
    loc.onPosition(fix(...PARIS));
    const s1 = outside();
    loc.onPosition({ ...fix(...BERN), timestamp: t - 30000 });
    loc.onPosition(fix(...PARIS));
    eq(outside(), s1);

    loc.onPosition(fix(...BERN));
    const t1 = t;
    loc.onPosition(fix(...PARIS));
    loc.onPosition(fix(...PARIS));
    const s2 = outside();
    loc.onPosition({ ...fix(...BERN), timestamp: t1 + 500 });
    assert(loc.isOutside(), 'older fix ignored');
    loc.onPosition(fix(...PARIS));
    eq(outside(), s2);

    const bef = outside();
    loc.onPosition(fix(7.45, 46.96, true));
    eq((loc.userLngLat as number[])[0], 7.45);
    loc.onPosition(fix(...PARIS, true));
    loc.onPosition(fix(...PARIS, true));
    eq(outside(), bef + 1);
  });

  await withMocks([['maplibre-gl', { Marker }, 'pkg']], async () => {
    const { parseResult } = await import(new URL('search.ts?p4', APP_URL).href);
    const gaz = (label: string) => parseResult({ label, origin: 'gazetteer' });
    const q = gaz('<i>Quartier</i> <b>Bahnhof - Werft</b> (LU) - Luzern');
    assert(q.title === 'Bahnhof - Werft' && /Luzern/.test(q.subtitle) && !/Werft/.test(q.subtitle), 'hyphen in title');
    const aare = gaz('<i>Fliessgewaesser</i> <b>Aare</b> (BE) - Unterseen,Ringgenberg (BE),Interlaken');
    assert(/Unterseen \+2/.test(aare.subtitle), 'multi muni');
    const ex = gaz('<i>Ausfahrt</i> <b>St. Gallen-Winkeln</b> (SG) - St. Gallen');
    assert(ex.title === 'St. Gallen-Winkeln' && /St\. Gallen/.test(ex.subtitle), 'plain hyphen');
    const amp = gaz('<i>Schul- und Hochschulareal</i> <b>Privatschule SchülerIn & Co.</b> (LU) - Ebikon');
    assert(amp.title === 'Privatschule SchülerIn & Co.' && /Ebikon/.test(amp.subtitle), 'raw ampersand');
    const blonay = gaz('<i>Ort</i> <b>St-Légier-La Chiésaz</b> (VD) - Blonay - Saint-Légier');
    assert(/Blonay - Saint-Légier/.test(blonay.subtitle), 'hyphen in muni');
    const lavaux = gaz('<i>Region</i> <b>Lavaux</b> (VD) - Blonay - Saint-Légier,Vevey,Montreux');
    assert(/Blonay - Saint-Légier \+2/.test(lavaux.subtitle), 'hyphen in multi muni');
    assert(/Bar/.test(gaz('<i>Ort</i> <b>Foo</b> - Bar').subtitle), 'no canton');
  });
});

finish('app_places');
// location.ts keeps its 60s whenLocated() timeout ref'd; exit once all tests finish.
process.exit(process.exitCode || 0);
