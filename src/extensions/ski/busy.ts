// The ski add-on's lift busyness (docs/ski.md): which lifts are open, from LiftRadar (https://liftradar.eu, CC BY 4.0,
// from infosnow; it says only open or closed, about three times a day), and how long the wait at each one probably is.
// There is no public wait-time feed in Switzerland, so the waits are our own estimate. No DOM, so
// tools/test_ski_busy.mts imports it.
import type { Lift } from './route.ts';

export interface RadarResort {
  id: string; country: string; name: string; location: { lat: number; lon: number }; linked_area?: string | null;
}
export interface RadarLift { name: string; type: string; status: string; capacity_per_hour?: number | null }

/** How far outside an area's box a resort's point may be: LiftRadar puts it at the village or the main base. */
const NEAR_M = 2000;

/** The LiftRadar resorts of one of our ski areas: linked_area === areaId, or (Swiss) location inside the box widened
 *  by ~2 km. */
export function resortsFor(areaId: string, box: [number, number, number, number], resorts: RadarResort[]) {
  const dLat = NEAR_M / 111_195, dLon = dLat / Math.cos(((box[1] + box[3]) / 2) * Math.PI / 180);
  return resorts.filter(({ linked_area, country, location: { lat, lon } }) => linked_area === areaId || country === 'ch'
    && lon >= box[0] - dLon && lon <= box[2] + dLon && lat >= box[1] - dLat && lat <= box[3] + dLat);
}

/** Words that say what a lift is, not which one: names in OSM and LiftRadar differ most in these. 'express' stays,
 *  it is part of proper names (Matterhorn-Express, Hublot-Express). */
const GENERIC = new Set(('bahn lift skilift sessellift sesselbahn gondelbahn gondel seilbahn luftseilbahn pendelbahn'
  + ' standseilbahn kabinenbahn funicular funi chairlift chair gondola cable car telesiege telecabine teleski'
  + ' telepherique tbar t bar de du la le les des d l und the').split(' '));
/** Their lift types, as our OSM aerialway kinds. */
const KINDS: Record<string, string[]> = {
  chairlift: ['chair_lift'], drag_lift: ['drag_lift', 't-bar', 'j-bar', 'platter', 'rope_tow'],
  gondola: ['gondola', 'mixed_lift'], cable_car: ['cable_car'], funicular: ['funicular'],
};
/** Dragged, a carpet, aerial or on rails: the same name in two of these is two lifts (a platter and the magic carpet
 *  beside it). */
const CLASS: Record<string, string> = {
  drag_lift: 'drag', 't-bar': 'drag', 'j-bar': 'drag', platter: 'drag', rope_tow: 'drag', magic_carpet: 'carpet', carpet: 'carpet',
  chair_lift: 'air', chairlift: 'air', gondola: 'air', mixed_lift: 'air', cable_car: 'air', funicular: 'rail',
};
/** The least Dice overlap of two names' words that is the same lift: 'Zermatt - Furi' and 'Zermatt - Furi
 *  (Matterhorn-Express)' share 2 of 2 + 4 words (.67), 'Furi - Trockener Steg' and 'Zermatt - Furi' 1 of 3 + 2 (.4). */
const MIN_DICE = .6;

/** Roman numbers as lift names use them (Stand-Xpress I and II); 'v' and 'x' stay words. */
const ROMAN: Record<string, string> = { i: '1', ii: '2', iii: '3', iv: '4' };
const words = (name: string) => new Set(name.toLowerCase().normalize('NFKD').replace(/[\u0300-\u036f]/g, '')
  .replace(/^[^•]{1,5}•/, '') // their ref: 'P1 •', '3S •'
  .split(/[^a-z0-9]+/).filter((w) => w && !GENERIC.has(w)).map((w) => /^\d+$/.test(w) ? String(+w) : ROMAN[w] ?? w));
/** A name's numbers ('Plateau Rosa 3': '3'): two names that both have them and differ are two lifts. */
const numbers = (ws: Set<string>) => [...ws].filter((w) => /^\d+$/.test(w)).sort().join();

/** For each of our lifts, the index in `theirs` of the same lift, or -1. */
export function matchLifts(ours: Lift[], theirs: RadarLift[]): number[] {
  const tw = theirs.map((t) => words(t.name));
  const pairs: { i: number; j: number; key: number[] }[] = [];
  ours.forEach((o, i) => {
    if (!o.n || o.j) return;
    const ow = words(o.n), on = numbers(ow);
    tw.forEach((w, j) => {
      const tn = numbers(w);
      if (on && tn && on !== tn) return;
      const both = [...ow].filter((x) => w.has(x)).length, dice = 2 * both / (ow.size + w.size);
      // all of the shorter name first (their parenthesised proper names do not count against them), then the kind
      const kind = +!!KINDS[theirs[j].type]?.includes(o.k), a = CLASS[o.k], b = CLASS[theirs[j].type];
      if (dice >= MIN_DICE && !(a && b && a !== b)) pairs.push({ i, j, key: [both / Math.min(ow.size, w.size), kind, dice] });
    });
  });
  pairs.sort((a, b) => b.key[0] - a.key[0] || b.key[1] - a.key[1] || b.key[2] - a.key[2]);
  const out = ours.map(() => -1), used = new Set<number>();
  for (const { i, j } of pairs) if (out[i] < 0 && !used.has(j)) { out[i] = j; used.add(j); }
  // a piece that goes on from another of the same lift (j) is that lift
  for (let again = true; again;) {
    again = false;
    ours.forEach((o, i) => {
      const from = o.j && out[i] < 0 ? ours.findIndex((q) => q.n === o.n && q.k === o.k && q.c.at(-1)!.join() === o.c[0].join()) : -1;
      if (from >= 0 && out[from] >= 0) { out[i] = out[from]; again = true; }
    });
  }
  return out;
}

/** How old a resort's open-or-closed may be: LiftRadar reads infosnow about three times a day, and has gone a day
 *  without (11–12 December 2026); yesterday's closed lift may run today. */
export const STALE_MS = 12 * 3_600_000;
/** Whether LiftRadar's `updated_at` is recent enough to show and to route by (no time, or a bad one: not). */
export const isFresh = (updated: unknown, now = Date.now()) => typeof updated === 'string' && now - Date.parse(updated) < STALE_MS;

export const RADAR_TTL = 3_600_000; // LiftRadar asks for at most one read an hour
/** How long after a read that failed it is tried again (not at every pan of the map while LiftRadar is down). */
export const RETRY_MS = 5 * 60_000;
/** Until when a read of an area's lifts is kept, ms: an hour, and no longer than its oldest resort's status is fresh
 *  (`updated`: each fresh resort's `updated_at`); null, a read that failed: 5 min. */
export const keepUntil = (now: number, updated: string[] | null) =>
  updated ? Math.min(now + RADAR_TTL, ...updated.map((u) => Date.parse(u) + STALE_MS)) : now + RETRY_MS;

/** The wait at a lift's busiest (a weekday morning out of the holidays), minutes: big cabins fill from one crowd at the
 *  valley station, chairs load all the time, drags faster still. */
const PEAK_MIN: Record<string, number> = {
  cable_car: 12, gondola: 10, mixed_lift: 10, funicular: 10, chair_lift: 7,
  drag_lift: 4, 't-bar': 4, 'j-bar': 4, platter: 4, rope_tow: 1, magic_carpet: 1,
};
/** The day, [hour, share of the peak]: open 08:15–16:30, everyone up at 9–10:30, empty at lunch, a smaller rise
 *  after. */
const DAY: [number, number][] = [
  [8.25, .3], [9, .9], [10, 1], [10.5, .8], [11.5, .4], [12.5, .2], [13.5, .5], [14, .55], [15, .3], [16.5, .1],
];
const ZURICH = new Intl.DateTimeFormat('en-GB', {
  timeZone: 'Europe/Zurich', weekday: 'short', month: 'numeric', day: 'numeric',
  hour: 'numeric', minute: 'numeric', hourCycle: 'h23',
});

/** Estimated wait at a lift, minutes (0 when the lifts are shut for the day), at `when` (judge the hour/weekday in
 *  Europe/Zurich time via Intl, not the device zone). */
export function estimateWait(kind: string, when: Date): number {
  // shortcut: a heuristic with no live gate counts (LiftRadar has only open/closed), upgrade if a resort exposes queues
  const p = Object.fromEntries(ZURICH.formatToParts(when).map((x) => [x.type, x.value]));
  const h = +p.hour + +p.minute / 60, month = +p.month, day = +p.day;
  if (h < DAY[0][0] || h > DAY[DAY.length - 1][0]) return 0;
  const k = DAY.findIndex(([t]) => t >= h), [t1, f1] = DAY[k], [t0, f0] = DAY[Math.max(0, k - 1)];
  const share = t1 === t0 ? f1 : f0 + (f1 - f0) * (h - t0) / (t1 - t0);
  // Swiss sports holidays fill February; Christmas to Epiphany everyone is on the slopes
  const peak = month === 2 || (month === 12 && day >= 24) || (month === 1 && day <= 6);
  const m = (PEAK_MIN[kind] ?? 5) * share * (p.weekday === 'Sat' || p.weekday === 'Sun' ? 1.6 : 1) * (peak ? 1.4 : 1);
  return Math.min(25, Math.max(1, Math.round(m)));
}
