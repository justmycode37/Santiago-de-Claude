//! Dev CLI: route, Bern station checks, benchmarks, level-join/island inspection, and selftest.
//!
//! `walk-route [--graph FILE] route FROM TO [flags] | bern | bench | check | islands | selftest [N] | stats`

use anyhow::{anyhow, bail, Context, Result};
use kante_core::*;
use kante_walk::{LevelJoinKind, SnapOptions, WalkPath, WalkRouter};
use std::collections::{BTreeMap, HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::Instant;

struct Place { pos: LatLon, level: Option<Level2> }

fn parse_place(s: &str) -> Result<Place> {
    let v: Vec<&str> = s.split(',').collect();
    if !(2..=3).contains(&v.len()) { bail!("expected LAT,LON[,LEVEL], got {s:?}"); }
    let (lat, lon): (f64, f64) = (v[0].trim().parse().context("latitude")?, v[1].trim().parse().context("longitude")?);
    let level = v.get(2).map(|l| Ok::<_, anyhow::Error>((l.trim().parse::<f32>().context("level")? * 2.0).round() as Level2)).transpose()?;
    Ok(Place { pos: LatLon::from_deg(lat, lon), level })
}

fn lvl(l: Level2) -> String { if l == LEVEL_NONE { "–".into() } else { format!("{}", l as f32 / 2.0) } }

fn rss_mb() -> f64 {
    std::fs::read_to_string("/proc/self/statm").unwrap_or_default().split_whitespace().nth(1).and_then(|p| p.parse::<f64>().ok()).unwrap_or(0.0) * 4096.0 / 1e6
}

struct Rng(u64);
impl Rng {
    fn next(&mut self) -> f32 {
        self.0 ^= self.0 << 13;
        self.0 ^= self.0 >> 7;
        self.0 ^= self.0 << 17;
        (self.0 >> 40) as f32 / (1u64 << 24) as f32
    }
    fn around(&mut self, center: LatLon, radius: f32) -> LatLon {
        let b = BBox::around(center, radius);
        LatLon { lat: b.min.lat + ((b.max.lat - b.min.lat) as f32 * self.next()) as i32, lon: b.min.lon + ((b.max.lon - b.min.lon) as f32 * self.next()) as i32 }
    }
}

fn pctl(v: &mut [f64], p: f64) -> f64 {
    v.sort_by(|a, b| a.partial_cmp(b).unwrap());
    v[((v.len() - 1) as f64 * p) as usize]
}

fn snap(r: &WalkRouter, p: &Place, profile: &WalkProfile, max: f32) -> Result<Snap> {
    let opts = SnapOptions { max_dist_m: max, level: p.level, profile: Some(*profile), exclude_kinds: 1 << EdgeKind::Lift as u8 };
    r.snap(p.pos, &opts).ok_or_else(|| anyhow!("no usable edge within {max} m of {:.6},{:.6} (level {:?})", p.pos.lat_deg(), p.pos.lon_deg(), p.level))
}

fn describe_snap(r: &WalkRouter, what: &str, s: &Snap) {
    let g = r.graph();
    let ed = &g.edges[s.edge as usize];
    println!(
        "  {what}: {:.1} m to edge {} (way {}, {:?}, levels {}/{}, {:.0} m long, at {:.2}) {}",
        s.dist_m, s.edge, g.osm_way(s.edge), ed.kind, lvl(ed.level_a), lvl(ed.level_b), g.edge_len_m(s.edge), s.frac, g.edge_name(s.edge)
    );
}

fn print_path(p: &WalkPath, speed: f32) {
    let t = p.cost.secs(speed);
    println!(
        "  {:.0} m, {:.0} s ({}:{:02} at {speed} m/s; var {:.0} m + fix {:.0} s) | stairs up {} down {} | escalators {} | lifts {}",
        p.dist_m, t, (t / 60.0) as u32, (t % 60.0) as u32, p.cost.var_m, p.cost.fix_s, p.stairs_up, p.stairs_down, p.escalators, p.lifts
    );
    for (i, s) in p.steps.iter().enumerate() {
        let extra = if s.dist_m > 0.0 || s.cost.fix_s > 0.0 { format!("  [{:.0} m, {:.0} s]", s.dist_m, s.cost.secs(speed)) } else { String::new() };
        println!("    {:>2}. {}{}", i + 1, s.text, extra);
    }
}

fn print_edges(r: &WalkRouter, from: &Snap, to: &Snap, profile: &WalkProfile) {
    let g = r.graph();
    let Some(es) = r.route_edges(from, to, profile) else { return };
    println!("    edges:");
    for (e, f0, f1) in es {
        let ed = &g.edges[e as usize];
        let (l0, l1) = if f0 <= f1 { (ed.level_a, ed.level_b) } else { (ed.level_b, ed.level_a) };
        println!(
            "      {:>6.1} m  way {:<11} {:<10} level {:>4}→{:<4} flags {:#06x} steps {:>2}  {}",
            g.edge_len_m(e) * (f1 - f0).abs(), g.osm_way(e), format!("{:?}", ed.kind), lvl(l0), lvl(l1), ed.flags, ed.steps, g.edge_name(e)
        );
    }
}

fn geojson(p: &WalkPath, path: &Path) -> Result<()> {
    let coords = |a: usize, b: usize| -> Vec<[f64; 2]> { p.geometry[a..=b].iter().map(|q| [q.lon_deg(), q.lat_deg()]).collect() };
    let feats: Vec<_> = p.steps.iter().map(|s| {
        let (a, b) = (s.from as usize, s.to as usize);
        let geom = if a == b { serde_json::json!({"type": "Point", "coordinates": coords(a, a)[0]}) } else { serde_json::json!({"type": "LineString", "coordinates": coords(a, b)}) };
        serde_json::json!({
            "type": "Feature",
            "geometry": geom,
            "properties": {
                "kind": format!("{:?}", s.kind), "text": s.text, "dist_m": s.dist_m,
                "level": s.level as f32 / 2.0, "to_level": s.to_level as f32 / 2.0, "name": s.name
            }
        })
    }).collect();
    std::fs::write(path, serde_json::to_string(&serde_json::json!({"type": "FeatureCollection", "features": feats}))?)?;
    Ok(())
}

fn run_route(r: &WalkRouter, from: &Place, to: &Place, profile: &WalkProfile, max_snap: f32, edges: bool, gj: Option<&Path>) -> Result<Option<WalkPath>> {
    let (s, t) = (snap(r, from, profile, max_snap)?, snap(r, to, profile, max_snap)?);
    describe_snap(r, "from", &s);
    describe_snap(r, "to  ", &t);
    let t0 = Instant::now();
    let path = r.route(&s, &t, profile);
    let dt = t0.elapsed();
    match &path {
        None => println!("  no route"),
        Some(p) => {
            print_path(p, profile.speed_mps);
            println!("    (search + instructions: {:.0} µs)", dt.as_secs_f64() * 1e6);
            if edges { print_edges(r, &s, &t, profile); }
            if let Some(f) = gj { geojson(p, f)?; println!("    wrote {}", f.display()); }
        }
    }
    Ok(path)
}

const BERN: &[(&str, &str, &str, f32, f32)] = &[
    ("city bay G → SBB track 7", "46.948604,7.440440,0", "46.948566,7.436830,0", 205.0, 245.0),
    ("PostAuto bay T (deck, level 2) → SBB track 7", "46.948959,7.438580,2", "46.948566,7.436830,0", 218.0, 251.0),
    ("city bay L → RBS track 21 (level −2)", "46.947298,7.440548,0", "46.949650,7.439890,-2", 287.0, 321.0),
    ("PostAuto bay T (deck) → city bay K1", "46.948959,7.438580,2", "46.946875,7.440772,0", 383.0, 397.0),
    ("SBB track 12/13 → city bay Z", "46.949214,7.437780,0", "46.949046,7.440701,0", 253.0, 285.0),
    ("Schanzenstrasse → SBB track 5", "46.947942,7.437114,0", "46.948507,7.437208,0", 72.0, 70.0),
];

fn bern(r: &WalkRouter, edges: bool, dir: Option<&Path>) -> Result<()> {
    let mut summary = Vec::new();
    for (i, &(name, from, to, exp_n, exp_sf)) in BERN.iter().enumerate() {
        let (from, to, mut got) = (parse_place(from)?, parse_place(to)?, [f32::NAN; 2]);
        for (k, (label, prof, exp)) in [("normal", WalkProfile::normal(1.3), exp_n), ("step-free", WalkProfile::step_free(1.3), exp_sf)].into_iter().enumerate() {
            println!("\n=== {name} — {label} (research: ≈ {exp} m)");
            let gj = dir.map(|d| d.join(format!("bern-{}-{label}.geojson", i + 1)));
            match run_route(r, &from, &to, &prof, 40.0, edges, gj.as_deref()) {
                Ok(Some(p)) => got[k] = p.dist_m,
                Ok(None) => {}
                Err(e) => println!("  {e}"),
            }
        }
        summary.push((name, got, exp_n, exp_sf));
    }
    println!("\n=== summary (metres: got / research)");
    for (name, got, en, es) in summary {
        println!("  {name:<48} normal {:>4.0} / {:>3.0}   step-free {:>4.0} / {:>3.0}", got[0], en, got[1], es);
    }
    Ok(())
}

fn bench(r: &WalkRouter, center: LatLon) -> Result<()> {
    let (mut rng, no_lift) = (Rng(0x2545_F491_4F6C_DD1D), 1u32 << EdgeKind::Lift as u8);
    let pts: Vec<LatLon> = (0..200_000).map(|_| rng.around(center, 600.0)).collect();
    for (label, opts) in [
        ("any edge, 50 m", SnapOptions::default()),
        ("step-free profile, 50 m", SnapOptions { profile: Some(WalkProfile::step_free(1.3)), exclude_kinds: no_lift, ..Default::default() }),
        ("level -1 only, 50 m", SnapOptions { level: Some(-2), ..Default::default() }),
        ("any edge, 300 m", SnapOptions { max_dist_m: 300.0, ..Default::default() }),
    ] {
        let t = Instant::now();
        let hits: usize = pts.iter().filter(|&&p| r.snap(p, &opts).is_some()).count();
        println!("snap ({label}): {:.2} µs each, {hits} of {} matched", t.elapsed().as_secs_f64() * 1e6 / pts.len() as f64, pts.len());
    }
    let t = Instant::now();
    let n: usize = pts.iter().take(50_000).map(|&p| r.snap_candidates(p, &SnapOptions::default(), 8).len()).sum();
    println!("snap_candidates (k = 8, 50 m): {:.2} µs each, {:.1} found on average", t.elapsed().as_secs_f64() * 1e6 / 50_000.0, n as f64 / 50_000.0);

    for (label, prof) in [("normal", WalkProfile::normal(1.3)), ("step-free", WalkProfile::step_free(1.3)), ("avoid stairs", WalkProfile { stairs: StairsPref::Avoid, ..WalkProfile::normal(1.3) })] {
        let opts = SnapOptions { profile: Some(prof), exclude_kinds: no_lift, ..Default::default() };
        let mut pairs = Vec::new();
        while pairs.len() < 2000 {
            let (a, b) = (rng.around(center, 450.0), rng.around(center, 450.0));
            if (300.0..=800.0).contains(&a.dist_m(&b)) {
                if let (Some(s), Some(t)) = (r.snap(a, &opts), r.snap(b, &opts)) { pairs.push((s, t)); }
            }
        }
        let (mut times, mut found, mut dist) = (Vec::with_capacity(pairs.len()), 0usize, 0f64);
        for (s, t) in &pairs {
            let t0 = Instant::now();
            let p = r.route(s, t, &prof);
            times.push(t0.elapsed().as_secs_f64() * 1e6);
            if let Some(p) = p { found += 1; dist += p.dist_m as f64; }
        }
        let mean = times.iter().sum::<f64>() / times.len() as f64;
        println!(
            "route {label} (beeline 300–800 m): mean {mean:.0} µs, median {:.0} µs, p95 {:.0} µs, max {:.0} µs; {found} of {} found, mean length {:.0} m",
            pctl(&mut times, 0.5), pctl(&mut times, 0.95), pctl(&mut times, 1.0), pairs.len(), dist / found.max(1) as f64
        );
    }

    for (label, prof) in [("normal", WalkProfile::normal(1.3)), ("step-free", WalkProfile::step_free(1.3))] {
        let opts = SnapOptions { profile: Some(prof), exclude_kinds: no_lift, ..Default::default() };
        let from = r.snap(center, &opts).ok_or_else(|| anyhow!("centre does not snap"))?;
        let targets: Vec<Snap> = (0..4000).filter_map(|_| r.snap(rng.around(center, 1300.0), &opts)).take(400).collect();
        let (reps, mut reached, t0) = (200, 0usize, Instant::now());
        for _ in 0..reps { reached = r.one_to_many(&from, &targets, &prof, 900.0).iter().filter(|c| c.is_some()).count(); }
        let per = t0.elapsed().as_secs_f64() * 1e3 / reps as f64;
        let far: Vec<Snap> = targets.iter().copied().chain(std::iter::once(r.snap(rng.around(center, 1300.0), &opts).unwrap_or(from))).collect();
        let t0 = Instant::now();
        for _ in 0..reps { let _ = r.one_to_many(&from, &far, &prof, 900.0); }
        println!("one_to_many {label} (15 min, {} targets within 1.3 km): {per:.2} ms ({reached} reached); repeat with one more target {:.2} ms", targets.len(), t0.elapsed().as_secs_f64() * 1e3 / reps as f64);
        for bound in [300.0f32, 600.0, 1200.0] {
            let t0 = Instant::now();
            for _ in 0..reps { let _ = r.one_to_many(&from, &targets, &prof, bound); }
            println!("    bound {:>2.0} min: {:.2} ms", bound / 60.0, t0.elapsed().as_secs_f64() * 1e3 / reps as f64);
        }
    }
    let t0 = Instant::now();
    let n: usize = (0..2000).map(|_| r.edges_in(&BBox::around(rng.around(center, 600.0), 150.0)).len()).sum();
    println!("edges_in (300 m box): {:.1} µs each, {:.0} edges on average", t0.elapsed().as_secs_f64() * 1e6 / 2000.0, n as f64 / 2000.0);
    Ok(())
}

fn selftest(r: &Arc<WalkRouter>, n: usize) -> Result<()> {
    let g = r.graph().clone();
    let r2 = r.clone();
    let cold = std::thread::spawn(move || {
        let s = r2.snap_at(0, 0.5);
        let t0 = Instant::now();
        let _ = r2.one_to_many(&s, &[s], &WalkProfile::normal(1.3), 900.0);
        let first = t0.elapsed();
        let t0 = Instant::now();
        let _ = r2.one_to_many(&s, &[s], &WalkProfile::normal(1.3), 900.0);
        (first, t0.elapsed())
    }).join().unwrap();
    println!("first query on a new thread: {:.0} µs, second: {:.1} µs", cold.0.as_secs_f64() * 1e6, cold.1.as_secs_f64() * 1e6);

    let mut rng = Rng(0x9E37_79B9_7F4A_7C15);
    let profiles = [WalkProfile::normal(1.3), WalkProfile::step_free(1.1), WalkProfile { stairs: StairsPref::Avoid, ..WalkProfile::normal(1.5) }];
    let (mut routed, mut none, mut bad, mut cmp, mut cmp_bad, mut t_route, mut t_many) = (0, 0, 0, 0, 0, 0f64, 0f64);
    for i in 0..n {
        let prof = profiles[i % profiles.len()];
        let opts = SnapOptions { max_dist_m: 80.0, profile: Some(prof), exclude_kinds: 1 << EdgeKind::Lift as u8, ..Default::default() };
        let c = g.nodes[(rng.next() * g.nodes.len() as f32) as usize % g.nodes.len()];
        let Some(from) = r.snap(c, &opts) else { continue };
        let targets: Vec<Snap> = (0..12).filter_map(|_| { let rad = 150.0 + rng.next() * 900.0; r.snap(rng.around(c, rad), &opts) }).collect();
        let t0 = Instant::now();
        let many = r.one_to_many(&from, &targets, &prof, 900.0);
        t_many += t0.elapsed().as_secs_f64();
        for (t, m) in targets.iter().zip(&many) {
            let t0 = Instant::now();
            let p = r.route(&from, t, &prof);
            t_route += t0.elapsed().as_secs_f64();
            if let Some(p) = &p {
                routed += 1;
                let drawn: f32 = p.geometry.windows(2).map(|w| w[0].dist_m(&w[1])).sum();
                let (mut var, mut fix, mut at, mut ok) = (0f32, 0f32, 0u32, true);
                for st in &p.steps {
                    ok &= (st.from == at || st.from == st.to) && st.to >= st.from && !st.text.is_empty();
                    at = at.max(st.to); var += st.cost.var_m; fix += st.cost.fix_s;
                }
                ok &= at as usize == p.geometry.len() - 1 && p.geometry.len() == p.levels.len()
                    && (var - p.cost.var_m).abs() < 0.5 + p.cost.var_m * 1e-3 && (fix - p.cost.fix_s).abs() < 0.5
                    && (drawn - p.dist_m).abs() < 3.0 + p.dist_m * 0.03 && p.geometry[0].dist_m(&from.pos) < 0.5 && p.geometry.last().unwrap().dist_m(&t.pos) < 0.5;
                if !ok {
                    bad += 1;
                    if bad <= 5 {
                        println!("  INVARIANT: {:.6},{:.6} → {:.6},{:.6} {prof:?}: dist {} drawn {drawn}",
                            from.pos.lat_deg(), from.pos.lon_deg(), t.pos.lat_deg(), t.pos.lon_deg(), p.dist_m);
                    }
                }
            } else {
                none += 1;
            }
            cmp += 1;
            let secs = p.as_ref().map(|p| p.cost.secs(prof.speed_mps));
            let agree = match (m, secs) {
                (Some(c), Some(s)) => (c.secs(prof.speed_mps) - s).abs() < 0.5,
                (None, Some(s)) => s > 899.5,
                (None, None) => true,
                (Some(_), None) => false,
            };
            if !agree {
                cmp_bad += 1;
                if cmp_bad <= 5 {
                    println!("  MISMATCH: {:.6},{:.6} → {:.6},{:.6} {prof:?}: {:?} vs {secs:?}",
                        from.pos.lat_deg(), from.pos.lon_deg(), t.pos.lat_deg(), t.pos.lon_deg(), m.map(|c| c.secs(prof.speed_mps)));
                }
            }
        }
    }
    println!(
        "selftest: {routed} routes ({none} without a route), {bad} broke an invariant; one_to_many vs route: {cmp_bad} of {cmp} disagree; mean route {:.0} µs, mean one_to_many (12 targets, 15 min) {:.0} µs",
        t_route * 1e6 / (routed + none).max(1) as f64, t_many * 1e6 / n.max(1) as f64
    );
    Ok(())
}

fn check(r: &WalkRouter, center: LatLon, radius: f32) {
    let g = r.graph();
    let (mut counts, mut shown) = ([0usize; 3], 0usize);
    for j in r.level_joins() {
        let (idx, what) = match j.kind {
            LevelJoinKind::Levels => (0, "levels differ      "),
            LevelJoinKind::StreetOverTunnel => (1, "street over tunnel "),
            LevelJoinKind::StreetUnderBridge => (2, "street under bridge"),
        };
        counts[idx] += 1;
        let p = g.nodes[j.node as usize];
        if p.dist_m(&center) <= radius {
            shown += 1;
            let mut ways: Vec<String> = g.incident(j.node).iter().map(|&e| {
                let ed = &g.edges[e as usize];
                format!("{}:{:?}@{}", g.osm_way(e), ed.kind, lvl(if ed.a == j.node { ed.level_a } else { ed.level_b }))
            }).collect();
            ways.sort();
            ways.dedup();
            println!("  {what} {:.6},{:.6}  {}", p.lat_deg(), p.lon_deg(), ways.join("  "));
        }
    }
    println!(
        "nodes where the router does not change floor for free: {} in the graph\n  {} levels, {} street over tunnel, {} street under bridge ({shown} within {radius} m)",
        r.level_joins().len(), counts[0], counts[1], counts[2]
    );
    let flipped = r.upside_down_edges();
    println!("upside-down vertical edges: {}", flipped.len());
    for &e in flipped {
        let (ed, p) = (&g.edges[e as usize], g.nodes[g.edges[e as usize].a as usize]);
        if p.dist_m(&center) <= radius {
            println!("  upside down  {:.6},{:.6}  way {} {:?} tagged {}→{}", p.lat_deg(), p.lon_deg(), g.osm_way(e), ed.kind, lvl(ed.level_a), lvl(ed.level_b));
        }
    }
}

fn islands(r: &WalkRouter, center: LatLon, radius: f32) -> Result<()> {
    let (g, prof) = (r.graph(), WalkProfile::step_free(1.3));
    let comp = r.components(&prof);
    let mut len: HashMap<u32, f32> = HashMap::new();
    for (e, &c) in comp.iter().enumerate() { if c != u32::MAX { *len.entry(c).or_default() += g.edge_len_m(e as u32); } }
    let main = len.iter().max_by(|a, b| a.1.partial_cmp(b.1).unwrap()).map_or(u32::MAX, |x| *x.0);
    println!("step-free network: {} pieces, largest {:.1} %", len.len(), 100.0 * len[&main] / len.values().sum::<f32>());
    for (lo, hi) in [(0.0, 20.0), (20.0, 50.0), (50.0, 150.0), (150.0, 500.0), (500.0, 2000.0), (2000.0, 1e12)] {
        let v: Vec<f32> = len.iter().filter(|x| *x.0 != main && *x.1 >= lo && *x.1 < hi).map(|x| *x.1).collect();
        println!("  pieces {lo:>4.0}–{:<6} m: {:>6}, {:>9.0} m", if hi > 1e9 { "∞".into() } else { format!("{hi:.0}") }, v.len(), v.iter().sum::<f32>());
    }
    let (mut rng, opts) = (Rng(0x2545_F491_4F6C_DD1D), SnapOptions { profile: Some(prof), exclude_kinds: 1 << EdgeKind::Lift as u8, ..Default::default() });
    let (mut pairs, mut failed, mut explained, mut walled, mut hits) = (0, 0, 0, 0, HashMap::<u32, usize>::new());
    while pairs < 2000 {
        let (a, b) = (rng.around(center, radius), rng.around(center, radius));
        if !(radius * 0.66..=radius * 1.78).contains(&a.dist_m(&b)) { continue; }
        let (Some(s), Some(t)) = (r.snap(a, &opts), r.snap(b, &opts)) else { continue };
        pairs += 1;
        if r.route(&s, &t, &prof).is_some() { continue; }
        failed += 1;
        let (cs, ct) = (comp[s.edge as usize], comp[t.edge as usize]);
        if cs != ct { explained += 1; }
        for c in [cs, ct] { if c == u32::MAX { walled += 1; } else if c != main { *hits.entry(c).or_default() += 1; } }
    }
    println!("{failed} of {pairs} random pairs within {radius} m have no step-free route ({explained} different pieces, {walled} walled ends)");
    let mut list: Vec<_> = hits.into_iter().collect();
    list.sort_by_key(|x| std::cmp::Reverse(x.1));
    let mut near: Vec<u32> = (0..comp.len()).filter(|&e| comp[e] != u32::MAX && comp[e] != main && g.nodes[g.edges[e].a as usize].dist_m(&center) <= radius).map(|e| comp[e]).collect();
    near.sort_unstable(); near.dedup(); near.sort_by(|a, b| len[b].partial_cmp(&len[a]).unwrap());
    for c in near.into_iter().take(15) { if !list.iter().any(|x| x.0 == c) { list.push((c, 0)); } }
    let mut members: HashMap<u32, Vec<u32>> = HashMap::new();
    for (e, &c) in comp.iter().enumerate() { if c != u32::MAX && c != main { members.entry(c).or_default().push(e as u32); } }
    let joins: HashSet<u32> = r.level_joins().iter().map(|j| j.node).collect();
    let describe = |c: u32| -> (String, &'static str) {
        let edges = &members[&c];
        let (mut kinds, mut nodes, mut lat, mut lon) = (BTreeMap::<String, f32>::new(), Vec::new(), 0f64, 0f64);
        for &e in edges {
            let ed = &g.edges[e as usize];
            *kinds.entry(format!("{:?}", ed.kind)).or_default() += g.edge_len_m(e);
            nodes.extend([ed.a, ed.b]);
            lat += g.nodes[ed.a as usize].lat_deg(); lon += g.nodes[ed.a as usize].lon_deg();
        }
        nodes.sort_unstable(); nodes.dedup();
        let mut causes: BTreeMap<&'static str, (usize, LatLon)> = BTreeMap::new();
        for &n in &nodes {
            let (p, barrier) = (g.nodes[n as usize], g.node_flags[n as usize] & NF_NO_WHEELCHAIR != 0);
            for &f in g.incident(n) {
                if comp[f as usize] == c { continue; }
                let fd = &g.edges[f as usize];
                let k = if comp[f as usize] == u32::MAX {
                    match fd.kind { EdgeKind::Steps => "stairs", EdgeKind::Escalator => "escalator", _ if fd.flags & EF_WHEELCHAIR_NO != 0 => "way tagged wheelchair=no", _ => "other unusable way" }
                } else if barrier { "barrier / raised kerb node" } else if joins.contains(&n) { "floors joined without connector" } else { "other" };
                causes.entry(k).or_insert((0, p)).0 += 1;
            }
            if barrier && g.incident(n).iter().all(|&f| comp[f as usize] == c) { causes.entry("barrier / raised kerb node").or_insert((0, p)).0 += 1; }
        }
        let k: Vec<_> = kinds.iter().map(|(k, v)| format!("{k} {v:.0} m")).collect();
        let cs: Vec<_> = causes.iter().map(|(k, v)| format!("{} × {k} (e.g. {:.6},{:.6})", v.0, v.1.lat_deg(), v.1.lon_deg())).collect();
        let dom = causes.iter().max_by_key(|x| x.1 .0).map_or("not connected to the rest of the map at all", |x| *x.0);
        let rim = if cs.is_empty() { "not connected".into() } else { cs.join("; ") };
        (
            format!(
                "island of {:.0} m, {} edges around {:.6},{:.6} [{}]; rim: {rim}",
                kinds.values().sum::<f32>(), edges.len(), lat / edges.len().max(1) as f64, lon / edges.len().max(1) as f64, k.join(", ")
            ),
            dom,
        )
    };
    let mut causes_total: BTreeMap<&'static str, usize> = BTreeMap::new();
    for (c, n) in &list {
        let (text, dom) = describe(*c);
        *causes_total.entry(dom).or_default() += n;
        println!("  {n:>3} ends on an {text}");
    }
    for (k, n) in causes_total { println!("  {n:>4}  {k}"); }
    let mut by_cause: BTreeMap<&'static str, (usize, f32)> = BTreeMap::new();
    for &c in members.keys().filter(|c| len[*c] >= kante_walk::SNAP_MIN_PIECE_M) {
        let (text, cause) = describe(c);
        if cause == "floors joined without connector" { println!("  cut off only by an unmapped floor change: {text}"); }
        let e = by_cause.entry(cause).or_default(); e.0 += 1; e.1 += len[&c];
    }
    for (k, (n, l)) in by_cause { println!("  {n:>5} pieces, {:>7.1} km  {k}", l / 1000.0); }
    Ok(())
}

fn main() -> Result<()> {
    let mut args: Vec<String> = std::env::args().skip(1).collect();
    let take = |flag: &str, a: &mut Vec<String>| a.iter().position(|x| x == flag).filter(|&i| i + 1 < a.len()).map(|i| { a.remove(i); a.remove(i) });
    let has = |flag: &str, a: &mut Vec<String>| a.iter().position(|x| x == flag).map(|i| { a.remove(i); }).is_some();

    let graph = take("--graph", &mut args).map(PathBuf::from).unwrap_or_else(|| {
        ["data/built/walkgraph-bern.bin", "../data/built/walkgraph-bern.bin", "../../data/built/walkgraph-bern.bin"]
            .into_iter().find(|c| Path::new(c).exists()).unwrap_or("data/built/walkgraph-bern.bin").into()
    });
    let speed: f32 = take("--speed", &mut args).map(|s| s.parse()).transpose()?.unwrap_or(1.3);
    let mut profile = if has("--step-free", &mut args) { WalkProfile::step_free(speed) } else { WalkProfile::normal(speed) };
    if has("--avoid-stairs", &mut args) { profile.stairs = StairsPref::Avoid; }
    if has("--no-lifts", &mut args) { profile.lifts = false; }
    if has("--no-escalators", &mut args) { profile.escalators = false; }
    if has("--wheelchair", &mut args) { profile.wheelchair = true; }
    let (edges, gj, gj_dir, center) = (has("--edges", &mut args), take("--geojson", &mut args).map(PathBuf::from), take("--geojson-dir", &mut args).map(PathBuf::from), take("--center", &mut args));
    let radius: f32 = take("--radius", &mut args).map(|s| s.parse()).transpose()?.unwrap_or(400.0);
    let max_snap: f32 = take("--max-snap", &mut args).map(|s| s.parse()).transpose()?.unwrap_or(40.0);

    let (rss0, t) = (rss_mb(), Instant::now());
    let g: WalkGraph = kante_core::io::load(&graph, WALKGRAPH_SCHEMA)?;
    let (t_load, rss1, g) = (t.elapsed(), rss_mb(), Arc::new(g));
    let t = Instant::now();
    let r = Arc::new(WalkRouter::new(g.clone()));
    let st = r.index_stats();
    println!(
        "{}: {} nodes, {} edges, {} geom, {} names ({:.2} s, {:.0} MB)\nindex: {:.3} s; grid {:.0} m ({} cells, {} entries, {:.1} MB); net {} nodes, {} arcs ({:.1} MB), {} lifts (+{:.0} MB)",
        graph.display(), g.nodes.len(), g.edges.len(), g.geom.len(), g.names.len(), t_load.as_secs_f64(), rss1 - rss0,
        t.elapsed().as_secs_f64(), st.grid_cell_m, st.grid_cells, st.grid_entries, st.grid_bytes as f64 / 1e6,
        st.routing_nodes, st.arcs, st.net_bytes as f64 / 1e6, st.lift_nodes, rss_mb() - rss1
    );

    let parse_center = |def: (f64, f64)| -> Result<LatLon> { Ok(match &center { Some(c) => parse_place(c)?.pos, None => LatLon::from_deg(def.0, def.1) }) };
    match args.first().map(String::as_str) {
        Some("route") if args.len() == 3 => {
            println!("{profile:?}");
            run_route(&r, &parse_place(&args[1])?, &parse_place(&args[2])?, &profile, max_snap, edges, gj.as_deref())?;
        }
        Some("bern") => bern(&r, edges, gj_dir.as_deref())?,
        Some("bench") => bench(&r, parse_center((46.94797, 7.44745))?)?,
        Some("check") => check(&r, parse_center((46.9488, 7.4391))?, radius),
        Some("islands") => islands(&r, parse_center((46.9488, 7.4391))?, if radius == 400.0 { 450.0 } else { radius })?,
        Some("selftest") => selftest(&r, args.get(1).map(|n| n.parse()).transpose()?.unwrap_or(3000))?,
        Some("stats") | None => {}
        _ => bail!("usage: walk-route [--graph FILE] route FROM TO [flags] | bern | bench | check | islands | selftest [N] | stats"),
    }
    Ok(())
}
