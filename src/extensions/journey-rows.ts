import { connEnd, rideCancelled } from '../app/sheet-content.ts';
import { chainIcon, kBadge } from '../app/sheet.ts';
import { liveMs } from '../app/journey-steps.ts';
import type { Journey, JourneyOptions } from '../engine-journey.ts';
import { AlertKind, ll } from '../kante-api.ts';
import { swissParts } from '../swiss-time.ts';

export const upMin = (t: number) => Math.ceil(t / 60_000) * 60_000;
const sound = (c: Journey) => !rideCancelled(c)
  && !(c.alerts || []).some((a) => a.kind === AlertKind.MISSED_CONNECTION || a.kind === AlertKind.CANCELLED);

export function firstIn(on: JourneyOptions, at: number, ok: (c: Journey) => boolean = () => true) {
  const arr = (c: Journey) => (c === on.walk ? at + c.t1 - c.t0 : connEnd(c));
  const c = [...on.list.filter((x) => x.t0 >= at), ...(on.walk ? [on.walk] : [])].filter((x) => sound(x) && ok(x)).sort((a, b) => arr(a) - arr(b))[0];
  return c ? { c, arr: arr(c) } : null;
}
export function badges(c: Journey): (string | Node)[] {
  const b = c.parts.flatMap((p) => (p.type === 'ride' ? [kBadge(p.line, null, chainIcon(p.line))] : []));
  return b.length ? b : ['on foot'];
}
export const lastStop = (c: Journey) => c.parts.flatMap((p) => (p.type === 'ride' ? [p.to] : [])).at(-1) ?? null;
export const rideEnd = (c: Journey) => liveMs(lastStop(c), 'arr') ?? connEnd(c);
export const quayKey = (q: { pos?: Parameters<typeof ll>[0] }) => ll(q.pos).join();
export const skiSeason = (ms: number) => { const m = swissParts(ms).month; return m === 12 || m <= 4; };
