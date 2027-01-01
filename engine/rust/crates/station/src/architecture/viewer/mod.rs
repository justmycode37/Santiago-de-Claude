//! A station by itself: what there is to draw, where one looks and which names have room. The map's engine shows it.
//! No global current station: several views and background builds may coexist.
use super::*;
use std::f64::consts::{PI, TAU};
pub mod camera;
pub mod car;
pub mod labels;
pub mod mesh;
pub mod route;
mod station;
#[cfg(test)]
mod tests;
pub mod train;
pub mod walk;
pub mod way;
pub mod world;
pub use station::{height, Handle, Sight, Station};
pub type V = [f64; 3];
/// How much taller than wide the overview draws the station, to set its floors apart.
pub const STRETCH: f64 = 2.2;
fn diff(a: V, b: V) -> V {
    std::array::from_fn(|i| a[i] - b[i])
}
fn plus(a: V, b: V, t: f64) -> V {
    std::array::from_fn(|i| a[i] + b[i] * t)
}
fn scalar(a: V, b: V) -> f64 {
    a[0] * b[0] + a[1] * b[1] + a[2] * b[2]
}
fn norm(a: V) -> f64 {
    scalar(a, a).sqrt()
}
fn normal(a: V, b: V) -> V {
    [a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0]]
}
fn mix(a: f64, b: f64, k: f64) -> f64 {
    a + (b - a) * k
}
fn wrap(a: f64) -> f64 {
    PI - (PI - a).rem_euclid(TAU)
}
