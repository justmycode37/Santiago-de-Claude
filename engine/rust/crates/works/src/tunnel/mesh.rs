//! What is built at the mouths of tunnels: the front, the walls that hold the slope beside the way in, the first metres of the tube
//! with what runs in it; and the galleries, a roof, a wall to the slope, and pillars where one looks out.
//!
//! Known are the place, the height, the direction and how wide the way is, and how high the land stands behind the front (`File`).
//! The rest is as plain as that: a wall with a coping, a round opening or a box, a tube one looks into until it is dark.
use super::file::{Corner as Edge, End, File, Front, Roof, Way, Wing};
use super::mouth::{height, opening, Mouth, INSIDE, WALL};
use crate::dug::{Corner, Layer, Maker, EARTH, INNER, LINING, ROOF, STONE};
use crate::line::way;
use crate::{right, UP};
use glam::{DVec2, DVec3, Vec3Swizzles as _};

/// Metres a front reaches over the land behind it, for no line of light to be left along the coping.
pub const LAP: f64 = 0.06;
/// How thick a wall beside the way in is.
pub const THICK: f64 = 0.4;
/// Metres a front's wall goes down below the floor of its openings, and the floor of a tube at the front: the land before that may
/// lie lower, by a metre where a wide road leans to one side.
const FOOT: f64 = 1.6;
/// The same where a bridge ends before one: there the land lies as low as the bridge is high, and one looked through below the wall.
const ABUTMENT: f64 = 16.;
/// How far behind the front that end of the floor stands, and how far it is from whoever looks past the end of the front's wall.
const END: f64 = 1.;
const HIDDEN: f64 = 0.7;
/// How far in the first of a tube counts as: what is less than nothing is in daylight.
const BEGINS: f64 = 0.4;
/// Metres beside a lower way in the land is as low as that.
const BESIDE: f64 = 3.;

/// What goes into the fronts in and round the square, for the walls of the others: from some metres before the front to where one
/// sees no further, half as wide as it is, and how high at each place. In the square's metres, and above the sea.
struct Passing {
    front: usize,
    line: Vec<DVec3>,
    half: f64,
    high: Vec<f64>,
    /// The box round all of it that says something about a wall.
    low: DVec2,
    top: DVec2,
}
/// A part of a wall, as shares of it from its one end to the other, how far down it goes at both, and whether no tube is under it.
#[derive(Clone, Copy)]
struct Foot {
    from: f64,
    to: f64,
    low: DVec2,
    is_usual: bool,
}

fn normal(v: DVec3) -> DVec3 {
    v.try_normalize().unwrap_or(UP)
}
/// The front's wall goes down as far everywhere if a bridge ends before one of its openings. The walls beside the way do not:
/// further out there is a bridge or nothing under the road, and they would hang there as a curtain.
fn depth(mouths: &[Mouth]) -> f64 {
    if mouths.iter().any(|m| m.hole.meets_bridge) {
        ABUTMENT
    } else {
        FOOT
    }
}

/// The fronts and the galleries of a file, into triangles.
pub struct Tunnels<'a, 'm> {
    file: &'a File,
    passing: Vec<Passing>,
    to: &'m mut Maker,
}
impl<'a, 'm> Tunnels<'a, 'm> {
    pub fn new(file: &'a File, to: &'m mut Maker) -> Self {
        let mut passing = vec![];
        for (i, f) in file.fronts.iter().enumerate() {
            to.stand(f.place(), f.sea);
            for m in Mouth::all(file, f) {
                let some = m.sections(INSIDE);
                let before = m.line[0] - m.way.extend(0.) * 6.;
                let line: Vec<_> =
                    std::iter::once(before).chain(some.iter().map(|s| s.p)).map(|p| to.placed(p)).collect();
                let room = m.hole.wide / 2. + BESIDE;
                let low = line.iter().map(|p| p.xy()).reduce(DVec2::min).unwrap_or_default() - room;
                let top = line.iter().map(|p| p.xy()).reduce(DVec2::max).unwrap_or_default() + room;
                let high = std::iter::once(m.hole.high).chain(some.iter().map(|s| s.high)).collect();
                passing.push(Passing { front: i, line, half: m.hole.wide / 2., high, low, top });
            }
        }
        Self { file, passing, to }
    }

    pub fn layer(&mut self, layer: Layer) {
        self.to.layer = layer;
    }

    /// How far down the wall of a front goes between two places, where it is `foot` below its floor elsewhere: as far below a way
    /// that goes in lower right beside it, since the land there is as low as that. And not down into a tube that passes under it:
    /// there it would hang from the ceiling. That only as far as the tube reaches, for beside it the land before the wall may lie
    /// lower; but for a lower way all of it goes down: nobody sees what is too deep, and the land beside such a way rises as it
    /// likes.
    /// - `floor`: at the two places
    fn feet(&self, i: usize, [a, b]: [DVec2; 2], floor: DVec2, foot: f64) -> Vec<Foot> {
        /// What passes there, piece by piece: how far along that and to its right a share of the wall is, and how high it and its
        /// ceiling are there: at the wall's first place, and how much more at the other.
        struct Piece {
            along: DVec2,
            beside: DVec2,
            z: DVec2,
            top: DVec2,
            long: f64,
            half: f64,
            is_before: bool,
        }
        let sea = self.to.placed(DVec3::ZERO).z;
        let floor = floor + sea;
        let (p, q) = (self.to.placed(a.extend(0.)).xy(), self.to.placed(b.extend(0.)).xy());
        let way = q - p;
        let (low, high) = (p.min(q), p.max(q));
        let (mut some, mut cuts): (Vec<Piece>, Vec<f64>) = (vec![], vec![0., 1.]);
        let near = |w: &&Passing| w.front != i && w.low.cmple(high).all() && w.top.cmpge(low).all();
        for w in self.passing.iter().filter(near) {
            for (k, s) in w.line.windows(2).enumerate() {
                let (s, e) = (s[0], s[1]);
                let long = s.xy().distance(e.xy());
                if long <= 0.01 {
                    continue;
                }
                let d = (e - s).xy() / long;
                let (r, off) = (right(d), p - s.xy());
                let up = (e.z - s.z) / long;
                let over = up + (w.high[k + 1] - w.high[k]) / long;
                let along = DVec2::new(off.dot(d), way.dot(d));
                let beside = DVec2::new(off.dot(r), way.dot(r));
                let sides = if k == 0 { vec![w.half, w.half + BESIDE] } else { vec![w.half + 0.1] };
                let sides: Vec<f64> = sides.into_iter().flat_map(|v| [-v, v]).collect();
                for (v, ends) in [(along, vec![0., long]), (beside, sides)] {
                    if v.y.abs() > 1e-6 {
                        cuts.extend(ends.into_iter().map(|e| (e - v.x) / v.y));
                    }
                }
                some.push(Piece {
                    along,
                    beside,
                    z: DVec2::new(s.z + along.x * up, along.y * up),
                    top: DVec2::new(s.z + w.high[k] + along.x * over, along.y * over),
                    long,
                    half: w.half,
                    is_before: k == 0,
                });
            }
        }
        let shortest = 0.02 / way.length().max(0.02);
        cuts.retain(|c| *c == 1. || *c > shortest && *c < 1. - shortest);
        cuts.sort_by(f64::total_cmp);
        let (mut out, mut from, mut least): (Vec<Foot>, f64, f64) = (vec![], 0., f64::INFINITY);
        for to in cuts {
            if to != 1. && to <= from + shortest {
                continue;
            }
            let (middle, ends) = ((from + to) / 2., DVec2::new(from, to));
            let own = floor.x + (floor.y - floor.x) * ends;
            let there = (own.x + own.y) / 2.;
            let mut ceiling: Option<DVec2> = None;
            for w in some.iter().filter(|w| (0. ..=w.long).contains(&(w.along.x + w.along.y * middle))) {
                let beside = (w.beside.x + w.beside.y * middle).abs();
                let (z, top) = (w.z.x + w.z.y * ends, w.top.x + 0.05 + w.top.y * ends);
                if w.is_before {
                    if beside > w.half && beside < w.half + BESIDE && (z.x + z.y) / 2. > there - 6. {
                        least = least.min(z.min_element() - FOOT);
                    }
                } else if beside < w.half + 0.1 && (top.x + top.y) / 2. < there + 0.35 {
                    ceiling = Some(ceiling.map_or(top, |c| c.max(top)));
                }
            }
            // (no higher than right below its own floor, where a crown comes up to that)
            let low = ceiling.map_or(own - foot, |c| c.min(own - 0.1).max(own - foot));
            match out.last_mut().filter(|l| ceiling.is_none() && l.is_usual) {
                Some(last) => (last.to, last.low.y) = (to, low.y),
                None => out.push(Foot { from, to, low, is_usual: ceiling.is_none() }),
            }
            from = to;
        }
        for k in &mut out {
            k.low = if k.is_usual { k.low.min(DVec2::splat(least)) } else { k.low } - sea;
        }
        out
    }

    pub fn front(&mut self, i: usize) {
        let (file, f) = (self.file, &self.file.fronts[i]);
        let mouths = Mouth::all(file, f);
        let Some(first) = mouths.first() else { return };
        self.to.stand(f.place(), f.sea);
        let foot = depth(&mouths);
        self.face(f, i, &mouths);
        for w in &file.wings[f.wings.clone()] {
            self.wing(f, i, w, first);
        }
        for (k, m) in mouths.iter().enumerate() {
            // (as deep as the front's wall right beside it, and as much more as it stands further in, or one would look through below it)
            let floor = m.line[0].z;
            let ends = [(m.middle - m.half - 3.).max(-f.ends[0]), (m.middle + m.half + 3.).min(f.ends[1])];
            let under = ends.map(|e| self.feet(i, [f.right * m.middle, f.right * e], DVec2::splat(floor), foot));
            let low = under.iter().flatten().filter(|u| u.is_usual).map(|u| u.low.min_element()).reduce(f64::min);
            // (behind the wall between two openings each has one half)
            let gap = |a: &Mouth, b: &Mouth| (b.middle - b.half - a.middle - a.half) / 2.;
            let room = [
                if k > 0 { gap(&mouths[k - 1], m) } else { f64::INFINITY },
                mouths.get(k + 1).map_or(f64::INFINITY, |next| gap(m, next)),
            ];
            self.tube(m, i, floor - low.unwrap_or(floor - foot) + END, room);
            if m.is_free() {
                self.shell(m);
            }
        }
    }

    /// The wall itself: upright strips from edge to edge, those over an opening above it.
    fn face(&mut self, f: &Front, i: usize, mouths: &[Mouth]) {
        struct Strip {
            from: f64,
            to: f64,
            low: DVec2,
            is_over: bool,
        }
        let line = f.brow(mouths);
        let floor = mouths.iter().map(|m| m.line[0].z).fold(f64::INFINITY, f64::min);
        let deep = depth(mouths);
        // Of each opening on the wall: its outline, from left to right.
        let outline = |m: &Mouth| -> Vec<DVec2> {
            opening(m.hole, 0.).iter().map(|p| DVec2::new(m.middle + p.x / m.share, m.line[0].z + p.y)).collect()
        };
        let holes: Vec<Vec<DVec2>> = mouths.iter().map(outline).collect();
        let (mut strips, mut at) = (vec![], line[0].x);
        let solid = |strips: &mut Vec<Strip>, at: &mut f64, to: f64| {
            let between = line.iter().map(|p| p.x).filter(|x| *x > *at + 0.01 && *x < to - 0.01);
            let cuts: Vec<f64> = std::iter::once(*at).chain(between).chain([to]).collect();
            for w in cuts.windows(2).filter(|w| w[1] > w[0] + 0.01) {
                let (p, long) = (w[0], w[1] - w[0]);
                let feet = self.feet(i, [f.right * p, f.right * w[1]], DVec2::splat(floor), deep);
                strips.extend(feet.iter().map(|s| Strip {
                    from: p + long * s.from,
                    to: p + long * s.to,
                    low: s.low,
                    is_over: false,
                }));
            }
            *at = at.max(to);
        };
        for h in &holes {
            solid(&mut strips, &mut at, h[0].x);
            for w in h.windows(2).filter(|w| w[1].x > w[0].x + 0.001) {
                strips.push(Strip { from: w[0].x, to: w[1].x, low: DVec2::new(w[0].y, w[1].y), is_over: true });
            }
            at = at.max(h[h.len() - 1].x);
        }
        solid(&mut strips, &mut at, line[line.len() - 1].x);

        let place = |v: f64, w: f64, z: f64| (f.right * v + f.inward() * w).extend(z);
        let (out, side) = (-f.inward().extend(0.), f.right.extend(0.));
        // The coping: it stands out a little, so that the wall ends in a shadow.
        let (wall, brim, thick) = (WALL + LAP, 0.14, 0.38);
        for s in &strips {
            let (a, b, low) = (s.from, s.to, s.low);
            let (l, r) = (height(&line, a), height(&line, b));
            self.to.quad(
                [place(a, 0., low.x), place(b, 0., low.y), place(b, 0., r - thick), place(a, 0., l - thick)],
                out,
            );
            self.to.quad([place(a, wall, low.x), place(b, wall, low.y), place(b, wall, r), place(a, wall, l)], -out);
        }
        // (and below an opening, where the land is far lower: from so deep on that it is never drawn before the way in)
        for (m, h) in mouths.iter().zip(&holes).filter(|_| deep > FOOT) {
            let (from, to, sill) = (h[0].x, h[h.len() - 1].x, m.line[0].z - END);
            for s in self.feet(i, [f.right * from, f.right * to], DVec2::splat(floor), deep) {
                if s.low.max_element() < sill {
                    let (a, b) = (from + (to - from) * s.from, from + (to - from) * s.to);
                    self.to.quad(
                        [place(a, 0., s.low.x), place(b, 0., s.low.y), place(b, 0., sill), place(a, 0., sill)],
                        out,
                    );
                }
            }
        }
        for w in line.windows(2) {
            let (p, q) = (w[0], w[1]);
            let (pd, qd) = (p.y - thick, q.y - thick);
            self.to.quad(
                [place(p.x, -brim, pd), place(q.x, -brim, qd), place(q.x, -brim, q.y), place(p.x, -brim, p.y)],
                out,
            );
            self.to.quad([place(p.x, -brim, pd), place(q.x, -brim, qd), place(q.x, 0., qd), place(p.x, 0., pd)], -UP);
            self.to.quad(
                [place(p.x, -brim, p.y), place(q.x, -brim, q.y), place(q.x, wall, q.y), place(p.x, wall, p.y)],
                UP,
            );
        }
        // (as far down as the wall there; where it ends at an opening's edge that is over the opening)
        let foot = |s: Option<&Strip>, low: fn(&Strip) -> f64| s.filter(|s| !s.is_over).map_or(floor - deep, low);
        for (e, n, foot) in [
            (line[0], -side, foot(strips.first(), |s| s.low.x)),
            (line[line.len() - 1], side, foot(strips.last(), |s| s.low.y)),
        ] {
            self.to.quad([place(e.x, 0., foot), place(e.x, wall, foot), place(e.x, wall, e.y), place(e.x, 0., e.y)], n);
            let d = e.y - thick;
            self.to.quad([place(e.x, -brim, d), place(e.x, 0., d), place(e.x, 0., e.y), place(e.x, -brim, e.y)], n);
        }
    }

    /// A wall beside the way in: its face to the road, its top, its end and its back.
    fn wing(&mut self, f: &Front, i: usize, w: &Wing, m: &Mouth) {
        let (a, b) = (w.from.xy(), w.to.xy());
        let (along, back) = (way(b - a), w.back(f, m));
        let start = m.line[0].xy();
        let floor = |p: DVec2| m.line[0].z + m.slope() * p.distance(start);
        let feet = self.feet(i, [a, b], DVec2::new(floor(a), floor(b)), FOOT);
        let (af, bf) = (feet[0].low.x, feet[feet.len() - 1].low.y);
        let (at, bt) = ((af + 1.).max(f.top.min(w.from.z)), (bf + 1.).max(w.to.z));
        let (n, deep) = (back.extend(0.), back * THICK);
        for s in &feet {
            let (l, r) = (a.lerp(b, s.from), a.lerp(b, s.to));
            let top = at + (bt - at) * DVec2::new(s.from, s.to);
            let low = s.low.min(top - 0.1);
            let face = [l.extend(low.x), r.extend(low.y), r.extend(top.y), l.extend(top.x)];
            self.to.wall(face, -n, low.x - floor(a));
            self.to.quad(face.map(|p| p + deep.extend(0.)), n);
        }
        let (ab, bb) = (a + deep, b + deep);
        let up = normal((along * (at - bt)).extend(a.distance(b)));
        self.to.quad([a.extend(at), b.extend(bt), bb.extend(bt), ab.extend(at)], up);
        self.to.quad([b.extend(bf), bb.extend(bf), bb.extend(bt), b.extend(bt)], along.extend(0.));
    }

    /// - `foot`: how far its floor goes down at the front, but for where another tube passes under it
    /// - `room`: how far that may reach past the opening's edge to the left and to the right
    fn tube(&mut self, m: &Mouth, i: usize, foot: f64, room: [f64; 2]) {
        let (some, h) = (m.sections(INSIDE), m.hole);
        let Some(end) = some.last().copied() else { return };
        let (ring, half) = (opening(h, 0.), h.wide / 2.);
        // (one that is not deep, since the land over it is not known to be, gets dark all the sooner)
        let faster = if h.is_through { 1. } else { (INSIDE / end.along).max(1.) };
        let at = |s: &crate::tunnel::mouth::Section, p: DVec2| s.p + (s.right * p.x).extend(p.y * s.high / h.high);
        // The lining. Round it is one face, a box has three.
        for w in some.windows(2) {
            let (a, b) = (&w[0], &w[1]);
            for k in 1..ring.len() {
                // The face's own way, by which it is seen from inside only: behind a front that is askew, and where the ceiling comes
                // down, a wall does not go as the tube's middle does.
                let u = ring[k] - ring[k - 1];
                let flat = way(DVec2::new(u.y, -u.x));
                let about = (a.across * flat.x).extend(flat.y);
                let over = (at(b, ring[k]) - at(a, ring[k - 1])).cross(at(a, ring[k]) - at(b, ring[k - 1]));
                let face = match over.length() {
                    l if l < 1e-6 => about,
                    l if over.dot(about) < 0. => over / -l,
                    l => over / l,
                };
                let corner = |s: &super::mouth::Section, i: usize| {
                    let u = if h.is_arch { ring[(i + 1).min(ring.len() - 1)] - ring[i.saturating_sub(1)] } else { u };
                    let n = way(DVec2::new(u.y, -u.x));
                    Corner {
                        n: (s.across * n.x).extend(n.y),
                        face: Some(face),
                        ..Corner::new(at(s, ring[i]), UP, LINING | INNER, BEGINS + s.along * faster)
                    }
                };
                self.to.add([corner(a, k - 1), corner(b, k - 1), corner(b, k), corner(a, k)]);
            }
        }
        // What runs in it: each track has its own middle.
        let mut lines = self.file.tracks[h.tracks.clone()].to_vec();
        lines.sort_by(f64::total_cmp);
        if !h.way.is_rail() || lines.is_empty() {
            lines = vec![0.];
        }
        let (tone, edge) = (h.way as u8 | INNER, if h.way.is_rail() { h.wide } else { (half - 0.7).max(0.5) });
        for (k, &t) in lines.iter().enumerate() {
            let is_last = k == lines.len() - 1;
            let from = if k == 0 { -half } else { (lines[k - 1] + t) / 2. };
            let to = if is_last { half } else { (t + lines[k + 1]) / 2. };
            if to <= from + 0.05 {
                continue;
            }
            for w in some.windows(2) {
                // (ballast lies from wall to wall)
                let corner = |s: &super::mouth::Section, v: f64| Corner {
                    beside: v - t,
                    edge,
                    ..Corner::new(s.p + (s.right * v).extend(0.08), UP, tone, BEGINS + s.along * faster)
                };
                let (a, b) = (&w[0], &w[1]);
                self.to.add([corner(a, from), corner(a, to), corner(b, to), corner(b, from)]);
            }
            // A little behind the front it goes down: one would look through below it, where the land before it lies lower. It is as
            // light as the way out there, and wider than the floor, for whoever looks in from the side. (Further in where the wall
            // beside it is short, or it stood in the grass beside that.)
            let beside = m.walls().map(|w| w - m.half);
            let far = END + (HIDDEN - beside[0].min(beside[1])).max(0.);
            let more = [0, 1].map(|e| (beside[e] - HIDDEN).min(room[e]).clamp(0., 0.6));
            let l = from / m.share - if k == 0 { more[0] } else { 0. };
            let r = to / m.share + if is_last { more[1] } else { 0. };
            let floor = some[0].p.z + m.rise() * far / m.share;
            let place = |v: f64| m.place(0., v) + m.front.inward() * far;
            let lip = |v: f64, z: f64| Corner {
                beside: v * m.share - t,
                edge,
                ..Corner::new(place(v).extend(z), UP, tone, -0.5)
            };
            for s in self.feet(i, [place(l), place(r)], DVec2::splat(floor), foot) {
                let (a, b) = (l + (r - l) * s.from, l + (r - l) * s.to);
                self.to.add([lip(a, s.low.x), lip(b, s.low.y), lip(b, floor + 0.05), lip(a, floor + 0.05)]);
            }
        }
        // Where it ends, for whoever looks in, it is dark.
        if !h.is_through {
            let n = -way(end.right.perp()).extend(0.);
            let corner = |p: &DVec2| Corner {
                face: Some(n),
                ..Corner::new(at(&end, *p), n, LINING | INNER, BEGINS + end.along * faster)
            };
            for k in 1..ring.len() - 1 {
                self.to.triangle([&ring[0], &ring[k], &ring[k + 1]].map(corner));
            }
        }
    }

    /// The outside of a tube that stands free, up to where the slope takes it in.
    fn shell(&mut self, m: &Mouth) {
        let some = m.sections(m.step.min(INSIDE) + 1.5 + m.half * m.lean.abs() * m.share);
        let ring = opening(m.hole, 0.5);
        for w in some.windows(2) {
            for k in 1..ring.len() {
                let corner = |s: &super::mouth::Section, i: usize| {
                    let (a, b) =
                        if m.hole.is_arch { (i.saturating_sub(1), (i + 1).min(ring.len() - 1)) } else { (k - 1, k) };
                    let u = ring[b] - ring[a];
                    let n = way(DVec2::new(-u.y, u.x));
                    let low = if i == 0 || i == ring.len() - 1 { -0.7 } else { 0. };
                    let p = s.p + (s.right * ring[i].x).extend(ring[i].y * s.high / m.hole.high + low);
                    Corner::new(p, (s.across * n.x).extend(n.y), STONE, ring[i].y + low)
                };
                self.to.add([corner(&w[0], k - 1), corner(&w[1], k - 1), corner(&w[1], k), corner(&w[0], k)]);
            }
        }
        // Where it goes into the slope the land is left out across its whole width: the slope between that and the tube. (Straight
        // across its line, as the land is cut there, however askew the front is and however the tube bends.)
        let Some((at, inward, wide)) = m.collar() else { return };
        let (across, top, n) = (right(inward), m.crown() + 0.2, -inward.extend(0.));
        let mut line = vec![DVec2::new(-wide, -0.7), DVec2::new(ring[0].x, -0.7)];
        line.extend(&ring);
        line.extend([DVec2::new(ring[ring.len() - 1].x, -0.7), DVec2::new(wide, -0.7)]);
        for w in line.windows(2).filter(|w| w[1].x > w[0].x + 0.001) {
            let (p, q) = (w[0], w[1]);
            let four = [p, q, DVec2::new(q.x, q.y.max(top)), DVec2::new(p.x, p.y.max(top))];
            self.to.add(four.map(|v| Corner::new(at + (across * v.x).extend(v.y), n, EARTH, 5.)));
        }
        // And over it to where the land goes on, from a little before it: from above one looked through between the two.
        let four = [(-wide, -LAP), (wide, -LAP), (wide, 0.5), (-wide, 0.5)];
        self.to.add(four.map(|(x, y)| Corner::new(at + (across * x + inward * y).extend(top), UP, EARTH, 5.)));
    }

    pub fn roof(&mut self, r: &Roof) {
        let some = &self.file.corners[r.corners.clone()];
        if some.len() < 2 {
            return;
        }
        self.to.stand(r.place(), r.sea);
        // (into the slope a little, so that nothing is seen between the two)
        const LAPS: f64 = 0.35;
        const DUSK: f64 = 0.6;
        const DEEP: f64 = 1.6;
        let across = |c: &Edge| way(c.edges[1] - c.edges[0]);
        let edge = |c: &Edge, e: usize| c.edges[e] + across(c) * if r.is_open[e] { 0. } else { LAPS * [-1., 1.][e] };
        for w in some.windows(2) {
            let (a, b) = (&w[0], &w[1]);
            let top = [(a, 0), (a, 1), (b, 1), (b, 0)].map(|(c, e)| edge(c, e).extend(c.floor + c.up[e]));
            let n = (top[2] - top[0]).cross(top[3] - top[1]);
            let n = normal(if n.z < 0. { -n } else { n });
            self.to.add(top.map(|p| Corner::new(p, n, ROOF, 5.)));
            let under = [(a, 0), (a, 1), (b, 1), (b, 0)].map(|(c, e)| c.edges[e].extend(c.floor + r.high));
            self.to.add(under.map(|p| Corner::new(p, -UP, STONE | INNER, DEEP)));
            for e in [0, 1] {
                let (p, q) = (a.edges[e], b.edges[e]);
                let out = way(q - p).perp() * [1., -1.][e];
                let (ph, qh) = (p.extend(a.floor + r.high), q.extend(b.floor + r.high));
                if r.is_open[e] {
                    // The roof's own edge.
                    self.to.wall(
                        [ph, qh, q.extend(b.floor + b.up[e]), p.extend(a.floor + a.up[e])],
                        out.extend(0.),
                        r.high,
                    );
                } else {
                    let face = [p.extend(a.floor - 0.3), q.extend(b.floor - 0.3), qh, ph];
                    self.to.add(face.map(|p| Corner::new(p, -out.extend(0.), STONE | INNER, DEEP)));
                }
            }
            // What runs in it, each way with its own middle.
            let mut ways = r.ways.clone();
            ways.sort_by(f64::total_cmp);
            for (i, &t) in ways.iter().enumerate() {
                let corner = |c: &Edge, is_to: bool| {
                    let wide = c.edges[0].distance(c.edges[1]);
                    let low = if i == 0 { 0. } else { c.way + (ways[i - 1] + t) / 2. };
                    let high = ways.get(i + 1).map_or(wide, |next| c.way + (t + next) / 2.);
                    let v = (if is_to { high } else { low }).clamp(0., wide);
                    let p = (c.edges[0] + across(c) * v).extend(c.floor + 0.08);
                    Corner { beside: v - c.way - t, edge: half(r.way), ..Corner::new(p, UP, r.way as u8 | INNER, DUSK) }
                };
                self.to.add([corner(a, false), corner(a, true), corner(b, true), corner(b, false)]);
            }
        }
        for e in (0..2).filter(|e| r.is_open[*e]) {
            let inwards = |c: &Edge| across(c) * [1., -1.][e];
            self.pillars(&some.iter().map(|c| (c.edges[e], c.floor, inwards(c))).collect::<Vec<_>>(), r.high);
        }
        // Where it begins in the open one sees the roof from the end, and how thick the wall is.
        for (c, next, end) in
            [(&some[0], &some[1], r.ends[0]), (&some[some.len() - 1], &some[some.len() - 2], r.ends[1])]
        {
            if end != End::Open {
                continue;
            }
            let n = way(c.middle() - next.middle()).extend(0.);
            let (l, e) = (edge(c, 0), edge(c, 1));
            let (low, high) = (c.floor - 0.5, c.floor + r.high);
            let brow = [l.extend(high), e.extend(high), e.extend(c.floor + c.up[1]), l.extend(c.floor + c.up[0])];
            self.to.wall(brow, n, r.high);
            for (p, q) in [(l, c.edges[0]), (c.edges[1], e)].into_iter().filter(|(p, q)| p != q) {
                self.to.wall([p.extend(low), q.extend(low), q.extend(high), p.extend(high)], n, -0.5);
            }
        }
    }

    /// Along an open edge: `line` has its places, the floor there, and what is inwards.
    fn pillars(&mut self, line: &[(DVec2, f64, DVec2)], high: f64) {
        // (usual ones: the survey has the roof, not what holds it)
        const EVERY: f64 = 5.;
        const HALF: f64 = 0.3;
        const ACROSS: f64 = 0.5;
        const INSET: f64 = 0.3;
        let steps: Vec<f64> = line.windows(2).map(|w| w[0].0.distance(w[1].0)).collect();
        let long: f64 = steps.iter().sum();
        if long <= 1.5 {
            return;
        }
        let n = (long / EVERY).round().max(1.) as usize;
        let (mut i, mut before) = (0, 0.);
        for k in 0..n {
            let s = (k as f64 + 0.5) * long / n as f64;
            while i < steps.len() - 1 && before + steps[i] < s {
                before += steps[i];
                i += 1;
            }
            let ((a, floor, inwards), (b, floor_b, _)) = (line[i], line[i + 1]);
            let (t, d) = ((s - before) / steps[i].max(1e-6), way(b - a));
            let z = floor + (floor_b - floor) * t;
            let into = if d.perp().dot(inwards) > 0. { d.perp() } else { -d.perp() };
            let p = a.lerp(b, t) + into * INSET;
            for (from, to, n) in [
                (DVec2::new(-HALF, 0.), DVec2::new(HALF, 0.), -into),
                (DVec2::new(-HALF, 0.), DVec2::new(-HALF, ACROSS), -d),
                (DVec2::new(HALF, 0.), DVec2::new(HALF, ACROSS), d),
            ] {
                let [from, to] = [from, to].map(|v| p + d * v.x + into * v.y);
                let four = [from.extend(z - 0.6), to.extend(z - 0.6), to.extend(z + high), from.extend(z + high)];
                self.to.wall(four, n.extend(0.), -0.6);
            }
        }
    }
}
/// Metres from the middle of a way to its edge, by what goes there.
fn half(w: Way) -> f64 {
    match w {
        Way::Rail => 1.75,
        Way::Narrow => 1.3,
        Way::Motorway => 4.3,
        Way::Road => 3.5,
        Way::Lane => 1.8,
        Way::Path => 1.,
    }
}
impl Wing {
    /// Away from the road.
    pub fn back(&self, f: &Front, m: &Mouth) -> DVec2 {
        let side = way((self.to - self.from).xy()).perp();
        let is_right = self.from.xy().dot(f.right) > m.middle;
        if (side.dot(f.right) > 0.) == is_right {
            side
        } else {
            -side
        }
    }
}
impl Mouth<'_> {
    /// Where a tube that stands free goes into the slope: the middle of its floor there, which way it goes, and how far to both sides
    /// the slope is held. None: it does not stand free, or for longer than one looks in.
    pub fn collar(&self) -> Option<(DVec3, DVec2, f64)> {
        let (at, way) = self.end(self.step);
        (self.is_free() && self.step <= INSIDE).then_some((at, way, self.hole.wide / 2. + 0.8))
    }
}
