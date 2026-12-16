// Suggested add-ons: the app starts without them (a new device has none: src/first-visit-rule.ts), and where one fits
// what you are doing it is offered once, as a small card ("You're at Zürich HB: want the 3D station?"). This part is
// the rules and what is kept; it touches no page (the card and where each context is seen are suggest-ui.ts), so Node
// runs it as it is (tools/test_suggest.mts).
//
// The rules: at most one suggestion a visit; never while the introduction is open or at a critical moment of a trip
// being followed; an add-on that is already installed is never offered. "Not now" leaves that add-on alone for two
// weeks; "Never" stops it for good; the ✕ is Not now the first time and Never the second (a card left unanswered is a
// ✕). A card taken away because its moment is over (the board closed, the journey ended, the trip reached a critical
// moment, Settings opened) is not the user's answer: nothing is kept of it, and one taken before it was on show leaves
// the visit's one suggestion unused. "Get" is the add-on host's own (installs it and switches it on). What is kept goes
// through store.ts.
import { jsonKey } from '../store.ts';
import { swissParts } from '../swiss-time.ts';

/** The add-ons that are suggested, by their catalog id. */
export type SuggestId = 'station-3d' | 'ski' | 'mtb' | 'hiking' | 'fares' | 'ar' | 'events';
export const SUGGESTABLE: readonly SuggestId[] = ['station-3d', 'ski', 'mtb', 'hiking', 'fares', 'ar', 'events'];

/** "Not now": the add-on is left alone for this long. */
export const SNOOZE_MS = 14 * 24 * 3600_000;
/** The ✕ pressed (or the card left unanswered) this often is "Never". */
export const DISMISSALS_FOR_NEVER = 2;
/** Journeys planned before the fare optimizer is offered. */
export const JOURNEYS_FOR_FARES = 4;

/** What is kept of one add-on's suggestions. */
export interface Note {
  /** Not before this time (ms): "Not now", or a first ✕. */
  until?: number;
  /** "Never": stopped for good. */
  never?: true;
  /** ✕ pressed (or ignored) so far. */
  x?: number;
}
export interface Kept {
  v: 1;
  notes: Partial<Record<SuggestId, Note>>;
  /** Journeys planned on this device, to the fare optimizer's N. */
  planned: number;
}
const isId = (k: string): k is SuggestId => (SUGGESTABLE as readonly string[]).includes(k);
/** `suggestions` in localStorage: { v: 1, notes: { <id>: { until?, never?, x? } }, planned }. Reset all settings
 *  leaves it (a choice of "Never" is not a setting to lose by accident). */
export const SUGGESTIONS_KEY = jsonKey<Kept>('suggestions', {
  clean(raw) {
    const r = raw as Partial<Kept> | null;
    if (!r || r.v !== 1 || !r.notes || typeof r.notes !== 'object') return undefined;
    const notes: Kept['notes'] = {};
    for (const [k, n] of Object.entries(r.notes as Record<string, Partial<Note>>)) {
      if (!isId(k) || !n || typeof n !== 'object') continue;
      const note: Note = {};
      if (typeof n.until === 'number' && Number.isFinite(n.until)) note.until = n.until;
      if (n.never === true) note.never = true;
      if (typeof n.x === 'number' && n.x > 0) note.x = Math.floor(n.x);
      notes[k] = note;
    }
    return { v: 1, notes, planned: typeof r.planned === 'number' && r.planned > 0 ? Math.floor(r.planned) : 0 };
  },
  default: () => ({ v: 1, notes: {}, planned: 0 }),
});

/** Whether the suggestion for `id` may be shown at `now` by what is kept: not "never", not snoozed. */
export function allowed(kept: Kept, id: SuggestId, now: number): boolean {
  const n = kept.notes[id];
  return !n || (!n.never && !(n.until !== undefined && n.until > now));
}

/** After "Not now": the add-on is left alone for two weeks. */
export function notNow(kept: Kept, id: SuggestId, now: number): Kept {
  return { ...kept, notes: { ...kept.notes, [id]: { ...kept.notes[id], until: now + SNOOZE_MS } } };
}
/** After "Never": for good. */
export function never(kept: Kept, id: SuggestId): Kept {
  return { ...kept, notes: { ...kept.notes, [id]: { ...kept.notes[id], never: true } } };
}
/** After the ✕ (or a card left unanswered): Not now, and the second time Never. */
export function dismissed(kept: Kept, id: SuggestId, now: number): Kept {
  const x = (kept.notes[id]?.x || 0) + 1;
  const next = notNow(kept, id, now);
  next.notes[id] = { ...next.notes[id], x };
  return x >= DISMISSALS_FOR_NEVER ? never(next, id) : next;
}

// ---- Where each suggestion comes from: the contexts, as plain rules ----

/** An area of the ski or bike add-on's data (`ski/areas.json`, `mtb/areas.json`): its bounds [w, s, e, n]. */
export interface Area { id: string; n: string; b: [number, number, number, number] }
/** The zoom from which the map "is in" an area: close enough to be looking at its slopes or trails. */
export const AREA_ZOOM = 13;
/** Ski season, December to April, by the Swiss date: the ski add-on is offered then, the bike add-on in the rest
 *  (as the two add-ons' own rows keep to it: journey-rows.ts). */
export const skiMonth = (ms: number) => { const m = swissParts(ms).month; return m === 12 || m <= 4; };
/** Which of the two the map centred at `at` (zoom `zoom`) is in an area of, in season: 'ski' in a ski area from
 *  December to April, 'mtb' in a bike area from May to November; null otherwise (too far out, outside the areas). */
export function areaContext(at: [number, number], zoom: number, now: number, ski: readonly Area[], mtb: readonly Area[]): 'ski' | 'mtb' | null {
  if (zoom < AREA_ZOOM) return null;
  const inside = (areas: readonly Area[]) => areas.some((a) => at[0] >= a.b[0] && at[0] <= a.b[2] && at[1] >= a.b[1] && at[1] <= a.b[3]);
  if (skiMonth(now)) return inside(ski) ? 'ski' : null;
  return inside(mtb) ? 'mtb' : null;
}

/** A search for a hike: its words in the four languages the app has (a trail, a hike, a walk in the mountains). */
const HIKE_WORDS = /\b(hike|hikes|hiking|hikers?|trails?|trek|trekking|wander\w*|bergwander\w*|h[oö]henweg\w*|rando\w*|sentier\w*|escursion\w*|sentiero|sentieri)\b/i;
export const isHikeTerm = (query: string): boolean => query.trim().length >= 4 && HIKE_WORDS.test(query);

/** The fare optimizer is offered after this many journeys planned. */
export const faresReady = (planned: number): boolean => planned >= JOURNEYS_FOR_FARES;

/** What the page tells of a trip being followed: nothing when it is not. */
export interface Following {
  /** The step now: a ride (on board, or about to be), or a walk or a change on foot. */
  on: 'ride' | 'foot';
  /** On foot, ms until the next ride leaves (null: no more rides). */
  toDeparture: number | null;
}
/** Boarding and getting off are the moments a card must not be there. Following a trip, only a stretch on foot with
 *  more than this to spare before the next ride (or none left) is quiet enough. */
export const QUIET_BEFORE_DEPARTURE_MS = 6 * 60_000;
/** Whether a trip being followed is at a critical moment (a ride on board, or one about to leave). */
export function critical(f: Following | null): boolean {
  if (!f) return false;
  if (f.on === 'ride') return true;
  return f.toDeparture !== null && f.toDeparture < QUIET_BEFORE_DEPARTURE_MS;
}

// ---- The suggester: the rules above, joined to a card ----

/** What a card says (English; the page translates it, i18n). */
export interface Offer { id: SuggestId; title: string; text: string }
export const OFFERS: Record<SuggestId, Offer> = {
  'station-3d': { id: 'station-3d', title: '3D stations', text: 'This station has a 3D model. Want to see the way between platforms?' },
  ski: { id: 'ski', title: 'Ski areas', text: 'You are in a ski area. Want its runs and lifts on the map?' },
  mtb: { id: 'mtb', title: 'Mountain biking', text: 'You are in a bike area. Want its trails on the map?' },
  hiking: { id: 'hiking', title: 'Hiking', text: 'Looking for a hike? The Hiking add-on finds Swiss routes and the way to their start.' },
  fares: { id: 'fares', title: 'Fare optimizer', text: 'You plan journeys often. Want to see if a pass or Half Fare would save you money?' },
  ar: { id: 'ar', title: 'AR camera', text: 'Point your camera at the stop to find your platform and vehicle.' },
  events: { id: 'events', title: 'Community events', text: 'New here? Want to see events and language courses near you?' },
};

/** What the user did with a card: 'ignored' is a card left alone until it went (a ✕). */
export type Answer = 'get' | 'not-now' | 'never' | 'x' | 'ignored';

export interface SuggesterDeps {
  now: () => number;
  /** Whether the add-on is installed (on or off) or cannot run here (the host says so: unsupported). */
  unavailable: (id: SuggestId) => boolean;
  /** No card for `id` now: the introduction is open, a trip is at a critical moment (for all but the AR camera: a
   *  trip is followed at all). Asked before a card is shown and again while it is (recheck()). */
  quiet: (id: SuggestId) => boolean;
  /** Shows the card; `done` is called once with what the user answered. Returns a function that takes it away (its
   *  moment is over) and tells whether it had been on show. */
  show: (offer: Offer, done: (answer: Answer) => void) => () => boolean;
  /** "Get": installs and switches the add-on on. */
  get: (id: SuggestId) => Promise<void>;
}

export function createSuggester(deps: SuggesterDeps) {
  let shownThisVisit = false;
  /** The card on show: its add-on, and what takes it away. */
  let card: { id: SuggestId; withdraw: () => void } | null = null;
  const keep = (next: Kept) => { SUGGESTIONS_KEY.set(next); };
  const can = (id: SuggestId): boolean => !shownThisVisit && !card && !deps.unavailable(id) && !deps.quiet(id) && allowed(SUGGESTIONS_KEY.get(), id, deps.now());
  const withdraw = () => { card?.withdraw(); };
  return {
    /** Whether `id` could be offered now (so a context that costs something to look at, like the ski areas' list,
     *  is not looked at when it could not). */
    can,
    /** Offers `id` now, if the rules allow it: true when its card was shown. */
    offer(id: SuggestId): boolean {
      if (!can(id)) return false;
      shownThisVisit = true;
      let settled = false;
      const settle = (answer: Answer | 'withdrawn') => {
        if (settled) return false;
        settled = true;
        card = null;
        const kept = SUGGESTIONS_KEY.get(), now = deps.now();
        if (answer === 'withdrawn') { /* not the user's answer: nothing is kept */ }
        else if (answer === 'get') void deps.get(id).catch(() => {});
        else if (answer === 'not-now') keep(notNow(kept, id, now));
        else if (answer === 'never') keep(never(kept, id));
        else keep(dismissed(kept, id, now)); // ✕, or left unanswered
        return true;
      };
      const hideCard = deps.show(OFFERS[id], settle);
      card = {
        id,
        withdraw: () => {
          if (!settle('withdrawn')) return;
          if (!hideCard()) shownThisVisit = false; // (never on show: the visit's suggestion is still to come)
        },
      };
      return true;
    },
    /** The card's moment is over (the board closed, the journey ended, Settings opened): it goes, and nothing is kept. */
    withdraw,
    /** The card on show is asked about again (the trip moved on, the introduction opened): gone if it is quiet now. */
    recheck() { if (card && deps.quiet(card.id)) withdraw(); },
    /** The add-on of the card on show (null: none is). */
    get current(): SuggestId | null { return card?.id ?? null; },
    /** A journey was planned: counts to the fare optimizer's N; returns how many so far. Nothing more is written once
     *  N is reached or the fare optimizer is installed. */
    planned(): number {
      const kept = SUGGESTIONS_KEY.get();
      if (faresReady(kept.planned) || deps.unavailable('fares')) return kept.planned;
      const next = { ...kept, planned: kept.planned + 1 };
      keep(next);
      return next.planned;
    },
    /** Whether a card was shown already this visit. */
    get shown() { return shownThisVisit; },
  };
}
