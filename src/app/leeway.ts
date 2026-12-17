// ---- The leeway in a journey (the engine's alternatives.rs): the other ways to do a ride, and the stops where a
// change works. Each keeps the rest of the journey as it is.
//
// Shown a step at a time, so that a journey reads as simply as before: nothing in the list of journeys (the engine
// already folds a journey that is only another way of one beside it into that one); under a ride one quiet line that
// says what else would do ("Or [6] [10] [Polybahn] · walk"), a tap lists them with their times. A change whose two
// rides share a stretch is drawn as a ladder (ladderBlock()): the two lines side by side over the stops they share, an
// interchange at each stop where the change works, folded to the planned one when it works at more than two.
import { h, kBadge, kBtn, kIcon, nameSpan, openWays } from './sheet.ts';
import { fmtTime, kDur, lineLabel, lineVars, liveMs, stopName, type JourneyChangeStep, type JourneyRideStep, type LineLike } from './journey-steps.ts';
import { KanteJourney, type JourneyRide } from '../engine-journey.ts';
import type { ChangeStop, Line, OtherWay, StopCall } from '../kante-api.ts';

const ms = (unix: number) => unix * 1000;
const spareText = (s: number) => (s < 0 ? 'too late' : s < 60 ? 'tight' : `${Math.floor(s / 60)} min to spare`);

/** Another way to do a ride, as a row shows it. ride: another vehicle; stay: stay on the ride before to `alight` and
 *  walk from there (`line`: that ride's); walk: walk. */
interface Way { kind: 'ride' | 'stay' | 'walk'; line?: Line; headsign?: string; board?: StopCall; alight?: StopCall; walkS: number; dep: number; arr: number }
const wayOf = (w: OtherWay): Way => {
  const base = { walkS: w.walkS, dep: w.dep, arr: w.arr };
  if (w.way.case === 'ride') { const v = w.way.value; return { ...base, kind: 'ride', line: v.line, headsign: v.headsign, board: v.board, alight: v.alight }; }
  if (w.way.case === 'stay') { const v = w.way.value; return { ...base, kind: 'stay', line: v.line, headsign: v.headsign, alight: v.alight }; }
  return { ...base, kind: 'walk' };
};
/** The ride's other ways; none for a ride you stay seated on into the next (the engine has none for those). */
export const otherWaysOf = (st: JourneyRideStep): Way[] => (st.s.legs.length === 1 ? (st.s.legs[0].otherWays || []).map(wayOf) : []);
/** A stop two rides of a change share (both calls known). */
type Shared = ChangeStop & { alight: StopCall; board: StopCall };
/** The stops the two rides of a change share, in the first ride's order, those where it does not work included: a
 *  ladder, when it works at two of them (the planned one counted), or when the planned change is at one boarding
 *  point (no walk: the two lines side by side). Empty otherwise. */
export function ladderOf(st: JourneyChangeStep): Shared[] {
  const all = (st.prev.legs[st.prev.legs.length - 1].changeStops || []).filter((c): c is Shared => !!c.alight && !!c.board);
  const works = all.filter((c) => c.planned || c.spareS >= 0).length;
  return works > 1 || all.some((c) => c.planned && c.walkS === 0) ? all : [];
}
/** The ladders at a ride's two ends (the changes before and after it, when drawn as ladders). */
export function laddersAround(steps: { type: string }[], i: number) {
  const at = (k: number) => (steps[k] && steps[k].type === 'change' ? ladderOf(steps[k] as JourneyChangeStep) : []);
  const before = at(i - 1), after = at(i + 1);
  return { before: before.length ? before : null, after: after.length ? after : null };
}
/** Which of a ride's stops between boarding and getting off are its own to list: [from, to) in `stops`, less those a
 *  ladder at either end draws (the shared stops are the ladder's rows). */
export function ownStops(s: JourneyRide, before: Shared[] | null, after: Shared[] | null): [number, number] {
  const n = s.stops.length;
  let lo = 1, hi = n - 1;
  if (before) lo = Math.max(lo, (s.seqIdx[0].get(before[before.length - 1].board.seq) ?? 0) + 1);
  if (after) hi = Math.min(hi, s.seqIdx[s.legs.length - 1].get(after[0].alight.seq) ?? hi);
  return [lo, Math.max(lo, hi)];
}

/** A line's departures between the same two stops, or the stay or the walk: one row each. */
interface WayGroup { key: string; ways: Way[] }
function groups(ways: Way[]): WayGroup[] {
  const out: WayGroup[] = [];
  for (const w of ways) {
    const key = w.kind === 'ride' ? `ride|${w.line!.category}|${w.line!.name}|${w.board ? stopName(w.board) : ''}|${w.alight ? stopName(w.alight) : ''}` : w.kind;
    const g = out.find((x) => x.key === key);
    if (g) g.ways.push(w);
    else out.push({ key, ways: [w] });
  }
  return out;
}
const badgeOf = (w: Way) => kBadge(KanteJourney.line(w.line!, w.headsign || ''));
/** What a row says, with " · " between (its stops' names as written: nameSpan()). */
const dotted = (parts: (Node | string)[]) => parts.filter(Boolean).flatMap((p, k) => (k ? [' · ', p] : [p]));

function toggle(key: string, rerender: () => void, ...kids: (Node | string | null)[]) {
  const open = openWays.has(key);
  const b = kBtn('expander leeway', null, () => {
    if (open) openWays.delete(key);
    else openWays.add(key);
    rerender();
  }, kIcon(open ? 'up' : 'down', 16), ...kids);
  b.setAttribute('aria-expanded', String(open));
  return b;
}

function wayRow(g: WayGroup, last: boolean, nextDep: number | null) {
  const w = g.ways[0];
  // when each gets you there, or the time it leaves for the next ride
  const endOf = (x: Way) => (last ? `there ${fmtTime(ms(x.arr))}` : nextDep != null ? spareText(nextDep - x.arr) : '');
  const end = endOf(w);
  const onFoot = w.walkS >= 60 ? `${kDur(w.walkS)} on foot` : '';
  let head: (Node | string | null)[], meta: (Node | string)[];
  if (w.kind === 'ride') {
    head = [badgeOf(w), h('b', null, fmtTime(ms(w.dep)))];
    const later = g.ways.slice(1).map((x) => `${fmtTime(ms(x.dep))} (${endOf(x)})`);
    meta = [h('span', null, nameSpan(stopName(w.board!)), ' → ', nameSpan(stopName(w.alight!))), onFoot, end, later.length ? `also ${later.join(', ')}` : ''];
    return h('li', 'way', h('div', 'way-head', ...head), h('div', 'way-meta', dotted(meta)));
  } else if (w.kind === 'stay') {
    head = [badgeOf(w), h('b', null, 'Stay on to ', nameSpan(stopName(w.alight!)))];
    meta = [onFoot ? `then ${onFoot}` : ''];
  } else {
    head = [kIcon('walk', 16), h('b', null, `Walk ${kDur(w.walkS)}`)];
    meta = [];
  }
  return h('li', 'way', h('div', 'way-head', ...head), h('div', 'way-meta', dotted([...meta, end])));
}

/** Under a ride: its other ways, closed at first. */
export function rideWays(st: JourneyRideStep, i: number, last: boolean, rerender: () => void) {
  const ways = otherWaysOf(st);
  if (!ways.length) return null;
  const key = 'w' + i;
  const gs = groups(ways);
  // what there is, in a line: the lines' badges (each once), and the walk
  const seen = new Set<string>();
  const marks: (Node | string)[] = [];
  for (const g of gs) {
    const w = g.ways[0];
    if (w.kind === 'walk') continue;
    const id = `${w.line!.category}|${w.line!.name}`;
    if (seen.has(id) || seen.size >= 4) continue;
    seen.add(id);
    marks.push(badgeOf(w));
  }
  const walk = gs.some((g) => g.key === 'walk');
  const btn = toggle(key, rerender, h('span', null, 'Or'), ...marks, walk ? h('span', null, marks.length ? '· walk' : 'walk') : null);
  if (!openWays.has(key)) return btn;
  const nextDep = st.nextRide ? liveMs(st.nextRide.s.from, 'dep') : null;
  return h('div', 'leeway-box', btn,
    h('p', 'ways-note', last ? 'Each gets you there about as soon' : 'Each still makes the next connection'),
    h('ol', 'ways', gs.map((g) => wayRow(g, last, nextDep != null ? nextDep / 1000 : null))));
}

/** Under a change: the other stops where it works, closed at first. */
// ---- The ladder: a change whose two rides share a stretch

type Lane = { line: LineLike; kind: 'full' | 'in' | 'out' | 'end'; dot?: boolean } | null;
const lane = (l: Lane, n: number) => (l ? lineVars(h('i', `lad-lane l${n} ${l.kind}`, l.dot ? h('i', 'tl-stopdot') : null), l.line) : null);
function ladRow(time: string, lanes: [Lane, Lane], main: (Node | string | null)[], cls = '', swap: string | null = null) {
  return h('div', 'lad-row' + (cls ? ' ' + cls : ''), h('span', 'tl-time', time ? h('b', null, time) : null),
    h('span', 'lad-rails', lane(lanes[0], 0), lane(lanes[1], 1), swap ? h('i', 'lad-swap ' + swap) : null),
    h('div', 'lad-main', ...main));
}

/** A change drawn as a ladder (ladderOf()): the first ride's line on the left, the second's beside it from where they
 *  meet, an interchange at each shared stop where the change works (the planned one outlined), and the second line
 *  curving into the column the rides keep. `head`: the change's own button (to show it on the map); `extras`: what
 *  the change's step has beside (walking directions, other views); `warn`: a tight or missed planned change's own
 *  line, under its row (which then leaves the time to spare to it). */
export function ladderBlock(st: JourneyChangeStep, i: number, head: Node, extras: Node[], active: boolean, rerender: () => void, warn: Node | null = null) {
  const ladder = ladderOf(st);
  // (a ride whose vehicle goes on as another line meets the ladder as the line its last trip is)
  const a = st.prev, b = st.next, aLeg = a.legs[a.legs.length - 1], lb = b.line;
  const la = a.legs.length > 1 ? KanteJourney.line(aLeg.line, aLeg.headsign) : a.line, aTo = aLeg.headsign;
  const works = ladder.filter((c) => c.planned || c.spareS >= 0);
  const planned = ladder.find((c) => c.planned) || works[0];
  const key = 'c' + i, folded = works.length > 2 && !openWays.has(key);
  const name = lineLabel;
  const ends = stopName(ladder[ladder.length - 1].alight) === aTo;
  const li = h('li', 'tl-ladder' + (active ? ' active' : ''));
  li.append(ladRow('', [{ line: la, kind: 'full' }, { line: lb, kind: 'in' }], [head]));
  let warned = false;
  // A shared stop. The time on the left is the first ride's, as in the ride above (the second ride's is in the line
  // under the name). The rung says how the change goes: solid, at one boarding point; dotted, with a walk (its
  // minutes first under the name). Where it does not work: no rung, and the stop as quiet as one only the second ride makes.
  const row = (c: Shared, last: boolean) => {
    const ok = c.planned || c.spareS >= 0;
    const there = stopName(c.alight), board = stopName(c.board);
    const arr = liveMs(c.alight, 'arr'), dep = liveMs(c.board, 'dep');
    const lanes: [Lane, Lane] = [{ line: la, kind: last && ends ? 'end' : 'full', dot: true }, { line: lb, kind: 'full', dot: true }];
    if (!ok) {
      const why = dep != null && arr != null && dep < arr ? `${name(lb)} leaves first` : `${name(lb)} ${fmtTime(dep)} · ${spareText(c.spareS)}`;
      return ladRow(fmtTime(arr), lanes, [h('span', 'lad-only', nameSpan(there)), h('small', 'lad-meta', why)], 'mid no');
    }
    const said = c.planned && warn; // (the warning says how tight)
    if (said) warned = true;
    const walk = c.walkS > 0 ? h('span', 'chain-walk lad-walk', kIcon('walk', 14), kDur(c.walkS)) : null;
    const status = h('span', 'lad-spare', ...(c.planned ? [h('span', 'tag strong', 'Planned'), said ? '' : ' ' + spareText(c.spareS)] : [spareText(c.spareS)]));
    return ladRow(fmtTime(arr), lanes, [
      h('div', c.planned ? 'lad-name plan' : 'lad-name', nameSpan(there)),
      h('div', 'lad-meta', walk, `${name(lb)} ${fmtTime(dep)}`, board !== there ? [' from ', nameSpan(board)] : null, ' · ', status),
      said ? warn : null,
    ], '', (c.planned ? 'plan' : 'ok') + (walk ? ' walk' : ''));
  };
  if (folded) {
    li.append(row(planned, false));
    const others = works.filter((c) => c !== planned).map((c) => stopName(c.alight));
    li.append(ladRow('', [{ line: la, kind: 'full' }, { line: lb, kind: 'full' }], [toggle(key, rerender, h('span', null, 'Also at ', nameSpan(others.join(', '))))], 'fold'));
  } else {
    // with the stops only the second ride makes between two shared ones (known from where it is boarded on)
    const own = [...b.seqIdx[0].entries()].map(([seq, k]) => ({ seq, call: b.stops[k] }));
    ladder.forEach((c, n) => {
      const prior = n ? ladder[n - 1].board.seq : -1;
      for (const o of own) {
        if (o.seq > prior && o.seq < c.board.seq && !ladder.some((x) => x.board.seq === o.seq)) {
          // (no time: the column keeps to the first ride's clock)
          li.append(ladRow('', [{ line: la, kind: 'full' }, { line: lb, kind: 'full', dot: true }],
            [h('span', 'lad-only', nameSpan(stopName(o.call))), h('small', 'lad-meta', `${name(lb)} only`)], 'mid'));
        }
      }
      li.append(row(c, n === ladder.length - 1));
    });
    if (works.length > 2) li.append(ladRow('', [ends ? null : { line: la, kind: 'full' }, { line: lb, kind: 'full' }], [toggle(key, rerender, h('span', null, 'Fewer stops'))], 'fold'));
  }
  // (no planned row drawn: the warning goes with the change's other lines)
  if (warn && !warned) extras = [warn, ...extras];
  // (the first line stops where its ride ends, at the last row drawn)
  const gone = ends && !folded;
  if (extras.length) li.append(ladRow('', [gone ? null : { line: la, kind: 'full' }, { line: lb, kind: 'full' }], extras));
  li.append(ladRow('', [gone ? null : { line: la, kind: 'out' }, { line: lb, kind: 'full' }],
    [h('small', 'lad-meta', `${name(la)} ${ends ? 'ends at' : 'goes on to'} `, nameSpan(aTo))], 'tail'));
  // the second line curves into the rides' column
  const jog = lineVars(h('div', 'lad-jog'), lb);
  jog.innerHTML = '<svg width="42" height="24" viewBox="0 0 42 24" aria-hidden="true"><path d="M34 0 C34 12 8 12 8 24" fill="none" style="stroke: var(--Lbar); stroke-width: 16px"/></svg>';
  li.append(jog);
  return li;
}
