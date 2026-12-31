//! Where a slip road runs into a carriageway. The survey leads its line beside that one and then, within the last few metres,
//! square onto that one's middle, for there its lines are joined. Nobody drives like that: here the lane goes on beside the
//! carriageway from where that hook begins, and grows narrower until it is part of it. Between the two is a pointed nose.
use super::ends::{Rest, RestLane};
use super::file::{place, Point, Structure, UNITS};
use super::index::{Index, METRES};
use super::joints::{Joints, Tip, ABOVE, LIP};
use super::Base;
use crate::line::Line;
use crate::{cross, right, smooth, through, upto, Frame};
use glam::{DVec2, DVec3, IVec2, IVec3, Vec2Swizzles as _, Vec3Swizzles as _};
use rustc_hash::{FxHashMap, FxHashSet};
use serde::{Deserialize, Serialize};
use std::rc::Rc;

/// A slip road as it is drawn: on beside the carriageway it runs into. What drives there goes as the road does.
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Led {
    /// Its line, and centimetres from that to its left and its right edge.
    pub points: Vec<Point>,
    pub sides: Vec<IVec2>,
    /// Metres at its two ends that are not the survey's (0: that end is as the survey has it), and metres the survey's line is
    /// long.
    pub lanes: [f64; 2],
    pub length: f64,
    /// The carriageway's pieces.
    pub onto: FxHashSet<usize>,
    /// What it covers, as `Point` counts.
    pub covers: [IVec2; 2],
}

pub struct Lane {
    /// Metres from the survey's end at which it leaves the survey's line.
    pub from: f64,
    /// From there on, as it runs out: its middle, and how far it reaches to its left and right. (Beside the carriageway its inner
    /// side may be less than none: its middle is over that one already.)
    points: Vec<DVec3>,
    sides: Vec<DVec2>,
    /// Which of the points its nose is at: where its parapet ends beside the carriageway's, from where on its inner side lies on
    /// that one and has no edge, and where its line meets that one's.
    wall: usize,
    rim: usize,
    tip: usize,
    /// That side is its right one, as it runs out.
    is_right: bool,
    /// What it runs beside and into.
    onto: FxHashSet<usize>,
}

/// Metres on from the survey's end over which a lane runs out, at the most. (What they usually are on a motorway: 150 m with its
/// taper, of which the first part is beside the slip road already.)
pub const RUNS_OUT: f64 = 110.;
/// Metres between the two at which the nose begins, over which it runs out into a point, and that this lies inside the
/// carriageway's edge: where its line is.
const BLUNT: f64 = 1.2;
const POINT: f64 = 12.;
const LINE: f64 = 0.4;
/// Metres between two edges at which nobody falls through any more, and no parapet stands.
pub const NARROW: f64 = 0.7;
/// Metres of a deck that are left between its two ends, at the least.
const LEFT: f64 = 8.;
/// Metres a slip road is long, at the least: what is shorter is the way round a corner of a crossing. And metres it may still be
/// beside the carriageway's middle where its hook begins; and before its end within which it turns.
const SHORTEST: f64 = 30.;
pub const FURTHEST: f64 = 24.;
const HOOK: f64 = 45.;

/// Whether a deck's line turns away from where it was going just before its end: the few of which that is so are looked at
/// closely.
fn turns(index: &Index, i: usize, e: usize) -> bool {
    let p = &index.file.pieces[i];
    let plain = matches!(p.structure, Structure::Plain | Structure::Beam | Structure::Ramp);
    if !p.goes_on[e] || !p.way.is_road() || p.body.is_some() || !plain || p.points.len() < 3 {
        return false;
    }
    let all = &index.file.points[p.points.clone()];
    let at = |k: usize| all[if e == 0 { k } else { all.len() - 1 - k }].xy().as_dvec2();
    let m = DVec2::new(place(all[0]).y.to_radians().cos(), 1.) * METRES;
    let (mut run, mut first): (f64, Option<DVec2>) = (0., None);
    for k in 1..all.len() {
        if run >= HOOK {
            break;
        }
        let v = (at(k) - at(k - 1)) * m;
        let l = v.length();
        if l <= 0.3 {
            continue;
        }
        match first {
            Some(f) if f.dot(v / l) < 0.94 => return true,
            Some(_) => {}
            None => first = Some(v / l),
        }
        run += l;
    }
    false
}

/// The carriageway from an end on: its line as high as its top, metres from that to its left and its right edge as they are
/// drawn, and the pieces it is made of.
#[derive(Default)]
struct Followed {
    points: Vec<DVec3>,
    sides: Vec<DVec2>,
    pieces: Vec<usize>,
}

impl Joints<'_> {
    /// How an end runs out beside the carriageway it comes to.
    pub fn lane(&self, i: usize, e: usize) -> Option<Rc<Lane>> {
        if let Some(k) = self.lanes.borrow().get(&(i * 2 + e)) {
            return k.clone();
        }
        // (the index has found the few there are; or this is it, looking for them)
        let index = self.base.index;
        let known = || index.led.get(&i).is_some_and(|l| l.lanes[e] > 0.);
        let may = if self.base.is_finding { turns(index, i, e) } else { known() };
        let mut out = may.then(|| self.slip(i, e)).flatten().map(Rc::new);
        if let (1, Some(a)) = (e, &out) {
            if self.lane(i, 0).is_some_and(|b| self.length(i) - a.from - b.from < LEFT) {
                out = None;
            }
        }
        self.lanes.borrow_mut().insert(i * 2 + e, out.clone());
        out
    }

    fn follow(&self, start: Tip, far: f64, is_bank: bool) -> Followed {
        let (mut at, mut run, mut out) = (start, 0., Followed::default());
        while run < far
            && !out.pieces.contains(&at.0)
            && self.base.index.file.pieces[at.0].structure.is_bank() == is_bank
        {
            let d = self.drawn(at.0, f64::INFINITY);
            let n = d.line.points.len();
            for k in 0..n {
                let j = if at.1 == 0 { k } else { n - 1 - k };
                let p = d.line.points[j] - DVec3::Z * d.sink;
                let s = if at.1 == 0 { d.line.sides[j] } else { d.line.sides[j].yx() };
                if let (0, Some(last), Some(side)) = (k, out.points.last_mut(), out.sides.last_mut()) {
                    (*last, *side) = ((*last + p) / 2., (*side + s) / 2.);
                } else {
                    out.points.push(p);
                    out.sides.push(s);
                }
            }
            out.pieces.push(at.0);
            run += d.line.length();
            let Some(n) = self.partner(at.0, 1 - at.1) else { break };
            at = n;
        }
        out
    }

    fn slip(&self, i: usize, e: usize) -> Option<Lane> {
        if self.partner(i, e).is_some() {
            return None;
        }
        let file = &self.base.index.file;
        let (mine, tip) = (self.deck(i), self.inward(i, e).at);
        let (whole, sign, is_bank) =
            (mine.line.length(), if e == 0 { -1. } else { 1. }, file.pieces[i].structure.is_bank());
        if whole <= SHORTEST {
            return None;
        }
        // So many metres before its end, and which way it runs out there.
        let run = |s: f64| {
            let a = mine.line.from(e, s);
            (a.p, a.d * sign, if e == 0 { a.sides.yx() } else { a.sides })
        };
        // The carriageway: what goes on there as this one was going before it turned, and what that comes from.
        let was = run(25_f64.min(whole - LEFT)).1;
        let (mut ahead, mut most): (Option<Tip>, f64) = (None, 0.7);
        for (j, f) in self.beside(i, e, 1.).into_iter().flat_map(|j| [(j, 0), (j, 1)]) {
            let it = self.inward(j, f);
            let c = it.d.dot(was);
            if self.is_on(j, f) && c > most && it.at.distance(tip) < 1. && self.partner(j, f).is_some() {
                (ahead, most) = (Some((j, f)), c);
            }
        }
        let ahead = ahead?;
        let back = self.partner(ahead.0, ahead.1).filter(|b| b.0 != i)?;
        let (on, from) = (self.follow(ahead, RUNS_OUT + 5., is_bank), self.follow(back, HOOK + 5., is_bank));
        if on.points.len() < 2 || from.points.len() < 2 {
            return None;
        }
        let points: Vec<_> = from.points.iter().rev().chain(&on.points[1..]).copied().collect();
        let sides: Vec<_> = from.sides.iter().rev().map(|s| s.yx()).chain(on.sides[1..].iter().copied()).collect();
        let axis = Line::new(&points, &sides);
        // Metres along that, and to its right.
        let place = |q: DVec2| {
            let (mut best, mut least) = ((0., 0.), f64::INFINITY);
            for k in 1..axis.points.len() {
                let p = axis.points[k - 1].xy();
                let (d, l) = (axis.points[k].xy() - p, axis.along[k] - axis.along[k - 1]);
                let u = q - p;
                let t = (u.dot(d) / (l * l)).clamp(0., 1.);
                let away = (u - d * t).length();
                if away < least {
                    (least, best) = (away, (axis.along[k - 1] + l * t, cross(u, d) / l));
                }
            }
            best
        };
        // Where the hook begins: before it the two run nearly side by side.
        let turned: Vec<(f64, f64)> = through(0.5, HOOK.min(whole - LEFT), 1.)
            .map(|s| {
                let r = run(s);
                (s, r.1.dot(axis.at(place(r.0.xy()).0).d).clamp(-1., 1.).acos())
            })
            .collect();
        let least = turned.iter().map(|t| t.1).reduce(f64::min)?;
        let sharp = turned.iter().take(8).map(|t| t.1).fold(0., f64::max);
        if least >= 0.6 || sharp <= least + 0.35 {
            return None;
        }
        let start = turned.iter().find(|t| t.1 < least + 0.1)?.0;
        let r = run(start);
        let at = place(r.0.xy());
        if at.0 <= 0.5 || at.1.abs() >= FURTHEST {
            return None;
        }
        let is_right = at.1 > 0.;
        let (side, y0, d) = (if is_right { 1. } else { -1. }, at.1.abs(), axis.at(at.0).d);
        let (inner, outer) = if is_right { (r.2.x, r.2.y) } else { (r.2.y, r.2.x) };
        let onto: FxHashSet<usize> = on.pieces.iter().chain(&from.pieces).copied().collect();
        let slim = outer.min(file.pieces[i].width / 2. + 0.6);
        let slope = (r.1.dot(right(d)) * side / r.1.dot(d).max(0.3)).min(0.);
        let node = place(tip).0;
        let above = r.0.z - mine.sink - axis.at(at.0).p.z - ABOVE;
        let mut end = (node + RUNS_OUT).min(axis.length() - 1.);
        // Metres to the carriageway's edge on that side.
        let edge = |a: f64| {
            let s = axis.at(a).sides;
            if is_right {
                s.y
            } else {
                s.x
            }
        };
        // (what it would run into makes it shorter, or there is no room for one)
        for _ in 0..3 {
            // (its hard shoulder ends on the way: else its middle would come to lie past the carriageway's)
            let (y1, long) = (edge(end) - 0.15 - slim, end - at.0);
            let first = slope.max(-3. * (y0 - y1) / long.max(1.));
            if y0 - y1 <= 1. || long <= ((y0 - y1) * 4.).max(30.) {
                return None;
            }
            let reach = |a: f64| outer + (slim - outer) * smooth((a - at.0) / long);
            let off = |a: f64| {
                let t = (a - at.0) / long;
                let u = 1. - t;
                (1. + 2. * t) * u * u * y0 + t * u * u * long * first + t * t * (3. - 2. * t) * y1
            };
            // (not before it has come to the carriageway's height, no steeper than a deck comes to the land)
            let soonest = at.0 + (if above.abs() > 0.1 { above.abs() * 14. } else { 0. }).max(0.5);
            let gap = |a: f64| off(a) - inner - edge(a);
            let nose = upto(soonest, end - 8., 0.5).find(|a| gap(*a) <= BLUNT)?;
            // From there on its edge comes nearer than its middle does, in one bend, and on to the line that is painted along the
            // carriageway: so the walls and the lines of both end at one place.
            let tip = nose + if gap(nose) > 0.3 { POINT.min(end - 2. - nose) } else { 0. };
            let left = |a: f64| {
                let u = if a >= tip {
                    1.
                } else if a > nose {
                    (a - nose) / (tip - nose)
                } else {
                    0.
                };
                gap(a).max(0.) * (1. - u * u) - LINE * u * u
            };
            let reached = |m: f64| upto(nose, tip, 0.1).find(|a| left(*a) <= m).unwrap_or(tip);
            // (the walls may come that near before the nose, where it is not yet as high as the carriageway)
            let low = nose.min(at.0 + if above.abs() > 0.9 { above.abs() * 14. } else { 0.5 });
            let rim = reached(0.);
            let wall = upto(low, nose, 0.1).find(|a| gap(*a) <= NARROW).unwrap_or_else(|| reached(NARROW));
            let mut rows = vec![(tip + 0.3, true), (end, true)];
            let far = |rows: &[(f64, bool)], a: f64, most: f64| rows.iter().all(|r| (r.0 - a).abs() >= most);
            for a in [tip, rim, wall, nose] {
                if far(&rows, a, 0.25) {
                    rows.push((a, false));
                }
            }
            for a in upto(nose + 2., tip - 1., 2.) {
                if far(&rows, a, 0.7) {
                    rows.push((a, false));
                }
            }
            rows.extend(
                upto(at.0 + 5., end - 2., 5.).filter(|a| *a < nose - 1.5 || *a > tip + 1.8).map(|a| (a, a > nose)),
            );
            rows.sort_by(|a, b| a.0.total_cmp(&b.0));
            let row = |a: f64| {
                let near = |k: &usize, l: &usize| (rows[*k].0 - a).abs().total_cmp(&(rows[*l].0 - a).abs());
                (0..rows.len()).min_by(near).unwrap_or(0)
            };
            let mut out = Lane {
                from: start,
                points: vec![],
                sides: vec![],
                wall: row(wall),
                rim: row(rim),
                tip: row(tip),
                is_right: !is_right,
                onto: onto.clone(),
            };
            let mut stop = false;
            for &(a, is_on) in &rows {
                let (c, y) = (axis.at(a), off(a));
                let across = right(c.d) * side;
                let (outer, q) = (reach(a), c.p.xy() + across * y);
                // (it comes to the carriageway's height up to the nose)
                let z = c.p.z + ABOVE + above * (1. - smooth((a - at.0) / (nose - at.0).max(0.5)));
                for x in [0., outer] {
                    self.base.index.each(self.base.frame.degrees(q + across * x), DVec2::ZERO, 0., false, |s| {
                        stop |= s.piece != i && !onto.contains(&s.piece) && (s.height - z).abs() < 3.;
                    });
                }
                if stop {
                    end = a - 6.;
                    break;
                }
                let into = y - edge(a) + if is_on { LIP } else { -left(a) };
                out.points.push(q.extend(z + mine.sink));
                out.sides.push(if out.is_right { DVec2::new(outer, into) } else { DVec2::new(into, outer) });
            }
            if !stop {
                return Some(out);
            }
        }
        None
    }

    /// A deck as it is drawn: with its lanes in place of the survey's hooks.
    pub fn led(&self, i: usize) -> Rest {
        let mut rest = self.deck(i).rest;
        for e in [1, 0] {
            let Some(lane) = self.lane(i, e) else { continue };
            if !rest.line.cut(lane.from, e == 1) {
                continue;
            }
            let was = std::mem::take(&mut rest.line);
            let (points, sides): (Vec<_>, Vec<_>) = if e == 1 {
                (
                    was.points.iter().chain(&lane.points).copied().collect(),
                    was.sides.iter().chain(&lane.sides).copied().collect(),
                )
            } else {
                (
                    lane.points.iter().rev().chain(&was.points).copied().collect(),
                    lane.sides.iter().rev().map(|s| s.yx()).chain(was.sides.iter().copied()).collect(),
                )
            };
            rest.line = Line::new(&points, &sides);
            let line = &rest.line;
            if e == 0 {
                rest.start = line.length() - was.length() - lane.from;
            }
            // (by its place: a line leaves out what lies within 5 cm of the point before)
            let before = |k: usize| {
                let p = lane.points[k];
                let near = |a: &usize, b: &usize| {
                    line.points[*a].distance_squared(p).total_cmp(&line.points[*b].distance_squared(p))
                };
                let n = (0..line.points.len()).min_by(near).unwrap_or(0);
                if e == 1 {
                    line.length() - line.along[n]
                } else {
                    line.along[n]
                }
            };
            rest.lanes[e] = Some(RestLane {
                long: line.length() - was.length(),
                wall: before(lane.wall),
                over: before(lane.rim),
                tip: before(lane.tip),
                is_right: lane.is_right == (e == 1),
                onto: lane.onto.clone(),
            });
        }
        rest
    }
}

/// All slip roads that run out so, as they are drawn, for those that drive there. (On no land: what a deck comes down to that is
/// added where it is known, as for all others.)
pub fn led(index: &Index) -> FxHashMap<usize, Led> {
    let file = &index.file;
    let mut out = FxHashMap::default();
    for i in 0..file.pieces.len() {
        let Some(e) = (0..2).find(|e| turns(index, i, *e)) else { continue };
        let base = Base::finding(index, Frame::new(place(file.tip(i, e))));
        let near = Joints::new(&base);
        let rest = near.led(i);
        if rest.lanes.iter().all(Option::is_none) {
            continue;
        }
        let points: Vec<IVec3> = rest
            .line
            .points
            .iter()
            .map(|p| {
                let at = base.frame.degrees(p.xy()) * UNITS;
                DVec3::new(at.x, at.y, p.z * 100.).round().as_ivec3()
            })
            .collect();
        let sides: Vec<_> = rest.line.sides.iter().map(|s| (*s * 100.).round().as_ivec2()).collect();
        let wide = sides.iter().map(|s| s.max_element()).max().unwrap_or(0);
        let room = super::index::room(f64::from(wide) / 100.);
        let one = |f: fn(IVec2, IVec2) -> IVec2| points.iter().map(|p| p.xy()).reduce(f).unwrap_or_default();
        let covers = [one(IVec2::min) - room, one(IVec2::max) + room];
        let lanes = [0, 1].map(|e| rest.lanes[e].as_ref().map_or(0., |l| l.long));
        let onto = rest.lanes.iter().flatten().flat_map(|l| l.onto.iter().copied()).collect();
        out.insert(i, Led { points, sides, lanes, length: near.length(i), onto, covers });
    }
    out
}
