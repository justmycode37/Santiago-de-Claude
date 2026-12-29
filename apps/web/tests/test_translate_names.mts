// Test that place/stop names never go to Google Translate (apps/web/src/translate.ts) from the journey sheet:
// chain, walk cards, timeline, live GPS line, walking directions, announce(), onboard picks, shared summary,
// shared-stop ladders, other ways, Follow button, and stay-on-board rows.
// Also exports installSheetMocks() for test_addon_names.mts.
//   node --experimental-test-module-mocks apps/web/tests/test_translate_names.mts
import { create, type MessageInitShape } from '@bufbuild/protobuf';
import {
  LiveState,
  Mode,
  QuayNoun,
  QuayPrecision,
  WalkKind,
  WalkStepKind,
  coord,
  pathOf,
  type Leg,
  type Quay,
  type WalkPointSchema,
} from '../src/kante-api.ts';
import {
  LegSchema,
  PlanResponseSchema,
  QuaySchema,
  RideLegSchema,
  TripSchema,
  WalkSchema,
} from '../src/gen/kante/v1/engine_pb.js';
import { loadRules } from '../src/rules.ts';
import { announce, type Said } from '../src/announce.ts';
import type { SentTimetable } from '../src/sent-timetable.ts';
import {
  check,
  chosen,
  fakeModule,
  fakePkg,
  finish,
  group,
  loadMod,
  namesKept,
  nothing,
  withRules,
} from './test-util.mts';
import { FEl, isEntry, setupTranslateDom, type FNode } from './test_translate_sweep.mts';

const tripSaid: string[] = [];
let leaveSynced = 0,
  ongoing = ''; // (how often the header had the leave reminder synced)
export function installSheetMocks(
  body: FEl,
  el: (tag: string, id: string, attrs?: Record<string, string>) => FEl,
  overrides: Record<string, Record<string, unknown>>,
) {
  const jHead = el('div', 'jHead'),
    jBody = el('div', 'jBody'),
    jFoot = el('div', 'jFoot'),
    journeyEl = el('section', 'journey');
  const srSay = el('p', 'srSay', { class: 'sr-only', role: 'status', translate: 'no' });
  journeyEl.append(jHead, jBody, jFoot);
  body.append(journeyEl, srSay);
  const marker = { remove: nothing, setLngLat: nothing, _map: null };
  const prefs = {
    walkKmh: 4.68,
    stepFree: false,
    fewerStairs: false,
    noEscalators: false,
    wheelchair: false,
    extraChangeMin: 0,
    maxWalkMin: 20,
  };
  const base: Record<string, Record<string, unknown>> = {
    'overlays.ts': { refreshOverlays: nothing, menu: { getBoundingClientRect: () => ({ bottom: 0 }) }, INK: '#000' },
    'search-pins.ts': { clearPlacePins: nothing, render: nothing },
    'pins.ts': { armPin: nothing, pinMenu: marker },
    'journey-map.ts': {
      jHead,
      jBody,
      jFoot,
      journeyEl,
      jHandle: el('div', 'jHandle'),
      setRoute: nothing,
      startPin: nothing,
      refreshRouteHighlight: nothing,
    },
    'live-engine.ts': {
      rideTrip: () => null,
      livePoll: nothing,
      liveStale: () => null,
      sayTripState: (_c: object, state: string | null, key: string, line: readonly Said[]) => {
        if (state) tripSaid.push(key), announce(line);
      },
    },
    'live-vehicles.ts': {
      vehShowsTrip: () => false,
      levelShort: String,
      platformOf: (c: { quay?: Quay }) => c.quay?.label || '–',
      platformWord: () => 'Platform',
      splitPlatform: (s: string) => ({ num: s }),
      vehUpdate: nothing,
      cap: (s: string) => s,
      compassWord: () => 'north',
    },
    'station-walk.ts': { s3Plan: () => null, s3Prefs: () => ({}), trainAtRide: () => null },
    'journey-nav.ts': {
      joinTrip: nothing,
      sentTimetable: () => sentTimetable,
      joinPlanned: nothing,
      planClosed: nothing,
      tripClosed: nothing,
      tripOpened: () => tripOpened(),
      followLayer: { isOpen: () => false, close: nothing },
      planLayer: { isOpen: () => false },
    },
    'journey-actions.ts': {
      fareRow: () => null,
      focusDir: nothing,
      journeyHeadline: () => '',
      overview: nothing,
      shareJourney: nothing,
      sharedWhen: () => '',
      showQuay: nothing,
      startFollowing: nothing,
      ticketLink: () => null,
      copyFor: () => null,
      planChanged: nothing,
    },
    'vehicle-follow.ts': {
      followsRide: () => false,
      stopFollowing: nothing,
      toggleRide: nothing,
      vehicleFollowing: () => false,
    },
    'follow-cam.ts': { followCamOn: () => false },
    'saved-places-ui.ts': { refreshSave: nothing, saveButton: () => null },
    'trip-reminders.ts': {
      leaveSet: () => false,
      offerLeave: () => false,
      toggleLeave: async () => null,
      syncLeave: () => {
        leaveSynced++;
      },
      syncOngoing: (act: FEl) => {
        ongoing = act.textContent;
      },
      cancelReminders: nothing,
    },
    '../pricing-history.ts': { PRICING_HISTORY: { onChange: nothing } },
    '../walk-pace.ts': { WALK_PACE: { fix: nothing, attach: nothing } },
    '../live.ts': {
      KANTE_LIVE: {
        runOrWait: () => ({ text: 'Time to spare', level: 'ok' }),
        liveInfoOf: () => null,
        advance: () => null,
        rideKm: () => null,
        depMeasured: () => false,
        journeyLike: (line: object) => line,
      },
    },
    '../settings.ts': { SETTINGS: { prefs: () => prefs, transportations: () => [], journey: () => ({}) } },
  };
  for (const [file, exp] of Object.entries({ ...base, ...overrides })) fakeModule(file, exp);
  class Marker {
    _map: object | null = null;
    setLngLat = () => this;
    addTo = () => ((this._map = {}), this);
    remove = () => this;
  }
  fakePkg('maplibre-gl', { Marker });
  return { journeyEl, srSay, marker };
}

let tripOpened = nothing;
let sentTimetable: SentTimetable | null = null;
export type PointInit = MessageInitShape<typeof WalkPointSchema>;
export const mkQuay = (id: string, ll: LngLat, name: string, label = ''): Quay =>
  create(QuaySchema, {
    id,
    sloid: id,
    stationId: `st:${id}`,
    stationName: name,
    label,
    noun: QuayNoun.STOP,
    pos: coord(ll),
    precision: QuayPrecision.STATION,
    level: 0,
    modes: [Mode.BUS],
  });
export const mkWalkLeg = (
  lengthKm: (cs: LngLat[]) => number,
  kind: WalkKind,
  g: LngLat[],
  from: PointInit,
  to: PointInit,
  dep: number,
  durationS: number,
  text = 'Head east',
): Leg =>
  create(LegSchema, {
    kind: {
      case: 'walk',
      value: create(WalkSchema, {
        kind,
        from,
        to,
        dep,
        arr: dep + durationS,
        durationS,
        distanceM: Math.round(lengthKm(g) * 1000),
        stairsUp: 0,
        stairsDown: 0,
        lifts: 0,
        escalators: 0,
        stepFree: true,
        approximate: false,
        geometry: pathOf(g),
        levels: g.map(() => ({ level: 0 })),
        steps: [{ kind: WalkStepKind.DEPART, text, distM: 50, durS: 40, from: 0, to: g.length - 1 }],
      }),
    },
  });

if (isEntry(import.meta.url)) {
  withRules();
  await loadRules();
  const VIA = 'Zqxvia Privatweg 7',
    DEST = 'Yqwziel Geheimgasse 3',
    FROM = 'Xqwstart Heimweg 1';
  const NAME_WORDS = [VIA, DEST, FROM].flatMap((n) =>
    n
      .toLowerCase()
      .split(' ')
      .filter((w) => w.length > 3),
  );
  const { body, el, asked, tr, wait } = setupTranslateDom();
  const O: LngLat = [7.4405, 46.9485],
    KX = 111195 * Math.cos((O[1] * Math.PI) / 180),
    KY = 111195;
  const at = (e: number, n: number): LngLat => [O[0] + e / KX, O[1] + n / KY];
  const dest = { _map: {} as object | null, at: O, getLngLat: () => ({ toArray: () => dest.at }), remove: nothing };
  let follow = nothing,
    near: object | null = null,
    ranking: object = { ranked: [], pace: 'still' };
  let cardLayer = false,
    planned: object | null = null,
    downNext = false,
    meta: object | null = null;
  const toasts: string[] = [],
    plansAsked: { via?: { stayS: number }[] }[] = [];
  const { journeyEl, srSay } = installSheetMocks(body, el, {
    'map.ts': {
      map: { flyTo: nothing, jumpTo: nothing, getZoom: () => 16, isZooming: () => false, on: nothing },
      dropPadding: nothing,
      CH_BOUNDS: [
        [5.9, 45.8],
        [10.5, 47.9],
      ],
      LAST_LOCATION_KEY: { set: nothing },
    },
    'search.ts': {
      destMarker: dest,
      startMarker: { remove: nothing, setLngLat: nothing, _map: null },
      inputs: { from: {} },
      wrap: null,
    },
    'trip-ends.ts': {
      blurSearch: nothing,
      setField: nothing,
      setFollowing: nothing,
      setPlanOpen: nothing,
      setVia: nothing,
      dropVia: nothing,
      closeTimeSheet: nothing,
      updateWhenChip: nothing,
      openVia: nothing,
      rememberMode: nothing,
      topUiBottom: () => 0,
    },
    'last-way-home.ts': { wayBack: () => null },
    'platforms.ts': { PLATFORMS: new Map(), platformKey: () => '' },
    'pill.ts': {
      candidateOf: () => null,
      fitJourney: nothing,
      fitStep: nothing,
      goToStep: nothing,
      keepShown: nothing,
      leaveFromHere: nothing,
      nearTrips: async () => near,
      renderBar: nothing,
      renderJourney: (conn: object, title: string) =>
        Object.assign(S.journey, { conn, steps: JS.buildSteps(conn, title) }),
      retryJourney: nothing,
      startJourney: nothing,
      tripKey: (t?: { tripId?: string }) => t?.tripId ?? '',
      updatePillTimes: nothing,
      updateProgress: () => follow(),
    },
    'ride-detect.ts': {
      RIDE_DETECT: { rank: () => ranking, recentFixes: () => [], headingOf: () => null, snapshot: () => null },
    },
    '../layers.ts': {
      LAYERS: {
        kind: (k: string) => ({
          isOpen: () => false,
          open: () => void (k === 'onboard' && (cardLayer = true)),
          opened: nothing,
          close: nothing,
          closed: () => void (k === 'onboard' && (cardLayer = false)),
          out: nothing,
        }),
      },
    },
    '../toast.ts': {
      showToast: (m: unknown) => {
        toasts.push(typeof m === 'string' ? m : JSON.stringify(m));
      },
      appSettingsAction: () => null,
    },
    '../engine.ts': {
      KANTE: {
        base: '',
        available: () => true,
        uicOf: () => null,
        failure: () => null,
        ok: () => true,
        ready: async () => meta,
        plan: async (body: (typeof plansAsked)[number]) => {
          plansAsked.push(body);
          if (downNext) {
            downNext = false;
            throw Object.assign(new Error('down'), { reason: 'down' });
          }
          return chosen(planned, body);
        },
        walk: () => new Promise(nothing),
      },
    },
    '../station3d.ts': {
      Station3D: { loadData: () => Promise.resolve({}), preload: nothing, setUser: nothing },
      indoor: { nav: null },
      stationRouter: () => ({ route: () => null, toLngLat: nothing }),
    },
  });

  const J: { plans(fromLL: LngLat, dest: { lngLat: LngLat }): Promise<{ best: object } | null> } = (
    await loadMod('../engine-journey.ts')
  ).KanteJourney;
  const JS: {
    buildSteps(conn: object, destTitle: string): { type: string; via?: string }[];
    applyLiveTimes(steps: object[]): void;
  } = await loadMod('journey-steps.ts');
  const LOC: {
    onPosition(pos: { coords: { longitude: number; latitude: number; accuracy: number }; timestamp: number }): void;
  } = await loadMod('location.ts');
  const TR: { trackJourney(): void } = await loadMod('tracking.ts');
  const SH: { openDirs: Set<number>; openWays: Set<string> } = await loadMod('sheet.ts');
  const SC: {
    start(): void;
    refreshList(): void;
    renderSheet(): void;
    renderHead(force?: boolean): void;
    walkDirections(st: object): { text: string; name?: string }[];
    findOnboard(): Promise<void>;
    endOnboard(): void;
    pickOnboard(p: object): Promise<void>;
    onboardState(): { kind: string; picks?: object[] };
    loadMoreJourneys(dir: string): Promise<void>;
  } = await loadMod('sheet-content.ts');
  const G: { lengthKm(cs: LngLat[]): number } = await loadMod('../geo.ts');
  const S: {
    journey: {
      tab: string;
      steps: object[];
      conn: object | null;
      list: boolean;
      from: string;
      dest: object | null;
      via: object | null;
      options: object | null;
      req: number;
    };
    tracking: { track: { i: number } | null; geoVersion: number };
    sheet: { focus: { step: number; dir: number } | null };
  } = await loadMod('state.ts');
  follow = () => TR.trackJourney();
  await loadMod('../translate.ts');
  const lang = (globalThis as { APP_LANG?: { code: string } }).APP_LANG;
  let clock = Math.floor(Date.now() / 60000) * 60000;
  Date.now = () => clock;

  const V = at(120, 0),
    Q = at(300, 0),
    R0 = at(300, -500),
    PIN = at(300, -520);
  const walkLeg = (kind: WalkKind, g: LngLat[], from: PointInit, to: PointInit, dep: number, durationS: number) =>
    mkWalkLeg(G.lengthKm, kind, g, from, to, dep, durationS);
  const qQ = mkQuay('q', Q, 'Bern, Zytglogge', '7'),
    qR = mkQuay('r', R0, 'Bern, Kornhausplatz');
  const NOW = Math.floor(clock / 1000) + 120,
    STAY = 600,
    DEP = NOW + 100 + STAY + 200;
  const busLine = (name: string) => ({ name, category: 'B', mode: Mode.BUS, operator: 'BERNMOBIL' });
  planned = create(PlanResponseSchema, {
    journeys: [
      {
        id: 'j1',
        dep: NOW,
        arr: DEP + 320,
        durationS: DEP + 320 - NOW,
        transfers: 0,
        walkS: 260,
        walkM: 320,
        legs: [
          walkLeg(
            WalkKind.TO_VIA,
            [O, at(60, 0), V],
            { name: 'Start', pos: coord(O) },
            { name: VIA, pos: coord(V) },
            NOW,
            100,
          ),
          walkLeg(
            WalkKind.FROM_VIA,
            [V, Q],
            { name: VIA, pos: coord(V) },
            { name: qQ.stationName, pos: coord(Q), quay: qQ },
            NOW + 100 + STAY,
            140,
          ),
          create(LegSchema, {
            kind: {
              case: 'ride',
              value: create(RideLegSchema, {
                tripId: '10',
                serviceDate: '2026-11-24',
                line: busLine('10'),
                headsign: 'x',
                from: { seq: 1, quay: qQ, dep: DEP, aimedDep: DEP, live: true },
                intermediate: [],
                to: { seq: 2, quay: qR, arr: DEP + 300, aimedArr: DEP + 300, live: true },
                geometry: '',
                live: LiveState.PREDICTED,
              }),
            },
          }),
          walkLeg(
            WalkKind.EGRESS,
            [R0, PIN],
            { name: qR.stationName, pos: coord(R0), quay: qR },
            { name: DEST, pos: coord(PIN) },
            DEP + 300,
            20,
          ),
        ],
      },
    ],
  } as MessageInitShape<typeof PlanResponseSchema>);
  const via = { title: VIA, lngLat: V, stayS: STAY };
  Object.assign(S.journey, { via, dest: { title: DEST, lngLat: PIN }, from: FROM });
  const o0 = await J.plans(O, { lngLat: PIN });
  Object.assign(S.journey, { conn: o0!.best, steps: JS.buildSteps(o0!.best, DEST), list: false });
  S.tracking.geoVersion++;
  dest.at = PIN;
  const steps = S.journey.steps as { type: string; via?: string }[];
  const shown = (sel: string) => journeyEl.querySelectorAll(sel).map((e) => e.textContent);
  const leaks = () => [...new Set(asked.filter((q) => NAME_WORDS.some((w) => q.toLowerCase().includes(w))))];
  const STOP = 'Zqxhalt Eckweg',
    names = [STOP];
  let checked = 0;
  const noStop = (what: string) => {
    const words = names.flatMap((n) =>
        n
          .toLowerCase()
          .split(/[\s,]+/)
          .filter((w) => /^zqx/.test(w)),
      ),
      has = (s: string) => words.some((w) => s.toLowerCase().includes(w));
    const got = [...new Set(asked.slice(checked).filter(has))];
    checked = asked.length;
    check(
      !got.length,
      `${what}: no stop's name in a translation request${got.length ? ` (asked: ${got.map((q) => JSON.stringify(q)).join(', ')})` : ''}`,
    );
    const attrs = body
      .querySelectorAll('[aria-label],[title]')
      .flatMap((e) => [e.getAttribute('aria-label') || '', e.getAttribute('title') || ''])
      .filter(has);
    check(
      !attrs.length,
      `${what}: no stop's name in an aria-label or title${attrs.length ? ` (${attrs.map((a) => JSON.stringify(a)).join(', ')})` : ''}`,
    );
  };
  const none = (what: string) =>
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

  group('1. German is on, and what the page shows goes to Google Translate');
  check(lang?.code === 'de', `the language kept is the app's (${lang?.code})`);
  check(
    steps[0].type === 'walk' && steps[0].via === 'to' && steps[1].via === 'from',
    `the journey walks to the via place and on from it (${steps.map((s) => s.type + (s.via ? ':' + s.via : '')).join(' ')})`,
  );

  group("2. the journey opened: its chain of badges, the walks' cards and their directions");
  {
    SH.openDirs.add(0);
    SC.renderSheet();
    await wait();
    check(
      shown('.chain .chain-via').some((t) => t.includes(VIA)),
      `the chain marks the via by its name (${shown('.chain .chain-via').join(' | ')})`,
    );
    check(
      shown('.walk-sum strong').includes(`${tr('Walk to')} ${VIA}`),
      `the walk's card leads to the via (${shown('.walk-sum strong').join(' | ')})`,
    );
    check(
      shown('.steps .step-text').includes(`${tr('Arrive at')} ${VIA}`),
      `its last direction arrives there (${shown('.steps .step-text').join(' | ')})`,
    );
    check(
      shown('.tl-place.via .tl-name strong').join() === VIA &&
        shown('.tl-place.to .tl-name strong').join() === DEST &&
        shown('.tl-place.from .tl-name strong').join() === FROM,
      'the timeline has the start, the via and the destination by name',
    );
    none('drawn');
    check(
      journeyEl
        .querySelectorAll('[aria-label]')
        .every((e) => !NAME_WORDS.some((w) => e.getAttribute('aria-label')!.toLowerCase().includes(w))),
      'no aria-label holds a name',
    );
    check(asked.includes('Head east'), '"Head east" (not in the app\'s own German) was asked of Google');
    for (const text of ['Via', 'Walk to', 'Arrive at', 'Close journey'])
      check(!asked.includes(text), `"${text}" from the app's own German, not Google`);
    const platTitle = tr('Walk to Platform {1}').replace('{1}', '7');
    check(shown('.walk-sum strong').includes(platTitle), `the card to a platform: "${platTitle}"`);
    check(
      !asked.some((q) => q.startsWith('Walk to Platform')),
      `its title and label not asked of Google (${asked.filter((q) => q.startsWith('Walk to')).join(' | ')})`,
    );
    const optsWas = S.journey.options,
      connWas = S.journey.conn,
      listWas = S.journey.list;
    S.journey.conn = { ...connWas, viaLeftOut: true };
    SC.renderSheet();
    check(
      !shown('.tl-place.via').length && !shown('.tl-place .tl-name').join(' ').includes(VIA),
      `planned without the via: not in the timeline (${shown('.tl-place.via').join(' | ')})`,
    );
    check(
      !shown('.chain .chain-via').length,
      `…nor in its chain of badges (${shown('.chain .chain-via').join(' | ')})`,
    );
    S.journey.list = true;
    S.journey.options = { list: [{ ...connWas, id: 'left', viaLeftOut: true }], walk: null };
    SC.renderSheet();
    const leftRow = shown('.chain .chain-via').length;
    S.journey.options = { list: [{ ...connWas, id: 'through' }], walk: null };
    SC.renderSheet();
    check(
      leftRow === 0 && shown('.chain .chain-via').length > 0,
      `the list: no via ring on a row planned without it, on one through it (${leftRow})`,
    );
    Object.assign(S.journey, {
      list: listWas,
      conn: connWas,
      options: { list: [{ ...connWas, id: 'other', viaLeftOut: true }], walk: null },
    });
    SC.renderSheet();
    check(
      shown('.tl-place.via .tl-name strong').join() === VIA,
      `another on offer without it, this one through it: the via in the timeline (${shown('.tl-place.via').join(' | ')})`,
    );
    S.journey.options = optsWas;
    SC.renderSheet();
    const o = { list: [], request: { body: { to: {}, options: {} }, earlier: 'p1' } },
      other = { list: [] };
    for (const meanwhile of ['another trip', 'a journey opened', '']) {
      Object.assign(S.journey, { options: o, list: true });
      toasts.length = 0;
      downNext = true;
      const p = SC.loadMoreJourneys('earlier');
      if (meanwhile === 'another trip') S.journey.options = other;
      if (meanwhile === 'a journey opened') S.journey.list = false;
      await p;
      const said = toasts.some((t) => t.toLowerCase() === 'earlier journeys could not be loaded.');
      check(
        said === !meanwhile,
        `Earlier failing${meanwhile ? `, ${meanwhile} meanwhile: not said` : ': said'} (${toasts.join(' | ')})`,
      );
      (S.journey as { more?: unknown }).more = null;
    }
    const plannedWas = planned;
    planned = { journeys: [] };
    meta = { validTo: '2000-01-01' };
    for (const opened of [true, false]) {
      Object.assign(S.journey, {
        options: {
          list: [{ id: 'z', t0: clock, dep: clock / 1000, legs: [], parts: [] }],
          request: {
            body: { to: {}, options: {} },
            later: 'p2',
            choose: {
              shown: {
                offers: [
                  {
                    id: 'z',
                    rides: '',
                    dep: clock / 1000,
                    arr: clock / 1000,
                    transfers: 0,
                    cancelled: false,
                    longWalk: false,
                    outsideMs: 0,
                  },
                ],
              },
            },
          },
        },
        list: true,
      });
      toasts.length = 0;
      const p = SC.loadMoreJourneys('later');
      if (opened) S.journey.list = false;
      await p;
      check(
        toasts.some((t) => t.toLowerCase().startsWith('no later journeys')) === !opened,
        `Later, the timetable ending${opened ? ', a journey opened meanwhile: not said' : ': said'} (${toasts.join(' | ')})`,
      );
      (S.journey as { more?: unknown }).more = null;
    }
    planned = plannedWas;
    meta = null;
    Object.assign(S.journey, { options: optsWas, list: listWas });
    SC.renderSheet();
  }

  group('2b. the journeys listed: only a row that changed is replaced');
  {
    const was = { list: S.journey.list, options: S.journey.options },
      clockWas = clock,
      base = S.journey.conn as { t0: number; t1: number };
    const far = (id: string, hours: number) => ({
      ...base,
      id,
      t0: base.t0 + hours * 3600_000,
      t1: base.t1 + hours * 3600_000,
      dep: 0,
      parts: [],
    });
    const rows = () => journeyEl.querySelectorAll('.journeys > li'),
      button = (n: number) => rows()[n].querySelector('button')!;
    const jBody = journeyEl.querySelector('#jBody')!,
      focused = () => (globalThis as unknown as { document: { activeElement: FEl } }).document.activeElement;
    const minute = () => {
      clock += 60_000;
      SC.refreshList();
    };
    const onWindow = new Map<string, () => void>(),
      page = globalThis as unknown as { addEventListener: unknown },
      addWas = page.addEventListener;
    page.addEventListener = (t: string, fn: () => void) => onWindow.set(t, fn);
    SC.start();
    page.addEventListener = addWas;
    Object.assign(S.journey, { list: true, options: { list: [S.journey.conn, far('far', 5)], walk: null } });
    SC.renderSheet();
    await wait();
    const first = rows(),
      words = first[0].textContent;
    check(first.length === 2 && words.includes(tr('Arrive')), `both in German (${words})`);
    SC.refreshList();
    check(
      rows().every((r, n) => r === first[n]),
      'nothing new: the translated rows stay',
    );
    SC.renderSheet();
    check(
      rows().every((r, n) => r === first[n]),
      '…also when the whole sheet is drawn again',
    );
    button(0).focus();
    minute();
    check(
      rows()[0] !== first[0] && rows()[1] === first[1],
      'a minute later: the row that counts down is replaced, the other stays',
    );
    check(focused() === button(0), 'the focus is on the new row');
    await wait();
    check(
      rows()[0].textContent !== words && rows()[0].textContent.includes(tr('Arrive')),
      `…which is in German too (${rows()[0].textContent})`,
    );
    const held = rows()[0];
    jBody.dispatch('pointerdown', { button: 0 });
    minute();
    check(rows()[0] === held, 'a finger down on the list: its row stays until the tap is through');
    jBody.dispatch('click');
    await wait();
    check(rows()[0] !== held, '…and is replaced after it');
    for (const [what, button, end] of [
      ['a right-click', 2, ''],
      ['a press ended by the context menu', 0, 'contextmenu'],
      ['a press the window lost', 0, 'blur'],
    ] as const) {
      const row = rows()[0];
      jBody.dispatch('pointerdown', { button });
      if (end) onWindow.get(end)?.();
      minute();
      check(rows()[0] !== row, `${what}: the list goes on being updated`);
      jBody.dispatch('click');
    }
    const tabWas = S.journey.tab,
      walk = { ...far('walk', 0), walkM: 500 };
    Object.assign(S.journey, { tab: 'walk', options: { list: [], walk } });
    SC.renderSheet();
    const card = journeyEl.querySelector('.walkcard')!;
    card.focus();
    walk.walkM = 900;
    SC.refreshList();
    check(
      !card.isConnected && focused() === journeyEl.querySelector('.walkcard'),
      'the walk card, a button itself, replaced: the focus is on the new one',
    );
    Object.assign(S.journey, { tab: tabWas, options: { list: [S.journey.conn, far('far', 5)], walk: null } });
    SC.renderSheet();
    S.journey.list = false;
    SC.renderSheet();
    check(!rows().length && !!shown('.tl').length, 'a journey opened: its timeline instead of the list');
    S.journey.list = true;
    SC.renderSheet();
    check(rows().length === 2 && !shown('.tl').length, 'and back: the list, whole');
    clock = clockWas;
    Object.assign(S.journey, was);
    SC.renderSheet();
  }

  group('3. following by GPS on the walk to the via: the live line in the header');
  clock = (NOW + 15) * 1000;
  body.classList.add('following');
  SC.renderHead(true);
  await wait();
  check(
    shown('.guide-title').some((t) => t.includes(VIA)),
    'without GPS the walk leads to the via before the next boarding',
  );
  none('timetable guidance');
  check(ongoing.includes(`${tr('Walk to')} ${VIA}`), `the lock screen's line is the page's, translated (${ongoing})`);
  body.classList.remove('following');
  LOC.onPosition({ coords: { longitude: at(20, 0)[0], latitude: at(20, 0)[1], accuracy: 10 }, timestamp: clock });
  await wait();
  SC.renderHead(true);
  await wait();
  const live3 = shown('.jhead-act .jrow-act').join(' | ');
  check(
    S.tracking.track?.i === 0 && live3.includes(VIA) && / m /.test(live3),
    `it counts the metres to the via (${live3})`,
  );
  none('followed');
  check(
    !asked.includes('{1} m to') && live3.includes(`${tr('{1} m to').replace('{1} ', '')} ${VIA}`),
    '"{1} m to" from the app\'s own German',
  );

  group('4. a walking direction stepped to: shown in the header, and said');
  const dirs = SC.walkDirections(steps[0]);
  check(
    dirs.length === 2 && dirs[1].text === 'Arrive at' && dirs[1].name === VIA,
    `the walk's last direction: "${dirs[1]?.text}" + the name (${dirs[1]?.name})`,
  );
  S.sheet.focus = { step: 0, dir: 1 };
  leaveSynced = 0;
  SC.renderHead(true);
  check(leaveSynced === 1, 'the leave reminder still follows the live times');
  await wait();
  check(
    shown('.stepnav-text strong').join().includes(VIA),
    `the header has it (${shown('.stepnav-text').join(' | ')})`,
  );
  check(
    srSay.textContent.includes(`${tr('Arrive at')} ${VIA}`),
    `a screen reader is told it, the name as written (${srSay.textContent})`,
  );
  none('said');
  check(asked.includes('{1} of {2}.'), '"{1} of {2}." was asked for');

  group('5. on the walk on to a stop with no platform number: the live line names the stop, not sent to Google');
  const rideStep = steps.find((s) => s.type === 'ride') as unknown as {
    s: { from: { dep: number; quay: { stationName: string; label: string } } };
  };
  Object.assign(rideStep.s.from.quay, { stationName: STOP, label: '' });
  S.sheet.focus = null;
  clock = (NOW + 100 + STAY + 40) * 1000;
  LOC.onPosition({ coords: { longitude: at(200, 0)[0], latitude: at(200, 0)[1], accuracy: 10 }, timestamp: clock });
  await wait();
  SC.renderHead(true);
  await wait();
  const live5 = shown('.jhead-act .jrow-act').join(' | '),
    lead = journeyEl.querySelectorAll('.jhead-act .live-lead');
  check(
    S.tracking.track?.i === 1 && live5.includes(STOP) && / m /.test(live5),
    `it counts the metres to the stop, by its name (${live5})`,
  );
  noStop('counted to');
  check(
    lead.length === 1 && lead[0].childNodes.length === 2 && lead[0].childNodes[0].textContent.includes(STOP),
    `the metres and the stop one item beside the badge (${lead.map((e) => e.childNodes.length).join()} items)`,
  );
  check(
    live5.includes(`${tr('{1} m to').replace('{1} ', '')} ${STOP}`),
    '"{1} m to" from the app\'s own German, the name after it',
  );

  group(
    '6. the onward ride from the via leaving before you can get there: the warning names its stop, not sent to Google',
  );
  rideStep.s.from.dep = DEP - 100;
  JS.applyLiveTimes(steps);
  S.tracking.track = null;
  clock = (NOW + 100 + STAY + 60) * 1000;
  SC.renderHead(true);
  await wait();
  const live6 = shown('.jhead-act .jrow-act').join(' | ');
  check(live6.includes(`${tr('Not enough time to change at')} ${STOP}`), `the warning, by the stop's name (${live6})`);
  check(
    srSay.textContent.includes(`${tr('Not enough time to change at')} ${STOP}`) &&
      tripSaid.at(-1) === `Not enough time to change at ${STOP}`,
    `a screen reader is told it, the name as written (${srSay.textContent})`,
  );
  noStop('warned');
  rideStep.s.from.dep = DEP;
  JS.applyLiveTimes(steps);
  const LAST = 'Zqxaus Weg',
    wasClock = clock,
    end = (rideStep.s as unknown as { to: { quay: { stationName: string } } }).to.quay;
  names.push(LAST);
  end.stationName = LAST;
  clock = (DEP + 60) * 1000; // on the bus, its last stop next: said in the header's words, followed or not
  for (const [following, want] of [
    [false, `Bus 10 Next stop: ${LAST}`],
    [true, `${tr('Get off at')} ${LAST}`],
  ] as const) {
    body.classList.toggle('following', following);
    SC.renderHead(true);
    await wait();
    check(
      srSay.textContent.includes(want) && tripSaid.at(-1)!.endsWith(`|${LAST}`),
      `your stop next${following ? ', followed' : ''}: said (${srSay.textContent})`,
    );
    noStop('get off');
  }
  body.classList.remove('following');
  clock = wasClock;

  group('7. a journey from on board: the vehicles to pick from, the ride you are on, and where to get off');
  {
    const SINCE = 'Zqxseit Platz',
      OFF = 'Zqxaus Halt',
      HEAD = 'Zqxrichtung Nord';
    names.push(SINCE, OFF, HEAD);
    const t = Math.floor(clock / 1000) + 30;
    clock = t * 1000;
    LOC.onPosition({ coords: { longitude: Q[0], latitude: Q[1], accuracy: 10 }, timestamp: clock });
    await wait();
    const qS = mkQuay('s', Q, SINCE),
      qO = mkQuay('o', R0, OFF),
      line = busLine('10');
    const call1 = { seq: 1, quay: qS, dep: t - 60, aimedDep: t - 60, live: true },
      call2 = { seq: 2, quay: qO, arr: t + 40, aimedArr: t + 40, live: true };
    const trip = create(TripSchema, {
      tripId: 'b10',
      serviceDate: '2026-11-24',
      line,
      headsign: HEAD,
      calls: [call1, call2],
      live: LiveState.PREDICTED,
    });
    near = { trips: [{ trip, at: clock }], missing: false };
    ranking = {
      ranked: [
        { cand: { key: 'b10' }, match: { lastSeq: 1, nextSeq: 2 }, distM: 40, track: true, turn: null, toward: true },
      ],
      pace: 'ride',
    };
    await SC.findOnboard();
    await wait();
    const pick = shown('.ob-next').join(' | '),
      pb = journeyEl.querySelectorAll('.ob-pick').find((b) => b.textContent.includes(HEAD));
    check(pick.includes(`${tr('Next:')} ${OFF}`), `the vehicle to pick says its next stop (${pick})`);
    check(shown('.ob-head').includes(HEAD), `and where it goes (${shown('.ob-head').join(' | ')})`);
    const pn = pb ? namesKept(pb, body, HEAD) : { ok: false, said: '' };
    check(
      pn.ok && !!pb && namesKept(pb, body, OFF).ok,
      `a screen reader hears where it goes and its next stop, as written (${pn.said})`,
    );
    noStop('picked from');
    planned = create(PlanResponseSchema, {
      journeys: [
        {
          id: 'j2',
          dep: t - 60,
          arr: t + 60,
          durationS: 120,
          transfers: 0,
          walkS: 20,
          walkM: 20,
          legs: [
            create(LegSchema, {
              kind: {
                case: 'ride',
                value: create(RideLegSchema, {
                  tripId: 'b10',
                  serviceDate: '2026-11-24',
                  line,
                  headsign: HEAD,
                  from: call1,
                  intermediate: [],
                  to: call2,
                  geometry: '',
                  live: LiveState.PREDICTED,
                  onboard: true,
                }),
              },
            }),
            walkLeg(
              WalkKind.EGRESS,
              [R0, PIN],
              { name: OFF, pos: coord(R0), quay: qO },
              { name: DEST, pos: coord(PIN) },
              t + 40,
              20,
            ),
          ],
        },
      ],
    } as MessageInitShape<typeof PlanResponseSchema>);
    const picks = SC.onboardState().picks || [],
      optsWas = S.journey.options;
    check(picks.length === 1, `one vehicle to pick (${SC.onboardState().kind})`);
    const late = SC.pickOnboard(picks[0]);
    S.journey.req++;
    await late;
    check(
      SC.onboardState().kind === 'idle' && S.journey.options === optsWas,
      `a newer plan meanwhile: the pick's late answer not shown, the card asks afresh (${SC.onboardState().kind})`,
    );
    plansAsked.length = 0;
    await SC.pickOnboard(picks[0]);
    check(
      plansAsked.at(-1)?.via?.[0]?.stayS === STAY,
      `the journey from on board goes through the via, all of its stay (${JSON.stringify(plansAsked.at(-1)?.via?.map((v) => v.stayS))})`,
    );
    check(!cardLayer, 'the card has no layer left under its journey');
    const viaWas = S.journey.via;
    check(SC.onboardState().kind === 'chosen', `chosen (${SC.onboardState().kind})`);
    S.journey.via = { ...via, stayS: STAY + 300 };
    check(
      SC.onboardState().kind === 'idle',
      `the via's stay changed: the choice not kept, asked afresh (${SC.onboardState().kind})`,
    );
    S.journey.via = viaWas;
    const card = () => `${SC.onboardState().kind} ${cardLayer}`;
    const finding = SC.findOnboard();
    const searching = card();
    SC.endOnboard();
    await finding;
    check(
      searching === 'busy true' && card() === 'idle false',
      `a journey opened while it looks for the vehicle: the search ends (${searching}, ${card()})`,
    );
    await SC.findOnboard();
    const asking = card();
    SC.endOnboard();
    check(
      asking === 'pick true' && card() === 'idle false',
      `or while it asks which one: the card closes (${asking}, ${card()})`,
    );
    const planning = SC.pickOnboard(picks[0]),
      connWas = S.journey.conn;
    SC.endOnboard();
    await planning;
    check(
      card() === 'idle false' && S.journey.conn === connWas,
      `or while it plans on: the way on is not shown over it (${card()})`,
    );
    tripOpened = SC.endOnboard;
    await SC.pickOnboard(picks[0]);
    tripOpened = nothing;
    check(card() === 'chosen false', `its own journey opened: kept (${card()})`);
    await wait();
    SC.renderSheet();
    await wait();
    check(
      shown('.tl-cue')
        .join(' | ')
        .includes(`${tr('since')} ${SINCE}`),
      `the ride you are on, since its last stop (${shown('.tl-cue').join(' | ')})`,
    );
    noStop('on board');
    clock = (t + 95) * 1000;
    S.tracking.track = null;
    SC.renderHead(true);
    await wait();
    const headAct = shown('.jhead-act .jrow-act').join(' | ');
    check(headAct.includes(`${tr('On board · get off at')} ${OFF}`), `the header: where to get off (${headAct})`);
    noStop('told where to get off');
  }

  group("8. a shared journey while it is planned: the sender's description and the destination's address, as written");
  const A = 'Zqxvon Halt',
    B = 'Zqxnach Halt',
    SUB = 'Zqxgasse 12, 3000 Bern';
  names.push(A, B, SUB);
  Object.assign(S.journey, {
    conn: null,
    steps: [],
    options: null,
    list: false,
    shared: {
      mode: 'dep',
      at: Math.floor(clock / 1000) + 600,
      to: { title: DEST, subtitle: SUB },
      description: `12:00 – 12:30 · B 10\n12:05 ${A} → 12:20 ${B} · B 10`,
    },
  });
  SC.renderSheet();
  await wait();
  const sum = shown('.shared-summary').join(' | ');
  check(sum.includes(A) && sum.includes(B) && sum.includes(SUB), `its description and the address shown (${sum})`);
  noStop('shared');

  group(
    '9. a change on a shared stretch (a ladder), the other ways under a ride, its Follow button, staying on board into another line',
  );
  const [HA, HB, HB2, H11, S0, S1, S2, S3, S4, GLEIS, TURN, END, WB, WA, WS] = [
    'Zqxende Ost',
    'Zqxweit Dorf',
    'Zqxfern Tal',
    'Zqxquer Weg',
    'Zqxanfang',
    'Zqxnull Platz',
    'Zqxeins Platz',
    'Zqxzwei Platz',
    'Zqxdrei Platz',
    'Zqxzwei Gleis',
    'Zqxwende Platz',
    'Zqxletzt Halt',
    'Zqxneben Platz',
    'Zqxziel Platz',
    'Zqxbleib Platz',
  ];
  names.push(HA, HB, HB2, H11, S0, S1, S2, S3, S4, GLEIS, TURN, END, WB, WA, WS);
  const t9 = Math.floor(clock / 1000) + 600;
  const call = (seq: number, name: string, s: number) => ({
    seq,
    quay: mkQuay(name, Q, name),
    arr: t9 + s,
    aimedArr: t9 + s,
    dep: t9 + s,
    aimedDep: t9 + s,
    live: true,
  });
  const a = [call(1, S0, 0), call(2, S1, 120), call(3, S2, 240), call(4, S3, 360), call(5, S4, 480)];
  const b = [call(11, S1, 100), call(12, S2, 300), call(13, GLEIS, 460), call(14, S4, 600), call(15, TURN, 700)];
  const ride = (tripId: string, line: string, headsign: string, calls: ReturnType<typeof call>[], more: object = {}) =>
    create(LegSchema, {
      kind: {
        case: 'ride',
        value: create(RideLegSchema, {
          tripId,
          serviceDate: '2026-11-24',
          line: busLine(line),
          headsign,
          from: calls[0],
          intermediate: calls.slice(1, -1),
          to: calls[calls.length - 1],
          geometry: '',
          live: LiveState.PREDICTED,
          ...more,
        }),
      },
    });
  planned = create(PlanResponseSchema, {
    journeys: [
      {
        id: 'j3',
        dep: t9,
        arr: t9 + 800,
        durationS: 800,
        transfers: 1,
        walkS: 0,
        walkM: 0,
        legs: [
          ride('a10', '10', HA, a, {
            changeStops: [
              { alight: a[1], board: b[0], walkS: 0, spareS: -60 },
              { alight: a[2], board: b[1], walkS: 0, spareS: 60 },
              { alight: a[3], board: b[2], walkS: 60, spareS: 40 },
              { alight: a[4], board: b[3], walkS: 0, spareS: 120, planned: true },
            ],
            otherWays: [
              {
                way: {
                  case: 'ride',
                  value: {
                    line: busLine('11'),
                    headsign: H11,
                    tripId: 'a11',
                    serviceDate: '2026-11-24',
                    board: call(1, WB, 30),
                    alight: call(3, WA, 400),
                  },
                },
                walkS: 120,
                dep: t9 + 30,
                arr: t9 + 400,
              },
              {
                way: {
                  case: 'stay',
                  value: {
                    line: busLine('9'),
                    headsign: HA,
                    tripId: 'a9',
                    serviceDate: '2026-11-24',
                    alight: call(9, WS, 300),
                  },
                },
                walkS: 300,
                dep: t9 + 300,
                arr: t9 + 500,
              },
            ],
          }),
          ride('b20', '20', HB, b.slice(3)),
          ride('b21', '21', HB2, [call(1, TURN, 700), call(2, END, 800)], { stayOnBoard: true }),
        ],
      },
    ],
  } as MessageInitShape<typeof PlanResponseSchema>);
  Object.assign(S.journey, { shared: null, via: null, dest: { title: DEST, lngLat: PIN } });
  const o9 = await J.plans(O, { lngLat: PIN }),
    st = JS.buildSteps(o9!.best, DEST);
  Object.assign(S.journey, { conn: o9!.best, steps: st, list: false });
  S.tracking.track = null;
  const r = st.findIndex((s) => s.type === 'ride'),
    c = st.findIndex((s) => s.type === 'change');
  check(
    st.map((s) => s.type).join() === 'ride,change,ride,arrive',
    `two rides and a change (${st.map((s) => s.type).join()})`,
  );
  SH.openWays.add(`w${r}`);
  SC.renderSheet();
  await wait();
  check(
    shown('.lad-head').some((x) => x.includes(HB)),
    `the change says where the bus 20 goes (${shown('.lad-head').join(' | ')})`,
  );
  const lb = journeyEl.querySelectorAll('.walk-sum').find((x) => !!x.querySelector('.lad-head'));
  const ln = lb ? namesKept(lb, body, HB) : { ok: false, said: '' };
  check(ln.ok && !lb!.hasAttribute('aria-label'), `a screen reader hears where it goes, as written (${ln.said})`);
  check(shown('.lad-name').join() === S4, `the planned stop (${shown('.lad-name').join(' | ')})`);
  check(
    shown('.lad-row.fold').some((x) => x.includes(`${S2}, ${S3}`)),
    `"Also at" the others (${shown('.lad-row.fold').join(' | ')})`,
  );
  check(
    shown('.lad-row.tail').some((x) => x.includes(HA)),
    `where the bus 10 goes on to (${shown('.lad-row.tail').join(' | ')})`,
  );
  noStop('ladder, folded');
  check(
    shown('.way-meta').some((x) => x.includes(`${WB} → ${WA}`)),
    `the bus 11, from where to where (${shown('.way-meta').join(' | ')})`,
  );
  check(
    shown('.way-head').some((x) => x.includes(WS)),
    `staying on to where (${shown('.way-head').join(' | ')})`,
  );
  noStop('other ways');
  const spoken = (n: FNode): string =>
    n instanceof FEl
      ? n.getAttribute('aria-hidden') === 'true'
        ? ''
        : (n.getAttribute('aria-label') ?? n.childNodes.map(spoken).join(''))
      : n.textContent;
  const fb = journeyEl.querySelector('.ride-line.follow'),
    said = fb ? spoken(fb) : '';
  check(
    !!fb &&
      !fb.hasAttribute('aria-label') &&
      said.indexOf('Bus 10') > 0 &&
      said.indexOf(HA) > said.indexOf('Bus 10') + 7 &&
      !said.trim().endsWith(HA),
    `the Follow button says the line and where it goes, in no aria-label (${said})`,
  );
  check(
    !!fb && namesKept(fb, body, HA).ok,
    `a screen reader hears where it goes, as written (${fb && namesKept(fb, body, HA).said})`,
  );
  noStop('follow');
  check(
    shown('.tl-row.turn .stay-at').some((x) => x.includes(TURN)),
    `"Stay on board at" the stop (${shown('.tl-row.turn .stay-at').join(' | ')})`,
  );
  const turnWords = TURN.toLowerCase().split(' ');
  check(
    journeyEl.querySelectorAll('.tl-row.turn .stay-at [translate="no"]').some((e) => e.textContent === TURN) &&
      !asked.some((q) => turnWords.some((w) => q.toLowerCase().includes(w))),
    'the stop stayed on board at: as written, never asked of Google',
  );
  noStop('stayed on board');
  SH.openWays.add(`c${c}`);
  SC.renderSheet();
  await wait();
  check(
    [S2, S3, S4].every((x) => shown('.lad-name').includes(x)),
    `the stops where it works (${shown('.lad-name').join(' | ')})`,
  );
  check(shown('.lad-only').includes(S1), `the one where it does not (${shown('.lad-only').join(' | ')})`);
  check(
    shown('.lad-meta').some((x) => x.includes(GLEIS)),
    `boarding at another stop: "from" it (${shown('.lad-meta').join(' | ')})`,
  );
  noStop('ladder, opened');

  group('9b. a train that divides shows the through destination before boarding, even with coach details closed');
  const train = { name: 'RE1', category: 'RE', mode: Mode.RAIL, operator: 'BLS' };
  planned = create(PlanResponseSchema, {
    journeys: [
      {
        id: 'split',
        dep: t9,
        arr: t9 + 800,
        legs: [
          ride('re1', '1', HB + ' | ' + HB2, [call(1, S0, 0), call(2, TURN, 600)], { line: train }),
          ride('re2', '1', HB2, [call(1, TURN, 600), call(2, END, 800)], { line: train, stayOnBoard: true }),
        ],
      },
    ],
  });
  const split = (await J.plans(O, { lngLat: PIN }))!.best;
  Object.assign(S.journey, { conn: split, steps: JS.buildSteps(split, DEST) });
  SC.renderSheet();
  await wait();
  check(
    shown('.train-split b').join() === HB2 && shown('.train-split').join().includes(TURN),
    'the warning names the correct section and split stop',
  );
  check(shown('.stay-at').join().includes(TURN), 'the split stop is still a stay-on-board stop');
  body.classList.add('following');
  SC.renderHead(true);
  await wait();
  check(
    shown('.guide-detail')
      .join()
      .includes(tr('Board the section for') + ' ' + HB2),
    'live boarding guidance names the section',
  );
  body.classList.remove('following');
  noStop('split train');

  group('10. "Leave now" where nothing was found ends joining a trip');
  (await loadMod('../engine.ts')).KANTE.base = 'https://engine.test';
  (await loadMod('state.ts')).sheet.msg = 'No public transport connection found for this trip.';
  Object.assign(S.journey, {
    conn: null,
    steps: [],
    options: null,
    origin: { ll: O, label: FROM },
    query: { mode: 'arr', date: '2026-12-22', time: '10:00' },
    join: { friend: {}, paths: [], asking: false },
  });
  SC.renderSheet();
  journeyEl.querySelector('.jhead-act button')!.click();
  const after = S.journey as { join?: object | null; query?: { mode: string; time: string } };
  check(
    after.join === null && after.query?.mode === 'dep' && after.query.time === '',
    `planned from now, not onto their trains again (${JSON.stringify([after.join, after.query])})`,
  );

  group('11. a link with the timetable, where nothing can look its trip up');
  const at3 = (name: string) => ({ name, platform: '3', pos: null }),
    rides = [{ from: at3(S0), to: at3(END), dep: t9, arr: t9 + 800, line: 'S9', towards: HB2, stay: false }];
  sentTimetable = {
    trip: { from: {}, to: {}, via: [], rides: '', at: t9, arrive_by: false },
    schedule: { from: S0, to: END, rides },
  };
  (await loadMod('state.ts')).sheet.retry = true;
  const known = { from: { title: S0, lngLat: O }, to: { title: DEST, lngLat: PIN }, mode: 'dep' as const, at: t9 };
  for (const shared of [null, { ...known, rides: `a|${t9}|b|S9` }]) {
    Object.assign(S.journey, { conn: null, steps: [], options: null, shared, dest: known.to });
    SC.renderSheet();
    const said = shown('.jcopy').join();
    check(
      [S0, END, 'S9'].every((x) => said.includes(x)),
      `shared: ${!!shared}, its rides are shown (${said})`,
    );
  }

  finish();
  process.exit(Number(process.exitCode || 0));
}
