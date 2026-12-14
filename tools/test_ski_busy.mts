// Tests for the ski add-on's lift busyness (src/extensions/ski/busy.ts): OSM lifts matched to LiftRadar's by name and
// kind, the LiftRadar resorts of a ski area, and the estimated waits by hour, weekday and lift.
// Offline; exit code 1 on any failure.
//
//   node tools/test_ski_busy.mts
import { matchLifts, resortsFor, estimateWait, isFresh, keepUntil, RADAR_TTL, RETRY_MS, type RadarLift, type RadarResort } from '../src/extensions/ski/busy.ts';
import type { Lift } from '../src/extensions/ski/route.ts';

let passed = 0, failed = 0;
const check = (ok: boolean, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };

console.log('matching lifts (Zermatt)');
const theirs: RadarLift[] = [
  { name: 'P1 • Zermatt - Furi (Matterhorn-Express)', type: 'gondola', status: 'open' },
  { name: 'O1 • Zermatt - Furi (Pendelbahn)', type: 'cable_car', status: 'open' },
  { name: 'U1 • Furgg - Sandiger Boden', type: 'chairlift', status: 'closed' },
  { name: '3S • Matterhorn Glacier Ride II', type: 'gondola', status: 'open' },
];
const lift = (n: string | undefined, k: string): Lift => ({ n, k, c: [[7.75, 46], [7.76, 46.01]] });
const ours = [
  lift('Zermatt - Furi', 'gondola'), lift('Zermatt - Furi', 'cable_car'), lift('Furgg - Sandiger Boden', 'chair_lift'),
  lift('Matterhorn Glacier Ride II', 'gondola'), lift('Furi - Trockener Steg', 'gondola'), lift(undefined, 'chair_lift'),
];
const m = matchLifts(ours, theirs);
check(m[0] === 0, `the gondola Zermatt - Furi: the Matterhorn-Express (${m[0]})`);
check(m[1] === 1, `the cable car Zermatt - Furi: the Pendelbahn (${m[1]})`);
check(m[2] === 2, `Furgg - Sandiger Boden (${m[2]})`);
check(m[3] === 3, `Matterhorn Glacier Ride II (${m[3]})`);
check(m[4] === -1, `Furi - Trockener Steg: none (${m[4]})`);
check(m[5] === -1, `no name: none (${m[5]})`);
check(matchLifts([lift('Matterhorn-Express', 'gondola')], theirs)[0] === 0, 'the proper name alone: the Matterhorn-Express');
// a number on both sides that differs is another lift, even when the rest of the name is the same
const one = (n: string, t: string, k = 'gondola') => matchLifts([lift(n, k)], [{ name: t, type: 'gondola', status: 'open' }])[0];
check(one('Plateau Rosa 3', 'X4 • Plateau Rosa 1') === -1, 'Plateau Rosa 3 is not Plateau Rosa 1');
check(one('Plateau Rosa 3', 'X4 • Plateau Rosa 3') === 0, 'Plateau Rosa 3 is Plateau Rosa 3');
check(one('Matterhorn Glacier Ride I', '3S • Matterhorn Glacier Ride II') === -1, 'Glacier Ride I is not Glacier Ride II');
check(one('Bambino II', 'B • Bambino 02') === 0, 'Bambino II is Bambino 02');
check(one('Bambino II', 'B • Bambino Ⅰ') === -1, 'Bambino II is not Bambino Ⅰ (U+2160)');
check(one('Matterhorn Glacier Ride', '3S • Matterhorn Glacier Ride II') === 0, 'a number on one side only: still the same lift');
// a lift drawn as three ways, each going on from the one before (j: tools/build_ski.py chain_lifts): all three are it
const piece = (c: Lift['c'], j?: 1): Lift => ({ n: 'Furgg - Sandiger Boden', k: 'chair_lift', c, j });
check(matchLifts([piece([[7.7, 46.02], [7.7, 46.03]], 1), piece([[7.7, 46.01], [7.7, 46.02]], 1), piece([[7.7, 46], [7.7, 46.01]])], theirs).join() === '2,2,2',
  'a lift in pieces: every piece is that lift (closed: all closed)');
// (Wildhaus: a platter and the magic carpet beside it share a name)
check(matchLifts([lift('Skilift Oberdorf', 'platter')], [{ name: 'F • Zauberteppich Oberdorf', type: 'carpet', status: 'open' }])[0] === -1,
  'a platter is not the magic carpet of the same name');

console.log('the resorts of an area');
const resort = (id: string, lat: number, lon: number, linked_area: string | null = null, country = 'ch'): RadarResort =>
  ({ id, country, name: id, location: { lat, lon }, linked_area });
const resorts = [
  resort('adelboden', 46.49, 7.56, 'adelboden-lenk'), resort('zermatt', 46.02, 7.75), resort('saas-fee', 46.11, 7.93),
  resort('cervinia', 45.94, 7.63, null, 'it'), resort('near', 45.99, 7.85),
];
const box: [number, number, number, number] = [7.65, 45.93, 7.84, 46.03];
const ids = (rs: RadarResort[]) => rs.map((r) => r.id).join(' ');
check(ids(resortsFor('adelboden-lenk', [0, 0, 1, 1], resorts)) === 'adelboden', 'by linked_area');
const inBox = ids(resortsFor('zermatt', box, resorts));
check(inBox === 'zermatt near', `by the box, 2 km around, Swiss only (${inBox})`);

console.log('the estimated wait (Zurich is UTC+1 in winter)');
const at = (iso: string, kind = 'gondola') => estimateWait(kind, new Date(iso));
const tue = (hm: string, kind?: string) => at(`2027-01-12T${hm}:00Z`, kind), sat = (hm: string) => at(`2027-01-16T${hm}:00Z`);
check(tue('06:00') === 0, `07:00: shut (${tue('06:00')})`);
check(tue('17:00') === 0, `18:00: shut (${tue('17:00')})`);
check(sat('08:30') > tue('08:30'), `Saturday 09:30 > Tuesday 09:30 (${sat('08:30')} > ${tue('08:30')})`);
check(tue('08:30') > tue('11:30'), `09:30 > 12:30 (${tue('08:30')} > ${tue('11:30')})`);
check(tue('08:30') > tue('08:30', 'drag_lift'), `gondola > drag lift (${tue('08:30')} > ${tue('08:30', 'drag_lift')})`);
check(at('2027-02-13T08:30:00Z', 'cable_car') <= 25, 'capped at 25 min');

console.log('stale status');
const noon = Date.parse('2026-12-12T11:00:00Z');
check(isFresh('2026-12-12T09:40:00+01:00', noon), 'read this morning: used');
check(!isFresh('2026-12-11T13:40:00+01:00', noon), 'read yesterday afternoon (22 h): not used');
check(!isFresh(undefined, noon) && !isFresh('soon', noon), 'no time, or a bad one: not used');

console.log('how long a read is kept');
check(keepUntil(noon, ['2026-12-12T09:40:00+01:00']) === noon + RADAR_TTL, 'read this morning: an hour');
check(keepUntil(noon, ['2026-12-12T09:40:00+01:00', '2026-12-11T23:30:00Z']) === Date.parse('2026-12-12T11:30:00Z'),
  'one resort read at 23:30 UTC: until it is 12 h old, at 11:30');
check(keepUntil(noon, []) === noon + RADAR_TTL, 'no resort, or none fresh: an hour');
check(keepUntil(noon, null) === noon + RETRY_MS, 'a read that failed: 5 min');

console.log(`\n${passed} passed, ${failed} failed`);
if (failed) process.exit(1);
