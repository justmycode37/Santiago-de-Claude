// The last way home of the evening: a line in the home sheet and in an open journey, and a warning when it is near.
import { mk } from '../dom.ts';
import { KANTE } from '../engine.ts';
import { KanteJourney, rideLegs, type Journey } from '../engine-journey.ts';
import { distM } from '../geo.ts';
import { speedOf } from '../gps-filter.ts';
import { eveningOf, lastConnection } from '../last-connection.ts';
import { nowMs } from '../now.ts';
import { homeReminder, quietAtHome } from '../reminders.ts';
import { SAVED_PLACES, type SavedPlace } from '../saved-places.ts';
import { SETTINGS } from '../settings.ts';
import { swissHm, swissParts } from '../swiss-time.ts';
import { showToast } from '../toast.ts';
import { hereLately, recentFixList, userLngLat, whenLocated } from './geo-core.ts';
import { kIcon } from './kicon.ts';
import { journey } from './state.ts';
import { getAppActions, runApp } from './app-bridge.ts';
const fmtTime = (t: number) => (Number.isFinite(t) ? swissHm(t) : '--:--');
const journeyEnd = () => {
  const last = journey.steps.at(-1);
  return last?.type === 'arrive' && last.time != null ? last.time : journey.conn!.t1;
};
interface Asked {
  from: LngLat;
  key: string;
  at: number;
  down: boolean;
  last: Journey | null;
}
const TICK_MS = 10_000,
  AGAIN_MS = 10 * 60_000,
  SOON_MS = 60_000,
  NEAR_M = 500,
  FRESH_MS = 90_000;
const S = {
  here: null as Asked | null,
  there: null as Asked | null,
  told: { leave: 0, ride: 0 },
  soughtAt: 0,
  shown: '',
};
const nearHome = (at: LngLat, home: SavedPlace) => distM(at, home.p.ll) < NEAR_M;
/** The home sheet's line; hidden while there is nothing to say. */
export const lastWay = Object.assign(mk('button', 'home-last'), { type: 'button', hidden: true });
const rideAt = (j: Journey) => (rideLegs(j)[0]?.from?.dep ?? j.dep) * 1000;
/** What is known now of the last way home from `from`, asked for in the background: again after 500 m or 10 min, from the warning on after 1 min (delays). */
function lastFrom(
  slot: 'here' | 'there',
  from: LngLat,
  date: string,
  home: SavedPlace,
  then: () => void,
): Journey | null {
  const was = S[slot],
    key = JSON.stringify([date, home.id, KanteJourney.options()]),
    same = was?.key === key && distM(was.from, from) < NEAR_M;
  if (same) {
    const refresh = was.last && homeReminder(was.last.t0 / 1000, rideAt(was.last) / 1000, nowMs() / 1000)?.refresh;
    if (Math.abs(Date.now() - was.at) < (was.down ? SOON_MS : refresh ? refresh * 1000 : AGAIN_MS)) return was.last;
  }
  const known = same ? was.last : null,
    now: Asked = (S[slot] = { from, key, at: Date.now(), down: false, last: known });
  void lastConnection(from, { lngLat: home.p.ll, kanteId: home.p.kanteId }, date)
    .then(
      ({ last, walk }) => {
        now.last = walk && walk.durationS <= SETTINGS.prefs().maxWalkMin * 60 ? null : last;
      },
      (e) => {
        now.down = KANTE.failure(e) === 'down';
      },
    )
    .then(() => S[slot] === now && now.last?.t0 !== known?.t0 && then());
  return now.last;
}
/** From the destination of the journey on show, if it gets there in the evening; `late`: that one has left by then. */
export function wayBack(): { t: number; late: boolean } | null {
  const home = SAVED_PLACES.get('home'),
    { dest, conn } = journey,
    end = conn ? journeyEnd() : 0,
    date = conn && eveningOf(end);
  const last =
    home && dest && date && !nearHome(dest.lngLat, home)
      ? lastFrom('there', dest.lngLat, date, home, () => getAppActions()?.queueSheet())
      : null;
  return last && { t: last.t0, late: last.t0 < end };
}
/** From the positions: the phone's own speed is 0 at each stop of a tram. */
const ridingMps = () =>
  speedOf(
    recentFixList()
      .filter((f) => Date.now() - f.t < FRESH_MS)
      .map((f) => ({ ...f, speed: null })),
  ) ?? 0;
function fromHere(now: number): Journey | null {
  const home = SAVED_PLACES.get('home'),
    date = eveningOf(now),
    here = hereLately();
  if (!home || !date) return null;
  if (!here && userLngLat && Date.now() - S.soughtAt > AGAIN_MS) {
    // (a still phone may send none by itself; the first one is the planner's to wait for)
    S.soughtAt = Date.now();
    void whenLocated().then(tick);
  }
  if (!here) return null;
  const { dest } = journey,
    following = document.body.classList.contains('following') && !!journey.conn && now <= journeyEnd();
  if (quietAtHome(distM(here, home.p.ll), dest ? distM(dest.lngLat, home.p.ll) : null, ridingMps(), following))
    return null;
  return lastFrom('here', here, date, home, tick);
}
function tick() {
  if (document.hidden) return;
  const now = nowMs(),
    last = fromHere(now),
    ride = last ? rideAt(last) : 0,
    reminder = last && homeReminder(last.t0 / 1000, ride / 1000, now / 1000, { told: S.told }),
    near = !reminder?.gone && reminder?.minutes != null;
  const text = !last
    ? ''
    : reminder?.gone
      ? `Left at ${fmtTime(ride)}`
      : reminder?.minutes == null
        ? `Leave by ${fmtTime(last.t0)}`
        : reminder.minutes
          ? `Leave in ${reminder.minutes} min`
          : 'Time to leave';
  if (text !== S.shown) {
    S.shown = text;
    lastWay.hidden = !text;
    lastWay.replaceChildren(
      kIcon('shelter', 18),
      mk('span', null, 'Last way home'),
      mk('b', near ? 'near' : null, text),
    );
  }
  if (!last || !reminder) return;
  S.told = reminder.told;
  if (reminder.news === 'left')
    showToast(`The last way home has already left, at ${fmtTime(ride)}`, 10_000, { label: 'Show', run: open });
  if (reminder.news === 'by')
    showToast(`Last way home: leave by ${fmtTime(last.t0)}`, 10_000, { label: 'Show', run: open });
}
/** Now's page draws its own line: when to leave and when the first ride does (s), or nothing to say. */
export const lastWayHome = () => ((j) => j && { leave: j.t0 / 1000, ride: rideAt(j) / 1000 })(fromHere(nowMs()));
function open() {
  const home = SAVED_PLACES.get('home'),
    here = hereLately(),
    known = S.here;
  if (!home) return;
  SETTINGS.close();
  const { title, sub, ll, kanteId } = home.p;
  // (a few streets further on since: that much earlier, at a slow 1 m/s, or it would be missed)
  const start = known?.last
      ? homeReminder(known.last.t0 / 1000, rideAt(known.last) / 1000, nowMs() / 1000, {
          moved: here ? distM(known.from, here) : 0,
        })?.start
      : null,
    at = start == null ? 0 : start * 1000,
    { date, time } = swissParts(at);
  runApp((a) => {
    a.closeBoard();
    if (!a.startHere()) return;
    a.showDestinationJourney({ title, subtitle: sub, lngLat: ll, kanteId }, true, undefined, {
      query: start != null ? { mode: 'dep', date, time, at } : { mode: 'dep', date: '', time: '' },
    });
  });
}
export const openLastWay = () => open();
export function start() {
  lastWay.addEventListener('click', open);
  SAVED_PLACES.KEY.onChange(() => {
    tick();
    getAppActions()?.queueSheet();
  });
  document.addEventListener('visibilitychange', () => {
    S.soughtAt = 0;
    tick();
  });
  setInterval(tick, TICK_MS);
  tick();
}
