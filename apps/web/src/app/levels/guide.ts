// Which level of a station the map shows, after the iPhone's LevelGuide.swift and LevelStep.swift: by itself, where the traveller is or is about to be, or by hand.
// It has no clock of its own, and says the same for the same news.
import { boardingLevel, levelsAt, type Scene } from './scene.ts';
import type { P } from './field.ts';

/** Stairs, an escalator, a ramp or a lift: metres along the walk, and the levels they join. */
type Change = { from: number; to: number; start: number; end: number };
/** A walk by its levels: on which it starts, and where along it another one is reached. */
export interface LevelWay {
  key: string;
  start: number;
  changes: Change[];
}
/** What the traveller does at the station now. */
export interface Play {
  /** The step of the journey: another one, and what was chosen by hand is over. */
  step: string;
  way?: LevelWay;
  /** How far along it they are; not known: they are not on their way, and only look at it. */
  metres?: number;
  /** Without a walk: where they wait. */
  level?: number | null;
}
/** So much of a flight is behind one when the map goes to its other end; so many metres before it one has to be again until it goes back. */
const SHARE = 0.3,
  BACK = 6;
const levelAfter = (w: LevelWay, n: number) => (n <= 0 ? w.start : w.changes[Math.min(n, w.changes.length) - 1].end);

export class Guide {
  isByHand = false;
  private hand: number | null = null;
  /** Where the map would be by itself. */
  own: number | null = null;
  private step: string | null = null;
  private way = '';
  private done = 0;
  /** The level to be shown; null: the station as it is seen from outside. */
  get level(): number | null {
    return this.isByHand ? this.hand : this.own;
  }
  go(play: Play | null) {
    // (what was chosen by hand holds: nothing new has begun)
    if (!play) return void (this.own = null);
    if (play.step !== this.step)
      [this.step, this.done, this.isByHand, this.hand, this.way] = [play.step, 0, false, null, ''];
    const { way, metres: m } = play;
    if (!way) return void (this.own = play.level ?? null);
    // (a new walk at the same step, from where they are: what was behind them on the old one is not on this one)
    if (way.key !== this.way) [this.way, this.done] = [way.key, 0];
    const c = way.changes;
    if (m === undefined) return void (this.own = levelAfter(way, c.length));
    while (
      this.done < c.length &&
      m >=
        c[this.done].from +
          (c[this.done].to - c[this.done].from) * SHARE -
          (c[this.done].to > c[this.done].from ? 0 : 1)
    )
      this.done++;
    while (this.done > 0 && m < c[this.done - 1].from - BACK) this.done--;
    this.own = levelAfter(way, this.done);
  }
  /** The one the map would show anyway: it goes by itself again. */
  choose(l: number | null) {
    [this.isByHand, this.hand] = l === this.own ? [false, null] : [true, l];
  }
}

/** @param levels of each point, those between two levels in shares; null: as before it, at first the street */
export function wayOf(line: readonly P[], levels: readonly (number | null)[]): LevelWay {
  let last = levels.find((l) => l !== null) ?? 0,
    m = 0,
    open: Change | null = null;
  const start = last,
    changes: Change[] = [];
  for (let i = 1; i < line.length; i++) {
    const d = Math.hypot(line[i][0] - line[i - 1][0], line[i][1] - line[i - 1][1]),
      l = levels[i] ?? last;
    if (l !== last) {
      if (open && open.end > open.start === l > last) [open.to, open.end] = [m + d, l];
      else {
        if (open) changes.push(open);
        open = { from: m, to: m + d, start: last, end: l };
      }
      // (one flight after another: a level that is one, and not a place on the stairs)
      if (l === Math.round(l)) changes.push(open), (open = null);
    } else if (open) changes.push(open), (open = null);
    [last, m] = [l, m + d];
  }
  if (open) changes.push(open);
  return {
    key: `${Math.round(m)} ${line.length} ${changes.map((c) => `${Math.round(c.from)}:${c.end}`).join()}`,
    start,
    changes,
  };
}

/** Metres before the station from which a walk is the station's, and after it until which it still is. */
const AHEAD = 25,
  AFTER = 12;
export interface WalkHere {
  way: LevelWay;
  /** From where to where of it is in the station, metres. */
  span: [number, number];
  /** Its last level, if that is at this station. */
  end: number | null;
}
/** The model's level at each place of one line of a walk. Our own router has them by the model already, everybody else as OpenStreetMap counts them; null: not known (nor is another station's of use here). */
export const levelsOn = (
  s: Pick<Scene, 'key' | 'survey'>,
  walk: { levels?: readonly (number | null)[]; levelsOf?: string } | null | undefined,
  line: readonly LngLat[],
  at: (p: LngLat) => P,
): (number | null)[] => {
  const none = line.map(() => null);
  if (walk?.levels?.length !== line.length) return none;
  if (walk.levelsOf) return walk.levelsOf === s.key ? [...walk.levels] : none;
  const known = walk.levels.flatMap((number, i) => (number == null ? [] : [{ i, number, at: at(line[i]) }]));
  const out: (number | null)[] = none;
  levelsAt(s, known).forEach((l, k) => (out[known[k].i] = l));
  return out;
};
/** A walk's part in the station; null: it has none there.
 *  @param levels the model's, at each place of it (`levelsOn`)  @param at a place in metres round the station  @param floor which of those one can choose a level of the model is, as its number */
export function walkHere(
  line: readonly LngLat[],
  levels: readonly (number | null)[],
  at: (p: LngLat) => P,
  holds: (p: P) => boolean,
  floor: (level: number) => number,
): WalkHere | null {
  const pts = line.map(at);
  let m = 0,
    span: [number, number] | null = null;
  pts.forEach((p, i) => {
    if (i) m += Math.hypot(p[0] - pts[i - 1][0], p[1] - pts[i - 1][1]);
    if (holds(p)) span = [span?.[0] ?? m, m];
  });
  if (!span) return null;
  const way = wayOf(pts, levels),
    last = levels.at(-1);
  const own = {
    ...way,
    start: floor(way.start),
    changes: way.changes.map((c) => ({ ...c, start: floor(c.start), end: floor(c.end) })),
  };
  return { way: own, span, end: last != null && holds(pts.at(-1)!) ? last : null };
}
/** What a walk in the station asks to be shown; null: they are not at the station yet, or have left it. */
export function playOf(step: string, walk: WalkHere, metres: number | null): Play | null {
  if (metres === null) return { step, way: walk.way };
  const [from, to] = walk.span;
  return metres > from - AHEAD && (metres < to + AFTER || to - from < 1) ? { step, way: walk.way, metres } : null;
}
export { boardingLevel };
