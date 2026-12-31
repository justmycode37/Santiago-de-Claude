//! The way as somebody walks it: corners rounded, away from walls, through the
//! middle of doorways. A way that Rust already laid on the floors keeps its line.
use super::{
    mesh::{left, unit},
    world::{covers, World},
    *,
};
use std::collections::HashMap;

const CLEAR: f64 = 0.65;
const OPEN: f64 = 2.8;

/// A route as every command takes it. Rows are east, north, level, height and metres along the graph.
#[derive(Deserialize, Default, Clone)]
#[serde(default)]
pub(super) struct Route {
    pub points: Vec<Row>,
    pub steps: Vec<Step>,
    pub laid: bool,
}
pub(super) type Row = [f64; 5];
#[derive(Deserialize, Clone)]
pub(super) struct Step {
    pub from: usize,
    pub to: usize,
    #[serde(default)]
    pub seconds: f64,
    pub kind: String,
}
impl Step {
    pub fn walk(&self) -> bool {
        matches!(self.kind.as_str(), "walk" | "arrive")
    }
}

#[derive(Serialize, Deserialize, Default)]
pub(super) struct Way {
    /// A route row, then how far ahead one sees from there.
    pub rows: Vec<[f64; 6]>,
    /// Where to stand to see each step begin, in metres along the graph.
    pub jump: Vec<f64>,
    /// The nearest track where the way ends.
    pub axis: Option<Point>,
}

fn between<const N: usize>(rows: &[[f64; N]], along: f64) -> [f64; N] {
    let j = rows.partition_point(|r| r[4] <= along);
    if j == 0 {
        return rows[0];
    }
    let (a, Some(b)) = (rows[j - 1], rows.get(j)) else { return rows[rows.len() - 1] };
    let k = (along - a[4]) / (b[4] - a[4]).max(1e-9);
    std::array::from_fn(|i| mix(a[i], b[i], k))
}

impl Route {
    pub fn lifts(&self) -> Vec<Point> {
        self.steps
            .iter()
            .filter(|s| s.kind == "elevator")
            .filter_map(|s| self.points.get(s.from))
            .map(|p| [p[0], p[1]])
            .collect()
    }
    /// Where one is after so many metres. A way with no walked rows (a single lift) has only its graph.
    pub fn at(&self, way: Option<&Way>, along: f64) -> Option<Row> {
        match way.filter(|w| !w.rows.is_empty()) {
            Some(w) => Some(between(&w.rows, along)[..5].try_into().unwrap()),
            None => (!self.points.is_empty()).then(|| between(&self.points, along)),
        }
    }
    /// The line of one step. Stairs and lifts keep the exact line of their connector.
    pub fn piece(&self, way: Option<&Way>, s: &Step) -> Option<Vec<Row>> {
        let raw = self.points.get(s.from..=s.to)?;
        let (from, to) = (raw[0][4], raw[raw.len() - 1][4]);
        if !s.walk() || to - from < 0.5 || way.is_none_or(|w| w.rows.is_empty()) {
            return Some(raw.to_vec());
        }
        let mut out = vec![self.at(way, from)?];
        let inside = |r: &&[f64; 6]| r[4] > from + 1e-3 && r[4] < to - 1e-3;
        out.extend(way?.rows.iter().filter(inside).map(|r| -> Row { r[..5].try_into().unwrap() }));
        out.push(self.at(way, to)?);
        Some(out)
    }
}

#[derive(Default)]
struct Grid(HashMap<(i32, i32), Vec<Segment>>);
impl Grid {
    fn cells([l, b, r, t]: [f64; 4]) -> impl Iterator<Item = (i32, i32)> {
        let c = |v: f64| (v / 6.).floor() as i32;
        // A broken coordinate must not fill the memory.
        (c(l)..=c(r).min(c(l) + 2000)).flat_map(move |x| (c(b)..=c(t).min(c(b) + 2000)).map(move |y| (x, y)))
    }
    fn add(&mut self, ab: Segment) {
        for c in Self::cells(bounds(&ab)) {
            self.0.entry(c).or_default().push(ab)
        }
    }
    fn near(&self, line: &[Point], r: f64) -> impl Iterator<Item = Segment> + '_ {
        let [l, b, u, t] = bounds(line);
        Self::cells([l - r, b - r, u + r, t + r]).filter_map(|c| self.0.get(&c)).flatten().copied()
    }
    fn room(&self, p: Point) -> f64 {
        self.near(&[p], OPEN).fold(OPEN, |d, ab| d.min(distance(p, ab)))
    }
    fn crossed(&self, ab: Segment) -> bool {
        self.near(&ab, 0.).any(|cd| crossing(ab, cd))
    }
}

/// One floor, as far as somebody on foot is concerned.
pub(super) struct Ground {
    id: f64,
    floors: Vec<([f64; 4], Vec<Line>)>,
    closed: Vec<([f64; 4], Line)>,
    rooms: Vec<Line>,
    /// What one cannot see through, and that with railings and lift shafts.
    walls: Grid,
    solid: Grid,
    /// The edges of the open floor.
    edge: Grid,
}
fn within([l, b, r, t]: [f64; 4], [x, y]: Point) -> bool {
    x >= l && x <= r && y >= b && y <= t
}
impl Ground {
    pub fn new(world: &World, l: &Level, s: &Storey, lifts: &[Point]) -> Self {
        let mut g = Ground {
            id: l.id,
            floors: l
                .slabs
                .iter()
                .map(|s| s.rings.clone())
                .chain(l.fills.iter().map(|r| vec![r.clone()]))
                .filter_map(|r| Some((bounds(r.first()?), r)))
                .collect(),
            rooms: s.shops.iter().map(|r| world.solid.rooms[r.i].ring.clone()).collect(),
            closed: vec![],
            walls: Grid::default(),
            solid: Grid::default(),
            edge: Grid::default(),
        };
        let pillars = world.solid.av.iter().flat_map(|a| &a.pillars).filter(|p| p.level == l.id);
        g.closed.extend(g.rooms.iter().chain(pillars.map(|p| &p.ring)).map(|r| (bounds(r), r.clone())));
        for (ab, tag) in world.obstacles(l, s, lifts) {
            g.solid.add(ab);
            if tag != -2 {
                g.walls.add(ab)
            }
        }
        // A line with floor on both sides joins two slabs. One walks across it.
        let mut edge = Grid::default();
        let mut keep = |ab: Segment| {
            let mid = add(ab[0], sub(ab[1], ab[0]), 0.5);
            let n = left(unit(sub(ab[1], ab[0])));
            if !(g.on(add(mid, n, 0.3)) && g.on(add(mid, n, -0.3))) {
                edge.add(ab)
            }
        };
        l.shown().flat_map(|s| &s.rings).flat_map(|r| edges(r)).for_each(&mut keep);
        g.closed.iter().flat_map(|(_, r)| edges(r)).for_each(&mut keep);
        let walls = world.solid.walls.iter().filter(|w| w.level == l.id && w.kind != "edge").map(|w| &w.line);
        for line in walls.chain(&l.measured) {
            line.windows(2).map(|q| [q[0], q[1]]).for_each(&mut keep)
        }
        world.shafts(l.z, 1., lifts).flat_map(|r| edges(&r).collect::<Vec<_>>()).for_each(&mut keep);
        g.edge = edge;
        g
    }
    fn on(&self, p: Point) -> bool {
        self.floors.iter().any(|(b, r)| within(*b, p) && covers(r, p))
    }
    fn walkable(&self, p: Point) -> bool {
        (self.floors.is_empty() || self.on(p)) && !self.closed.iter().any(|(b, r)| within(*b, p) && inside(p, r))
    }
    /// Out of a closed room, then off the walls.
    fn clear(&self, mut p: Point) -> Point {
        if let Some(r) = self.rooms.iter().find(|r| inside(p, r)) {
            let foot = edges(r)
                .map(|ab| add(ab[0], sub(ab[1], ab[0]), along(p, ab)))
                .min_by(|a, b| len(sub(*a, p)).total_cmp(&len(sub(*b, p))));
            if let Some(q) = foot {
                p = add(q, unit(sub(q, p)), CLEAR)
            }
        }
        for _ in 0..2 {
            let Some((d, ab)) =
                self.solid.near(&[p], CLEAR).map(|ab| (distance(p, ab), ab)).min_by(|a, b| a.0.total_cmp(&b.0))
            else {
                break;
            };
            if d >= CLEAR {
                break;
            }
            let away = sub(p, add(ab[0], sub(ab[1], ab[0]), along(p, ab)));
            let n = if d < 1e-4 { left(unit(sub(ab[1], ab[0]))) } else { unit(away) };
            let q = add(p, n, CLEAR - d);
            if !self.walkable(q) {
                break;
            }
            p = q
        }
        p
    }
}
fn along(p: Point, [a, b]: Segment) -> f64 {
    let v = sub(b, a);
    (dot(sub(p, a), v) / dot(v, v).max(1e-12)).clamp(0., 1.)
}

struct Walk<'a> {
    grounds: &'a [Ground],
    rows: Vec<Row>,
    walk: Vec<bool>,
    ground: Vec<Option<usize>>,
}
impl Walk<'_> {
    fn same(&self, i: usize, j: usize) -> bool {
        self.walk[i] && self.walk[j] && self.ground[i] == self.ground[j]
    }
    /// The rows on the same floor that lie within so many metres.
    fn window(&self, i: usize, reach: f64) -> std::ops::RangeInclusive<usize> {
        let ok = |j: &usize| (self.rows[*j][4] - self.rows[i][4]).abs() <= reach + 1e-6 && self.same(i, *j);
        let a = (0..i).rev().take_while(ok).last().unwrap_or(i);
        a..=(i + 1..self.rows.len()).take_while(ok).last().unwrap_or(i)
    }
    fn on(&self, i: usize) -> Option<&Ground> {
        self.ground[i].map(|g| &self.grounds[g])
    }

    fn smooth(&mut self) {
        let n = self.rows.len();
        let raw: Vec<Point> = self.rows.iter().map(|r| [r[0], r[1]]).collect();
        let at = |i: usize| self.rows[i][4];
        let mut line = raw.clone();
        for i in (1..n - 1).filter(|&i| self.walk[i]) {
            // Even on both sides, so that the line leaves its ends and changes of floor where they are.
            let run = self.window(i, 2.5);
            let w = (at(i) - at(*run.start())).min(at(*run.end()) - at(i));
            let run = self.window(i, w);
            let count = run.clone().count() as f64;
            line[i] = run.fold([0.; 2], |s, j| add(s, raw[j], 1. / count));
        }
        // Doorways hold the line in their middle.
        let doors: Vec<f64> = (0..n - 1)
            .filter(|&i| self.same(i, i + 1))
            .filter(|&i| {
                let ab = [raw[i], raw[i + 1]];
                let u = unit(sub(ab[1], ab[0]));
                self.on(i).is_some_and(|g| {
                    g.edge.near(&ab, 0.).any(|cd| cross(u, unit(sub(cd[1], cd[0]))).abs() > 0.5 && crossing(ab, cd))
                })
            })
            .map(at)
            .collect();
        let shift: Vec<Option<(Point, f64)>> = (0..n)
            .map(|i| {
                let g = self.on(i).filter(|g| self.walk[i] && !g.floors.is_empty())?;
                if (self.rows[i][2] - g.id).abs() > 0.05 {
                    return None;
                }
                let v = sub(line[(i + 3).min(n - 1)], line[i.saturating_sub(3)]);
                if len(v) < 0.5 {
                    return None;
                }
                let side = left(unit(v));
                let p = line[i];
                let here = g.walkable(p);
                let mut best = if here { g.edge.room(p) } else { -1. };
                if best >= OPEN {
                    return Some((side, 0.));
                }
                let mut by = 0.;
                for o in (-16..=16).filter(|&o| o != 0).map(|o| o as f64 * 0.25) {
                    let q = add(p, side, o);
                    if !g.walkable(q) || here && g.edge.crossed([p, q]) {
                        continue;
                    }
                    let room = g.edge.room(q) - 0.04 * o.abs();
                    if room > best + 0.05 {
                        (best, by) = (room, o)
                    }
                }
                Some((side, by))
            })
            .collect();
        for i in 0..n {
            let Some((side, _)) = shift[i] else { continue };
            let run = self.window(i, f64::INFINITY);
            let mut near = (at(i) - at(*run.start())).min(at(*run.end()) - at(i));
            for d in &doors {
                near = near.min((at(i) - d).abs())
            }
            let around = |j: &usize| (at(i) - at(*j)).abs() <= 6.;
            let (sum, count) = (0..i)
                .rev()
                .take_while(around)
                .chain((i..n).take_while(around))
                .filter_map(|j| shift[j])
                .fold((0., 0.), |(s, c), (_, o)| (s + o, c + 1.));
            line[i] = add(line[i], side, sum / f64::max(count, 1.) * (near / 4.).clamp(0., 1.));
        }
        for i in (1..n - 1).filter(|&i| self.walk[i]) {
            if let Some(g) = self.on(i) {
                line[i] = g.clear(line[i])
            }
        }
        // Back to the graph where all this would lead through a wall that the graph goes round.
        for _ in 0..3 {
            let mut fixed = false;
            for i in (0..n - 1).filter(|&i| self.same(i, i + 1)) {
                let Some(g) = self.on(i) else { continue };
                let hit = |ab: Segment| g.solid.crossed(ab) || g.edge.crossed(ab);
                if !hit([line[i], line[i + 1]]) || hit([raw[i], raw[i + 1]]) {
                    continue;
                }
                for j in (i.saturating_sub(4)..=(i + 5).min(n - 1)).filter(|&j| self.walk[j]) {
                    line[j] = raw[j];
                    fixed = true
                }
            }
            if !fixed {
                break;
            }
        }
        for (r, p) in self.rows.iter_mut().zip(line) {
            [r[0], r[1]] = p
        }
    }

    /// Metres to the furthest point in view. Closer where a wall or another floor hides it.
    fn ahead(&self, i: usize) -> f64 {
        if !self.walk[i] {
            return 2.5;
        }
        let Some(g) = self.on(i) else { return 7. };
        let p = self.rows[i];
        [7., 5., 3.5, 2.2]
            .into_iter()
            .find(|m| {
                let q = between(&self.rows, p[4] + m);
                (q[3] - p[3]).abs() < 0.6 && !g.walls.crossed([[p[0], p[1]], [q[0], q[1]]])
            })
            .unwrap_or(1.4)
    }

    /// Stand up to 3.4 m into a walk that begins in a recess or behind a corner.
    fn jump(&self, route: &Route, i: usize, s: &Step) -> f64 {
        let at = |k: usize| route.points.get(k).map_or(0., |p| p[4]);
        let (from, to) = (at(s.from), at(s.to));
        let span = to - from;
        let level = route.points.get(s.from).map(|p| p[2]);
        let ground = self.grounds.iter().find(|g| level.is_some_and(|l| (g.id - l).abs() < 0.5));
        let (Some(g), true) = (ground, i > 0 && s.kind == "walk" && span >= 7.) else { return from };
        let hidden = |m: f64, margin: bool| {
            let p = between(&self.rows, m);
            let a = [p[0], p[1]];
            !g.walkable(a)
                || [8f64.min(span * 0.5), 12.5f64.min(span * 0.75)].into_iter().any(|d| {
                    let q = between(&self.rows, to.min(m + d));
                    let ab = [a, [q[0], q[1]]];
                    let corner = |c: Point| (0.04..0.88).contains(&along(c, ab)) && distance(c, ab) < 0.85;
                    (q[2] - g.id).abs() <= 0.5
                        && (g.walls.crossed(ab)
                            || margin && g.walls.near(&ab, 0.85).any(|cd| cd.into_iter().any(corner)))
                })
        };
        if !hidden(from, true) {
            return from;
        }
        let most = 3.4f64.min(span * 0.25);
        let tries = (1..=9).map(|k| from + (k as f64 * 0.4).min(most));
        tries.clone().find(|&m| !hidden(m, true)).or_else(|| tries.clone().find(|&m| !hidden(m, false))).unwrap_or(from)
    }
}

impl Way {
    pub fn new(route: &Route, grounds: &[Ground]) -> Self {
        let mut w = Walk { grounds, rows: vec![], walk: vec![], ground: vec![] };
        for s in &route.steps {
            for ab in route.points.get(s.from..=s.to).unwrap_or_default().windows(2) {
                let (a, b) = (ab[0], ab[1]);
                let d = b[4] - a[4];
                if d < 1e-3 {
                    continue;
                }
                let n = (d / 0.5).ceil().min(1e4) as usize;
                let joined = w.rows.last().is_some_and(|r| (r[4] - a[4]).abs() < 1e-6 && r[2] == a[2]);
                for j in usize::from(joined)..=n {
                    let r: Row = std::array::from_fn(|i| mix(a[i], b[i], j as f64 / n as f64));
                    w.rows.push(r);
                    w.walk.push(s.walk());
                    w.ground.push(
                        (0..grounds.len())
                            .min_by(|&i, &j| (grounds[i].id - r[2]).abs().total_cmp(&(grounds[j].id - r[2]).abs())),
                    )
                }
            }
        }
        if !route.laid && w.rows.len() > 2 {
            w.smooth()
        }
        let jump = route.steps.iter().enumerate().map(|(i, s)| w.jump(route, i, s)).collect();
        let rows = (0..w.rows.len())
            .map(|i| {
                let [x, y, level, z, along] = w.rows[i];
                [x, y, level, z, along, w.ahead(i)]
            })
            .collect();
        Way { rows, jump, axis: None }
    }
}
