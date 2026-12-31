use crate::geo::{self, seg_at};
use serde::{Deserialize, Serialize};
use std::ops::{Add, Mul, Sub};

/// Survey coordinates are longitude first. In a local plane these are metres east and north.
#[derive(Debug, Default, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub(super) struct Point(pub f64, pub f64);
impl Add for Point {
    type Output = Self;
    fn add(self, p: Self) -> Self {
        Self(self.0 + p.0, self.1 + p.1)
    }
}
impl Sub for Point {
    type Output = Self;
    fn sub(self, p: Self) -> Self {
        Self(self.0 - p.0, self.1 - p.1)
    }
}
impl Mul<f64> for Point {
    type Output = Self;
    fn mul(self, k: f64) -> Self {
        Self(self.0 * k, self.1 * k)
    }
}
impl Point {
    pub fn dot(self, p: Self) -> f64 {
        self.0 * p.0 + self.1 * p.1
    }
    pub fn norm(self) -> f64 {
        self.dot(self).sqrt()
    }
    pub fn unit(self) -> Self {
        self * (1. / self.norm().max(1e-12))
    }
    pub fn mix(self, p: Self, t: f64) -> Self {
        self + (p - self) * t
    }
    pub fn geo(self) -> geo::Place {
        geo::Place { lat: self.1, lon: self.0 }
    }
    pub fn distance(self, p: Self) -> f64 {
        geo::dist_m(self.geo(), p.geo())
    }
    pub fn local(self, p: Self) -> Self {
        let (x, y) = geo::xy(p.geo(), self.geo());
        Self(x, y)
    }
    pub fn back(self, p: Self) -> Self {
        let q = geo::offset(self.geo(), p.0, p.1);
        Self(q.lon, q.lat)
    }
    pub fn gap(self, a: Self, b: Self) -> f64 {
        let v = b - a;
        let t = ((self - a).dot(v) / v.dot(v).max(1e-12)).clamp(0., 1.);
        (self - a - v * t).norm()
    }
}
pub(super) fn fraction(a: f64, b: f64, x: f64) -> f64 {
    if b > a {
        ((x - a) / (b - a)).clamp(0., 1.)
    } else {
        0.
    }
}
pub(super) fn smooth(x: f64) -> f64 {
    let t = x.clamp(0., 1.);
    t * t * (3. - 2. * t)
}
pub(super) fn cumulative(pts: &[Point], distance: impl Fn(Point, Point) -> f64) -> Vec<f64> {
    let mut sum = 0.;
    let mut cum = Vec::with_capacity(pts.len());
    if !pts.is_empty() {
        cum.push(0.);
    }
    for p in pts.windows(2) {
        sum += distance(p[0], p[1]);
        cum.push(sum);
    }
    cum
}
#[derive(Clone, Default, Debug, Deserialize, Serialize)]
pub(super) struct Line {
    pub pts: Vec<Point>,
    #[serde(default)]
    pub cum: Vec<f64>,
    /// For each place whether what leads to it is in a tunnel (1), on a bridge (2) or neither (0); None: nowhere, or not known.
    pub tunnel: Option<Vec<u8>>,
}
impl Line {
    pub fn measured(pts: Vec<Point>) -> Self {
        let cum = cumulative(&pts, |a, b| geo::dist_km(a.geo(), b.geo()));
        Self { pts, cum, tunnel: None }
    }
    pub fn plane(pts: Vec<Point>) -> Self {
        let cum = cumulative(&pts, |a, b| (b - a).norm());
        Self { pts, cum, tunnel: None }
    }
    pub fn checked(self) -> Option<Self> {
        if self.pts.len() < 2 {
            return None;
        }
        if self.cum.is_empty() {
            return Some(Self::measured(self.pts));
        }
        (self.cum.len() == self.pts.len() && self.cum[0] == 0. && self.cum.windows(2).all(|p| p[0] <= p[1]))
            .then_some(self)
    }
    pub fn len(&self) -> f64 {
        self.cum.last().copied().unwrap_or_default()
    }
    pub fn at(&self, d: f64) -> Point {
        let i = seg_at(&self.cum, d);
        self.pts[i - 1].mix(self.pts[i], fraction(self.cum[i - 1], self.cum[i], d))
    }
    pub fn part(&self, a: f64, b: f64) -> Self {
        let mut l = Self::default();
        l.add(self.at(a), 0.);
        for (&p, &d) in self.pts.iter().zip(&self.cum) {
            if a < d && d < b {
                l.add(p, d - a);
            }
        }
        l.add(self.at(b), (b - a).max(0.));
        l
    }
    pub fn toward(&self, d: f64) -> Point {
        (self.at(d + 10.) - self.at(d - 10.)).unit()
    }
    pub fn away(&self, p: Point) -> f64 {
        self.pts.windows(2).map(|q| p.gap(q[0], q[1])).fold(f64::INFINITY, f64::min)
    }
    pub fn add(&mut self, p: Point, d: f64) {
        self.pts.push(p);
        self.cum.push(d);
    }
    pub fn push(&mut self, p: Point, d: f64, epsilon: f64) {
        if self.cum.last().is_none_or(|last| d > *last + epsilon) {
            self.add(p, d);
        }
    }
}
