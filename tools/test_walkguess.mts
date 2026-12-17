// Tests for guessed walk ends (approxStart/approxEnd), golden parity against test_walkguess_plain.json,
// mezzanine/underpass/arcade rendering, rail tunnel portals, and bounded snap reach.
//
//   node --experimental-test-module-mocks tools/test_walkguess.mts   (GOLDEN=1 to print golden JSON)
import fs from 'node:fs';
import { create, type MessageInitShape } from '@bufbuild/protobuf';
import { DrawnLines, railPortals, rideTunnelParts } from '../src/live-lines.ts';
import {
  CoverKind, WalkKind, WalkStepKind, coord, lls, pathOf,
  type Walk as ApiWalk, type WalkStepSchema,
} from '../src/kante-api.ts';
import { WalkSchema } from '../src/gen/kante/v1/engine_pb.js';
import { assert, deepEq, fakeModule, fakePkg, finish, group, loadMod, nothing, test, testAsync } from './test-util.mts';

const settle = () => new Promise((r) => setTimeout(r, 0));
const distKmFlat = (a: LngLat, b: LngLat) => Math.hypot(
  (a[0] - b[0]) * 111.195 * Math.cos((a[1] * Math.PI) / 180),
  (a[1] - b[1]) * 111.195,
);
const P: LngLat = [7.4405, 46.9485];
const off = (b: LngLat, e: number, n: number): LngLat => [
  b[0] + e / (111195 * Math.cos((b[1] * Math.PI) / 180)),
  b[1] + n / 111195,
].map((v) => Math.round(v * 1e7) / 1e7) as LngLat;

const marker = { remove: nothing, setLngLat: nothing };
const dest = { _map: null as object | null, at: P, getLngLat: () => ({ toArray: () => dest.at }), remove: nothing };
const page = { asked: 0, answer: null as ApiWalk | null, plan: null as { key: string } | null, dot: null as LngLat | null };

fakeModule('map.ts', { map: { flyTo: nothing }, dropPadding: nothing });
fakeModule('overlays.ts', { refreshOverlays: nothing });
fakeModule('location.ts', {
  fixAge: () => 0, fixTime: () => Date.now(), gpsOn: () => true, rawFix: () => null, takenFix: () => null,
  userAccuracy: 10, userLngLat: P, userMarker: { setLngLat: (p: LngLat) => { page.dot = p; } },
});
fakeModule('search.ts', { destMarker: dest, startMarker: marker });
fakeModule('search-pins.ts', { clearPlacePins: nothing, render: nothing });
fakeModule('trip-ends.ts', { blurSearch: nothing, setField: nothing, setFollowing: nothing, setPlanOpen: nothing });
fakeModule('pins.ts', { armPin: nothing, pinMenu: marker });
fakeModule('journey-map.ts', { jBody: null, jFoot: null, jHead: null, setRoute: nothing });
fakeModule('platforms.ts', { platformKey: () => '' });
fakeModule('sprites.ts', { INK: '#000' });
fakeModule('live-engine.ts', { rideTrip: () => null });
fakeModule('sheet.ts', { MODE_NAME: {}, cancelSheetDrag: nothing, sheetOverSearch: nothing });
fakeModule('live-vehicles.ts', {
  vehShowsTrip: () => false, levelShort: String, platformOf: () => '–',
  platformWord: () => 'Platform', splitPlatform: () => ({}), vehUpdate: nothing,
});
fakeModule('sheet-content.ts', {
  connStart: (c: { t0: number }) => c.t0, connEnd: (c: { t1: number }) => c.t1, queueSheet: nothing, refreshList: nothing,
});
fakeModule('station-walk.ts', { s3Plan: () => page.plan, s3Prefs: () => ({}) });
fakeModule('pill.ts', { goToStep: nothing, updateProgress: nothing, updatePillTimes: nothing });
fakeModule('time-picker.ts', { closeTimeSheet: nothing, updateWhenChip: nothing });
fakeModule('journey-nav.ts', { planClosed: nothing });
fakeModule('walk-reroute.ts', { rerouteTimes: nothing, rerouteAsk: () => ({ time: 0, limitS: null }), noteFix: () => false });
fakeModule('../toast.ts', { showToast: nothing });
fakeModule('../live.ts', { KANTE_LIVE: {} });
const prefs = { walkKmh: 4.68, stepFree: false, fewerStairs: false, noEscalators: false, wheelchair: false, extraChangeMin: 0, maxWalkMin: 20 };
fakeModule('../settings.ts', { SETTINGS: { prefs: () => prefs, transportations: () => [], journey: () => ({}) } });
fakeModule('../engine.ts', {
  KANTE: {
    available: () => true, uicOf: () => null, failure: () => 'down',
    walk: () => {
      page.asked++;
      return page.answer ? Promise.resolve(page.answer) : new Promise(nothing);
    },
  },
});
fakeModule('../station3d.ts', {
  Station3D: { loadData: () => Promise.resolve({}), preload: nothing },
  stationRouter: () => ({ route: () => null, toLngLat: nothing }),
});
Object.assign(globalThis, {
  requestAnimationFrame: (f: () => void) => f(),
  document: { createElement: () => ({ className: '', title: '', setAttribute: nothing, addEventListener: nothing, appendChild: nothing }) },
});
fakePkg('maplibre-gl', {
  Marker: class {
    setLngLat() {
      return this;
    }
  },
});

interface Dir {
  kind: string;
  text: string;
  coords: LngLat[];
}
interface StepWalk {
  coords: LngLat[];
  dirs?: Dir[];
  approxTo?: number | null;
  approxFrom?: number | null;
  approx?: boolean;
  net?: boolean;
}
interface Step {
  type: 'walk';
  final: boolean;
  lines: LngLat[][];
  walks?: StepWalk[];
  kanteWalk?: boolean;
  t0: number | null;
  t1: number | null;
  min: number;
  walkS?: number;
  from: null;
}
interface Feature {
  geometry: { type: string; coordinates: LngLat[] | LngLat };
  properties: { kind: string; approx?: boolean; under?: boolean; band?: number; img?: string };
}
interface Track {
  i: number;
  kmIn: number;
  walkedKmIn?: number;
  km: number;
  d: number;
  off: boolean;
  arrived?: boolean;
}
type WalkX = {
  approxStart?: number;
  approxEnd?: number;
  durationS?: number;
  lifts?: number;
  levels?: number[];
  covered?: { kind: CoverKind; from: number; to: number }[];
};
type StepInit = MessageInitShape<typeof WalkStepSchema>;

const J = (await loadMod('../engine-journey.ts')).KanteJourney;
const steps = await loadMod('journey-steps.ts');
const tracking = await loadMod('tracking.ts');
const routing = await loadMod('routing.ts');
const S = await loadMod('state.ts');

const leg = (g: LngLat[], extra?: WalkX, dirs?: StepInit[]): ApiWalk => create(WalkSchema, {
  kind: WalkKind.EGRESS, from: { name: 'Bern, Zytglogge', pos: coord(g[0]) }, to: { name: 'Kornhausplatz', pos: coord(g.at(-1)!) },
  dep: 1795000000, arr: 1795000300, durationS: 300, distanceM: 230, stairsUp: 0, stairsDown: 0, lifts: 0, escalators: 0, stepFree: true,
  geometry: pathOf(g),
  steps: [
    ...(dirs || [{ kind: WalkStepKind.DEPART, text: 'Head east', distM: 100, durS: 80, from: 0, to: g.length - 1 }]),
    { kind: WalkStepKind.ARRIVE, text: 'Arrive at Kornhausplatz', distM: 0, durS: 0, from: g.length - 1, to: g.length - 1 },
  ],
  ...extra,
  levels: (extra?.levels || g.map(() => 0)).map((level) => ({ level })),
});
const G: LngLat[] = [[7.4390, 46.9480], [7.4394, 46.9481], [7.4400, 46.9483], [7.4407, 46.9483], [7.4412, 46.9486], [7.4417, 46.9490]];
const legG = (extra?: WalkX) => leg(G, extra, [
  { kind: WalkStepKind.DEPART, text: 'Head north, then 60 m along Kramgasse', distM: 60, durS: 50, from: 0, to: 2 },
  { kind: WalkStepKind.WALK, text: 'Turn left onto Kornhausplatz, then 110 m', distM: 110, durS: 90, from: 2, to: 5 },
]);

function walkOf(l: ApiWalk, t0?: number, secs = 300): Step {
  const geom = lls(l.geometry);
  const st: Step = {
    type: 'walk', final: true, lines: [[geom[0], geom.at(-1)!]],
    t0: t0 ?? null, t1: t0 != null ? t0 + secs * 1000 : null, min: 5, from: null,
  };
  J.setWalk(st, l);
  const conn = st.t0 != null
    ? { t0: st.t0, t1: st.t1!, parts: [{ type: 'walk', durationS: secs, dep: st.t0 / 1000, arr: st.t1! / 1000 }], walkM: l.distanceM }
    : null;
  Object.assign(S.journey, { steps: [st], req: 1, conn, options: null, query: {} });
  Object.assign(S.tracking, { track: null, autoStep: -1, userPickedAt: 0 });
  S.tracking.geoVersion++;
  S.searchState.tripStart = null;
  Object.assign(page, { asked: 0, answer: null, plan: null, dot: null });
  dest._map = null;
  return st;
}
const texts = (w: { dirs?: Dir[] } | null) => ((w && w.dirs) || []).map((d) => d.text);
const r6 = (x: number) => Math.round(x * 1e6) / 1e6;
const walkedOf = (s: Track) => (s.walkedKmIn != null ? { walked: r6(s.walkedKmIn) } : {});
const snap = (p: LngLat, ref = 0) => {
  const s = tracking.snapToTrip(p, ref, Date.now()) as Track;
  return { i: s.i, kmIn: r6(s.kmIn), d: r6(s.d), ...walkedOf(s) };
};
const tracked = () => {
  const t = S.tracking.track as Track | null;
  return t && { i: t.i, kmIn: r6(t.kmIn), d: r6(t.d), off: t.off, arrived: !!t.arrived, ...walkedOf(t) };
};
const walkOut = (st: Step) => ({ lines: st.lines, walk: st.walks?.[0] || null, kanteWalk: !!st.kanteWalk });
const flush = async () => {
  await settle();
  await settle();
};

const NOW = Date.now();
const scenarios = {
  async basic(x?: WalkX) {
    const st = walkOf(legG(x));
    const features = steps.stepFeatures([st]);
    const snaps = ([[7.4392, 46.94804], [7.4403, 46.94832], [7.4414, 46.94872], G[4]] as LngLat[]).map((p) => snap(p));
    page.plan = { key: 'bern' };
    routing.refineWalks(1);
    await flush();
    return { ...walkOut(st), features, snaps, asked: page.asked };
  },
  async rerouted(x?: WalkX) {
    const st = walkOf(legG(), NOW + 600000, 300);
    routing.refineWalks(1);
    await settle();
    page.answer = legG({ durationS: 240, ...x });
    routing.refineWalks(1);
    await flush();
    return {
      ...walkOut(st), walkS: st.walkS, min: st.min,
      features: steps.stepFeatures([st]), snap: snap([7.4392, 46.94804]), asked: page.asked,
    };
  },
  offRoute(x?: WalkX) {
    const a = off(P, -110, 0), b = off(a, 200, 0);
    walkOf(leg([a, b, off(b, 0, 200)], x), NOW - 150000, 300);
    tracking.trackJourney();
    const first = tracked();
    tracking.trackJourney();
    return { first, second: tracked(), dot: page.dot };
  },
  door(x?: WalkX) {
    walkOf(leg([off(P, -110, 0), off(P, -40, 0), P], x), NOW - 60000, 120);
    dest._map = {};
    dest.at = off(P, 0, 76);
    const before = snap(off(P, -30, 0), 0.07);
    tracking.trackJourney();
    return { before, atDoor: tracked() };
  },
  meet(x?: WalkX) {
    const st = walkOf(leg([P, off(P, 100, 0), off(P, 200, 0)], x));
    return { ...walkOut(st), features: steps.stepFeatures([st]), snap: snap(off(P, 140, 0)) };
  },
  repeated(x?: WalkX) {
    const st = walkOf(leg([P, off(P, 50, 0), off(P, 50, 0), off(P, 100, 0)], x));
    return { ...walkOut(st), features: steps.stepFeatures([st]) };
  },
  two(x?: WalkX) {
    walkOf(leg([P, off(P, 100, 0)], x));
    return { aside: snap(off(P, 110, 60)), atEnd: snap(off(P, 100, 10)) };
  },
  parts(x?: WalkX) {
    const a = off(P, -150, 0), b = off(P, -50, 0), st = walkOf(leg([a, b]));
    const w = [J.routed(leg([a, b]))!, J.routed(leg([b, off(P, 50, 0), off(P, 150, 0)], x))!];
    Object.assign(st, { lines: w.map((r) => r.coords), walks: w });
    S.tracking.geoVersion++;
    return { features: steps.stepFeatures([st]), texts: w.map(texts), snap: snap(P) };
  },
};
type Name = keyof typeof scenarios;
const NO: Record<Name, WalkX> = { basic: {}, rerouted: {}, offRoute: {}, door: {}, meet: {}, repeated: {}, two: {}, parts: {} };
async function all(fields: Record<Name, WalkX>) {
  const out: Record<string, unknown> = {};
  for (const k of Object.keys(scenarios) as Name[]) out[k] = await scenarios[k](fields[k]);
  // eslint-disable-next-line @typescript-eslint/no-explicit-any
  return JSON.parse(JSON.stringify(out, (k, v) => (k === 'facts' ? undefined : v))) as Record<Name, any>;
}
if (process.env.GOLDEN) {
  const body = Object.entries(await all(NO)).map(([k, v]) => ` ${JSON.stringify(k)}: ${JSON.stringify(v)}`).join(',\n');
  console.log(`{\n${body}\n}`);
  process.exit(0);
}

const BEFORE = JSON.parse(fs.readFileSync(new URL('test_walkguess_plain.json', import.meta.url), 'utf8'));
const walkLines = (list: Feature[]) => list
  .filter((f) => f.properties.kind === 'walk')
  .map((f) => [f.properties.approx ? 'dashed' : 'solid', (f.geometry.coordinates as LngLat[]).length]);
const GUESS = /^(Walk|Then) about \d+ m where no way is mapped$/;

group('Guessed walk ends, golden parity & tunnel portals');
await testAsync('1-7: golden baseline, approxStart/End dashing, snapping, dot, doors, edge cases & zero-guess parity', async () => {
  const plain = await all(NO);
  for (const k of Object.keys(scenarios) as Name[]) {
    deepEq(JSON.parse(JSON.stringify(plain[k], (key, v) => (key === 'levels' ? undefined : v))), BEFORE[k], `golden ${k}`);
  }
  assert(
    plain.basic.kanteWalk && plain.basic.asked === 0
      && !plain.offRoute.second.off && plain.offRoute.second.d === 0 && plain.door.atDoor.arrived,
    'baseline invariants',
  );
  deepEq(walkLines(plain.basic.features), [['solid', 6]]);

  // 2: basic with guesses
  const o2 = await scenarios.basic({ approxStart: 1, approxEnd: 4 }), p2 = plain.basic;
  deepEq(walkLines(o2.features), [['dashed', 2], ['solid', 4], ['dashed', 2]]);
  deepEq(o2.features.filter((f: Feature) => f.properties.approx).map((f: Feature) => f.geometry.coordinates), [G.slice(0, 2), G.slice(4)]);
  const t2 = texts(o2.walk), d2 = o2.walk!.dirs as Dir[];
  assert(t2.length === 4 && GUESS.test(t2[0]) && GUESS.test(t2[3]) && d2[1].text === 'Head north, then 60 m along Kramgasse', 'guess texts');
  deepEq(t2.slice(1, 3), texts(p2.walk));
  deepEq(d2[0].coords, G.slice(0, 2));
  deepEq(d2[3].coords, G.slice(4));
  deepEq(d2[1].coords[0], G[1]);
  deepEq(d2[2].coords.at(-1), G[4]);
  assert(o2.snaps[0].walked === 0 && o2.snaps[0].kmIn === p2.snaps[0].kmIn && o2.snaps[0].d === p2.snaps[0].d && p2.snaps[0].kmIn > 0, 'snap start');
  deepEq(o2.snaps[1], p2.snaps[1]);
  deepEq(o2.snaps[3], p2.snaps[3]);
  assert(
    o2.snaps[2].d === p2.snaps[2].d && o2.snaps[2].kmIn === p2.snaps[2].kmIn
      && o2.snaps[2].walked === o2.snaps[3].kmIn && o2.snaps[2].walked! < p2.snaps[2].kmIn,
    'snap end',
  );
  assert(o2.kanteWalk && o2.asked === 0 && o2.walk!.net && o2.walk!.approxTo === 1 && o2.walk!.approxFrom === 4 && !o2.walk!.approx, 'approx flags');

  // 3: rerouted
  const p3 = plain.rerouted, o3 = await scenarios.rerouted({ approxStart: 1, approxEnd: 4 });
  assert(p3.asked === 1 && p3.walkS === 240 && o3.asked === 1 && o3.walkS === 240 && o3.min === p3.min && o3.kanteWalk, 'rerouted time');
  deepEq(walkLines(p3.features), [['solid', 6]]);
  deepEq(walkLines(o3.features), [['dashed', 2], ['solid', 4], ['dashed', 2]]);
  const t3 = texts(o3.walk);
  assert(t3.length === 4 && GUESS.test(t3[0]) && GUESS.test(t3[3]) && o3.snap.walked === 0 && o3.snap.kmIn === p3.snap.kmIn, 'rerouted guesses');

  // 4 & 5: offRoute & door
  const o4 = scenarios.offRoute({ approxStart: 1 });
  assert(
    !o4.second!.off && o4.second!.d === 0 && o4.first!.d === 0
      && o4.second!.walked === 0 && Math.abs(o4.second!.kmIn - 0.11) < 0.001,
    'on dashed start',
  );
  deepEq(o4.dot, P);
  assert(distKmFlat(plain.offRoute.dot as LngLat, P) < 0.001 && plain.offRoute.second.kmIn > 0.1, 'plain dot');
  const o5 = scenarios.door({ approxEnd: 1 });
  assert(
    o5.atDoor!.arrived && Math.abs(o5.before.walked! - 0.07) < 0.001
      && o5.before.kmIn === plain.door.before.kmIn && o5.before.d === plain.door.before.d,
    'door',
  );

  // 6 & 7: meet, repeated, two, parts & zero-guess parity
  const m6 = scenarios.meet({ approxStart: 1, approxEnd: 1 });
  deepEq(walkLines(m6.features), [['dashed', 3]]);
  assert(
    m6.walk!.approx && texts(m6.walk).length === 1 && GUESS.test(texts(m6.walk)[0])
      && m6.snap.walked === 0 && m6.snap.kmIn === plain.meet.snap.kmIn,
    'meet',
  );
  deepEq(walkLines(scenarios.repeated({ approxStart: 1, approxEnd: 2 }).features), [['dashed', 4]]);
  const t6 = scenarios.two({ approxStart: 1 });
  assert(t6.aside.walked === 0 && t6.atEnd.walked === t6.atEnd.kmIn, 'two');
  deepEq({ ...t6.aside, walked: undefined }, { ...plain.two.aside, walked: undefined });
  const { walked: _w, ...atEnd6 } = t6.atEnd;
  deepEq(atEnd6, plain.two.atEnd);
  const o7 = scenarios.parts({ approxStart: 1 });
  deepEq(walkLines(o7.features), [['solid', 2], ['dashed', 2], ['solid', 2]]);
  assert(
    GUESS.test(o7.texts[1][0]) && !o7.texts[0].some((x: string) => GUESS.test(x))
      && Math.abs(o7.snap.walked! - 0.1) < 0.001
      && o7.snap.kmIn === plain.parts.snap.kmIn && plain.parts.snap.kmIn > 0.14,
    'parts',
  );
  const none = (last: number) => ({ approxStart: 0, approxEnd: last });
  deepEq(await all({
    basic: none(5), rerouted: none(5), offRoute: none(2), door: none(2),
    meet: none(2), repeated: none(3), two: none(1), parts: none(2),
  }), plain);
});

test('8-11: lift between guesses, mezzanine/underpass/arcade, rail portals & bounded snap reach', () => {
  // 8: lift
  const B = off(P, 40, 0), g8 = [P, B, [B[0], B[1]] as LngLat, off(B, 0, 40)];
  const mkLift = (x: WalkX) => leg(g8, { levels: [0, 0, 2, 2], lifts: 1, ...x }, [
    { kind: WalkStepKind.DEPART, text: 'Head east', distM: 40, durS: 30, from: 0, to: 1 },
    { kind: WalkStepKind.LIFT, text: 'Take the lift up to level 2', distM: 0, durS: 60, from: 1, to: 2, level: 0, toLevel: 2 },
    { kind: WalkStepKind.WALK, text: 'Head north', distM: 40, durS: 30, from: 2, to: 3, level: 2 },
  ]);
  const lvl = (fs: Feature[]) => fs.filter((f) => f.properties.kind === 'lvl').map((f) => f.geometry.coordinates);
  const stP = walkOf(mkLift({})), stO = walkOf(mkLift({ approxStart: 1, approxEnd: 2 })) as Step & { floors?: unknown[] };
  deepEq(texts(stP.walks![0]), ['Head east', 'Take the lift up to level 2', 'Head north']);
  deepEq(lvl(steps.stepFeatures([stP])), [B]);
  const tO = texts(stO.walks![0]), fsO = steps.stepFeatures([stO]);
  assert(
    tO.length === 3 && GUESS.test(tO[0]) && tO[1] === 'Take the lift up to level 2'
      && GUESS.test(tO[2]) && !stO.walks![0].approx && stO.kanteWalk,
    'lift routed',
  );
  deepEq(stO.floors, [{ at: B, from: 0, to: 2, connector: 'lift' }]);
  deepEq(lvl(fsO), [B]);
  deepEq(walkLines(fsO).filter(([k]) => k === 'dashed'), [['dashed', 2], ['dashed', 2]]);
  const flat = walkOf(leg(g8, { approxStart: 1, approxEnd: 2 }));
  assert(!!flat.walks![0].approx && texts(flat.walks![0]).length === 1, 'flat same-point guess');

  // 9: mezzanine, arcade & underpass
  const g9 = Array.from({ length: 9 }, (_, i) => off(P, 10 * i, 0));
  const stairs: StepInit = { kind: WalkStepKind.ESCALATOR_DOWN, text: 'Down', from: 1, to: 3, level: 0, toLevel: -0.5, distM: 20, durS: 20 };
  const ramp: StepInit = { ...stairs, kind: WalkStepKind.RAMP_UP, text: 'Up', from: 5, to: 7, level: -0.5, toLevel: 0 };
  const mezLeg = leg(
    g9,
    { levels: [0, 0, 0, -0.5, -0.5, -0.5, -0.5, 0, 0], covered: [{ kind: CoverKind.ARCADE, from: 0, to: 1 }] },
    [stairs, ramp],
  );
  const fs9 = steps.stepFeatures([walkOf(mezLeg)]) as Feature[];
  const of9 = (k: string) => fs9.filter((f) => f.properties.kind === k);
  deepEq(of9('wcov').map((f) => f.geometry.coordinates), [g9.slice(0, 2)]);
  deepEq(of9('walk').filter((f) => f.properties.under).map((f) => f.geometry.coordinates), [g9.slice(1, 8)]);
  deepEq(of9('portal').map((f) => f.geometry.coordinates), [g9[1], g9[7]]);
  const bands = of9('depth').map((f) => f.properties.band!);
  assert(bands.length > 2 && bands[0] < Math.max(...bands) && bands.at(-1)! < Math.max(...bands), 'depth shading');
  deepEq(of9('lvl').map((f) => f.properties.img), ['lv|d|-0.5|escalator', 'lv|u|0|ramp']);
  const up = steps.stepFeatures([walkOf(leg(g9, { covered: [{ kind: CoverKind.UNDERPASS, from: 1, to: 4 }] }))]) as Feature[];
  assert(up.some((f) => f.properties.under) && !up.some((f) => f.properties.band), 'underpass without floor');

  // 10: rail portals & rideTunnelParts
  const g10 = Array.from({ length: 5 }, (_, i) => off(P, 100 * i, 0)), rails = new DrawnLines();
  const tracks = [
    { cls: 'rail', tunnel: false, bridge: false, oneway: false, pts: [g10[0], off(g10[1], 0.15, 0)] },
    { cls: 'rail', tunnel: true, bridge: false, oneway: false, pts: g10.slice(1, 3) },
    { cls: 'rail', tunnel: false, bridge: false, oneway: false, pts: g10.slice(3) },
  ];
  rails.add('tile', tracks);
  const portals = railPortals(tracks), parts = rideTunnelParts(g10, rails, [7, 46, 8, 48], portals);
  deepEq(portals, [g10[1]]);
  deepEq(parts.map((p) => p.under), [false, true, false]);
  deepEq(parts.map((p) => p.portal), [false, true, false]);
  assert(parts.every((p, i) => !i || JSON.stringify(parts[i - 1].coords.at(-1)) === JSON.stringify(p.coords[0])), 'joined boundaries');

  // 11: later step with guessed start bounded by reach
  const st11 = walkOf(legG({ approxStart: 1 }));
  S.journey.steps = [{ type: 'ride', path: [off(G[0], -1000, 0), off(G[0], -1000, 100)], t0: null }, st11];
  S.tracking.geoVersion++;
  const s11 = tracking.snapToTrip(off(G[0], 20, 2), 0, Date.now(), { lo: 0, hi: tracking.tripLayout().km0[1] }) as Track;
  assert(s11.i === 1 && s11.kmIn === 0 && s11.walkedKmIn === 0, 'bounded snap on guessed start');
});

finish('walkguess');
