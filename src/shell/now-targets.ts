// Which places get a card on the page Now, in what order, and the pinned ones (NowTargets.swift, NowPins.swift). All of it is worked out on the device from what is kept there.
import { distM } from '../geo.ts';
import { ORIGINS, SEARCH_HISTORY, cleanPlace, round, samePlace, score, type HistoryEntry, type HistoryPlace } from '../search-history.ts';
import { SAVED_JOURNEYS, SAVED_PLACES, type SavedJourney, type SavedPlace } from '../saved-places.ts';
import { storedList } from '../store.ts';
export type NowKind = 'home' | 'work' | 'route';
/** What it was made of: what "Remove" takes away. `pin`: nothing else but the pin, it is no usual place (any more). */
export type NowSource = { of: 'place' | 'journey' | 'history'; id: string } | { of: 'pin' };
export interface NowTarget { id: string; kind: NowKind; source: NowSource; to: HistoryPlace; pinned: boolean }
/** A journey you saved: its two ends. */
export interface NowRoute { id: string; from: HistoryPlace | null; to: HistoryPlace }
export interface NowPin { kind: NowKind; p?: HistoryPlace }
const MOST = 4, HERE_M = 250, SAME_M = 150, HOURS_AROUND = 2, USUAL_MIN = 1.5, PIN_ORIGINS = [...ORIGINS, 'pin'];
/** One place, perhaps under two names. */
export const isSame = (a: HistoryPlace, b: HistoryPlace) => samePlace(a, b) || distM(a.ll, b.ll) < SAME_M;
export const target = (kind: NowKind, source: NowSource, to: HistoryPlace, pinned = false): NowTarget =>
  ({ id: kind === 'route' ? `route:${to.kanteId ?? `${to.ll[1].toFixed(4)},${to.ll[0].toFixed(4)}`}` : kind, kind, source, to, pinned });
const isAround = (a: number, b: number) => ((d) => Math.min(d, 24 - d) <= HOURS_AROUND)(Math.abs(a - b) % 24);

/** `pins` come first, whatever the time of day; `here`: null while nobody knows; `hour`: of the day in Switzerland, `hourOf` that of a time (ms). */
export function targets({ pins = [], saved, journeys = [], history = [], here, hour, now, hourOf }: {
  pins?: readonly NowPin[]; saved: readonly SavedPlace[]; journeys?: readonly NowRoute[]; history?: readonly HistoryEntry[]; here: LngLat | null; hour: number; now: number; hourOf: (ms: number) => number;
}): NowTarget[] {
  const isHere = (p: HistoryPlace) => !!here && distM(here, p.ll) < HERE_M, out: NowTarget[] = [];
  const add = (t: NowTarget) => void (!isHere(t.to) && !out.some((o) => isSame(o.to, t.to)) && out.push(t));
  // To work in the morning, home for the rest of the day
  for (const role of hour < 12 && hour >= 3 ? ['work', 'home'] as const : ['home', 'work'] as const) {
    const s = saved.find((e) => e.role === role);
    if (s) add(target(role, { of: 'place', id: s.id }, s.p));
  }
  // (a place that is Home or Work already is not a route as well, also while you are there)
  const own = saved.filter((e) => e.role !== 'fav').map((e) => e.p);
  const addRoute = (source: NowSource, from: HistoryPlace | null, to: HistoryPlace) => {
    const end = isHere(to) ? from && round(from) : round(to); // (at its end already: the way back)
    if (end && !own.some((o) => isSame(o, end))) add(target('route', source, end));
  };
  for (const j of journeys) addRoute({ of: 'journey', id: j.id }, j.from, j.to);
  const rank = (e: HistoryEntry) => [isAround(hourOf(e.t), hour) ? 1 : 0, score(e, now), e.t];
  for (const { e } of history.filter((e) => score(e, now) >= USUAL_MIN).map((e) => ({ e, r: rank(e) })).sort((a, b) => b.r[0] - a.r[0] || b.r[1] - a.r[1] || b.r[2] - a.r[2])) {
    if (e.k === 'j') addRoute({ of: 'history', id: e.id }, e.from, e.to);
    else if (e.k === 'p') addRoute({ of: 'history', id: e.id }, null, e.p);
  }
  const top: NowTarget[] = [];
  for (const pin of pins) {
    let card = out.find((t) => isOf(pin, t));
    if (pin.p && (card?.kind ?? 'route') === 'route') {
      // (it stays the place that was pinned, under its name; Home or Work by now, it has no card where you are)
      if (isHere(pin.p) || own.some((o) => isSame(o, pin.p!))) continue;
      card = target('route', card?.source ?? { of: 'pin' }, pin.p);
    }
    if (card && !top.some((t) => isSame(t.to, card.to))) top.push({ ...card, pinned: true });
  }
  return [...top, ...out.filter((o) => !top.some((t) => isSame(t.to, o.to))).slice(0, Math.max(0, MOST - top.length))];
}
/** While the page is looked at the cards keep their places: the pinned ones, then those still there, as they stood, then the new ones. */
export function keepingOrder(old: readonly NowTarget[], now: readonly NowTarget[]): NowTarget[] {
  const rest = now.filter((t) => !t.pinned);
  return [...now.filter((t) => t.pinned), ...old.flatMap((o) => rest.find((t) => t.id === o.id) ?? []), ...rest.filter((t) => !old.some((o) => o.id === t.id))];
}

// The pinned cards, the last one pinned first. You put them there, so neither the history's order nor clearing it changes them.
/** Whether it is this card's. (A pinned place that has become your Home since is Home's.) */
export const isOf = (pin: NowPin, t: NowTarget) => (pin.p ? isSame(pin.p, t.to) : pin.kind === t.kind);
const samePin = (a: NowPin, b: NowPin) => (a.p && b.p ? isSame(a.p, b.p) : !a.p && !b.p && a.kind === b.kind);
function cleanPin(v: unknown): NowPin | null {
  const o = v as NowPin | null;
  if (o?.kind === 'home' || o?.kind === 'work') return { kind: o.kind };
  const p = o?.kind === 'route' ? cleanPlace(o.p, PIN_ORIGINS) : null;
  return p && { kind: 'route', p };
}
export const PINS_KEY = storedList('now-pins-v1', cleanPin);
export const pinList = () => PINS_KEY.get().reduce<NowPin[]>((all, p) => (all.some((q) => samePin(p, q)) ? all : [...all, p]), []);
/** What was taken away, each with its place: for "Undo". */
export type GonePins = { at: number; pin: NowPin }[];
export const NOW_PINS = {
  add(t: NowTarget) {
    const pin = cleanPin({ kind: t.kind, p: t.kind === 'route' ? round(t.to) : undefined });
    if (pin) PINS_KEY.set([pin, ...pinList().filter((p) => !isOf(p, t))]);
  },
  remove(t: NowTarget): GonePins {
    const list = pinList(), gone = list.flatMap((pin, at) => (isOf(pin, t) ? { at, pin } : []));
    if (gone.length) PINS_KEY.set(list.filter((p) => !isOf(p, t)));
    return gone;
  },
  restore(gone: GonePins) {
    const list = pinList();
    for (const { at, pin } of gone) if (!list.some((p) => samePin(pin, p))) list.splice(Math.min(at, list.length), 0, pin);
    PINS_KEY.set(list);
  },
};

/** A saved journey's ends. (Its start can be "Your location" then: there is no way back to it.) */
export function routeOf(s: SavedJourney): NowRoute | null {
  const place = (d: SavedJourney['j']['to']): HistoryPlace | null => (d.title === 'Your location' || d.title === 'Map centre' ? null
    : cleanPlace({ title: d.title, sub: d.subtitle ?? '', kind: 'other', origin: d.origin && PIN_ORIGINS.includes(d.origin) ? d.origin : 'place', ll: d.lngLat, kanteId: d.kanteId }, PIN_ORIGINS));
  const to = place(s.j.to);
  return to && { id: s.id, from: place(s.j.from), to };
}

/** Takes away what a card was made of. Gives the way back: false where it cannot be put back (another Home has its place). */
export function takeAway(t: NowTarget, nowMs: number): () => boolean {
  const takePlace = () => {
    const gone = SEARCH_HISTORY.list().filter((e) => (e.k === 'p' && samePlace(e.p, t.to)) || (e.k === 'j' && (samePlace(e.from, t.to) || samePlace(e.to, t.to))));
    if (gone.length) SEARCH_HISTORY.KEY.set(SEARCH_HISTORY.list().filter((e) => !gone.some((g) => g.id === e.id)));
    return () => !gone.length || SEARCH_HISTORY.KEY.set([...SEARCH_HISTORY.list().filter((e) => !gone.some((g) => g.id === e.id)), ...gone].sort((a, b) => b.t - a.t));
  };
  const { source } = t;
  if (source.of === 'pin') return () => true; // (what the history may have of it, perhaps switched off, had no part in this card)
  if (source.of === 'history') return takePlace();
  if (source.of === 'journey') {
    const was = SAVED_JOURNEYS.list(nowMs).find((e) => e.id === source.id), back = takePlace(); // (out of the history too, else the card would be back at once, from there)
    SAVED_JOURNEYS.remove(source.id, nowMs);
    return () => [back(), !was || SAVED_JOURNEYS.KEY.set([...SAVED_JOURNEYS.list(nowMs).filter((e) => e.id !== was.id), was])].every(Boolean);
  }
  const was = SAVED_PLACES.list().find((e) => e.id === source.id);
  SAVED_PLACES.remove(source.id);
  return () => {
    const now = SAVED_PLACES.list().filter((e) => e.id !== was?.id), other = now.find((e) => e.role === was?.role);
    // (saved again meanwhile as what it was: it is back already)
    return !was || (other ? samePlace(other.p, was.p) : SAVED_PLACES.KEY.set([...now.filter((e) => !samePlace(e.p, was.p)), was]));
  };
}
