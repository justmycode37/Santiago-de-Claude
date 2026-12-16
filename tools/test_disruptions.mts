// Tests for the service alerts as the app shows them (src/disruptions.ts): when it shows any at all, a journey's alerts
// from its rides, when an alert holds, the box "near you", and the lines of its text. The engine's answers are made
// up, in the shapes kante/engine/crates/server/src/situations.rs sends; offline. Exit code 1 on any failure.
//
//   node tools/test_disruptions.mts
import { create } from '@bufbuild/protobuf';
import { Feed, SituationSeverity, type Meta, type SituationRef } from '../src/kante-api.ts';
import { FeedStatusSchema, LegSchema, MetaSchema, RealtimeMetaSchema, RideLegSchema, SituationRefSchema, ValidityPeriodSchema, WalkSchema } from '../src/gen/kante/v1/engine_pb.js';
import { boxAround, journeySx, mergeSx, sxAvailable, sxLevel, sxLines, sxWhen } from '../src/disruptions.ts';

let passed = 0, failed = 0;
const check = (ok: boolean, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };
const same = (a: unknown, b: unknown) => JSON.stringify(a) === JSON.stringify(b);

const ref = (id: string, severity: SituationSeverity, summary = id): SituationRef => create(SituationRefSchema, { id, severity, summary });
const meta = (features: string[], feeds: { name: Feed; journeys?: number }[]): Meta =>
  create(MetaSchema, { features, realtime: create(RealtimeMetaSchema, { feeds: feeds.map((f) => create(FeedStatusSchema, f)) }) });

console.log('when alerts are shown at all');
check(!sxAvailable(null), 'no meta yet: none');
check(!sxAvailable(meta(['due'], [{ name: Feed.SIRI_SX, journeys: 3 }])), 'an engine without the feature (an old one): none');
check(!sxAvailable(meta(['situations'], [{ name: Feed.SIRI_ET, journeys: 13000 }])), 'the feature but no SIRI-SX feed (no key): none');
check(!sxAvailable(meta(['situations'], [{ name: Feed.SIRI_SX }])), 'the feed dropped (no count): none');
check(sxAvailable(meta(['situations'], [{ name: Feed.SIRI_SX, journeys: 0 }])), 'the feed answering, even with no situations: shown');

console.log('levels and lists');
check(sxLevel(SituationSeverity.VERY_SEVERE) === 'severe' && sxLevel(SituationSeverity.SEVERE) === 'severe', 'severe and very severe: the alert colour');
check(sxLevel(SituationSeverity.NORMAL) === 'warn' && sxLevel(SituationSeverity.UNSPECIFIED) === 'warn' && sxLevel(undefined) === 'warn', 'the rest: the warning colour');
const works = ref('works', SituationSeverity.SEVERE), strike = ref('strike', SituationSeverity.SLIGHT), lift = ref('lift', SituationSeverity.NORMAL);
check(same(mergeSx([[strike, works], [works, lift], null]).map((s) => s.id), ['works', 'lift', 'strike']), 'merged: each once, most severe first');
const ride = (situations: SituationRef[]) => create(LegSchema, { kind: { case: 'ride', value: create(RideLegSchema, { situations }) } });
const walk = create(LegSchema, { kind: { case: 'walk', value: create(WalkSchema, {}) } });
check(same(journeySx([walk, ride([strike]), walk, ride([works, strike])]).map((s) => s.id), ['works', 'strike']), 'a journey: its rides\' alerts, each once');
check(journeySx([walk]).length === 0, 'on foot: none');

console.log('when it holds');
const t = (iso: string) => Date.parse(iso) / 1000;
const now = Date.parse('2026-12-16T09:00:00Z');
const period = (start?: number, end?: number) => create(ValidityPeriodSchema, { start, end });
check(same(sxWhen([period(t('2026-12-15T21:00:00Z'), t('2026-12-21T04:00:00Z'))], now), { word: 'Valid until', at: Date.parse('2026-12-21T04:00:00Z') }), 'in a period: until its end');
check(same(sxWhen([period(t('2026-12-16T04:00:00Z'))], now), { word: 'Until further notice' }), 'in an open-ended period: until further notice');
check(same(sxWhen([period(t('2026-12-01T00:00:00Z'), t('2026-12-02T00:00:00Z')), period(t('2026-12-18T21:00:00Z'), t('2026-12-19T04:00:00Z'))], now),
  { word: 'Valid from', at: Date.parse('2026-12-18T21:00:00Z') }), 'between periods: from the next one');
check(sxWhen([], now) === null, 'no period: nothing said');

console.log('near you, and the text');
const [w, s, e, n] = boxAround([7.44, 46.95], 3);
check(Math.abs((n - s) * 111.32 - 6) < 0.01 && Math.abs((e - w) * 111.32 * Math.cos((46.95 * Math.PI) / 180) - 6) < 0.01, '3 km around: a box 6 km wide and high');
check(same(sxLines({ summary: 'Bern – Thun: works', description: 'Bern – Thun: works\nNo trains at night.', reason: '', consequence: 'Replacement buses.\nNo trains at night.', recommendation: '', duration: 'Until 21 December.' }),
  ['No trains at night.', 'Replacement buses.', 'Until 21 December.']), 'the lines of its text, without the summary or a line twice');

console.log(`\n${passed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
