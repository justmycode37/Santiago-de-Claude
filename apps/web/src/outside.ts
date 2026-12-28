import { CoverKind, Mode, StopCover, lls, type Outside as Said, type RideLeg, type Walk } from './kante-api.ts';
import { distKm } from './geo.ts';
export type Cover = 'open' | 'roof' | 'under' | 'indoor' | 'vehicle';
export interface OutsideSpan {
  t0: number;
  t1: number;
  cover: Cover;
}
export interface OutsideWait {
  ride: number;
  secs: number;
  cover: Cover;
  refugeS: number | null;
  refuge: boolean;
}
export interface Outside {
  secs: number;
  cost: number;
  riskS: number;
  riskCost: number;
  spans: OutsideSpan[];
  waits: OutsideWait[];
}
type Part = (Walk & { type: 'walk' }) | { type: 'ride'; legs: RideLeg[]; from: RideLeg['from']; to: RideLeg['to'] };
interface JourneyLike {
  dep: number;
  arr: number;
  parts: Part[];
}
type Page = {
  document: {
    createElement(t: 'script'): {
      src: string;
      async: boolean;
      onload: (() => void) | null;
      onerror: (() => void) | null;
    };
    head: { appendChild(e: unknown): unknown };
  };
  SHELTER_DATA?: { date: string; s?: string };
};
declare const __SHELTER__: string | undefined;
const WEIGHT: Record<Cover, number> = { open: 1, roof: 0.5, under: 0.25, indoor: 0, vehicle: 0 };
const SAID: Record<StopCover, Cover> = {
  [StopCover.UNSPECIFIED]: 'open',
  [StopCover.OPEN]: 'open',
  [StopCover.ROOF]: 'roof',
  [StopCover.UNDERGROUND]: 'under',
  [StopCover.INDOORS]: 'indoor',
};
const CODE_COVER: Record<string, Cover> = { o: 'open', r: 'roof', u: 'under', i: 'indoor' };
const WORTH = 2,
  CAP_S = 600,
  REFUGE_MARGIN_S = 60,
  SLACK_S = [0, 30, 60, 120, 240, 480],
  P_MISS = [0.49, 0.32, 0.2, 0.12, 0.06, 0.03];
const pMiss = (slack: number) =>
  P_MISS[
    Math.max(
      0,
      SLACK_S.findLastIndex((s) => slack >= s),
    )
  ];
let shelter: Map<string, [Cover, number | null]> | null = null,
  shelterV = 0,
  loading: Promise<void> | null = null;
const memo = new WeakMap<object, { o: Outside; v: number }>();
export const loadShelter = (): Promise<void> =>
  ((page) =>
    (loading ||= new Promise<void>((resolve) => {
      const done = (ok: boolean) => {
        ok
          ? (([shelter, shelterV] = [shelterOf(page.SHELTER_DATA?.s || ''), shelterV + 1]), delete page.SHELTER_DATA)
          : (loading = null);
        resolve();
      };
      page.document.head.appendChild(
        Object.assign(page.document.createElement('script'), {
          src: typeof __SHELTER__ === 'string' ? __SHELTER__ : 'shelter.js',
          async: true,
          onload: () => done(true),
          onerror: () => done(false),
        }),
      );
    })))(globalThis as unknown as Page);
export function shelterOf(packed: string): Map<string, [Cover, number | null]> {
  const out = new Map<string, [Cover, number | null]>();
  let stop = 0;
  for (const line of packed ? packed.split(';') : []) {
    const [delta, pts] = line.split(' ');
    stop += +delta;
    for (const m of pts.split(',').map((p) => /^([\d:A]*)([a-z])(\d*)$/.exec(p)))
      if (m) out.set(m[1] ? `${stop}:${m[1]}` : String(stop), [CODE_COVER[m[2]] || 'open', m[3] ? +m[3] : null]);
  }
  return out;
}
export const setShelter = (q: Record<string, [Cover, number | null]>) => {
  [shelter, shelterV] = [new Map(Object.entries(q)), shelterV + 1];
};
export const shelterKnown = () => !!shelter;
const stopOf = (quay: string | undefined): [Cover, number | null] =>
  ((id) => (id && (shelter!.get(id) || shelter!.get(id.split(':')[0]))) || ['open', null])(
    quay && shelter ? quay.replace(/^ch:1:sloid:/, '') : '',
  );
function walkSpans(w: Walk): OutsideSpan[] {
  const { dep: t0, arr: t1 } = w,
    secs = Math.max(0, t1 - t0),
    pts = lls(w.geometry),
    open: OutsideSpan[] = [{ t0, t1, cover: 'open' }];
  if (!secs || w.approximate || pts.length < 2) return secs ? open : [];
  const kind = new Map<number, CoverKind>(),
    lv = (i: number) => w.levels[i]?.level ?? 0;
  for (const c of w.covered || []) for (let i = c.from; i < c.to; i++) kind.set(i, c.kind);
  const seg = Array.from({ length: pts.length - 1 }, (_, i) =>
    ((k) => ({
      m: distKm(pts[i], pts[i + 1]) * 1000,
      cover: (k === CoverKind.INDOORS
        ? 'indoor'
        : k === CoverKind.UNDERPASS || (lv(i) + lv(i + 1)) / 2 < 0
          ? 'under'
          : k === CoverKind.ARCADE || k === CoverKind.PASSAGE
            ? 'roof'
            : 'open') as Cover,
    }))(kind.get(i)),
  );
  const total = seg.reduce((s, x) => s + x.m, 0),
    out: OutsideSpan[] = [];
  if (!(total > 0)) return open;
  seg.reduce((t, s) => {
    const d = (secs * s.m) / total,
      last = out.at(-1);
    if (d > 0) last?.cover === s.cover ? (last.t1 = t + d) : out.push({ t0: t, t1: t + d, cover: s.cover });
    return t + d;
  }, t0);
  return out;
}
const call = (c: RideLeg['from'], t: 'arr' | 'dep') =>
  c ? (c[t] ?? (t === 'arr' ? c.aimedArr : c.aimedDep) ?? null) : null;
const headway = (leg: RideLeg) =>
  leg.headwayS
    ? Math.min(leg.headwayS, 1800)
    : leg.line?.mode === Mode.TRAM || leg.line?.mode === Mode.METRO
      ? 450
      : leg.line?.mode === Mode.BUS
        ? 600
        : leg.line?.mode === Mode.RAIL && !/^(S|SN)$/.test((leg.line?.category || '').toUpperCase())
          ? 1800
          : 900;
export function outsideOf(j: JourneyLike): Outside {
  const spans: OutsideSpan[] = [],
    waits: OutsideWait[] = [];
  const push = (...xs: [number, number, Cover][]) =>
    xs.forEach(([t0, t1, cover]) => t1 > t0 && spans.push({ t0, t1, cover }));
  let t: number | null = null,
    riskS = 0,
    riskCost = 0,
    ride = -1;
  for (const p of j.parts) {
    if (p.type === 'walk') {
      spans.push(...walkSpans(p));
      t = p.arr;
      continue;
    }
    ride++;
    const dep = call(p.from, 'dep'),
      [cover, refugeS] = stopOf(p.from?.quay?.id);
    if (dep != null && t != null && dep > t) {
      const vArr = call(p.from, 'arr'),
        inVehicle = vArr != null && vArr < dep ? dep - Math.max(t, vArr) : 0,
        secs = dep - t - Math.max(0, inVehicle);
      const refuge =
        refugeS != null && cover !== 'indoor' && secs >= 2 * refugeS + REFUGE_MARGIN_S && WEIGHT[cover] > 0;
      if (secs > 0) {
        waits.push({ ride, secs, cover, refugeS, refuge });
        const back = dep - inVehicle - REFUGE_MARGIN_S;
        refuge
          ? push(
              [t, t + refugeS!, 'open'],
              [t + refugeS!, back - refugeS!, 'indoor'],
              [back - refugeS!, back, 'open'],
              [back, dep - inVehicle, cover],
            )
          : push([t, t + secs, cover]);
      }
      push([dep - inVehicle, dep, 'vehicle']);
    }
    if (ride > 0 && dep != null && t != null) {
      const risk = pMiss(dep - t) * headway(p.legs[0]);
      [riskS, riskCost] = [riskS + risk, riskCost + risk * WEIGHT[cover]];
    }
    const arr = dep != null ? call(p.to, 'arr') : null;
    if (arr != null) push([dep!, arr, 'vehicle']), (t = arr);
  }
  const sum = (f: (x: OutsideSpan) => number) => spans.reduce((s, x) => s + f(x) * (x.t1 - x.t0), 0);
  return {
    secs: sum((x) => +(x.cover === 'open' || x.cover === 'roof')),
    cost: sum((x) => WEIGHT[x.cover]),
    riskS,
    riskCost,
    spans,
    waits,
  };
}
/** What the engine said, or else as reckoned here. */
export const outsideShown = (j: JourneyLike & { outside?: Said }): Pick<Outside, 'secs' | 'waits'> =>
  j.outside
    ? {
        secs: j.outside.secs,
        waits: j.outside.waits.map((w) => ({ ...w, cover: SAID[w.cover], refugeS: w.refugeS ?? null })),
      }
    : outside(j);
export const outside = (j: JourneyLike): Outside =>
  ((m) => (m?.v === shelterV ? m.o : ((o) => (memo.set(j, { o, v: shelterV }), o))(outsideOf(j))))(memo.get(j));
export function pickLessOutside<J extends JourneyLike>(list: J[], fastest: J, arriveBy = false): J {
  let best = fastest,
    bestC = Infinity;
  for (const j of list)
    if (!(arriveBy ? j.dep < fastest.dep - CAP_S : j.arr > fastest.arr + CAP_S)) {
      const o = outside(j),
        c = (arriveBy ? -j.dep : j.arr + Math.max(0, fastest.dep - j.dep)) + o.riskS + WORTH * (o.cost + o.riskCost);
      if (c < bestC - 1e-6) [best, bestC] = [j, c];
    }
  return best;
}
