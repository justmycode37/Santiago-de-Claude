// The introduction's two questions as a small card above the journeys (docs/onboarding.md): after your first journey
// search, how fast you walk (one tap) and then anything to plan around (taps, then Done). "Skip" leaves both. Every
// answer goes straight into the settings, as in the introduction before; what is kept of whether to ask is
// first-answers.ts. The list is drawn again every few seconds (in German, French and Italian every time, as the page on
// show is translated and the one just built is not), so the card is built from where it is (the step), not from what
// it showed, and what had the focus in it has it again after each drawing (answersFocus / restoreAnswersFocus).
import { announce, focusOn } from '../announce.ts';
import { ASKED_KEY, closed, onList } from '../first-answers.ts';
import { SETTINGS, type Settings } from '../settings.ts';
import { h, kBtn } from './sheet.ts';
import { journey } from './state.ts';
import { planChanged } from './journey-copy.ts';
import { startJourney } from './pill.ts';

type Need = 'wheelchair' | 'stepFree' | 'fewerStairs' | 'noEscalators' | 'lowVision';
/** The access needs as the introduction asked them (the settings page's own switches, same keys). */
const NEEDS: { key: Need; title: string }[] = [
  { key: 'wheelchair', title: 'I use a wheelchair' },
  { key: 'stepFree', title: 'I can’t take stairs or escalators' },
  { key: 'fewerStairs', title: 'Stairs are hard for me' },
  { key: 'noEscalators', title: 'I avoid escalators' },
  { key: 'lowVision', title: 'I’m blind or have low vision' },
];
// A stricter need includes the milder ones (settings.ts effective()): they show as on and cannot be switched off here
const impliedBy: Partial<Record<Need, (p: Settings) => boolean>> = {
  stepFree: (p) => p.wheelchair,
  fewerStairs: (p) => p.stepFree,
  noEscalators: (p) => p.stepFree,
};
/** What the answers change of a journey: when they differ as the card closes, the journey on show is planned again. */
const routing = (p: Settings) => JSON.stringify([p.walkKmh, p.wheelchair, p.stepFree, p.fewerStairs, p.noEscalators]);

let step: 'speed' | 'access' = 'speed';
let counted = false;          // this visit has counted its showing
let closedNow = false;        // answered or skipped on this visit (also when what is kept could not be written)
let before: string | null = null; // the routing settings as the card was first shown on this visit

/** Each part of the card that can have the focus is marked (data-fa), so it is found again in a card drawn anew. */
const mark = <E extends HTMLElement>(el: E, key: string): E => { el.dataset.fa = key; return el; };
/** The part of the card that has the focus now (null: none has). */
export function answersFocus(): string | null {
  const a = document.activeElement as HTMLElement | null;
  return a?.closest('.fa-card') ? a.closest<HTMLElement>('[data-fa]')?.dataset.fa ?? null : null;
}
/** The focus back on that part of the card as it is on the page now (it was drawn again, or went to another step). */
export function restoreAnswersFocus(key: string | null): void {
  if (key) document.querySelector<HTMLElement>(`.fa-card [data-fa="${key}"]`)?.focus({ preventScroll: true });
}

function fill(box: HTMLElement) {
  const p = SETTINGS.prefs();
  const leave = (how: 'done' | 'skipped') => {
    closedNow = true;
    step = 'speed';
    const a = ASKED_KEY.get();
    if (a) ASKED_KEY.set(closed(a, how));
    // the pressed button goes with the card: the focus goes on to the first journey (or the sheet's heading)
    const had = box.contains(document.activeElement);
    const list = box.parentElement;
    box.remove();
    if (had) focusOn(list?.querySelector<HTMLElement>('.jrow') ?? document.querySelector<HTMLElement>('#journey .sheet-title :is(h1, h2, [role="tab"][aria-selected="true"])'));
    announce(how === 'done' ? 'Saved. Change it anytime in Settings.' : 'Skipped. You can set this in Settings.');
    // the journey on show was planned with the settings before the answers (a wheelchair user would see stairs):
    // planned again, as Settings does when it closes (menu.ts)
    const changed = before !== null && routing(SETTINGS.prefs()) !== before;
    before = null;
    if (changed && journey.dest) { planChanged(); startJourney(journey.dest, true); }
  };
  const skip = mark(kBtn('fa-skip', null, () => leave('skipped'), 'Skip'), 'skip');
  if (step === 'speed') {
    const presets = SETTINGS.speedPresets;
    let best = 0;
    presets.forEach((s, i) => { if (Math.abs(s.kmh - p.walkKmh) < Math.abs(presets[best].kmh - p.walkKmh)) best = i; });
    const title = mark(h('b', 'fa-q', 'How fast do you walk?'), 'q');
    title.id = 'faQ';
    title.tabIndex = -1;
    // (the step first: a change of the settings may draw the journeys' list again, with a card of its own, before this returns)
    const toAccess = () => { step = 'access'; fill(box); restoreAnswersFocus('q'); };
    const chips = presets.map((s, i) => {
      const b = mark(kBtn('fa-chip', null, () => { step = 'access'; SETTINGS.set({ walkKmh: s.kmh }); toAccess(); }, s.label), 'speed-' + i);
      b.setAttribute('aria-pressed', String(i === best));
      return b;
    });
    const group = h('div', 'fa-chips', ...chips);
    group.setAttribute('role', 'group');
    group.setAttribute('aria-labelledby', 'faQ');
    // "Adjust to how I walk" (walk-pace.ts), where the settings have it: a switch beside the speeds, not one of them
    const auto = 'autoSpeed' in p
      ? mark(kBtn('fa-chip fa-auto', null, () => { SETTINGS.set({ autoSpeed: !p.autoSpeed }); fill(box); restoreAnswersFocus('auto'); }, 'Adjust to how I walk'), 'auto')
      : null;
    auto?.setAttribute('aria-pressed', String(!!p.autoSpeed));
    box.replaceChildren(h('small', 'fa-step', 'Question 1 of 2'), title, h('small', 'fa-lead', 'Used for every walk. Not sure? Leave it on Normal.'), group,
      ...(auto ? [h('div', 'fa-chips', auto)] : []), h('div', 'fa-acts', mark(kBtn('fa-done', null, toAccess, 'Next'), 'next'), skip));
    return;
  }
  const title = mark(h('b', 'fa-q', 'Is there anything the app should plan around?'), 'q');
  title.id = 'faQ';
  title.tabIndex = -1;
  const chips = NEEDS.map((n) => {
    const implied = !!impliedBy[n.key]?.(p);
    const on = !!p[n.key];
    const b = mark(kBtn('fa-chip', null, () => { SETTINGS.set({ [n.key]: !on }); fill(box); restoreAnswersFocus('need-' + n.key); }, n.title), 'need-' + n.key);
    b.setAttribute('aria-pressed', String(on));
    if (implied) b.disabled = true;
    return b;
  });
  const done = mark(kBtn('fa-done', null, () => leave('done'), 'Done'), 'done');
  const group = h('div', 'fa-chips', ...chips);
  group.setAttribute('role', 'group');
  group.setAttribute('aria-labelledby', 'faQ');
  box.replaceChildren(h('small', 'fa-step', 'Question 2 of 2'), title, h('small', 'fa-lead', 'Switch on what applies to you. Nothing? Press Done.'), group, h('div', 'fa-acts', done, skip));
}

/** The card for the journeys' list or the journey (null: not due). Counts the visit as one that showed it. Not while
 *  a journey is followed (the "Already on board?" card keeps to that too: under way is no time for questions). */
export function answersCard(): HTMLElement | null {
  if (closedNow || document.body.classList.contains('following')) return null;
  const a = ASKED_KEY.get();
  const { show, keep } = onList(a, counted);
  if (!show) return null;
  if (keep) ASKED_KEY.set(keep);
  counted = true;
  before ??= routing(SETTINGS.prefs());
  const box = h('section', 'fa-card');
  box.setAttribute('aria-label', 'Two questions about you');
  fill(box);
  return box;
}
