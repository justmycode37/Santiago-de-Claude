// DOM-free AR vehicle tracker: which vehicle a text belongs to, what several pictures say together, and when that may be shown. What one picture says is
// worked out by the rules shared with the phones (sight.ts).
import { rulesNow } from './rules.ts';
import {
  openSight,
  sightText,
  type Sight,
  type SightBox as ArBox,
  type SightDeparture,
  type SightDisplay,
  type SightReading,
  type SightText,
} from './sight.ts';
import { swissHm } from './swiss-time.ts';
import { DueState, wordOf, type DueResponse } from './kante-api.ts';
export type { ArBox };
export interface ArText {
  text: string;
  box: ArBox;
  score: number;
}
/** A departure as a label names it. */
export interface ArCandidate {
  line: string;
  destination: string;
  /** The text fits several about as well: these, the likeliest in view first. */
  group?: ArCandidate[];
}
/** One picture of one vehicle. */
interface ArReading {
  frameId: string;
  at: number;
  /** Two displays in one box: it says nothing. */
  ambiguous: boolean;
  seen: SightDisplay;
}
export interface ArDecision {
  state: 'unknown' | 'wrong' | 'match';
  reason: string;
  other?: ArCandidate;
  frames?: number;
}
export interface ArDet {
  box: ArBox;
  score: number;
  cls?: string;
}
export interface ArShift {
  dx: number;
  dy: number;
}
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
export interface ArBoard {
  at: number;
  entries: ArBoardEntry[];
  complete: boolean;
}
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
export interface ArLabel {
  track: number;
  box: ArBox;
  cls?: string;
  kind: ArLabelKind;
  text: string;
  reason: string;
}
export interface ArEvent {
  at: number;
  type: string;
  [k: string]: unknown;
}
export const AR_LIMITS = {
  IOU_MATCH: 0.2,
  AMBIGUOUS_RATIO: 0.7,
  BLIP_HITS: 2,
  HOLDS_MIN: 0.05,
  IOU_CROSSING: 0.3,
  PAN_MAX: 0.25,
  LOST_S: 1.2,
  SAME_FRAME_S: 0.12,
  SHOWN_S: 0.6,
  HISTORY_S: 6,
  JUMP_W: [
    [0.2, 1.66],
    [0.4, 1.76],
    [0.6, 1.99],
    [0.8, 2.37],
    [1.0, 2.78],
  ] as [number, number][],
  HISTORY_GAP_S: 0.8,
  LATE_S: 4,
  HOLD_S: 8,
  BOARD_STALE_S: 40,
  JUMP_H: [
    [0.2, 1.31],
    [0.4, 1.42],
    [0.6, 1.61],
    [0.8, 1.77],
    [1.0, 2.0],
  ] as [number, number][],
  BOARD_MATCH_S: 300,
  RED_FRAMES: 2,
  LATCH_FRAMES: 2,
  LATCH_S: 6,
  MEMORY_S: 20,
  RANKED: 3,
  PICTURE_MIN: 0.35,
  SINGLE_MIN: 0.6,
  LATCH_SINGLE_MIN: 0.8,
  FORGET_FRAMES: 2,
  SPLIT_GAP: 0.12,
  RECHECK_S: 1.5,
  LOG_S: 10,
};
/** `displays`: the names (sight.ts) of what is shown, for a key "other:…". */
type Claim = { key: string; displays: string[]; decision: ArDecision };
type Said = Claim & { strength: number };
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
  claim: Claim | null;
  decidedAt: number;
  contestedAt: number;
  twoAt: number;
  lastRead: number;
  memory:
    | (Claim & {
        since: number;
        lastSupport: number;
        frames: number;
        support: ArReading[];
        board: string;
      })
    | null;
  named: (Claim & { at: number; frame: string; reading: ArReading })[];
  against: { at: number; frame: string }[];
}
const iou = (a: ArBox, b: ArBox) => {
  const w = Math.min(a[0] + a[2], b[0] + b[2]) - Math.max(a[0], b[0]),
    h = Math.min(a[1] + a[3], b[1] + b[3]) - Math.max(a[1], b[1]),
    both = w > 0 && h > 0 ? w * h : 0;
  return both / Math.max(1e-6, a[2] * a[3] + b[2] * b[3] - both);
};
let frameSeq = 0;
const shifted = (b: ArBox, s: ArShift | null): ArBox => (s ? [b[0] + s.dx, b[1] + s.dy, b[2], b[3]] : b);
const midX = (b: ArBox) => b[0] + b[2] / 2,
  area = (b: ArBox) => b[2] * b[3];
const jumpLimit = (t: [number, number][], dt: number) =>
  dt <= t[0][0]
    ? t[0][1]
    : ((i) =>
        i < 0 ? t.at(-1)![1] : t[i - 1][1] + ((t[i][1] - t[i - 1][1]) * (dt - t[i - 1][0])) / (t[i][0] - t[i - 1][0]))(
        t.findIndex((p) => dt <= p[0]),
      );
const insideShare = (a: ArBox, b: ArBox) =>
  (Math.max(0, Math.min(a[0] + a[2], b[0] + b[2]) - Math.max(a[0], b[0])) *
    Math.max(0, Math.min(a[1] + a[3], b[1] + b[3]) - Math.max(a[1], b[1]))) /
  Math.max(1e-9, area(a));
const agree = (a: Claim, b: Claim) =>
  a.key === b.key ||
  (a.key.startsWith('other:') && b.key.startsWith('other:') && a.displays.some((x) => b.displays.includes(x)));
const boxOf = ([, , ...box]: SightText) => box as ArBox,
  rightOf = (t: SightText) => t[2] + t[4];
/** Two looks at one picture. */
const joinReadings = (a: ArReading, b: ArReading, frameId: string): ArReading => ({
  frameId,
  at: a.at,
  ambiguous: a.ambiguous || b.ambiguous,
  seen: {
    quality: Math.max(a.seen.quality, b.seen.quality),
    texts: [
      ...a.seen.texts,
      ...b.seen.texts.filter((t) => !a.seen.texts.some((o) => o[0] === t[0] && iou(boxOf(o), boxOf(t)) > 0.5)),
    ].slice(0, 24),
  },
});
/** Without the shared rules (they are loading, or could not be) it reads nothing. */
export function createArSession(ride: ArRide, onEvent?: (e: ArEvent) => void) {
  const L = AR_LIMITS,
    log: ArEvent[] = [],
    derot = { on: false, better: 0, worse: 0 };
  let tracks: Track[] = [],
    gone: Track[] = [],
    nextId = 1,
    readTurn = 0,
    board: ArBoard | null = null,
    lastDetections = -Infinity,
    lastBoardEvent: ArEvent | null = null,
    sight: Sight | null = null;
  const note = (e: ArEvent) => {
    onEvent?.(e);
    log.push(e);
    while (log.length && log[0].at < e.at - L.LOG_S) log.shift();
  };
  const contest = (t: Track, at: number, why: string) => (
    (t.decision || t.readings.length) && note({ at, type: 'revoke', track: t.id, why }),
    t.memory && note({ at, type: 'forget', track: t.id, why }),
    Object.assign(t, {
      contestedAt: at,
      readings: [],
      decision: null,
      claim: null,
      memory: null,
      named: [],
      against: [],
    })
  );
  const doubt = (t: Track, at: number, why: string) =>
    !t.memory
      ? contest(t, at, why)
      : (!t.against.some((x) => x.frame === why && x.at === at) && t.against.push({ at, frame: why }),
        note({ at, type: 'doubt', track: t.id, why }),
        t.against.length >= L.FORGET_FRAMES && contest(t, at, why));
  function detections(dets: ArDet[], at: number, shift: ArShift | null = null, pan: number | null = null) {
    if (at <= lastDetections) return note({ at, type: 'detections_dropped', why: 'out_of_order' });
    note({
      at,
      type: 'detections',
      dets: dets.map(({ box, score, cls }) => ({ box, score, cls })),
      shift,
      pan,
    });
    const live = tracks.filter((t) => at - t.lastSeen <= L.LOST_S),
      use = derot.on ? shift : null,
      shiftMag = shift ? Math.hypot(shift.dx, shift.dy) : 0;
    if ((pan ?? shiftMag) > L.PAN_MAX) for (const t of live) contest(t, at, 'fast_pan');
    const pred = live.map((t) => shifted(t.box, use));
    if (shift && shiftMag > 0.03 && live.length === 1 && dets.length === 1) {
      const raw = iou(live[0].box, dets[0].box),
        moved = iou(shifted(live[0].box, shift), dets[0].box);
      if (Math.max(raw, moved) >= L.IOU_MATCH) moved >= raw ? derot.better++ : derot.worse++;
      const nextOn = derot.on
        ? !(derot.worse * 2 > derot.better)
        : derot.better >= 8 && derot.better >= 4 * derot.worse;
      if (nextOn !== derot.on)
        note({
          at,
          type: (derot.on = nextOn) ? 'derotation_on' : 'derotation_off',
        });
    }
    const m = live.map((_, i) => dets.map((d) => iou(pred[i], d.box))),
      matched: [number, number][] = [],
      jumped = new Set<number>();
    const pairs = m
      .flatMap((row, i) => row.flatMap((v, j) => (v >= L.IOU_MATCH ? [[i, j, v] as const] : [])))
      .sort((a, b) => b[2] - a[2]);
    const flicker = (hits: number, box: ArBox, of: Track) =>
      hits < L.BLIP_HITS &&
      !!of.memory &&
      !jumped.has(of.id) &&
      area(box) < 0.5 * Math.min(area((of.history[of.history.length - 2] || of.history.at(-1)!).box), area(of.box));
    for (const [i, j, v] of pairs) {
      if (matched.some(([a, b]) => a === i || b === j)) continue;
      matched.push([i, j]);
      const t = live[i],
        d = dets[j],
        { box, score, cls } = d,
        rivals = live.filter((_, k) => k !== i && m[k][j] >= L.IOU_MATCH && m[k][j] >= v * L.AMBIGUOUS_RATIO);
      if (rivals.length || m[i].some((w, k) => k !== j && w >= L.IOU_MATCH && w >= v * L.AMBIGUOUS_RATIO))
        [t, ...rivals].forEach((o) => contest(o, at, 'ambiguous_match'));
      if (shift && shiftMag > 0.03)
        ((o) =>
          ((bk) => bk >= 0 && bk !== j && contest(t, at, 'pan_ambiguous'))(
            dets.reduce(
              (bk, dd, k2) => (iou(o, dd.box) >= (bk < 0 ? L.IOU_MATCH : iou(o, dets[bk].box)) ? k2 : bk),
              -1,
            ),
          ))(use ? t.box : shifted(t.box, shift));
      const wr = Math.max(box[2] / t.box[2], t.box[2] / box[2]),
        hr = Math.max(box[3] / t.box[3], t.box[3] / box[3]),
        dt = at - t.lastSeen;
      if (wr > jumpLimit(L.JUMP_W, dt) || hr > jumpLimit(L.JUMP_H, dt)) jumped.add(t.id);
      Object.assign(t, {
        box,
        score,
        cls,
        lastSeen: at,
        hits: t.hits + 1,
        history: [...t.history, { at, box }].filter((h) => h.at >= at - L.HISTORY_S),
      });
    }
    for (let i = 0; i < live.length; i++)
      if (!matched.some(([a]) => a === i))
        for (const [k, j] of matched)
          if (
            (iou(pred[i], dets[j].box) > 0.05 || insideShare(pred[i], dets[j].box) > 0.3) &&
            !flicker(live[i].hits, pred[i], live[k])
          )
            contest(live[k], at, 'occlusion');
    for (const [j, d] of dets.entries())
      if (!matched.some(([, b]) => b === j)) {
        const id = nextId++;
        tracks.push({
          id,
          box: d.box,
          score: d.score,
          cls: d.cls,
          born: at,
          lastSeen: at,
          hits: 1,
          history: [{ at, box: d.box }],
          readings: [],
          decision: null,
          claim: null,
          decidedAt: -Infinity,
          contestedAt: -Infinity,
          memory: null,
          named: [],
          against: [],
          lastRead: -Infinity,
          twoAt: -Infinity,
        });
        note({ at, type: 'track_new', track: id, box: d.box });
      }
    for (const t of tracks)
      if (jumped.has(t.id) && (t.memory || t.decision || t.readings.length)) doubt(t, at, 'box_jump');
    const seen = tracks.filter((t) => t.lastSeen === at);
    for (let a = 0; a < seen.length; a++)
      for (let b = a + 1; b < seen.length; b++) {
        const A = seen[a],
          B = seen[b],
          o = iou(A.box, B.box);
        const flipped =
          A.history.length > 1 &&
          B.history.length > 1 &&
          Math.sign(midX(A.history.at(-2)!.box) - midX(B.history.at(-2)!.box)) !== Math.sign(midX(A.box) - midX(B.box));
        if (o >= L.IOU_CROSSING || (o > 0 && flipped))
          for (const T of [A, B])
            if (!(flicker(B.hits, B.box, A) || flicker(A.hits, A.box, B)) || !T.memory) contest(T, at, 'crossing');
      }
    for (const t of tracks) if (t.lastSeen !== at) note({ at, type: 'track_lost', track: t.id });
    [tracks, gone, lastDetections] = [
      seen,
      [...gone, ...tracks.filter((t) => t.lastSeen !== at)].filter((t) => at - t.lastSeen <= L.HISTORY_S),
      at,
    ];
  }
  const boxAt = (t: Track, when: number): ArBox | null =>
    ((i) =>
      ((b, a) =>
        !b
          ? null
          : Math.abs(when - b.at) < 1e-6 || (!a && when - b.at <= L.HISTORY_GAP_S / 2)
            ? b.box
            : !a || a.at - b.at > L.HISTORY_GAP_S
              ? null
              : (b.box.map((v, k) => v + (a.box[k] - v) * ((when - b.at) / (a.at - b.at))) as ArBox))(
        i < 0 ? t.history.at(-1) : t.history[i - 1],
        i < 0 ? null : t.history[i],
      ))(t.history.findIndex((s) => s.at > when));
  const boardFresh = (now: number) => !!board && now - board.at <= L.BOARD_STALE_S;
  const isRider = (e: ArBoardEntry) =>
    !!ride.tripId && e.tripId === ride.tripId && (!ride.serviceDate || e.serviceDate === ride.serviceDate);
  const inView = (e: ArBoardEntry, now: number) =>
    !e.live || e.etaS == null || !board
      ? 0.3
      : ((eta) =>
          e.state === 'at-stop'
            ? 1
            : e.state === 'departed' || eta < -60
              ? eta > -120
                ? 0.3
                : 0.1
              : eta <= 60
                ? 0.9
                : eta <= 180
                  ? 0.6
                  : eta <= 300
                    ? 0.3
                    : 0.1)(e.etaS - (now - board.at));
  /** What the displays are compared with: the ride's own first, then the board's. Made ready once for each board. */
  let listed: {
    board: ArBoard | null;
    rows: ArBoardEntry[];
    names: (string | null)[];
    said: WeakMap<object, SightReading>;
  } | null = null;
  function listing(now: number, s: Sight) {
    const valid = board && now - board.at <= L.BOARD_MATCH_S ? board : null;
    if (listed && listed.board === valid) return listed;
    const rows = valid?.entries.filter((e) => e.line && e.headsign && !e.cancelled) ?? [],
      all: SightDeparture[] = [
        { line: ride.line, destination: ride.destination, vias: ride.vias },
        ...rows.map((e) => ({
          line: e.line,
          destination: e.headsign,
          vias: e.vias,
        })),
      ];
    return (listed = {
      board: valid,
      rows,
      names: s.departures(all, 0, ride.stopsBefore),
      said: new WeakMap(),
    });
  }
  const rules = () => (sight ??= ((ask) => (ask ? openSight(ask) : null))(rulesNow()));
  /** What one picture shows, by the present board. */
  function look(seen: SightDisplay, now: number): SightReading {
    const s = rules()!,
      { said } = listing(now, s),
      known = said.get(seen) ?? s.compare(seen);
    said.set(seen, known);
    return known;
  }
  /** The board's departures with one of these displays. */
  const entriesOf = (displays: (string | null)[], now: number) =>
    ((s) => (s ? listing(now, s) : null))(rules())?.rows.filter((_, i) => displays.includes(listed!.names[i + 1])) ??
    [];
  const otherBoards = (now: number) =>
    new Set(
      listing(now, rules()!)
        .names.slice(1)
        .filter((n) => n !== listed!.names[0]),
    );
  function twoDisplays({ texts, quality }: SightDisplay, box: ArBox, now: number) {
    const words = texts.filter((t) => /\p{L}{3}/u.test(t[0])).sort((a, b) => a[2] - b[2]),
      groups: SightText[][] = [];
    for (const w of words) {
      const last = groups.at(-1);
      if (last && w[2] - Math.max(...last.map(rightOf)) <= L.SPLIT_GAP * box[2]) last.push(w);
      else groups.push([w]);
    }
    if (groups.length < 2) return false;
    // (each with the numbers above, below and beside it)
    const names = (g: SightText[]) => {
      const x0 = Math.min(...g.map((t) => t[2])) - box[2] * 0.1,
        x1 = Math.max(...g.map(rightOf)) + box[2] * 0.1,
        numbers = texts.filter((t) => /\d/.test(t[0]) && t[2] >= x0 && rightOf(t) <= x1 && !g.includes(t)),
        { shows, departures } = look({ texts: [...g, ...numbers], quality }, now);
      return shows === 'wanted' || (shows === 'other' && departures.length === 1);
    };
    return groups.filter(names).length >= 2;
  }
  function words(texts: ArText[], capturedAt: number, now: number) {
    const f = `ar${++frameSeq}`;
    note({ at: now, type: 'words', capturedAt, texts });
    if (now - capturedAt > L.LATE_S || capturedAt > now + 0.05)
      return note({ at: now, type: 'words_dropped', why: 'late' });
    const s = rules();
    if (!s) return note({ at: now, type: 'words_dropped', why: 'no_rules' });
    const all = texts.map(sightText);
    const placed = [
      ...tracks.map((t) => ({
        t,
        box: boxAt(t, capturedAt),
        owner: t.contestedAt < capturedAt,
      })),
      ...gone.map((t) => ({ t, box: boxAt(t, capturedAt), owner: false })),
    ];
    const checkTwo = (t: Track, r: ArReading, box: ArBox) =>
      !r.ambiguous &&
      twoDisplays(r.seen, box, now) &&
      (([r.ambiguous, t.twoAt] = [true, Math.max(t.twoAt, capturedAt)]),
      note({ at: now, type: 'two_displays', track: t.id }));
    for (const { t, box, owner } of placed) {
      if (!box || !owner) continue;
      const others = placed.filter((p) => p.t !== t && p.box).map((p) => p.box!),
        seen = s.display(all, box, t.score, others);
      if (!seen.texts.length) continue;
      const read: ArReading = {
        frameId: `${f}:${t.id}`,
        at: capturedAt,
        ambiguous: false,
        seen,
      };
      checkTwo(t, read, box);
      const twin = t.readings.find((x) => Math.abs(x.at - capturedAt) <= L.SAME_FRAME_S),
        r = twin ? joinReadings(twin, read, `${f}:${t.id}`) : read;
      if (twin) checkTwo(t, r, box);
      const sorted = [...t.readings.filter((x) => x !== twin), r].sort((a, b) => a.at - b.at);
      t.readings = sorted.filter((x) => sorted.at(-1)!.at - x.at <= 2);
      decideTrack(t, now, t.readings.includes(r) ? r : null);
    }
  }
  const shownAs = (e: ArBoardEntry): ArCandidate => ({
    line: e.line,
    destination: e.headsign,
  });
  /** What a picture says, however weakly. */
  function claimOf(r: ArReading, now: number): Said | null {
    if (r.ambiguous) return null;
    const { shows, sure, departures, endsBefore } = look(r.seen, now),
      { rows, names } = listed!,
      say = (key: string, displays: string[], decision: ArDecision): Said => ({
        key,
        displays,
        decision: { frames: 1, ...decision },
        strength: sure,
      });
    if (shows === 'outOfService')
      return say('out_of_service', [], {
        state: 'wrong',
        reason: 'out_of_service',
      });
    if (shows === 'wanted') return say('mine', [], { state: 'match', reason: 'display_matches' });
    if (shows !== 'other') return null;
    const reason = endsBefore != null ? 'display_short_turn_before_alighting' : 'display_matches_other_departure',
      other = (displays: string[], c: ArCandidate) =>
        say('other:' + [...displays].sort().join('+'), displays, {
          state: 'wrong',
          reason,
          other: c,
        });
    if (!departures.length) {
      const stop = ride.stopsBefore![endsBefore!];
      return other([`ends|${stop}`], { line: ride.line, destination: stop });
    }
    const near = (d: number[]) => Math.max(...d.map((i) => inView(rows[i - 1], now))),
      kinds = departures.slice().sort((a, b) => near(b) - near(a)),
      displays = kinds.map((d) => names[d[0]]!),
      group = kinds.map((d) => shownAs(rows[d[0] - 1]));
    if (group.length === 1) return other(displays, group[0]);
    const same = new Set(displays.map((n) => n.split('|')[1])).size === 1;
    return other(displays, {
      line: [...new Set(group.map((c) => c.line))].join('/'),
      destination: same ? group[0].destination : '',
      group,
    });
  }
  const pictureSays = (r: ArReading, now: number): Said | null =>
    ((c) => (c && (c.key === 'out_of_service' || (listed!.rows.length && c.strength >= L.PICTURE_MIN)) ? c : null))(
      claimOf(r, now),
    );
  /** What the pictures of the last two seconds say together. */
  function decide(all: ArReading[], now: number): { decision: ArDecision; claim: Claim | null } {
    const latest = all.at(-1)!,
      readings = all.filter((r) => latest.at - r.at <= 2),
      unknown = (reason: string) => ({
        decision: { state: 'unknown' as const, reason },
        claim: null,
      }),
      says = readings.map((r) => claimOf(r, now)),
      closed = says.filter((c) => c?.key === 'out_of_service');
    const result = (c: Claim, frames: number) =>
      ((decision) => ({
        decision,
        claim: { key: c.key, displays: c.displays, decision },
      }))({ ...c.decision, frames });
    if (closed.length) return result(closed[0]!, closed.length);
    if (readings.some((r) => r.ambiguous)) return unknown('ambiguous_display');
    const scored = says.filter((c) => !!c),
      top = scored
        .slice()
        .sort((a, b) => b.strength - a.strength)
        .slice(0, L.RANKED);
    if (!otherBoards(now).size) {
      // (nothing else to compare with: only a display that is read again and again)
      const mine = readings.filter((_, i) => says[i]?.key === 'mine');
      if (mine.length >= 3 && latest.at - mine[0].at >= 0.8 && mine.at(-1) === latest)
        return result(scored.find((c) => c.key === 'mine')!, mine.length);
      if (mine.length) return unknown('insufficient_temporal_evidence');
    } else if (top.length) {
      const same = (c: Said) => top.filter((x) => x.key === c.key),
        lead = top.slice().sort((a, b) => same(b).length - same(a).length || b.strength - a.strength)[0],
        votes = same(lead),
        frames = (c: Said) => scored.filter((x) => x.key === c.key).length;
      if (votes.length >= 2 && votes.at(-1)!.strength >= L.PICTURE_MIN) {
        const rival = Math.max(0, ...top.filter((c) => c.key !== lead.key).map((c) => c.strength));
        if (rival >= lead.strength * 0.8) return unknown('display_matches_several_departures');
        return result(lead, frames(lead));
      }
      const [best] = top;
      if (best.strength >= L.SINGLE_MIN)
        return scored.some((c) => c.key !== best.key && c.strength >= best.strength * 0.5)
          ? unknown('display_matches_several_departures')
          : result(best, frames(best));
      return unknown('insufficient_temporal_evidence');
    }
    const unlisted = readings.filter((r) => look(r.seen, now).shows === 'unlisted').length;
    return unlisted >= 2
      ? {
          decision: {
            state: 'wrong',
            reason: 'display_unlisted',
            frames: unlisted,
          },
          claim: null,
        }
      : unknown(unlisted ? 'display_conflict_unconfirmed' : 'display_unreadable');
  }
  const contradicts = (t: Track, r: ArReading, said: Claim | null, now: number, m = t.memory!) =>
    said ? !agree(said, m) : r.ambiguous || (m.key !== 'out_of_service' && look(r.seen, now).shows === 'unlisted');
  const boardKey = (now: number) => [...otherBoards(now)].sort().join(';');
  const holdsAnother = (t: Track) =>
    tracks.some(
      (o) =>
        o !== t &&
        o.lastSeen === t.lastSeen &&
        insideShare(o.box, t.box) >= 0.8 &&
        area(o.box) >= L.HOLDS_MIN * area(t.box),
    );
  const recheck = (t: Track, now: number, m = t.memory!, key = boardKey(now)) =>
    key !== m.board &&
    ((says) =>
      ((ok) =>
        !(ok.length >= L.LATCH_FRAMES || (m.key === 'mine' && ok.some((x) => x!.strength >= L.LATCH_SINGLE_MIN))) ||
        says.some((x) => x && !agree(x, m))
          ? contest(t, now, 'board_changed')
          : (m.board = key))(says.filter((x) => x && agree(x, m))))(m.support.map((x) => pictureSays(x, now)));
  function decideTrack(t: Track, now: number, fresh: ArReading | null = null) {
    if (!t.readings.length) return void ((t.decision = t.claim = null), t.memory && !fresh && recheck(t, now));
    const newest = t.readings.at(-1)!,
      { decision: d, claim } = decide(t.readings, now);
    [t.decision, t.claim] = [d, claim];
    t.decidedAt = newest.at;
    note({
      at: now,
      type: 'decision',
      track: t.id,
      state: d.state,
      reason: d.reason,
      frames: d.frames ?? null,
      other: d.other ? `${d.other.line} ${d.other.destination}` : null,
    });
    if (!fresh) return void (t.memory && recheck(t, now));
    const at = fresh.at,
      said = pictureSays(fresh, now),
      samePic = (x: { at: number }) => Math.abs(x.at - at) <= L.SAME_FRAME_S;
    if (said && !t.named.some((x) => agree(x, said) && samePic(x)))
      t.named.push({ ...said, at, frame: fresh.frameId, reading: fresh });
    const latest = Math.max(...t.named.map((x) => x.at), at);
    t.named = t.named.filter((x) => latest - x.at <= L.LATCH_S);
    if (t.memory) {
      if (said && agree(said, t.memory)) {
        if (at > t.memory.lastSupport) t.memory.lastSupport = at;
        if (!t.memory.support.some(samePic))
          [t.memory.frames, t.memory.support] = [t.memory.frames + 1, [...t.memory.support, fresh].slice(-6)];
        t.against = t.against.filter((x) => x.at > at);
      } else if (contradicts(t, fresh, said, now)) {
        if (!t.against.some(samePic)) t.against.push({ at, frame: fresh.frameId });
        if (t.against.length >= L.FORGET_FRAMES) contest(t, now, 'display_changed');
      }
      return;
    }
    if (
      !boardFresh(now) ||
      !board!.complete ||
      holdsAnother(t) ||
      t.readings.some((x) => x.ambiguous) ||
      Math.abs(at - t.twoAt) <= L.LATCH_S ||
      newest.at - t.twoAt <= L.LATCH_S
    )
      return;
    const allAgree = (claim: Claim) =>
      t.named.every((x) => agree(x, claim)) && t.named.every((x, i) => t.named.every((y, j) => j <= i || agree(x, y)));
    const latch = (claim: Claim, since: number, frames: number) => {
      const support = [
        ...t.named.filter((x) => agree(x, claim)).map((x) => x.reading),
        ...t.readings.filter((x) =>
          ((p) => !!p && agree(p, claim) && !t.named.some((n) => n.reading === x))(pictureSays(x, now)),
        ),
      ];
      [t.memory, t.against] = [
        {
          key: claim.key,
          displays: claim.displays,
          decision: claim.decision,
          since,
          lastSupport: at,
          frames,
          support,
          board: boardKey(now),
        },
        [],
      ];
      note({ at: now, type: 'remember', track: t.id, key: claim.key });
    };
    const same = said ? t.named.filter((x) => agree(x, said)) : [];
    if (claim && (d.frames || 0) >= L.LATCH_FRAMES && allAgree(claim)) latch(claim, at, d.frames || 0);
    else if (
      said &&
      (same.length >= L.LATCH_FRAMES || (said.key === 'mine' && said.strength >= L.LATCH_SINGLE_MIN)) &&
      allAgree(said)
    )
      latch(said, same[0].at, same.length);
  }
  const display = (line: string, dest: string) => `${line} → ${dest}`;
  const nameOf = (c: ArCandidate) =>
    c.group && !c.destination
      ? c.group.map((g) => display(g.line, g.destination)).join(' / ')
      : display(c.line, c.destination);
  const plausibleWhy = (now: number, runs = entriesOf([listing(now, rules()!).names[0]], now)) =>
    !runs.length
      ? 'no_such_run_due'
      : runs.some((e) => e.dep === null || e.pickup === false)
        ? 'a_run_cannot_be_boarded_here'
        : runs.some((e) => e.servesTo === false)
          ? 'a_run_skips_your_stop'
          : runs.some((e) => !(e.servesTo === true || (isRider(e) && e.servesTo == null)))
            ? 'stop_served_unknown'
            : '';
  function labels(now: number): ArLabel[] {
    const fresh = boardFresh(now),
      ownText = display(ride.line, ride.destination);
    const out = tracks
      .filter((x) => now - x.lastSeen <= L.SHOWN_S)
      .map((t): ArLabel | null => {
        const mk = (kind: ArLabelKind, text: string, reason: string): ArLabel => ({
          track: t.id,
          box: t.box,
          cls: t.cls,
          kind,
          text,
          reason,
        });
        if (holdsAnother(t)) return mk('none', '', 'box_holds_another');
        const m = t.memory && now - t.memory.lastSupport <= L.MEMORY_S ? t.memory : null;
        if (m && t.against.length) return mk('none', '', 'display_contradicted');
        const d = m
          ? {
              ...m.decision,
              frames: Math.max(m.decision.frames || 0, m.frames),
            }
          : t.decision;
        if (!m && (!d || now - t.decidedAt > L.HOLD_S || t.contestedAt > t.decidedAt))
          return mk('none', '', d ? 'expired' : 'no_read');
        if (!d) return null;
        if (d.state === 'match')
          return ((why) =>
            why
              ? mk('neutral', `Display: ${ownText}`, why)
              : mk('green', `Your ${ride.mode || 'ride'} ${ownText}`, d.reason))(
            !board ? 'no_board' : !fresh ? 'board_stale' : !board.complete ? 'board_incomplete' : plausibleWhy(now),
          );
        if (d.state !== 'wrong') return mk('none', '', d.reason);
        const displays = (m ?? t.claim)?.displays ?? [],
          other = d.other ? nameOf(d.other) : '',
          text = d.reason === 'out_of_service' ? 'Not in service' : other ? `Not yours: ${other}` : 'Not yours';
        const named =
          d.reason === 'out_of_service' ||
          d.reason === 'display_short_turn_before_alighting' ||
          (!!d.other && displays.every((n) => entriesOf([n], now).length));
        const why = !fresh
          ? board
            ? 'board_stale'
            : 'no_board'
          : (d.frames || 0) < L.RED_FRAMES
            ? 'one_frame_only'
            : !named
              ? 'names_nothing_listed'
              : '';
        // (no departure listed ends there: one picture is too little even to name it)
        const shown = why === 'one_frame_only' && displays[0]?.startsWith('ends|') ? '' : other;
        return !why
          ? mk('red', text, d.reason)
          : mk(
              shown || d.reason === 'out_of_service' ? 'neutral' : 'none',
              shown ? `Display: ${other}` : d.reason === 'out_of_service' ? 'Display: not in service' : '',
              why,
            );
      })
      .filter((l): l is ArLabel => !!l);
    if (out.filter((l) => l.kind === 'green').length > 1)
      for (const l of out)
        if (l.kind === 'green')
          Object.assign(l, {
            kind: 'neutral',
            text: `Display: ${ownText}`,
            reason: 'multiple_matching_vehicles',
          });
    return out;
  }
  const riderRun = (now: number): ArBoardEntry | null =>
    boardFresh(now) && ride.tripId ? board!.entries.find(isRider) || null : null;
  function banner(now: number): {
    text: string;
    state: 'live' | 'not_on_board' | 'no_live' | 'cancelled' | 'departed';
  } {
    const head = display(ride.line, ride.destination),
      planned = ride.dep ? ` · planned ${swissHm(ride.dep * 1000)}` : '',
      e = boardFresh(now) ? riderRun(now) : undefined;
    if (e === undefined)
      return {
        text: `${head}${planned} · live times unavailable`,
        state: 'no_live',
      };
    if (!e)
      return {
        text: `${head}${planned} · not on the live board`,
        state: 'not_on_board',
      };
    if (e.cancelled) return { text: `${head} · cancelled`, state: 'cancelled' };
    const eta = e.etaS == null ? null : e.etaS - (now - board!.at);
    const quay =
      ride.quayId && e.quayId && e.quayId !== ride.quayId && e.quayLabel ? ` · leaves from ${e.quayLabel} today` : '';
    if (e.state === 'departed' || (eta != null && eta < -90))
      return { text: `${head} · has left${quay}`, state: 'departed' };
    const when =
      e.state === 'at-stop' || (eta != null && eta <= 30)
        ? 'at the stop now'
        : eta != null
          ? `in ${Math.round(eta / 60)} min`
          : '';
    return { text: `${head}${when ? ' · ' + when : ''}${quay}`, state: 'live' };
  }
  function readTarget(now: number): ArBox | 'road' {
    const shown = tracks.filter((t) => now - t.lastSeen <= 0.5),
      known = (t: Track) => !!t.memory && !t.against.length;
    const due =
      !shown.length || readTurn++ % 4 === 3
        ? []
        : shown
            .filter((t) => !known(t) || now - t.lastRead >= L.RECHECK_S)
            .sort((a, b) => Number(known(a)) - Number(known(b)) || a.lastRead - b.lastRead);
    return due.length ? ((due[0].lastRead = now), due[0].box) : 'road';
  }
  return {
    detections,
    words,
    labels,
    banner,
    riderRun,
    readTarget,
    boardFailed: (at: number) => note({ at, type: 'board_failed' }),
    board: (b: ArBoard) => (
      note((lastBoardEvent = { at: b.at, type: 'board', board: (board = b) })),
      tracks.forEach((t) => (t.readings.length || t.memory) && decideTrack(t, b.at))
    ),
    log: () => (lastBoardEvent && !log.includes(lastBoardEvent) ? [lastBoardEvent, ...log] : log.slice()),
    tracks: () =>
      tracks.map((t) => ({
        id: t.id,
        box: t.box,
        cls: t.cls,
        seen: t.lastSeen,
        readings: t.readings.length,
        decision: t.decision,
        contestedAt: t.contestedAt,
      })),
    derotation: () => ({ ...derot }),
    /** The shared rules forget what was made ready for it. */
    close: () => sight?.close(),
    lastDetections: () => lastDetections,
  };
}
export type ArSession = ReturnType<typeof createArSession>;
/** Keeps the order the page had when a detection held it up: what comes while one is under way waits until its boxes are in. */
export function detectionGate() {
  let under = false;
  const held: (() => void)[] = [],
    after = (f: () => void): void => void (under ? held.push(f) : f());
  return {
    after,
    get under() {
      return under;
    },
    over: () => new Promise<void>((r) => after(r)),
    async run(detect: () => Promise<void>) {
      under = true;
      try {
        await detect();
      } finally {
        under = false;
        held.splice(0).forEach((f) => {
          try {
            f();
          } catch (e) {
            console.error(e);
          }
        });
      }
    },
  };
}
export const boardOf = (d: DueResponse, at: number): ArBoard => ({
  at,
  complete: d.complete === true,
  entries: (d.due || [])
    .filter((x) => x.line && x.headsign)
    .map((x) => ({
      tripId: x.tripId,
      serviceDate: x.serviceDate,
      line: x.line!.name,
      headsign: x.headsign,
      vias: x.vias.length ? x.vias : undefined,
      quayId: x.quayId,
      quayLabel: x.quayLabel,
      state: (wordOf(DueState, x.state) || undefined) as ArBoardEntry['state'],
      etaS: x.etaS,
      dep: x.dep ?? null,
      cancelled: x.cancelled,
      servesTo: x.servesTo,
      pickup: x.pickup,
      live: x.delayS != null,
    })),
});
