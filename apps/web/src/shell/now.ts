// The page Now: when to leave for Home, for Work and for the usual places, the last way home, and below what leaves from here. Nothing has to be typed.
import { rulesReady } from '../rules.ts';
import { nowMs } from '../now.ts';
import { SAVED_PLACES } from '../saved-places.ts';
import { flagKey } from '../store.ts';
import { lastWay, lastWayHome, openLastWay } from '../app/last-way-home.ts';
import { fixAge, isOutside, onFix, recoverWatch, sayBlocked, userAccuracy, userLngLat } from '../app/geo-core.ts';
import { runApp } from '../app/app-bridge.ts';
import { h } from '../app/ui-bits.ts';
import { icon } from './icons.ts';
import { glide, putKeyed, quietLine, quietRow } from './now-bits.ts';
import { cardsOf, clock, online } from './now-cards.ts';
import { cardKeys } from './now-card.ts';
import { nowIcon } from './now-icons.ts';
import { departuresOf } from './now-here.ts';
import {
  LOOK_REST_S,
  LOOK_S,
  hereLook,
  hereNote,
  isGoodFix,
  lastWaySays,
  nextTick,
  type Fix,
  type Place,
} from './now-rules.ts';
import { savedOf } from './now-saved.ts';
import { swipesOf } from './now-swipe.ts';
import { currentPage, onPage } from './pages.ts';
import { openSearch } from './strip.ts';
/** A missing Home or Work is not asked for any more. */
const ENOUGH = flagKey('now-enough-places');
const NOTE = {
  finding: 'Finding where you are…',
  rough: 'Your location is only approximate',
  missing: 'No location found',
};
const nowS = () => nowMs() / 1000,
  root = document.documentElement;
export function start(host: HTMLElement) {
  const above = h('div', 'now-above'),
    below = h('div', 'now-below'),
    finder = hereLook(),
    swipes = swipesOf(host);
  const parts = () => [
    ...saved.above.children,
    ...cards.box.children,
    ...saved.below.children,
    saved.more,
    above,
    below,
    here.box,
  ];
  const cards = cardsOf(host, swipes, parts, () => soon()),
    saved = savedOf(host, swipes, parts, () => soon()),
    here = departuresOf(host, () => soon());
  host.append(
    h(
      'div',
      'look-now-in',
      h('h1', null, 'Now'),
      above,
      saved.above,
      cards.box,
      saved.below,
      saved.more,
      below,
      here.box,
    ),
  );
  cardKeys(host);
  let allowed: PermissionState | 'unknown' = 'unknown',
    place: Place = { is: 'looking' },
    timer = 0,
    was = false;
  const seen = () => currentPage() === 'now' && !document.hidden && !root.hasAttribute('data-busy');
  const fix = (): Fix | null =>
    userLngLat && !isOutside() ? { at: userLngLat, accuracy: userAccuracy, age: fixAge() / 1000 } : null;
  /** The page may not know where you are, and it can be asked for. */
  const needsLocation = () => !userLngLat && (allowed === 'prompt' || allowed === 'denied');
  function askForLocation() {
    const geo = window.EARLY_GEO;
    if (allowed === 'denied') return sayBlocked();
    if (geo?.start && !geo.started) geo.start();
    recoverWatch();
  }
  function drawRows() {
    const keyed = <T extends HTMLElement>(key: string, el: T): T => {
        el.dataset.key = key;
        return el;
      },
      now = nowS(),
      asks = needsLocation();
    const note = asks
      ? null
      : hereNote(isGoodFix(fix()), place, { rough: here.isRough(), sought: here.isSought(), online: online() });
    putKeyed(
      above,
      asks
        ? [
            keyed(
              'ask',
              quietRow(
                icon('locate', 22),
                'Show what leaves near you',
                'Your location shows the stops around you and starts journeys there.',
                askForLocation,
              ),
            ),
            keyed(
              'from',
              quietRow(icon('search', 22), 'Choose where from', 'Search for a stop or a place instead.', openSearch),
            ),
          ]
        : note
          ? [keyed('note', quietLine(icon('locate', 18), NOTE[note]))]
          : [],
    );
    cards.box.hidden = asks;
    here.box.hidden = asks;
    const last = lastWayHome(),
      says = last && lastWaySays(last.leave, last.ride, now),
      missing = (['home', 'work'] as const).filter((r) => !SAVED_PLACES.get(r));
    putKeyed(below, [
      ...(says
        ? [
            keyed(
              'last',
              quietRow(
                nowIcon('house', 28.5),
                'Last way home',
                says.says === 'by'
                  ? `Leave by ${clock(says.t)}`
                  : says.says === 'left'
                    ? `Left at ${clock(says.t)}`
                    : says.says === 'in'
                      ? `Leave in ${says.min} min`
                      : 'Time to leave',
                openLastWay,
              ),
            ),
          ]
        : []),
      ...(missing.length === 2
        ? [
            keyed(
              'both',
              quietRow(nowIcon('house', 28.5), 'Add Home and Work', null, () => runApp((a) => a.setRole('home'))),
            ),
          ]
        : missing.length && !ENOUGH.get()
          ? [
              keyed(
                missing[0],
                quietRow(
                  nowIcon(missing[0] === 'home' ? 'house' : 'work', 28.5),
                  missing[0] === 'home' ? 'Set home' : 'Set work',
                  null,
                  () => runApp((a) => a.setRole(missing[0])),
                  () =>
                    glide(parts, () => {
                      ENOUGH.set(true);
                      drawRows();
                    }),
                ),
              ),
            ]
          : []),
    ]);
  }
  /** Looks where you are, asks for what is old and draws what has changed; then again as the minute passes or something goes. */
  let reconnected = false;
  function look() {
    clearTimeout(timer);
    const on = seen(),
      back = on && !was;
    was = on;
    if (!on) return void (cards.close(), saved.close(), here.close());
    if (back) finder.begin();
    const f = fix(),
      now = nowS();
    place = isOutside() ? { is: 'missing' } : finder.look(f, Date.now() / 1000);
    const at = isGoodFix(f) ? f!.at : null;
    cards.look(at, place);
    cards.update(back);
    cards.draw();
    saved.draw();
    here.draw();
    drawRows();
    void saved.refresh(reconnected);
    if (!needsLocation()) {
      void cards.refresh(reconnected);
      void here.look(at, place, back || reconnected).then(drawRows);
    }
    reconnected = false;
    const rest = place.is === 'looking' ? LOOK_S : LOOK_REST_S,
      tick =
        nextTick(
          now,
          [...cards.goes(), ...saved.goes(), ...here.goes()].filter((t) => t > now),
        ) - now;
    timer = window.setTimeout(look, Math.max(50, Math.min(rest, tick, cards.next(), saved.next(), here.next()) * 1000));
  }
  void navigator.permissions?.query?.({ name: 'geolocation' }).then(
    (p) => {
      allowed = p.state;
      p.addEventListener('change', () => {
        allowed = p.state;
        look();
      });
      look();
    },
    () => {},
  );
  let queued = false;
  const soon = () => {
    if (!queued) (queued = true), queueMicrotask(() => ((queued = false), look()));
  };
  for (const key of [SAVED_PLACES.KEY, saved.KEY]) key.onChange(soon);
  void rulesReady.then(soon);
  onPage(soon);
  onFix(() => {
    if (seen() && place.is !== 'exact') soon();
  });
  document.addEventListener('visibilitychange', soon);
  addEventListener('online', () => {
    reconnected = true;
    soon();
  });
  addEventListener('offline', () => {
    cards.cancel();
    saved.close();
    soon();
  });
  new MutationObserver(soon).observe(root, { attributes: true, attributeFilter: ['data-busy'] });
  new MutationObserver(soon).observe(lastWay, { attributes: true, childList: true });
  look();
}
