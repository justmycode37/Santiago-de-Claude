// "Good for today" and "For the weekend" at work, as the iPhone app's ExploreStore: chooses (rules.ts), asks how long it takes to what is shown, and chooses again where that
// turns out too long. What has been shown stays for the day. Once hardly anything is left for today, tomorrow comes with it.
import { distM } from '../geo.ts';
import { fromSwiss, swissDate, swissParts } from '../swiss-time.ts';
import type { Data } from './data.ts';
import {
  choose,
  isGone,
  isSoon,
  keyOf,
  minutesOf,
  morning,
  MOST,
  question,
  whenFor,
  withoutTime,
  type Happening,
  type Kind,
  type Question,
  type Suggestion,
  type Travel,
  type When,
} from './rules.ts';
/** When to leave for a suggestion from a point, and how long it takes. Throws while nobody can say. */
export type Ask = (to: Suggestion, from: LngLat, at: When) => Promise<Travel>;
/** What the choice depends on besides the time. `isPosition`: the traveller's own; else the middle of the map. `options`: what journeys are planned with, in a word.
 * `pictured`: the day trips that have a photo for that day, as far as one knows by now; `own`: everything that has one of its very own. */
export interface Circumstances {
  here: LngLat;
  isPosition: boolean;
  kinds: Set<Kind>;
  isFree: boolean;
  tags: Set<string>;
  events: Happening[];
  options: string;
  pictured: ((day: number) => Set<string>) | null;
  own?: ((day: number) => Set<string>) | null;
}
export interface Asking {
  ask: Ask;
  signal?: AbortSignal;
  openLifts?: (id: string) => Promise<number | null>;
  isRefused?: (e: unknown) => boolean;
}
/** Questions to the engine each time the page is looked at; so many of them today's leave for the days to come. */
export const MOST_ASKS = 14,
  ASKS_FOR_LATER = 4;
const MINUTE = 60_000,
  HOLDS = 60 * MINUTE,
  SOON_HOLDS = 4 * MINUTE,
  MOVED_HOLDS = MINUTE,
  MOVED_M = 100,
  SAME_M = 300,
  SAME_MS = 5 * MINUTE,
  BESIDE_KM = 1,
  ELSEWHERE_M = 5000,
  OF_A_DAY = 2,
  OF_THE_ONLY_DAY = 3;
const MOST_AREAS = 4,
  LIFT_HOUR = '09:00',
  FEW = 3,
  LATE = '14:00',
  FEW_TODAY = 1,
  ROW = 3,
  FEW_PHOTOS = 2,
  AWAY = 5 * MINUTE;
export type Lack = 'ideas' | 'photos';
/** `isLate`: it would take away a row of the days to come that can be read: that one stays as it is while the page is in front. */
interface Answer {
  travel: Travel | null;
  at: number;
  from: LngLat;
  isLate: boolean;
}
interface Asks {
  left: number;
  isClosed: boolean;
  spared: number;
}
const dayKey = (ms: number) => swissDate(ms),
  ids = (list: Suggestion[]) => list.map((s) => s.id),
  rounded = ([x, y]: LngLat): LngLat => [Math.round(x * 1000) / 1000, Math.round(y * 1000) / 1000];
const clock = (time: string, day: number) => fromSwiss(swissDate(day), time),
  places = (list: Suggestion[]) => list.filter((s) => s.kind === 'trip').map((s) => s.at);
const isPromised = (s: Suggestion) => !s.isAsked && minutesOf(s) !== undefined,
  on = (day: number, list: Suggestion[]) => list.map((s) => ({ ...s, day }));
/** Saturday and Sunday, what is still to come of them this week; none on a Sunday. */
export const weekend = (now: number) =>
  ((sunday) => [sunday - 1, sunday].filter((d) => d > 0).map((d) => morning(d, now)))(
    (7 - swissParts(now).weekday) % 7,
  );
/** What stays keeps its row; what is new comes where something has gone. */
export function inPlace(list: Suggestion[], before: string[]): Suggestion[] {
  const rows: (Suggestion | null)[] = list.map(() => null),
    fresh: Suggestion[] = [];
  for (const s of list)
    ((i) => {
      if (i >= 0 && i < rows.length) rows[i] = s;
      else fresh.push(s);
    })(before.indexOf(s.id));
  return rows.flatMap((r) => r ?? fresh.shift() ?? []);
}
/** A card of the cover promises a journey: as soon as one is known, those without go, and whoever answers late is put behind. While none is, they say how far away they are.
 * Nothing moves under a finger: a card keeps its place, and one that can be read stays up to the one in front until its own answer is there. */
export function coverOf(
  list: Suggestion[],
  before: string[],
  inFront: string | null,
  readable: Set<string>,
): Suggestion[] {
  let chosen = list;
  if (!list.some((s) => s.isAsked) && list.some((s) => minutesOf(s) !== undefined)) {
    const front = inFront ?? before[0],
      i = list.some((s) => s.id === front) ? before.indexOf(front) : -1,
      looked = new Set(before.slice(0, i + 1).filter((id) => readable.has(id)));
    chosen = list.filter((s) => minutesOf(s) !== undefined || looked.has(s.id));
  }
  const fresh = chosen.filter((s) => !before.includes(s.id)),
    old = before.flatMap((id) => chosen.find((s) => s.id === id) ?? fresh.shift() ?? []);
  return [...old, ...fresh];
}
const sleep = (ms: number, signal: AbortSignal) =>
  new Promise<void>((done) => {
    const t = setTimeout(done, ms);
    signal.addEventListener('abort', () => (clearTimeout(t), done()), { once: true });
  });

export class ExploreStore {
  data: Data;
  today: Suggestion[] = [];
  /** Why the cover shows none once the choice is made: nothing to do, or nothing with a photo. */
  lack: Lack | null = null;
  /** It is known that today has nothing any more: what there is, or is still being asked about, is tomorrow's. */
  isTodayOver = false;
  isReady = false;
  /** Nobody could be asked how long it takes. */
  isUnanswered = false;
  /** "Near" is near the middle of the map. */
  isAroundMap = false;
  /** The card of the cover that one looks at; null: the first. */
  inFront: string | null = null;
  /** So long a row waits in grey for its answer; then it can be read and tapped without. */
  patience = 4000;
  wait = sleep;
  onChange: () => void = () => {};
  private ofToday: Suggestion[] = [];
  private ofTomorrow: Suggestion[] = [];
  /** With a photo too, but not on the cover: further down, before those without. */
  private moreToday: Suggestion[] = [];
  private moreTomorrow: Suggestion[] = [];
  private plainToday: Suggestion[] = [];
  private plainTomorrow: Suggestion[] = [];
  private guest: string | null = null;
  private laterDays: number[] = [];
  private byDay = new Map<string, Suggestion[]>();
  /** By day and suggestion: "2026-12-26|ski:…". */
  private answers = new Map<string, Answer>();
  private lifts = new Map<string, { open: number | null; at: number }>();
  private kept = new Map<string, string[]>();
  /** Whether it had a photo when it was put on show, by day and suggestion: a photo that fails or comes later moves no card one may be looking at. */
  private hadPhoto = new Map<string, boolean>();
  private chosenAt: number | null = null;
  private chosenOn: string | null = null;
  private place: { at: LngLat; since: number; isPosition: boolean } | null = null;
  /** Where the day's choice was made. */
  private home: LngLat | null = null;
  private options = '';
  private failedLast: string | null = null;
  /** How many times in a row nobody could answer, by suggestion. */
  private failures = new Map<string, number>();
  /** The rows that can be read since the page came to the front, by day. */
  private front = new Map<string, Set<string>>();
  constructor(data: Data) {
    this.data = data;
  }

  /** What the cover shows: of today's, and where hardly anything is left, tomorrow's after it, all with a photo. Where that is a single one, one without a photo behind it. */
  get cover(): Suggestion[] {
    const list = this.withPhoto,
      plain = this.below.find((s) => s.id === this.guest);
    return !list.length || !plain || !isPromised(plain) || list.some((s) => s.id === plain.id)
      ? list
      : [...list.slice(0, MOST - 1), plain];
  }
  private get withPhoto(): Suggestion[] {
    if (this.ofToday.length > FEW_TODAY) return this.ofToday;
    return [
      ...this.ofToday,
      ...this.ofTomorrow.filter((s) => !this.ofToday.some((t) => t.id === s.id)).slice(0, MOST - this.ofToday.length),
    ];
  }
  /** What is not on the cover, further down: a row of them, those with a photo first. */
  get more(): Suggestion[] {
    return ((above) => this.below.filter((s) => !above.includes(s.id)))(ids(this.cover));
  }
  private get below(): Suggestion[] {
    return [...this.moreToday, ...this.moreTomorrow, ...this.plainToday, ...this.plainTomorrow].filter(
      (s, i, all) => all.findIndex((t) => t.id === s.id) === i,
    );
  }
  /** The weekend to come, what is left of it, without the day on the cover and the places further up; on a Sunday afternoon, tomorrow. */
  get later(): Suggestion[] {
    const above = ids([...this.cover, ...this.below]);
    return this.laterDays.flatMap((d) => this.byDay.get(dayKey(d)) ?? []).filter((s) => !above.includes(s.id));
  }
  get isLaterWeekend(): boolean {
    return this.laterDays.some((d) => [0, 6].includes(swissParts(d).weekday));
  }

  /** The page is no longer in front: what turned out to have no way there may go, and nobody comes back to cards for tomorrow that were still being asked about. */
  leave(): void {
    this.front.clear();
    const { cover } = this,
      looked = cover.find((s) => s.id === this.inFront) ?? cover[0];
    this.keepPromised(looked && !looked.isAsked ? looked.id : null);
    for (const a of this.answers.values()) a.isLate = false;
  }
  /** On another day than the last choice its "today" is yesterday, and goes. What was tomorrow's is today's then, until the day begins: later, some of it may be over. */
  turnDay(now: number): void {
    const day = dayKey(now),
      was = this.chosenOn;
    this.chosenOn = day;
    if (was === null || was === day) return;
    const turned = (list: Suggestion[]) =>
      list
        .filter(
          (s) =>
            minutesOf(s) !== undefined &&
            !isGone(s.travel, now) &&
            s.day !== undefined &&
            dayKey(s.day) === day &&
            now < s.day,
        )
        .map(({ day: _, ...s }): Suggestion => s);
    [this.ofToday, this.moreToday, this.plainToday, this.ofTomorrow, this.moreTomorrow, this.plainTomorrow] = [
      turned(this.ofTomorrow),
      turned(this.moreTomorrow),
      turned(this.plainTomorrow),
      [],
      [],
      [],
    ];
    [this.today, this.isReady, this.isTodayOver] = [this.ofToday, this.ofToday.length + this.below.length > 0, false];
    this.lack = !this.ofToday.length && this.below.length ? 'photos' : null;
    this.reviewGuest(true);
    for (const k of this.hadPhoto.keys()) if (!k.startsWith(day + '|')) this.hadPhoto.delete(k);
    this.failures.clear();
    this.laterDays = this.laterDays.filter((d) => d >= now && dayKey(d) !== day);
    const days = new Set(this.laterDays.map(dayKey));
    for (const k of this.byDay.keys()) if (!days.has(k)) this.byDay.delete(k);
    // (and it stays the day's choice)
    for (const map of [this.front, this.kept])
      for (const k of map.keys()) if (!days.has(k.split('|')[0]) && k.split('|')[0] !== day) map.delete(k);
    if (!this.cover.some((s) => s.id === this.inFront)) this.inFront = null;
  }

  /** Chooses for this moment. Cancelled by `signal`: what was known by then stays. */
  async update(c: Circumstances, now: number, io: Asking): Promise<void> {
    if (io.signal?.aborted) return;
    this.turnDay(now);
    this.settle(c, now);
    if (this.chosenAt !== null && Math.abs(now - this.chosenAt) > AWAY) this.hadPhoto.clear();
    this.chosenAt = now;
    const asks: Asks = { left: MOST_ASKS - ASKS_FOR_LATER, isClosed: false, spared: 0 };
    // (before seven, as of seven)
    const start = Math.max(now, clock('07:00', now)),
      leaving = start > now ? start : null,
      photos = this.pictured(c, start);
    const base = { asked: now, asks, io };
    const list = await this.fill(
      c,
      start,
      { ...base, leaving, count: MOST, pictured: photos, isCover: true, lifts: true },
      (found) => {
        this.today = found;
        this.ofToday = coverOf(found, ids(this.ofToday), this.inFront, this.front.get(dayKey(start)) ?? new Set());
        this.remember(this.ofToday, start, true);
        this.reviewGuest();
      },
    );
    if (!list) return;
    let without = new Set(ids(list)),
      beside = places(list),
      kinds = new Set<Kind>();
    const add = (more: Suggestion[]) => {
      without = new Set([...without, ...ids(more)]);
      beside = [...beside, ...places(more)];
    };
    if (photos) {
      // (a cover that has too few itself gets none taken away by what is below it)
      const next =
        list.length < FEW_PHOTOS
          ? []
          : await this.fill(
              c,
              start,
              {
                ...base,
                leaving,
                count: ROW - this.standing(this.plainToday, start),
                without,
                beside,
                pictured: photos,
                isMore: true,
              },
              (found) => {
                this.moreToday = found;
                this.remember(found, start, true);
                this.reviewGuest();
              },
            );
      if (!next) return;
      this.moreToday = next;
      add(next);
      const more = await this.fill(
        c,
        start,
        {
          ...base,
          leaving,
          count: list.length < FEW_PHOTOS ? MOST : ROW - next.length,
          without,
          beside,
          pictured: photos,
          isPlain: true,
        },
        (found) => {
          this.plainToday = found;
          this.remember(found, start, false);
          this.reviewGuest();
        },
      );
      if (!more) return;
      add(more);
    } else [this.moreToday, this.plainToday] = [[], []];
    if (!asks.isClosed) asks.left += ASKS_FOR_LATER;
    // (one that nobody has said the way to yet is not on the cover, and still something for today; no longer once that has failed twice)
    const open = list.filter(
      (s) => this.isOpen(s, start) && (this.failures.get(s.id) ?? 0) < 2 && !this.ofToday.some((t) => t.id === s.id),
    ).length;
    const tomorrow = morning(1, now),
      left = this.ofToday.length + this.moreToday.length + this.plainToday.length + open,
      isLittle = left <= FEW_TODAY;
    let isAsking = false;
    this.isTodayOver = left === 0;
    if (isLittle) {
      // (while nobody answers, no card comes for each new try only to go again)
      const shown = (found: Suggestion[]) =>
          on(tomorrow, this.isUnanswered ? found.filter((s) => minutesOf(s) !== undefined) : found),
        pics = this.pictured(c, tomorrow);
      const found = await this.fill(
        c,
        tomorrow,
        {
          ...base,
          leaving: tomorrow,
          count: MOST - this.ofToday.length,
          without,
          beside,
          pictured: pics,
          isCover: true,
        },
        (f) => {
          this.ofTomorrow = coverOf(
            shown(f),
            ids(this.ofTomorrow),
            this.inFront,
            this.front.get(dayKey(tomorrow)) ?? new Set(),
          );
          this.remember(this.ofTomorrow, tomorrow, true);
          this.reviewGuest();
        },
      );
      if (!found) return;
      isAsking = found.some((s) => this.isOpen(s, tomorrow));
      this.keepPromised();
      add(this.ofTomorrow);
      if (pics) {
        const few = this.withPhoto.length < FEW_PHOTOS,
          room = ROW - this.moreToday.length - this.plainToday.length,
          next = few
            ? []
            : await this.fill(
                c,
                tomorrow,
                {
                  ...base,
                  leaving: tomorrow,
                  count: Math.max(0, room - this.standing(this.plainTomorrow, tomorrow)),
                  without,
                  beside,
                  pictured: pics,
                  isMore: true,
                },
                (f) => {
                  this.moreTomorrow = shown(f);
                  this.remember(this.moreTomorrow, tomorrow, true);
                  this.reviewGuest();
                },
              );
        if (!next) return;
        if (few) this.moreTomorrow = [];
        isAsking ||= next.some((s) => this.isOpen(s, tomorrow));
        this.keepPromised();
        add(this.moreTomorrow);
        const more = await this.fill(
          c,
          tomorrow,
          {
            ...base,
            leaving: tomorrow,
            count: few ? MOST - this.plainToday.length : room - this.moreTomorrow.length,
            without,
            beside,
            pictured: pics,
            isPlain: true,
          },
          (f) => {
            this.plainTomorrow = shown(f);
            this.remember(this.plainTomorrow, tomorrow, false);
            this.reviewGuest();
          },
        );
        if (!more) return;
        isAsking ||= more.some((s) => this.isOpen(s, tomorrow));
        this.keepPromised();
        add(this.plainTomorrow);
      }
    }
    if (!isLittle) this.ofTomorrow = [];
    if (!isLittle || !photos) [this.moreTomorrow, this.plainTomorrow] = [[], []];
    this.reviewGuest(true);
    // (where the questions did not suffice, nobody says that there is nothing: they are asked the next time)
    this.lack = this.cover.length
      ? null
      : this.more.length
        ? 'photos'
        : isAsking && !this.isUnanswered
          ? null
          : 'ideas';
    let days = weekend(now);
    if (this.ofTomorrow.length + this.moreTomorrow.length + this.plainTomorrow.length) {
      // (Sunday after a Saturday on the cover: other kinds first)
      if (days.includes(tomorrow))
        [days, kinds] = [days.filter((d) => d !== tomorrow), new Set(this.ofTomorrow.map((s) => s.kind))];
    } else if (
      !days.length &&
      this.ofToday.length + this.moreToday.length + this.plainToday.length < FEW &&
      now >= clock(LATE, now)
    )
      days = [tomorrow];
    this.laterDays = days;
    this.onChange();
    for (const day of days) {
      const more = await this.fill(
        c,
        day,
        { ...base, leaving: day, count: days.length > 1 ? OF_A_DAY : OF_THE_ONLY_DAY, without, beside, last: kinds },
        (f) => this.byDay.set(dayKey(day), on(day, f)),
      );
      if (!more) return;
      add(more);
      kinds = new Set(more.map((s) => s.kind));
    }
  }

  /** With a single photo on the cover, one without comes behind it, never before it and never alone, and only with a time. It goes as soon as it is not needed any more,
   * unless one looks at it just then. One is invited only when the choice is made: until then a photo may still come. */
  private reviewGuest(invites = false): void {
    const photos = this.withPhoto,
      isSingle = photos.length > 0 && photos.length < FEW_PHOTOS,
      can = this.below.filter((s) => isPromised(s) && !photos.some((p) => p.id === s.id));
    const stays =
      this.guest !== null &&
      can.some((s) => s.id === this.guest) &&
      (isSingle || (this.inFront === this.guest && photos.length > 0));
    this.guest = stays ? this.guest : invites && isSingle ? (can[0]?.id ?? null) : null;
  }
  /** "29 km away" is nothing to look forward to in the evening. */
  private keepPromised(opened: string | null = null): void {
    const stays = (s: Suggestion) => isPromised(s) || s.id === opened;
    [this.ofTomorrow, this.moreTomorrow, this.plainTomorrow] = [
      this.ofTomorrow.filter(stays),
      this.moreTomorrow.filter(stays),
      this.plainTomorrow.filter(stays),
    ];
  }
  /** Nobody has been asked yet how long it takes, or nobody could answer. */
  private isOpen(s: Suggestion, day: number): boolean {
    return s.travel === null && !this.answers.has(`${dayKey(day)}|${s.id}`);
  }
  /** The day trips with a photo for that day; what is on show already stays what it was. */
  private pictured(c: Circumstances, day: number): Set<string> | null {
    const all = c.pictured && new Set(c.pictured(day)),
      front = dayKey(day) + '|';
    if (all)
      for (const [k, has] of this.hadPhoto) if (k.startsWith(front)) all[has ? 'add' : 'delete'](k.slice(front.length));
    return all;
  }
  /** So many without a photo are on show and keep their places, though others may have got one since. */
  private standing(list: Suggestion[], day: number): number {
    return list.filter((s) => this.hadPhoto.get(`${dayKey(day)}|${s.id}`) === false).length;
  }
  private remember(list: Suggestion[], day: number, has: boolean): void {
    for (const s of list) this.hadPhoto.set(`${dayKey(day)}|${s.id}`, has);
  }
  /** To be asked, or asked again: it has left, or it leaves soon and the answer is some minutes old or from somewhere else. */
  private isDue(key: string, now: number, here: LngLat): boolean {
    const a = this.answers.get(key),
      age = a ? Math.abs(now - a.at) : 0;
    if (!a) return true;
    if (a.isLate || !age || !a.travel) return false;
    return (
      isGone(a.travel, now) ||
      (isSoon(a.travel, now) && (age >= SOON_HOLDS || (age >= MOVED_HOLDS && distM(a.from, here) > MOVED_M)))
    );
  }
  /** Forgets what no longer holds: another place, other settings. */
  private settle(c: Circumstances, now: number): void {
    const here = rounded(c.here),
      p = this.place,
      m = p ? distM(p.at, here) : 0;
    if (!p) this.place = { at: here, since: now, isPosition: c.isPosition };
    else if (p.isPosition !== c.isPosition || (m > SAME_M && Math.abs(now - p.since) > SAME_MS) || m > ELSEWHERE_M) {
      this.place = { at: here, since: now, isPosition: c.isPosition };
      this.answers.clear();
    }
    if (!this.home || distM(this.home, here) > ELSEWHERE_M) [this.home, this.kept] = [here, new Map()];
    if (this.options !== c.options) [this.options, this.answers] = [c.options, new Map()];
    for (const map of [this.answers, this.lifts])
      for (const [k, v] of map) if (Math.abs(now - v.at) >= HOLDS) map.delete(k);
    this.isAroundMap = !c.isPosition;
  }

  /** The suggestions of a day (`isMore`: those below the cover that have a photo); each choice is on show while the next one is worked out, those that may still go as grey rows for a while. null: cancelled.
   * `isCover`: there one without a way goes, late or not. */
  private async fill(
    c: Circumstances,
    start: number,
    o: {
      asked: number;
      asks: Asks;
      io: Asking;
      leaving: number | null;
      count: number;
      without?: Set<string>;
      beside?: LngLat[];
      last?: Set<Kind>;
      pictured?: Set<string> | null;
      isPlain?: boolean;
      isMore?: boolean;
      isCover?: boolean;
      lifts?: boolean;
    },
    show: (list: Suggestion[]) => void,
  ): Promise<Suggestion[] | null> {
    const { asked, asks, io } = o,
      day = dayKey(start),
      slot = o.isPlain ? day + '|plain' : o.isMore ? day + '|more' : day,
      here = this.place!.at,
      gone = () => !!io.signal?.aborted,
      openLifts = o.lifts ? io.openLifts : undefined;
    let answered: string[] = [],
      isEnough = false,
      isPatient = true;
    const enough = new AbortController(),
      stop = () => enough.abort(),
      put = (list: Suggestion[]) => (show(list), (this.isReady = true), this.onChange());
    let whenOver: (() => void) | null = null;
    io.signal?.addEventListener('abort', stop, { once: true });
    void this.wait(this.patience, enough.signal).then(() => {
      if (!enough.signal.aborted) (isPatient = false), whenOver?.();
    });
    // (one of the weekend that has come up to the cover)
    if (o.isCover)
      for (const [k, a] of this.answers)
        if (k.startsWith(day + '|') && !this.below.some((s) => k.endsWith('|' + s.id))) a.isLate = false;
    const known = () => {
      const travel = new Map<string, Travel>();
      for (const [k, a] of this.answers)
        if (k.startsWith(day + '|') && !a.isLate && a.travel)
          travel.set(k.slice(day.length + 1), isGone(a.travel, asked) ? withoutTime(a.travel) : a.travel);
      return travel;
    };
    try {
      for (;;) {
        const q: Question = question({
          now: start,
          here,
          data: this.data,
          kinds: c.kinds,
          events: c.events,
          tags: c.tags,
          isFree: c.isFree,
          travel: known(),
          kept: this.kept.get(slot) ?? [],
          without: o.without ?? new Set(),
          beside: o.beside ?? [],
          openLifts: new Map(
            openLifts ? [...this.lifts].flatMap(([id, l]) => (l.open === null ? [] : [[id, l.open] as const])) : [],
          ),
          last: o.last ?? new Set(),
          pictured: o.pictured ?? null,
          isPlain: !!o.isPlain,
          isFar: !!o.isMore,
          own: o.isCover || o.isPlain ? null : (c.own?.(start) ?? null),
        });
        const list = inPlace(choose(q, o.count), q.kept),
          front = this.front.get(day) ?? this.front.set(day, new Set()).get(day)!;
        // (a photo over the whole screen that promises nothing is worse than another one)
        const lost = o.isCover ? [] : answered.filter((id) => front.has(id) && !list.some((s) => s.id === id));
        answered = [];
        if (lost.length) {
          for (const id of lost) ((a) => a && (a.isLate = true))(this.answers.get(`${day}|${id}`));
          continue;
        }
        this.kept.set(slot, ids(list));
        const unknown = list
          .filter((s) => this.isDue(`${day}|${s.id}`, asked, c.here))
          .slice(0, isEnough ? 0 : Math.max(0, asks.left));
        const areas =
          openLifts && asked >= clock(LIFT_HOUR, asked)
            ? list
                .filter((s) => s.kind === 'ski' && !this.lifts.has(keyOf(s)))
                .map(keyOf)
                .slice(0, Math.max(0, MOST_AREAS - this.lifts.size))
            : [];
        // (after a failure one question is enough to see whether there is a network again: the one that has failed the least)
        const failed = (s: Suggestion) => this.failures.get(s.id) ?? 0,
          some = !this.isUnanswered
            ? unknown
            : unknown.length
              ? [unknown.reduce((a, b) => (failed(b) < failed(a) ? b : a))]
              : [];
        const waits = new Set(
          isPatient
            ? [
                ...some.filter((s) => s.travel === null && s.km >= BESIDE_KM),
                ...list.filter((s) => s.kind === 'ski' && areas.includes(keyOf(s))),
              ]
                .map((s) => s.id)
                .filter((id) => !front.has(id))
            : [],
        );
        const heard = new Map<string, Suggestion>(),
          rows = () =>
            list.map(
              (s): Suggestion => ({
                ...(heard.get(s.id) ?? s),
                isAsked: isPatient && waits.has(s.id) && (!heard.has(s.id) || areas.includes(keyOf(s))),
              }),
            );
        const draw = () => {
          if (!gone()) {
            const now = rows();
            put(now);
            now.forEach((s) => s.isAsked || front.add(s.id));
          }
        };
        whenOver = null;
        draw();
        if (!unknown.length && !areas.length) return list;
        asks.left -= some.length;
        if (waits.size) whenOver = draw;
        const states = Promise.all(areas.map(async (id) => [id, await openLifts!(id).catch(() => null)] as const));
        const got = await Promise.all(
            some.map(async (s): Promise<[string, Travel | null, unknown]> => {
              try {
                const t = await io.ask(s, rounded(c.here), whenFor(s, o.leaving, asked));
                // (a quick answer does not wait for a slow one: where it stays with that, its time is there at once)
                const row =
                  t === 'none' || gone()
                    ? undefined
                    : choose({ ...q, travel: new Map(q.travel).set(s.id, t) }, o.count).find((x) => x.id === s.id);
                if (row) heard.set(s.id, row), draw();
                return [s.id, t, null];
              } catch (e) {
                return [s.id, null, e ?? new Error()];
              }
            }),
          ),
          found = await states;
        whenOver = null;
        if (gone()) return null;
        answered = got.map(([id]) => id);
        for (const [id, open] of found) this.lifts.set(id, { open, at: asked });
        // (those that fail each time say nothing about the network: the next list tries another one, twice at most)
        const isUsual =
          asks.spared < 2 &&
          ((some.length === 1 && some[0].id === this.failedLast) || some.every((s) => failed(s) >= 2));
        let hasFailed = false,
          isDown = some.length > 0;
        for (const [id, travel, error] of got) {
          // (the engine does not take this question: not again for a while)
          if (!error || io.isRefused?.(error)) {
            if (!error) this.failures.delete(id);
            this.answers.set(`${day}|${id}`, { travel, at: asked, from: c.here, isLate: false });
            isDown = false;
          } else {
            [hasFailed, this.failedLast] = [true, id];
            this.failures.set(id, (this.failures.get(id) ?? 0) + 1);
          }
        }
        if (some.length) this.isUnanswered = hasFailed;
        // (not one of them: the other days are not asked about either)
        if (isDown && isUsual) asks.spared++;
        else if (isDown) [asks.left, asks.isClosed] = [0, true];
        if (hasFailed && !areas.length) {
          isPatient = false;
          draw();
          return list;
        }
        if (hasFailed) isEnough = true;
      }
    } finally {
      stop();
      io.signal?.removeEventListener('abort', stop);
    }
  }
}
