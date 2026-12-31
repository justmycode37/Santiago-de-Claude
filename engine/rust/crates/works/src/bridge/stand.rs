//! What holds a bridge: piers, arches, trusses, pylons with their ropes, and the shade it lays on the land. Where the survey or a
//! source knows them they are as it has them; else at the distances and of the size that is usual.
use super::ends::Rest;
use super::file::{Hold, Structure, Support};
use super::mesh::{Corner, Layer, Maker, BODY, LAID, SHADE};
use super::Kind;
use crate::line::{Line, Spot};
use crate::{right, UP};
use glam::{DVec2, DVec3, Vec3Swizzles as _};
use std::f64::consts::PI;

/// Something that holds it, and how many of them stand side by side here, of which this is one; 0: as many as such a deck needs.
type Post = (Support, usize);
pub struct Stand {
    structure: Structure,
    thick: f64,
    posts: Vec<Post>,
    /// Metres down to the land, at the most.
    most: f64,
    /// Metres from the top to the bottom of its beam, between two piers and over one; of a truss: how high it is.
    middle: f64,
    root: f64,
    /// Its deck is a plate on a beam.
    pub is_deep: bool,
    /// The truss or the arch is over the deck.
    is_above: bool,
    /// Where it is held: both ends, and in between.
    held: Vec<f64>,
}
impl Stand {
    pub fn depth(&self, s: f64) -> f64 {
        if !self.is_deep {
            return self.thick;
        }
        let Some(k) = self.held.iter().position(|h| *h > s).filter(|k| *k > 0 && self.root > self.middle + 0.05) else {
            return self.middle;
        };
        let span = |k: usize| self.held[k] - self.held[k - 1];
        let t = (s - self.held[k - 1]) / span(k).max(0.1);
        let (is_first, u) = (t < 0.5, (2. * t - 1.).abs());
        let end = if is_first { k - 1 } else { k };
        // (to a wall at the end it needs no more than in the middle)
        let last = self.held.len() - 1;
        let is_long = || span(k) > 50. || if is_first { span(k - 1) > 50. } else { span(k + 1) > 50. };
        if end == 0 || end >= last || !is_long() {
            return self.middle;
        }
        self.middle + (self.root - self.middle) * u * u
    }
    /// Where the deck needs corners for that: so many parts from one pier to the next.
    pub fn places(&self, whole: f64, parts: usize) -> Vec<f64> {
        if self.root <= self.middle + 0.05 {
            return vec![];
        }
        let part = |w: &[f64]| {
            let (a, long) = (w[0], w[1] - w[0]);
            let n = if long > 20. { parts } else { 1 };
            (0..=n).map(move |i| a + long * i as f64 / n as f64)
        };
        self.held.windows(2).flat_map(part).filter(|s| *s < whole).collect()
    }
}

/// Pieces of an arch.
fn arcs(near: bool, wide: f64) -> usize {
    match near {
        false => 6,
        _ if wide > 24. => 14,
        _ => 10,
    }
}

impl Maker<'_> {
    pub(super) fn plan(&self, rest: &Rest, given: Structure, build: Option<usize>, kind: Kind, thick: f64) -> Stand {
        let file = &self.base.index.file;
        let build = build.map(|b| &file.builds[b]);
        // (nearly every truss under a road or a path that nothing is measured of is in the walls of a covered bridge of wood, and that is
        // there with the houses)
        let is_hidden = given == Structure::Truss && !kind.is_rail && build.is_none_or(|b| b.depth <= 0.);
        let structure = if is_hidden { Structure::Beam } else { given };
        let (line, long) = (&rest.line, rest.line.length());
        let mut out = Stand {
            structure,
            thick,
            posts: vec![],
            most: 0.,
            middle: 0.,
            root: 0.,
            is_deep: false,
            is_above: build.is_some_and(|b| b.is_above),
            held: vec![],
        };
        if line.points.len() < 2 || structure.is_bank() {
            return out;
        }
        for i in 1..((long / 8.) as usize).max(2) {
            out.most = out.most.max(self.base.clear(line.at(long.min(i as f64 * 8.)).p) - thick);
        }
        let (wide, most) = (line.widest(), out.most);
        if let Some(build) = build {
            let all = &file.supports[build.supports.clone()];
            out.posts.extend(all.iter().map(|s| {
                let n = all.iter().filter(|o| (o.at - s.at).abs() < 0.6).count();
                let count = if s.wide == 0. && s.beside == 0. { 0 } else { n };
                (Support { at: s.at + rest.start, ..*s }, count)
            }));
        } else if most > 3. {
            let is_arch = structure == Structure::Arch && long >= 9.;
            let count = if is_arch && long < 34. {
                2
            } else if is_arch {
                let span = if kind.is_rail {
                    20.
                } else if wide > 9. && most > 20. && long > 90. {
                    42.
                } else {
                    (8. + most * 0.6).clamp(10., 24.)
                };
                ((long / span).round() as usize).max(2)
            } else if long >= 22. {
                let span = (14. + 0.7 * most).clamp(16., 45.);
                let span = match structure {
                    Structure::Suspension if kind.is_path => f64::INFINITY,
                    Structure::Suspension => 140.,
                    Structure::Cable => 120.,
                    Structure::Truss => 50.,
                    _ if kind.is_path => (span * 0.7).max(18.),
                    _ => span,
                };
                (long / span).round() as usize
            } else {
                0
            };
            let at = |i: usize| (Support { at: long * i as f64 / count as f64, ..Default::default() }, 0);
            out.posts.extend((1..count).map(at));
        }
        if rest.lanes.iter().any(Option::is_some) {
            let [from, to] = rest.free();
            out.posts.retain(|p| p.0.at >= from && p.0.at <= to);
        }
        out.held.push(0.);
        for p in &out.posts {
            if p.0.at > out.held[out.held.len() - 1] + 0.5 && p.0.at < long - 0.5 {
                out.held.push(p.0.at);
            }
        }
        out.held.push(long);
        let span = out.held.windows(2).map(|w| w[1] - w[0]).fold(0., f64::max);
        let known = build.map(|b| b.depth).filter(|d| *d > 0.);
        let is_beam = matches!(structure, Structure::Beam | Structure::Cable);
        if is_beam && long >= 45. && wide >= 4.5 && most > 4. && span > 18. {
            let room = most * 0.4;
            out.middle = room.min(known.unwrap_or(3.2).min(span / 24.).max(1.3));
            out.is_deep = out.middle >= 0.9;
            out.root = if structure != Structure::Cable && span > 65. && most > 14. {
                room.min(out.middle.max(known.unwrap_or((span / 17.).min(8.))))
            } else {
                out.middle
            };
        } else if structure == Structure::Truss {
            out.middle = known.unwrap_or((span.min(90.) / 9.).clamp(1.4, 7.));
            out.is_above |= most < out.middle + 2.5;
        }
        out
    }

    pub(super) fn hold(&mut self, s: &Stand, line: &Line, kind: Kind, sink: f64, own: &dyn Fn(usize) -> bool) {
        if line.points.len() < 2 {
            return;
        }
        match s.structure {
            Structure::Arch if s.most > 3. && (!kind.is_path || line.widest() > 2.) => {
                return self.arches(s, line, kind, sink, own);
            }
            Structure::Truss => self.truss(s, line, sink),
            Structure::Suspension | Structure::Cable => self.ropes(s, line),
            _ => {}
        }
        // (those side by side come one after the other)
        for all in s.posts.chunk_by(|a, b| (a.0.at - b.0.at).abs() < 0.6) {
            self.piers(all, s, line, kind, sink, own);
        }
    }

    /// Whether another deck lies there between these two heights.
    fn is_taken(&self, q: DVec2, low: f64, top: f64, own: &dyn Fn(usize) -> bool) -> bool {
        let mut out = false;
        self.base.index.each(self.base.frame.degrees(q), DVec2::ZERO, 1.5, false, |s| {
            out |= !own(s.piece) && s.height < top && s.height > low;
        });
        out
    }

    /// The piers at one place, side by side, and the beam on their heads.
    fn piers(&mut self, all: &[Post], s: &Stand, line: &Line, kind: Kind, sink: f64, own: &dyn Fn(usize) -> bool) {
        let at = line.at(all[0].0.at);
        let (side, wide, middle) = (right(at.d), at.sides.x + at.sides.y, (at.sides.y - at.sides.x) / 2.);
        let is_under = s.structure == Structure::Truss && !s.is_above;
        let deep = if is_under { s.thick + s.middle } else { s.depth(all[0].0.at) };
        let (top, is_known) = (at.p.z - sink - deep, all[0].1 > 0);
        let row: Vec<Post> = if is_known {
            all.to_vec()
        } else {
            let n = ((wide / if s.is_deep { 16. } else { 11. }).ceil() as usize).max(1);
            let one = |k: usize| {
                let x = (k as f64 + 0.5 - n as f64 / 2.) * wide / n as f64;
                (Support { beside: middle + x * if s.is_deep { 0.6 } else { 1. }, ..all[0].0 }, 0)
            };
            (0..n).map(one).collect()
        };
        // (metres to the right of the line, half as wide as it is, and how long and how high)
        let mut heads: Vec<[f64; 4]> = vec![];
        let n = row.len();
        for (p, _) in &row {
            let q = at.p.xy() + side * p.beside;
            let Some(floor) = self.base.ground(q).filter(|f| !self.is_taken(q, f + 1., at.p.z - 1., own)) else {
                continue;
            };
            let high = top - floor;
            let usual = 2. * (0.35 + high.max(0.) * 0.03).min(1.4) * if kind.is_path { 0.55 } else { 1. };
            let long = if p.long > 0. { p.long } else { usual };
            // (a mast may stand where the land is as high as the deck: its ropes hang there all the same)
            if p.kind == Hold::Pylon {
                self.pylon(&at, p, n, s, long);
            }
            if high <= if is_known { 0.8 } else { 2.5 } {
                continue;
            }
            let one = wide / n as f64;
            let usual = if kind.is_path {
                0.
            } else if s.is_deep || kind.is_rail {
                (one * 0.42).min(6.)
            } else {
                2. * (one * 0.3).min(2.6)
            };
            // (never wider than what lies on it)
            let across = if p.wide > 0. { p.wide } else { long.max(usual) }.min((wide - 0.3).max(0.5));
            let is_round = if is_known { p.is_round } else { !(s.is_deep || kind.is_rail) };
            let d = DVec2::from_angle(p.turn).rotate(at.d);
            self.column(q, d, long, across, is_round, floor, top + 0.2);
            if p.turn.abs() < 0.35 {
                heads.push([p.beside, across / 2., long, high]);
            }
        }
        // A plate needs a beam to lie on, unless its piers are as wide as it is.
        let is_plain = !s.is_deep && !kind.is_path && s.structure != Structure::Truss && wide > 5.;
        if heads.is_empty() || !is_plain || !heads.iter().all(|h| h[3] > 3.) {
            return;
        }
        let from = heads.iter().map(|h| h[0] - h[1]).fold(f64::INFINITY, f64::min);
        let to = heads.iter().map(|h| h[0] + h[1]).fold(f64::NEG_INFINITY, f64::max);
        let long = heads.iter().map(|h| h[2]).fold(0., f64::max);
        let high = (heads[0][3] * 0.22).min(1.3);
        if to - from >= wide * 0.8 || long >= 4. {
            return;
        }
        let head = [
            from.min((from - wide * 0.5).max(middle - wide * 0.42)),
            to.max((to + wide * 0.5).min(middle + wide * 0.42)),
        ];
        let floor = at.p.z - self.base.clear(at.p);
        self.cap(&at, long + 0.1, [from, to], head, [top - high, top + 0.1], floor);
    }

    /// Upright, down into the land.
    #[allow(clippy::too_many_arguments)]
    fn column(&mut self, q: DVec2, d: DVec2, long: f64, wide: f64, is_round: bool, floor: f64, top: f64) {
        let (side, first) = (right(d), self.corners.len());
        let mut corner = |p: DVec2, n: DVec2| {
            self.put(Corner::new(p.extend(top), n.extend(0.), BODY, top - floor));
            self.put(Corner::new(p.extend(floor - 2.5), n.extend(0.), BODY, -2.5));
        };
        if is_round {
            let n = if self.base.whole { 10 } else { 6 };
            let mut corner = |p: DVec2, n: DVec2| {
                self.put(Corner::new(p.extend(top), n.extend(0.), BODY, top - floor));
                self.put(Corner::new(p.extend(floor - 2.5), n.extend(0.), BODY, -2.5));
            };
            for i in 0..n {
                let (s, c) = (i as f64 * 2. * PI / n as f64).sin_cos();
                let o = DVec2::new(c / wide, s / long).normalize();
                corner(q + side * (c * wide / 2.) + d * (s * long / 2.), side * o.x + d * o.y);
            }
            for i in 0..n {
                let j = (i + 1) % n;
                self.quad([i * 2, i * 2 + 1, j * 2, j * 2 + 1].map(|k| first + k));
            }
            return;
        }
        let (l, w) = (long / 2., wide / 2.);
        for (n, u, half, far) in [(side, d, l, w), (-side, d, l, w), (d, side, w, l), (-d, side, w, l)] {
            corner(q + n * far - u * half, n);
            corner(q + n * far + u * half, n);
        }
        (0..4).for_each(|i| self.quad([0, 1, 2, 3].map(|k| first + i * 4 + k)));
    }

    /// A beam across, wider above than below: so many metres to the right of the line, from and to.
    fn cap(&mut self, at: &Spot, long: f64, foot: [f64; 2], head: [f64; 2], [low, top]: [f64; 2], floor: f64) {
        let (side, go) = (right(at.d).extend(0.), at.d.extend(0.) * (long / 2.));
        let h = [top - floor, top - floor, low - floor, low - floor];
        let at = |x: f64, z: f64| at.p.xy().extend(z) + side * x;
        if !self.base.whole {
            for o in [go, -go] {
                let p = [at(head[0], top), at(head[1], top), at(foot[0], low), at(foot[1], low)];
                self.face(p.map(|p| p + o), o.normalize(), h);
            }
            return;
        }
        // (it is as deep at its ends as a hand is, not a knife)
        let rim = top - (top - low) * 0.45;
        let a = [
            at(head[0], top),
            at(head[1], top),
            at(head[0], rim),
            at(head[1], rim),
            at(foot[0], low),
            at(foot[1], low),
        ];
        for o in [go, -go] {
            for k in [0, 2] {
                self.face([a[k], a[k + 1], a[k + 2], a[k + 3]].map(|p| p + o), o.normalize(), h);
            }
        }
        let mut across = |x: usize, y: usize, n: DVec3| self.face([a[x] + go, a[x] - go, a[y] + go, a[y] - go], n, h);
        across(0, 2, -side);
        across(1, 3, side);
        for (x, y) in [(2, 4), (3, 5)] {
            let n = (a[y] - a[x]).cross(go).normalize();
            across(x, y, if n.z > 0. { -n } else { n });
        }
        across(4, 5, -UP);
    }

    fn arches(&mut self, s: &Stand, line: &Line, kind: Kind, sink: f64, own: &dyn Fn(usize) -> bool) {
        let (l, thick) = (line.length(), s.thick + sink);
        let feet: Vec<&Support> = s.posts.iter().map(|p| &p.0).filter(|p| p.kind == Hold::Foot).collect();
        // One great arch from foot to foot, with the piers of the deck on it.
        if feet.len() >= 2 {
            for f in feet.as_chunks::<2>().0 {
                self.rib(line, [f[0].at, f[1].at], [f[0].high, f[1].high], thick, s.is_above);
            }
            let is_on = |at: f64| feet.as_chunks::<2>().0.iter().any(|f| (f[0].at..=f[1].at).contains(&at));
            for p in s.posts.iter().filter(|p| p.0.kind != Hold::Foot && !is_on(p.0.at)) {
                self.piers(&[*p], s, line, kind, sink, own);
            }
            return;
        }
        let one = l / (s.posts.len() + 1) as f64;
        let usual = if s.posts.is_empty() { 0.6 } else { (one * 0.14).max(1.2) };
        // (several side by side are one wall here)
        let mut walls = vec![(0., 0.3)];
        for (p, _) in &s.posts {
            let (at, half) = walls[walls.len() - 1];
            if p.at > at + half + 1.5 && p.at < l - 1.8 {
                walls.push((p.at, if p.long > 0. { p.long.max(0.8) } else { usual } / 2.));
            }
        }
        walls.push((l, 0.3));
        for w in walls.windows(2) {
            let ((x, p), (y, q)) = (w[0], w[1]);
            let (a, b) = (x + p, y - q);
            if b - a > 36. && s.most > 8. {
                for (v, w) in [(x, a), (b, y)] {
                    self.sides(line, v, w, thick);
                    if w - v > 0.1 {
                        self.across(line, v, thick, -1.);
                        self.across(line, w, thick, 1.);
                    }
                }
                self.rib(line, [a, b], [0.; 2], thick, s.is_above);
            } else if b - a > 0.5 {
                self.opening(line, [x, a, b, y], s.most, thick);
            } else {
                // (two that touch, or one that reaches as far as the end: the wall is closed there)
                self.sides(line, x, y, thick);
            }
        }
    }
    /// The two outer faces of a wall under the deck, from here to there, down into the land.
    fn sides(&mut self, line: &Line, from: f64, to: f64, thick: f64) {
        if to - from <= 0.01 {
            return;
        }
        // (a long one goes round the bend its deck goes)
        let n = (((to - from) / if self.base.whole { 6. } else { 12. }).ceil() as usize).max(1);
        for is_right in [false, true] {
            let first = self.corners.len();
            for i in 0..=n {
                let (top, floor, out) = self.under(line, from + (to - from) * i as f64 / n as f64, is_right, thick);
                self.put(Corner::new(top, out, BODY, top.z - floor));
                self.put(Corner::new(top.xy().extend(floor - 2.5), out, BODY, -2.5));
            }
            self.rows(first, n + 1, 2, &[(0, 1)]);
        }
    }
    /// A wall across under the deck, that looks along the line (1) or back (-1).
    fn across(&mut self, line: &Line, at: f64, thick: f64, look: f64) {
        let [l, r] = [false, true].map(|is_right| self.under(line, at, is_right, thick));
        let down = |p: (DVec3, f64, DVec3)| p.0.xy().extend(p.1 - 2.5);
        let d = (line.at(at).d * look).extend(0.);
        self.face([l.0, r.0, down(l), down(r)], d, [l.0.z - l.1, r.0.z - r.1, -2.5, -2.5]);
    }
    /// A place under the deck's edge, 30 cm in, a little into the deck; how high the land is there; and which way is off it.
    fn under(&self, line: &Line, s: f64, is_right: bool, thick: f64) -> (DVec3, f64, DVec3) {
        let at = line.at(s);
        let side = right(at.d) * if is_right { 1. } else { -1. };
        let q = at.p.xy() + side * (if is_right { at.sides.y } else { at.sides.x } - 0.3);
        (q.extend(at.p.z - thick + 0.2), self.base.ground(at.p.xy()).unwrap_or(at.p.z - 3.), side.extend(0.))
    }

    /// A round opening in a wall under the deck: the wall goes from one place to the other, the opening from `a` to `b`.
    fn opening(&mut self, line: &Line, [from, a, b, to]: [f64; 4], most: f64, thick: f64) {
        let (crown, tall) = (0.7 + (to - from) * 0.012, ((b - a) / 2.).min((most * 0.9).max(1.)));
        // Along the opening: up at one post, round and down at the other.
        let steps = arcs(self.base.whole, b - a);
        let round = (0..=steps).map(|k| {
            let t = k as f64 / steps as f64 * PI;
            ((a + b) / 2. - (b - a) / 2. * t.cos(), Some(t.sin()))
        });
        struct Row {
            sides: [DVec3; 2],
            top: f64,
            floor: f64,
            d: DVec2,
        }
        let row = |(s, up): (f64, Option<f64>)| {
            let at = line.at(s);
            let (side, floor) = (right(at.d), self.base.ground(at.p.xy()).unwrap_or(at.p.z - 3.));
            let top = at.p.z - thick;
            let z = up.map_or(floor - 2.5, |u| (floor - 2.5).max(top - crown - tall * (1. - u)));
            let sides = [-(at.sides.x - 0.3), at.sides.y - 0.3].map(|x| (at.p.xy() + side * x).extend(z));
            Row { sides, top: top + 0.2, floor, d: at.d }
        };
        let ring: Vec<Row> = std::iter::once((a, None)).chain(round).chain([(b, None)]).map(row).collect();
        let n = ring.len();
        // The two walls above the opening.
        for (i, sign) in [-1., 1.].into_iter().enumerate() {
            let first = self.corners.len();
            for r in &ring {
                let (p, out) = (r.sides[i], (right(r.d) * sign).extend(0.));
                self.put(Corner::new(p.xy().extend(r.top), out, BODY, r.top - r.floor));
                self.put(Corner::new(p, out, BODY, p.z - r.floor));
            }
            self.rows(first + 2, n - 2, 2, &[(0, 1)]);
        }
        // and of the posts, half of one at each end
        self.sides(line, from, a, thick);
        self.sides(line, b, to, thick);
        // The opening's own inside, round for the light.
        let first = self.corners.len();
        for (k, r) in ring.iter().enumerate() {
            let (p, q) = (ring[k.saturating_sub(1)].sides[0], ring[(k + 1).min(n - 1)].sides[0]);
            let (along, rise, d) = (p.xy().distance(q.xy()), q.z - p.z, r.d);
            let look = match k {
                0 | 1 => d.extend(0.),
                _ if k > n - 3 => (-d).extend(0.),
                _ => (d * rise).extend(-along.max(0.01)).normalize(),
            };
            for p in r.sides {
                self.put(Corner::new(p, look, BODY, p.z - r.floor));
            }
        }
        self.rows(first, n, 2, &[(0, 1)]);
    }

    /// One great arch as it is built of concrete or steel: a slim one, with walls on it that carry the deck.
    /// - `springs`: metres under the deck where it begins on either side; 0: at the land
    /// - `is_above`: it rises over the deck, on both sides, and that hangs from it
    fn rib(&mut self, line: &Line, [from, to]: [f64; 2], springs: [f64; 2], thick: f64, is_above: bool) {
        let span = to - from;
        // (a file may have both of its feet at one place)
        if span <= 2. {
            return;
        }
        let base = self.base;
        let n = if base.whole { ((span / 5.) as usize).clamp(12, 28) } else { ((span / 9.) as usize).clamp(8, 16) };
        let deck = |s: f64| line.at(s).p.z - thick;
        let foot = |s: f64, given: f64| {
            let at = line.at(s).p;
            let land = base.ground(at.xy()).unwrap_or(at.z - span / 4.);
            // (no steeper than a half circle)
            if given > 0. {
                at.z - given
            } else {
                (land - 0.5).max(deck(s) - span * 0.46)
            }
        };
        let (a, b, middle) = (foot(from, springs[0]), foot(to, springs[1]), (from + to) / 2.);
        let slim = 0.7 + span * 0.011;
        let top = deck(middle) + if is_above { thick + (span * 0.16).max(4.) } else { 0.1 };
        // The upper side of the arch there.
        let rise = |t: f64| {
            let (u, low) = (2. * t - 1., a + (b - a) * t);
            low + (top - low) * (1. - u * u)
        };
        let planes: &[fn(DVec2) -> [f64; 2]] = if is_above {
            &[|v| [-v.x - 0.9, -v.x - 0.1], |v| [v.y + 0.1, v.y + 0.9]]
        } else {
            &[|v| [(v.y - v.x) / 2. - (v.x + v.y) * 0.39, (v.y - v.x) / 2. + (v.x + v.y) * 0.39]]
        };
        for plane in planes {
            let first = self.corners.len();
            for k in 0..=n {
                let t = k as f64 / n as f64;
                let (at, h) = (line.at(from + span * t), 1. / n as f64);
                let (side, [x, y], z) = (right(at.d).extend(0.), plane(at.sides), rise(t));
                let (after, before) = ((t + h).min(1.), (t - h).max(0.));
                let climb = (rise(after) - rise(before)) / (span * (after - before));
                let lean = (-at.d * climb).extend(1.).normalize();
                let d = lean * slim * (1. + 0.7 * (2. * t - 1.).abs().powf(1.5));
                let o = at.p.xy().extend(z);
                let (l, r, land) = (o + side * x, o + side * y, base.ground(at.p.xy()).unwrap_or(z - 5.));
                for (p, n) in [
                    (l, lean),
                    (r, lean),
                    (l - d, -lean),
                    (r - d, -lean),
                    (l, -side),
                    (l - d, -side),
                    (r, side),
                    (r - d, side),
                ] {
                    self.put(Corner::new(p, n, BODY, p.z - land));
                }
            }
            self.rows(first, n + 1, 8, &[(0, 1), (2, 3), (4, 5), (6, 7)]);
        }
        // What carries the deck, or what it hangs from.
        let parts = ((span / (span / 9.).clamp(6., 16.)).round() as usize).max(4);
        for t in (1..parts).map(|k| k as f64 / parts as f64) {
            let s = from + span * t;
            let (at, z, under) = (line.at(s), rise(t), deck(s));
            let side = right(at.d).extend(0.);
            if is_above {
                for x in [-at.sides.x - 0.3, at.sides.y + 0.3].into_iter().filter(|_| z - at.p.z > 1.5) {
                    let q = at.p + side * x;
                    self.rope(q.xy().extend(z - 0.3), q.xy().extend(at.p.z - 0.4), 0.07, 0.);
                }
            } else if under - z > 1.2 {
                let (v, go) = (at.sides, at.d.extend(0.) * (span * 0.004 + 0.15).min(0.5));
                let (m, w, o) = ((v.y - v.x) / 2., (v.x + v.y) * 0.34, at.p.xy().extend(0.));
                let (l, r, high, low) = (o + side * (m - w), o + side * (m + w), UP * (under + 0.15), UP * (z - 0.4));
                let h = [under - z + 9., under - z + 9., 9., 9.];
                for g in [go, -go] {
                    self.face([l + g + high, r + g + high, l + g + low, r + g + low], g.normalize(), h);
                }
                for (p, n) in [(l, -side), (r, side)] {
                    self.face([p + go + high, p - go + high, p + go + low, p - go + low], n, h);
                }
            }
        }
    }

    /// A bar of four sides from here to there: `wide` across the bridge, `high` upwards.
    fn bar(&mut self, a: DVec3, b: DVec3, side: DVec3, wide: f64, high: f64) {
        let v = b - a;
        if v.length() <= 0.1 {
            return;
        }
        let up = side.cross(v).normalize();
        let n = if up.z < 0. { -up } else { up };
        let (u, w) = (n * (high / 2.), side * (wide / 2.));
        // (from afar one sees its two sides)
        if self.base.whole {
            self.face([a + u - w, b + u - w, a + u + w, b + u + w], n, [12.; 4]);
            self.face([a - u - w, b - u - w, a - u + w, b - u + w], -n, [12.; 4]);
        }
        self.face([a + u - w, b + u - w, a - u - w, b - u - w], -side, [12.; 4]);
        self.face([a + u + w, b + u + w, a - u + w, b - u + w], side, [12.; 4]);
    }

    fn truss(&mut self, s: &Stand, line: &Line, sink: f64) {
        let (l, d, thick) = (line.length(), s.middle, s.thick + sink);
        if l <= 8. {
            return;
        }
        let n = ((l / (d * 1.05).max(2.5) / 2.).round() as usize).max(1) * 2;
        let slim = (d * 0.065).clamp(0.14, 0.5);
        for is_right in [false, true] {
            let at = |k: usize, is_top: bool| {
                let a = line.at(l * k as f64 / n as f64);
                let side = right(a.d).extend(0.);
                let edge = if is_right { a.sides.y } else { -a.sides.x };
                let (x, z) = match (s.is_above, is_top) {
                    (true, top) => {
                        (edge + if is_right { slim / 2. } else { -slim / 2. }, if top { d - 0.5 } else { -0.3 })
                    }
                    (false, true) => (edge * 0.7, -thick + 0.1),
                    (false, false) => (edge * 0.7, -thick - d),
                };
                (a.p + side * x + UP * z, side)
            };
            for k in 0..n {
                let ((a, side), (b, _), (c, _), (e, _)) =
                    (at(k, false), at(k + 1, false), at(k, true), at(k + 1, true));
                // (the outer ones lean to the end: a truss begins with a diagonal)
                self.bar(a, b, side, slim, slim * 1.3);
                if !s.is_above || k > 0 && k < n - 1 {
                    self.bar(c, e, side, slim, slim * 1.3);
                }
                let (p, q) = if k % 2 == 0 { (a, e) } else { (c, b) };
                self.bar(p, q, side, slim * 0.8, slim * 0.8);
            }
        }
        // Under or over the deck the two are held together.
        if s.is_above && d <= 5.2 {
            return;
        }
        for k in (1..n).step_by(2) {
            let a = line.at(l * k as f64 / n as f64);
            let (z, f) = if s.is_above { (d - 0.5, 1.) } else { (-thick - d, 0.7) };
            let (side, p) = (right(a.d).extend(0.), a.p + UP * z);
            let [x, y] = [p - side * (a.sides.x * f), p + side * (a.sides.y * f)];
            self.bar(x, y, a.d.extend(0.), slim * 0.8, slim * 0.8);
        }
    }

    /// What goes on over the deck: a leg at each side of it, with a beam between, or one in its middle.
    fn pylon(&mut self, at: &Spot, p: &Support, count: usize, s: &Stand, long: f64) {
        let (high, side) = (tall(p, s), right(at.d));
        let (leg, xs) = ((high * 0.05).clamp(0.5, 2.5), legs(at, p, count));
        for x in &xs {
            let q = at.p.xy() + side * *x;
            self.column(q, at.d, leg.max(long.min(3.)), leg, false, at.p.z + 1.5, at.p.z + high);
        }
        if let [a, b] = xs[..] {
            let m = at.p + UP * (high * 0.88);
            let side = side.extend(0.);
            self.bar(m + side * a, m + side * b, at.d.extend(0.), leg, leg);
        }
    }

    fn ropes(&mut self, s: &Stand, line: &Line) {
        let l = line.length();
        // Its masts, and where the outermost legs of each stand, metres to the right of the line: those side by side are one, as `hold`
        // has them.
        struct Mast {
            at: f64,
            high: f64,
            legs: [f64; 2],
        }
        let mut masts: Vec<Mast> = vec![];
        for (p, count) in s.posts.iter().filter(|p| p.0.kind == Hold::Pylon && p.0.at > 1. && p.0.at < l - 1.) {
            let high = tall(p, s);
            if let Some(m) = masts.last_mut().filter(|m| p.at - m.at < 0.6) {
                m.high = m.high.max(high);
                m.legs = [m.legs[0].min(p.beside), m.legs[1].max(p.beside)];
            } else {
                let x = legs(&line.at(p.at), p, *count);
                masts.push(Mast { at: p.at, high, legs: [x[0], x[x.len() - 1]] });
            }
        }
        if masts.is_empty() {
            return;
        }
        for i in 0..2 {
            let edge = |v: f64, z: f64, x: Option<f64>| {
                let a = line.at(v);
                let own = if i == 1 { a.sides.y - 0.1 } else { 0.1 - a.sides.x };
                a.p + right(a.d).extend(0.) * x.unwrap_or(own) + UP * z
            };
            let top = |m: &Mast, part: f64| edge(m.at, m.high * part, Some(m.legs[i]));
            if s.structure == Structure::Cable {
                for (k, m) in masts.iter().enumerate() {
                    let before = if k == 0 { m.at } else { (m.at - masts[k - 1].at) / 2. };
                    let after = masts.get(k + 1).map_or(l - m.at, |o| (o.at - m.at) / 2.);
                    for (far, sign) in [(before, -1.), (after, 1.)] {
                        if far <= 12. {
                            continue;
                        }
                        let n = (((far - 6.) / 9.) as usize).clamp(2, 12);
                        for t in (1..=n).map(|i| i as f64 / n as f64) {
                            let to = edge(m.at + sign * (6. + (far - 8.) * t), 0., None);
                            self.rope(top(m, 0.5 + 0.46 * t), to, 0.09, 0.);
                        }
                    }
                }
                continue;
            }
            // From the ground over the masts to the ground, and hanging in between, with what holds the deck.
            let mut last = edge(0., 0.2, None);
            for (k, m) in masts.iter().enumerate() {
                let up = top(m, 0.97);
                if k == 0 {
                    self.rope(last, up, 0.16, 0.);
                } else {
                    let a = masts[k - 1].at;
                    let span = m.at - a;
                    let (n, from, mut p) = (((span / 8.) as usize).clamp(8, 24), last, last);
                    // (in the middle it comes down to the parapet)
                    let sag = ((from.z + up.z) / 2. - edge(a + span / 2., 1.4, None).z).max(0.);
                    for i in 1..=n {
                        let t = i as f64 / n as f64;
                        let (d, chord, u) = (edge(a + span * t, 0., None), from.lerp(up, t), 2. * t - 1.);
                        let q = d.xy().lerp(chord.xy(), u * u).extend(chord.z - sag * (1. - u * u));
                        self.rope(p, q, 0.16, 0.);
                        if i < n && q.z - d.z > 1.8 {
                            self.rope(q, d, 0.05, 0.);
                        }
                        p = q;
                    }
                }
                last = up;
            }
            self.rope(last, edge(l, 0.2, None), 0.16, 0.);
        }
    }

    /// A dam is closed: a wall down to the land on both sides, and at both ends.
    pub fn walls(&mut self, line: &Line, thick: f64) {
        let l = line.length();
        let n = ((l / if self.base.whole { 4. } else { 12. }).ceil() as usize).max(1);
        let mut row = |places: &[(f64, bool)], look: Option<DVec2>| {
            let first = self.corners.len();
            for &(s, is_right) in places {
                let at = line.at(s);
                let side = right(at.d) * if is_right { 1. } else { -1. };
                let q = at.p.xy() + side * (if is_right { at.sides.y } else { at.sides.x } - 0.3);
                let top = at.p.z - thick + 0.2;
                let (floor, out) = (self.base.ground(q).unwrap_or(top - 3.).min(top), look.unwrap_or(side).extend(0.));
                self.put(Corner::new(q.extend(top), out, BODY, top - floor));
                self.put(Corner::new(q.extend(floor - 2.5), out, BODY, -2.5));
            }
            self.rows(first, places.len(), 2, &[(0, 1)]);
        };
        for is_right in [false, true] {
            row(&(0..=n).map(|k| (l * k as f64 / n as f64, is_right)).collect::<Vec<_>>(), None);
        }
        for (s, sign) in [(0., -1.), (l, 1.)] {
            row(&[(s, false), (s, true)], Some(line.at(s).d * sign));
        }
    }

    /// Under a deck that is not high it is darker, softly to its sides: that says how high it is.
    pub fn contact(&mut self, line: &Line, s: &Stand) {
        if !self.base.whole || line.points.len() < 2 || s.most <= 0.2 {
            return;
        }
        self.layer = Layer::Laid;
        let (l, mut last): (f64, Option<usize>) = (line.length(), None);
        let n = ((l / 11.).ceil() as usize).max(2);
        for k in 0..=n {
            let at = line.at(l * k as f64 / n as f64);
            let high = self.base.clear(at.p) - s.thick;
            let dark = if k == 0 || k == n || high < 0.15 { 0. } else { 0.34 * (-high / 7.).exp() };
            if dark <= 0.03 && last.is_none() {
                continue;
            }
            let (soft, w) = (0.8 + high.max(0.) * 0.35, (at.sides.x + at.sides.y) / 2.);
            let (middle, inner, first) =
                ((at.sides.y - at.sides.x) / 2., (w - soft * 0.6).max(0.2), self.corners.len());
            for (x, there) in [(-w - soft, 0.), (-inner, 1.), (inner, 1.), (w + soft, 0.)] {
                let q = at.p.xy() + right(at.d) * (middle + x);
                let z = self.base.ground(q).unwrap_or(at.p.z - 3.) + 0.04;
                self.put(Corner::new(q.extend(z), UP, SHADE | LAID, there * dark));
            }
            if let Some(last) = last {
                (0..3).for_each(|c| self.quad([last + c, last + c + 1, first + c, first + c + 1]));
            }
            last = (dark > 0.03).then_some(first);
        }
        self.layer = Layer::Solid;
    }
}

/// Metres a pylon rises over the deck.
fn tall(p: &Support, s: &Stand) -> f64 {
    if p.high > 0. {
        return p.high;
    }
    let k = s.held.iter().position(|h| (h - p.at).abs() < 0.6).unwrap_or(0);
    let before = if k > 0 { s.held[k] - s.held[k - 1] } else { 0. };
    let after = s.held.get(k + 1).map_or(0., |h| h - s.held[k]);
    (before.max(after) * if s.structure == Structure::Cable { 0.26 } else { 0.13 }).clamp(5., 60.)
}
/// Where its legs stand, metres to the right of the line.
fn legs(at: &Spot, p: &Support, count: usize) -> Vec<f64> {
    if count > 1 || at.sides.x + at.sides.y > 18. && p.wide > 0. && p.wide < 4. {
        vec![p.beside]
    } else {
        vec![-at.sides.x - 0.5, at.sides.y + 0.5]
    }
}
