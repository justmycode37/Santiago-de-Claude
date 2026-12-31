//! How high the rails lie at a place in a tunnel, by the ways before all of its mouths: for a world in 3D that knows only
//! the land round the eye, and a vehicle that is far from either end. OpenStreetMap cuts a tunnel into several lines;
//! those that meet are one here. Where tunnels branch inside a mountain, the branch is as high as the mouths round it
//! make it, the nearer ones more.
use crate::{depth, Point, Track, METRES};
use std::collections::HashMap;
use std::sync::{LazyLock, Mutex};

/// Metres: ends this near are one; a train is drawn at most this far off its line; the squares pieces are looked up in.
const JOINT: f64 = 3.;
const SNAP: f64 = 4.;
const CELL: f64 = 64.;
/// Metres outside of a mouth where the height of the way is taken. The land at the mouth itself is often the top of the
/// rock.
const OUTSIDE: f64 = 10.;
/// The measure is right here; Switzerland's north and south are 2 % off.
const MIDDLE: f64 = 46.8;

type Flat = [f64; 2];
fn sub(a: Flat, b: Flat) -> Flat {
    [a[0] - b[0], a[1] - b[1]]
}
fn long(a: Flat) -> f64 {
    a[0].hypot(a[1])
}
/// Metres on Mercator's map, which keeps angles.
fn flat([lon, lat]: Point) -> Flat {
    let k = METRES * MIDDLE.to_radians().cos();
    [lon * k, lat.to_radians().tan().asinh().to_degrees() * k]
}
fn place([x, y]: Flat) -> Point {
    let k = METRES * MIDDLE.to_radians().cos();
    [x / k, (y / k).to_radians().sinh().atan().to_degrees()]
}
fn square(p: Flat, size: f64) -> (i32, i32) {
    ((p[0] / size).floor() as i32, (p[1] / size).floor() as i32)
}
/// How far a place is from a straight piece, and how far along that.
fn away(p: Flat, a: Flat, b: Flat) -> (f64, f64) {
    let (d, q) = (sub(b, a), sub(p, a));
    let t = ((q[0] * d[0] + q[1] * d[1]) / (d[0] * d[0] + d[1] * d[1]).max(1e-12)).clamp(0., 1.);
    (long(sub([d[0] * t, d[1] * t], q)), t)
}

/// A place a little outside of a mouth, and the way out there, east and north.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Portal {
    pub at: Point,
    pub toward: [f64; 2],
}
/// From one node to another, a node being a mouth or a place where three or more ways meet.
struct Way {
    ends: [usize; 2],
    length: f64,
}
struct Piece {
    a: Flat,
    b: Flat,
    way: usize,
    start: f64,
}
struct Whole {
    portals: Vec<usize>,
    forks: Vec<usize>,
    ways: Vec<usize>,
    /// The mouths' heights that were given last, and all its nodes' by them.
    known: Mutex<(Vec<f64>, HashMap<usize, f64>)>,
}
pub struct Net {
    outside: HashMap<usize, Portal>,
    ways: Vec<Way>,
    pieces: Vec<Piece>,
    cells: HashMap<(i32, i32), Vec<u32>>,
    wholes: Vec<Whole>,
    whole_of: Vec<usize>,
    /// By node: metres to the nearest mouth.
    behind: Vec<f64>,
}
static ALL: LazyLock<[Net; 2]> = LazyLock::new(|| crate::file().map(|lines| Net::new(&lines)));

struct Part {
    ends: [usize; 2],
    points: Vec<Flat>,
}
impl Part {
    fn from(&self, end: usize) -> Vec<Flat> {
        let points = self.points.iter().copied();
        if self.ends[0] == end {
            points.collect()
        } else {
            points.rev().collect()
        }
    }
}
/// Ends that are one place get one number; so does a corner of another line an end lies on: the line is cut there.
fn parts(lines: &[Vec<Point>]) -> (Vec<Flat>, Vec<Part>) {
    let lines: Vec<Vec<Flat>> =
        lines.iter().filter(|l| l.len() > 1).map(|l| l.iter().map(|p| flat(*p)).collect()).collect();
    let mut places: Vec<Flat> = vec![];
    let mut near: HashMap<(i32, i32), Vec<usize>> = HashMap::new();
    let find = |places: &[Flat], near: &HashMap<(i32, i32), Vec<usize>>, p: Flat| {
        let k = square(p, JOINT);
        let round = (k.0 - 1..=k.0 + 1).flat_map(|x| (k.1 - 1..=k.1 + 1).map(move |y| (x, y)));
        let far = |i: usize| long(sub(places[i], p));
        let all = round.filter_map(|k| near.get(&k)).flatten().copied().filter(|&i| far(i) <= JOINT);
        all.min_by(|&a, &b| far(a).total_cmp(&far(b)))
    };
    for e in lines.iter().flat_map(|l| [l[0], l[l.len() - 1]]) {
        if find(&places, &near, e).is_none() {
            near.entry(square(e, JOINT)).or_default().push(places.len());
            places.push(e);
        }
    }
    let mut out = vec![];
    for l in &lines {
        let Some(mut from) = find(&places, &near, l[0]) else { continue };
        let mut points = vec![l[0]];
        for (i, &p) in l.iter().enumerate().skip(1) {
            points.push(p);
            let Some(to) = find(&places, &near, p).filter(|&to| to != from || i == l.len() - 1) else { continue };
            let done = std::mem::replace(&mut points, vec![p]);
            if to != from {
                out.push(Part { ends: [from, to], points: done });
            }
            from = to;
        }
    }
    (places, out)
}

impl Net {
    pub fn all(track: Track) -> &'static Self {
        &ALL[usize::from(track == Track::Tram)]
    }
    pub fn new(lines: &[Vec<Point>]) -> Self {
        let (places, parts) = parts(lines);
        let mut at = vec![vec![]; places.len()];
        for (i, p) in parts.iter().enumerate() {
            p.ends.iter().for_each(|&e| at[e].push(i));
        }
        let mut net = Self {
            outside: HashMap::new(),
            ways: vec![],
            pieces: vec![],
            cells: HashMap::new(),
            wholes: vec![],
            whole_of: vec![],
            behind: vec![],
        };
        // Where just two parts meet the tunnel goes on: one way from fork or mouth to the next.
        let mut used = vec![false; parts.len()];
        let mut number: HashMap<usize, usize> = HashMap::new();
        for p in (0..places.len()).filter(|&p| at[p].len() != 2) {
            for &i in &at[p] {
                if !used[i] {
                    net.follow(&parts, &at, &mut used, &mut number, p, i);
                }
            }
        }
        for p in (0..places.len()).filter(|&p| at[p].len() == 1) {
            let points = parts[at[p][0]].from(p);
            // (the last metres of a line may point anywhere)
            let inside =
                points.iter().find(|q| long(sub(**q, points[0])) >= OUTSIDE).unwrap_or(&points[points.len() - 1]);
            let (out, node) = (sub(points[0], *inside), number.get(&p));
            if let Some(&n) = node.filter(|_| long(out) > 0.) {
                let toward = out.map(|v| v / long(out));
                let at = place([0, 1].map(|i| points[0][i] + toward[i] * OUTSIDE));
                net.outside.insert(n, Portal { at, toward });
            }
        }
        // (what goes round in a circle has no mouth: it is left without heights)
        for (i, part) in parts.iter().enumerate() {
            if !used[i] {
                net.follow(&parts, &at, &mut used, &mut number, part.ends[0], i);
            }
        }
        net.join(number.len());
        net
    }
    fn follow(
        &mut self,
        parts: &[Part],
        at: &[Vec<usize>],
        used: &mut [bool],
        number: &mut HashMap<usize, usize>,
        start: usize,
        first: usize,
    ) {
        let (mut here, mut part, mut along, way) = (start, first, 0., self.ways.len());
        loop {
            used[part] = true;
            let p = &parts[part];
            for pair in p.from(here).windows(2).filter(|p| p[0] != p[1]) {
                let (a, b) = (pair[0], pair[1]);
                let i = self.pieces.len() as u32;
                self.pieces.push(Piece { a, b, way, start: along });
                along += long(sub(b, a));
                let low = square([a[0].min(b[0]) - SNAP, a[1].min(b[1]) - SNAP], CELL);
                let high = square([a[0].max(b[0]) + SNAP, a[1].max(b[1]) + SNAP], CELL);
                // (only the squares the piece itself comes near: a long one crosses few of its box)
                for (x, y) in (low.0..=high.0).flat_map(|x| (low.1..=high.1).map(move |y| (x, y))) {
                    let middle = [x, y].map(|v| (f64::from(v) + 0.5) * CELL);
                    if away(middle, a, b).0 <= CELL * 0.71 + SNAP {
                        self.cells.entry((x, y)).or_default().push(i);
                    }
                }
            }
            here = p.ends[usize::from(p.ends[0] == here)];
            let next = at[here].iter().find(|&&i| !used[i]).filter(|_| at[here].len() == 2 && here != start);
            let Some(&next) = next else { break };
            part = next;
        }
        let ends = [start, here].map(|p| {
            let next = number.len();
            *number.entry(p).or_insert(next)
        });
        self.ways.push(Way { ends, length: along.max(0.01) });
    }
    /// What hangs together, and how far each node is from the nearest mouth.
    fn join(&mut self, nodes: usize) {
        let mut touching = vec![vec![]; nodes];
        for (i, w) in self.ways.iter().enumerate() {
            w.ends.iter().for_each(|&e| touching[e].push(i));
        }
        self.whole_of = vec![usize::MAX; nodes];
        self.behind = vec![f64::INFINITY; nodes];
        for n in 0..nodes {
            if self.whole_of[n] != usize::MAX {
                continue;
            }
            let mut whole = Whole { portals: vec![], forks: vec![], ways: vec![], known: Mutex::default() };
            let mut open = vec![n];
            self.whole_of[n] = self.wholes.len();
            while let Some(k) = open.pop() {
                if touching[k].len() == 1 {
                    whole.portals.push(k);
                    self.behind[k] = 0.;
                } else {
                    whole.forks.push(k);
                }
                for &w in &touching[k] {
                    let ends = self.ways[w].ends;
                    if ends[0] == k {
                        whole.ways.push(w);
                    }
                    for o in ends {
                        if self.whole_of[o] == usize::MAX {
                            self.whole_of[o] = self.wholes.len();
                            open.push(o);
                        }
                    }
                }
            }
            // (each round reaches at least one node further)
            for _ in 0..whole.forks.len() {
                for w in whole.ways.iter().map(|&w| &self.ways[w]) {
                    let [a, b] = w.ends;
                    self.behind[a] = self.behind[a].min(self.behind[b] + w.length);
                    self.behind[b] = self.behind[b].min(self.behind[a] + w.length);
                }
            }
            self.wholes.push(whole);
        }
    }
    /// The way a place is on, and how far along it (0…1).
    fn find(&self, at: Point) -> Option<(&Way, f64)> {
        let p = flat(at);
        let mut best: Option<(&Piece, f64, f64)> = None;
        for &i in self.cells.get(&square(p, CELL))? {
            let q = &self.pieces[i as usize];
            let (d, t) = away(p, q.a, q.b);
            if d <= best.map_or(SNAP, |b| b.2) {
                best = Some((q, t, d));
            }
        }
        let (q, t, _) = best?;
        let way = &self.ways[q.way];
        Some((way, ((q.start + long(sub(q.b, q.a)) * t) / way.length).min(1.)))
    }
    /// A number for the tunnel a place is in, and where the height of the way before each of its mouths is to be taken.
    /// None: in no tunnel, or in one without a mouth.
    pub fn portals(&self, at: Point) -> Option<(usize, Vec<Portal>)> {
        let k = self.whole_of[self.find(at)?.0.ends[0]];
        let portals: Option<Vec<_>> = self.wholes[k].portals.iter().map(|n| self.outside.get(n).copied()).collect();
        portals.filter(|p| !p.is_empty()).map(|p| (k, p))
    }
    /// How high the rails lie there. `heights`: of the way before each of the mouths, in the order of `portals`.
    /// `ground`: over the place, if that is known. `open`: metres behind a mouth that are drawn open.
    pub fn height(&self, at: Point, heights: &[f64], ground: Option<f64>, open: f64) -> Option<f64> {
        let (way, share) = self.find(at)?;
        let whole = &self.wholes[self.whole_of[way.ends[0]]];
        if heights.is_empty() || heights.len() != whole.portals.len() {
            return None;
        }
        let mut known = whole.known.lock().unwrap_or_else(|e| e.into_inner());
        if known.0 != heights {
            *known = (heights.to_vec(), self.solve(whole, heights));
        }
        let (a, b) = (*known.1.get(&way.ends[0])?, *known.1.get(&way.ends[1])?);
        let behind = [0, 1].map(|k| self.behind[way.ends[k]] + way.length * (share - k as f64).abs());
        Some(depth::inside(a + (b - a) * share, (behind[0].min(behind[1]) - open).max(0.), ground))
    }
    /// The heights of the forks: each is the mean of what the ways from it lead to, the shorter the way the more it counts.
    fn solve(&self, whole: &Whole, heights: &[f64]) -> HashMap<usize, f64> {
        let mut out: HashMap<usize, f64> = whole.portals.iter().copied().zip(heights.iter().copied()).collect();
        let n = whole.forks.len();
        let index: HashMap<usize, usize> = whole.forks.iter().enumerate().map(|(i, &k)| (k, i)).collect();
        let mut m = vec![vec![0.; n + 1]; n];
        for w in whole.ways.iter().map(|&w| &self.ways[w]).filter(|w| w.ends[0] != w.ends[1]) {
            let pull = 1. / w.length;
            for [a, b] in [w.ends, [w.ends[1], w.ends[0]]] {
                let Some(&row) = index.get(&a) else { continue };
                m[row][row] += pull;
                match index.get(&b) {
                    Some(&column) => m[row][column] -= pull,
                    None => m[row][n] += pull * out[&b],
                }
            }
        }
        // (each row's own number is the largest in it: nothing has to be swapped)
        for i in 0..n {
            let (done, rest) = m.split_at_mut(i + 1);
            let own = &done[i];
            for row in rest.iter_mut().filter(|r| own[i] > 1e-12 && r[i] != 0.) {
                let k = row[i] / own[i];
                row.iter_mut().zip(own).skip(i).for_each(|(v, o)| *v -= k * o);
            }
        }
        for i in (0..n).rev().filter(|&i| m[i][i] > 1e-12).collect::<Vec<_>>() {
            let others: f64 = (i + 1..n).map(|c| m[i][c] * out.get(&whole.forks[c]).copied().unwrap_or(0.)).sum();
            out.insert(whole.forks[i], (m[i][n] - others) / m[i][i]);
        }
        out
    }
}
