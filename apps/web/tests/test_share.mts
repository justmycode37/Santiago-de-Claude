import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { describe, it } from 'node:test';
import { fileURLToPath } from 'node:url';
import { create } from '@bufbuild/protobuf';
import {
  base64UrlDecode,
  base64UrlEncode,
  buildShareUrl,
  decodeSharePayload,
  encodeSharePayload,
  extractShareToken,
  parseShareUrl,
  tripFromJourney,
  wantedRidesFromJourney,
  wantedRidesToEngineParam,
  type SharedTrip,
} from '../src/share.ts';
import {
  JourneySchema,
  LegSchema,
  LineSchema,
  Mode,
  QuaySchema,
  RideLegSchema,
  StopCallSchema,
  WalkKind,
  WalkSchema,
} from '../src/gen/kante/v1/engine_pb.js';

describe('share link encoding and decoding', () => {
  it('encodes exact cross-platform v1 JSON schema as unpadded base64url', () => {
    const trip: SharedTrip = {
      v: 1,
      f: { i: '8507000', n: 'Bern', y: 46.948825, x: 7.439122 },
      t: { i: '8503000', n: 'Zürich HB', y: 47.377847, x: 8.540192 },
      via: [{ i: '8500218', n: 'Olten', y: 47.351935, x: 7.907731 }],
      at: 1767000000,
      ab: false,
      w: ['IC8|8507000|1767000000|8503000'],
    };

    const token = encodeSharePayload(trip);
    assert.ok(token.length > 0);
    assert.equal(token.includes('='), false, 'must be unpadded base64url');
    assert.equal(token.includes('+'), false, 'must not contain +');
    assert.equal(token.includes('/'), false, 'must not contain /');

    // Verify raw JSON bytes match the exact cross-platform contract
    const rawJson = new TextDecoder().decode(base64UrlDecode(token)!);
    assert.deepEqual(JSON.parse(rawJson), {
      v: 1,
      f: { i: '8507000', n: 'Bern', y: 46.948825, x: 7.439122 },
      t: { i: '8503000', n: 'Zürich HB', y: 47.377847, x: 8.540192 },
      via: [{ i: '8500218', n: 'Olten', y: 47.351935, x: 7.907731 }],
      at: 1767000000,
      ab: false,
      w: ['IC8|8507000|1767000000|8503000'],
    });

    const decoded = decodeSharePayload(token);
    assert.deepEqual(decoded, trip);
  });

  it('preserves UTF-8 Swiss diacritics and parses both #trip= and ?trip= URLs', () => {
    const trip: SharedTrip = {
      v: 1,
      f: { i: '8501008', n: 'Genève-Aéroport', y: 46.2323, x: 6.112 },
      t: { i: '8509000', n: 'Chur, St. Régis / Üetliberg', y: 46.8531, x: 9.5289 },
      at: 1767001200,
      ab: true,
    };

    const url = buildShareUrl('https://justmycode37.github.io/Santiago-de-Claude/?foo=1#old', trip);
    assert.ok(url.startsWith('https://justmycode37.github.io/Santiago-de-Claude/#trip='));
    assert.deepEqual(parseShareUrl(url), trip);

    const token = extractShareToken(url)!;
    assert.deepEqual(parseShareUrl(`https://example.org/app/?trip=${token}`), trip);
    assert.deepEqual(parseShareUrl(`#trip=${token}`), trip);
    assert.deepEqual(parseShareUrl(`?trip=${token}`), trip);
  });

  it('rejects malformed, corrupt, unsupported version, and invalid coordinate payloads', () => {
    assert.equal(decodeSharePayload(''), null);
    assert.equal(decodeSharePayload('not valid base64!!!'), null);
    assert.equal(decodeSharePayload('abc='), null);
    assert.equal(parseShareUrl('https://example.org/#other=123'), null);

    const encodeObj = (obj: unknown) => base64UrlEncode(new TextEncoder().encode(JSON.stringify(obj)));

    // Unsupported version
    assert.equal(decodeSharePayload(encodeObj({ v: 2, f: { i: 'a' }, t: { i: 'b' } })), null);
    // Missing destination
    assert.equal(decodeSharePayload(encodeObj({ v: 1, f: { i: 'a' } })), null);
    // Place with neither id nor coords
    assert.equal(decodeSharePayload(encodeObj({ v: 1, f: { n: 'Nowhere' }, t: { i: 'b' } })), null);
    // Out of range latitude
    assert.equal(decodeSharePayload(encodeObj({ v: 1, f: { y: 95, x: 7 }, t: { i: 'b' } })), null);
    // Partial coordinates (y without x)
    assert.equal(decodeSharePayload(encodeObj({ v: 1, f: { i: 'a', y: 47 }, t: { i: 'b' } })), null);
    // Non-boolean ab
    assert.equal(decodeSharePayload(encodeObj({ v: 1, f: { i: 'a' }, t: { i: 'b' }, ab: 'yes' })), null);
    // Negative timestamp
    assert.equal(decodeSharePayload(encodeObj({ v: 1, f: { i: 'a' }, t: { i: 'b' }, at: -5 })), null);
    // Invalid wanted array entry
    assert.equal(decodeSharePayload(encodeObj({ v: 1, f: { i: 'a' }, t: { i: 'b' }, w: [123] })), null);
    // Invalid via entry
    assert.equal(decodeSharePayload(encodeObj({ v: 1, f: { i: 'a' }, t: { i: 'b' }, via: [{}] })), null);
  });

  it('extracts wanted rides from proto Journey and converts to engine Wanted.rides format', () => {
    const journey = create(JourneySchema, {
      id: 'j-share',
      dep: 1767000000,
      arr: 1767005400,
      legs: [
        create(LegSchema, {
          kind: {
            case: 'walk',
            value: create(WalkSchema, { kind: WalkKind.ACCESS, durationS: 120 }),
          },
        }),
        create(LegSchema, {
          kind: {
            case: 'ride',
            value: create(RideLegSchema, {
              line: create(LineSchema, { name: 'IC 8', mode: Mode.RAIL }),
              from: create(StopCallSchema, {
                aimedDep: 1767000120,
                dep: 1767000240,
                quay: create(QuaySchema, { stationId: '8507000' }),
              }),
              to: create(StopCallSchema, {
                quay: create(QuaySchema, { stationId: '8503000' }),
              }),
            }),
          },
        }),
        create(LegSchema, {
          kind: {
            case: 'ride',
            value: create(RideLegSchema, {
              line: create(LineSchema, { name: 'S2', mode: Mode.RAIL }),
              from: create(StopCallSchema, {
                aimedDep: 1767004000,
                quay: create(QuaySchema, { stationId: '8503000' }),
              }),
              to: create(StopCallSchema, {
                quay: create(QuaySchema, { stationId: '8503016' }),
              }),
            }),
          },
        }),
      ],
    });

    const wanted = wantedRidesFromJourney(journey);
    assert.deepEqual(wanted, ['IC8|8507000|1767000120|8503000', 'S2|8503000|1767004000|8503016']);

    const engineParam = wantedRidesToEngineParam(wanted);
    assert.equal(engineParam, 'st:8507000|1767000120|st:8503000|IC8 st:8503000|1767004000|st:8503016|S2');

    const shared = tripFromJourney(
      journey,
      { i: 'st:8507000', n: 'Bern', y: 46.94882512, x: 7.43912249 },
      { i: 'st:8503016', n: 'Zürich Flughafen', y: 47.450382, x: 8.562386 },
      [],
      false,
    );
    assert.equal(shared.f.y, 46.948825);
    assert.equal(shared.at, journey.dep);
    assert.deepEqual(shared.w, wanted);

    // Arrive-by shares must encode arrival time, not departure time
    const arriveByJourney = create(JourneySchema, { dep: 1767000120, arr: 1767003900, legs: journey.legs });
    const sharedArriveBy = tripFromJourney(
      arriveByJourney,
      { i: 'st:8507000', n: 'Bern', y: 46.9488, x: 7.4391 },
      { i: 'st:8503016', n: 'Zürich Flughafen', y: 47.4504, x: 8.5624 },
      [],
      true,
    );
    assert.equal(sharedArriveBy.at, 1767003900);
    assert.equal(sharedArriveBy.ab, true);
  });

  it('matches canonical cross-platform vectors in shared/fixtures/share-links.json', () => {
    const repoRoot = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../../..');
    const fixture = JSON.parse(fs.readFileSync(path.join(repoRoot, 'shared/fixtures/share-links.json'), 'utf8')) as {
      vectors: Array<{ name: string; payload: SharedTrip; expectedWantedRides: string }>;
    };
    assert.ok(fixture.vectors.length >= 2);
    for (const vec of fixture.vectors) {
      const token = encodeSharePayload(vec.payload);
      const decoded = decodeSharePayload(token);
      assert.deepEqual(decoded, vec.payload, `Vector ${vec.name} round-trip mismatch`);
      assert.equal(wantedRidesToEngineParam(decoded?.w ?? []), vec.expectedWantedRides);
    }
  });
});
