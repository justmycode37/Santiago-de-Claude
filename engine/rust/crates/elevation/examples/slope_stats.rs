//! How steep the walking network is, by kind of way: `cargo run --release -p kante-elevation --example slope_stats -- data/built`.
use kante_core::*;

fn main() -> anyhow::Result<()> {
    let built = std::path::PathBuf::from(std::env::args().nth(1).unwrap());
    let (g, s): (WalkGraph, Slopes) = (
        io::load(&built.join("walkgraph.bin"), WALKGRAPH_SCHEMA)?,
        io::load(&built.join("slopes.bin"), SLOPES_SCHEMA)?,
    );
    let mut by: std::collections::BTreeMap<String, [f64; 6]> = Default::default();
    for (e, ed) in g.edges.iter().enumerate() {
        let (sl, len) = (s.get(e), g.edge_len_m(e as u32) as f64);
        if len < 1.0 {
            continue;
        }
        let (grade, r) =
            ((sl.up_dm as f64 + sl.down_dm as f64) * 0.1 / len, by.entry(format!("{:?}", ed.kind)).or_default());
        r[0] += len;
        for (i, thr) in [0.03, 0.06, 0.10, 0.30].into_iter().enumerate() {
            if grade >= thr {
                r[i + 1] += len;
            }
        }
        r[5] += sl.up_dm as f64 * 0.1;
    }
    println!("{:<12} {:>9} {:>6} {:>6} {:>6} {:>6} {:>10}", "kind", "km", ">=3%", ">=6%", ">=10%", ">=30%", "climb km");
    for (k, r) in by {
        let p = |x: f64| 100.0 * x / r[0].max(1.0);
        println!(
            "{:<12} {:>9.0} {:>5.1}% {:>5.1}% {:>5.1}% {:>5.1}% {:>10.0}",
            k,
            r[0] / 1000.0,
            p(r[1]),
            p(r[2]),
            p(r[3]),
            p(r[4]),
            r[5] / 1000.0
        );
    }
    Ok(())
}
