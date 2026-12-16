// Live trip sharing ("Follow my trip", docs/live-share.md): the part that touches nothing of the page, so the tests
// import it as it is. The traveller's phone works out where they are on the journey it follows and sends it to the
// Kante engine (CreateLiveShare, UpdateLiveShare: kante/engine/crates/server/src/liveshares.rs) in a few words: which
// ride, the last stop passed, the times. The people with the link read it back (GetLiveShare). src/app/live-share-ui.ts
// is the page's part: the button, the sheet that says what is shared, the chip, and the card of the one following.
import { LivePhase, coord, type LiveProgressSchema, type LiveShare } from './kante-api.ts';
import type { MessageInitShape } from '@bufbuild/protobuf';

/** A progress as the engine takes it (LiveProgress, every field optional). */
export type LiveProgressInit = MessageInitShape<typeof LiveProgressSchema>;

/** A live share's link in the app: '#live=' and the engine's 12 characters (a shared journey's '#s=' has 10). */
export const liveShareId = (hash: string) => /^#live=([0-9A-Za-z]{12})$/.exec(hash)?.[1] || null;

/** The link to a live share: the engine's /s/<id> page when that leads to this app (`app`, which the engine names),
 *  else this page itself with '#live=' (a development copy, which the engine's page would not reach). */
export function liveShareUrl(page: string, app: string, engine: string, id: string): string {
  const url = new URL(page);
  if (url.origin + url.pathname === app) return `${engine}/s/${id}`;
  url.hash = 'live=' + id; // (its ?kante= stays: the engine the share is kept on)
  return url.href;
}

/** An update at most this often while nothing but the times changes … */
export const MIN_GAP_MS = 30_000;
/** … and at least this often, so "updated 1 min ago" stays true while the phone is on. */
export const HEARTBEAT_MS = 60_000;
/** A new step (boarded, a stop passed, off) goes at once, but no sooner than the engine takes one (10 s). */
export const STEP_GAP_MS = 12_000;
/** A share ends by itself this long after the arrival … */
export const AFTER_ARRIVAL_MS = 30 * 60_000;
/** … and this long after it started at the latest (the engine's own limits: liveshares.rs). */
export const MAX_LIFE_MS = 12 * 3_600_000;
/** The one following asks again this often while the page is in sight (never while it is hidden). */
export const POLL_MS = 20_000;
/** The traveller's own arrival is believed while their last update is younger than this; after it, the engine's. */
export const STALE_MS = 2 * 60_000;
/** A shared position is rounded to this many degrees (some 500 m), here and again by the engine. */
export const NEAR_STEP = 0.005;
const MAX_TEXT = 120;

/** Where the traveller is on the journey, as the page reads it from the journey it follows (live-share-ui.ts). */
export interface LiveWhere {
  /** On foot (to a stop, between rides, to the destination), on a ride, or there. */
  phase: 'walking' | 'onboard' | 'arrived';
  /** The ride they are on or going to (0 the first; the number of rides after the last). */
  ride: number;
  /** On board: the last stop passed, its place in the ride's stops (0 where they boarded), and its name. */
  lastStopIndex?: number | null;
  lastStop?: string;
  /** Where they are heading next: the next stop, the stop of the next ride, the destination. */
  nextStop?: string;
  /** When they get there, ms: expected (live), as planned. */
  arrMs: number | null;
  aimedArrMs: number | null;
  /** From the last ride's arrival to the destination, ms (the last walk). */
  tailMs?: number;
  /** Where the phone is: sent only when the traveller chose to share it, and then only roughly. */
  near?: LngLat | null;
}

/** A position to NEAR_STEP (about 500 m): never more precise than that leaves the phone. */
export const coarse = (p: LngLat): LngLat => p.map((v) => Math.round(Math.round(v / NEAR_STEP) * NEAR_STEP * 1000) / 1000) as LngLat;

const cut = (s: string | undefined) => (s || '').replace(/\p{Cc}/gu, ' ').trim().slice(0, MAX_TEXT);
const secs = (ms: number | null | undefined) => (ms != null && Number.isFinite(ms) && ms > 0 ? Math.round(ms / 1000) : 0);

/** What is sent of `w`: the phase, the ride and stop, the times in seconds, and a rough position only with `nearOn`. */
export function compactProgress(w: LiveWhere, nearOn: boolean): LiveProgressInit {
  const phase = w.phase === 'arrived' ? LivePhase.ARRIVED : w.phase === 'onboard' ? LivePhase.ON_BOARD : LivePhase.WALKING;
  const near = nearOn && w.near && w.near.every(Number.isFinite) ? coord(coarse(w.near)) : undefined;
  return {
    phase,
    ride: Math.max(0, Math.min(99, Math.floor(w.ride) || 0)),
    lastStopIndex: w.phase === 'onboard' && w.lastStopIndex != null && w.lastStopIndex >= 0 ? Math.min(999, Math.floor(w.lastStopIndex)) : undefined,
    lastStop: w.phase === 'onboard' ? cut(w.lastStop) : '',
    nextStop: w.phase === 'arrived' ? '' : cut(w.nextStop),
    arr: secs(w.arrMs),
    aimedArr: secs(w.aimedArrMs),
    tailS: Math.min(6 * 3600, secs(w.tailMs)),
    near,
  };
}

/** Which step of the trip a progress is at: a new one is sent at once. */
export const stepOf = (p: LiveProgressInit) => `${p.phase ?? 0}|${p.ride ?? 0}|${p.lastStopIndex ?? ''}`;

/** What was sent last: when, at which step, with which arrival (s) and position. */
export interface LiveSent { at: number; step: string; arr: number; near?: string }

/** Whether `p` is to be sent at `now` (ms), after `last`: the first at once; a new step at once (not within 12 s of
 *  the last); a later or earlier arrival, or another rough position, after 30 s; and every 60 s all the same. */
export function shouldSend(last: LiveSent | null, p: LiveProgressInit, now: number): boolean {
  if (!last) return true;
  const gap = now - last.at;
  if (gap >= HEARTBEAT_MS) return true;
  if (stepOf(p) !== last.step) return gap >= STEP_GAP_MS;
  const moved = Math.abs((p.arr || 0) - last.arr) >= 60 || nearKey(p) !== last.near;
  return moved && gap >= MIN_GAP_MS;
}
const nearKey = (p: LiveProgressInit) => (p.near ? `${p.near.latE7},${p.near.lonE7}` : undefined);
/** What `shouldSend()` remembers of a progress sent at `now`. */
export const sentOf = (p: LiveProgressInit, now: number): LiveSent => ({ at: now, step: stepOf(p), arr: p.arr || 0, near: nearKey(p) });

/** When a share started at `startedMs` ends by itself (ms): 30 min after the arrival (the one reported, else the later
 *  of the expected one and now), 12 h after it started at the latest. As the engine has it. */
export function liveEnd(startedMs: number, arrMs: number | null, arrivedMs: number | null, now: number): number {
  const after = arrivedMs ?? Math.max(arrMs ?? 0, now);
  return Math.min(startedMs + MAX_LIFE_MS, after + AFTER_ARRIVAL_MS);
}

/** The arrival to show the one following (s): the traveller's while their last update is fresh, else the engine's
 *  (worked out from the last ride's live times, right while the phone sleeps), else the traveller's last. */
export function etaOf(share: Pick<LiveShare, 'progress' | 'eta' | 'updatedAt'>, nowS: number): { arr: number; aimed: number; by: 'traveller' | 'engine' } | null {
  const p = share.progress, e = share.eta;
  const mine = p && p.arr ? { arr: p.arr, aimed: p.aimedArr, by: 'traveller' as const } : null;
  const fresh = nowS - share.updatedAt <= STALE_MS / 1000;
  if (mine && (fresh || !e)) return mine;
  return e && e.arr ? { arr: e.arr, aimed: e.aimedArr, by: 'engine' } : mine;
}

/** "Arrives 18:42, 3 min late" ("on time", "2 min early"; without a planned time, "Arrives 18:42"). `fmt` writes a
 *  time (ms) as the app does. */
export function etaText(arrS: number, aimedS: number, fmt: (ms: number) => string): string {
  const t = fmt(arrS * 1000);
  if (!aimedS) return `Arrives ${t}`;
  const late = Math.round((arrS - aimedS) / 60);
  return late >= 1 ? `Arrives ${t}, ${late} min late` : late <= -1 ? `Arrives ${t}, ${-late} min early` : `Arrives ${t}, on time`;
}

/** "Updated just now", "Updated 4 min ago", "Updated 2 h ago". */
export function agoText(updatedS: number, nowS: number): string {
  const s = Math.max(0, nowS - updatedS);
  if (s < 45) return 'Updated just now';
  if (s < 3600) return `Updated ${Math.max(1, Math.round(s / 60))} min ago`;
  return `Updated ${Math.round(s / 3600)} h ago`;
}
