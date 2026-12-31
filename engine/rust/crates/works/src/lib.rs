//! What is built for ways: bridges, tunnels' mouths, galleries, retaining walls and quays. Their files are read here and
//! made into triangles, on whatever land is there; and here is known how high one is on a deck or on a tunnel's floor. How
//! it is drawn is in crates/map.
pub mod bridge;
pub mod columns;
pub mod dug;
mod ground;
mod line;
mod packed;
pub mod shore;
pub mod tunnel;

pub use line::Line;

use glam::{DVec2, DVec3};
use kante_house::geo::{mercator_y, CIRCUMFERENCE};
use serde::{Deserialize, Serialize};

/// What goes along a way.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Goes {
    Rail,
    Road,
    Path,
}
impl Goes {
    /// The bridges it goes on.
    pub fn over(self) -> bridge::Ways {
        match self {
            Self::Rail => bridge::Ways::RAILS,
            Self::Road => bridge::Ways::ROADS,
            Self::Path => bridge::Ways::PATHS,
        }
    }
    /// Whether it goes where a tunnel for that is. (On foot one goes along roads, too, but no motorway.)
    pub fn is_in(self, t: tunnel::Way) -> bool {
        match self {
            Self::Rail => t.is_rail(),
            Self::Road => !t.is_rail() && t != tunnel::Way::Path,
            Self::Path => !t.is_rail() && t != tunnel::Way::Motorway,
        }
    }
}

/// Web mercator, 0…1 to the east and to the south, of a longitude and latitude in degrees.
pub fn mercator(p: DVec2) -> DVec2 {
    DVec2::new((p.x + 180.) / 360., mercator_y(p.y.to_radians()))
}
/// Longitude and latitude of that.
pub fn degrees(m: DVec2) -> DVec2 {
    DVec2::new(m.x * 360. - 180., (std::f64::consts::PI * (1. - 2. * m.y)).sinh().atan().to_degrees())
}

/// How much of Mercator's square a metre is, so far south on it.
pub fn metre(y: f64) -> f64 {
    1. / (CIRCUMFERENCE * degrees(DVec2::new(0., y)).y.to_radians().cos())
}

/// Metres round a place, x to the east and y to the north, the way Mercator's map has them.
#[derive(Clone, Copy, Debug, PartialEq, Serialize, Deserialize)]
pub struct Frame {
    /// The middle on Mercator's square, and how much of that a metre is there.
    pub at: DVec2,
    pub metre: f64,
}
impl Frame {
    /// Round a longitude and latitude in degrees.
    pub fn new(p: DVec2) -> Self {
        Self { at: mercator(p), metre: 1. / (CIRCUMFERENCE * p.y.to_radians().cos()) }
    }
    /// Round the middle of a square of the map.
    pub fn of([z, x, y]: [u32; 3]) -> Self {
        let n = (1_u64 << z) as f64;
        Self::new(degrees(DVec2::new(f64::from(x) + 0.5, f64::from(y) + 0.5) / n))
    }
    pub fn metres(&self, p: DVec2) -> DVec2 {
        let v = (mercator(p) - self.at) / self.metre;
        DVec2::new(v.x, -v.y)
    }
    pub fn mercator(&self, m: DVec2) -> DVec2 {
        self.at + DVec2::new(m.x, -m.y) * self.metre
    }
    pub fn degrees(&self, m: DVec2) -> DVec2 {
        degrees(self.mercator(m))
    }
}

/// Metres above the sea of the land at a place of Mercator's square, where that is known.
pub type Land<'a> = &'a dyn Fn(DVec2) -> Option<f64>;

/// A part of Mercator's square.
#[derive(Clone, Copy, Debug, PartialEq, Serialize, Deserialize)]
pub struct Rect {
    pub low: DVec2,
    pub high: DVec2,
}
impl Rect {
    pub const NONE: Self = Self { low: DVec2::INFINITY, high: DVec2::NEG_INFINITY };
    /// A tile of the map.
    pub fn of([z, x, y]: [u32; 3]) -> Self {
        let (at, side) = (DVec2::new(x.into(), y.into()), 0.5_f64.powi(z as i32));
        Self { low: at * side, high: (at + 1.) * side }
    }
    pub fn is_empty(&self) -> bool {
        self.low.x > self.high.x
    }
    pub fn add(&mut self, p: DVec2) {
        (self.low, self.high) = (self.low.min(p), self.high.max(p));
    }
    pub fn wider(&self, by: f64) -> Self {
        Self { low: self.low - by, high: self.high + by }
    }
    pub fn meets(&self, o: &Self) -> bool {
        self.low.cmple(o.high).all() && self.high.cmpge(o.low).all()
    }
}

fn right(d: DVec2) -> DVec2 {
    DVec2::new(d.y, -d.x)
}
fn cross(a: DVec2, b: DVec2) -> f64 {
    a.x * b.y - a.y * b.x
}
const UP: DVec3 = DVec3::Z;

/// From one number to another in steps, without the last; and with it.
fn upto(from: f64, to: f64, by: f64) -> impl DoubleEndedIterator<Item = f64> + Clone {
    let n = ((to - from) / by).ceil().max(0.) as usize;
    (0..n).map(move |i| from + i as f64 * by).filter(move |v| (to - v) * by > 0.)
}
fn through(from: f64, to: f64, by: f64) -> impl DoubleEndedIterator<Item = f64> + Clone {
    let n = ((to - from) / by).floor();
    (0..if n < 0. { 0 } else { n as usize + 1 }).map(move |i| from + i as f64 * by)
}
/// Smoothly from 0 to 1.
fn smooth(t: f64) -> f64 {
    let t = t.clamp(0., 1.);
    t * t * (3. - 2. * t)
}
