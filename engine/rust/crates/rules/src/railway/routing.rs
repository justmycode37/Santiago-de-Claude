//! Directed switch search and platform alignment. Lengths inside a stop's local plane are in metres.
use super::{geometry::*, survey::*};
use crate::geo::seg_at;
use serde::{Deserialize, Serialize};
use std::collections::{HashMap, HashSet};

#[derive(Deserialize)]
pub(super) struct Part {
    pub line: Line,
    pub before: f64,
    pub beyond: f64,
    pub into: bool,
}
#[derive(Serialize, Deserialize, Clone)]
pub(super) struct Lead {
    pub pts: Vec<Point>,
    pub metres: f64,
}
#[derive(Serialize, Deserialize, Clone)]
pub(super) struct Track {
    pub at: Point,
    pub into: Option<Lead>,
    pub out: Option<Lead>,
}
struct Approach {
    way: Line,
    before: f64,
    room: f64,
    into: bool,
}
impl Approach {
    fn new(p: &Part, origin: Point) -> Option<Self> {
        let total = p.line.len() * 1000.;
        if p.before >= 1200.
            || total <= 150.
            || total >= 400000.
            || p.line.pts.len() < 2
            || p.line.cum.len() != p.line.pts.len()
        {
            return None;
        }
        let room = if p.beyond < 1200. { (total + p.beyond - p.before) / 2. } else { total * 0.85 };
        let mut way = Line::default();
        for k in 0..p.line.pts.len() {
            let i = if p.into { p.line.pts.len() - 1 - k } else { k };
            let d = p.line.cum[i] * 1000.;
            let at = if p.into { total - d } else { d };
            way.add(origin.local(p.line.pts[i]), at);
            if at >= 2050. {
                break;
            }
        }
        Some(Self { way, before: p.before, room, into: p.into })
    }
}
impl Graph {
    fn shape(&self, c: Course, origin: Point) -> Vec<Point> {
        let mut pts: Vec<_> = self.samples(c.line).iter().map(|p| origin.local(p.point())).collect();
        if c.back {
            pts.reverse()
        }
        pts
    }
    fn right(&self, c: Course) -> bool {
        let side = self.sides[c.line].get_or_init(|| {
            let pts = self.samples(c.line);
            let k = pts.len() / 2;
            let zero = pts[k].point();
            let a = zero.local(pts[k - 1].point());
            let m = zero.back(a * 0.5);
            let dir = a.unit() * -1.;
            let mut left = false;
            let mut right = false;
            for q in self.near(m, 6.) {
                if q.line == c.line
                    || q.away <= 2.5
                    || q.toward.dot(dir).abs() <= 0.98
                    || (q.sea - pts[k].height()).abs() >= 4.
                {
                    continue;
                }
                let v = zero.local(q.at) - a * 0.5;
                if dir.0 * v.1 - dir.1 * v.0 > 0. {
                    left = true
                } else {
                    right = true
                }
            }
            i8::from(left) - i8::from(right)
        });
        *side == if c.back { -1 } else { 1 }
    }
    fn route(&self, origin: Point, start: (Place, Point), end: (Place, Point), way: &Line, limit: f64) -> Option<Line> {
        let (a, off) = start;
        let (b, into) = end;
        let (first, last) = (a.course(off), b.course(into));
        let (begin, end) = (self.shape(first, origin), self.shape(last, origin));
        let index = |p: Place, c: Course, n: usize| if c.back { n - 1 - p.point } else { p.point + 1 };
        let (i, j) = (index(a, first, begin.len()), index(b, last, end.len()));
        let (p, q) = (origin.local(a.at), origin.local(b.at));
        if first == last && (i < j || i == j && (q - p).dot(end[j] - end[j - 1]) > 0.) {
            return Some(Line::plane([&[p], &begin[i..j], &[q]].concat()));
        }
        struct Visit {
            cost: f64,
            metres: f64,
            prev: Option<Course>,
            shape: Vec<Point>,
            done: bool,
        }
        let start = Line::plane([&[p], &begin[i..]].concat());
        let finish = Line::plane([&end[..j], &[q]].concat());
        let length = start.len();
        let mut seen =
            HashMap::from([(first, Visit { cost: length, metres: length, prev: None, shape: start.pts, done: false })]);
        let mut open = vec![(length, first)];
        let mut count = 0;
        while let Some((cost, c)) = open.pop() {
            let at = seen.get_mut(&c)?;
            if at.done || at.cost != cost {
                continue;
            }
            if count >= 600 {
                break;
            }
            count += 1;
            at.done = true;
            let metres = at.metres;
            if c == last && at.prev.is_some() {
                let mut out = finish.pts;
                let mut prev = at.prev;
                while let Some(id) = prev {
                    let parent = &seen[&id];
                    out = [&parent.shape[..parent.shape.len() - 1], &out].concat();
                    prev = parent.prev;
                }
                return Some(Line::plane(out));
            }
            for (next, turn) in self.exits(c, false) {
                if seen.get(&next).is_some_and(|s| s.done) {
                    continue;
                }
                let shape = self.shape(next, origin);
                let l = if next == last { finish.len() } else { shape.windows(2).map(|p| (p[1] - p[0]).norm()).sum() };
                if metres + l >= limit {
                    continue;
                }
                let mid = (shape[(shape.len() - 1) / 2] + shape[shape.len() / 2]) * 0.5;
                let far = (way.away(mid) / 8.).min(1.) * 0.5;
                let tram = if self.kind(next.line) & TRAM != 0 { 0.5 } else { 0. };
                let right = if self.right(next) { 0.4 } else { 0. };
                let sum = cost + l * (1. + far + tram + right) + turn + 2.;
                if seen.get(&next).is_some_and(|s| s.cost <= sum) {
                    continue;
                }
                seen.insert(next, Visit { cost: sum, metres: metres + l, prev: Some(c), shape, done: false });
                let pos = open.partition_point(|&(v, _)| v >= sum);
                open.insert(pos, (sum, next));
            }
        }
        None
    }

    fn begin(&self, origin: Point, a: Place, w: &Approach) -> Option<Lead> {
        let place = origin.local(a.at);
        if w.before <= 0. && (place - w.way.at(0.)).norm() >= 60. {
            return None;
        }
        let mut tried = Vec::new();
        for scale in [1., 0.7, 1.3, 0.45] {
            let d = w.room.min(scale * 1500. - w.before);
            if d <= 100. || tried.contains(&d) {
                continue;
            }
            tried.push(d);
            let into = w.way.toward(d);
            let at = w.way.at(d);
            let whole = w.before + d;
            let mut there = self.near(origin.back(at), 3.).into_iter().filter(|p| p.toward.dot(into).abs() > 0.97);
            let Some(first) = there.next() else { continue };
            let mut aims = vec![first];
            if let Some(other) = there.find(|p| (p.sea - first.sea).abs() > 4.) {
                aims.push(other);
            }
            aims.sort_by(|p, q| (p.sea - a.sea).abs().total_cmp(&(q.sea - a.sea).abs()));
            let off = if w.before > 0. { (at - place).unit() } else { w.way.toward(0.) };
            let Some(path) =
                aims.into_iter().find_map(|b| self.route(origin, (a, off), (b, into), &w.way, whole * 1.08 + 30.))
            else {
                continue;
            };
            let len = path.len();
            if len <= whole * 0.92 - 30. {
                continue;
            }
            let shift = at - *path.pts.last()?;
            let soft = (len / 3.).min(80.);
            let mut pts = vec![];
            for (k, p) in path.pts.windows(2).enumerate() {
                pts.push(p[0]);
                if path.cum[k + 1] > len - soft {
                    let n = ((p[1] - p[0]).norm() / 10.) as usize;
                    for i in 1..n {
                        pts.push(p[0].mix(p[1], i as f64 / n as f64));
                    }
                }
            }
            pts.push(*path.pts.last()?);
            let distances = cumulative(&pts, |a, b| (a - b).norm());
            for (q, x) in pts.iter_mut().zip(distances) {
                *q = *q + shift * smooth((x - len + soft) / soft);
            }
            if w.before > 0. {
                let led = Line::plane(pts);
                let cut = w.before / whole * led.len();
                pts = [&[led.at(cut)], &led.pts[seg_at(&led.cum, cut)..]].concat();
            }
            return Some(Lead { pts: pts.into_iter().map(|p| origin.back(p)).collect(), metres: d });
        }
        None
    }
    pub fn track(&self, stop: Point, parts: &[Part], side: usize, platforms: &Platforms) -> Option<Track> {
        let ways: Vec<_> = parts.iter().filter_map(|p| Approach::new(p, stop)).collect();
        if ways.is_empty() {
            return None;
        }
        let along = |p: &Place| ways.iter().any(|w| p.toward.dot(w.way.toward(0.)).abs() > 0.7);
        let ids = platforms.get(stop);
        let told = ids
            .get(side)
            .or_else(|| ids.last())
            .and_then(|id| self.near(stop, 30.).into_iter().find(|p| self.ids[p.line] == *id && along(p)));
        let mut candidates: Vec<Place> = told.into_iter().collect();
        if candidates.is_empty() {
            for p in self.near(stop, 5.).into_iter().filter(|p| p.kind & ROPE == 0 && along(p)) {
                if candidates.first().is_some_and(|q| p.away >= q.away + 2.) {
                    break;
                }
                if !candidates.iter().any(|q| q.at.distance(p.at) < 1. && (q.sea - p.sea).abs() < 3.) {
                    candidates.push(p)
                }
            }
        }
        let usual: Vec<_> =
            ways.iter().filter(|w| w.before <= 0.).flat_map(|w| self.near(stop.back(w.way.at(0.)), 1.6)).collect();
        let level: Vec<_> =
            candidates.iter().copied().filter(|p| usual.iter().any(|q| (q.sea - p.sea).abs() < 4.)).collect();
        let mut groups = vec![];
        if !level.is_empty() && level.len() < candidates.len() {
            groups.push(level)
        }
        groups.push(candidates);
        for group in groups {
            let mut best = None::<(f64, Track)>;
            'candidate: for p in group {
                let mut t = Track { at: p.at, into: None, out: None };
                let mut led = false;
                for w in &ways {
                    let on = w.before <= 0. && w.way.away(stop.local(p.at)) < 1.6;
                    let l = self.begin(stop, p, w);
                    if !on && l.is_none() {
                        continue 'candidate;
                    }
                    led |= !on;
                    if w.into {
                        t.into = l
                    } else {
                        t.out = l
                    }
                }
                if !led {
                    return None;
                }
                if let Some((d, _)) = &best {
                    if p.away < d + 1. {
                        return None;
                    }
                } else {
                    best = Some((p.away, t))
                }
            }
            if let Some((_, track)) = best {
                return Some(track);
            }
        }
        None
    }
    fn underneath(&self, line: &[Point]) -> Option<Place> {
        let zero = *line.last()?;
        let mut pts = Vec::<Point>::new();
        let mut length = 0.;
        for &p in line.iter().rev() {
            let q = zero.local(p);
            if let Some(last) = pts.last() {
                length += (q - *last).norm();
            }
            pts.push(q);
            if length > 850. {
                break;
            }
        }
        let way = Line::plane(pts);
        let mut groups = vec![];
        for i in 0..20 {
            let d = i as f64 * 40.;
            if d >= way.len() {
                break;
            }
            let dir = way.toward(d);
            let near: Vec<_> = self
                .near(zero.back(way.at(d)), 3.)
                .into_iter()
                .filter(|p| p.kind & ROPE == 0 && dir.dot(p.toward).abs() > 0.97)
                .collect();
            if i == 0 && near.is_empty() {
                return None;
            }
            let done = !near.is_empty() && near.iter().all(|p| (p.sea - near[0].sea).abs() <= 4.);
            groups.push(near);
            if done {
                break;
            }
        }
        let mut high = None::<f64>;
        for group in groups.iter().rev() {
            if let Some(q) = group.iter().min_by(|a, b| {
                high.map_or(std::cmp::Ordering::Equal, |h| (a.sea - h).abs().total_cmp(&(b.sea - h).abs()))
            }) {
                high = Some(q.sea)
            }
        }
        groups.first()?.iter().copied().find(|p| high.is_none_or(|h| (h - p.sea).abs() < 4.))
    }
    /// Where the tracks go on after a line.
    pub fn beyond(&self, line: &[Point]) -> Rest {
        let Some(&zero) = line.last() else { return Rest::default() };
        let mut tail = vec![];
        let mut length = 0.;
        for &p in line.iter().rev() {
            let q = zero.local(p);
            if let Some(&last) = tail.last() {
                length += (q - last).norm();
            }
            tail.push(q);
            if length > 30. {
                break;
            }
        }
        if length <= 1. {
            return Rest { pts: line.to_vec(), ..Rest::default() };
        }
        let into = Line::plane(tail).toward(0.) * -1.;
        let straight = vec![zero, zero.back(into * 10.)];
        let Some(p) = self.underneath(line) else { return Rest { pts: straight, ..Rest::default() } };
        let mut c = p.course(into);
        let mut own = Line::plane(self.shape(c, zero));
        let k = if c.back { own.pts.len() - 1 - p.point } else { p.point + 1 };
        let shift = zero.local(p.at);
        let mut out = Line::plane([&[shift], &own.pts[k..]].concat());
        let level = |line| match self.kind(line) {
            kind if kind & UNDER != 0 => 1,
            kind => (kind & 1) * 2,
        };
        // (up to so many metres it is on that level)
        let mut levels = vec![(out.len(), level(c.line))];
        let mut seen = HashSet::from([c.line]);
        let mut ends = None;
        while out.len() < 210. {
            let end = *own.pts.last().unwrap();
            let toward = (end - own.at(own.len() - 20.)).unit();
            let mut best = None;
            let mut score = f64::NEG_INFINITY;
            for (next, _) in self.exits(c, false) {
                if seen.contains(&next.line) {
                    continue;
                }
                let path = Line::plane(self.shape(next, zero));
                let turn = toward.dot((path.at(40.) - path.pts[0]).unit());
                if turn > score {
                    score = turn;
                    best = Some((next, path))
                }
            }
            let Some((next, path)) = best else {
                let pts = self.samples(c.line);
                let h = pts[if c.back { 0 } else { pts.len() - 1 }].height();
                let at = zero.back(end);
                // The survey stops at these two borders. A gap or sharp turn isn't a buffer, either.
                let border = [Point(9.03452, 45.83083), Point(8.20974, 46.20632)];
                if !self.near(at, 2.).iter().any(|p| !seen.contains(&p.line) && (p.sea - h).abs() < 5.)
                    && !border.iter().any(|p| p.distance(at) < 100.)
                {
                    ends = Some(out.len())
                }
                break;
            };
            c = next;
            own = path;
            seen.insert(c.line);
            let before = out.len();
            for (&q, &d) in own.pts.iter().zip(&own.cum).skip(1) {
                out.add(q, before + d);
            }
            levels.push((out.len(), level(c.line)));
        }
        if out.len() <= 1. {
            return Rest { pts: straight, tunnel: None, ends };
        }
        let len = out.len().min(210.);
        let n = (len / 10.).ceil() as usize;
        let at = |i: usize| len * i as f64 / n as f64;
        // (that of a place is that of what leads to it)
        let under = |i: usize| {
            let d = at(i.max(1)) - len / n as f64 / 2.;
            levels.iter().find(|l| d <= l.0).or(levels.last()).map_or(0, |l| l.1)
        };
        Rest {
            pts: (0..=n).map(|i| zero.back(out.at(at(i)) - shift * smooth(1. - at(i) / 40.))).collect(),
            tunnel: Some((0..=n).map(under).collect()),
            ends,
        }
    }
}
/// The tracks after a line.
#[derive(Default)]
pub(super) struct Rest {
    pub pts: Vec<Point>,
    /// As a line's, where it is on tracks.
    pub tunnel: Option<Vec<u8>>,
    /// Metres of it up to a buffer.
    pub ends: Option<f64>,
}
impl Rest {
    /// The other way round, as what comes before a line.
    pub fn reversed(mut self) -> Self {
        self.pts.reverse();
        if let Some(levels) = &mut self.tunnel {
            // (that of a place is that of what leads to it, now from the other side)
            levels.reverse();
            levels.rotate_right(1);
            levels[0] = levels[levels.len().min(2) - 1];
        }
        self
    }
}
pub(super) fn align(line: &Line, from: Option<&Track>, to: Option<&Track>) -> Option<Line> {
    let a = from.and_then(|t| t.out.as_ref());
    let b = to.and_then(|t| t.into.as_ref());
    if line.pts.len() < 2 || a.is_none() && b.is_none() {
        return None;
    }
    let lo = a.map_or(0., |l| l.metres / 1000.);
    let hi = line.len() - b.map_or(0., |l| l.metres / 1000.);
    let mut out = Line::default();
    let add = |out: &mut Line, l: &Lead, offset: f64, reverse: bool| {
        let mut pts = l.pts.clone();
        if reverse {
            pts.reverse()
        }
        let path = Line::measured(pts);
        let scale = l.metres / 1000. / path.len().max(1e-12);
        for (p, d) in path.pts.into_iter().zip(path.cum) {
            out.push(p, offset + d * scale, 0.00005);
        }
    };
    if let Some(l) = a {
        add(&mut out, l, 0., false)
    }
    for (&p, &d) in line.pts.iter().zip(&line.cum) {
        if (a.is_none() || d > lo + 0.00005) && (b.is_none() || d < hi - 0.00005) {
            out.add(p, d)
        }
    }
    if let Some(l) = b {
        add(&mut out, l, hi, true)
    }
    if let Some(t) = &line.tunnel {
        out.tunnel = Some(out.cum.iter().map(|&d| t.get(seg_at(&line.cum, d)).copied().unwrap_or(0)).collect());
    }
    (out.pts.len() > 1).then_some(out)
}
