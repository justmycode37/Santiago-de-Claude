// tools/osm_pbf.py answers the OpenStreetMap questions of the data builds from extracts. This makes two tiny extracts
// (pyosmium writes them; the second a neighbouring region that shares an element with the first) and asks them the
// kinds of question the builds ask: Overpass queries, a box with its geometry (build_station3d.py) and the OSM API's
// /map (build_station_layouts.py). Skipped without Python, osmium and shapely.
import assert from "node:assert/strict";
import { execFileSync, spawnSync } from "node:child_process";
import fs from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";

const python = process.env.PYTHON ?? (process.platform === "win32" ? "python" : "python3");
const probe = spawnSync(python, ["-c", "import osmium, shapely"], { stdio: "ignore" });
if (probe.status !== 0) { console.log("skipped: needs python with osmium and shapely"); process.exit(0); }

const dir = fs.mkdtempSync(join(tmpdir(), "osm-pbf-test-"));
const pbf = join(dir, "t.osm.pbf"), pbf2 = join(dir, "u.osm.pbf");
// A square "canton" (7.0–8.0 E, 46.0–47.0 N) with an inner box at 7.4–7.5, 46.4–46.5.
const WRITE = `
import sys, osmium
w = osmium.SimpleWriter(sys.argv[1])
N = osmium.osm.mutable.Node
def node(i, lon, lat, **tags): w.add_node(N(id=i, location=(lon, lat), tags=tags))
node(1, 7.45, 46.45, amenity="toilets", name="in the box")
node(2, 7.80, 46.80, amenity="toilets", name="in the canton")
node(3, 9.00, 46.80, amenity="toilets", name="outside")
node(4, 7.46, 46.46, amenity="bench")
node(5, 7.47, 46.47, shop="bakery", name="Brot")
node(6, 7.47, 46.48, shop="bakery")
node(10, 7.0, 46.0); node(11, 8.0, 46.0); node(12, 8.0, 47.0); node(13, 7.0, 47.0)
node(20, 7.3, 46.45); node(21, 7.6, 46.45)
node(30, 7.41, 46.41); node(31, 7.42, 46.43); node(32, 7.43, 46.41)
node(40, 7.2, 46.2); node(41, 7.3, 46.2)
node(50, 7.1, 46.1, public_transport="platform", level="-1", ref="3")
node(51, 7.2, 46.1, public_transport="platform", level="0")
node(52, 7.3, 46.1, public_transport="platform")
W = osmium.osm.mutable.Way
w.add_way(W(id=100, nodes=[10, 11, 12, 13, 10], tags={"boundary": "administrative"}))
w.add_way(W(id=101, nodes=[20, 21], tags={"shop": "kiosk", "name": "long"}))      # crosses the box with no node in it
w.add_way(W(id=102, nodes=[30, 31, 32], tags={"highway": "bus_guideway"}))
w.add_way(W(id=103, nodes=[40, 41], tags={"highway": "service"}))
R = osmium.osm.mutable.Relation
w.add_relation(R(id=200, members=[("w", 100, "outer")], tags={"type": "boundary", "boundary": "administrative", "admin_level": "4", "ISO3166-2": "CH-XX"}))
w.add_relation(R(id=201, members=[("w", 102, ""), ("n", 40, "stop")], tags={"type": "route", "route": "bus", "ref": "7", "colour": "#ff0000"}))
w.add_relation(R(id=202, members=[("r", 201, "")], tags={"type": "route_master", "route_master": "bus", "ref": "7", "colour": "#ff0000"}))
w.add_relation(R(id=204, members=[("w", 102, "outer"), ("w", 103, "outer")], tags={"type": "multipolygon", "landuse": "grass"}))
w.close()
`;
// The region next door: the toilet in the box again (regions overlap) and a route from it into the first one
const WRITE2 = `
import sys, osmium
w = osmium.SimpleWriter(sys.argv[1])
N = osmium.osm.mutable.Node
w.add_node(N(id=1, location=(7.45, 46.45), tags={"amenity": "toilets", "name": "in the box"}))
w.add_node(N(id=70, location=(8.5, 46.2))); w.add_node(N(id=71, location=(8.6, 46.3)))
w.add_way(osmium.osm.mutable.Way(id=105, nodes=[70, 71], tags={"highway": "primary"}))
w.add_relation(osmium.osm.mutable.Relation(id=203, members=[("w", 103, ""), ("w", 105, "")], tags={"type": "route", "route": "bus", "ref": "8", "colour": "#00ff00"}))
w.close()
`;
fs.writeFileSync(join(dir, "write.py"), WRITE);
fs.writeFileSync(join(dir, "write2.py"), WRITE2);
execFileSync(python, [join(dir, "write.py"), pbf]);
execFileSync(python, [join(dir, "write2.py"), pbf2]);
const tools = fileURLToPath(new URL(".", import.meta.url));

const queries: Record<string, string> = {
  box: `[out:json][bbox:46.4,7.4,46.5,7.5];(nwr[amenity=toilets]; nwr[amenity~"^(toilets|bench)$"][!name];);out center tags;`,
  area: `[out:json];area["ISO3166-2"="CH-XX"][admin_level=4]->.a;(nwr[amenity=toilets](area.a););out center tags;`,
  bakery: `[out:json];nwr[shop](46.4,7.4,46.5,7.5);out tags center;`,
  bakeryNameless: `[out:json][bbox:46.4,7.4,46.5,7.5];nwr[shop]["name"!="Brot"];out tags center;`,
  route: `[out:json];relation["type"~"^(route|route_master)$"]["colour"](46.0,7.0,46.5,7.5);out tags center;`,
  levels: `[out:json];(nwr["public_transport"="platform"]["level"]["level"!="0"];);out tags bb;`,
  set: `[out:json];nwr["amenity"](46.4,7.4,46.5,7.5)->.s;(nwr.s["name"];);out tags center;`,
  keyRegex: `[out:json][bbox:46.4,7.4,46.5,7.5];nwr[amenity][~"^na"~"^in"];out tags center;`,
};
const answers = JSON.parse(execFileSync(python, [fileURLToPath(new URL("./osm_pbf.py", import.meta.url)), "--pbf", pbf, "--batch"],
  { input: JSON.stringify(queries), stdio: ["pipe", "pipe", "ignore"], maxBuffer: 1 << 26 }).toString()) as Record<string, any[]>;
const ids = (name: string) => answers[name].map((e) => `${e.type[0]}${e.id}`);

assert.deepEqual(ids("box"), ["n1", "n4"], "the box: a toilet in it, and the unnamed bench; not the toilet outside it");
assert.deepEqual(ids("area"), ["n1", "n2"], "the area: toilets inside the boundary, not the one east of it");
assert.deepEqual(ids("bakery"), ["n5", "n6", "w101"], "a way crossing the box with no node in it counts, and nodes keep their order first");
assert.deepEqual(ids("bakeryNameless"), ["n6", "w101"], "!= matches a missing tag");
assert.deepEqual(answers.bakery.find((e) => e.id === 101).center, { lat: 46.45, lon: 7.45 }, "a way's centre is the middle of its box");
// the route's centre is the middle of the box of what it lists; the route_master lists only a relation, so has none and is not found
assert.deepEqual(ids("route"), ["r201"], "a relation of relations is not in a box");
assert.deepEqual(answers.route[0].center, { lat: 46.315, lon: 7.315 }, "the route's centre: the middle of its way and its stop");
assert.deepEqual(ids("levels"), ["n50"], "[level] but not level 0, nor no level");
assert.equal(answers.levels[0].lat, 46.1, "a node is a point");
assert.deepEqual(ids("set"), ["n1"], "a set of what has an amenity in the box, then those with a name");
assert.deepEqual(ids("keyRegex"), ["n1"], "[~key~value] regex on both");
console.log("ok    osm_pbf.py answers Overpass-style queries from an extract");

// Two extracts read together: an element in both counts once; a relation gets its members from both
const both = JSON.parse(execFileSync(python, [fileURLToPath(new URL("./osm_pbf.py", import.meta.url)), "--pbf", pbf, "--pbf", pbf2, "--batch"],
  { input: JSON.stringify({ box: queries.box, route: queries.route }), stdio: ["pipe", "pipe", "ignore"], maxBuffer: 1 << 26 }).toString()) as Record<string, any[]>;
assert.deepEqual(both.box.map((e) => `${e.type[0]}${e.id}`), ["n1", "n4"], "the toilet in both extracts, once");
assert.deepEqual(both.route.map((e) => `${e.type[0]}${e.id}`), ["r201", "r203"], "the route into the first region is in its box");
assert.deepEqual(both.route[1].center, { lat: 46.25, lon: 7.9 }, "its centre: the middle of its ways in both extracts");
console.log("ok    osm_pbf.py reads several extracts as one");

const py = (code: string) => JSON.parse(execFileSync(python, ["-c", `import sys, json; sys.path.insert(0, sys.argv[1]); import osm_pbf
${code}`, tools, pbf, pbf2, dir],
  { stdio: ["ignore", "pipe", "ignore"], maxBuffer: 1 << 26 }).toString());
// build_station3d.py: everything in a box with its whole geometry
const geom = py(`print(json.dumps(osm_pbf.box_geom({"b": (46.4, 7.4, 46.5, 7.5)}, sys.argv[2:4])["b"]["elements"]))`) as any[];
assert.deepEqual(geom.map((e) => `${e.type[0]}${e.id}`), ["n1", "n4", "n5", "n6", "w101", "w102", "r204"],
  "tagged nodes in the box (not the bare ones of a way), ways touching it, a multipolygon with a member in it");
const w101 = geom.find((e) => e.id === 101);
assert.deepEqual(w101.geometry, [{ lat: 46.45, lon: 7.3 }, { lat: 46.45, lon: 7.6 }], "a way's whole geometry, beyond the box too");
assert.deepEqual(w101.bounds, { minlat: 46.45, minlon: 7.3, maxlat: 46.45, maxlon: 7.6 });
assert.deepEqual(w101.nodes, [20, 21]);
const r204 = geom.find((e) => e.id === 204);
assert.deepEqual(r204.members[1], { type: "way", ref: 103, role: "outer", geometry: [{ lat: 46.2, lon: 7.2 }, { lat: 46.2, lon: 7.3 }] },
  "a member outside the box has its geometry");
assert.deepEqual(r204.bounds, { minlat: 46.2, minlon: 7.2, maxlat: 46.43, maxlon: 7.43 });
console.log("ok    osm_pbf.py answers a box with its geometry (out body geom)");
// build_station_layouts.py: the OSM API's /map
py(`osm_pbf.api_map({"m": (7.4, 46.4, 7.5, 46.5)}, sys.argv[4], sys.argv[2:4], around=False); print(1)`);
const ids2 = py(`import osmium; print(json.dumps([o.type_str() + str(o.id) for o in osmium.FileProcessor(sys.argv[4] + "/m.osm")]))`);
assert.deepEqual(ids2, ["n1", "n4", "n5", "n6", "n30", "n31", "n32", "w102", "r201", "r202", "r204"],
  "nodes in the box, the ways using them with all their nodes, relations listing them and their parents; not a way crossing with no node in the box, nor members elsewhere");
console.log("ok    osm_pbf.py answers the OSM API's /map");
fs.rmSync(dir, { recursive: true, force: true });
