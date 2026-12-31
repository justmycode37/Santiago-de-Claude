//! Standalone station viewer. SC1/130 has a UTF-8 command and returns a
//! length-prefixed JSON result, padded to 4 bytes, then packed GPU batches.
//! No global current station: several views and background builds may coexist.
use super::*;
use serde_json::json;
use std::f64::consts::{PI, TAU};
mod camera;
mod car;
mod mesh;
mod route;
mod station;
#[cfg(test)]
mod tests;
mod train;
mod walk;
mod way;
mod world;
pub(crate) use station::{Handle, Station};
type V = [f64; 3];
/// How much taller than wide the overview draws the station, to set its floors apart.
const STRETCH: f64 = 2.2;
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

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
enum Command {
    World(Box<world::World>),
    Train(train::Train),
    Timeline(walk::Path),
    Route(route::Line),
    Car(car::Car),
    Look(walk::Look),
    Frame(camera::Frame),
    Cut(camera::Cut),
    Sight(camera::Sight),
    Labels(camera::Labels),
}
/// A question that cannot be answered is told why, as `{"wrong": …}`. A host must not take that for an empty station.
pub(crate) fn prepare(input: &[u8]) -> Vec<u8> {
    answer(input).unwrap_or_else(|wrong| packet(json!({ "wrong": wrong }), &[]))
}
fn answer(input: &[u8]) -> Result<Vec<u8>, String> {
    let result = match serde_json::from_slice(input).map_err(|e| e.to_string())? {
        Command::World(world) => return world.build(),
        Command::Train(train) => return train.build().ok_or("a train without its layout".into()),
        Command::Route(line) => return line.build().ok_or("a way with a step that is not on it".into()),
        Command::Car(car) => return Ok(car.build()),
        Command::Timeline(path) => return path.play().ok_or("a way with a step that is not on it".into()),
        Command::Look(look) => json!(look.direction()),
        Command::Frame(frame) => json!(frame.best().ok_or("nothing to frame")?),
        Command::Cut(cut) => json!(cut.pieces()),
        Command::Sight(s) => json!(s.hidden()),
        Command::Labels(labels) => json!(labels.place()),
    };
    Ok(packet(result, &[]))
}
pub(super) fn packet(header: Value, data: &[u8]) -> Vec<u8> {
    let mut out = vec![0; 4];
    // (into memory: it cannot fail)
    let _ = serde_json::to_writer(&mut out, &header);
    let n = (out.len() - 4) as u32;
    out[..4].copy_from_slice(&n.to_le_bytes());
    out.resize(out.len().next_multiple_of(4), 0);
    out.extend_from_slice(data);
    out
}
