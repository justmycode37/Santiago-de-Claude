import assert from 'node:assert/strict';
import { describe, it } from 'node:test';
import { create } from '@bufbuild/protobuf';
import { coord, encodePath, type LngLat } from '../src/api.ts';
import {
  buildJourneyGeoJson,
  buildTripGeoJson,
  buildVehiclesGeoJson,
  computeBounds,
  createBasemapStyle,
} from '../src/map.ts';
import {
  JourneySchema,
  LegSchema,
  LineSchema,
  Mode,
  QuaySchema,
  RideLegSchema,
  StopCallSchema,
  TripSchema,
  VehicleSchema,
  WalkKind,
  WalkPointSchema,
  WalkSchema,
} from '../src/gen/kante/v1/engine_pb.js';

describe('map GeoJSON route, stop, and vehicle layer builders', () => {
  it('builds GeoJSON routes and stops from a multi-leg journey with Swiss line colours', () => {
    const ridePts: LngLat[] = [
      [7.439122, 46.948825],
      [7.907731, 47.351935],
      [8.540192, 47.377847],
    ];
    const walkPts: LngLat[] = [
      [8.540192, 47.377847],
      [8.5435, 47.3792],
    ];

    const journey = create(JourneySchema, {
      id: 'j-map',
      legs: [
        create(LegSchema, {
          kind: {
            case: 'ride',
            value: create(RideLegSchema, {
              line: create(LineSchema, {
                name: 'IC8',
                category: 'IC',
                mode: Mode.RAIL,
                operator: 'Schweizerische Bundesbahnen SBB',
              }),
              headsign: 'Romanshorn',
              path: encodePath(ridePts, 7),
              from: create(StopCallSchema, {
                quay: create(QuaySchema, {
                  stationId: 'st:8507000',
                  stationName: 'Bern',
                  pos: coord(46.948825, 7.439122),
                }),
              }),
              intermediate: [
                create(StopCallSchema, {
                  quay: create(QuaySchema, {
                    stationId: 'st:8500218',
                    stationName: 'Olten',
                    pos: coord(47.351935, 7.907731),
                  }),
                }),
              ],
              to: create(StopCallSchema, {
                quay: create(QuaySchema, {
                  stationId: 'st:8503000',
                  stationName: 'Zürich HB',
                  pos: coord(47.377847, 8.540192),
                }),
              }),
            }),
          },
        }),
        create(LegSchema, {
          kind: {
            case: 'walk',
            value: create(WalkSchema, {
              kind: WalkKind.EGRESS,
              geometry: encodePath(walkPts, 7),
              from: create(WalkPointSchema, { name: 'Zürich HB', pos: coord(47.377847, 8.540192) }),
              to: create(WalkPointSchema, { name: 'ETH Zentrum', pos: coord(47.3792, 8.5435) }),
            }),
          },
        }),
      ],
    });

    const { routes, stops, allPoints } = buildJourneyGeoJson(journey);
    assert.equal(routes.features.length, 2);
    assert.equal(routes.features[0].properties.kind, 'ride');
    assert.equal(routes.features[0].properties.color, '#1A8FCE');
    assert.equal(routes.features[0].properties.label, 'IC8');
    assert.equal(routes.features[0].geometry.coordinates.length, 3);

    assert.equal(routes.features[1].properties.kind, 'walk');
    assert.equal(routes.features[1].geometry.coordinates.length, 2);
    for (const [lon, lat] of routes.features[1].geometry.coordinates) {
      assert.ok(lat > 45 && lat < 48, `Expected Swiss latitude in precision-7 walk geometry, got ${lat}`);
      assert.ok(lon > 5 && lon < 11, `Expected Swiss longitude in precision-7 walk geometry, got ${lon}`);
    }

    const roles = stops.features.map((f) => `${f.properties.name}:${f.properties.role}`);
    assert.ok(roles.includes('Bern:endpoint'));
    assert.ok(roles.includes('Olten:intermediate'));
    assert.ok(roles.includes('Zürich HB:transfer'));
    assert.ok(roles.includes('ETH Zentrum:endpoint'));
    assert.ok(allPoints.length >= 5);
  });

  it('falls back to stop-to-stop geometry when polyline strings are absent', () => {
    const trip = create(TripSchema, {
      tripId: 't-fallback',
      line: create(LineSchema, {
        name: 'S3',
        mode: Mode.RAIL,
        operator: 'Schweizerische Bundesbahnen SBB',
      }),
      headsign: 'Luzern',
      calls: [
        create(StopCallSchema, {
          quay: create(QuaySchema, { stationId: 'st:1', stationName: 'Olten', pos: coord(47.3519, 7.9077) }),
        }),
        create(StopCallSchema, {
          quay: create(QuaySchema, { stationId: 'st:2', stationName: 'Sursee', pos: coord(47.1712, 8.1095) }),
        }),
        create(StopCallSchema, {
          quay: create(QuaySchema, { stationId: 'st:3', stationName: 'Luzern', pos: coord(47.0502, 8.3103) }),
        }),
      ],
    });

    const { routes, stops } = buildTripGeoJson(trip);
    assert.equal(routes.features.length, 1);
    assert.equal(routes.features[0].properties.color, '#F5821F');
    assert.equal(routes.features[0].geometry.coordinates.length, 3);
    assert.equal(stops.features.length, 3);
    assert.equal(stops.features[0].properties.role, 'endpoint');
    assert.equal(stops.features[1].properties.role, 'intermediate');
    assert.equal(stops.features[2].properties.role, 'endpoint');

    assert.equal(buildJourneyGeoJson(null).routes.features.length, 0);
    assert.equal(buildTripGeoJson(null).routes.features.length, 0);
  });

  it('builds live vehicle markers with operator colours and skips invalid points', () => {
    const vehicles = [
      create(VehicleSchema, {
        tripId: 'v-1',
        serviceDate: '2026-12-29',
        line: create(LineSchema, {
          name: '11',
          mode: Mode.TRAM,
          operator: 'Verkehrsbetriebe Zürich Info+',
        }),
        headsign: 'Rehalp',
        point: coord(47.3769, 8.5417),
        heading: 135,
      }),
      create(VehicleSchema, {
        tripId: 'v-invalid',
        serviceDate: '2026-12-29',
      }),
    ];

    const fc = buildVehiclesGeoJson(vehicles);
    assert.equal(fc.features.length, 1);
    assert.equal(fc.features[0].properties.line, '11');
    assert.equal(fc.features[0].properties.color, '#00923C');
    assert.equal(fc.features[0].properties.heading, 135);
  });

  it('computes map bounds with padding for single points and creates light/dark basemaps', () => {
    assert.equal(computeBounds([]), null);

    const multi = computeBounds([
      [7.44, 46.95],
      [8.54, 47.38],
    ])!;
    assert.deepEqual(multi, [
      [7.44, 46.95],
      [8.54, 47.38],
    ]);

    const single = computeBounds([[7.44, 46.95]])!;
    assert.ok(single[0][0] < 7.44 && single[1][0] > 7.44);
    assert.ok(single[0][1] < 46.95 && single[1][1] > 46.95);

    const light = createBasemapStyle('light');
    const dark = createBasemapStyle('dark');
    assert.ok(typeof light === 'object' && light.version === 8);
    assert.ok(typeof dark === 'string' && dark.includes('openfreemap.org'));
    assert.notEqual(JSON.stringify(light), JSON.stringify(dark));
  });
});
