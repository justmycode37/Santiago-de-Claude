// Test that ski, mtb, and 3D stations add-ons never send stop/place/station names to Google Translate
// (apps/web/src/translate.ts), and keep names intact for screen readers (apps/web/tests/test-util.mts namesKept).
//   node --experimental-test-module-mocks apps/web/tests/test_addon_names.mts
import { create, type MessageInitShape } from '@bufbuild/protobuf';
import { LiveState, Mode, WalkKind, coord, type Leg, type Quay } from '../src/kante-api.ts';
import { LegSchema, PlanResponseSchema, RideLegSchema } from '../src/gen/kante/v1/engine_pb.js';
import { DEFAULT_PREFS as SKI_PREFS, skiRouteOptions, type SkiArea } from '../src/extensions/ski/route.ts';
import { DEFAULT_PREFS as MTB_PREFS, mtbRouteOptions, type MtbArea } from '../src/extensions/mtb/route.ts';
import { placeWords } from '../src/station-route.ts';
import { loadRules } from '../src/rules.ts';
import {
  withRules,
  SRC_URL,
  check,
  chosen,
  finish,
  group,
  loadMod,
  loadStation,
  namesKept,
  nothing,
} from './test-util.mts';
import { publicPoint } from '../src/public-points.ts';
import { fromSwiss, nextDay, swissDate } from '../src/swiss-time.ts';
import { FEl, setupTranslateDom, type FNode } from './test_translate_sweep.mts';
import { installSheetMocks, mkQuay, mkWalkLeg, type PointInit } from './test_translate_names.mts';

withRules();
await loadRules();
const { body, el, asked, files, wait } = setupTranslateDom({
  STATION_LAYOUT_IDS: ['8599999'],
  getComputedStyle: () => ({ getPropertyValue: () => '', bottom: '' }),
  ResizeObserver: class {
    observe = nothing;
    disconnect = nothing;
  },
});
const mapOf: Record<string, unknown> = {
  getZoom: () => 5,
  getLayersOrder: () => [],
  getSource: () => undefined,
  getLayer: () => undefined,
  isZooming: () => false,
};
const map = new Proxy(mapOf, { get: (t, k: string) => t[k] ?? nothing });
const G: { sameEnds(a: object, b: object): boolean; lengthKm(cs: LngLat[]): number } = await loadMod('geo.ts', SRC_URL);
const viaSet: unknown[] = [],
  toasts: unknown[] = [],
  STATION = 'Zqxbahnhof Nord';
const platformPopup = {
  setLngLat: () => platformPopup,
  setDOMContent: () => platformPopup,
  addTo: () => platformPopup,
  remove: nothing,
  getElement: () => null,
};
const answers: { to: LngLat; via: boolean; res: object }[] = [];
const plan = async (q: { to: { pos: { lonE7: number; latE7: number } }; via?: unknown[] }) => {
  const to: LngLat = [q.to.pos.lonE7 / 1e7, q.to.pos.latE7 / 1e7];
  return chosen(
    answers.find((a) => Math.hypot(a.to[0] - to[0], a.to[1] - to[1]) < 1e-6 && a.via === !!q.via?.length)?.res ?? null,
  );
};
const marker = { remove: nothing, setLngLat: nothing, _map: null };
const { journeyEl } = installSheetMocks(body, el, {
  'map.ts': {
    map,
    dropPadding: nothing,
    CH_BOUNDS: [
      [5.9, 45.8],
      [10.5, 47.9],
    ],
    LAST_LOCATION_KEY: { set: nothing },
  },
  'search.ts': {
    destMarker: { ...marker, getLngLat: () => ({ toArray: () => [0, 0] }) },
    startMarker: marker,
    inputs: { from: {} },
    wrap: null,
  },
  'trip-ends.ts': {
    dropVia: nothing,
    blurSearch: nothing,
    setField: nothing,
    setFollowing: nothing,
    setPlanOpen: nothing,
    setVia: (v: unknown) => {
      viaSet.push(v);
    },
    topUiBottom: () => 0,
    sameEnds: G.sameEnds,
    showDestinationJourney: (d: object) => ((S.journey.dest = d), true),
    closeTimeSheet: nothing,
    updateWhenChip: nothing,
    openVia: nothing,
    rememberMode: nothing,
  },
  'last-way-home.ts': { wayBack: () => null },
  'platforms.ts': {
    platformKey: () => '',
    addMapTap: () => nothing,
    platformPopup,
    PLATFORMS: new Map([['8599999', { mode: 'train', name: STATION }]]),
  },
  'terrain.ts': { overDraped: () => undefined },
  '../extensions/ski/day-sheet.ts': { startDay: nothing }, // (its own page parts are not loaded here)
  'pill.ts': {
    candidateOf: () => null,
    fitJourney: nothing,
    fitStep: nothing,
    goToStep: nothing,
    keepShown: nothing,
    leaveFromHere: nothing,
    nearTrips: async () => null,
    renderBar: nothing,
    renderJourney: nothing,
    retryJourney: nothing,
    startJourney: nothing,
    tripKey: () => '',
    updatePillTimes: nothing,
    updateProgress: nothing,
  },
  'ride-detect.ts': {
    RIDE_DETECT: {
      rank: () => ({ ranked: [], pace: 'still' }),
      detect: () => ({ win: [], heading: null }),
      snapshot: () => null,
    },
  },
  '../layers.ts': {
    LAYERS: {
      kind: () => ({ isOpen: () => false, open: nothing, opened: nothing, close: nothing, closed: nothing }),
      top: () => '',
      onChange: () => nothing,
    },
  },
  '../lazy.ts': { LoadError: Error, load: () => new Promise(nothing), reloadNote: () => '' }, // (this page has no list of the bundle's files)
  '../toast.ts': { showToast: (t: unknown) => (toasts.push(t), 0), hideToast: nothing },
  '../engine.ts': {
    KANTE: {
      base: '',
      available: () => true,
      uicOf: () => null,
      failure: () => null,
      plan,
      walk: () => new Promise(nothing),
    },
  },
  '../station3d.ts': {
    Station3D: {
      loadData: () => Promise.resolve({}),
      preload: nothing,
      setUser: nothing,
      has: () => null,
      on: () => nothing,
      open: nothing,
      close: nothing,
    },
    indoor: { nav: null },
    stationRouter: () => ({ route: () => null, toLngLat: nothing }),
    hasSolid: () => false,
    loadScript: () => Promise.resolve(),
    loadSolid: () => Promise.resolve(),
    readySolid: () => false,
  },
});

type Options = { list: object[]; best: object };
const J: { plans(fromLL: LngLat, dest: { lngLat: LngLat }, query?: object): Promise<Options | null> } = (
  await loadMod('engine-journey.ts', SRC_URL)
).KanteJourney;
const JS: { fmtTime(t: number): string } = await loadMod('journey-steps.ts');
const LOC: {
  onPosition(pos: { coords: { longitude: number; latitude: number; accuracy: number }; timestamp: number }): void;
} = await loadMod('location.ts');
const S: { journey: Record<string, unknown> } = await loadMod('state.ts');
await loadMod('translate.ts', SRC_URL);
const lang = (globalThis as { APP_LANG?: { code: string } }).APP_LANG;

// (noon: the ski rows are offered only while lifts usually run)
const START = Date.now(),
  TODAY = swissDate(START);
let clock = fromSwiss(TODAY, '12:00'),
  mark = 0;
Date.now = () => clock;
type Slot = (...a: never[]) => unknown;
const backs = new Map<string, () => void>();
async function switchOn(file: string) {
  const slots = new Map<string, Slot[]>(),
    storage = new Map<string, string>();
  backs.clear();
  const ctx = {
    storage: {
      get: (k: string) => storage.get(k) ?? null,
      set: (k: string, v: string) => (storage.set(k, v), true),
      remove: (k: string) => void storage.delete(k),
    },
    isOn: () => false,
    signal: new AbortController().signal,
    onDispose: nothing,
    listen: nothing,
    contribute: (slot: string, fn: Slot) => {
      slots.set(slot, [...(slots.get(slot) || []), fn]);
    },
    layer: (kind: string, o: { close: () => void }) => {
      let open = false;
      backs.set(kind, o.close);
      const close = () => {
        open = false;
        o.close();
      };
      return {
        kind,
        isOpen: () => open,
        open: () => {
          open = true;
        },
        opened: nothing,
        out: nothing,
        closed: () => {
          open = false;
        },
        close,
      };
    },
  };
  await (await loadMod(file, SRC_URL)).activate(ctx);
  return slots;
}
const said = (e: FEl): string =>
  e.getAttribute('aria-label') ??
  e.childNodes
    .map((n) => (n instanceof FEl ? (n.getAttribute('aria-hidden') === 'true' ? '' : said(n)) : n.textContent))
    .join('');
const section = (title: string) => {
  group(title);
  mark = asked.length;
};
const leaks = () => [...new Set(asked.slice(mark).filter((q) => /zqx/i.test(q)))];
const labelled = () =>
  body
    .querySelectorAll('[aria-label], [title], [alt], [placeholder], [aria-valuetext]')
    .flatMap((e) => ['aria-label', 'title', 'alt', 'placeholder', 'aria-valuetext'].map((a) => e.getAttribute(a) || ''))
    .filter((v) => /zqx/i.test(v));
const none = (what: string) => {
  check(
    !leaks().length,
    `${what}: no name in a translation request${
      leaks().length
        ? ` (asked: ${leaks()
            .map((q) => JSON.stringify(q))
            .join(', ')})`
        : ''
    }`,
  );
  check(
    !labelled().length,
    `${what}: no name in an aria-label, title or alt${
      labelled().length
        ? ` (${labelled()
            .map((v) => JSON.stringify(v))
            .join(', ')})`
        : ''
    }`,
  );
};
const shelf = (...kids: unknown[]) => {
  const ol = new FEl('ol');
  ol.append(...(kids as FNode[]));
  journeyEl.append(ol);
  return ol;
};

const O: LngLat = [7.4405, 46.9485],
  KX = 111195 * Math.cos((46 * Math.PI) / 180),
  KY = 111195;
const off = (ll: LngLat, e: number, n: number): LngLat => [ll[0] + e / KX, ll[1] + n / KY];
const V: LngLat = [8, 46],
  TOP: LngLat = [8, 46.0178],
  P = off(TOP, 100, 0),
  VIA = off(TOP, -8, 0);
const walkLeg = (kind: WalkKind, g: LngLat[], from: PointInit, to: PointInit, dep: number, durationS: number) =>
  mkWalkLeg(G.lengthKm, kind, g, from, to, dep, durationS, 'Head north');
const rideLeg = (a: Quay, b: Quay, dep: number, arr: number, category = 'B'): Leg =>
  create(LegSchema, {
    kind: {
      case: 'ride',
      value: create(RideLegSchema, {
        tripId: '10' + category,
        serviceDate: '2026-12-17',
        line: { name: '10', category, mode: category === 'GB' ? Mode.CABLEWAY : Mode.BUS, operator: 'PostAuto' },
        headsign: 'x',
        from: { seq: 1, quay: a, dep, aimedDep: dep, live: true },
        intermediate: [],
        to: { seq: 2, quay: b, arr, aimedArr: arr, live: true },
        geometry: '',
        live: LiveState.PREDICTED,
      }),
    },
  });
const answer = (id: string, legs: Leg[], dep: number, arr: number) =>
  create(PlanResponseSchema, {
    journeys: [{ id, dep, arr, durationS: arr - dep, transfers: 0, walkS: 0, walkM: 0, legs }],
  } as MessageInitShape<typeof PlanResponseSchema>);
const WALK = 300,
  STAY = 600;
let DEP = 0,
  ARR = 0;
function setClock(hm: string, day = 0) {
  clock = fromSwiss(swissDate(START + day * 86400000), hm);
  [DEP, ARR] = [clock / 1000 + 600, clock / 1000 + 1800];
}
setClock('12:00');
async function trip(n: string, hut: LngLat, atVia = false) {
  const qO = mkQuay('o' + n, O, `Zqx${n}ab Platz`),
    qV = mkQuay('v' + n, V, `Zqx${n}tal Halt`);
  const qP = mkQuay('p' + n, P, `Zqx${n}Top Station`),
    qA = mkQuay('a' + n, VIA, `Zqx${n}rast Halt`);
  const on = walkLeg(
    WalkKind.FROM_VIA,
    [VIA, P],
    { name: qA.stationName, pos: coord(VIA), quay: qA },
    { name: qP.stationName, pos: coord(P), quay: qP },
    ARR + STAY,
    WALK,
  );
  answers.splice(
    0,
    answers.length,
    {
      to: hut,
      via: false,
      res: answer(
        'direct',
        [
          rideLeg(qO, qV, DEP, ARR),
          walkLeg(
            WalkKind.EGRESS,
            [V, hut],
            { name: qV.stationName, pos: coord(V), quay: qV },
            { name: 'Hut', pos: coord(hut) },
            ARR,
            3600,
          ),
        ],
        DEP,
        ARR + 3600,
      ),
    },
    {
      to: TOP,
      via: false,
      res: answer(
        'top',
        [
          rideLeg(qO, qP, DEP, ARR),
          walkLeg(
            WalkKind.EGRESS,
            [P, TOP],
            { name: qP.stationName, pos: coord(P), quay: qP },
            { name: 'Top', pos: coord(TOP) },
            ARR,
            60,
          ),
        ],
        DEP,
        ARR + 60,
      ),
    },
    {
      to: P,
      via: true,
      res: atVia
        ? answer('thru', [rideLeg(qO, qA, DEP, ARR), on], DEP, ARR + STAY + WALK)
        : answer(
            'thru',
            [
              rideLeg(qO, qP, DEP, ARR),
              walkLeg(
                WalkKind.TO_VIA,
                [P, VIA],
                { name: qP.stationName, pos: coord(P), quay: qP },
                { name: 'Via', pos: coord(VIA) },
                ARR,
                WALK,
              ),
              walkLeg(
                WalkKind.FROM_VIA,
                [VIA, P],
                { name: 'Via', pos: coord(VIA) },
                { name: qP.stationName, pos: coord(P), quay: qP },
                ARR + WALK + STAY,
                WALK,
              ),
            ],
            DEP,
            ARR + 2 * WALK + STAY,
          ),
    },
  );
  const query = { mode: 'dep', date: '', time: '' },
    origin = { ll: O, label: 'Zqxheim Weg 1' },
    dest = { title: `Zqx${n}ziel Hütte`, lngLat: publicPoint(hut) };
  const options = await J.plans(O, dest, query);
  Object.assign(S.journey, {
    origin,
    dest,
    query,
    options,
    via: { title: `Zqx${n}via Rast`, lngLat: VIA, stayS: STAY },
    list: false,
    conn: null,
  });
  return { origin, dest, query, options: options!, stop: qP.stationName };
}
const upS = (s: number) => Math.ceil((s + 120) / 60) * 60;

const waitRow = async (fn: () => FEl | null, tries = 40) => {
  for (let i = 0; i < tries; i++) {
    const r = fn();
    if (r) return r;
    await wait();
  }
  return null;
};

group('German is on');
check(lang?.code === 'de', `the language kept is the app's (${lang?.code})`);

for (const kind of ['ski', 'mtb'] as const) {
  const ski = kind === 'ski',
    n = kind,
    Kind = ski ? 'Ski' : 'Ride',
    AREA = `Zqx${n} Arena`;
  const H: LngLat = ski ? [8.012, 46.009] : [8.004, 46.009];
  const area = ski
    ? ({
        n: AREA,
        b: [7.99, 46, 8.02, 46.02],
        places: [{ n: `Zqx${n}hut`, k: 'restaurant', c: H }],
        lifts: [{ n: `Zqx${n}lift`, k: 'gondola', c: [V, [8, 46.009], TOP] }],
        pistes: [
          {
            n: 'Red',
            d: 'intermediate',
            c: [[8.0003, 46.018], ...[0, 0.25, 0.5, 0.75].map((t) => [8.012, 46.018 - t * 0.018]), [8.0003, 46.0001]],
          },
        ],
      } as SkiArea)
    : ({
        n: AREA,
        b: [7.99, 46, 8.04, 46.02],
        places: [{ n: `Zqx${n}hut`, k: 'restaurant', c: H }],
        lifts: [{ n: `Zqx${n}lift`, k: 'gondola', c: [V, TOP] }],
        trails: [
          {
            n: 'Flow',
            k: 'path',
            d: 2,
            o: 1,
            c: [
              [8, 46.018, 1400],
              [8.004, 46.009, 1200],
              [8, 46, 1000],
            ],
          },
        ],
      } as MtbArea);
  files.set(`${kind}/areas.json`, [{ id: 'zqx', n: AREA, b: area.b }]);
  files.set(`${kind}/zqx.json`, area);
  const runs0 = ski ? (area as SkiArea).pistes : [],
    trails0 = ski ? [] : [...(area as MtbArea).trails];
  files.set('ski/maps.json', {
    zqx: {
      url: 'https://lifts.test/map.jpg',
      w: 1000,
      h: 800,
      p: [
        [8, 46, 100, 700],
        [8.012, 46.009, 600, 400],
        [8, 46.0178, 200, 100],
      ],
    },
  });
  const slots = await switchOn(`extensions/${kind}/index.ts`);
  const thereRow = slots.get('journey.optionRows')![1] as unknown as (t: object) => FEl | null;
  const ends = slots.get('journey.ends')![0] as unknown as (e: object) => FEl[] | null;

  section(`${Kind} there (${kind}): the journeys to the lift's top, its stop 100 m off, the via at the top`);
  const t = await trip(n, H);
  check(!!t.options, 'the journeys to the hut planned');
  const row = await waitRow(() => thereRow(t));
  check(
    !!row && said(row).includes(`${Kind} there from ${t.stop}`),
    `the row offers it from the stop (${row && said(row)})`,
  );
  const way = ski
    ? skiRouteOptions(area as SkiArea, P, H, SKI_PREFS.kmh).at(-1)!
    : mtbRouteOptions(area as MtbArea, P, H, MTB_PREFS.kmh, MTB_PREFS.climb).at(-1)!;
  const arr = JS.fmtTime(Math.ceil(((ARR + 2 * WALK + STAY) * 1000 + upS(way.s) * 1000) / 60_000) * 60_000);
  const early = JS.fmtTime(Math.ceil(((ARR + STAY) * 1000 + upS(way.s) * 1000) / 60_000) * 60_000);
  check(
    !!row && said(row).includes(`arrive ${arr}`),
    `it arrives as the journeys through the via do, the walks to it and back in: ${arr} (not ${early}; the row: ${row && said(row)})`,
  );
  {
    const keep = { ...S.journey },
      kept = [...answers],
      ta = await trip(n, H, true),
      r2 = await waitRow(() => thereRow(ta));
    const arr2 = JS.fmtTime(Math.ceil(((ARR + STAY + WALK) * 1000 + upS(way.s) * 1000) / 60_000) * 60_000);
    check(
      !!r2 && said(r2).includes(`${Kind} there from ${t.stop}`) && said(r2).includes(`arrive ${arr2}`),
      `getting off by the via, walking on to P after the stay: from P, arriving ${arr2} (the row: ${r2 && said(r2)})`,
    );
    const pin = { title: 'Pin', lngLat: off(P, 15, 0), stayS: STAY };
    (S.journey as { via: object | null }).via = pin;
    viaSet.length = 0;
    r2?.querySelector('button')?.click();
    const to = (S.journey.dest as { lngLat?: LngLat } | null)?.lngLat;
    check(
      !!to && G.lengthKm([to, P]) < 0.001,
      `tapped: the trip to P (${to && Math.round(G.lengthKm([to, P]) * 1000)} m from it)`,
    );
    check(
      viaSet.length === 0 && (S.journey as { via: object | null }).via === pin,
      `…a via 15 m from P kept, all of its stay, not set aside (${JSON.stringify(viaSet)})`,
    );
    Object.assign(S.journey, keep);
    answers.splice(0, answers.length, ...kept);
  }
  shelf(row);
  await wait();
  none('the row');

  if (ski) {
    section('the ski rows and the hours lifts run');
    const keep = { ...S.journey },
      kept = [...answers];
    const downRow = slots.get('journey.optionRows')![0] as unknown as (t: object) => FEl | null;
    // (the journey through the via gets to the stop 50 minutes from now)
    for (const [hm, shown] of [
      ['07:30', false],
      ['08:00', true],
      ['15:35', true],
      ['15:50', false],
      ['22:30', false],
    ] as const) {
      setClock(hm);
      const x = await trip(n, H),
        r = await waitRow(() => thereRow(x), 10);
      check(!!r === shown, `Ski there at ${hm}: ${shown ? 'offered' : 'not offered'} (${r && said(r)})`);
    }
    for (const [hm, asked, shown] of [
      ['08:00', '', false],
      ['12:00', '', true],
      ['16:45', '', false],
      ['22:30', '', false],
      ['22:30', '10:00', true],
    ] as const) {
      setClock(hm);
      const date = asked && nextDay(TODAY, 1),
        t0 = asked ? fromSwiss(date, asked) / 1000 : clock / 1000;
      const qP = mkQuay('dp', P, 'Zqxtop'),
        qV = mkQuay('dv', V, 'Zqxtal'),
        qO = mkQuay('do', O, 'Zqxplatz');
      const bus = (dep: number) => rideLeg(qV, qO, dep, dep + 1800),
        query = { mode: 'dep', date, time: asked },
        dest = { title: 'Zqxheim', lngLat: O };
      answers.splice(0, answers.length, {
        to: O,
        via: false,
        res: answer('cable', [rideLeg(qP, qV, t0 + 600, t0 + 1200, 'GB'), bus(t0 + 1500)], t0 + 600, t0 + 3300),
      });
      const options = await J.plans(TOP, dest, query),
        origin = { ll: TOP, label: 'Zqxgipfel' };
      Object.assign(S.journey, { origin, dest, query, options, via: null });
      answers.splice(0, answers.length, {
        to: O,
        via: false,
        res: answer('valley', [bus(t0 + 3600)], t0 + 3600, t0 + 5400),
      });
      const r = await waitRow(() => downRow({ origin, dest, query, options }), 10);
      check(
        !!r === shown,
        `Ski down at ${hm}${asked && `, for ${asked} tomorrow`}: ${shown ? 'offered' : 'not offered'} (${r && said(r)})`,
      );
    }
    setClock('12:00');
    Object.assign(S.journey, keep);
    answers.splice(0, answers.length, ...kept);
  }

  section(`${Kind} there tapped: the way in the journey's timeline`);
  row?.querySelector('button')?.click();
  await wait();
  const time = (ARR + 2 * WALK + STAY) * 1000,
    got = ends({ conn: t.options.best, at: 'end', time }) || [],
    card = got[0]?.querySelector('.walk-sum');
  check(!!card && !card.hasAttribute('aria-label'), 'its card: no aria-label (it would hold the name)');
  const text = card ? said(card) : '',
    going = ski ? `Ski to ${t.dest.title}, ` : `Ride to ${t.dest.title}, `;
  const tail = ski ? '. Show the way on skis' : '. Show the way by bike';
  check(
    text.startsWith(going) && text.endsWith(tail) && / min, /.test(text),
    `said whole: the name, the time, the kind, what it does (${text})`,
  );
  check(
    !!card && namesKept(card, body, t.dest.title).ok,
    'a screen reader hears the name from text kept from the translation',
  );
  check(got.at(-1)?.querySelector('.tl-name strong')?.textContent === t.dest.title, "the hut's row by its name");
  shelf(...got);
  await wait();
  none('the timeline');

  section("its card opened: the route panel, from the lift's top stop");
  card?.click();
  await wait();
  const panel = body.querySelector(`.${kind}-panel`),
    head = panel?.querySelector(`.${kind}-title small`)?.textContent ?? '';
  check(head.includes(t.stop), `the panel says where from (${head})`);
  none('the panel');

  section('no way from there (its runs or trails gone): the panel and the timeline say why');
  if (ski) (area as SkiArea).pistes = [];
  else (area as MtbArea).trails = [];
  panel?.querySelector(`.${kind}-speed button`)?.click();
  await wait();
  const note = panel?.querySelector(`.${kind}-note`)?.textContent ?? '';
  check(note.includes(t.stop), `the panel: no way there from the stop (${note})`);
  const why = (ends({ conn: t.options.best, at: 'end', time }) || []).map((e) => e.textContent).join(' | ');
  check(why.includes(t.stop), `the timeline: none from it (${why})`);
  shelf(...(ends({ conn: t.options.best, at: 'end', time }) || []));
  await wait();
  none('no way');

  if (ski) {
    section('the piste map, in the area');
    (slots.get('position')![0] as unknown as (f: object) => void)({ ll: H, t: clock, acc: 10 });
    await wait();
    body.querySelector('.ski-map-btn')?.click();
    const dialog = body.querySelector('dialog.ski-map'),
      name = dialog?.querySelector(`[id="${dialog.getAttribute('aria-labelledby')}"]`);
    check(!!dialog && !!name && name.textContent.includes(AREA), `the map named by its area (${name?.textContent})`);
    const img = dialog?.querySelector('img'),
      pic = img ? namesKept(img, body, AREA) : { ok: false, said: '' };
    check(
      pic.ok && !img!.getAttribute('alt'),
      `the map's picture: a screen reader hears the area's name, as written (${pic.said})`,
    );
    await wait();
    none('the piste map');
    dialog?.close();
  }

  section('a route to the hut from outside the area: the panel says which area');
  LOC.onPosition({ coords: { longitude: O[0], latitude: O[1], accuracy: 10 }, timestamp: clock });
  (slots.get('place.actions')![0] as unknown as (p: object) => FEl | null)({
    title: t.dest.title,
    lngLat: H,
    where: 'popup',
  })?.click();
  await wait();
  const out = body.querySelector(`.${kind}-panel .${kind}-note`)?.textContent ?? '';
  check(out.includes(AREA), `not in the area: by its name (${out})`);
  none('outside the area');

  section(
    'a start picked: the toast says its names as written, our words ("Dropped pin", "Gondola, top", "top") translated',
  );
  if (!ski) (area as MtbArea).trails = trails0;
  const M: {
    startWords(e: object): unknown[];
    liftTopEnd(id: string, l: { n?: string; k: string }, top: LngLat): object;
  } = await loadMod(`extensions/${kind}/index.ts`, SRC_URL);
  const tap = ski
    ? 'Now tap a restaurant or a lift, or hold a spot on the slopes.'
    : 'Now tap a place or a lift, or hold a spot near a trail.';
  const want = (...p: unknown[]) => JSON.stringify(['Start:', ...p, tap]);
  const named = JSON.stringify(M.startWords(M.liftTopEnd('zqx', { n: `Zqx${n}bahn`, k: 'gondola' }, TOP)));
  const unnamed = JSON.stringify(M.startWords(M.liftTopEnd('zqx', { k: 'gondola' }, TOP)));
  check(
    named === want({ asIs: `Zqx${n}bahn,` }, 'top.'),
    `a named lift's top: its name as written, "top" ours (${named})`,
  );
  check(unnamed === want('Gondola, top.'), `an unnamed lift's top: all ours (${unnamed})`);
  backs.get(kind)!();
  toasts.length = 0;
  const at = (ll: LngLat) =>
    LOC.onPosition({ coords: { longitude: ll[0], latitude: ll[1], accuracy: 10 }, timestamp: (clock += 5000) });
  at(ski ? TOP : H);
  (slots.get('map.press')![0] as unknown as (ll: LngLat) => { pin: string; run(): void }[] | null)(ski ? TOP : H)
    ?.find((x) => x.pin === 'from')
    ?.run();
  const pin = JSON.stringify(toasts.at(-1));
  check(pin === want('Dropped pin.'), `a spot held on the map: "Dropped pin" ours (${pin})`);
  if (ski) {
    section('a route opened by hand while the lifts are closed');
    backs.get('ski')!();
    (area as SkiArea).pistes = runs0;
    for (const [hm, closed] of [
      ['12:00', false],
      ['22:30', true],
    ] as const) {
      setClock(hm, 1); // (a day on: a position is only taken if newer than the last, and one from hours ago is no start)
      at(TOP);
      (slots.get('place.actions')![0] as unknown as (p: object) => FEl | null)({
        title: t.dest.title,
        lngLat: H,
        where: 'popup',
      })?.click();
      await wait();
      const p = body.querySelector('.ski-panel');
      check(
        !!p?.querySelector('.ski-option') && !!p.querySelector('.ski-note') === closed,
        `a route by hand at ${hm}: shown, ${closed ? 'lifts usually closed' : 'no note'} (${p?.querySelector('.ski-note')?.textContent})`,
      );
      backs.get('ski')!();
    }
    // (with Lift busyness on, the gondola up is waited for by the app's clock: long at 10:00, the usual 2 minutes at night)
    const busy = (slots.get('settings.parts') as unknown as { where: string; element: FEl }[])
      .find((x) => x.where === 'ski')!
      .element.querySelector('input')! as unknown as { checked: boolean; listeners: Map<string, (() => void)[]> };
    const flip = (on: boolean) => {
      busy.checked = on;
      busy.listeners.get('change')!.forEach((fn) => fn());
    };
    flip(true);
    const mins: number[] = [];
    for (const hm of ['10:00', '22:30']) {
      setClock(hm, 2);
      at(V);
      (slots.get('place.actions')![0] as unknown as (p: object) => FEl | null)({
        title: t.dest.title,
        lngLat: H,
        where: 'popup',
      })?.click();
      await wait();
      mins.push(parseInt(body.querySelector('.ski-panel .ski-option b')?.textContent ?? '', 10));
      backs.get('ski')!();
    }
    flip(false);
    check(
      mins[0] >= mins[1] + 5,
      `the lift's wait goes by the app's clock (${mins.join(' min at 10:00, ')} min at 22:30)`,
    );
    setClock('12:00', 3);
  }
  at(O);
}

section('the 3D stations add-on: a platform\'s "3D station layout", which names its station');
const s3Slots = await switchOn('extensions/station-3d/index.ts');
const s3Btn = (s3Slots.get('platform.views')![0] as unknown as (p: object) => FEl | null)({
  uic: '8599999',
  edge: { ref: '7', ll: O },
  whole: false,
});
check(
  !!s3Btn && !s3Btn.hasAttribute('aria-label') && said(s3Btn) === `Show the 3D station layout of ${STATION}`,
  `said whole, in no aria-label (${s3Btn && said(s3Btn)})`,
);
check(!!s3Btn && s3Btn.textContent.endsWith('3D station layout'), 'what it shows: "3D station layout"');
check(
  !!s3Btn && namesKept(s3Btn, s3Btn, STATION).ok,
  `a screen reader hears the station's name, as written (${s3Btn && namesKept(s3Btn, s3Btn, STATION).said})`,
);
shelf(s3Btn);
await wait();
none('the 3D station layout');

section('the 3D view opened: named by its station, as written');
(globalThis as Record<string, unknown>).STATION3D = { zqx: { name: STATION, levels: [] } };
const SV: {
  StationView: { open(o: object): void };
  stopTile(s: object, same: boolean): unknown[];
  fromOption(k: string, name: string): FEl;
} = await loadMod('station-view.ts', SRC_URL);
SV.StationView.open({ key: 'zqx' });
await wait();
const root = body.querySelector('.stv'),
  rn = root ? namesKept(root, body, STATION) : { ok: false, said: '' };
check(
  !!root && rn.ok && !root.hasAttribute('aria-label'),
  `a screen reader hears "3D view of" the station, its name as written (${rn.said})`,
);
none('the 3D view');

section(
  'the 3D view\'s "Find your way": the stops and ways out of Samstagern, Winterthur Hegi, Bern Bümpliz Nord and Aathal',
);
for (const key of ['samstagern', 'winterthur-hegi', 'buempliz-nord', 'aathal']) loadStation(`${key}.js`, key);
const models = (
  globalThis as unknown as {
    STATION3D: Record<
      string,
      { stops: { mode: string; ref?: string; name: string }[]; entrances?: { name: string }[] }
    >;
  }
).STATION3D;
for (const [key, name, words] of [
  ['samstagern', 'Samstagern, Bahnhof', '(eastbound)'],
  ['samstagern', 'Samstagern, Bahnhof', '(westbound)'],
  ['winterthur-hegi', 'Winterthur Hegi, St. Gallerstr', '(eastbound)'],
  ['winterthur-hegi', 'Winterthur Hegi, St. Gallerstr', '(westbound)'],
  ['buempliz-nord', 'Bern Bümpliz Nord, Bahnhof', '(across the road)'],
]) {
  const s = models[key].stops.find((x) => x.mode !== 'train' && x.name === `${name} ${words}`);
  check(!!s, `${key}: its stop "${name} ${words}"`);
  if (!s) continue;
  mark = asked.length;
  const tiles = [true, false].map((same) => {
    const b = new FEl('button');
    b.append(...(SV.stopTile(s, same) as unknown as FNode[]));
    return b;
  });
  shelf(...tiles);
  await wait();
  const sent = asked.slice(mark);
  check(
    tiles.every((b) => b.textContent.includes(`de: ${words}`)) && !sent.some((q) => q.includes(name.split(',')[0])),
    `${key}: "${words}" translated whole, the names not (${tiles[0].textContent}; asked: ${sent.map((q) => JSON.stringify(q)).join(', ')})`,
  );
  check(
    tiles.every((b) => namesKept(b, body, name).ok),
    `${key}: its whole name said, as written (${tiles.map((b) => namesKept(b, body, name).said).join(' | ')})`,
  );
}
const ways = (models.aathal.entrances || []).map((e) => e.name);
check(
  ways.includes('Station forecourt (parking)') &&
    SV.fromOption('e:Station forecourt (parking)', 'Station forecourt (parking)').getAttribute('translate') !== 'no' &&
    SV.fromOption('e:Bahnhof Süd (south underpass)', 'Bahnhof Süd (south underpass)').getAttribute('translate') ===
      'no',
  'Aathal: "Station forecourt (parking)" translated in From; a way out with a street\'s name: as written',
);

section("a station's places and ways out (stations3d/*.solid.js): our words in them translated, the names not");
const parts = (s: string) =>
  placeWords(s)
    .map((p) => (typeof p === 'string' ? `[${p}]` : p.name))
    .join('');
for (const [text, want] of [
  ['Main underpass', '[Main underpass]'],
  ['RBS station', 'RBS [station]'],
  ['Bahnhofshalle', 'Bahnhofshalle'],
  ['Bahnhof Süd (south underpass)', 'Bahnhof Süd [(south underpass)]'],
  ['Rue de la Gare underpass', 'Rue de la Gare [underpass]'],
  ['Passage des Grottes', 'Passage des Grottes'],
  ['Bahnhofplatz / Main underpass (north)', 'Bahnhofplatz / [Main underpass (north)]'],
  ['Bahnhof West (ASm Platform 7/8)', 'Bahnhof West (ASm [Platform 7/8)]'],
  ['Lower Bahnhofplatz', 'Lower Bahnhofplatz'],
  ['Rikon im Tösstal, Bahnhof (towards south-east)', 'Rikon im Tösstal, Bahnhof [(towards south-east)]'],
  ['Station forecourt (parking)', '[Station forecourt (parking)]'],
])
  check(parts(text) === want, `${text}: ${parts(text)}`);

finish();
process.exit(Number(process.exitCode || 0));
