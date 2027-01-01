//! Parapets and railings: along the edges of a deck at which one would fall.
use super::deck::{Drawn, Edge};
use super::ends::Rest;
use super::file::Structure;
use super::joints::corner;
use super::lanes::NARROW;
use super::mesh::{Corner, Layer, Maker, FENCE, LOWER, RAILING};
use super::{margins, Kind};
use crate::line::{kept, Line};
use crate::{cross, right, UP};
use glam::{DVec2, DVec3, Vec3Swizzles as _};
use rustc_hash::FxHashSet;

/// Metres down to the land or a slab from which on a parapet stands at an edge.
const FALL: f64 = 0.6;
/// Metres beyond an edge at which another one's slab has to lie for no parapet to stand there. With a gap between somebody falls;
/// and where it ends soon after the edge neither of the two had one, for its own has none so near to a deck.
const SLAB_AT: [f64; 3] = [0.1, 0.5, 1.];
/// The sine of the angle from which on a road runs across an edge (17 degrees).
const ACROSS: f64 = 0.3;
/// All round a deck, and as high, as far as it matters for an edge.
const FAR: DVec3 = DVec3::new(4.2, 4.2, 0.9);

/// Another deck near an edge, in metres round the square's middle.
pub struct Beside {
    /// Its middle line with its height, and the box round that as far as it matters.
    line: Vec<DVec3>,
    low: DVec3,
    high: DVec3,
    /// Half its width at each of these, the widest of them, and how far beside that nobody falls between the two.
    wide: Vec<f64>,
    half: f64,
    room: f64,
    /// Its left and its right edge at each of these, if it is a slab and not the deck on it.
    rims: Vec<[DVec2; 2]>,
    /// Its ends that may open into another one, wider there, and the way it comes from.
    mouths: Vec<(usize, DVec2, DVec2)>,
}
impl Beside {
    pub fn new(l: &Line, room: f64, is_slab: bool) -> Self {
        let middle = |k: usize| {
            let (s, d) = (l.sides[k], l.at(l.along[k]).d);
            l.points[k] + (right(d) * ((s.y - s.x) / 2.)).extend(0.)
        };
        let line: Vec<_> = (0..l.points.len()).map(middle).collect();
        let wide: Vec<_> = l.sides.iter().map(|s| (s.x + s.y) / 2.).collect();
        let rim = |k: usize| {
            let (q, s, side) = (l.points[k].xy(), l.sides[k], right(l.at(l.along[k]).d));
            [q - side * s.x, q + side * s.y]
        };
        Self {
            low: line.iter().copied().fold(DVec3::INFINITY, DVec3::min),
            high: line.iter().copied().fold(DVec3::NEG_INFINITY, DVec3::max),
            half: wide.iter().copied().fold(0., f64::max),
            rims: if is_slab { (0..l.points.len()).map(rim).collect() } else { vec![] },
            line,
            wide,
            room,
            mouths: vec![],
        }
    }
    /// This end may open into another one.
    pub fn open(&mut self, e: usize) {
        let n = self.line.len();
        if n > 1 {
            let (a, b) = if e == 0 { (self.line[0], self.line[1]) } else { (self.line[n - 1], self.line[n - 2]) };
            self.mouths.push((e, a.xy(), (b - a).xy()));
        }
    }
}
/// A part of such a line that may matter for a part of an edge.
#[derive(Clone)]
struct Stretch {
    a: DVec3,
    d: DVec3,
    half: f64,
    more: f64,
    room: f64,
    /// Of a slab its four corners.
    slab: Option<[DVec2; 4]>,
    /// It lies on the slab whose edge that is: it closes it only where it runs across it, not where it runs along inside.
    is_over: bool,
    /// The box in which it may close an edge.
    low: DVec3,
    high: DVec3,
    /// An end of it that opens into another one: where, and the way it comes from; and whether over the rim beside that one's road:
    /// its sides are led round at the road, not at the edge.
    mouth: Option<(DVec2, DVec2, bool)>,
}
impl Stretch {
    fn meets(&self, l: DVec3, h: DVec3) -> bool {
        self.low.cmplt(h).all() && self.high.cmpgt(l).all()
    }
    fn is_near(&self, p: DVec3) -> bool {
        p.xy().cmpgt(self.low.xy()).all() && p.xy().cmplt(self.high.xy()).all()
    }
    /// How far along it a place is: 0…1.
    fn part(&self, p: DVec3) -> f64 {
        let (f, l2) = (self.d.xy(), self.d.xy().length_squared());
        if l2 > 0. {
            ((p - self.a).xy().dot(f) / l2).clamp(0., 1.)
        } else {
            0.
        }
    }
    /// Whether it closes the edge at this place of it, where that runs along `way`.
    /// - `corner`: metres that the sides of one that crosses the rim are apart from it there already
    fn closes(&self, p: DVec3, way: DVec2, corner: f64) -> bool {
        if self.slab.is_some() || !self.is_near(p) {
            return false;
        }
        let (f, t) = (self.d.xy(), self.part(p));
        let (away, half) = (((p - self.a).xy() - f * t).length(), self.half + self.more * t);
        if away >= half + FAR.x || (self.a.z + self.d.z * t - p.z).abs() >= FAR.z {
            return false;
        }
        if self.is_over {
            return away < half && cross(way, f).abs() > ACROSS * f.length() * way.length();
        }
        if away < half + self.room {
            return true;
        }
        // (on the side it comes from)
        self.mouth.is_some_and(|(at, from, crosses)| {
            let m = p.xy() - at;
            m.dot(from) > 0. && if crosses { away < half + corner } else { m.length() < half + 6. }
        })
    }
    /// Whether a slab lies there as it is drawn, no lower than nobody falls. (Its width can change by metres within two: round its
    /// middle line it would reach too far there.)
    fn carries(&self, p: DVec3) -> bool {
        let Some(c) = self.slab.filter(|_| self.is_near(p)) else { return false };
        let crosses = |i: &usize| {
            let (a, b) = (c[*i], c[(i + 3) % 4]);
            (a.y > p.y) != (b.y > p.y) && p.x < a.x + (b.x - a.x) * (p.y - a.y) / (b.y - a.y)
        };
        let down = p.z - self.a.z - self.d.z * self.part(p);
        (0..4).filter(crosses).count() % 2 == 1 && down < FALL && down > -FAR.z
    }
}

/// Metres of height, and of thickness; of a railing: 0.
struct Fence {
    high: f64,
    thick: f64,
}
/// An edge there, and which way it runs.
type Place = (Edge, DVec2);
/// A place of a parapet, and whether it ends there.
type Post = (Edge, bool);

impl Maker<'_> {
    /// - `after`: the decks that go on straight from its first and from its last end (`Joints::followers`): the parapets of both are one
    ///   there
    /// - `is_slab`: its own pieces are roads that lie on it, and may leave it over its edge
    /// - `over`: metres beside its road, to its left and its right, if a piece may come over that to the road
    #[allow(clippy::too_many_arguments)]
    pub fn fences(
        &mut self,
        d: &Drawn,
        rest: &Rest,
        kind: Kind,
        structure: Structure,
        after: &[Vec<usize>; 2],
        is_slab: bool,
        over: Option<DVec2>,
        own: &dyn Fn(usize) -> bool,
    ) {
        // (a short one that comes to a road is all mouth but for its last metres on the land: its parapets are those of its mouth)
        let is_mouth =
            d.line.length() < rest.line.length() / 2. && (d.mouths[0] && rest.lands[1] || d.mouths[1] && rest.lands[0]);
        let long = if is_mouth { rest.line.length() } else { d.line.length() };
        if !self.base.whole || long <= 3. || d.left.len() < 2 {
            return;
        }
        let onto: FxHashSet<usize> = rest.lanes.iter().flatten().flat_map(|l| l.onto.iter().copied()).collect();
        let is_walled = kind.is_walled || structure == Structure::Arch && kind.is_rail;
        let fence = if is_walled { Fence { high: 0.95, thick: 0.28 } } else { Fence { high: 1.05, thick: 0. } };
        let mut edges: Vec<(Vec<Edge>, [bool; 2], f64)> = vec![];
        for (is_right, edge) in [(false, &d.left), (true, &d.right)] {
            let (mut line, mut ends) = (edge.clone(), rest.lands);
            // (between a lane and its carriageway up to the nose, where that one's ends, too)
            for (e, lane) in rest.lanes.iter().enumerate() {
                let Some(lane) = lane.as_ref().filter(|l| l.is_right == is_right) else { continue };
                let n = d.line.points.len();
                let away = |k: usize| if e == 0 { d.line.along[k] } else { d.line.length() - d.line.along[n - 1 - k] };
                let Some(k) = (1..n).find(|k| away(*k) >= lane.wall).filter(|k| *k < line.len()) else {
                    line.clear();
                    break;
                };
                let m = line.len();
                let (a, b) = if e == 0 { (line[k - 1], line[k]) } else { (line[m - k], line[m - 1 - k]) };
                let t = (lane.wall - away(k - 1)) / (away(k) - away(k - 1)).max(0.01);
                let new = Edge { p: a.p.lerp(b.p, t), out: b.out };
                if e == 0 {
                    line.splice(..k, [new]);
                } else {
                    line.splice(m - k.., [new]);
                }
                ends[e] = true;
            }
            if line.len() < 2 {
                continue;
            }
            // (on over the walls beside the road)
            for e in (0..2).filter(|e| rest.lands[*e]) {
                let far = if is_right { rest.walls[e].y } else { rest.walls[e].x };
                let out = d.line.from(e, 0.).d * if e == 0 { -far } else { far };
                let k = if e == 0 { 0 } else { line.len() };
                let a = line[k.min(line.len() - 1)];
                line.insert(k, Edge { p: a.p + out.extend(0.), out: a.out });
            }
            let corner = over.map_or(0., |o| corner(if is_right { o.y } else { o.x }));
            edges.push((line, ends, corner));
        }
        // (what lies beside it is looked up once for both)
        let all = || edges.iter().flat_map(|e| &e.0).map(|e| e.p);
        let (Some(low), Some(high)) = (all().reduce(DVec3::min), all().reduce(DVec3::max)) else { return };
        let ours = |i: usize| own(i) || after[0].contains(&i) || after[1].contains(&i);
        let near = self.beside(low, high, &ours, &|i| is_slab && own(i), &onto, over.is_some());
        let least = if is_mouth { 5_f64.min(long * 0.2) } else { 5. };
        let goes_on = [0, 1].map(|e: usize| !after[e].is_empty());
        for (line, ends, corner) in edges {
            for run in self.runs(&line, &near, corner, least, ends, goes_on) {
                self.raise(&fence, &run);
            }
        }
    }

    /// The other decks near a box: most have none.
    /// - `over`: its own, if it is a slab: the roads on it
    /// - `onto`: the pieces of a carriageway this one runs into: there the edge ends right at that one's, and at that of the slab under
    ///   it.
    /// - `crosses`: a piece may come over a rim to the road
    fn beside(
        &mut self,
        a: DVec3,
        b: DVec3,
        own: &dyn Fn(usize) -> bool,
        over: &dyn Fn(usize) -> bool,
        onto: &FxHashSet<usize>,
        crosses: bool,
    ) -> Vec<Stretch> {
        let base = self.base;
        let file = &base.index.file;
        let joints = &self.joints;
        let mut out: Vec<Stretch> = vec![];
        let mut add = |o: &Beside, i: Option<usize>, is_onto: bool, is_over: bool| {
            let far = FAR + DVec3::new(o.half, o.half, 0.);
            if (o.low - far).cmpge(b).any() || (o.high + far).cmple(a).any() {
                return;
            }
            let mouths: Vec<_> = o
                .mouths
                .iter()
                .filter(|_| !is_onto && !is_over)
                .map(|m| (m.1, m.2, crosses && i.is_some_and(|i| joints.crosses(i, m.0))))
                .collect();
            for k in 1..o.line.len() {
                let (p, q) = (o.line[k - 1], o.line[k]);
                let s = Stretch {
                    a: p,
                    d: q - p,
                    half: o.wide[k - 1],
                    more: o.wide[k] - o.wide[k - 1],
                    room: if is_onto { 0. } else { o.room },
                    slab: o.rims.get(k).map(|n| [o.rims[k - 1][0], o.rims[k - 1][1], n[1], n[0]]),
                    is_over,
                    low: p.min(q) - far,
                    high: p.max(q) + far,
                    mouth: None,
                };
                if s.meets(a, b) {
                    out.extend(mouths.iter().map(|m| Stretch { mouth: Some(*m), ..s.clone() }));
                    out.push(s);
                }
            }
        };
        let (mut slabs, mut ours): (FxHashSet<usize>, FxHashSet<usize>) = Default::default();
        let corner = |p: DVec3, by: f64| base.frame.degrees(p.xy() + by);
        for i in base.index.pieces(corner(a, -5.), corner(b, 5.)) {
            let is_over = over(i);
            if let Some(b) = file.pieces[i].body {
                if own(i) { &mut ours } else { &mut slabs }.insert(b);
            }
            if own(i) && !is_over || self.laned.iter().any(|l| l.0 == i) {
                continue;
            }
            let other = self.others.entry(i).or_insert_with(|| {
                let p = &file.pieces[i];
                let mut out = Beside::new(
                    &base.line_of(p, margins(p) + p.width / 2.),
                    if p.body.is_none() { NARROW } else { 1.3 },
                    false,
                );
                (0..2).filter(|e| p.way.is_road() && p.goes_on[*e]).for_each(|e| out.open(e));
                out
            });
            add(other, Some(i), onto.contains(&i), is_over);
        }
        for (i, deck) in self.laned.iter().filter(|l| !own(l.0)) {
            add(deck, Some(*i), false, false);
        }
        // (another one's slab, too, though no road on it comes near: nobody falls onto that)
        slabs.extend(onto.iter().filter_map(|i| file.pieces[*i].body));
        let mut slabs: Vec<_> = slabs.difference(&ours).copied().collect();
        slabs.sort_unstable();
        for b in slabs {
            let slab = self.others.entry(file.pieces.len() + b).or_insert_with(|| {
                // (its top is drawn lower than its line; from there on as for the land)
                let mut line = base.body_line(b);
                line.points.iter_mut().for_each(|p| p.z -= LOWER);
                Beside::new(&line, 0., true)
            });
            add(slab, None, true, false);
        }
        out
    }

    /// The parts of an edge at which one would fall: not where another deck lies beside it or opens into it, nor where the land is as
    /// high.
    /// - `least`: metres a parapet is long; `cut`: whether its first and its last end is one, and nothing goes on there; `goes_on`:
    ///   whether the next deck's begins there
    fn runs(
        &self,
        edge: &[Edge],
        all: &[Stretch],
        corner: f64,
        least: f64,
        cut: [bool; 2],
        goes_on: [bool; 2],
    ) -> Vec<Vec<Post>> {
        let mut along = vec![0.];
        for w in edge.windows(2) {
            along.push(along[along.len() - 1] + w[0].p.xy().distance(w[1].p.xy()));
        }
        let whole = along[along.len() - 1];
        if whole <= 2. {
            return vec![];
        }
        let at = |s: f64| -> Place {
            let i = along.partition_point(|a| *a < s).clamp(1, edge.len() - 1) - 1;
            let (l, a, b) = (along[i + 1] - along[i], edge[i], edge[i + 1]);
            let t = if l > 1e-6 { ((s - along[i]) / l).clamp(0., 1.) } else { 0. };
            let out = a.out.lerp(b.out, t);
            let out = if out.length() > 0.1 { out.normalize() } else { b.out };
            (Edge { p: a.p.lerp(b.p, t), out }, (b.p - a.p).xy())
        };
        let n = ((whole / 2.5).ceil() as usize).max(1);
        let one = whole / n as f64;
        let places: Vec<Place> = (0..=n).map(|k| at(one * k as f64)).collect();
        let is_open = |near: &[Stretch], (e, way): &Place, slabs: bool| {
            let beside_slab = || {
                near.iter().any(|s| s.slab.is_some())
                    && SLAB_AT.iter().all(|m| near.iter().any(|s| s.carries(e.p + (e.out * *m).extend(0.))))
            };
            !near.iter().any(|s| s.closes(e.p, *way, corner))
                && !(slabs && beside_slab())
                && self.base.ground(e.p.xy() + e.out * 0.5).is_none_or(|g| g < e.p.z - FALL)
        };
        // Where one begins between a place at which there is none and one at which there is, to 15 cm.
        let border = |near: &[Stretch], none: f64, some: f64| {
            let (mut a, mut b) = (none, some);
            for _ in 0..4 {
                let m = (a + b) / 2.;
                if is_open(near, &at(m), true) {
                    b = m;
                } else {
                    a = m;
                }
            }
            b
        };
        // (whether only another one's slab ends it there)
        let cut_by_slab = |near: &[Stretch], s: f64| is_open(near, &at(s), false);
        let mut from: Option<(f64, bool)> = None;
        let mut ends: Vec<(f64, f64, bool)> = vec![];
        let mut near: Vec<Stretch> = vec![];
        for (k, place) in places.iter().enumerate() {
            // (of what lies beside the whole of it only what does so within 40 m)
            if k % 16 == 0 && !all.is_empty() {
                let some = || places[k.saturating_sub(1)..=n.min(k + 15)].iter().map(|p| p.0.p);
                let low = some().fold(DVec3::INFINITY, DVec3::min);
                let high = some().fold(DVec3::NEG_INFINITY, DVec3::max);
                near = all.iter().filter(|s| s.meets(low, high)).cloned().collect();
            }
            let s = one * k as f64;
            match (is_open(&near, place, true), from) {
                (true, None) => {
                    let f = if k == 0 { 0. } else { border(&near, s - one, s) };
                    from = Some((f, k > 0 && cut_by_slab(&near, f - 0.2)));
                }
                (false, Some((f, is_rest))) => {
                    let e = border(&near, s, s - one);
                    ends.push((f, f.max(e), is_rest || cut_by_slab(&near, e + 0.2)));
                    from = None;
                }
                _ => {}
            }
        }
        ends.extend(from.map(|(f, is_rest)| (f, whole, is_rest)));
        // (what is short is no parapet, unless the bridge is, or it is the last bit of the next one's, or what a slab leaves of a longer
        // one)
        let is_long = |&(a, b, is_rest): &(f64, f64, bool)| {
            let goes_on = a < 0.01 && goes_on[0] || b > whole - 0.01 && goes_on[1];
            b - a > if is_rest || goes_on { 1. } else { least.min(whole * 0.4) }
        };
        let run = |(a, b, _): (f64, f64, bool)| {
            let mut run = vec![(at(a).0, cut[0] || a > 0.01)];
            let between = |k: &usize| along[*k] > a + 0.05 && along[*k] < b - 0.05;
            run.extend((0..edge.len()).filter(between).map(|k| (edge[k], false)));
            run.push((at(b).0, cut[1] || b < whole - 0.01));
            run
        };
        ends.into_iter().filter(is_long).map(run).collect()
    }

    fn raise(&mut self, f: &Fence, all: &[Post]) {
        // Without the places that lie on the line between two others, to 2 cm to a side and 1 cm up: the deck needs those for its beam,
        // or for its other edge.
        let keep = kept(all.len(), |a, b, k| {
            let (p, d, q) = (all[a].0.p, all[b].0.p - all[a].0.p, all[k].0.p);
            let t = ((q - p).xy().dot(d.xy()) / d.xy().length_squared().max(1e-9)).clamp(0., 1.);
            let v = q - p - d * t;
            (v.xy().length() / 0.02).max(v.z.abs() / 0.01)
        });
        let run: Vec<Post> = keep.into_iter().map(|k| all[k]).collect();
        let first = self.corners.len();
        if f.thick <= 0. {
            // A railing is a veil with a slim handrail.
            for (e, _) in &run {
                let n = e.out.extend(0.);
                let p = e.p - n * 0.06;
                self.put(Corner::new(p, n, RAILING, 3.));
                self.put(Corner::new(p + UP * f.high, n, RAILING, 3.).of(0., f.high));
            }
            self.layer = Layer::Veil;
            self.rows(first, run.len(), 2, &[(0, 1)]);
            self.layer = Layer::Near;
            for k in 1..run.len() {
                let [a, b] = [k * 2 - 1, k * 2 + 1].map(|i| self.corners[first + i].p());
                self.rope(a, b, 0.045, f.high);
            }
            self.layer = Layer::Solid;
            return;
        }
        self.layer = Layer::Near;
        // (it rises at its ends, within a metre)
        let mut line: Vec<(DVec3, DVec3, f64)> = run.iter().map(|(e, _)| (e.p, e.out.extend(0.), f.high)).collect();
        for e in (0..2).filter(|e| run[e * (run.len() - 1)].1) {
            let n = line.len();
            let (a, b) = if e == 0 { (0, 1) } else { (n - 1, n - 2) };
            let v = line[b].0 - line[a].0;
            let new = (line[a].0 + v * 0.45_f64.min(1. / v.length().max(0.1)), line[a].1, f.high);
            line[a].2 = 0.3;
            line.insert(if e == 0 { 1 } else { n - 1 }, new);
        }
        for (p, out, high) in &line {
            for (inside, z, n) in [
                (0., 0., *out),
                (0., *high, *out),
                (0., *high, UP),
                (f.thick, *high, UP),
                (f.thick, *high, -*out),
                (f.thick, 0., -*out),
            ] {
                self.put(Corner::new(*p - *out * inside + UP * z, n, FENCE, 3. + z).of(0., z));
            }
        }
        let n = line.len();
        self.rows(first, n, 6, &[(0, 1), (2, 3), (4, 5)]);
        for e in 0..2 {
            let (k, a, b) = if e == 0 { (first, 0, 1) } else { (first + (n - 1) * 6, n - 1, n - 2) };
            let v = (line[a].0 - line[b].0).xy();
            let out = if v.length() > 0.01 { v.normalize() } else { DVec2::X }.extend(0.);
            let c = [0, 1, 5, 4].map(|c| {
                let was = self.corners[k + c];
                self.put(Corner::new(was.p(), out, FENCE, 3.).of(0., f64::from(was.edge)))
            });
            self.quad(c);
        }
        self.layer = Layer::Solid;
    }
}
