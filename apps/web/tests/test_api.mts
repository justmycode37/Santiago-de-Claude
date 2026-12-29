import assert from 'node:assert/strict';
import { describe, it } from 'node:test';
import { create } from '@bufbuild/protobuf';
import { Code, ConnectError, type Transport } from '@connectrpc/connect';
import {
  ApiError,
  DEFAULT_ENGINE_URL,
  ENGINE_OVERRIDE_KEY,
  bboxOf,
  buildHeldJourney,
  coord,
  createApiClient,
  decodePath,
  encodePath,
  latLonOf,
  ll,
  mapApiError,
  normalizeEngineUrl,
  resolveEngineUrl,
  toPlaceRef,
  type LngLat,
} from '../src/api.ts';
import {
  DeparturesResponseSchema,
  JourneySchema,
  LegSchema,
  LineSchema,
  MetaSchema,
  Mode,
  PlaceKind,
  PlaceSchema,
  PlanResponseSchema,
  QuaySchema,
  RefreshResponseSchema,
  RideLegSchema,
  SearchResponseSchema,
  Stairs,
  StopCallSchema,
  TripSchema,
  VehiclesResponseSchema,
  WalkKind,
  WalkSchema,
} from '../src/gen/kante/v1/engine_pb.js';

interface RecordedCall {
  method: string;
  message: unknown;
}

function makeMockTransport(handlers: Record<string, (req: unknown) => unknown>): {
  transport: Transport;
  calls: RecordedCall[];
} {
  const calls: RecordedCall[] = [];
  const transport: Transport = {
    async unary(method, _signal, _timeoutMs, _header, message) {
      calls.push({ method: method.localName, message });
      const handler = handlers[method.localName];
      if (!handler) throw new ConnectError(`Unhandled ${method.localName}`, Code.Unimplemented);
      const output = await handler(message);
      return {
        stream: false,
        service: method.parent,
        method,
        header: new Headers(),
        trailer: new Headers(),
        message: output as never,
      };
    },
    async stream() {
      throw new ConnectError('Streaming not mocked', Code.Unimplemented);
    },
  };
  return { transport, calls };
}

describe('api coordinate and polyline helpers', () => {
  it('converts coordinates between decimal degrees and e7 integers', () => {
    const c = coord(46.948825, 7.439122);
    assert.equal(c.latE7, 469488250);
    assert.equal(c.lonE7, 74391220);

    const [lon, lat] = ll(c);
    assert.ok(Math.abs(lat - 46.948825) < 1e-6);
    assert.ok(Math.abs(lon - 7.439122) < 1e-6);

    const pair = latLonOf(c);
    assert.ok(Math.abs(pair.lat - 46.948825) < 1e-6);
    assert.ok(Math.abs(pair.lon - 7.439122) < 1e-6);

    assert.deepEqual(ll(undefined), [0, 0]);
    assert.deepEqual(latLonOf(null), { lat: 0, lon: 0 });
  });

  it('round-trips polylines at precision 5 and precision 7', () => {
    const pts: LngLat[] = [
      [7.439122, 46.948825],
      [7.907731, 47.351935],
      [8.540192, 47.377847],
      [-0.127758, 51.507351],
    ];

    const enc5 = encodePath(pts, 5);
    const dec5 = decodePath(enc5, 5);
    assert.equal(dec5.length, pts.length);
    for (let i = 0; i < pts.length; i++) {
      assert.ok(Math.abs(dec5[i][0] - pts[i][0]) < 1e-5);
      assert.ok(Math.abs(dec5[i][1] - pts[i][1]) < 1e-5);
    }

    const enc7 = encodePath(pts, 7);
    const dec7 = decodePath(enc7, 7);
    assert.equal(dec7.length, pts.length);
    for (let i = 0; i < pts.length; i++) {
      assert.ok(Math.abs(dec7[i][0] - pts[i][0]) < 1e-7);
      assert.ok(Math.abs(dec7[i][1] - pts[i][1]) < 1e-7);
    }
  });

  it('handles empty and truncated polylines safely', () => {
    assert.deepEqual(encodePath([]), '');
    assert.deepEqual(decodePath(''), []);
    assert.deepEqual(decodePath('!!!invalid'), []);
    const enc = encodePath(
      [
        [8.54, 47.37],
        [7.44, 46.95],
      ],
      5,
    );
    const truncated = decodePath(enc.slice(0, 2), 5);
    assert.ok(Array.isArray(truncated));
  });

  it('builds PlaceRef and BBox protos cleanly', () => {
    const ref = toPlaceRef({ id: 'st:8507000', name: 'Bern', lat: 46.9488, lon: 7.4391 });
    assert.equal(ref.id, 'st:8507000');
    assert.equal(ref.name, 'Bern');
    assert.equal(ref.pos?.latE7, 469488000);

    const box = bboxOf(46.9, 7.4, 47.0, 7.5);
    assert.equal(box.southWest?.latE7, 469000000);
    assert.equal(box.northEast?.lonE7, 75000000);
  });
});

describe('api engine URL resolution', () => {
  it('allows query override on localhost, ignores it on production hosts, and falls back cleanly', () => {
    const mem = new Map<string, string>([[ENGINE_OVERRIDE_KEY, 'https://stored.example.com/']]);
    const storage = { getItem: (k: string) => mem.get(k) ?? null };

    assert.equal(resolveEngineUrl('?engine=http://127.0.0.1:8080/', storage, 'localhost'), 'http://127.0.0.1:8080');
    assert.equal(
      resolveEngineUrl('?kante=https://custom.example.org', storage, '127.0.0.1'),
      'https://custom.example.org',
    );
    // Production host must ignore untrusted ?engine= query links
    assert.equal(
      resolveEngineUrl('?engine=https://evil.example.org', storage, 'justmycode37.github.io'),
      'https://stored.example.com',
    );
    assert.equal(
      resolveEngineUrl('?engine=https://evil.example.org', null, 'justmycode37.github.io'),
      DEFAULT_ENGINE_URL,
    );
    assert.equal(resolveEngineUrl('', storage), 'https://stored.example.com');
    assert.equal(resolveEngineUrl('', null), DEFAULT_ENGINE_URL);
  });

  it('rejects non-HTTP schemes and invalid URLs', () => {
    assert.equal(normalizeEngineUrl('javascript:alert(1)'), null);
    assert.equal(normalizeEngineUrl('ftp://example.com'), null);
    assert.equal(normalizeEngineUrl('not a url'), null);
    assert.equal(normalizeEngineUrl(''), null);
  });
});

describe('api error mapping', () => {
  it('maps ConnectError codes and browser errors into structured ApiError kinds', () => {
    assert.equal(mapApiError(new ConnectError('gone', Code.Unavailable)).kind, 'offline');
    assert.equal(mapApiError(new ConnectError('slow', Code.DeadlineExceeded)).kind, 'timeout');
    assert.equal(mapApiError(new ConnectError('missing', Code.NotFound)).kind, 'not_found');
    assert.equal(mapApiError(new ConnectError('bad', Code.InvalidArgument)).kind, 'invalid');
    assert.equal(mapApiError(new ConnectError('abort', Code.Canceled)).kind, 'canceled');
    assert.equal(mapApiError(new ConnectError('boom', Code.Internal)).kind, 'server');

    const abortErr = new Error('aborted');
    abortErr.name = 'AbortError';
    assert.equal(mapApiError(abortErr).kind, 'canceled');
    assert.equal(mapApiError(new TypeError('Failed to fetch')).kind, 'offline');

    const existing = new ApiError('already mapped', 'timeout');
    assert.equal(mapApiError(existing), existing);
  });
});

describe('api Connect-Web client wiring', () => {
  it('dispatches all unary RPCs with correctly structured requests', async () => {
    const sampleJourney = create(JourneySchema, {
      id: 'j1',
      dep: 1767000000,
      arr: 1767003600,
      durationS: 3600,
      legs: [
        create(LegSchema, {
          kind: {
            case: 'ride',
            value: create(RideLegSchema, {
              line: create(LineSchema, { name: 'IC8', mode: Mode.RAIL, operator: 'SBB' }),
              tripId: 't-1',
              serviceDate: '2026-12-29',
              from: create(StopCallSchema, {
                seq: 1,
                dep: 1767000000,
                aimedDep: 1767000000,
                quay: create(QuaySchema, { stationId: 'st:8507000', stationName: 'Bern' }),
              }),
              to: create(StopCallSchema, {
                seq: 5,
                arr: 1767003600,
                aimedArr: 1767003600,
                quay: create(QuaySchema, { stationId: 'st:8503000', stationName: 'Zürich HB' }),
              }),
            }),
          },
        }),
        create(LegSchema, {
          kind: {
            case: 'walk',
            value: create(WalkSchema, { kind: WalkKind.EGRESS, dep: 1767003600, durationS: 120, distanceM: 140 }),
          },
        }),
      ],
    });

    const { transport, calls } = makeMockTransport({
      getMeta: () => create(MetaSchema, { feedVersion: '20261229', validFrom: '2026-12-01', validTo: '2027-12-10' }),
      search: () =>
        create(SearchResponseSchema, {
          results: [create(PlaceSchema, { id: 'st:8507000', name: 'Bern', kind: PlaceKind.STATION })],
        }),
      reverse: () => create(PlaceSchema, { id: 'st:8507000', name: 'Bern', kind: PlaceKind.STATION }),
      plan: () => create(PlanResponseSchema, { journeys: [sampleJourney], realtime: true }),
      planWalk: () => create(WalkSchema, { kind: WalkKind.DIRECT, durationS: 420, distanceM: 500 }),
      departures: () => create(DeparturesResponseSchema, { realtime: true }),
      getTrip: () => create(TripSchema, { tripId: 't-1', serviceDate: '2026-12-29', headsign: 'Romanshorn' }),
      refresh: () => create(RefreshResponseSchema, { realtime: true }),
      vehicles: () => create(VehiclesResponseSchema, { t: 1767000000 }),
    });

    const api = createApiClient('https://engine.example.test/', transport);
    assert.equal(api.baseUrl, 'https://engine.example.test');

    const meta = await api.getMeta();
    assert.equal(meta.feedVersion, '20261229');

    const searchRes = await api.search({ query: 'Bern', near: { lat: 46.95, lon: 7.44 }, limit: 5 });
    assert.equal(searchRes.results[0].name, 'Bern');

    const revRes = await api.reverse(46.9488, 7.4391);
    assert.equal(revRes.id, 'st:8507000');

    const planRes = await api.plan({
      from: { id: 'st:8507000', name: 'Bern', lat: 46.9488, lon: 7.4391 },
      to: { id: 'st:8503000', name: 'Zürich HB', lat: 47.3778, lon: 8.5402 },
      via: [{ place: { id: 'st:8500218', name: 'Olten', lat: 47.3519, lon: 7.9077 }, stayS: 300 }],
      timeSec: 1767000000,
      arriveBy: true,
      modes: [Mode.RAIL],
      stepFree: true,
      walkSpeed: 0.9,
      wantedRides: 'st:8507000|1767000000|st:8503000|IC8',
    });
    assert.equal(planRes.journeys.length, 1);

    const planReq = calls.find((c) => c.method === 'plan')?.message as {
      arriveBy: boolean;
      options?: { stairs: Stairs; wheelchair?: boolean; modes: Mode[] };
      via: { station: string; stayS: number }[];
      choose?: { wanted?: { rides: string } };
    };
    assert.equal(planReq.arriveBy, true);
    assert.equal(planReq.options?.stairs, Stairs.NEVER);
    assert.equal(planReq.options?.wheelchair, true);
    assert.deepEqual(planReq.options?.modes, [Mode.RAIL]);
    assert.equal(planReq.via[0].station, 'st:8500218');
    assert.equal(planReq.choose?.wanted?.rides, 'st:8507000|1767000000|st:8503000|IC8');

    const walkRes = await api.planWalk({ lat: 46.948, lon: 7.439 }, { lat: 46.95, lon: 7.445 }, { stepFree: true });
    assert.equal(walkRes.distanceM, 500);

    await api.departures({ station: 'st:8507000', limit: 15 });
    await api.getTrip('t-1', '2026-12-29');

    const held = buildHeldJourney(sampleJourney);
    assert.equal(held.legs.length, 2);
    assert.equal(held.legs[0].kind.case, 'ride');
    assert.equal(held.legs[1].kind.case, 'walk');

    await api.refresh([sampleJourney], 1767000060);
    await api.vehicles(bboxOf(46.9, 7.4, 47.0, 7.5));

    assert.equal(calls.length, 9);
  });

  it('propagates mapped ApiError when transport rejects', async () => {
    const { transport } = makeMockTransport({
      getMeta: () => {
        throw new ConnectError('offline', Code.Unavailable);
      },
    });
    const api = createApiClient('https://engine.example.test', transport);
    await assert.rejects(
      () => api.getMeta(),
      (err: unknown) => err instanceof ApiError && err.kind === 'offline',
    );
  });
});
