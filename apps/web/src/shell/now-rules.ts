// What the page Now says and when it asks, by the iPhone app's rules (Now/Model/ of apps/ios/Santiago). Nothing of the page in here; times are Unix seconds.
import { distM } from '../geo.ts';
import { nearbyServices, type BoardDeparture } from '../engine-departures.ts';
import { swissDayLabel } from '../swiss-time.ts';
export interface NowLine {
  category: string;
  number: string;
  operator: string;
  to: string;
}
/** One way to a card's place: when to leave (the walk to the stop counts), and what with. Without a `line` it is on foot all the way. */
export interface NowOption {
  leave: number;
  arrive: number;
  line?: NowLine;
  quay?: { label: string; planned?: string };
  late: number;
  changes: number;
}

/** Under so many seconds late it can still be reached. */
export const GRACE_S = 30;
/** Further than this from where it was asked it is asked again: "Leave in" counts the walk to the stop. */
export const MOVED_M = 200;
const FRESH_S = 90,
  REST_S = 20,
  MOVING_REST_S = 15;
export const isWalk = (o: NowOption) => !o.line;
/** Seen at `now`: a walk starts then and arrives later by as much. */
const seen = (o: NowOption, now: number): NowOption =>
  isWalk(o) && o.leave < now ? { ...o, leave: now, arrive: now + o.arrive - o.leave } : o;
/** The one to take now: of those that can still be reached the first to arrive, and of two that arrive together the later start. `i`: which of `all`. */
export function nextOption(all: readonly NowOption[], now: number): (NowOption & { i: number }) | null {
  return all
    .map((o, i) => ({ ...seen(o, now), i }))
    .filter((o) => o.leave >= now - GRACE_S)
    .reduce<(NowOption & { i: number }) | null>(
      (a, b) => (a && (a.arrive - b.arrive || b.leave - a.leave) <= 0 ? a : b),
      null,
    );
}
/** Whole minutes until it is time to leave, rounded down: nobody is told a minute they do not have. Counted to the minute it is in, so that every
    countdown steps as the clock does. null an hour or more before, when the time of day says more. */
export function minutesTo(leave: number, now: number): number | null {
  const s = Math.floor(leave / 60) * 60 - now;
  return s >= 3600 ? null : Math.max(0, Math.floor(s / 60));
}
/** The day of a time of day that is not today's: "tomorrow". */
export const otherDay = (t: number, now: number): string | null =>
  ((day) => (day === 'Today' ? null : day === 'Tomorrow' ? 'tomorrow' : day))(swissDayLabel(t * 1000, now * 1000));
/** `asked`: when the last answer came, `tried`: when it was last asked for, `moved`: metres from where the answer was for. */
export function isDue(
  all: readonly NowOption[],
  {
    asked,
    tried = null,
    moved = null,
    now,
  }: { asked: number | null; tried?: number | null; moved?: number | null; now: number },
): boolean {
  if (moved != null && moved > MOVED_M && (tried == null || Math.abs(now - tried) >= MOVING_REST_S)) return true;
  if (tried != null && Math.abs(now - tried) < REST_S) return false;
  // (the clock can be set back; and where there was no way at all, not at every look)
  return (
    asked == null || Math.abs(now - asked) >= FRESH_S || (all.length > 0 && !nextOption(all, now) && now - asked >= 5)
  );
}

// Where you are
export interface Fix {
  at: LngLat /** metres */;
  accuracy: number /** seconds */;
  age: number;
}
export type Place = { is: 'looking' | 'exact' | 'missing' } | { is: 'rough'; at: LngLat; within: number };
const GOOD_AGE_S = 120,
  ROUGH_M = 500,
  PATIENCE_S = 30,
  WIDEST_M = 30_000;
export const LOOK_S = 1,
  LOOK_REST_S = 15;
export const isGoodFix = (f: Fix | null) =>
  !!f && Math.abs(f.age) < GOOD_AGE_S && f.accuracy >= 0 && f.accuracy < ROUGH_M;
/** How long the page looks for the traveller, and what it makes of a place that is only rough. (A browser does not say that an exact place is not allowed: such a one is rough.) */
export function hereLook() {
  let since: number | null = null;
  return {
    /** The page is on show again: the half minute begins anew. */
    begin: () => {
      since = null;
    },
    look(f: Fix | null, now: number): Place {
      if (isGoodFix(f)) return ((since = null), { is: 'exact' });
      since ??= now;
      if (Math.abs(now - since) < PATIENCE_S) return { is: 'looking' };
      return f && f.accuracy >= 0 && f.accuracy <= WIDEST_M && Math.abs(f.age) < GOOD_AGE_S
        ? { is: 'rough', at: f.at, within: f.accuracy }
        : { is: 'missing' };
    },
  };
}
/** What is said above the cards about it: once, and only where "From here" below does not say it. */
export function hereNote(
  known: boolean,
  place: Place,
  { rough, sought, online }: { rough: boolean; sought: boolean; online: boolean },
): 'finding' | 'rough' | 'missing' | null {
  if (known || place.is === 'exact') return null;
  return place.is === 'looking'
    ? online
      ? 'finding'
      : null
    : place.is === 'rough'
      ? rough
        ? null
        : 'rough'
      : sought
        ? null
        : 'missing';
}

// What a card says
export type NowNote = { why: 'old' | 'offline' | 'failed'; asked: number };
export type NowShown =
  | { says: 'finding' | 'notFound' | 'rough' | 'searching' | 'noWay' | 'offline' | 'failed' }
  | { says: 'option'; option: NowOption; i: number; note: NowNote | null; dim: boolean };
const SHOWN_FRESH_S = 180,
  FAR_M = 1000;
/** `asked`: when the answer came, and `from` where it was asked; `failed`: it is said that the last tries had none; `here`: known well enough. */
export function shownOf(
  options: readonly NowOption[],
  {
    asked,
    from,
    failed = false,
    here,
    place = { is: 'looking' },
    online = true,
    now,
  }: {
    asked: number | null;
    from: LngLat | null;
    failed?: boolean;
    here: LngLat | null;
    place?: Place;
    online?: boolean;
    now: number;
  },
): NowShown {
  const unknown: NowShown = { says: place.is === 'rough' ? 'rough' : place.is === 'missing' ? 'notFound' : 'finding' };
  // (lost a while ago, in a station's hall: an answer from there still counts while the circle holds that place)
  if (!here && place.is === 'rough' && (!from || distM(place.at, from) > place.within)) return { says: 'rough' };
  const away = here && from ? distM(here, from) : 0,
    next = asked != null && away < FAR_M ? nextOption(options, now) : null;
  if (asked != null && next) {
    const why = !online ? 'offline' : failed ? 'failed' : !here || Math.abs(now - asked) > SHOWN_FRESH_S ? 'old' : null,
      { i, ...option } = next;
    return {
      says: 'option',
      option,
      i,
      note: why && { why, asked },
      dim: away > MOVED_M || (!here && place.is === 'rough'),
    };
  }
  if (!online) return { says: 'offline' };
  if (!here) return unknown;
  return { says: failed ? 'failed' : asked != null && !options.length && away <= MOVED_M ? 'noWay' : 'searching' };
}

// A question without an answer
/** The pauses before it is asked again by itself, and at how many failures in a row that is said. Then the page's usual rhythm. */
const RETRY_S = [2, 6],
  SAID_AT = 2;
/** The questions of a page by id. A first failure is no news: a page that stood still for a moment also misses an answer that had come.
    `passes`: may it be another answer in a moment (a refusal stays one). `secs`: a clock that only runs forward. */
export function questions({ secs, passes }: { secs: () => number; passes: (e: unknown) => boolean }) {
  const all = new Map<string, { turn: number; failed: number; again: number }>();
  const of = (id: string) => all.get(id) ?? all.set(id, { turn: 0, failed: 0, again: Infinity }).get(id)!;
  return {
    /** The answer; null: none, or a newer question was asked meanwhile. */
    async ask<T>(id: string, question: () => Promise<T>): Promise<{ answer: T } | null> {
      const q = of(id),
        turn = ++q.turn;
      q.again = Infinity;
      try {
        const answer = await question();
        return turn === q.turn && all.get(id) === q ? ((q.failed = 0), { answer }) : null;
      } catch (e) {
        if (turn !== q.turn) return null;
        q.failed = passes(e) ? q.failed + 1 : Math.max(q.failed + 1, SAID_AT);
        q.again = passes(e) && q.failed <= RETRY_S.length ? secs() + RETRY_S[q.failed - 1] : Infinity;
        return null;
      }
    },
    isFailing: (id: string) => !!all.get(id)?.failed,
    /** Without a connection there is nothing to wait for. */
    isSaid: (id: string, online = true) => {
      const n = all.get(id)?.failed ?? 0;
      return n >= SAID_AT || (n > 0 && !online);
    },
    isDue: (id: string) => (all.get(id)?.again ?? Infinity) <= secs(),
    /** Seconds until the first of them is asked again. */
    next: (ids: readonly string[]) =>
      Math.max(0, Math.min(...ids.map((id) => all.get(id)?.again ?? Infinity)) - secs()),
    forget: (id?: string) => {
      if (id == null) all.clear();
      else all.delete(id);
    },
  };
}

// Where a card goes. Home and Work keep their card when they move
export interface End {
  ll: LngLat;
  kanteId?: string;
}
const SAME_END_M = 25;
const isSameEnd = (a: End, b: End) => a.kanteId === b.kanteId && distM(a.ll, b.ll) < SAME_END_M;
interface Known<J> {
  options: NowOption[];
  ways: J[];
  asked: number | null;
  from: LngLat | null;
}
/** What is known of the way to `to`: what the card has (`old`), else the kept answer, and nothing where that is for another place. */
export function knownOf<J>(
  to: End,
  old?: (Known<J> & { target: { to: End } }) | null,
  kept?: Answer,
): Known<J> & { isMoved: boolean } {
  if (old && isSameEnd(old.target.to, to))
    return { options: old.options, ways: old.ways, asked: old.asked, from: old.from, isMoved: false };
  const k = kept && isSameEnd(kept.to, to) ? kept : null;
  return { options: k?.options ?? [], ways: [], asked: k?.asked ?? null, from: k?.from ?? null, isMoved: !!old };
}
/** What a key does to a card: Delete only to the one the keyboard is on, never to one that merely lies under the mouse. */
export const keyMeans = (
  key: string,
  { keyboard, mouse }: { keyboard: string | null; mouse: string | null },
): { does: 'pin' | 'remove'; id: string } | null => {
  const does = key === 'p' || key === 'P' ? 'pin' : key === 'Delete' || key === 'Backspace' ? 'remove' : null,
    id = does === 'pin' ? (keyboard ?? mouse) : keyboard;
  return does && id != null ? { does, id } : null;
};

// The last answers, kept for when there is no connection
export interface Answer {
  options: NowOption[];
  asked: number;
  from: LngLat;
  to: End;
}
const KEEP_S = 12 * 3600,
  LAST_S = 2 ** 32 - 1,
  MONTH_S = 30 * 86_400;
const num = (v: unknown, min: number, max: number): v is number => typeof v === 'number' && v >= min && v <= max,
  str = (v: unknown): v is string => typeof v === 'string' && v.length <= 160;
function cleanOption(v: unknown): NowOption | null {
  const o = v as NowOption | null,
    l = o?.line,
    q = o?.quay;
  if (
    !o ||
    !num(o.leave, 0, LAST_S) ||
    !num(o.arrive, 0, LAST_S) ||
    !num(o.late, 0, 2 ** 31) ||
    !num(o.changes, 0, 2 ** 31) ||
    (!l && Math.abs(o.arrive - o.leave) > MONTH_S)
  )
    return null;
  if (l && ![l.category, l.number, l.operator, l.to].every(str)) return null;
  return {
    leave: o.leave,
    arrive: o.arrive,
    late: o.late,
    changes: o.changes,
    ...(l && { line: { category: l.category, number: l.number, operator: l.operator, to: l.to } }),
    ...(q && str(q.label) && { quay: { label: q.label, ...(str(q.planned) && { planned: q.planned }) } }),
  };
}
export function cleanAnswers(v: unknown): Record<string, Answer> {
  const out: Record<string, Answer> = {};
  if (v && typeof v === 'object')
    for (const [id, a] of Object.entries(v as Record<string, Answer | null>)) {
      const options = Array.isArray(a?.options) ? a.options.map(cleanOption) : [null],
        from = a?.from,
        to = a?.to,
        at = to?.ll;
      if (
        a &&
        options.every((o) => !!o) &&
        num(a.asked, 0, LAST_S) &&
        Array.isArray(from) &&
        num(from[0], -180, 180) &&
        num(from[1], -90, 90) &&
        Array.isArray(at) &&
        num(at[0], -180, 180) &&
        num(at[1], -90, 90)
      )
        out[id] = {
          options,
          asked: a.asked,
          from: [from[0], from[1]],
          to: { ll: [at[0], at[1]], ...(str(to!.kanteId) && { kanteId: to!.kanteId }) },
        };
    }
  return out;
}
/** Without those whose last connection has gone, and (`all`) without the old ones: a walk never "leaves". */
export const stillGood = (all: Record<string, Answer>, now: number, old = true): Record<string, Answer> =>
  Object.fromEntries(
    Object.entries(all).filter(([, a]) => nextOption(a.options, now) && (!old || Math.abs(now - a.asked) < KEEP_S)),
  );

// The boards of the stops nearby
export const BOARD_S = 30,
  BOARD_LATE_S = 30;
export interface NearbyBoard {
  departures: BoardDeparture[];
  at: number;
  /** Of the last visit: never as a fresh one. */
  isKept?: boolean;
}
export type BoardShown =
  | { is: 'loading' }
  | { is: 'unavailable' }
  | { is: 'none' }
  | {
      is: 'departures';
      list: BoardDeparture[] /** when it was read, where it is not a fresh one */;
      asOf: number | null;
    };
/** A departure stays for 30 s after it has left: for who is running, and no longer. */
export const boardNext = (b: NearbyBoard, now: number) => [
  ...nearbyServices(b.departures, (now - GRACE_S) * 1000).values(),
];
export function boardShown(b: NearbyBoard | null | undefined, failed: boolean, now: number): BoardShown {
  const lacking: BoardShown = failed ? { is: 'unavailable' } : { is: 'loading' };
  if (!b) return lacking;
  const old = failed || !!b.isKept || Math.abs(now - b.at) > BOARD_S + BOARD_LATE_S,
    list = boardNext(b, now);
  if (list.length) return { is: 'departures', list, asOf: old ? b.at : null };
  // (an old board that has run out says nothing about what leaves now)
  return old ? lacking : { is: 'none' };
}

/** When the page is drawn again by itself: just after the minute, where every countdown steps, or when something shown has gone. */
export function nextTick(now: number, goes: readonly number[] = []): number {
  const t = now + 0.01,
    after = 0.05,
    minute = (Math.floor((t - after) / 60) + 1) * 60;
  return Math.max(Math.min(minute, ...goes.filter((g) => g + after > t)) + after, t);
}

/** The last way home (`leave` and its first ride's `ride`). */
export function lastWaySays(
  leave: number,
  ride: number,
  now: number,
): { says: 'by' | 'left'; t: number } | { says: 'in'; min: number } | { says: 'now' } {
  if (ride <= now) return { says: 'left', t: ride };
  const min = leave - now <= 1800 ? minutesTo(leave, now) : null;
  return min == null ? { says: 'by', t: leave } : min ? { says: 'in', min } : { says: 'now' };
}
