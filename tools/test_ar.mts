// Merged AR, display OCR, YOLOX, Scan thumbnails, and stopvision route tests.
// Replaces: test_artrack, test_arcore, test_ppocr, test_yolox, test_stop_thumbs, test_stopvision_route.
import crypto from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import { createArSession } from '../src/artrack.ts';
import type { ArBoard, ArBoardEntry, ArBox, ArEvent, ArLabelKind, ArRide, ArText } from '../src/artrack.ts';
import { pictureTime } from '../src/pictime.ts';
import { ARCORE as A } from '../src/arcore.ts';
import type { ArCandidate, ArDetection, ArExpectation, ArReading } from '../src/arcore.ts';
import { ctcDecode, dbBoxes, detInput, modelBytes, recInput, resizeRegion, PPOCR_LIMITS } from '../src/ppocr.ts';
import { PPOCR_LATIN_CHARS } from '../src/ppocr-chars.ts';
import { hfOldKey } from '../src/util.ts';
import { YOLOX_MODELS, yoloxDecode, yoloxInput } from '../src/yolox.ts';
import { ROOT, assert, check, finish, group, near, test, testAsync } from './test-util.mts';

// ======================================================================
// 1. AR tracking & label rules (src/artrack.ts, src/pictime.ts)
// ======================================================================
group('AR tracking (artrack.ts)');
const SD = '2026-11-24';
const E = (tripId: string, line: string, headsign: string, more: Partial<ArBoardEntry> = {}): ArBoardEntry => ({
  tripId, serviceDate: SD, line, headsign, quayId: 'Q-A', quayLabel: 'A', state: 'approaching', etaS: 120, dep: 1, ...more,
});
const MINE = E('T10a', '10', 'Ostermundigen, Rüti', { servesTo: true, etaS: 240 });
const BASE: ArBoardEntry[] = [
  MINE,
  E('T10b', '10', 'Köniz, Schliern', { servesTo: false, quayId: 'Q-B', quayLabel: 'B' }),
  E('T9a', '9', 'Wabern, Tram-Endstation', { servesTo: false }),
  E('T9b', '9', 'Bern, Wankdorf Bahnhof', { servesTo: false, quayId: 'Q-B', quayLabel: 'B' }),
  E('T19', '19', 'Blinzern', { servesTo: false }),
];
const RIDE: ArRide = {
  line: '10', destination: 'Ostermundigen, Rüti', mode: 'bus', tripId: 'T10a', serviceDate: SD, quayId: 'Q-A', quayLabel: 'A',
  stopsBefore: ['Bern, Zytglogge', 'Bern, Kursaal', 'Ostermundigen, Zollgasse'], dep: 1764000000,
};
const LEFT: ArBox = [0.05, 0.3, 0.35, 0.4], RIGHT: ArBox = [0.6, 0.3, 0.35, 0.4], WIDE: ArBox = [0.05, 0.3, 0.9, 0.4];
const mv = (b: ArBox, dx: number): ArBox => [b[0] + dx, b[1], b[2], b[3]];
const brd = (entries = BASE, complete = true) => ({ entries, complete });
const RUTI: [string, string] = ['10', 'Ostermundigen Rüti'], WAB: [string, string] = ['9', 'Wabern'];
const relBox = (b: ArBox, rx: number, ry: number, rw: number, rh: number): ArBox => [
  b[0] + rx * b[2], b[1] + ry * b[3], rw * b[2], rh * b[3],
];
const displayOn = (box: ArBox, line: string, dest: string): ArText[] => [
  ...(line ? [{ text: line, box: relBox(box, 0.05, 0.08, 0.08, 0.08), score: 0.95 }] : []),
  ...(dest ? [{ text: dest, box: relBox(box, 0.16, 0.08, 0.6, 0.08), score: 0.95 }] : []),
];
const junk = (b: ArBox): ArText[] => [
  { text: 'WW', box: relBox(b, 0.1, 0.1, 0.1, 0.08), score: 0.9 },
  { text: 'KURZ', box: relBox(b, 0.3, 0.1, 0.2, 0.08), score: 0.9 },
];
const WEAK = (b: ArBox): ArText[] => [
  { text: '10', box: relBox(b, 0.05, 0.08, 0.08, 0.08), score: 0.75 },
  { text: 'Ostermundigen', box: relBox(b, 0.16, 0.08, 0.4, 0.08), score: 0.75 },
];
const TWO: ArText[] = [
  { text: '10', box: [0.08, 0.33, 0.03, 0.03], score: 0.95 },
  { text: 'Ostermundigen Rüti', box: [0.12, 0.33, 0.2, 0.03], score: 0.95 },
  { text: 'Wabern Tram-Endstation', box: [0.6, 0.33, 0.25, 0.03], score: 0.95 },
];

type Want = ArLabelKind | 'absent' | [ArLabelKind, RegExp];
interface Step {
  at: number;
  det?: Record<string, ArBox>;
  shift?: { dx: number; dy: number };
  words?: { captured: number; on: Record<string, [string, string]>; free?: ArText[] };
  board?: { entries: ArBoardEntry[]; complete?: boolean } | 'fail';
  expect: Record<string, Want>;
  banner?: RegExp;
}
function runArSuite(name: string, steps: Step[], ride: ArRide = RIDE) {
  let ses!: ReturnType<typeof createArSession>;
  test(name, () => {
    ses = createArSession(ride);
    const where: Record<string, { at: number; box: ArBox }[]> = {}, current: Record<string, ArBox> = {};
    const boxAt = (v: string, t: number) => {
      let best: ArBox | null = null;
      for (const s of where[v] || []) if (s.at <= t + 1e-9) best = s.box;
      return best;
    };
    for (const st of steps) {
      if (st.board === 'fail') ses.boardFailed(st.at);
      else if (st.board) ses.board({ at: st.at, entries: st.board.entries, complete: st.board.complete !== false } as ArBoard);
      if (st.det) {
        for (const k of Object.keys(current)) delete current[k];
        Object.assign(current, st.det);
        for (const [v, b] of Object.entries(st.det)) (where[v] ||= []).push({ at: st.at, box: b });
        ses.detections(Object.values(st.det).map((box) => ({ box, score: 0.9, cls: 'bus' })), st.at, st.shift || null);
      }
      if (st.words) {
        const capAt = st.words.captured;
        const onTexts = Object.entries(st.words.on).flatMap(([v, [l, d]]) => displayOn(boxAt(v, capAt)!, l, d));
        ses.words([...onTexts, ...(st.words.free || [])], capAt, st.at);
      }
      const labels = ses.labels(st.at);
      for (const [v, want] of Object.entries(st.expect)) {
        const box = current[v], l = box ? labels.find((x) => x.box === box) : undefined;
        const [kind, re] = Array.isArray(want) ? want : [want, null];
        const got = l ? l.kind : 'absent';
        assert(
          got === kind && (!re || (!!l && re.test(l.text))),
          `t=${st.at}: ${v} want ${kind}${re ? ' ' + re : ''}, got ${got}${l ? ` "${l.text}"` : ''}`,
        );
      }
      const allowed = new Set(Object.entries(st.expect).filter(([, w]) => {
        const k = Array.isArray(w) ? w[0] : w;
        return k === 'green' || k === 'red';
      }).map(([v]) => current[v]));
      for (const l of labels) {
        assert(!((l.kind === 'green' || l.kind === 'red') && !allowed.has(l.box)), `t=${st.at}: unexpected ${l.kind} "${l.text}"`);
      }
      if (st.banner) {
        const b = ses.banner(st.at).text;
        assert(st.banner.test(b), `t=${st.at}: banner "${b}" !~ ${st.banner}`);
      }
    }
  });
  return ses;
}
const seen = (from: number, to: number, want: Want | ((t: number) => Want), box = LEFT): Step[] => {
  const out: Step[] = [];
  for (let t = from + 0.5; t < to - 1e-9; t += 0.5) {
    out.push({ at: +t.toFixed(2), det: { A: box }, expect: { A: typeof want === 'function' ? want(t) : want } });
  }
  return out;
};

runArSuite('No label without a read', [
  { at: 0, board: brd([MINE]), det: { A: LEFT }, expect: { A: 'none' }, banner: /in 4 min/ },
  { at: 1, board: brd([{ ...MINE, etaS: 0, state: 'at-stop' }]), det: { A: LEFT }, expect: { A: 'none' }, banner: /at the stop now/ },
  { at: 2, board: brd([{ ...MINE, etaS: 600 }, BASE[2]]), det: { A: LEFT }, expect: { A: 'none' }, banner: /in 10 min/ },
]);
runArSuite('Green from read; red from two frames; expiry after 8s', [
  { at: 0, board: brd(), det: { A: LEFT, B: RIGHT }, expect: { A: 'none', B: 'none' } },
  {
    at: 0.3, det: { A: LEFT, B: RIGHT }, words: { captured: 0.3, on: { A: RUTI } },
    expect: { A: ['green', /Your bus 10 → Ostermundigen, Rüti/], B: 'none' },
  },
  {
    at: 0.6, det: { A: LEFT, B: RIGHT }, words: { captured: 0.6, on: { B: WAB } },
    expect: { A: 'green', B: ['neutral', /Display: 9 → Wabern/] },
  },
  {
    at: 0.9, det: { A: LEFT, B: RIGHT }, words: { captured: 0.9, on: { B: WAB } },
    expect: { A: 'green', B: ['red', /Not yours: 9 → Wabern/] },
  },
  { at: 9.5, det: { A: LEFT, B: RIGHT }, expect: { A: 'none', B: 'none' } },
]);
runArSuite('Out of service needs two frames', [
  { at: 0, board: brd(), det: { A: LEFT }, expect: { A: 'none' } },
  { at: 0.3, det: { A: LEFT }, words: { captured: 0.3, on: { A: ['', 'Ausser Betrieb'] } }, expect: { A: ['neutral', /not in service/] } },
  { at: 0.6, det: { A: LEFT }, words: { captured: 0.6, on: { A: ['', 'Ausser Betrieb'] } }, expect: { A: ['red', /Not in service/] } },
]);
runArSuite('Crossing, late pre-crossing read, and lost tracks', [
  { at: 0, board: brd(), det: { A: LEFT, B: RIGHT }, expect: { A: 'none', B: 'none' } },
  { at: 0.3, det: { A: LEFT, B: RIGHT }, words: { captured: 0.3, on: { A: RUTI } }, expect: { A: 'green', B: 'none' } },
  { at: 0.6, det: { A: mv(LEFT, 0.1), B: mv(RIGHT, -0.1) }, expect: { A: 'green', B: 'none' } },
  { at: 0.9, det: { A: mv(LEFT, 0.2), B: mv(RIGHT, -0.2) }, expect: { A: 'none', B: 'none' } },
  { at: 1.2, det: { A: mv(LEFT, 0.3), B: mv(RIGHT, -0.3) }, expect: { A: 'none', B: 'none' } },
  { at: 1.5, det: { A: mv(LEFT, 0.45), B: mv(RIGHT, -0.45) }, expect: { A: 'none', B: 'none' } },
  {
    at: 1.8, det: { A: mv(LEFT, 0.45), B: mv(RIGHT, -0.45) },
    words: { captured: 0.45, on: { A: RUTI } }, expect: { A: 'none', B: 'none' },
  },
  { at: 2.1, det: { A: mv(LEFT, 0.45) }, expect: { A: 'none' } },
  { at: 3.6, det: { A: mv(LEFT, 0.45) }, expect: { A: 'none' } },
  {
    at: 3.9, det: { A: mv(LEFT, 0.45), C: mv(RIGHT, -0.45) },
    words: { captured: 3.9, on: { C: RUTI } }, expect: { A: 'none', C: 'green' },
  },
]);
runArSuite('Ambiguous match, fast pan, wrong-sign gyro, pan near jerk limit', [
  { at: 0, board: brd(), det: { A: [0.3, 0.3, 0.3, 0.4] }, words: { captured: 0, on: { A: RUTI } }, expect: { A: 'green' } },
  { at: 0.3, det: { A: [0.22, 0.3, 0.3, 0.4], X: [0.38, 0.3, 0.3, 0.4] }, expect: { A: 'none', X: 'none' } },
]);
runArSuite('Slow pan keeps label; fast pan revokes', [
  { at: 0, board: brd(), det: { A: LEFT }, words: { captured: 0, on: { A: RUTI } }, expect: { A: 'green' } },
  { at: 0.3, det: { A: mv(LEFT, 0.2) }, shift: { dx: 0.2, dy: 0 }, expect: { A: 'green' } },
  { at: 0.6, det: { A: mv(LEFT, 0.6) }, shift: { dx: 0.4, dy: 0 }, expect: { A: 'none' } },
]);
runArSuite('Late read binds to vehicle at capture time; 4.5s late dropped', [
  { at: 0, board: brd(), det: { A: LEFT }, expect: { A: 'none' } },
  { at: 0.33, det: { A: mv(LEFT, 0.08) }, expect: { A: 'none' } },
  { at: 0.66, det: { A: mv(LEFT, 0.16), B: mv(LEFT, -0.1) }, expect: { A: 'none', B: 'none' } },
  { at: 0.99, det: { A: mv(LEFT, 0.24), B: mv(LEFT, -0.02) }, expect: { A: 'none', B: 'none' } },
  { at: 1.32, det: { A: mv(LEFT, 0.32), B: mv(LEFT, 0.06) }, expect: { A: 'none', B: 'none' } },
  {
    at: 1.6, det: { A: mv(LEFT, 0.32), B: mv(LEFT, 0.06) },
    words: { captured: 0.33, on: { A: RUTI } }, expect: { A: 'green', B: 'none' },
  },
  { at: 7, det: { A: mv(LEFT, 0.32), B: mv(LEFT, 0.06) }, words: { captured: 2.5, on: { B: RUTI } }, expect: { B: 'none' } },
]);
runArSuite('Small far vehicle, doubted neighbour, lost-track replacement, same-picture reads', [
  { at: 0, board: brd(), det: { BIG: [0, 0.2, 0.6, 0.7], FAR: [0.7, 0.35, 0.2, 0.15] }, expect: { BIG: 'none', FAR: 'none' } },
  {
    at: 0.3, det: { BIG: [0, 0.2, 0.6, 0.7], FAR: [0.7, 0.35, 0.2, 0.15] },
    words: { captured: 0.3, on: { FAR: WAB } }, expect: { BIG: 'none', FAR: 'neutral' },
  },
  {
    at: 0.6, det: { BIG: [0, 0.2, 0.6, 0.7], FAR: [0.7, 0.35, 0.2, 0.15] },
    words: { captured: 0.6, on: { FAR: WAB } }, expect: { BIG: 'none', FAR: 'red' },
  },
]);
runArSuite('Vehicle in doubt keeps text from containing box', [
  { at: 0, board: brd(), det: { A: [0.3, 0.3, 0.3, 0.4], C: [0, 0.2, 0.7, 0.6] }, expect: { A: 'none', C: 'none' } },
  {
    at: 0.3, det: { A: [0.27, 0.3, 0.3, 0.4], X: [0.33, 0.3, 0.3, 0.4], C: [0, 0.2, 0.7, 0.6] },
    expect: { A: 'none', X: 'none', C: 'none' },
  },
  {
    at: 0.6, det: { A: [0.27, 0.3, 0.3, 0.4], X: [0.33, 0.3, 0.3, 0.4], C: [0, 0.2, 0.7, 0.6] },
    words: { captured: 0, on: { A: RUTI } }, expect: { C: 'none' },
  },
  {
    at: 0.65, det: { A: [0.27, 0.3, 0.3, 0.4], X: [0.33, 0.3, 0.3, 0.4], C: [0, 0.2, 0.7, 0.6] },
    words: { captured: 0.01, on: { A: RUTI } }, expect: { C: 'none' },
  },
]);
runArSuite('Lost vehicle replacement & same-picture reads', [
  { at: 0, board: brd(), det: { A: LEFT }, words: { captured: 0, on: { A: RUTI } }, expect: { A: 'green' } },
  { at: 0.2, det: {}, expect: {} },
  { at: 0.5, det: { B: LEFT }, expect: { B: 'none' } },
  { at: 0.8, det: { B: LEFT }, words: { captured: 0.6, on: { B: WAB } }, expect: { B: 'neutral' } },
  { at: 1.0, det: { B: LEFT }, words: { captured: 0.65, on: { B: WAB } }, expect: { B: ['neutral', /Display: 9/] } },
  { at: 1.2, det: { B: LEFT }, words: { captured: 1.2, on: { B: WAB } }, expect: { B: 'red' } },
]);
runArSuite('Joining two reads, crossing merge, swallowed box, gyro sign, pan near jerk, out-of-order', [
  { at: 0.1, board: brd(), det: { A: [0.1, 0.3, 0.3, 0.4], B: [0.43, 0.3, 0.3, 0.4] }, expect: { A: 'none', B: 'none' } },
  {
    at: 0.12, det: { A: [0.1, 0.3, 0.3, 0.4], B: [0.43, 0.3, 0.3, 0.4] },
    words: {
      captured: 0.1, on: {},
      free: [
        { text: 'Bernmobil', box: [0.15, 0.4, 0.15, 0.05], score: 0.95 },
        { text: '10', box: [0.44, 0.33, 0.02, 0.03], score: 0.95 },
        { text: 'Rüti', box: [0.465, 0.33, 0.045, 0.03], score: 0.95 },
      ],
    },
    expect: { A: 'none', B: 'green' },
  },
  {
    at: 0.22, det: { A: [0.22, 0.3, 0.3, 0.4], B: [0.55, 0.3, 0.3, 0.4] },
    words: { captured: 0.22, on: {}, free: [{ text: 'Bernmobil', box: [0.27, 0.4, 0.15, 0.05], score: 0.95 }] },
    expect: { A: 'none', B: 'green' },
  },
  { at: 0.5, det: { A: [0.22, 0.3, 0.3, 0.4] }, expect: { A: 'none' } },
]);
runArSuite('Merged boxes, wrong-sign gyro, pan near jerk, out-of-order drops', [
  {
    at: 0, board: brd(), det: { A: [0.1, 0.3, 0.3, 0.4], B: [0.46, 0.3, 0.3, 0.4] },
    words: { captured: 0, on: { A: RUTI } }, expect: { A: 'green', B: 'none' },
  },
  { at: 0.33, det: { X: [0.25, 0.3, 0.3, 0.4] }, expect: { X: 'none' } },
  {
    at: 1.0, det: { S: [0.3, 0.35, 0.12, 0.12], M: [0.45, 0.3, 0.3, 0.3] },
    words: { captured: 1.0, on: { S: RUTI } }, expect: { S: 'green', M: 'none' },
  },
  { at: 1.33, det: { M: [0.25, 0.25, 0.5, 0.6] }, expect: { M: 'none' } },
  {
    at: 2.0, det: { A: [0.1, 0.3, 0.25, 0.4], B: [0.45, 0.3, 0.25, 0.4] },
    words: { captured: 2.0, on: { A: RUTI } }, expect: { A: 'green', B: 'none' },
  },
  {
    at: 2.33, det: { A: [-0.05, 0.3, 0.25, 0.4], B: [0.3, 0.3, 0.25, 0.4] },
    shift: { dx: 0.2, dy: 0 }, expect: { A: 'none', B: 'none' },
  },
  {
    at: 3.0, det: { L: [0.2, 0.3, 0.18, 0.4], R: [0.42, 0.3, 0.18, 0.4] },
    words: { captured: 3.0, on: { R: RUTI } }, expect: { L: 'none', R: 'green' },
  },
  {
    at: 3.33, det: { L: [0.42, 0.3, 0.18, 0.4], R: [0.64, 0.3, 0.18, 0.4] },
    shift: { dx: 0.22, dy: 0 }, expect: { L: 'none', R: 'none' },
  },
  { at: 3.1, det: { L: LEFT }, expect: {} },
]);
runArSuite('Board freshness, completeness, and no-board mode', [
  { at: 0, board: brd(BASE, false), det: { A: LEFT, B: RIGHT }, expect: { A: 'none' } },
  {
    at: 0.3, det: { A: LEFT, B: RIGHT }, words: { captured: 0.3, on: { A: RUTI, B: WAB } },
    expect: { A: ['neutral', /Display: 10 → Ostermundigen, Rüti/], B: 'neutral' },
  },
  { at: 0.5, det: { A: LEFT, B: RIGHT }, words: { captured: 0.5, on: { A: RUTI, B: WAB } }, expect: { A: 'neutral', B: 'red' } },
  { at: 0.6, board: brd(), det: { A: LEFT, B: RIGHT }, words: { captured: 0.6, on: { A: RUTI, B: WAB } }, expect: { A: 'green', B: 'red' } },
  {
    at: 15.6, board: 'fail', det: { A: LEFT, B: RIGHT },
    words: { captured: 15.6, on: { A: RUTI, B: WAB } }, expect: { A: 'green', B: 'neutral' }, banner: /in \d min/,
  },
  { at: 15.9, det: { A: LEFT, B: RIGHT }, words: { captured: 15.9, on: { A: RUTI, B: WAB } }, expect: { A: 'green', B: 'red' } },
  { at: 30.6, board: 'fail', det: { A: LEFT, B: RIGHT }, expect: { A: 'none', B: 'none' } },
  { at: 30.9, det: { A: LEFT, B: RIGHT }, words: { captured: 30.9, on: { A: RUTI, B: WAB } }, expect: { A: 'green', B: 'neutral' } },
  { at: 31.2, det: { A: LEFT, B: RIGHT }, words: { captured: 31.2, on: { A: RUTI, B: WAB } }, expect: { A: 'green', B: 'red' } },
  { at: 40.0, det: { A: LEFT, B: RIGHT }, words: { captured: 40.0, on: { A: RUTI, B: WAB } }, expect: { A: 'green', B: 'neutral' } },
  { at: 40.3, det: { A: LEFT, B: RIGHT }, words: { captured: 40.3, on: { A: RUTI, B: WAB } }, expect: { A: 'green', B: 'red' } },
  {
    at: 40.7, det: { A: LEFT, B: RIGHT },
    expect: { A: ['neutral', /Display: 10/], B: ['neutral', /Display: 9/] }, banner: /live times unavailable/,
  },
  { at: 41.0, det: { A: LEFT, B: RIGHT }, words: { captured: 41.0, on: { A: RUTI, B: WAB } }, expect: { A: 'neutral', B: 'neutral' } },
  { at: 41.3, board: brd(), det: { A: LEFT, B: RIGHT }, words: { captured: 41.3, on: { A: RUTI, B: WAB } }, expect: { A: 'green', B: 'red' } },
]);
runArSuite('No board at all: strict 3-frame neutral only', [
  { at: 0, det: { A: LEFT }, expect: { A: 'none' }, banner: /live times unavailable/ },
  { at: 0.5, det: { A: LEFT }, words: { captured: 0.5, on: { A: RUTI } }, expect: { A: 'none' } },
  { at: 1.0, det: { A: LEFT }, words: { captured: 1.0, on: { A: RUTI } }, expect: { A: 'none' } },
  { at: 1.5, det: { A: LEFT }, words: { captured: 1.5, on: { A: RUTI } }, expect: { A: ['neutral', /Display: 10/] } },
]);
runArSuite('Banner follows planned trip, wrong quay, missing, cancelled', [
  {
    at: 0, board: brd([E('T10z', '10', 'Ostermundigen, Rüti', { etaS: 30, servesTo: true }), MINE]),
    expect: {}, banner: /10 → Ostermundigen, Rüti · in 4 min$/,
  },
  { at: 1, board: brd([{ ...MINE, quayId: 'Q-C', quayLabel: 'C' }]), expect: {}, banner: /leaves from C today/ },
  { at: 2, board: brd(BASE.slice(1)), expect: {}, banner: /not on the live board/ },
  { at: 3, board: brd([{ ...MINE, cancelled: true }]), expect: {}, banner: /cancelled/ },
]);
runArSuite('Twins, express/local, servesTo, pickup:false, departed express', [
  {
    at: 0, board: brd([...BASE, E('T10c', '10', 'Ostermundigen, Rüti', { servesTo: true, etaS: 400 })]),
    det: { A: LEFT, B: RIGHT }, expect: { A: 'none', B: 'none' },
  },
  { at: 0.3, det: { A: LEFT, B: RIGHT }, words: { captured: 0.3, on: { A: RUTI } }, expect: { A: 'green', B: 'none' } },
  {
    at: 0.6, det: { A: LEFT, B: RIGHT }, words: { captured: 0.6, on: { B: RUTI } },
    expect: { A: ['neutral', /Display: 10/], B: ['neutral', /Display: 10/] },
  },
  { at: 1.0, det: { A: LEFT }, words: { captured: 1.0, on: { A: RUTI } }, expect: { A: 'green' } },
  {
    at: 2.0, board: brd([...BASE, E('T10x', '10', 'Ostermundigen, Rüti', { servesTo: false, etaS: 60 })]),
    det: { A: LEFT }, words: { captured: 2.0, on: { A: RUTI } }, expect: { A: 'neutral' },
  },
  {
    at: 3.0, board: brd([...BASE, E('T10x', '10', 'Ostermundigen, Rüti', { servesTo: undefined })]),
    det: { A: LEFT }, words: { captured: 3.0, on: { A: RUTI } }, expect: { A: 'neutral' },
  },
  {
    at: 4.0, board: brd([...BASE, E('T10y', '10', 'Ostermundigen, Rüti', { dep: null, servesTo: true })]),
    det: { A: LEFT }, words: { captured: 4.0, on: { A: RUTI } }, expect: { A: 'neutral' },
  },
  {
    at: 5.0, board: brd([{ ...MINE, servesTo: false }, ...BASE.slice(1)]),
    det: { A: LEFT }, words: { captured: 5.0, on: { A: RUTI } }, expect: { A: 'neutral' },
  },
  {
    at: 6.0, board: brd([{ ...MINE, servesTo: undefined }, ...BASE.slice(1)]),
    det: { A: LEFT }, words: { captured: 6.0, on: { A: RUTI } }, expect: { A: 'green' },
  },
  {
    at: 7.0, board: brd([...BASE, E('T10x', '10', 'Ostermundigen, Rüti', { servesTo: false, state: 'departed', etaS: -60 })]),
    det: { A: LEFT }, words: { captured: 7.0, on: { A: RUTI } }, expect: { A: 'neutral' },
  },
  {
    at: 8.0, board: brd([...BASE, E('T10y', '10', 'Ostermundigen, Rüti', { servesTo: true, pickup: false })]),
    det: { A: LEFT }, words: { captured: 8.0, on: { A: RUTI } }, expect: { A: 'neutral' },
  },
]);
runArSuite('Short turn: red after two frames', [
  { at: 0, board: brd([...BASE, E('T10s', '10', 'Ostermundigen, Zollgasse', { servesTo: false })]), det: { A: LEFT }, expect: { A: 'none' } },
  { at: 0.3, det: { A: LEFT }, words: { captured: 0.3, on: { A: ['10', 'Zollgasse'] } }, expect: { A: ['neutral', /Zollgasse/] } },
  {
    at: 0.6, det: { A: LEFT }, words: { captured: 0.6, on: { A: ['10', 'Zollgasse'] } },
    expect: { A: ['red', /Not yours: 10 → Ostermundigen, Zollgasse/] },
  },
]);
runArSuite('Short turn needs two frames naming it; correlated misreads give no red; Bahnhof vs Wankdorf Bahnhof', [
  { at: 0, board: brd([E('T7a', '7', 'Bern, Ostring', { servesTo: true }), ...BASE.slice(1)]), det: { A: LEFT }, expect: { A: 'none' } },
  { at: 0.3, det: { A: LEFT }, words: { captured: 0.3, on: { A: ['7', 'Bern Kursaal'] } }, expect: { A: 'none' } },
  { at: 0.6, det: { A: LEFT }, words: { captured: 0.6, on: { A: ['7', 'Detrina'] } }, expect: { A: 'none' } },
  { at: 1.2, det: { A: LEFT }, words: { captured: 1.2, on: { A: ['7', 'Detria'] } }, expect: { A: 'none' } },
], { line: '7', destination: 'Bern, Ostring', mode: 'tram', tripId: 'T7a', serviceDate: SD, stopsBefore: ['Bern, Kursaal'] });
runArSuite('Bern Bahnhof vs Bern Wankdorf Bahnhof stay distinct', [
  {
    at: 0,
    board: brd([E('T20a', '20', 'Bern, Bahnhof', { servesTo: true }), E('T20b', '20', 'Bern Wankdorf, Bahnhof', { servesTo: false })]),
    det: { A: LEFT }, expect: { A: 'none' },
  },
  { at: 0.3, det: { A: LEFT }, words: { captured: 0.3, on: { A: ['20', 'Wankdorf Bahnhof'] } }, expect: { A: ['neutral', /Wankdorf/] } },
  { at: 0.6, det: { A: LEFT }, words: { captured: 0.6, on: { A: ['20', 'Wankdorf Bahnhof'] } }, expect: { A: 'red' } },
], { line: '20', destination: 'Bern, Bahnhof', mode: 'bus', tripId: 'T20a', serviceDate: SD });

// Memory rules
runArSuite('Memory: persists through garbled reads, lapses after 20s', [
  { at: 0, board: brd(), det: { A: LEFT }, expect: { A: 'none' } },
  { at: 0.3, det: { A: LEFT }, words: { captured: 0.3, on: { A: RUTI } }, expect: { A: 'green' } },
  { at: 0.9, det: { A: LEFT }, words: { captured: 0.9, on: { A: RUTI } }, expect: { A: 'green' } },
  { at: 1.5, det: { A: LEFT }, words: { captured: 1.5, on: {}, free: junk(LEFT) }, expect: { A: 'green' } },
  ...seen(1.5, 5, 'green'),
  { at: 5, det: { A: LEFT }, words: { captured: 5, on: {}, free: junk(LEFT) }, expect: { A: 'green' } },
  ...seen(5, 12, 'green'),
  { at: 12, board: brd(), det: { A: LEFT }, expect: { A: 'green' } },
  ...seen(12, 22, (t) => (t <= 20.9 ? 'green' : 'none')),
  { at: 22, board: brd(), det: { A: LEFT }, expect: { A: 'none' } },
]);
runArSuite('Memory: one contradiction hides, two forget, then new red', [
  { at: 0, board: brd(), det: { A: LEFT }, expect: { A: 'none' } },
  { at: 0.3, det: { A: LEFT }, words: { captured: 0.3, on: { A: RUTI } }, expect: { A: 'green' } },
  { at: 0.9, det: { A: LEFT }, words: { captured: 0.9, on: { A: RUTI } }, expect: { A: 'green' } },
  { at: 1.5, det: { A: LEFT }, words: { captured: 1.5, on: { A: WAB } }, expect: { A: 'none' } },
  ...seen(1.5, 4, 'none'),
  { at: 4, det: { A: LEFT }, words: { captured: 4, on: { A: RUTI } }, expect: { A: 'green' } },
  { at: 4.6, det: { A: LEFT }, words: { captured: 4.6, on: { A: WAB } }, expect: { A: 'none' } },
  { at: 5.2, det: { A: LEFT }, words: { captured: 5.2, on: { A: WAB } }, expect: { A: 'none' } },
  { at: 5.8, det: { A: LEFT }, words: { captured: 5.8, on: { A: WAB } }, expect: { A: ['neutral', /Wabern/] } },
  { at: 6.4, det: { A: LEFT }, words: { captured: 6.4, on: { A: WAB } }, expect: { A: 'red' } },
]);
runArSuite('Memory: sharp single picture remembered, weak single picture not', [
  { at: 0, board: brd(), det: { A: LEFT }, words: { captured: 0, on: { A: RUTI } }, expect: { A: 'green' } },
  ...seen(0, 2.5, 'green'),
  { at: 2.5, det: { A: LEFT }, words: { captured: 2.5, on: {}, free: junk(LEFT) }, expect: { A: 'green' } },
]);
runArSuite('Memory: weak picture lapses when garbled', [
  { at: 0, board: brd(), det: { A: LEFT }, words: { captured: 0, on: {}, free: WEAK(LEFT) }, expect: { A: 'green' } },
  ...seen(0, 2.5, 'green'),
  { at: 2.5, det: { A: LEFT }, words: { captured: 2.5, on: {}, free: junk(LEFT) }, expect: { A: 'none' } },
]);
runArSuite('Memory: remembered red, stale board revokes green/red, dropped departure clears red', [
  { at: 0, board: brd(), det: { A: LEFT }, words: { captured: 0, on: { A: WAB } }, expect: { A: 'neutral' } },
  { at: 0.6, det: { A: LEFT }, words: { captured: 0.6, on: { A: WAB } }, expect: { A: 'red' } },
  ...seen(0.6, 6, 'red'),
  { at: 6, det: { A: LEFT }, words: { captured: 6, on: {}, free: junk(LEFT) }, expect: { A: 'red' } },
  {
    at: 7, board: brd(BASE.filter((e) => e.tripId !== 'T9a')), det: { A: LEFT },
    words: { captured: 7, on: {}, free: junk(LEFT) }, expect: { A: 'none' },
  },
]);
runArSuite('Memory: stale board immediately strips remembered green', [
  { at: 0, board: brd(), det: { A: LEFT }, words: { captured: 0, on: { A: RUTI } }, expect: { A: 'green' } },
  { at: 0.6, det: { A: LEFT }, words: { captured: 0.6, on: { A: RUTI } }, expect: { A: 'green' } },
  ...seen(0.6, 15, 'green'),
  { at: 15, det: { A: LEFT }, words: { captured: 15, on: { A: RUTI } }, expect: { A: 'green' } },
  ...seen(15, 41, (t) => (t <= 35 ? 'green' : 'none')),
  { at: 41, det: { A: LEFT }, words: { captured: 41, on: { A: RUTI } }, expect: { A: ['neutral', /Display: 10/] } },
]);
runArSuite('Memory: crossing, flicker vs real neighbour, box size jump, two displays, incomplete board, late contradiction', [
  {
    at: 0, board: brd(), det: { A: [0.1, 0.3, 0.3, 0.4], B: [0.5, 0.3, 0.3, 0.4] },
    words: { captured: 0, on: { A: RUTI } }, expect: { A: 'green', B: 'none' },
  },
  {
    at: 0.6, det: { A: [0.12, 0.3, 0.3, 0.4], B: [0.48, 0.3, 0.3, 0.4] },
    words: { captured: 0.6, on: { A: RUTI } }, expect: { A: 'green', B: 'none' },
  },
  { at: 0.9, det: { A: [0.25, 0.3, 0.3, 0.4], B: [0.32, 0.3, 0.3, 0.4] }, expect: { A: 'none', B: 'none' } },
  { at: 1.2, det: { A: [0.1, 0.3, 0.3, 0.4], B: [0.5, 0.3, 0.3, 0.4] }, expect: { A: 'none', B: 'none' } },
]);
runArSuite('Memory: flicker edge box stays, 2-frame vanished neighbour wipes, size jump hides, nested box hides', [
  { at: 0, board: brd(), det: { A: [0.1, 0.3, 0.3, 0.4] }, words: { captured: 0, on: { A: RUTI } }, expect: { A: 'green' } },
  { at: 0.3, det: { A: [0.1, 0.3, 0.3, 0.4] }, words: { captured: 0.3, on: { A: RUTI } }, expect: { A: 'green' } },
  { at: 0.5, det: { A: [0.1, 0.3, 0.3, 0.4], P: [0.36, 0.38, 0.1, 0.2] }, expect: { A: 'green', P: 'none' } },
  { at: 0.7, det: { A: [0.1, 0.3, 0.34, 0.41] }, expect: { A: 'green' } },
  { at: 0.9, det: { A: [0.1, 0.3, 0.4, 0.45], S: [0.28, 0.35, 0.16, 0.2] }, expect: { A: 'none', S: 'none' } },
  { at: 1.1, det: { A: [0.1, 0.3, 0.4, 0.45] }, expect: { A: 'green' } },
  { at: 1.4, det: { A: [0.1, 0.3, 0.85, 0.45] }, expect: { A: 'none' } },
  { at: 1.7, det: { A: [0.1, 0.3, 0.85, 0.45] }, words: { captured: 1.7, on: { A: RUTI } }, expect: { A: 'green' } },
]);
runArSuite('Two-frame neighbour swallowed wipes; weak label lost on size jump; incomplete board not remembered', [
  {
    at: 0, board: brd(), det: { A: [0.1, 0.3, 0.3, 0.4], B: [0.42, 0.38, 0.12, 0.2] },
    words: { captured: 0, on: { A: RUTI } }, expect: { A: 'green', B: 'none' },
  },
  {
    at: 0.3, det: { A: [0.1, 0.3, 0.3, 0.4], B: [0.42, 0.38, 0.12, 0.2] },
    words: { captured: 0.3, on: { A: RUTI } }, expect: { A: 'green', B: 'none' },
  },
  { at: 0.6, det: { A: [0.1, 0.3, 0.44, 0.4] }, expect: { A: 'none' } },
  {
    at: 2.0, det: { C: [0.1, 0.3, 0.2, 0.4] },
    words: { captured: 2.0, on: {}, free: WEAK([0.1, 0.3, 0.2, 0.4]) }, expect: { C: 'green' },
  },
  { at: 2.3, det: { C: [0.1, 0.3, 0.6, 0.4] }, expect: { C: 'none' } },
]);
runArSuite('Two displays in one box (joined) give no label', [
  { at: 0, board: brd(), det: { W: WIDE }, expect: { W: 'none' } },
  { at: 0.3, det: { W: WIDE }, words: { captured: 0.3, on: {}, free: TWO.slice(0, 2) }, expect: { W: 'green' } },
  { at: 0.4, det: { W: WIDE }, words: { captured: 0.31, on: {}, free: TWO.slice(2) }, expect: { W: 'none' } },
]);
runArSuite('No memory from a clear read right after two displays in one box', [
  { at: 0, board: brd(), det: { W: WIDE }, expect: { W: 'none' } },
  { at: 0.3, det: { W: WIDE }, words: { captured: 0.3, on: {}, free: TWO }, expect: { W: 'none' } },
  ...[0.8, 1.3, 1.8, 2.3].map((at): Step => ({ at, det: { W: WIDE }, expect: {} })),
  { at: 2.6, det: { W: WIDE }, words: { captured: 2.6, on: {}, free: TWO.slice(0, 2) }, expect: { W: 'green' } },
  ...[3.1, 3.6, 4.1, 4.6].map((at): Step => ({ at, det: { W: WIDE }, expect: { W: 'green' } })),
  { at: 4.9, det: { W: WIDE }, words: { captured: 4.9, on: {}, free: junk(WIDE) }, expect: { W: 'none' } },
]);
runArSuite('Incomplete board does not remember', [
  { at: 0, board: brd(BASE, false), det: { A: LEFT }, expect: { A: 'none' } },
  { at: 0.3, det: { A: LEFT }, words: { captured: 0.3, on: { A: RUTI } }, expect: { A: ['neutral', /Display: 10/] } },
  { at: 0.9, det: { A: LEFT }, words: { captured: 0.9, on: { A: RUTI } }, expect: { A: ['neutral', /Display: 10/] } },
  { at: 1.2, board: brd(), det: { A: LEFT }, expect: { A: 'green' } },
  ...seen(1.2, 3.5, 'green'),
  { at: 3.5, det: { A: LEFT }, words: { captured: 3.5, on: {}, free: junk(LEFT) }, expect: { A: 'none' } },
]);
runArSuite('Late contradiction counts at its own moment', [
  { at: 0, board: brd(), det: { A: LEFT }, expect: { A: 'none' } },
  ...seen(0, 2.0, 'none'),
  { at: 2.0, det: { A: LEFT }, words: { captured: 2.0, on: { A: RUTI } }, expect: { A: 'green' } },
  { at: 2.4, det: { A: LEFT }, words: { captured: 2.4, on: {}, free: junk(LEFT) }, expect: { A: 'green' } },
  { at: 2.8, det: { A: LEFT }, words: { captured: 1.8, on: { A: WAB } }, expect: { A: 'none' } },
]);

// Context timing ordering & tentative digit tests
const OST = E('T7', '7', 'Bern, Ostring', { servesTo: true, live: true, etaS: 60 });
const W9 = (etaS: number) => E('T9w', '9', 'Wabern, Tram-Endstation', { servesTo: false, live: true, etaS });
const W19 = (etaS: number) => E('T19', '19', 'Wabern, Tram-Endstation', { servesTo: false, live: true, etaS });
const RIDE7: ArRide = { line: '7', destination: 'Bern, Ostring', mode: 'tram', tripId: 'T7', serviceDate: SD };
const RIDE9: ArRide = { line: '9', destination: 'Wabern, Tram-Endstation', mode: 'tram', tripId: 'T9w', serviceDate: SD };
const RIDE19: ArRide = { line: '19', destination: 'Wabern, Tram-Endstation', mode: 'tram', tripId: 'T19', serviceDate: SD };
const readFrames = (line: string, word: string): Step[] => [0.3, 0.9, 1.5].map((at) => ({
  at, det: { A: LEFT }, words: { captured: at, on: { A: [line, word] } }, expect: { A: 'none' },
}));
runArSuite('Context: Wabern orders nearer line first (9/19 vs 19/9)', [
  { at: 0, board: brd([OST, W9(30), W19(900)]), det: { A: LEFT }, expect: { A: 'none' } },
  { at: 0.3, det: { A: LEFT }, words: { captured: 0.3, on: { A: ['', 'Wabern'] } }, expect: {} },
  {
    at: 0.9, det: { A: LEFT }, words: { captured: 0.9, on: { A: ['', 'Wabern'] } },
    expect: { A: ['red', /^Not yours: 9\/19 → Wabern, Tram-Endstation$/] },
  },
], RIDE7);
runArSuite('Context: 19 closer than 9 puts 19 first', [
  { at: 0, board: brd([OST, W9(900), W19(30)]), det: { A: LEFT }, expect: { A: 'none' } },
  { at: 0.3, det: { A: LEFT }, words: { captured: 0.3, on: { A: ['', 'Wabern'] } }, expect: {} },
  {
    at: 0.9, det: { A: LEFT }, words: { captured: 0.9, on: { A: ['', 'Wabern'] } },
    expect: { A: ['red', /^Not yours: 19\/9 → Wabern, Tram-Endstation$/] },
  },
], RIDE7);
runArSuite('Context: garbled abern never red', [
  { at: 0, board: brd([OST, W9(30), W19(900)]), det: { A: LEFT }, expect: { A: 'none' } },
  ...readFrames('', 'abern'),
], RIDE7);
for (const far of [900, 30]) {
  for (const word of ['abern', 'Wabern']) {
    runArSuite(`Context: "${word}" for rider of 9 (19 eta=${far}): no colour`, [
      { at: 0, board: brd([W9(30), W19(far)]), det: { A: LEFT }, expect: { A: 'none' } },
      ...readFrames('', word),
    ], RIDE9);
  }
}
for (const ride of [RIDE9, RIDE19]) {
  runArSuite(`Tentative "y Wabern" for line ${ride.line}: no colour`, [
    { at: 0, board: brd([W9(30), W19(30)]), det: { A: LEFT }, expect: { A: 'none' } },
    ...readFrames('y', 'Wabern'),
  ], ride);
}

test('readTarget priority, pictureTime clock, and capture replay round-trip', () => {
  const ses = createArSession(RIDE);
  ses.board({ at: 0, entries: BASE, complete: true });
  for (const at of [0, 0.3, 0.9]) {
    ses.detections([{ box: LEFT, score: 0.9 }, { box: RIGHT, score: 0.9 }], at);
    if (at) ses.words(displayOn(LEFT, ...RUTI), at, at);
  }
  ses.detections([{ box: LEFT, score: 0.9 }, { box: RIGHT, score: 0.9 }], 1.0);
  const pick = ses.readTarget(1.0), again = ses.readTarget(1.05);
  assert(pick !== 'road' && pick[0] === RIGHT[0] && again !== 'road' && again[0] === RIGHT[0]);

  let cb: ((now: number, meta: { presentationTime?: number }) => void) | null = null;
  const video = {
    requestVideoFrameCallback: (f: typeof cb) => {
      cb = f;
      return 1;
    },
  };
  pictureTime(video, 1000);
  cb!(performance.now(), { presentationTime: performance.now() });
  const pa = pictureTime(video, 5000), pb = pictureTime(video, 9000);
  assert(pa === pb);
  cb!(performance.now(), { presentationTime: performance.now() });
  assert(pictureTime(video, 9500) >= pa && pictureTime({}, 1234) === 1234);

  interface Capture { ride: ArRide; log: ArEvent[]; expect?: { never?: ArLabelKind[]; during?: [number, number] } }
  type Labels = ReturnType<ReturnType<typeof createArSession>['labels']>;
  const replay = (cap: Capture, each: (ls: Labels, at: number) => void) => {
    const s = createArSession(cap.ride);
    for (const e of cap.log) {
      if (e.type === 'detections') {
        s.detections(e.dets as { box: ArBox; score: number; cls?: string }[], e.at, (e.shift as { dx: number; dy: number } | null) || null);
      } else if (e.type === 'words') {
        s.words(e.texts as ArText[], e.capturedAt as number, e.at);
      } else if (e.type === 'board' && e.board) {
        s.board(e.board as ArBoard);
      } else if (e.type === 'board_failed') {
        s.boardFailed(e.at);
      } else {
        continue;
      }
      each(s.labels(e.at), e.at);
    }
  };
  const rec = createArSession(RIDE);
  rec.board({ at: 0, entries: BASE, complete: true });
  for (const [at, withW] of [[0.3, true], [0.6, false], [0.9, true], [2.0, false]] as const) {
    rec.detections([{ box: LEFT, score: 0.9, cls: 'bus' }, { box: RIGHT, score: 0.9, cls: 'bus' }], at, null);
    if (withW) rec.words([...displayOn(LEFT, ...RUTI), ...displayOn(RIGHT, ...WAB)], at, at);
  }
  const shown = (ls: { track: number; kind: string; text: string }[]) => ls.map((l) => `${l.track}:${l.kind}:${l.text}`).join('|');
  let last = '';
  replay({ ride: RIDE, log: JSON.parse(JSON.stringify(rec.log())) }, (ls) => { last = shown(ls); });
  assert(last === shown(rec.labels(2.0)) && /green/.test(last) && /red/.test(last));

  const replaysDir = path.join(ROOT, 'tools', 'ar-replays');
  if (fs.existsSync(replaysDir)) {
    for (const f of fs.readdirSync(replaysDir).filter((n) => n.endsWith('.json'))) {
      const cap = JSON.parse(fs.readFileSync(path.join(replaysDir, f), 'utf8')) as Capture;
      const never = cap.expect?.never || [], during = cap.expect?.during;
      let bad = 0;
      replay(cap, (ls, at) => {
        if (!during || (at >= during[0] && at <= during[1])) {
          for (const l of ls) if (never.includes(l.kind)) bad++;
        }
      });
      assert(bad === 0, `${f}: ${bad} forbidden labels`);
    }
  }
});

// ======================================================================
// 2. ARCore display matching & Swift display-bench parity (src/arcore.ts)
// ======================================================================
group('ARCore & Display bench (arcore.ts)');
test('ARCORE text normalisation, single-frame match, multi-frame decision', () => {
  assert(A.words('9Wankdorf Bhf').join(' ') === '9 wankdorf bahnhof');
  assert(A.words('BernBhf').join(' ') === 'bern bahnhof' && A.words('Zürich, Hauptbahnhof').join(' ') === 'zurich hauptbahnhof');
  assert(A.lineKey('Bus 10') === '10' && A.lineKey('T 9') === '9' && A.lineKey('S7') === 's7');
  assert(A.isRouteToken('n1') && A.isRouteToken('10e') && !A.isRouteToken('wabern'));
  assert(A.destinationSimilarity('Wabern, Tram-Endstation', 'Wabern') >= 0.9);
  assert(A.destinationSimilarity('Bern, Wankdorf Bahnhof', 'Wankdorf Bhf') >= 0.9 && A.similarity('Saali', 'Soali') >= 0.85);
  assert(!A.sameDestination('Bern, Bahnhof', 'Bern Wankdorf, Bahnhof'));
  assert(!A.sameDisplay({ line: '10', destination: 'Bern, Bahnhof' }, { line: '10', destination: 'Bern Wankdorf, Bahnhof' }));
  assert(
    A.sameDestination('Wabern, Tram-Endstation', 'Wabern,Tram-Endstation')
      && A.sameDestination('Bern, Wankdorf Bahnhof', 'Bern, Wankdorf Bhf'),
  );

  const board = [
    { line: '9', destination: 'Wabern, Tram-Endstation' },
    { line: '9', destination: 'Bern, Wankdorf Bahnhof' },
    { line: '10', destination: 'Ostermundigen, Rüti' },
    { line: '10', destination: 'Köniz, Schliern' },
  ];
  const tx = (text: string, x: number, y: number, w: number, h: number): ArText => ({ text, box: [x, y, w, h], score: 0.9 });
  const m1 = A.match([tx('9', 0.1, 0.1, 0.05, 0.08), tx('Wabern', 0.2, 0.1, 0.3, 0.08)], board);
  assert(m1.outcome === 'matched' && m1.best!.candidate.destination.startsWith('Wabern'));
  const m2 = A.match([tx('Ostermundigen Rüti', 0.2, 0.1, 0.4, 0.08)], board);
  assert(m2.outcome === 'matched' && m2.best!.candidate.line === '10');
  assert(A.match([tx('Ostermundigen', 0.2, 0.1, 0.4, 0.08)], board).outcome !== 'matched');
  assert(A.match([tx('Bümpliz', 0.2, 0.1, 0.3, 0.08)], board).outcome === 'unlisted');
  assert(A.match([tx('AARE DACH AG', 0.2, 0.6, 0.3, 0.03)], board).outcome !== 'matched');

  const det: ArDetection = { box: [0, 0, 1, 1], score: 1 };
  let fno = 0;
  const frames = (texts: ArText[], n: number) => Array.from({ length: n }, (_, i) => A.read(texts, det, [], i * 0.5, `f${fno++}`));
  const exp9 = { line: '9', destination: 'Wabern, Tram-Endstation', board };
  const r9 = frames([tx('9', 0.1, 0.1, 0.05, 0.08), tx('Wabern', 0.2, 0.1, 0.3, 0.08)], 3);
  assert(A.decide(r9, 1, exp9, 1).state === 'match');
  const d10 = A.decide(r9, 1, { line: '10', destination: 'Ostermundigen, Rüti', board }, 1);
  assert(d10.state === 'wrong' && /Wabern/.test(d10.observed || ''));
  assert(A.decide(r9, 1, exp9, 5).state === 'unknown');
  assert(A.decide(frames([tx('Linie', 0.1, 0.1, 0.1, 0.05)], 3), 1, exp9, 1).state === 'unknown');
});

test('Display bench (data & data-holdout) matches Swift Linux numbers and phone invariants', () => {
  interface BenchFrame { image: string; vehicles: { box: ArBox; score: number; texts: ArText[] }[] }
  interface BenchOcr { frames: BenchFrame[] }
  interface BenchEvent { id: number; frames: string[] }
  const BENCH = path.join(ROOT, 'tools', 'display-bench');
  const load = <T,>(dir: string, f: string): T => JSON.parse(fs.readFileSync(path.join(BENCH, dir, f), 'utf8'));
  const ocrs: Record<string, BenchOcr> = {
    data: load('data', 'bern-video-ocr.json'),
    'data-holdout': load('data-holdout', 'bern-video-ocr.json'),
  };
  const SWIFT = {
    data: { accepted: 72, n: 111, flagged: 225, negN: 349 },
    'data-holdout': { accepted: 26, n: 35, flagged: 77, negN: 113 },
  };
  const linuxContains = (o: ArBox, i: ArBox) => {
    const x0 = Math.min(o[0], i[0]), y0 = Math.min(o[1], i[1]);
    return (
      x0 === o[0] && y0 === o[1]
      && Math.max(o[0] + o[2], i[0] + i[2]) - x0 === o[2]
      && Math.max(o[1] + o[3], i[1] + i[3]) - y0 === o[3]
    );
  };
  const phoneContains = A.options.containsBox;
  try {
    for (const mode of ['linux', 'phone'] as const) {
      A.options.containsBox = mode === 'linux' ? linuxContains : phoneContains;
      A.options.notYours = mode !== 'linux';
      for (const dir of ['data', 'data-holdout'] as const) {
        const events = new Map<number, BenchEvent>(load<{ events: BenchEvent[] }>(dir, 'bern-video-events.json').events.map((e) => [e.id, e]));
        const labels = load<{ labels: { event: number; line: string; destination: string }[] }>(dir, 'bern-video-labels.json').labels;
        const brdCand = load<{ candidates: ArCandidate[] }>(dir, 'bern-board.json')
          .candidates.map((c) => ({ line: c.line, destination: c.destination }));
        const frameMap = new Map<string, BenchFrame>(ocrs[dir].frames.map((f) => [f.image, f]));
        let uid = 0;
        const readingsOf = (ev: BenchEvent) => {
          const rs: ArReading[] = [], ts: number[] = [];
          ev.frames.forEach((name, idx) => {
            const f = frameMap.get(name);
            if (!f || !f.vehicles.length) return;
            const v = f.vehicles.reduce((a, b) => (b.box[3] > a.box[3] ? b : a));
            const others = f.vehicles.filter((o) => o.box.join() !== v.box.join()).map((o) => o.box);
            const at = idx * 0.5;
            const texts = v.texts.map((x) => ({ text: x.text, box: x.box, score: x.score }));
            rs.push(A.read(texts, { box: v.box, score: v.score }, others, at, `u${uid++}`, true));
            ts.push(at);
          });
          return { rs, ts };
        };
        const runEv = (ev: BenchEvent, expected: ArExpectation) => {
          const { rs, ts } = readingsOf(ev);
          let conflict = false, named: ArCandidate | null = null;
          for (let i = 0; i < ts.length; i++) {
            const now = ts[i], d = A.decide(rs.slice(0, i + 1).filter((r) => now - r.at <= 2), now, expected, now);
            if (d.state === 'match') return { o: 'accepted' as const, named: null };
            if (d.state === 'wrong') {
              conflict = true;
              named = named || d.other || null;
            }
          }
          return { o: (conflict ? 'conflicting' : 'unknown') as 'conflicting' | 'unknown', named };
        };
        const pos = { accepted: 0, conflicting: 0, unknown: 0, n: 0 };
        const neg = { accepted: 0, conflicting: 0, unknown: 0, n: 0, namedWrong: 0 };
        for (const label of labels) {
          const ev = events.get(label.event);
          if (!ev) continue;
          const truth = { line: label.line, destination: label.destination };
          if (label.line !== '-') {
            pos[runEv(ev, { ...truth, board: brdCand }).o]++;
            pos.n++;
          }
          const others = brdCand.filter((c) => !A.sameDisplay(c, truth));
          const sameL = others.filter((c) => A.lineKey(c.line) === A.lineKey(truth.line)).slice(0, 1);
          const sameD = others.filter((c) => A.destinationSimilarity(c.destination, truth.destination) >= 0.9).slice(0, 1);
          const rest = others.filter((o) => !sameL.includes(o) && !sameD.includes(o));
          const off = label.event % Math.max(1, rest.length);
          for (const w of [...sameL, ...sameD, rest[off % rest.length], rest[(off + 7) % rest.length]]) {
            const r = runEv(ev, { line: w.line, destination: w.destination, board: brdCand });
            neg[r.o]++;
            neg.n++;
            if (r.named && !(r.named.group || [r.named]).some((c) => A.sameDisplay(c, truth))) neg.namedWrong++;
          }
        }
        assert(
          neg.accepted === 0 && pos.conflicting === 0 && neg.namedWrong === 0,
          `${dir} ${mode}: negAcc=${neg.accepted} posConf=${pos.conflicting} namedWrong=${neg.namedWrong}`,
        );
        if (mode === 'linux') {
          const s = SWIFT[dir];
          assert(
            pos.accepted === s.accepted && pos.n === s.n && neg.conflicting === s.flagged && neg.n === s.negN,
            `${dir} swift parity: ${pos.accepted}/${pos.n}, ${neg.conflicting}/${neg.n}`,
          );
        }
      }
    }
  } finally {
    A.options.containsBox = phoneContains;
    A.options.notYours = true;
  }
});

// ======================================================================
// 3. PP-OCR & YOLOX unit tests + model SHA-256 (src/ppocr.ts, src/yolox.ts)
// ======================================================================
group('PP-OCR & YOLOX');
const solid = (w: number, h: number, rgba: [number, number, number, number]) => {
  const data = new Uint8ClampedArray(w * h * 4);
  for (let i = 0; i < w * h; i++) data.set(rgba, i * 4);
  return { data, width: w, height: h };
};

await testAsync('PP-OCR resize, det/rec inputs, DB boxes, CTC decode, and model cache', async () => {
  const r = resizeRegion(solid(10, 10, [200, 100, 50, 255]), 0, 0, 10, 10, 4, 3);
  assert(r.width === 4 && r.height === 3 && r.data[0] === 200 && r.data[1] === 100 && r.data[2] === 50);
  const grid = solid(16, 16, [0, 0, 0, 255]);
  for (let y = 0; y < 16; y += 2) for (let x = 0; x < 16; x += 2) grid.data[(y * 16 + x) * 4] = 255;
  const g = resizeRegion(grid, 0, 0, 16, 16, 4, 4);
  assert([...Array(16).keys()].every((i) => Math.abs(g.data[i * 4] - 64) <= 16));

  const d = detInput(solid(300, 100, [0, 0, 255, 255])), dn = d.width * d.height;
  assert(
    d.width === 608 && d.height === 192
      && Math.abs(d.data[0] - (1 - 0.485) / 0.229) < 1e-4 && Math.abs(d.data[2 * dn] - (0 - 0.406) / 0.225) < 1e-4,
  );
  const big = detInput(solid(2000, 500, [0, 0, 0, 255]));
  assert(big.width === PPOCR_LIMITS.DET_SIDE && big.height === 160);
  const rec = recInput(solid(100, 20, [255, 255, 255, 255]));
  assert(rec.width === 320 && rec.data.length === 3 * 48 * 320 && rec.data[0] === 1 && rec.data[48 * 320 - 1] === 0);

  const W = 64, H = 32, prob = new Float32Array(W * H);
  for (let y = 10; y < 16; y++) for (let x = 8; x < 40; x++) prob[y * W + x] = 0.9;
  for (let y = 24; y < 26; y++) for (let x = 50; x < 52; x++) prob[y * W + x] = 0.9;
  for (let y = 2; y < 6; y++) for (let x = 50; x < 60; x++) prob[y * W + x] = 0.35;
  const boxes = dbBoxes(prob, W, H);
  assert(boxes.length === 1 && boxes[0][0] * W < 8 && boxes[0][2] * W > 40 && boxes[0][1] * H < 10 && boxes[0][3] * H > 16);
  const thin = new Float32Array(W * H);
  for (let x = 8; x < 40; x++) thin[20 * W + x] = 0.8;
  assert(dbBoxes(thin, W, H).length === 1);

  const C = PPOCR_LATIN_CHARS.length;
  const steps = ['1', '1', '', '0', '0', '', '', 'B', 'B', 'B'].map((c) => (c ? PPOCR_LATIN_CHARS.indexOf(c) : 0));
  const probs = new Float32Array(steps.length * C);
  steps.forEach((k, t) => { probs[t * C + k] = 0.9; });
  const out = ctcDecode(probs, steps.length, C);
  assert(out.text === '10B' && Math.abs(out.score - 0.9) < 1e-6 && PPOCR_LATIN_CHARS[0] === '' && PPOCR_LATIN_CHARS[C - 1] === ' ' && C === 838);

  const enc = (t: string) => new TextEncoder().encode(t).buffer as ArrayBuffer;
  const dec = (b?: ArrayBuffer) => b && new TextDecoder().decode(b);
  const good = enc('model'), bad = enc('broken');
  const sha = [...new Uint8Array(await crypto.subtle.digest('SHA-256', good))]
    .map((x) => x.toString(16).padStart(2, '0')).join('');
  const spec = { url: 'https://models/m.onnx', sha256: sha }, kept = new Map<string, ArrayBuffer>();
  const cache = {
    async match(u: string) {
      const b = kept.get(u);
      return b ? new Response(b) : undefined;
    },
    async put(u: string, res: Response) { kept.set(u, await res.arrayBuffer()); },
    async delete(u: string) { return kept.delete(u); },
  };
  let fetches = 0;
  const serve = (b: ArrayBuffer) => async () => {
    fetches++;
    return b.slice(0);
  };
  const tick = () => new Promise((res) => setTimeout(res, 0));
  let threw = false;
  try {
    await modelBytes(spec, cache, serve(bad));
  } catch {
    threw = true;
  }
  await tick();
  assert(threw && !kept.has(spec.url));
  await modelBytes(spec, cache, serve(good));
  await tick();
  assert(dec(kept.get(spec.url)) === 'model');
  fetches = 0;
  await modelBytes(spec, cache, serve(good));
  assert(fetches === 0 && kept.has(spec.url));
  kept.set(spec.url, bad);
  kept.set('other', good);
  threw = false;
  try {
    await modelBytes(spec, cache, async () => { throw new Error('offline'); });
  } catch {
    threw = true;
  }
  assert(threw && !kept.has(spec.url) && kept.has('other'));
  kept.set(spec.url, bad);
  const b2 = await modelBytes(spec, cache, serve(good));
  await tick();
  assert(fetches === 1 && dec(b2) === 'model' && dec(kept.get(spec.url)) === 'model');

  const hf = 'https://huggingface.co/org/m/resolve/abc/m.onnx';
  const otherHf = 'https://huggingface.co/org/other/resolve/abc/m.onnx';
  const moved = { ...spec, old: hfOldKey({ repo: 'org/m', rev: 'abc', file: 'm.onnx', sha256: sha }) };
  const withKeys = { ...cache, async keys() { return [...kept.keys()].map((url) => ({ url })); } };
  kept.clear();
  kept.set(hf, good);
  kept.set(otherHf, good);
  fetches = 0;
  const c = await modelBytes(moved, withKeys, serve(good));
  await tick();
  assert(fetches === 0 && dec(c) === 'model' && dec(kept.get(spec.url)) === 'model' && !kept.has(hf) && kept.has(otherHf));
  kept.clear();
  kept.set(hf, bad);
  await modelBytes(moved, withKeys, serve(good));
  await tick();
  assert(fetches === 1 && dec(kept.get(spec.url)) === 'model' && !kept.has(hf));
});

test('YOLOX input letterbox, decode/NMS, and ONNX SHA-256', () => {
  const inp = yoloxInput(solid(832, 416, [200, 100, 50, 255])), n = 416 * 416;
  near(inp.r, 0.5, 1e-3);
  assert(inp.data[0] === 50 && inp.data[n] === 100 && inp.data[2 * n] === 200 && inp.data[300 * 416 + 10] === 114);
  const raw = new Float32Array(3549 * 85), k = 52 * 52 + 26 * 26 + 4 * 13 + 5;
  raw.set([0.5, 0.5, Math.log(4), Math.log(2), 0.9], k * 85);
  raw[k * 85 + 10] = 0.9;
  raw.set([-0.5, 0.5, Math.log(4), Math.log(2), 0.8], (k + 1) * 85);
  raw[(k + 1) * 85 + 11] = 0.8;
  raw.set([0, 0, 1, 1, 0.9], (52 * 52 + 10) * 85);
  raw[(52 * 52 + 10) * 85 + 12] = 0.9;
  raw[(52 * 52 + 10) * 85 + 10] = 0.4;
  raw.set([0, 0, 0, 0, 0.99], 100 * 85);
  raw[100 * 85 + 5] = 0.99;
  const boxes = yoloxDecode(raw, 0.5, 832, 416);
  assert(boxes.length === 1 && boxes[0].cls === 'bus');
  near(boxes[0].score, 0.81, 1e-3);
  [224 / 832, 224 / 416, 256 / 832, 128 / 416].forEach((v, i) => near(boxes[0].box[i], v, 1e-3));
  for (const m of ['nano', 'tiny_int8'] as const) {
    const f = YOLOX_MODELS[m].file;
    assert(crypto.createHash('sha256').update(fs.readFileSync(path.join(ROOT, f))).digest('hex') === YOLOX_MODELS[m].sha256, f);
  }
});

// ======================================================================
// 4. Scan thumbnails & stopvision checkRoute
// ======================================================================
group('Scan thumbnails & stopvision route');
test('stop-images/thumbs: all own copies present, valid WebP, licensed, under budget', () => {
  type Photo = [string, string, number | null, number | null, string, string, string, string];
  const DIR = path.join(ROOT, 'stop-images'), THUMBS = path.join(DIR, 'thumbs'), photos: Photo[] = [];
  for (const f of fs.readdirSync(path.join(DIR, 'p')).filter((x) => x.endsWith('.js'))) {
    for (const m of fs.readFileSync(path.join(DIR, 'p', f), 'utf8').matchAll(/^STOP_IMAGES_TILE\("[\d_]+",(.*)\);$/gm)) {
      for (const refs of Object.values((JSON.parse(m[1]) as { s?: Record<string, Photo[]> }).s || {})) photos.push(...refs);
    }
  }
  assert(photos.length > 50000);
  const OWN = /^t:([0-9a-f]{16}):(.*)$/, own = photos.filter((p) => OWN.test(p[4]));
  const named = new Set(own.map((p) => OWN.exec(p[4])![1]));
  const files = fs.existsSync(THUMBS) ? fs.readdirSync(THUMBS) : [];
  assert(own.length > 2000 && !photos.some((p) => p[1] === 'sbb'));
  for (const p of photos) {
    const orig = OWN.exec(p[4])?.[2] ?? p[4];
    if (OWN.test(p[4]) || orig.startsWith('m:') || orig.startsWith('c:')) continue;
    assert(new URL(orig.slice(2)).hostname === 'upload.wikimedia.org', orig);
  }
  assert(own.every((p) => (
    /^(p|u):https:\/\//.test(OWN.exec(p[4])![2]) && /^(CC[- ]BY(-SA)?|CC0|Public domain)/i.test(p[6]) && p[5].length > 0
  )));
  const fileSet = new Set(files);
  assert(
    [...named].every((h) => fileSet.has(`${h}.webp`))
      && files.every((f) => /^[0-9a-f]{16}\.webp$/.test(f) && named.has(f.slice(0, 16))),
  );
  let bytes = 0, largest = 0;
  for (const f of files) {
    const b = fs.readFileSync(path.join(THUMBS, f));
    bytes += b.length;
    largest = Math.max(largest, b.length);
    assert(b.toString('latin1', 0, 4) === 'RIFF' && b.toString('latin1', 8, 12) === 'WEBP', f);
  }
  assert(largest < 12_000 && bytes < 30e6);
});

await testAsync('stopvision checkRoute matches departure platform labels to stop edges', async () => {
  interface Live { found: boolean; edge: number | null; exact: boolean }
  interface Scan {
    STOPVISION: {
      _debug: {
        setApp(app: unknown): void;
        checkRoute(r: { uic: string; line: string; to?: string; time?: string }): Promise<void>;
        routeLive(): Live | null;
      };
    };
  }
  (globalThis as Record<string, unknown>).window = globalThis;
  const { STOPVISION } = await import('../src/stopvision.ts' as string) as Scan;
  const SV = STOPVISION._debug, edges = ['6', '7', 'H'].map((key) => ({ ref: key, key, ll: [7.44, 46.95], bearing: null }));
  let idx = 0;
  for (const [label, want] of [['7', 1], ['Gleis 7', 1], ['7A-D', 1], ['Kante H', 2], ['h', 2], ['–', null], ['', null]] as const) {
    SV.setApp({
      PLATFORMS: new Map([['8507000', { name: 'Bern', mode: 'train', edges }]]),
      due: async () => ({ due: [{ line: { name: 'IR 15' }, headsign: 'Luzern', quayLabel: label, etaS: 120 }] }),
    });
    await SV.checkRoute({ uic: '8507000', line: 'IR 15', to: 'Luzern', time: `2026-12-10T10:0${idx++}:00Z` });
    const live = SV.routeLive();
    check(!!live && live.found && live.edge === want && live.exact === (want != null), `stopvision "${label}" → edge ${want}`);
  }
});

finish('ar');
