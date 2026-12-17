//! Comparing two builds of the engine on the same raw data (`kante/tools/compare`).
use anyhow::{bail, Context, Result};
use kante_core::geo::{planar, LatLon};
use kante_core::*;
use kante_link::doors::DoorIndex;
use rustc_hash::FxHashMap;
use std::io::{BufRead, Write};
use std::path::Path;
use std::sync::Arc;

struct Rng(u64);
impl Rng {
    fn new(seed: u64) -> Self {
        Rng(seed.max(1) * 0x9E37_79B9_7F4A_7C15)
    }
    fn next(&mut self) -> u64 {
        self.0 ^= self.0 << 13;
        self.0 ^= self.0 >> 7;
        self.0 ^= self.0 << 17;
        self.0
    }
    fn below(&mut self, n: usize) -> usize {
        (self.next() % n.max(1) as u64) as usize
    }
    fn unit(&mut self) -> f32 {
        (self.next() >> 40) as f32 / (1u64 << 24) as f32
    }
}

const PROFILES: [&str; 3] = ["normal", "stepfree", "wheelchair"];
const NO_STEP_KINDS: u32 = (1 << EdgeKind::Steps as u8) | (1 << EdgeKind::Escalator as u8) | (1 << EdgeKind::Lift as u8);

fn r6(x: f64) -> f64 {
    (x * 1e6).round() / 1e6
}
fn pt_json(kind: &str, p: LatLon) -> serde_json::Value {
    serde_json::json!({ "kind": kind, "lat": r6(p.lat_deg()), "lon": r6(p.lon_deg()) })
}
fn load_doors(data: &Path) -> Result<DoorIndex> {
    io::load(&data.join("built/doors.bin"), DOORS_SCHEMA)
}
fn load_router(path: &Path) -> Result<kante_walk::WalkRouter> {
    Ok(kante_walk::WalkRouter::new(Arc::new(io::load::<WalkGraph>(path, WALKGRAPH_SCHEMA)?)))
}

#[derive(serde::Deserialize)]
struct LinkDataV2 {
    links: Vec<StopLink>,
    normal: Footpaths,
    step_free: Footpaths,
}

fn load_links_and_fp(data: &Path) -> Result<(Vec<StopLink>, Footpaths, Footpaths)> {
    let p = data.join("built/links.bin");
    match io::schema_of(&p).as_deref() {
        Some("links-v2") => {
            let l: LinkDataV2 = io::load(&p, "links-v2")?;
            Ok((l.links, l.normal, l.step_free))
        }
        _ => {
            let l: LinkData = io::load(&p, LINKS_SCHEMA)?;
            let links = (0..l.links.len() as StopIdx).map(|i| l.stop_link(i)).collect();
            Ok((links, l.normal, l.step_free))
        }
    }
}

fn ways_at(g: &WalkGraph, n: u32) -> Vec<i64> {
    let mut w: Vec<i64> = g.incident(n).iter().filter(|&&e| g.edges[e as usize].kind != EdgeKind::Lift).map(|&e| g.osm_way(e)).collect();
    w.sort_unstable();
    w.dedup();
    w
}

fn parse_geom(v: &serde_json::Value) -> Result<Vec<LatLon>> {
    Ok(v["geometry"]
        .as_array()
        .context("geometry")?
        .iter()
        .map(|c| LatLon::from_deg(c[1].as_f64().unwrap_or(0.0), c[0].as_f64().unwrap_or(0.0)))
        .collect())
}

fn sample(data: &Path, n: usize, seed: u64) -> Result<()> {
    let mut rng = Rng::new(seed);
    let ix = load_doors(data)?;
    let tt: Timetable = io::load(&data.join("built/timetable.bin"), TIMETABLE_SCHEMA)?;
    let router = load_router(&data.join("built/walkgraph.bin"))?;
    let g = router.graph().clone();
    let reg = kante_link::register::read(&data.join("raw/register/adr.csv.zip"), None)?;
    eprintln!("{} addresses, {} buildings, {} edges, {} stations", reg.len(), ix.doors.buildings.len(), g.edges.len(), tt.stations.len());

    let pool: Vec<LatLon> = (0..(n * 4).min(n * 40)).map(|_| reg[rng.below(reg.len())].pos).collect();
    let (mut points, mut origins) = (Vec::new(), Vec::new());
    let push = |points: &mut Vec<serde_json::Value>, origins: &mut Vec<LatLon>, kind: &str, p: LatLon| {
        points.push(pt_json(kind, p));
        origins.push(p);
    };
    for &p in pool.iter().take(n * 2 / 5) {
        push(&mut points, &mut origins, if ix.buildings_at(p).is_empty() { "address-out" } else { "address" }, p);
    }
    let walkable = |e: &WalkEdge| {
        matches!(e.kind, EdgeKind::Sidewalk | EdgeKind::Footway | EdgeKind::Path | EdgeKind::Road | EdgeKind::Pedestrian | EdgeKind::Crossing)
            && e.flags & (EF_TUNNEL | EF_BRIDGE | EF_INDOOR) == 0
    };
    let mut k = 0;
    while k < n / 5 {
        let e = rng.below(g.edges.len());
        if !walkable(&g.edges[e]) {
            continue;
        }
        let geom = g.edge_geom(e as u32);
        let i = rng.below(geom.len() - 1);
        let ((ax, ay), (bx, by), t) = (geom[i].xy(), geom[i + 1].xy(), rng.unit());
        let (dx, dy) = (bx - ax, by - ay);
        let l = (dx * dx + dy * dy).sqrt().max(1e-3);
        let off = (rng.unit() * 2.0 - 1.0) * 5.0;
        push(&mut points, &mut origins, "street", LatLon::from_xy(ax + dx * t - dy / l * off, ay + dy * t + dx / l * off));
        k += 1;
    }
    let swiss: Vec<&Station> = tt.stations.iter().filter(|s| s.didok / 100_000 == 85 && !s.pos.is_none()).collect();
    for _ in 0..n / 10 {
        push(&mut points, &mut origins, "station", swiss[rng.below(swiss.len())].pos);
    }
    for _ in 0..n / 10 {
        let s = swiss[rng.below(swiss.len())];
        let mut v = pt_json("station-id", s.pos);
        v["id"] = serde_json::json!(format!("st:{}", s.gtfs_id));
        points.push(v);
        origins.push(s.pos);
    }
    let (lat0, lat1, lon0, lon1) = (45.82, 47.81, 5.96, 10.49);
    let off_opts = |m: f32| kante_walk::SnapOptions { max_dist_m: m, level: None, profile: None, exclude_kinds: 0 };
    let mut k = 0;
    while k < n * 12 / 100 {
        let p = LatLon::from_deg(lat0 + (lat1 - lat0) * rng.unit() as f64, lon0 + (lon1 - lon0) * rng.unit() as f64);
        if router.snap(p, &off_opts(50.0)).is_none() && router.snap(p, &off_opts(1000.0)).is_some() {
            push(&mut points, &mut origins, "off-network", p);
            k += 1;
        }
    }
    let foreign: Vec<&Stop> = tt
        .stops
        .iter()
        .filter(|s| tt.stations[s.station as usize].didok / 100_000 != 85 && !s.pos.is_none() && (lat0..lat1).contains(&s.pos.lat_deg()) && (lon0..lon1).contains(&s.pos.lon_deg()))
        .collect();
    while points.len() < n && !foreign.is_empty() {
        let (x, y) = foreign[rng.below(foreign.len())].pos.xy();
        let p = LatLon::from_xy(x + (rng.unit() * 2.0 - 1.0) * 3000.0, y + (rng.unit() * 2.0 - 1.0) * 3000.0);
        if router.snap(p, &off_opts(1000.0)).is_some() {
            push(&mut points, &mut origins, "border", p);
        }
    }
    let cell = |p: &LatLon| {
        let (x, y) = p.xy();
        ((x / 1000.0).floor() as i32, (y / 1000.0).floor() as i32)
    };
    let mut grid: FxHashMap<(i32, i32), Vec<u32>> = FxHashMap::default();
    for (i, p) in pool.iter().enumerate() {
        grid.entry(cell(p)).or_default().push(i as u32);
    }
    let mut walks = Vec::new();
    for (i, o) in origins.iter().enumerate() {
        let (cx, cy) = cell(o);
        for _ in 0..20 {
            let Some(v) = grid.get(&(cx + rng.below(5) as i32 - 2, cy + rng.below(5) as i32 - 2)) else { continue };
            let d = pool[v[rng.below(v.len())] as usize];
            if (100.0..=2500.0).contains(&o.dist_m(&d)) {
                walks.push(serde_json::json!({ "from": points[i], "to": pt_json("address", d), "profile": PROFILES[i % 3] }));
                break;
            }
        }
    }
    let (mut trips, mut t) = (Vec::new(), 0);
    while trips.len() < n / 5 && t < n * 50 {
        t += 1;
        let (i, b) = (rng.below(points.len()), pool[rng.below(pool.len())]);
        if (3000.0..=60000.0).contains(&origins[i].dist_m(&b)) {
            let k = trips.len();
            trips.push(serde_json::json!({ "from": points[i], "to": pt_json("address", b), "hour": 5 + (k * 7) % 19, "profile": PROFILES[k % 3] }));
        }
    }
    eprintln!("{} points, {} walks, {} trips", points.len(), walks.len(), trips.len());
    serde_json::to_writer(std::io::stdout().lock(), &serde_json::json!({ "seed": seed, "points": points, "walks": walks, "trips": trips }))?;
    Ok(())
}

fn through_sampled(ix: &DoorIndex, p: LatLon, q: LatLon, trim_m: f32) -> bool {
    let (len, usable) = (p.dist_m(&q), (p.dist_m(&q) - trim_m).max(0.0));
    if usable < 0.4 {
        return false;
    }
    let ((a, b), n) = ((p.xy(), q.xy()), (usable / 0.25).ceil() as usize);
    let pts: Vec<(f32, f32)> = (0..=n)
        .map(|k| {
            let t = (k as f32 * 0.25).min(usable) / len;
            (a.0 + (b.0 - a.0) * t, a.1 + (b.1 - a.1) * t)
        })
        .collect();
    ix.buildings_near(p, q).into_iter().any(|bld| {
        let r = ix.rings_of(bld);
        let (mut inn, mut out) = (false, false);
        for &x in &pts {
            if planar::rings_dist(x, &r) > 0.3 {
                if planar::in_rings(x, &r) { inn = true; } else { out = true; }
            }
        }
        inn && out
    })
}

fn hop(a: &Path, b: &Path, c: [f64; 4]) -> Result<()> {
    let prof = WalkProfile { hills: HillsPref::Normal, ..WalkProfile::step_free(1.3) };
    let (p0, p1) = (LatLon::from_deg(c[0], c[1]), LatLon::from_deg(c[2], c[3]));
    let o = kante_walk::SnapOptions { max_dist_m: 0.2, level: None, profile: None, exclude_kinds: 0 };
    for p in [a, b] {
        let r = load_router(p)?;
        let (Some(x), Some(y)) = (r.snap(p0, &o), r.snap(p1, &o)) else {
            println!("{}: no snap", p.display());
            continue;
        };
        let g = r.graph();
        let w = r.route(&x, &y, &prof).map(|w| walk_secs(w.cost.var_m, w.cost.fix_s, 1.3));
        println!("  dijkstra {:?}", r.one_to_many(&x, &[y], &prof, 3600.0)[0].map(|c| c.secs(1.3)));
        let ye = &g.edges[y.edge as usize];
        let mut ts: Vec<(u32, f32)> = (0..=4).map(|k| (y.edge, k as f32 / 4.0)).collect();
        for n in [ye.a, ye.b] {
            for &e in g.incident(n).iter().filter(|&&e| e != y.edge) {
                ts.push((e, if g.edges[e as usize].a == n { 0.02 } else { 0.98 }));
            }
        }
        let snaps: Vec<Snap> = ts.iter().map(|&(e, f)| r.snap_at(e, f)).collect();
        let cs = r.one_to_many(&x, &snaps, &prof, 3600.0);
        for (k, (&(e, f), &c)) in ts.iter().zip(&cs).enumerate() {
            let one = r.one_to_many(&x, &snaps[k..=k], &prof, 3600.0)[0].map(|c| c.secs(1.3));
            println!("    edge {e} way {} at {f:.2}: {:?} (alone {one:?})", g.osm_way(e), c.map(|c| c.secs(1.3)));
        }
        for j in r.level_joins().iter().filter(|j| g.nodes[j.node as usize].dist_m(&p1) < 30.0) {
            let np = g.nodes[j.node as usize];
            println!("  level join at node {} {:.6},{:.6}: {j:?}", j.node, np.lat_deg(), np.lon_deg());
        }
        for (n, _) in g.nodes.iter().enumerate().filter(|(_, np)| np.dist_m(&p1) < 0.5) {
            println!("  node {n}: arcs {:?}", r.arcs_at(n as u32));
        }
        let ud = r.upside_down_edges();
        for (e, ed) in g.edges.iter().enumerate() {
            if g.nodes[ed.a as usize].dist_m(&p1) < 30.0 && ud.contains(&(e as u32)) {
                println!("  upside-down edge {e} way {}", g.osm_way(e as u32));
            }
        }
        let e = r.route_edges(&x, &y, &prof).unwrap_or_default();
        println!("{}: {w:?} s via {:?}; from {x:?} to {y:?}", p.display(), e.iter().map(|x| (x.0, g.osm_way(x.0))).collect::<Vec<_>>());
    }
    Ok(())
}

fn segment(data: &Path, c: [f64; 4]) -> Result<()> {
    let ix = load_doors(data)?;
    let (p, q) = (LatLon::from_deg(c[0], c[1]), LatLon::from_deg(c[2], c[3]));
    let (x, y, len) = (p.xy(), q.xy(), p.dist_m(&q));
    println!("{len:.1} m; sampled: {}, engine: {}", through_sampled(&ix, p, q, 0.0), ix.through(p, q, 0.0));
    for b in ix.buildings_near(p, q) {
        let r = ix.rings_of(b);
        let (mut i, mut o) = (false, false);
        for k in 0..=40 {
            let t = k as f32 / 40.0;
            let z = (x.0 + (y.0 - x.0) * t, x.1 + (y.1 - x.1) * t);
            if planar::rings_dist(z, &r) > 0.2 {
                if planar::in_rings(z, &r) { i = true; } else { o = true; }
            }
        }
        println!(
            "  building {b}: {} rings, {} points; p inside {} ({:.2} m from outline), q inside {} ({:.2} m), alone sampled {} engine {}",
            r.len(), r[0].len(), planar::in_rings(x, &r), planar::rings_dist(x, &r), planar::in_rings(y, &r), planar::rings_dist(y, &r), i && o,
            kante_link::doors::through_building(x, y, 0.0, std::iter::once(r.as_slice()))
        );
        for k in 0..=20 {
            let t = k as f32 / 20.0;
            let z = (x.0 + (y.0 - x.0) * t, x.1 + (y.1 - x.1) * t);
            print!(" {:.1}:{}{:.2}", t * len, if planar::in_rings(z, &r) { "in" } else { "out" }, planar::rings_dist(z, &r));
        }
        println!("\n    ring {:?}\n    p {x:?} q {y:?}", r[0]);
    }
    Ok(())
}

fn through(data: &Path) -> Result<()> {
    let (ix, router) = (load_doors(data)?, load_router(&data.join("built/walkgraph.bin"))?);
    let cell = |p: LatLon| ((p.lat_deg() * 1e6).floor() as i32, (p.lon_deg() * 1e6).floor() as i32);
    let mut covered_vertices: FxHashMap<(i32, i32), Vec<LatLon>> = FxHashMap::default();
    for (e, _) in router.graph().edges.iter().enumerate().filter(|(_, ed)| ed.flags & EF_COVERED != 0) {
        for q in router.graph().edge_geom(e as u32) {
            covered_vertices.entry(cell(*q)).or_default().push(*q);
        }
    }
    let snap0 = kante_walk::SnapOptions { max_dist_m: 0.05, level: None, profile: None, exclude_kinds: 0 };
    let covered_at = |p: LatLon| {
        let (a, b) = cell(p);
        (a - 1..=a + 1).any(|x| (b - 1..=b + 1).any(|y| covered_vertices.get(&(x, y)).is_some_and(|v| v.iter().any(|q| q.dist_m(&p) <= 0.05))))
            || router.snap(p, &snap0).is_some_and(|s| router.graph().edges[s.edge as usize].flags & EF_COVERED != 0)
    };
    let mut out = std::io::stdout().lock();
    for line in std::io::stdin().lock().lines() {
        let v: serde_json::Value = serde_json::from_str(&line?)?;
        let geom = parse_geom(&v)?;
        let ends: Vec<(usize, bool)> = v["ends"].as_array().map(|a| a.iter().filter_map(|x| Some((x[0].as_u64()? as usize, x[1].as_bool()?))).collect()).unwrap_or_default();
        let arcade: Vec<(usize, bool)> = ends.into_iter().filter(|&(i, first)| i + 1 < geom.len() && covered_at(if first { geom[i] } else { geom[i + 1] })).collect();
        let segs: Vec<usize> = (0..geom.len().saturating_sub(1))
            .filter(|&i| match arcade.iter().find(|a| a.0 == i) {
                Some(&(_, true)) => through_sampled(&ix, geom[i + 1], geom[i], 5.0),
                Some(&(_, false)) => through_sampled(&ix, geom[i], geom[i + 1], 5.0),
                None => through_sampled(&ix, geom[i], geom[i + 1], 0.0),
            })
            .collect();
        writeln!(out, "{}", serde_json::json!({ "key": v["key"], "through": segs }))?;
    }
    Ok(())
}

fn metrics(data: &Path) -> Result<()> {
    let mut g: WalkGraph = io::load(&data.join("built/walkgraph.bin"), WALKGRAPH_SCHEMA)?;
    let a: WalkAttrs = io::load(&data.join("built/walkattr.bin"), WALKATTR_SCHEMA)?;
    if a.graph != graph_fingerprint(&g) {
        bail!("walkattr.bin belongs to another walk graph");
    }
    g.attrs = a;
    let router = kante_walk::WalkRouter::new(Arc::new(g));
    let g = router.graph().clone();
    let mut out = std::io::stdout().lock();
    let snap0 = kante_walk::SnapOptions { max_dist_m: 0.05, level: None, profile: None, exclude_kinds: 0 };
    for line in std::io::stdin().lock().lines() {
        let v: serde_json::Value = serde_json::from_str(&line?)?;
        let geom = parse_geom(&v)?;
        let (mut len, mut off, mut sep, mut busy, mut road, mut car, mut fav) = (0f32, 0f32, 0f32, 0f32, 0f32, 0f32, 0f32);
        let mut seq: Vec<(u32, usize)> = Vec::new();
        let mut ways: Vec<(i64, f32)> = Vec::new();
        for i in 0..geom.len().saturating_sub(1) {
            let (p, q) = (geom[i], geom[i + 1]);
            let d = p.dist_m(&q);
            len += d;
            if d < 0.01 {
                continue;
            }
            let Some(s) = router.snap(p.lerp(&q, 0.5), &snap0) else {
                off += d;
                continue;
            };
            let (e, ed, ea) = (s.edge, &g.edges[s.edge as usize], g.attrs.edge(s.edge));
            if matches!(ed.kind, EdgeKind::Road | EdgeKind::RoadBusy) {
                road += d;
                if ea & EA_SIDEWALK_SEPARATE != 0 && ed.flags & EF_HAS_SIDEWALK == 0 { sep += d; } else if ea & EA_ROAD >= RC_TERTIARY { busy += d; }
            }
            if ea & EA_CAR_ONLY != 0 { car += d; }
            if ea & EA_FAVOURED != 0 { fav += d; }
            if seq.last().is_none_or(|l| l.0 != e) {
                seq.push((e, i));
            }
            let w = g.osm_way(e);
            match ways.iter_mut().find(|x| x.0 == w) {
                Some(x) => x.1 += d,
                None => ways.push((w, d)),
            }
        }
        let (mut crossings, mut cross_s, mut blocked, mut turns, mut turn_s, mut cross_at) = (0u32, 0f32, 0u32, 0u32, 0f32, Vec::new());
        for w in seq.windows(2) {
            let ((e1, e2), at) = ((w[0].0, w[1].0), geom[w[1].1]);
            let (a1, b1, a2, b2) = (g.edges[e1 as usize].a, g.edges[e1 as usize].b, g.edges[e2 as usize].a, g.edges[e2 as usize].b);
            let Some(node) = [a1, b1].into_iter().filter(|&n| n == a2 || n == b2).min_by(|&x, &y| g.nodes[x as usize].dist_m(&at).total_cmp(&g.nodes[y as usize].dist_m(&at))) else { continue };
            let (t, c, b) = router.transition(node, e1, e2);
            if t > 0.0 {
                turns += 1;
                turn_s += t;
            }
            if c > 0.0 || b {
                crossings += 1;
                cross_s += c;
                blocked += b as u32;
                let p = g.nodes[node as usize];
                cross_at.push(serde_json::json!([r6(p.lon_deg()), r6(p.lat_deg()), c, b]));
            }
        }
        let r1 = |x: f32| (x * 10.0).round() / 10.0;
        writeln!(out, "{}", serde_json::json!({
            "key": v["key"], "len_m": r1(len), "off_m": r1(off), "sep_m": r1(sep), "busy_m": r1(busy), "road_m": r1(road), "car_m": r1(car), "favoured_m": r1(fav),
            "crossings": crossings, "cross_s": r1(cross_s), "blocked": blocked, "turns": turns, "turn_s": r1(turn_s), "cross_at": cross_at,
            "ways": ways.iter().map(|&(w, m)| serde_json::json!([w, r1(m)])).collect::<Vec<_>>()
        }))?;
    }
    Ok(())
}

fn geo(data: &Path) -> Result<()> {
    let mut g: WalkGraph = io::load(&data.join("built/walkgraph.bin"), WALKGRAPH_SCHEMA)?;
    if let Ok(a) = io::load::<WalkAttrs>(&data.join("built/walkattr.bin"), WALKATTR_SCHEMA) {
        if a.graph == graph_fingerprint(&g) {
            g.attrs = a;
        }
    }
    let router = kante_walk::WalkRouter::new(Arc::new(g));
    let (g, ix) = (router.graph().clone(), load_doors(data)?);
    let ll = |p: &LatLon| serde_json::json!([r6(p.lon_deg()), r6(p.lat_deg())]);
    let mut out = std::io::stdout().lock();
    for line in std::io::stdin().lock().lines() {
        let line = line?;
        let f: Vec<&str> = line.split_whitespace().collect();
        if f.len() != 5 {
            continue;
        }
        let b: Vec<f64> = f[1..].iter().map(|x| x.parse().unwrap_or(0.0)).collect();
        let bbox = BBox::from_deg(b[0], b[1], b[2], b[3]);
        let edges: Vec<_> = router
            .edges_in(&bbox)
            .into_iter()
            .map(|e| {
                let (ed, a) = (&g.edges[e as usize], g.attrs.edge(e));
                let geom_json: Vec<_> = g.edge_geom(e).iter().map(ll).collect();
                serde_json::json!([
                    format!("{:?}", ed.kind), a & EA_ROAD, (a & EA_SIDEWALK_SEPARATE != 0) as u8,
                    (ed.flags & EF_HAS_SIDEWALK != 0) as u8, g.edge_name(e), geom_json
                ])
            })
            .collect();
        let crossings: Vec<_> = g
            .nodes
            .iter()
            .enumerate()
            .filter(|&(n, p)| bbox.contains(p) && g.node_flags[n] & (NF_CROSSING | NF_CROSSING_SIGNALS) != 0)
            .map(|(n, p)| serde_json::json!([r6(p.lon_deg()), r6(p.lat_deg()), (g.node_flags[n] & NF_CROSSING_SIGNALS != 0) as u8]))
            .collect();
        let (mut doors, mut outlines) = (Vec::new(), Vec::new());
        for bl in ix.buildings_near(bbox.min, bbox.max) {
            if let Some(r) = ix.doors.rings_of(bl).first() {
                outlines.push(r.iter().map(ll).collect::<Vec<_>>());
            }
            for di in ix.doors.doors_of(bl) {
                let d = &ix.doors.doors[di as usize];
                doors.push(serde_json::json!([r6(d.pos.lon_deg()), r6(d.pos.lat_deg()), ix.doors.door_kind(di).as_str(), ix.doors.door_faces(di)]));
            }
        }
        writeln!(out, "{}", serde_json::json!({ "key": f[0], "edges": edges, "crossings": crossings, "doors": doors, "buildings": outlines }))?;
    }
    Ok(())
}

fn lifts(a: &Path, b: &Path) -> Result<()> {
    let (ga, gb): (WalkGraph, WalkGraph) = (io::load(a, WALKGRAPH_SCHEMA)?, io::load(b, WALKGRAPH_SCHEMA)?);
    let lift_keys = |g: &WalkGraph| {
        let mut v: Vec<_> = (0..g.edges.len())
            .filter(|&e| g.edges[e].kind == EdgeKind::Lift)
            .map(|e| {
                let ed = &g.edges[e];
                let p = g.nodes[ed.a as usize];
                ((g.osm_way(e as u32), ed.level_a.min(ed.level_b), ed.level_a.max(ed.level_b), (p.lat / 10, p.lon / 10)), e)
            })
            .collect();
        v.sort_unstable();
        v
    };
    let index = |g: &WalkGraph| {
        let mut m: FxHashMap<(i32, i32), Vec<u32>> = FxHashMap::default();
        for (i, n) in g.nodes.iter().enumerate() {
            m.entry((n.lat / 10, n.lon / 10)).or_default().push(i as u32);
        }
        m
    };
    let ((la, lb), (ia, ib)) = ((lift_keys(&ga), lift_keys(&gb)), (index(&ga), index(&gb)));
    let lv = |l: i8| if l == LEVEL_NONE { "?".into() } else { format!("{}", l as f32 / 2.0) };
    type LiftGroup = (Vec<String>, Vec<String>, String);
    let mut groups: std::collections::BTreeMap<(i64, (i32, i32)), LiftGroup> = Default::default();
    for (removed, (x, gx), (y, gy, iy)) in [(true, (&la, &ga), (&lb, &gb, &ib)), (false, (&lb, &gb), (&la, &ga, &ia))] {
        for (k, e) in x.iter().filter(|(k, _)| y.binary_search_by(|(ky, _)| ky.cmp(k)).is_err()) {
            let ed = &gx.edges[*e];
            let (wa, wb) = (ways_at(gx, ed.a), ways_at(gx, ed.b));
            let mut want: Vec<i64> = wa.iter().chain(&wb).copied().collect();
            want.sort_unstable();
            want.dedup();
            let mut nodes = Vec::new();
            for dl in -6..=6 {
                for dn in -8..=8 {
                    if let Some(v) = iy.get(&(k.3 .0 + dl, k.3 .1 + dn)) {
                        nodes.extend(v.iter().copied().filter(|&n| gy.nodes[n as usize].dist_m(&gx.nodes[ed.a as usize]) < 5.0));
                    }
                }
            }
            let has = |n: u32, w: &[i64]| {
                let x = ways_at(gy, n);
                !w.is_empty() && w.iter().any(|v| x.contains(v))
            };
            let what = if nodes.iter().any(|&n| has(n, &wa) && has(n, &wb)) {
                "joined at one node"
            } else if nodes.iter().any(|&n| {
                has(n, &wa) && gy.incident(n).iter().any(|&f| {
                    let le = &gy.edges[f as usize];
                    le.kind == EdgeKind::Lift && has(if le.a == n { le.b } else { le.a }, &wb)
                })
            }) {
                "joined by a lift"
            } else {
                "not joined there"
            };
            let gr = groups.entry((k.0, (k.3 .0 / 100, k.3 .1 / 100))).or_default();
            let s = format!("{}–{} ({what}; ways {want:?})", lv(k.1), lv(k.2));
            if removed { gr.0.push(s); } else { gr.1.push(s); }
            let p = gx.nodes[ed.a as usize];
            gr.2 = format!("{:.5},{:.5}", p.lat_deg(), p.lon_deg());
        }
    }
    let mut out = std::io::stdout().lock();
    writeln!(out, "lift edges: {} in A, {} in B; {} lifts differ", la.len(), lb.len(), groups.len())?;
    for ((id, _), (rem, add, at)) in &groups {
        writeln!(out, "{} at {at}", if *id == 0 { "node lift".into() } else { format!("way {id}") })?;
        for r in rem { writeln!(out, "   - {r}")?; }
        for a in add { writeln!(out, "   + {a}")?; }
    }
    Ok(())
}

fn doors(data: &Path, n: usize, seed: u64) -> Result<()> {
    let (ix, router) = (load_doors(data)?, load_router(&data.join("built/walkgraph.bin"))?);
    let (d, mut rng) = (&ix.doors, Rng::new(seed));
    let all: Vec<u32> = (0..d.doors.len() as u32).filter(|&i| !d.attach_of(i).is_empty() && d.attach_of(i).iter().all(|a| a.through())).collect();
    eprintln!("{} of {} doors joined only through a building", all.len(), d.doors.len());
    let mut out = std::io::stdout().lock();
    let (mut own, mut other, mut sub, m) = (0, 0, 0, 5000.min(all.len()));
    for k in 0..m {
        let i = all[rng.below(all.len())];
        let (door, a) = (&d.doors[i as usize], d.attach_of(i)[0]);
        let b = d.buildings.partition_point(|b| b.door_off <= i).saturating_sub(1) as u32;
        let q = router.snap_at(a.edge, a.frac()).pos;
        let rings = ix.rings_of(b);
        let own_hit = kante_link::doors::through_building(door.pos.xy(), q.xy(), 0.0, std::iter::once(rings.as_slice()));
        if own_hit { own += 1; } else { other += 1; }
        sub += d.addr_of(i).split(' ').next_back().is_some_and(|n| n.contains('.')) as usize;
        if k < n {
            writeln!(
                out, "{:.6},{:.6} {} {:?} line {:.1} m, through {}",
                door.pos.lat_deg(), door.pos.lon_deg(), d.addr_of(i), d.door_kind(i),
                a.dist_m(), if own_hit { "its own building" } else { "another" }
            )?;
        }
    }
    writeln!(out, "of {m}: through its own building {own}, only through another {other}; sub-addresses (\"5.1\") {sub}")?;
    Ok(())
}

fn profile_of(o: &serde_json::Value) -> WalkProfile {
    let stairs = match o["stairs"].as_str() {
        Some("never") => StairsPref::Never,
        Some("avoid") => StairsPref::Avoid,
        _ => StairsPref::Ok,
    };
    let wheelchair = o["wheelchair"].as_bool().unwrap_or(false);
    WalkProfile { speed_mps: 1.3, stairs, escalators: o["escalators"].as_bool().unwrap_or(true) && !wheelchair, lifts: true, wheelchair, hills: HillsPref::Normal, backwards: false, at: None }
}

fn explain(a_dir: &Path, b_dir: &Path) -> Result<()> {
    let tt: Timetable = io::load(&b_dir.join("built/timetable.bin"), TIMETABLE_SCHEMA)?;
    let (ra, rb) = (load_router(&a_dir.join("built/walkgraph.bin"))?, load_router(&b_dir.join("built/walkgraph.bin"))?);
    let (ga, gb) = (ra.graph().clone(), rb.graph().clone());
    let (la, lb) = (load_links_and_fp(a_dir)?.0, load_links_and_fp(b_dir)?.0);
    let mut at: FxHashMap<(i32, i32), Vec<u32>> = FxHashMap::default();
    for e in 0..gb.edges.len() as u32 {
        for p in gb.edge_geom(e) {
            at.entry((p.lat, p.lon)).or_default().push(e);
        }
    }
    let same = |x: &WalkEdge, y: &WalkEdge| {
        x.kind == y.kind
            && x.flags == y.flags
            && x.steps == y.steps
            && ((x.level_a, x.level_b) == (y.level_a, y.level_b) || (x.level_a, x.level_b) == (y.level_b, y.level_a))
    };
    let b_has = |e: u32| -> Option<&'static str> {
        let (ea, way, pts) = (&ga.edges[e as usize], ga.osm_way(e), ga.edge_geom(e));
        let mut cand: Vec<u32> = pts
            .iter()
            .flat_map(|p| at.get(&(p.lat, p.lon)).into_iter().flatten().copied())
            .filter(|&f| gb.osm_way(f) == way && gb.edges[f as usize].kind == ea.kind)
            .collect();
        cand.sort_unstable();
        cand.dedup();
        let what = || match ea.kind {
            EdgeKind::Lift => "a lift edge",
            _ if way == 0 => "a connector the import made (way 0)",
            _ if ea.flags & EF_AREA != 0 => "a straight line across an area",
            _ => "an edge of a way",
        };
        if cand.is_empty() { return Some(what()); }
        let tagged: Vec<u32> = cand.into_iter().filter(|&f| same(ea, &gb.edges[f as usize])).collect();
        if tagged.is_empty() { return Some(if ea.kind == EdgeKind::Lift { "a lift edge, other floors" } else { "an edge whose tags or floors changed" }); }
        let covered = pts.iter().all(|p| tagged.iter().any(|&f| gb.edge_geom(f).contains(p)));
        let one = tagged.iter().any(|&f| pts.iter().all(|p| gb.edge_geom(f).contains(p)));
        let len: f32 = tagged.iter().map(|&f| gb.edge_len_m(f)).sum();
        if covered && (one || (len - ga.edge_len_m(e)).abs() < 0.5 + 0.01 * ga.edge_len_m(e)) {
            return None;
        }
        let (pa, pb) = (ga.nodes[ea.a as usize], ga.nodes[ea.b as usize]);
        let starts: Vec<u32> = at.get(&(pa.lat, pa.lon)).into_iter().flatten().flat_map(|&f| [gb.edges[f as usize].a, gb.edges[f as usize].b]).filter(|&m| gb.nodes[m as usize] == pa).collect();
        let (mut seen, mut todo) = (starts.clone(), starts);
        while let Some(m) = todo.pop() {
            if gb.nodes[m as usize] == pb { return None; }
            if seen.len() > 200 { break; }
            for &f in gb.incident(m) {
                let fe = &gb.edges[f as usize];
                if gb.osm_way(f) == way && same(ea, fe) {
                    let o = if fe.a == m { fe.b } else { fe.a };
                    if !seen.contains(&o) {
                        seen.push(o);
                        todo.push(o);
                    }
                }
            }
        }
        Some(what())
    };
    let by_id: FxHashMap<&str, usize> = tt.stops.iter().enumerate().map(|(i, s)| (s.gtfs_id.as_str(), i)).collect();
    let st_by_id: FxHashMap<&str, usize> = tt.stations.iter().enumerate().map(|(i, s)| (s.gtfs_id.as_str(), i)).collect();
    let mut out = std::io::stdout().lock();
    for line in std::io::stdin().lock().lines() {
        let v: serde_json::Value = serde_json::from_str(&line?)?;
        let prof = profile_of(&v["options"]);
        let stop = *by_id.get(v["stop"].as_str().unwrap_or("")).context("stop")?;
        let (a_link, b_link) = (&la[stop], &lb[stop]);
        let relinked = a_link.matched == LinkMatch::None
            || b_link.matched == LinkMatch::None
            || a_link.snap.pos.dist_m(&b_link.snap.pos) > 0.5
            || ga.osm_way(a_link.snap.edge) != gb.osm_way(b_link.snap.edge);
        let pt = &v["point"];
        let start = |r: &kante_walk::WalkRouter| -> Result<Option<Snap>> {
            Ok(if let Some(id) = pt["id"].as_str() {
                let st = &tt.stations[*st_by_id.get(id.trim_start_matches("st:")).context("station")?];
                r.snap(st.pos, &kante_walk::SnapOptions { max_dist_m: 120.0, level: Some(0), profile: Some(prof), exclude_kinds: NO_STEP_KINDS | (1 << EdgeKind::Platform as u8) })
                    .or_else(|| kante_link::ends::snap_main(r, st.pos, &prof))
            } else {
                kante_link::ends::snap_main(r, LatLon::from_deg(pt["lat"].as_f64().unwrap_or(0.0), pt["lon"].as_f64().unwrap_or(0.0)), &prof)
            })
        };
        let from_stop = v["from_stop"].as_str().and_then(|id| by_id.get(id).copied());
        let (snap, snap_b) = match from_stop {
            Some(f) => ((la[f].matched != LinkMatch::None).then_some(la[f].snap), (lb[f].matched != LinkMatch::None).then_some(lb[f].snap)),
            None => (start(&ra)?, start(&rb)?),
        };
        let mut cause = String::new();
        let moved = |sa: Snap, sb: Snap| sa.pos.dist_m(&sb.pos) > 0.5 || ga.osm_way(sa.edge) != gb.osm_way(sb.edge);
        if from_stop.is_some() && !matches!((snap, snap_b), (Some(x), Some(y)) if !moved(x, y)) {
            cause = "relinked (the first boarding point)".into();
        } else if let (Some(sa), Some(sb)) = (snap, snap_b) {
            if moved(sa, sb) {
                let pa = ga.nodes[ga.edges[sa.edge as usize].a as usize];
                let crumb = at.get(&(pa.lat, pa.lon)).into_iter().flatten().any(|&f| gb.osm_way(f) == ga.osm_way(sa.edge) && !rb.usable(f, &prof));
                cause = format!(
                    "snap: B starts elsewhere ({}{:?}, way {}, {:.1} m) than A ({:?}, way {}, {:.1} m)",
                    if crumb { "A's way is cut off by stairs in B, so on " } else { "" },
                    gb.edges[sb.edge as usize].kind, gb.osm_way(sb.edge), sb.dist_m,
                    ga.edges[sa.edge as usize].kind, ga.osm_way(sa.edge), sa.dist_m
                );
            }
        }
        let mut reproduced = false;
        if let Some(sn) = snap {
            if let Some(path) = ra.route(&sn, &a_link.snap, &prof) {
                let secs = walk_secs(path.cost.var_m + sn.dist_m + a_link.snap.dist_m, path.cost.fix_s, prof.speed_mps).ceil() as i64 + 30;
                reproduced = v["a_secs"].as_i64().is_some_and(|a| (a - secs).abs() <= 1);
                let edges = ra.route_edges(&sn, &a_link.snap, &prof).unwrap_or_default();
                if std::env::var_os("COMPARE_VERBOSE").is_some() {
                    for &(e, f0, f1) in &edges {
                        let ed = &ga.edges[e as usize];
                        let (pa, pb) = (ga.nodes[ed.a as usize], ga.nodes[ed.b as usize]);
                        eprintln!(
                            "A edge {e} {:?} way {} flags {:#x} levels {}/{} {:.1} m [{f0:.2}..{f1:.2}] {:.6},{:.6} -> {:.6},{:.6}: in B {:?}",
                            ed.kind, ga.osm_way(e), ed.flags, ed.level_a, ed.level_b, ga.edge_len_m(e),
                            pa.lat_deg(), pa.lon_deg(), pb.lat_deg(), pb.lon_deg(), b_has(e)
                        );
                    }
                    eprintln!("A snap {snap:?}\nB snap {snap_b:?}");
                    if let Some(sb) = snap_b {
                        if let Some(pb) = rb.route(&sb, &b_link.snap, &prof) {
                            eprintln!("A {:.0} s, B {:.0} s on its own graph", walk_secs(path.cost.var_m, path.cost.fix_s, 1.3), walk_secs(pb.cost.var_m, pb.cost.fix_s, 1.3));
                            let o = kante_walk::SnapOptions { max_dist_m: 0.2, level: None, profile: Some(prof), exclude_kinds: 0 };
                            let mids: Vec<Snap> = edges.iter().map(|&(e, _, _)| ra.snap_at(e, 0.5)).collect();
                            let tbs: Vec<Option<Snap>> = mids.iter().map(|m| rb.snap(m.pos, &o)).collect();
                            let ca = ra.one_to_many(&sn, &mids, &prof, 3600.0);
                            let tbv: Vec<Snap> = tbs.iter().map(|t| t.unwrap_or(mids[0])).collect();
                            let cb = rb.one_to_many(&sb, &tbv, &prof, 3600.0);
                            let mut last = 0f32;
                            for (k, &(e, _, _)) in edges.iter().enumerate() {
                                let (x, y) = (ca[k].map(|c| c.secs(1.3)), cb[k].map(|c| c.secs(1.3)));
                                let d = y.unwrap_or(9e9) - x.unwrap_or(0.0);
                                if (d - last).abs() > 3.0 {
                                    let ed = &ga.edges[e as usize];
                                    let (pa, pb) = (ga.nodes[ed.a as usize], ga.nodes[ed.b as usize]);
                                    eprintln!(
                                        "  edge {k} way {} {:?} {:.6},{:.6} -> {:.6},{:.6}: A {x:?} B {y:?} (B snap {:?})",
                                        ga.osm_way(e), ed.kind, pa.lat_deg(), pa.lon_deg(), pb.lat_deg(), pb.lon_deg(),
                                        tbs[k].map(|t| (t.edge, gb.osm_way(t.edge)))
                                    );
                                    last = d;
                                }
                            }
                        }
                    }
                }
                if cause.is_empty() {
                    if let Some((e, what)) = edges.iter().find_map(|&(e, _, _)| b_has(e).map(|w| (e, w))) {
                        let (ed, p) = (&ga.edges[e as usize], ga.nodes[ga.edges[e as usize].a as usize]);
                        cause = format!("graph: {what} (way {}, {:?}, at {:.6},{:.6})", ga.osm_way(e), ed.kind, p.lat_deg(), p.lon_deg());
                    } else {
                        for w in edges.windows(2) {
                            let (e1, e2) = (&ga.edges[w[0].0 as usize], &ga.edges[w[1].0 as usize]);
                            let Some(n) = [e1.a, e1.b].into_iter().find(|n| *n == e2.a || *n == e2.b) else {
                                let (w1, w2) = (ga.osm_way(w[0].0), ga.osm_way(w[1].0));
                                let nodes_b = |way: i64, e: &WalkEdge| -> Vec<u32> {
                                    [ga.nodes[e.a as usize], ga.nodes[e.b as usize]]
                                        .iter()
                                        .flat_map(|p| at.get(&(p.lat, p.lon)).into_iter().flatten().copied())
                                        .filter(|&f| gb.osm_way(f) == way)
                                        .flat_map(|f| [gb.edges[f as usize].a, gb.edges[f as usize].b])
                                        .collect()
                                };
                                let (b1, b2) = (nodes_b(w1, e1), nodes_b(w2, e2));
                                let lift = b1.iter().any(|&x| gb.incident(x).iter().any(|&f| {
                                    let fe = &gb.edges[f as usize];
                                    fe.kind == EdgeKind::Lift && b2.contains(&if fe.a == x { fe.b } else { fe.a })
                                }));
                                if !lift {
                                    let p = ga.nodes[e1.b as usize];
                                    cause = format!("graph: a lift A rides is not in B as it is (from way {w1} to way {w2}, at {:.6},{:.6})", p.lat_deg(), p.lon_deg());
                                    break;
                                }
                                continue;
                            };
                            let pos = ga.nodes[n as usize];
                            let ends = |e: u32| -> Vec<u32> {
                                let (ed, way) = (&ga.edges[e as usize], ga.osm_way(e));
                                at.get(&(pos.lat, pos.lon))
                                    .into_iter()
                                    .flatten()
                                    .copied()
                                    .filter(|&f| gb.osm_way(f) == way && gb.edges[f as usize].kind == ed.kind)
                                    .flat_map(|f| [gb.edges[f as usize].a, gb.edges[f as usize].b])
                                    .filter(|&m| gb.nodes[m as usize] == pos)
                                    .collect()
                            };
                            let (n1, n2) = (ends(w[0].0), ends(w[1].0));
                            if !n1.is_empty() && !n2.is_empty() && !n1.iter().any(|m| n2.contains(m)) {
                                cause = format!(
                                    "graph: two edges joined at a node in A are not in B (ways {} and {}, at {:.6},{:.6})",
                                    ga.osm_way(w[0].0), ga.osm_way(w[1].0), pos.lat_deg(), pos.lon_deg()
                                );
                                break;
                            }
                            if let Some(&m) = n1.iter().find(|m| n2.contains(m)) {
                                if gb.node_flags[m as usize] != ga.node_flags[n as usize] {
                                    cause = format!("graph: a node's tags changed ({:#x} → {:#x}, at {:.6},{:.6})", ga.node_flags[n as usize], gb.node_flags[m as usize], pos.lat_deg(), pos.lon_deg());
                                    break;
                                }
                            }
                        }
                    }
                }
            }
        }
        cause = match (relinked, cause.is_empty()) {
            (true, true) => "relinked".into(),
            (true, false) => format!("relinked; {cause}"),
            (false, true) => "unexplained".into(),
            (false, false) => cause,
        };
        let snap_json = |s: &Snap| serde_json::json!([s.edge, s.frac, s.dist_m]);
        writeln!(
            out,
            "{}",
            serde_json::json!({
                "key": v["key"], "cause": cause, "reproduced": reproduced,
                "b_start": snap_b.map(|s| snap_json(&s)), "b_target": snap_json(&b_link.snap),
                "options": v["options"], "limit": v["limit"]
            })
        )?;
    }
    Ok(())
}

fn footpaths(a_dir: &Path, b_dir: &Path) -> Result<()> {
    let tt: Timetable = io::load(&b_dir.join("built/timetable.bin"), TIMETABLE_SCHEMA)?;
    let ((_, fa0, fa1), (_, fb0, fb1)) = (load_links_and_fp(a_dir)?, load_links_and_fp(b_dir)?);
    let by_id: FxHashMap<&str, u32> = tt.stops.iter().enumerate().map(|(i, s)| (s.gtfs_id.as_str(), i as u32)).collect();
    let secs = |f: &Footpaths, a: u32, b: u32| f.get(a, b).map(|(v, fx)| walk_secs(v as f32, fx as f32, 1.3));
    let mut out = std::io::stdout().lock();
    for line in std::io::stdin().lock().lines() {
        let v: serde_json::Value = serde_json::from_str(&line?)?;
        let (Some(&a), Some(&b)) = (by_id.get(v["from"].as_str().unwrap_or("")), by_id.get(v["to"].as_str().unwrap_or(""))) else {
            writeln!(out, "{}", serde_json::json!({ "key": v["key"], "a": null, "b": null }))?;
            continue;
        };
        let (xa, xb) = if v["set"].as_str() == Some("step_free") { (&fa1, &fb1) } else { (&fa0, &fb0) };
        writeln!(out, "{}", serde_json::json!({ "key": v["key"], "a": secs(xa, a, b), "b": secs(xb, a, b) }))?;
    }
    Ok(())
}

fn link(data: &Path, id: &str) -> Result<()> {
    let tt: Timetable = io::load(&data.join("built/timetable.bin"), TIMETABLE_SCHEMA)?;
    let (links, _, _) = load_links_and_fp(data)?;
    let g: WalkGraph = io::load(&data.join("built/walkgraph.bin"), WALKGRAPH_SCHEMA)?;
    for (i, s) in tt.stops.iter().enumerate().filter(|(_, s)| s.gtfs_id == id) {
        let (l, e) = (&links[i], &g.edges[links[i].snap.edge as usize]);
        println!(
            "{i} {} {:?}: edge {} {:?} way {} levels {}/{} flags {:#x} at {:.7},{:.7} ({:.1} m off), level {}",
            s.label, l.matched, l.snap.edge, e.kind, g.osm_way(l.snap.edge), e.level_a, e.level_b, e.flags,
            l.snap.pos.lat_deg(), l.snap.pos.lon_deg(), l.snap.dist_m, l.level
        );
    }
    Ok(())
}

fn lift_pairs(a: &Path, b: &Path) -> Result<()> {
    let (ga, gb): (WalkGraph, WalkGraph) = (io::load(a, WALKGRAPH_SCHEMA)?, io::load(b, WALKGRAPH_SCHEMA)?);
    let mut cells: FxHashMap<(i32, i32), Vec<u32>> = FxHashMap::default();
    for (i, n) in gb.nodes.iter().enumerate() {
        cells.entry((n.lat / 500, n.lon / 700)).or_default().push(i as u32);
    }
    let (mut edges, mut pairs, mut missing) = (0usize, 0usize, 0usize);
    let mut out = std::io::stdout().lock();
    for (e, ed) in ga.edges.iter().enumerate().filter(|(_, ed)| ed.kind == EdgeKind::Lift) {
        edges += 1;
        let (at, wa, wb) = (ga.nodes[ed.a as usize], ways_at(&ga, ed.a), ways_at(&ga, ed.b));
        let mut near = Vec::new();
        for end in [ga.nodes[ed.a as usize], ga.nodes[ed.b as usize]] {
            for dl in -2..=2 {
                for dn in -2..=2 {
                    if let Some(v) = cells.get(&(end.lat / 500 + dl, end.lon / 700 + dn)) {
                        near.extend(v.iter().copied().filter(|&n| gb.nodes[n as usize].dist_m(&end) <= 5.0));
                    }
                }
            }
        }
        near.sort_unstable();
        near.dedup();
        let idx: FxHashMap<u32, usize> = near.iter().enumerate().map(|(i, &n)| (n, i)).collect();
        let mut comp = kante_core::Dsu::new(near.len());
        for (i, &n) in near.iter().enumerate() {
            for &f in gb.incident(n) {
                let fe = &gb.edges[f as usize];
                if !matches!(fe.kind, EdgeKind::Steps | EdgeKind::Escalator) {
                    if let Some(&j) = idx.get(&if fe.a == n { fe.b } else { fe.a }) {
                        comp.union(i as u32, j as u32);
                    }
                }
            }
        }
        for &x in &wa {
            for &y in wb.iter().filter(|&&y| y != x) {
                pairs += 1;
                let cx: Vec<usize> = near.iter().enumerate().filter(|(_, &n)| ways_at(&gb, n).contains(&x)).map(|(i, _)| i).collect();
                let cy: Vec<usize> = near.iter().enumerate().filter(|(_, &n)| ways_at(&gb, n).contains(&y)).map(|(i, _)| i).collect();
                if !cx.iter().any(|&i| cy.iter().any(|&j| comp.find(i as u32) == comp.find(j as u32))) {
                    missing += 1;
                    writeln!(
                        out,
                        "not joined: lift edge {e} (way {}, levels {}/{}) at {:.6},{:.6}: way {x} ↔ way {y}{}{}",
                        ga.osm_way(e as u32), ed.level_a, ed.level_b, at.lat_deg(), at.lon_deg(),
                        if cx.is_empty() { " (the first not within 5 m in B)" } else { "" },
                        if cy.is_empty() { " (the second not within 5 m in B)" } else { "" }
                    )?;
                }
            }
        }
    }
    writeln!(out, "{edges} lift edges in A, {pairs} pairs of ways they join; {missing} not joined in B")?;
    Ok(())
}

fn edges(graph: &Path, lat: f64, lon: f64, r: f32) -> Result<()> {
    let (g, p): (WalkGraph, LatLon) = (io::load(graph, WALKGRAPH_SCHEMA)?, LatLon::from_deg(lat, lon));
    let mut out = std::io::stdout().lock();
    for (e, ed) in g.edges.iter().enumerate() {
        if g.edge_geom(e as u32).iter().any(|q| q.dist_m(&p) <= r) {
            let (a, b) = (g.nodes[ed.a as usize], g.nodes[ed.b as usize]);
            writeln!(
                out,
                "{e} {:?} way {} levels {}/{} flags {:#x} {:.1} m  {:.6},{:.6} -> {:.6},{:.6} (nodes {} {}, node flags {:#x} {:#x})",
                ed.kind, g.osm_way(e as u32), ed.level_a, ed.level_b, ed.flags, g.edge_len_m(e as u32),
                a.lat_deg(), a.lon_deg(), b.lat_deg(), b.lon_deg(), ed.a, ed.b,
                g.node_flags[ed.a as usize], g.node_flags[ed.b as usize]
            )?;
        }
    }
    Ok(())
}

fn main() -> Result<()> {
    let a: Vec<String> = std::env::args().skip(1).collect();
    let arg = |i: usize| a.get(i).map_or("", String::as_str);
    match arg(0) {
        "sample" => sample(arg(1).as_ref(), arg(2).parse().unwrap_or(20000), arg(3).parse().unwrap_or(1)),
        "through" => through(arg(1).as_ref()),
        "metrics" => metrics(arg(1).as_ref()),
        "geo" => geo(arg(1).as_ref()),
        "lifts" => lifts(arg(1).as_ref(), arg(2).as_ref()),
        "lift-pairs" => lift_pairs(arg(1).as_ref(), arg(2).as_ref()),
        "edges" => edges(arg(1).as_ref(), arg(2).parse()?, arg(3).parse()?, arg(4).parse().unwrap_or(30.0)),
        "link" => link(arg(1).as_ref(), arg(2)),
        "hop" => hop(arg(1).as_ref(), arg(2).as_ref(), [arg(3).parse()?, arg(4).parse()?, arg(5).parse()?, arg(6).parse()?]),
        "segment" => segment(arg(1).as_ref(), [arg(2).parse()?, arg(3).parse()?, arg(4).parse()?, arg(5).parse()?]),
        "explain" => explain(arg(1).as_ref(), arg(2).as_ref()),
        "footpaths" => footpaths(arg(1).as_ref(), arg(2).as_ref()),
        "doors" => doors(arg(1).as_ref(), arg(2).parse().unwrap_or(30), arg(3).parse().unwrap_or(1)),
        _ => bail!("usage: compare sample <data> <points> <seed> | through <data> < walks.jsonl | lifts <graph a> <graph b> | doors <data> <n> <seed>"),
    }
}
