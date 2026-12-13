// tools/build_ski.py on a tiny extract (pyosmium writes it): a lift drawn as several ways sharing its time, ridden on
// with no second wait; sections with times of their own, lifts meeting head to head and pieces turning back apart; extreme runs as freeride; a run's
// name, number and difficulty from its route=piste relations only where the way has none and they all agree; a
// restaurant mapped as a point and as its building once. Skipped without Python and osmium (PYTHON picks the Python).
import assert from "node:assert/strict";
import { execFileSync, spawnSync } from "node:child_process";
import fs from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";

const python = process.env.PYTHON ?? (process.platform === "win32" ? "python" : "python3");
if (spawnSync(python, ["-c", "import osmium"], { stdio: "ignore" }).status !== 0) { console.log("skipped: needs python with osmium"); process.exit(0); }

const dir = fs.mkdtempSync(join(tmpdir(), "ski-build-test-"));
const SCRIPT = `
import json, sys, osmium
sys.path.insert(0, sys.argv[2])
import build_ski
w = osmium.SimpleWriter(sys.argv[1])
def node(i, lon, lat, **tags): w.add_node(osmium.osm.mutable.Node(id=i, location=(lon, lat), tags=tags))
def way(i, nodes, **tags): w.add_way(osmium.osm.mutable.Way(id=i, nodes=nodes, tags={k.replace('_', ':'): v for k, v in tags.items()}))
def rel(i, ways, **tags): w.add_relation(osmium.osm.mutable.Relation(id=i, members=[('w', x, '') for x in ways], tags={k.replace('_', ':'): v for k, v in tags.items()}))
for i, lon, lat in [(1, 8, 46), (2, 8, 46.0034), (3, 8, 46.00346), (4, 8, 46.0081),        # Zw: 378 m, 7 m, 516 m
                    (10, 8.01, 46), (11, 8.01, 46.01), (12, 8.01, 46.01004),               # Bf: 1.1 km and a 4 m stub
                    (20, 8.02, 46), (21, 8.02, 46.011), (22, 8.02, 46.027),                # Ku: two sections
                    (30, 8.03, 46), (31, 8.03, 46.005), (32, 8.03, 46.01),                 # Ma: head to head
                    (40, 8.04, 46), (41, 8.04, 46.005),                                    # Tb: up and back
                    (45, 8.025, 46), (46, 8.025, 46.01), (47, 8.025, 46.0102), (48, 8.025, 46.02),  # Mn: a stub between sections
                    (42, 8.045, 46), (43, 8.045, 46.0045), (44, 8.045, 46.00425),          # Rv: 500 m, a 28 m stub back
                    (50, 8.05, 46.01), (51, 8.05, 46), (52, 8.06, 46.01), (53, 8.06, 46), (54, 8.065, 46.01), (55, 8.065, 46),
                    (56, 8.068, 46.01), (57, 8.068, 46), (58, 8.069, 46.01), (59, 8.069, 46),
                    (61, 8.0695, 46), (62, 8.0705, 46), (63, 8.0705, 46.001), (64, 8.0695, 46.001)]:
    node(i, lon, lat)
node(60, 8.07, 46.0005, amenity='restaurant', name='Hut')  # in its building
node(65, 8.07, 46.0005, amenity='cafe', name='Hut')        # another kind
node(66, 8.09, 46, amenity='restaurant', name='Hut')       # another place of that name
way(100, [1, 2], aerialway='t-bar', name='Zw', aerialway_duration='5:40')
way(101, [2, 3], aerialway='t-bar', name='Zw', aerialway_duration='5:40')
way(102, [3, 4], aerialway='t-bar', name='Zw', aerialway_duration='5:40')
way(110, [10, 11], aerialway='drag_lift', name='Bf')
way(111, [11, 12], aerialway='drag_lift', name='Bf')
way(120, [20, 21], aerialway='gondola', name='Ku', aerialway_duration='4.7')
way(121, [21, 22], aerialway='gondola', name='Ku', aerialway_duration='6.1')
way(125, [45, 46], aerialway='gondola', name='Mn', aerialway_duration='5')
way(126, [46, 47], aerialway='gondola', name='Mn')
way(127, [47, 48], aerialway='gondola', name='Mn', aerialway_duration='6')
way(130, [30, 31], aerialway='platter', name='Ma')
way(131, [32, 31], aerialway='platter', name='Ma')
way(140, [40, 41], aerialway='t-bar', name='Tb', aerialway_duration='5')
way(141, [41, 40], aerialway='t-bar', name='Tb', aerialway_duration='5')
way(142, [42, 43], aerialway='t-bar', name='Rv')
way(143, [43, 44], aerialway='t-bar', name='Rv')
way(300, [50, 51], piste_type='downhill', name='Couloir', piste_difficulty='extreme')
way(301, [52, 53], piste_type='downhill')
way(302, [54, 55], piste_type='downhill', name='Own', piste_difficulty='advanced')
way(303, [56, 57], piste_type='downhill')
way(304, [58, 59], piste_type='downhill')
way(310, [61, 62, 63, 64, 61], amenity='restaurant', name='Hut', building='yes')
rel(400, [301, 302, 303], route='piste', piste_type='downhill', name='Rel', piste_ref='7', piste_difficulty='easy')
rel(401, [303], route='piste', piste_type='downhill', name='Other')
rel(402, [304], route='piste', piste_type='nordic', name='Loipe')
w.close()
r = build_ski.Read()
r.apply_file(sys.argv[1], locations=True)
r.finish()
build_ski.chain_lifts(r.lifts)
print(json.dumps({'lifts': r.lifts, 'pistes': r.pistes, 'places': r.places}))
`;
fs.writeFileSync(join(dir, "t.py"), SCRIPT);
const tools = fileURLToPath(new URL(".", import.meta.url));
type Feat = { n?: string; k?: string; r?: string; d?: string; s?: number; j?: 1; c: number[][] };
const out: { lifts: Feat[]; pistes: Feat[]; places: Feat[] } = JSON.parse(execFileSync(python, [join(dir, "t.py"), join(dir, "t.osm.pbf"), tools], { encoding: "utf8" }));
fs.rmSync(dir, { recursive: true, force: true });

const lifts = (n: string) => out.lifts.filter((l) => l.n === n);
const pieces = (n: string) => lifts(n).map((l) => [l.s, l.j]);
assert.deepEqual(pieces("Zw"), [[143, undefined], [3, 1], [195, 1]], "pieces with one ride time: shared by length, ridden on");
assert.deepEqual(pieces("Bf"), [[undefined, undefined], [undefined, 1]], "a stub with no time: ridden on");
assert.deepEqual(pieces("Ku"), [[282, undefined], [366, undefined]], "sections with times of their own: a wait each");
assert.deepEqual(pieces("Mn"), [[300, undefined], [undefined, 1], [360, undefined]], "a stub between sections: the second still boarded");
assert.deepEqual(pieces("Ma"), [[undefined, undefined], [undefined, undefined]], "lifts meeting head to head: apart");
assert.deepEqual(pieces("Tb"), [[300, undefined], [300, undefined]], "a piece going back: apart");
assert.deepEqual(pieces("Rv"), [[undefined, undefined], [undefined, undefined]], "a stub going back: apart");
const piste = (lon: number) => { const p = { ...out.pistes.find((q) => q.c[0][0] === lon)! }; delete (p as Partial<Feat>).c; return p; };
assert.deepEqual(piste(8.05), { n: "Couloir", d: "freeride" }, "extreme: freeride");
assert.deepEqual(piste(8.06), { n: "Rel", r: "7", d: "easy" }, "an unnamed run: its relation's name, number, difficulty");
assert.deepEqual(piste(8.065), { n: "Own", r: "7", d: "advanced" }, "the way's own tags win");
assert.deepEqual(piste(8.068), {}, "relations that disagree: nothing");
assert.deepEqual(piste(8.069), {}, "not a downhill relation: nothing");
assert.deepEqual(out.places.map((p) => `${p.n} ${p.k} ${p.c}`), ["Hut cafe 8.07,46.0005", "Hut restaurant 8.09,46", "Hut restaurant 8.0699,46.0004"],
  "a restaurant mapped as a point in its building: once (the building); another kind or place of that name: kept");
console.log("test_ski_build: ok");
