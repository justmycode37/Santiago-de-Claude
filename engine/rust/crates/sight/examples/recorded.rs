//! What the shared matching says of the recorded photos of signs, written into shared/ar-cases/signs.json for the tests of the apps:
//! `cargo run --release -p kante-sight --example recorded`. Whether it is right is what tests/signs.rs checks.

#[path = "../tests/common/mod.rs"]
mod common;
use common::*;
use kante_sight::sign::{reach, read, By, Here, Nearby};
use serde_json::{json, Value};

fn main() {
    let data = Data::load();
    let country = data.country();
    let path = "shared/ar-cases/signs.json";
    let mut lines = Vec::new();
    for photo in list(&json(path)) {
        let here = (num(&photo["gps"][0]), num(&photo["gps"][1]));
        let texts: Vec<_> = list(&photo["lines"]).iter().map(seen).collect();
        let (ids, stops) = data.around(here, reach(15.0));
        let nearby = Nearby::new(&stops);
        let near = Here::At { position: here, nearby: &nearby, likely: Some(0) };
        let got = read(&texts, num(&photo["width"]) / num(&photo["height"]), near, Some(&country));
        let uic = |i: usize| data.stops[ids[i]].id.parse::<u64>().unwrap();
        let named: Vec<u64> = got.stop.iter().filter(|_| got.sure).map(|h| uic(h.stop)).collect();
        // (the edge of the photo's own stop)
        let own = photo["uic"].as_u64().unwrap();
        let at = got.stop.as_ref().map_or(0, |h| h.stop);
        let edge = got.edge.as_ref().filter(|_| uic(at) == own);
        let label = |e: usize| match stops[at].edges[e].as_str() {
            "" => format!("#{e}"),
            label => label.to_owned(),
        };
        let mut out = photo.clone();
        out["stop"] = json!(named.contains(&own));
        out["recognised"] = json!(named);
        out["edge"] = json!(edge.map(|e| label(e.edge)));
        out["why"] = json!(edge.map(|e| if e.by == By::Label { "label" } else { "destination" }));
        // (in the order they stand in, one photo a line)
        let keys = ["id", "uic", "gps", "width", "height", "recognised", "stop", "edge", "why", "lines"];
        let value = |k: &&str| format!("{}:{}", Value::from(*k), out[*k]);
        lines.push(format!("{{{}}}", keys.iter().map(value).collect::<Vec<_>>().join(",")));
    }
    let file = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../../../..").join(path);
    std::fs::write(file, format!("[\n{}\n]\n", lines.join(",\n"))).unwrap();
}
