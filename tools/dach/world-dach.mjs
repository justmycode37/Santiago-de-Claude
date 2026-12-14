// Stations of Germany and Austria as an engine of all three countries would answer for them, made by hand: what
// stream H tries the app against until the joined timetable is served (docs/dach/app-identity.md, 4). Three kinds,
// one of each precision the API has (QuayPrecision):
//   Berlin Hbf    boarding points with places of their own (EDGE), as DELFI has them with the registry's ids
//   München Hbf   the station alone (STATION): the feed names no platform; nothing may be made up for it
//   Wien Hbf      platforms the feed names and places at the station (EDGE_AT_STATION)
// Used by tools/dach/mock-engine.mjs (--world: the meta's regions, Search, Departures, Plan, GetTrip) and by
// tools/dach/platform-tiles.mts (--world: their tiles beside the Swiss ones). The places are the stations' real ones
// (OpenStreetMap); the ids have the form of their registries' (the real ones come with stream A's timetable).
import { encodePath } from '../../src/polyline.ts';

const EDGE = 1, EDGE_AT_STATION = 2, STATION = 3;
const RAIL = 1, TRAM = 2, BUS = 3;
/** Platforms along a line: n of them, d degrees of longitude apart, at the station. */
const row = (id, at, labels, dx, dy, more = {}) => labels.map((label, i) => ({ id: `${id}:${i + 1}`, label, pos: [at[0] + dx * (i - (labels.length - 1) / 2), at[1] + dy * (i - (labels.length - 1) / 2)], precision: EDGE, modes: [RAIL], ...more }));

export const STATIONS = [
  { id: 'st:de:11000:900003201', key: 'de:11000:900003201', name: 'S+U Berlin Hauptbahnhof', said: ['berlin hbf', 'berlin hauptbahnhof'], pos: [13.369402, 52.525084], modes: [RAIL, TRAM, BUS], feed: 'delfi',
    quays: [...row('de:11000:900003201:1', [13.369402, 52.525084], ['1', '2', '3', '4', '5', '6', '7', '8'], 0.00012, -0.00003, { level: -2, source: 'zhv' }),
      ...row('de:11000:900003201:2', [13.3692, 52.5256], ['11', '12', '13', '14', '15', '16'], 0.00003, 0.00009, { level: 2, source: 'zhv' }),
      { id: 'de:11000:900003201:3:1', label: '', pos: [13.3687, 52.5262], precision: EDGE, modes: [TRAM], source: 'osm' }],
    lines: [['ICE 1601', 'ICE', RAIL, 'München Hbf', '1'], ['RE 1', 'RE', RAIL, 'Frankfurt (Oder)', '11'], ['S 3', 'S', RAIL, 'Erkner', '15'], ['ICE 547', 'ICE', RAIL, 'Köln Hbf', '13'], ['M5', 'M', TRAM, 'Zingster Str.', ''], ['RB 10', 'RB', RAIL, 'Nauen', '14']] },
  { id: 'st:de:09162:6', key: 'de:09162:6', name: 'München Hbf', said: ['munchen hbf', 'munchen hauptbahnhof', 'muenchen hbf'], pos: [11.558339, 48.140229], modes: [RAIL], feed: 'delfi',
    quays: [{ id: 'de:09162:6', label: '', pos: [11.558339, 48.140229], precision: STATION, modes: [RAIL] }],
    lines: [['ICE 1600', 'ICE', RAIL, 'Berlin Hbf', ''], ['RE 1', 'RE', RAIL, 'Nürnberg Hbf', ''], ['EC 86', 'EC', RAIL, 'Verona Porta Nuova', ''], ['RJX 63', 'RJX', RAIL, 'Wien Hbf', ''], ['RB 6', 'RB', RAIL, 'Garmisch-Partenkirchen', '']] },
  { id: 'st:at:49:1349', key: 'at:49:1349', name: 'Wien Hauptbahnhof', said: ['wien hbf', 'wien hauptbahnhof'], pos: [16.375864, 48.185507], modes: [RAIL], feed: 'oebb',
    quays: ['3', '4', '5', '6', '7', '8', '9', '10', '11', '12'].map((label, i) => ({ id: `at:49:1349:0:${i + 3}`, label, pos: [16.375864, 48.185507], precision: EDGE_AT_STATION, modes: [RAIL] })),
    lines: [['RJX 162', 'RJX', RAIL, 'Zürich HB', '7'], ['RJ 71', 'RJ', RAIL, 'Graz Hbf', '8'], ['REX 7', 'REX', RAIL, 'Wr. Neustadt Hbf', '4'], ['S 1', 'S', RAIL, 'Gänserndorf', '3'], ['NJ 466', 'NJ', RAIL, 'Zürich HB', '9']] },
];
/** The station the upstream engine's answers are rewritten from: a trip planned to one of the stations above is the
 *  reference engine's trip to Zürich HB, its last stop said to be that station. */
export const STAND_IN = 'st:Parentch:1:sloid:3000';

const REGIONS = [
  { id: 'ch', name: 'Switzerland and Liechtenstein', countries: ['ch', 'li'], box: [5.7, 45.6, 10.7, 48.0], features: ['live', 'platforms', 'formation', 'occupancy', 'fare', 'walk', 'addresses', 'hills', 'search'], feeds: [{ id: 'ch', name: 'opentransportdata.swiss', realtime: {} }] },
  { id: 'de', name: 'Germany', countries: ['de'], box: [5.8, 47.2, 15.1, 55.1], features: ['platforms', 'walk', 'search'], feeds: [{ id: 'delfi', name: 'DELFI e.V.' }] },
  { id: 'at', name: 'Austria', countries: ['at'], box: [9.5, 46.3, 17.2, 49.1], features: ['walk', 'search'], feeds: [{ id: 'oebb', name: 'ÖBB' }] },
];

const fold = (s) => s.normalize('NFD').replace(/[̀-ͯ]/g, '').toLowerCase().replace(/ß/g, 'ss').replace(/[^a-z0-9]+/g, ' ').trim();
const byId = new Map(STATIONS.flatMap((s) => [[s.id, s], [s.key, s], ...s.quays.map((q) => [q.id, s])]));
const inBox = (p, b) => !b || !b.southWest || !b.northEast || (p[0] * 1e7 >= b.southWest.lonE7 && p[0] * 1e7 <= b.northEast.lonE7 && p[1] * 1e7 >= b.southWest.latE7 && p[1] * 1e7 <= b.northEast.latE7);
const metres = (a, b) => Math.hypot((a[0] - b[0]) * 111320 * Math.cos(a[1] * Math.PI / 180), (a[1] - b[1]) * 111320);

/** A station as the API's Place, and its boarding points as its Quays. */
const placeOf = (s, coord, near) => ({ id: s.id, kind: 1, name: s.name, pos: coord(s.pos), modes: s.modes, icon: 'station', ...(near ? { distM: Math.round(metres(near, s.pos)) } : {}) });
const quayOf = (s, q, coord) => ({ id: q.id, sloid: q.precision === STATION ? '' : q.id, stationId: s.id, stationName: s.name, label: q.label, pos: coord(q.pos), precision: q.precision, modes: q.modes, ...(q.level != null ? { level: q.level } : {}) });
/** The boarding point a line leaves from: the one of that label; a station without platforms: the station's own. */
const quayFor = (s, label) => s.quays.find((q) => q.label === label && q.precision !== STATION) ?? s.quays.find((q) => q.precision === STATION) ?? s.quays[0];

/** The meta: the three regions (the Swiss one with everything, the others with what their feeds have). */
export function meta(m, { create, pb, coord }) {
  m.regions.splice(0);
  for (const r of REGIONS) {
    m.regions.push(create(pb.RegionSchema, { id: r.id, name: r.name, countries: r.countries, validFrom: m.validFrom, validTo: m.validTo, features: r.features,
      bounds: { southWest: coord([r.box[0], r.box[1]]), northEast: coord([r.box[2], r.box[3]]) }, attribution: [r.feeds[0].name],
      feeds: r.feeds.map((f) => ({ id: f.id, name: f.name, version: 'mock', validFrom: m.validFrom, validTo: m.validTo, ...(f.realtime ? { realtime: m.realtime ?? {} } : {}) })) }));
  }
}

/** The trips whose stops were rewritten (Plan), by their id: GetTrip rewrites the same stops. */
const rewritten = new Map();
const rewrite = (ride, call, station, quay) => { const list = rewritten.get(ride.tripId) ?? []; rewritten.set(ride.tripId, list); list.push({ station, seq: call.seq, quay }); };
/** Where the reference engine's trips start when the trip asked for starts at a station above (Bern station). */
const START = [7.4391, 46.9488];

export async function answer(call, req, { coord, upstream, create, pb }) {
  if (call === 'Search') {
    const q = fold(req.q || '');
    if (!q) return undefined;
    const near = req.near ? [req.near.lonE7 / 1e7, req.near.latE7 / 1e7] : null;
    const words = q.split(' ');
    const hits = STATIONS.filter((s) => [fold(s.name), ...s.said].some((n) => words.every((w) => n.split(' ').some((x) => x.startsWith(w)))) && inBox(s.pos, req.within));
    return hits.length ? { results: hits.map((s) => placeOf(s, coord, near)) } : undefined;
  }
  if (call === 'Departures') {
    const s = byId.get(req.at?.value ?? '');
    if (!s) return undefined;
    const t0 = (req.time ?? Math.floor(Date.now() / 1000)) + 180, day = new Date((t0 + 3600) * 1000).toISOString().slice(0, 10);
    const only = req.at.case === 'quay' ? req.at.value : null;
    const departures = [];
    for (let i = 0; departures.length < Math.min(req.limit ?? 20, 24) && i < 60; i++) {
      const [name, category, mode, headsign, label] = s.lines[i % s.lines.length], q = quayFor(s, label);
      if (only && q.id !== only) continue;
      departures.push({ line: { name, category, mode, operator: s.feed === 'oebb' ? 'ÖBB' : 'DB' }, headsign, tripId: `mock:${s.key}:${i}`, serviceDate: day, seq: 0, dep: t0 + i * 240, aimedDep: t0 + i * 240, quayId: q.id, feed: s.feed });
    }
    return { station: placeOf(s, coord), quays: s.quays.map((q) => quayOf(s, q, coord)), departures, realtime: false };
  }
  if (call === 'Plan') {
    const s = byId.get(req.to?.id ?? '');
    // a start by a position within 3 km of one of the stations: the trip is boarded there, after a walk to it
    const here = req.start?.case === 'from' && req.start.value.pos && !req.start.value.id ? [req.start.value.pos.lonE7 / 1e7, req.start.value.pos.latE7 / 1e7] : null;
    const b = here ? STATIONS.find((x) => x !== s && metres(x.pos, here) < 3000) : null;
    if (!s && !b) { rewritten.clear(); return undefined; } // (a trip of the engine's own: its trips are its own again)
    // the reference engine's trip (from Bern, to Zürich HB), its first or last stop said to be these stations
    if (s) req.to = create(pb.PlaceRefSchema, { id: STAND_IN });
    if (b) req.start = { case: 'from', value: create(pb.PlaceRefSchema, { pos: coord(START) }) };
    const res = await upstream('Plan', req);
    if (s) res.to = create(pb.PlaceSchema, placeOf(s, coord));
    for (const j of res.journeys) {
      const kinds = j.legs.map((l) => l.kind.case), first = kinds.indexOf('ride'), last = kinds.lastIndexOf('ride');
      if (last < 0) continue;
      if (s) {
        j.legs.length = last + 1; // (no walk from the platform after it)
        const ride = j.legs[last].kind.value, q = quayOf(s, quayFor(s, s.lines[0][4]), coord);
        ride.to.quay = create(pb.QuaySchema, q);
        ride.feed = s.feed;
        rewrite(ride, ride.to, s, q);
      }
      if (b) {
        const ride = j.legs[first].kind.value, at = quayFor(b, b.lines[0][4]), q = quayOf(b, at, coord);
        ride.from.quay = create(pb.QuaySchema, q);
        ride.feed = b.feed;
        rewrite(ride, ride.from, b, q);
        // the walk to it: from where you are to the boarding point as the engine places it, straight (its times stay
        // the engine's: the train is caught)
        const walk = j.legs[0].kind.case === 'walk' ? j.legs[0].kind.value : null;
        if (walk) {
          const m = Math.round(metres(here, at.pos));
          Object.assign(walk, { from: create(pb.WalkPointSchema, { name: '', pos: coord(here) }), to: create(pb.WalkPointSchema, { name: b.name, pos: coord(at.pos), quay: q }),
            distanceM: m, geometry: encodePath([here, at.pos]), steps: [], levels: [], covered: [],
            stairsUp: 0, stairsDown: 0, lifts: 0, escalators: 0, climbM: 0, descentM: 0, door: undefined, startDoor: undefined, flatter: undefined, approximate: true });
        }
      }
    }
    res.walkOnly = undefined;
    return res;
  }
  if (call === 'GetTrip') {
    const list = rewritten.get(req.id);
    if (!list) return req.id.startsWith('mock:') ? { refuse: [5, 'unknown trip ' + req.id] } : undefined;
    const trip = await upstream('GetTrip', req);
    for (const r of list) {
      const c = trip.calls.find((x) => x.seq === r.seq);
      if (c) c.quay = create(pb.QuaySchema, r.quay);
      trip.feed = r.station.feed;
    }
    return trip;
  }
  return undefined;
}

/** The stations as tools/dach/platform-tiles.mts writes them into tiles (src/platform-tile.ts writePlatformTile()). */
export const tileStations = () => STATIONS.map((s) => ({ id: s.id, name: s.name, pos: s.pos, modes: s.modes,
  edges: s.quays.map((q) => ({ id: q.id, sloid: q.precision === STATION ? '' : q.id, label: q.label, pos: q.pos, level: q.level ?? null, precision: q.precision, source: q.source ?? 'feed' })) }));
