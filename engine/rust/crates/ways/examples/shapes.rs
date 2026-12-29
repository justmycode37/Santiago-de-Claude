//! Every walk between the platforms and ways out of every station, with the
//! graph's line and the one that is walked, a line of JSON each. Measured by
//! what reads it. `cargo run --release -p kante-ways --example shapes [key …]`
use kante_ways::{Prefs, Station};
use serde_json::{json, Value};
use std::time::Instant;

fn read(path: &str) -> Option<Value> {
    let text = std::fs::read_to_string(path).ok()?;
    serde_json::from_str(text.split_once("] = ")?.1.trim().trim_end_matches(';')).ok()
}

fn main() {
    let dir = concat!(env!("CARGO_MANIFEST_DIR"), "/../../../../data/stations3d");
    let mut keys: Vec<String> = std::env::args().skip(1).collect();
    if keys.is_empty() {
        for f in std::fs::read_dir(dir).unwrap() {
            let name = f.unwrap().file_name().into_string().unwrap();
            if let Some(k) = name.strip_suffix(".solid.js").filter(|k| !k.starts_with('_')) {
                keys.push(k.into());
            }
        }
        keys.sort();
    }
    for key in keys {
        let Some(mut model) = read(&format!("{dir}/{key}.js")) else { continue };
        let Some(solid) = read(&format!("{dir}/{key}.solid.js")) else { continue };
        model["floor"] = kante_ways::floor_of(&solid);
        let g = Station::new(&model).unwrap();
        let mut ends: Vec<Value> = vec![];
        for s in model["stops"].as_array().unwrap() {
            if s["ref"] != "" {
                ends.push(json!({"stop":{"uic":s["uic"],"ref":s["ref"],"at":s["xy"]}}));
            }
        }
        for e in model["entrances"].as_array().into_iter().flatten() {
            ends.push(json!({"node":e["node"]}));
        }
        let n = ends.len();
        let step = (n * n / 60).max(1);
        for k in (1..n * n).step_by(step | 1) {
            let (a, b) = (k / n, k % n);
            if a == b {
                continue;
            }
            let start = Instant::now();
            let Ok(r) = g.walk(&ends[a], &ends[b], &Prefs { day: "2026-12-29".into(), ..Default::default() }) else {
                continue;
            };
            let ms = start.elapsed().as_secs_f64() * 1000.;
            println!(
                "{}",
                json!({"key":key,"from":ends[a],"to":ends[b],"ms":ms,"s":r.seconds,"m":r.length,"pts":r.pts,"segs":r.segs,"shape":r.shape})
            );
        }
    }
}
