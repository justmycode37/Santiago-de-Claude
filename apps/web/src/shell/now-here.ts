// "From here" on the page Now: the departures of the three stops nearest to you, asked again every 30 s while on show (NearbyDepartures.swift).
import { platformChanged } from '../station-identity.ts';
import { RefreshFlow } from '../refresh-flow.ts';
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
import { boardsHeld } from './now-kept.ts';
import { GRACE_S, boardNext, boardShown, minutesTo, otherDay, questions, type Place } from './now-rules.ts';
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
    active: AbortSignal | undefined,
    place: Place = { is: 'looking' },
    ofLast = false, // (the stops are those of the last visit)
    saidLast = false,
    keptAt = -Infinity;
  const kept = boardsHeld({ isOn: () => SEARCH_HISTORY.isOn(), now: nowS }),
    group = new RefreshFlow('nearby', secs),
    boards = questions({ secs, passes, kind: 'nearby' }),
    ownClock = () => Math.abs(nowMs() - Date.now()) > 60_000;
  function showLast() {
    if (ownClock()) return;
    stops = kept.last().map(({ id, name, ll }) => ({ id, name, ll, dist: 0 }));
    if (stops.length) [phase, ofLast] = ['shown', true];
  }
  function dropLast() {
    if (!ofLast) return;
    for (const s of stops) kept.drop(s.id);
    [stops, phase, ofLast] = [[], 'loading', false];
    draw();
  }
  const forget = () => (kept.forget(), dropLast());
  SEARCH_HISTORY.KEY.onChange(() => !SEARCH_HISTORY.count() && forget());
  SETTINGS.onChange((patch) => patch.searchHistory === false && forget());
  function keep() {
    if (ownClock() || secs() - keptAt < KEEP_EVERY_S) return;
    keptAt = secs();
    kept.save(stops);
  }
  showLast();
  const timetable = () => stops.some((s) => kept.of(s.id)?.departures.some((d) => d.isPlanOnly));
  /** A lost fix keeps the previous stops. The rule decides whether the area or age warrants a refresh. */
  async function refresh(ll: LngLat | null, within: number | null = null, { force = false, back = false } = {}) {
    const near = ll ?? at,
      reach = ll ? within : circle;
    if (!near) return;
    const request = group.start({
      force,
      back,
      missing: stops.some((s) => boards.isFailing(s.id)),
      distance: at ? distM(at, near) : undefined,
      precisionChanged: (reach == null) !== (circle == null),
      timetable: timetable(),
    });
    if (!request) return;
    boards.cancel();
    [at, circle, active] = [near, reach, request.signal];
    if (!stops.length && phase !== 'loading' && request.moved) (phase = 'loading'), draw();
    await startPlatforms(!force);
    if (request.signal.aborted) return;
    if (!PLATFORMS.size) {
      group.cancel();
      return;
    }
    stops = nearestStops(near, 3, reach == null ? NEAR_M : Math.min(reach, FARTHEST_M)).map((id) => {
      const st = PLATFORMS.get(id)!,
        recent = kept.of(id) ? null : KANTE_BOARD.recentSnapshot(id, st);
      if (recent) kept.put(id, { departures: recent.rows, at: recent.at / 1000 });
      const [dist, ll] = st.edges
        .map((e): [number, LngLat] => [distM(near, e.ll), e.ll])
        .reduce((a, b) => (b[0] < a[0] ? b : a));
      return { id, name: st.name, ll, dist };
    });
    if (request.moved) keptAt = -Infinity;
    ofLast = false;
    phase = stops.length ? 'shown' : 'noStops';
    draw();
    await Promise.all(stops.map(ask));
    if (!request.finish(true)?.replace) return;
    keep();
    restsOverMap();
    kept.trim(stops);
  }
  async function ask(s: Stop) {
    const request = active,
      era = kept.era();
    const got = await boards.ask(
      s.id,
      (signal) => KANTE_BOARD.load(s.id, PLATFORMS.get(s.id)!, null, signal),
      () => kept.era() === era && SEARCH_HISTORY.isOn() && !ownClock(),
    );
    if (!request || request.aborted) return;
    if (got) kept.put(s.id, { departures: got.answer, at: nowS() }, got.store ? era : undefined);
    draw();
    if (!got) wake();
  }
  function rowOf(s: Stop, d: BoardDeparture, now: number, stale: boolean) {
    const min = minutesTo(d.time / 1000, now),
      live = d.live && !d.isPaused && !d.cancelled && !stale,
      planned = platformChanged(d.plannedLabel, d.label) ? d.plannedLabel : null,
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
    const shown = boardShown(kept.of(s.id), boards.isSaid(s.id, online()), now),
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
        : shown.list.some((d) => d.isPaused)
          ? [note('Live updates paused')]
          : shown.list.some((d) => d.isPlanOnly)
            ? [note('Timetable only, no live data')]
            : []),
    ];
  }
  const openStop = (id: string) => runApp((a) => void a.openBoardById(id));
  function draw() {
    const now = nowS();
    // (of the last visit, only what still tells something: without a place none of it is asked for again)
    if (ofLast && !(stops = kept.telling(stops)).length) [phase, ofLast] = ['loading', false];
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
      if (where.is === 'rough' && (circle != null || !at || distM(at, where.at) > where.within))
        return refresh(where.at, where.within, { back });
      return refresh(here, null, { back });
    },
    close: () => {
      group.cancel();
      boards.cancel();
    },
    again: () => (boards.forget(), refresh(null, null, { force: true })),
    next: () =>
      Math.min(
        active && !active.aborted ? (group.view({ timetable: timetable() })?.wait ?? Infinity) : Infinity,
        online() ? boards.next(stops.map((s) => s.id)) : Infinity,
      ),
    goes: () =>
      stops.flatMap((s) => ((b) => (b ? boardNext(b, nowS()) : []))(kept.of(s.id))).map((d) => d.time / 1000 + GRACE_S),
  };
}
