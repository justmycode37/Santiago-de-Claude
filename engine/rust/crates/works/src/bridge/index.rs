//! Which bridges are where, and how high one is on them.
use super::chains::{self, Chain};
use super::file::{place, File, Point, Ways, UNITS};
use super::lanes::{self, Led};
use super::{bank, comes, eased, FARTHEST, MOST};
use crate::{mercator, Rect};
use glam::{DVec2, IVec2, IVec3, Vec3Swizzles as _};
use kante_house::geo::CIRCUMFERENCE;
use rustc_hash::{FxHashMap, FxHashSet};
use serde::{Deserialize, Serialize};

/// Squares whose bridges are drawn together: some 1.7 km.
pub const LEVEL: u32 = 14;
pub type Square = [u32; 2];
/// Metres of a point's unit to the north.
pub const METRES: f64 = 111_320. / UNITS;
/// Metres beside its deck something of the timetable's or the traveller's is still on it: rails, that go nowhere but there,
/// further than streets.
pub const BESIDE_RAILS: f64 = 8.;
const BESIDE_OTHERS: f64 = 4.;

/// What is drawn of a square: bodies, and all pieces.
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Cell {
    pub bodies: Vec<usize>,
    pub pieces: Vec<usize>,
    /// What they cover of Mercator's square, which may well be more than the square they belong to, and metres above the sea.
    pub rect: Rect,
    pub low: f64,
    pub high: f64,
}
impl Default for Cell {
    fn default() -> Self {
        Self { bodies: vec![], pieces: vec![], rect: Rect::NONE, low: f64::INFINITY, high: f64::NEG_INFINITY }
    }
}
impl Cell {
    fn cover(&mut self, from: Point, to: Point, wide: f64) {
        let (a, b) = (place(from), place(to));
        let r = wide / (CIRCUMFERENCE * b.y.to_radians().cos());
        let (a, b) = (mercator(a), mercator(b));
        self.rect.add(DVec2::new(a.x - r, b.y - r));
        self.rect.add(DVec2::new(b.x + r, a.y + r));
        self.low = self.low.min(f64::from(from.z) / 100.);
        self.high = self.high.max(f64::from(to.z) / 100.);
    }
}

/// The pieces by where they are, to look a place up in: squares of some 300 by 450 m, one list for all of them.
const SHIFT: i32 = 14;
#[derive(Clone, Debug, Default, Serialize, Deserialize)]
struct Near {
    first: IVec2,
    size: IVec2,
    /// Where each square's pieces begin in `all`, and after the last where they end.
    starts: Vec<u32>,
    all: Vec<u32>,
}
impl Near {
    fn new(boxes: &[[IVec2; 2]]) -> Self {
        let squares: Vec<_> = boxes.iter().map(|b| b.map(|p| p >> SHIFT)).collect();
        let Some(first) = squares.iter().map(|b| b[0]).reduce(IVec2::min) else { return Self::default() };
        let size = squares.iter().map(|b| b[1]).fold(first, IVec2::max) - first + 1;
        let mut out = Self { first, size, starts: vec![0; (size.x * size.y) as usize + 1], all: vec![] };
        let cells = |[a, b]: [IVec2; 2]| {
            let one = move |y| (a.x..=b.x).map(move |x| ((y - first.y) * size.x + x - first.x) as usize);
            (a.y..=b.y).flat_map(one)
        };
        squares.iter().for_each(|b| cells(*b).for_each(|k| out.starts[k + 1] += 1));
        (1..out.starts.len()).for_each(|k| out.starts[k] += out.starts[k - 1]);
        out.all = vec![0; out.starts[out.starts.len() - 1] as usize];
        let mut next = out.starts.clone();
        for (i, b) in squares.iter().enumerate() {
            for k in cells(*b) {
                out.all[next[k] as usize] = i as u32;
                next[k] += 1;
            }
        }
        out
    }
    fn of(&self, square: IVec2) -> &[u32] {
        let s = square - self.first;
        if s.cmplt(IVec2::ZERO).any() || s.cmpge(self.size).any() {
            return &[];
        }
        let k = (s.y * self.size.x + s.x) as usize;
        &self.all[self.starts[k] as usize..self.starts[k + 1] as usize]
    }
}

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
pub struct Index {
    pub file: File,
    pub cells: FxHashMap<Square, Cell>,
    near: Near,
    /// Of each piece, as `Point` counts: what it covers.
    boxes: Vec<[IVec2; 2]>,
    /// The square each piece is drawn in.
    squares: Vec<Square>,
    /// The few slip roads that run out beside a carriageway, by piece.
    pub led: FxHashMap<usize, Led>,
    led_near: FxHashMap<IVec2, Vec<usize>>,
    /// The short pieces at the end of a bridge, and those before them.
    pub chains: FxHashMap<usize, Chain>,
}

/// A place on a piece.
#[derive(Clone, Copy, Debug)]
pub struct Spot {
    pub piece: usize,
    /// Metres above the sea; beside its middle; to its nearer end that meets the land (infinite: neither does); and how well it
    /// runs in the direction asked for (0…1).
    pub height: f64,
    pub beside: f64,
    pub to_land: f64,
    pub along: f64,
    /// The piece that comes to the land there with its end `end`: this one, or a short one that goes on from it (`Chain`);
    /// `length`: metres long is a deck with as much room for that.
    last: usize,
    end: usize,
    length: f64,
    /// Of a slip road: here it is not the survey's.
    is_lane: bool,
}

/// Where a line comes nearest to a place.
struct Nearest {
    away: f64,
    height: f64,
    here: f64,
    along: f64,
    from: usize,
    part: f64,
    length: f64,
}
fn nearest(points: &[Point], q: DVec2, m: DVec2, toward: DVec2) -> Nearest {
    let far = toward.length();
    let mut out = Nearest { away: f64::INFINITY, height: 0., here: 0., along: 1., from: 0, part: 0., length: 0. };
    for (j, w) in points.windows(2).enumerate() {
        let (a, b) = (w[0], w[1]);
        let (u, d) = ((a.xy().as_dvec2() - q) * m, (b - a).xy().as_dvec2() * m);
        let l2 = d.length_squared();
        let t = if l2 > 0. { (-u.dot(d) / l2).clamp(0., 1.) } else { 0. };
        let (l, away) = (l2.sqrt(), (u + d * t).length());
        if away < out.away {
            (out.away, out.from, out.part) = (away, j, t);
            out.height = (f64::from(a.z) + f64::from(b.z - a.z) * t) / 100.;
            out.here = out.length + l * t;
            out.along = if far > 0. && l > 0. { (d.dot(toward) / (l * far)).abs() } else { 1. };
        }
        out.length += l;
    }
    out
}

/// So many metres and as far as anything beside an edge is still asked for, in the points' units: 1 to the north is 2.8 cm, to
/// the east 1.9.
pub(super) fn room(half: f64) -> IVec2 {
    IVec2::new(((half + BESIDE_RAILS) / 0.019) as i32, ((half + BESIDE_RAILS) / 0.0278) as i32)
}
fn square(p: Point) -> Square {
    let m = mercator(place(p)) * f64::from(1 << LEVEL);
    [m.x as u32, m.y as u32]
}
fn units(p: DVec2) -> Option<IVec2> {
    // (a tile may name points far outside of the world: they have no place in these numbers)
    (p.x.abs() <= 180. && p.y.abs() <= 90.).then(|| (p * UNITS).as_ivec2())
}

impl Index {
    pub fn new(file: File) -> Self {
        let mut out = Self { file, ..Default::default() };
        out.place();
        out.chains = chains::all(&out);
        out.led = lanes::led(&out);
        for (i, l) in &out.led {
            let [a, b] = l.covers.map(|p| p >> SHIFT);
            // (none is that long: a damaged file)
            if (b - a).max_element() < 64 {
                for (x, y) in (a.y..=b.y).flat_map(|y| (a.x..=b.x).map(move |x| (x, y))) {
                    out.led_near.entry(IVec2::new(x, y)).or_default().push(*i);
                }
            }
        }
        out.led_near.values_mut().for_each(|l| l.sort_unstable());
        out
    }
    /// Which piece is where.
    fn place(&mut self) {
        let file = &self.file;
        let span = |all: &[Point]| {
            let one = |f: fn(IVec3, IVec3) -> IVec3| all.iter().copied().reduce(f).unwrap_or_default();
            [one(IVec3::min), one(IVec3::max)]
        };
        let middle = |r: &std::ops::Range<usize>| (r.start + r.end) / 2;
        let of_bodies: Vec<_> = file.bodies.iter().map(|b| square(file.spines[middle(&b.points)])).collect();
        for (i, b) in file.bodies.iter().enumerate() {
            let [from, to] = span(&file.spines[b.points.clone()]);
            let wide = file.sides[b.points.clone()].iter().map(|s| s.max_element()).max().unwrap_or(0);
            let cell = self.cells.entry(of_bodies[i]).or_default();
            cell.bodies.push(i);
            cell.cover(from, to, f64::from(wide) / 100.);
        }
        for (i, p) in file.pieces.iter().enumerate() {
            // (with what it lies on: they come and go together)
            let square = p.body.map_or_else(|| square(file.points[middle(&p.points)]), |b| of_bodies[b]);
            let [from, to] = span(&file.points[p.points.clone()]);
            let cell = self.cells.entry(square).or_default();
            cell.pieces.push(i);
            cell.cover(from, to, p.width / 2. + 1.);
            self.squares.push(square);
            // (and as far as its edge and a little more)
            let room = room(p.width / 2.);
            self.boxes.push([from.xy() - room, to.xy() + room]);
        }
        self.near = Near::new(&self.boxes);
    }
    /// A landmark's model stays as high as it is, so what is beside it comes to the land alone: these are in none of the
    /// `chains`, for whoever draws and whoever drives there alike.
    /// - Returns: the squares that are drawn otherwise from now on
    pub fn unchain(&mut self, ids: &FxHashSet<u32>) -> Vec<Square> {
        let file = &self.file;
        let (mut out, squares) = (vec![], &self.squares);
        self.chains.retain(|_, c| {
            let both = [c.last, c.before];
            let gone = both.iter().any(|i| ids.contains(&file.pieces[*i].id));
            if gone {
                out.extend(both.map(|i| squares[i]));
            }
            !gone
        });
        out.sort_unstable();
        out.dedup();
        out
    }
    /// The squares in which something of these is a bridge, and which: what else a landmark stands for is none of the bridges'
    /// business.
    pub fn squares(&self, ids: &FxHashSet<u32>) -> FxHashMap<Square, FxHashSet<u32>> {
        let mut out: FxHashMap<Square, FxHashSet<u32>> = FxHashMap::default();
        for (p, s) in self.file.pieces.iter().zip(&self.squares).filter(|(p, _)| ids.contains(&p.id)) {
            out.entry(*s).or_default().insert(p.id);
        }
        out
    }

    /// Calls `body` with every piece over or under a longitude and latitude, no further than `room` metres beside its edge.
    /// - `as_drawn`: slip roads where they are drawn (`led`): so whoever drives there asks. Else all as the survey has them.
    pub fn each(&self, p: DVec2, toward: DVec2, room: f64, as_drawn: bool, mut body: impl FnMut(Spot)) {
        let Some(at) = units(p) else { return };
        let q = p * UNITS;
        // (metres of one of the points' units here)
        let m = DVec2::new(p.y.to_radians().cos(), 1.) * METRES;
        let inside = |b: &[IVec2; 2]| at.cmpge(b[0]).all() && at.cmple(b[1]).all();
        for &i in self.near.of(at >> SHIFT) {
            let i = i as usize;
            if !inside(&self.boxes[i]) || as_drawn && self.led.contains_key(&i) {
                continue;
            }
            let piece = &self.file.pieces[i];
            let n = nearest(&self.file.points[piece.points.clone()], q, m, toward);
            if n.away <= piece.width / 2. + room {
                body(self.spot(i, &n, n.length, false));
            }
        }
        for &i in self.led_near.get(&(at >> SHIFT)).filter(|_| as_drawn).into_iter().flatten() {
            let l = &self.led[&i];
            if !inside(&l.covers) {
                continue;
            }
            let n = nearest(&l.points, q, m, toward);
            let (a, b) = (l.sides[n.from].as_dvec2(), l.sides[(n.from + 1).min(l.sides.len() - 1)].as_dvec2());
            if n.away <= a.lerp(b, n.part).max_element() / 100. + room {
                body(self.spot(i, &n, l.length, n.here < l.lanes[0] || n.length - n.here < l.lanes[1]));
            }
        }
    }
    fn spot(&self, i: usize, n: &Nearest, whole: f64, is_lane: bool) -> Spot {
        // Metres to the nearer end at which it, or the short one that goes on from it, comes to the land.
        let to = |e: usize, s: f64| match self.chains.get(&(i * 2 + e)) {
            Some(c) => (c.far + s, c.last, c.end, c.length),
            None => (if self.file.pieces[i].goes_on[e] { f64::INFINITY } else { s }, i, e, whole),
        };
        // (the one in whose half it is; a damaged file may have a deck of no length)
        let (a, b) = (to(0, n.here), to(1, n.length - n.here));
        let (to_land, last, end, length) = if a.0 * b.3.max(1e-6) <= b.0 * a.3.max(1e-6) { a } else { b };
        Spot { piece: i, height: n.height, beside: n.away, to_land, along: n.along, last, end, length, is_lane }
    }

    /// The slip roads that run out beside a carriageway and reach into a box as they are drawn, given by two of its corners.
    pub fn lanes(&self, a: DVec2, b: DVec2) -> Vec<usize> {
        let (Some(a), Some(b)) = (units(a), units(b)) else { return vec![] };
        let (from, to) = (a.min(b), a.max(b));
        let there = |l: &Led| l.covers[0].cmple(to).all() && l.covers[1].cmpge(from).all();
        let mut out: Vec<_> = self.led.iter().filter(|(_, l)| there(l)).map(|(i, _)| *i).collect();
        out.sort_unstable();
        out
    }
    /// Each piece that may reach into a box, given by two of its corners: for who has many places to ask about there.
    pub fn pieces(&self, a: DVec2, b: DVec2) -> Vec<usize> {
        let (Some(a), Some(b)) = (units(a), units(b)) else { return vec![] };
        let (from, to) = (a.min(b), a.max(b));
        let mut out = vec![];
        let (first, last) = (from >> SHIFT, to >> SHIFT);
        for y in first.y..=last.y {
            for x in first.x..=last.x {
                let square = IVec2::new(x, y);
                out.extend(self.near.of(square).iter().map(|i| *i as usize).filter(|i| {
                    let [low, high] = self.boxes[*i];
                    // (in several of the grid's squares it comes with the first that both have)
                    low.cmple(to).all() && high.cmpge(from).all() && low.max(from) >> SHIFT == square
                }));
            }
        }
        out
    }

    /// Metres a deck is drawn higher (or lower) here than it was measured: near its end it comes to the land.
    /// - `land`: metres above the sea, at a longitude and latitude
    fn gap(&self, s: &Spot, land: &dyn Fn(DVec2) -> Option<f64>) -> f64 {
        if s.to_land >= FARTHEST || self.file.stays(s.piece) {
            return 0.;
        }
        let r = &self.file.pieces[s.last].points;
        let (end, before) = if s.end == 0 { (r.start, r.start + 1) } else { (r.end - 1, r.end - 2) };
        let (z, end, before) =
            (f64::from(self.file.points[end].z) / 100., place(self.file.points[end]), place(self.file.points[before]));
        let Some(under) = land(end) else { return 0. };
        let wide = DVec2::new(end.y.to_radians().cos(), 1.);
        let d = ((end - before) * wide).normalize_or_zero() / 111_320. / wide;
        let gap = comes(bank(z, under, |s| land(end + d * s)) + 0.06 - z);
        gap * (1. - eased(s.to_land, s.length, gap))
    }
    /// Metres above the sea of what is on a deck: where the bank covers the deck's end it is on the bank.
    pub fn height(&self, s: &Spot, p: DVec2, land: &dyn Fn(DVec2) -> Option<f64>) -> f64 {
        let mut up = self.gap(s, land);
        // (a lane beside a carriageway comes down to the land with that one)
        if let Some(led) = self.led.get(&s.piece).filter(|_| s.is_lane) {
            let mut near: Option<Spot> = None;
            self.each(p, DVec2::ZERO, lanes::FURTHEST, false, |o| {
                if led.onto.contains(&o.piece) && near.is_none_or(|n| o.beside < n.beside) {
                    near = Some(o);
                }
            });
            up = near.map_or(up, |n| self.gap(&n, land));
        }
        let h = s.height + up;
        land(p).filter(|l| up > 0. && *l > h && l - h < MOST).unwrap_or(h)
    }

    /// The piece something of this kind runs on here: the one whose middle is nearest among those that run its way. Without a
    /// direction only where there is no doubt: all there are lie equally high.
    pub fn on(&self, ways: Ways, p: DVec2, toward: DVec2, room: f64) -> Option<Spot> {
        let (mut best, mut least): (Option<Spot>, f64) = (None, f64::INFINITY);
        let (mut low, mut high) = (f64::INFINITY, f64::NEG_INFINITY);
        self.each(p, toward, room, true, |s| {
            if !ways.has(self.file.pieces[s.piece].way) || s.along <= 0.8 {
                return;
            }
            (low, high) = (low.min(s.height), high.max(s.height));
            let bad = s.beside + (1. - s.along) * 10.;
            if bad < least {
                (best, least) = (Some(s), bad);
            }
        });
        best.filter(|_| toward != DVec2::ZERO || high - low <= 1.)
    }
    /// The same for a way of the timetable's or the traveller's, which is drawn by other people and simplified: beside the deck
    /// it is still on it, for a way over a valley does not hang next to its bridge.
    pub fn carries(&self, ways: Ways, p: DVec2, toward: DVec2) -> Option<Spot> {
        let room = if ways == Ways::RAILS { BESIDE_RAILS } else { BESIDE_OTHERS };
        let further = || self.on(ways, p, toward, room).filter(|_| toward != DVec2::ZERO);
        self.on(ways, p, toward, 1.5).or_else(further)
    }

    /// What is needed to make a square's bridges, and no more: the pieces of that square and those they may meet.
    pub fn round(&self, square: Square, metres: f64) -> Option<Self> {
        let rect = self.cells.get(&square)?.rect;
        Some(self.some(&[rect.wider(metres * crate::metre(rect.low.y))], |s| *s == square))
    }
    /// The parts of Mercator's square, so many times smaller than that, in which something of these pieces is, or beside them: only
    /// there it matters how high the land is.
    pub fn under(&self, square: Square, parts: f64) -> FxHashSet<IVec2> {
        let mut out = FxHashSet::default();
        for i in self.cells.get(&square).map_or(&[][..], |c| &c.pieces) {
            for w in self.file.points[self.file.pieces[*i].points.clone()].windows(2) {
                let (a, b) = (mercator(place(w[0])) * parts, mercator(place(w[1])) * parts);
                let steps = ((b - a).length() * 2.).ceil().clamp(1., 1e4) as i32;
                for k in 0..=steps {
                    let at = a.lerp(b, f64::from(k) / f64::from(steps)).floor().as_ivec2();
                    out.extend((-1..=1).flat_map(|y| (-1..=1).map(move |x| at + IVec2::new(x, y))));
                }
            }
        }
        out
    }
    /// The bridges of a tile of the map (no smaller than a square), with what is needed to make them, and to know how high one is
    /// anywhere on it.
    pub fn region(&self, tile: [u32; 3], metres: f64) -> Self {
        let (is_in, rect) = (|s: &Square| s.map(|v| v >> (LEVEL - tile[0])) == [tile[1], tile[2]], Rect::of(tile));
        let own = self.cells.iter().filter(|(s, _)| is_in(s)).map(|(_, c)| c.rect);
        let rects: Vec<_> = own.chain([rect]).map(|r| r.wider(metres * crate::metre(rect.low.y))).collect();
        self.some(&rects, is_in)
    }
    fn some(&self, rects: &[Rect], is_in: impl Fn(&Square) -> bool) -> Self {
        let near = |r: &Rect| self.pieces(crate::degrees(r.low), crate::degrees(r.high));
        let mut pieces: Vec<usize> = rects.iter().flat_map(near).collect();
        // (a body with all that lies on it: that has its place in the square in which the body is)
        let bodies: FxHashSet<usize> = pieces.iter().filter_map(|i| self.file.pieces[*i].body).collect();
        let on = |p: &super::file::Piece| p.body.is_some_and(|b| bodies.contains(&b));
        pieces.extend(self.file.pieces.iter().enumerate().filter(|(_, p)| on(p)).map(|(i, _)| i));
        // (and what goes on from them: a chain, a carriageway)
        pieces.extend(pieces.clone().iter().filter_map(|i| self.led.get(i)).flat_map(|l| l.onto.iter().copied()));
        pieces.sort_unstable();
        pieces.dedup();
        let new: FxHashMap<usize, usize> = pieces.iter().enumerate().map(|(n, i)| (*i, n)).collect();
        let mut out = Self { file: self.file.part(&pieces), ..Default::default() };
        out.place();
        for (k, c) in &self.chains {
            if let (Some(k), Some(last), Some(before)) =
                (new.get(&(k / 2)).map(|n| n * 2 + k % 2), new.get(&c.last), new.get(&c.before))
            {
                out.chains.insert(k, Chain { last: *last, before: *before, ..*c });
            }
        }
        for (i, l) in self.led.iter().filter_map(|(i, l)| Some((*new.get(i)?, l))) {
            let onto = l.onto.iter().filter_map(|o| new.get(o).copied()).collect();
            out.led.insert(i, Led { onto, ..l.clone() });
        }
        // (a body whose pieces lie far apart may be drawn elsewhere: only what belongs to this square is)
        out.cells.retain(|k, _| is_in(k));
        out
    }
}
