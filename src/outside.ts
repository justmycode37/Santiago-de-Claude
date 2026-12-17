// Outdoor exposure scoring ("Less outside") using stop shelter data, covered walk segments, and transfer miss risk.
import { CoverKind, Mode, lls, type RideLeg, type Walk } from './kante-api.ts';
import { distKm } from './geo.ts';

export type Cover = 'open' | 'roof' | 'under' | 'indoor' | 'vehicle';
export interface OutsideSpan { t0: number; t1: number; cover: Cover }
export interface OutsideWait { ride: number; secs: number; cover: Cover; refugeS: number | null; refuge: boolean }
export interface Outside { secs: number; cost: number; riskS: number; riskCost: number; spans: OutsideSpan[]; waits: OutsideWait[] }

type Part = (Walk & { type: 'walk' }) | { type: 'ride'; legs: RideLeg[]; from: RideLeg['from']; to: RideLeg['to'] };
interface JourneyLike { dep: number; arr: number; parts: Part[] }
type ShelterCode = 'o' | 'r' | 'u' | 'i';
interface ShelterData { date: string; s?: string }
interface Script { src: string; async: boolean; onload: (() => void) | null; onerror: (() => void) | null }
interface Page { document: { createElement(tag: 'script'): Script; head: { appendChild(el: Script): unknown } }; SHELTER_DATA?: ShelterData }

declare const __SHELTER__: string | undefined;

const WEIGHT: Record<Cover, number> = { open: 1, roof: 0.5, under: 0.25, indoor: 0, vehicle: 0 };
const CODE_COVER: Record<ShelterCode, Cover> = { o: 'open', r: 'roof', u: 'under', i: 'indoor' };
const WORTH = 2;
const CAP_S = 600;
const REFUGE_MARGIN_S = 60;
const SLACK_S = [0, 30, 60, 120, 240, 480];
const P_MISS = [0.49, 0.32, 0.2, 0.12, 0.06, 0.03];
const pMiss = (slack: number) => { let i = 0; while (i + 1 < SLACK_S.length && slack >= SLACK_S[i + 1]) i++; return P_MISS[i]; };

let shelter: Map<string, [Cover, number | null]> | null = null;
let shelterV = 0;
let loading: Promise<void> | null = null;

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

export function shelterOf(packed: string): Map<string, [Cover, number | null]> {
  const out = new Map<string, [Cover, number | null]>();
  let stop = 0;
  for (const line of packed ? packed.split(';') : []) {
    const space = line.indexOf(' ');
    stop += Number(line.slice(0, space));
    for (const point of line.slice(space + 1).split(',')) {
      const m = /^([\d:A]*)([a-z])(\d*)$/.exec(point);
      if (m) out.set(m[1] ? `${stop}:${m[1]}` : String(stop), [CODE_COVER[m[2] as ShelterCode] || 'open', m[3] ? Number(m[3]) : null]);
    }
  }
  return out;
}

export function setShelter(q: Record<string, [Cover, number | null]>) {
  shelter = new Map(Object.entries(q));
  shelterV++;
}

export const shelterKnown = () => !!shelter;

function stopOf(quay: string | undefined): [Cover, number | null] {
  if (!quay || !shelter) return ['open', null];
  const id = quay.replace(/^ch:1:sloid:/, '');
  return shelter.get(id) || shelter.get(id.split(':')[0]) || ['open', null];
}

function walkSpans(w: Walk): OutsideSpan[] {
  const { dep: t0, arr: t1 } = w;
  const secs = Math.max(0, t1 - t0);
  if (!secs) return [];
  const pts = lls(w.geometry);
  if (w.approximate || pts.length < 2) return [{ t0, t1, cover: 'open' }];
  const kind = new Map<number, CoverKind>();
  for (const c of w.covered || []) for (let i = c.from; i < c.to; i++) kind.set(i, c.kind);
  const lv = (i: number) => w.levels[i]?.level ?? 0;
  const seg: { m: number; cover: Cover }[] = [];
  for (let i = 0; i < pts.length - 1; i++) {
    const k = kind.get(i);
    const cover: Cover = k === CoverKind.INDOORS ? 'indoor'
      : k === CoverKind.UNDERPASS || (lv(i) + lv(i + 1)) / 2 < 0 ? 'under'
      : k === CoverKind.ARCADE || k === CoverKind.PASSAGE ? 'roof' : 'open';
    seg.push({ m: distKm(pts[i], pts[i + 1]) * 1000, cover });
  }
  const total = seg.reduce((s, x) => s + x.m, 0);
  if (!(total > 0)) return [{ t0, t1, cover: 'open' }];
  const out: OutsideSpan[] = [];
  let t = t0;
  for (const x of seg) {
    const d = (secs * x.m) / total;
    const last = out.at(-1);
    if (last && last.cover === x.cover) last.t1 = t + d;
    else if (d > 0) out.push({ t0: t, t1: t + d, cover: x.cover });
    t += d;
  }
  return out;
}

const call = (c: RideLeg['from'], t: 'arr' | 'dep') => (c ? (c[t] ?? (t === 'arr' ? c.aimedArr : c.aimedDep) ?? null) : null);

function headway(leg: RideLeg) {
  if (leg.headwayS) return Math.min(leg.headwayS, 1800);
  const m = leg.line?.mode;
  const cat = (leg.line?.category || '').toUpperCase();
  if (m === Mode.TRAM || m === Mode.METRO) return 450;
  if (m === Mode.BUS) return 600;
  if (m === Mode.RAIL) return /^(S|SN)$/.test(cat) ? 900 : 1800;
  return 900;
}

export function outsideOf(j: JourneyLike): Outside {
  const spans: OutsideSpan[] = [];
  const waits: OutsideWait[] = [];
  let t: number | null = null;
  let riskS = 0;
  let riskCost = 0;
  let ride = -1;
  for (const p of j.parts) {
    if (p.type === 'walk') {
      spans.push(...walkSpans(p));
      t = p.arr;
      continue;
    }
    ride++;
    const leg = p.legs[0];
    const dep = call(p.from, 'dep');
    const [cover, refugeS] = stopOf(p.from?.quay?.id);
    if (dep != null && t != null && dep > t) {
      const vArr = call(p.from, 'arr');
      const inVehicle = vArr != null && vArr < dep ? dep - Math.max(t, vArr) : 0;
      const secs = dep - t - Math.max(0, inVehicle);
      const refuge = refugeS != null && cover !== 'indoor' && secs >= 2 * refugeS + REFUGE_MARGIN_S && WEIGHT[cover] > 0;
      if (secs > 0) {
        waits.push({ ride, secs, cover, refugeS, refuge });
        if (refuge) {
          const back = dep - inVehicle - REFUGE_MARGIN_S;
          spans.push(
            { t0: t, t1: t + refugeS!, cover: 'open' },
            { t0: t + refugeS!, t1: back - refugeS!, cover: 'indoor' },
            { t0: back - refugeS!, t1: back, cover: 'open' },
            { t0: back, t1: dep - inVehicle, cover },
          );
        } else {
          spans.push({ t0: t, t1: t + secs, cover });
        }
      }
      if (inVehicle > 0) spans.push({ t0: dep - inVehicle, t1: dep, cover: 'vehicle' });
    }
    if (ride > 0 && dep != null && t != null) {
      const prob = pMiss(dep - t);
      const h = headway(leg);
      riskS += prob * h;
      riskCost += prob * h * WEIGHT[cover];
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

export function outside(j: JourneyLike): Outside {
  const m = memo.get(j);
  if (m && m.v === shelterV) return m.o;
  const o = outsideOf(j);
  memo.set(j, { o, v: shelterV });
  return o;
}

export function pickLessOutside<J extends JourneyLike>(list: J[], fastest: J, arriveBy = false): J {
  let best = fastest;
  let bestC = Infinity;
  for (const j of list) {
    if (arriveBy ? j.dep < fastest.dep - CAP_S : j.arr > fastest.arr + CAP_S) continue;
    const o = outside(j);
    const c = (arriveBy ? -j.dep : j.arr + Math.max(0, fastest.dep - j.dep)) + o.riskS + WORTH * (o.cost + o.riskCost);
    if (c < bestC - 1e-6) { best = j; bestC = c; }
  }
  return best;
}
