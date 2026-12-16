// The two questions of the introduction (how fast you walk, anything to plan around), asked after your first journey
// search instead of before the map: a small card above the journeys (app/first-answers-card.ts). This is what is kept
// of it and when it is due; it touches no page, so Node runs it as it is (tools/test_first_answers.mts).
//
// The answers themselves go into the settings as before (walkKmh, autoSpeed, wheelchair, stepFree, fewerStairs,
// noEscalators, lowVision: settings.ts). Only whether the card is still to be shown is kept here, under
// `first-answers`: written `pending` when the introduction is finished for the first time (not when it is shown again
// from Settings: what was answered or skipped stays so), so a device that used the app before this version, which answered them in the introduction, is never asked.
import { jsonKey } from './store.ts';

/** pending: to be asked; done: answered; skipped: not wanted (the settings have them all the same). */
export type AskedState = 'pending' | 'done' | 'skipped';
export interface Asked { v: 1; state: AskedState; /** Visits that showed the card without an answer. */ shown: number }
/** A card nobody answers is shown on this many visits, then left alone. */
export const MAX_VISITS = 3;

/** `first-answers` in localStorage. Settings › Reset all settings leaves it: the settings are reset, the card is not asked again. */
export const ASKED_KEY = jsonKey<Asked | null>('first-answers', {
  clean(raw) {
    const r = raw as Partial<Asked> | null;
    if (!r || r.v !== 1 || (r.state !== 'pending' && r.state !== 'done' && r.state !== 'skipped')) return undefined;
    return { v: 1, state: r.state, shown: typeof r.shown === 'number' && r.shown > 0 ? Math.floor(r.shown) : 0 };
  },
  default: () => null,
  empty: (v) => !v,
});

/** The card is to be shown: asked for by the introduction, not answered or skipped, not shown without answer on too many visits. */
export const due = (a: Asked | null): boolean => !!a && a.state === 'pending' && a.shown < MAX_VISITS;

/** The introduction is finished: the questions are still to come. */
export const afterIntroduction = (): Asked => ({ v: 1, state: 'pending', shown: 0 });
/** The card was shown on this visit (once a visit, however often the list is drawn). */
export const shownOnVisit = (a: Asked): Asked => ({ ...a, shown: a.shown + 1 });
/** Answered, or skipped. */
export const closed = (a: Asked, how: 'done' | 'skipped'): Asked => ({ ...a, state: how });

/** The journeys' list is being drawn: whether the card goes in it, and what is kept for it. `counted`: this visit has
 *  counted its showing already, so the card stays until it is answered, also when that showing was its last
 *  (shown: MAX_VISITS) and the list is drawn again meanwhile. */
export function onList(a: Asked | null, counted: boolean): { show: boolean; keep: Asked | null } {
  if (counted) return { show: !!a && a.state === 'pending', keep: null };
  if (!due(a)) return { show: false, keep: null };
  return { show: true, keep: shownOnVisit(a!) };
}
