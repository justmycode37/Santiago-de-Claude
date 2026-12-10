// "Less outside": how long a journey keeps you outside, and which journey to show first when that matters.
// See docs/less-outside.md; the weights and the chances of missing a change are those measured in
// kante/tools/outside/RESULTS.md.
//
// A journey is outside where it walks in the open or under a roof (arcades, the roof of a stop), and where it waits
// at a stop that is open or roofed. Walking indoors or underground, riding, and waiting in the vehicle that already
// stands at the stop are not. What is over a boarding point is OpenStreetMap's (shelter.js, tools/build_shelter.py):
// a stop it says nothing about counts as open.
//
// The journey shown first is the one with the least `arrival + 2 × minutes outside (weighted)`, arriving at most
// 10 minutes after the quickest, where each change also counts what missing it would cost: its chance of being
// missed (by the minutes it leaves) times a wait for the next vehicle. A wait long enough to walk to an indoor space
// near the stop and back is waited there.
import { CoverKind, Mode, lls, type RideLeg, type Walk } from './kante-api.ts';
import { distKm } from './geo.ts';

/** What is over the traveller: the open sky, a roof (arcade, a stop's roof), underground, indoors, a vehicle. */
export type Cover = 'open' | 'roof' | 'under' | 'indoor' | 'vehicle';
/** A stretch of time of a journey under one cover, seconds (unix). */
export interface OutsideSpan { t0: number; t1: number; cover: Cover }
/** The wait before boarding one ride. */
export interface OutsideWait {
  /** The ride's place among the journey's rides. */
  ride: number;
  /** Seconds waited at the stop, not in the vehicle. */
  secs: number;
  /** What is over the boarding point. */
  cover: Cover;
  /** Seconds' walk to the nearest indoor space, when one is near. */
  refugeS: number | null;
  /** The wait is long enough to spend most of it there. */
  refuge: boolean;
}
/** A journey's time outside. */
export interface Outside {
  /** Seconds in the open or under a roof. */
  secs: number;
  /** Seconds weighted by how cold it is there (open 1, roof ½, underground ¼, indoors and in a vehicle 0). */
  cost: number;
  /** What a missed change is expected to cost: seconds later, and weighted seconds outside. */
  riskS: number;
  riskCost: number;
  spans: OutsideSpan[];
  waits: OutsideWait[];
}
/** The parts of a journey as outside.ts reads them (a Journey's `parts`). */
type Part = (Walk & { type: 'walk' }) | { type: 'ride'; legs: RideLeg[]; from: RideLeg['from']; to: RideLeg['to'] };
interface JourneyLike { dep: number; arr: number; parts: Part[] }

const WEIGHT: Record<Cover, number> = { open: 1, roof: 0.5, under: 0.25, indoor: 0, vehicle: 0 };
/** Minutes outside are worth this many minutes of arriving later. */
const WORTH = 2;
/** The most the journey shown first may arrive after the quickest, seconds. */
const CAP_S = 600;
/** Seconds kept in hand at the stop after coming back from the indoor space. */
const REFUGE_MARGIN_S = 60;
// The chance a change is missed, by the seconds it leaves: 0–29, 30–59, 60–119, 120–239, 240–479, 480 or more
// (measured against the Ist-Daten, November–December 2026: RESULTS.md)
const SLACK_S = [0, 30, 60, 120, 240, 480];
const P_MISS = [0.49, 0.32, 0.2, 0.12, 0.06, 0.03];
const pMiss = (slack: number) => { let i = 0; while (i + 1 < SLACK_S.length && slack >= SLACK_S[i + 1]) i++; return P_MISS[i]; };

// ---- What is over each boarding point (shelter.js) ----
type ShelterCode = 'o' | 'r' | 'u' | 'i';
/** shelter.js (tools/build_shelter.py has the format): the boarding points packed by stop into one text. */
interface ShelterData { date: string; s?: string }
const CODE_COVER: Record<ShelterCode, Cover> = { o: 'open', r: 'roof', u: 'under', i: 'indoor' };
let shelter: Map<string, [Cover, number | null]> | null = null;
/** Counts the shelter data loaded (or set): an answer of outside() worked out before is worked out again. */
let shelterV = 0;
let loading: Promise<void> | null = null;
// The page, as much of it as loading a script takes (described here: the tests check this module without the DOM's types)
interface Script { src: string; async: boolean; onload: (() => void) | null; onerror: (() => void) | null }
interface Page { document: { createElement(tag: 'script'): Script; head: { appendChild(el: Script): unknown } }; SHELTER_DATA?: ShelterData }
/** shelter.js as the build publishes it, named by its content (shelter-<hash>.js, scripts/build.mts); not built: shelter.js. */
declare const __SHELTER__: string | undefined;
/** Loads shelter.js (once; about 50 kB over the wire). Never rejects: without it every stop counts as open. */
export function loadShelter(): Promise<void> {
  if (loading) return loading;
  const page = globalThis as unknown as Page;
  loading = new Promise<void>((resolve) => {
    const s = page.document.createElement('script');
    s.src = typeof __SHELTER__ === 'string' ? __SHELTER__ : 'shelter.js';
    s.async = true;
    s.onload = () => {
      shelter = shelterOf(page.SHELTER_DATA?.s || '');
      shelterV++;
      delete page.SHELTER_DATA;
      resolve();
    };
    s.onerror = () => { loading = null; resolve(); };
    page.document.head.appendChild(s);
  });
  return loading;
}
/** SHELTER_DATA.s as the boarding points' covers and seconds to an indoor space, keyed by SLOID without "ch:1:sloid:". */
export function shelterOf(packed: string): Map<string, [Cover, number | null]> {
  const out = new Map<string, [Cover, number | null]>();
  let stop = 0;
  for (const line of packed ? packed.split(';') : []) {
    const space = line.indexOf(' ');
    stop += Number(line.slice(0, space));
    for (const point of line.slice(space + 1).split(',')) {
      // a class this page does not know (of a later build) counts as open, with its seconds
      const m = /^([\d:A]*)([a-z])(\d*)$/.exec(point);
      if (m) out.set(m[1] ? `${stop}:${m[1]}` : String(stop), [CODE_COVER[m[2] as ShelterCode] || 'open', m[3] ? Number(m[3]) : null]);
    }
  }
  return out;
}
/** For tests: the boarding points' covers, keyed by SLOID without "ch:1:sloid:". */
export function setShelter(q: Record<string, [Cover, number | null]>) { shelter = new Map(Object.entries(q)); shelterV++; }
/** Whether what is over the boarding points is known yet (loadShelter() done): until then every stop counts as open. */
export const shelterKnown = () => !!shelter;
function stopOf(quay: string | undefined): [Cover, number | null] {
  if (!quay || !shelter) return ['open', null];
  const id = quay.replace(/^ch:1:sloid:/, '');
  return shelter.get(id) || shelter.get(id.split(':')[0]) || ['open', null];
}

// ---- A walk's cover ----
// Each stretch between two points of the walk is under what the engine says (covered: arcade, passage, underpass,
// indoors), or underground where its floors are below the street; its seconds are the walk's, by distance.
function walkSpans(w: Walk): OutsideSpan[] {
  const t0 = w.dep, t1 = w.arr, secs = Math.max(0, t1 - t0);
  if (!secs) return [];
  const pts = lls(w.geometry);
  if (w.approximate || pts.length < 2) return [{ t0, t1, cover: 'open' }];
  const kind = new Map<number, CoverKind>();
  (w.covered || []).forEach((c) => { for (let i = c.from; i < c.to; i++) kind.set(i, c.kind); });
  const lv = (i: number) => w.levels[i]?.level ?? 0;
  const seg: { m: number; cover: Cover }[] = [];
  for (let i = 0; i < pts.length - 1; i++) {
    const m = distKm(pts[i], pts[i + 1]) * 1000, k = kind.get(i);
    const cover: Cover = k === CoverKind.INDOORS ? 'indoor' : k === CoverKind.UNDERPASS || (lv(i) + lv(i + 1)) / 2 < 0 ? 'under'
      : k === CoverKind.ARCADE || k === CoverKind.PASSAGE ? 'roof' : 'open';
    seg.push({ m, cover });
  }
  const total = seg.reduce((s, x) => s + x.m, 0);
  if (!(total > 0)) return [{ t0, t1, cover: 'open' }];
  const out: OutsideSpan[] = [];
  let t = t0;
  seg.forEach((x) => {
    const d = (secs * x.m) / total, last = out[out.length - 1];
    if (last && last.cover === x.cover) last.t1 = t + d;
    else if (d > 0) out.push({ t0: t, t1: t + d, cover: x.cover });
    t += d;
  });
  return out;
}

// ---- A journey ----
const call = (c: RideLeg['from'], t: 'arr' | 'dep') => (c ? (c[t] ?? (t === 'arr' ? c.aimedArr : c.aimedDep) ?? null) : null);
/** How often the ride's line runs, seconds (frequency-based trips say so; else by its mode), at most 30 minutes. */
function headway(leg: RideLeg) {
  if (leg.headwayS) return Math.min(leg.headwayS, 1800);
  const m = leg.line?.mode, cat = (leg.line?.category || '').toUpperCase();
  if (m === Mode.TRAM || m === Mode.METRO) return 450;
  if (m === Mode.BUS) return 600;
  if (m === Mode.RAIL) return /^(S|SN)$/.test(cat) ? 900 : 1800;
  return 900;
}
/** A journey's time outside, by its expected times. */
export function outsideOf(j: JourneyLike): Outside {
  const spans: OutsideSpan[] = [], waits: OutsideWait[] = [];
  let t: number | null = null, riskS = 0, riskCost = 0, ride = -1;
  for (const p of j.parts) {
    if (p.type === 'walk') {
      spans.push(...walkSpans(p));
      t = p.arr;
      continue;
    }
    ride++;
    const leg = p.legs[0], dep = call(p.from, 'dep'), quay = p.from?.quay?.id;
    const [cover, refugeS] = stopOf(quay);
    if (dep != null && t != null && dep > t) {
      // the vehicle already standing at the stop is waited in
      const vArr = call(p.from, 'arr'), inVehicle = vArr != null && vArr < dep ? dep - Math.max(t, vArr) : 0;
      const secs = dep - t - Math.max(0, inVehicle);
      const refuge = refugeS != null && cover !== 'indoor' && secs >= 2 * refugeS + REFUGE_MARGIN_S && WEIGHT[cover] > 0;
      if (secs > 0) {
        waits.push({ ride, secs, cover, refugeS, refuge });
        if (refuge) {
          spans.push({ t0: t, t1: t + refugeS!, cover: 'open' }, { t0: t + refugeS!, t1: dep - inVehicle - refugeS! - REFUGE_MARGIN_S, cover: 'indoor' },
            { t0: dep - inVehicle - refugeS! - REFUGE_MARGIN_S, t1: dep - inVehicle - REFUGE_MARGIN_S, cover: 'open' },
            { t0: dep - inVehicle - REFUGE_MARGIN_S, t1: dep - inVehicle, cover });
        } else spans.push({ t0: t, t1: t + secs, cover });
      }
      if (inVehicle > 0) spans.push({ t0: dep - inVehicle, t1: dep, cover: 'vehicle' });
    }
    // a change (not the first ride): what missing it is expected to cost
    if (ride > 0 && dep != null && t != null) {
      const p = pMiss(dep - t), h = headway(leg);
      riskS += p * h;
      riskCost += p * h * WEIGHT[cover];
    }
    if (dep != null) {
      const arr = call(p.to, 'arr');
      if (arr != null) { spans.push({ t0: dep, t1: arr, cover: 'vehicle' }); t = arr; }
    }
  }
  const out = spans.filter((s) => s.t1 > s.t0);
  return {
    secs: out.reduce((s, x) => s + (x.cover === 'open' || x.cover === 'roof' ? x.t1 - x.t0 : 0), 0),
    cost: out.reduce((s, x) => s + WEIGHT[x.cover] * (x.t1 - x.t0), 0),
    riskS, riskCost, spans: out, waits,
  };
}
const memo = new WeakMap<object, { o: Outside; v: number }>();
/** outsideOf(), kept per journey (live times that come in later do not change it). Worked out again once the
 *  shelter data has come: an answer from before counted every stop as open (a journey opened from a link was worked
 *  out before it, and said "247 min outside" for 5). */
export function outside(j: JourneyLike): Outside {
  const m = memo.get(j);
  if (m && m.v === shelterV) return m.o;
  const o = outsideOf(j);
  memo.set(j, { o, v: shelterV });
  return o;
}
/** Of the journeys, the one to show first for less time outside; `fastest` is the one shown first otherwise (the one
 *  that arrives first, or with `arriveBy` the one that leaves last). */
export function pickLessOutside<J extends JourneyLike>(list: J[], fastest: J, arriveBy = false): J {
  let best = fastest, bestC = Infinity;
  for (const j of list) {
    if (arriveBy ? j.dep < fastest.dep - CAP_S : j.arr > fastest.arr + CAP_S) continue;
    const o = outside(j);
    // (leaving earlier than the quickest costs the minutes it is earlier; arriving by a time, leaving earlier is the cost)
    const c = (arriveBy ? -j.dep : j.arr + Math.max(0, fastest.dep - j.dep)) + o.riskS + WORTH * (o.cost + o.riskCost);
    if (c < bestC - 1e-6) { best = j; bestC = c; }
  }
  return best;
}
