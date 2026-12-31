//! A grid over a station that says of each place how far inside an outline it lies, metres (below 0: outside).
//! What a map leaves out while a level is looked at is where it is above 0. As a picture (`bytes`) it is what the
//! shaders ask: read between its points it has edges far finer than its cells.
use super::*;
use std::collections::HashMap;

pub(super) struct Way {
    pub line: Line,
    pub half: f64,
}
#[derive(Clone, Copy, Debug, Serialize, Deserialize)]
pub struct Grid {
    /// The middle of the first cell; metres from one to the next.
    pub low: [f64; 2],
    pub cell: f64,
    pub width: usize,
    pub height: usize,
}
/// Metres on either side of the edge that the picture tells apart, and what a cell at the edge has.
pub const REACH: f64 = 6.;
const EDGE: u8 = 128;
/// Farther than any place of a grid.
const NONE: f64 = 1e12;

impl Grid {
    pub fn over(low: Point, high: Point, cell: f64) -> Self {
        let n = |k: usize| (((high[k] - low[k]) / cell).ceil() as usize + 1).max(2);
        Self { low, cell, width: n(0), height: n(1) }
    }
    fn place(&self, i: usize, j: usize) -> Point {
        [self.low[0] + i as f64 * self.cell, self.low[1] + j as f64 * self.cell]
    }
    /// Where the first cell begins.
    pub fn corner(&self) -> [f64; 2] {
        self.low.map(|v| v - self.cell / 2.)
    }
    fn len(&self) -> usize {
        self.width * self.height
    }
    /// The cells from one place to another along an axis, within the grid.
    fn span(&self, axis: usize, from: f64, to: f64) -> std::ops::Range<usize> {
        let n = if axis == 0 { self.width } else { self.height };
        let at = |v: f64| (v - self.low[axis]) / self.cell;
        let end = at(to).floor() + 1.;
        at(from).ceil().max(0.) as usize..end.clamp(0., n as f64) as usize
    }
}

pub(super) fn area(r: &[Point]) -> f64 {
    edges(r).map(|[a, b]| cross(a, b)).sum::<f64>() / 2.
}

/// A piece of an edge with the way inwards at both of its ends. The inside is on its left.
pub(super) struct Edge {
    pub a: Point,
    pub b: Point,
    pub na: Point,
    pub nb: Point,
}
pub(super) struct Ring {
    pub points: Line,
    pub inwards: Line,
}

pub struct Field {
    pub grid: Grid,
    /// One a cell, 128 at the edge: `REACH` metres to either side.
    pub bytes: Vec<u8>,
}
impl Field {
    fn new(grid: Grid, metres: &[f32]) -> Self {
        let (w, h) = (grid.width, grid.height);
        let mut bytes: Vec<u8> =
            metres.iter().map(|&m| (f64::from(m) / REACH * 127. + 128.).round().clamp(0., 255.) as u8).collect();
        // (whatever is asked for, it ends within the grid: its edge is always closed)
        bytes[..w].fill(0);
        bytes[w * (h - 1)..].fill(0);
        for row in bytes.chunks_exact_mut(w) {
            row[0] = 0;
            row[w - 1] = 0;
        }
        Self { grid, bytes }
    }
    fn metres(&self, k: usize) -> f64 {
        (f64::from(self.bytes[k]) - 128.) / 127. * REACH
    }
    fn corner(&self) -> Point {
        self.grid.corner()
    }
    /// Between the cells as a graphics chip reads it.
    pub fn at(&self, p: Point) -> f64 {
        let Grid { low, cell, width, height } = self.grid;
        let x = ((p[0] - low[0]) / cell).clamp(0., (width - 1) as f64);
        let y = ((p[1] - low[1]) / cell).clamp(0., (height - 1) as f64);
        let (i, j) = ((x as usize).min(width - 2), (y as usize).min(height - 2));
        let (f, g, k) = (x - i as f64, y - j as f64, j * width + i);
        (self.metres(k) * (1. - f) + self.metres(k + 1) * f) * (1. - g)
            + (self.metres(k + width) * (1. - f) + self.metres(k + width + 1) * f) * g
    }
    /// False also beside the grid.
    pub fn holds(&self, p: Point) -> bool {
        let (c, g) = (self.corner(), &self.grid);
        let size = [g.width as f64 * g.cell, g.height as f64 * g.cell];
        (0..2).all(|n| p[n] >= c[n] && p[n] < c[n] + size[n]) && self.at(p) > 0.
    }
    /// The middles of squares of this size that together lie over all of it, as [x, y].
    pub fn squares(&self, side: f64) -> Vec<Point> {
        let (c, g) = (self.corner(), &self.grid);
        let across = |n: usize| ((n as f64 + 0.5) * g.cell / side) as usize;
        let mut held: Vec<[usize; 2]> = (0..self.bytes.len())
            .filter(|&k| self.bytes[k] > EDGE)
            .map(|k| [across(k / g.width), across(k % g.width)])
            .collect();
        held.sort_unstable();
        held.dedup();
        held.into_iter().map(|[j, i]| add(c, [i as f64 + 0.5, j as f64 + 0.5], side)).collect()
    }

    /// The edge as pieces of some metre.
    pub(super) fn edge(&self) -> Vec<Edge> {
        let Grid { width, height, cell, .. } = self.grid;
        let inwards = |[x, y]: Point| {
            let v = [self.at([x + cell, y]) - self.at([x - cell, y]), self.at([x, y + cell]) - self.at([x, y - cell])];
            let l = len(v);
            if l > 1e-6 {
                [v[0] / l, v[1] / l]
            } else {
                [1., 0.]
            }
        };
        let mut out = vec![];
        for j in 0..height - 1 {
            for i in 0..width - 1 {
                let k = j * width + i;
                let ks = [k, k + 1, k + width + 1, k + width];
                let is_in = ks.map(|n| self.bytes[n] > EDGE);
                if is_in.iter().all(|&v| v == is_in[0]) {
                    continue;
                }
                let v = ks.map(|n| self.metres(n));
                let c = [(i, j), (i + 1, j), (i + 1, j + 1), (i, j + 1)].map(|(i, j)| self.grid.place(i, j));
                let (mut leaves, mut enters) = (vec![], vec![]);
                // (against the clock: where it leaves the inside, and where it comes back into it)
                for s in 0..4 {
                    let e = (s + 1) % 4;
                    if is_in[s] != is_in[e] {
                        let p = add(c[s], sub(c[e], c[s]), v[s] / (v[s] - v[e]));
                        if is_in[s] { &mut leaves } else { &mut enters }.push(p);
                    }
                }
                if enters.len() == 2 && is_in[0] {
                    enters.reverse();
                }
                for (a, b) in leaves.into_iter().zip(enters) {
                    if len(sub(a, b)) > 1e-6 {
                        out.push(Edge { a, b, na: inwards(a), nb: inwards(b) });
                    }
                }
            }
        }
        out
    }

    /// The same as whole lines, each closed, a point every metre or so, with the way inwards at each: evened over
    /// its neighbours, so that a wall along it is one, not many.
    pub(super) fn rings(&self) -> Vec<Ring> {
        let all = self.edge();
        // (two pieces meet to a hair's breadth)
        let key = |p: Point| p.map(|v| (v * 1000.).round() as i64);
        let next: HashMap<_, _> = all.iter().enumerate().map(|(n, e)| (key(e.a), n)).collect();
        let mut used = vec![false; all.len()];
        let mut out = vec![];
        for first in 0..all.len() {
            let (mut points, mut ways): (Line, Line) = (vec![], vec![]);
            let mut at = Some(first);
            while let Some(n) = at.filter(|&n| !used[n]) {
                used[n] = true;
                let e = &all[n];
                if points.last().is_none_or(|&last| len(sub(last, e.a)) > self.grid.cell * 0.7) {
                    points.push(e.a);
                    ways.push(e.na);
                }
                let [x, y] = key(e.b);
                at = [[0, 0], [1, 0], [-1, 0], [0, 1], [0, -1]]
                    .iter()
                    .find_map(|[dx, dy]| next.get(&[x + dx, y + dy]).copied());
            }
            let c = points.len();
            if c <= 5 {
                continue;
            }
            let inwards = (0..c)
                .map(|i| {
                    let v = (0..5).fold([0., 0.], |v, d| add(v, ways[(i + d + c - 2) % c], 1.));
                    let l = len(v);
                    if l > 1e-6 {
                        [v[0] / l, v[1] / l]
                    } else {
                        ways[i]
                    }
                })
                .collect();
            out.push(Ring { points, inwards });
        }
        out
    }
}

// How they are made

/// The cells in a shape, a piece of a row at a time.
fn rows(g: &Grid, rings: &[Line]) -> Vec<std::ops::RangeInclusive<usize>> {
    // (each edge once, in the rows it crosses)
    let mut cuts = vec![vec![]; g.height];
    for [a, b] in rings.iter().filter(|r| r.len() > 2).flat_map(|r| edges(r)) {
        let (lo, hi) = if a[1] < b[1] { (a, b) } else { (b, a) };
        let end = ((hi[1] - g.low[1]) / g.cell).ceil().clamp(0., g.height as f64) as usize;
        let first = ((lo[1] - g.low[1]) / g.cell).ceil().max(0.) as usize;
        for (j, cut) in cuts.iter_mut().enumerate().take(end).skip(first) {
            let y = g.low[1] + j as f64 * g.cell;
            cut.push(lo[0] + (y - lo[1]) / (hi[1] - lo[1]) * (hi[0] - lo[0]));
        }
    }
    let mut out = vec![];
    for (j, mut x) in cuts.into_iter().enumerate() {
        x.sort_by(f64::total_cmp);
        for &[from, to] in x.as_chunks::<2>().0 {
            let cells = g.span(0, from, to);
            if !cells.is_empty() {
                out.push(j * g.width + cells.start..=j * g.width + cells.end - 1);
            }
        }
    }
    out
}

/// Metres to the nearest cell that is one of these: exact, a row at a time and then a column at a time
/// (Felzenszwalb and Huttenlocher).
fn away(g: &Grid, is_one: impl Fn(usize) -> bool) -> Vec<f32> {
    let (width, height) = (g.width, g.height);
    let n = width.max(height);
    let mut d: Vec<f64> = (0..g.len()).map(|k| if is_one(k) { 0. } else { NONE }).collect();
    let (mut line, mut out) = (vec![0.; n], vec![0.; n]);
    let (mut foot, mut edge) = (vec![0usize; n], vec![0.; n + 1]);
    let mut pass = |line: &[f64], out: &mut [f64]| {
        let square = |q: usize| (q * q) as f64;
        let mut k = 0;
        foot[0] = 0;
        (edge[0], edge[1]) = (f64::NEG_INFINITY, f64::INFINITY);
        for q in 1..line.len() {
            let meet = |v: usize| (line[q] + square(q) - (line[v] + square(v))) / (2. * (q as f64 - v as f64));
            let mut s = meet(foot[k]);
            while s <= edge[k] && k > 0 {
                k -= 1;
                s = meet(foot[k]);
            }
            if s > edge[k] {
                k += 1;
            }
            foot[k] = q;
            edge[k] = s;
            edge[k + 1] = f64::INFINITY;
        }
        k = 0;
        for (q, out) in out.iter_mut().enumerate() {
            while edge[k + 1] < q as f64 {
                k += 1;
            }
            *out = (square(q.abs_diff(foot[k])) + line[foot[k]]).min(NONE);
        }
    };
    for row in d.chunks_exact_mut(width) {
        line[..width].copy_from_slice(row);
        pass(&line[..width], row);
    }
    for i in 0..width {
        for j in 0..height {
            line[j] = d[j * width + i];
        }
        pass(&line[..height], &mut out[..height]);
        for j in 0..height {
            d[j * width + i] = out[j];
        }
    }
    d.into_iter().map(|v| (v.sqrt() * g.cell) as f32).collect()
}

/// Metres inside of shapes and beside lines, on a grid.
struct Measure<'a> {
    g: &'a Grid,
    metres: Vec<f32>,
    grown: f64,
    /// Metres over which two shapes grow together: one goes over into the other in a bow, without a corner and
    /// without a crack between them.
    soft: f64,
}
impl<'a> Measure<'a> {
    fn metres(g: &'a Grid, shapes: &[Vec<Line>], ways: &[&Way], grown: f64, soft: f64) -> Vec<f32> {
        let mut m = Self { g, metres: vec![(-REACH - soft) as f32; g.len()], grown, soft };
        m.shapes(shapes);
        for w in ways {
            for s in w.line.windows(2) {
                near(g, m.room(), [s[0], s[1]], |n, d2| {
                    let v = (w.half + grown - d2.sqrt()) as f32;
                    m.metres[n] = m.metres[n].max(v);
                });
            }
        }
        m.metres
    }
    fn room(&self) -> f64 {
        REACH + self.grown.max(0.) + self.g.cell + self.soft
    }
    fn join(&mut self, n: usize, v: f64) {
        let a = f64::from(self.metres[n]);
        let h = if self.soft > 0. { (self.soft - (a - v).abs()).max(0.) } else { 0. };
        self.metres[n] = (a.max(v) + if self.soft > 0. { h * h / (4. * self.soft) } else { 0. }) as f32;
    }
    fn shapes(&mut self, shapes: &[Vec<Line>]) {
        let mut far = vec![f32::INFINITY; self.g.len()];
        let mut is_in = vec![false; self.g.len()];
        for s in shapes {
            let inside = rows(self.g, s);
            for r in &inside {
                is_in[r.clone()].fill(true);
            }
            let mut touched = vec![];
            for e in s.iter().flat_map(|r| edges(r)) {
                near(self.g, self.room(), e, |n, d2| {
                    if far[n] == f32::INFINITY {
                        touched.push(n);
                    }
                    far[n] = far[n].min(d2 as f32);
                });
            }
            for n in inside.iter().cloned().flatten() {
                let d = if far[n] == f32::INFINITY { REACH * 2. } else { f64::from(far[n]).sqrt() };
                self.join(n, d + self.grown);
            }
            for n in touched {
                if !is_in[n] {
                    self.join(n, self.grown - f64::from(far[n]).sqrt());
                }
                far[n] = f32::INFINITY;
            }
            for r in inside {
                is_in[r].fill(false);
            }
        }
    }
}

/// The places within `room` of a line, and how far they are from it, squared.
fn near(g: &Grid, room: f64, [a, b]: Segment, mut each: impl FnMut(usize, f64)) {
    let cells = |k: usize| g.span(k, a[k].min(b[k]) - room, a[k].max(b[k]) + room);
    let (columns, d) = (cells(0), sub(b, a));
    let l = dot(d, d);
    // (a long slanting line has a box far larger than what is near it: of each row only what lies between two
    // lines beside it)
    let half = if d[1].abs() > 0. { room * l.sqrt() / d[1].abs() / g.cell } else { f64::INFINITY };
    for j in cells(1) {
        let y = g.low[1] + j as f64 * g.cell - a[1];
        let mut columns = columns.clone();
        if half < columns.len() as f64 {
            let x = (a[0] + y * d[0] / d[1] - g.low[0]) / g.cell;
            columns = columns.start.max((x - half).floor().max(0.) as usize)
                ..columns.end.min(((x + half).ceil() + 1.).max(0.) as usize);
        }
        for i in columns {
            let p = [g.low[0] + i as f64 * g.cell - a[0], y];
            let t = if l > 0. { (dot(p, d) / l).clamp(0., 1.) } else { 0. };
            let v = add(p, d, -t);
            let d2 = dot(v, v);
            if d2 < room * room {
                each(j * g.width + i, d2);
            }
        }
    }
}

struct Piece {
    cells: Vec<usize>,
    /// It reaches the grid's edge.
    is_open: bool,
}
/// The cells of each thing that hangs together.
fn pieces(g: &Grid, is_in: impl Fn(usize) -> bool) -> Vec<Piece> {
    let (width, height) = (g.width, g.height);
    let mut seen = vec![false; g.len()];
    let mut out = vec![];
    for first in 0..seen.len() {
        if seen[first] || !is_in(first) {
            continue;
        }
        seen[first] = true;
        let mut p = Piece { cells: vec![first], is_open: false };
        let mut n = 0;
        while let Some(&k) = p.cells.get(n) {
            let (i, j) = (k % width, k / width);
            p.is_open |= i == 0 || j == 0 || i == width - 1 || j == height - 1;
            let beside = [
                (i > 0).then(|| k - 1),
                (i < width - 1).then(|| k + 1),
                (j > 0).then(|| k - width),
                (j < height - 1).then(|| k + width),
            ];
            for m in beside.into_iter().flatten() {
                if !seen[m] && is_in(m) {
                    seen[m] = true;
                    p.cells.push(m);
                }
            }
            n += 1;
        }
        out.push(p);
    }
    out
}

/// The line one would stretch round some places, against the clock.
fn hull(mut p: Line) -> Line {
    p.sort_by(|a, b| a[0].total_cmp(&b[0]).then(a[1].total_cmp(&b[1])));
    if p.len() <= 2 {
        return p;
    }
    let half = |points: &mut dyn Iterator<Item = &Point>| {
        let mut h: Line = vec![];
        for &q in points {
            while let [.., o, a] = h[..] {
                if cross(sub(a, o), sub(q, a)) > 1e-9 {
                    break;
                }
                h.pop();
            }
            h.push(q);
        }
        h.pop();
        h
    };
    let mut out = half(&mut p.iter());
    out.extend(half(&mut p.iter().rev()));
    out
}

/// The place round a floor under the ground: what lies within `CLOSE` metres of each other gets one outline with
/// straight edges and without a bay, `margin` metres round it. One looks at a floor as at a model that somebody has
/// cut out, not into a pond, and corridors side by side are one place, not trenches.
pub(super) fn outline(g: &Grid, shapes: &[Line], ways: &[&Way], margin: f64) -> Field {
    const CLOSE: f32 = 12.;
    /// A thing smaller than this, square metres, gets none beside others (a lift's shaft).
    const LEAST: f64 = 60.;
    let mut is_in = vec![false; g.len()];
    let fill = |is_in: &mut Vec<bool>, r: &Line| {
        for cells in rows(g, std::slice::from_ref(r)) {
            is_in[cells].fill(true);
        }
    };
    for r in shapes {
        fill(&mut is_in, r);
    }
    for w in ways {
        for s in w.line.windows(2) {
            near(g, w.half, [s[0], s[1]], |n, _| is_in[n] = true);
        }
    }
    let reach = away(g, |k| is_in[k]);
    let grown = away(g, |k| reach[k] > CLOSE);
    for (one, d) in is_in.iter_mut().zip(grown) {
        *one = d > 0.;
    }
    // (two outlines that touch become one, until none do)
    let mut hulls: Vec<Line> = vec![];
    for _ in 0..6 {
        let (w, h) = (g.width, g.height);
        let is_rim = |&k: &usize| {
            let (i, j) = (k % w, k / w);
            i == 0
                || j == 0
                || i == w - 1
                || j == h - 1
                || !(is_in[k - 1] && is_in[k + 1] && is_in[k - w] && is_in[k + w])
        };
        let now: Vec<Line> = pieces(g, |k| is_in[k])
            .into_iter()
            .map(|p| hull(p.cells.into_iter().filter(is_rim).map(|k| g.place(k % w, k / w)).collect()))
            .filter(|h| h.len() > 2)
            .collect();
        let is_same = now.len() == hulls.len();
        hulls = now;
        if is_same {
            break;
        }
        for r in &hulls {
            fill(&mut is_in, r);
        }
    }
    if hulls.iter().any(|h| area(h).abs() >= LEAST) {
        hulls.retain(|h| area(h).abs() >= LEAST);
    }
    let shapes: Vec<_> = hulls.into_iter().map(|h| vec![h]).collect();
    Field::new(*g, &Measure::metres(g, &shapes, &[], margin, 14.))
}

/// The place round floors on the street and over it: as they are, and with what they shut in.
pub(super) fn whole(g: &Grid, shapes: Vec<Line>, ways: &[&Way]) -> Field {
    /// Square metres a yard between them may have to go with them; the land goes on in a larger one.
    const SHUT: f64 = 5000.;
    let shapes: Vec<_> = shapes.into_iter().map(|r| vec![r]).collect();
    let mut m = Measure::metres(g, &shapes, ways, 0.6, 0.);
    for p in pieces(g, |k| m[k] <= 0.) {
        if !p.is_open && p.cells.len() as f64 * g.cell * g.cell <= SHUT {
            for k in p.cells {
                m[k] = (0.1 - f64::from(m[k])) as f32;
            }
        }
    }
    Field::new(*g, &m)
}

/// Floors and tracks with the stairs to them. What is left of the ground between a stair and the floor beside it,
/// less than two metres wide, goes: it would stand there as a row of teeth.
pub(super) fn rooms(g: &Grid, shapes: &[Vec<Line>], ways: &[&Way], stairs: &[&Way]) -> Field {
    let mut m = Measure::metres(g, shapes, &[ways, stairs].concat(), 0.12, 0.);
    if !stairs.is_empty() {
        let far = away(g, |k| f64::from(m[k]) < -0.9);
        let near = Measure::metres(g, &[], stairs, 1.6, 0.);
        for k in 0..m.len() {
            if m[k] <= 0. && near[k] > 0. && f64::from(far[k]) > 2.3 {
                m[k] = 0.3;
            }
        }
    }
    Field::new(*g, &m)
}

/// How far each place is from these things, and from the edge of the rooms they stand in.
pub(super) fn beside(g: &Grid, shapes: &[Vec<Line>], ways: &[&Way], room: Option<&Field>) -> Field {
    let mut m = Measure::metres(g, shapes, ways, 0., 0.);
    for (k, v) in m.iter_mut().enumerate() {
        *v = (-f64::from(*v)).min(room.map_or(f64::INFINITY, |r| r.metres(k))) as f32;
    }
    Field::new(*g, &m)
}
