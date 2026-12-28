// What the website shows of an example trip (shared/example-trips), read off the website's own rows and sheet: nothing is worked out here.
// Used by tools/test_example_trips.mts and by tools/example-trips/make.mts. Needs --experimental-test-module-mocks.
import fs from 'node:fs';
import path from 'node:path';
import { fromBinary, toBinary, create } from '@bufbuild/protobuf';
import { PlanRequestSchema, PlanResponseSchema, TripSchema } from '../../src/gen/kante/v1/engine_pb.js';
import type { PlanRequest, PlanResponse, Trip } from '../../src/kante-api.ts';
import { APP_URL, ROOT, SRC_URL, loadMod, nothing } from '../test-util.mts';
import { type FEl, type FNode, setupTranslateDom } from '../test_translate_sweep.mts';
import { installSheetMocks } from '../test_translate_names.mts';

export const FOLDER = path.join(ROOT, 'shared', 'example-trips');
export interface End { name: string; at: [number, number]; id?: string; stayMin?: number }
/** One example, as its example.json has it (shared/example-trips/README.md). */
export interface Example {
  about: string; now: string; from: End; to: End; via?: End[]; leave?: string; arrive?: string; settings?: Record<string, number | boolean>;
  engine?: 'old'; live?: object[]; later?: { now: string; live: object[] }; open?: number | 'walk'; shows?: Shown; differs?: Difference[];
}
export interface Difference { app: 'web' | 'ios' | 'android'; at: string; shows: unknown; known: string }
export type Shown = Record<string, unknown>;
export const names = () => fs.readdirSync(FOLDER, { withFileTypes: true }).filter((d) => d.isDirectory()).map((d) => d.name).sort();
export const read = (name: string): Example => JSON.parse(fs.readFileSync(path.join(FOLDER, name, 'example.json'), 'utf8'));
const bytes = (name: string, file: string) => { const f = path.join(FOLDER, name, file); return fs.existsSync(f) ? new Uint8Array(fs.readFileSync(f)) : null; };
/** What the engine says where it plans nothing (code 3: there is no way). */
export interface Refusal { code: number; message: string }
export const refusal = (r: Refusal) => Object.assign(new Error(`engine: ${r.message}`), { code: r.code, reason: 'refused' });
export interface Stored { asked: PlanRequest[]; answers: PlanResponse[]; news: Trip[]; refused?: Refusal }
/** The questions the apps ask for it, the engine's answers, and the trips as the engine has them later. */
export function stored(name: string): Stored {
  const out: Stored = { asked: [], answers: [], news: [] };
  for (let n = 1; ; n++) {
    const q = bytes(name, `question-${n}.bin`), a = bytes(name, `answer-${n}.bin`);
    if (!q) break;
    out.asked.push(fromBinary(PlanRequestSchema, q));
    if (a) out.answers.push(fromBinary(PlanResponseSchema, a));
  }
  for (let n = 1, t; (t = bytes(name, `news-${n}.bin`)); n++) out.news.push(fromBinary(TripSchema, t));
  const no = bytes(name, 'refused.json');
  if (no) out.refused = JSON.parse(Buffer.from(no).toString());
  return out;
}

// ---- The website, without a page ----
const { body, el } = setupTranslateDom();
(globalThis as unknown as { location: object }).location = { href: 'https://app.test/', search: '', hash: '' };
let clock = Date.now();
Date.now = () => clock;
const { DEFAULTS } = await loadMod('settings-store.ts', SRC_URL), prefs: Record<string, unknown> = { ...DEFAULTS };
const UI = await loadMod('line-ui.ts');
const marker = { remove: nothing, setLngLat: nothing, _map: null };
let plan: (q: PlanRequest) => Promise<PlanResponse> = async () => { throw new Error('nothing is asked for'); }, chooses = true;
const layer = { isOpen: () => false, open: nothing, opened: nothing, close: nothing, closed: nothing };
const { journeyEl } = installSheetMocks(body, el, {
  'map.ts': { map: { getZoom: () => 16, isZooming: () => false, on: nothing }, dropPadding: nothing, CH_BOUNDS: [[5.9, 45.8], [10.5, 47.9]], LAST_LOCATION_KEY: { set: nothing } },
  'search.ts': { destMarker: { ...marker, getLngLat: () => ({ toArray: () => [0, 0] }) }, startMarker: marker, inputs: { from: {} }, wrap: null },
  'trip-ends.ts': { blurSearch: nothing, setField: nothing, setFollowing: nothing, setPlanOpen: nothing, setVia: nothing, dropVia: nothing, closeTimeSheet: nothing,
    updateWhenChip: nothing, openVia: nothing, rememberMode: nothing, topUiBottom: () => 0 },
  'last-way-home.ts': { wayBack: () => null },
  'live-vehicles.ts': { vehShowsTrip: () => false, vehUpdate: nothing, levelShort: UI.levelShort, platformOf: UI.platformOf, platformWord: UI.platformWord, splitPlatform: UI.splitPlatform,
    cap: UI.cap, compassWord: UI.compassWord },
  'platforms.ts': { PLATFORMS: new Map(), platformKey: () => '' },
  'pill.ts': { candidateOf: () => null, fitJourney: nothing, fitStep: nothing, goToStep: nothing, keepShown: nothing, leaveFromHere: nothing, nearTrips: async () => null, renderBar: nothing,
    renderJourney: nothing, retryJourney: nothing, startJourney: nothing, tripKey: () => '', updatePillTimes: nothing, updateProgress: nothing },
  'ride-detect.ts': { RIDE_DETECT: { rank: () => ({ ranked: [], pace: 'still' }), recentFixes: () => [], headingOf: () => null, snapshot: () => null } },
  '../layers.ts': { LAYERS: { kind: () => layer, top: () => '', onChange: () => nothing } },
  '../toast.ts': { showToast: nothing, hideToast: nothing, appSettingsAction: () => null },
  '../engine.ts': { KANTE: { base: 'https://engine.test', available: () => true, ok: () => true, uicOf: () => null, walk: () => new Promise(nothing),
    has: (f: string) => f !== 'choose' || chooses, failure: (e: { reason?: string }) => e.reason ?? 'down', plan: (q: object) => plan(create(PlanRequestSchema, q)) } },
  '../settings.ts': { SETTINGS: { prefs: () => prefs, transportations: () => [], journey: () => ({}) } },
  '../station3d.ts': { Station3D: { loadData: () => Promise.resolve({}), preload: nothing, setUser: nothing }, indoor: { nav: null }, stationRouter: () => ({ route: () => null, toLngLat: nothing }) },
  '../shell/trip.ts': { openJourney: nothing },
});
type Ride = { type: string; legs: { tripId: string; serviceDate: string }[]; live: object[] };
type Conn = { id: string; t0: number; parts: Ride[]; viaLeftOut?: boolean };
type Options = { list: Conn[]; walk: Conn | null; best: Conn };
const J = (await loadMod('engine-journey.ts', SRC_URL)).KanteJourney as { plans(from: LngLat, dest: object, query: object | null, want: undefined, via: object | null): Promise<Options | null>;
  applyTrip(ride: Ride, n: number, trip: Trip): void };
const { fromSwiss, swissParts } = await import('../../src/swiss-time.ts');
const S: { journey: Record<string, unknown>; tracking: { track: object | null; geoVersion: number } } = await loadMod('state.ts');
const JS: { buildSteps(c: Conn, title: string): object[]; applyLiveTimes(steps: object[]): void; dayLabel(ms: number): string } = await loadMod('journey-steps.ts');
const NOTES: { isOff?: unknown; hearTrip?: unknown } = await loadMod('journey-notes.ts');
const SC: { renderSheet(): void; openStops?: Set<string> } = await loadMod('sheet-content.ts');
const ROW: { connectionRow(c: Conn, now: number): FEl } = await loadMod('shell/search-row.ts', SRC_URL);
void APP_URL, NOTES;

export const seconds = (t: string) => Math.floor(fromSwiss(t.slice(0, 10), t.slice(11)) / 1000);
const lngLat = (e: End): LngLat => [e.at[1], e.at[0]];
const viaOf = (vias: End[] | undefined) => (vias ?? []).reduceRight<object | null>((next, v) =>
  ({ title: v.name, lngLat: lngLat(v), kanteId: v.id, stayS: (v.stayMin ?? 0) * 60, ...(next && { next }) }), null);
/** Asks as the website does, and gives what it was given: `answer` stands for the engine. */
export async function plans(x: Example, answer: (q: PlanRequest) => Promise<PlanResponse>): Promise<Options | null> {
  clock = seconds(x.now) * 1000;
  chooses = x.engine !== 'old';
  Object.keys(prefs).forEach((k) => delete prefs[k]);
  Object.assign(prefs, DEFAULTS, x.settings);
  if (prefs.stepFree) Object.assign(prefs, { fewerStairs: true, noEscalators: true }); // (src/settings.ts: effective)
  plan = answer;
  const t = x.arrive ?? x.leave;
  return J.plans(lngLat(x.from), { lngLat: lngLat(x.to), kanteId: x.to.id, title: x.to.name },
    t ? { mode: x.arrive ? 'arr' : 'dep', date: t.slice(0, 10), time: t.slice(11) } : null, undefined, viaOf(x.via));
}

// ---- Reading it ----
const isEl = (n: FNode): n is FEl => n.nodeType === 1;
/** What is seen of it: without the words only for screen readers. */
const seen = (n: FNode | null | undefined): string => (!n ? '' : isEl(n) ? (n.classList.contains('sr-only') ? '' : n.childNodes.map(seen).join('')) : n.textContent).replace(/\s+/g, ' ');
const text = (n: FNode | null | undefined) => seen(n).trim();
const spaced = (e: FEl | null | undefined) => (e ? e.childNodes.map(text).filter(Boolean).join(' ') : '');
const some = <T extends Record<string, unknown>>(o: T) => Object.fromEntries(Object.entries(o).filter(([, v]) => v != null && v !== '' && v !== false && !(Array.isArray(v) && !v.length)));
const late = (e: FEl | null | undefined) => { const m = /^([+−])(\d+) min$/.exec(text(e?.querySelector('.delay'))); return m ? (m[1] === '+' ? 1 : -1) * Number(m[2]) : undefined; };
const plat = (e: FEl | null | undefined) => { const p = e?.querySelector('.plat'), said = p?.querySelector('.sr-only')?.textContent, m = /^(.*?)(?:, changed from (.*))?$/.exec(said ?? ''); return p ? { platform: m![1], was: m![2] } : {}; };
const chain = (e: FEl) => e.querySelectorAll('.badge,.chain-walk,.chain-via').map((c) => (c.classList.contains('chain-walk') ? `walk ${text(c)}${c.classList.contains('over') ? ' (too long)' : ''}`
  : c.classList.contains('chain-via') ? `via ${c.childNodes.at(-1)!.textContent}` : text(c)));

function rowOf(c: Conn, day: string | null) {
  const r = ROW.connectionRow(c, clock), times = text(r.querySelector('.jt-times')).split(' – '), words = r.querySelector('.jt-words'), [changes, board] = [text(words?.children[0]), text(words?.children[1])];
  const flags = r.querySelectorAll('.jt-flag');
  return some({ day, says: text(r.querySelector('.jt-state')), leaves: times[0], arrives: times[1], lasts: text(r.querySelector('.jt-dur')), changes, chain: chain(r),
    boards: board.replace(/^Board /, ''), ...plat(r.querySelector('.jt-way')), late: late(r.querySelector('.jt-more')),
    trouble: text(flags.find((f) => /No longer/.test(text(f)))), flag: text(flags.find((f) => / connection$/.test(text(f)))), alert: text(r.querySelector('.jt-note')) });
}
const notesOf = (e: FEl) => e.querySelectorAll('.quiet-line').filter((q) => !q.closest('.ride-sum')).map(spaced);
const spareOf = (e: FEl) => { const s = e.querySelector('.spare'); return s ? text(s) : ''; };
function walkStep(li: FEl) {
  if (li.classList.contains('same')) return some({ change: text(li.querySelector('strong')), spare: spareOf(li) });
  const head = text(li.querySelector('.walk-sum strong')), isChange = head.startsWith('Change to '), line = li.querySelector('.walk-meta');
  const tags = line?.querySelectorAll('.tag').map(text) ?? [], meta = (line?.childNodes ?? []).filter((n) => !isEl(n) || !n.classList.contains('tag')).map(seen).join('').trim().split(' · ').filter(Boolean);
  const easy = meta.find((m) => /to spare/.test(m)), far = meta.find((m) => /^[\d.]+ k?m$/.test(m));
  return some({ [isChange ? 'change' : 'walk']: `to ${head.replace(/^(Change|Walk) to /, '')}`, lasts: text(li.querySelector('.tl-time')), far,
    way: [...meta.filter((m) => m !== easy && m !== far).flatMap((m) => m.split(', ')), ...tags], spare: easy ?? spareOf(li), notes: notesOf(li) });
}
function ladderStep(li: FEl) {
  return some({ change: `to ${text(li.querySelector('.lad-head .badge'))}`, at: li.querySelectorAll('.lad-row').filter((r) => r.querySelector('.lad-spare') || r.classList.contains('no'))
    .map((r) => [text(r.querySelector('.tl-time')), text(r.querySelector('.lad-name') ?? r.querySelector('.lad-only')), text(r.querySelector('.lad-meta'))].join(' · ').replace('Planned ', '')),
  spare: spareOf(li), notes: notesOf(li) });
}
function rideStep(li: FEl) {
  const row = (c: string) => li.querySelector('.' + c), stop = (r: FEl | null) => r && some({ time: text(r.querySelector('.tl-time b') ?? r.querySelector('.tl-time')), late: late(r.querySelector('.tl-time')), stop: text(r.querySelector('.tl-name strong')), ...plat(r) });
  const trouble = li.querySelector('.tl-main > .spare.missed');
  return some({ ride: text(li.querySelector('.ride-line .badge')), to: text(li.querySelector('.ride-line .ride-head')), board: stop(row('board')), stops: text(li.querySelector('.ride-sum')?.children[0]), leave: stop(row('alight')),
    trouble: text(trouble), timetableOnly: !!li.querySelector('.live-tag') || undefined,
    turns: li.querySelectorAll('.turn').map((t) => `${text(t.querySelector('.tl-time b'))} ${text(t.querySelector('.stay-at'))}`.trim()).filter(Boolean), notes: notesOf(li) });
}
const placeStep = (li: FEl) => some({ place: text(li.querySelector('.tl-name strong')), time: text(li.querySelector('.tl-time')), note: text(li.querySelector('.tl-name small')) });
function opened(x: Example, c: Conn, options: Options) {
  const steps = JS.buildSteps(c, x.to.name);
  JS.applyLiveTimes(steps);
  Object.assign(S.journey, { conn: c, steps, step: 0, overview: true, list: false, from: x.from.name, dest: { title: x.to.name, lngLat: lngLat(x.to), kanteId: x.to.id }, via: viaOf(x.via), options });
  S.tracking.track = null;
  S.tracking.geoVersion++;
  SC.renderSheet();
  const times = journeyEl.querySelector('.jhead-times'), act = journeyEl.querySelector('.jhead-act'), [leaves, arrives] = text(times?.children[0]).split(' – '), [lasts, ...changes] = text(times?.children[1]).split(' · ');
  return some({ leaves, arrives, lasts, changes: changes.join(' · '), says: act ? spaced(act.children[0]) : '', platform: plat(act).platform, alerts: journeyEl.querySelectorAll('.notice').map(text),
    steps: journeyEl.querySelector('.tl')!.children.map((li) => (li.classList.contains('tl-place') ? placeStep(li) : li.classList.contains('tl-ladder') ? ladderStep(li) : li.classList.contains('tl-ride') ? rideStep(li) : walkStep(li))) });
}
/** What the website shows of it: the list, what is offered first, and that trip opened. */
export async function shown(x: Example, s: Stored): Promise<Shown> {
  const same = (a: PlanRequest, b: PlanRequest) => Buffer.from(toBinary(PlanRequestSchema, a)).equals(Buffer.from(toBinary(PlanRequestSchema, b)));
  const o = await plans(x, async (q) => {
    const n = s.asked.findIndex((a) => same(a, q));
    if (n < 0) throw new Error(`the website asks the engine something else than what is stored: ${JSON.stringify(q, (_, v) => (typeof v === 'bigint' ? String(v) : v))}`);
    if (s.refused) throw refusal(s.refused);
    return structuredClone(s.answers[n]);
  });
  if (!o) return { trips: 'none' };
  if (x.later) {
    clock = seconds(x.later.now) * 1000;
    for (const c of [...o.list, ...(o.walk ? [o.walk] : [])]) for (const r of c.parts) if (r.type === 'ride') r.legs.forEach((leg, n) => {
      const t = s.news.find((k) => k.tripId === leg.tripId && k.serviceDate === leg.serviceDate);
      if (t) (Object.assign(r.live[n], { trip: t, at: clock, fails: 0 }), J.applyTrip(r, n, t)); // (as src/app/live-engine.ts does with an answer)
    });
  }
  Object.assign(S.journey, { conn: null, steps: [], list: true, options: o, dest: { title: x.to.name, lngLat: lngLat(x.to), kanteId: x.to.id }, from: x.from.name, via: viaOf(x.via) });
  let last = 'Today';
  const trips = o.list.map((c) => { const day = JS.dayLabel(c.t0), own = day === last ? null : day; last = day; return rowOf(c, own); });
  const which = x.open ?? (o.best === o.walk ? 'walk' : o.list.indexOf(o.best) + 1), c = which === 'walk' ? o.walk : o.list[(which as number) - 1];
  if (!c) throw new Error(`there is no trip ${which} to open`);
  return { trips, ...(o.walk && { onFoot: true }), first: o.best === o.walk ? 'on foot' : o.list.indexOf(o.best) + 1, opened: { trip: which, ...opened(x, c, o) } };
}
/** What one app shows otherwise in every example: `shows` null, it leaves it out; "*", something of its own, whatever it is; else its words for the other
 *  apps' (null: left out of a list). */
export interface Always { app: Difference['app']; at: string; shows: null | '*' | Record<string, string | null> }
/** The differences between the apps that are known: which, and which app is right. */
export const knownOnes = (): Record<string, { what: string; right: string; always?: Always[] }> => JSON.parse(fs.readFileSync(path.join(FOLDER, 'known-differences.json'), 'utf8'));
/** Puts what `change` makes of what is there (null: nothing) wherever `keys` lead, "*" for all of a list. */
function put(o: Shown | unknown[] | undefined, [key, ...rest]: string[], change: (was: unknown) => unknown): void {
  if (!o || typeof o !== 'object') return;
  const at = o as Shown;
  for (const k of key === '*' ? Object.keys(o) : [key]) {
    if (rest.length) { put(at[k] as Shown, rest, change); continue; }
    const now = change(at[k]);
    if (now != null) at[k] = now; else delete at[k];
  }
  if (Array.isArray(o) && key === '*' && !rest.length) o.splice(0, o.length, ...o.filter((v) => v !== undefined));
}
/** Each rule as `known()` counts it in `used`: the test says which are out of date. */
export const rulesOf = (app: Difference['app']) => Object.entries(knownOnes()).flatMap(([id, one]) => (one.always ?? []).filter((r) => r.app === app && r.shows !== '*')
  .flatMap((r) => (r.shows === null ? [`${id} ${r.at}`] : Object.keys(r.shows).map((w) => `${id} ${r.at} ${w}`))));
function always(shows: Shown, app: Difference['app'], used?: Set<string>): void {
  for (const [id, one] of Object.entries(knownOnes())) for (const r of one.always ?? []) if (r.app === app) put(shows, r.at.split('.'), (was) => {
    if (r.shows === '*') return '*';
    if (was === undefined) return undefined;
    if (r.shows === null) { used?.add(`${id} ${r.at}`); return null; }
    if (!(was as string in r.shows)) return was;
    used?.add(`${id} ${r.at} ${was}`);
    return r.shows[was as string];
  });
}
/** What `app` is known to show of it: "shows" with that app's own "differs" put in. Throws where one of them says nothing (any more). */
export function known(x: Example, app: Difference['app'], used?: Set<string>): Shown {
  const out = structuredClone(x.shows ?? {}), done = new Set<string>();
  always(out, app, used);
  for (const d of x.differs ?? []) {
    if (!['web', 'ios', 'android'].includes(d.app)) throw new Error(`"differs" names an app that does not exist: ${d.app}`);
    if (!knownOnes()[d.known]) throw new Error(`"differs" at ${d.at} (${d.app}): ${d.known} is not in known-differences.json`);
    if (done.has(`${d.app} ${d.at}`)) throw new Error(`"differs" has ${d.at} (${d.app}) twice`);
    done.add(`${d.app} ${d.at}`);
    if (d.app !== app) continue;
    const keys = d.at.split('.'), last = keys.pop()!, there = keys.reduce<Shown | undefined>((o, k) => o?.[k] as Shown | undefined, out);
    if (!there || typeof there !== 'object') throw new Error(`"differs" at ${d.at} (${d.app}): there is no such thing in "shows"`);
    if (JSON.stringify(there[last] ?? null) === JSON.stringify(d.shows)) throw new Error(`"differs" at ${d.at} (${d.app}) is the same as "shows"`);
    if (d.shows === null && Array.isArray(there)) throw new Error(`"differs" at ${d.at} (${d.app}): name the whole list where one of it is missing`);
    if (d.shows === null) delete there[last]; else there[last] = d.shows;
  }
  return out;
}
/** Of `time`, for a file: "2027-01-12 07:55". */
export const written = (ms: number) => ((p) => `${p.date} ${p.time}`)(swissParts(ms));
/** Where two plain things differ: "trips.0.late: 3 | nothing". */
export function differences(a: unknown, b: unknown, where = ''): string[] {
  if (a === '*') return []; // (something of its own: known-differences.json)
  const show = (v: unknown) => (v === undefined || v === null ? 'nothing' : ((s) => (s.length > 100 ? `${s.slice(0, 100)}…` : s))(JSON.stringify(v)));
  if (a && b && typeof a === 'object' && typeof b === 'object' && Array.isArray(a) === Array.isArray(b))
    return [...new Set([...Object.keys(a), ...Object.keys(b)])].flatMap((k) => differences((a as Shown)[k], (b as Shown)[k], `${where}.${k}`));
  return JSON.stringify(a) === JSON.stringify(b) ? [] : [`${where}: ${show(a)} | ${show(b)}`];
}
