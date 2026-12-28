// What the website shows of an example trip (shared/example-trips), read off the website's own rows and sheet: nothing is worked out here.
// Used by apps/web/tests/test_example_trips.mts and by tools/example-trips/make.mts. Needs --experimental-test-module-mocks.
import fs from 'node:fs';
import path from 'node:path';
import { fromBinary, toBinary, create, type MessageInitShape } from '@bufbuild/protobuf';
import {
  PlanRequestSchema,
  PlanResponseSchema,
  type HeldJourneySchema,
  RefreshResponseSchema,
  TripSchema,
} from '../../apps/web/src/gen/kante/v1/engine_pb.js';
import type { PlanRequest, PlanResponse, RefreshResponse, Trip } from '../../apps/web/src/kante-api.ts';
import { APP_URL, ROOT, SRC_URL, loadMod, nothing } from '../../apps/web/tests/test-util.mts';
import { type FEl, type FNode, setupTranslateDom } from '../../apps/web/tests/test_translate_sweep.mts';
import { installSheetMocks } from '../../apps/web/tests/test_translate_names.mts';

export const FOLDER = path.join(ROOT, 'shared', 'example-trips');
export interface End {
  name: string;
  at: [number, number];
  id?: string;
  stayMin?: number;
}
/** One example, as its example.json has it (shared/example-trips/README.md). */
export interface Example {
  about: string;
  now: string;
  from: End;
  to: End;
  via?: End[];
  leave?: string;
  arrive?: string;
  settings?: Record<string, number | boolean>;
  engine?: 'old';
  live?: object[];
  later?: { now: string; live: object[] };
  open?: number | 'walk';
  shows?: Shown;
  differs?: Difference[];
  own?: Own;
}
/** What only one app has, by its place: "trips.0.gap": "8 min" (known-differences.json, "*"). */
export type Own = Partial<Record<Difference['app'], Record<string, unknown>>>;
export interface Difference {
  app: 'web' | 'ios' | 'android';
  at: string;
  shows: unknown;
  known: string;
}
export type Shown = Record<string, unknown>;
export const names = () =>
  fs
    .readdirSync(FOLDER, { withFileTypes: true })
    .filter((d) => d.isDirectory())
    .map((d) => d.name)
    .sort();
export const read = (name: string): Example =>
  JSON.parse(fs.readFileSync(path.join(FOLDER, name, 'example.json'), 'utf8'));
const bytes = (name: string, file: string) => {
  const f = path.join(FOLDER, name, file);
  return fs.existsSync(f) ? new Uint8Array(fs.readFileSync(f)) : null;
};
/** What the engine says where it plans nothing (code 3: there is no way). */
export interface Refusal {
  code: number;
  message: string;
}
export const refusal = (r: Refusal) =>
  Object.assign(new Error(`engine: ${r.message}`), { code: r.code, reason: 'refused' });
export interface Stored {
  asked: PlanRequest[];
  answers: PlanResponse[];
  news: Trip[];
  /** All its trips brought up to date with that news (`Refresh`), in the order of the answers. */
  fresh: RefreshResponse[];
  refused?: Refusal;
}
/** The questions the apps ask for it, the engine's answers, and the trips as the engine has them later. */
export function stored(name: string): Stored {
  const out: Stored = { asked: [], answers: [], news: [], fresh: [] };
  for (let n = 1; ; n++) {
    const q = bytes(name, `question-${n}.bin`),
      a = bytes(name, `answer-${n}.bin`);
    if (!q) break;
    out.asked.push(fromBinary(PlanRequestSchema, q));
    if (a) out.answers.push(fromBinary(PlanResponseSchema, a));
  }
  for (let n = 1, t; (t = bytes(name, `news-${n}.bin`)); n++) out.news.push(fromBinary(TripSchema, t));
  const fresh = bytes(name, 'fresh-1.bin');
  if (fresh) out.fresh.push(fromBinary(RefreshResponseSchema, fresh));
  const no = bytes(name, 'refused.json');
  if (no) out.refused = JSON.parse(Buffer.from(no).toString());
  return out;
}

// ---- The website, without a page ----
const { body, el } = setupTranslateDom();
(globalThis as unknown as { location: object }).location = { href: 'https://app.test/', search: '', hash: '' };
let clock = Date.now();
Date.now = () => clock;
const { DEFAULTS } = await loadMod('settings-store.ts', SRC_URL),
  prefs: Record<string, unknown> = { ...DEFAULTS };
const UI = await loadMod('line-ui.ts');
const marker = { remove: nothing, setLngLat: nothing, _map: null };
let plan: (q: PlanRequest) => Promise<PlanResponse> = async () => {
    throw new Error('nothing is asked for');
  },
  chooses = true;
const layer = { isOpen: () => false, open: nothing, opened: nothing, close: nothing, closed: nothing };
const { journeyEl } = installSheetMocks(body, el, {
  'map.ts': {
    map: { getZoom: () => 16, isZooming: () => false, on: nothing },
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
  'live-vehicles.ts': {
    vehShowsTrip: () => false,
    vehUpdate: nothing,
    levelShort: UI.levelShort,
    platformOf: UI.platformOf,
    platformWord: UI.platformWord,
    splitPlatform: UI.splitPlatform,
    cap: UI.cap,
    compassWord: UI.compassWord,
  },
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
      recentFixes: () => [],
      headingOf: () => null,
      snapshot: () => null,
    },
  },
  '../layers.ts': { LAYERS: { kind: () => layer, top: () => '', onChange: () => nothing } },
  '../toast.ts': { showToast: nothing, hideToast: nothing, appSettingsAction: () => null },
  '../engine.ts': {
    KANTE: {
      base: 'https://engine.test',
      available: () => true,
      ok: () => true,
      uicOf: () => null,
      walk: () => new Promise(nothing),
      has: (f: string) => f !== 'choose' || chooses,
      failure: (e: { reason?: string }) => e.reason ?? 'down',
      plan: (q: object) => plan(create(PlanRequestSchema, q)),
    },
  },
  '../settings.ts': { SETTINGS: { prefs: () => prefs, transportations: () => [], journey: () => ({}) } },
  '../station3d.ts': {
    Station3D: { loadData: () => Promise.resolve({}), preload: nothing, setUser: nothing },
    indoor: { nav: null },
    stationRouter: () => ({ route: () => null, toLngLat: nothing }),
  },
  '../shell/trip.ts': { openJourney: nothing },
});
type Ride = { type: string; legs: { tripId: string; serviceDate: string }[]; live: object[] };
type Conn = { id: string; t0: number; parts: Ride[]; viaLeftOut?: boolean };
type Options = { list: Conn[]; walk: Conn | null; best: Conn };
type Api = PlanResponse['journeys'][number];
const SAID = (await loadMod('said.ts', SRC_URL)) as {
    held(j: object): MessageInitShape<typeof HeldJourneySchema>;
    hear(j: object, said: Api['said']): void;
  },
  { journeyOf } = (await loadMod('engine-journey.ts', SRC_URL)) as { journeyOf(j: Api): object };
/** A journey of an answer as the website asks for it again while it is open. */
export const asHeld = (j: Api) => SAID.held(journeyOf(structuredClone(j)));
const J = (await loadMod('engine-journey.ts', SRC_URL)).KanteJourney as {
  plans(from: LngLat, dest: object, query: object | null, want: undefined, via: object | null): Promise<Options | null>;
  applyTrip(ride: Ride, n: number, trip: Trip): void;
  requay(steps: object[], moved: () => void): void;
};
const { fromSwiss, swissParts } = await import('../../apps/web/src/swiss-time.ts');
const S: { journey: Record<string, unknown>; tracking: { track: object | null; geoVersion: number } } =
  await loadMod('state.ts');
const JS: {
  buildSteps(c: Conn, title: string): object[];
  applyLiveTimes(steps: object[]): void;
  dayLabel(ms: number): string;
} = await loadMod('journey-steps.ts');
const NOTES: { isOff?: unknown; hearTrip?: unknown } = await loadMod('journey-notes.ts');
const SC: { renderSheet(): void } = await loadMod('sheet-content.ts');
// (the look everyone has: what of it draws the head, the map and the foot is not needed here)
const { TRIP } = (await loadMod('shell/trip-seam.ts', SRC_URL)) as { TRIP: { look: object | null } };
TRIP.look = {
  head: nothing,
  body: nothing,
  foot: nothing,
  placed: nothing,
  held: nothing,
  heights: (p: object) => p,
  still: () => false,
  leave: () => false,
  goesOn: () => false,
  keeps: () => false,
  scrolls: () => false,
};
const ROW: { connectionRow(c: Conn, now: number): FEl } = await loadMod('shell/search-row.ts', SRC_URL);
void APP_URL, NOTES;

export const seconds = (t: string) => Math.floor(fromSwiss(t.slice(0, 10), t.slice(11)) / 1000);
const lngLat = (e: End): LngLat => [e.at[1], e.at[0]];
const viaOf = (vias: End[] | undefined) =>
  (vias ?? []).reduceRight<object | null>(
    (next, v) => ({
      title: v.name,
      lngLat: lngLat(v),
      kanteId: v.id,
      stayS: (v.stayMin ?? 0) * 60,
      ...(next && { next }),
    }),
    null,
  );
/** Asks as the website does, and gives what it was given: `answer` stands for the engine. */
export async function plans(x: Example, answer: (q: PlanRequest) => Promise<PlanResponse>): Promise<Options | null> {
  clock = seconds(x.now) * 1000;
  chooses = x.engine !== 'old';
  Object.keys(prefs).forEach((k) => delete prefs[k]);
  Object.assign(prefs, DEFAULTS, x.settings);
  if (prefs.stepFree) Object.assign(prefs, { fewerStairs: true, noEscalators: true }); // (apps/web/src/settings.ts: effective)
  plan = answer;
  const t = x.arrive ?? x.leave;
  return J.plans(
    lngLat(x.from),
    { lngLat: lngLat(x.to), kanteId: x.to.id, title: x.to.name },
    t ? { mode: x.arrive ? 'arr' : 'dep', date: t.slice(0, 10), time: t.slice(11) } : null,
    undefined,
    viaOf(x.via),
  );
}

// ---- Reading it ----
const isEl = (n: FNode): n is FEl => n.nodeType === 1;
/** What is seen of it: without the words only for screen readers. */
const seen = (n: FNode | null | undefined): string =>
  (!n
    ? ''
    : isEl(n)
      ? n.classList.contains('sr-only')
        ? ''
        : n.childNodes.map(seen).join('')
      : (was.add(n), n.textContent)
  ).replace(/\s+/g, ' ');
const was = new Set<FNode>();
/** What is on the screen and not compared (README, "What is not compared"): buttons, the cards of where to stand and of other ways, and what is said a second time. */
const ASIDE = [
  'sheet-title',
  'actionbar',
  'trip-extras',
  'follow-cue',
  'tl-cue',
  'stand',
  'boarding-details',
  'leeway',
  'pill-btn',
  'walkcard-cta',
];
/** Fails where there is a text that was not read: a new one is to be read too, or named above. */
function allRead(e: FEl) {
  const left = (n: FNode): string[] =>
      !isEl(n)
        ? was.has(n) || !/[\p{L}\p{N}]/u.test(n.textContent)
          ? []
          : [n.textContent.trim()]
        : n.classList.contains('sr-only') ||
            ASIDE.some((c) => n.classList.contains(c)) ||
            (n.classList.contains('expander') && /^Walking directions/.test(n.textContent))
          ? []
          : n.childNodes.flatMap(left).map((t) => (t.includes(' (in .') ? t : `${t} (in .${n.className})`)),
    news = left(e);
  was.clear();
  if (news.length) throw new Error(`the website shows what nobody reads: ${news.slice(0, 8).join(' / ')}`);
}
const text = (n: FNode | null | undefined) => seen(n).trim();
const spaced = (e: FEl | null | undefined) => (e ? e.childNodes.map(text).filter(Boolean).join(' ') : '');
const some = <T extends Record<string, unknown>>(o: T) =>
  Object.fromEntries(
    Object.entries(o).filter(([, v]) => v != null && v !== '' && v !== false && !(Array.isArray(v) && !v.length)),
  );
const late = (e: FEl | null | undefined) => {
  const m = /^([+−])(\d+) min$/.exec(text(e?.querySelector('.delay')));
  return m ? (m[1] === '+' ? 1 : -1) * Number(m[2]) : undefined;
};
/** As a screen reader says it; what is written must be the same. */
const plat = (e: FEl | null | undefined) => {
  const p = e?.querySelector('.plat'),
    said = p?.querySelector('.sr-only')?.textContent,
    m = /^(.*?)(?:, changed from (.*))?$/.exec(said ?? '');
  if (!p) return {};
  const is = spaced(p),
    short = m![1].replace(/^Platform /, 'Pl. ');
  if (is !== m![1] && is !== short) throw new Error(`a platform is written "${is}" and said "${said}"`);
  return { platform: m![1], was: m![2] };
};
const chain = (e: FEl) =>
  e
    .querySelectorAll('.badge,.chain-walk,.chain-via')
    .map((c) =>
      c.classList.contains('chain-walk')
        ? `walk ${text(c)}${c.classList.contains('over') ? ' (too long)' : ''}`
        : c.classList.contains('chain-via')
          ? `via ${c.childNodes.at(-1)!.textContent}`
          : text(c),
    );

function rowOf(c: Conn, day: string | null) {
  const r = ROW.connectionRow(c, clock),
    times = text(r.querySelector('.jt-times')).split(' – '),
    words = r.querySelector('.jt-words'),
    [changes, board] = [text(words?.children[0]), text(words?.children[1])];
  const flags = r.querySelectorAll('.jt-flag');
  const row = some({
    day,
    says: text(r.querySelector('.jt-state')),
    leaves: times[0],
    arrives: times[1],
    lasts: text(r.querySelector('.jt-dur')),
    changes,
    chain: chain(r),
    boards: board.replace(/^Board /, ''),
    ...plat(r.querySelector('.jt-way')),
    late: late(r.querySelector('.jt-more')),
    trouble: text(flags.find((f) => /No longer/.test(text(f)))),
    flag: text(flags.find((f) => / connection$/.test(text(f)))),
    alert: text(r.querySelector('.jt-note')),
  });
  allRead(r);
  return row;
}
/** The card of the way on foot. */
function cardOf(e: FEl) {
  const [big, sub] = [e.querySelector('.walkcard-big'), text(e.querySelector('.walkcard-sub')).split(' – ')],
    card = some({ leaves: sub[0], arrives: sub[1], lasts: text(big?.children[0]), far: text(big?.children[1]) });
  allRead(e);
  return card;
}
const notesOf = (e: FEl) =>
  e
    .querySelectorAll('.quiet-line')
    .filter((q) => !q.closest('.ride-sum'))
    .map(spaced);
const spareOf = (e: FEl) => {
  const s = e.querySelector('.spare');
  return s ? text(s) : '';
};
function walkStep(li: FEl) {
  if (li.classList.contains('same')) return some({ change: text(li.querySelector('strong')), spare: spareOf(li) });
  const head = text(li.querySelector('.walk-sum strong')),
    isChange = head.startsWith('Change to '),
    line = li.querySelector('.walk-meta');
  const tags = line?.querySelectorAll('.tag').map(text) ?? [],
    meta = (line?.childNodes ?? [])
      .filter((n) => !isEl(n) || !n.classList.contains('tag'))
      .map(seen)
      .join('')
      .trim()
      .split(' · ')
      .filter(Boolean);
  const easy = meta.find((m) => /to spare/.test(m)),
    far = meta.find((m) => /^[\d.]+ k?m$/.test(m));
  return some({
    [isChange ? 'change' : 'walk']: `to ${head.replace(/^(Change|Walk) to /, '')}`,
    lasts: text(li.querySelector('.tl-time')),
    far,
    way: [...meta.filter((m) => m !== easy && m !== far).flatMap((m) => m.split(', ')), ...tags],
    spare: easy ?? spareOf(li),
    notes: notesOf(li),
  });
}
function ladderStep(li: FEl) {
  const rows = li.querySelectorAll('.lad-row'),
    stops = rows.filter(
      (r) => r.querySelector('.lad-name') || r.querySelector('.lad-only') || r.classList.contains('fold'),
    );
  const head = text(li.querySelector('.lad-head')),
    badge = text(li.querySelector('.lad-head .badge')),
    m = /^Change to (.*)$/.exec(head);
  if (!m?.[1].startsWith(badge)) throw new Error(`a change says "${head}"`);
  return some({
    change: `to ${badge}`,
    to: m[1].slice(badge.length).replace(/^\s*→?\s*/, ''),
    at: stops.map((r) =>
      r.classList.contains('fold')
        ? text(r)
        : [
            text(r.querySelector('.tl-time')),
            text(r.querySelector('.lad-name') ?? r.querySelector('.lad-only')),
            text(r.querySelector('.tl-via')),
            text(r.querySelector('.lad-meta')).replace('Planned ', 'Planned · '),
          ]
            .filter(Boolean)
            .join(' · '),
    ),
    spare: spareOf(li),
    notes: notesOf(li),
    tail: text(rows.find((r) => r.classList.contains('tail'))),
  });
}
function rideStep(li: FEl) {
  const row = (c: string) => li.querySelector('.' + c),
    stop = (r: FEl | null) =>
      r &&
      some({
        time: text(r.querySelector('.tl-time b') ?? r.querySelector('.tl-time')),
        late: late(r.querySelector('.tl-time')),
        stop: text(r.querySelector('.tl-name strong')),
        via: text(r.querySelector('.tl-via')),
        ...plat(r),
      });
  const trouble = li.querySelector('.tl-main > .spare.missed'),
    sums = li.querySelectorAll('.ride-sum'),
    then = li.querySelectorAll('.ride-line').filter((r) => r.classList.contains('then'));
  return some({
    ride: text(li.querySelector('.ride-line .badge')),
    to: text(li.querySelector('.ride-line .ride-head')),
    board: stop(row('board')),
    stops: text(sums[0]?.children[0]),
    leave: stop(row('alight')),
    trouble: text(trouble),
    timetableOnly: text(li.querySelector('.live-tag')) === 'Timetable' || undefined,
    turns: li
      .querySelectorAll('.tl-row')
      .filter((r) => r.classList.contains('turn'))
      .map((t, n) =>
        [
          `${text(t.querySelector('.tl-time'))} ${text(t.querySelector('.stay-head'))}`,
          text(t.querySelector('.stay-at')),
          text(t.querySelector('.tl-via')),
          `${text(then[n].querySelector('.badge'))} to ${text(then[n].querySelector('.ride-head'))}`,
          text(sums[n + 1]),
        ]
          .filter(Boolean)
          .join(' · '),
      ),
    notes: notesOf(li),
  });
}
const placeStep = (li: FEl) =>
  some({
    place: text(li.querySelector('.tl-name strong')),
    time: text(li.querySelector('.tl-time')),
    note: text(li.querySelector('.tl-name small')),
  });
function opened(x: Example, c: Conn, steps: object[], options: Options) {
  Object.assign(S.journey, {
    conn: c,
    steps,
    step: 0,
    overview: true,
    list: false,
    from: x.from.name,
    dest: { title: x.to.name, lngLat: lngLat(x.to), kanteId: x.to.id },
    via: viaOf(x.via),
    options,
  });
  S.tracking.track = null;
  S.tracking.geoVersion++;
  SC.renderSheet();
  const times = journeyEl.querySelector('.jhead-times'),
    act = journeyEl.querySelector('.jhead-act'),
    [leaves, arrives] = text(times?.children[0]).split(' – '),
    [lasts, ...changes] = text(times?.children[1]).split(' · ');
  const is = some({
    leaves,
    arrives,
    lasts,
    changes: changes.join(' · '),
    says: act ? spaced(act.children[0]) : '',
    ...plat(act),
    alerts: journeyEl.querySelectorAll('.notice').map(text),
    steps: journeyEl
      .querySelector('.tl')!
      .children.map((li) =>
        li.classList.contains('tl-place')
          ? placeStep(li)
          : li.classList.contains('tl-ladder')
            ? ladderStep(li)
            : li.classList.contains('tl-ride')
              ? rideStep(li)
              : walkStep(li),
      ),
  });
  allRead(journeyEl);
  return is;
}
/** What the website shows of it: the list, what is offered first, and that trip opened. */
export async function shown(x: Example, s: Stored): Promise<Shown> {
  const same = (a: PlanRequest, b: PlanRequest) =>
    Buffer.from(toBinary(PlanRequestSchema, a)).equals(Buffer.from(toBinary(PlanRequestSchema, b)));
  const o = await plans(x, async (q) => {
    const n = s.asked.findIndex((a) => same(a, q));
    if (n < 0)
      throw new Error(
        `the website asks the engine something else than what is stored: ${JSON.stringify(q, (_, v) => (typeof v === 'bigint' ? String(v) : v))}`,
      );
    if (s.refused) throw refusal(s.refused);
    return structuredClone(s.answers[n]);
  });
  if (!o) return { trips: 'none' };
  const which = x.open ?? (o.best === o.walk ? 'walk' : o.list.indexOf(o.best) + 1),
    c = which === 'walk' ? o.walk : o.list[(which as number) - 1];
  if (!c) throw new Error(`there is no trip ${which} to open`);
  const steps = JS.buildSteps(c, x.to.name);
  JS.applyLiveTimes(steps);
  if (x.later) {
    clock = seconds(x.later.now) * 1000;
    const ids = s.answers.flatMap((a) => a.journeys).map((j) => j.id),
      all = [...o.list, ...(o.walk ? [o.walk] : [])];
    for (const c of all) SAID.hear(c, s.fresh[0]?.said[ids.indexOf(c.id)]);
    for (const c of all)
      for (const r of c.parts)
        if (r.type === 'ride')
          r.legs.forEach((leg, n) => {
            const t = s.news.find((k) => k.tripId === leg.tripId && k.serviceDate === leg.serviceDate);
            if (t) Object.assign(r.live[n], { trip: t, at: clock, fails: 0 }), J.applyTrip(r, n, t); // (as apps/web/src/app/live-engine.ts does with an answer)
          });
    // (it is open by then: showLive() there)
    J.requay(steps, nothing);
    JS.applyLiveTimes(steps);
  }
  Object.assign(S.journey, {
    conn: null,
    steps: [],
    list: true,
    options: o,
    dest: { title: x.to.name, lngLat: lngLat(x.to), kanteId: x.to.id },
    from: x.from.name,
    via: viaOf(x.via),
  });
  let last = 'Today';
  const trips = o.list.map((c) => {
    const day = JS.dayLabel(c.t0),
      own = day === last ? null : day;
    last = day;
    return rowOf(c, own);
  });
  let onFoot: Shown | undefined;
  if (o.walk) {
    S.journey.tab = 'walk';
    SC.renderSheet();
    onFoot = cardOf(journeyEl.querySelector('.walkcard')!);
  }
  return {
    trips,
    ...(onFoot && { onFoot }),
    first: o.best === o.walk ? 'on foot' : o.list.indexOf(o.best) + 1,
    opened: { trip: which, ...opened(x, c, steps, o) },
  };
}
/** What one app shows otherwise in every example: `shows` null, it leaves it out; "*", it has something of its own there, which stands in the example's "own";
 *  else its words for the other apps' (null: left out of a list). */
export interface Always {
  app: Difference['app'];
  at: string;
  shows: null | '*' | Record<string, string | null>;
}
/** The differences between the apps that are known: which, and which app is right. */
export const knownOnes = (): Record<string, { what: string; right: string; always?: Always[] }> =>
  JSON.parse(fs.readFileSync(path.join(FOLDER, 'known-differences.json'), 'utf8'));
/** Puts what `change` makes of what is there (null: nothing) wherever `keys` lead, "*" for all of a list. */
function put(o: Shown | unknown[] | undefined, [key, ...rest]: string[], change: (was: unknown) => unknown): void {
  if (!o || typeof o !== 'object') return;
  const at = o as Shown;
  for (const k of key === '*' ? Object.keys(o) : [key]) {
    if (rest.length) {
      put(at[k] as Shown, rest, change);
      continue;
    }
    const now = change(at[k]);
    if (now != null) at[k] = now;
    else delete at[k];
  }
  if (Array.isArray(o) && key === '*' && !rest.length) o.splice(0, o.length, ...o.filter((v) => v !== undefined));
}
/** Each rule as `known()` counts it in `used`: the test says which are out of date. */
export const rulesOf = (app: Difference['app']) =>
  Object.entries(knownOnes()).flatMap(([id, one]) =>
    (one.always ?? [])
      .filter((r) => r.app === app)
      .flatMap((r) =>
        r.shows === '*'
          ? [`${r.at} *`]
          : r.shows === null
            ? [`${id} ${r.at}`]
            : Object.keys(r.shows).map((w) => `${id} ${r.at} ${w}`),
      ),
  );
/** The places that hold something of one app's own ("*"). */
export const ownPlaces = (app: Difference['app']) =>
  Object.values(knownOnes()).flatMap((one) =>
    (one.always ?? []).filter((r) => r.app === app && r.shows === '*').map((r) => r.at),
  );
export const fits = (place: string, rule: string) =>
  new RegExp(
    `^${rule
      .split('.')
      .map((k) => (k === '*' ? '\\d+' : k))
      .join('\\.')}$`,
  ).test(place);
function always(shows: Shown, app: Difference['app'], used?: Set<string>): void {
  for (const [id, one] of Object.entries(knownOnes()))
    for (const r of one.always ?? [])
      if (r.app === app)
        put(shows, r.at.split('.'), (was) => {
          if (r.shows === '*') return was;
          if (was === undefined) return undefined;
          if (r.shows === null) {
            used?.add(`${id} ${r.at}`);
            return null;
          }
          if (!((was as string) in r.shows)) return was;
          used?.add(`${id} ${r.at} ${was}`);
          return r.shows[was as string];
        });
}
/** What `app` is known to show of it: "shows" with that app's own "differs" put in. Throws where one of them says nothing (any more). */
export function known(x: Example, app: Difference['app'], used?: Set<string>): Shown {
  const out = structuredClone(x.shows ?? {}),
    done = new Set<string>();
  always(out, app, used);
  for (const d of x.differs ?? []) {
    if (!['web', 'ios', 'android'].includes(d.app))
      throw new Error(`"differs" names an app that does not exist: ${d.app}`);
    if (!knownOnes()[d.known])
      throw new Error(`"differs" at ${d.at} (${d.app}): ${d.known} is not in known-differences.json`);
    if (done.has(`${d.app} ${d.at}`)) throw new Error(`"differs" has ${d.at} (${d.app}) twice`);
    done.add(`${d.app} ${d.at}`);
    if (d.app !== app) continue;
    const keys = d.at.split('.'),
      last = keys.pop()!,
      there = keys.reduce<Shown | undefined>((o, k) => o?.[k] as Shown | undefined, out);
    if (!there || typeof there !== 'object')
      throw new Error(`"differs" at ${d.at} (${d.app}): there is no such thing in "shows"`);
    if (JSON.stringify(there[last] ?? null) === JSON.stringify(d.shows))
      throw new Error(`"differs" at ${d.at} (${d.app}) is the same as "shows"`);
    if (d.shows === null && Array.isArray(there))
      throw new Error(`"differs" at ${d.at} (${d.app}): name the whole list where one of it is missing`);
    if (d.shows === null) delete there[last];
    else there[last] = d.shows;
  }
  for (const [one, own] of Object.entries(x.own ?? {}) as [Difference['app'], Shown][])
    for (const [place, v] of Object.entries(own)) {
      const rule = ownPlaces(one).find((r) => fits(place, r)),
        keys = place.split('.'),
        last = keys.pop()!,
        there =
          (one === app ? out : x.shows) &&
          keys.reduce<Shown | undefined>((o, k) => o?.[k] as Shown | undefined, one === app ? out : x.shows);
      if (!rule) throw new Error(`"own" has ${place} (${one}), and known-differences.json has no "*" there`);
      if (!there || last in there)
        throw new Error(
          `"own" at ${place} (${one}): ${there ? 'every app shows something there' : 'there is no such thing in "shows"'}`,
        );
      if (one !== app) continue;
      there[last] = v;
      used?.add(`${rule} *`);
    }
  return out;
}
/** Of `time`, for a file: "2027-01-12 07:55". */
export const written = (ms: number) => ((p) => `${p.date} ${p.time}`)(swissParts(ms));
/** Where two plain things differ: "trips.0.late: 3 | nothing". */
export function differences(a: unknown, b: unknown, where = ''): string[] {
  const show = (v: unknown) =>
    v === undefined || v === null
      ? 'nothing'
      : ((s) => (s.length > 100 ? `${s.slice(0, 100)}…` : s))(JSON.stringify(v));
  if (a && b && typeof a === 'object' && typeof b === 'object' && Array.isArray(a) === Array.isArray(b))
    return [...new Set([...Object.keys(a), ...Object.keys(b)])].flatMap((k) =>
      differences((a as Shown)[k], (b as Shown)[k], `${where}.${k}`),
    );
  return JSON.stringify(a) === JSON.stringify(b) ? [] : [`${where}: ${show(a)} | ${show(b)}`];
}
