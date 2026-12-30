// Which places get a card on the page Now, in what order, and the pinned ones (NowTargets.swift, NowPins.swift). All of it is worked out on the device from what is kept there.
import { rulesNow } from '../rules.ts';
import { SEARCH_HISTORY, cleanPlace, round, score, type HistoryEntry, type HistoryPlace } from '../search-history.ts';
import { SAVED_PLACES, type SavedPlace } from '../saved-places.ts';
import { storedList } from '../store.ts';
export type NowKind = 'home' | 'work' | 'route';
/** What it was made of: what "Remove" takes away. `pin`: nothing else but the pin, it is no usual place (any more). */
export type NowSource = { of: 'place' | 'history'; id: string } | { of: 'pin' };
export interface NowTarget {
  id: string;
  kind: NowKind;
  source: NowSource;
  to: HistoryPlace;
  pinned: boolean;
}
export interface NowPin {
  kind: NowKind;
  p?: HistoryPlace;
}
type Point = Pick<HistoryPlace, 'll' | 'kanteId'>;
const end = (p: Point) => ({ at: [p.ll[1], p.ll[0]], id: p.kanteId });
export const isSame = (a: HistoryPlace, b: HistoryPlace) =>
  rulesNow()?.<boolean>('now', { same: { a: end(a), b: end(b) } }) ?? false;
export const target = (kind: NowKind, source: NowSource, to: HistoryPlace, pinned = false): NowTarget => ({
  id: kind === 'route' ? `route:${to.kanteId ?? `${to.ll[1].toFixed(4)},${to.ll[0].toFixed(4)}`}` : kind,
  kind,
  source,
  to,
  pinned,
});

interface Card {
  index: number | null;
  pin: number | null;
  back: boolean;
  pinned: boolean;
}

/** The local rule returns indices into these snapshots. Names and the originals for Undo stay here. */
export function targets({
  pins = [],
  saved,
  journeys = [],
  history = [],
  here,
  hour,
  now,
  hourOf,
}: {
  pins?: readonly NowPin[];
  saved: readonly SavedPlace[];
  journeys?: readonly Point[];
  history?: readonly HistoryEntry[];
  here: LngLat | null;
  hour: number;
  now: number;
  hourOf: (ms: number) => number;
}): NowTarget[] {
  const sources: { kind: NowKind; source: NowSource; to: HistoryPlace; from?: HistoryPlace }[] = [],
    places: object[] = [];
  for (const { role, p, id } of saved) {
    if (role === 'fav') continue;
    sources.push({ kind: role, source: { of: 'place', id }, to: p });
    places.push({ role, ...end(p) });
  }
  for (const e of history) {
    if (e.k === 'c') continue;
    const to = e.k === 'j' ? e.to : e.p,
      from = e.k === 'j' ? e.from : undefined;
    sources.push({ kind: 'route', source: { of: 'history', id: e.id }, to, from });
    places.push({
      role: 'recent',
      ...end(to),
      from: from && end(from),
      t: e.t,
      score: score(e, now),
      hour: hourOf(e.t),
    });
  }
  const query = {
    places,
    pins: pins.map(({ kind, p }) => ({ kind, p: p && end(p) })),
    journeys: journeys.map(end),
    here: here && [here[1], here[0]],
    hour,
  };
  const cards = rulesNow()?.<Card[]>('now', { targets: query }) ?? [];
  return cards.map(({ index, pin, back, pinned }) => {
    if (pin != null)
      return target('route', index == null ? { of: 'pin' } : sources[index].source, pins[pin].p!, pinned);
    const { kind, source, to, from } = sources[index!];
    return target(kind, source, kind === 'route' ? round(back ? from! : to) : to, pinned);
  });
}
export function keepingOrder(old: readonly NowTarget[], now: readonly NowTarget[]): NowTarget[] {
  const order = { old: old.map((o) => o.id), cards: now.map(({ id, pinned }) => ({ id, pinned })) };
  return rulesNow()?.<number[]>('now', { order }).map((i) => now[i]) ?? [...now];
}

// The pinned cards, the last one pinned first. You put them there, so neither the history's order nor clearing it changes them.
/** Whether it is this card's. (A pinned place that has become your Home since is Home's.) */
export const isOf = (pin: NowPin, t: NowTarget) => (pin.p ? isSame(pin.p, t.to) : pin.kind === t.kind);
const samePin = (a: NowPin, b: NowPin) => (a.p && b.p ? isSame(a.p, b.p) : !a.p && !b.p && a.kind === b.kind);
function cleanPin(v: unknown): NowPin | null {
  const o = v as NowPin | null;
  if (o?.kind === 'home' || o?.kind === 'work') return { kind: o.kind };
  const p = o?.kind === 'route' ? cleanPlace(o.p, true) : null;
  return p && { kind: 'route', p };
}
export const PINS_KEY = storedList('now-pins-v1', cleanPin);
export const pinList = () =>
  PINS_KEY.get().reduce<NowPin[]>((all, p) => (all.some((q) => samePin(p, q)) ? all : [...all, p]), []);
/** What was taken away, each with its place: for "Undo". */
export type GonePins = { at: number; pin: NowPin }[];
export const NOW_PINS = {
  add(t: NowTarget) {
    const pin = cleanPin({ kind: t.kind, p: t.kind === 'route' ? t.to : undefined });
    if (pin) PINS_KEY.set([pin, ...pinList().filter((p) => !isOf(p, t))]);
  },
  remove(t: NowTarget): GonePins {
    const list = pinList(),
      gone = list.flatMap((pin, at) => (isOf(pin, t) ? { at, pin } : []));
    if (gone.length) PINS_KEY.set(list.filter((p) => !isOf(p, t)));
    return gone;
  },
  restore(gone: GonePins) {
    const list = pinList();
    for (const { at, pin } of gone)
      if (!list.some((p) => samePin(pin, p))) list.splice(Math.min(at, list.length), 0, pin);
    PINS_KEY.set(list);
  },
};

/** Takes away what a card was made of. Gives the way back: false where it cannot be put back (another Home has its place). */
export function takeAway(t: NowTarget): () => boolean {
  const { source } = t;
  if (source.of === 'pin') return () => true; // (what the history may have of it, perhaps switched off, had no part in this card)
  if (source.of === 'history') return SEARCH_HISTORY.forget(t.to);
  const was = SAVED_PLACES.list().find((e) => e.id === source.id);
  SAVED_PLACES.remove(source.id);
  return () => !was || SAVED_PLACES.restore(was);
}
