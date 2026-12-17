import type { Lift } from './route.ts';

export interface RadarResort { id: string; country: string; name: string; location: { lat: number; lon: number }; linked_area?: string | null }
export interface RadarLift { name: string; type: string; status: string; capacity_per_hour?: number | null }

export function resortsFor(areaId: string, box: [number, number, number, number], resorts: RadarResort[]) {
  const dLat = 2000 / 111_195, dLon = dLat / Math.cos(((box[1] + box[3]) / 2) * Math.PI / 180);
  return resorts.filter(({ linked_area, country, location: { lat, lon } }) => linked_area === areaId || country === 'ch'
    && lon >= box[0] - dLon && lon <= box[2] + dLon && lat >= box[1] - dLat && lat <= box[3] + dLat);
}

const GENERIC = new Set(('bahn lift skilift sessellift sesselbahn gondelbahn gondel seilbahn luftseilbahn pendelbahn '
  + 'standseilbahn kabinenbahn funicular funi chairlift chair gondola cable car telesiege telecabine teleski '
  + 'telepherique tbar t bar de du la le les des d l und the').split(' '));
const KINDS: Record<string, string[]> = {
  chairlift: ['chair_lift'], drag_lift: ['drag_lift', 't-bar', 'j-bar', 'platter', 'rope_tow'],
  gondola: ['gondola', 'mixed_lift'], cable_car: ['cable_car'], funicular: ['funicular'],
};
const CLASS: Record<string, string> = {
  drag_lift: 'drag', 't-bar': 'drag', 'j-bar': 'drag', platter: 'drag', rope_tow: 'drag', magic_carpet: 'carpet', carpet: 'carpet',
  chair_lift: 'air', chairlift: 'air', gondola: 'air', mixed_lift: 'air', cable_car: 'air', funicular: 'rail',
};
const ROMAN: Record<string, string> = { i: '1', ii: '2', iii: '3', iv: '4' };
const words = (name: string) => new Set(name.toLowerCase().normalize('NFKD').replace(/[\u0300-\u036f]/g, '')
  .replace(/^[^•]{1,5}•/, '').split(/[^a-z0-9]+/).filter((w) => w && !GENERIC.has(w)).map((w) => /^\d+$/.test(w) ? String(+w) : ROMAN[w] ?? w));
const numbers = (ws: Set<string>) => [...ws].filter((w) => /^\d+$/.test(w)).sort().join();

export function matchLifts(ours: Lift[], theirs: RadarLift[]): number[] {
  const tw = theirs.map((t) => words(t.name)), pairs: { i: number; j: number; key: number[] }[] = [];
  ours.forEach((o, i) => {
    if (!o.n || o.j) return;
    const ow = words(o.n), on = numbers(ow);
    tw.forEach((w, j) => {
      const tn = numbers(w);
      if (on && tn && on !== tn) return;
      const both = [...ow].filter((x) => w.has(x)).length, dice = 2 * both / (ow.size + w.size);
      const kind = +!!KINDS[theirs[j].type]?.includes(o.k), a = CLASS[o.k], b = CLASS[theirs[j].type];
      if (dice >= .6 && !(a && b && a !== b)) pairs.push({ i, j, key: [both / Math.min(ow.size, w.size), kind, dice] });
    });
  });
  pairs.sort((a, b) => b.key[0] - a.key[0] || b.key[1] - a.key[1] || b.key[2] - a.key[2]);
  const out = ours.map(() => -1), used = new Set<number>();
  for (const { i, j } of pairs) {
    if (out[i] < 0 && !used.has(j)) {
      out[i] = j;
      used.add(j);
    }
  }
  for (let again = true; again;) {
    again = false;
    ours.forEach((o, i) => {
      const from = o.j && out[i] < 0 ? ours.findIndex((q) => q.n === o.n && q.k === o.k && q.c.at(-1)!.join() === o.c[0].join()) : -1;
      if (from >= 0 && out[from] >= 0) {
        out[i] = out[from];
        again = true;
      }
    });
  }
  return out;
}

export const STALE_MS = 12 * 3_600_000;
export const isFresh = (updated: unknown, now = Date.now()) => typeof updated === 'string' && now - Date.parse(updated) < STALE_MS;
export const RADAR_TTL = 3_600_000;
export const RETRY_MS = 5 * 60_000;
export const keepUntil = (now: number, updated: string[] | null) =>
  updated ? Math.min(now + RADAR_TTL, ...updated.map((u) => Date.parse(u) + STALE_MS)) : now + RETRY_MS;

const PEAK_MIN: Record<string, number> = {
  cable_car: 12, gondola: 10, mixed_lift: 10, funicular: 10, chair_lift: 7,
  drag_lift: 4, 't-bar': 4, 'j-bar': 4, platter: 4, rope_tow: 1, magic_carpet: 1,
};
const DAY: [number, number][] = [
  [8.25, .3], [9, .9], [10, 1], [10.5, .8], [11.5, .4], [12.5, .2], [13.5, .5], [14, .55], [15, .3], [16.5, .1],
];
const ZURICH = new Intl.DateTimeFormat('en-GB', {
  timeZone: 'Europe/Zurich', weekday: 'short', month: 'numeric', day: 'numeric', hour: 'numeric', minute: 'numeric', hourCycle: 'h23',
});

export function estimateWait(kind: string, when: Date): number {
  const p = Object.fromEntries(ZURICH.formatToParts(when).map((x) => [x.type, x.value]));
  const h = +p.hour + +p.minute / 60, month = +p.month, day = +p.day;
  if (h < DAY[0][0] || h > DAY.at(-1)![0]) return 0;
  const k = DAY.findIndex(([t]) => t >= h), [t1, f1] = DAY[k], [t0, f0] = DAY[Math.max(0, k - 1)];
  const share = t1 === t0 ? f1 : f0 + (f1 - f0) * (h - t0) / (t1 - t0);
  const peak = month === 2 || (month === 12 && day >= 24) || (month === 1 && day <= 6);
  const m = (PEAK_MIN[kind] ?? 5) * share * (p.weekday === 'Sat' || p.weekday === 'Sun' ? 1.6 : 1) * (peak ? 1.4 : 1);
  return Math.min(25, Math.max(1, Math.round(m)));
}
