import assert from 'node:assert/strict';
import { describe, it } from 'node:test';
import { create } from '@bufbuild/protobuf';
import {
  contrastText,
  delayMinutes,
  formatCountdown,
  formatDelay,
  formatDistance,
  formatDuration,
  formatInputDateTime,
  formatPlatform,
  formatShortDate,
  formatTime,
  isSameSwissDay,
  lineDisplayName,
  modeFallbackColor,
  modeLabelKey,
  parseSwissDateTime,
  platformPrefix,
  resolveLineColor,
} from '../src/format.ts';
import { Mode, QuayNoun, QuaySchema } from '../src/gen/kante/v1/engine_pb.js';

describe('format Swiss CET/CEST time handling', () => {
  it('formats winter CET (UTC+1) and summer CEST (UTC+2) regardless of host timezone', () => {
    // 2026-01-15T12:30:00Z -> 13:30 in Europe/Zurich (CET)
    const winterSec = Date.UTC(2026, 0, 15, 12, 30, 0) / 1000;
    assert.equal(formatTime(winterSec), '13:30');
    assert.equal(formatInputDateTime(winterSec), '2026-01-15T13:30');

    // 2026-07-15T12:30:00Z -> 14:30 in Europe/Zurich (CEST)
    const summerSec = Date.UTC(2026, 6, 15, 12, 30, 0) / 1000;
    assert.equal(formatTime(summerSec), '14:30');
    assert.equal(formatInputDateTime(summerSec), '2026-07-15T14:30');

    // Midnight in Zurich (2026-01-15T23:05:00Z -> 00:05 next day CET)
    const midnightSec = Date.UTC(2026, 0, 15, 23, 5, 0) / 1000;
    assert.equal(formatTime(midnightSec), '00:05');
    assert.equal(isSameSwissDay(winterSec, midnightSec), false);
    assert.equal(isSameSwissDay(winterSec, winterSec + 3600), true);
  });

  it('round-trips Swiss wall-clock datetime strings across both CET and CEST', () => {
    const winter = parseSwissDateTime('2026-01-15T13:30');
    assert.equal(winter, Date.UTC(2026, 0, 15, 12, 30, 0) / 1000);

    const summer = parseSwissDateTime('2026-07-15T14:30');
    assert.equal(summer, Date.UTC(2026, 6, 15, 12, 30, 0) / 1000);

    assert.equal(parseSwissDateTime('invalid'), null);
    assert.equal(formatTime(undefined), '--:--');
    assert.ok(formatShortDate(winter!).length > 0);
  });
});

describe('format duration, distance, delay, countdown, and platforms', () => {
  it('formats durations cleanly across seconds, minutes, and hours', () => {
    assert.equal(formatDuration(0), '0 s');
    assert.equal(formatDuration(45), '45 s');
    assert.equal(formatDuration(60), '1 min');
    assert.equal(formatDuration(750), '13 min');
    assert.equal(formatDuration(3600), '1 h');
    assert.equal(formatDuration(5400), '1 h 30 min');
    assert.equal(formatDuration(-10), '0 s');
  });

  it('formats distances cleanly in metres and kilometres', () => {
    assert.equal(formatDistance(0), '0 m');
    assert.equal(formatDistance(240), '240 m');
    assert.equal(formatDistance(1000), '1.0 km');
    assert.equal(formatDistance(2350), '2.4 km');
    assert.equal(formatDistance(12400), '12 km');
  });

  it('formats delays and departure countdowns', () => {
    const base = 1767000000;
    assert.equal(delayMinutes(base + 180, base), 3);
    assert.equal(formatDelay(base + 180, base), "+3'");
    assert.equal(formatDelay(base - 60, base), "-1'");
    assert.equal(formatDelay(base, base), '');
    assert.equal(formatDelay(undefined, base), '');

    assert.equal(formatCountdown(base + 20, base), 'now');
    assert.equal(formatCountdown(base + 420, base), "7'");
    assert.equal(formatCountdown(base + 7200, base), formatTime(base + 7200));
  });

  it('formats platforms, sectors, and detects platform changes', () => {
    const quay = create(QuaySchema, { label: '7', sectors: 'A-D', noun: QuayNoun.TRACK });
    assert.deepEqual(formatPlatform(quay), { text: '7 A-D', changed: false });
    assert.deepEqual(formatPlatform(quay, '7'), { text: '7 A-D', changed: false });
    assert.deepEqual(formatPlatform(quay, '4'), { text: '7 A-D', changed: true });
    assert.deepEqual(formatPlatform(undefined), { text: '', changed: false });

    assert.equal(platformPrefix(QuayNoun.TRACK), 'Pl.');
    assert.equal(platformPrefix(QuayNoun.PIER), 'Pier');
    assert.equal(platformPrefix(QuayNoun.BAY), 'Bay');
  });
});

describe('format Swiss operator line colours and headsign disambiguation', () => {
  it('resolves simple RRGGBB entries with automatic WCAG contrast text', () => {
    const ic8 = resolveLineColor({
      name: 'IC8',
      category: 'IC',
      mode: Mode.RAIL,
      operator: 'Schweizerische Bundesbahnen SBB',
    });
    assert.equal(ic8.bg, '#1A8FCE');
    assert.equal(ic8.fg, '#FFFFFF');

    const vbz4 = resolveLineColor({
      name: '4',
      category: 'T',
      mode: Mode.TRAM,
      operator: 'Verkehrsbetriebe Zürich Info+',
    });
    assert.equal(vbz4.bg, '#322E71');
    assert.equal(vbz4.fg, '#FFFFFF');
  });

  it('resolves explicit RRGGBB TTTTTT text colour overrides', () => {
    const s7 = resolveLineColor({
      name: 'S7',
      category: 'S',
      mode: Mode.RAIL,
      operator: 'Schweizerische Bundesbahnen SBB',
    });
    assert.equal(s7.bg, '#FCBF10');
    assert.equal(s7.fg, '#000000');

    const vbl6 = resolveLineColor({
      name: '6',
      category: 'B',
      mode: Mode.BUS,
      operator: 'Verkehrsbetriebe Luzern AG',
    });
    assert.equal(vbl6.bg, '#FDC809');
    assert.equal(vbl6.fg, '#000000');
  });

  it('resolves operator wildcard "*" colours such as PostAuto yellow', () => {
    const postbus = resolveLineColor({
      name: '999',
      category: 'B',
      mode: Mode.BUS,
      operator: 'PostAuto AG',
    });
    assert.equal(postbus.bg, '#FFCC00');
    assert.equal(postbus.fg, '#111827');
  });

  it('disambiguates multi-region lines using headsign matching', () => {
    const sbbS3 = {
      name: 'S3',
      category: 'S',
      mode: Mode.RAIL,
      operator: 'Schweizerische Bundesbahnen SBB',
    };
    // Basel S3 -> #3C71B8, Luzern S3 -> #F5821F, Zürich S3 -> #1E90CF
    assert.equal(resolveLineColor(sbbS3, 'Basel SBB').bg, '#3C71B8');
    assert.equal(resolveLineColor(sbbS3, 'Luzern').bg, '#F5821F');
    assert.equal(resolveLineColor(sbbS3, 'Zürich HB').bg, '#1E90CF');
    // Unmatched or empty headsign falls back to the first variant cleanly
    assert.equal(resolveLineColor(sbbS3, '').bg, '#3C71B8');

    const blsS6 = {
      name: 'S6',
      category: 'S',
      mode: Mode.RAIL,
      operator: 'BLS AG (BLS)',
    };
    assert.equal(resolveLineColor(blsS6, 'Luzern').bg, '#0066B3');
    assert.equal(resolveLineColor(blsS6, 'Schwarzenburg').bg, '#E64C50');
  });

  it('falls back to mode colours and handles white badges with subtle border', () => {
    const vbzBus = resolveLineColor({
      name: '37',
      category: 'B',
      mode: Mode.BUS,
      operator: 'Verkehrsbetriebe Zürich',
    });
    assert.equal(vbzBus.bg, '#FFFFFF');
    assert.equal(vbzBus.fg, '#111827');
    assert.equal(vbzBus.border, '#CBD5E1');

    const unknownTram = resolveLineColor({ name: '99', category: '', mode: Mode.TRAM, operator: 'Unknown Op' });
    assert.deepEqual(unknownTram, modeFallbackColor(Mode.TRAM));
    assert.equal(modeLabelKey(Mode.CABLEWAY), 'Cable car');
    assert.equal(modeLabelKey(Mode.RACK), 'Rack railway');
    assert.equal(lineDisplayName({ name: '', category: 'RE' }), 'RE');
    assert.equal(contrastText('#000000'), '#FFFFFF');
    assert.equal(contrastText('#FFFF00'), '#111827');
  });
});
