import { trainSplit } from '../train-split.ts';
import { KANTE } from '../engine.ts';
import { KanteJourney, viaLeftOut, type Journey, type JourneyOptions, type JourneyRide } from '../engine-journey.ts';
import { KANTE_LIVE } from '../live.ts';
import { loadTrain, sectionSectors, type TrainCoach, type TrainCrowd, type TrainShown } from '../train-formation.ts';
import { gpsOn, recentFixList, userLngLat } from './location.ts';
import { RIDE_DETECT, type RideMatch, type RidePace } from './ride-detect.ts';
import {
  journey,
  searchState,
  sheet,
  tracking,
  type JourneyDest,
  type JourneyMoreDir,
  type JourneyTab,
  type JourneyVia,
} from './state.ts';
import { sayViaLeftOut } from './tracking.ts';
import { appSettingsAction, showToast } from '../toast.ts';
import { fromSwiss, swissDate, swissDayLabel } from '../swiss-time.ts';
import { jBody, jFoot, jHead, journeyEl, refreshRouteHighlight } from './journey-map.ts';
import {
  dayLabel,
  endOf,
  fmtTime,
  hasForecast,
  isOnboard,
  isRide,
  journeyEnd,
  journeyStart,
  kDur,
  kDurExact,
  lateMin,
  levelChange,
  lineLabel,
  lineVars,
  liveMs,
  modeOf,
  spareOf,
  startOf,
  stopName,
  viaArrival,
  viaMark,
  viaSpareOf,
  viaStep,
  type JourneyChangeStep,
  type JourneyDirection,
  type JourneyRideStep,
  type JourneyStep,
  type JourneyWalkStep,
  type LineLike,
  type StopTime,
} from './journey-steps.ts';
import { viasOf } from '../shared-journey.ts';
import { saidLate } from '../said.ts';
import { viaHost, type ViaHost } from './via-host.ts';
import { liveParts, replan, scheduleProgress, waitingToBoard } from './live-line.ts';
import { announce, buzzAtStop, focusOn, type Said } from '../announce.ts';
import { livePoll, liveStale, sayTripState } from './live-engine.ts';
import { rideTrouble } from './ride-trouble.ts';
import {
  ACCESS,
  STEP_FREE_UNKNOWN,
  continuesAs,
  earlyText,
  headwayText,
  isOff,
  officialShort,
  rowNotes,
  stepFreeUnknown,
  topAlerts,
  walkAlerts,
  walkFeatures,
} from './journey-notes.ts';
import { developerMode } from '../dom.ts';
import { fmtDist, shownSpan } from '../util.ts';
import { lengthKm } from '../geo.ts';
import { cap, compassWord, levelShort } from './live-vehicles.ts';
import {
  MODE_K,
  STEP_K,
  chainIcon,
  h,
  kBadge,
  kBtn,
  kDelay,
  kIcon,
  kPlat,
  kSaid,
  kSeen,
  nameSpan,
  openDirs,
  openStops,
  openWays,
  overSearch,
  placeSheet,
  quayOf,
  resetSheetScroll,
  setDetent,
  sheetDetent,
  slashBreaks,
  snapJourneySheet,
  type KIconName,
  type Quay,
} from './sheet.ts';
import {
  copyFor,
  fareRow,
  focusDir,
  journeyHeadline,
  overview,
  planChanged,
  shareJourney,
  sharedWhen,
  showQuay,
  startFollowing,
  ticketLink,
  type JourneyCopy,
} from './journey-actions.ts';
import {
  candidateOf,
  fitJourney,
  goToStep,
  nearTrips,
  renderBar,
  renderJourney,
  retryJourney,
  startJourney,
  tripKey,
  updatePillTimes,
} from './pill.ts';
import { followsRide, stopFollowing, toggleRide } from './vehicle-follow.ts';
import { endJourney, refineJourney, rowSteps } from './routing.ts';
import { trainAtRide } from './station-walk.ts';
import { SETTINGS } from '../settings.ts';
import { outside, type OutsideWait } from '../outside.ts';
import { PRICING_HISTORY } from '../pricing-history.ts';
import { SLOTS } from '../extensions/slots.ts';
import { refreshSave, saveButton } from './saved-places-ui.ts';
import { followLayer, joinTrip, sentTimetable, tripClosed, tripOpened } from './journey-nav.ts';
import type { SentTimetable } from '../sent-timetable.ts';
import { meetingOf, type Meeting } from '../join-trip.ts';
import { openVia, rememberMode, setFollowing } from './trip-ends.ts';
import { nowMs, toNow } from '../now.ts';
import { wayBack } from './last-way-home.ts';
import * as reminders from './trip-reminders.ts';
import { speedOf } from '../gps-filter.ts';
import {
  AlertSeverity,
  Mode,
  WalkKind,
  type ChangeStop,
  type Line,
  type OtherWay,
  type StopCall,
  type Trip,
} from '../kante-api.ts';
import { LAYERS } from '../layers.ts';
import { TRIP } from '../shell/trip-seam.ts';

/** The new look's page of connections (src/shell/search-trip.ts): it draws in place of the sheet and has rows of its own. Nobody sets this without the switch. */
export const sheetPage: { draw: (() => boolean) | null; row: ((conn: Journey, now: number) => HTMLElement) | null } = {
  draw: null,
  row: null,
};
type Kid = Node | string | false | null | undefined;
type Kids = Kid | Kids[];
const attrs = <T extends HTMLElement>(el: T, map: Record<string, string>): T => (
  Object.entries(map).forEach(([k, v]) => el.setAttribute(k, v)), el
);
const sp = (cls: string | null, ...kids: Kids[]) => h('span', cls, ...kids),
  dv = (cls: string | null, ...kids: Kids[]) => h('div', cls, ...kids);
const bold = (...kids: Kids[]) => h('b', null, ...kids),
  sm = (cls: string | null, ...kids: Kids[]) => h('small', cls, ...kids);
const expanderBtn = (cls: string, open: boolean, onToggle: () => void, ...kids: Kid[]) =>
  attrs(kBtn(cls, null, onToggle, kIcon(open ? 'up' : 'down', 16), ...kids), { 'aria-expanded': String(open) });
const toggleSet = <T>(set: Set<T>, key: T) => (set.has(key) ? set.delete(key) : set.add(key));
const qLine = (warn: boolean, icon: KIconName | null, ...kids: Kid[]) =>
  dv(warn ? 'quiet-line warn' : 'quiet-line', icon ? kIcon(icon, 14) : null, ...kids);
const isFollowing = () => document.body.classList.contains('following');
const withData = <T extends HTMLElement>(el: T, key: string, val: string | number): T => (
  (el.dataset[key] = String(val)), el
);
const withAct = <T extends HTMLElement>(b: T, key: string): T => withData(b, 'act', key);
const dotted = (parts: (Node | string)[]) => parts.filter(Boolean).flatMap((p, k) => (k ? [' · ', p] : [p]));
const focusSel = (root: ParentNode, sel: string) =>
  root.querySelector<HTMLElement>(sel)?.focus({ preventScroll: true });
const capDiv = (...kids: Kid[]) => dv('coach-caption', ...kids),
  tagEl = (cls: string, ...kids: Kid[]) => sp(cls ? 'tag ' + cls : 'tag', ...kids);
const tlTime = (...kids: Kids[]) => sp('tl-time', ...kids),
  tlRail = (cls: string, ...kids: Kids[]) => sp(cls ? 'tl-rail ' + cls : 'tl-rail', ...kids);
const tlName = (...k: Kids[]) => sp('tl-name', ...k),
  tlRow = (cls: string, time: Kid, rail: Kid, ...r: Kids[]) => dv(cls ? 'tl-row ' + cls : 'tl-row', time, rail, ...r);
const actSpan = (cls: string, ...kids: Kids[]) => sp(cls ? 'jrow-act ' + cls : 'jrow-act', ...kids),
  callAt = (c: StopCall) => liveMs(c, 'arr') || liveMs(c, 'dep');
const rideSteps = () => journey.steps.filter((st): st is JourneyRideStep => st.type === 'ride');
const liveFixes = () => recentFixList().map((f) => ({ ...f, t: toNow(f.t) }));
const changesText = (rides: number, foot = 'On foot') =>
  !rides ? foot : rides === 1 ? 'Direct' : `${rides - 1} ${rides === 2 ? 'change' : 'changes'}`;
function focusExpander<T>(
  set: Set<T>,
  key: T,
  attr: string,
  label: string,
  rerender = renderBody,
  val: string | number = String(key),
  onClose?: () => void,
) {
  const open = set.has(key) || (attr === 'dirs' && sheet.focus?.step === key);
  return withData(
    expanderBtn(
      'expander',
      open,
      () => {
        open ? (set.delete(key), onClose?.()) : set.add(key);
        rerender();
        focusSel(jBody, `[data-${attr}="${val}"]`);
      },
      label,
    ),
    attr,
    val,
  );
}
const COACH_KINDS = {
    coach: 'Coach',
    loco: 'Loco',
    restaurant: 'Dining',
    sleeper: 'Sleeper',
    luggage: 'Luggage',
    other: 'Unit',
  } as const,
  RETRY_MS = [2000, 6000, 15000, 40000];
interface Strip {
  key: string;
  el: HTMLElement;
  expires: number;
  resume: (() => void) | null;
}
const strips = new WeakMap<JourneyRideStep, Strip>();
function coachCell(c: TrainCoach) {
  const kind = COACH_KINDS[c.kind],
    cls = c.cls === 12 ? '1/2' : c.cls ? String(c.cls) : '',
    numCoach = c.kind === 'coach' && !!cls;
  const sector = attrs(Object.assign(sm(null, c.sectors.join('·') || '—'), { translate: false }), {
    'aria-hidden': 'true',
  });
  const big = attrs(
    Object.assign(
      h('b', c.cls === 1 || c.cls === 12 ? 'first' : null, numCoach ? cls : [kind, cls].filter(Boolean).join(' ')),
      numCoach ? { translate: false } : {},
    ),
    { 'aria-hidden': 'true' },
  );
  const title = [
    c.number ? `Coach ${c.number}` : kind,
    cls && `Class ${cls}`,
    c.sectors.length ? 'Sector ' + c.sectors.join(', ') : 'Sector unknown',
  ]
    .filter(Boolean)
    .join(', ');
  return Object.assign(
    attrs(
      dv(
        'coach-cell',
        sector,
        big,
        c.business ? sm(null, 'Business') : null,
        c.closed || c.declassed ? sm(null, c.closed ? 'Closed' : 'Open to all') : null,
      ),
      { role: 'listitem' },
    ),
    { title },
  );
}
const crowdLevel = (cls: string, level: TrainCrowd | null) =>
  level
    ? sp(
        'crowd-level',
        attrs(
          sp(
            'crowd-bars',
            [1, 2, 3].map((n) => h('i', n <= level ? 'filled' : null)),
          ),
          { 'aria-hidden': 'true' },
        ),
        `${cls} ${['', 'low', 'moderate', 'high'][level]}`,
      )
    : null;
const hhmmFuture = (iso?: string | null, d = iso ? new Date(iso) : null) =>
  d && !isNaN(+d) && +d > Date.now()
    ? d.toLocaleTimeString('de-CH', { timeZone: 'Europe/Zurich', hour: '2-digit', minute: '2-digit' })
    : '';
function showTrain(el: HTMLElement, data: TrainShown, retrying: boolean, again: () => void) {
  const coaches = data.coaches || data.unplacedCoaches,
    crowd = data.crowd,
    failed = data.missing === 'failed',
    pending = data.missing === 'pending';
  const heading = data.coaches ? 'Platform sector · Coach class' : 'Coach order · Sectors unknown',
    avail = hhmmFuture(data.availableFrom);
  const retryBtn = () =>
    kBtn(
      'coach-retry',
      null,
      (e) => {
        e.stopPropagation();
        again();
      },
      'Try again',
    );
  if (
    !coaches &&
    !crowd &&
    !data.retry &&
    (data.missing === 'operator' || data.missing === 'none' || data.missing === 'nokey')
  )
    return el.replaceChildren(capDiv('No coach order or crowding forecast is published for this train'));
  const status = coaches
    ? heading
    : pending
      ? `Coach order is published about 3 hours before the train starts${avail ? ` (from ${avail})` : ''}`
      : failed
        ? retrying
          ? 'Loading coach order…'
          : 'Coach order couldn’t be loaded'
        : 'No coach order is published for this train';
  const section = data.train.section,
    sectors = section && data.coaches ? sectionSectors(data.coaches) : [];
  el.replaceChildren(
    ...(section && sectors.length
      ? [
          capDiv(
            bold(nameSpan(section)),
            ' · ',
            sp(null, sectors.length === 1 ? 'Sector' : 'Sectors'),
            ' ',
            nameSpan(sectors.join(', ')),
          ),
        ]
      : []),
    capDiv(status, (failed || pending) && !retrying ? retryBtn() : null),
    ...(coaches
      ? [
          Object.assign(attrs(dv('coach-order', coaches.map(coachCell)), { role: 'list', 'aria-label': heading }), {
            tabIndex: 0,
          }),
        ]
      : []),
    crowd
      ? dv(
          'coach-caption crowd-forecast',
          'Expected crowding',
          crowdLevel('1st', crowd.first),
          crowdLevel('2nd', crowd.second),
        )
      : data.crowdFailed
        ? capDiv(
            retrying ? 'Loading crowding…' : 'Crowding couldn’t be loaded',
            retrying || failed || pending ? null : retryBtn(),
          )
        : capDiv('No crowding forecast for this train'),
  );
}
function boardingStrip(st: JourneyRideStep) {
  const leg = st.s.legs[0],
    stop = st.s.from;
  if (!leg?.line || leg.line.mode !== Mode.RAIL) return null;
  const key = [leg.tripId, leg.serviceDate, stop.aimedDep ?? stop.dep, stop.quay?.label, stop.quay?.sectors].join('|'),
    cached = strips.get(st);
  if (cached?.key === key && cached.expires > Date.now()) {
    if (cached.resume) setTimeout(cached.resume, 0);
    return ((cached.resume = null), cached.el);
  }
  const train = trainAtRide(st, 'board');
  if (!train) return null;
  const loading = () => capDiv('Loading coach order…'),
    el = dv('boarding-strip', loading()),
    strip: Strip = { key, el, expires: Date.now() + 180000, resume: null };
  strips.set(st, strip);
  let timer: ReturnType<typeof setTimeout> | null = null,
    asked = 0;
  const ask = (n: number, fresh = false) => {
    clearTimeout(timer ?? undefined);
    timer = strip.resume = null;
    const mine = ++asked,
      stale = () => strips.get(st) !== strip || mine !== asked;
    void loadTrain(train, KANTE, fresh).then((data) => {
      if (stale()) return;
      const retrying = !!data.retry && n < RETRY_MS.length;
      showTrain(el, data, retrying, () => {
        el.replaceChildren(loading());
        ask(0, true);
      });
      const wait = retrying
        ? RETRY_MS[n]
        : data.missing === 'pending' && data.availableFrom
          ? Date.parse(data.availableFrom) + 20000 - Date.now()
          : 0;
      if (wait > 0 && (retrying || wait < 3 * 3600e3))
        timer = setTimeout(() => {
          timer = null;
          if (!stale()) el.isConnected ? ask(retrying ? n + 1 : 0) : (strip.resume = () => ask(retrying ? n + 1 : 0));
        }, wait);
    });
  };
  ask(0);
  return el;
}
interface Way {
  kind: 'ride' | 'stay' | 'walk';
  line?: Line;
  headsign?: string;
  board?: StopCall;
  alight?: StopCall;
  walkS: number;
  dep: number;
  arr: number;
}
type Shared = ChangeStop & { alight: StopCall; board: StopCall };
type Lane = { line: LineLike; kind: 'full' | 'in' | 'out' | 'end'; dot?: boolean } | null;
const spareText = (s: number) => (s < 0 ? 'too late' : s < 60 ? 'tight' : `${Math.floor(s / 60)} min to spare`);
const wayOf = ({ walkS, dep, arr, way }: OtherWay): Way =>
  way.case === 'ride' || way.case === 'stay'
    ? { walkS, dep, arr, kind: way.case, ...way.value }
    : { walkS, dep, arr, kind: 'walk' };
const otherWaysOf = (st: JourneyRideStep): Way[] =>
  st.s.legs.length === 1 ? (st.s.legs[0].otherWays || []).map(wayOf) : [];
function ladderOf(st: JourneyChangeStep): Shared[] {
  const all = (st.prev.legs.at(-1)!.changeStops || []).filter((c): c is Shared => !!c.alight && !!c.board);
  return all.filter((c) => c.planned || c.spareS >= 0).length > 1 || all.some((c) => c.planned && c.walkS === 0)
    ? all
    : [];
}
const ladderAt = (steps: { type: string }[], k: number) =>
  ((l) => (l.length ? l : null))(steps[k]?.type === 'change' ? ladderOf(steps[k] as JourneyChangeStep) : []);
function ownStops(s: JourneyRide, before: Shared[] | null, after: Shared[] | null): [number, number] {
  const lo = Math.max(1, before ? (s.seqIdx[0].get(before.at(-1)!.board.seq) ?? 0) + 1 : 1);
  return [
    lo,
    Math.max(
      lo,
      Math.min(
        s.stops.length - 1,
        after ? (s.seqIdx.at(-1)!.get(after[0].alight.seq) ?? s.stops.length - 1) : s.stops.length - 1,
      ),
    ),
  ];
}
const leewayToggle = (key: string, rerender: () => void, ...kids: Kid[]) =>
  expanderBtn(
    'expander leeway',
    openWays.has(key),
    () => {
      toggleSet(openWays, key);
      rerender();
    },
    ...kids,
  );
function rideWays(st: JourneyRideStep, i: number, last: boolean, rerender: () => void) {
  const ways = otherWaysOf(st);
  if (!ways.length) return null;
  const byKey = new Map<string, Way[]>();
  for (const w of ways) {
    const k =
      w.kind === 'ride'
        ? `ride|${w.line!.category}|${w.line!.name}|${w.board ? stopName(w.board) : ''}|${w.alight ? stopName(w.alight) : ''}`
        : w.kind;
    (byKey.get(k) || byKey.set(k, []).get(k)!).push(w);
  }
  const gs = [...byKey.entries()],
    badgeOf = (w: Way) => kBadge(KanteJourney.line(w.line!, w.headsign || '')),
    seen = new Set<string>(),
    marks: (Node | string)[] = [];
  for (const [, [w]] of gs) {
    const id = w.kind === 'walk' ? '' : `${w.line!.category}|${w.line!.name}`;
    if (id && !seen.has(id) && seen.size < 4 && seen.add(id)) marks.push(badgeOf(w));
  }
  const key = 'w' + i,
    btn = leewayToggle(
      key,
      rerender,
      sp(null, 'Or'),
      ...marks,
      byKey.has('walk') ? sp(null, marks.length ? '· walk' : 'walk') : null,
    );
  if (!openWays.has(key)) return btn;
  const nextDep = st.nextRide ? liveMs(st.nextRide.s.from, 'dep') : null,
    depSec = nextDep != null ? nextDep / 1000 : null;
  const endOfWay = (x: Way) =>
    last ? `there ${fmtTime(x.arr * 1000)}` : depSec != null ? spareText(depSec - x.arr) : '';
  const rows = gs.map(([, list]) => {
    const w = list[0],
      end = endOfWay(w),
      onFoot = w.walkS >= 60 ? `${kDur(w.walkS)} on foot` : '';
    const later = w.kind === 'ride' ? list.slice(1).map((x) => `${fmtTime(x.dep * 1000)} (${endOfWay(x)})`) : [];
    const head =
      w.kind === 'ride'
        ? [badgeOf(w), bold(fmtTime(w.dep * 1000))]
        : w.kind === 'stay'
          ? [badgeOf(w), bold('Stay on to ', nameSpan(stopName(w.alight!)))]
          : [kIcon('walk', 16), bold(`Walk ${kDur(w.walkS)}`)];
    const meta =
      w.kind === 'ride'
        ? [
            sp(null, nameSpan(stopName(w.board!)), ' → ', nameSpan(stopName(w.alight!))),
            onFoot,
            end,
            later.length ? `also ${later.join(', ')}` : '',
          ]
        : [w.kind === 'stay' && onFoot ? `then ${onFoot}` : '', end];
    return h('li', 'way', dv('way-head', ...head), dv('way-meta', dotted(meta)));
  });
  return dv(
    'leeway-box',
    btn,
    h('p', 'ways-note', last ? 'Each gets you there about as soon' : 'Each still makes the next connection'),
    h('ol', 'ways', rows),
  );
}
const laneEl = (l: Lane, n: number) =>
  l ? lineVars(h('i', `lad-lane l${n} ${l.kind}`, l.dot ? h('i', 'tl-stopdot') : null), l.line) : null;
const ladRow = (time: string, lanes: [Lane, Lane], main: Kid[], cls = '', swap: string | null = null) =>
  dv(
    'lad-row' + (cls ? ' ' + cls : ''),
    tlTime(time ? bold(time) : null),
    sp('lad-rails', laneEl(lanes[0], 0), laneEl(lanes[1], 1), swap ? h('i', 'lad-swap ' + swap) : null),
    dv('lad-main', ...main),
  );
function ladderBlock(
  st: JourneyChangeStep,
  i: number,
  head: Node,
  extras: Node[],
  active: boolean,
  rerender: () => void,
  warn: Node | null = null,
) {
  const ladder = ladderOf(st),
    a = st.prev,
    b = st.next,
    aLeg = a.legs.at(-1)!,
    lb = b.line;
  const la = a.legs.length > 1 ? KanteJourney.line(aLeg.line, aLeg.headsign) : a.line,
    aTo = aLeg.headsign;
  const works = ladder.filter((c) => c.planned || c.spareS >= 0),
    planned = ladder.find((c) => c.planned) || works[0];
  const key = 'c' + i,
    folded = works.length > 2 && !openWays.has(key),
    ends = stopName(ladder.at(-1)!.alight) === aTo;
  const fullA: Lane = { line: la, kind: 'full' },
    fullB: Lane = { line: lb, kind: 'full' };
  const li = h('li', 'tl-ladder' + (active ? ' active' : ''), ladRow('', [fullA, { line: lb, kind: 'in' }], [head]));
  const row = (c: Shared, last: boolean) => {
    const there = stopName(c.alight),
      board = stopName(c.board),
      arr = liveMs(c.alight, 'arr'),
      dep = liveMs(c.board, 'dep');
    const lanes: [Lane, Lane] = [
      { line: la, kind: last && ends ? 'end' : 'full', dot: true },
      { line: lb, kind: 'full', dot: true },
    ];
    if (!c.planned && c.spareS < 0) {
      const why =
        dep != null && arr != null && dep < arr
          ? `${lineLabel(lb)} leaves first`
          : `${lineLabel(lb)} ${fmtTime(dep)} · ${spareText(c.spareS)}`;
      return ladRow(fmtTime(arr), lanes, [sp('lad-only', nameSpan(there)), sm('lad-meta', why)], 'mid no');
    }
    const said = c.planned && warn,
      walk = c.walkS > 0 ? sp('chain-walk lad-walk', kIcon('walk', 14), kDur(c.walkS)) : null;
    const status = sp(
      'lad-spare',
      ...(c.planned ? [tagEl('strong', 'Planned'), said ? '' : ' ' + spareText(c.spareS)] : [spareText(c.spareS)]),
    );
    return ladRow(
      fmtTime(arr),
      lanes,
      [
        dv(c.planned ? 'lad-name plan' : 'lad-name', nameSpan(there)),
        c === planned && journey.steps[i] === st ? viaLine(`alight ${i - 1}`, `board ${i + 1}`) : null,
        dv(
          'lad-meta',
          walk,
          `${lineLabel(lb)} ${fmtTime(dep)}`,
          board !== there ? [' from ', nameSpan(board)] : null,
          ' · ',
          status,
        ),
        said ? warn : null,
      ],
      '',
      (c.planned ? 'plan' : 'ok') + (walk ? ' walk' : ''),
    );
  };
  if (folded)
    li.append(
      row(planned, false),
      ladRow(
        '',
        [fullA, fullB],
        [
          leewayToggle(
            key,
            rerender,
            sp(
              null,
              'Also at ',
              nameSpan(
                works
                  .filter((c) => c !== planned)
                  .map((c) => stopName(c.alight))
                  .join(', '),
              ),
            ),
          ),
        ],
        'fold',
      ),
    );
  else {
    ladder.forEach((c, n) => {
      const prior = n ? ladder[n - 1].board.seq : -1;
      for (const [seq, k] of b.seqIdx[0])
        if (seq > prior && seq < c.board.seq && !ladder.some((x) => x.board.seq === seq))
          li.append(
            ladRow(
              '',
              [fullA, { line: lb, kind: 'full', dot: true }],
              [sp('lad-only', nameSpan(stopName(b.stops[k]))), sm('lad-meta', `${lineLabel(lb)} only`)],
              'mid',
            ),
          );
      li.append(row(c, n === ladder.length - 1));
    });
    if (works.length > 2)
      li.append(
        ladRow('', [ends ? null : fullA, fullB], [leewayToggle(key, rerender, sp(null, 'Fewer stops'))], 'fold'),
      );
  }
  if (warn && !ladder.some((c) => c.planned)) extras = [warn, ...extras];
  const gone = ends && !folded;
  if (extras.length) li.append(ladRow('', [gone ? null : fullA, fullB], extras));
  li.append(
    ladRow(
      '',
      [gone ? null : { line: la, kind: 'out' }, fullB],
      [sm('lad-meta', `${lineLabel(la)} ${ends ? 'ends at' : 'goes on to'} `, nameSpan(aTo))],
      'tail',
    ),
    Object.assign(lineVars(dv('lad-jog'), lb), {
      innerHTML:
        '<svg width="42" height="24" viewBox="0 0 42 24" aria-hidden="true">' +
        '<path d="M34 0 C34 12 8 12 8 24" fill="none" style="stroke: var(--Lbar); stroke-width: 16px"/></svg>',
    }),
  );
  return li;
}
const { rank, recentFixes, headingOf, snapshot } = RIDE_DETECT;
export interface OnboardPick {
  trip: Trip;
  at: number;
  match: RideMatch;
  next: string | null;
  distM: number | null;
  track: boolean;
  turn: number | null;
  toward: boolean | null;
}
type OnboardState =
  | { kind: 'idle' }
  | { kind: 'busy'; what: 'find' | 'plan' }
  | { kind: 'pick'; picks: OnboardPick[]; walkFirst: boolean }
  | { kind: 'fail'; why: 'gps' | 'down' | 'noroute'; line?: Line }
  | { kind: 'chosen'; conn: Journey; pick: OnboardPick };
let run: {
  key: JourneyOptions | JourneyDest;
  dest: JourneyDest;
  via: JourneyVia | null;
  state: OnboardState;
  seq: number;
} | null = null;
const planKey = () => journey.options || journey.dest;
const onboardLayer = LAYERS.kind('onboard', { close: () => resetOnboard() });
const sameRun = (r: typeof run) => !!r && r.key === planKey() && r.dest === journey.dest;
function current() {
  const key = planKey();
  if (!key || !journey.dest) return null;
  if (!sameRun(run) || run!.via !== journey.via) {
    run = { key, dest: journey.dest, via: journey.via, state: { kind: 'idle' }, seq: 0 };
    onboardLayer.closed();
  }
  return run;
}
function setOnboard(r: NonNullable<typeof run>, state: OnboardState) {
  r.state = state;
  (state.kind === 'idle' || state.kind === 'chosen' ? onboardLayer.closed : onboardLayer.open)();
  renderSheet();
}
const wanted = (r: NonNullable<typeof run>, seq: number) => run === r && seq === r.seq && sameRun(r);
export const canOnboard = () =>
  !!journey.dest &&
  !searchState.tripStart &&
  !journey.origin?.query &&
  !journey.query.date &&
  !journey.query.time &&
  !!userLngLat &&
  !isFollowing();
export const onboardState = (): OnboardState => current()?.state || { kind: 'idle' };
export const chosenOnboard = (): Journey | null =>
  sameRun(run) && run!.state.kind === 'chosen' ? run!.state.conn : null;
export const resetOnboard = () =>
  ((r) => r && setOnboard(Object.assign(r, { seq: r.seq + 1 }), { kind: 'idle' }))(current());
/** A journey opened or followed ends the card, its search too (not its own journey, chosen): a reload cannot open the card again, and would drop all above it. */
export const endOnboard = () => {
  if (!['idle', 'chosen'].includes(onboardState().kind)) resetOnboard();
};
export const walkingOnboard = () =>
    isOnboard(journey.options?.best) ? void startJourney(journey.dest!, true) : resetOnboard(),
  lineOf = (trip: Trip) => KANTE_LIVE.journeyLike(trip.line, trip.headsign);
const walkFirst = (pace: RidePace, picks: OnboardPick[]) =>
  !picks.some((p) => p.track) &&
  (pace === 'walk' || (pace === 'still' && !picks.some((p) => p.distM != null && p.distM <= 150)));
export async function findOnboard() {
  const r = current();
  if (!r || r.state.kind === 'busy') return;
  const seq = ++r.seq;
  if (!gpsOn() || !userLngLat) return setOnboard(r, { kind: 'fail', why: 'gps' });
  setOnboard(r, { kind: 'busy', what: 'find' });
  const win = recentFixes(recentFixList(), Date.now());
  const res = await nearTrips(
    userLngLat,
    headingOf(win),
    Math.min(4000, Math.max(1500, (speedOf(win) ?? 0) * 180)),
    12,
    { wayM: 800, dest: r.dest.lngLat },
  );
  if (!wanted(r, seq)) return;
  if (!res || (!res.trips.length && res.missing)) return setOnboard(r, { kind: 'fail', why: 'down' });
  const byKey = new Map(res.trips.map((t) => [tripKey(t.trip), t]));
  const ranking = rank(
    liveFixes(),
    res.trips.map((t) => candidateOf(t.trip)).filter((c) => !!c),
    nowMs(),
    r.dest.lngLat,
  );
  const picks = ranking.ranked.flatMap((x): OnboardPick[] => {
    const t = byKey.get(x.cand.key),
      next =
        t && x.match.nextSeq != null
          ? ((t.trip.calls || []).find((c) => c.seq === x.match.nextSeq)?.quay?.stationName ?? null)
          : null;
    return t
      ? [
          {
            trip: t.trip,
            at: t.at,
            match: x.match,
            next,
            distM: x.distM,
            track: x.track,
            turn: x.turn,
            toward: x.toward,
          },
        ]
      : [];
  });
  setOnboard(r, { kind: 'pick', picks, walkFirst: walkFirst(ranking.pace, picks) });
}
export async function pickOnboard(p: OnboardPick) {
  const r = current();
  if (!r || r.state.kind === 'busy') return;
  const seq = ++r.seq,
    req = journey.req,
    still = () => wanted(r, seq) && journey.req === req;
  const drop = () => {
    if (run === r && seq === r.seq) setOnboard(r, { kind: 'idle' });
  };
  setOnboard(r, { kind: 'busy', what: 'plan' });
  let { trip, at, match } = p;
  if (Date.now() - at > 20000) {
    const fresh = KANTE ? await KANTE.liveTrip(trip.tripId, trip.serviceDate).catch(() => null) : null;
    if (!still()) return drop();
    if (fresh) {
      [trip, at] = [fresh, Date.now()];
      const c = candidateOf(trip),
        s = c && snapshot(liveFixes(), c, nowMs());
      if (s && s.match.lastSeq >= match.lastSeq) match = s.match;
    }
  }
  let opts: JourneyOptions | null = null,
    down = false;
  try {
    opts = await KanteJourney.onboard(trip, at, match.lastSeq, match.nextSeq, r.dest, nowMs() / 1000, journey.via);
  } catch {
    down = true;
  }
  if (!still()) return drop();
  if (viaLeftOut(opts)) sayViaLeftOut();
  if (!opts) return setOnboard(r, { kind: 'fail', why: down ? 'down' : 'noroute', line: trip.line });
  r.state = { kind: 'chosen', conn: opts.best, pick: { ...p, trip, at, match } };
  onboardLayer.closed();
  openJourney(opts.best);
}
function walkTarget(st: JourneyStep): { words: string; name?: undefined } | { name: string; words?: undefined } {
  const r = st.type === 'change' || !st.final ? st.nextRide : null,
    q = r && quayOf(r, 'dep');
  if (r) return q?.label ? { words: `${q.word} ${q.label}` } : { name: stopName(r.s.from) };
  return st.toName || journey.dest?.title
    ? { name: (st.toName || journey.dest?.title)! }
    : { words: 'your destination' };
}
const dirText = (d: JourneyDirection) => [d.text, d.name != null ? [' ', nameSpan(d.name)] : null];
const walkMinOf = (st: JourneyStep) => (st.type === 'change' ? st.walkMin || 0 : st.min || 0);
function walkDist(st: JourneyStep) {
  const lines = st.lines || [],
    ws = st.walks || [],
    walked = (st.walked || []).reduce((sum, pc) => sum + lengthKm(pc.coords), 0) * 1000;
  return !lines.length
    ? 0
    : lines.every((_, k) => ws[k]?.dist != null)
      ? Math.round(walked + ws.reduce((sum, w) => sum + (w ? w.dist! : 0), 0))
      : null;
}
const walkClimb = (st: JourneyStep, m = (st.walks || []).reduce((sum, w) => sum + (w?.climb || 0), 0)) =>
  m >= 10 ? Math.round(m / 5) * 5 : 0;
export function walkDirections(st: JourneyStep) {
  if (st._dirsV === tracking.geoVersion) return st._dirs!;
  const out = (st.walks || []).flatMap((w) => w?.dirs || []) as JourneyDirection[],
    lvl = st.floors ? null : levelChange(st);
  if (lvl) {
    const item: JourneyDirection = {
      kind: lvl.to < lvl.from ? 'stairs-down' : 'stairs-up',
      text: lvl.text,
      from: lvl.from,
      to: lvl.to,
      coords: lvl.at ? [lvl.at] : null,
    };
    out.splice(
      st.type === 'walk' ? (st.final || st.via === 'to' ? 0 : out.length) : Math.ceil(out.length / 2),
      0,
      item,
    );
  }
  if (out.length) {
    const cs = (st.lines || []).flat(),
      t = walkTarget(st);
    out.push({
      kind: 'arrive',
      text: t.name != null ? 'Arrive at' : `Arrive at ${t.words}`,
      name: t.name,
      coords: cs.length ? [cs.at(-1)!] : null,
    });
  }
  return Object.assign(st, { _dirs: out, _dirsV: tracking.geoVersion })._dirs!;
}
const leavePhrase = (s: number, wf: boolean) =>
  s < -45
    ? `Left ${kDur(-s)} ago`
    : s < 60
      ? wf
        ? 'Leave now'
        : 'Leaves now'
      : s < 3600
        ? `${wf ? 'Leave' : 'Leaves'} in ${kDur(Math.floor(s / 60) * 60)}`
        : '';
function firstAction(now: number, start: number | null) {
  const first = journey.steps[0],
    ride = rideSteps()[0];
  if (ride && isOnboard(journey.conn) && ride.t1 != null && now <= ride.t1 + 60000)
    return {
      text: ['On board · get off at ', h('b', 'stop-name', stopName(ride.s.to))],
      state: 'plain',
      delay: 0,
      quay: null,
    };
  const wf = start != null || first?.type === 'walk',
    when = start ?? (first?.type === 'walk' ? first.t0 : ride ? ride.t0 : null);
  if (when == null) return { text: '', quay: ride && quayOf(ride, 'dep') };
  const s = (when - now) / 1000,
    late = ride ? lateMin(ride.s.from, 'dep') : 0,
    forecast = ride && hasForecast(ride.s.from, 'dep');
  return {
    text: leavePhrase(s, wf),
    gone: s < -45,
    state: !forecast ? 'plain' : late > 0 ? 'late' : 'ok',
    delay: late,
    quay: ride && quayOf(ride, 'dep'),
  };
}
const chainWalk = (m: number, cls = 'chain-walk') =>
  attrs(sp(cls, kIcon('walk', 14), String(m)), { role: 'img', 'aria-label': `Walk ${m} min` });
const chainMore = (n: number) => attrs(sp('chain-more', `+${n}`), { role: 'img', 'aria-label': `and ${n} more` });
const chainVia = (title: string) => sp('chain-via', kSaid('Via '), Object.assign(kSaid(title), { translate: false }));
function buildChain(steps: JourneyStep[], conn: Journey | null, limit = Infinity, showLong = false) {
  const rides = steps.some((st) => st.type === 'ride');
  const isOver = (st: JourneyStep) =>
      showLong &&
      !!conn &&
      ((ws) => ws.some((w) => KanteJourney.longWalks(conn, ws).has(w.kind)))(st.engineWalks || []),
    marks = conn?.viaLeftOut
      ? []
      : viasOf(journey.via).flatMap((v) => ((m) => (m ? [{ ...m, title: v.title }] : []))(viaMark(steps, v)));
  const viasAt = (i: number, after: boolean) => marks.filter((m) => m.i === i && m.after === after);
  const items = steps.flatMap((st, i): (JourneyStep | (typeof marks)[number])[] => [
    ...viasAt(i, false),
    ...(st.type === 'ride' ||
    ((st.type === 'walk' || st.type === 'change') && (!rides || walkMinOf(st) > 3 || isOver(st)))
      ? [st]
      : []),
    ...viasAt(i, true),
  ]);
  const cut = items.length > limit + 1 ? items.slice(0, limit) : items;
  return sp(
    'chain',
    ...cut.flatMap((st, i): Kid[] => [
      ...(i && !('seated' in st && st.seated) ? [kIcon('right', 12, 'chain-sep'), kSaid(', ')] : []),
      'seated' in st
        ? chainVia(st.title)
        : st.type === 'ride'
          ? kBadge(st.s.line, null, chainIcon(st.s.line))
          : chainWalk(walkMinOf(st), 'chain-walk' + (isOver(st) ? ' over' : '')),
    ]),
    cut.length < items.length ? chainMore(items.length - cut.length) : null,
  );
}
const legChain = () => attrs(buildChain(journey.steps, journey.conn, 6), { role: 'heading', 'aria-level': '2' });
const sheetActions = (...before: Kid[]) =>
  sp(
    'sheet-actions',
    ...before,
    withAct(
      kBtn('round-btn', 'Close journey', () => endJourney(), kIcon('close', 18)),
      'close',
    ),
  );
function stepNav(): HTMLDivElement {
  const st = journey.steps[sheet.focus!.step],
    dirs = st ? walkDirections(st) : [],
    k = sheet.focus!.dir,
    d = dirs[k];
  if (!d) return ((sheet.focus = null), buildHead());
  const dirBtn = (act: string, label: string, delta: number, icon: KIconName, off: boolean) =>
    Object.assign(
      withAct(
        kBtn('round-btn', label, () => focusDir(sheet.focus!.step, k + delta), kIcon(icon, 18)),
        act,
      ),
      { disabled: off },
    );
  return dv(
    'stepnav',
    dirBtn('prev', 'Previous direction', -1, 'back', k === 0),
    dv('stepnav-text', sm(null, `${k + 1} of ${dirs.length}`), h('strong', 'trunc2', dirText(d))),
    dirBtn('next', 'Next direction', 1, 'go', k === dirs.length - 1),
    withAct(kBtn('round-btn', 'Show full journey', overview, kIcon('close', 18)), 'overview'),
  );
}
export const optionCount = () =>
  (journey.options ? journey.options.list.length + (journey.options.walk ? 1 : 0) : 0) + (chosenOnboard() ? 1 : 0);
/** "12 min outside", for one who wants to know. */
export const outsideText = (conn: Journey) =>
  ((o) => o && `${Math.round(o.secs / 60)} min outside`)(SETTINGS.prefs().lessOutside && outside(conn));
const stepsOf = (c: Journey) => rowSteps(c, journey.dest?.title || '');
export const connStart = (c: Journey) => startOf(stepsOf(c), c),
  connEnd = (c: Journey) => endOf(stepsOf(c), c);
const rowSpares = (steps: JourneyStep[]) =>
  steps.flatMap((st, i) =>
    ((s) => (s && (st.type === 'change' || s.level === 'missed') ? [s] : []))(
      st.type === 'change' ? spareOf(st) : viaSpareOf(steps, i),
    ),
  );
export const connBroken = (c: Journey) => rowSpares(stepsOf(c)).some((s) => s.level === 'missed');
const spanOf = (conn: Journey, t0: number, t1: number, s = SLOTS.render('journey.span', (fn) => fn(conn))[0]) => ({
  t0: s?.start ?? t0,
  t1: s?.end ?? t1,
  own: s?.start != null,
});
const connSecs = (c: Journey, s = spanOf(c, connStart(c), connEnd(c))) => shownSpan(s.t0, s.t1);
export const rideCancelled = (c: Pick<Journey, 'parts'>) => c.parts.some((s) => isRide(s) && isOff(s));
/** Both ways on one time scale: theirs above, yours below, side by side from where you meet. */
function joinArt(m: Meeting, t0: number, t1: number) {
  const x = (t: number) => ((t - t0) / Math.max(1, t1 - t0)) * 1000,
    a = x(m.mine.t0),
    b = x(m.at),
    end = x(m.until),
    bend = Math.min(b, a + Math.max(0, b - a) - 34);
  const art = dv('join-art');
  art.innerHTML =
    '<svg viewBox="0 0 1000 30" preserveAspectRatio="none" aria-hidden="true">' +
    `<path class="theirs" d="M${x(m.theirs.t0)} 6H${end}"/><path class="mine" d="M${a} 25${bend > a ? `H${bend}C${bend + 20} 25 ${b - 20} 12 ${b} 12` : `C${a} 14 ${a} 12 ${b} 12`}H${end}"/></svg>`;
  art.append(Object.assign(h('i', 'join-node')));
  (art.lastChild as HTMLElement).style.left = `${b / 10}%`;
  return art;
}
function joinRow(m: Meeting): Kid[] {
  const all = journey
    .options!.list.map(meetingOf)
    .filter((x) => !!x && (x.offered || !!journey.join?.all)) as Meeting[];
  const shown = all.includes(m) ? all : [m];
  return [
    joinArt(m, Math.min(...shown.map((x) => Math.min(x.mine.t0, x.theirs.t0))), Math.max(...shown.map((x) => x.until))),
    sp(
      'join-line',
      sp('join-at', bold(nameSpan(m.stop)), ' ', fmtTime(m.at)),
      sp(null, bold(kDur(m.togetherS)), ' together', m.extraS >= 60 ? ` · +${kDur(m.extraS)}` : null),
      m.checked ? null : sp(null, 'Live times unavailable'),
    ),
  ];
}
function optionRow(conn: Journey, now: number) {
  if (sheetPage.row) return sheetPage.row(conn, now);
  const rides = conn.parts.filter(isRide),
    first = rides[0],
    steps = stepsOf(conn);
  const span = spanOf(conn, startOf(steps, conn), endOf(steps, conn)),
    t0 = span.t0,
    t1 = Math.max(span.t1, t0 + 60000);
  const out = outsideText(conn),
    wf = span.own || steps[0]?.type === 'walk';
  const secs = ((wf || !first ? t0 : liveMs(first.from, 'dep')!) - now) / 1000,
    aboard = isOnboard(conn);
  const late = saidLate(first),
    notes = rowNotes(conn, rowSpares(steps));
  const cancelled = notes.cancelled && !aboard,
    boarding = first && !aboard && !cancelled ? liveMs(first.from, 'dep') : null;
  const boardEl = boarding
    ? sp(
        'option-board',
        sp(null, 'Board'),
        fmtTime(boarding),
        late >= 2 ? kDelay(late) : null,
        kPlat(quayOf({ s: first }, 'dep')),
      )
    : null;
  const row = kBtn(
    'jrow' + ((!aboard && secs < -45) || cancelled ? ' gone' : '') + (conn === journey.conn ? ' shown' : ''),
    null,
    () => openJourney(conn),
    sp(
      'option-times',
      h(
        'strong',
        cancelled ? 'late' : '',
        cancelled ? 'Cancelled' : (aboard ? 'On board' : leavePhrase(secs, wf)) || fmtTime(t0),
      ),
      bold(sm(null, 'Arrive'), ' ', fmtTime(span.t1)),
    ),
    sp(
      'option-route',
      buildChain(steps, conn, Infinity, true),
      sp('option-meta', kDur(shownSpan(t0, t1)), ' · ', changesText(rides.length)),
    ),
    ...((m) => (m ? joinRow(m) : []))(meetingOf(conn)),
    boardEl || notes.flag
      ? sp(
          'option-notes',
          boardEl,
          notes.flag
            ? h(
                'strong',
                notes.flag,
                kIcon('alert', 15),
                notes.flag === 'tight' ? 'Tight connection' : 'Missed connection',
              )
            : null,
        )
      : null,
    notes.alert ? sp('jrow-alert ' + notes.alert.severity, kIcon('alert', 15), sp('trunc', notes.alert.text)) : null,
    out ? sp('jrow-out', kIcon('temp', 15), out) : null,
  );
  return conn === journey.conn ? attrs(row, { 'aria-current': 'true' }) : row;
}
const walkCard = (conn: Journey, span = spanOf(conn, connStart(conn), connEnd(conn))) =>
  kBtn(
    'walkcard',
    null,
    () => openJourney(conn),
    sp('walkcard-big', bold(kDur(connSecs(conn))), sp(null, conn.walkM ? fmtDist(conn.walkM) : '')),
    sp('walkcard-sub', `${fmtTime(span.t0)} – ${fmtTime(span.t1)}`),
    sp('walkcard-cta', 'Walking directions', kIcon('right', 16)),
  );
let onboardSaid = '';
const sayOnboard = (text: string) => {
  if (text && text !== onboardSaid) announce(text);
  onboardSaid = text;
};
const obItem = (onClick: () => void, badge: HTMLElement, title: Node | string, sub: Kid[] | string, truncSub = false) =>
  h(
    'li',
    null,
    kBtn(
      'ob-pick',
      null,
      onClick,
      badge,
      sp('ob-main', sp('ob-head trunc', title), sm(truncSub ? 'ob-next trunc' : 'ob-next', sub)),
      kIcon('right', 16, 'ob-go'),
    ),
  );
const walkRow = () =>
  obItem(
    walkingOnboard,
    sp('ob-ic sm', kIcon('walk', 18)),
    'I’m walking',
    'Not on a vehicle · journeys from here',
    true,
  );
function pickDetail(p: OnboardPick) {
  const way = p.track
    ? 'moving with you'
    : p.turn != null
      ? p.turn <= 45
        ? 'your way'
        : p.turn >= 135
          ? 'the other way'
          : null
      : p.toward != null
        ? p.toward
          ? 'heading your way'
          : 'heading away'
        : null;
  const rest = [p.distM != null ? fmtDist(p.distM) : null, way].filter(Boolean).join(' · ');
  return p.next ? ['Next: ', h('b', 'stop-name', p.next), rest ? ` · ${rest}` : null] : [rest];
}
function onboardCard(): HTMLElement | null {
  const st = onboardState();
  if (!canOnboard() && st.kind !== 'chosen') return (sayOnboard(''), null);
  const icon = () => sp('ob-ic', kIcon('tram', 20));
  const obQ = (head: HTMLElement, againBtn: HTMLElement) =>
    dv('ob-q', head, sp('ob-acts', againBtn, kBtn('ob-x', 'Close', resetOnboard, kIcon('close', 16))));
  const busyMsg = st.kind === 'busy' ? (st.what === 'find' ? 'Finding your vehicle…' : 'Planning from on board…') : '';
  const pickMsg = st.kind === 'pick' ? (st.picks.length ? 'Which one are you on?' : 'No vehicle found around you') : '';
  if (st.kind !== 'fail') sayOnboard(busyMsg || pickMsg);
  if (st.kind === 'idle')
    return dv(
      'obcard',
      kBtn('ob-ask', null, findOnboard, icon(), sp('ob-text', bold('Already on board?')), kIcon('right', 16, 'ob-go')),
    );
  if (st.kind === 'busy') return dv('obcard', dv('ob-ask busy', icon(), sp('ob-text', bold(busyMsg))));
  if (st.kind === 'pick') {
    const walk = walkRow(),
      rows = st.picks.map((p) =>
        obItem(() => pickOnboard(p), kBadge(lineOf(p.trip)), nameSpan(p.trip.headsign), pickDetail(p)),
      );
    return dv(
      'obcard',
      obQ(bold(pickMsg), kBtn('ob-x', 'Look again', findOnboard, kIcon('refresh', 16))),
      h('ul', 'ob-picks', st.walkFirst ? [walk, ...rows] : [...rows, walk]),
    );
  }
  if (st.kind === 'chosen')
    return dv('obcard chosen', optionRow(st.conn, nowMs()), kBtn('ob-link', null, findOnboard, 'Not this vehicle?'));
  const msg =
    st.why === 'gps'
      ? 'Waiting for your location'
      : st.why === 'down'
        ? developerMode()
          ? 'The Kante engine isn’t answering'
          : 'Live vehicles unavailable right now'
        : `No way on from ${st.line ? lineLabel(KANTE_LIVE.journeyLike(st.line)) : 'that vehicle'}`;
  sayOnboard(msg);
  return dv(
    'obcard',
    obQ(sp(null, msg), kBtn('pill-btn small', null, findOnboard, kIcon('refresh', 16), 'Try again')),
    ...(st.why !== 'noroute' ? [h('ul', 'ob-picks', walkRow())] : []),
  );
}
export function openJourney(conn: Journey) {
  showPicked(conn);
  tripOpened();
}
function listHead() {
  const o = journey.options!,
    tab = (key: JourneyTab, icon: KIconName, secs: number, label: string) =>
      withAct(
        attrs(
          kBtn(
            journey.tab === key ? 'on' : '',
            `${label}, ${kDur(secs)}`,
            () => setJourneyTab(key),
            kIcon(icon, 20),
            kDur(secs),
          ),
          { role: 'tab', 'aria-selected': String(journey.tab === key) },
        ),
        'tab-' + key,
      );
  const title: HTMLElement =
    o.walk && o.list.length
      ? attrs(
          dv(
            'tabs',
            tab('pt', 'rail', Math.min(...o.list.map((c) => connSecs(c))), 'Public transport'),
            tab('walk', 'walk', connSecs(o.walk), 'On foot'),
          ),
          { role: 'tablist', 'aria-label': 'How to travel' },
        )
      : h('h2', 'trunc', 'Journeys');
  const when = withAct(
    kBtn(
      'round-btn when-btn',
      'Change the time: ' + (document.getElementById('whenText')?.textContent || 'Leave now'),
      () => document.getElementById('whenChip')?.click(),
      kIcon('clock', 18),
    ),
    'when',
  );
  return dv('jhead', dv('sheet-title', title, sheetActions(when)));
}
function listBody() {
  const o = journey.options!,
    now = nowMs(),
    frag = document.createDocumentFragment(),
    ob = onboardCard(),
    idle = ob && onboardState().kind === 'idle';
  if (ob && !idle) frag.append(ob);
  if (journey.tab === 'walk' && o.walk) return (frag.append(idle ? ob : '', walkCard(o.walk), dv('list-end')), frag);
  const more = (dir: JourneyMoreDir) =>
    Object.assign(
      withData(
        kBtn(
          'more',
          null,
          () => loadMoreJourneys(dir),
          kIcon(dir === 'earlier' ? 'up' : 'down', 16),
          journey.more === dir ? `Loading ${dir} journeys…` : cap(dir),
        ),
        'dir',
        dir,
      ),
      { disabled: !!journey.more },
    );
  if (journey.origin && journey.dest)
    frag.append(
      ...SLOTS.render('journey.optionRows', (row) =>
        row({ origin: journey.origin!, dest: journey.dest!, query: journey.query, options: o }),
      ),
    );
  if (idle || o.earlier) frag.append(dv('option-tools', o.earlier ? more('earlier') : null, idle ? ob : null));
  let lastDay = 'Today';
  const hidden = journey.join?.all ? [] : o.list.filter((c) => c !== journey.conn && meetingOf(c)?.offered === false);
  const ol = h(
    'ol',
    'journeys',
    o.list
      .filter((c) => !hidden.includes(c))
      .map((conn) => {
        const day = dayLabel(conn.t0),
          sep = day !== lastDay ? dv('day-sep', day) : null;
        lastDay = day;
        const li = h('li', null, sep, optionRow(conn, now));
        rowConn.set(li, conn);
        return li;
      }),
  );
  const ways = hidden.length
    ? kBtn(
        'more',
        null,
        () => {
          if (journey.join) journey.join.all = true;
          renderBody();
        },
        kIcon('down', 16),
        'More ways to meet',
      )
    : '';
  return (frag.append(ol, ways, o.later ? more('later') : '', dv('list-end')), frag);
}
function showOption(conn: Journey) {
  if (conn === journey.conn || !journey.dest) return;
  const id = ++journey.req;
  [openDirs, openStops, openWays].forEach((s) => s.clear());
  renderJourney(conn, journey.dest.title);
  refineJourney(id);
  livePoll();
}
export function showPicked(conn: Journey) {
  resetSheetScroll();
  journey.list = false;
  if (conn === journey.conn) {
    renderSheet();
    scheduleProgress();
  } else showOption(conn);
  setDetent(innerHeight < 520 && overSearch() ? 'full' : 'mid', true);
}
export function showOptions() {
  if (optionCount() < 2) return tripClosed();
  for (const fn of [stopFollowing, resetSheetScroll]) fn();
  journey.list = true;
  tracking.viaAsk++;
  for (const fn of [scheduleProgress, tripClosed]) fn();
  sheet.focus = null;
  if (!journey.overview) {
    journey.overview = true;
    refreshRouteHighlight();
  }
  renderSheet();
  sheetDetent === 'low' || document.body.classList.contains('sheet-over-search')
    ? setDetent(overSearch() ? 'full' : 'mid', true)
    : fitJourney();
}
function setJourneyTab(tab: JourneyTab) {
  const o = journey.options;
  if (!o || tab === journey.tab) return;
  journey.tab = tab;
  const conn =
    tab === 'walk'
      ? o.walk
      : o.best !== o.walk && !rideCancelled(o.best)
        ? o.best
        : o.list.find((c) => !rideCancelled(c)) || o.list[0];
  conn && conn !== journey.conn ? showOption(conn) : renderSheet();
}
export async function loadMoreJourneys(dir: JourneyMoreDir) {
  const o = journey.options;
  if (!o || journey.more) return;
  journey.more = dir;
  renderBody();
  const had = new Set(o.list.map((c) => c.id)),
    left = viaLeftOut(o);
  let failed = false;
  try {
    await KanteJourney.more(o, dir);
  } catch {
    failed = true;
  }
  const last = o.list.at(-1),
    meta =
      !failed && dir === 'later' && !o.list.some((c) => !had.has(c.id)) && last
        ? await KANTE.ready().catch(() => null)
        : null;
  const ends =
    last && meta?.validTo && swissDate(last.t0) >= meta.validTo
      ? dayLabel(fromSwiss(meta.validTo, '12:00')).replace(/^(Today|Tomorrow)$/, (w) => w.toLowerCase())
      : null;
  if (o !== journey.options) return;
  journey.more = null;
  if (ends) {
    o.later = false;
    if (o.request) o.request.later = null;
  }
  if (!journey.list) return;
  if (failed) showToast(`${cap(dir)} journeys could not be loaded.`);
  else if (ends) showToast(`No later journeys: the timetable ends on ${ends}.`);
  else if (viaLeftOut(o) && !left) sayViaLeftOut();
  renderBody();
}
export function refreshList() {
  if (journey.list && journey.options) renderBody();
}
// The live line as a screen reader has it: a badge by its label, names as they are (never sent to the translator).
function spoken(line: readonly (Node | string | null)[]): Said[] {
  const out: Said[] = [],
    add = (t: string) => (typeof out.at(-1) === 'string' ? (out[out.length - 1] += t) : out.push(t));
  const walk = (n: Node | string | null) => {
    if (typeof n === 'string' || n?.nodeType === 3) return void add(typeof n === 'string' ? n : n.textContent || '');
    const el = n as HTMLElement | null,
      label = el?.getAttribute('aria-label'),
      is = (c: string) => !!el?.classList.contains(c);
    if (!el || el.getAttribute('aria-hidden') === 'true') return;
    if (label) return void add(label);
    if (is('stop-name') || el.getAttribute('translate') === 'no') return void out.push({ asIs: el.textContent || '' });
    if (is('guide-detail')) add(' · ');
    [...el.childNodes].forEach((c, i) => (i && add(is('guide-detail') ? ' · ' : is('guide-next') ? ' ' : ''), walk(c)));
  };
  line.forEach(walk);
  return out.map((p) => (typeof p === 'string' ? p.trim() : p)).filter(Boolean);
}
function buildHead(): HTMLDivElement {
  if (journey.conn) reminders.syncLeave(); // (whichever head is shown: a walking direction open must not leave the reminder behind)
  if (journey.list && journey.options) return listHead();
  if (sheet.focus) return stepNav();
  const head = dv('jhead');
  if (!journey.conn) {
    head.append(
      dv('sheet-title', h('h1', 'trunc', journey.dest ? nameSpan(journey.dest.title) : 'Journey'), sheetActions()),
    );
    const busy = sheet.msg === 'Finding a connection…' || sheet.msg === 'Finding where you are…';
    const action =
      sheet.retry && journey.dest
        ? withAct(kBtn('pill-btn small', null, retryJourney, kIcon('refresh', 16), 'Try again'), 'retry')
        : !busy && journey.dest && journey.origin && !!KANTE.base && (journey.query.date || journey.query.time)
          ? withAct(
              kBtn(
                'pill-btn small',
                null,
                () => {
                  [journey.join, journey.query] = [null, { mode: 'dep', date: '', time: '' }];
                  rememberMode('dep');
                  planChanged();
                  startJourney(journey.dest!, true);
                },
                'Leave now',
              ),
              'now',
            )
          : null;
    if (sheet.msg) head.append(dv('jhead-act', actSpan('gone', sheet.msg), action));
    return head;
  }
  const now = nowMs(),
    { t0: start, t1: end, own } = spanOf(journey.conn, journeyStart(), journeyEnd()),
    rides = rideSteps(),
    following = isFollowing();
  if (!following) {
    const dist = !rides.length ? walkDist(journey.steps[0]) : 0,
      summary = changesText(rides.length, dist ? `${fmtDist(dist)} on foot` : 'On foot');
    head.append(
      dv(
        'sheet-title',
        optionCount() > 1 ? withAct(kBtn('round-btn', 'All journeys', showOptions, kIcon('back', 18)), 'all') : null,
        rides.length > 1 || (journey.via && !journey.conn.viaLeftOut)
          ? legChain()
          : h('h2', 'trunc stop-name', journey.dest?.title || 'Journey'),
        sheetActions(),
      ),
      dv(
        'jhead-times',
        bold(`${fmtTime(start)} – ${fmtTime(end)}`),
        sp(null, [kDur(shownSpan(start, end)), summary, outsideText(journey.conn)].filter(Boolean).join(' · ')),
      ),
    );
  }
  const act = dv('jhead-act'),
    lp = liveParts(now, following),
    rideNow = rides.some((st) => st.t0 != null && now >= st.t0 && now <= st.t1!),
    set = reminders.leaveSet();
  if (lp?.alight && lp.alightKey && journey.conn)
    buzzAtStop(journey.conn, lp.alightKey, following, SETTINGS.prefs().alightBuzz);
  if (now <= end + 120000) {
    const state =
        lp?.kind === 'off'
          ? 'off'
          : lp?.alight && lp.alightKey && (lp.kind === 'gps' || rideNow || following)
            ? 'alight'
            : null,
      line = state ? spoken(lp!.parts) : [];
    // (a trouble's key: its text without the distance or the times that move on)
    sayTripState(
      journey.conn,
      state,
      state === 'off'
        ? line
            .map((p) => (typeof p === 'string' ? p : p.asIs))
            .join(' ')
            .split(/ · |\? /)[0]
        : lp?.alightKey,
      line,
    );
  }
  const bell =
    !following && reminders.offerLeave(now)
      ? withAct(
          kBtn(
            'round-btn bell' + (set ? ' on' : ''),
            set ? 'Reminder set: cancel it' : 'Remind me when to leave',
            () =>
              void reminders.toggleLeave().then((r) => {
                if (r === 'refused')
                  showToast(
                    'Notifications are off for this app: allow them in Android’s settings to be reminded.',
                    8000,
                    appSettingsAction(),
                  );
                renderHead(true);
              }),
            kIcon('bell', 18),
          ),
          'bell',
        )
      : null;
  const endEl = (...items: (HTMLElement | null | undefined)[]) =>
    ((g) => (g.length > 1 ? [sp('jhead-end', ...g)] : g))(items.filter((x): x is HTMLElement => !!x));
  if (now > end + 120000) act.append(actSpan('gone', 'This journey has ended'));
  else if (TRIP.look && !following && rideCancelled(journey.conn)) act.append(actSpan('late', 'Cancelled'));
  else if (lp?.kind === 'off')
    act.append(
      actSpan('late', lp.parts),
      ...endEl(withAct(kBtn('pill-btn small', null, replan, kIcon('refresh', 16), 'Replan'), 'replan'), bell),
    );
  else if (
    lp &&
    !(TRIP.look && !following && !lp.alight && now < start) &&
    (lp.kind === 'gps' || (lp.kind === 'est' && (rideNow || following)))
  )
    act.append(
      actSpan(lp.alight ? 'alight' : '', lp.parts),
      ...endEl(
        lp.rest && lp.restLevel !== 'ok'
          ? sp('jhead-rest' + (lp.restLevel ? ' hurry-' + lp.restLevel : ''), lp.rest)
          : null,
        bell,
      ),
    );
  else {
    const a = firstAction(now, own ? start : null);
    act.append(
      a.text
        ? actSpan(a.gone ? 'gone' : a.state || '', a.text, a.gone || !a.delay || a.delay < 2 ? null : kDelay(a.delay))
        : a.quay || bell
          ? sp(null)
          : '',
      ...endEl(a.quay && kPlat(a.quay, true), bell),
    );
  }
  const stale = following || rideNow ? liveStale(now) : null;
  if (following) {
    if (!act.childNodes.length) act.append(actSpan('', nameSpan(journey.dest?.title || 'Journey')));
    head.classList.add('guidance');
    attrs(act, { role: 'heading', 'aria-level': '2' });
  }
  if (act.childNodes.length) head.append(act);
  if (stale) head.append(dv('jhead-stale', stale));
  TRIP.look?.head(head, {
    following,
    start,
    end,
    now,
    ended: now > end + 120000,
    trouble: lp?.kind === 'off',
    arrived: !!tracking.track?.arrived,
  });
  return head;
}
// The lock screen says the line as the page shows it, translated: read once the page has it and its translator (a MutationObserver) has been.
const syncNotice = () =>
  queueMicrotask(() => {
    const act = isFollowing() && jHead.querySelector('.guidance .jhead-act');
    if (act) reminders.syncOngoing(act, jHead.querySelector('.jhead-stale')?.textContent);
  });
let headKind = '',
  stepSaid = '',
  msgSaid = '',
  firstUnboarded = 0;
export function renderHead(force?: boolean) {
  const t = tracking.track,
    step = t && journey.steps[t.i];
  const ahead =
    isFollowing() && t && gpsOn() && !t.off && !t.missed
      ? t.i + (step?.type === 'ride' && !waitingToBoard(step, t.kmIn, nowMs()) ? 1 : 0)
      : 0;
  if (ahead !== firstUnboarded) {
    firstUnboarded = ahead;
    if (journey.conn && !journey.list) queueSheet();
  }
  const node = buildHead(),
    key = node.outerHTML;
  if (!force && key === sheet.headKey) return syncNotice();
  if (!sheet.headKey) headKind = stepSaid = msgSaid = '';
  sheet.headKey = key;
  const was =
    document.activeElement instanceof HTMLElement && jHead.contains(document.activeElement)
      ? document.activeElement
      : null;
  jHead.replaceChildren(node);
  syncNotice();
  if (was && !was.isConnected) {
    const same = was.dataset.act ? node.querySelector<HTMLButtonElement>(`[data-act="${was.dataset.act}"]`) : null;
    const heading = node.querySelector<HTMLElement>('h1, h2, [role="heading"]');
    if (same && !same.disabled) same.focus({ preventScroll: true });
    else heading ? focusOn(heading) : focusSel(node, '[data-act]:not(:disabled)');
  }
  const dir = node.querySelector('.stepnav-text'),
    pos = dir?.querySelector('small')?.textContent || '',
    strong = dir?.querySelector('strong');
  const text = [...(strong?.childNodes || [])].map((n) =>
    n instanceof Element && n.getAttribute('translate') === 'no' ? { asIs: n.textContent || '' } : n.textContent || '',
  );
  const said = dir ? `${pos}. ${strong?.textContent || ''}` : '';
  if (said && said !== stepSaid) announce([`${pos}.`, ...text]);
  stepSaid = said;
  const kind = !journey.dest
    ? ''
    : journey.list && journey.options
      ? 'list'
      : sheet.focus
        ? 'step'
        : !journey.conn
          ? sheet.msg
            ? 'msg'
            : 'wait'
          : isFollowing()
            ? 'follow'
            : 'open';
  if (kind === 'msg' && sheet.msg !== msgSaid) announce(sheet.msg);
  msgSaid = kind === 'msg' ? sheet.msg : '';
  if (kind === headKind) return;
  headKind = kind;
  if (kind && kind !== 'wait' && kind !== 'step')
    focusOn(node.querySelector<HTMLElement>('[role="tab"][aria-selected="true"], h1, h2, [role="heading"]'), [
      jHead.closest('section'),
      jFoot,
    ]);
}
export const placeRow = (
  t: number | null | undefined,
  name: string,
  kind: 'from' | 'to' | 'via',
  note?: string | HTMLElement | null,
) =>
  h(
    'li',
    'tl-row tl-place ' + kind,
    tlTime(bold(fmtTime(t))),
    tlRail('', h('i', kind === 'to' ? 'od-pin' : 'od-ring')),
    tlName(h('strong', null, name), typeof note === 'string' ? sm(null, note) : note),
  );
/** "Via · Stay 30 min", under the name of a stop that is on the way anyway. */
function viaLine(...hosts: ViaHost[]) {
  const here = journey.conn?.viaLeftOut
      ? []
      : viasOf(journey.via).filter((v) => ((at) => !!at && hosts.includes(at))(hostOf(v))),
    stay = here.reduce((s, v) => s + v.stayS, 0);
  return here.length ? sm('tl-via', sp(null, 'Via'), stay ? [' · ', sp(null, `Stay ${kDur(stay)}`)] : null) : null;
}
const hostOf = (via: JourneyVia) => viaHost(journey.steps, via, journey.from, journey.dest?.title);
const viaAt = (via: JourneyVia) => viaStep(journey.steps, via.kanteId, viasOf(via).length);
function spareLine({ s, level, extra, short, est, text }: ReturnType<typeof spareOf>) {
  if (level == null) return null;
  const note = short ? ` — less than your ${extra} min extra change time` : est ? ' — the walk is estimated' : '';
  const missed = est
    ? `Change may be missed — about ${Math.max(1, Math.round(-s / 60))} min short`
    : `Missed change — ${kDurExact(-s)} too late`;
  return dv(
    'spare ' + level,
    kIcon(level === 'ok' ? 'check' : 'alert', 15),
    level === 'missed' ? sp(null, bold(missed)) : sp(null, bold(text), note ? sm(null, note) : null),
  );
}
function stepRow(d: JourneyDirection, active: boolean, onClick: () => void) {
  const b = kBtn(
    'step' + (active ? ' active' : '') + ' k-' + d.kind,
    null,
    (e) => {
      const had = document.activeElement === e.currentTarget;
      onClick();
      if (had) focusSel(jBody, '.steps .step[aria-current="step"]');
    },
    sp('step-icon', kIcon(STEP_K[d.kind] || 'walk', 18)),
    sp('step-text', dirText(d)),
    d.from != null && d.to != null ? tagEl('lvl', levelShort(d.from), kIcon('go', 11), levelShort(d.to)) : null,
  );
  return h('li', null, active ? attrs(b, { 'aria-current': 'step' }) : b);
}
function walkExtras(st: JourneyWalkStep | JourneyChangeStep, i: number): HTMLElement[] {
  const views = dv('step-views', ...SLOTS.render('journey.stepViews', (view) => view(st, i))),
    out: HTMLElement[] = views.childNodes.length ? [views] : [];
  const dirs = walkDirections(st),
    expanded = openDirs.has(i) || sheet.focus?.step === i;
  if (dirs.length > 1) {
    out.push(
      focusExpander(
        openDirs,
        i,
        'dirs',
        expanded ? 'Hide directions' : `Walking directions (${dirs.length})`,
        renderSheet,
        i,
        () => {
          if (sheet.focus?.step === i) sheet.focus = null;
        },
      ),
    );
    if (expanded)
      out.push(
        h(
          'ol',
          'steps',
          dirs.map((d, k) => stepRow(d, sheet.focus?.step === i && sheet.focus.dir === k, () => focusDir(i, k))),
        ),
      );
  }
  return out;
}
const waitText = (w: OutsideWait) =>
  w.secs < 120
    ? ''
    : w.refuge
      ? `Wait indoors, ${Math.max(1, Math.round(w.refugeS! / 60))} min away`
      : w.cover === 'indoor'
        ? 'Stop indoors'
        : w.cover === 'under'
          ? 'Stop underground'
          : w.cover === 'roof'
            ? 'Roof at the stop'
            : 'No roof known at the stop';
function walkNotes(st: JourneyWalkStep | JourneyChangeStep, spare: ReturnType<typeof spareOf> | null) {
  const legs = st.engineWalks || [],
    depMs = st.type === 'change' ? liveMs(st.next.from, 'dep') : null;
  const official =
    st.type === 'change'
      ? officialShort(st.t0 != null && depMs != null ? (depMs - st.t0) / 1000 : null, legs.at(-1)?.officialMinS)
      : '';
  const k =
    st.type === 'change' && journey.conn && SETTINGS.prefs().lessOutside
      ? journey.conn.parts.filter(isRide).indexOf(st.next)
      : -1;
  const w = k >= 0 ? outside(journey.conn!)?.waits.find((x) => x.ride === k) : null,
    wait = w && waitText(w);
  const early =
    st.type === 'walk' &&
    !st.final &&
    st.nextRide &&
    !st.reroute &&
    st.t0 != null &&
    !rideCancelled({ parts: [st.nextRide.s] })
      ? earlyText(st.t1, liveMs(st.nextRide.s.from, 'dep'))
      : '';
  const said = journey.conn ? walkAlerts(journey.conn, legs) : [];
  return [
    official ? qLine(!spare || spare.easy, !spare || spare.easy ? 'alert' : null, official) : null,
    wait ? qLine(false, w!.refuge || w!.cover !== 'open' ? 'shelter' : 'temp', sp(null, wait)) : null,
    early ? qLine(false, null, `Leave by ${fmtTime(st.t0)} ${early}`) : null,
    ...said.map((a) =>
      qLine(a.severity > AlertSeverity.INFO, a.severity <= AlertSeverity.INFO ? 'info' : 'alert', sp(null, a.text)),
    ),
    !said.some((a) => a.severity > AlertSeverity.INFO) &&
    st.walks &&
    stepFreeUnknown(st.walks, !!SETTINGS.prefs().stepFree)
      ? qLine(true, 'alert', STEP_FREE_UNKNOWN)
      : null,
  ].filter((x): x is HTMLDivElement => !!x);
}
function ladder(st: JourneyChangeStep, i: number) {
  const n = st.next,
    spare = spareOf(st),
    feats = walkFeatures(st.walks || [], !!SETTINGS.prefs().stepFree);
  const head = withData(
    kBtn(
      'walk-sum',
      null,
      () => goToStep(i),
      h(
        'strong',
        'lad-head',
        'Change to ',
        kBadge(n.line),
        sp('lad-to', kSeen('→ '), kSaid(' to '), nameSpan(n.headsign)),
      ),
      kSaid('. Show on map'),
    ),
    'step',
    i,
  );
  const on =
    feats.text.length || feats.stepFree
      ? qLine(false, null, feats.text.join(', ') || null, feats.stepFree ? tagEl('ok', 'Step-free') : null)
      : null;
  return ladderBlock(
    st,
    i,
    head,
    [...(on ? [on] : []), ...walkNotes(st, spare), ...walkExtras(st, i)],
    !journey.overview && journey.step === i,
    renderBody,
    spare.easy ? null : spareLine(spare),
  );
}
function walkBlock(st: JourneyWalkStep | JourneyChangeStep, i: number) {
  const transfer = st.type === 'change',
    mins = walkMinOf(st),
    secs = mins ? mins * 60 : Math.max(1, st.walkS || 0);
  const pq = (transfer && quayOf(st.prevRide!, 'arr')) as Quay,
    nq = (transfer && quayOf(st.nextRide!, 'dep')) as Quay;
  if (
    transfer &&
    !mins &&
    !st.lines?.length &&
    stopName(st.prev.to) === stopName(st.next.from) &&
    pq.label &&
    pq.word === nq.word &&
    pq.label === nq.label
  )
    return h(
      'li',
      'tl-row tl-walk same',
      tlTime(),
      tlRail('walk'),
      dv('tl-main', h('strong', null, `Change at the same ${nq.word.toLowerCase()}`), spareLine(spareOf(st))),
    );
  const dist = walkDist(st),
    activeWalk = tracking.track?.i === i && !tracking.track.off && gpsOn() && !st.final && !sheet.focus;
  const climb = walkClimb(st),
    lvl = levelChange(st),
    spare = st.type === 'change' ? spareOf(st) : null,
    feats = walkFeatures(st.walks || [], !!SETTINGS.prefs().stepFree);
  const pqMove =
    !mins && transfer && pq.label && nq.label
      ? pq.word === nq.word
        ? `${pq.word} ${pq.label} → ${nq.label}`
        : `${pq.short} ${pq.label} → ${nq.short} ${nq.label}`
      : '';
  const meta = [
    pqMove,
    dist && (!activeWalk || transfer) ? fmtDist(dist) : '',
    climb && climb >= 10 ? `↑ ${climb} m` : '',
    lvl ? lvl.text.replace(/^Go /, '') : '',
    feats.text.join(', '),
    spare?.easy ? spare.text : '',
  ]
    .filter(Boolean)
    .join(' · ');
  const lead = transfer ? 'Change to' : 'Walk to',
    target = walkTarget(st);
  const rest =
    `, ${kDur(secs)}${dist ? ', ' + fmtDist(dist) : ''}${climb ? `, ${climb} m uphill` : ''}` +
    `${feats.text.length ? ', ' + feats.text.join(', ') : ''}${feats.stepFree ? ', step-free' : ''}. Show on map`;
  const line =
    meta || feats.stepFree ? sp('walk-meta', meta || null, feats.stepFree ? tagEl('ok', 'Step-free') : null) : null;
  if (target.name != null) line?.setAttribute('aria-hidden', 'true');
  const sum = withData(
    target.name == null
      ? kBtn(
          'walk-sum',
          `${lead} ${target.words}${rest}`,
          () => goToStep(i),
          h('strong', null, `${lead} ${target.words}`),
          line,
        )
      : kBtn(
          'walk-sum',
          null,
          () => goToStep(i),
          h('strong', null, `${lead} `, nameSpan(target.name)),
          kSaid(rest),
          line,
        ),
    'step',
    i,
  );
  const onward = st.type === 'walk' ? viaSpareOf(journey.steps, i) : null;
  const kind =
    st.type === 'walk' &&
    (st.via === 'to' ? WalkKind.TO_VIA : st.via ? WalkKind.FROM_VIA : st.final ? WalkKind.EGRESS : WalkKind.ACCESS);
  const overWalk =
    kind && journey.conn && KanteJourney.longWalks(journey.conn, st.engineWalks).has(kind)
      ? dv(
          'spare tight',
          kIcon('alert', 15),
          sp(null, bold('Longer than your maximum walk'), sm(null, ` — ${SETTINGS.prefs().maxWalkMin} min`)),
        )
      : null;
  const main = dv(
    'tl-main',
    sum,
    st.type === 'change' && !spare!.easy ? spareLine(spare!) : null,
    onward?.level === 'missed' ? spareLine(onward) : null,
    ...walkNotes(st, spare),
    overWalk,
    ...walkExtras(st, i),
  );
  return h(
    'li',
    'tl-row tl-walk' + (!journey.overview && journey.step === i ? ' active' : ''),
    tlTime(sm(null, kDur(secs))),
    tlRail('walk', kIcon('walk', 18)),
    main,
  );
}
function standCard(st: JourneyRideStep, i: number) {
  const q = quayOf(st, 'dep'),
    edge = q.edge,
    bearing = q.travel,
    next = st.s.stops[1] && stopName(st.s.stops[1]);
  const side = edge?.side ? cap(edge.side) : '',
    level = edge?.level ? `Level ${levelShort(edge.level)}` : '';
  const acc = SETTINGS.prefs().stepFree && st.s.from.quay?.access ? (ACCESS[st.s.from.quay.access] ?? null) : null;
  const compass =
    next && bearing != null
      ? attrs(sp('stand-compass', kIcon('arrow', 14)), {
          role: 'img',
          'aria-label': `Leaves towards the ${compassWord(bearing)}`,
        })
      : null;
  if (compass) compass.style.transform = `rotate(${bearing}deg)`;
  const nextEl = next ? Object.assign(h('b', 'stop-name', slashBreaks(next)), { translate: false }) : null;
  const info = sp(
    'stand-info',
    side ? sp('stand-side', side) : null,
    q.sectors || level || acc
      ? sp(
          'stand-tags',
          q.sectors
            ? tagEl(
                'strong',
                `${q.sectors.replace(/[^A-Za-z0-9]/g, '').length === 1 ? 'Sector' : 'Sectors'} `,
                nameSpan(q.sectors),
              )
            : null,
          level ? tagEl('', level) : null,
          acc ? tagEl(acc.ok ? 'ok' : 'warn', acc.text) : null,
        )
      : null,
    nextEl ? sp('stand-dir', compass, sp(null, 'Then stops at ', nextEl)) : null,
    q.planned
      ? sp('stand-note warn', kIcon('alert', 16), `Changed today: ${q.word} ${q.label} (was ${q.planned})`)
      : null,
    !edge ? sp('stand-note', kIcon('info', 16), 'Platform or bay unknown. Map pin shows the stop.') : null,
  );
  return info.childNodes.length
    ? withData(
        Object.assign(
          kBtn('stand', null, () => showQuay(i), info, kIcon('map', 18, 'stand-go')),
          { title: 'Show on map' },
        ),
        'step',
        i,
      )
    : null;
}
const copyCard = (c: Pick<JourneyCopy, 'rides'>, head: string) =>
  dv(
    'jcopy',
    h('p', 'jcopy-head', head),
    h(
      'ol',
      'jcopy-list',
      c.rides.map((r) =>
        h(
          'li',
          null,
          sp(null, bold(r.dep), ' ', bold(r.line), ' from ', nameSpan(r.from), r.fromAt ? `, ${r.fromAt}` : ''),
          sp(null, bold(r.arr), ' at ', nameSpan(r.to), r.toAt ? `, ${r.toAt}` : ''),
        ),
      ),
    ),
  );
const sentCard = ({ schedule: { rides } }: SentTimetable) => {
  const at = (label: string) => label && `${/^\d/.test(label) ? 'Platform' : 'Bay'} ${label}`;
  return copyCard(
    {
      rides: rides.map((r) => ({
        dep: fmtTime(r.dep * 1000),
        line: r.line,
        from: r.from.name,
        fromAt: at(r.from.platform),
        arr: fmtTime(r.arr * 1000),
        to: r.to.name,
        toAt: at(r.to.platform),
      })),
    },
    `The timetable as it was shared · ${swissDayLabel(rides[0].dep * 1000, nowMs())}`,
  );
};
const callTime = (
  stop: StopCall,
  which: StopTime,
  strong?: boolean,
  t = liveMs(stop, which) || liveMs(stop, which === 'dep' ? 'arr' : 'dep'),
) => (t ? tlTime(strong ? bold(fmtTime(t)) : sp(null, fmtTime(t)), kDelay(lateMin(stop, which))) : tlTime());
function rideLine(st: JourneyRideStep, i: number) {
  const j = st.s.line,
    on = followsRide(st.s),
    head = attrs(sp('ride-head', slashBreaks(st.s.headsign)), { translate: 'no' });
  const cue = attrs(sp('follow-cue', on ? 'Following' : 'Track live'), { 'aria-hidden': 'true' });
  return withData(
    attrs(
      kBtn(
        'ride-line follow' + (on ? ' on' : ''),
        null,
        () => toggleRide(i),
        kSaid('Follow '),
        kBadge(j, 'lg'),
        kIcon('go', 14),
        kSaid(' to '),
        sp('ride-target', head, cue),
        kSaid(' on the map'),
      ),
      { 'aria-pressed': String(on) },
    ),
    'followStep',
    i,
  );
}
const boardingDetails = (
  st: JourneyRideStep,
  i: number,
  stand: HTMLElement | false | null,
  train: boolean,
  key = 'boarding-' + i,
) =>
  dv(
    'boarding-details',
    focusExpander(openStops, key, 'boarding', train ? 'Platform & coaches' : 'Where to board', renderBody, i),
    openStops.has(key) && stand,
    openStops.has(key) && train ? boardingStrip(st) : null,
  );
function meetLine(s: JourneyRide): Kid[] {
  const m = meetingOf(journey.conn),
    i = m ? s.legs.findIndex((l) => l.tripId === m.tripId) : -1;
  return i < 0 ? [] : [qLine(false, 'join', sp(null, 'Together from'), nameSpan(m!.stop), bold(fmtTime(m!.at)))];
}
export const canJoin = () =>
  !!journey.conn &&
  (!journey.join || journey.join.asking) &&
  !journey.via &&
  journey.steps.some((st) => st.type === 'ride') &&
  journeyEnd() > nowMs() &&
  !isFollowing();
const joinBtn = (cls = 'pill-btn') => kBtn(cls, null, joinTrip, kIcon('join', 18), 'Join this trip');
function rideBlock(st: JourneyRideStep, i: number) {
  const s = st.s,
    j = s.line,
    mode = modeOf(j.category),
    list = s.stops;
  const before = ladderAt(journey.steps, i - 1),
    after = ladderAt(journey.steps, i + 1),
    [lo, hi] = ownStops(s, before, after);
  const t0 = before ? liveMs(before.at(-1)!.board, 'dep') : st.t0,
    t1 = after ? liveMs(after[0].alight, 'arr') : st.t1;
  const aboard = isOnboard(journey.conn) && rideSteps()[0] === st,
    li = lineVars(h('li', 'tl-ride' + (before ? ' from-ladder' : '') + (after ? ' into-ladder' : '')), j);
  if (!before)
    li.append(
      tlRow(
        'board',
        aboard ? tlTime(bold('Now')) : callTime(s.from, 'dep', true),
        tlRail('ride first', h('i', 'tl-node', kIcon(MODE_K[mode] || 'bus', 15))),
        aboard
          ? tlName(
              h('strong', null, 'Already on ', kBadge(j)),
              sm('tl-cue', 'since ', nameSpan(stopName(s.from))),
              viaLine(`board ${i}`),
            )
          : tlName(h('strong', null, slashBreaks(stopName(s.from))), viaLine(`board ${i}`)),
        aboard ? null : kPlat(quayOf(st, 'dep')),
      ),
    );
  const trouble = rideTrouble(s),
    headway = headwayText(s);
  const split = trainSplit(s.legs);
  const turns = continuesAs(s, (l) => lineLabel(KanteJourney.line(l.line, l.headsign))).map((l) => ({
    split: l === split?.next,
    k: s.seqIdx[s.legs.indexOf(l)].get(l.from!.seq) ?? -1,
    line: KanteJourney.line(l.line, l.headsign),
    to: l.headsign,
  }));
  const viaKs = viasOf(journey.via).flatMap((v) =>
    ((vs) => (vs && vs.i === i && vs.k && vs.k < list.length - 1 ? [vs.k] : []))(viaAt(v)),
  );
  const shown = turns.filter((t) => t.k >= lo && t.k < hi),
    goesOn = turns.filter((t) => !shown.includes(t));
  const lineAt = (k: number) => turns.filter((t) => t.k <= k).pop()?.line || j;
  const asLine = <E extends HTMLElement>(row: E, k: number) => (lineAt(k) === j ? row : lineVars(row, lineAt(k)));
  const partKey = (n: number) => (n ? `${i}.${n}` : i);
  const part = (n: number) => {
    const a = n ? shown[n - 1].k + 1 : lo,
      b = n < shown.length ? shown[n].k : hi,
      key = partKey(n),
      open = openStops.has(key);
    const count = b - a + (n < shown.length || !(before || after) ? 1 : 0);
    const from = n ? liveMs(list[shown[n - 1].k], 'dep') : t0,
      to = n < shown.length ? liveMs(list[shown[n].k], 'arr') : t1;
    const dur = kDur(Math.max(0, ((to || 0) - (from || 0)) / 1000));
    const sum =
      b > a
        ? focusExpander(openStops, key, 'stops', `${count} ${count === 1 ? 'stop' : 'stops'} · ${dur}`)
        : sp('quiet-line', count ? `Non-stop · ${dur}` : dur);
    const rows = open
      ? list
          .slice(a, b)
          .map((stop, m) =>
            asLine(
              tlRow(
                'mid' + (viaKs.includes(a + m) ? ' via' : ''),
                tlTime(sp(null, fmtTime(callAt(stop)))),
                tlRail('ride', h('i', 'tl-stopdot')),
                tlName(slashBreaks(stopName(stop)), viaKs.includes(a + m) ? sm('tl-via', ' Via') : null),
                stop.onRequest ? sm('tl-note', 'On request') : null,
              ),
              a + m,
            ),
          )
      : [];
    return { sum, rows };
  };
  const first = part(0),
    liveTag =
      hasForecast(s.from, 'dep') || hasForecast(s.to, 'arr') ? null : sp('live-tag', kIcon('clock', 12), 'Timetable');
  const boarding = !aboard && i >= firstUnboarded,
    stand = boarding && standCard(st, i),
    train = boarding && mode === 'train';
  const q = quayOf(st, 'dep'),
    access = SETTINGS.prefs().stepFree && s.from.quay?.access,
    warning = q.planned || !q.edge || (access && !ACCESS[access]?.ok);
  li.append(
    tlRow(
      '',
      tlTime(),
      tlRail('ride'),
      dv(
        'tl-main',
        trouble
          ? dv(
              'spare missed',
              kIcon('alert', 15),
              trouble === 'cancelled' ? bold('Cancelled') : bold('No longer stops at ', nameSpan(stopName(s[trouble]))),
            )
          : null,
        rideLine(st, i),
        split && !trouble
          ? qLine(
              true,
              'alert',
              sp(
                'train-split',
                boarding ? 'Board the section for ' : 'Stay in the section for ',
                bold(nameSpan(split.destination)),
                '. ',
                sp(null, 'Train splits at ', nameSpan(split.at)),
                '.',
              ),
            )
          : null,
        warning ? stand : null,
        goesOn
          .filter((g) => !g.split)
          .map((g) =>
            qLine(
              false,
              null,
              sp(null, 'Stay on board, it goes on as'),
              kBadge(g.line),
              kIcon('go', 12),
              nameSpan(g.to),
            ),
          ),
        // (said by the row where it goes on as another line there, or by its stop once those are open)
        ...viaKs
          .filter(
            (k) =>
              !shown.some((t) => t.k === k) &&
              !(k >= lo && k < hi && openStops.has(partKey(shown.filter((t) => t.k < k).length))),
          )
          .map((k) =>
            qLine(false, 'stay', sp(null, 'Via'), nameSpan(stopName(list[k])), bold(fmtTime(callAt(list[k])))),
          ),
        ...meetLine(s),
        boarding && headway ? qLine(false, 'clock', headway) : null,
        dv('ride-sum', first.sum, liveTag),
        train || (stand && !warning) ? boardingDetails(st, i, !warning && stand, train) : null,
        !boarding ? null : rideWays(st, i, !journey.steps.slice(i + 1).some((x) => x.type === 'ride'), renderBody),
      ),
    ),
    ...first.rows,
  );
  shown.forEach((t, n) => {
    const next = part(n + 1),
      head = attrs(sp('ride-head', slashBreaks(t.to)), { translate: 'no' });
    li.append(
      lineVars(
        tlRow(
          'turn',
          callTime(list[t.k], 'arr', true),
          lineVars(tlRail('ride turn', h('i', 'tl-stay', kIcon('stay', 15))), lineAt(t.k - 1)),
          tlName(
            h('strong', 'stay-head', sp(null, 'Stay on board')),
            sp('stay-at', t.split ? 'Train splits at ' : 'at ', bold(nameSpan(stopName(list[t.k])))),
            viaKs.includes(t.k) ? sm('tl-via', 'Via') : null,
          ),
        ),
        t.line,
      ),
      lineVars(
        tlRow(
          '',
          tlTime(),
          tlRail('ride'),
          dv(
            'tl-main',
            dv('ride-line follow then', kBadge(t.line, 'lg'), kIcon('go', 14), head),
            dv('ride-sum', next.sum),
          ),
        ),
        t.line,
      ),
      ...next.rows,
    );
  });
  if (!after)
    li.append(
      asLine(
        tlRow(
          'alight',
          callTime(s.to, 'arr', true),
          tlRail('ride last', h('i', 'tl-enddot')),
          tlName(sm('tl-cue', 'Get off at'), h('strong', null, slashBreaks(stopName(s.to))), viaLine(`alight ${i}`)),
          kPlat(quayOf(st, 'arr')),
        ),
        list.length - 1,
      ),
    );
  return li;
}
function buildBody() {
  if (journey.list && journey.options) return listBody();
  const frag = document.createDocumentFragment(),
    shared = journey.shared;
  const notice = (cls: string, ...kids: Kids[]) =>
    h('p', cls ? 'notice ' + cls : 'notice', kIcon('alert', 16), sp(null, ...kids));
  if (shared) {
    const said =
      !journey.conn && shared.description
        ? nameSpan(shared.description)
        : sp(null, journey.conn ? journeyHeadline() : sharedWhen(shared));
    frag.append(
      dv(
        'shared-summary',
        h('strong', null, 'Shared journey'),
        said,
        shared.to.subtitle ? nameSpan(shared.to.subtitle) : null,
        canJoin() ? joinBtn('pill-btn join-btn') : null,
      ),
    );
  }
  if (!journey.conn) {
    const sent = sheet.retry && sentTimetable();
    if (shared)
      frag.append(
        dv(
          'shared-acts',
          journey.options
            ? kBtn(
                'pill-btn',
                null,
                () => {
                  const opts = journey.options;
                  if (!opts) return;
                  Object.assign(journey, {
                    shared: null,
                    list: optionCount() > 1,
                    tab: opts.best === opts.walk ? 'walk' : 'pt',
                  });
                  showOption(opts.best);
                },
                'See available routes',
              )
            : null,
          kBtn('pill-btn', null, shareJourney, kIcon('share', 18), 'Share journey'),
        ),
        ...(sent ? [sentCard(sent)] : []),
      );
    else if (sheet.msg === 'Finding a connection…') frag.append(...Array.from({ length: 4 }, () => dv('skeleton')));
    else if (journey.dest) {
      const copy = sheet.retry && copyFor(journey.dest.title);
      const node = sent
        ? sentCard(sent)
        : copy
          ? copyCard(copy, `Your journey as it was at ${fmtTime(copy.at)}`)
          : !sheet.retry && onboardCard();
      if (node) frag.append(node);
    }
    return frag;
  }
  if (optionCount() < 2) {
    const ob =
      !isOnboard(journey.conn) || !['idle', 'chosen'].includes(onboardState().kind)
        ? onboardCard()
        : canOnboard()
          ? kBtn('ob-link', null, findOnboard, 'Not this vehicle?')
          : null;
    if (ob) frag.append(ob);
  }
  if (!journey.overview && !sheet.focus)
    frag.append(kBtn('pill-btn overview-btn', null, overview, kIcon('map', 16), 'Show full journey'));
  for (const a of topAlerts(journey.conn)) frag.append(notice(String(a.severity), a.text));
  const back = wayBack();
  if (back?.late) frag.append(notice('', `You arrive after the last way home from there (${fmtTime(back.t)}).`));
  const conn = journey.conn,
    vias = (conn.viaLeftOut ? [] : viasOf(journey.via)).map((via) => ({
      via,
      vs: viaAt(via),
      own: !hostOf(via),
      va: viaArrival(journey.steps, via.kanteId, via.stayS, undefined, undefined, viasOf(via).length),
    })),
    tl = h('ol', 'tl');
  for (const { via, vs } of vias)
    if (!vs) frag.append(notice('', 'No longer goes through ', h('b', 'stop-name', via.title)));
  const ends = (at: 'start' | 'end') =>
    SLOTS.render('journey.ends', (rows) =>
      rows({ conn, at, time: at === 'start' ? journeyStart() : journeyEnd() }),
    ).flat();
  tl.append(
    ...ends('start'),
    journey.steps[0]?.type === 'walk' ? placeRow(journey.steps[0].t0, journey.from, 'from', viaLine('start')) : '',
  );
  journey.steps.forEach((st, i) => {
    const viaRows = (at: 'before' | 'after') =>
      vias
        .filter((v) => v.own)
        .flatMap(({ via, vs, va }) => {
          // (one on a stop's own row has none)
          const walkedTo = st.type === 'change' && !!st.walkMin && st.prev.to?.quay?.stationId !== via.kanteId;
          const end =
            !vs || vs.i !== i
              ? null
              : vs.walk
                ? vs.walk === 'to'
                  ? 'after'
                  : 'before'
                : vs.k == null
                  ? walkedTo
                    ? 'after'
                    : 'before'
                  : vs.k === 0
                    ? 'before'
                    : st.type === 'ride' && vs.k === st.s.stops.length - 1
                      ? 'after'
                      : null;
          return end === at
            ? [
                placeRow(
                  va ? va.t : end === 'after' ? st.t1 : st.t0,
                  via.title,
                  'via',
                  via.stayS ? `Via · stay at least ${kDur(via.stayS)}` : 'Via',
                ),
              ]
            : [];
        });
    const row =
      st.type === 'ride'
        ? rideBlock(st, i)
        : st.type === 'change' && ladderOf(st).length
          ? ladder(st, i)
          : st.type === 'walk' || st.type === 'change'
            ? walkBlock(st, i)
            : null;
    if (row && TRIP.look) row.dataset.at = String(i);
    tl.append(...viaRows('before'), row ?? '', ...viaRows('after'));
  });
  const last = journey.steps.findLast((st) => st.type !== 'arrive');
  if (last?.type === 'walk' && last.final)
    tl.append(placeRow(journeyEnd(), journey.dest ? journey.dest.title : 'Destination', 'to', viaLine('end')));
  tl.append(...ends('end'));
  frag.append(tl);
  if (back && !back.late)
    frag.append(qLine(false, 'shelter', sp(null, 'Last way home from there'), bold(`Leave by ${fmtTime(back.t)}`)));
  return (frag.append(dv('sheet-end')), frag);
}
let bodyFor: JourneyOptions | null = null;
/** What each item of the list on show was built from. The page's own HTML is no measure: the translator has changed it since. */
interface Built {
  html: string;
  conn?: Journey;
  options: JourneyOptions;
  slots: number;
}
const builtFrom = new WeakMap<Node, Built>(),
  rowConn = new WeakMap<Node, Journey>();
const buttonsOf = (el: Element) =>
  el.matches('button') ? [el as HTMLButtonElement] : [...el.querySelectorAll('button')];
const isRows = (el: Element) => el.classList.contains('journeys');
const sameBuild = (a: Built | undefined, b: Built) =>
  a?.html === b.html && a.conn === b.conn && a.options === b.options && a.slots === b.slots;
/** Makes the list's items those of `fresh`: one built from the same stays as it is, and a replaced one passes the focus on. True if any changed. */
function updateItems(parent: Element, fresh: Element[], options: JourneyOptions): boolean {
  const old = [...parent.childNodes];
  let from = 0,
    changed = false;
  const items = fresh.map((el) => {
    const rows = isRows(el) ? [...el.children] : null; // (compared one by one)
    const now: Built = { html: rows ? 'rows' : el.outerHTML, conn: rowConn.get(el), options, slots: SLOTS.version };
    const at = old.findIndex((o, n) => n >= from && sameBuild(builtFrom.get(o), now));
    const item = at < 0 ? el : (old[at] as Element);
    if (at < 0) builtFrom.set(el, now);
    else from = at + 1;
    if (rows && at < 0) el.replaceChildren();
    if (rows && updateItems(item, rows, options)) changed = true;
    return item;
  });
  const active = document.activeElement,
    gone = old.filter((o) => !items.includes(o as Element)),
    had = gone.find((o) => o.contains(active)) as Element | undefined;
  const nth = had ? buttonsOf(had).indexOf(active as HTMLButtonElement) : -1;
  gone.forEach((o) => o.remove());
  items.forEach((el, n) => {
    if (parent.childNodes[n] === el) return;
    n ? items[n - 1].after(el) : parent.prepend(el);
    changed = true;
  });
  const next =
    nth < 0
      ? null
      : items.find(
          (el) =>
            !old.includes(el) &&
            (rowConn.has(had!) ? rowConn.get(el) === rowConn.get(had!) : el.className === had!.className),
        );
  if (next) buttonsOf(next)[nth]?.focus({ preventScroll: true });
  return changed || gone.length > 0;
}
let pressed = false,
  owed = false,
  releaseTimer = 0;
function release() {
  clearTimeout(releaseTimer);
  pressed = false;
  if (owed) setTimeout(refreshList);
}
function renderBody(): void {
  if (sheetPage.draw?.()) return jBody.replaceChildren();
  const options = journey.list ? journey.options : null,
    shown = jBody.querySelector('.sheet-content');
  // A finger down on the list: replacing its row now would lose the tap.
  if (options && pressed && [...(shown?.children || [])].some((el) => builtFrom.get(el)?.options === options)) {
    owed = true;
    return;
  }
  owed = false;
  if (!sheet.focus) jBody.style.paddingBottom = '';
  const sc = sheetDetent === 'full' ? journeyEl : jBody,
    top = sc.scrollTop,
    content = shown || dv('sheet-content');
  if (!options) content.replaceChildren(buildBody()), TRIP.look?.body(content);
  else if (!updateItems(content, [...buildBody().children], options) && options === bodyFor && shown) return;
  if (!content.isConnected) jBody.append(content);
  sc.scrollTop = options && options !== bodyFor ? 0 : top;
  if (journey.list) bodyFor = journey.options;
}
let ticketFoot: {
  conn: Journey;
  tracking: boolean;
  following: boolean;
  slots: number;
  via: string | false;
  bar: HTMLElement;
  refresh?: () => void;
} | null = null;
export function renderFoot() {
  if (!journey.conn || journey.list) {
    jBody.querySelector('.trip-extras')?.remove();
    return ((ticketFoot = null), jFoot.replaceChildren());
  }
  if (TRIP.look) return ((ticketFoot = null), TRIP.look.foot());
  const trackingOn = SETTINGS.prefs().fareTracking,
    following = isFollowing(),
    slots = SLOTS.version,
    via = !journey.via?.next && (journey.via ? 'Change the via stop' : 'Add a via stop');
  if (
    ticketFoot?.conn === journey.conn &&
    ticketFoot.tracking === trackingOn &&
    ticketFoot.following === following &&
    ticketFoot.slots === slots &&
    ticketFoot.via === via &&
    ticketFoot.bar.isConnected
  )
    return refreshSave();
  const ticket = ticketLink(),
    pricing = fareRow(!!ticket),
    previous = jBody.querySelector<HTMLElement>('.trip-extras');
  const extras = Object.assign(
    dv(
      'trip-extras',
      SLOTS.render('journey.actions', (action) => action()),
      following ? ticket : null,
      following && via ? kBtn('pill-btn', null, () => (setDetent('low'), openVia()), via) : null,
      canJoin() && !journey.shared ? joinBtn() : null,
      kBtn('pill-btn', 'Share journey', shareJourney, kIcon('share', 18), 'Share'),
      saveButton(),
      pricing?.row,
      pricing?.form,
    ),
    {
      id: 'tripExtras',
      hidden: !previous || previous.hidden || ticketFoot?.following !== following || ticketFoot?.conn !== journey.conn,
    },
  );
  const more = attrs(
    kBtn(
      'round-btn trip-more',
      'More journey options',
      () => {
        extras.hidden = !extras.hidden;
        more.setAttribute('aria-expanded', String(!extras.hidden));
        if (!extras.hidden) {
          resetSheetScroll();
          snapJourneySheet('full');
        }
      },
      kIcon('more'),
    ),
    { 'aria-controls': extras.id, 'aria-expanded': String(!extras.hidden) },
  );
  const navBtn = following
    ? kBtn('pill-btn recenter', 'Back to where you are', startFollowing, kIcon('nav', 18), 'Recenter')
    : kBtn('pill-btn start', null, startFollowing, kIcon('nav', 18), 'Start');
  const bar = dv(
    'actionbar',
    following
      ? kBtn(
          'pill-btn',
          'Stop following the trip',
          () => (followLayer.isOpen() ? followLayer.close() : setFollowing(false)),
          'Stop',
        )
      : null,
    navBtn,
    following ? null : ticket,
    more,
  );
  const old = ticketFoot?.bar.isConnected ? ticketFoot.bar : null,
    active = document.activeElement,
    turned = !!ticketFoot && ticketFoot.following !== following;
  const focused =
    old && active instanceof HTMLElement && old.contains(active)
      ? [...old.querySelectorAll('button, a')].indexOf(active)
      : -1;
  previous?.remove();
  jBody.prepend(extras);
  jFoot.replaceChildren(bar);
  ticketFoot = { conn: journey.conn, tracking: trackingOn, following, slots, via, bar, refresh: pricing?.refresh };
  const all =
    focused >= 0 && (!document.activeElement || document.activeElement === document.body)
      ? bar.querySelectorAll<HTMLElement>('button, a')
      : [];
  all[turned ? 0 : Math.min(focused, all.length - 1)]?.focus({ preventScroll: true });
}
export function renderSheet() {
  for (const fn of [() => renderHead(true), renderBody, renderFoot]) fn();
  if (!document.body.classList.contains('journey-mode')) return;
  if (!journey.conn && sheetDetent === 'low' && jBody.querySelector('.jcopy'))
    placeSheet(overSearch() ? 'full' : 'mid', true);
  else if (sheetDetent === 'low') placeSheet('low', true);
}
let sheetQueued = false,
  timesQueued = false;
export function queueSheet(times?: boolean) {
  if (times) timesQueued = true;
  if (sheetQueued) return;
  sheetQueued = true;
  requestAnimationFrame(() => {
    const t = timesQueued;
    sheetQueued = timesQueued = false;
    if (!journey.conn) return;
    renderHead();
    renderBody();
    if (!t) return;
    for (const fn of [updatePillTimes, renderBar, renderFoot]) fn();
  });
}
export {
  buildBody,
  buildChain,
  buildHead,
  changesText,
  connSecs,
  joinRow,
  leavePhrase,
  outside,
  rowConn,
  rowSpares,
  setJourneyTab,
  spanOf,
  stepsOf,
  updateItems,
}; // for the new look's page
export function start() {
  jBody.addEventListener('pointerdown', (e) => {
    if (e.button) return;
    clearTimeout(releaseTimer);
    pressed = true;
  });
  for (const t of ['pointerup', 'pointercancel'])
    window.addEventListener(t, () => {
      if (pressed) releaseTimer = window.setTimeout(release, 300);
    }); // (the click comes after)
  jBody.addEventListener('click', release, true);
  for (const t of ['contextmenu', 'blur']) window.addEventListener(t, release); // (the pointer's end may never be told)
  PRICING_HISTORY.onChange(() => {
    if (!ticketFoot?.bar.isConnected) return;
    renderFoot();
    ticketFoot?.refresh?.();
  });
  SLOTS.onChange(
    ['journey.stepViews', 'journey.actions', 'journey.fare', 'journey.optionRows', 'journey.ends', 'journey.span'],
    () => journey.conn && queueSheet(true),
  );
}
