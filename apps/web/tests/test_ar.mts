// Merged AR, display OCR, YOLOX, Scan thumbnails, and stopvision route tests.
import crypto from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import vm from 'node:vm';
import { scanPack } from '../scripts/scan-pack.mts';
import { readScanPack } from '../src/scan-pack.ts';
import {
  createArSession,
  detectionGate,
  type ArBoard,
  type ArBoardEntry,
  type ArBox,
  type ArEvent,
  type ArLabelKind,
  type ArRide,
  type ArText,
} from '../src/artrack.ts';
import { loadRules } from '../src/rules.ts';
import { openSight, pendingReadings, repeatSign, type SightText } from '../src/sight.ts';
import {
  PPOCR_LATIN_CHARS,
  PPOCR_LIMITS,
  YOLOX_MODELS,
  ctcDecode,
  dbBoxes,
  detInput,
  modelBytes,
  pictureTime,
  recInput,
  resizeRegion,
  yoloxDecode,
  yoloxInput,
} from '../src/ppocr.ts';
import { hfOldKey, platformKey } from '../src/util.ts';
import { loadPlatformMap } from '../../../tools/lib.mts';
import {
  ROOT,
  SRC_URL,
  assert,
  check,
  defer,
  eq,
  finish,
  group,
  loadMod,
  near,
  test,
  testAsync,
  tick,
  withGlobals,
  withRules,
} from './test-util.mts';

withRules();
const ask = await loadRules();

group('Sign history');
test('weaker frames cannot prolong a clear sign or change a different camera', () => {
  const a = openSight(ask),
    b = openSight(ask);
  const read = (at: number, sure: boolean) => ({
    at,
    still: false,
    sure,
    name: { id: '8507000', score: sure ? 0.98 : 0.79 },
    others: [],
    edge: null,
    conflict: false,
    earlier: [],
  });
  const clear = a.accumulate(read(1, true));
  const weaker = a.accumulate(read(10, false));
  const elsewhere = b.accumulate(read(10, false));
  assert(!clear.stale && !weaker.stale && !elsewhere.stale);
  if (clear.stale || weaker.stale || elsewhere.stale) return;
  eq(clear.updates, weaker.updates);
  eq(weaker.candidates, ['8507000']);
  eq(elsewhere.updates[0].read.sure, false);
  eq(a.accumulate(read(9, true)).stale, true);
  a.clearSigns();
  eq(a.accumulate(read(10, false)), elsewhere);
  a.close();
  b.close();
});
test('pending indoor signs use capture time, and repeats do not extend the suppression window', () => {
  const queued = [0, 1000, 2000, 3000, 4000, 5000, 6000, 130000].map((at) => ({ at }));
  eq(pendingReadings(ask, queued, 121000).keep, queued.slice(2, 7));
  const sight = openSight(ask);
  eq(sight.cameraSign(true, true, false, 0), false);
  eq(sight.cameraSign(true, false, true, 0), false);
  eq(sight.cameraSign(true, false, false, 8.01), false);
  eq(sight.cameraSign(true, false, false, 0.1), true);
  sight.close();
  const item = [{ at: 90000 }],
    fix = { at: 100, accuracy: 5, outside: 10 };
  eq(pendingReadings(ask, item, 131000, fix).take, []);
  eq(pendingReadings(ask, item, 119000, fix).take, item);
  eq(pendingReadings(ask, item, 119000, fix, 91).take, []);
  const one = repeatSign(ask, {}, 'gleis 4', 20, 15);
  eq(one.repeated, false);
  const again = repeatSign(ask, one.seen, 'gleis 4', 30, 30);
  eq(again.repeated, true);
  eq(repeatSign(ask, again.seen, 'gleis 4', 31, 31).repeated, false);
});

group('AR tracking (artrack.ts)');
const SD = '2026-11-24',
  OR = 'Ostermundigen, Rüti',
  WT = 'Wabern, Tram-Endstation',
  OS = 'Bern, Ostring',
  WB = 'Bern, Wankdorf Bahnhof';
const E = (tripId: string, line: string, headsign: string, more: Partial<ArBoardEntry> = {}): ArBoardEntry => ({
  tripId,
  serviceDate: SD,
  line,
  headsign,
  quayId: 'Q-A',
  quayLabel: 'A',
  state: 'approaching',
  etaS: 120,
  dep: 1,
  ...more,
});
const MINE = E('T10a', '10', OR, { servesTo: true, etaS: 240 });
const BASE: ArBoardEntry[] = [
  MINE,
  E('T10b', '10', 'Köniz, Schliern', {
    servesTo: false,
    quayId: 'Q-B',
    quayLabel: 'B',
  }),
  E('T9a', '9', WT, { servesTo: false }),
  E('T9b', '9', WB, { servesTo: false, quayId: 'Q-B', quayLabel: 'B' }),
  E('T19', '19', 'Blinzern', { servesTo: false }),
];
const mkRide = (line: string, destination: string, tripId: string, more: Partial<ArRide> = {}): ArRide => ({
  line,
  destination,
  mode: 'tram',
  tripId,
  serviceDate: SD,
  ...more,
});
const RIDE = mkRide('10', OR, 'T10a', {
  mode: 'bus',
  quayId: 'Q-A',
  quayLabel: 'A',
  dep: 1764000000,
  stopsBefore: ['Bern, Zytglogge', 'Bern, Kursaal', 'Ostermundigen, Zollgasse'],
});
const B = (x: number, w = 0.3, h = 0.4, y = 0.3): ArBox => [x, y, w, h],
  ab = (A: ArBox, B: ArBox): Record<string, ArBox> => ({ A, B });
const LEFT = B(0.05, 0.35),
  RIGHT = B(0.6, 0.35),
  WIDE = B(0.05, 0.9),
  LR = ab(LEFT, RIGHT);
const mv = (b: ArBox, dx: number): ArBox => [b[0] + dx, b[1], b[2], b[3]],
  brd = (entries = BASE, complete = true) => ({ entries, complete });
const RUTI: [string, string] = ['10', 'Ostermundigen Rüti'],
  WAB: [string, string] = ['9', 'Wabern'],
  RW = { A: RUTI, B: WAB };
const rel = (b: ArBox, rx: number, ry: number, rw: number, rh: number): ArBox => [
  b[0] + rx * b[2],
  b[1] + ry * b[3],
  rw * b[2],
  rh * b[3],
];
const tx = (text: string, box: ArBox, score = 0.95): ArText => ({
  text,
  box,
  score,
});
const displayOn = (b: ArBox, line: string, dest: string): ArText[] => [
  ...(line ? [tx(line, rel(b, 0.05, 0.08, 0.08, 0.08))] : []),
  ...(dest ? [tx(dest, rel(b, 0.16, 0.08, 0.6, 0.08))] : []),
];
const junk = (b: ArBox): ArText[] => [
  tx('WW', rel(b, 0.1, 0.1, 0.1, 0.08), 0.9),
  tx('KURZ', rel(b, 0.3, 0.1, 0.2, 0.08), 0.9),
];
const WEAK = (b: ArBox): ArText[] => [
  tx('10', rel(b, 0.05, 0.08, 0.08, 0.08), 0.75),
  tx('Ostermundigen', rel(b, 0.16, 0.08, 0.4, 0.08), 0.75),
];
const TWO: ArText[] = [
  tx('10', [0.08, 0.33, 0.03, 0.03]),
  tx('Ostermundigen Rüti', [0.12, 0.33, 0.2, 0.03]),
  tx('Wabern Tram-Endstation', [0.6, 0.33, 0.25, 0.03]),
];

type Want = ArLabelKind | 'absent' | [ArLabelKind, RegExp];
type Expect = Want | Record<string, Want>;
type On = [string, string] | Record<string, [string, string]>;
type Det = ArBox | Record<string, ArBox>;
type Opt = {
  d?: Det;
  sh?: [number, number];
  on?: On;
  free?: ArText[];
  cap?: number;
  b?: { entries: ArBoardEntry[]; complete?: boolean } | 'fail';
  ban?: RegExp;
};
type Step = [at: number, ex: Expect, opt?: Opt];
const runArSuite = (name: string, steps: Step[], ride: ArRide = RIDE) =>
  test(name, () => {
    const ses = createArSession(ride),
      where: Record<string, { at: number; box: ArBox }[]> = {},
      cur: Record<string, ArBox> = {};
    let hasDet = false;
    const boxAt = (v: string, t: number) =>
      (where[v] || []).reduce<ArBox | null>((b, s) => (s.at <= t + 1e-9 ? s.box : b), null);
    for (const [at, rawEx, opt = {}] of steps) {
      if (opt.b === 'fail') ses.boardFailed(at);
      else if (opt.b)
        ses.board({
          at,
          entries: opt.b.entries,
          complete: opt.b.complete !== false,
        } as ArBoard);
      if (opt.d !== undefined || hasDet) {
        hasDet = true;
        if (opt.d !== undefined) {
          for (const k of Object.keys(cur)) delete cur[k];
          Object.assign(cur, Array.isArray(opt.d) ? { A: opt.d } : opt.d);
        }
        for (const [v, b] of Object.entries(cur)) (where[v] ||= []).push({ at, box: b });
        ses.detections(
          Object.values(cur).map((box) => ({ box, score: 0.9, cls: 'bus' })),
          at,
          opt.sh ? { dx: opt.sh[0], dy: opt.sh[1] } : null,
        );
      }
      if (opt.on || opt.free) {
        const cap = opt.cap ?? at,
          onMap: Record<string, [string, string]> = !opt.on ? {} : Array.isArray(opt.on) ? { A: opt.on } : opt.on;
        ses.words(
          [...Object.entries(onMap).flatMap(([v, [l, d]]) => displayOn(boxAt(v, cap)!, l, d)), ...(opt.free || [])],
          cap,
          at,
        );
      }
      const ex: Record<string, Want> = typeof rawEx === 'string' || Array.isArray(rawEx) ? { A: rawEx } : rawEx,
        labels = ses.labels(at);
      for (const [v, want] of Object.entries(ex)) {
        const box = cur[v],
          l = box ? labels.find((x) => x.box === box) : undefined;
        const [kind, re] = Array.isArray(want) ? want : [want, null],
          got = l ? l.kind : 'absent';
        assert(
          got === kind && (!re || (!!l && re.test(l.text))),
          `t=${at}: ${v} want ${kind}, got ${got}${l ? ` "${l.text}"` : ''}`,
        );
      }
      const allowed = new Set(
        Object.entries(ex)
          .filter(([, w]) => ['green', 'red'].includes(Array.isArray(w) ? w[0] : w))
          .map(([v]) => cur[v]),
      );
      for (const l of labels)
        assert(
          !((l.kind === 'green' || l.kind === 'red') && !allowed.has(l.box)),
          `t=${at}: unexpected ${l.kind} "${l.text}"`,
        );
      if (opt.ban) assert(opt.ban.test(ses.banner(at).text), `t=${at}: banner "${ses.banner(at).text}" !~ ${opt.ban}`);
    }
  });
const seen = (from: number, to: number, want: Want | ((t: number) => Want)): Step[] =>
  Array.from(
    { length: Math.ceil((to - from) * 2 - 1 - 1e-9) },
    (_, i): Step => ((t) => [t, typeof want === 'function' ? want(t) : want])(+(from + 0.5 * (i + 1)).toFixed(2)),
  );
const rd = (at: number, ex: Expect = 'green', on: On = RUTI, o?: Opt): Step => [at, ex, { on, ...o }];
const rd0 = (ex: Expect = 'green', d: Det = LEFT, on: On = RUTI, o?: Opt): Step => rd(0, ex, on, { b: brd(), d, ...o });
const jk = (at: number, ex: Expect = 'green', box = LEFT, o?: Opt): Step => [at, ex, { free: junk(box), ...o }];
const readFrames = (line: string, word: string): Step[] => [0.3, 0.9, 1.5].map((at) => rd(at, 'none', [line, word]));
const OST = E('T7', '7', OS, { servesTo: true, live: true, etaS: 60 });
const W9 = (etaS: number) => E('T9w', '9', WT, { servesTo: false, live: true, etaS }),
  W19 = (etaS: number) => E('T19', '19', WT, { servesTo: false, live: true, etaS });
const RIDE7 = mkRide('7', OS, 'T7'),
  RIDE9 = mkRide('9', WT, 'T9w'),
  RIDE19 = mkRide('19', WT, 'T19');
const NN: Expect = { A: 'none', B: 'none' },
  GN: Expect = { A: 'green', B: 'none' };
const s0 = (d: Det = LEFT, b: Opt['b'] = brd()): Step => [0, Array.isArray(d) ? 'none' : NN, { b, d }];
const e10 = (o: Partial<ArBoardEntry>, id = 'T10x') => [...BASE, E(id, '10', OR, o)];
const wabCtx = (b: ArBoardEntry[], re: RegExp): Step[] => [
  s0(LEFT, brd(b)),
  rd(0.3, {}, ['', 'Wabern']),
  rd(0.9, ['red', re], ['', 'Wabern']),
];

const SUITES: [string, Step[], ArRide?][] = [
  [
    'No label without a read',
    [
      [0, 'none', { b: brd([MINE]), d: LEFT, ban: /in 4 min/ }],
      [
        1,
        'none',
        {
          b: brd([{ ...MINE, etaS: 0, state: 'at-stop' }]),
          ban: /at the stop now/,
        },
      ],
      [2, 'none', { b: brd([{ ...MINE, etaS: 600 }, BASE[2]]), ban: /in 10 min/ }],
    ],
  ],
  [
    'Green from read; red from two frames; expiry after 8s',
    [
      s0(LR),
      rd(0.3, { A: ['green', /Your bus 10 → Ostermundigen, Rüti/], B: 'none' }),
      rd(0.6, { A: 'green', B: ['neutral', /Display: 9 → Wabern/] }, { B: WAB }),
      rd(0.9, { A: 'green', B: ['red', /Not yours: 9 → Wabern/] }, { B: WAB }),
      [9.5, NN],
    ],
  ],
  [
    'Out of service needs two frames',
    [
      s0(),
      rd(0.3, ['neutral', /not in service/], ['', 'Ausser Betrieb']),
      rd(0.6, ['red', /Not in service/], ['', 'Ausser Betrieb']),
    ],
  ],
  [
    'Crossing, late pre-crossing read, and lost tracks',
    [
      s0(LR),
      rd(0.3, GN),
      ...(
        [
          [0.6, 0.1, GN],
          [0.9, 0.2, NN],
          [1.2, 0.3, NN],
          [1.5, 0.45, NN],
        ] as [number, number, Expect][]
      ).map(([at, dx, ex]): Step => [at, ex, { d: ab(mv(LEFT, dx), mv(RIGHT, -dx)) }]),
      rd(1.8, NN, RUTI, { cap: 0.45 }),
      [2.1, 'none', { d: mv(LEFT, 0.45) }],
      [3.6, 'none'],
      rd(3.9, { A: 'none', C: 'green' }, { C: RUTI }, { d: { A: mv(LEFT, 0.45), C: mv(RIGHT, -0.45) } }),
    ],
  ],
  [
    'Ambiguous match, fast pan, wrong-sign gyro, pan near jerk limit',
    [rd0('green', B(0.3)), [0.3, { A: 'none', X: 'none' }, { d: { A: B(0.22), X: B(0.38) } }]],
  ],
  [
    'Slow pan keeps label; fast pan revokes',
    [rd0(), [0.3, 'green', { d: mv(LEFT, 0.2), sh: [0.2, 0] }], [0.6, 'none', { d: mv(LEFT, 0.6), sh: [0.4, 0] }]],
  ],
  [
    'Late read binds to vehicle at capture time; 4.5s late dropped',
    [
      s0(),
      [0.33, 'none', { d: mv(LEFT, 0.08) }],
      ...(
        [
          [0.66, 0.16, -0.1],
          [0.99, 0.24, -0.02],
          [1.32, 0.32, 0.06],
        ] as const
      ).map(([at, a, b]): Step => [at, NN, { d: ab(mv(LEFT, a), mv(LEFT, b)) }]),
      rd(1.6, GN, RUTI, { cap: 0.33 }),
      rd(7, { B: 'none' }, { B: RUTI }, { cap: 2.5 }),
    ],
  ],
  [
    'Small far vehicle, doubted neighbour, lost-track replacement, same-picture reads',
    [
      [
        0,
        { BIG: 'none', FAR: 'none' },
        {
          b: brd(),
          d: { BIG: B(0, 0.6, 0.7, 0.2), FAR: B(0.7, 0.2, 0.15, 0.35) },
        },
      ],
      rd(0.3, { BIG: 'none', FAR: 'neutral' }, { FAR: WAB }),
      rd(0.6, { BIG: 'none', FAR: 'red' }, { FAR: WAB }),
    ],
  ],
  [
    'Vehicle in doubt keeps text from containing box',
    [
      [0, { A: 'none', C: 'none' }, { b: brd(), d: { A: B(0.3), C: B(0, 0.7, 0.6, 0.2) } }],
      [0.3, { A: 'none', X: 'none', C: 'none' }, { d: { A: B(0.27), X: B(0.33), C: B(0, 0.7, 0.6, 0.2) } }],
      rd(0.6, { C: 'none' }, RUTI, { cap: 0 }),
      rd(0.65, { C: 'none' }, RUTI, { cap: 0.01 }),
    ],
  ],
  [
    'Lost vehicle replacement & same-picture reads',
    [
      rd0(),
      [0.2, {}, { d: {} }],
      [0.5, { B: 'none' }, { d: { B: LEFT } }],
      rd(0.8, { B: 'neutral' }, { B: WAB }, { cap: 0.6 }),
      rd(1.0, { B: ['neutral', /Display: 9/] }, { B: WAB }, { cap: 0.65 }),
      rd(1.2, { B: 'red' }, { B: WAB }),
    ],
  ],
  [
    'Joining two reads, crossing merge, swallowed box, gyro sign, pan near jerk, out-of-order',
    [
      [0.1, NN, { b: brd(), d: ab(B(0.1), B(0.43)) }],
      [
        0.12,
        { A: 'none', B: 'green' },
        {
          cap: 0.1,
          free: [
            tx('Bernmobil', [0.15, 0.4, 0.15, 0.05]),
            tx('10', [0.44, 0.33, 0.02, 0.03]),
            tx('Rüti', [0.465, 0.33, 0.045, 0.03]),
          ],
        },
      ],
      [
        0.22,
        { A: 'none', B: 'green' },
        {
          d: ab(B(0.22), B(0.55)),
          free: [tx('Bernmobil', [0.27, 0.4, 0.15, 0.05])],
        },
      ],
      [0.5, 'none', { d: B(0.22) }],
    ],
  ],
  [
    'Merged boxes, wrong-sign gyro, pan near jerk, out-of-order drops',
    [
      rd0(GN, ab(B(0.1), B(0.46))),
      [0.33, { X: 'none' }, { d: { X: B(0.25) } }],
      rd(1.0, { S: 'green', M: 'none' }, { S: RUTI }, { d: { S: B(0.3, 0.12, 0.12, 0.35), M: B(0.45, 0.3, 0.3) } }),
      [1.33, { M: 'none' }, { d: { M: B(0.25, 0.5, 0.6, 0.25) } }],
      rd(2.0, GN, RUTI, { d: ab(B(0.1, 0.25), B(0.45, 0.25)) }),
      [2.33, NN, { d: ab(B(-0.05, 0.25), B(0.3, 0.25)), sh: [0.2, 0] }],
      rd(3.0, { L: 'none', R: 'green' }, { R: RUTI }, { d: { L: B(0.2, 0.18), R: B(0.42, 0.18) } }),
      [3.33, { L: 'none', R: 'none' }, { d: { L: B(0.42, 0.18), R: B(0.64, 0.18) }, sh: [0.22, 0] }],
      [3.1, {}, { d: { L: LEFT } }],
    ],
  ],
  [
    'Board freshness, completeness, and no-board mode',
    [
      [0, 'none', { b: brd(BASE, false), d: LR }],
      rd(0.3, { A: ['neutral', /Display: 10 → Ostermundigen, Rüti/], B: 'neutral' }, RW),
      ...(
        [
          [0.5, 'neutral', 'red'],
          [0.6, 'green', 'red', { b: brd() }],
          [15.6, 'green', 'neutral', { b: 'fail', ban: /in \d min/ }],
          [15.9, 'green', 'red'],
          [30.9, 'green', 'neutral'],
          [31.2, 'green', 'red'],
          [40.0, 'green', 'neutral'],
          [40.3, 'green', 'red'],
        ] as [number, Want, Want, Opt?][]
      ).flatMap(([at, A, B, o]): Step[] =>
        at === 30.9 ? [[30.6, NN, { b: 'fail' }], rd(at, { A, B }, RW, o)] : [rd(at, { A, B }, RW, o)],
      ),
      [40.7, { A: ['neutral', /Display: 10/], B: ['neutral', /Display: 9/] }, { ban: /live times unavailable/ }],
      rd(41.0, { A: 'neutral', B: 'neutral' }, RW),
      rd(41.3, { A: 'green', B: 'red' }, RW, { b: brd() }),
    ],
  ],
  [
    'No board at all: strict 3-frame neutral only',
    [
      [0, 'none', { d: LEFT, ban: /live times unavailable/ }],
      rd(0.5, 'none'),
      rd(1.0, 'none'),
      rd(1.5, ['neutral', /Display: 10/]),
    ],
  ],
  [
    'Banner follows planned trip, wrong quay, missing, cancelled',
    [
      [
        0,
        {},
        {
          b: brd([E('T10z', '10', OR, { etaS: 30, servesTo: true }), MINE]),
          ban: /10 → Ostermundigen, Rüti · in 4 min$/,
        },
      ],
      [
        1,
        {},
        {
          b: brd([{ ...MINE, quayId: 'Q-C', quayLabel: 'C' }]),
          ban: /leaves from C today/,
        },
      ],
      [2, {}, { b: brd(BASE.slice(1)), ban: /not on the live board/ }],
      [3, {}, { b: brd([{ ...MINE, cancelled: true }]), ban: /cancelled/ }],
    ],
  ],
  [
    'Twins, express/local, servesTo, pickup:false, departed express',
    [
      s0(LR, brd(e10({ servesTo: true, etaS: 400 }, 'T10c'))),
      rd(0.3, GN),
      rd(0.6, { A: ['neutral', /Display: 10/], B: ['neutral', /Display: 10/] }, { B: RUTI }),
      rd(1.0, 'green', RUTI, { d: LEFT }),
      ...(
        [
          [2, e10({ servesTo: false, etaS: 60 }), 'neutral'],
          [3, e10({ servesTo: undefined }), 'neutral'],
          [4, e10({ dep: null, servesTo: true }, 'T10y'), 'neutral'],
          [5, [{ ...MINE, servesTo: false }, ...BASE.slice(1)], 'neutral'],
          [6, [{ ...MINE, servesTo: undefined }, ...BASE.slice(1)], 'green'],
          [7, e10({ servesTo: false, state: 'departed', etaS: -60 }), 'neutral'],
          [8, e10({ servesTo: true, pickup: false }, 'T10y'), 'neutral'],
        ] as [number, ArBoardEntry[], Want][]
      ).map(([at, entries, ex]): Step => rd(at, ex, RUTI, { b: brd(entries) })),
    ],
  ],
  [
    'Short turn: red after two frames',
    [
      s0(LEFT, brd([...BASE, E('T10s', '10', 'Ostermundigen, Zollgasse', { servesTo: false })])),
      rd(0.3, ['neutral', /Zollgasse/], ['10', 'Zollgasse']),
      rd(0.6, ['red', /Not yours: 10 → Ostermundigen, Zollgasse/], ['10', 'Zollgasse']),
    ],
  ],
  [
    'Short turn needs two frames naming it; correlated misreads give no red; Bahnhof vs Wankdorf Bahnhof',
    [
      s0(LEFT, brd([E('T7a', '7', OS, { servesTo: true }), ...BASE.slice(1)])),
      rd(0.3, 'none', ['7', 'Bern Kursaal']),
      rd(0.6, 'none', ['7', 'Detrina']),
      rd(1.2, 'none', ['7', 'Detria']),
    ],
    mkRide('7', OS, 'T7a', { stopsBefore: ['Bern, Kursaal'] }),
  ],
  [
    'Only my own departure on the board: one of my line that ends too early is red after two frames',
    [
      s0(LEFT, brd([E('T7a', '7', OS, { servesTo: true })])),
      rd(0.3, 'none', ['7', 'Bern Kursaal']),
      rd(0.6, ['red', /Not yours: 7 → Bern, Kursaal/], ['7', 'Bern Kursaal']),
    ],
    mkRide('7', OS, 'T7a', { stopsBefore: ['Bern, Kursaal'] }),
  ],
  [
    'Only my own departure on the board: frames that say both are not mine, however many',
    [
      s0(LEFT, brd([E('T7a', '7', OS, { servesTo: true })])),
      rd(0.3, 'none', ['7', 'Bern Ostring']),
      rd(0.6, 'none', ['7', 'Bern Kursaal']),
      rd(0.9, 'none', ['7', 'Bern Ostring']),
      rd(1.2, 'none', ['7', 'Bern Kursaal']),
      rd(1.5, 'none', ['7', 'Bern Ostring']),
      rd(1.8, 'none', ['7', 'Bern Kursaal']),
    ],
    mkRide('7', OS, 'T7a', { stopsBefore: ['Bern, Kursaal'] }),
  ],
  [
    'Only my own departure on the board: mine after three clear pictures, not after one',
    [
      s0(LEFT, brd([E('T7a', '7', OS, { servesTo: true })])),
      rd(0.3, 'none', ['7', 'Bern Ostring']),
      rd(0.7, 'none', ['7', 'Bern Ostring']),
      rd(1.2, 'green', ['7', 'Bern Ostring']),
    ],
    mkRide('7', OS, 'T7a'),
  ],
  [
    'Bern Bahnhof vs Bern Wankdorf Bahnhof stay distinct',
    [
      s0(
        LEFT,
        brd([
          E('T20a', '20', 'Bern, Bahnhof', { servesTo: true }),
          E('T20b', '20', 'Bern Wankdorf, Bahnhof', { servesTo: false }),
        ]),
      ),
      rd(0.3, ['neutral', /Wankdorf/], ['20', 'Wankdorf Bahnhof']),
      rd(0.6, 'red', ['20', 'Wankdorf Bahnhof']),
    ],
    mkRide('20', 'Bern, Bahnhof', 'T20a', { mode: 'bus' }),
  ],
  [
    'Memory: persists through garbled reads, lapses after 20s',
    [
      s0(),
      rd(0.3),
      rd(0.9),
      jk(1.5),
      ...seen(1.5, 5, 'green'),
      jk(5),
      ...seen(5, 12, 'green'),
      [12, 'green', { b: brd() }],
      ...seen(12, 22, (t) => (t <= 20.9 ? 'green' : 'none')),
      [22, 'none', { b: brd() }],
    ],
  ],
  [
    'Memory: one contradiction hides, two forget, then new red',
    [
      s0(),
      rd(0.3),
      rd(0.9),
      rd(1.5, 'none', WAB),
      ...seen(1.5, 4, 'none'),
      rd(4),
      rd(4.6, 'none', WAB),
      rd(5.2, 'none', WAB),
      rd(5.8, ['neutral', /Wabern/], WAB),
      rd(6.4, 'red', WAB),
    ],
  ],
  ['Memory: sharp single picture remembered, weak single picture not', [rd0(), ...seen(0, 2.5, 'green'), jk(2.5)]],
  [
    'Memory: weak picture lapses when garbled',
    [[0, 'green', { b: brd(), d: LEFT, free: WEAK(LEFT) }], ...seen(0, 2.5, 'green'), jk(2.5, 'none')],
  ],
  [
    'Memory: remembered red, stale board revokes green/red, dropped departure clears red',
    [
      rd0('neutral', LEFT, WAB),
      rd(0.6, 'red', WAB),
      ...seen(0.6, 6, 'red'),
      jk(6, 'red'),
      jk(7, 'none', LEFT, { b: brd(BASE.filter((e) => e.tripId !== 'T9a')) }),
    ],
  ],
  [
    'Memory: stale board immediately strips remembered green',
    [
      rd0(),
      rd(0.6),
      ...seen(0.6, 15, 'green'),
      rd(15),
      ...seen(15, 41, (t) => (t <= 35 ? 'green' : 'none')),
      rd(41, ['neutral', /Display: 10/]),
    ],
  ],
  [
    'Memory: crossing, flicker vs real neighbour, box size jump, two displays, incomplete board, late contradiction',
    [
      rd0(GN, ab(B(0.1), B(0.5))),
      rd(0.6, GN, RUTI, { d: ab(B(0.12), B(0.48)) }),
      [0.9, NN, { d: ab(B(0.25), B(0.32)) }],
      [1.2, NN, { d: ab(B(0.1), B(0.5)) }],
    ],
  ],
  [
    'Memory: flicker edge box stays, 2-frame vanished neighbour wipes, size jump hides, nested box hides',
    [
      rd0('green', B(0.1)),
      rd(0.3),
      [0.5, { A: 'green', P: 'none' }, { d: { A: B(0.1), P: B(0.36, 0.1, 0.2, 0.38) } }],
      [0.7, 'green', { d: B(0.1, 0.34, 0.41) }],
      [0.9, { A: 'none', S: 'none' }, { d: { A: B(0.1, 0.4, 0.45), S: B(0.28, 0.16, 0.2, 0.35) } }],
      [1.1, 'green', { d: B(0.1, 0.4, 0.45) }],
      [1.4, 'none', { d: B(0.1, 0.85, 0.45) }],
      rd(1.7),
    ],
  ],
  [
    'Two-frame neighbour swallowed wipes; weak label lost on size jump; incomplete board not remembered',
    [
      rd0(GN, ab(B(0.1), B(0.42, 0.12, 0.2, 0.38))),
      rd(0.3, GN),
      [0.6, 'none', { d: B(0.1, 0.44) }],
      [2.0, { C: 'green' }, { d: { C: B(0.1, 0.2) }, free: WEAK(B(0.1, 0.2)) }],
      [2.3, { C: 'none' }, { d: { C: B(0.1, 0.6) } }],
    ],
  ],
  [
    'Two displays in one box (joined) give no label',
    [
      [0, { W: 'none' }, { b: brd(), d: { W: WIDE } }],
      [0.3, { W: 'green' }, { free: TWO.slice(0, 2) }],
      [0.4, { W: 'none' }, { free: TWO.slice(2), cap: 0.31 }],
    ],
  ],
  [
    'No memory from a clear read right after two displays in one box',
    [
      [0, { W: 'none' }, { b: brd(), d: { W: WIDE } }],
      [0.3, { W: 'none' }, { free: TWO }],
      ...[0.8, 1.3, 1.8, 2.3].map((at): Step => [at, {}]),
      [2.6, { W: 'green' }, { free: TWO.slice(0, 2) }],
      ...[3.1, 3.6, 4.1, 4.6].map((at): Step => [at, { W: 'green' }]),
      jk(4.9, { W: 'none' }, WIDE),
    ],
  ],
  [
    'Incomplete board does not remember',
    [
      s0(LEFT, brd(BASE, false)),
      rd(0.3, ['neutral', /Display: 10/]),
      rd(0.9, ['neutral', /Display: 10/]),
      [1.2, 'green', { b: brd() }],
      ...seen(1.2, 3.5, 'green'),
      jk(3.5, 'none'),
    ],
  ],
  [
    'Late contradiction counts at its own moment',
    [s0(), ...seen(0, 2.0, 'none'), rd(2.0), jk(2.4), rd(2.8, 'none', WAB, { cap: 1.8 })],
  ],
  [
    'Context: Wabern orders nearer line first (9/19 vs 19/9)',
    wabCtx([OST, W9(30), W19(900)], /^Not yours: 9\/19 → Wabern, Tram-Endstation$/),
    RIDE7,
  ],
  [
    'Context: 19 closer than 9 puts 19 first',
    wabCtx([OST, W9(900), W19(30)], /^Not yours: 19\/9 → Wabern, Tram-Endstation$/),
    RIDE7,
  ],
  ['Context: garbled abern never red', [s0(LEFT, brd([OST, W9(30), W19(900)])), ...readFrames('', 'abern')], RIDE7],
];
for (const [name, steps, ride] of SUITES) runArSuite(name, steps, ride);
for (const far of [900, 30])
  for (const w of ['abern', 'Wabern'])
    runArSuite(
      `Context: "${w}" for rider of 9 (19 eta=${far}): no colour`,
      [s0(LEFT, brd([W9(30), W19(far)])), ...readFrames('', w)],
      RIDE9,
    );
for (const r of [RIDE9, RIDE19])
  runArSuite(
    `Tentative "y Wabern" for line ${r.line}: no colour`,
    [s0(LEFT, brd([W9(30), W19(30)])), ...readFrames('y', 'Wabern')],
    r,
  );

test('readTarget priority, pictureTime clock, and capture replay round-trip', () => {
  const ses = createArSession(RIDE),
    dets = [
      { box: LEFT, score: 0.9, cls: 'bus' },
      { box: RIGHT, score: 0.9, cls: 'bus' },
    ];
  ses.board({ at: 0, entries: BASE, complete: true });
  for (const at of [0, 0.3, 0.9, 1.0]) {
    ses.detections(dets, at);
    if (at === 0.3 || at === 0.9) ses.words(displayOn(LEFT, ...RUTI), at, at);
  }
  const pick = ses.readTarget(1.0),
    again = ses.readTarget(1.05);
  let cb: ((now: number, meta: { presentationTime?: number }) => void) | null = null;
  const video = { requestVideoFrameCallback: (f: typeof cb) => ((cb = f), 1) };
  pictureTime(video, 1000);
  cb!(performance.now(), { presentationTime: performance.now() });
  const pa = pictureTime(video, 5000),
    samePa = pa === pictureTime(video, 9000);
  cb!(performance.now(), { presentationTime: performance.now() });
  type Capture = {
    ride: ArRide;
    log: ArEvent[];
    expect?: { never?: ArLabelKind[]; during?: [number, number] };
  };
  const replay = (
    cap: Capture,
    each: (ls: ReturnType<ReturnType<typeof createArSession>['labels']>, at: number) => void,
  ) => {
    const s = createArSession(cap.ride);
    for (const e of cap.log) {
      if (e.type === 'detections') s.detections(e.dets as never, e.at, (e.shift as never) || null);
      else if (e.type === 'words') s.words(e.texts as ArText[], e.capturedAt as number, e.at);
      else if (e.type === 'board' && e.board) s.board(e.board as ArBoard);
      else if (e.type === 'board_failed') s.boardFailed(e.at);
      else continue;
      each(s.labels(e.at), e.at);
    }
  };
  const rec = createArSession(RIDE);
  rec.board({ at: 0, entries: BASE, complete: true });
  for (const [at, withW] of [
    [0.3, true],
    [0.6, false],
    [0.9, true],
    [2.0, false],
  ] as const) {
    rec.detections(dets, at, null);
    if (withW) rec.words([...displayOn(LEFT, ...RUTI), ...displayOn(RIGHT, ...WAB)], at, at);
  }
  const shown = (ls: { track: number; kind: string; text: string }[]) =>
    ls.map((l) => `${l.track}:${l.kind}:${l.text}`).join('|');
  let last = '';
  replay({ ride: RIDE, log: JSON.parse(JSON.stringify(rec.log())) }, (ls) => {
    last = shown(ls);
  });
  assert(
    pick !== 'road' &&
      pick[0] === RIGHT[0] &&
      again !== 'road' &&
      again[0] === RIGHT[0] &&
      samePa &&
      pictureTime(video, 9500) >= pa &&
      pictureTime({}, 1234) === 1234 &&
      last === shown(rec.labels(2.0)) &&
      /green/.test(last) &&
      /red/.test(last),
  );
  const replaysDir = path.join(ROOT, 'tools', 'ar-replays');
  for (const f of fs.existsSync(replaysDir) ? fs.readdirSync(replaysDir).filter((n) => n.endsWith('.json')) : []) {
    const cap = JSON.parse(fs.readFileSync(path.join(replaysDir, f), 'utf8')) as Capture,
      never = cap.expect?.never || [],
      during = cap.expect?.during;
    let bad = 0;
    replay(cap, (ls, at) => {
      if (!during || (at >= during[0] && at <= during[1])) for (const l of ls) if (never.includes(l.kind)) bad++;
    });
    assert(bad === 0, `${f}: ${bad} forbidden labels`);
  }
});

group('The display bench: trams filmed in Bern');
test('Of every pass the right departure is found, and never a wrong one', () => {
  type BenchFrame = {
    image: string;
    vehicles: { box: ArBox; score: number; texts: ArText[] }[];
  };
  type Line = { line: string; destination: string };
  const load = <T,>(dir: string, f: string): T =>
    JSON.parse(fs.readFileSync(path.join(ROOT, 'tools', 'display-bench', dir, f), 'utf8'));
  // [found, passes, seen that it is another one, tries with another ride], at least
  const BEFORE = {
    data: [72, 111, 225, 345],
    'data-holdout': [26, 35, 77, 112],
  };
  const sight = openSight(ask),
    named = (l: Line) => sight.departures([l], null)[0] ?? '-|-';
  for (const dir of ['data', 'data-holdout'] as const) {
    const frames = new Map(load<{ frames: BenchFrame[] }>(dir, 'bern-video-ocr.json').frames.map((f) => [f.image, f])),
      events = new Map(
        load<{ events: { id: number; frames: string[] }[] }>(dir, 'bern-video-events.json').events.map((e) => [
          e.id,
          e,
        ]),
      ),
      board = load<{ candidates: Line[] }>(dir, 'bern-board.json').candidates.map((c) => ({ ...c, name: named(c) }));
    const follow = (images: string[], want: Line) => {
      const ses = createArSession({ ...want, tripId: 'own' }),
        own = named(want),
        entries = [{ ...want, name: own }, ...board.filter((c) => c.name !== own)].map((c, i) =>
          E(i ? `t${i}` : 'own', c.line, c.destination, { servesTo: !i }),
        );
      const labels: { kind: ArLabelKind; text: string }[] = [];
      images.forEach((name, i) => {
        const vehicles = frames.get(name)?.vehicles;
        if (!vehicles?.length) return;
        const v = vehicles.reduce((a, b) => (b.box[3] > a.box[3] ? b : a)),
          at = i * 0.5;
        if (!labels.length) ses.board({ at, entries, complete: true });
        // (one vehicle in one place: what is tried here is the reading, not the following)
        ses.detections([{ box: v.box, score: v.score }], at);
        const others = vehicles.filter((o) => o !== v).map((o) => o.box),
          inside = (t: ArText) =>
            others.some(
              ([x, y, w, h]) =>
                t.box[0] + t.box[2] / 2 >= x &&
                t.box[0] + t.box[2] / 2 < x + w &&
                t.box[1] + t.box[3] / 2 >= y &&
                t.box[1] + t.box[3] / 2 < y + h,
            );
        ses.words(
          v.texts.filter((t) => !inside(t)),
          at,
          at,
        );
        labels.push(...ses.labels(at));
      });
      ses.close();
      return labels;
    };
    let [found, passes, other, tries, falseGreen, falseRed, wrongName] = [0, 0, 0, 0, 0, 0, 0];
    for (const l of load<{ labels: (Line & { event: number })[] }>(dir, 'bern-video-labels.json').labels) {
      const ev = events.get(l.event);
      if (!ev) continue;
      const truth = named(l),
        others = board.filter((c) => c.name !== truth);
      // (up to the first green: another vehicle may come into the picture before the pass ends)
      const upTo = (ls: { kind: ArLabelKind; text: string }[]) =>
        ls.slice(0, ls.findIndex((x) => x.kind === 'green') + 1 || undefined);
      if (l.line !== '-') {
        const seen = upTo(follow(ev.frames, l));
        passes++;
        found += Number(seen.some((x) => x.kind === 'green'));
        falseRed += Number(seen.some((x) => x.kind === 'red'));
      }
      const [line, destination] = truth.split('|'),
        sameL = others.filter((c) => c.name.startsWith(`${line}|`)).slice(0, 1),
        sameD = others.filter((c) => c.name.endsWith(`|${destination}`)).slice(0, 1),
        rest = others.filter((c) => !sameL.includes(c) && !sameD.includes(c)),
        off = l.event % rest.length;
      for (const w of [...sameL, ...sameD, rest[off], rest[(off + 7) % rest.length]]) {
        // (named as another departure, in red from the second picture on)
        const seen = follow(ev.frames, w),
          red = seen.find(
            (x) => x.kind === 'red' || (x.kind === 'neutral' && x.text !== `Display: ${w.line} → ${w.destination}`),
          );
        tries++;
        other += Number(!!red);
        falseGreen += Number(seen.some((x) => x.kind === 'green'));
        wrongName += Number(!!red && l.line !== '-' && !red.text.includes(l.destination));
      }
    }
    console.log(`  ${dir}: ${found} of ${passes} found, ${other} of ${tries} seen to be another`, {
      falseGreen,
      falseRed,
      wrongName,
    });
    eq([falseGreen, falseRed, wrongName], [0, 0, 0], dir);
    const got = [found, passes, other, tries];
    assert(
      BEFORE[dir].every((n, i) => (i % 2 ? got[i] === n : got[i] >= n)),
      `${dir}: ${got}`,
    );
  }
  sight.close();
});

await testAsync(
  'A detection in a worker: what comes meanwhile is applied after its boxes, in its order, before the next one starts',
  async () => {
    const gate = detectionGate(),
      said: string[] = [],
      one = defer<void>(),
      hear = (what: string) => gate.after(() => void said.push(what));
    hear('before');
    const run = gate.run(() => one.p.then(() => void said.push('boxes')));
    ['motion', 'reading', 'board'].forEach(hear);
    const reader = gate.over().then(() => said.push('reader goes on'));
    eq([said, gate.under], [['before'], true]);
    one.res();
    await run;
    hear('after');
    await reader;
    eq([said, gate.under], [['before', 'boxes', 'motion', 'reading', 'board', 'reader goes on', 'after'], false]);
    const failed = gate.run(() => Promise.reject(new Error('worker'))).catch(() => said.push('failed'));
    gate.after(() => {
      throw new Error('one that fails (test) does not stop the others');
    });
    hear('held by a failed one');
    await withGlobals({ console: { ...console, error: () => {} } }, () => failed);
    eq([said.slice(-2), gate.under], [['held by a failed one', 'failed'], false]);
    // a reading before the board that comes after it: a board never makes an old picture a fresh one
    const late = defer<void>(),
      g2 = detectionGate(),
      [held, plain] = [createArSession(RIDE), createArSession(RIDE)],
      box = B(0.2);
    for (const s of [held, plain]) s.detections([{ box, score: 0.9, cls: 'bus' }], 1);
    const second = g2.run(async () => (await late.p, held.detections([{ box, score: 0.9, cls: 'bus' }], 1.4)));
    g2.after(() => held.words(displayOn(box, ...RUTI), 1.2, 1.6));
    g2.after(() => held.board({ at: 1.6, entries: BASE, complete: true }));
    late.res();
    await second;
    plain.detections([{ box, score: 0.9, cls: 'bus' }], 1.4);
    plain.words(displayOn(box, ...RUTI), 1.2, 1.6);
    plain.board({ at: 1.6, entries: BASE, complete: true });
    eq(held.labels(1.6), plain.labels(1.6));
  },
);

group('PP-OCR & YOLOX');
const solid = (w: number, h: number, rgba: [number, number, number, number]) => {
  const data = new Uint8ClampedArray(w * h * 4);
  for (let i = 0; i < w * h; i++) data.set(rgba, i * 4);
  return { data, width: w, height: h };
};

await testAsync('PP-OCR resize, det/rec inputs, DB boxes, CTC decode, and model cache', async () => {
  const r = resizeRegion(solid(10, 10, [200, 100, 50, 255]), 0, 0, 10, 10, 4, 3),
    grid = solid(16, 16, [0, 0, 0, 255]);
  for (let y = 0; y < 16; y += 2) for (let x = 0; x < 16; x += 2) grid.data[(y * 16 + x) * 4] = 255;
  const g = resizeRegion(grid, 0, 0, 16, 16, 4, 4),
    d = detInput(solid(300, 100, [0, 0, 255, 255])),
    dn = d.width * d.height;
  const big = detInput(solid(2000, 500, [0, 0, 0, 255])),
    rec = recInput(solid(100, 20, [255, 255, 255, 255]));
  const W = 64,
    H = 32,
    prob = new Float32Array(W * H),
    thin = new Float32Array(W * H);
  for (const [arr, x0, x1, y0, y1, v] of [
    [prob, 8, 40, 10, 16, 0.9],
    [prob, 50, 52, 24, 26, 0.9],
    [prob, 50, 60, 2, 6, 0.35],
    [thin, 8, 40, 20, 21, 0.8],
  ] as [Float32Array, number, number, number, number, number][])
    for (let y = y0; y < y1; y++) for (let x = x0; x < x1; x++) arr[y * W + x] = v;
  const boxes = dbBoxes(prob, W, H),
    C = PPOCR_LATIN_CHARS.length;
  const steps = ['1', '1', '', '0', '0', '', '', 'B', 'B', 'B'].map((c) => (c ? PPOCR_LATIN_CHARS.indexOf(c) : 0)),
    probs = new Float32Array(steps.length * C);
  steps.forEach((k, t) => {
    probs[t * C + k] = 0.9;
  });
  const out = ctcDecode(probs, steps.length, C);
  assert(
    r.width === 4 &&
      r.height === 3 &&
      r.data[0] === 200 &&
      r.data[1] === 100 &&
      r.data[2] === 50 &&
      [...Array(16).keys()].every((i) => Math.abs(g.data[i * 4] - 64) <= 16) &&
      d.width === 608 &&
      d.height === 192 &&
      Math.abs(d.data[0] - (1 - 0.485) / 0.229) < 1e-4 &&
      Math.abs(d.data[2 * dn] - -0.406 / 0.225) < 1e-4 &&
      big.width === PPOCR_LIMITS.DET_SIDE &&
      big.height === 160 &&
      rec.width === 320 &&
      rec.data.length === 3 * 48 * 320 &&
      rec.data[0] === 1 &&
      rec.data[48 * 320 - 1] === 0 &&
      boxes.length === 1 &&
      boxes[0][0] * W < 8 &&
      boxes[0][2] * W > 40 &&
      boxes[0][1] * H < 10 &&
      boxes[0][3] * H > 16 &&
      dbBoxes(thin, W, H).length === 1 &&
      out.text === '10B' &&
      Math.abs(out.score - 0.9) < 1e-6 &&
      PPOCR_LATIN_CHARS[0] === '' &&
      PPOCR_LATIN_CHARS[C - 1] === ' ' &&
      C === 838,
  );

  const enc = (t: string) => new TextEncoder().encode(t).buffer as ArrayBuffer,
    dec = (b?: ArrayBuffer) => b && new TextDecoder().decode(b);
  const good = enc('model'),
    bad = enc('broken'),
    kept = new Map<string, ArrayBuffer>();
  const sha = [...new Uint8Array(await crypto.subtle.digest('SHA-256', good))]
    .map((x) => x.toString(16).padStart(2, '0'))
    .join('');
  const spec = { url: 'https://models/m.onnx', sha256: sha },
    cache = {
      match: async (u: string) => (kept.has(u) ? new Response(kept.get(u)) : undefined),
      put: async (u: string, res: Response) => {
        kept.set(u, await res.arrayBuffer());
      },
      delete: async (u: string) => kept.delete(u),
    };
  let fetches = 0;
  const serve = (b: ArrayBuffer) => async () => (fetches++, b.slice(0)),
    rejects = (fn: () => Promise<unknown>) =>
      fn().then(
        () => false,
        () => true,
      );
  const run = async (sp: typeof spec, c: typeof cache, f = serve(good)) => {
    const res = await modelBytes(sp, c, f);
    await tick();
    return res;
  };
  const hf = 'https://huggingface.co/org/m/resolve/abc/m.onnx',
    otherHf = 'https://huggingface.co/org/other/resolve/abc/m.onnx';
  const moved = {
    ...spec,
    old: hfOldKey({ repo: 'org/m', rev: 'abc', file: 'm.onnx', sha256: sha }),
  };
  const withKeys = {
    ...cache,
    keys: async () => [...kept.keys()].map((url) => ({ url })),
  };
  assert(
    (await rejects(() => modelBytes(spec, cache, serve(bad)))) &&
      (await tick(), !kept.has(spec.url)) &&
      dec(await run(spec, cache)) === 'model' &&
      dec(kept.get(spec.url)) === 'model' &&
      ((fetches = 0), !!(await modelBytes(spec, cache, serve(good)))) &&
      fetches === 0 &&
      kept.has(spec.url),
  );
  kept.set(spec.url, bad).set('other', good);
  assert(
    (await rejects(() =>
      modelBytes(spec, cache, async () => {
        throw new Error('offline');
      }),
    )) &&
      !kept.has(spec.url) &&
      kept.has('other'),
  );
  kept.set(spec.url, bad);
  assert(dec(await run(spec, cache)) === 'model' && fetches === 1 && dec(kept.get(spec.url)) === 'model');
  for (const [entries, wantF, wantOther] of [
    [
      [
        [hf, good],
        [otherHf, good],
      ],
      0,
      true,
    ],
    [[[hf, bad]], 1, false],
  ] as [[string, ArrayBuffer][], number, boolean][]) {
    kept.clear();
    entries.forEach(([k, v]) => kept.set(k, v));
    fetches = 0;
    assert(
      dec(await run(moved, withKeys)) === 'model' &&
        fetches === wantF &&
        dec(kept.get(spec.url)) === 'model' &&
        !kept.has(hf) &&
        kept.has(otherHf) === wantOther,
    );
  }
});

test('YOLOX input letterbox, decode/NMS, and ONNX SHA-256', () => {
  const inp = yoloxInput(solid(832, 416, [200, 100, 50, 255])),
    n = 416 * 416,
    raw = new Float32Array(3549 * 85),
    k = 52 * 52 + 26 * 26 + 4 * 13 + 5;
  for (const [idx, vals, cls] of [
    [k, [0.5, 0.5, Math.log(4), Math.log(2), 0.9], [[10, 0.9]]],
    [k + 1, [-0.5, 0.5, Math.log(4), Math.log(2), 0.8], [[11, 0.8]]],
    [
      52 * 52 + 10,
      [0, 0, 1, 1, 0.9],
      [
        [12, 0.9],
        [10, 0.4],
      ],
    ],
    [100, [0, 0, 0, 0, 0.99], [[5, 0.99]]],
  ] as [number, number[], [number, number][]][]) {
    raw.set(vals, idx * 85);
    for (const [c, v] of cls) raw[idx * 85 + c] = v;
  }
  const boxes = yoloxDecode(raw, 0.5, 832, 416);
  near(inp.r, 0.5, 1e-3);
  near(boxes[0].score, 0.81, 1e-3);
  [224 / 832, 224 / 416, 256 / 832, 128 / 416].forEach((v, i) => near(boxes[0].box[i], v, 1e-3));
  assert(
    inp.data[0] === 50 &&
      inp.data[n] === 100 &&
      inp.data[2 * n] === 200 &&
      inp.data[300 * 416 + 10] === 114 &&
      boxes.length === 1 &&
      boxes[0].cls === 'bus',
  );
  for (const m of ['nano', 'tiny_int8'] as const)
    assert(
      crypto
        .createHash('sha256')
        .update(fs.readFileSync(path.join(ROOT, 'data', YOLOX_MODELS[m].file)))
        .digest('hex') === YOLOX_MODELS[m].sha256,
      m,
    );
});

await testAsync(
  'YOLOX host: detects in its worker, on the page where that cannot open the model, and says when the worker is gone',
  async () => {
    const workers: FakeWorker[] = [],
      answers: Record<string, (() => object) | null> = {},
      { openYoloxHost } = await loadMod('yolox-host.ts', SRC_URL);
    class FakeWorker {
      onmessage: ((e: { data: object }) => void) | null = null;
      onerror: ((e: { message: string; preventDefault(): void }) => void) | null = null;
      terminated = false;
      constructor() {
        workers.push(this);
      }
      postMessage(a: { type: string; id: number }) {
        queueMicrotask(() => answers[a.type] && this.onmessage?.({ data: { id: a.id, ...answers[a.type]!() } }));
      }
      terminate() {
        this.terminated = true;
      }
    }
    const pageRun = {
      InferenceSession: {
        create: async () => ({
          inputNames: ['images'],
          run: async () => ({
            out: { data: new Float32Array(3549 * 85), dims: [] },
          }),
        }),
      },
      Tensor: class {},
    };
    let onPage = 0;
    const open = (inWorker = true) => openYoloxHost(async () => (onPage++, pageRun), inWorker),
      rgba = () => new Uint8ClampedArray(416 * 416 * 4),
      model = new ArrayBuffer(8);
    const fails = (p: Promise<unknown>) =>
        p.then(
          () => '',
          (e: Error) => e.message,
        ),
      found = [{ box: [0, 0, 1, 1], score: 0.9, cls: 'bus' }];
    const g = globalThis as Record<string, unknown>,
      document = { baseURI: 'http://localhost/' },
      quiet = { ...console, warn: () => {} };
    await withGlobals(
      {
        Worker: FakeWorker,
        document,
        __YOLOX_WORKER__: 'yolox-worker.js',
        __ORT_DIST__: 'ort/',
        self: g,
        console: quiet,
      },
      async () => {
        Object.assign(answers, {
          runtime: () => ({}),
          model: () => ({}),
          detect: () => ({ found, ms: 7 }),
        });
        const a = await open();
        await a.open(model);
        eq(
          [a.where, await a.detect(rgba(), 1, 416, 416), onPage, model.byteLength],
          ['worker', { found, ms: 7 }, 0, 8],
        );
        answers.detect = null;
        const under = [a.detect(rgba(), 1, 416, 416), a.detect(rgba(), 1, 416, 416)].map(fails);
        workers[0].onerror!({ message: 'crashed', preventDefault() {} });
        eq(
          [await Promise.all(under), await fails(a.detect(rgba(), 1, 416, 416)), a.broken, workers[0].terminated],
          [['crashed', 'crashed'], 'crashed', true, true],
        );
        answers.model = () => ({ error: 'no memory' });
        const b = await open();
        await b.open(model);
        eq(
          [b.where, b.broken, (await b.detect(rgba(), 1, 416, 416)).found, onPage, workers[1].terminated],
          ['page', false, [], 1, true],
        );
        Object.assign(answers, {
          model: () => ({}),
          detect: () => ({ error: 'no inference' }),
        });
        const c = await open();
        await c.open(model);
        eq(
          [
            await fails(c.detect(rgba(), 1, 416, 416)),
            c.broken,
            workers[2].terminated,
            (await open(false)).where,
            workers.length,
          ],
          ['no inference', true, true, 'page', 3],
        );
        answers.runtime = () => ({ error: 'no script' });
        eq([(await open()).where, workers[3].terminated, onPage], ['page', true, 3]);
        g.Worker = undefined;
        eq([(await open()).where, workers.length, onPage], ['page', 4, 4]);
      },
    );
  },
);

group('Scan thumbnails & stopvision route');
const referencesDir = path.join(ROOT, 'data/stop-images/p'),
  references = fs
    .readdirSync(referencesDir)
    .filter((f) => f.endsWith('.js'))
    .map((f) => fs.readFileSync(path.join(referencesDir, f), 'utf8')),
  packed = scanPack(references);
test('Scan reads every local reference from the same countrywide download', () => {
  const read = readScanPack(packed);
  let count = 0;
  for (const file of references)
    for (const m of file.matchAll(/^STOP_IMAGES_TILE\("(\d+_\d+)",(.*)\);$/gm)) {
      assert(JSON.stringify(read(m[1])) === JSON.stringify(JSON.parse(m[2])), m[1]);
      count++;
    }
  assert(count > 0 && read('unknown') === null);
});

test('stop-images/thumbs: all own copies present, valid WebP, licensed, under budget', () => {
  type Photo = [string, string, number | null, number | null, string, string, string, string];
  const DIR = path.join(ROOT, 'data/stop-images'),
    THUMBS = path.join(DIR, 'thumbs'),
    photos: Photo[] = [];
  for (const f of fs.readdirSync(path.join(DIR, 'p')).filter((x) => x.endsWith('.js')))
    for (const m of fs.readFileSync(path.join(DIR, 'p', f), 'utf8').matchAll(/^STOP_IMAGES_TILE\("[\d_]+",(.*)\);$/gm))
      for (const refs of Object.values((JSON.parse(m[1]) as { s?: Record<string, Photo[]> }).s || {}))
        photos.push(...refs);
  const OWN = /^t:([0-9a-f]{16}):(.*)$/,
    own = photos.filter((p) => OWN.test(p[4]));
  const named = new Set(own.map((p) => OWN.exec(p[4])![1])),
    files = fs.existsSync(THUMBS) ? fs.readdirSync(THUMBS) : [],
    fileSet = new Set(files);
  const bufs = files.map((f) => fs.readFileSync(path.join(THUMBS, f)));
  assert(
    photos.length > 50000 &&
      own.length > 2000 &&
      !photos.some((p) => p[1] === 'sbb') &&
      photos.every(
        (p) =>
          OWN.test(p[4]) ||
          p[4].startsWith('m:') ||
          p[4].startsWith('c:') ||
          new URL(p[4].slice(2)).hostname === 'upload.wikimedia.org',
      ) &&
      own.every(
        (p) =>
          /^(p|u):https:\/\//.test(OWN.exec(p[4])![2]) &&
          /^(CC[- ]BY(-SA)?|CC0|Public domain)/i.test(p[6]) &&
          p[5].length > 0,
      ) &&
      [...named].every((h) => fileSet.has(`${h}.webp`)) &&
      files.every((f) => /^[0-9a-f]{16}\.webp$/.test(f) && named.has(f.slice(0, 16))) &&
      bufs.every(
        (b) => b.toString('latin1', 0, 4) === 'RIFF' && b.toString('latin1', 8, 12) === 'WEBP' && b.length < 12_000,
      ) &&
      bufs.reduce((a, b) => a + b.length, 0) < 30e6,
  );
});

await testAsync('stopvision checkRoute matches departure platform labels to stop edges', async () => {
  type SvDbg = {
    setApp(a: unknown): void;
    checkRoute(r: object): Promise<void>;
    routeLive(): {
      found: boolean;
      edge: number | null;
      exact: boolean;
    } | null;
  };
  await withGlobals({ window: globalThis }, async () => {
    const { STOPVISION } = (await import('../src/stopvision.ts' as string)) as { STOPVISION: { _debug: SvDbg } };
    const SV = STOPVISION._debug,
      edges = ['6', '7', 'H'].map((key) => ({
        ref: key,
        key,
        ll: [7.44, 46.95],
        bearing: null,
      }));
    let idx = 0;
    for (const [label, want] of [
      ['7', 1],
      ['Gleis 7', 1],
      ['7A-D', 1],
      ['Kante H', 2],
      ['h', 2],
      ['–', null],
      ['', null],
    ] as const) {
      SV.setApp({
        PLATFORMS: new Map([['8507000', { name: 'Bern', mode: 'train', edges }]]),
        due: async () => ({
          due: [
            {
              line: { name: 'IR 15' },
              headsign: 'Luzern',
              quayLabel: label,
              etaS: 120,
            },
          ],
        }),
      });
      await SV.checkRoute({
        uic: '8507000',
        line: 'IR 15',
        to: 'Luzern',
        time: `2026-12-10T10:0${idx++}:00Z`,
      });
      const live = SV.routeLive();
      check(
        !!live && live.found && live.edge === want && live.exact === (want != null),
        `stopvision "${label}" → edge ${want}`,
      );
    }
  });
});
await testAsync('Scan takes from the recorded signs what the shared matching makes of them', async () => {
  type Stop = { uic: string; st: { edges: { ref: string }[] } };
  type SvDbg = {
    clearEvidence(): void;
    setApp(a: unknown): void;
    findCandidates(): Promise<void> | void;
    candidates(): Stop[];
    recognised(c: Stop): 'sign' | 'photo' | null;
    edgeOf(c: Stop): { i: number; why: string } | null;
    useText(text: string, texts: SightText[], tap: boolean, size: [number, number], heading: null): Promise<void>;
  };
  type Photo = {
    id: string;
    uic: number;
    gps: LngLat;
    width: number;
    height: number;
    recognised: number[];
    edge: string | null;
    why: 'label' | 'destination' | null;
    lines: SightText[];
  };
  const read = (f: string) => fs.readFileSync(path.join(ROOT, f), 'utf8'),
    requested: string[] = [],
    fetch = async (url: string) => {
      requested.push(url);
      return new Response(new Uint8Array(packed));
    },
    script = (s: { src: string; onload?: () => void }) =>
      setImmediate(() => {
        requested.push(s.src);
        vm.runInThisContext(read(`data/${s.src}`));
        s.onload?.();
      }),
    document = { createElement: () => ({}), querySelectorAll: () => [], head: { appendChild: script } },
    PLATFORMS = loadPlatformMap(platformKey, path.join(ROOT, 'data/stops/platforms.js')),
    photos = JSON.parse(read('shared/ar-cases/signs.json')) as Photo[],
    wrong: string[] = [];
  await withGlobals(
    {
      window: globalThis,
      document,
      location: { href: 'https://localhost/' },
      fetch,
      __STOP_REFERENCES__: 'stop-references.bin',
    },
    async () => {
      const { STOPVISION } = (await import('../src/stopvision.ts' as string)) as { STOPVISION: { _debug: SvDbg } },
        SV = STOPVISION._debug;
      for (const p of photos) {
        SV.setApp({ PLATFORMS, position: () => ({ ll: p.gps, acc: 15, age: 0 }), toast() {} });
        SV.clearEvidence();
        await SV.findCandidates();
        await SV.useText(p.lines.map((l) => l[0]).join('\n'), p.lines, false, [p.width, p.height], null);
        const named = SV.candidates().filter((c) => SV.recognised(c) === 'sign'),
          own = SV.candidates().find((c) => c.uic === String(p.uic)),
          edge = own && SV.edgeOf(own),
          by = { 'Platform sign read': 'label', 'Destination read': 'destination' }[edge?.why ?? ''] ?? null,
          ref = own?.st.edges[edge?.i ?? -1]?.ref,
          got = [named.map((c) => +c.uic), by && (ref || `#${edge!.i}`), by],
          want = [p.recognised, p.edge, p.why];
        if (JSON.stringify(got) !== JSON.stringify(want))
          wrong.push(`${p.id}: ${JSON.stringify(got)}, not ${JSON.stringify(want)}`);
      }
    },
  );
  eq(requested, ['stop-images/index.js', 'stop-references.bin']);
  assert(!wrong.length, wrong.join('\n        '));
});
finish('ar');
