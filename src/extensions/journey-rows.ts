// What the ski and bike add-ons' rows above the journey list ('journey.optionRows': Ski down and Ski there, Ride down
// and Ride there) read of the journeys: which arrives first, their lines, where and when their last ride gets off.
import { connBroken, connEnd, rideCancelled } from '../app/sheet-content.ts';
import { chainIcon, kBadge } from '../app/sheet.ts';
import { liveMs } from '../app/journey-steps.ts';
import type { Journey, JourneyOptions } from '../engine-journey.ts';
import { AlertKind, WalkKind, ll } from '../kante-api.ts';
import { swissParts } from '../swiss-time.ts';

/** To the next whole minute (an arrival with seconds is that minute's end). */
export const upMin = (t: number) => Math.ceil(t / 60_000) * 60_000;
/** Not cancelled (as planned, or by its trips' live data), and no change missed (by the live times, as its row's "Missed"
 *  has it, the ride on from a via after the stay too, or by the engine). */
const sound = (c: Journey) => !rideCancelled(c) && !connBroken(c)
  && !(c.alerts || []).some((a) => a.kind === AlertKind.MISSED_CONNECTION || a.kind === AlertKind.CANCELLED);
/** Of these journeys (`ok`: of these only), the one that arrives first, by the live times, of those sound that leave at
 *  `at` or later (on foot all the way: leaving at `at`, at any time), and when it arrives, ms. */
export function firstIn(on: JourneyOptions, at: number, ok: (c: Journey) => boolean = () => true) {
  const arr = (c: Journey) => (c === on.walk ? at + c.t1 - c.t0 : connEnd(c));
  const c = [...on.list.filter((c) => c.t0 >= at), ...(on.walk ? [on.walk] : [])].filter((c) => sound(c) && ok(c)).sort((a, b) => arr(a) - arr(b))[0];
  return c ? { c, arr: arr(c) } : null;
}
/** The journey's lines as badges ("on foot" for none). */
export function badges(c: Journey): (string | Node)[] {
  const b = c.parts.flatMap((p) => (p.type === 'ride' ? [kBadge(p.line, null, chainIcon(p.line))] : []));
  return b.length ? b : ['on foot'];
}
/** The station a journey's last ride gets off at. */
export const lastStop = (c: Journey) => c.parts.flatMap((p) => (p.type === 'ride' ? [p.to] : [])).at(-1) ?? null;
/** When a journey's last ride gets there (the live time) and any stay at a via there is over (the walks after the ride
 *  wait for it: JourneyWalk.waitS), ms: where the trip to the station ends, the way on skis or by bike timed from its
 *  stop. A via place walked to and back from after the ride: the journey's own end, those walks in. */
export function rideEnd(c: Journey) {
  const tail = c.parts.slice(c.parts.findLastIndex((p) => p.type === 'ride') + 1), t = liveMs(lastStop(c), 'arr');
  if (t == null || tail.some((p) => p.type === 'walk' && p.kind === WalkKind.TO_VIA)) return connEnd(c);
  return t + tail.reduce((s, p) => s + (p.type === 'walk' ? p.waitS || 0 : 0), 0) * 1000;
}
/** A stop's platform as a key (its position). */
export const quayKey = (q: { pos?: Parameters<typeof ll>[0] }) => ll(q.pos).join();
/** Whether `ms` is in ski season, December to April, by its Swiss date: with both add-ons on, the ski rows are offered
 *  only then and the bike rows only outside it (May to November). */
export const skiSeason = (ms: number) => { const m = swissParts(ms).month; return m === 12 || m <= 4; };
