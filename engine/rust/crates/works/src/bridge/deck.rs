//! The deck: how it comes to the land at its ends, its top and what it is like from below, and how it opens into another one.
use super::ends::Rest;
use super::joints::{End, Mouth, KERB};
use super::mesh::{Corner, Maker};
use super::stand::Stand;
use crate::line::{way, Line};
use crate::{cross, right, smooth, UP};
use glam::{DVec2, DVec3, Vec3Swizzles as _};

/// What runs on a deck.
#[derive(Clone, Copy)]
pub struct Top {
    pub tone: u8,
    /// Metres of it, and beyond that to the deck's edges.
    pub width: f64,
    pub margins: DVec2,
    /// Metres wide it is where it goes on on the land; 0: as here.
    pub painted: f64,
    /// Metres the deck is drawn below the survey's height.
    pub sink: f64,
}
impl Top {
    fn half(&self) -> f64 {
        self.width / 2. + (self.margins.x + self.margins.y) / 2.
    }
}
/// A place on the edge of a deck, and which way is off it.
#[derive(Clone, Copy, Debug)]
pub struct Edge {
    pub p: DVec3,
    pub out: DVec2,
}
/// A deck as it was drawn: its middle line, its left and right edge as that runs, with those of its mouths, and at which of its two
/// ends it has one.
pub struct Drawn {
    pub line: Line,
    pub left: Vec<Edge>,
    pub right: Vec<Edge>,
    pub mouths: [bool; 2],
}
impl Drawn {
    pub fn new(line: Line) -> Self {
        Self { line, left: vec![], right: vec![], mouths: [false; 2] }
    }
}

/// Metres along which a road gets as wide as the ground's picture has it where it goes on.
pub const WIDENS: f64 = 8.;

/// What there is of a cross-section, and which two of its corners a face goes between.
#[derive(Clone, Copy, PartialEq)]
enum Shape {
    Sheet,
    Strip,
    Board,
    Slab,
    Box,
}
const STRIP: [(usize, usize); 3] = [(3, 0), (0, 1), (1, 2)];
impl Shape {
    fn faces(self) -> (usize, &'static [(usize, usize)]) {
        match self {
            Self::Sheet => (2, &[(0, 1)]),
            Self::Strip => (4, &STRIP),
            Self::Board => (6, &[(5, 0), (0, 1), (1, 2), (2, 3), (3, 4), (4, 5)]),
            Self::Slab => (8, &[(7, 0), (0, 1), (1, 2), (2, 3), (3, 4), (4, 5), (5, 6), (6, 7)]),
            Self::Box => (16, &[(0, 1), (2, 3), (4, 5), (6, 7), (9, 10), (11, 12), (13, 14), (8, 15)]),
        }
    }
}

/// Which way a line runs at one of its points, and how many times as long a cut across it is there as it is wide.
fn bend(line: &Line, i: usize, ends: &[Option<End>; 2]) -> (DVec2, f64) {
    let n = line.points.len();
    let end = if i == 0 { ends[0].as_ref() } else { ends[1].as_ref() }.filter(|_| i == 0 || i == n - 1);
    let turned = |out: DVec2| if i == 0 { -out } else { out };
    match end {
        // (cut as the one that goes on there is)
        Some(End::On(on)) => return (turned(on.out), on.bent),
        // (its mouth begins as the survey's line runs there: in a bend this one, with fewer points, runs a little otherwise, and one
        // would see between them)
        Some(End::Mouth(m)) => return (turned(-right(way((m.right[0] - m.left[0]).xy()))), 1.),
        None => {}
    }
    let toward = |a: usize, b: usize| way((line.points[b] - line.points[a]).xy());
    if i == 0 {
        return (toward(0, 1), 1.);
    }
    let before = toward(i - 1, i);
    if i == n - 1 {
        return (before, 1.);
    }
    let after = toward(i, i + 1);
    let both = before + after;
    let d = if both.length() > 0.2 { both.normalize() } else { after };
    (d, (1. / d.dot(after).max(0.3)).min(1.5))
}
/// Towards the side of a line at one of its points. (One side may stand still where the other still goes on straight.)
fn along(l: &[DVec3], k: usize) -> DVec2 {
    let far = |i: &usize, m: f64| l[*i].xy().distance(l[k].xy()) > m;
    let a = (0..k).rev().find(|i| far(i, 0.02)).unwrap_or(k);
    let b = (k..l.len()).find(|i| far(i, 0.02)).unwrap_or(k);
    let d = (l[b] - l[a]).xy();
    if d.length() > 0.001 {
        d.normalize()
    } else {
        DVec2::X
    }
}

impl Maker<'_> {
    /// As wide as the road on the land, at the ends that lie there; its slab is never narrower than it was.
    pub fn fit(&self, line: &mut Line, rest: &Rest, top: &Top) {
        if top.painted <= 0. {
            return;
        }
        for e in (0..2).filter(|e| rest.lands[*e]) {
            let (long, s) = (line.length(), WIDENS.min(line.length() / 3.));
            if top.painted > top.width + 0.1 {
                let side = line.sides[if e == 0 { 0 } else { line.sides.len() - 1 }];
                line.widen(side + (top.painted - top.width) / 2., s, e == 1);
            } else if top.painted < top.width - 0.1 {
                line.add(if e == 0 { [s / 2., s] } else { [long - s, long - s / 2.] });
            }
        }
    }
    /// Without the points nobody misses: of a road near by 5 cm to a side and 3 cm up, of one far away a pixel there.
    pub fn thin(&self, line: &mut Line) {
        if self.base.whole {
            line.thin(0.05, 0.03);
        } else {
            line.thin(0.3, 0.05);
        }
    }

    /// - `under`: what it is like from below; none: it lies on a body
    /// - `closed`: where nothing goes on it ends in a wall
    /// - `dense`: its line has the points it needs, for more than the deck
    #[allow(clippy::too_many_arguments)]
    pub fn deck(
        &mut self,
        rest: &Rest,
        goes_on: [bool; 2],
        top: &Top,
        under: Option<&Stand>,
        thick: f64,
        mut ends: [Option<End>; 2],
        closed: bool,
        dense: bool,
    ) -> Drawn {
        let mut line = rest.line.clone();
        if line.points.len() < 2 {
            return Drawn::new(line);
        }
        let near = self.base.whole;
        let (half, width, margins, painted) = (top.half(), top.width, top.margins, top.painted);
        // (up to where it opens into another one; and as wide as the next one where that goes on; some centimetres into it, or the land
        // would shine through in single points)
        let into = 0.04;
        for (e, end) in ends.iter_mut().enumerate() {
            let is_cut = match end {
                Some(End::Mouth(m)) => line.cut(m.from - into, e == 1),
                Some(End::On(on)) => {
                    let is_cut = line.cut((line.tip(e) - on.at).xy().dot(on.out), e == 1);
                    if is_cut {
                        line.put(on.at + (on.out * into).extend(top.sink), e == 1);
                    }
                    is_cut
                }
                None => true,
            };
            if !is_cut {
                *end = None;
            }
        }
        if !dense {
            self.thin(&mut line);
        }
        self.fit(&mut line, rest, top);
        // (a pavement beside the road gets wider or narrower there by itself: the road goes on as it is)
        let mut rims: [Option<(DVec2, f64)>; 2] = [None; 2];
        for (e, end) in ends.iter().enumerate() {
            let (sides, rim, over) = match end {
                Some(End::Mouth(_)) => (DVec2::splat(half), DVec2::splat(half - width / 2.), 6.),
                Some(End::On(on)) => (on.sides, on.rims, on.over),
                None => continue,
            };
            let from = over.min(line.length() / 2.);
            if (rim - margins).length() > 0.05 {
                line.add([if e == 1 { line.length() - from } else { from }]);
                rims[e] = Some((rim, from));
            }
            line.widen(sides, over, e == 1);
        }
        let beam = under.filter(|u| u.is_deep);
        if let Some(under) = beam {
            line.add(under.places(line.length(), if near { 10 } else { 4 }));
        }
        line.points.iter_mut().for_each(|p| p.z -= top.sink);
        let (n, whole, first) = (line.points.len(), line.length(), self.corners.len());
        // Across: from edge to edge, its top a little further in than its sides, for the light goes round the edge; then what it is
        // like from below.
        // (from afar there is nothing to see of all that but its top and its two sides, and of what lies on a body its top)
        let shape = match (near, under.is_some()) {
            (false, false) => Shape::Sheet,
            (false, true) | (true, false) => Shape::Strip,
            _ if beam.is_some() => Shape::Box,
            _ if width > 3. => Shape::Slab,
            _ => Shape::Board,
        };
        let mut out = Drawn::new(Line::default());
        for i in 0..n {
            let (p, s) = (line.points[i], line.along[i]);
            let (d, bent) = bend(&line, i, &ends);
            // (as wide in a bend as before it)
            let (off, side, high) = (right(d) * bent, right(d).extend(0.), self.base.clear(p));
            let DVec2 { x: left, y: right } = line.sides[i];
            let round = 0.3_f64.min((left + right) / 6.);
            // What is painted along its edge stays there also where one side gets wider: it is as far from the middle of both sides.
            // (a line beside the carriageway would be another one next to that one's: it falls out)
            let (open, bare) = (rest.open(s, whole, false), rest.open(s, whole, true));
            let mut rim = margins;
            for (e, r) in rims.iter().enumerate() {
                if let Some((to, from)) = r {
                    rim += (*to - margins) * (1. - (if e == 0 { s } else { whole - s }) / from).max(0.);
                }
            }
            let ways =
                DVec2::new(left - if bare < 0 { -1. } else { rim.x }, right - if bare > 0 { -1. } else { rim.y });
            let middle = (ways.x - ways.y) / 2.;
            let mut paint = ((ways.x + ways.y) / 2.).max(0.1);
            if painted > 0. && painted <= width + 0.1 {
                for e in (0..2).filter(|e| rest.lands[*e]) {
                    let t = (if e == 0 { s } else { whole - s }) / WIDENS.min(whole / 3.);
                    if t < 1. {
                        paint += (paint.min(painted / 2.) - paint) * (1. - smooth(t));
                    }
                }
            }
            let mut add = |x: f64, down: f64, n: DVec3| {
                let at = p + (off * x).extend(-down);
                self.corners.push(Corner::new(at, n, top.tone, high - down).of(x + middle, paint));
            };
            match shape {
                Shape::Sheet | Shape::Strip | Shape::Box => {
                    add(-left, 0., UP);
                    add(right, 0., UP);
                }
                Shape::Board | Shape::Slab => {
                    add(-left, 0., if open < 0 { UP } else { (UP - side).normalize() });
                    add(-left + round, 0., UP);
                    add(right - round, 0., UP);
                    add(right, 0., if open > 0 { UP } else { (UP + side).normalize() });
                }
            }
            // (nor is there a step down to it)
            let edge = |deep: f64, sign: i32| if open == sign { 0. } else { deep };
            // How deep its beam is. (A lane's gets less deep as it gets narrower.)
            let deep = beam.map_or(0., |u| {
                let full = u.depth(s);
                if open == 0 {
                    full
                } else {
                    full.min(0.7 + (left + right) * 0.6)
                }
            });
            let down = |s: DVec3| (s - UP * 0.35).normalize();
            match shape {
                Shape::Sheet => {}
                Shape::Strip if beam.is_some() => {
                    let (m, foot) = ((right - left) / 2., (left + right) * 0.23);
                    add(m + foot, edge(deep, 1), down(side));
                    add(m - foot, edge(deep, -1), down(-side));
                }
                Shape::Strip | Shape::Board => {
                    add(right, edge(thick, 1), down(side));
                    add(-left, edge(thick, -1), down(-side));
                }
                Shape::Slab => {
                    let inner = 1_f64.min((left + right) / 6.);
                    add(right, edge(thick * 0.6, 1), down(side));
                    add(right - inner, thick, -UP);
                    add(-left + inner, thick, -UP);
                    add(-left, edge(thick * 0.6, -1), down(-side));
                }
                Shape::Box => {
                    // The edge of a plate that reaches out over the beam; each face has its own tone.
                    let (wide, m) = ((left + right) / 2., (right - left) / 2.);
                    let (web, foot) = (wide * 0.56, wide * 0.46);
                    for (s, e, sign) in [(1., right, 1), (-1., -left, -1)] {
                        let (o, rim) = (side * s, edge(0.4, sign));
                        add(e, 0., (o - UP * 0.2).normalize());
                        add(e, rim, (o - UP * 0.2).normalize());
                        add(e, rim, -UP);
                        add(m + web * s, 0.65, -UP);
                        add(m + web * s, 0.65, (o - UP * 0.15).normalize());
                        add(m + foot * s, deep, (o - UP * 0.15).normalize());
                        add(m + foot * s, deep, -UP);
                    }
                }
            }
            out.left.push(Edge { p: p - (off * left).extend(0.), out: -side.xy() });
            out.right.push(Edge { p: p + (off * right).extend(0.), out: side.xy() });
        }
        let (rows, faces) = shape.faces();
        self.rows(first, n, rows, faces);
        // (one that lies on others has no underside)
        for (e, end) in ends.iter().enumerate() {
            let Some(End::Mouth(m)) = end else { continue };
            self.mouth(m, top, thick, under.is_some());
            out.mouths[e] = true;
            let edge = |l: &[DVec3], sign: f64| -> Vec<Edge> {
                let one = |w: &[DVec3]| {
                    let d = (w[1] - w[0]).xy();
                    (d.length() > 0.05).then(|| Edge { p: w[1], out: right(d) / d.length() * sign })
                };
                l.windows(2).filter_map(one).collect()
            };
            // (its left is this one's right where it leads out at the first end)
            if e == 0 {
                out.left.splice(0..0, edge(&m.right, 1.).into_iter().rev());
                out.right.splice(0..0, edge(&m.left, -1.).into_iter().rev());
            } else {
                out.left.extend(edge(&m.left, -1.));
                out.right.extend(edge(&m.right, 1.));
            }
        }
        // The beam is closed where another deck goes on, for that may have none.
        for e in (0..2).filter(|e| shape == Shape::Box && goes_on[*e]) {
            let k = first + if e == 0 { 0 } else { (n - 1) * rows };
            let d = line.from(e, 0.).d.extend(0.);
            let c = [6, 13, 7, 14].map(|i| self.corners[k + i]);
            self.face(c.map(|c| c.p()), if e == 0 { -d } else { d }, c.map(|c| f64::from(c.high)));
        }
        // Where nothing goes on it ends in a wall, down into the land also where that falls away beside it.
        for e in (0..2).filter(|e| closed && !goes_on[*e] && (near || !rest.lands[*e])) {
            let at = line.from(e, 0.);
            let (out, side) = (at.d.extend(0.) * if e == 0 { -1. } else { 1. }, right(at.d).extend(0.));
            let (l, r) = (at.p - side * at.sides.x, at.p + side * at.sides.y);
            let high = [l, at.p, r].map(|p| self.base.clear(p)).into_iter().fold(f64::NEG_INFINITY, f64::max);
            let deep = if under.is_some() { (thick * 0.6).max(high + 1.5) } else { 0.2 };
            self.face([l, r, l - UP * deep, r - UP * deep], out, [high, high, high - deep, high - deep]);
        }
        out.line = line;
        out
    }

    /// The pavements beside a deck's road go on on a slab, whose top is lower than the road: they come down to that within some
    /// metres. Else one would see in under the deck's end from there, as a dark line across the pavement.
    /// - `slab`: its line, as high as its top is drawn; `along`: which way the road goes on on that
    pub fn pavements(&mut self, end: &Option<End>, e: usize, slab: &Line, along: DVec2) {
        let Some(End::On(on)) = end else { return };
        let across = right(if e == 0 { -on.out } else { on.out }) * on.bent;
        let (p, last) = (on.at.xy(), slab.points.len() - 1);
        // The slab's top at a place, and how many metres that is inside its edge; none: before its first end or behind its last one.
        let top = |q: DVec2| {
            let (mut best, mut least) = (None, f64::INFINITY);
            for k in 1..=last {
                let (a, v) = (slab.points[k - 1], slab.points[k] - slab.points[k - 1]);
                let l = slab.along[k] - slab.along[k - 1];
                let u = q - a.xy();
                let s = u.dot(v.xy()) / l;
                let t = (s / l).clamp(0., 1.);
                let away = (u - v.xy() * t).length();
                if away >= least {
                    continue;
                }
                least = away;
                let (x, w) = (cross(u, v.xy()) / l, slab.sides[k - 1].lerp(slab.sides[k], t));
                let is_off = k == 1 && s < -0.05 || k == last && s > l + 0.05;
                best = (!is_off).then_some((a.z + v.z * t, if x > 0. { w.y - x } else { w.x + x }));
            }
            best
        };
        for (sign, side, rim) in [(-1., on.sides.x, on.rims.x), (1., on.sides.y, on.rims.y)] {
            if rim <= 0.1 {
                continue;
            }
            // (from a little inside the road's edge, which is over it)
            let (outer, inner) = (p + across * sign * side, p + across * sign * (side - rim - 0.1));
            // (one that climbs is as high as the joint a little further on: what counts is how low it is there)
            if top(inner + along * 0.06).is_some_and(|t| on.at.z - t.0 < 0.08) {
                continue;
            }
            // (it may begin a little further on)
            for long in [1.5, 2.5, 3.5] {
                let (near, mut far) = (inner + along * long, outer + along * long);
                let (Some(i), Some(o)) = (top(near), top(far)) else { continue };
                if i.1 <= 0. || o.1 <= -rim {
                    continue;
                }
                far += way(near - far) * (-o.1).max(0.);
                if (on.at.z - o.0).abs() >= 1. {
                    break;
                }
                // (it ends under the slab's top, by more than that may be off: thinned by 3 cm, and rounded by half of the mesh's step)
                let a = [outer.extend(on.at.z), far.extend(o.0 - 0.1)];
                let b = [inner.extend(on.at.z), near.extend(i.0 - 0.1)];
                let (l, r) = if (sign < 0.) == (e == 1) { (a, b) } else { (b, a) };
                self.face([l[0], r[0], l[1], r[1]], UP, [2.; 4]);
                break;
            }
        }
    }

    /// The last part of a deck, where it opens into another one: its edges are led round, and it goes in over that one's edge.
    fn mouth(&mut self, m: &Mouth, top: &Top, thick: f64, under: bool) {
        let (half, edge, tone, n) = (top.half(), top.width / 2., top.tone, m.left.len());
        if !self.base.whole {
            return self.mouth_from_afar(m, tone, edge, thick);
        }
        let first = self.corners.len();
        // (four more for the two lines along a road between wide rims: each lies in a strip that stays as wide as it is)
        let rows = if m.road.is_none() { 10 } else { 14 };
        let round = 0.3_f64.min(half / 3.);
        let inner = if m.road.is_none() { 0.9 } else { round * 1.5 };
        for k in 0..n {
            let (l, r) = (m.left[k], m.right[k]);
            // (it begins as the deck before it ends, or one would see between them)
            let straight = -right(way((r - l).xy()));
            let along = |l: &[DVec3]| if k == 0 { straight } else { along(l, k) };
            let left = -right(along(&m.left)).extend(0.);
            let right_ = right(along(&m.right)).extend(0.);
            let (hl, hr) = (self.base.clear(l), self.base.clear(r));
            let mut add = |p: DVec3, x: f64, down: f64, n: DVec3, high: f64| {
                self.corners.push(Corner::new(p - UP * down, n, tone, high - down).of(x, edge));
            };
            let deep = if under { thick * 0.6 } else { thick };
            add(l - left, -half + 1., thick, -UP, hl);
            add(l, -half, deep, (left - UP * 0.35).normalize(), hl);
            add(l, -half, 0., (left + UP).normalize(), hl);
            add(l - left * round, -half + round, 0., UP, hl);
            add(l - left * inner, -half + inner, 0., UP, hl);
            if let Some([a, b]) = &m.road {
                let x = edge + KERB;
                let (da, db) = (-right(along(a)).extend(0.), right(along(b)).extend(0.));
                add(a[k], -x, 0., UP, hl);
                add(a[k] - da * 0.9, -x + 0.9, 0., UP, hl);
                add(b[k] - db * 0.9, x - 0.9, 0., UP, hr);
                add(b[k], x, 0., UP, hr);
            }
            add(r - right_ * inner, half - inner, 0., UP, hr);
            add(r - right_ * round, half - round, 0., UP, hr);
            add(r, half, 0., (right_ + UP).normalize(), hr);
            add(r, half, deep, (right_ - UP * 0.35).normalize(), hr);
            add(r - right_, half - 1., thick, -UP, hr);
        }
        let faces: Vec<_> = (0..rows).map(|c| (c, (c + 1) % rows)).collect();
        self.rows(first, n, rows, if under { &faces } else { &faces[1..rows - 1] });
        // (over the other one's edge, and what is painted along that)
        self.strip(&m.edge, &m.lip, tone, edge);
        // (and what lies between its own last edge and that one's, where that bends away from it)
        if let Some(gap) = &m.gap {
            self.strip(gap, &m.edge, tone, edge);
        }
    }
    fn strip(&mut self, a: &[DVec3], b: &[DVec3], tone: u8, edge: f64) {
        let first = self.corners.len();
        for p in a.iter().zip(b).flat_map(|(a, b)| [*a, *b]) {
            let high = self.base.clear(p);
            self.put(Corner::new(p, UP, tone, high).of(0., edge));
        }
        self.rows(first, a.len(), 2, &[(0, 1)]);
    }
    /// The same from afar: every other piece of it, its top and its two sides.
    fn mouth_from_afar(&mut self, m: &Mouth, tone: u8, edge: f64, thick: f64) {
        let (n, first) = (m.left.len(), self.corners.len());
        let rows: Vec<_> = (0..n).filter(|k| *k == n - 1 || k % 2 == 0).collect();
        for &k in &rows {
            let (l, r) = (m.left[k], m.right[k]);
            let (side, hl, hr) = (way((r - l).xy()).extend(0.), self.base.clear(l), self.base.clear(r));
            for (p, n, high) in
                [(l, UP, hl), (r, UP, hr), (r - UP * thick, side, hr - thick), (l - UP * thick, -side, hl - thick)]
            {
                self.put(Corner::new(p, n, tone, high).of(0., edge));
            }
        }
        self.rows(first, rows.len(), 4, &STRIP);
        if let Some(gap) = &m.gap {
            self.strip(gap, &m.lip, tone, edge);
        }
    }
}
