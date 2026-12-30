//! What one can walk on at each level: the floors as they are drawn (with the
//! openings of stairs cut out), and what stands on them. Only a caller that
//! draws a walk in the station gives them; without them a way keeps its line.
use super::*;

/// Metres of a cell. A door of 0.9 m stays open, Zürich HB's longest walk
/// needs some 300,000 of them.
pub(super) const CELL: f64 = 0.4;
/// No list says where doors are: a wall is open where the graph, which knows
/// who can pass, goes through it, and this far (m) to both sides. Nowhere else.
const DOOR: f64 = 0.8;
/// What is smaller (m2) is a pillar or a stand: nobody goes through it.
const PILLAR: f64 = 6.;

type Flat = [f64; 2];

#[derive(Default)]
struct Level {
    id: f64,
    slabs: Vec<Vec<Vec<Flat>>>,
    /// Closed off: shops, pillars.
    blocks: Vec<Vec<Flat>>,
    /// Walls, railings.
    lines: Vec<Vec<Flat>>,
    /// Rails in a square: crossed only where the way in the graph does.
    tracks: Vec<Vec<Flat>>,
    /// Stairs, escalators and ramps where they take the floor away or stand on
    /// it: axis and half their width.
    flights: Vec<([Flat; 2], f64)>,
}
#[derive(Default)]
pub(super) struct Floors(Vec<Level>);

// Read the companion model directly. A broken ring or wall must not open
// a shortcut through an obstacle. The graph can still be used on its own.
#[derive(Deserialize)]
struct Solid {
    slabs: Vec<Slab>,
    #[serde(default)]
    rooms: Vec<Block>,
    #[serde(default)]
    walls: Vec<Wall>,
    #[serde(default)]
    tracks: Vec<Track>,
    #[serde(default)]
    levels: Vec<Height>,
    av: Option<Survey>,
}
#[derive(Deserialize)]
struct Slab {
    level: f64,
    rings: Vec<Vec<Flat>>,
}
#[derive(Deserialize)]
struct Block {
    level: f64,
    ring: Vec<Flat>,
}
#[derive(Deserialize)]
struct Wall {
    level: f64,
    line: Vec<Flat>,
    kind: Option<String>,
}
#[derive(Deserialize)]
struct Track {
    z: f64,
    line: Vec<Flat>,
}
#[derive(Deserialize)]
struct Height {
    id: f64,
    z: f64,
}
#[derive(Default, Deserialize)]
struct Survey {
    #[serde(default)]
    pillars: Vec<Block>,
    #[serde(default)]
    walls: Vec<Wall>,
}

fn bounds(ring: &[Flat]) -> [f64; 4] {
    ring.iter().fold([f64::INFINITY, f64::INFINITY, f64::NEG_INFINITY, f64::NEG_INFINITY], |b, p| {
        [b[0].min(p[0]), b[1].min(p[1]), b[2].max(p[0]), b[3].max(p[1])]
    })
}

impl Floors {
    pub fn read(model: &Value, z: impl Fn(f64) -> f64) -> Option<Self> {
        let solid = Solid::deserialize(model.get("solid")?).ok()?;
        let mut out: Vec<Level> = vec![];
        for Slab { level: id, rings } in solid.slabs {
            if rings.is_empty() || rings.iter().any(|r| r.len() < 3) {
                return None;
            }
            let i = out.iter().position(|l| l.id == id).unwrap_or_else(|| {
                out.push(Level { id, ..Default::default() });
                out.len() - 1
            });
            out[i].slabs.push(rings);
        }
        let survey = solid.av.unwrap_or_default();
        for b in solid.rooms.into_iter().chain(survey.pillars) {
            if b.ring.len() < 3 {
                return None;
            }
            if let Some(l) = out.iter_mut().find(|l| l.id == b.level) {
                l.blocks.push(b.ring);
            }
        }
        let walls = solid.walls.into_iter().filter(|w| matches!(w.kind.as_deref(), Some("wall" | "rail")));
        for w in walls.chain(survey.walls) {
            if w.line.len() < 2 {
                return None;
            }
            if let Some(l) = out.iter_mut().find(|l| l.id == w.level) {
                l.lines.push(w.line);
            }
        }
        for t in solid.tracks {
            if t.line.len() < 2 {
                return None;
            }
            let Some(near) = solid.levels.iter().find(|l| (l.z - t.z).abs() < 0.3) else { continue };
            if let Some(l) = out.iter_mut().find(|l| l.id == near.id) {
                l.tracks.push(t.line);
            }
        }
        for l in &mut out {
            let height = z(l.id);
            for c in list(&model["connectors"]).iter().filter(|c| c["kind"] != "elevator") {
                let half = c["width"].as_f64().filter(|w| *w > 0.).unwrap_or(1.5).max(1.) / 2.;
                let line: Vec<_> = list(&c["line"]).iter().filter_map(point).collect();
                for w in line.windows(2) {
                    // Whoever stands beside a flight has it in the way up to over their head.
                    let (a, b) = (z(w[0][2]) - height, z(w[1][2]) - height);
                    if a.min(b) > 2.2 || a.max(b) < -4. || (a - b).abs() < 0.05 {
                        continue;
                    }
                    let at = |h: f64| ((h - a) / (b - a)).clamp(0., 1.);
                    let (t, u) = if a < b { (at(-4.), at(2.2)) } else { (at(2.2), at(-4.)) };
                    let (p, q) = (along(w[0], w[1], t), along(w[0], w[1], u));
                    l.flights.push(([[p[0], p[1]], [q[0], q[1]]], half));
                }
            }
        }
        Some(Self(out))
    }
    pub fn is_empty(&self) -> bool {
        self.0.is_empty()
    }
    pub fn window(&self, level: f64, way: &[Point], margin: f64) -> Option<Window> {
        let l = self.0.iter().find(|l| (l.id - level).abs() < 1e-6)?;
        let way: Vec<Flat> = way.iter().map(|p| [p[0], p[1]]).collect();
        let b = bounds(&way);
        let (x, y) = (b[0] - margin, b[1] - margin);
        let w = (((b[2] + margin - x) / CELL) as usize).checked_add(1)?;
        let h = (((b[3] + margin - y) / CELL) as usize).checked_add(1)?;
        if w.checked_mul(h)? > 4_000_000 {
            return None;
        }
        let mut g = Window {
            x,
            y,
            w,
            h,
            open: vec![false; w * h],
            wall: vec![false; w * h],
            room: vec![],
            way: vec![f64::INFINITY; w * h],
        };
        for s in &l.slabs {
            g.fill(s, true);
        }
        let mut walls: Vec<[Flat; 2]> = l.lines.iter().flat_map(|l| l.windows(2).map(|s| [s[0], s[1]])).collect();
        let mut solid = vec![];
        for b in l.blocks.iter().filter(|b| b.len() > 2) {
            // A shop with two doors: the way goes through it, by its doors.
            let is_crossed = way.windows(2).any(|w| crosses_ring(w[0], w[1], b));
            let has_end = inside(way[0], b) || inside(way[way.len() - 1], b);
            if is_crossed && (has_end || area(b) > PILLAR) {
                walls.extend((0..b.len()).map(|i| [b[i], b[(i + 1) % b.len()]]));
            } else {
                g.fill(std::slice::from_ref(b), false);
                if is_crossed {
                    solid.push(b);
                }
            }
        }
        for (axis, half) in &l.flights {
            g.capsule(axis[0], axis[1], half + CELL / 2., |g, i| g.open[i] = false);
        }
        for s in &walls {
            g.capsule(s[0], s[1], CELL * 0.5, |g, i| (g.open[i], g.wall[i]) = (false, true));
        }
        for b in solid {
            g.within(std::slice::from_ref(b), |g, i| g.wall[i] = true);
        }
        // (where the way begins and ends somebody stands, whatever is drawn there)
        let mut doors = vec![way[0], way[way.len() - 1]];
        for s in &walls {
            doors.extend(way.windows(2).filter_map(|w| meets(w[0], w[1], s[0], s[1])));
        }
        for d in doors {
            g.disc(d, DOOR, |g, i| g.wall[i] = false);
        }
        // The rails first: how far the way in the graph is from each place.
        g.measure_way(&way, margin);
        for line in &l.tracks {
            for s in line.windows(2) {
                g.capsule(s[0], s[1], 1.2, |g, i| {
                    if g.way[i] > 2.5 {
                        g.open[i] = false;
                    }
                });
            }
        }
        for i in 0..w * h {
            if g.way[i] > margin {
                g.open[i] = false;
            }
        }
        g.measure_room();
        // A line within the outermost cells could still be a hand's breadth outside.
        let near = |i: usize| g.room[i] > CELL;
        let inner: Vec<_> = (0..w * h).map(near).collect();
        g.open = inner;
        Some(g)
    }
}

fn inside(p: Flat, ring: &[Flat]) -> bool {
    let mut yes = false;
    let Some(mut prev) = ring.last() else { return false };
    for q in ring {
        if (q[1] > p[1]) != (prev[1] > p[1]) && p[0] < (prev[0] - q[0]) * (p[1] - q[1]) / (prev[1] - q[1]) + q[0] {
            yes = !yes;
        }
        prev = q;
    }
    yes
}
fn crosses_ring(a: Flat, b: Flat, ring: &[Flat]) -> bool {
    let side = |p: Flat, q: Flat, r: Flat| (q[0] - p[0]) * (r[1] - p[1]) - (q[1] - p[1]) * (r[0] - p[0]) > 0.;
    inside(a, ring)
        || (0..ring.len()).any(|i| {
            let (c, d) = (ring[i], ring[(i + 1) % ring.len()]);
            side(c, d, a) != side(c, d, b) && side(a, b, c) != side(a, b, d)
        })
}

fn area(ring: &[Flat]) -> f64 {
    let twice = |i: usize| {
        let (p, q) = (ring[i], ring[(i + 1) % ring.len()]);
        p[0] * q[1] - q[0] * p[1]
    };
    ((0..ring.len()).map(twice).sum::<f64>() / 2.).abs()
}
/// Where the way from `a` to `b` goes through the wall from `c` to `d`, or
/// touches it: a door is often a point of both, to a few centimetres.
pub(super) fn meets(a: Flat, b: Flat, c: Flat, d: Flat) -> Option<Flat> {
    let cross = |p: Flat, q: Flat, r: Flat| (q[0] - p[0]) * (r[1] - p[1]) - (q[1] - p[1]) * (r[0] - p[0]);
    let (s, t) = (cross(c, d, a), cross(c, d, b));
    if (s > 0.) != (t > 0.) && (cross(a, b, c) > 0.) != (cross(a, b, d) > 0.) {
        let k = s / (s - t);
        return Some([a[0] + k * (b[0] - a[0]), a[1] + k * (b[1] - a[1])]);
    }
    let near = |p: Flat, a: Flat, b: Flat| {
        let [p, a, b] = [p, a, b].map(|v| [v[0], v[1], 0.]);
        distance(p, along(a, b, project(a, b, p))) < 0.05
    };
    [(a, c, d), (b, c, d), (c, a, b), (d, a, b)].into_iter().find(|&(p, a, b)| near(p, a, b)).map(|(p, ..)| p)
}

/// The part of a level round a way, as cells.
pub(super) struct Window {
    x: f64,
    y: f64,
    pub w: usize,
    pub h: usize,
    /// Somebody can walk here.
    pub open: Vec<bool>,
    /// A wall or a railing is there, and no door.
    pub wall: Vec<bool>,
    /// Metres to the next edge, wall or opening; 0 where nobody can stand.
    pub room: Vec<f64>,
    /// Metres to the way in the graph.
    pub way: Vec<f64>,
}
impl Window {
    pub fn cell(&self, p: Flat) -> Option<usize> {
        let (i, j) = (((p[0] - self.x) / CELL).floor(), ((p[1] - self.y) / CELL).floor());
        (i >= 0. && j >= 0. && (i as usize) < self.w && (j as usize) < self.h).then(|| j as usize * self.w + i as usize)
    }
    pub fn centre(&self, i: usize) -> Flat {
        [self.x + ((i % self.w) as f64 + 0.5) * CELL, self.y + ((i / self.w) as f64 + 0.5) * CELL]
    }
    /// Between the cells' middles, so that a line slides along an edge smoothly.
    pub fn room(&self, p: Flat) -> f64 {
        let (u, v) = ((p[0] - self.x) / CELL - 0.5, (p[1] - self.y) / CELL - 0.5);
        if u < 0. || v < 0. || u >= (self.w - 1) as f64 || v >= (self.h - 1) as f64 {
            return 0.;
        }
        let (i, j) = (u as usize, v as usize);
        let (s, t) = (u - i as f64, v - j as f64);
        let at = |i: usize, j: usize| self.room[j * self.w + i];
        (at(i, j) * (1. - s) + at(i + 1, j) * s) * (1. - t) + (at(i, j + 1) * (1. - s) + at(i + 1, j + 1) * s) * t
    }
    fn columns(&self, a: f64, b: f64) -> std::ops::Range<usize> {
        let at = |x: f64| ((x - self.x) / CELL).clamp(0., self.w as f64);
        at(a) as usize..at(b).ceil() as usize
    }
    fn rows(&self, a: f64, b: f64) -> std::ops::Range<usize> {
        let at = |y: f64| ((y - self.y) / CELL).clamp(0., self.h as f64);
        at(a) as usize..at(b).ceil() as usize
    }
    /// All cells whose middle lies in the rings (the first without the others).
    fn fill(&mut self, rings: &[Vec<Flat>], open: bool) {
        self.within(rings, |g, i| g.open[i] = open);
    }
    fn within(&mut self, rings: &[Vec<Flat>], mut visit: impl FnMut(&mut Self, usize)) {
        let b = bounds(&rings[0]);
        for j in self.rows(b[1], b[3]) {
            let y = self.y + (j as f64 + 0.5) * CELL;
            let mut cuts = vec![];
            for ring in rings {
                for i in 0..ring.len() {
                    let (p, q) = (ring[i], ring[(i + 1) % ring.len()]);
                    if (p[1] > y) != (q[1] > y) {
                        cuts.push(p[0] + (y - p[1]) * (q[0] - p[0]) / (q[1] - p[1]));
                    }
                }
            }
            cuts.sort_by(f64::total_cmp);
            for c in cuts.windows(2).step_by(2) {
                for i in self.columns(c[0] - CELL / 2., c[1] + CELL / 2.) {
                    let x = self.x + (i as f64 + 0.5) * CELL;
                    if x >= c[0] && x < c[1] {
                        visit(self, j * self.w + i);
                    }
                }
            }
        }
    }
    fn disc(&mut self, c: Flat, r: f64, mut visit: impl FnMut(&mut Self, usize)) {
        for j in self.rows(c[1] - r, c[1] + r) {
            for i in self.columns(c[0] - r, c[0] + r) {
                let id = j * self.w + i;
                let p = self.centre(id);
                if (p[0] - c[0]).hypot(p[1] - c[1]) <= r {
                    visit(self, id);
                }
            }
        }
    }
    /// The cells whose middle is this near to a line, ends cut off square.
    fn capsule(&mut self, a: Flat, b: Flat, r: f64, mut visit: impl FnMut(&mut Self, usize)) {
        let (dx, dy) = (b[0] - a[0], b[1] - a[1]);
        let l = dx.hypot(dy);
        if l < 1e-6 {
            return;
        }
        let bx = [a[0].min(b[0]) - r, a[1].min(b[1]) - r, a[0].max(b[0]) + r, a[1].max(b[1]) + r];
        for j in self.rows(bx[1], bx[3]) {
            for i in self.columns(bx[0], bx[2]) {
                let id = j * self.w + i;
                let p = self.centre(id);
                let (t, s) = (
                    ((p[0] - a[0]) * dx + (p[1] - a[1]) * dy) / l,
                    ((p[0] - a[0]) * dy - (p[1] - a[1]) * dx).abs() / l,
                );
                if s <= r && t >= -CELL / 2. && t <= l + CELL / 2. {
                    visit(self, id);
                }
            }
        }
    }
    fn measure_way(&mut self, way: &[Flat], margin: f64) {
        for s in way.windows(2) {
            let (a, b) = ([s[0][0], s[0][1], 0.], [s[1][0], s[1][1], 0.]);
            for j in self.rows(a[1].min(b[1]) - margin, a[1].max(b[1]) + margin) {
                for i in self.columns(a[0].min(b[0]) - margin, a[0].max(b[0]) + margin) {
                    let id = j * self.w + i;
                    let c = self.centre(id);
                    let p = [c[0], c[1], 0.];
                    self.way[id] = self.way[id].min(distance(p, along(a, b, project(a, b, p))));
                }
            }
        }
    }
    /// The exact distance to the next closed cell (Felzenszwalb, Huttenlocher).
    fn measure_room(&mut self) {
        let (w, h) = (self.w, self.h);
        let far = 1e6;
        let mut d: Vec<f64> = self.open.iter().map(|&o| if o { far } else { 0. }).collect();
        let mut line = vec![0.; w.max(h)];
        for i in 0..w {
            for j in 0..h {
                line[j] = d[j * w + i];
            }
            for (j, v) in lower(&line[..h]).into_iter().enumerate() {
                d[j * w + i] = v;
            }
        }
        for row in d.chunks_exact_mut(w) {
            let new = lower(row);
            row.copy_from_slice(&new);
        }
        self.room = d.into_iter().map(|v| (v.sqrt() * CELL - CELL / 2.).max(0.)).collect();
    }
}
fn lower(f: &[f64]) -> Vec<f64> {
    let n = f.len();
    let (mut v, mut z, mut k) = (vec![0usize; n], vec![f64::NEG_INFINITY; n + 1], 0);
    z[1] = f64::INFINITY;
    for q in 1..n {
        loop {
            let p = v[k];
            let s = ((f[q] + (q * q) as f64) - (f[p] + (p * p) as f64)) / (2. * (q - p) as f64);
            if s <= z[k] && k > 0 {
                k -= 1;
                continue;
            }
            k += 1;
            v[k] = q;
            z[k] = s;
            z[k + 1] = f64::INFINITY;
            break;
        }
    }
    let mut k = 0;
    (0..n)
        .map(|q| {
            while z[k + 1] < q as f64 {
                k += 1;
            }
            let d = q as f64 - v[k] as f64;
            d * d + f[v[k]]
        })
        .collect()
}

#[test]
fn barriers_and_tracks_come_from_the_solid_model() {
    let ring = [[0, 0], [10, 0], [10, 10], [0, 10]];
    let line = [[0, 0], [1, 0]];
    let m = json!({"solid": {
        "slabs":[{"level":2,"rings":[ring]}],
        "rooms":[{"level":2,"ring":ring}],
        "walls":[{"kind":"rail","level":2,"line":line},{"kind":"edge","level":2,"line":line},
                 {"kind":"wall","level":2,"line":line}],
        "av":{"walls":[{"level":2,"line":line}],"pillars":[{"level":2,"ring":ring}]},
        "levels":[{"id":2,"z":4}],
        "tracks":[{"z":4.29,"line":line},{"z":4.31,"line":line}]
    }});
    let floors = Floors::read(&m, |_| 4.).unwrap();
    let l = &floors.0[0];
    assert_eq!(l.blocks.len(), 2);
    assert_eq!(l.lines.len(), 3);
    assert_eq!(l.tracks.len(), 1);
}
