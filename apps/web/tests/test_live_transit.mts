import * as Feed from '../src/feed-wire.ts';
// Live transit tests: the feed's rules, GPS filter, vehicle picker, line colors & alight buzz.
import { create } from '@bufbuild/protobuf';
import { loadRules } from '../src/rules.ts';
import { groupLines, legNow, lineMatches, lineQuery, nearestVehicle } from '../src/live.ts';
import { GpsFilter, speedOf } from '../src/gps-filter.ts';
import { categoryMode, colorsOf, contrast, lineColorOf, routeColors } from '../src/line-colors.ts';
import { readFileSync } from 'node:fs';
const LINE_COLOR_DATA: Record<string, Record<string, string>> = JSON.parse(
  readFileSync(new URL('../../../engine/rust/crates/line/src/line-colors.json', import.meta.url), 'utf8'),
);
import { BUZZ, buzzAtStop, buzzDue } from '../src/announce.ts';
import { distKm } from '../src/geo.ts';
import { Basis, LiveState, Mode, coord, type Line, type Vehicle } from '../src/kante-api.ts';
import { LineSchema, OnwardSchema, VehicleSchema } from '../src/gen/kante/v1/engine_pb.js';
import {
  assert,
  check,
  deepEq,
  eq,
  finish,
  group,
  onward,
  test,
  testAsync,
  withGlobals,
  withRules,
} from './test-util.mts';

const distM = (a: LngLat, b: LngLat) => distKm(a, b) * 1000,
  same = (a: unknown, b: unknown) => JSON.stringify(a) === JSON.stringify(b);
const BERN = 'Städtische Verkehrsbetriebe Bern',
  ZURICH = 'Verkehrsbetriebe Zürich',
  BVB = 'Basler Verkehrsbetriebe',
  BLT = 'Baselland Transport';
const GLATTAL = 'Verkehrsbetriebe Glattal',
  SBB = 'Schweizerische Bundesbahnen SBB';

withRules();
group('Local vehicle feed');
await testAsync('views use snapshots, and hidden or offline ones stop', async () => {
  const rules = await loadRules();
  const select = (connected = true, active = true) => Feed.select(rules, { connected, active, current: 'poll' });
  deepEq(select(), { mode: 'poll', cancel: false });
  deepEq(select(false), { mode: 'stop', cancel: true });
  deepEq(select(true, false), { mode: 'stop', cancel: true });
  const poll = (ok: boolean, empty = false) => Feed.poll(rules, { failures: 0, ok, empty });
  eq(poll(true).waitMs, 15000);
  assert(poll(false).waitMs < 15000 && poll(true, true).waitMs < 15000);
});

group('GPS filter');
test('precise pass-through, coarse smoothing, turning, train speed, outliers & gaps', () => {
  const O: LngLat = [7.4405, 46.9485],
    KX = 111195 * Math.cos((O[1] * Math.PI) / 180),
    KY = 111195,
    at = (e: number, n: number): LngLat => [O[0] + e / KX, O[1] + n / KY];
  const off = (p: LngLat, e: number, n: number) => Math.hypot((p[0] - O[0]) * KX - e, (p[1] - O[1]) * KY - n);
  let seed = 11;
  const rnd = () => (seed = (seed * 16807) % 2147483647) / 2147483647 - 0.5;
  const up = (f: GpsFilter, e: number, n: number, acc: number, s: number, speed?: number) =>
    f.update({ ll: at(e, n), acc, t: s * 1000, ...(speed != null ? { speed } : {}) });
  const feed = (f: GpsFilter, xs: [number, number, number, number, number?][]) => xs.map((x) => up(f, ...x));
  const [f1, f2, f3, f4, f5, f6, f7, g, h, kF] = Array.from({ length: 10 }, () => new GpsFilter());
  const r1 = Array.from({ length: 20 }, (_, k) => {
      const ll = at(k * 1.4 + rnd() * 6, rnd() * 6),
        r = f1.update({ ll, acc: 8, t: k * 1000 });
      return r.raw && r.taken && r.ll === ll && r.acc === 8;
    }),
    jump = up(f1, 800, 0, 10, 20);
  let worstCoarse = 0,
    minAcc = Infinity,
    rawSum = 0,
    keptSum = 0,
    floorOk = true,
    wWalk = 0,
    wTrain = 0,
    sNoSpd = 0,
    rNoSpd = 0;
  for (let k = 0; k <= 120; k++) {
    if (k < 60) {
      const c = k % 2 === 1,
        r = up(f2, c ? 100 * Math.sin(k) : rnd() * 8, c ? 100 * Math.cos(k) : rnd() * 8, c ? 150 : 10, k);
      if (c) [worstCoarse, minAcc] = [Math.max(worstCoarse, off(r.ll, 0, 0)), Math.min(minAcc, r.acc)];
    }
    if (k < 90) {
      const e = rnd() * 120,
        n = rnd() * 120,
        r = up(f3, e, n, 70, k, 0);
      if (k > 10) [rawSum, keptSum] = [rawSum + Math.hypot(e, n), keptSum + off(r.ll, 0, 0)];
      floorOk &&= r.acc >= 8 && r.acc <= 70 + 1e-9;
    }
    if (k <= 100) {
      const [e, n] = k <= 60 ? [1.4 * k, 0] : [84, 1.4 * (k - 60)],
        r = up(f4, e + rnd() * 50, n + rnd() * 50, 40, k, 1.4);
      if (k > 5) wWalk = Math.max(wWalk, off(r.ll, e, n));
    }
    const r = up(f5, 30 * k + rnd() * 80, rnd() * 80, 60, k, 30),
      e = 15 * k + rnd() * 120,
      n = rnd() * 120,
      r2 = up(f6, e, n, 100, k);
    if (k > 10) wTrain = Math.max(wTrain, off(r.ll, 30 * k, 0));
    if (k > 15) [sNoSpd, rNoSpd] = [sNoSpd + off(r2.ll, 15 * k, 0), rNoSpd + Math.hypot(e - 15 * k, n)];
  }
  for (let k = 0; k < 10; k++) up(f7, rnd() * 6, rnd() * 6, 8, k);
  const [stray, back, , two] = feed(f7, [
    [900, 0, 100, 10],
    [5, 0, 100, 11],
    [900, 0, 100, 12],
    [905, 10, 100, 14.5],
  ]);
  const [, , g2, g3] = feed(g, [
      [0, 0, 8, 0],
      [3000, 0, 900, 1],
      [3010, 0, 900, 3.5],
      [3020, 0, 900, 5],
    ]),
    [, later] = feed(h, [
      [0, 0, 8, 0],
      [4000, 0, 100, 40],
    ]);
  for (let s = 0; s <= 20; s++) up(kF, 30 * s, 0, 10, s, 30);
  const kEnd = feed(kF, [
    [1000, 60, 10, 60],
    [1000, 60, 10, 64],
    [1000, 60, 10, 68],
    [1000, 60, 10, 72],
    [1000, -60, 40, 85],
  ]).at(-1)!;
  assert(
    r1.every(Boolean) &&
      jump.raw &&
      off(jump.ll, 800, 0) < 0.01 &&
      worstCoarse < 15 &&
      minAcc < 30 &&
      keptSum < rawSum / 2 &&
      floorOk &&
      wWalk < 40 &&
      wTrain < 55 &&
      sNoSpd < 1.5 * rNoSpd &&
      !stray.taken &&
      off(stray.ll, 0, 0) < 10 &&
      back.taken &&
      two.taken &&
      off(two.ll, 905, 10) < 1 &&
      !g2.taken &&
      g3.taken &&
      later.taken &&
      later.raw &&
      off(kEnd.ll, 1000, 0) < 25,
    'GPS filter suite',
  );
});
test('speed from few fixes: two milliseconds apart are not a speed', () => {
  const at = (t: number, east: number, acc: number) => ({ ll: [7.4405 + east / 75900, 46.9485] as LngLat, acc, t });
  const close = [at(0, 0, 10), at(1000, 0, 30), at(1010, 40, 5)];
  assert(speedOf(close)! < 30, `standing: ${speedOf(close)} m/s`);
  eq(speedOf([at(0, 0, 5), at(10, 40, 5)]), null);
  assert(Math.abs(speedOf([at(0, 0, 5), at(2000, 50, 5)])! - 20) < 0.1, 'two fixes 2 s apart');
  const f = new GpsFilter();
  close.forEach((x) => f.update(x));
  assert(!f.update(at(3000, 340, 50)).taken, 'coarse outlier left out');
});

group('Vehicle picker');
test('lineQuery, lineMatches, groupLines, nearestVehicle & legNow', () => {
  for (const [text, w] of [
    ['9', [null, '', '9']],
    ['Tram 9', ['tram', '', '9']],
    ['tram9', ['tram', '', '9']],
    ['Bus 12', ['bus', '', '12']],
    ['bus12', ['bus', '', '12']],
    ['S1', [null, 's', '1']],
    ['s 1', [null, 's', '1']],
    ['IC 8', [null, 'ic', '8']],
    ['IC8', [null, 'ic', '8']],
    ['T9', ['tram', '', '9']],
    ['Linie 10', [null, '', '10']],
    ['linie10', [null, '', '10']],
    ['N1', [null, 'n', '1']],
    ['Bus N1', ['bus', 'n', '1']],
    ['S-Bahn 3', ['rail', '', '3']],
    ['Tram 09', ['tram', '', '9']],
    ['Kramgasse 9', null],
    ['3011', null],
    ['Bern', null],
    ['Bahnhofstrasse 12', null],
    ['', null],
  ] as [string, [string | null, string, string] | null][])
    assert(same(lineQuery(text), w && { mode: w[0], cat: w[1], num: w[2] }), `lineQuery("${text}")`);
  const L = (name: string, category: string, mode: Mode, operator = 'X'): Line =>
    create(LineSchema, { name, category, mode, operator });
  const tram9 = L('9', 'T', Mode.TRAM),
    bus9 = L('9', 'B', Mode.BUS),
    s9 = L('S9', 'S', Mode.RAIL),
    ic8 = L('IC8', 'IC', Mode.RAIL);
  const s1 = L('S1', 'S', Mode.RAIL),
    n1 = L('N1', 'B', Mode.BUS),
    bus12 = L('12', 'B', Mode.BUS),
    ir9 = L('IR9', 'IR', Mode.RAIL),
    q = (t: string) => lineQuery(t)!;
  for (const [t, l, ok] of [
    ['9', tram9, true],
    ['9', bus9, true],
    ['9', s9, false],
    ['9', ir9, false],
    ['Tram 9', tram9, true],
    ['Tram 9', bus9, false],
    ['Bus 12', bus12, true],
    ['Tram 12', bus12, false],
    ['S1', s1, true],
    ['S1', s9, false],
    ['IC 8', ic8, true],
    ['ic8', ic8, true],
    ['IR 8', ic8, false],
    ['N1', n1, true],
    ['1', n1, false],
    ['1', L('N1', 'N', Mode.BUS), false],
    ['Zug 9', s9, true],
  ] as [string, Line, boolean][])
    eq(lineMatches(q(t), l), ok, `${t}/${l.name}`);
  const V = (
    line: Line,
    pos: LngLat,
    headsign: string,
    to: LngLat = pos,
    tripId = Math.random().toString(36),
  ): Vehicle =>
    Object.assign(
      create(VehicleSchema, {
        tripId,
        serviceDate: '2026-11-27',
        headsign,
        from: coord(pos),
        to: coord(to),
        dep: 0,
        arr: 0,
        nextStop: '',
        nextSeq: 2,
        live: LiveState.OBSERVED,
        frac: 0,
        basis: Basis.FORECAST,
        liveInfo: { state: LiveState.OBSERVED },
        point: coord(pos),
      }),
      { line },
    );
  const here: LngLat = [7.44, 46.95],
    bern9a = V(tram9, [7.445, 46.95], 'Wabern'),
    bus9v = V(bus9, [7.441, 46.951], 'Bümpliz');
  const vList = [
    bern9a,
    V(tram9, [7.46, 46.95], 'Wankdorf'),
    V(tram9, [7.43, 46.94], 'Wabern'),
    V(L('9', 'T', Mode.TRAM, 'VBZ'), [8.54, 47.37], 'Triemli'),
    bus9v,
    V(s9, here, 'Biel'),
  ];
  const groups = groupLines(q('9'), vList, here),
    away = V(tram9, [7.442, 46.95], 'Wabern', [7.45, 46.95]),
    coming = V(tram9, [7.43, 46.95], 'Wankdorf', [7.435, 46.95]);
  const nv = (vs: Vehicle[], pref = true) => nearestVehicle(vs, here, pref),
    pick2 = nv([away, coming], false);
  const standing = Object.assign(
    create(VehicleSchema, {
      ...V(tram9, [7.436, 46.95], 'Wankdorf'),
      onward: create(OnwardSchema, { nextSeq: 3, to: coord([7.438, 46.95]), dep: 0, arr: 0 }),
    }),
    { line: tram9 },
  );
  assert(
    groups.length === 3 &&
      groups[0].line === bus9 &&
      groups[1].line === tram9 &&
      same(groups[1].headsigns, ['Wabern', 'Wankdorf']) &&
      groups[1].vehicles[0] === bern9a &&
      groups[1].vehicles.length === 3 &&
      nv([away, coming])?.v === coming &&
      nv([away, coming])?.coming &&
      pick2?.v === away &&
      !pick2.coming &&
      nv([]) === null &&
      nv([away, standing])?.v === standing &&
      legNow([null, 2000, 5000], 1000) === 0 &&
      legNow([null, 2000, 5000], 3000) === 1 &&
      legNow([null, 2000, 5000], 6000) === 2 &&
      legNow([null, null], 9e9) === 0,
  );
});

group('Line colors, category modes & alight buzz');
test('line colors, contrast invariants, categoryMode & buzz', () => {
  const hue = (hex: string) => {
    const [r, g, b] = [1, 3, 5].map((i) => parseInt(hex.slice(i, i + 2), 16));
    if (Math.max(r, g, b) - Math.min(r, g, b) < 30)
      return Math.max(r, g, b) < 90 ? 'black' : Math.min(r, g, b) > 200 ? 'white' : 'grey';
    return r > 200 && g > 150 && b < 110
      ? 'yellow'
      : r > 180 && g < 90 && b < 90
        ? 'red'
        : b > 150 && r < 80
          ? 'blue'
          : r > 180 && b > 100 && g < 150
            ? 'pink'
            : 'other';
  };
  const lc = (op: string | null, ls: string[], d: 'plain' | 'sbb' = 'plain', to?: string) => lineColorOf(op, ls, d, to);
  const tram = (op: string, n: string) => lc(op, ['T' + n, n]),
    bus = (op: string, n: string) => lc(op, ['B' + n, n]);
  const s3 = (to?: string) => lc(SBB, ['S3', '3'], 'plain', to),
    plain = lc('Nobody AG', ['B1', '1']),
    sbb = lc(SBB, [], 'sbb');
  for (const [op, n, h] of [
    [BERN, '9', 'yellow'],
    [BERN, '6', 'blue'],
    [BERN, '7', 'red'],
    [BERN, '8', 'pink'],
    [ZURICH, '10', 'pink'],
    [ZURICH, '7', 'black'],
    [ZURICH, '13', 'yellow'],
  ] as const)
    eq(hue(tram(op, n).bg), h);
  for (const n of '2 3 4 5 6 7 8 9 10 11 12 13 14 15 17'.split(' ')) {
    const cur = tram(n === '12' ? GLATTAL : ZURICH, n);
    assert(cur !== tram('', n) && cur === tram(ZURICH + ' INFO+', n), `Zürich tram ${n}`);
  }
  const six = tram(ZURICH, '6'),
    NIGHT = '#16191E',
    all = new Set<string>();
  let places = 0;
  for (const op of Object.values(LINE_COLOR_DATA))
    for (const v of Object.values(op))
      for (const line of v.split('|')) {
        const [colour, to] = line.split('@');
        all.add(colour);
        if (line.includes('@')) places += to ? to.split(';').filter(Boolean).length : -1e9;
      }
  const colours = [...all].map((v) => ((p) => colorsOf('#' + p[0], p[1] ? '#' + p[1] : null))(v.split(' ')));
  colours.push(colorsOf('#FFFFFF'), colorsOf('#000000'), colorsOf('#FFFF00'), colorsOf(NIGHT), plain, sbb);
  const white = colorsOf('#FFFFFF'),
    black = colorsOf('#000000'),
    yellow = colorsOf('#FDC210'),
    buzzTrip = {},
    seven = routeColors(tram(ZURICH, '7').bg);
  const ic8Stop = '1|IC 8|Zürich HB';
  assert(
    ['T 6', 'Tram 06', 'M6'].every((ref) => lc(ZURICH, [ref]) === six) &&
      six.bg === '#D89D3E' &&
      six.line === six.bg &&
      six.dline === six.bg &&
      contrast(six.bg, six.fg) >= 4.5 &&
      tram(BERN, '9').bg !== tram(ZURICH, '9').bg &&
      tram('  städtische verkehrsbetriebe BERN ', '09').bg === tram(BERN, '9').bg &&
      lc('BLS AG (bls)', ['S1', '1']).bg !== lc(null, []).bg &&
      hue(lc('PostAuto AG', ['B99999', '99999']).bg) === 'yellow' &&
      bus(ZURICH, '32') !== bus('', '32') &&
      hue(bus(ZURICH, '70').bg) === 'white' &&
      bus(ZURICH, '8') === bus('', '8') &&
      bus(GLATTAL, '12') === bus('', '12') &&
      bus(ZURICH, '31').bg === '#' + LINE_COLOR_DATA[ZURICH.toLowerCase()]['31'] &&
      bus(BERN, '19').bg === bus(BERN, '20').bg &&
      bus(BERN, '19') !== bus('Nobody AG', '1') &&
      hue(bus('Verkehrsbetriebe Luzern AG', '1').bg) === 'red' &&
      hue(bus('Autolinee FART', '3').bg) === 'yellow' &&
      bus('STI Bus AG', '1') !== bus('Nobody AG', '1') &&
      bus('Bus und Service AG (Chur)', '3') !== bus('Nobody AG', '1') &&
      bus(BERN, 'M71').fg !== '#FFFFFF' &&
      bus(BERN, 'M71').fg !== '#14161A' &&
      s3('Wetzikon ZH') !== s3('Laufen') &&
      s3('Laufen') !== s3('Brunnen') &&
      s3('Brunnen') !== s3('Wetzikon ZH') &&
      s3('Wetzikon ZH') === s3('Bülach') &&
      s3('Laufen') === s3('Olten') &&
      s3('Nowhere | Laufen') === s3('Laufen') &&
      hue(s3().bg) === 'grey' &&
      hue(s3('Nowhere').bg) === 'grey' &&
      lc(BERN, ['T9', '9'], 'plain', 'Wabern, Tram-Endstation') === tram(BERN, '9') &&
      hue(plain.bg) === 'grey' &&
      hue(sbb.bg) === 'red' &&
      sbb.fg === '#FFFFFF' &&
      lc(BERN, ['T999', '999']) === plain &&
      lc(null, ['9']) === plain &&
      lc('', []) === plain &&
      all.size > 200 &&
      places > 0 &&
      [...all].every((v) => /^[0-9A-F]{6}( [0-9A-F]{6})?$/.test(v)) &&
      Object.keys(LINE_COLOR_DATA).every((op) => op === op.toLowerCase().trim()) &&
      seven.color === '#000000' &&
      contrast(seven.dedge, NIGHT) > 10 &&
      colours.every(
        (c) =>
          contrast(c.bg, routeColors(c.bg).edge) >= 3 &&
          contrast(c.bg, routeColors(c.bg).dedge) >= 3 &&
          contrast(c.bg, c.fg) >= 4.5 &&
          contrast(c.line, '#FFFFFF') >= 1.25 &&
          contrast(c.dline, NIGHT) >= 2 &&
          (contrast(c.bg, '#FFFFFF') >= 1.25 || !!c.edge) &&
          (contrast(c.bg, NIGHT) >= 1.6 || !!c.dedge),
      ) &&
      white.fg === '#14161A' &&
      white.line === '#14161A' &&
      white.dline === '#FFFFFF' &&
      !!white.edge &&
      !white.dedge &&
      black.fg === '#FFFFFF' &&
      black.line === '#000000' &&
      black.dline === '#FFFFFF' &&
      !black.edge &&
      !!black.dedge &&
      yellow.line === '#FDC210' &&
      yellow.dline === '#FDC210' &&
      yellow.fg === '#14161A' &&
      !yellow.edge &&
      !yellow.dedge &&
      colorsOf('#FFF9D1', '#370033').fg === '#370033' &&
      colorsOf('#FFF9D1', '#FFFFFF').fg === '#14161A' &&
      ['IC', 'ic', 'RJ', 'RJX', 'GEX', 'BEX', 'VAE', 'S'].every((c) => categoryMode(c) === 'train') &&
      (
        [
          ['T', 'tram'],
          ['BAT', 'boat'],
          ['FUN', 'cable'],
          ['B', 'bus'],
          [null, 'bus'],
        ] as const
      ).every(([c, m]) => categoryMode(c) === m) &&
      !buzzDue(buzzTrip, ic8Stop, false, true) &&
      buzzDue(buzzTrip, ic8Stop, true, true) &&
      !buzzDue(buzzTrip, ic8Stop, true, true) &&
      buzzDue(buzzTrip, '3|S 1|Zug', true, true) &&
      !buzzDue(buzzTrip, '5|Bus 31|Bahnhof', true, false) &&
      buzzDue({}, ic8Stop, true, true),
  );
  const calls: unknown[] = [],
    prevNav = Object.getOwnPropertyDescriptor(globalThis, 'navigator');
  const setNav = (value: unknown) => Object.defineProperty(globalThis, 'navigator', { value, configurable: true });
  try {
    setNav({ vibrate: (p: unknown) => (calls.push(p), true) });
    assert(buzzAtStop({}, 'a', true, true) && calls.length === 1 && calls[0] === BUZZ, 'vibrate');
    setNav({});
    eq(buzzAtStop({}, 'a', true, true), false);
    setNav({ vibrate: () => false });
    eq(buzzAtStop({}, 'b', true, true), false);
    setNav({ vibrate: (p: unknown) => (calls.push(p), true) });
    withGlobals({ document: { visibilityState: 'hidden' } }, () =>
      assert(!buzzAtStop({}, 'c', true, true) && calls.length === 1, 'no vibration in a hidden tab'),
    );
  } finally {
    if (prevNav) Object.defineProperty(globalThis, 'navigator', prevNav);
  }
});
check(true, 'live transit suite complete');
finish('live_transit');
