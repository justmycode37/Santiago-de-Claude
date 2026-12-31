//! The indoor envelope of a station. Everything here is in local metres except the level ids.
//! View selection and the active route are inputs to a single build, never part of a station cache.
pub(crate) mod levels;
mod openings;
mod surfaces;
#[cfg(test)]
mod tests;
pub(crate) mod viewer;

use openings::{openings, Crossings};
use serde::{Deserialize, Serialize};
use serde_json::Value;
use surfaces::Face;

type Point = [f64; 2];
type Line = Vec<Point>;
type Segment = [Point; 2];
type Hole = [f64; 5]; // x0, y0, x1, y1, radius
type Node = [f64; 4]; // x, y, level, height (the station can interpolate between floors)
const ROOM_MAX: f64 = 3.4;
const SLAB: f64 = 0.4;

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub(super) enum Question {
    /// The walls of every floor of an open station with their doorways, for a map of its levels.
    Walls(viewer::Handle),
    Polygon(Vec<Line>),
}

impl Question {
    pub(super) fn answer(self) -> Value {
        match self {
            Self::Walls(station) => serde_json::to_value(station.walls()),
            Self::Polygon(rings) => serde_json::to_value(Face::new(&rings, &[], true)),
        }
        .expect("finite station geometry")
    }
}

#[derive(Default)]
struct Plan {
    levels: Vec<Level>,
    nodes: Vec<Node>,
    links: Vec<[usize; 2]>, // measured only
    route: Vec<Node>,
    connectors: Vec<Connector>,
    lifts: Vec<[f64; 4]>, // x,y,lowest z,highest z
    detail: bool,
    overview: bool,
}

#[derive(Default)]
struct Level {
    id: f64,
    z: f64,
    track: bool,
    hidden: bool,
    slabs: Vec<Slab>,
    walls: Vec<Line>,
    measured: Vec<Line>,
    tracks: Vec<Line>,
    rooms: Vec<Room>,
    pins: Vec<Pin>,
    fills: Vec<Line>,
}

struct Slab {
    rings: Vec<Line>,
    z: f64,
    hidden: bool,
}
struct Room {
    i: usize,
    ring: Line,
}
struct Pin {
    i: usize,
    at: Point,
}
struct Connector {
    pts: Vec<[f64; 3]>,
    width: f64,
    ramp: bool,
    hidden: bool,
}

#[derive(Default)]
struct Storey {
    height: f64,
    thickness: f64,
    walls: Vec<Segment>,
    shops: Vec<Shop>,
    fronts: Vec<Front>,
    overview: Vec<Face>,
    floors: Vec<Face>,
    ceilings: Vec<Face>,
    fills: Vec<Face>,
}

struct Shop {
    i: usize,
    lines: Vec<Segment>,
}
struct Front {
    i: usize,
    line: Segment,
}

fn sub(a: Point, b: Point) -> Point {
    [a[0] - b[0], a[1] - b[1]]
}
fn add(a: Point, v: Point, t: f64) -> Point {
    [a[0] + v[0] * t, a[1] + v[1] * t]
}
fn dot(a: Point, b: Point) -> f64 {
    a[0] * b[0] + a[1] * b[1]
}
fn cross(a: Point, b: Point) -> f64 {
    a[0] * b[1] - a[1] * b[0]
}
fn len(a: Point) -> f64 {
    a[0].hypot(a[1])
}
fn distance(p: Point, [a, b]: Segment) -> f64 {
    let v = sub(b, a);
    len(sub(p, add(a, v, (dot(sub(p, a), v) / dot(v, v).max(1e-12)).clamp(0., 1.))))
}
fn edges(r: &[Point]) -> impl Iterator<Item = Segment> + '_ {
    r.iter().zip(r.iter().cycle().skip(1)).map(|(&a, &b)| [a, b])
}
fn inside([x, y]: Point, ring: &[Point]) -> bool {
    edges(ring).fold(false, |odd, [[ax, ay], [bx, by]]| {
        odd ^ ((ay > y) != (by > y) && x < ax + (y - ay) * (bx - ax) / (by - ay))
    })
}
/// Whether two segments cross. Ones that only touch do not.
fn crossing([p, q]: Segment, [a, b]: Segment) -> bool {
    let (u, v) = (sub(q, p), sub(b, a));
    cross(u, sub(a, p)) * cross(u, sub(b, p)) < 0. && cross(v, sub(p, a)) * cross(v, sub(q, a)) < 0.
}
fn bounds(r: &[Point]) -> [f64; 4] {
    r.iter().fold([f64::INFINITY, f64::INFINITY, f64::NEG_INFINITY, f64::NEG_INFINITY], |[l, b, r, t], &[x, y]| {
        [l.min(x), b.min(y), r.max(x), t.max(y)]
    })
}

impl Level {
    fn thickness(&self) -> f64 {
        if self.track {
            1.2
        } else {
            SLAB
        }
    }
    fn shown(&self) -> impl Iterator<Item = &Slab> {
        self.slabs.iter().filter(|s| !s.hidden)
    }

    // Only a floor over a substantial part of the hall can support its ceiling.
    // Adjacent station wings can have interleaved floor numbers at similar heights.
    fn above<'a>(&self, levels: &'a [Level]) -> Option<&'a Level> {
        let mut samples = Vec::new();
        for r in self.shown().filter_map(|s| s.rings.first()) {
            let [l, b, right, top] = bounds(r);
            let step = 4f64.max(((right - l) * (top - b) / 60.).sqrt());
            let nx = ((right - l) / step).round().clamp(0., 4096.) as usize;
            let ny = ((top - b) / step).round().clamp(0., 4096.) as usize;
            for i in 0..nx {
                for j in 0..ny {
                    let p = [l + step * (i as f64 + 0.5), b + step * (j as f64 + 0.5)];
                    if inside(p, r) {
                        samples.push(p)
                    }
                }
            }
        }
        if samples.is_empty() {
            return None;
        }
        levels.iter().filter(|up| up.id > self.id).find(|up| {
            let rings: Vec<_> = up.slabs.iter().filter_map(|s| s.rings.first()).map(|r| (r, bounds(r))).collect();
            let needed = samples.len().div_ceil(6);
            samples
                .iter()
                .filter(|&&[x, y]| {
                    rings
                        .iter()
                        .any(|(r, [l, b, right, t])| x >= *l && x <= *right && y >= *b && y <= *t && inside([x, y], r))
                })
                .nth(needed - 1)
                .is_some()
        })
    }

    fn walls(&self, doors: &Crossings) -> Vec<Segment> {
        let mut out = doors.cut(&self.walls);
        if self.id >= 0. {
            return out;
        }
        out.extend(doors.cut(&self.measured));
        // Complete unsurveyed underground perimeters, leaving platform edges open.
        let near = |lines: &[Line], p, d| lines.iter().any(|l| l.windows(2).any(|e| distance(p, [e[0], e[1]]) < d));
        for r in self.shown().filter_map(|s| s.rings.first()) {
            let mut run = Vec::new();
            for [a, b] in edges(r) {
                let v = sub(b, a);
                if len(v) < 0.05 {
                    continue;
                }
                let n = (len(v) / 2.).ceil().min(10000.) as usize;
                for i in 0..n {
                    let p = add(a, v, (i as f64 + 0.5) / n as f64);
                    if near(&self.measured, p, 1.8) || near(&self.tracks, p, 4.5) {
                        doors.line(&run, &mut out);
                        run.clear();
                    } else {
                        if run.is_empty() {
                            run.push(add(a, v, i as f64 / n as f64))
                        }
                        run.push(add(a, v, (i + 1) as f64 / n as f64));
                    }
                }
            }
            doors.line(&run, &mut out);
        }
        out
    }
}

fn through(route: &[Node], level: f64, ring: &[Point]) -> bool {
    for (i, &[x, y, l, _]) in route.iter().enumerate() {
        if l != level {
            continue;
        }
        let p = [x, y];
        if inside(p, ring) {
            return true;
        }
        let Some(&[x, y, lv, _]) = route.get(i + 1) else { break };
        if lv != level {
            continue;
        }
        let q = [x, y];
        if edges(ring).any(|ab| crossing([p, q], ab)) {
            return true;
        }
    }
    false
}

// A shop recorded as a point occupies at most four metres of the nearest wall, on its own side.
// Occupancy belongs to a wall segment on this floor; identical coordinates upstairs are unrelated.
fn fronts(pins: &[Pin], walls: &[Segment], rooms: &[&Room]) -> Vec<Front> {
    let mut used = std::collections::BTreeMap::<usize, Vec<(f64, f64)>>::new();
    let mut result = Vec::new();
    for &Pin { i, at } in pins {
        if rooms.iter().any(|r| inside(at, &r.ring)) {
            continue;
        }
        let Some((idx, &[a, b])) = walls
            .iter()
            .enumerate()
            .filter_map(|(n, e)| {
                let d = distance(at, *e);
                (d < 5.).then_some((n, e, d))
            })
            .min_by(|a, b| a.2.total_cmp(&b.2))
            .map(|(n, e, _)| (n, e))
        else {
            continue;
        };
        let d = sub(b, a);
        let length = len(d);
        if length < 1.5 {
            continue;
        }
        let t = (dot(sub(at, a), d) / length).clamp(0., length);
        let (lo, hi) = ((t - 2.).max(0.), (t + 2.).min(length));
        let taken = used.entry(idx).or_default();
        if hi - lo < 1.5 || taken.iter().any(|&(s, e)| e.min(hi) - s.max(lo) > 0.5) {
            continue;
        }
        taken.push((lo, hi));
        let start = add(a, [-d[1], d[0]], if cross(d, sub(at, a)) < 0. { -0.04 / length } else { 0.04 / length });
        result.push(Front { i, line: [add(start, d, lo / length), add(start, d, hi / length)] });
    }
    result
}

impl Plan {
    /// The floor over a floor and the height between them.
    fn room<'a>(&'a self, lv: &Level) -> (Option<&'a Level>, f64) {
        let over = lv.above(&self.levels);
        let gap = over.map_or(ROOM_MAX, |up| up.z - lv.z - up.thickness() - 0.05);
        (over, if gap > 0.5 { gap.min(ROOM_MAX) } else { 2.4 })
    }
    fn walls(&self) -> Vec<(f64, Vec<Segment>)> {
        let of = |lv: &Level| (lv.id, lv.walls(&Crossings::of(self, lv, self.room(lv).1)));
        self.levels.iter().map(of).collect()
    }

    /// The levels must lie in order, the lowest first.
    fn storey(&self, lv: &Level) -> Storey {
        let (over, height) = self.room(lv);
        let thickness = lv.thickness();
        let mut out = Storey { height, thickness, ..Storey::default() };
        if self.overview {
            out.overview = lv.shown().map(|s| Face::new(&s.rings, &[], true)).collect();
        }
        let rooms: Vec<_> =
            lv.rooms.iter().filter(|r| r.ring.len() >= 3 && !through(&self.route, lv.id, &r.ring)).collect();
        if !self.detail {
            out.shops = rooms.iter().map(|r| Shop { i: r.i, lines: Vec::new() }).collect();
            return out;
        }
        let doors = Crossings::of(self, lv, height);
        out.walls = lv.walls(&doors);
        out.fronts = fronts(&lv.pins, &out.walls, &rooms);
        for room in rooms {
            let mut ring = room.ring.clone();
            ring.push(ring[0]);
            let mut lines = vec![];
            doors.line(&ring, &mut lines);
            out.shops.push(Shop { i: room.i, lines });
        }
        for s in lv.shown() {
            let cuts = openings(self, s.z - thickness - 2.3, s.z - 0.05, true);
            out.floors.push(Face::new(&s.rings, &cuts, true));
        }
        let cuts = openings(self, lv.z - SLAB - 2.3, lv.z - 0.05, true);
        for r in &lv.fills {
            out.fills.push(Face::new(std::slice::from_ref(r), &cuts, true));
        }
        if lv.id < 0. {
            let wells: Vec<_> =
                over.into_iter().flat_map(|up| &up.slabs).flat_map(|s| s.rings.iter().skip(1)).collect();
            let cuts = openings(self, lv.z + height - 2.4, lv.z + height + 0.6, false);
            for r in lv.shown().filter_map(|s| s.rings.first()).chain(&lv.fills) {
                let mut rings = vec![r.clone()];
                rings.extend(wells.iter().filter(|w| w.iter().all(|&p| inside(p, r))).map(|w| (*w).clone()));
                out.ceilings.push(Face::new(&rings, &cuts, false));
            }
        }
        out
    }
}
