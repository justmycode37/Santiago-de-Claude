// A change the timetable offers is at most tight while nothing is heard of either train; only what is heard can take it away
// (`spareLevel`, `isPlannedChange` in src/app/journey-notes.ts, JourneyNotes.swift). Asked of everything that says it: the
// notes, the step, the sheet, the list's rows, Now, and the live line with its "Replan".
//   node --experimental-test-module-mocks tools/test_planned_change.mts
import { create } from '@bufbuild/protobuf';
import { LiveState, Mode, WalkKind, coord, type Leg, type Quay } from '../src/kante-api.ts';
import { LegSchema, PlanResponseSchema, RideLegSchema } from '../src/gen/kante/v1/engine_pb.js';
import { SRC_URL, assert, eq, finish, group, loadMod, nothing, testAsync } from './test-util.mts';
import { FEl, setupTranslateDom } from './test_translate_sweep.mts';
import { installSheetMocks, mkQuay, mkWalkLeg } from './test_translate_names.mts';

const { body, el } = setupTranslateDom();
const HB: LngLat = [8.5392, 47.3779], at = (e: number, n: number): LngLat => [HB[0] + e / 75300, HB[1] + n / 111195];
const marker = { remove: nothing, setLngLat: nothing, _map: null };
let planned: object | null = null;
const { journeyEl } = installSheetMocks(body, el, {
  'map.ts': { map: { getZoom: () => 16, isZooming: () => false, on: nothing }, dropPadding: nothing, CH_BOUNDS: [[5.9, 45.8], [10.5, 47.9]], LAST_LOCATION_KEY: { set: nothing } },
  'search.ts': { destMarker: { ...marker, getLngLat: () => ({ toArray: () => HB }) }, startMarker: marker, inputs: { from: {} }, wrap: null },
  'trip-ends.ts': { blurSearch: nothing, setField: nothing, setFollowing: nothing, setPlanOpen: nothing, setVia: nothing, dropVia: nothing, closeTimeSheet: nothing,
    updateWhenChip: nothing, openVia: nothing, rememberMode: nothing, topUiBottom: () => 0 },
  'last-way-home.ts': { wayBack: () => null },
  'platforms.ts': { PLATFORMS: new Map(), platformKey: () => '' },
  'pill.ts': { candidateOf: () => null, fitJourney: nothing, fitStep: nothing, goToStep: nothing, keepShown: nothing, leaveFromHere: nothing, nearTrips: async () => null, renderBar: nothing,
    renderJourney: nothing, retryJourney: nothing, startJourney: nothing, tripKey: () => '', updatePillTimes: nothing, updateProgress: nothing },
  'ride-detect.ts': { RIDE_DETECT: { rank: () => ({ ranked: [], pace: 'still' }), recentFixes: () => [], headingOf: () => null, snapshot: () => null } },
  '../layers.ts': { LAYERS: { kind: () => ({ isOpen: () => false, open: nothing, opened: nothing, close: nothing, closed: nothing }), top: () => '', onChange: () => nothing } },
  '../toast.ts': { showToast: nothing, hideToast: nothing, appSettingsAction: () => null },
  '../engine.ts': { KANTE: { base: '', available: () => true, has: () => true, uicOf: () => null, failure: () => null, plan: async () => planned, walk: () => new Promise(nothing) } },
  '../station3d.ts': { Station3D: { loadData: () => Promise.resolve({}), preload: nothing, setUser: nothing }, indoor: { nav: null }, stationRouter: () => ({ route: () => null, toLngLat: nothing }) },
  '../shell/trip.ts': { openJourney: nothing },
});
type Step = { type: string }; type Conn = { parts: { type: string }[] };
type Stop = { arr?: number; dep?: number; aimedArr?: number; aimedDep?: number; live: boolean };
type JourneyRide = { type: string; from: Stop; to: Stop };
const G: { lengthKm(cs: LngLat[]): number } = await loadMod('geo.ts', SRC_URL);
const J: { plans(from: LngLat, dest: { lngLat: LngLat }): Promise<{ best: Conn } | null> } = (await loadMod('engine-journey.ts', SRC_URL)).KanteJourney;
const S: { journey: Record<string, unknown>; tracking: { track: object | null; geoVersion: number } } = await loadMod('state.ts');
const JS: { buildSteps(c: Conn, title: string): Step[]; spareOf(st: Step): { s: number; level: string } } = await loadMod('journey-steps.ts');
const N: { changeSpares(c: Conn): { level: string }[]; rowNotes(c: Conn): { flag: string | null } } = await loadMod('journey-notes.ts');
const SC: { renderSheet(): void; connBroken(c: Conn): boolean } = await loadMod('sheet-content.ts');
const LL: { liveParts(now: number): { kind: string; parts: unknown[]; replan?: boolean } | null } = await loadMod('live-line.ts');
const ROW: { connectionRow(c: Conn, now: number): FEl } = await loadMod('shell/search-row.ts', SRC_URL);
const NOW: { optionOf(c: Conn): object | null } = await loadMod('shell/now-option.ts', SRC_URL);

const T = Math.floor(Date.now() / 60000) * 60 + 1800;
const clock = (T - 60) * 1000;
Date.now = () => clock;
const ROOM_S = 180, WALK_S = 191; // Zürich HB 41/42 to 14, 28 December 2026: the engine's 180 s, and the way through the station model
const ride = (id: string, a: Quay, dep: number, b: Quay, arr: number): Leg => create(LegSchema, { kind: { case: 'ride', value: create(RideLegSchema, {
  tripId: id, serviceDate: '2026-12-28', line: { name: id, category: 'S', mode: Mode.RAIL, operator: 'SBB' }, headsign: 'x', geometry: '', live: LiveState.TIMETABLE,
  from: { seq: 1, quay: a, dep, aimedDep: dep, live: false }, to: { seq: 2, quay: b, arr, aimedArr: arr, live: false },
}) } });
/** The journey, and what each of those who are asked says of its change. */
async function journey(walkS = WALK_S) {
  const q41 = mkQuay('q41', HB, 'Zürich HB', '41/42'), q14 = mkQuay('q14', at(150, 0), 'Zürich HB', '14'), dep = T + ROOM_S;
  planned = create(PlanResponseSchema, { journeys: [{ id: 'j', dep: T - 900, arr: dep + 900, durationS: ROOM_S + 1800, transfers: 1, walkS, walkM: 150, legs: [
    ride('S2', mkQuay('a', at(-9000, 0), 'Zürich Oerlikon', '1'), T - 900, q41, T),
    mkWalkLeg(G.lengthKm, WalkKind.TRANSFER, [HB, at(150, 0)], { name: 'Zürich HB', pos: coord(HB), quay: q41 }, { name: 'Zürich HB', pos: coord(at(150, 0)), quay: q14 }, T, walkS),
    ride('S9', q14, dep, mkQuay('b', at(20000, 0), 'Uster', '2'), dep + 900),
  ] }] });
  const conn = (await J.plans(HB, { lngLat: at(20000, 0) }))!.best, [first, second] = conn.parts.filter((p) => p.type === 'ride') as JourneyRide[];
  const says = () => {
    const steps = JS.buildSteps(conn, 'Uster');
    Object.assign(S.journey, { conn, steps, step: 0, overview: true, list: false, dest: { title: 'Uster', lngLat: at(20000, 0) }, options: { list: [conn], best: conn } });
    S.tracking.track = null;
    S.tracking.geoVersion++;
    const st = steps.find((x) => x.type === 'change')!, line = LL.liveParts(clock), row = ROW.connectionRow(conn, clock);
    SC.renderSheet();
    return { s: Math.round(JS.spareOf(st).s), step: JS.spareOf(st).level, note: N.changeSpares(conn)[0].level, flag: N.rowNotes(conn).flag,
      row: row.querySelectorAll('.jt-flag').map((e) => e.textContent).join(), sheet: journeyEl.querySelectorAll('.spare').map((e) => e.textContent).join(),
      broken: SC.connBroken(conn), now: !!NOW.optionOf(conn), line: line?.kind === 'off' ? line.parts.map(String).join('') : '', replan: !!line?.replan };
  };
  return { first, second, says };
}
const heard = (r: JourneyRide, which: 'arr' | 'dep', s: number) => {
  const c = which === 'arr' ? r.to : r.from;
  c[which] = c[which === 'arr' ? 'aimedArr' : 'aimedDep']! + s;
  c.live = true;
};

group('A change too short by the timetable alone');
await testAsync('Zürich HB 41/42 to 14, 180 s for a walk of 191 s: tight, for everyone who is asked', async () => {
  const { says } = await journey();
  const got = says();
  eq(JSON.stringify(got), JSON.stringify({ s: -11, step: 'tight', note: 'tight', flag: 'tight', row: 'Tight connection', sheet: 'Tight connection', broken: false, now: true, line: '', replan: false }));
});
await testAsync('the same with the first train a minute late, or the second a minute early: missed, for everyone', async () => {
  for (const [who, s] of [['first', 60], ['second', -60]] as const) {
    const j = await journey();
    heard(j[who], who === 'first' ? 'arr' : 'dep', s);
    const { line, sheet, ...got } = j.says();
    eq(JSON.stringify(got), JSON.stringify({ s: -71, step: 'missed', note: 'missed', flag: 'missed', row: 'Missed connection', broken: true, now: false, replan: true }), who);
    assert(line.startsWith('Not enough time to change') && sheet.startsWith('Missed change'), `${who}: ${line} | ${sheet}`);
  }
});
await testAsync('a train heard to be on time counts as heard; one that waits long enough makes it a change again', async () => {
  const j = await journey();
  heard(j.first, 'arr', 0);
  eq(j.says().step, 'missed', 'on time, and still 11 s short');
  heard(j.second, 'dep', 60);
  const got = j.says();
  eq([got.step, got.s, got.broken, got.replan].join(), 'tight,49,false,false');
  heard(j.second, 'dep', 180);
  eq([j.says().step, j.says().flag].join(), 'ok,');
});
finish('planned_change');
