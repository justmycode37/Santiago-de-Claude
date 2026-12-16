// The introduction's two questions as a small card above the journeys (docs/onboarding.md): after your first journey
// search, how fast you walk (one tap) and then anything to plan around (taps, then Done). "Skip" leaves both. Every
// answer goes straight into the settings, as in the introduction before; what is kept of whether to ask is
// first-answers.ts. The list is drawn again every few seconds, so the card is built from where it is (the step), not
// from what it showed.
import { announce } from '../announce.ts';
import { ASKED_KEY, closed, onList } from '../first-answers.ts';
import { SETTINGS, type Settings } from '../settings.ts';
import { h, kBtn } from './sheet.ts';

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

let step: 'speed' | 'access' = 'speed';
/** The focus back on a part of the card that is on the page now (it may have been drawn again meanwhile). */
const focusLive = (sel: string) => document.querySelector<HTMLElement>(`.fa-card ${sel}`)?.focus({ preventScroll: true });
let counted = false; // this visit has counted its showing

function fill(box: HTMLElement) {
  const p = SETTINGS.prefs();
  const leave = (how: 'done' | 'skipped') => {
    const a = ASKED_KEY.get();
    if (a) ASKED_KEY.set(closed(a, how));
    box.remove();
    announce(how === 'done' ? 'Saved. Change it anytime in Settings.' : 'Skipped. You can set this in Settings.');
  };
  const skip = kBtn('fa-skip', null, () => leave('skipped'), 'Skip');
  if (step === 'speed') {
    const presets = SETTINGS.speedPresets;
    let best = 0;
    presets.forEach((s, i) => { if (Math.abs(s.kmh - p.walkKmh) < Math.abs(presets[best].kmh - p.walkKmh)) best = i; });
    const title = h('b', 'fa-q', 'How fast do you walk?');
    title.id = 'faQ';
    title.tabIndex = -1;
    // (the step first: a change of the settings may draw the journeys' list again, with a card of its own, before this returns)
    const toAccess = () => { step = 'access'; fill(box); focusLive('#faQ'); };
    const chips = presets.map((s, i) => {
      const b = kBtn('fa-chip', null, () => { step = 'access'; SETTINGS.set({ walkKmh: s.kmh }); toAccess(); }, s.label);
      b.setAttribute('role', 'radio');
      b.setAttribute('aria-checked', String(i === best));
      return b;
    });
    const group = h('div', 'fa-chips', ...chips);
    group.setAttribute('role', 'radiogroup');
    group.setAttribute('aria-labelledby', 'faQ');
    // "Adjust to how I walk" (walk-pace.ts), where the settings have it: a switch beside the speeds, not one of them
    const auto = 'autoSpeed' in p
      ? kBtn('fa-chip fa-auto', null, () => { SETTINGS.set({ autoSpeed: !p.autoSpeed }); fill(box); focusLive('.fa-auto'); }, 'Adjust to how I walk')
      : null;
    auto?.setAttribute('aria-pressed', String(!!p.autoSpeed));
    box.replaceChildren(h('small', 'fa-step', 'Question 1 of 2'), title, h('small', 'fa-lead', 'Used for every walk. Not sure? Leave it on Normal.'), group,
      ...(auto ? [h('div', 'fa-chips', auto)] : []), h('div', 'fa-acts', kBtn('fa-done', null, toAccess, 'Next'), skip));
    return;
  }
  const title = h('b', 'fa-q', 'Is there anything the app should plan around?');
  title.id = 'faQ';
  title.tabIndex = -1;
  const chips = NEEDS.map((n) => {
    const implied = !!impliedBy[n.key]?.(p);
    const on = !!p[n.key];
    const b = kBtn('fa-chip', null, () => { SETTINGS.set({ [n.key]: !on }); fill(box); focusLive(`[data-need="${n.key}"]`); }, n.title);
    b.dataset.need = n.key;
    b.setAttribute('aria-pressed', String(on));
    if (implied) b.disabled = true;
    return b;
  });
  const done = kBtn('fa-done', null, () => leave('done'), 'Done');
  const group = h('div', 'fa-chips', ...chips);
  group.setAttribute('role', 'group');
  group.setAttribute('aria-labelledby', 'faQ');
  box.replaceChildren(h('small', 'fa-step', 'Question 2 of 2'), title, h('small', 'fa-lead', 'Switch on what applies to you. Nothing? Press Done.'), group, h('div', 'fa-acts', done, skip));
}

/** The card for the journeys' list or the journey (null: not due). Counts the visit as one that showed it. */
export function answersCard(): HTMLElement | null {
  const a = ASKED_KEY.get();
  const { show, keep } = onList(a, counted);
  if (!show) return null;
  if (keep) { counted = true; ASKED_KEY.set(keep); }
  const box = h('section', 'fa-card');
  box.setAttribute('aria-label', 'Two questions about you');
  fill(box);
  return box;
}
