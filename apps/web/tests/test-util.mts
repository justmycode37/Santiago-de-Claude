// Shared test harness, module-mock helpers, storage/station stubs, and Kante protobuf fixture builders for the tests beside it.
import fs from 'node:fs';
import path from 'node:path';
import vm from 'node:vm';
import { mock } from 'node:test';
import { fileURLToPath } from 'node:url';
import { isDeepStrictEqual } from 'node:util';
import { clone, create, fromBinary, toBinary, type DescMessage, type MessageInitShape } from '@bufbuild/protobuf';
import { rulesWasm } from '../scripts/rules.mts';
import { rulesNow } from '../src/rules.ts';
import * as Timeline from '../src/timeline-wire.ts';
import { FakeCard, FakeMark, mapModule } from './fake-map.mts';
import { stationFile } from '../src/station-layout-decode.ts';
import {
  CoverKind,
  DoorKind,
  LiveState,
  Mode,
  QuayNoun,
  QuayPrecision,
  WalkKind,
  WalkStepKind,
  coord,
  ll,
  pathOf,
  type Coord,
  type Leg,
  type LiveInfo,
  type Quay,
  type RideLeg,
  type StopCall,
  type Trip,
  type Walk,
  type WalkPointSchema,
} from '../src/kante-api.ts';
import {
  ChangeLevel,
  HopWaySchema,
  type JourneySaid,
  JourneySaidSchema,
  JourneySchema,
  LegSchema,
  MotionSchema,
  OnwardSchema,
  QuaySchema,
  RefreshRequestSchema,
  RefreshResponseSchema,
  RideLegSchema,
  type SaidChangeSchema,
  type SaidRideSchema,
  StopCallSchema,
  TripSchema,
  WalkSchema,
} from '../src/gen/kante/v1/engine_pb.js';

/** The top of the repository, and the web app's own folder. */
export const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../../..'),
  WEB = path.join(ROOT, 'apps/web');
export const SRC_URL = new URL('../src/', import.meta.url);
export const APP_URL = new URL('../src/app/', import.meta.url);
export const nothing = () => {};

// ---- Runner & assertions ----
let passed = 0,
  failed = 0;
const failures: string[] = [];

export const group = (name: string) => console.log(`\n${name}`);
export function ok(cond: unknown, msg: string): boolean {
  if (cond) {
    passed++;
    console.log(`  ok    ${msg}`);
    return true;
  }
  failed++;
  failures.push(msg);
  console.log(`  FAIL  ${msg}`);
  return false;
}
export const check = ok;
export function assert(cond: unknown, msg?: string): void {
  if (!cond) throw new Error(msg || 'assertion failed');
}
export function eq(a: unknown, b: unknown, msg?: string) {
  const sa = JSON.stringify(a),
    sb = JSON.stringify(b);
  if (sa !== sb) throw new Error(`${msg || 'not equal'}\n        got:      ${sa}\n        expected: ${sb}`);
}
export function deepEq(a: unknown, b: unknown, msg?: string) {
  if (!isDeepStrictEqual(a, b))
    throw new Error(
      `${msg || 'not deep equal'}\n        got:      ${JSON.stringify(a)}\n        expected: ${JSON.stringify(b)}`,
    );
}
export const near = (a: number, b: number, tol: number, msg?: string) =>
  assert(Math.abs(a - b) <= tol, `${msg || 'not near'}: ${a} vs ${b} (±${tol})`);

const failTest = (name: string, e: unknown) => {
  failed++;
  failures.push(name);
  console.log(`  FAIL  ${name}\n        ${(e as Error).message.split('\n').join('\n        ')}`);
};
/** TEST_PART=1/4 (tools/parallel.mts): only every fourth test() or testAsync() of the file, from the first on. Without it, all. */
const [part, parts] = (process.env.TEST_PART ?? '1/1').split('/').map(Number);
if (![part, parts].every(Number.isInteger) || part < 1 || part > parts)
  throw new Error(`TEST_PART=${process.env.TEST_PART}: not a part`);
let asked = 0;
const elsewhere = () => asked++ % parts !== part - 1;
export function test(name: string, fn: () => void) {
  if (elsewhere()) return;
  try {
    fn();
    ok(true, name);
  } catch (e) {
    failTest(name, e);
  }
}
export async function testAsync(name: string, fn: () => Promise<void>) {
  if (elsewhere()) return;
  try {
    await fn();
    ok(true, name);
  } catch (e) {
    failTest(name, e);
  }
}
export function finish(label?: string) {
  const prefix = label ? `${label}: ` : '';
  console.log(`\n${prefix}${passed} passed, ${failed} failed${failed ? ': ' + failures.join('; ') : ''}`);
  if (failed) process.exitCode = 1;
}

// ---- Module mocking & async helpers ----
const [nodeMajor, nodeMinor] = process.versions.node.split('.').map(Number);
const useExportsKey = nodeMajor > 25 || (nodeMajor === 25 && nodeMinor >= 9) || (nodeMajor === 24 && nodeMinor >= 15);
const mockOpts = (exports: Record<string, unknown>) =>
  (useExportsKey ? { exports } : { namedExports: exports }) as Parameters<typeof mock.module>[1];

const putModule = (file: string, exports: Record<string, unknown>, base: URL) =>
  mock.module(new URL(file, base).href, mockOpts(exports));
export function fakeModule(file: string, exports: Record<string, unknown>, base: URL = APP_URL): { restore(): void } {
  if (new URL(file, base).href !== new URL('map.ts', APP_URL).href) return putModule(file, exports, base);
  const given = mapModule(exports),
    both = [
      putModule('map.ts', given, APP_URL),
      putModule('../map-engine/marks.ts', { Mark: FakeMark, Card: FakeCard }, APP_URL),
    ];
  return { restore: () => both.forEach((m) => m.restore()) };
}
export const fakePkg = (name: string, exports: Record<string, unknown>) => mock.module(name, mockOpts(exports));
/** They sit in no vehicle: for what is not about that (test_own.mts and test_own_ride.mts are). */
export function noOwnVehicle() {
  fakeModule('own-vehicle.ts', {
    OWN: { status: null, know: nothing, follow: nothing, show: () => null },
    ownMap: {},
    ownOn: false,
    ownKey: () => null,
    ownShown: () => null,
    ownDrawn: () => null,
    ownDot: () => null,
    start: nothing,
  });
  fakeModule('own-ride.ts', { start: nothing });
}
/** The next time src/rules.ts loads the shared rules, it gets those made from engine/rust. */
export const withRules = () =>
  void Object.assign(globalThis, {
    __RULES__: `data:application/wasm;base64,${fs.readFileSync(process.env.SANTIAGO_TEST_WASM ?? rulesWasm()).toString('base64')}`,
  });
export const loadMod = (file: string, base: URL = APP_URL) => import(new URL(file, base).href);
type Of<S extends Parameters<typeof create>[0]> = Exclude<MessageInitShape<S>, { $typeName: string }>;
/** A journey as the page has it; one put together by hand for what it is shown by alone has no `words`. */
interface Conn {
  parts: readonly { type?: string; first?: number; legs?: readonly unknown[] }[];
  legs?: readonly { kind: { case?: string; value?: unknown } }[];
  t0?: number;
  words?: string;
  said?: unknown;
}
export const base64 = <S extends DescMessage>(schema: S, m: MessageInitShape<S>) =>
  Buffer.from(toBinary(schema, create(schema, m))).toString('base64');
/** What the engine says of a journey, given by hand: it runs, with time enough at every change, but for `more` and what is given of its rides and its changes. `byHand`: no journey there has its `words`. */
export async function sayer(byHand = false) {
  const { hear } = await loadMod('said.ts', SRC_URL),
    { show } = byHand ? {} : await loadMod('engine-journey.ts', SRC_URL);
  return <J extends Conn>(
    conn: J,
    more: MessageInitShape<typeof JourneySaidSchema> = {},
    rides: readonly Of<typeof SaidRideSchema>[] = [],
    changes: readonly Of<typeof SaidChangeSchema>[] = [],
  ): J => {
    const parts = conn.parts.filter((p) => p.type === 'ride'),
      n = parts.length,
      list = <T, U>(m: number, f: (k: number) => T, xs: readonly U[]) =>
        Array.from({ length: Math.max(0, m) }, (_, k) => ({ ...f(k), ...xs[k] }));
    parts.forEach((p, k) => (p.first ??= k));
    const first = (k: number) => parts[k].first;
    const said = create(JourneySaidSchema, {
      leave: Math.round((conn.t0 ?? 1000) / 1000),
      rides: list(n, (k) => ({ firstLeg: first(k), lastLeg: first(k), board: {}, alight: {} }), rides),
      changes: list(n - 1, () => ({ level: ChangeLevel.OK, spareS: 600, missedOverS: 700 }), changes),
      ...more,
    });
    if (conn.words == null) return hear(Object.assign(conn, { said }));
    const words = base64(JourneySchema, { ...fromBinary(JourneySchema, Buffer.from(conn.words, 'base64')), said }),
      shown = Timeline.open(rulesNow()!, { journey: words })!;
    return show(conn, { ...shown, journey: shown.journey ?? words });
  };
}
/** The engine answers this to a question for the live times of a journey that is open (`now`: ms). */
export async function hearer() {
  const { show } = await loadMod('engine-journey.ts', SRC_URL);
  return (
    conn: object | null,
    { trips, realtime, said }: { trips: Trip[]; realtime: boolean; said?: JourneySaid },
    now: number,
  ): void => {
    const answer = refreshed({ trips, realtime, said: said ? [said] : [] }),
      [news] = Timeline.hear(rulesNow()!, { journeys: [(conn as Conn).words!], answer, now: now / 1000 });
    show(conn, news!.shown);
  };
}
/** The engine's answer for live times, as the page hands it on; and its question, read. */
export const refreshed = (r: MessageInitShape<typeof RefreshResponseSchema>) => base64(RefreshResponseSchema, r),
  refreshAsked = (question: string) => fromBinary(RefreshRequestSchema, Buffer.from(question, 'base64'));
/** A ride of a journey, as the page has it. */
export interface RideNow {
  type: string;
  first: number;
  legs: RideLeg[];
  from: StopCall;
  to: StopCall;
  stops: StopCall[];
  live: { trip?: Trip; at: number; fails: number }[];
}
/** What the engine answers of the trip of a ride now: its calls as they were heard last, changed. */
export function heardNow(s: RideNow, change: (calls: StopCall[]) => void = nothing, liveInfo?: Partial<LiveInfo>) {
  const { tripId, serviceDate, line, from, intermediate, to } = s.legs[0],
    calls = (s.live[0].trip?.calls ?? [from!, ...intermediate, to!]).map((c) => clone(StopCallSchema, c));
  change(calls);
  return {
    trips: [create(TripSchema, { tripId, serviceDate, line, calls, liveInfo: liveInfo as LiveInfo })],
    realtime: true,
  };
}
export type MockSpec = readonly [string, Record<string, unknown>, (URL | 'pkg')?];
export async function withMocks(specs: readonly MockSpec[], fn: () => Promise<void>) {
  const handles = specs.map(([file, exp, base]) =>
    base === 'pkg' ? fakePkg(file, exp) : fakeModule(file, exp, base ?? APP_URL),
  );
  try {
    await fn();
  } finally {
    for (const h of handles) h.restore();
  }
}

export interface Deferred<T> {
  p: Promise<T>;
  res: (answer: T) => void;
  rej: (e: Error) => void;
}
export function defer<T>(): Deferred<T> {
  let res!: (answer: T) => void, rej!: (e: Error) => void;
  const p = new Promise<T>((r, j) => ([res, rej] = [r, j]));
  return { p, res, rej };
}
export const settle = (ticks = 2) =>
  new Promise<void>((r) => {
    const step = (n: number) => (n <= 0 ? r() : setTimeout(() => step(n - 1), 0));
    step(ticks);
  });
export const tick = (ms = 0) => new Promise<void>((r) => setTimeout(r, ms));
export function withGlobals<T>(patch: Record<string, unknown>, fn: () => T): T {
  const g = globalThis as Record<string, unknown>;
  const saved = Object.keys(patch).map((k) => [k, k in g, g[k]] as const);
  Object.assign(g, patch);
  const restore = () => {
    for (const [k, had, v] of saved) {
      if (had) g[k] = v;
      else delete g[k];
    }
  };
  try {
    const out = fn();
    if (out && typeof (out as unknown as PromiseLike<unknown>).then === 'function') {
      return (out as unknown as Promise<unknown>).finally(restore) as T;
    }
    restore();
    return out;
  } catch (e) {
    restore();
    throw e;
  }
}
export function fakeClassList(set = new Set<string>()) {
  return {
    set,
    contains: (c: string) => set.has(c),
    add: (...cs: string[]) => cs.forEach((c) => set.add(c)),
    remove: (...cs: string[]) => cs.forEach((c) => set.delete(c)),
    toggle: (c: string, on?: boolean) => ((on ?? !set.has(c)) ? (set.add(c), true) : (set.delete(c), false)),
  };
}
export interface FakeEl {
  children: unknown[];
  style: Record<string, unknown>;
  className: string;
  textContent: string;
  classList: ReturnType<typeof fakeClassList>;
  attrs: Map<string, string>;
  append(...x: unknown[]): void;
  appendChild(x: unknown): void;
  setAttribute(k: string, v: string): void;
  getAttribute(k: string): string | undefined;
  addEventListener: typeof nothing;
  querySelector(): FakeEl;
  remove: typeof nothing;
}
export function fakeEl(extra: Record<string, unknown> = {}): FakeEl {
  const attrs = new Map<string, string>();
  const e: FakeEl = {
    children: [],
    style: {},
    className: '',
    textContent: '',
    classList: fakeClassList(),
    attrs,
    append: (...x) => {
      e.children.push(...x);
    },
    appendChild: (x) => {
      e.children.push(x);
    },
    setAttribute: (k, v) => {
      attrs.set(k, v);
    },
    getAttribute: (k) => attrs.get(k),
    addEventListener: nothing,
    querySelector: () => fakeEl(),
    remove: nothing,
    ...extra,
  };
  return e;
}
export const anyProxy = (): unknown => {
  const p: unknown = new Proxy(function () {}, {
    get: (_t, k) => (k === 'then' ? undefined : k === Symbol.toPrimitive ? () => 0 : p),
    apply: () => p,
    construct: () => p as object,
  });
  return p;
};
export const stubExports = (names: string[], extra: Record<string, unknown> = {}, fill = anyProxy()) => ({
  ...Object.fromEntries(names.map((n) => [n, fill])),
  ...extra,
});

// ---- Storage & station model stubs ----
export interface MemStorage {
  readonly map: Map<string, string>;
  readonly length: number;
  getItem(k: string): string | null;
  setItem(k: string, v: string): void;
  removeItem(k: string): void;
  clear(): void;
  key(i: number): string | null;
}
export function memStorage(init?: Record<string, string>): MemStorage {
  const map = new Map<string, string>(init ? Object.entries(init) : []);
  return {
    map,
    get length() {
      return map.size;
    },
    getItem: (k) => (map.has(k) ? map.get(k)! : null),
    setItem: (k, v) => {
      map.set(k, String(v));
    },
    removeItem: (k) => {
      map.delete(k);
    },
    clear: () => {
      map.clear();
    },
    key: (i) => [...map.keys()][i] ?? null,
  };
}

const loadedFiles = new Set<string>();
export function loadStation(file: string, key = file.replace(/\.js$/, '')): StationModel {
  const g = globalThis as unknown as {
    window?: typeof globalThis;
    STATION3D?: Record<string, StationModel>;
    STATION3D_SOLID?: Record<string, StationSolid>;
  };
  if (!g.window) g.window = globalThis;
  if (!loadedFiles.has(file)) {
    vm.runInThisContext(fs.readFileSync(path.join(ROOT, 'data/stations3d', file), 'utf8'), { filename: file });
    loadedFiles.add(file);
    // (as the app has it: read by the shared rules, once they are there)
    const rules = rulesNow(),
      kind = file.endsWith('.solid.js') ? 'solid' : 'model',
      all = (kind === 'solid' ? g.STATION3D_SOLID : g.STATION3D) as Record<string, StationModel & StationSolid>;
    if (rules) all[key] = stationFile(rules, JSON.stringify(all[key]), key, kind) as StationModel & StationSolid;
  }
  return g.STATION3D![key];
}

// ---- Kante protobuf fixtures ----
export const C = coord;
export const way = (
  p: string | undefined,
  o: { span?: [number, number]; motion?: MessageInitShape<typeof MotionSchema> } = {},
) => create(HopWaySchema, { path: p, span: o.span && { start: o.span[0], end: o.span[1] }, motion: o.motion });
export const onward = (o: MessageInitShape<typeof OnwardSchema>) => create(OnwardSchema, o);
export const motion = (accel: number, brake: number, cruise: number, lenM: number) =>
  create(MotionSchema, { accel, brake, cruise, lenM });

export const east = (p: LngLat, m: number): LngLat => [
  Math.round((p[0] + m / (111320 * Math.cos((p[1] * Math.PI) / 180))) * 1e7) / 1e7,
  p[1],
];

export interface FakeWalkStep {
  kind: string;
  text: string;
  distM: number;
  durS: number;
  from: number;
  to: number;
  level?: number;
  toLevel?: number;
}
export interface FakeEngineWalk {
  kind?: string;
  durationS: number;
  distanceM?: number;
  approximate: boolean;
  geometry: LngLat[];
  levels?: (number | null)[];
  steps: FakeWalkStep[];
  door?: { lat: number; lon: number; kind: string; addr?: string };
  covered?: { kind: string; from: number; to: number }[];
  approxStart?: number;
  approxEnd?: number;
  officialMinS?: number;
  climbM?: number;
  noStepFreeDoor?: boolean;
  lifts?: number;
}
type PointInit = MessageInitShape<typeof WalkPointSchema>;
const enumOf = <E extends Record<string, string | number>>(e: E, w: string) =>
  e[w.toUpperCase().replace(/-/g, '_') as keyof E] as E[keyof E];

export const pbWalk = (
  f: FakeEngineWalk,
  ends: { from?: PointInit; to?: PointInit; dep?: number; arr?: number } = {},
): Walk =>
  create(WalkSchema, {
    ...ends,
    kind: enumOf(WalkKind, f.kind || 'direct'),
    durationS: f.durationS,
    distanceM: f.distanceM ?? 0,
    approximate: f.approximate,
    geometry: pathOf(f.geometry),
    levels: (f.levels || f.geometry.map(() => null)).map((l) => (l == null ? {} : { level: l })),
    steps: f.steps.map((x) => ({ ...x, kind: enumOf(WalkStepKind, x.kind) })),
    door: f.door && {
      pos: coord([f.door.lon, f.door.lat]),
      kind: enumOf(DoorKind, f.door.kind === 'addr' ? 'address' : f.door.kind),
      addr: f.door.addr,
    },
    covered: (f.covered || []).map((c) => ({ ...c, kind: enumOf(CoverKind, c.kind) })),
    approxStart: f.approxStart,
    approxEnd: f.approxEnd,
    officialMinS: f.officialMinS,
    climbM: f.climbM,
    noStepFreeDoor: f.noStepFreeDoor,
    lifts: f.lifts,
  });
interface Asked {
  via?: unknown;
  choose?: {
    shown?: { offers: { id: string; dep: number }[]; best?: string; wanted?: string };
    wanted?: { rides: string };
  };
}
interface Answered {
  journeys: { id: string; dep: number; arr: number; legs: Leg[] }[];
  walkOnly?: { id: string };
  choice?: unknown;
}
const ridesIn = (j: { legs: Leg[] }) =>
  j.legs
    .flatMap(({ kind: { case: is, value: v } }) =>
      is === 'ride'
        ? [
            `${v.from?.quay?.stationId}|${v.from?.aimedDep}|${v.to?.quay?.stationId}|${(v.line?.name || '').replace(/\s/g, '')}`,
          ]
        : [],
    )
    .join(' ');
/** `answer` with a choice, as every answer of the engine to `ask` has one: all its journeys by departure (and those shown before), the first one there
 *  as the best. */
export function chosen<T extends object | null>(answer: T, ask: Asked = {}): T {
  const a = answer as unknown as Answered | null;
  if (!a || a.choice) return answer;
  const { shown, wanted: want } = ask.choose ?? {},
    quickest = a.journeys.reduce<Answered['journeys'][0] | null>((x, y) => (x && x.arr <= y.arr ? x : y), null),
    wanted = shown?.wanted ?? (want && a.journeys.find((j) => ridesIn(j) === want.rides)?.id),
    offers = [...(shown?.offers ?? []), ...a.journeys.map(({ id, dep }) => ({ id, dep }))].sort(
      (x, y) => x.dep - y.dep,
    );
  return { ...answer, choice: { offers, best: wanted ?? shown?.best ?? quickest?.id ?? a.walkOnly?.id, wanted } };
}
export const quayAt = (id: string, pos: LngLat, label: string, level = 0, station = 'st:8507000'): Quay =>
  create(QuaySchema, {
    id,
    sloid: id,
    stationId: station,
    stationName: station === 'st:8507000' ? 'Bern' : 'Zürich HB',
    label,
    noun: QuayNoun.EDGE,
    pos: coord(pos),
    precision: QuayPrecision.EDGE,
    level,
    modes: [Mode.RAIL],
  });
export const callAt = (seq: number, quay: Quay, arr?: number, dep?: number): StopCall =>
  create(StopCallSchema, { seq, quay, arr, dep });
export const rideLeg = (tripId: string, from: StopCall, to: StopCall, line = 'IC1'): Leg =>
  create(LegSchema, {
    kind: {
      case: 'ride',
      value: create(RideLegSchema, {
        tripId,
        serviceDate: '2026-11-23',
        from,
        to,
        line: { name: line, category: 'IC', mode: Mode.RAIL, operator: 'SBB' },
        headsign: 'Zürich HB',
        intermediate: [],
        geometry: '',
        live: LiveState.TIMETABLE,
      }),
    },
  });
export const walkLeg = (
  kind: string,
  from: PointInit,
  to: PointInit,
  dep: number,
  durationS: number,
  more: Partial<FakeEngineWalk> = {},
): Leg => {
  const geometry: LngLat[] = [ll(from.pos as Coord), ll(to.pos as Coord)];
  return create(LegSchema, {
    kind: {
      case: 'walk',
      value: pbWalk(
        {
          kind,
          durationS,
          distanceM: Math.round(durationS * 1.3),
          approximate: false,
          geometry,
          levels: [null, null],
          steps: [{ kind: 'walk', text: 'walk', distM: 10, durS: 8, from: 0, to: 1 }],
          ...more,
        },
        { from, to, dep, arr: dep + durationS },
      ),
    },
  });
};

// ---- Accessible-name computation for translation-protection tests (ported from a11y-name.mts) ----
export interface ANode {
  nodeType: number;
  textContent: string | null;
  childNodes?: ANode[];
  tagName?: string;
  hidden?: boolean;
  getAttribute?(name: string): string | null;
  matches?(sel: string): boolean;
}
/** A source file as one line, the same however it is broken into lines: for a test that looks for a piece of code. */
export const flat = (src: string) =>
  src
    .replace(/\s+/g, ' ')
    .replace(/([([]) /g, '$1')
    .replace(/,? ([)\]])/g, '$1')
    .replace(/, }/g, ' }');
let namesSelCache: string | null = null;
const namesSel = () =>
  (namesSelCache ??= /^const NAMES =\s+((?:'[^']*'(?:\s*\+\s*)?)+);/m
    .exec(fs.readFileSync(new URL('../src/translate.ts', import.meta.url), 'utf8'))![1]
    .split(/'\s*\+\s*'/)
    .join('')
    .replace(/'/g, ''));
const isANodeEl = (n: ANode): n is ANode & { childNodes: ANode[]; getAttribute(name: string): string | null } =>
  n.nodeType === 1;
const tidyAcc = (s: string) => s.replace(/\s+/g, ' ').trim();
function aNodeById(root: ANode, id: string): ANode | null {
  if (isANodeEl(root) && root.getAttribute('id') === id) return root;
  for (const c of (isANodeEl(root) && root.childNodes) || []) {
    const f = aNodeById(c, id);
    if (f) return f;
  }
  return null;
}
function accContent(n: ANode, ref: boolean, kept: string[]): string {
  if (!isANodeEl(n)) return n.textContent ?? '';
  if (n.getAttribute('aria-hidden') === 'true' || (!ref && (n.hidden || n.getAttribute('hidden') != null))) return '';
  const label = n.getAttribute('aria-label');
  if (label) return label;
  if (n.tagName === 'svg') return '';
  const text = n.childNodes.map((c) => accContent(c, ref, kept)).join('');
  if (n.getAttribute('translate') === 'no') kept.push(text);
  else if (n.matches?.(namesSel()))
    kept.push(
      n.childNodes
        .filter((c) => c.nodeType === 3)
        .map((c) => c.textContent)
        .join(''),
    );
  return text;
}
export function accessible(el: ANode, root: ANode): { name: string; kept: string[] } {
  const kept: string[] = [];
  if (!isANodeEl(el)) return { name: tidyAcc(el.textContent ?? ''), kept };
  const ids = el.getAttribute('aria-labelledby');
  if (ids) {
    const name = ids
      .split(/\s+/)
      .map((id) => ((t) => (t ? accContent(t, true, kept) : ''))(aNodeById(root, id)))
      .join(' ');
    return { name: tidyAcc(name), kept: kept.map(tidyAcc) };
  }
  const label = el.getAttribute('aria-label');
  if (label) return { name: tidyAcc(label), kept };
  if (el.tagName === 'img') return { name: tidyAcc(el.getAttribute('alt') ?? ''), kept };
  return { name: tidyAcc(el.childNodes.map((c) => accContent(c, false, kept)).join('')), kept: kept.map(tidyAcc) };
}
export function namesKept(el: ANode, root: ANode, name: string): { ok: boolean; said: string } {
  const a = accessible(el, root);
  return { ok: a.name.includes(name) && a.kept.some((k) => k.includes(name)), said: a.name };
}

/** A tile of the map's `transportation` lines, as the server has it: places in 1/4096 of the tile, from its north-west. */
export function lineTile(lines: { class: string; brunnel?: string; oneway?: number; pts: [number, number][] }[]) {
  const num = (v: number, out: number[] = []): number[] =>
      v >= 0x80 ? (out.push((v & 0x7f) | 0x80), num(Math.floor(v / 128), out)) : (out.push(v), out),
    zigzag = (n: number) => (n << 1) ^ (n >> 31),
    part = (field: number, body: number[]) => [...num((field << 3) | 2), ...num(body.length), ...body],
    int = (field: number, v: number) => [...num(field << 3), ...num(v)],
    text = (s: string) => [...Buffer.from(s)],
    keys = ['class', 'brunnel', 'oneway'],
    values: (string | number)[] = [],
    feature = ({ pts, ...tags }: (typeof lines)[number]) => {
      const refs = keys.flatMap((k, i) => {
          const v = tags[k as keyof typeof tags];
          if (v == null) return [];
          if (!values.includes(v)) values.push(v);
          return [i, values.indexOf(v)];
        }),
        steps = pts.map(([x, y], i) => [x - (pts[i - 1]?.[0] ?? 0), y - (pts[i - 1]?.[1] ?? 0)].map(zigzag)),
        shape = [(1 << 3) | 1, ...steps[0], ((pts.length - 1) << 3) | 2, ...steps.slice(1).flat()];
      const nums = (of: number[]) => of.flatMap((v) => num(v));
      return [...part(2, nums(refs)), ...int(3, 2), ...part(4, nums(shape))];
    },
    features = lines.map(feature),
    layer = [
      ...part(1, text('transportation')),
      ...features.flatMap((f) => part(2, f)),
      ...keys.flatMap((k) => part(3, text(k))),
      ...values.flatMap((v) => part(4, typeof v === 'string' ? part(1, text(v)) : int(4, v))),
      ...int(5, 4096),
    ];
  return new Uint8Array(part(3, layer));
}
