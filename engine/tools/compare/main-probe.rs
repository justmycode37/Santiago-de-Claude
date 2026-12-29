// Run A's (`main`'s) walk code on B's graph for `compare explain` stdin lines.
// Copy into main as engine/rust/crates/walk/examples/probe.rs:
//   cargo run --release -p kante-walk --example probe -- <B's walkgraph.bin> < explained.jsonl
use kante_core::*;
use kante_walk::*;
use std::io::BufRead;
fn main() {
    let g: WalkGraph = io::load(std::env::args().nth(1).unwrap().as_ref(), WALKGRAPH_SCHEMA).unwrap();
    let r = WalkRouter::new(std::sync::Arc::new(g));
    for line in std::io::stdin().lock().lines() {
        let v: serde_json::Value = serde_json::from_str(&line.unwrap()).unwrap();
        let snap = |x: &serde_json::Value| -> Option<Snap> {
            Some(Snap { dist_m: x[2].as_f64()? as f32, ..r.snap_at(x[0].as_u64()? as u32, x[1].as_f64()? as f32) })
        };
        let (o, wc) = (&v["options"], v["options"]["wheelchair"].as_bool().unwrap_or(false));
        let stairs = match o["stairs"].as_str() {
            Some("never") => StairsPref::Never,
            Some("avoid") => StairsPref::Avoid,
            _ => StairsPref::Ok,
        };
        let esc = o["escalators"].as_bool().unwrap_or(true) && !wc;
        let prof = WalkProfile {
            speed_mps: 1.3,
            stairs,
            escalators: esc,
            lifts: true,
            wheelchair: wc,
            ..WalkProfile::normal(1.3)
        };
        let max = v["limit"].as_f64().unwrap_or(20.0) as f32 * 60.0;
        let res = snap(&v["b_start"]).zip(snap(&v["b_target"])).and_then(|(s, t)| {
            r.one_to_many(&s, &[t], &prof, max)[0]
                .map(|c| walk_secs(c.var_m + s.dist_m + t.dist_m, c.fix_s, 1.3).ceil() + 30.0)
                .filter(|secs| *secs <= max)
        });
        println!("{}", serde_json::json!({ "key": v["key"], "a_code_on_b_graph": res }));
    }
}
