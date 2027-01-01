//! What a day on skis or a bike is like, through the door that the apps use (`session`), and the parts by themselves.
mod app;
mod day;
mod lifts;
mod map;
mod session;
mod speed;
mod trip;
mod watch;

use super::area::{Area, Lift, Way};
use super::wire::{Bounds, Fix, Ll, Sport};
use serde_json::{json, Value};

pub const DEGREE: f64 = 1. / 111_195.;
/// A metre to the east at 46° north.
pub fn east() -> f64 {
    DEGREE / 46_f64.to_radians().cos()
}
pub fn p(lon: f64, lat: f64) -> Ll {
    Ll([lon, lat])
}
pub fn lift(name: &str, kind: &str, line: &[Ll]) -> Lift {
    Lift { name: name.into(), kind: kind.into(), line: line.to_vec(), joined: false, seconds: None, unconfirmed: false }
}
pub fn on(l: Lift) -> Lift {
    Lift { joined: true, ..l }
}
pub fn run(name: &str, grade: i32, line: &[Ll]) -> Way {
    let grade = (grade >= 0).then_some(grade);
    Way { name: name.into(), grade, two: false, kind: String::new(), numbered: false, line: line.to_vec(), heights: vec![] }
}
/// Without a grade where it is negative.
pub fn trail(name: &str, kind: &str, grade: i32, line: &[[f64; 3]]) -> Way {
    let (heights, line) = (line.iter().map(|c| c[2]).collect(), line.iter().map(|c| p(c[0], c[1])).collect::<Vec<_>>());
    Way { two: true, kind: kind.into(), heights, ..run(name, grade, &line) }
}
pub fn one_way(w: Way) -> Way {
    Way { two: false, ..w }
}
pub fn area(id: &str, bounds: [f64; 4], lifts: Vec<Lift>, ways: Vec<Way>) -> Area {
    Area { id: id.into(), name: "Test".into(), bounds: Bounds(bounds), lifts, ways, places: vec![] }
}
pub const BOX: [f64; 4] = [7.99, 46., 8.01, 46.02];

pub fn near(x: f64, want: f64, share: f64) -> bool {
    (x / want - 1.).abs() <= share
}
/// A repeatable number from 0 to 1.
pub struct Random(pub u64);
impl Random {
    pub fn next(&mut self) -> f64 {
        self.0 = self.0 * 16807 % 2_147_483_647;
        self.0 as f64 / 2_147_483_647.
    }
}

/// 8 December 2026, 12:00 in Switzerland: the lifts run.
pub const NOON: f64 = 1_796_727_600_000.;
pub fn fix(at: Ll, seconds: f64) -> Fix {
    Fix { t: NOON + seconds * 1000., ll: at, acc: 5., speed: None, height: None, simulated: false }
}
/// A fix a second from a to b at a speed (m/s), swaying so many metres to the east and west, and along.
pub fn fixes(a: Ll, b: Ll, speed: f64, side: f64, jitter: f64) -> Vec<Fix> {
    let n = (super::area::distance(a, b) / speed) as i32;
    (0..=n)
        .map(|i| {
            let t = if n == 0 { 0. } else { f64::from(i) / f64::from(n) };
            let sign = if i % 2 == 0 { -1. } else { 1. };
            let at = p(a[0] + (b[0] - a[0]) * t + sign * side * east(), a[1] + (b[1] - a[1]) * t + sign * jitter * DEGREE);
            fix(at, f64::from(i))
        })
        .collect()
}
pub fn ask(q: Value) -> Value {
    serde_json::from_str(&crate::answer(&json!({ "sports": q }).to_string())).unwrap()
}
pub const SPORTS: [Sport; 2] = [Sport::Ski, Sport::Mtb];
