//! The land round what is dug into it. The map's own knows a wall only as a slope some metres wide: before a tunnel it lies on the
//! road, behind it too low. So where something is dug the map's land is left out, and a finer one lies there: a grid of steps of
//! `STEP` of a square, cut along the walls, as high as each of them says for the land on its own side, and where nothing says
//! anything as high as the map's.
use crate::dug::{on_the_land, Ask, Corner, Heights, Layer, Maker, STONE};
use crate::line::way;
use crate::shore::Wall as Shore;
use crate::tunnel::mouth::{Mouth, INSIDE, WALL};
use crate::tunnel::{mesh::THICK, End, File, Front, Roof};
use crate::{cross, right, Frame, UP};
use glam::{DVec2, DVec3, IVec2, Vec3Swizzles as _};
use rustc_hash::{FxHashMap, FxHashSet};

/// Cells on each side of a square: 1.6 m wide.
const GRID: i32 = 256;
const CELL: f64 = 1.7;
/// Metres the land beside a hole goes with it, and what a way in leaves free beside itself.
const BESIDE: f64 = 0.5;
/// How steep a bank is that is cut, and one that is filled.
const CUT: f64 = 1.2;
const FILL: f64 = 0.6;
/// The same where land is taken away for something that stands there.
const STEEP: f64 = 6.;
/// How steep a road comes up to the map's land, and metres it has for that.
const CLIMB: f64 = 0.13;
const RUN_UP: f64 = 24.;
/// Metres beside anything within which it says something.
const REACH: f64 = 18.;
/// Metres the land differs by that nobody sees.
const SAME: f64 = 0.03;
/// Metres of one square of the map's land: so far behind a wall that is still smoothed over it.
const SMOOTH: f64 = 13.;
/// The width of what bins are.
const BIN: f64 = 12.;
/// A quay's wall: how thick it is, and how far it goes down below its foot.
const QUAY: f64 = 0.35;
const FOOT: f64 = 0.6;

/// How high the land is on a flat piece and beside it.
struct Bound {
    /// Without a dent, or only from one place to another.
    piece: Vec<DVec2>,
    /// How high it is at a place, and how much more in each direction.
    at: DVec2,
    z: f64,
    slope: DVec2,
    /// It is no lower than that, but for so many metres a metre beside it; and no higher.
    low: Option<f64>,
    up: Option<f64>,
    /// Metres beside it where that is the same as on it.
    wide: f64,
}
/// A wall's place on the ground, where no land is; and its line, over which nothing says anything of the land.
struct Wall {
    feet: Vec<DVec2>,
    line: Option<[DVec2; 2]>,
}
pub struct Ground<'a> {
    frame: Frame,
    land: &'a Heights,
    bounds: Vec<Bound>,
    walls: Vec<Wall>,
    /// Which of both are near a place.
    bins: FxHashMap<IVec2, [Vec<usize>; 2]>,
    /// What stands along the water, in the square's metres: each place's foot, and how high it is.
    quays: Vec<Vec<[DVec3; 2]>>,
}

fn nearest(piece: &[DVec2], p: DVec2) -> DVec2 {
    let n = piece.len();
    let on = |a: DVec2, b: DVec2| {
        let v = b - a;
        a + v * ((p - a).dot(v) / v.length_squared().max(1e-12)).clamp(0., 1.)
    };
    if n > 2 && is_in(piece, p) {
        return p;
    }
    let sides = (0..if n > 2 { n } else { n - 1 }).map(|i| on(piece[i], piece[(i + 1) % n]));
    sides.min_by(|a, b| a.distance_squared(p).total_cmp(&b.distance_squared(p))).unwrap_or(p)
}
fn is_in(piece: &[DVec2], p: DVec2) -> bool {
    let side = |i: usize| cross(piece[(i + 1) % piece.len()] - piece[i], p - piece[i]);
    let (mut left, mut right) = (false, false);
    for i in 0..piece.len() {
        let s = side(i);
        left |= s > 0.;
        right |= s < 0.;
    }
    !(left && right)
}
fn meets([a, b]: [DVec2; 2], [c, d]: [DVec2; 2]) -> bool {
    let (v, w) = (b - a, d - c);
    let (s, t) = (cross(v, c - a), cross(v, d - a));
    let (u, r) = (cross(w, a - c), cross(w, b - c));
    s * t < 0. && u * r < 0.
}
/// The part of a piece that is to the left of a line (`keep` 1) or to its right (-1).
fn cut(piece: &[DVec2], a: DVec2, d: DVec2, keep: f64) -> Vec<DVec2> {
    let side = |p: DVec2| cross(d, p - a) * keep;
    let mut out = Vec::with_capacity(piece.len() + 1);
    for (i, p) in piece.iter().enumerate() {
        let q = piece[(i + 1) % piece.len()];
        let (s, t) = (side(*p), side(q));
        if s >= 0. {
            out.push(*p);
        }
        if s * t < 0. {
            out.push(p.lerp(q, s / (s - t)));
        }
    }
    out
}
fn area(piece: &[DVec2]) -> f64 {
    (1..piece.len().max(1) - 1).map(|i| cross(piece[i] - piece[0], piece[i + 1] - piece[0])).sum::<f64>() / 2.
}
/// What is left of a piece without another: pieces without a dent.
fn without(piece: &[DVec2], other: &[DVec2]) -> Vec<Vec<DVec2>> {
    let turn = area(other).signum();
    let (mut rest, mut out) = (piece.to_vec(), vec![]);
    for i in 0..other.len() {
        let (a, d) = (other[i], way(other[(i + 1) % other.len()] - other[i]));
        let outside = cut(&rest, a, d, -turn);
        if outside.len() > 2 && area(&outside).abs() > 1e-4 {
            out.push(outside);
        }
        rest = cut(&rest, a, d, turn);
        if rest.len() < 3 {
            break;
        }
    }
    if rest.len() < 3 || area(&rest).abs() < 1e-4 {
        return vec![piece.to_vec()];
    }
    out
}

/// From the metres of what stands there to the square's.
struct Own {
    at: DVec2,
    scale: f64,
    sea: f64,
}
impl Own {
    fn p(&self, p: DVec2) -> DVec2 {
        self.at + p * self.scale
    }
}

impl<'a> Ground<'a> {
    pub fn new(frame: &Frame, ask: &'a Ask) -> Self {
        let file = &ask.tunnels.file;
        let mut out = Self {
            frame: *frame,
            land: &ask.land,
            bounds: vec![],
            walls: vec![],
            bins: FxHashMap::default(),
            quays: vec![],
        };
        for f in &file.fronts {
            out.front(file, f);
        }
        for r in &file.roofs {
            out.roof(file, r);
        }
        out.shores(&ask.shores.walls);
        ask.lowered.iter().for_each(|(most, ring)| out.lowered(*most, ring));
        let low_high = |all: &[DVec2]| {
            let low = all.iter().copied().fold(DVec2::INFINITY, DVec2::min) - REACH;
            (low, all.iter().copied().fold(DVec2::NEG_INFINITY, DVec2::max) + REACH)
        };
        let boxes = out.bounds.iter().map(|b| low_high(&b.piece)).map(|b| (0, b));
        let boxes: Vec<_> = boxes.chain(out.walls.iter().map(|w| (1, low_high(&w.feet)))).collect();
        for (i, (kind, (low, high))) in boxes.into_iter().enumerate() {
            let i = if kind == 0 { i } else { i - out.bounds.len() };
            for c in cells(low, high, BIN) {
                out.bins.entry(c).or_default()[kind].push(i);
            }
        }
        out
    }
    fn own(&self, place: DVec2, sea: f64) -> Own {
        Own { at: self.frame.metres(place), scale: Frame::new(place).metre / self.frame.metre, sea }
    }
    fn say(&mut self, piece: Vec<DVec2>, at: DVec3, slope: DVec2, low: Option<f64>, up: Option<f64>) {
        self.bounds.push(Bound { piece, at: at.xy(), z: at.z, slope, low, up, wide: 0. });
    }
    /// (the grid's step beside it, too: else what is right within its edge would stick out)
    fn lowered(&mut self, most: f64, ring: &[DVec2]) {
        let ring: Vec<DVec2> = ring.iter().map(|p| self.frame.metres(*p)).collect();
        let mut corners: Vec<u32> = vec![];
        earcut::Earcut::new().earcut(ring.iter().map(|p| p.to_array()), &[], &mut corners);
        for t in corners.as_chunks::<3>().0 {
            let piece: Vec<DVec2> = t.iter().map(|i| ring[*i as usize]).collect();
            let at = piece[0].extend(most);
            self.say(piece, at, DVec2::ZERO, None, Some(STEEP));
            self.bounds.last_mut().expect("it was just said").wide = CELL;
        }
    }
    fn wall(&mut self, feet: Vec<DVec2>, line: Option<[DVec2; 2]>) {
        self.walls.push(Wall { feet, line });
    }
    /// A way over open land from its end on: it comes to that no steeper than a road.
    fn run_up(&mut self, at: DVec3, out: DVec2, half: f64, has_land: bool) {
        let (p, side) = (at.xy(), right(out) * half);
        let piece = || vec![p - side, p + side, p + out * RUN_UP + side, p + out * RUN_UP - side];
        self.say(piece(), at, out * CLIMB, None, Some(CUT));
        if has_land {
            self.say(piece(), at, out * -CLIMB, Some(FILL), None);
        }
    }

    fn front(&mut self, file: &File, f: &Front) {
        let mouths = Mouth::all(file, f);
        let Some(first) = mouths.first() else { return };
        let o = self.own(f.place(), f.sea);
        let on = |v: f64, w: f64| o.p(f.right * v + f.inward() * w);
        let brow = f.brow(&mouths);
        let [left, right_end] = [brow[0].x, brow[brow.len() - 1].x];
        self.wall(
            vec![on(left, 0.), on(right_end, 0.), on(right_end, WALL), on(left, WALL)],
            Some([on(left, WALL / 2.), on(right_end, WALL / 2.)]),
        );
        let mut sides = vec![];
        for w in &file.wings[f.wings.clone()] {
            let (a, b, back) = (w.from.xy(), w.to.xy(), w.back(f, first));
            let (along, deep) = (way(b - a), back * THICK);
            let long = a.distance(b).max(0.1);
            let start = a - along * (WALL / 2.);
            let line = [start + deep / 2., b + deep / 2.].map(|p| o.p(p));
            self.wall([a, b, b + deep, a + deep].map(|p| o.p(p)).into(), Some(line));
            let (from, to) = (f.top.min(w.from.z), w.to.z);
            let slope = along * ((to - from) / long);
            let behind = [a + deep, b + deep, b + back * 1.2, a + back * 1.2].map(|p| o.p(p));
            for (low, up, off) in [(Some(FILL), None, -0.25), (None, Some(CUT), -0.05)] {
                self.say(behind.into(), o.p(a).extend(o.sea + from + off), slope, low, up);
            }
            sides.push((o.p(a), along, if cross(along, back) > 0. { -1. } else { 1. }));
        }
        for m in &mouths {
            let h = m.hole;
            // The way in, no higher than its floor and no lower.
            let start = m.line[0].xy();
            let told = h.before.xy() - start;
            let out = if told.length() > 1. { way(told) } else { -m.way };
            let long = told.length().max(2.5);
            let before = start + out * long;
            let half = m.half + BESIDE;
            let side = f.right * half;
            let mut piece: Vec<_> = [start - side, start + side, before + side, before - side].map(|p| o.p(p)).into();
            for (a, d, keep) in &sides {
                let some = cut(&piece, *a, *d, *keep);
                if some.len() > 2 {
                    piece = some;
                }
            }
            let floor = o.p(start).extend(o.sea + m.line[0].z);
            let has_land = !h.meets_bridge;
            self.say(piece, floor, out * m.slope(), has_land.then_some(FILL), Some(CUT));
            let end = o.p(before).extend(floor.z + m.slope() * long);
            self.run_up(end, out, h.wide / 2. + BESIDE, has_land);
            if m.is_free() {
                self.free(m, &o);
            } else {
                self.over(m, &o);
            }
        }
        // Behind the wall there is earth up to its top. (A tube that stands free has the slope as it is.)
        if mouths.iter().any(Mouth::is_free) {
            return;
        }
        let far = f.fill.max(1.) + WALL + 0.5;
        for w in brow.windows(2).filter(|w| w[1].x > w[0].x + 0.3) {
            let (p, q) = (w[0], w[1]);
            let slope = f.right * ((q.y - p.y) / (q.x - p.x));
            let piece = |far: f64| vec![on(p.x, WALL), on(q.x, WALL), on(q.x, far), on(p.x, far)];
            self.say(piece(far), on(p.x, 0.).extend(o.sea + p.y - 0.25), slope, Some(FILL), None);
            self.say(piece(WALL + 0.1), on(p.x, 0.).extend(o.sea + p.y - 0.05), slope, None, Some(CUT));
        }
    }
    /// The land over a tube is no lower than its ceiling.
    fn over(&mut self, m: &Mouth, o: &Own) {
        let far = m.hole.earth.clamp(SMOOTH, INSIDE);
        let half = m.hole.wide / 2. + 0.3;
        let some = m.sections(far);
        for (i, w) in some.windows(2).enumerate() {
            let (a, b) = (w[0], w[1]);
            let edge = |s: &crate::tunnel::mouth::Section, by: f64| o.p(s.p.xy() + s.right * by);
            let mut piece = vec![edge(&a, -half), edge(&a, half), edge(&b, half), edge(&b, -half)];
            if i == 0 {
                (piece[0], piece[1]) = (o.p(m.place(WALL, -m.half - 0.3)), o.p(m.place(WALL, m.half + 0.3)));
            }
            let v = (b.p - a.p).xy();
            let slope = v * ((b.p.z + b.high - a.p.z - a.high) / v.length_squared().max(0.01));
            self.say(piece, o.p(a.p.xy()).extend(o.sea + a.p.z + a.high + 0.4), slope, Some(FILL), None);
        }
    }
    /// A tube that stands before the slope: no land in it, and beside it none that covers it.
    fn free(&mut self, m: &Mouth, o: &Own) {
        let some = m.sections(m.step.min(INSIDE));
        let half = m.hole.wide / 2. + 0.4;
        for w in some.windows(2) {
            let (a, b) = (w[0], w[1]);
            let edge = |s: &crate::tunnel::mouth::Section, by: f64| o.p(s.p.xy() + s.right * by);
            let piece = vec![edge(&a, -half), edge(&a, half), edge(&b, half), edge(&b, -half)];
            let v = (b.p - a.p).xy();
            let slope = v * ((b.p.z - a.p.z) / v.length_squared().max(0.01));
            self.say(piece.clone(), o.p(a.p.xy()).extend(o.sea + a.p.z), slope, None, Some(CUT));
            self.wall(piece, None);
        }
        let Some((at, inward, wide)) = m.collar() else { return };
        let side = right(inward) * wide;
        let p = |w: f64, v: f64| o.p(at.xy() + inward * w + side * v);
        self.wall(vec![p(0., -1.), p(0., 1.), p(0.1, 1.), p(0.1, -1.)], Some([p(0.05, -1.), p(0.05, 1.)]));
        let behind = vec![p(0.1, -1.), p(0.1, 1.), p(2.5, 1.), p(2.5, -1.)];
        let top = o.sea + at.z + m.crown() + 0.2;
        self.say(behind.clone(), p(0., 0.).extend(top - 0.1), DVec2::ZERO, Some(FILL), None);
        self.say(behind, p(0., 0.).extend(top - 0.02), DVec2::ZERO, None, Some(CUT));
    }

    fn roof(&mut self, file: &File, r: &Roof) {
        let some = &file.corners[r.corners.clone()];
        let o = self.own(r.place(), r.sea);
        if some.len() < 2 {
            return;
        }
        for w in some.windows(2) {
            let (a, b) = (&w[0], &w[1]);
            let across = [a, b].map(|c| way(c.edges[1] - c.edges[0]));
            // (to the left or the right, so far beyond the edge)
            let edge = |c: usize, e: usize, by: f64| o.p([a, b][c].edges[e] + across[c] * (by * [-1., 1.][e]));
            let wide = [0, 1].map(|e| if r.is_open[e] { 0. } else { 0.3 });
            let feet = vec![edge(0, 0, wide[0]), edge(0, 1, wide[1]), edge(1, 1, wide[1]), edge(1, 0, wide[0])];
            self.wall(feet, None);
            for e in 0..2 {
                let v = b.edges[e] - a.edges[e];
                let slope = |up: f64| v * (up / v.length_squared().max(0.01));
                let beside =
                    |from: f64, to: f64| vec![edge(0, e, from), edge(1, e, from), edge(1, e, to), edge(0, e, to)];
                let at = |z: f64| o.p(a.edges[e]).extend(o.sea + a.floor + z);
                if r.is_open[e] {
                    // (the map's land has the roof as its own, and comes down from that a little outside of the edge)
                    let climbs = slope(b.floor - a.floor);
                    self.say(beside(0.05, 2.), at(-0.1), climbs, None, Some(0.25));
                    if let Some(high) = a.beside[e] {
                        self.say(beside(0.05, 2.), at(high.min(0.) - 0.1), climbs, Some(FILL), None);
                    }
                } else {
                    self.walls.push(Wall { feet: vec![], line: Some([edge(0, e, 0.15), edge(1, e, 0.15)]) });
                    let climbs = slope(b.floor + b.up[e] - a.floor - a.up[e]);
                    self.say(beside(0.3, 1.), at(a.up[e] - 0.15), climbs, Some(FILL), None);
                    self.say(beside(0.3, 0.4), at(a.up[e] - 0.05), climbs, None, Some(CUT));
                }
            }
        }
        let last = some.len() - 1;
        for (c, next, end) in [(0, 1, r.ends[0]), (last, last - 1, r.ends[1])] {
            if end == End::Open {
                let (c, out) = (&some[c], way(some[c].middle() - some[next].middle()));
                let half = c.edges[0].distance(c.edges[1]) / 2.;
                self.run_up(o.p(c.middle()).extend(o.sea + c.floor), out, half, true);
            }
        }
    }

    fn shores(&mut self, walls: &[Shore]) {
        // (in one, where one goes on from the other)
        let mut lines: Vec<(Vec<_>, bool)> = vec![];
        for w in walls {
            match lines.last_mut() {
                Some((line, is_dry))
                    if *is_dry == w.is_dry
                        && line.last().is_some_and(|p: &crate::shore::Point| p.at() == w.points[0].at()) =>
                {
                    line.extend(&w.points[1..]);
                }
                _ => lines.push((w.points.clone(), w.is_dry)),
            }
        }
        for (line, is_dry) in lines {
            let at: Vec<DVec2> = line
                .iter()
                .map(|p| {
                    let v = (p.at() - self.frame.at) / self.frame.metre;
                    DVec2::new(v.x, -v.y)
                })
                .collect();
            let sides: Vec<DVec2> = at.windows(2).map(|w| right(way(w[1] - w[0]))).collect();
            // (to the right at each place, so that both sides that meet there are as far away)
            let turned = |i: usize| {
                let (a, b) = (sides[i.saturating_sub(1)], sides[i.min(sides.len() - 1)]);
                let v = way(a + b);
                v / v.dot(b).max(0.4)
            };
            let across: Vec<DVec2> = (0..at.len()).map(turned).collect();
            let place = |i: usize, by: f64| at[i] + across[i] * by;
            // (another land than the one it was measured in: better none)
            let fits: Vec<bool> = line
                .iter()
                .enumerate()
                .map(|(i, p)| {
                    let z = |by: f64| self.map(place(i, by));
                    let (foot, head) = (f64::from(p.level), f64::from(p.level + p.high));
                    z(0.) < head + 2. && z(0.) > foot - 1.5 && z(f64::from(p.land) + 1.) > foot
                })
                .collect();
            let mut quay: Vec<[DVec3; 2]> = vec![];
            for i in 0..at.len() - 1 {
                if !fits[i] || !fits[i + 1] {
                    self.quays.extend((quay.len() > 1).then(|| std::mem::take(&mut quay)));
                    quay.clear();
                    continue;
                }
                let (p, q) = (line[i], line[i + 1]);
                let mean = |a: f32, b: f32| f64::from(a + b) / 2.;
                let band =
                    |from: f64, to: f64| vec![place(i, from), place(i + 1, from), place(i + 1, to), place(i, to)];
                self.wall(band(0., QUAY), Some([place(i, QUAY / 2.), place(i + 1, QUAY / 2.)]));
                let v = at[i + 1] - at[i];
                let slope = |a: f32, b: f32| v * (f64::from(b - a) / v.length_squared().max(0.01));
                let foot = at[i].extend(p.level.into());
                let fore = mean(p.water, q.water).min(if is_dry { 2.2 } else { 8. });
                self.say(band(0., -fore), foot, slope(p.level, q.level), Some(1.), Some(0.4));
                let head = at[i].extend(f64::from(p.level + p.high) - 0.03);
                let climbs = slope(p.level + p.high, q.level + q.high);
                self.say(band(QUAY, mean(p.land, q.land).max(0.6)), head, climbs, Some(FILL), Some(CUT));
                let one = |i: usize| {
                    let foot = at[i].extend(line[i].level.into());
                    [foot, foot + UP * f64::from(line[i].high)]
                };
                if quay.is_empty() {
                    quay.push(one(i));
                }
                quay.push(one(i + 1));
            }
            self.quays.extend((quay.len() > 1).then_some(quay));
        }
    }
    /// The walls of the quays whose middle is in the square.
    pub fn quays(&self, to: &mut Maker, half: f64) {
        for w in self.quays.iter().flat_map(|q| q.windows(2)) {
            let ([a, ah], [b, bh]) = (w[0], w[1]);
            let middle = (a + b).xy() / 2.;
            if !(-half..half).contains(&middle.x) || !(-half..half).contains(&middle.y) {
                continue;
            }
            let side = right(way((b - a).xy())).extend(0.);
            let (down, back) = (UP * -FOOT, side * (QUAY + 0.05));
            to.wall([a + down, b + down, bh, ah], -side, -FOOT);
            let high = ah.z - a.z;
            let top = [ah, bh, bh + back, ah + back].map(|p| Corner::new(p, UP, STONE, high));
            to.add(top);
        }
    }

    /// How high the map's land is.
    fn map(&self, p: DVec2) -> f64 {
        self.land.height(self.frame.mercator(p))
    }
    /// How high the land is at a place, for who stands there.
    fn height(&self, p: DVec2) -> f64 {
        let land = self.map(p);
        let Some([bounds, walls]) = self.bins.get(&bin(p)) else { return land };
        let (mut low, mut up) = (f64::NEG_INFINITY, f64::INFINITY);
        for b in bounds.iter().map(|i| &self.bounds[*i]) {
            let n = nearest(&b.piece, p);
            let away = n.distance(p);
            if away > REACH {
                continue;
            }
            let z = b.z + (n - b.at).dot(b.slope);
            let (l, u) = (
                b.low.map_or(f64::NEG_INFINITY, |k| z - k * away),
                b.up.map_or(f64::INFINITY, |k| z + k * (away - b.wide).max(0.)),
            );
            // (what would change nothing need not be asked for walls)
            let is_told = l > low.max(land) || u < up;
            let hides = |w: &usize| self.walls[*w].line.is_some_and(|line| meets([p, n], line));
            if !is_told || walls.iter().any(hides) {
                continue;
            }
            (low, up) = (low.max(l), up.min(u));
        }
        land.max(low).min(up)
    }
}
fn bin(p: DVec2) -> IVec2 {
    (p / BIN).floor().as_ivec2()
}
fn cells(low: DVec2, high: DVec2, wide: f64) -> impl Iterator<Item = IVec2> {
    let (low, high) = ((low / wide).floor().as_ivec2(), (high / wide).floor().as_ivec2());
    (low.y..=high.y).flat_map(move |y| (low.x..=high.x).map(move |x| IVec2::new(x, y)))
}

/// Lays the land. - Returns: where the map's own goes, as triangles
pub fn lay(g: &Ground, to: &mut Maker, half: f64) -> Vec<Vec<[f32; 2]>> {
    let step = 2. * half / f64::from(GRID);
    let place = |c: IVec2| DVec2::new(f64::from(c.x) * step - half, f64::from(c.y) * step - half);
    let square = [IVec2::new(0, 0), IVec2::new(1, 0), IVec2::new(1, 1), IVec2::new(0, 1)];
    // (one more all round: what overlaps the map's land)
    let all = |low: DVec2, high: DVec2| {
        let at = |p: DVec2| ((p + half) / step).clamp(DVec2::splat(-1.), DVec2::splat(f64::from(GRID)));
        cells(at(low), at(high), 1.)
    };
    let ends = |piece: &[DVec2], room: f64| {
        let low = piece.iter().copied().fold(DVec2::INFINITY, DVec2::min) - room;
        (low, piece.iter().copied().fold(DVec2::NEG_INFINITY, DVec2::max) + room)
    };
    let is_far = |(low, high): (DVec2, DVec2)| {
        let room = half + step;
        low.x > room || low.y > room || high.x < -room || high.y < -room
    };
    let mut touched: FxHashSet<IVec2> = FxHashSet::default();
    for b in &g.bounds {
        let ends = ends(&b.piece, REACH);
        if !is_far(ends) {
            touched.extend(all(ends.0, ends.1));
        }
    }
    // How high each corner of a cell is, where that is not the map's land's.
    let mut heights: FxHashMap<IVec2, Option<f64>> = FxHashMap::default();
    let mut new = |c: IVec2| {
        *heights.entry(c).or_insert_with(|| {
            let (p, z) = (place(c), g.height(place(c)));
            ((z - g.map(p)).abs() > SAME).then_some(z)
        })
    };
    let mut cut_by: FxHashMap<IVec2, Vec<usize>> = FxHashMap::default();
    for (i, w) in g.walls.iter().enumerate().filter(|(_, w)| !w.feet.is_empty()) {
        let (low, high) = ends(&w.feet, 0.);
        if is_far((low, high)) {
            continue;
        }
        for c in all(low, high) {
            let own = square.map(|s| place(c + s));
            let rest = without(&own, &w.feet);
            if rest.len() != 1 || rest[0].len() != 4 || rest[0] != own {
                cut_by.entry(c).or_default().push(i);
            }
        }
    }
    let mut dug: Vec<IVec2> = cut_by.keys().copied().collect();
    dug.extend(touched.iter().filter(|c| !cut_by.contains_key(*c) && square.iter().any(|s| new(**c + *s).is_some())));
    dug.sort_unstable_by_key(|c| (c.y, c.x));
    let is_dug: FxHashSet<IVec2> = dug.iter().copied().collect();

    to.layer = Layer::Laid;
    let mut corners: FxHashMap<IVec2, u32> = FxHashMap::default();
    let mut height = |c: IVec2| new(c).unwrap_or_else(|| g.map(place(c)));
    let mut lay = |to: &mut Maker, c: IVec2, height: &mut dyn FnMut(IVec2) -> f64| {
        let four = square.map(|s| {
            let c = c + s;
            *corners.entry(c).or_insert_with(|| to.put(on_the_land(place(c).extend(height(c)))))
        });
        to.joined(&four);
    };
    let mut ring: FxHashSet<IVec2> = FxHashSet::default();
    for &c in &dug {
        for y in -1..=1 {
            ring.extend((-1..=1).map(|x| c + IVec2::new(x, y)).filter(|n| !is_dug.contains(n)));
        }
        match cut_by.get(&c) {
            None => lay(to, c, &mut height),
            Some(walls) => {
                let own = square.map(|s| (place(c + s), height(c + s)));
                pieces(g, to, own, walls);
            }
        }
    }
    let mut ring: Vec<_> = ring.into_iter().collect();
    ring.sort_unstable_by_key(|c| (c.y, c.x));
    ring.into_iter().for_each(|c| lay(to, c, &mut height));

    // (row by row, many in one)
    let mut rows: Vec<(IVec2, i32)> = vec![];
    for &c in dug.iter().filter(|c| c.min_element() >= 0 && c.max_element() < GRID) {
        match rows.last_mut() {
            Some((from, long)) if from.y == c.y && from.x + *long == c.x => *long += 1,
            _ => rows.push((c, 1)),
        }
    }
    let mut holes: FxHashMap<IVec2, Vec<[f32; 2]>> = FxHashMap::default();
    for (c, long) in rows {
        let (a, b) = (place(c).as_vec2(), place(c + IVec2::new(long, 1)).as_vec2());
        let four = [[a.x, a.y], [b.x, a.y], [b.x, b.y], [a.x, b.y]];
        holes.entry(c / 32).or_default().extend([0, 1, 2, 0, 2, 3].map(|i: usize| four[i]));
    }
    holes.into_values().collect()
}

/// A cell that walls go through: what is left of it beside them.
fn pieces(g: &Ground, to: &mut Maker, own: [(DVec2, f64); 4], walls: &[usize]) {
    let mut all = vec![own.map(|o| o.0).to_vec()];
    for w in walls {
        all = all.iter().flat_map(|p| without(p, &g.walls[*w].feet)).collect();
    }
    let (low, high) = (own[0].0, own[2].0);
    let is_edge = |p: DVec2, q: DVec2| {
        [(p.x, q.x, low.x), (p.x, q.x, high.x), (p.y, q.y, low.y), (p.y, q.y, high.y)]
            .iter()
            .any(|(p, q, e)| (p - e).abs() < 1e-6 && (q - e).abs() < 1e-6)
    };
    for piece in all.iter().filter(|p| p.len() > 2 && area(p).abs() > 1e-3) {
        let middle = piece.iter().sum::<DVec2>() / piece.len() as f64;
        let high = |p: &DVec2| {
            // (a corner of the cell is as high as for those beside it; one on a wall as it is on this side of that)
            let same = own.iter().find(|o| o.0.distance_squared(*p) < 1e-9);
            let is_on_a_wall = || walls.iter().any(|w| nearest(&g.walls[*w].feet, *p).distance(*p) < 0.01);
            match same {
                Some(o) if !is_on_a_wall() => o.1,
                _ => g.height(*p + way(middle - *p) * 0.03_f64.min(p.distance(middle))),
            }
        };
        let corners: Vec<(DVec3, u32)> = piece
            .iter()
            .map(|p| {
                let p = p.extend(high(p));
                (p, to.put(on_the_land(p)))
            })
            .collect();
        to.joined(&corners.iter().map(|c| c.1).collect::<Vec<_>>());
        // (its neighbours have fewer corners along the edge between them, or others: no gap is left there)
        for i in 0..corners.len() {
            let (a, b) = (corners[i], corners[(i + 1) % corners.len()]);
            if is_edge(a.0.xy(), b.0.xy()) {
                let [c, d] = [b, a].map(|c| to.put(on_the_land(c.0 - UP * 0.4)));
                to.joined(&[a.1, b.1, c, d]);
            }
        }
    }
}
