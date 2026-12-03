// ---- The leeway in a journey (the engine's alternatives.rs): the other ways to do a ride, and the stops where a
// change works. Each keeps the rest of the journey as it is.
//
// Shown a step at a time, so that a journey reads as simply as before: nothing in the list of journeys (the engine
// already folds a journey that is only another way of one beside it into that one); under a ride or a change, one
// quiet line that says what there is ("Or [6] [10] [Polybahn] · walk", "Change anywhere from Butzenstrasse to
// Renggerstrasse"); a tap on it lists them with their times.
import { h, kBadge, kBtn, kIcon, openWays } from './sheet.ts';
import { fmtTime, kDur, liveMs, stopName, type JourneyChangeStep, type JourneyRideStep } from './journey-steps.ts';
import { KanteJourney } from '../engine-journey.ts';

const ms = (unix: number) => unix * 1000;
const spareText = (s: number) => (s < 0 ? 'too late' : s < 60 ? 'tight' : `${Math.floor(s / 60)} min to spare`);

/** The ride's other ways; none for a ride you stay seated on into the next (the engine has none for those). */
export const otherWaysOf = (st: JourneyRideStep) => (st.s.legs.length === 1 ? st.s.legs[0].otherWays || [] : []);
/** The stops where the change works, the planned one among them; empty when it is the only one. */
export function changeStopsOf(st: JourneyChangeStep) {
  const list = (st.prev.legs[st.prev.legs.length - 1].changeStops || []).filter((c) => c.planned || c.spareS >= 0);
  return list.length > 1 ? list : [];
}

/** A line's departures between the same two stops, or the stay or the walk: one row each. */
interface WayGroup { key: string; ways: KanteOtherWay[] }
function groups(ways: KanteOtherWay[]): WayGroup[] {
  const out: WayGroup[] = [];
  for (const w of ways) {
    const key = w.kind === 'ride' ? `ride|${w.line!.category}|${w.line!.name}|${w.board ? stopName(w.board) : ''}|${w.alight ? stopName(w.alight) : ''}` : w.kind;
    const g = out.find((x) => x.key === key);
    if (g) g.ways.push(w);
    else out.push({ key, ways: [w] });
  }
  return out;
}
const badgeOf = (w: KanteOtherWay) => kBadge(KanteJourney.line(w.line!, w.headsign || ''));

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
  const endOf = (x: KanteOtherWay) => (last ? `there ${fmtTime(ms(x.arr))}` : nextDep != null ? spareText(nextDep - x.arr) : '');
  const end = endOf(w);
  const onFoot = w.walkS >= 60 ? `${kDur(w.walkS)} on foot` : '';
  let head: (Node | string | null)[], meta: string[];
  if (w.kind === 'ride') {
    head = [badgeOf(w), h('b', null, fmtTime(ms(w.dep)))];
    const later = g.ways.slice(1).map((x) => `${fmtTime(ms(x.dep))} (${endOf(x)})`);
    meta = [`${stopName(w.board!)} → ${stopName(w.alight!)}`, onFoot, end, later.length ? `also ${later.join(', ')}` : ''];
    return h('li', 'way', h('div', 'way-head', ...head), h('div', 'way-meta', meta.filter(Boolean).join(' · ')));
  } else if (w.kind === 'stay') {
    head = [badgeOf(w), h('b', null, `Stay on to ${stopName(w.alight!)}`)];
    meta = [onFoot ? `then ${onFoot}` : ''];
  } else {
    head = [kIcon('walk', 16), h('b', null, `Walk ${kDur(w.walkS)}`)];
    meta = [];
  }
  return h('li', 'way', h('div', 'way-head', ...head), h('div', 'way-meta', [...meta, end].filter(Boolean).join(' · ')));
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
export function changeWays(st: JourneyChangeStep, i: number, rerender: () => void) {
  const list = changeStopsOf(st);
  if (!list.length) return null;
  const key = 'c' + i;
  // where it works (not a planned change that no longer does): one stretch of stops in a row, or a few here and there
  const works = list.filter((c) => c.spareS >= 0);
  const names = works.map((c) => stopName(c.alight));
  const inRow = works.every((c, k) => !k || c.alight.seq === works[k - 1].alight.seq + 1);
  const others = works.filter((c) => !c.planned).map((c) => stopName(c.alight));
  const text = inRow && works.length > 2 ? `Change anywhere from ${names[0]} to ${names[names.length - 1]}` : `Also works at ${others.join(', ')}`;
  const btn = toggle(key, rerender, h('span', null, text));
  if (!openWays.has(key)) return btn;
  return h('div', 'leeway-box', btn, h('ol', 'ways', list.map((c) => {
    const there = stopName(c.alight), board = stopName(c.board);
    const meta = [
      `Arrive ${fmtTime(liveMs(c.alight, 'arr'))}`,
      `${board === there ? 'leaves' : `leaves ${board}`} ${fmtTime(liveMs(c.board, 'dep'))}`,
      c.walkS >= 60 ? `${kDur(c.walkS)} walk` : '',
      spareText(c.spareS),
    ];
    return h('li', 'way' + (c.planned ? ' planned' : ''),
      h('div', 'way-head', h('b', null, there), c.planned ? h('span', 'tag', 'Planned') : null),
      h('div', 'way-meta', meta.filter(Boolean).join(' · ')));
  })));
}
