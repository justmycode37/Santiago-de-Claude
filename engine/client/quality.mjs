// Reproducible quality comparison between baseline (OLD) and new (NEW) WASM routing engines.
// Tests every app option (walkSpeed, maxWalkMin, stairs, wheelchair/step-free, hills,
// flatterChanges, arriveBy, vias, transferMargin, modes, maxTransfers, choose flags,
// later/earlier paging, onboard), day & night, city/village/mountain/border,
// start/end at address/POI/stop/coord, PlanWalk, Reach, Reverse, Departures, GetTrip, Search,
// plus live delays, cancellations, skipped stops, platform changes and occupancy.
//
// Usage:
//   node engine/client/quality.mjs OLD_SRC NEW_SRC
// where SRC is FILES[,WASM[,LIVE]] (just like engine/client/two.mjs).
// Env:
//   DAY=2027-01-11   base date (YYYY-MM-DD)
//   OUT=quality.json optional JSON report path
//   VERBOSE=1        print every non-identical case

import { writeFileSync } from 'node:fs';
import { client } from './local.mjs';
import { rng, TOWNS } from './cases.mjs';
import { coord } from '../../apps/web/src/kante-api.ts';

const [srcOld, srcNew] = process.argv.slice(2);
if (!srcOld || !srcNew) {
  console.error('usage: node engine/client/quality.mjs OLD_FILES[,OLD_WASM[,OLD_LIVE]] NEW_FILES[,NEW_WASM[,NEW_LIVE]]');
  process.exit(2);
}

const DAY = process.env.DAY || '2027-01-11';
const BASE = Math.floor(Date.parse(`${DAY}T00:00:00+01:00`) / 1000);
const VERBOSE = Boolean(process.env.VERBOSE);
const SUITE = process.env.SUITE || 'full';
const SMOKE = SUITE === 'smoke';
const DEV = SUITE === 'dev' || SMOKE;

const oldC = client(srcOld);
const newC = client(srcNew);

const c = ([lat, lon]) => ({ pos: coord([lon, lat]) });

// Build a rich, deterministic, comprehensive test suite
const stations = (await Promise.all(TOWNS.map((q) => oldC.search({ q, limit: 1 }))))
  .map((r) => r.results[0])
  .filter((p) => p?.kind === 1);
const stByName = (name) => stations.find((s) => s.name === name) || stations[0];

// Resolve real addresses & POIs via Search so we test addr:... and poi:... endpoints too
const addrQueries = [
  ['Kramgasse 49 Bern', [46.948, 7.451]],
  ['Bahnhofstrasse 10 Zürich', [47.371, 8.539]],
  ['Freie Strasse 20 Basel', [47.557, 7.590]],
  ['Rue du Mont-Blanc 10 Genève', [46.208, 6.145]],
  ['Rue de Bourg 15 Lausanne', [46.520, 6.635]],
];
const resolvedAddrs = [];
for (const [q, [lat, lon]] of addrQueries) {
  try {
    const r = await oldC.search({ q, near: coord([lon, lat]), limit: 3 });
    const hit = r.results.find((h) => h.id.startsWith('addr:') || h.id.startsWith('poi:')) || r.results[0];
    if (hit) resolvedAddrs.push({ id: hit.id, pos: hit.pos, name: hit.name });
  } catch {}
}

const COORDS = {
  bernCenter: [46.949, 7.4391],
  bernHome: [46.94, 7.469],
  bernWork: [46.962, 7.465],
  bernBumpliz: [46.9412, 7.3912],
  zurichHb: [47.3779, 8.5402],
  zurichEnge: [47.3641, 8.5311],
  zurichOerlikon: [47.4114, 8.5441],
  zurichUni: [47.3744, 8.5508],
  baselSbb: [47.5474, 7.5896],
  baselKlein: [47.5642, 7.5968],
  geneveCornavin: [46.2102, 6.1424],
  geneveCarouge: [46.1835, 6.1398],
  lausanneCenter: [46.516, 6.6291],
  lausanneChuv: [46.5252, 6.6422],
  interlakenVillage: [46.6863, 7.8632],
  winterthur: [47.5001, 8.7241],
  stGallen: [47.423, 9.37],
  luzern: [47.0502, 8.3093],
  lugano: [46.0055, 8.9472],
  chur: [46.8532, 9.5288],
  zermatt: [46.0207, 7.7491],
  grindelwald: [46.6242, 8.0342],
  wengen: [46.6055, 7.9218],
  andermatt: [46.6368, 8.5938],
  scuol: [46.7965, 10.2985],
  langnau: [46.9425, 7.787],
  vaduz: [47.141, 9.5209],
  feldkirch: [47.2412, 9.6042],
  buchs: [47.1672, 9.4782],
  bregenz: [47.5032, 9.7405],
  chiasso: [45.8332, 9.0315],
  ruralHill: [46.885, 7.585], // sparse village/rural
};

const defaultOpts = {
  walkSpeed: 1.306,
  stairs: 1,
  escalators: true,
  wheelchair: false,
  hills: 1,
  flatterChanges: true,
  transferMarginS: 0,
  maxWalkMin: 20,
};

const CASES = [];
const addPlan = (label, from, to, hour, opts = {}, extra = {}) => {
  CASES.push({
    label,
    method: 'plan',
    req: {
      start: { case: 'from', value: from },
      to,
      time: BASE + Math.round(hour * 3600),
      options: { ...defaultOpts, ...opts },
      choose: extra.choose !== undefined ? extra.choose : {},
      arriveBy: extra.arriveBy || false,
      via: extra.via || [],
    },
  });
};

// 1. Core app-option matrix across city + cross-country + village
const matrixPairs = [
  ['Bern→Zürich', c(COORDS.bernCenter), c(COORDS.zurichHb)],
  ['across-Bern', c(COORDS.bernHome), c(COORDS.bernWork)],
  ['Interlaken→Lausanne', c(COORDS.interlakenVillage), c(COORDS.lausanneCenter)],
  ['Winterthur→StGallen', c(COORDS.winterthur), c(COORDS.stGallen)],
  ['Zürich-city', c(COORDS.zurichEnge), c(COORDS.zurichUni)],
  ['Lausanne-hill', c(COORDS.lausanneCenter), c(COORDS.lausanneChuv)],
];
const optionVariants = [
  ['default', {}, {}],
  ['slow-walk', { walkSpeed: 0.75 }, {}],
  ['fast-walk', { walkSpeed: 1.75 }, {}],
  ['short-walk-5m', { maxWalkMin: 5 }, {}],
  ['short-walk-10m', { maxWalkMin: 10 }, {}],
  ['long-walk-35m', { maxWalkMin: 35 }, {}],
  ['avoid-stairs', { stairs: 2 }, {}],
  ['step-free', { stairs: 3, escalators: false }, {}],
  ['wheelchair', { wheelchair: true, stairs: 3, escalators: false }, {}],
  ['no-escalators', { escalators: false }, {}],
  ['hills-normal', { hills: 2 }, {}],
  ['hills-avoid', { hills: 3 }, {}],
  ['no-flatter-chg', { flatterChanges: false }, {}],
  ['margin-180s', { transferMarginS: 180 }, {}],
  ['margin-420s', { transferMarginS: 420 }, {}],
  ['max-xfer-0', { maxTransfers: 0 }, {}],
  ['max-xfer-1', { maxTransfers: 1 }, {}],
  ['rail-only', { modes: [1] }, {}],
  ['bus-tram-only', { modes: [2, 3] }, {}],
  ['arrive-by', {}, { arriveBy: true }],
  ['less-outside', {}, { choose: { lessOutside: true } }],
  ['less-walking', {}, { choose: { lessWalking: true } }],
  ['flatter-choose', {}, { choose: { flatter: true } }],
  ['fewer-changes', {}, { choose: { fewerChanges: true } }],
  ['strict-walk', {}, { choose: { strictWalk: true } }],
  ['window-2h', {}, { choose: { windowS: 7200 } }],
  ['no-choose', {}, { choose: undefined }],
];
const selectedVariants = SMOKE
  ? optionVariants.filter(([n]) => ['default', 'wheelchair', 'avoid-stairs', 'hills-avoid', 'arrive-by', 'less-walking'].includes(n))
  : optionVariants;
for (const [vName, opts, extra] of selectedVariants) {
  const nPairs = DEV ? 1 : 3;
  for (let pi = 0; pi < nPairs; pi++) {
    const [pName, f, t] = matrixPairs[(pi + optionVariants.findIndex((x) => x[0] === vName)) % matrixPairs.length];
    addPlan(`opt:${vName}:${pName}`, f, t, 8.5 + pi * 3, opts, extra);
  }
}

// 2. Day & night (rush, midday, late evening, midnight, deep night 01:45, early morning 04:45)
for (const hour of SMOKE ? [25.75] : DEV ? [7.5, 25.75] : [4.75, 7.5, 13.25, 18.75, 23.85, 25.75]) {
  addPlan(`time:${hour}h:Bern→Zürich`, c(COORDS.bernCenter), c(COORDS.zurichHb), hour);
  if (!DEV) {
    addPlan(`time:${hour}h:across-Bern`, c(COORDS.bernHome), c(COORDS.bernWork), hour);
    addPlan(`time:${hour}h:Genève-city`, c(COORDS.geneveCarouge), c(COORDS.geneveCornavin), hour);
  }
}

// 3. Vias (station via stay=0, station via stay=1200, coord via stay=600, 2 vias)
addPlan('via:station-0', c(COORDS.bernCenter), c(COORDS.zurichHb), 9.0, {}, { via: [{ place: { id: stByName('Olten').id }, stayS: 0 }] });
if (!SMOKE) {
  addPlan('via:station-stay', c(COORDS.bernCenter), c(COORDS.zurichHb), 10.0, {}, { via: [{ place: { id: stByName('Luzern').id }, stayS: 1200 }] });
  addPlan('via:coord-stay', c(COORDS.bernHome), c(COORDS.zurichOerlikon), 11.0, {}, { via: [{ place: c(COORDS.baselSbb), stayS: 600 }] });
  addPlan('via:two-vias', c(COORDS.geneveCornavin), c(COORDS.stGallen), 8.0, {}, {
    via: [
      { place: { id: stByName('Bern').id }, stayS: 600 },
      { place: { id: stByName('Zürich HB').id }, stayS: 900 },
    ],
  });
  addPlan('via:arrive-by', c(COORDS.bernCenter), c(COORDS.zurichHb), 14.0, {}, { arriveBy: true, via: [{ place: { id: stByName('Aarau').id }, stayS: 600 }] });
}

// 4. Endpoint types: station ID, station exact=true, address/POI ID, coord
addPlan('end:st-to-st', { id: stByName('Bern').id }, { id: stByName('Zürich HB').id }, 9.25);
if (!SMOKE) {
  addPlan('end:st-exact-to-coord', { id: stByName('Bern').id, exact: true }, c(COORDS.zurichUni), 9.5);
  addPlan('end:coord-to-st', c(COORDS.bernHome), { id: stByName('Basel SBB').id }, 10.25);
}
for (let i = 0; i < (SMOKE ? Math.min(1, resolvedAddrs.length) : resolvedAddrs.length); i++) {
  const a = resolvedAddrs[i];
  const b = resolvedAddrs[(i + 1) % resolvedAddrs.length];
  addPlan(`end:addr-${i}`, a, b, 11.5 + i);
  if (!SMOKE) addPlan(`end:addr-to-coord-${i}`, a, c(COORDS.bernWork), 12.5 + i);
}

// 5. Mountain, village, rural long-walk, and border geography
const geoTrips = [
  ['geo:Zermatt→Zürich', COORDS.zermatt, COORDS.zurichHb],
  ['geo:Grindelwald→Wengen', COORDS.grindelwald, COORDS.wengen],
  ['geo:Andermatt→Lugano', COORDS.andermatt, COORDS.lugano],
  ['geo:Scuol→Chur', COORDS.scuol, COORDS.chur],
  ['geo:Langnau→Bern', COORDS.langnau, COORDS.bernCenter],
  ['geo:rural-long-walk', COORDS.ruralHill, COORDS.bernCenter],
  ['geo:Vaduz→StGallen', COORDS.vaduz, COORDS.stGallen],
  ['geo:Buchs→Feldkirch', COORDS.buchs, COORDS.feldkirch],
  ['geo:Bregenz→StGallen', COORDS.bregenz, COORDS.stGallen],
  ['geo:Chiasso→Lugano', COORDS.chiasso, COORDS.lugano],
  ['geo:Basel→Genève', COORDS.baselKlein, COORDS.geneveCarouge],
];
for (const [label, a, b] of SMOKE ? [geoTrips[0], geoTrips[6]] : DEV ? geoTrips.slice(0, 5) : geoTrips) {
  addPlan(label, c(a), c(b), 10.0);
  if (!DEV) addPlan(`${label}:stepfree`, c(a), c(b), 14.0, { stairs: 3, escalators: false });
}

// 6. Seeded random varied trips across all 76 TOWNS
const r = rng(42);
const pick = (a) => a[Math.floor(r() * a.length)];
const near = (p, m) => ({
  latE7: p.latE7 + Math.round((r() - 0.5) * m * 180),
  lonE7: p.lonE7 + Math.round((r() - 0.5) * m * 260),
});
const nRandom = process.env.N_RANDOM ? Number(process.env.N_RANDOM) : SMOKE ? 2 : DEV ? 10 : 80;
for (let i = 0; i < nRandom; i++) {
  const s1 = pick(stations);
  const s2 = pick(stations);
  const from = r() < 0.35 ? { id: s1.id, exact: r() < 0.3 } : { pos: near(s1.pos, 1400) };
  const to = r() < 0.35 ? { id: s2.id } : { pos: near(s2.pos, 1400) };
  const opts = {
    walkSpeed: pick([0.85, 1.306, 1.55]),
    stairs: pick([1, 1, 1, 2, 3]),
    escalators: r() > 0.15,
    wheelchair: r() < 0.1,
    hills: pick([1, 2, 3]),
    flatterChanges: r() > 0.3,
    transferMarginS: pick([0, 0, 120, 240]),
    maxWalkMin: pick([10, 15, 20, 30]),
  };
  addPlan(`rand:${i}`, from, to, 5 + r() * 19, opts, {
    arriveBy: r() < 0.25,
    choose: r() < 0.7 ? { lessOutside: r() < 0.3 } : undefined,
  });
}

// 7. Non-Plan RPCs (PlanWalk, Reach, Reverse, Departures, Search)
for (const [name, a, b] of [
  ['walk:Bern', COORDS.bernHome, COORDS.bernWork],
  ['walk:Zürich', COORDS.zurichHb, COORDS.zurichUni],
  ['walk:Lausanne', COORDS.lausanneCenter, COORDS.lausanneChuv],
]) {
  CASES.push({ label: name, method: 'planWalk', req: { from: c(a), to: c(b), time: BASE + 36000, options: defaultOpts } });
  CASES.push({ label: `${name}:stepfree`, method: 'planWalk', req: { from: c(a), to: c(b), time: BASE + 36000, options: { ...defaultOpts, stairs: 3, wheelchair: true } } });
}
for (const [name, pt] of [
  ['reach:Bern', COORDS.bernCenter],
  ['reach:Zürich', COORDS.zurichEnge],
  ['reach:Interlaken', COORDS.interlakenVillage],
]) {
  CASES.push({ label: name, method: 'reach', req: { from: c(pt), options: { ...defaultOpts, maxWalkMin: 15 } } });
}
for (const [name, pt] of [
  ['rev:Bern', COORDS.bernCenter],
  ['rev:Zürich', COORDS.zurichHb],
  ['rev:rural', COORDS.ruralHill],
  ['rev:Zermatt', COORDS.zermatt],
]) {
  CASES.push({ label: name, method: 'reverse', req: { pos: coord([pt[1], pt[0]]) } });
}
for (const name of ['Bern', 'Zürich HB', 'Basel SBB']) {
  CASES.push({ label: `dep:${name}`, method: 'departures', req: { at: { case: 'station', value: stByName(name).id }, time: BASE + 32400, limit: 25 } });
}
CASES.push({ label: 'search:Bern', method: 'search', req: { q: 'Bern', limit: 10 } });
CASES.push({ label: 'search:tags', method: 'search', req: { near: coord([7.4474, 46.9479]), tags: ['amenity:pharmacy'], radiusM: 1500, limit: 10 } });

async function askSafe(cInst, method, req) {
  try {
    return { ok: true, res: await cInst[method](req) };
  } catch (e) {
    return { ok: false, code: e.code, message: e.rawMessage || e.message };
  }
}

function journeySummary(j) {
  const rides = [];
  const walks = [];
  for (const l of j.legs || []) {
    if (l.kind?.case === 'ride') {
      const r = l.kind.value;
      rides.push({
        tripId: r.tripId,
        date: r.serviceDate,
        fromSeq: r.from?.seq,
        toSeq: r.to?.seq,
        cancelled: r.cancelled,
        live: r.live,
        hasPath: Boolean(r.path && r.path.length > 0),
        straightHops: r.straightHops?.length || 0,
        occFrom: r.from?.occupancyFirst ?? 0,
        occFrom2: r.from?.occupancySecond ?? 0,
        plannedLabel: r.from?.plannedLabel || null,
        otherWays: r.otherWays?.length || 0,
        changeStops: r.changeStops?.length || 0,
      });
    } else if (l.kind?.case === 'walk') {
      const w = l.kind.value;
      walks.push({
        kind: w.kind,
        dur: w.durationS,
        dist: w.distanceM,
        approx: w.approximate,
        stepFree: w.stepFree,
        climb: w.climbM,
        stairsUp: w.stairsUp,
        stairsDown: w.stairsDown,
        lifts: w.lifts,
        geomLen: w.geometry?.length || 0,
        steps: w.steps?.length || 0,
      });
    }
  }
  return {
    id: j.id,
    dep: j.dep,
    arr: j.arr,
    dur: j.durationS,
    transfers: j.transfers,
    walkS: j.walkS,
    walkM: j.walkM,
    rides,
    walks,
    alerts: (j.alerts || []).map((a) => `${a.severity}:${a.kind}`),
  };
}

function dominatesOrEqual(b, a) {
  // b is at least as good as a in departure, arrival, changes, and walking
  return b.dep >= a.dep && b.arr <= a.arr && b.transfers <= a.transfers && b.walkS <= a.walkS;
}

function comparePlan(label, oldRes, newRes) {
  const issues = [];
  if (!oldRes.ok && !newRes.ok) {
    if (oldRes.code !== newRes.code) issues.push({ kind: 'error-code-diff', detail: `${oldRes.code} vs ${newRes.code}` });
    return issues;
  }
  if (oldRes.ok !== newRes.ok) {
    issues.push({ kind: 'ok-vs-err', detail: oldRes.ok ? `old ok (${oldRes.res.journeys.length} j), new err: ${newRes.message}` : `old err: ${oldRes.message}, new ok` });
    return issues;
  }
  const o = oldRes.res;
  const n = newRes.res;
  if (o.from?.name !== n.from?.name || o.to?.name !== n.to?.name) {
    issues.push({ kind: 'place-name-diff', detail: `from "${o.from?.name}"->"${n.from?.name}", to "${o.to?.name}"->"${n.to?.name}"` });
  }
  const ojs = (o.journeys || []).map(journeySummary);
  const njs = (n.journeys || []).map(journeySummary);

  // Check every old journey is preserved or dominated by a new journey
  for (const oj of ojs) {
    const exact = njs.find((nj) => nj.id === oj.id);
    if (exact) {
      // Check walk path quality, ride shapes, live, occupancy
      for (let wi = 0; wi < oj.walks.length; wi++) {
        const ow = oj.walks[wi];
        const nw = exact.walks[wi];
        if (!nw) {
          issues.push({ kind: 'walk-count-diff', detail: `${oj.id}` });
          continue;
        }
        if (!ow.approx && nw.approx) issues.push({ kind: 'walk-became-approx', detail: `${oj.id} w${wi}` });
        if (Math.abs(ow.dur - nw.dur) > 2 || Math.abs(ow.dist - nw.dist) > 5) {
          issues.push({ kind: 'walk-metric-diff', detail: `${oj.id} w${wi}: dur ${ow.dur} vs ${nw.dur}, dist ${ow.dist} vs ${nw.dist}` });
        }
        if (ow.stepFree !== nw.stepFree) {
          issues.push({ kind: 'walk-stepfree-diff', detail: `${oj.id} w${wi}: ${ow.stepFree} vs ${nw.stepFree}` });
        }
      }
      for (let ri = 0; ri < oj.rides.length; ri++) {
        const or = oj.rides[ri];
        const nr = exact.rides[ri];
        if (!nr) continue;
        if (or.hasPath && !nr.hasPath) issues.push({ kind: 'missing-ride-path', detail: `${oj.id} r${ri}` });
        if (or.straightHops < nr.straightHops) issues.push({ kind: 'more-straight-hops', detail: `${oj.id} r${ri}: ${or.straightHops} vs ${nr.straightHops}` });
        if (or.cancelled !== nr.cancelled || or.live !== nr.live || or.plannedLabel !== nr.plannedLabel) {
          issues.push({ kind: 'live-diff', detail: `${oj.id} r${ri}` });
        }
        if (or.occFrom !== nr.occFrom || or.occFrom2 !== nr.occFrom2) {
          issues.push({ kind: 'occupancy-diff', detail: `${oj.id} r${ri}: (${or.occFrom},${or.occFrom2}) vs (${nr.occFrom},${nr.occFrom2})` });
        }
        if (or.otherWays !== nr.otherWays) {
          issues.push({ kind: 'other-ways-diff', detail: `${oj.id} r${ri}: ${or.otherWays} vs ${nr.otherWays}` });
        }
      }
      continue;
    }
    const dom = njs.find((nj) => dominatesOrEqual(nj, oj));
    if (dom) {
      issues.push({ kind: 'journey-replaced-better-or-equal', detail: `old (${oj.dep},${oj.arr},xf=${oj.transfers},w=${oj.walkS}) -> new (${dom.dep},${dom.arr},xf=${dom.transfers},w=${dom.walkS})` });
    } else {
      issues.push({
        kind: 'REGRESSION-journey-lost',
        detail: `old (${oj.dep},${oj.arr},xf=${oj.transfers},w=${oj.walkS},id=${oj.id}) not dominated by any of ${njs.length} new journeys`,
      });
    }
  }
  if (Boolean(o.walkOnly) !== Boolean(n.walkOnly)) {
    issues.push({ kind: 'walk-only-diff', detail: `${Boolean(o.walkOnly)} vs ${Boolean(n.walkOnly)}` });
  } else if (o.walkOnly && n.walkOnly && Math.abs(o.walkOnly.durationS - n.walkOnly.durationS) > 2) {
    issues.push({ kind: 'walk-only-dur-diff', detail: `${o.walkOnly.durationS} vs ${n.walkOnly.durationS}` });
  }
  return issues;
}

const byKind = new Map();
const records = [];
let totalCases = 0;
let identical = 0;
let regressions = 0;

async function runCase(label, method, req) {
  totalCases++;
  const [oldRes, newRes] = await Promise.all([askSafe(oldC, method, req), askSafe(newC, method, req)]);
  let issues = [];
  if (method === 'plan') {
    issues = comparePlan(label, oldRes, newRes);
  } else if (oldRes.ok !== newRes.ok) {
    issues.push({ kind: `${method}:ok-vs-err`, detail: `${oldRes.ok} vs ${newRes.ok}` });
  } else if (oldRes.ok) {
    if (method === 'planWalk') {
      const ow = oldRes.res;
      const nw = newRes.res;
      if (Math.abs(ow.durationS - nw.durationS) > 2 || Math.abs(ow.distanceM - nw.distanceM) > 5 || ow.approximate !== nw.approximate) {
        issues.push({ kind: 'planWalk-diff', detail: `dur ${ow.durationS}/${nw.durationS} dist ${ow.distanceM}/${nw.distanceM}` });
      }
    } else if (method === 'reach') {
      if (oldRes.res.stops.length !== newRes.res.stops.length) {
        issues.push({ kind: 'reach-count-diff', detail: `${oldRes.res.stops.length} vs ${newRes.res.stops.length}` });
      }
    } else if (method === 'reverse') {
      if (oldRes.res.name !== newRes.res.name || oldRes.res.detail !== newRes.res.detail) {
        issues.push({ kind: 'reverse-diff', detail: `"${oldRes.res.name}" vs "${newRes.res.name}"` });
      }
    } else if (method === 'departures') {
      if (oldRes.res.departures.length !== newRes.res.departures.length) {
        issues.push({ kind: 'departures-diff', detail: `${oldRes.res.departures.length} vs ${newRes.res.departures.length}` });
      }
    } else if (method === 'search') {
      if (oldRes.res.results.length !== newRes.res.results.length) {
        issues.push({ kind: 'search-diff', detail: `${oldRes.res.results.length} vs ${newRes.res.results.length}` });
      }
    } else if (method === 'getTrip') {
      if (Boolean(oldRes.res.path) !== Boolean(newRes.res.path) || oldRes.res.calls.length !== newRes.res.calls.length) {
        issues.push({ kind: 'getTrip-diff', detail: `path=${Boolean(oldRes.res.path)}/${Boolean(newRes.res.path)} calls=${oldRes.res.calls.length}/${newRes.res.calls.length}` });
      }
    }
  }

  if (!issues.length) {
    identical++;
  } else {
    for (const iss of issues) {
      byKind.set(iss.kind, (byKind.get(iss.kind) || 0) + 1);
      if (iss.kind.startsWith('REGRESSION') || iss.kind === 'ok-vs-err' || iss.kind === 'walk-became-approx' || iss.kind === 'missing-ride-path' || iss.kind === 'live-diff' || iss.kind === 'occupancy-diff') {
        regressions++;
      }
    }
    records.push({ label, method, issues });
    if (VERBOSE || issues.some((i) => i.kind.startsWith('REGRESSION'))) {
      console.log(`DIFF ${label}:`, issues.map((i) => `${i.kind}(${i.detail})`).join('; '));
    }
  }
  return oldRes;
}

// Run all primary cases + follow-up paging (later/earlier), onboard, getTrip
for (let i = 0; i < CASES.length; i++) {
  const tc = CASES[i];
  const oldRes = await runCase(tc.label, tc.method, tc.req);
  if (tc.method === 'plan' && oldRes.ok && oldRes.res.journeys?.length && i < 15) {
    const r = oldRes.res;
    if (r.later) {
      await runCase(`${tc.label}:later`, 'plan', { ...tc.req, page: r.later, choose: undefined });
    }
    if (r.earlier) {
      await runCase(`${tc.label}:earlier`, 'plan', { ...tc.req, page: r.earlier, choose: undefined });
    }
    const ride = r.journeys[0].legs.map((l) => l.kind?.value).find((v) => v?.tripId);
    if (ride) {
      await runCase(`${tc.label}:getTrip`, 'getTrip', { id: ride.tripId, date: ride.serviceDate, t: (ride.from?.dep || tc.req.time) + 120 });
      await runCase(`${tc.label}:onboard`, 'plan', {
        start: { case: 'onboard', value: { tripId: ride.tripId, serviceDate: ride.serviceDate } },
        to: tc.req.to,
        time: (ride.from?.dep || tc.req.time) + 60,
        options: tc.req.options,
      });
    }
  }
}

console.log(`\n=== QUALITY SUMMARY ===`);
console.log(`Total cases: ${totalCases} | Exact matches: ${identical} (${((identical / totalCases) * 100).toFixed(1)}%) | Regressions: ${regressions}`);
for (const [k, v] of [...byKind.entries()].sort((a, b) => b[1] - a[1])) {
  console.log(`  ${k.padEnd(36)} ${v}`);
}

if (process.env.OUT) {
  writeFileSync(
    process.env.OUT,
    JSON.stringify({ totalCases, identical, regressions, byKind: Object.fromEntries(byKind), samples: records.slice(0, 100) }, null, 2),
  );
  console.log(`Wrote quality report to ${process.env.OUT}`);
}

oldC.close();
newC.close();
process.exit(regressions ? 1 : 0);
