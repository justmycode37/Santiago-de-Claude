// Tests for ski season (skiSeason() of src/extensions/journey-rows.ts), and rideEnd() and firstIn() there: with both the ski and the bike add-on on, the
// ski rows are offered December to April and the bike rows May to November, by the Swiss date. journey-rows.ts is
// imported as it is, with the parts of the page it imports stubbed. Offline; exit code 1 on any failure.
//
//   node --experimental-test-module-mocks tools/test_ski_season.mts
import { mock } from 'node:test';

let passed = 0, failed = 0;
const check = (ok: boolean, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };

const [major, minor] = process.versions.node.split('.').map(Number);
const hasExports = major > 25 || (major === 25 && minor >= 9) || (major === 24 && minor >= 15);
const fake = (file: string, exports: Record<string, unknown>) => mock.module(new URL(file, import.meta.url).href,
  (hasExports ? { exports } : { namedExports: exports }) as Parameters<typeof mock.module>[1]);
const nothing = () => {};
fake('../src/app/sheet-content.ts', { connEnd: (c: { t1: number }) => c.t1, rideCancelled: nothing, connBroken: (c: { broken?: boolean }) => !!c.broken });
fake('../src/app/sheet.ts', { chainIcon: nothing, kBadge: nothing });
fake('../src/app/journey-steps.ts', { liveMs: (stop: { live?: number } | null) => stop?.live ?? null });
// (by its URL: the type checks of tools/ do not follow it into the page's modules)
type Part = { type: 'ride'; to: { live?: number } } | { type: 'walk'; waitS?: number; kind?: number };
type Conn = { t0: number; t1: number; parts: Part[]; broken?: boolean };
const { skiSeason, rideEnd, firstIn }: { skiSeason(ms: number): boolean; rideEnd(c: { parts: Part[]; t1: number }): number;
  firstIn(on: { list: Conn[]; walk?: Conn }, at: number): { c: Conn; arr: number } | null } = await import(new URL('../src/extensions/journey-rows.ts', import.meta.url).href);
const { askedAt }: { askedAt(q: { date: string; time: string }, now: number): number } = await import(new URL('../src/extensions/ski/route.ts', import.meta.url).href);
const { fromSwiss }: { fromSwiss(date: string, time: string): number } = await import(new URL('../src/swiss-time.ts', import.meta.url).href);

check(!skiSeason(Date.parse('2026-11-30T12:00:00Z')) && skiSeason(Date.parse('2026-12-01T12:00:00Z')), '30 November: bikes; 1 December: skis');
check(skiSeason(Date.parse('2026-04-30T12:00:00Z')) && !skiSeason(Date.parse('2026-05-01T12:00:00Z')), '30 April: skis; 1 May: bikes');
check(skiSeason(Date.parse('2027-01-15T12:00:00Z')) && !skiSeason(Date.parse('2026-08-15T12:00:00Z')), 'January: skis; August: bikes');
check(skiSeason(Date.parse('2026-11-30T23:30:00Z')), '23:30 UTC on 30 November is already 1 December in Zurich: skis');
check(!skiSeason(Date.parse('2026-04-30T22:30:00Z')), '22:30 UTC on 30 April is already 1 May in Zurich (summer time): bikes');

// the rows' season: of the time asked (askedAt()), not rounded up to the next minute; one that has passed counts as now
const seasonOf = (q: { date: string; time: string }, now: number) => skiSeason(askedAt(q, now));
const late = fromSwiss('2026-04-30', '23:59') + 30_000; // (23:59:30 on 30 April, Swiss time)
check(seasonOf({ date: '', time: '' }, late), 'now at 23:59:30 on 30 April: skis (not the next minute, 1 May)');
check(seasonOf({ date: '2026-04-30', time: '23:59' }, fromSwiss('2026-04-30', '10:00')), '23:59 on 30 April asked: skis');
check(!seasonOf({ date: '2026-11-30', time: '23:59' }, fromSwiss('2026-11-30', '10:00')) && !seasonOf({ date: '', time: '' }, fromSwiss('2026-11-30', '23:59') + 30_000), '23:59 on 30 November, asked or now: bikes');
check(seasonOf({ date: '2026-12-01', time: '08:00' }, fromSwiss('2026-11-30', '10:00')), 'a later day asked (1 December): its season, skis');
check(!seasonOf({ date: '2026-04-01', time: '08:00' }, fromSwiss('2026-05-02', '10:00')), 'a day asked that has passed: now\'s season, bikes');

// rideEnd(): the way on skis or by bike from the last stop starts once a stay at a via there is over (the walks after
// the last ride wait for it: waitS); a stay before that ride is in its times already
const ride = (live?: number): Part => ({ type: 'ride', to: { live } });
check(rideEnd({ parts: [ride(1_000_000), { type: 'walk' }], t1: 9e9 }) === 1_000_000, 'no via at the last stop: its live arrival');
check(rideEnd({ parts: [ride(1_000_000), { type: 'walk', waitS: 1800 }], t1: 9e9 }) === 1_000_000 + 1_800_000, 'a 30 min stay at a via there: 30 min later');
check(rideEnd({ parts: [ride(500), { type: 'walk', waitS: 600 }, ride(1_000_000), { type: 'walk' }], t1: 9e9 }) === 1_000_000, 'a stay before the last ride: not counted again');
check(rideEnd({ parts: [ride(), { type: 'walk', waitS: 1800 }], t1: 7_000_000 }) === 7_000_000, 'no time at the stop: the journey\'s end, which has the stay');
check(rideEnd({ parts: [ride(1_000_000), { type: 'walk', kind: 5 }, { type: 'walk', kind: 6, waitS: 1800 }], t1: 4_000_000 }) === 4_000_000,
  'a via place walked to and back from after the ride (TO_VIA, FROM_VIA): the journey\'s end, those walks and the stay in');

// firstIn(): the first to arrive of those that leave in time, not one whose change (or ride on from a via after the
// stay) the live times leave missed (connBroken(), its row's "Missed")
const conn = (t0: number, t1: number, broken?: boolean): Conn => ({ t0, t1, parts: [], broken });
const early = conn(1000, 5000, true), later = conn(1000, 6000);
check(firstIn({ list: [early, later] }, 0)?.c === later, 'the first to arrive misses a change: the next one');
check(firstIn({ list: [early] }, 0) === null, 'only one that misses a change: none');
check(firstIn({ list: [conn(500, 4000), later] }, 1000)?.c === later, 'one leaving before the time asked: not taken');

console.log(`${passed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
