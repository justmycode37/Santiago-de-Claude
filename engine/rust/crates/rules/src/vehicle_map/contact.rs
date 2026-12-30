//! Contacts are measured along both swept centrelines, including braking distance.
use crate::geo::{offset, seg_at, xy, Place};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};

type Point = [f64; 2];
fn sub([a, b]: Point, [x, y]: Point) -> Point {
    [a - x, b - y]
}
fn scale([a, b]: Point, t: f64) -> Point {
    [a * t, b * t]
}
fn dot([a, b]: Point, [x, y]: Point) -> f64 {
    a * x + b * y
}

#[derive(Deserialize)]
pub struct Track {
    pub line: Vec<Point>,
    pub body: f64,
    pub width: f64,
    #[serde(default)]
    pub kind: i32,
}
#[derive(Serialize, Clone, Copy)]
pub struct Contact {
    pub from: f64,
    pub to: f64,
    pub there: f64,
    pub deep: bool,
    pub turn: f64,
    pub right: [f64; 2],
}
#[derive(Serialize, Clone, Copy)]
pub struct Meeting {
    pub a: Option<Contact>,
    pub b: Option<Contact>,
    pub ahead: bool,
}
#[derive(Clone, Copy)]
struct Bounds {
    low: Point,
    high: Point,
}
impl Bounds {
    fn of(line: &[Point]) -> Self {
        let mut b = Self { low: line[0], high: line[0] };
        for p in &line[1..] {
            for (i, &value) in p.iter().enumerate() {
                b.low[i] = b.low[i].min(value);
                b.high[i] = b.high[i].max(value);
            }
        }
        b
    }
    fn apart(&self, p: Point) -> f64 {
        let gap = |i: usize| (self.low[i] - p[i]).max(p[i] - self.high[i]).max(0.);
        gap(0).powi(2) + gap(1).powi(2)
    }
}
pub struct Path {
    points: Vec<Point>,
    lengths: Vec<f64>,
    pub reach: f64,
    body: f64,
    width: f64,
    kind: i32,
    bounds: Bounds,
    boxes: Vec<Bounds>,
}

impl Track {
    pub fn path(self) -> Option<Path> {
        let mut points = vec![*self.line.first()?];
        let mut lengths = vec![0.];
        let mut reach = 0.;
        for p in self.line.into_iter().skip(1) {
            let [x, y] = sub(p, *points.last()?);
            let l = x.hypot(y);
            if l > 0.01 {
                points.push(p);
                reach += l;
                lengths.push(reach)
            }
        }
        if points.len() < 2 {
            return None;
        }
        let bounds = Bounds::of(&points);
        let boxes =
            (0..points.len() - 1).step_by(8).map(|i| Bounds::of(&points[i..(i + 9).min(points.len())])).collect();
        Some(Path {
            bounds,
            boxes,
            points,
            lengths,
            reach,
            body: self.body.min(reach),
            width: self.width,
            kind: self.kind,
        })
    }
    pub fn meeting([a, b]: [Self; 2]) -> Value {
        json!(a.path().zip(b.path()).and_then(|(a, b)| a.meeting(&b)))
    }
    pub fn close(rows: Vec<Self>) -> Value {
        let paths: Vec<_> = rows.into_iter().map(Self::path).collect();
        let mut pairs = vec![];
        for (i, a) in paths.iter().enumerate() {
            for (j, b) in paths.iter().enumerate().skip(i + 1) {
                if a.as_ref().zip(b.as_ref()).is_some_and(|(p, q)| p.close(q)) {
                    pairs.push([i, j])
                }
            }
        }
        json!(pairs)
    }
    pub fn geographic(line: &[Place], zero: Place, body: f64, width: f64, kind: i32) -> Option<Path> {
        let line = line.iter().map(|&p| xy(p, zero).into()).collect();
        Self { line, body, width, kind }.path()
    }
}
impl Path {
    pub fn close(&self, b: &Self) -> bool {
        let r = (self.width + b.width) / 2.;
        self.kind == b.kind
            && (0..2).all(|i| self.bounds.low[i] <= b.bounds.high[i] + r && b.bounds.low[i] <= self.bounds.high[i] + r)
    }
    fn at(&self, s: f64) -> Point {
        let k = seg_at(&self.lengths, s);
        let t = ((s - self.lengths[k - 1]) / (self.lengths[k] - self.lengths[k - 1])).clamp(0., 1.);
        let a = self.points[k - 1];
        sub(a, scale(sub(a, self.points[k]), t))
    }
    pub fn place(&self, s: f64, zero: Place) -> Place {
        let [x, y] = self.at(s);
        offset(zero, x, y)
    }
    fn direction(&self, s: f64) -> Point {
        let k = seg_at(&self.lengths, s);
        scale(sub(self.points[k], self.points[k - 1]), 1. / (self.lengths[k] - self.lengths[k - 1]))
    }
    fn distance(&self, p: Point, a: f64, b: f64) -> (f64, f64) {
        let mut best = f64::INFINITY;
        let mut place = a;
        let start = seg_at(&self.lengths, a);
        let mut k = start;
        while k < self.points.len() && (self.lengths[k - 1] < b || k == 1) {
            let i = k - 1;
            if (k == start || i.is_multiple_of(8)) && self.boxes[i / 8].apart(p) > best + 1e-6 {
                k = (i / 8 + 1) * 8 + 1;
                continue;
            }
            let v = sub(self.points[k], self.points[i]);
            let q = sub(p, self.points[i]);
            let l = self.lengths[k] - self.lengths[i];
            let s = (dot(q, v) / l).max((a - self.lengths[i]).max(0.)).min(l.min(b - self.lengths[i]));
            let r = sub(q, scale(v, s / l));
            let d = dot(r, r);
            if d < best {
                best = d;
                place = self.lengths[i] + s
            }
            k += 1;
        }
        (best.sqrt(), place)
    }
    fn contact(&self, mut s: f64, b: f64, o: &Self, c: f64, d: f64) -> Option<Contact> {
        if b <= s || d <= c {
            return None;
        }
        let near = (self.width + o.width) / 2. - 0.1;
        let mut touch = None;
        let mut deep: Option<Contact> = None;
        while s <= b {
            let (distance, there) = o.distance(self.at(s), c, d);
            if distance >= near {
                if s >= b {
                    break;
                }
                s = (s + (distance - near).max(2.)).min(b);
                continue;
            }
            let from = s;
            let turn = dot(self.direction(s), o.direction(there));
            let (mut low, mut high, mut least) = (f64::INFINITY, f64::NEG_INFINITY, f64::INFINITY);
            loop {
                let p = self.at(s);
                let (dist, t) = o.distance(p, c, d);
                if dist >= near {
                    break;
                }
                let [x, y] = sub(o.at(t), p);
                let [u, v] = self.direction(s);
                let side = x * v - y * u;
                least = least.min(dist);
                low = low.min(side);
                high = high.max(side);
                if s >= b {
                    break;
                }
                s = (s + 3.).min(b)
            }
            let hit = Contact { from, to: s, there, turn, deep: least < near * 0.55, right: [low, high] };
            if let Some(old) = &mut deep {
                old.to = s;
                old.right = [old.right[0].min(low), old.right[1].max(high)];
            } else if hit.deep {
                deep = Some(hit)
            } else if touch.is_none() {
                touch = Some(hit)
            }
            s += 1.;
        }
        deep.or(touch)
    }
    pub fn meeting(&self, o: &Self) -> Option<Meeting> {
        let a = self.contact(0., self.reach, o, 0., o.body);
        let b = o.contact(0., o.reach, self, 0., self.body);
        if a.is_some_and(|x| x.deep) || b.is_some_and(|x| x.deep) {
            return Some(Meeting { a: a.filter(|x| x.deep), b: b.filter(|x| x.deep), ahead: false });
        }
        if let Some(x) = self.contact(self.body, self.reach, o, o.body, o.reach).filter(|x| x.deep) {
            if let Some(y) = o.contact(o.body, o.reach, self, self.body, self.reach).filter(|y| y.deep) {
                return Some(Meeting { a: Some(x), b: Some(y), ahead: true });
            }
        }
        (a.is_some() || b.is_some()).then_some(Meeting { a, b, ahead: false })
    }
}

pub fn separation(a: [Point; 2], b: [Point; 2]) -> f64 {
    let distance = |p: Point, [x, y]: [Point; 2]| {
        let v = sub(y, x);
        let w = sub(p, x);
        let [u, v] = sub(w, scale(v, (dot(v, w) / dot(v, v).max(0.01)).clamp(0., 1.)));
        u.hypot(v)
    };
    distance(a[0], b).min(distance(a[1], b)).min(distance(b[0], a)).min(distance(b[1], a))
}
