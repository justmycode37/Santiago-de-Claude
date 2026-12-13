// tools/build_mtb.py on a tiny extract (pyosmium writes it), with made-up heights (north is higher; none past 46.035°):
// which lifts carry bikes (tagged, or a cabin with no tag: "u"); which ways are trails (rated, on a route=mtb relation,
// a bike path; a hiking path with no bike tag and bicycle=no left out); mtb:scale "1;2" as 2 and S6 as 5; the shortest
// route ref; one-way trails drawn backwards and downhill trails drawn uphill turned; a lift drawn summit to valley
// turned; a road leading nowhere pruned, one ending at a lift kept; a vertex shared with another way kept by the
// simplifying; a vertex with no height taking its neighbour's, a trail with none left out; an area under 3 km of
// singletrail left out; lifts mostly in one winter sports area merged into one area named after it, else named after
// the village nearest their lowest bottom station; places near the trails; lift pieces joined unless a station is
// between; a lift with no bike tag kept only in a ski area or by a rated trail; inclined lifts out; bicycle, then
// vehicle, then access, each per direction; bicycle:forward/backward, roundabouts, oneway:bicycle=no; a road split where it joins, only
// its dangling pieces pruned; a closed line simplified; a passing loop ridden through (a piece drawn backwards too, one rejoining at an inner vertex); lifts named differently not joined through an unnamed piece; oneway:bicycle=no over a vehicle ban one way; agricultural, forestry, delivery
// and closed both ways not ridden; a route with no ref by its name; a trail by a lift's top measured to its segments. Skipped without Python and osmium (PYTHON picks the Python).
import assert from "node:assert/strict";
import { execFileSync, spawnSync } from "node:child_process";
import fs from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";

const python = process.env.PYTHON ?? (process.platform === "win32" ? "python" : "python3");
if (spawnSync(python, ["-c", "import osmium"], { stdio: "ignore" }).status !== 0) { console.log("skipped: needs python with osmium"); process.exit(0); }

const dir = fs.mkdtempSync(join(tmpdir(), "mtb-build-test-"));
const SCRIPT = `
import json, sys, osmium
sys.path.insert(0, sys.argv[2])
import build_mtb
nodes, ways, rels, pois = {}, [], [], []
def nid(p): return nodes.setdefault(p, len(nodes) + 1)
def way(pts, **tags):
    ways.append((len(ways) + 100, [nid(p) for p in pts], {k.replace('_', ':'): v for k, v in tags.items()}))
    return ways[-1][0]
def poi(lon, lat, **tags): pois.append(((lon, lat), tags))
way([(8.0, 46.02), (8.0, 46.0)], aerialway='gondola', name='G')                  # no bike tag, drawn summit to valley
way([(8.005, 46.0), (8.005, 46.01)], aerialway='chair_lift', name='Ch')         # a chair lift with no bike tag
way([(8.006, 46.0), (8.006, 46.01)], aerialway='chair_lift', name='Cy', aerialway_bicycle='summer')
way([(8.008, 46.0), (8.008, 46.01)], aerialway='gondola', name='Gn', bicycle='no')
way([(8.009, 46.0), (8.009, 46.01)], aerialway='cable_car', name='Farm', aerialway_occupancy='4')
way([(8.011, 46.0), (8.011, 46.01)], aerialway='t-bar', name='Tb', bicycle='yes')
way([(8.01, 46.0), (8.01, 46.005)], railway='funicular', name='Fu')
way([(8.03, 46.0), (8.03, 46.01)], aerialway='gondola', name='Far2', bicycle='yes')  # 1.5 km off, in the same ski area
way([(7.99, 45.995), (8.04, 45.995), (8.04, 46.025), (7.99, 46.025), (7.99, 45.995)], landuse='winter_sports', name='Ski G')
for a, b in ((46.0, 46.003), (46.003, 46.006), (46.006, 46.009)):  # one funicular in three ways, a station at the second join
    way([(8.02, a), (8.02, b)], railway='funicular', name='Fn', bicycle='yes', aerialway_duration='3')
way([(9.002, 46.0), (9.002, 46.02)], aerialway='gondola', name='Bikelift')      # no bike tag, a rated trail by its top
way([(9.004, 46.012), (9.004, 46.02)], aerialway='gondola', name='Flatlift')    # the same, but climbing 80 m: a town's
way([(9.02, 46.0), (9.02, 46.005)], aerialway='gondola', name='Townlift')       # no bike tag, nothing by its top
way([(9.01, 46.0), (9.01, 46.003)], railway='funicular', name='Schrägaufzug X', bicycle='yes')
way([(8.0125, 46.0), (8.0125, 46.01)], highway='track', name='Vehicle no', vehicle='no', mtb_scale='1')
way([(8.0135, 46.0), (8.0135, 46.01)], highway='path', name='Sidepath', bicycle='use_sidepath', mtb_scale='1')
way([(8.0145, 46.0), (8.0145, 46.01)], highway='path', name='Access no', access='no', bicycle='yes', mtb_scale='1')
way([(8.0155, 46.0), (8.0155, 46.01)], highway='path', name='Fwd no', bicycle_forward='no', mtb_scale='1')
way([(8.0165, 46.0), (8.0165, 46.01)], highway='path', name='Round', junction='roundabout', mtb_scale='1')
way([(8.0175, 46.0), (8.0175, 46.01)], highway='path', name='Both', mtb_type='downhill', oneway='no', mtb_scale='2')
way([(8.0185, 46.0), (8.0185, 46.01)], highway='path', name='Bike both', oneway='yes', oneway_bicycle='no', mtb_scale='1')
way([(8.033, 46.008), (8.0303, 46.0103), (8.0345, 46.0145), (8.037, 46.018)], highway='track', name='Link')  # lift to trail
way([(8.0345, 46.0145), (8.0345, 46.024)], highway='path', name='T2', mtb_scale='1')
way([(8.024, 46.019), (8.025, 46.019), (8.026, 46.019), (8.026, 46.021), (8.024, 46.021), (8.024, 46.019)], highway='path', name='Ring', mtb_scale='1')
way([(8.022, 46.0), (8.022, 46.003)], railway='funicular', name='Lp', bicycle='yes')  # a passing loop half way
way([(8.022, 46.003), (8.0222, 46.0035), (8.022, 46.004)], railway='funicular', name='Lp', bicycle='yes')
way([(8.022, 46.003), (8.0218, 46.0035), (8.022, 46.004)], railway='funicular', name='Lp', bicycle='yes')
way([(8.022, 46.004), (8.022, 46.008)], railway='funicular', name='Lp', bicycle='yes')
for x in (8.0232, 8.0228):  # a passing loop, each track in two ways
    way([(8.023, 46.003), (x, 46.0035)], railway='funicular', name='Lq', bicycle='yes')
    way([(x, 46.0035), (8.023, 46.004)], railway='funicular', name='Lq', bicycle='yes')
way([(8.023, 46.0), (8.023, 46.003)], railway='funicular', name='Lq', bicycle='yes')
way([(8.023, 46.004), (8.023, 46.008)], railway='funicular', name='Lq', bicycle='yes')
way([(8.021, 46.0), (8.021, 46.003)], railway='funicular', name='Lr', bicycle='yes')  # a passing loop, one piece drawn backwards
way([(8.021, 46.003), (8.0212, 46.0035)], railway='funicular', name='Lr', bicycle='yes')
way([(8.021, 46.004), (8.0212, 46.0035)], railway='funicular', name='Lr', bicycle='yes')
way([(8.021, 46.003), (8.0208, 46.0035)], railway='funicular', name='Lr', bicycle='yes')
way([(8.0208, 46.0035), (8.021, 46.004)], railway='funicular', name='Lr', bicycle='yes')
way([(8.021, 46.004), (8.021, 46.008)], railway='funicular', name='Lr', bicycle='yes')
way([(8.031, 46.0), (8.031, 46.005)], aerialway='gondola', name='Slow', bicycle='yes', aerialway_duration='35')  # 75 min joined
way([(8.031, 46.005), (8.031, 46.01)], aerialway='gondola', name='Slow', bicycle='yes', aerialway_duration='40')
way([(8.039, 46.0), (8.039, 46.008)], highway='track', name='Fwd yes', bicycle='no', bicycle_forward='yes', mtb_scale='1')
way([(8.0393, 46.0), (8.0393, 46.008)], highway='path', name='Veh back', vehicle_backward='private', mtb_scale='1')
way([(8.0396, 46.0), (8.0396, 46.008)], highway='path', name='Bike veh', bicycle='yes', vehicle_backward='private', mtb_scale='1')
way([(8.024, 46.0), (8.024, 46.005), (8.024, 46.01)], aerialway='gondola', name='Neg', bicycle='yes', aerialway_duration='-5')
way([(8.0236, 46.009), (8.0236, 46.011)], highway='path', name='Pass', mtb_scale='1')  # 31 m from Neg's top, its vertices farther
poi(8.0245, 46.005, amenity='restaurant', name='Mid lift')  # by Neg's middle, far from its ends and the trails
way([(8.036, 46.0), (8.036, 46.008)], highway='path', name='Fwd sidepath', bicycle_forward='use_sidepath', mtb_scale='1')
way([(8.037, 46.0), (8.037, 46.008)], highway='path', name='Back private', bicycle_backward='private', mtb_scale='1')
way([(8.038, 46.0), (8.038, 46.008)], highway='path', name='Oneway fwd no', oneway='yes', bicycle_forward='no', mtb_scale='1')
way([(8.025, 46.0), (8.025, 46.01)], highway='track', name='Agri', access='agricultural;forestry', mtb_scale='1')
way([(8.026, 46.0), (8.026, 46.01)], highway='track', name='Delivery', vehicle='delivery', mtb_scale='1')
way([(8.027, 46.0), (8.027, 46.01)], highway='path', name='Both no', bicycle_forward='no', bicycle_backward='dismount', mtb_scale='1')
r2 = way([(8.028, 46.0), (8.028, 46.01)], highway='path', name='Named route')
r3 = way([(8.029, 46.0), (8.029, 46.01)], highway='path', name='Plain route')
rels += [(402, [r2], {'route': 'mtb', 'name': 'Panorama'}), (403, [r3], {'route': 'mtb'})]
way([(8.0, 46.0), (8.0, 46.01), (8.00001, 46.02), (8.0, 46.03)], highway='path', name='Flow', mtb_scale='1;2')
way([(8.001, 46.0), (8.001, 46.001)], highway='path', name='Steep', mtb_scale='6')
way([(8.002, 46.0), (8.002, 46.01)], highway='path', name='Hike')
way([(8.0, 46.01), (8.003, 46.012)], highway='path', name='Bikes ok', bicycle='yes')
r1 = way([(8.007, 46.0), (8.007, 46.01)], highway='path', name='Routed')
way([(8.0035, 46.0), (8.0035, 46.01)], highway='track', name='No bikes', bicycle='no', mtb_scale='1')
way([(8.0, 46.03), (8.03, 46.03)], highway='residential', name='Dead end')
way([(8.0, 46.01), (8.0105, 46.0055)], highway='track', name='To lift')
way([(8.003, 46.01), (8.003, 46.0)], highway='path', name='One way', bicycle='designated', oneway='-1')
way([(8.004, 46.005), (8.004, 46.015)], highway='path', name='Down', mtb_scale='3', mtb_type='downhill')
way([(8.0, 46.03), (8.0, 46.036)], highway='path', name='Edge', mtb_scale='1')
way([(8.002, 46.036), (8.002, 46.037)], highway='path', name='Abroad', mtb_scale='1')
way([(9.0, 46.0), (9.0, 46.01)], aerialway='gondola', name='Solo', bicycle='yes')
way([(9.0, 46.0), (9.0, 46.032)], highway='path', name='Far', mtb_scale='2')  # (Bikelift's top 150 m off its middle)
way([(10.0, 46.0), (10.0, 46.01)], aerialway='gondola', name='Tiny', bicycle='yes')
way([(10.0, 46.0), (10.0, 46.009)], highway='path', name='Short', mtb_scale='2')
rels += [(400, [r1], {'route': 'mtb', 'ref': '644'}), (401, [r1], {'route': 'mtb', 'ref': '1'})]
poi(8.0, 45.999, place='village', name='Low')
poi(8.0, 46.021, place='village', name='High')
poi(8.0003, 46.0302, amenity='cafe', name='Top')
poi(8.0002, 46.0101, amenity='bicycle_repair_station')
poi(8.0004, 46.0201, tourism='alpine_hut', name='Hut')
poi(8.0, 46.0, amenity='restaurant')
poi(8.0, 45.98, shop='bicycle', name='Bikes')
poi(8.02, 46.006, railway='station', name='Mid')
w = osmium.SimpleWriter(sys.argv[1])
for p, i in nodes.items(): w.add_node(osmium.osm.mutable.Node(id=i, location=p))
for i, (p, tags) in enumerate(pois): w.add_node(osmium.osm.mutable.Node(id=1000 + i, location=p, tags=tags))
for i, n, tags in ways: w.add_way(osmium.osm.mutable.Way(id=i, nodes=n, tags=tags))
for i, m, tags in rels: w.add_relation(osmium.osm.mutable.Relation(id=i, members=[('w', x, '') for x in m], tags=tags))
w.close()
r = build_mtb.read([sys.argv[1]])
at = lambda p: None if p[1] > 46.035 else 1000 + (p[1] - 46) * 10000
built = build_mtb.finish(build_mtb.group(build_mtb.bike_lifts(r, at), r.ways, r.resorts), at, r.places, r.towns, r.resorts)
# one winter sports area kept as three (too big as one), and an area outside it
big = [('Big', [7.0, 46.0, 7.2, 46.2], [[(7.0, 46.0), (7.2, 46.0), (7.2, 46.2), (7.0, 46.2), (7.0, 46.0)]])]
towns = [('Main', (7.05, 46.04)), ('Side', (7.15, 46.04)), ('Out', (7.21, 46.04))]
part = lambda x, n, m: {'lifts': [{'n': n, 'k': 'gondola', 'c': [(x, 46.05), (x, 46.05 + m)]}], 'ways': []}
split = build_mtb.finish([part(7.05, 'LA', .1), part(7.15, 'LB', .01), part(7.19, 'LC', .01), part(7.3, 'LD', .01)], lambda p: 1000, [], towns, big)
assert build_mtb.dp([(8, 46), (8, 46), (8, 46)], 2) == [(8, 46), (8, 46)], 'a line of one point: its ends'
g = lambda n, *c: {'n': n, 'k': 'funicular', 'c': list(c)}
j, _ = build_mtb.join_lifts([g('Li', (8, 46), (8, 46.003)), g('Li', (8, 46.003), (8, 46.004), (8, 46.008)),
                             g('Li', (8, 46.003), (8.0002, 46.0035), (8, 46.004))], lambda p: False)
assert [l['c'] for l in j] == [[(8, 46), (8, 46.003), (8, 46.004), (8, 46.008)]], 'a passing loop rejoining a track at an inner vertex: ridden through'
j, _ = build_mtb.join_lifts([dict(g('East', (8, 46), (8, 46.001)), k='gondola'), dict(g('', (8, 46.002), (8, 46.001)), k='gondola'),
                             dict(g('West', (8, 46.002), (8, 46.003)), k='gondola')], lambda p: False)
assert sorted(l['n'] for l in j) == ['East', 'West'], 'lifts named differently: not joined through a piece with no name'
assert build_mtb.direction({'highway': 'path', 'oneway:bicycle': 'no', 'vehicle:backward': 'no'}) == 0, 'oneway:bicycle=no over vehicle:backward=no'
assert build_mtb.direction({'oneway:bicycle': 'no', 'bicycle:backward': 'no'}) == 1, '... but not over bicycle:backward=no'
assert build_mtb.direction({'oneway:bicycle': 'no', 'access:forward': 'private', 'access:backward': 'forestry'}) is None, '... nor over a private or work-only one'
assert build_mtb.direction({'oneway:bicycle': 'no', 'vehicle': 'no', 'vehicle:forward': 'yes'}) == 1, '... nor over vehicle:forward=yes'
print(json.dumps([built, [a['n'] for _, a in split]]))
`;
fs.writeFileSync(join(dir, "t.py"), SCRIPT);
const tools = fileURLToPath(new URL(".", import.meta.url));
type Feat = { n?: string; k?: string; r?: string; d?: number; o?: 1; u?: 1; s?: number; j?: 1; c: number[][] };
type Area = { n: string; b: number[]; lifts: Feat[]; trails: Feat[]; places: Feat[] };
const [out, split]: [[string, Area][], string[]] = JSON.parse(execFileSync(python, [join(dir, "t.py"), join(dir, "t.osm.pbf"), tools], { encoding: "utf8" }));
fs.rmSync(dir, { recursive: true, force: true });

assert.deepEqual(out.map(([id, a]) => [id, a.n]), [["low", "Low"], ["ski-g", "Ski G"]],
  "named after the winter sports area holding its lifts, else the village nearest the lowest bottom station; Tiny (1 km) left out");
assert.deepEqual(out[0][1].lifts.map((l) => l.n).sort(), ["Bikelift", "Solo"],
  "a lift with no bike tag kept with a rated trail by its top and a climb of 150 m, not with nothing there, nor climbing less, nor outside a ski area; an inclined lift left out");
assert.deepEqual(split.sort(), ["Big", "Out", "Out · LC", "Side"],
  "a winter sports area kept as several: the one with the most lift keeps its name, the others take their town's, also after their longest lift when it is taken");
const a = out[1][1];
const bare = (f: Feat) => { const g: Partial<Feat> = { ...f }; delete g.c; return g; };
assert.deepEqual(a.lifts.filter((l) => !["Fn", "Lp", "Lq", "Lr"].includes(l.n!)).map(bare).sort((x, y) => x.n!.localeCompare(y.n!)),
  [{ n: "Cy", k: "chair_lift" }, { n: "Far2", k: "gondola" }, { n: "Fu", k: "funicular", u: 1 }, { n: "G", k: "gondola", u: 1 }, { n: "Neg", k: "gondola" }, { n: "Slow", k: "gondola" }],
  "cabins with no bike tag count (u), a chair lift only tagged; bicycle=no, a farm cable car and a T-bar do not; lifts 1.5 km apart in one ski area: one area; a negative ride time dropped, " +
  "as is one over an hour once joined");
assert.deepEqual(a.lifts.filter((l) => l.n === "Fn").map((l) => [l.c, l.s, l.j]), [[[[8.02, 46], [8.02, 46.003], [8.02, 46.006]], 120, undefined], [[[8.02, 46.006], [8.02, 46.009]], 60, 1]],
  "pieces of a lift meeting at no station: one lift; at a station: ridden on (j), the time shared");
assert.deepEqual(a.lifts.find((l) => l.n === "G")!.c, [[8, 46], [8, 46.02]], "a lift drawn summit to valley: turned");
const trail = (n: string) => a.trails.find((t) => t.n === n);
assert.deepEqual(a.trails.map((t) => t.n).sort(), ["Access no", "Back private", "Bike both", "Bike veh", "Bikes ok", "Both", "Down", "Edge", "Flow", "Fwd no", "Fwd sidepath",
  "Fwd yes", "Link", "Named route", "One way", "Pass", "Plain route", "Ring", "Round", "Routed", "Steep", "T2", "To lift", "Veh back"],
  "no hiking path, bicycle=no, vehicle=no, use_sidepath, access=agricultural;forestry, vehicle=delivery, no bike either way (oneway=yes with " +
  "bicycle:forward=no too), a road leading nowhere " +
  "or a trail with no heights; access=no with bicycle=yes and a road ending at a lift kept");
assert.deepEqual([trail("Named route")!.r, trail("Plain route")!.r], ["Panorama", "MTB"], "a route=mtb with no ref: its name, else MTB");
assert.deepEqual(a.lifts.filter((l) => l.n === "Lp").map((l) => l.c.length), [5], "a funicular's passing loop: one track, ridden through");
assert.deepEqual(a.lifts.filter((l) => l.n === "Lq").map((l) => l.c.length), [5], "a passing loop with each track in two ways: one track, ridden through");
assert.deepEqual(a.lifts.filter((l) => l.n === "Lr").map((l) => [l.c[0], l.c.length]), [[[8.021, 46], 5]],
  "a passing loop with a piece of a track drawn backwards: one track, ridden through");
assert.deepEqual(trail("Pass")!.c, [[8.0236, 46.009, 1090], [8.0236, 46.01, 1100], [8.0236, 46.011, 1110]],
  "a trail passing a lift end within 40 m, its vertices farther: a vertex there");
assert.deepEqual(trail("Link")!.c, [[8.0303, 46.0103, 1103], [8.0345, 46.0145, 1145]], "a road's dangling ends pruned, the piece joining a lift and a trail kept");
assert.deepEqual(trail("Ring")!.c.map((p) => p.slice(0, 2)), [[8.024, 46.019], [8.026, 46.019], [8.026, 46.021], [8.024, 46.021], [8.024, 46.019]],
  "a closed line simplified to its corners, not to a point");
assert.deepEqual(["Fwd no", "Round", "Both", "Bike both", "Fwd sidepath", "Back private", "Fwd yes", "Veh back", "Bike veh"].map((n) => [trail(n)!.o, trail(n)!.c[0][1]]),
  [[1, 46.01], [1, 46], [undefined, 46], [undefined, 46], [1, 46.008], [1, 46], [1, 46], [1, 46], [undefined, 46]],
  "bicycle:forward=no and =use_sidepath: one way, turned; bicycle:backward=private one way; a roundabout one way; a downhill trail with oneway=no " +
  "and oneway=yes with oneway:bicycle=no both ways; bicycle=no with bicycle:forward=yes and vehicle:backward=private one way; " +
  "bicycle=yes over vehicle:backward=private both ways");
assert.deepEqual(bare(trail("Flow")!), { n: "Flow", d: 2, k: "path" }, "mtb:scale 1;2: S2");
assert.deepEqual(trail("Flow")!.c, [[8, 46, 1000], [8, 46.01, 1100], [8, 46.02, 1200], [8, 46.03, 1300]],
  "simplified, the shared vertex kept, the point by G's top on it (not its own vertex 1 m off) added back; z in whole metres");
assert.equal(trail("Steep")!.d, 5, "S6 as S5");
assert.deepEqual(bare(trail("Routed")!), { n: "Routed", r: "1", k: "path" }, "on route=mtb relations: the shortest ref, no difficulty");
assert.deepEqual(bare(trail("Bikes ok")!), { n: "Bikes ok", k: "path" }, "a path with bicycle=yes");
assert.deepEqual([trail("One way")!.o, trail("One way")!.c[0]], [1, [8.003, 46, 1000]], "oneway=-1: turned, one way");
assert.deepEqual([trail("Down")!.o, trail("Down")!.c[0]], [1, [8.004, 46.015, 1150]], "a downhill trail drawn uphill: turned, one way");
assert.deepEqual(trail("Edge")!.c, [[8, 46.03, 1300], [8, 46.036, 1300]], "a vertex with no height: its neighbour's");
assert.deepEqual(a.places.map((p) => `${p.n} ${p.k}`).sort(), ["Hut alpine_hut", "Repair station bicycle_repair_station", "Top cafe"],
  "places by the trails, a repair station with no name as one; not one with no name, nor one far off, nor one by a lift's middle only");
console.log("test_mtb_build: ok");
