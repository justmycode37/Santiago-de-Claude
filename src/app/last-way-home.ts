// The last way home of the evening: a line in the home sheet and in an open journey, and a warning when it is near.
import { mk } from '../dom.ts';
import { KANTE } from '../engine.ts';
import { rideLegs, type Journey } from '../engine-journey.ts';
import { distM } from '../geo.ts';
import { eveningOf, lastConnection } from '../last-connection.ts';
import { nowMs } from '../now.ts';
import { SAVED_PLACES, type SavedPlace } from '../saved-places.ts';
import { SETTINGS } from '../settings.ts';
import { swissParts } from '../swiss-time.ts';
import { showToast } from '../toast.ts';
import { fmtTime, journeyEnd } from './journey-steps.ts';
import { hereLately, takenFix, whenLocated } from './location.ts';
import { kIcon } from './sheet.ts';
import { queueSheet } from './sheet-content.ts';
import { journey } from './state.ts';
import { showDestinationJourney, startHere } from './trip-ends.ts';
interface Asked { from: LngLat; date: string; home: string; at: number; last: Journey | null }
const TICK_MS = 10_000, AGAIN_MS = 10 * 60_000, RETRY_MS = 60_000, WARN_MS = 30 * 60_000, NEAR_M = 500, RIDING_MPS = 5;
const S = { here: null as Asked | null, there: null as Asked | null, told: 0, shown: '' };
const nearHome = (at: LngLat, home: SavedPlace) => distM(at, home.p.ll) < NEAR_M;
/** The home sheet's line; hidden while there is nothing to say. */
export const lastWay = Object.assign(mk('button', 'home-last'), { type: 'button', hidden: true });
/** What is known now of the last way home from `from`, asked for in the background: again after 10 min or 500 m. */
function lastFrom(slot: 'here' | 'there', from: LngLat, date: string, home: SavedPlace, then: () => void): Journey | null {
  const was = S[slot], same = !!was && was.date === date && was.home === home.id && distM(was.from, from) < NEAR_M;
  if (same && Date.now() - was.at < AGAIN_MS) return was.last;
  const now: Asked = S[slot] = { from, date, home: home.id, at: Date.now(), last: same ? was.last : null };
  void lastConnection(from, { lngLat: home.p.ll, kanteId: home.p.kanteId }, date).then(
    ({ last, walk }) => { now.last = walk && walk.durationS <= SETTINGS.prefs().maxWalkMin * 60 ? null : last; },
    (e) => { if (KANTE.failure(e) === 'down') now.at += RETRY_MS - AGAIN_MS; },
  ).then(() => S[slot] === now && then());
  return now.last;
}
/** From the destination of the journey on show, if it gets there in the evening; `late`: that one has left by then. */
export function wayBack(): { t: number; late: boolean } | null {
  const home = SAVED_PLACES.get('home'), { dest, conn } = journey, end = conn ? journeyEnd() : 0, date = conn && eveningOf(end);
  const last = home && dest && date && !nearHome(dest.lngLat, home) ? lastFrom('there', dest.lngLat, date, home, () => queueSheet()) : null;
  return last && { t: last.t0, late: last.t0 < end };
}
function fromHere(now: number): Journey | null {
  const home = SAVED_PLACES.get('home'), date = eveningOf(now), here = hereLately();
  if (!home || !date || !here || nearHome(here, home) || (takenFix()?.speed ?? 0) > RIDING_MPS) return null;
  const { dest } = journey, following = document.body.classList.contains('following');
  if (dest && (nearHome(dest.lngLat, home) || (following && now <= journeyEnd()))) return null; // (on the way: home, or to where it is asked from)
  return lastFrom('here', here, date, home, tick);
}
function tick() {
  if (document.hidden) return;
  const now = nowMs(), last = fromHere(now), left = last ? last.t0 - now : 0, rideAt = last ? (rideLegs(last)[0]?.from?.dep ?? last.dep) * 1000 : 0;
  const gone = rideAt <= now, near = !gone && left <= WARN_MS;
  const text = !last ? '' : gone ? `Left at ${fmtTime(rideAt)}` : left <= 0 ? 'Leave now' : near ? `Leave in ${Math.ceil(left / 60_000)} min` : `Leave by ${fmtTime(last.t0)}`;
  if (text !== S.shown) {
    S.shown = text;
    lastWay.hidden = !text;
    lastWay.replaceChildren(kIcon('shelter', 18), mk('span', null, 'Last way home'), mk('b', near ? 'near' : null, text));
  }
  if (!last || !near || left <= 0 || last.t0 <= S.told + WARN_MS) return;
  S.told = last.t0;
  showToast(`Last way home: leave by ${fmtTime(last.t0)}`, 10_000, { label: 'Show', run: open });
}
function open() {
  const home = SAVED_PLACES.get('home'), t = S.here?.last?.t0 ?? 0, { date, time } = swissParts(t);
  if (!home) return;
  startHere();
  const { title, sub, ll, kanteId } = home.p;
  showDestinationJourney({ title, subtitle: sub, lngLat: ll, kanteId }, true, undefined,
    { query: t > nowMs() ? { mode: 'dep', date, time, at: t } : { mode: 'dep', date: '', time: '' } });
}
export function start() {
  lastWay.addEventListener('click', open);
  SAVED_PLACES.KEY.onChange(tick);
  document.addEventListener('visibilitychange', tick);
  setInterval(tick, TICK_MS);
  void whenLocated().then(tick);
}
