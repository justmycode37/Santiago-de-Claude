// "From here" on the page Now: the departures of the three stops nearest to you, asked again every 30 s while on show (NearbyDepartures.swift).
import { KANTE_BOARD, type BoardDeparture } from '../engine-departures.ts';
import { distM } from '../geo.ts';
import { nowMs } from '../now.ts';
import { SEARCH_HISTORY } from '../search-history.ts';
import { SETTINGS } from '../settings.ts';
import { fmtDist } from '../util.ts';
import { platformWord } from '../app/line-ui.ts';
import { restsOverMap } from '../app/map13-pace.ts';
import { PLATFORMS, nearestStops, startPlatforms } from '../app/platform-store.ts';
import { chainIcon, h, kBadge, kBtn, kSaid } from '../app/ui-bits.ts';
import { runApp } from '../app/app-bridge.ts';
import { icon } from './icons.ts';
import { plain, putKeyed, quietLine, quietRow, steady } from './now-bits.ts';
import { clock, online, passes, secs } from './now-cards.ts';
import { BOARDS_KEY, boardsStillGood, boardsToKeep } from './now-kept.ts';
import {
  BOARD_S,
  GRACE_S,
  boardNext,
  boardShown,
  minutesTo,
  otherDay,
  questions,
  type NearbyBoard,
  type Place,
} from './now-rules.ts';
import { openSearch } from './strip.ts';
interface Stop {
  id: string;
  name: string;
  /** Its nearest platform. */
  ll: LngLat;
  dist: number;
}
const NEAR_M = 1000,
  FARTHEST_M = 5000,
  MOVED_M = 65,
  JUST_S = 5,
  KEEP_EVERY_S = 60,
  nowS = () => nowMs() / 1000;
/** `wake`: a board had no answer, and `next()` says when it is asked for again. */
export function departuresOf(host: HTMLElement, wake: () => void) {
  const list = h('div', 'now-stops'),
    heading = h('h2', null, 'From here'),
    box = h('section', 'look-here kj', heading, list);
  let stops: Stop[] = [],
    phase: 'loading' | 'shown' | 'noStops' = 'loading',
    at: LngLat | null = null,
    circle: number | null = null,
    asked = -Infinity,
    version = 0,
    open = 0,
    place: Place = { is: 'looking' },
    ofLast = false, // (the stops are those of the last visit)
    saidLast = false,
    keptAt = -Infinity;
  const kept = new Map<string, NearbyBoard>(),
    boards = questions({ secs, passes }),
    ownClock = () => Math.abs(nowMs() - Date.now()) > 60_000;
  function showLast() {
    if (!SEARCH_HISTORY.isOn()) return void BOARDS_KEY.remove();
    if (ownClock()) return;
    const last = BOARDS_KEY.get();
    stops = boardsStillGood(last, nowS()).map(({ id, name, ll, departures }) => {
      kept.set(id, { departures, at: last.at, isKept: true });
      return { id, name, ll, dist: 0 };
    });
    if (stops.length) [phase, ofLast] = ['shown', true];
    else BOARDS_KEY.remove();
  }
  function dropLast() {
    if (!ofLast) return;
    for (const s of stops) kept.delete(s.id);
    [stops, phase, ofLast] = [[], 'loading', false];
    draw();
  }
  const forget = () => (BOARDS_KEY.remove(), dropLast());
  SEARCH_HISTORY.KEY.onChange(() => !SEARCH_HISTORY.count() && forget());
  SETTINGS.onChange((patch) => patch.searchHistory === false && forget());
  function keep() {
    if (!SEARCH_HISTORY.isOn() || ownClock() || secs() - keptAt < KEEP_EVERY_S) return;
    keptAt = secs();
    BOARDS_KEY.set(boardsToKeep(stops, (id) => kept.get(id), nowS()));
  }
  showLast();
  /** Renews what is shown for the stops near `ll`: when it moved, when it is older than `after` seconds, or when asked to. Not known where that is just now: those of before. */
  async function refresh(ll: LngLat | null, within: number | null = null, { force = false, after = BOARD_S } = {}) {
    const near = ll ?? at,
      reach = ll ? within : circle;
    if (!near) return;
    const moved = !at || distM(at, near) > MOVED_M || (reach == null) !== (circle == null);
    if (!moved && !force && (open || secs() - asked < after - 0.5)) return;
    const request = ++version;
    [at, circle, asked, open] = [near, reach, secs(), 0];
    if (!stops.length && phase !== 'loading' && moved) (phase = 'loading'), draw();
    await startPlatforms(!force);
    if (request !== version) return;
    if (!PLATFORMS.size) return void (asked = -Infinity); // (no stops known yet: asked again at the next look)
    stops = nearestStops(near, 3, reach == null ? NEAR_M : Math.min(reach, FARTHEST_M)).map((id) => {
      const st = PLATFORMS.get(id)!,
        recent = kept.has(id) ? null : KANTE_BOARD.recent(id, st);
      if (recent) kept.set(id, { departures: recent, at: nowS() });
      const [dist, ll] = st.edges
        .map((e): [number, LngLat] => [distM(near, e.ll), e.ll])
        .reduce((a, b) => (b[0] < a[0] ? b : a));
      return { id, name: st.name, ll, dist };
    });
    if (moved) keptAt = -Infinity;
    ofLast = false;
    phase = stops.length ? 'shown' : 'noStops';
    draw();
    await Promise.all(stops.map(ask));
    if (request === version) keep();
    restsOverMap();
    for (const id of kept.keys()) if (kept.size > 20 && !stops.some((s) => s.id === id)) kept.delete(id);
  }
  async function ask(s: Stop) {
    const request = version;
    open++;
    const got = await boards.ask(s.id, () => KANTE_BOARD.nearby(s.id, PLATFORMS.get(s.id)!));
    if (request !== version) return;
    open--;
    if (got) kept.set(s.id, { departures: got.answer, at: nowS() });
    draw();
    if (!got) wake();
  }
  function rowOf(s: Stop, d: BoardDeparture, now: number, stale: boolean) {
    const min = minutesTo(d.time / 1000, now),
      live = d.live && !d.cancelled && !stale,
      planned = d.plannedLabel && d.plannedLabel !== d.label ? d.plannedLabel : null,
      word = platformWord(d.shown);
    return kBtn(
      'look-dep',
      null,
      () => (d.cancelled || !d.tripId ? openStop(s.id) : runApp((a) => a.followDeparture(d))),
      kBadge(d.shown, 'lg', chainIcon(d.shown)),
      h(
        'span',
        'look-card-text',
        plain(h('strong', null, d.headsign || d.towards)),
        d.label &&
          (planned
            ? h('small', 'now-alert', h('span', null, word), ' ', plain(h('span', null, `${planned} → ${d.label}`)))
            : h('small', null, h('span', null, word), ' ', plain(h('span', null, d.label)))),
      ),
      h(
        'b',
        d.cancelled ? 'off' : live ? 'live' : null,
        live && kSaid('Live '),
        d.cancelled
          ? 'Cancelled'
          : min == null
            ? [clock(d.time / 1000), ((day) => day && h('span', 'now-day', day))(otherDay(d.time / 1000, now))]
            : min
              ? `${min} min`
              : 'Now',
      ),
    );
  }
  const keyed = <T extends HTMLElement>(el: T, key: string): T => {
    el.dataset.key = key;
    return el;
  };
  const waiting = (rows: number) => {
    const el = h(
      'div',
      'now-wait',
      kSaid('Loading departures…'),
      Array.from({ length: rows }, () => h('i')),
    );
    return el;
  };
  function stopRows(s: Stop, now: number): HTMLElement[] {
    const shown = boardShown(kept.get(s.id), boards.isSaid(s.id, online()), now),
      key = (k: string) => `${s.id} ${k}`;
    const head = keyed(
      kBtn(
        'look-stop',
        null,
        () => openStop(s.id),
        plain(h('strong', null, s.name)),
        circle == null && !ofLast && h('small', null, fmtDist(s.dist)),
        icon('right', 16),
      ),
      key('head'),
    );
    const note = (text: string) => keyed(h('p', 'now-says', text), key('note'));
    if (shown.is === 'loading') return [head, keyed(waiting(2), key('wait'))];
    if (shown.is === 'none') return [head, note('No departures in the next hours.')];
    if (shown.is === 'unavailable')
      return [
        head,
        online()
          ? keyed(
              h(
                'p',
                'now-says',
                h('span', null, 'Departures unavailable'),
                kBtn(
                  'now-again',
                  null,
                  () => {
                    boards.forget(s.id);
                    draw();
                    void refresh(null, null, { force: true });
                  },
                  'Try again',
                ),
              ),
              key('note'),
            )
          : note('No connection'),
      ];
    // (each service has its row, so that the focus stays with it; a second one of a kind is counted)
    const seen = new Map<string, number>();
    const rows = shown.list.map((d) => {
      const k = JSON.stringify([d.shown.category, d.shown.number, d.headsign || d.towards, d.cancelled]),
        n = seen.get(k) ?? 0;
      seen.set(k, n + 1);
      return keyed(rowOf(s, d, now, shown.asOf != null), key(k + n));
    });
    return [
      head,
      ...rows,
      ...(shown.asOf != null
        ? [note(`${online() ? 'Departures' : 'No connection · departures'} as of ${clock(shown.asOf)}`)]
        : []),
    ];
  }
  const openStop = (id: string) => runApp((a) => void a.openBoardById(id));
  function draw() {
    const now = nowS();
    if (saidLast !== ofLast) heading.textContent = (saidLast = ofLast) ? 'Departures' : 'From here'; // (else a translated one would be put back each time)
    steady(
      host,
      () => host.querySelectorAll('.now-card, .now-row-in, .look-stop, .look-dep'),
      () =>
        putKeyed(list, [
          ...(circle != null && phase !== 'loading'
            ? [keyed(quietLine(icon('locate', 18), 'Your location is only approximate'), 'rough')]
            : []),
          ...(phase === 'noStops'
            ? [keyed(h('p', 'now-says', 'No stops near you'), 'none')]
            : phase === 'shown'
              ? stops.flatMap((s) => stopRows(s, now))
              : place.is === 'missing'
                ? [
                    keyed(
                      quietRow(
                        icon('locate', 22),
                        'No location found',
                        'Search for a stop or a place instead.',
                        openSearch,
                      ),
                      'missing',
                    ),
                  ]
                : [keyed(waiting(3), 'wait')]),
        ]),
    );
  }
  return {
    box,
    draw,
    isRough: () => circle != null && phase !== 'loading',
    isSought: () => phase === 'loading',
    /** Those near the traveller, or in the circle they are in. (Lost on the way, in a tunnel, those of before stay, but not where they lie outside of that circle: that is another town.) */
    look(here: LngLat | null, where: Place, back = false) {
      place = where;
      if (here && ofLast && stops.every((s) => distM(here, s.ll) > NEAR_M)) dropLast();
      if (online() && !ofLast) for (const s of stops) if (boards.isDue(s.id)) void ask(s);
      const after = back ? (stops.some((s) => boards.isFailing(s.id)) ? 0 : JUST_S) : BOARD_S;
      if (where.is === 'rough' && (circle != null || !at || distM(at, where.at) > where.within))
        return refresh(where.at, where.within, { after });
      return refresh(here, null, { after });
    },
    again: () => (boards.forget(), refresh(null, null, { force: true })),
    /** Seconds until a board that had no answer is asked for again. */
    next: () => (online() ? boards.next(stops.map((s) => s.id)) : Infinity),
    goes: () =>
      stops
        .flatMap((s) => ((b) => (b ? boardNext(b, nowS()) : []))(kept.get(s.id)))
        .map((d) => d.time / 1000 + GRACE_S),
  };
}
