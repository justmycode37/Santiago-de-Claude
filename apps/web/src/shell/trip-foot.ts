// The foot of a journey: what to do next as the one filled button, the rest as round ones, and what is seldom needed under •••.
import { askForCompass, gpsOn } from '../app/location.ts';
import {
  fareRow,
  journeyDescription,
  journeyForAll,
  journeyHeadline,
  overview,
  shareJourney,
  shownJourney,
  startFollowing,
  ticketLink,
} from '../app/journey-actions.ts';
import { jFoot } from '../app/journey-map.ts';
import { followLayer, joinTrip } from '../app/journey-nav.ts';
import { dayLabel, fmtTime, isRide } from '../app/journey-steps.ts';
import { replan } from '../app/live-line.ts';
import { refreshSave, saveButton } from '../app/saved-places-ui.ts';
import { h, kBtn, kIcon, setDetent, type KIconName } from '../app/sheet.ts';
import {
  canJoin,
  connBroken,
  connEnd,
  connStart,
  openJourney,
  optionCount,
  rideCancelled,
  showOptions,
} from '../app/sheet-content.ts';
import { journey } from '../app/state.ts';
import { dateValue, openVia, setFollowing } from '../app/trip-ends.ts';
import { KANTE } from '../engine.ts';
import type { Journey } from '../engine-journey.ts';
import { SLOTS } from '../extensions/slots.ts';
import { LAYERS } from '../layers.ts';
import { nowMs } from '../now.ts';
import { PRICING_HISTORY } from '../pricing-history.ts';
import { linkPage, sharedJourneyUrl } from '../shared-journey.ts';
import { fromSwiss } from '../swiss-time.ts';
import { icon } from './icons.ts';
import { calendarFile } from './trip-calendar.ts';
import { nextWay } from './trip-next.ts';
import type { TripState } from './trip-seam.ts';
import { listWanted, onPageOfItsOwn } from './trip.ts';

type Item = [Node, string, () => void];
let shown: { key: string; conn: Journey } | null = null,
  menu: HTMLElement | null = null,
  menuBtn: HTMLButtonElement | null = null;
const menuLayer = LAYERS.kind('trip-menu', { close: () => shutMenu() });
const round = (cls: string, label: string, name: KIconName, run: () => void) =>
  kBtn('trip-round ' + cls, label, run, kIcon(name, 20));
const filled = (label: string | Node, run: () => void, ...before: Node[]) =>
  kBtn('trip-go', null, run, ...before, h('span', null, label));
export const stopTrip = () => (followLayer.isOpen() ? followLayer.close() : setFollowing(false));
/** The next journey of the list that runs, for one that does not. */
function nextOne(): Journey | null {
  const { mode, date, time } = journey.query,
    now = nowMs(),
    by = mode === 'arr' && time ? fromSwiss(date || dateValue(now), time) : NaN;
  const list = (journey.options?.list ?? [])
    .filter((c) => c !== journey.conn)
    .map((c) => ({
      c,
      start: connStart(c),
      end: connEnd(c),
      runs: c.parts.some(isRide) && !rideCancelled(c) && !connBroken(c),
    }));
  return nextWay(list, journey.conn ? connStart(journey.conn) : now, now, Number.isNaN(by) ? undefined : by)?.c ?? null;
}
/** "Next at 05:12", and "tomorrow" or the day where that is not today. */
function nextLabel(at: number): Node {
  const day = dayLabel(at),
    other = day === 'Today' ? null : h('span', null, day === 'Tomorrow' ? 'tomorrow' : day);
  return h('span', null, h('span', null, `Next at ${fmtTime(at)}`), other && ' ', other);
}
/** The Android app's page cannot save a file. */
const savesFiles = () => !(window as { Capacitor?: { isNativePlatform?(): boolean } }).Capacitor?.isNativePlatform?.();
function saveToCalendar() {
  const shown = shownJourney(),
    trip = shown && journeyForAll(shown); // (from the stop, not from where you stand)
  if (!trip || !journey.conn) return;
  const start = connStart(journey.conn),
    end = Math.max(start + 60000, journey.conn.arr * 1000),
    url = sharedJourneyUrl(linkPage(location.href, window.APP_CONFIG?.appUrl), trip);
  const file = calendarFile({
    title: `${trip.from.title} → ${trip.to.title}`,
    start,
    end,
    place: trip.from.title,
    notes: `${journeyDescription()}\n${url}`,
    url,
    id: `${start}-${end}@santiago`,
    made: Date.now(),
  });
  const a = Object.assign(document.createElement('a'), {
    href: URL.createObjectURL(new Blob([file], { type: 'text/calendar' })),
    download: `${journeyHeadline().slice(0, 13).replace(/\D+/g, '-')}.ics`,
  });
  a.click();
  setTimeout(() => URL.revokeObjectURL(a.href), 60000);
}
const viaName = () =>
  KANTE.has('via') && !journey.via?.next ? (journey.via ? 'Change the via stop' : 'Add a via stop') : '';
/** Beside a longer name than "Start" there is no room for sharing and saving: they are in the menu. */
const keepsInMenu = (first: string) => first !== 'start';
function items(following: boolean, first: string): Item[] {
  const save = !following && keepsInMenu(first) && saveButton(),
    via = viaName(),
    ticket = following && ticketLink(),
    all: (Item | false | null | '')[] = [
      !following && first !== 'start' && [icon('locate', 22), 'Start journey', startFollowing],
      !following && keepsInMenu(first) && [kIcon('share', 22), 'Share journey', () => void shareJourney()],
      save && [kIcon('bookmark', 22), save.getAttribute('aria-label') || 'Save journey', () => save.click()],
      canJoin() && first !== 'join' && [kIcon('join', 22), 'Join this trip', joinTrip],
      following && [kIcon('refresh', 22), 'Replan', replan],
      following && via && [icon('plus', 22), via, () => (setDetent('low'), openVia())],
      following && [kIcon('share', 22), 'Share journey', () => void shareJourney()],
      ticket && [kIcon('ticket', 22), 'Ticket', () => ticket.click()],
      !following && savesFiles() && [icon('calendar', 22), 'Add to calendar', saveToCalendar],
    ];
  const theirs = (SLOTS.render('journey.actions', (action) => action()).flat() as (HTMLElement | null)[])
    .filter((el) => !!el)
    .map(
      (el): Item => [
        el.classList.contains('ar-trip') ? icon('camera', 22) : (el.querySelector('svg') ?? icon('right', 22)),
        el.classList.contains('ar-trip') ? 'AR camera' : el.getAttribute('aria-label') || el.textContent || '',
        () => el.click(),
      ],
    );
  return [...all.filter((x): x is Item => !!x), ...theirs];
}
export function shutMenu() {
  const had = menu?.contains(document.activeElement);
  menu?.remove();
  menu = null;
  menuBtn?.setAttribute('aria-expanded', 'false');
  if (had) menuBtn?.focus({ preventScroll: true });
}
function openMenu(following: boolean, first: string) {
  const close = (run: () => void) => () => (menuLayer.close(), run());
  menu = h(
    'div',
    'kj trip-menu look-glass',
    items(following, first).map(([ic, name, run]) =>
      kBtn('trip-menu-row', null, close(run), ic, h('span', null, name)),
    ),
  );
  menu.id = 'tripMenu';
  menu.setAttribute('role', 'group');
  menu.setAttribute('aria-label', 'More journey options');
  const at = menuBtn!.getBoundingClientRect();
  Object.assign(menu.style, { right: `${innerWidth - at.right}px`, bottom: `${innerHeight - at.top + 10}px` });
  menu.addEventListener('keydown', (e) => {
    if (e.key === 'Escape') e.stopPropagation(), menuLayer.close();
  });
  document.body.append(menu);
  menuBtn!.setAttribute('aria-expanded', 'true');
  menuLayer.open();
  menu.querySelector('button')?.focus({ preventScroll: true });
}
/** What the one filled button does. Following without trouble has none. */
function firstOf(s: TripState): { kind: string; at?: number; next?: Journey } {
  if (s.following) return { kind: s.arrived ? 'done' : s.trouble ? 'another' : 'none' };
  if (s.trouble)
    return ((next) =>
      next ? { kind: 'next', at: connStart(next), next } : { kind: optionCount() > 1 ? 'others' : 'another' })(
      nextOne(),
    );
  return { kind: journey.shared && canJoin() ? 'join' : 'start' };
}
function firstButton(f: ReturnType<typeof firstOf>): HTMLElement | null {
  switch (f.kind) {
    case 'done':
      return filled('Done', stopTrip);
    case 'another':
      return filled('Find another way', replan);
    case 'next':
      return filled(nextLabel(f.at!), () => openJourney(f.next!));
    case 'others':
      return filled('Other journeys', () => (listWanted(), showOptions()));
    case 'join':
      return filled('Join this trip', joinTrip, kIcon('join', 20));
    case 'start':
      return filled('Start', startFollowing);
    default:
      return null;
  }
}
/** The fare and its form stay as they are when the foot is drawn anew: a price that is being typed, and the word that it is saved. */
let fares: { of: string; conn: unknown; row: ReturnType<typeof fareRow> } | null = null;
function fareOf(hasTicket: boolean) {
  const conn = journey.conn,
    of = [hasTicket, SLOTS.version, PRICING_HISTORY.keeping()].join('|');
  if (!fares || fares.conn !== conn || fares.of !== of) fares = { of, conn, row: fareRow(hasTicket) };
  return fares.row;
}
/** While a button is pressed it stays: one put in its place meanwhile (the fare has come) would swallow the tap. */
let pressed = false;
export function drawFoot(s: TripState) {
  const conn = journey.conn;
  if (!conn || journey.list || (pressed && shown?.conn === conn)) return;
  const whole = journey.overview || onPageOfItsOwn(); // (there is no map there that looks at one step)
  const f = firstOf(s),
    key = [
      s.following,
      f.kind,
      f.at,
      gpsOn(),
      SLOTS.version,
      viaName(),
      canJoin(),
      PRICING_HISTORY.keeping(),
      whole,
    ].join('|');
  if (shown?.key === key && shown.conn === conn && jFoot.lastElementChild?.classList.contains('trip-foot'))
    return refreshSave();
  const active = document.activeElement as HTMLElement | null,
    had = jFoot.contains(active),
    wasMenu = menu && shown?.conn === conn;
  if (!wasMenu && menu) menuLayer.close();
  shown = { key, conn };
  menuBtn = round('trip-dots', 'More journey options', 'more', () =>
    menu ? menuLayer.close() : openMenu(s.following, f.kind),
  );
  for (const [k, v] of [
    ['aria-expanded', String(!!menu)],
    ['aria-controls', 'tripMenu'],
  ])
    menuBtn.setAttribute(k, v);
  const first = firstButton(f);
  if (s.following) {
    const end = f.kind === 'done' ? null : kBtn('trip-soft', 'Stop following', stopTrip, 'End');
    const back =
      f.kind === 'none' && gpsOn()
        ? kBtn(
            'trip-soft trip-back',
            'Back to where you are',
            () => (void askForCompass(false), startFollowing()),
            icon('locate', 19),
            h('span', null, 'Recenter'),
          )
        : null;
    jFoot.replaceChildren(h('div', 'trip-foot', end, first, back, menuBtn));
  } else {
    const link = ticketLink(),
      fare = whole ? fareOf(!!link) : null,
      kept = keepsInMenu(f.kind),
      save = kept ? null : saveButton();
    if (link) (link.className = 'trip-round ticket'), link.replaceChildren(kIcon('ticket', 20));
    if (save) save.classList.replace('round-btn', 'trip-round'), save.classList.add('save');
    jFoot.replaceChildren(
      ...(fare
        ? [h('div', 'trip-fare', fare.row, fare.form)]
        : whole
          ? []
          : [kBtn('trip-whole', null, overview, 'Show full journey')]),
      h(
        'div',
        'trip-foot',
        first,
        link,
        kept ? null : round('share', 'Share journey', 'share', () => void shareJourney()),
        save,
        menuBtn,
      ),
    );
  }
  if (had && active !== document.activeElement && jFoot.contains(active)) active!.focus({ preventScroll: true });
  else if (had && !jFoot.contains(document.activeElement))
    jFoot.querySelector<HTMLElement>('.trip-foot button')?.focus({ preventScroll: true });
}
export function startFoot(redraw: () => void) {
  let timer: ReturnType<typeof setTimeout> | undefined;
  const release = (ms: number) => {
    if (!pressed) return;
    clearTimeout(timer);
    timer = setTimeout(() => ((pressed = false), redraw()), ms);
  };
  jFoot.addEventListener('pointerdown', () => {
    clearTimeout(timer);
    pressed = true;
  });
  for (const t of ['pointerup', 'pointercancel']) addEventListener(t, () => release(300)); // (a finger's click comes later)
  jFoot.addEventListener('click', () => release(0));
  PRICING_HISTORY.onChange(() => (fares?.row?.refresh?.(), redraw()));
}
