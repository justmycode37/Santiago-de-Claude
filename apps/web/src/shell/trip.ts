// A journey and following it in the new look (docs/look-13.md): the app's own sheet, engine and steps, with this head, foot and place on the screen.
import { focusOn } from '../announce.ts';
import { jBody, jFoot, jHead, journeyEl } from '../app/journey-map.ts';
import { followLayer, openSaved, planLayer, tripLayer } from '../app/journey-nav.ts';
import { fmtTime, kDur, startOf } from '../app/journey-steps.ts';
import { stopFollowCam } from '../app/follow-cam.ts';
import { endJourney } from '../app/routing.ts';
import { h, kBtn, nameSpan, placeSheet, setDetent, sheetDetent } from '../app/sheet.ts';
import { openJourney as openListed, optionCount, renderSheet } from '../app/sheet-content.ts';
import { journey, sheet, tracking } from '../app/state.ts';
import { journeyProgress } from '../app/tracking.ts';
import type { Journey } from '../engine-journey.ts';
import { LAYERS } from '../layers.ts';
import type { SharedJourney } from '../shared-journey.ts';
import { setField, setFollowing } from '../app/trip-ends.ts';
import { icon } from './icons.ts';
import { currentPage, currentSize, go, onPage, stepsAside } from './pages.ts';
import { drawFoot, shutMenu, startFoot } from './trip-foot.ts';
import { tripHeights } from './trip-heights.ts';
import { TRIP, type TripState } from './trip-seam.ts';

/** Where a journey was opened: Back leads there, to the connections or to the page Now. */
export type TripFrom = 'timetable' | 'now';
let from: TripFrom = 'timetable';
/** Opens a journey: one of the list on show, or a kept one (a saved or shared journey), which is planned again. */
export function openJourney(j: Journey | SharedJourney, cameFrom: TripFrom = 'timetable') {
  from = cameFrom;
  'parts' in j ? openListed(j) : openSaved(j);
}
type Mode = 'page' | 'open' | 'follow' | '';
const root = document.documentElement,
  body = document.body.classList,
  UNTOUCHED = 30000,
  calm = matchMedia('(prefers-reduced-motion: reduce)');
/** What of a step is seen on the map: from the page it leads there. */
const ON_MAP = '.walk-sum, .step, .stand, .ride-line.follow';
let last: TripState | null = null,
  at = -1,
  touched = 0,
  held = false;
const open = () => !!journey.conn && !journey.list && body.contains('journey-mode'),
  following = () => open() && body.contains('following');
const desktop = () => currentSize() === 'desktop';
/** The journey over the map, from its page ("Show on the map") or a step of it that was tapped. Back is the page again. */
const mapLayer = LAYERS.kind('journey-map', {
  within: ['plan', 'trip', 'follow'],
  close: () => (setDetent('mid'), renderSheet()),
  reopen: () => true,
});
/** Followed, and another page is on show: the journey goes on out of sight, and the strip leads back to it. Back does too. */
const awayLayer = LAYERS.kind('trip-away', {
  close: () => setAway(false),
  reopen: () => (setAway(true), true),
  first: (d) => d === 'back',
});
const isAway = () => body.contains('trip-away');
let sync = () => {};
function setAway(on: boolean) {
  if (on === isAway()) return;
  body.toggle('trip-away', on);
  if (!on && journey.dest) setField('to', journey.dest.title); // (a place opened meanwhile had it)
  sync();
}
/** What lies above the journey or the page closes, they stay. */
function stepAside(byBack?: boolean): boolean {
  if (!followLayer.isOpen()) return false;
  for (let top = LAYERS.top(); top && !['follow', 'trip-away', 'page'].includes(top); top = LAYERS.top())
    LAYERS.of(top).close();
  if (!awayLayer.isOpen()) awayLayer.open(byBack ? { d: 'back' } : undefined); // (two Backs in a row leave the site, and never turn in a circle)
  setAway(true);
  return true;
}
/** Instead of "Where to?" meanwhile, as in the iPhone app: what to do next, and when they are there. The cross ends it, after a question. */
const goOn = kBtn('look-strip-go', null, () => awayLayer.close()),
  strip = h(
    'div',
    'look-strip look-glass trip-strip',
    goOn,
    kBtn('look-strip-from', 'End following', endAway, icon('close', 20)),
  );
const goesOn = () => !tracking.track?.arrived && !window.confirm('End following this journey?');
/** Another journey is planned: the one that is followed ends for it, if they say so. */
function keeps(): boolean {
  if (!body.contains('following')) return false;
  if (goesOn()) return true;
  setFollowing(false);
  return false;
}
function endAway() {
  if (goesOn()) return;
  const page = currentPage();
  planLayer.isOpen() ? planLayer.close() : endJourney();
  go(page);
}
let search: HTMLElement | null = null;
function drawStrip(title = journeyEl.querySelector('.guide-title')) {
  const finding = isAway() && !journey.conn && followLayer.isOpen(),
    on = finding || (isAway() && following()); // (opened again, it is planned anew first)
  if (search) search.hidden = on;
  strip.hidden = !on;
  if (finding)
    return void goOn.replaceChildren(
      h(
        'span',
        null,
        h('b', null, sheet.msg || 'Finding a connection…'),
        h('small', null, nameSpan(journey.dest?.title || 'Journey')),
      ),
    );
  if (!on || !last) return;
  const kids = [...((title ?? arrival.firstElementChild)?.childNodes ?? [])].map((n) => n.cloneNode(true));
  const next = h(
    'span',
    null,
    h('b', last.trouble ? 'alert' : null, ...kids),
    h('small', null, `${fmtTime(last.end)} · `, nameSpan(journey.dest?.title || 'Journey')),
  );
  if (goOn.firstElementChild?.outerHTML !== next.outerHTML) goOn.replaceChildren(next);
}
const overMap = () => currentPage() === 'map' || mapLayer.isOpen() || LAYERS.of('trip-map').isOpen();
/** Followed it is always over the map; on a desktop it stands beside it. */
const mode = (): Mode => (!open() || isAway() ? '' : following() ? 'follow' : desktop() || overMap() ? 'open' : 'page');
const still = () => open() && (desktop() || mode() === 'page');
function mark() {
  const now = mode(),
    was = root.dataset.trip ?? '';
  if (was === now) return;
  now ? (root.dataset.trip = now) : delete root.dataset.trip;
  if (now !== 'follow') at = -1;
  if (now === 'page' || !now) journeyEl.scrollTop = 0;
  shutMenu();
  if (now) requestAnimationFrame(() => settle(was === 'follow' && now !== 'follow'));
}
/** The keyboard goes on where the journey does: at its heading as it opens or is followed (what had the focus is gone by then), at the first button once it ended.
    Tried again for a moment: the page before gives the focus up, and the column can take it, only once both are drawn. */
function settle(ended: boolean, tries = 12) {
  const a = document.activeElement,
    gone = !a || a === document.body || !!a.closest('[inert]');
  if (!open() || (!gone && (!ended || !journeyEl.contains(a)))) return;
  const aim = ended
    ? jFoot.querySelector<HTMLElement>('.trip-foot button')
    : jHead.querySelector<HTMLElement>('h1, h2, [role="heading"]');
  if (gone && a instanceof HTMLElement) a.blur();
  ended ? aim?.focus({ preventScroll: true }) : focusOn(aim);
  if (tries && (!aim || document.activeElement !== aim)) setTimeout(() => settle(ended, tries - 1), 80);
}
function back() {
  if (from === 'timetable' && optionCount() > 1 && tripLayer.isOpen()) tripLayer.close();
  else planLayer.isOpen() ? planLayer.close() : endJourney();
}
function showMap() {
  if (mode() !== 'page') return;
  mapLayer.open();
  mark();
  setDetent('mid', true);
  renderSheet();
}
const bar = h(
  'div',
  'trip-bar',
  kBtn('look-round look-glass', 'Back', back, icon('back', 22)),
  kBtn('look-round look-glass', 'Show on the map', showMap, icon('map', 22)),
);
/** Over the steps while it is followed: how long still, when it is there and where. */
const arrival = h('div', 'trip-left');
function drawArrival(s: TripState) {
  const start = journey.conn ? startOf(journey.steps, journey.conn) : s.start,
    ahead = start - s.now > 60000;
  const left = s.arrived
    ? 'You have arrived'
    : ahead
      ? `Starts at ${fmtTime(start)}`
      : `${kDur(Math.max(60, Math.ceil((s.end - Math.max(s.now, start)) / 60000) * 60))} to go`;
  arrival.classList.toggle('there', s.arrived);
  const next = [
    h('b', null, left),
    h('span', null, `${fmtTime(s.end)} · `, nameSpan(journey.dest?.title || 'Journey')),
  ];
  if (arrival.textContent !== next.map((x) => x.textContent).join('')) arrival.replaceChildren(...next);
}
function head(el: HTMLElement, s: TripState) {
  last = s;
  mark();
  el.querySelector('[data-act="replan"]')?.remove();
  if (s.following) {
    drawArrival(s);
    drawStrip(el.querySelector('.guide-title'));
    el.classList.toggle('trouble', s.trouble);
    const step = journeyProgress()?.i ?? 0;
    if (step !== at) {
      at = step;
      requestAnimationFrame(() => (paint(), toNow()));
    } else if (Date.now() - touched > UNTOUCHED && touched) (touched = 0), toNow();
  } else {
    // The name stands above, the lines under the times
    const lines = el.querySelector('.sheet-title .chain'),
      list = el.querySelector('[data-act="all"]');
    if (lines) {
      lines.replaceWith(h('h2', 'stop-name', journey.dest?.title || 'Journey'));
      for (const a of ['role', 'aria-level']) lines.removeAttribute(a);
      el.querySelector('.jhead-times')?.after(h('div', 'trip-lines', lines));
    }
    list?.replaceChildren(icon('back', 18));
    list?.setAttribute('aria-label', 'Back');
    list?.classList.add('trip-list');
    el.querySelector('[data-act="close"]')?.replaceChildren(icon('close', 17));
    if (mode() === 'page') el.querySelectorAll('.sheet-title .round-btn').forEach((b) => b.remove());
  }
  drawFoot(s);
}
/** What lies behind, or beside the step the map looks at, is weaker; the step under way is marked for the eye and for a screen reader. */
function paint() {
  const on = following() && !tracking.track?.arrived,
    looks = mode() === 'open' && !journey.overview && journey.step >= 0;
  jBody.querySelectorAll<HTMLElement>('.tl > li').forEach((li) => {
    const i = li.dataset.at === undefined ? -1 : Number(li.dataset.at);
    li.classList.toggle(
      'behind',
      looks ? i !== journey.step : on && i < at && (i >= 0 || at > 0) && !li.matches('.to'),
    );
    on && i === at ? li.setAttribute('aria-current', 'step') : li.removeAttribute('aria-current');
  });
}
function draw(content: Element) {
  if (!journey.conn) return drawStrip();
  if (following()) content.prepend(arrival);
  // (names stay as they are, but this is a word: in a span of its own it is translated)
  content.querySelectorAll('.tl-place.from strong').forEach((el) => {
    if (el.textContent === 'Your location') el.replaceChildren(h('span', null, 'Your location'));
  });
  content.querySelectorAll('.tl-ride').forEach((li) => {
    if (li.querySelector('.spare.missed b')?.textContent === 'Cancelled') li.classList.add('off');
  });
  // (a change's lane swings back to the middle, where the next ride's line is)
  content
    .querySelectorAll('.lad-jog svg')
    .forEach((svg) => svg.firstElementChild?.setAttribute('d', 'M29 0C29 24 14 8 14 24'));
  paint();
  // (the rows above may have grown meanwhile, as a walk's directions do)
  if (!touched) requestAnimationFrame(() => toNow(true));
}
/** The low sheet's list, or the column's, goes to the step under way. */
function toNow(atOnce = false) {
  if (!following() || sheetDetent === 'full') return;
  const row = at > 0 ? jBody.querySelector('.tl > [aria-current]') : null;
  const top = row ? jBody.scrollTop + row.getBoundingClientRect().top - jBody.getBoundingClientRect().top - 6 : 0;
  if (Math.abs(top - jBody.scrollTop) > 1)
    jBody.scrollTo({ top, behavior: atOnce || calm.matches ? 'auto' : 'smooth' });
}
export function start() {
  journeyEl.prepend(bar);
  journeyEl.setAttribute('role', 'main'); // (the page's subject while it is open, as the timetable and Now are)
  TRIP.look = {
    head,
    still,
    leave: stepAside,
    goesOn: () => (isAway() ? followLayer.isOpen() : stepAside()),
    keeps,
    body: draw,
    foot: () => {
      if (last) drawFoot(last);
    },
    heights: (p) => {
      if (!open()) return p;
      if (still())
        return {
          ...p,
          full: 0,
          mid: 0,
          low: 0,
          ...(desktop() && { h: innerHeight - DESK.top(following()) - DESK.foot }),
        };
      return tripHeights(p, innerHeight, following());
    },
    placed: (d) => {
      mark();
      held = false;
      delete journeyEl.dataset.held;
      journeyEl.style.setProperty(
        '--trip-under',
        `${d === 'full' || still() ? 0 : Math.max(0, Math.round(sheet.y - (innerHeight - journeyEl.offsetHeight)))}px`,
      );
      if (d === 'low') requestAnimationFrame(() => toNow());
    },
    held: () => {
      if (!held) (held = true), (journeyEl.dataset.held = '');
    },
    scrolls: (t) => following() && sheetDetent !== 'full' && jBody.contains(t),
  };
  for (const t of ['pointerdown', 'wheel', 'keydown'])
    jBody.addEventListener(
      t,
      () => {
        touched = Date.now();
      },
      { passive: true },
    );
  // (on the page there is no map: a step tapped is shown on it, and the tap goes on from there)
  jBody.addEventListener(
    'click',
    (e) => {
      if (mode() === 'page' && e.target instanceof Element && e.target.closest(ON_MAP)) showMap();
    },
    true,
  );
  startFoot(() => TRIP.look!.foot());
  search = document.querySelector<HTMLElement>('.look-strip');
  search?.after(strip);
  stepsAside(() => stepAside());
  document.getElementById('jEdit')?.setAttribute('aria-label', 'Back');
  sync = () => {
    const was = root.dataset.trip;
    // (opened from Now, the browser's Back leads there too, not to a list nobody asked for)
    if (from === 'now' && journey.list && LAYERS.top() === 'plan' && !followLayer.isOpen()) return planLayer.close();
    if (!body.contains('journey-mode')) from = 'timetable';
    mark();
    drawStrip();
    if (isAway() && body.contains('following-position')) stopFollowCam();
    if (open() && !isAway() && root.dataset.trip !== was) placeSheet(sheetDetent, false), renderSheet();
  };
  LAYERS.onChange(() => sync());
  onPage(() => sync());
  addEventListener('resize', () => open() && !isAway() && (mark(), placeSheet(sheetDetent, false), renderSheet()));
  sync();
  if (journey.conn) renderSheet();
}
/** The desktop's floating column: its edges, and where it begins under the trip's bar. */
const DESK = { foot: 14, top: (isFollowed: boolean) => (isFollowed ? 14 + 54 + 10 : 14) };
/** "Other journeys" is a wish for the list, wherever the journey was opened. */
export const listWanted = () => {
  from = 'timetable';
};
export const onPageOfItsOwn = () => mode() === 'page';
