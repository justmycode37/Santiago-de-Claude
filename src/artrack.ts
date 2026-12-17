// DOM-free AR vehicle tracker: track ownership, display-read assignment, safety gating, and labels.
import { ARCORE, type ArBox, type ArCandidate, type ArDecision, type ArExpectation, type ArReading, type ArText } from './arcore.ts';
import { swissHm } from './swiss-time.ts';
import { DueState, wordOf, type DueResponse } from './kante-api.ts';
export type { ArBox, ArText };

export interface ArDet { box: ArBox; score: number; cls?: string }
export interface ArShift { dx: number; dy: number }
export interface ArBoardEntry {
  tripId?: string;
  serviceDate?: string;
  line: string;
  headsign: string;
  vias?: string[];
  quayId?: string | null;
  quayLabel?: string | null;
  state?: 'approaching' | 'at-stop' | 'departed';
  etaS?: number | null;
  dep?: number | null;
  pickup?: boolean;
  cancelled?: boolean;
  servesTo?: boolean | null;
  live?: boolean;
}
export interface ArBoard { at: number; entries: ArBoardEntry[]; complete: boolean }
export interface ArRide {
  line: string;
  destination: string;
  vias?: string[];
  mode?: string;
  tripId?: string;
  serviceDate?: string;
  quayId?: string;
  quayLabel?: string;
  stopsBefore?: string[];
  dep?: number;
}
export type ArLabelKind = 'none' | 'neutral' | 'green' | 'red';
export interface ArLabel { track: number; box: ArBox; cls?: string; kind: ArLabelKind; text: string; reason: string }
export interface ArEvent { at: number; type: string; [k: string]: unknown }

export const AR_LIMITS = {
  IOU_MATCH: 0.2, AMBIGUOUS_RATIO: 0.7, BLIP_HITS: 2, HOLDS_MIN: 0.05, IOU_CROSSING: 0.3, PAN_MAX: 0.25,
  JUMP_W: [[0.2, 1.66], [0.4, 1.76], [0.6, 1.99], [0.8, 2.37], [1.0, 2.78]] as [number, number][],
  JUMP_H: [[0.2, 1.31], [0.4, 1.42], [0.6, 1.61], [0.8, 1.77], [1.0, 2.0]] as [number, number][],
  LOST_S: 1.2, SAME_FRAME_S: 0.12, SHOWN_S: 0.6, HISTORY_S: 6, HISTORY_GAP_S: 0.8, LATE_S: 4, HOLD_S: 8,
  BOARD_STALE_S: 40, BOARD_MATCH_S: 300, RED_FRAMES: 2, LATCH_FRAMES: 2, LATCH_S: 6, MEMORY_S: 20,
  PICTURE_MIN: 0.35, LATCH_SINGLE_MIN: 0.8, FORGET_FRAMES: 2, SPLIT_GAP: 0.12, RECHECK_S: 1.5, LOG_S: 10,
};

type Claim = { key: string; decision: ArDecision };
interface Track {
  id: number;
  box: ArBox;
  score: number;
  cls?: string;
  born: number;
  lastSeen: number;
  hits: number;
  history: { at: number; box: ArBox }[];
  readings: ArReading[];
  decision: ArDecision | null;
  decidedAt: number;
  contestedAt: number;
  twoAt: number;
  lastRead: number;
  memory: (Claim & { since: number; lastSupport: number; frames: number; support: ArReading[]; board: string }) | null;
  named: (Claim & { at: number; frame: string; reading: ArReading })[];
  against: { at: number; frame: string }[];
}

const iou = ARCORE.iou;
let frameSeq = 0; // unique across sessions because ARCORE memoises by frameId
const shifted = (b: ArBox, s: ArShift | null): ArBox => (s ? [b[0] + s.dx, b[1] + s.dy, b[2], b[3]] : b);
const midX = (b: ArBox) => b[0] + b[2] / 2, area = (b: ArBox) => b[2] * b[3];
const jumpLimit = (table: [number, number][], dt: number) => {
  if (dt <= table[0][0]) return table[0][1];
  for (let i = 1; i < table.length; i++) {
    if (dt <= table[i][0]) {
      return table[i - 1][1] + (table[i][1] - table[i - 1][1]) * (dt - table[i - 1][0]) / (table[i][0] - table[i - 1][0]);
    }
  }
  return table[table.length - 1][1];
};
function insideShare(a: ArBox, b: ArBox) {
  const iw = Math.max(0, Math.min(a[0] + a[2], b[0] + b[2]) - Math.max(a[0], b[0]));
  const ih = Math.max(0, Math.min(a[1] + a[3], b[1] + b[3]) - Math.max(a[1], b[1]));
  return (iw * ih) / Math.max(1e-9, area(a));
}
const agree = (a: Claim, b: Claim) => a.key === b.key || (
  a.key.startsWith('other:') && b.key.startsWith('other:') && !!a.decision.other && !!b.decision.other
  && (a.decision.other.group || [a.decision.other]).some((x) =>
    (b.decision.other!.group || [b.decision.other!]).some((y) => ARCORE.sameDisplay(x, y)))
);
function joinReadings(a: ArReading, b: ArReading, frameId: string): ArReading {
  const observed = [...a.observed];
  for (const t of b.observed) if (!observed.some((o) => o.text === t.text && iou(o.box, t.box) > 0.5)) observed.push(t);
  const pa = a.line != null && a.destination != null ? `${a.line}|${a.destination}` : null;
  const pb = b.line != null && b.destination != null ? `${b.line}|${b.destination}` : null;
  const clash = !!pa && !!pb && pa !== pb, pick = pa ? a : pb ? b : null;
  return {
    frameId, at: a.at, line: clash || !pick ? null : pick.line, destination: clash || !pick ? null : pick.destination,
    outOfService: a.outOfService || b.outOfService, ambiguous: a.ambiguous || b.ambiguous || clash,
    raw: [...new Set([...a.raw, ...b.raw])], observed: observed.slice(0, 24), frameQuality: Math.max(a.frameQuality, b.frameQuality),
  };
}

export function createArSession(ride: ArRide, onEvent?: (e: ArEvent) => void) {
  const L = AR_LIMITS, log: ArEvent[] = [], derot = { on: false, better: 0, worse: 0 };
  let tracks: Track[] = [], gone: Track[] = [], nextId = 1, readTurn = 0;
  let board: ArBoard | null = null, lastDetections = -Infinity, lastBoardEvent: ArEvent | null = null;

  const note = (e: ArEvent) => {
    onEvent?.(e);
    log.push(e);
    while (log.length && log[0].at < e.at - L.LOG_S) log.shift();
  };
  const contest = (t: Track, at: number, why: string) => {
    if (t.decision || t.readings.length) note({ at, type: 'revoke', track: t.id, why });
    if (t.memory) note({ at, type: 'forget', track: t.id, why });
    Object.assign(t, { contestedAt: at, readings: [], decision: null, memory: null, named: [], against: [] });
  };
  const doubt = (t: Track, at: number, why: string) => {
    if (!t.memory) return contest(t, at, why);
    if (!t.against.some((x) => x.frame === why && x.at === at)) t.against.push({ at, frame: why });
    note({ at, type: 'doubt', track: t.id, why });
    if (t.against.length >= L.FORGET_FRAMES) contest(t, at, why);
  };
  function detections(dets: ArDet[], at: number, shift: ArShift | null = null, pan: number | null = null) {
    if (at <= lastDetections) return note({ at, type: 'detections_dropped', why: 'out_of_order' });
    note({ at, type: 'detections', dets: dets.map((d) => ({ box: d.box, score: d.score, cls: d.cls })), shift, pan });
    const live = tracks.filter((t) => at - t.lastSeen <= L.LOST_S);
    const use = derot.on ? shift : null, shiftMag = shift ? Math.hypot(shift.dx, shift.dy) : 0;
    if ((pan ?? shiftMag) > L.PAN_MAX) for (const t of live) contest(t, at, 'fast_pan');
    const pred = live.map((t) => shifted(t.box, use));
    if (shift && shiftMag > 0.03 && live.length === 1 && dets.length === 1) {
      const raw = iou(live[0].box, dets[0].box), moved = iou(shifted(live[0].box, shift), dets[0].box);
      if (Math.max(raw, moved) >= L.IOU_MATCH) moved >= raw ? derot.better++ : derot.worse++;
      if (!derot.on && derot.better >= 8 && derot.better >= 4 * derot.worse) {
        derot.on = true;
        note({ at, type: 'derotation_on' });
      }
      if (derot.on && derot.worse * 2 > derot.better) {
        derot.on = false;
        note({ at, type: 'derotation_off' });
      }
    }
    const m = live.map((_, i) => dets.map((d) => iou(pred[i], d.box))), pairs: [number, number, number][] = [];
    m.forEach((row, i) => row.forEach((v, j) => {
      if (v >= L.IOU_MATCH) pairs.push([i, j, v]);
    }));
    pairs.sort((a, b) => b[2] - a[2]);
    const tUsed = new Set<number>(), dUsed = new Set<number>(), matched: [number, number][] = [], jumped = new Set<number>();
    const flicker = (hits: number, box: ArBox, of: Track) => {
      const prev = of.history[of.history.length - 2] || of.history[of.history.length - 1];
      return hits < L.BLIP_HITS && !!of.memory && !jumped.has(of.id) && area(box) < 0.5 * Math.min(area(prev.box), area(of.box));
    };
    for (const [i, j, v] of pairs) {
      if (tUsed.has(i) || dUsed.has(j)) continue;
      tUsed.add(i);
      dUsed.add(j);
      matched.push([i, j]);
      const t = live[i], d = dets[j];
      const rivals = live.filter((_, k) => k !== i && m[k][j] >= L.IOU_MATCH && m[k][j] >= v * L.AMBIGUOUS_RATIO);
      if (rivals.length || m[i].some((w, k) => k !== j && w >= L.IOU_MATCH && w >= v * L.AMBIGUOUS_RATIO)) {
        [t, ...rivals].forEach((o) => contest(o, at, 'ambiguous_match'));
      }
      if (shift && shiftMag > 0.03) {
        const other = use ? t.box : shifted(t.box, shift);
        const bestK = dets.reduce((bk, dd, k2) => (iou(other, dd.box) >= (bk < 0 ? L.IOU_MATCH : iou(other, dets[bk].box)) ? k2 : bk), -1);
        if (bestK >= 0 && bestK !== j) contest(t, at, 'pan_ambiguous');
      }
      const wr = Math.max(d.box[2] / t.box[2], t.box[2] / d.box[2]);
      const hr = Math.max(d.box[3] / t.box[3], t.box[3] / d.box[3]), dt = at - t.lastSeen;
      if (wr > jumpLimit(L.JUMP_W, dt) || hr > jumpLimit(L.JUMP_H, dt)) jumped.add(t.id);
      Object.assign(t, { box: d.box, score: d.score, cls: d.cls, lastSeen: at, hits: t.hits + 1 });
      t.history.push({ at, box: d.box });
      while (t.history.length && t.history[0].at < at - L.HISTORY_S) t.history.shift();
    }
    live.forEach((u, i) => {
      if (tUsed.has(i)) return;
      for (const [k, j] of matched) {
        if ((iou(pred[i], dets[j].box) > 0.05 || insideShare(pred[i], dets[j].box) > 0.3) && !flicker(u.hits, pred[i], live[k])) {
          contest(live[k], at, 'occlusion');
        }
      }
    });
    dets.forEach((d, j) => {
      if (dUsed.has(j)) return;
      const t: Track = {
        id: nextId++, box: d.box, score: d.score, cls: d.cls, born: at, lastSeen: at, hits: 1,
        history: [{ at, box: d.box }], readings: [], decision: null, decidedAt: -Infinity,
        contestedAt: -Infinity, memory: null, named: [], against: [], lastRead: -Infinity, twoAt: -Infinity,
      };
      tracks.push(t);
      note({ at, type: 'track_new', track: t.id, box: d.box });
    });
    for (const t of tracks) if (jumped.has(t.id) && (t.memory || t.decision || t.readings.length)) doubt(t, at, 'box_jump');
    const seen = tracks.filter((t) => t.lastSeen === at);
    for (let a = 0; a < seen.length; a++) for (let b = a + 1; b < seen.length; b++) {
      const A = seen[a], B = seen[b], o = iou(A.box, B.box);
      const flipped = A.history.length > 1 && B.history.length > 1
        && Math.sign(midX(A.history[A.history.length - 2].box) - midX(B.history[B.history.length - 2].box))
          !== Math.sign(midX(A.box) - midX(B.box));
      if (!(o >= L.IOU_CROSSING || (o > 0 && flipped))) continue;
      if (!flicker(B.hits, B.box, A) && !flicker(A.hits, A.box, B)) [A, B].forEach((T) => contest(T, at, 'crossing'));
      else for (const T of [A, B]) if (!T.memory) contest(T, at, 'crossing');
    }
    for (const t of tracks) {
      if (t.lastSeen === at) continue;
      note({ at, type: 'track_lost', track: t.id });
      gone.push(t);
    }
    [tracks, gone, lastDetections] = [seen, gone.filter((t) => at - t.lastSeen <= L.HISTORY_S), at];
  }
  function boxAt(t: Track, when: number): ArBox | null {
    let before: { at: number; box: ArBox } | null = null, after: { at: number; box: ArBox } | null = null;
    for (const s of t.history) {
      if (s.at <= when) before = s;
      else {
        after = s;
        break;
      }
    }
    if (before && Math.abs(when - before.at) < 1e-6) return before.box;
    if (before && after && after.at - before.at <= L.HISTORY_GAP_S) {
      const f = (when - before.at) / (after.at - before.at);
      return before.box.map((v, k) => v + (after!.box[k] - v) * f) as ArBox;
    }
    return before && !after && when - before.at <= L.HISTORY_GAP_S / 2 ? before.box : null;
  }
  const boardFresh = (now: number) => !!board && now - board.at <= L.BOARD_STALE_S;
  const isRider = (e: ArBoardEntry) =>
    !!ride.tripId && e.tripId === ride.tripId && (!ride.serviceDate || e.serviceDate === ride.serviceDate);
  const matchesEntry = (e: ArBoardEntry, c: { line: string; destination: string }) =>
    !e.cancelled && !!e.line && !!e.headsign && ARCORE.sameDisplay({ line: e.line, destination: e.headsign }, c);
  const inView = (e: ArBoardEntry, now: number) => {
    if (!e.live || e.etaS == null || !board) return 0.3;
    const eta = e.etaS - (now - board.at);
    if (e.state === 'at-stop') return 1;
    if (e.state === 'departed' || eta < -60) return eta > -120 ? 0.3 : 0.1;
    return eta <= 60 ? 0.9 : eta <= 180 ? 0.6 : eta <= 300 ? 0.3 : 0.1;
  };
  const expectation = (now: number): ArExpectation => ({
    line: ride.line,
    destination: ride.destination,
    vias: ride.vias,
    stopsBefore: ride.stopsBefore,
    board: board && now - board.at <= L.BOARD_MATCH_S
      ? board.entries.filter((e) => e.line && e.headsign && !e.cancelled)
        .map((e) => ({ line: e.line, destination: e.headsign, vias: e.vias, rank: inView(e, now) }))
      : [],
  });
  function twoDisplays(observed: ArText[], box: ArBox, now: number) {
    const words = observed.filter((x) => /\p{L}{3}/u.test(x.text)).sort((a, b) => a.box[0] - b.box[0]);
    if (words.length < 2) return false;
    const groups: ArText[][] = [[words[0]]];
    for (const w of words.slice(1)) {
      const g = groups[groups.length - 1];
      if (w.box[0] - Math.max(...g.map((x) => x.box[0] + x.box[2])) > L.SPLIT_GAP * box[2]) groups.push([w]);
      else g.push(w);
    }
    if (groups.length < 2) return false;
    const e = expectation(now), cands: ArCandidate[] = [{ line: e.line, destination: e.destination, vias: e.vias }, ...(e.board || [])];
    const routes = observed.filter((x) => ARCORE.isRouteToken(ARCORE.lineKey(x.text)));
    return groups.filter((g) => {
      const x0 = Math.min(...g.map((x) => x.box[0])) - box[2] * 0.1;
      const x1 = Math.max(...g.map((x) => x.box[0] + x.box[2])) + box[2] * 0.1;
      const near = routes.filter((r) => r.box[0] >= x0 && r.box[0] + r.box[2] <= x1 && !g.includes(r));
      return ARCORE.match([...g, ...near], cands).outcome === 'matched';
    }).length >= 2;
  }
  function words(texts: ArText[], capturedAt: number, now: number) {
    const f = `ar${++frameSeq}`;
    note({ at: now, type: 'words', capturedAt, texts });
    if (now - capturedAt > L.LATE_S || capturedAt > now + 0.05) return note({ at: now, type: 'words_dropped', why: 'late' });
    const placed = [
      ...tracks.map((t) => ({ t, box: boxAt(t, capturedAt), owner: t.contestedAt < capturedAt })),
      ...gone.map((t) => ({ t, box: boxAt(t, capturedAt), owner: false })),
    ];
    const checkTwo = (t: Track, r: ArReading, box: ArBox) => {
      if (r.ambiguous || !twoDisplays(r.observed, box, now)) return;
      [r.ambiguous, t.twoAt] = [true, Math.max(t.twoAt, capturedAt)];
      note({ at: now, type: 'two_displays', track: t.id });
    };
    for (const { t, box, owner } of placed) {
      if (!box || !owner) continue;
      const others = placed.filter((p) => p.t !== t && p.box).map((p) => p.box!);
      const read = ARCORE.read(texts, { box, score: t.score }, others, capturedAt, `${f}:${t.id}`);
      if (!read.raw.length && !read.observed.length) continue;
      checkTwo(t, read, box);
      const twin = t.readings.find((x) => Math.abs(x.at - capturedAt) <= L.SAME_FRAME_S);
      const r = twin ? joinReadings(twin, read, `${f}:${t.id}`) : read;
      if (twin) {
        checkTwo(t, r, box);
        t.readings = t.readings.filter((x) => x !== twin);
      }
      const sorted = [...t.readings, r].sort((a, b) => a.at - b.at), newest = sorted[sorted.length - 1].at;
      t.readings = sorted.filter((x) => newest - x.at <= 2);
      decideTrack(t, now, t.readings.includes(r) ? r : null);
    }
  }
  const keyOf = (d: ArDecision): string | null =>
    d.state === 'match' ? 'mine'
      : d.state !== 'wrong' ? null
      : d.reason === 'out_of_service' ? 'out_of_service'
      : d.other ? 'other:' + ARCORE.identity(d.other)
      : d.reason === 'display_short_turn_before_alighting' ? 'short_turn' : null;
  function pictureSays(r: ArReading, now: number): (Claim & { strength: number }) | null {
    if (r.ambiguous) return null;
    if (r.outOfService) return { key: 'out_of_service', decision: { state: 'wrong', reason: 'out_of_service', frames: 1 }, strength: 0 };
    const e = expectation(now);
    const own: ArCandidate = { line: e.line, destination: e.destination, vias: e.vias, isExpected: true };
    const alts = (e.board || []).filter((c) => !ARCORE.sameDisplay(c, own));
    if (!e.board?.length || !r.observed.length) return null;
    if (!alts.length) {
      const m1 = ARCORE.match(r.observed.filter((x) => x.score >= 0.7), [own]);
      if (m1.outcome !== 'matched' || m1.best?.line !== 'exact' || m1.best.destination < 0.85) return null;
      return {
        key: 'mine',
        decision: { state: 'match', reason: 'display_matches', basis: 'consensus', confidence: m1.confidence, frames: 1 },
        strength: m1.confidence * r.frameQuality,
      };
    }
    const m = ARCORE.match(r.observed, [own, ...alts]);
    const ny = m.outcome === 'ambiguous' ? m.notYours : null;
    const strength = (ny ? ny.confidence : m.confidence) * r.frameQuality;
    if ((m.outcome !== 'matched' && !ny) || !m.best || strength < L.PICTURE_MIN) return null;
    const c = ny ? ny.candidate : m.best.candidate;
    if (c.isExpected) {
      return {
        key: 'mine',
        decision: { state: 'match', reason: 'display_matches', basis: 'consensus', confidence: m.confidence, frames: 1 },
        strength,
      };
    }
    const shortTurn = !c.group && ARCORE.lineKey(c.line) === ARCORE.lineKey(e.line)
      && (e.stopsBefore || []).some((x) => ARCORE.sameDestination(x, c.destination));
    return {
      key: 'other:' + ARCORE.identity(c),
      strength,
      decision: {
        state: 'wrong',
        reason: shortTurn ? 'display_short_turn_before_alighting' : 'display_matches_other_departure',
        other: c,
        observed: `${c.line} ${c.destination}`,
        basis: 'consensus',
        confidence: m.confidence,
        frames: 1,
      },
    };
  }
  const contradicts = (t: Track, r: ArReading, said: Claim | null, now: number) => {
    const m = t.memory!;
    if (said) return !agree(said, m);
    if (r.ambiguous) return true;
    if (r.outOfService) return m.key !== 'out_of_service';
    if (m.key === 'mine') return ARCORE.credibleContradiction(r, expectation(now));
    if (!m.key.startsWith('other:') || !m.decision.other) return false;
    return (m.decision.other.group || [m.decision.other]).every((c) =>
      ARCORE.credibleContradiction(r, { line: c.line, destination: c.destination, vias: c.vias }));
  };
  const boardKey = (now: number) => [...new Set((expectation(now).board || []).map(ARCORE.identity))].sort().join(';');
  const holdsAnother = (t: Track) => tracks.some((o) =>
    o !== t && o.lastSeen === t.lastSeen && insideShare(o.box, t.box) >= 0.8 && area(o.box) >= L.HOLDS_MIN * area(t.box));
  function recheck(t: Track, now: number) {
    const m = t.memory!, key = boardKey(now);
    if (key === m.board) return;
    const says = m.support.map((x) => pictureSays(x, now)), ok = says.filter((x) => x && agree(x, m));
    const enough = ok.length >= L.LATCH_FRAMES || (m.key === 'mine' && ok.some((x) => x!.strength >= L.LATCH_SINGLE_MIN));
    if (!enough || says.some((x) => x && !agree(x, m))) contest(t, now, 'board_changed');
    else m.board = key;
  }
  function decideTrack(t: Track, now: number, fresh: ArReading | null = null) {
    if (!t.readings.length) {
      t.decision = null;
      if (t.memory && !fresh) recheck(t, now);
      return;
    }
    const newest = t.readings[t.readings.length - 1];
    const d = (t.decision = ARCORE.decide(t.readings, newest.at, expectation(now), newest.at));
    t.decidedAt = newest.at;
    note({
      at: now, type: 'decision', track: t.id, state: d.state, reason: d.reason,
      frames: d.frames ?? null, other: d.other ? `${d.other.line} ${d.other.destination}` : null,
    });
    if (!fresh) return void (t.memory && recheck(t, now));
    const at = fresh.at, said = pictureSays(fresh, now), samePic = (x: { at: number }) => Math.abs(x.at - at) <= L.SAME_FRAME_S;
    if (said && !t.named.some((x) => agree(x, said) && samePic(x))) {
      t.named.push({ key: said.key, at, frame: fresh.frameId, decision: said.decision, reading: fresh });
    }
    const latest = Math.max(...t.named.map((x) => x.at), at);
    t.named = t.named.filter((x) => latest - x.at <= L.LATCH_S);
    if (t.memory) {
      if (said && agree(said, t.memory)) {
        if (at > t.memory.lastSupport) t.memory.lastSupport = at;
        if (!t.memory.support.some(samePic)) {
          t.memory.frames += 1;
          t.memory.support = [...t.memory.support, fresh].slice(-6);
        }
        t.against = t.against.filter((x) => x.at > at);
      } else if (contradicts(t, fresh, said, now)) {
        if (!t.against.some(samePic)) t.against.push({ at, frame: fresh.frameId });
        if (t.against.length >= L.FORGET_FRAMES) contest(t, now, 'display_changed');
      }
      return;
    }
    if (!boardFresh(now) || !board!.complete || holdsAnother(t) || t.readings.some((x) => x.ambiguous)) return;
    if (Math.abs(at - t.twoAt) <= L.LATCH_S || newest.at - t.twoAt <= L.LATCH_S) return;
    const allAgree = (claim: Claim) =>
      t.named.every((x) => agree(x, claim)) && t.named.every((x, i) => t.named.every((y, j) => j <= i || agree(x, y)));
    const latch = (claim: Claim, since: number, frames: number) => {
      const extra = t.readings.filter((x) => {
        const p = pictureSays(x, now);
        return !!p && agree(p, claim) && !t.named.some((n) => n.reading === x);
      });
      const support = [...t.named.filter((x) => agree(x, claim)).map((x) => x.reading), ...extra];
      [t.memory, t.against] = [{ ...claim, since, lastSupport: at, frames, support, board: boardKey(now) }, []];
      note({ at: now, type: 'remember', track: t.id, key: claim.key });
    };
    const k = keyOf(d);
    if (k && (d.frames || 0) >= L.LATCH_FRAMES && allAgree({ key: k, decision: d })) latch({ key: k, decision: d }, at, d.frames || 0);
    else if (said) {
      const same = t.named.filter((x) => agree(x, said));
      if ((same.length >= L.LATCH_FRAMES || (said.key === 'mine' && said.strength >= L.LATCH_SINGLE_MIN)) && allAgree(said)) {
        latch(said, same[0].at, same.length);
      }
    }
  }
  function setBoard(b: ArBoard) {
    board = b;
    note((lastBoardEvent = { at: b.at, type: 'board', board: b }));
    for (const t of tracks) if (t.readings.length || t.memory) decideTrack(t, b.at);
  }
  const display = (line: string, dest: string) => `${line} → ${dest}`;
  const nameOf = (c: ArCandidate) =>
    c.group && !c.destination ? c.group.map((g) => display(g.line, g.destination)).join(' / ') : display(c.line, c.destination);
  const plausibleWhy = () => {
    const runs = board!.entries.filter((e) => matchesEntry(e, ride));
    if (!runs.length) return 'no_such_run_due';
    if (runs.some((e) => e.dep === null || e.pickup === false)) return 'a_run_cannot_be_boarded_here';
    if (runs.some((e) => e.servesTo === false)) return 'a_run_skips_your_stop';
    return runs.some((e) => !(e.servesTo === true || (isRider(e) && e.servesTo == null))) ? 'stop_served_unknown' : '';
  };
  function labels(now: number): ArLabel[] {
    const out: ArLabel[] = [], fresh = boardFresh(now);
    for (const t of tracks.filter((x) => now - x.lastSeen <= L.SHOWN_S)) {
      const base = { track: t.id, box: t.box, cls: t.cls };
      const none = (reason: string): ArLabel => ({ ...base, kind: 'none', text: '', reason });
      if (holdsAnother(t)) {
        out.push(none('box_holds_another'));
        continue;
      }
      const m = t.memory && now - t.memory.lastSupport <= L.MEMORY_S ? t.memory : null;
      if (m && t.against.length) {
        out.push(none('display_contradicted'));
        continue;
      }
      const d = m ? { ...m.decision, frames: Math.max(m.decision.frames || 0, m.frames) } : t.decision;
      if (!m && (!d || now - t.decidedAt > L.HOLD_S || t.contestedAt > t.decidedAt)) {
        out.push(none(d ? 'expired' : 'no_read'));
        continue;
      }
      if (!d) continue;
      if (d.state === 'match') {
        const text = display(ride.line, ride.destination);
        const why = !board ? 'no_board' : !fresh ? 'board_stale' : !board.complete ? 'board_incomplete' : plausibleWhy();
        out.push(why
          ? { ...base, kind: 'neutral', text: `Display: ${text}`, reason: why }
          : { ...base, kind: 'green', text: `Your ${ride.mode || 'ride'} ${text}`, reason: d.reason });
      } else if (d.state === 'wrong') {
        const other = d.other ? nameOf(d.other) : '';
        const text = d.reason === 'out_of_service' ? 'Not in service' : other ? `Not yours: ${other}` : 'Not yours';
        const listed = !d.other || d.reason === 'display_short_turn_before_alighting'
          || (d.other.group || [d.other]).every((c) => !!board && board.entries.some((e) => matchesEntry(e, c)));
        const named = (!!d.other && listed) || d.reason === 'out_of_service' || d.reason === 'display_short_turn_before_alighting';
        const why = !fresh ? (board ? 'board_stale' : 'no_board')
          : (d.frames || 0) < L.RED_FRAMES ? 'one_frame_only'
          : !named ? 'names_nothing_listed' : '';
        out.push(why
          ? {
            ...base,
            kind: other || d.reason === 'out_of_service' ? 'neutral' : 'none',
            text: other ? `Display: ${other}` : d.reason === 'out_of_service' ? 'Display: not in service' : '',
            reason: why,
          }
          : { ...base, kind: 'red', text, reason: d.reason });
      } else out.push(none(d.reason));
    }
    if (out.filter((l) => l.kind === 'green').length > 1) {
      for (const l of out) {
        if (l.kind === 'green') {
          Object.assign(l, { kind: 'neutral', text: `Display: ${display(ride.line, ride.destination)}`, reason: 'multiple_matching_vehicles' });
        }
      }
    }
    return out;
  }
  const riderRun = (now: number): ArBoardEntry | null => (boardFresh(now) && ride.tripId ? board!.entries.find(isRider) || null : null);
  function banner(now: number): { text: string; state: 'live' | 'not_on_board' | 'no_live' | 'cancelled' | 'departed' } {
    const head = display(ride.line, ride.destination), planned = ride.dep ? ` · planned ${swissHm(ride.dep * 1000)}` : '';
    if (!boardFresh(now)) return { text: `${head}${planned} · live times unavailable`, state: 'no_live' };
    const e = riderRun(now);
    if (!e) return { text: `${head}${planned} · not on the live board`, state: 'not_on_board' };
    if (e.cancelled) return { text: `${head} · cancelled`, state: 'cancelled' };
    const eta = e.etaS == null ? null : e.etaS - (now - board!.at);
    const quay = ride.quayId && e.quayId && e.quayId !== ride.quayId && e.quayLabel ? ` · leaves from ${e.quayLabel} today` : '';
    if (e.state === 'departed' || (eta != null && eta < -90)) return { text: `${head} · has left${quay}`, state: 'departed' };
    const when = e.state === 'at-stop' || (eta != null && eta <= 30) ? 'at the stop now' : eta != null ? `in ${Math.round(eta / 60)} min` : '';
    return { text: `${head}${when ? ' · ' + when : ''}${quay}`, state: 'live' };
  }
  function readTarget(now: number): ArBox | 'road' {
    const shown = tracks.filter((t) => now - t.lastSeen <= 0.5), known = (t: Track) => !!t.memory && !t.against.length;
    if (!shown.length || readTurn++ % 4 === 3) return 'road';
    const due = shown.filter((t) => !known(t) || now - t.lastRead >= L.RECHECK_S)
      .sort((a, b) => Number(known(a)) - Number(known(b)) || a.lastRead - b.lastRead);
    if (!due.length) return 'road';
    due[0].lastRead = now;
    return due[0].box;
  }
  return {
    detections, words, board: setBoard, labels, banner, riderRun, readTarget, boardFailed: (at: number) => note({ at, type: 'board_failed' }),
    log: () => (lastBoardEvent && !log.includes(lastBoardEvent) ? [lastBoardEvent, ...log] : log.slice()),
    tracks: () => tracks.map((t) => ({
      id: t.id, box: t.box, cls: t.cls, seen: t.lastSeen,
      readings: t.readings.length, decision: t.decision, contestedAt: t.contestedAt,
    })),
    derotation: () => ({ ...derot }), lastDetections: () => lastDetections,
  };
}
export type ArSession = ReturnType<typeof createArSession>;

export const boardOf = (d: DueResponse, at: number): ArBoard => ({
  at, complete: d.complete === true,
  entries: (d.due || []).filter((x) => x.line && x.headsign).map((x) => ({
    tripId: x.tripId, serviceDate: x.serviceDate, line: x.line!.name, headsign: x.headsign, vias: x.vias.length ? x.vias : undefined,
    quayId: x.quayId, quayLabel: x.quayLabel, state: (wordOf(DueState, x.state) || undefined) as ArBoardEntry['state'], etaS: x.etaS,
    dep: x.dep ?? null, cancelled: x.cancelled, servesTo: x.servesTo, pickup: x.pickup, live: x.delayS != null,
  })),
});
