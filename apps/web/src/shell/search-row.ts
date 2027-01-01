// A connection as a tile of its own, as in the iPhone app (JourneyRow.swift): when to leave and how long, from when to when, its lines and the platform,
// and in grey what else is worth knowing. The same on the page of connections and in the sheet over the map.
import { runs, type Journey } from '../engine-journey.ts';
import { rowState } from '../app/journey-clock.ts';
import { boardingNotice, rowNotes } from '../app/journey-notes.ts';
import { fmtTime, isOnboard, isRide, kDur, lateMin, liveMs, startOf, endOf, stopName } from '../app/journey-steps.ts';
import { rideTrouble } from '../app/ride-trouble.ts';
import { h, kBtn, kDelay, kIcon, kPlat, kSaid, nameSpan, quayOf } from '../app/sheet.ts';
import {
  buildChain,
  changesText,
  joinRow,
  outsideText,
  rowSpares,
  rowSummary,
  spanOf,
  stepsOf,
} from '../app/sheet-content.ts';
import { journey } from '../app/state.ts';
import { meetingOf } from '../join-trip.ts';
import { saidLate } from '../said.ts';
import { SETTINGS } from '../settings.ts';
import { shownSpan } from '../util.ts';
import { openJourney } from './trip.ts';
/** Each part keeps the › before it on its own line, and a via has one too where one stays on the train (JourneyChainView). */
function chain(el: HTMLElement): HTMLElement {
  const links: HTMLElement[] = [];
  for (const kid of [...el.children] as HTMLElement[]) {
    const via = kid.matches('.chain-via') && !!links.length && !links.at(-1)!.lastElementChild?.matches('.sr-only');
    if (!links.length || kid.matches('.chain-sep') || via)
      links.push(h('span', 'chain-link', ...(via ? [kIcon('right', 12, 'chain-sep'), kSaid(', ')] : [])));
    links.at(-1)!.append(kid);
  }
  el.replaceChildren(...links);
  return el;
}
export function connectionRow(conn: Journey, now: number): HTMLElement {
  const out = outsideText(conn),
    prefs = journey.options?.trip?.prefer,
    lessOutside = prefs?.lessOutside ?? SETTINGS.prefs().lessOutside,
    preferred = prefs?.lessWalking || prefs?.flatter || prefs?.fewerChanges || lessOutside,
    rides = conn.parts.filter(isRide),
    first = rides[0],
    steps = stepsOf(conn),
    aboard = isOnboard(conn);
  const span = spanOf(conn, startOf(steps, conn), endOf(steps, conn)),
    t0 = span.t0,
    t1 = Math.max(span.t1, t0 + 60000),
    walks = span.own || steps[0]?.type === 'walk';
  const notes = rowNotes(conn, rowSpares(steps)),
    access = SETTINGS.prefs().stepFree ? boardingNotice(rides) : null,
    cancelled = notes.cancelled && !aboard;
  const boards = first && !aboard ? liveMs(first.from, 'dep') : null,
    secs = ((walks || boards == null ? t0 : boards) - now) / 1000;
  const trouble = cancelled
    ? null
    : rides.flatMap((r) => ((t) => (t && t !== 'cancelled' ? [stopName(r[t])] : []))(rideTrouble(r)))[0];
  const details: string[] = [];
  if (
    (journey.options?.trip?.windowS || preferred) &&
    journey.options?.best.id === conn.id &&
    journey.options.shared?.id !== conn.id &&
    runs(conn) &&
    !notes.cancelled &&
    !trouble &&
    notes.flag !== 'missed'
  )
    details.push(preferred ? 'Recommended' : 'Fastest');
  if (prefs?.lessWalking) details.push(`${Math.round(conn.walkS / 60)} min walking`);
  if (prefs?.flatter) {
    const climb = conn.legs.reduce((n, l) => n + (l.kind.case === 'walk' ? l.kind.value.climbM : 0), 0);
    details.push(`↑ ${climb} m`);
  }
  if (out) details.push(out);
  // (nobody is to set out on one that cannot be made: when it leaves, and in red why it does not work)
  const state = rowState(secs, walks, { cancelled, aboard, blocked: !!trouble || notes.flag === 'missed' });
  const extra = rowSummary(conn, steps, rides, now, t0, span.t1, notes.flag === 'missed');
  const times = h(
      'span',
      'jt-times',
      h('span', null, `${fmtTime(t0)} – ${fmtTime(span.t1)}`),
      extra.nights ? h('small', 'jt-nights', ' ', extra.nights) : null,
    ),
    dur = h('span', 'jt-dur', kDur(shownSpan(t0, t1))),
    meeting = meetingOf(conn);
  const flag = (cls: string, ...kids: (Node | string)[]) =>
    h('strong', 'jt-flag ' + cls, kIcon('alert', 15), h('span', null, ...kids));
  const board = boards != null && walks && !cancelled ? h('span', 'jt-board', `Board ${fmtTime(boards)}`) : null,
    late = first && boards != null && !cancelled ? saidLate(first) : 0;
  const row = kBtn(
    `jt${state.kind === 'gone' || cancelled ? ' gone' : ''}${cancelled ? ' off' : ''}`,
    null,
    () => openJourney(conn),
    h('span', 'jt-top', state.text ? h('span', 'jt-state ' + state.kind, state.text) : times, dur),
    state.text ? times : null,
    h(
      'span',
      'jt-way',
      chain(buildChain(steps, conn, Infinity, true)),
      !aboard && !cancelled && first ? kPlat(quayOf({ s: first }, 'dep'), true, extra.sectors) : null,
    ),
    h(
      'span',
      'jt-more',
      h(
        'span',
        'jt-words',
        h('span', null, changesText(rides.length)),
        extra.gap && [' · ', h('span', 'jt-gap', extra.gap)],
        board && ' · ',
        board,
      ),
      late >= 2 || late < 0 ? kDelay(late) : null,
      trouble ? flag('missed', 'No longer stops at ', nameSpan(trouble)) : null,
      notes.flag ? flag(notes.flag, notes.flag === 'tight' ? 'Tight connection' : 'Missed connection') : null,
    ),
    ...(meeting ? joinRow(meeting) : []),
    ...extra.warnings.map((text) => h('span', 'jt-note jt-warning warning', kIcon('alert', 15), h('span', null, text))),
    notes.alert
      ? h('span', 'jt-note jt-alert ' + notes.alert.severity, kIcon('alert', 15), h('span', null, notes.alert.text))
      : null,
    access
      ? h(
          'span',
          'jt-note jt-warning ' + (access.severe ? 'severe' : 'warning'),
          kIcon('alert', 15),
          h('span', null, access.text, access.stop ? [' · ', nameSpan(access.stop)] : null),
        )
      : null,
    details.length
      ? h('span', 'jt-note', h('span', null, ...details.flatMap((label, i) => (i ? [' · ', label] : [label]))))
      : null,
  );
  if (conn !== journey.conn || document.documentElement.hasAttribute('data-list')) return row; // (said only in the sheet over the map)
  row.setAttribute('aria-current', 'true');
  dur.prepend(kSaid('Shown on the map'), kIcon('map', 14));
  return row;
}
