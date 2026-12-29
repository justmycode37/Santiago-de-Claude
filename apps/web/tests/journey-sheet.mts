// Test doubles for the real journey sheet. Each caller supplies its own plan response.
import { create, type MessageInitShape } from '@bufbuild/protobuf';
import {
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
import { LegSchema, QuaySchema, WalkSchema } from '../src/gen/kante/v1/engine_pb.js';
import { announce, type Said } from '../src/announce.ts';
import { fakeModule, fakePkg, nothing } from './test-util.mts';
import type { setupTranslateDom } from './translation-dom.mts';

const marker = { remove: nothing, setLngLat: nothing, _map: null };
export const destinationMarker = (point: LngLat) => ({ ...marker, getLngLat: () => ({ toArray: () => point }) });

export function installSheetMocks<Request>(
  { body, el }: ReturnType<typeof setupTranslateDom>,
  engine: { plan: (request: Request) => Promise<unknown>; [key: string]: unknown },
  overrides: Record<string, Record<string, unknown>> = {},
) {
  const tripSaid: string[] = [];
  const jHead = el('div', 'jHead'),
    jBody = el('div', 'jBody'),
    jFoot = el('div', 'jFoot'),
    journeyEl = el('section', 'journey');
  const srSay = el('p', 'srSay', { class: 'sr-only', role: 'status', translate: 'no' });
  journeyEl.append(jHead, jBody, jFoot);
  body.append(journeyEl, srSay);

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
      destMarker: destinationMarker([0, 0]),
      startMarker: { ...marker },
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
    '../toast.ts': { showToast: nothing, hideToast: nothing },
    '../engine.ts': {
      KANTE: {
        base: '',
        available: () => true,
        uicOf: () => null,
        failure: () => null,
        walk: () => new Promise(nothing),
        ...engine,
      },
    },
    '../station3d.ts': {
      Station3D: { loadData: () => Promise.resolve({}), preload: nothing, setUser: nothing },
      indoor: { nav: null },
      stationRouter: () => ({ route: () => null, toLngLat: nothing }),
    },
    'overlays.ts': { refreshOverlays: nothing, menu: { getBoundingClientRect: () => ({ bottom: 0 }) }, INK: '#000' },
    'search-pins.ts': { clearPlacePins: nothing, render: nothing },
    'pins.ts': { armPin: nothing, pinMenu: { ...marker } },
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
      joinPlanned: nothing,
      planClosed: nothing,
      tripClosed: nothing,
      tripOpened: nothing,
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
  for (const [file, exports] of Object.entries(overrides)) base[file] = { ...base[file], ...exports };
  for (const [file, exports] of Object.entries(base)) fakeModule(file, exports);
  class Marker {
    _map: object | null = null;
    setLngLat = () => this;
    addTo = () => ((this._map = {}), this);
    remove = () => this;
  }
  fakePkg('maplibre-gl', { Marker });
  return { journeyEl, srSay, tripSaid };
}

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
