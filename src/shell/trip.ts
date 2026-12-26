// A journey and following it in the new look (docs/look-13.md): the app's own sheet, engine and steps, with this head, foot and place on the screen.
import { jBody, journeyEl } from '../app/journey-map.ts';
import { openSaved } from '../app/journey-nav.ts';
import { fmtTime, kDur } from '../app/journey-steps.ts';
import { h, kBtn, nameSpan, placeSheet, sheetDetent } from '../app/sheet.ts';
import { openJourney as openListed, renderSheet } from '../app/sheet-content.ts';
import { journey, sheet, tracking } from '../app/state.ts';
import { journeyProgress } from '../app/tracking.ts';
import type { Journey } from '../engine-journey.ts';
import { LAYERS } from '../layers.ts';
import type { SharedJourney } from '../shared-journey.ts';
import { icon } from './icons.ts';
import { currentPage, currentSize, go, type Page } from './pages.ts';
import { drawFoot, shutMenu, startFoot, stopTrip } from './trip-foot.ts';
import { TRIP, type TripState } from './trip-seam.ts';

/** Opens a journey's page: one of the list on show, or a kept one (a saved or shared journey), which is planned again. Closing it leads back to `from`. */
export function openJourney(j: Journey | SharedJourney, from: Page = currentPage()) {
  if (from !== currentPage() && !document.body.classList.contains('plan-open')) go(from);
  'parts' in j ? openListed(j) : openSaved(j);
}
const root = document.documentElement, body = document.body.classList, UNTOUCHED = 30000, calm = matchMedia('(prefers-reduced-motion: reduce)');
let last: TripState | null = null, at = -1, touched = 0;
const open = () => !!journey.conn && !journey.list && body.contains('journey-mode'), following = () => open() && body.contains('following');
const still = () => open() && currentSize() === 'desktop';
function mark() {
  const now = following() ? 'follow' : open() ? 'open' : '';
  if (root.dataset.trip === now || (!now && !root.dataset.trip)) return;
  now ? (root.dataset.trip = now) : delete root.dataset.trip;
  if (now !== 'follow') at = -1;
  shutMenu();
}
const left = (s: TripState) => (s.end > s.now ? `${kDur(Math.max(60, Math.ceil((s.end - s.now) / 60000) * 60))} to go` : '');
function head(el: HTMLElement, s: TripState) {
  last = s;
  mark();
  el.querySelector('[data-act="replan"]')?.remove();
  const name = journey.dest?.title || 'Journey';
  if (s.following) {
    const back = kBtn('round-btn trip-leave', 'Back to the journey', stopTrip, icon('back', 22));
    back.dataset.act = 'leave';
    el.prepend(h('div', 'trip-top', back, h('div', 'trip-left', left(s) ? h('b', null, left(s)) : null, h('span', null, `${fmtTime(s.end)} · `, nameSpan(name)))));
    el.classList.toggle('trouble', s.trouble);
    const step = journeyProgress()?.i ?? 0;
    if (step !== at) {
      at = step;
      requestAnimationFrame(() => (paint(), toNow()));
    } else if (Date.now() - touched > UNTOUCHED && touched) ((touched = 0), toNow());
  } else {
    // The name stands above, the lines under the times
    const lines = el.querySelector('.sheet-title .chain');
    if (lines) {
      lines.replaceWith(h('h2', 'stop-name', name));
      for (const a of ['role', 'aria-level']) lines.removeAttribute(a);
      el.querySelector('.jhead-times')?.after(h('div', 'trip-lines', lines));
    }
  }
  drawFoot(s);
}
/** Half strength for what lies behind; the step under way is marked for the eye and for a screen reader. */
function paint() {
  jBody.querySelectorAll<HTMLElement>('.tl > [data-at]').forEach((li) => {
    const i = Number(li.dataset.at), on = following() && !tracking.track?.arrived;
    li.classList.toggle('behind', on && i < at);
    on && i === at ? li.setAttribute('aria-current', 'step') : li.removeAttribute('aria-current');
  });
}
/** The low sheet's list, or the column's, goes to the step under way. */
function toNow() {
  if (!following() || sheetDetent === 'full') return;
  const row = at > 0 ? jBody.querySelector('.tl > [aria-current]') : null;
  jBody.scrollTo({ top: row ? jBody.scrollTop + row.getBoundingClientRect().top - jBody.getBoundingClientRect().top - 4 : 0, behavior: calm.matches ? 'auto' : 'smooth' });
}
export function start() {
  document.head.append(Object.assign(document.createElement('link'), { rel: 'stylesheet', href: 'trip.css' }));
  TRIP.look = {
    head, still,
    body: paint,
    foot: () => { if (last) drawFoot(last); },
    heights: (p) => {
      if (!open()) return p;
      if (still()) return { ...p, full: 0, mid: 0, low: 0 };
      if (!following()) return { ...p, mid: Math.min(p.low, Math.max(p.full + 100, Math.round(innerHeight * 0.34))) };
      const low = Math.max(p.full + 60, Math.min(p.low, Math.max(Math.round(innerHeight * 0.44), p.low - 178)));
      return { ...p, mid: low, low };
    },
    placed: (d) => {
      mark();
      journeyEl.style.setProperty('--trip-under', `${d === 'full' ? 0 : Math.max(0, Math.round(sheet.y - (innerHeight - journeyEl.offsetHeight)))}px`);
      if (d === 'low') requestAnimationFrame(toNow);
    },
    scrolls: (t) => following() && sheetDetent !== 'full' && jBody.contains(t),
  };
  for (const t of ['pointerdown', 'wheel', 'keydown']) jBody.addEventListener(t, () => { touched = Date.now(); }, { passive: true });
  startFoot(() => TRIP.look!.foot());
  LAYERS.onChange(mark);
  addEventListener('resize', () => open() && placeSheet(sheetDetent, false));
  if (journey.conn) renderSheet();
}
