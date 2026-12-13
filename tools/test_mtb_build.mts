// tools/build_mtb.py on a tiny extract (pyosmium writes it), with made-up heights (north is higher; none past 46.035°):
// which lifts carry bikes (tagged, or a cabin with no tag: "u"); which ways are trails (rated, on a route=mtb relation,
// a bike path; a hiking path with no bike tag and bicycle=no left out); mtb:scale "1;2" as 2 and S6 as 5; the shortest
// route ref; one-way trails drawn backwards and downhill trails drawn uphill turned; a lift drawn summit to valley
// turned; a road leading nowhere pruned, one ending at a lift kept; a vertex shared with another way kept by the
// simplifying; a vertex with no height taking its neighbour's, a trail with none left out; an area under 3 km of
// singletrail left out; lifts mostly in one winter sports area merged into one area named after it, else named after
// the village nearest their lowest bottom station; places near the trails. Skipped without Python and osmium (PYTHON picks the Python).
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
way([(9.0, 46.0), (9.0, 46.032)], highway='path', name='Far', mtb_scale='2')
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
w = osmium.SimpleWriter(sys.argv[1])
for p, i in nodes.items(): w.add_node(osmium.osm.mutable.Node(id=i, location=p))
for i, (p, tags) in enumerate(pois): w.add_node(osmium.osm.mutable.Node(id=1000 + i, location=p, tags=tags))
for i, n, tags in ways: w.add_way(osmium.osm.mutable.Way(id=i, nodes=n, tags=tags))
for i, m, tags in rels: w.add_relation(osmium.osm.mutable.Relation(id=i, members=[('w', x, '') for x in m], tags=tags))
w.close()
r = build_mtb.read([sys.argv[1]])
at = lambda p: None if p[1] > 46.035 else 1000 + (p[1] - 46) * 10000
built = build_mtb.finish(build_mtb.group(r.lifts, r.ways, r.resorts), at, r.places, r.towns, r.resorts)
# one winter sports area kept as three (too big as one), and an area outside it
big = [('Big', [7.0, 46.0, 7.2, 46.2], [[(7.0, 46.0), (7.2, 46.0), (7.2, 46.2), (7.0, 46.2), (7.0, 46.0)]])]
towns = [('Main', (7.05, 46.04)), ('Side', (7.15, 46.04)), ('Out', (7.21, 46.04))]
part = lambda x, n, m: {'lifts': [{'n': n, 'k': 'gondola', 'c': [(x, 46.05), (x, 46.05 + m)]}], 'ways': [], 'near': []}
split = build_mtb.finish([part(7.05, 'LA', .1), part(7.15, 'LB', .01), part(7.19, 'LC', .01), part(7.3, 'LD', .01)], lambda p: 1000, [], towns, big)
print(json.dumps([built, [a['n'] for _, a in split]]))
`;
fs.writeFileSync(join(dir, "t.py"), SCRIPT);
const tools = fileURLToPath(new URL(".", import.meta.url));
type Feat = { n?: string; k?: string; r?: string; d?: number; o?: 1; u?: 1; c: number[][] };
type Area = { n: string; b: number[]; lifts: Feat[]; trails: Feat[]; places: Feat[] };
const [out, split]: [[string, Area][], string[]] = JSON.parse(execFileSync(python, [join(dir, "t.py"), join(dir, "t.osm.pbf"), tools], { encoding: "utf8" }));
fs.rmSync(dir, { recursive: true, force: true });

assert.deepEqual(out.map(([id, a]) => [id, a.n]), [["low", "Low"], ["ski-g", "Ski G"]],
  "named after the winter sports area holding its lifts, else the village nearest the lowest bottom station; Tiny (1 km) left out");
assert.deepEqual(split.sort(), ["Big", "Out", "Out · LC", "Side"],
  "a winter sports area kept as several: the one with the most lift keeps its name, the others take their town's, also after their longest lift when it is taken");
const a = out[1][1];
const bare = (f: Feat) => { const g: Partial<Feat> = { ...f }; delete g.c; return g; };
assert.deepEqual(a.lifts.map(bare).sort((x, y) => x.n!.localeCompare(y.n!)),
  [{ n: "Cy", k: "chair_lift" }, { n: "Far2", k: "gondola" }, { n: "Fu", k: "funicular", u: 1 }, { n: "G", k: "gondola", u: 1 }],
  "cabins with no bike tag count (u), a chair lift only tagged; bicycle=no, a farm cable car and a T-bar do not; lifts 1.5 km apart in one ski area: one area");
assert.deepEqual(a.lifts.find((l) => l.n === "G")!.c, [[8, 46], [8, 46.02]], "a lift drawn summit to valley: turned");
const trail = (n: string) => a.trails.find((t) => t.n === n);
assert.deepEqual(a.trails.map((t) => t.n).sort(), ["Bikes ok", "Down", "Edge", "Flow", "One way", "Routed", "Steep", "To lift"],
  "no hiking path, bicycle=no, a road leading nowhere or a trail with no heights; a road ending at a lift kept");
assert.deepEqual(bare(trail("Flow")!), { n: "Flow", d: 2, k: "path" }, "mtb:scale 1;2: S2");
assert.deepEqual(trail("Flow")!.c, [[8, 46, 1000], [8, 46.01, 1100], [8, 46.03, 1300]], "simplified, the shared vertex kept; z in whole metres");
assert.equal(trail("Steep")!.d, 5, "S6 as S5");
assert.deepEqual(bare(trail("Routed")!), { n: "Routed", r: "1", k: "path" }, "on route=mtb relations: the shortest ref, no difficulty");
assert.deepEqual(bare(trail("Bikes ok")!), { n: "Bikes ok", k: "path" }, "a path with bicycle=yes");
assert.deepEqual([trail("One way")!.o, trail("One way")!.c[0]], [1, [8.003, 46, 1000]], "oneway=-1: turned, one way");
assert.deepEqual([trail("Down")!.o, trail("Down")!.c[0]], [1, [8.004, 46.015, 1150]], "a downhill trail drawn uphill: turned, one way");
assert.deepEqual(trail("Edge")!.c, [[8, 46.03, 1300], [8, 46.036, 1300]], "a vertex with no height: its neighbour's");
assert.deepEqual(a.places.map((p) => `${p.n} ${p.k}`).sort(), ["Hut alpine_hut", "Repair station bicycle_repair_station", "Top cafe"],
  "places by the trails, a repair station with no name as one; not one with no name, nor one far off");
console.log("test_mtb_build: ok");
