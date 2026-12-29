//! Comparing two builds of the engine on the same raw data (`engine/tools/compare`).
use anyhow::{bail, Context, Result};
use kante_core::geo::{planar, CellGrid, LatLon};
use kante_core::*;
use kante_link::doors::DoorIndex;
use kante_walk::{SnapOptions, WalkCost, WalkRouter};
use rustc_hash::FxHashMap;
use serde_json::{json, Value};
use std::{
    collections::BTreeMap,
    io::{BufRead, Write},
    path::Path,
    sync::Arc,
};
struct Rng(u64);
impl Rng {
    fn new(seed: u64) -> Self {
        Rng(seed.max(1) * 0x9E37_79B9_7F4A_7C15)
    }
    fn next(&mut self) -> u64 {
        for (l, s) in [(true, 13), (false, 7), (true, 17)] {
            self.0 ^= if l { self.0 << s } else { self.0 >> s };
        }
        self.0
    }
    fn below(&mut self, n: usize) -> usize {
        (self.next() % n.max(1) as u64) as usize
    }
    fn unit(&mut self) -> f32 {
        (self.next() >> 40) as f32 / (1u64 << 24) as f32
    }
    fn signed(&mut self) -> f32 {
        self.unit() * 2.0 - 1.0
    }
}
const PROFILES: [&str; 3] = ["normal", "stepfree", "wheelchair"];
const NO_STEP_KINDS: u32 =
    (1 << EdgeKind::Steps as u8) | (1 << EdgeKind::Escalator as u8) | (1 << EdgeKind::Lift as u8);
fn r6(x: f64) -> f64 {
    (x * 1e6).round() / 1e6
}
fn r1(x: f32) -> f32 {
    (x * 10.0).round() / 10.0
}
fn ll6(p: LatLon) -> String {
    format!("{:.6},{:.6}", p.lat_deg(), p.lon_deg())
}
fn ll_json(p: &LatLon) -> Value {
    json!([r6(p.lon_deg()), r6(p.lat_deg())])
}
fn pt_json(kind: &str, p: LatLon) -> Value {
    json!({ "kind": kind, "lat": r6(p.lat_deg()), "lon": r6(p.lon_deg()) })
}
fn load_built<T: serde::de::DeserializeOwned>(data: &Path, file: &str, schema: &str) -> Result<T> {
    io::load(&data.join("built").join(file), schema)
}
fn load_router(path: &Path) -> Result<WalkRouter> {
    Ok(WalkRouter::new(Arc::new(io::load::<WalkGraph>(path, WALKGRAPH_SCHEMA)?)))
}
fn edge_pts(g: &WalkGraph, e: u32) -> (&WalkEdge, LatLon, LatLon) {
    (&g.edges[e as usize], g.nodes[g.edges[e as usize].a as usize], g.nodes[g.edges[e as usize].b as usize])
}
fn snap_opts(max_dist_m: f32, profile: Option<WalkProfile>) -> SnapOptions {
    SnapOptions { max_dist_m, level: None, profile, exclude_kinds: 0 }
}
fn dedup<T: Ord>(mut v: Vec<T>) -> Vec<T> {
    v.sort_unstable();
    v.dedup();
    v
}
fn has_lift(g: &WalkGraph, n: u32, mut ok: impl FnMut(u32) -> bool) -> bool {
    g.incident(n).iter().any(|&f| g.edges[f as usize].kind == EdgeKind::Lift && ok(g.edges[f as usize].other(n)))
}
fn load_router_attrs(data: &Path, require: bool) -> Result<WalkRouter> {
    let mut g: WalkGraph = load_built(data, "walkgraph.bin", WALKGRAPH_SCHEMA)?;
    match load_built::<WalkAttrs>(data, "walkattr.bin", WALKATTR_SCHEMA) {
        Ok(a) if a.graph == graph_fingerprint(&g) => g.attrs = a,
        Ok(_) if require => bail!("walkattr.bin belongs to another walk graph"),
        Err(e) if require => return Err(e),
        _ => {}
    }
    Ok(WalkRouter::new(Arc::new(g)))
}
#[derive(serde::Deserialize)]
struct LinkDataV2 {
    links: Vec<StopLink>,
    normal: Footpaths,
    step_free: Footpaths,
}
fn load_links_and_fp(data: &Path) -> Result<(Vec<StopLink>, Footpaths, Footpaths)> {
    let p = data.join("built/links.bin");
    if io::schema_of(&p).as_deref() == Some("links-v2") {
        let l: LinkDataV2 = io::load(&p, "links-v2")?;
        return Ok((l.links, l.normal, l.step_free));
    }
    let l: LinkData = io::load(&p, LINKS_SCHEMA)?;
    Ok(((0..l.links.len() as StopIdx).map(|i| l.stop_link(i)).collect(), l.normal, l.step_free))
}
fn jsonl(mut f: impl FnMut(Value) -> Result<Value>) -> Result<()> {
    let mut out = std::io::stdout().lock();
    for line in std::io::stdin().lock().lines() {
        writeln!(out, "{}", f(serde_json::from_str(&line?)?)?)?;
    }
    Ok(())
}
fn node_grid(g: &WalkGraph) -> CellGrid<u32> {
    let mut grid = CellGrid::new(20.0);
    for (i, n) in g.nodes.iter().enumerate() {
        grid.insert(n.xy().0 as f64, n.xy().1 as f64, i as u32);
    }
    grid
}
fn near_nodes(grid: &CellGrid<u32>, g: &WalkGraph, p: LatLon, r: f32) -> Vec<u32> {
    let mut out = Vec::new();
    grid.around(p.xy().0 as f64, p.xy().1 as f64, r as f64 * 1.05 + 1.0, |n| {
        if g.nodes[n as usize].dist_m(&p) <= r {
            out.push(n);
        }
    });
    dedup(out)
}
fn ways_at(g: &WalkGraph, n: u32) -> Vec<i64> {
    dedup(
        g.incident(n).iter().filter(|&&e| g.edges[e as usize].kind != EdgeKind::Lift).map(|&e| g.osm_way(e)).collect(),
    )
}
fn parse_geom(v: &Value) -> Result<Vec<LatLon>> {
    Ok(v["geometry"]
        .as_array()
        .context("geometry")?
        .iter()
        .map(|c| LatLon::from_deg(c[1].as_f64().unwrap_or(0.0), c[0].as_f64().unwrap_or(0.0)))
        .collect())
}
fn sampled_hits(pts: &[(f32, f32)], r: &[Vec<(f32, f32)>], eps: f32) -> bool {
    let (mut inn, mut out) = (false, false);
    for &x in pts {
        if planar::rings_dist(x, r) > eps {
            if planar::in_rings(x, r) {
                inn = true;
            } else {
                out = true;
            }
        }
    }
    inn && out
}
fn through_sampled(ix: &DoorIndex, p: LatLon, q: LatLon, trim_m: f32) -> bool {
    let (len, usable) = (p.dist_m(&q), (p.dist_m(&q) - trim_m).max(0.0));
    if usable < 0.4 {
        return false;
    }
    let ((a, b), n) = ((p.xy(), q.xy()), (usable / 0.25).ceil() as usize);
    let pts: Vec<_> = (0..=n).map(|k| planar::lerp(a, b, (k as f32 * 0.25).min(usable) / len)).collect();
    ix.buildings_near(p, q).into_iter().any(|bld| sampled_hits(&pts, &ix.rings_of(bld), 0.3))
}
fn push_n<T>(v: &mut Vec<T>, add: usize, mut f: impl FnMut() -> Option<T>) {
    let target = v.len() + add;
    while v.len() < target {
        if let Some(x) = f() {
            v.push(x);
        }
    }
}
fn sample(data: &Path, n: usize, seed: u64) -> Result<()> {
    let (mut rng, ix, tt): (_, DoorIndex, Timetable) = (
        Rng::new(seed),
        load_built(data, "doors.bin", DOORS_SCHEMA)?,
        load_built(data, "timetable.bin", TIMETABLE_SCHEMA)?,
    );
    let (router, reg) = (
        load_router(&data.join("built/walkgraph.bin"))?,
        kante_link::register::read(&data.join("raw/register/adr.csv.zip"), None)?,
    );
    let g = router.graph().clone();
    eprintln!(
        "{} addresses, {} buildings, {} edges, {} stations",
        reg.len(),
        ix.doors.buildings.len(),
        g.edges.len(),
        tt.stations.len()
    );
    let pool: Vec<LatLon> = (0..(n * 4).min(n * 40)).map(|_| reg[rng.below(reg.len())].pos).collect();
    let mut pts: Vec<(LatLon, Value)> = pool
        .iter()
        .take(n * 2 / 5)
        .map(|&p| (p, pt_json(if ix.buildings_at(p).is_empty() { "address-out" } else { "address" }, p)))
        .collect();
    push_n(&mut pts, n / 5, || {
        let e = rng.below(g.edges.len());
        let ed = &g.edges[e];
        if ed.flags & (EF_TUNNEL | EF_BRIDGE | EF_INDOOR) != 0
            || !matches!(
                ed.kind,
                EdgeKind::Sidewalk
                    | EdgeKind::Footway
                    | EdgeKind::Path
                    | EdgeKind::Road
                    | EdgeKind::Pedestrian
                    | EdgeKind::Crossing
            )
        {
            return None;
        }
        let geom = g.edge_geom(e as u32);
        let i = rng.below(geom.len() - 1);
        let (((ax, ay), (bx, by)), t, off) = ((geom[i].xy(), geom[i + 1].xy()), rng.unit(), rng.signed() * 5.0);
        let ((dx, dy), l) = ((bx - ax, by - ay), (bx - ax).hypot(by - ay).max(1e-3));
        let p = LatLon::from_xy(ax + dx * t - dy / l * off, ay + dy * t + dx / l * off);
        Some((p, pt_json("street", p)))
    });
    let swiss: Vec<&Station> = tt.stations.iter().filter(|s| s.didok / 100_000 == 85 && !s.pos.is_none()).collect();
    for (with_id, kind) in [(false, "station"), (true, "station-id")] {
        for s in (0..n / 10).map(|_| swiss[rng.below(swiss.len())]) {
            let v = if with_id {
                json!({ "kind": kind, "lat": r6(s.pos.lat_deg()), "lon": r6(s.pos.lon_deg()), "id": format!("st:{}", s.gtfs_id) })
            } else {
                pt_json(kind, s.pos)
            };
            pts.push((s.pos, v));
        }
    }
    let (lat0, lat1, lon0, lon1) = (45.82, 47.81, 5.96, 10.49);
    push_n(&mut pts, n * 12 / 100, || {
        let p = LatLon::from_deg(lat0 + (lat1 - lat0) * rng.unit() as f64, lon0 + (lon1 - lon0) * rng.unit() as f64);
        (router.snap(p, &snap_opts(50.0, None)).is_none() && router.snap(p, &snap_opts(1000.0, None)).is_some())
            .then(|| (p, pt_json("off-network", p)))
    });
    let foreign: Vec<&Stop> = tt
        .stops
        .iter()
        .filter(|s| {
            tt.stations[s.station as usize].didok / 100_000 != 85
                && !s.pos.is_none()
                && (lat0..lat1).contains(&s.pos.lat_deg())
                && (lon0..lon1).contains(&s.pos.lon_deg())
        })
        .collect();
    let rem = if foreign.is_empty() { 0 } else { n.saturating_sub(pts.len()) };
    push_n(&mut pts, rem, || {
        let (x, y) = foreign[rng.below(foreign.len())].pos.xy();
        let p = LatLon::from_xy(x + rng.signed() * 3000.0, y + rng.signed() * 3000.0);
        router.snap(p, &snap_opts(1000.0, None)).is_some().then(|| (p, pt_json("border", p)))
    });
    let mut grid = CellGrid::new(1000.0);
    for (i, p) in pool.iter().enumerate() {
        grid.insert(p.xy().0 as f64, p.xy().1 as f64, i as u32);
    }
    let walks: Vec<Value> = pts
        .iter()
        .enumerate()
        .filter_map(|(i, (o, v))| {
            let (cx, cy) = grid.cell_of(o.xy().0 as f64, o.xy().1 as f64);
            (0..20).find_map(|_| {
                let cell = grid.cell((cx + rng.below(5) as i32 - 2, cy + rng.below(5) as i32 - 2));
                let d = (!cell.is_empty()).then(|| pool[cell[rng.below(cell.len())] as usize])?;
                (100.0..=2500.0)
                    .contains(&o.dist_m(&d))
                    .then(|| json!({ "from": v, "to": pt_json("address", d), "profile": PROFILES[i % 3] }))
            })
        })
        .collect();
    let (mut trips, mut t) = (Vec::new(), 0);
    while trips.len() < n / 5 && t < n * 50 {
        t += 1;
        let (i, b) = (rng.below(pts.len()), pool[rng.below(pool.len())]);
        if (3000.0..=60000.0).contains(&pts[i].0.dist_m(&b)) {
            trips.push(json!({ "from": pts[i].1, "to": pt_json("address", b), "hour": 5 + (trips.len() * 7) % 19, "profile": PROFILES[trips.len() % 3] }));
        }
    }
    eprintln!("{} points, {} walks, {} trips", pts.len(), walks.len(), trips.len());
    Ok(serde_json::to_writer(
        std::io::stdout().lock(),
        &json!({ "seed": seed, "points": pts.iter().map(|x| &x.1).collect::<Vec<_>>(), "walks": walks, "trips": trips }),
    )?)
}
fn hop(a: &Path, b: &Path, c: [f64; 4]) -> Result<()> {
    let prof = WalkProfile { hills: HillsPref::Normal, ..WalkProfile::step_free(1.3) };
    let ((p0, p1, o), secs) =
        ((LatLon::from_deg(c[0], c[1]), LatLon::from_deg(c[2], c[3]), snap_opts(0.2, None)), |c: Option<WalkCost>| {
            c.map(|c| c.secs(1.3))
        });
    for p in [a, b] {
        let r = load_router(p)?;
        let Some((x, y)) = r.snap(p0, &o).zip(r.snap(p1, &o)) else {
            println!("{}: no snap", p.display());
            continue;
        };
        let (g, ye) = (r.graph(), &r.graph().edges[y.edge as usize]);
        let w = r.route(&x, &y, &prof).map(|w| walk_secs(w.cost.var_m, w.cost.fix_s, 1.3));
        println!("  dijkstra {:?}", secs(r.one_to_many(&x, &[y], &prof, 3600.0)[0]));
        let ts: Vec<(u32, f32)> = (0..=4)
            .map(|k| (y.edge, k as f32 / 4.0))
            .chain([ye.a, ye.b].into_iter().flat_map(|n| {
                g.incident(n)
                    .iter()
                    .filter(|&&e| e != y.edge)
                    .map(move |&e| (e, if g.edges[e as usize].a == n { 0.02 } else { 0.98 }))
            }))
            .collect();
        let snaps: Vec<Snap> = ts.iter().map(|&(e, f)| r.snap_at(e, f)).collect();
        for (k, (&(e, f), &c)) in ts.iter().zip(&r.one_to_many(&x, &snaps, &prof, 3600.0)).enumerate() {
            println!(
                "    edge {e} way {} at {f:.2}: {:?} (alone {:?})",
                g.osm_way(e),
                secs(c),
                secs(r.one_to_many(&x, &snaps[k..=k], &prof, 3600.0)[0])
            );
        }
        for j in r.level_joins().iter().filter(|j| g.nodes[j.node as usize].dist_m(&p1) < 30.0) {
            println!("  level join at node {} {}: {j:?}", j.node, ll6(g.nodes[j.node as usize]));
        }
        for (n, _) in g.nodes.iter().enumerate().filter(|(_, np)| np.dist_m(&p1) < 0.5) {
            println!("  node {n}: arcs {:?}", r.arcs_at(n as u32));
        }
        let ud = r.upside_down_edges();
        for e in (0..g.edges.len() as u32)
            .filter(|&e| g.nodes[g.edges[e as usize].a as usize].dist_m(&p1) < 30.0 && ud.contains(&e))
        {
            println!("  upside-down edge {e} way {}", g.osm_way(e));
        }
        let via: Vec<_> =
            r.route_edges(&x, &y, &prof).unwrap_or_default().into_iter().map(|x| (x.0, g.osm_way(x.0))).collect();
        println!("{}: {w:?} s via {via:?}; from {x:?} to {y:?}", p.display());
    }
    Ok(())
}
fn segment(data: &Path, c: [f64; 4]) -> Result<()> {
    let (ix, p, q): (DoorIndex, _, _) =
        (load_built(data, "doors.bin", DOORS_SCHEMA)?, LatLon::from_deg(c[0], c[1]), LatLon::from_deg(c[2], c[3]));
    let ((x, y, len), pts40) = (
        (p.xy(), q.xy(), p.dist_m(&q)),
        (0..=40).map(|k| planar::lerp(p.xy(), q.xy(), k as f32 / 40.0)).collect::<Vec<_>>(),
    );
    println!("{len:.1} m; sampled: {}, engine: {}", through_sampled(&ix, p, q, 0.0), ix.through(p, q, 0.0));
    for b in ix.buildings_near(p, q) {
        let r = ix.rings_of(b);
        println!("  building {b}: {} rings, {} points; p inside {} ({:.2} m from outline), q inside {} ({:.2} m), alone sampled {} engine {}",
            r.len(), r[0].len(), planar::in_rings(x, &r), planar::rings_dist(x, &r), planar::in_rings(y, &r), planar::rings_dist(y, &r),
            sampled_hits(&pts40, &r, 0.2), kante_link::doors::through_building(x, y, 0.0, std::iter::once(r.as_slice())));
        for (k, z) in (0..=20).map(|k| (k, planar::lerp(x, y, k as f32 / 20.0))) {
            print!(
                " {:.1}:{}{:.2}",
                k as f32 / 20.0 * len,
                if planar::in_rings(z, &r) { "in" } else { "out" },
                planar::rings_dist(z, &r)
            );
        }
        println!("\n    ring {:?}\n    p {x:?} q {y:?}", r[0]);
    }
    Ok(())
}
fn through(data: &Path) -> Result<()> {
    let (ix, router): (DoorIndex, _) =
        (load_built(data, "doors.bin", DOORS_SCHEMA)?, load_router(&data.join("built/walkgraph.bin"))?);
    let (mut covered, snap0) = (CellGrid::new(2.0), snap_opts(0.05, None));
    for (e, _) in router.graph().edges.iter().enumerate().filter(|(_, ed)| ed.flags & EF_COVERED != 0) {
        for q in router.graph().edge_geom(e as u32) {
            covered.insert(q.xy().0 as f64, q.xy().1 as f64, *q);
        }
    }
    let covered_at = |p: LatLon| {
        let mut hit = false;
        covered.around(p.xy().0 as f64, p.xy().1 as f64, 0.2, |q| hit |= q.dist_m(&p) <= 0.05);
        hit || router.snap(p, &snap0).is_some_and(|s| router.graph().edges[s.edge as usize].flags & EF_COVERED != 0)
    };
    jsonl(|v| {
        let geom = parse_geom(&v)?;
        let arcade: Vec<_> = v["ends"]
            .as_array()
            .into_iter()
            .flatten()
            .filter_map(|x| Some((x[0].as_u64()? as usize, x[1].as_bool()?)))
            .filter(|&(i, first)| i + 1 < geom.len() && covered_at(geom[i + usize::from(!first)]))
            .collect();
        let segs: Vec<usize> = (0..geom.len().saturating_sub(1))
            .filter(|&i| match arcade.iter().find(|a| a.0 == i) {
                Some(&(_, true)) => through_sampled(&ix, geom[i + 1], geom[i], 5.0),
                Some(&(_, false)) => through_sampled(&ix, geom[i], geom[i + 1], 5.0),
                None => through_sampled(&ix, geom[i], geom[i + 1], 0.0),
            })
            .collect();
        Ok(json!({ "key": v["key"], "through": segs }))
    })
}
fn metrics(data: &Path) -> Result<()> {
    let (router, snap0) = (load_router_attrs(data, true)?, snap_opts(0.05, None));
    let g = router.graph().clone();
    jsonl(|v| {
        let (geom, mut m, mut seq, mut ways) =
            (parse_geom(&v)?, [0f32; 7], Vec::<(u32, usize)>::new(), Vec::<(i64, f32)>::new());
        for i in 0..geom.len().saturating_sub(1) {
            let d = geom[i].dist_m(&geom[i + 1]);
            m[0] += d;
            if d < 0.01 {
                continue;
            }
            if let Some(s) = router.snap(geom[i].lerp(&geom[i + 1], 0.5), &snap0) {
                let (e, ed, ea) = (s.edge, &g.edges[s.edge as usize], g.attrs.edge(s.edge));
                if matches!(ed.kind, EdgeKind::Road | EdgeKind::RoadBusy) {
                    m[4] += d;
                    if ea & EA_SIDEWALK_SEPARATE != 0 && ed.flags & EF_HAS_SIDEWALK == 0 {
                        m[2] += d;
                    } else if ea & EA_ROAD >= RC_TERTIARY {
                        m[3] += d;
                    }
                }
                (m[5], m[6]) = (
                    m[5] + if ea & EA_CAR_ONLY != 0 { d } else { 0.0 },
                    m[6] + if ea & EA_FAVOURED != 0 { d } else { 0.0 },
                );
                if seq.last().is_none_or(|l| l.0 != e) {
                    seq.push((e, i));
                }
                let w = g.osm_way(e);
                if let Some(x) = ways.iter_mut().find(|x| x.0 == w) {
                    x.1 += d;
                } else {
                    ways.push((w, d));
                }
            } else {
                m[1] += d;
            }
        }
        let (mut cr, mut blk, mut trn, mut cr_s, mut trn_s, mut cr_at) = (0u32, 0u32, 0u32, 0f32, 0f32, Vec::new());
        for w in seq.windows(2) {
            let ((e1, e2), at) = ((w[0].0, w[1].0), geom[w[1].1]);
            let (ed1, ed2) = (&g.edges[e1 as usize], &g.edges[e2 as usize]);
            let Some(node) = [ed1.a, ed1.b]
                .into_iter()
                .filter(|&n| n == ed2.a || n == ed2.b)
                .min_by(|&x, &y| g.nodes[x as usize].dist_m(&at).total_cmp(&g.nodes[y as usize].dist_m(&at)))
            else {
                continue;
            };
            let (t, c, b) = router.transition(node, e1, e2);
            (trn, trn_s) = (trn + (t > 0.0) as u32, trn_s + t.max(0.0));
            if c > 0.0 || b {
                (cr, cr_s, blk) = (cr + 1, cr_s + c, blk + b as u32);
                cr_at.push(json!([r6(g.nodes[node as usize].lon_deg()), r6(g.nodes[node as usize].lat_deg()), c, b]));
            }
        }
        Ok(json!({
            "key": v["key"], "len_m": r1(m[0]), "off_m": r1(m[1]), "sep_m": r1(m[2]), "busy_m": r1(m[3]), "road_m": r1(m[4]), "car_m": r1(m[5]),
            "favoured_m": r1(m[6]), "crossings": cr, "cross_s": r1(cr_s), "blocked": blk, "turns": trn, "turn_s": r1(trn_s), "cross_at": cr_at,
            "ways": ways.iter().map(|&(w, d)| json!([w, r1(d)])).collect::<Vec<_>>()
        }))
    })
}
fn geo(data: &Path) -> Result<()> {
    let (router, ix, mut out): (_, DoorIndex, _) =
        (load_router_attrs(data, false)?, load_built(data, "doors.bin", DOORS_SCHEMA)?, std::io::stdout().lock());
    let g = router.graph().clone();
    for line in std::io::stdin().lock().lines() {
        let line = line?;
        let f: Vec<&str> = line.split_whitespace().collect();
        if f.len() != 5 {
            continue;
        }
        let b = |i: usize| f[i].parse().unwrap_or(0.0);
        let bbox = BBox::from_deg(b(1), b(2), b(3), b(4));
        let edges: Vec<_> = router
            .edges_in(&bbox)
            .into_iter()
            .map(|e| {
                let (ed, a) = (&g.edges[e as usize], g.attrs.edge(e));
                json!([
                    format!("{:?}", ed.kind),
                    a & EA_ROAD,
                    (a & EA_SIDEWALK_SEPARATE != 0) as u8,
                    (ed.flags & EF_HAS_SIDEWALK != 0) as u8,
                    g.edge_name(e),
                    g.edge_geom(e).iter().map(ll_json).collect::<Vec<_>>()
                ])
            })
            .collect();
        let crossings: Vec<_> = g
            .nodes
            .iter()
            .enumerate()
            .filter(|&(n, p)| bbox.contains(p) && g.node_flags[n] & (NF_CROSSING | NF_CROSSING_SIGNALS) != 0)
            .map(|(n, p)| json!([r6(p.lon_deg()), r6(p.lat_deg()), (g.node_flags[n] & NF_CROSSING_SIGNALS != 0) as u8]))
            .collect();
        let (mut doors, mut outlines) = (Vec::new(), Vec::new());
        for bl in ix.buildings_near(bbox.min, bbox.max) {
            outlines.extend(ix.doors.rings_of(bl).first().map(|r| r.iter().map(ll_json).collect::<Vec<_>>()));
            doors.extend(ix.doors.doors_of(bl).map(|di| {
                json!([
                    r6(ix.doors.doors[di as usize].pos.lon_deg()),
                    r6(ix.doors.doors[di as usize].pos.lat_deg()),
                    ix.doors.door_kind(di).as_str(),
                    ix.doors.door_faces(di)
                ])
            }));
        }
        writeln!(
            out,
            "{}",
            json!({ "key": f[0], "edges": edges, "crossings": crossings, "doors": doors, "buildings": outlines })
        )?;
    }
    Ok(())
}
type LiftGroup = (Vec<String>, Vec<String>, String);
fn lifts(a: &Path, b: &Path) -> Result<()> {
    let (ga, gb): (WalkGraph, WalkGraph) = (io::load(a, WALKGRAPH_SCHEMA)?, io::load(b, WALKGRAPH_SCHEMA)?);
    let lift_keys = |g: &WalkGraph| {
        let mut v: Vec<_> = (0..g.edges.len())
            .filter(|&e| g.edges[e].kind == EdgeKind::Lift)
            .map(|e| {
                let (ed, p, _) = edge_pts(g, e as u32);
                (
                    (
                        g.osm_way(e as u32),
                        ed.level_a.min(ed.level_b),
                        ed.level_a.max(ed.level_b),
                        (p.lat / 10, p.lon / 10),
                    ),
                    e,
                )
            })
            .collect();
        v.sort_unstable();
        v
    };
    let ((la, lb), (ia, ib)) = ((lift_keys(&ga), lift_keys(&gb)), (node_grid(&ga), node_grid(&gb)));
    let (mut groups, lv) = (BTreeMap::<(i64, (i32, i32)), LiftGroup>::new(), |l: i8| {
        if l == LEVEL_NONE {
            "?".into()
        } else {
            format!("{}", l as f32 / 2.0)
        }
    });
    for (removed, (x, gx), (y, gy, iy)) in [(true, (&la, &ga), (&lb, &gb, &ib)), (false, (&lb, &gb), (&la, &ga, &ia))] {
        for (k, e) in x.iter().filter(|(k, _)| y.binary_search_by(|(ky, _)| ky.cmp(k)).is_err()) {
            let ((ed, p, _), has) = (edge_pts(gx, *e as u32), |n: u32, w: &[i64]| {
                !w.is_empty() && w.iter().any(|v| ways_at(gy, n).contains(v))
            });
            let (wa, wb) = (ways_at(gx, ed.a), ways_at(gx, ed.b));
            let (want, nodes) = (dedup(wa.iter().chain(&wb).copied().collect()), near_nodes(iy, gy, p, 5.0));
            let what = if nodes.iter().any(|&n| has(n, &wa) && has(n, &wb)) {
                "joined at one node"
            } else if nodes.iter().any(|&n| has(n, &wa) && has_lift(gy, n, |o| has(o, &wb))) {
                "joined by a lift"
            } else {
                "not joined there"
            };
            let (gr, s) = (
                groups.entry((k.0, (k.3 .0 / 100, k.3 .1 / 100))).or_default(),
                format!("{}–{} ({what}; ways {want:?})", lv(k.1), lv(k.2)),
            );
            if removed {
                gr.0.push(s);
            } else {
                gr.1.push(s);
            }
            gr.2 = format!("{:.5},{:.5}", p.lat_deg(), p.lon_deg());
        }
    }
    let mut out = std::io::stdout().lock();
    writeln!(out, "lift edges: {} in A, {} in B; {} lifts differ", la.len(), lb.len(), groups.len())?;
    for ((id, _), (rem, add, at)) in &groups {
        writeln!(out, "{} at {at}", if *id == 0 { "node lift".into() } else { format!("way {id}") })?;
        for (tag, list) in [("-", rem), ("+", add)] {
            for x in list {
                writeln!(out, "   {tag} {x}")?;
            }
        }
    }
    Ok(())
}
fn doors(data: &Path, n: usize, seed: u64) -> Result<()> {
    let (ix, router): (DoorIndex, _) =
        (load_built(data, "doors.bin", DOORS_SCHEMA)?, load_router(&data.join("built/walkgraph.bin"))?);
    let (mut out, mut rng) = (std::io::stdout().lock(), Rng::new(seed));
    let d = &ix.doors;
    let all: Vec<u32> = (0..d.doors.len() as u32)
        .filter(|&i| !d.attach_of(i).is_empty() && d.attach_of(i).iter().all(|a| a.through()))
        .collect();
    eprintln!("{} of {} doors joined only through a building", all.len(), d.doors.len());
    let (mut own, mut other, mut sub, m) = (0, 0, 0, 5000.min(all.len()));
    for k in 0..m {
        let i = all[rng.below(all.len())];
        let (door, a) = (&d.doors[i as usize], d.attach_of(i)[0]);
        let rings = ix.rings_of(d.buildings.partition_point(|b| b.door_off <= i).saturating_sub(1) as u32);
        let own_hit = kante_link::doors::through_building(
            door.pos.xy(),
            router.snap_at(a.edge, a.frac()).pos.xy(),
            0.0,
            std::iter::once(rings.as_slice()),
        );
        let is_sub = d.addr_of(i).split(' ').next_back().is_some_and(|n| n.contains('.'));
        (own, other, sub) = (own + own_hit as usize, other + !own_hit as usize, sub + is_sub as usize);
        if k < n {
            writeln!(
                out,
                "{} {} {:?} line {:.1} m, through {}",
                ll6(door.pos),
                d.addr_of(i),
                d.door_kind(i),
                a.dist_m(),
                if own_hit { "its own building" } else { "another" }
            )?;
        }
    }
    Ok(writeln!(
        out,
        "of {m}: through its own building {own}, only through another {other}; sub-addresses (\"5.1\") {sub}"
    )?)
}
fn profile_of(o: &Value) -> WalkProfile {
    let stairs = match o["stairs"].as_str() {
        Some("never") => StairsPref::Never,
        Some("avoid") => StairsPref::Avoid,
        _ => StairsPref::Ok,
    };
    let wc = o["wheelchair"].as_bool().unwrap_or(false);
    WalkProfile {
        speed_mps: 1.3,
        stairs,
        escalators: o["escalators"].as_bool().unwrap_or(true) && !wc,
        lifts: true,
        wheelchair: wc,
        hills: HillsPref::Normal,
        backwards: false,
        at: None,
    }
}
struct ExplainCtx {
    ra: WalkRouter,
    rb: WalkRouter,
    at: FxHashMap<(i32, i32), Vec<u32>>,
}
impl ExplainCtx {
    fn same(x: &WalkEdge, y: &WalkEdge) -> bool {
        let eq_lv =
            (x.level_a, x.level_b) == (y.level_a, y.level_b) || (x.level_a, x.level_b) == (y.level_b, y.level_a);
        x.kind == y.kind && x.flags == y.flags && x.steps == y.steps && eq_lv
    }
    fn b_nodes_at(&self, pos: LatLon, way: i64, kind: Option<EdgeKind>, exact: bool) -> Vec<u32> {
        let gb = self.rb.graph();
        self.at
            .get(&(pos.lat, pos.lon))
            .into_iter()
            .flatten()
            .copied()
            .filter(|&f| gb.osm_way(f) == way && kind.is_none_or(|k| gb.edges[f as usize].kind == k))
            .flat_map(|f| [gb.edges[f as usize].a, gb.edges[f as usize].b])
            .filter(|&m| !exact || gb.nodes[m as usize] == pos)
            .collect()
    }
    fn b_has(&self, e: u32) -> Option<&'static str> {
        let ((ga, gb), (ea, pa, pb)) = ((self.ra.graph(), self.rb.graph()), edge_pts(self.ra.graph(), e));
        let (way, pts) = (ga.osm_way(e), ga.edge_geom(e));
        let cand = dedup(
            pts.iter()
                .flat_map(|p| self.at.get(&(p.lat, p.lon)).into_iter().flatten().copied())
                .filter(|&f| gb.osm_way(f) == way && gb.edges[f as usize].kind == ea.kind)
                .collect(),
        );
        let what = match ea.kind {
            EdgeKind::Lift => "a lift edge",
            _ if way == 0 => "a connector the import made (way 0)",
            _ if ea.flags & EF_AREA != 0 => "a straight line across an area",
            _ => "an edge of a way",
        };
        if cand.is_empty() {
            return Some(what);
        }
        let tagged: Vec<u32> = cand.into_iter().filter(|&f| Self::same(ea, &gb.edges[f as usize])).collect();
        if tagged.is_empty() {
            return Some(if ea.kind == EdgeKind::Lift {
                "a lift edge, other floors"
            } else {
                "an edge whose tags or floors changed"
            });
        }
        let cov = pts.iter().all(|p| tagged.iter().any(|&f| gb.edge_geom(f).contains(p)));
        if cov
            && (tagged.iter().any(|&f| pts.iter().all(|p| gb.edge_geom(f).contains(p)))
                || (tagged.iter().map(|&f| gb.edge_len_m(f)).sum::<f32>() - ga.edge_len_m(e)).abs()
                    < 0.5 + 0.01 * ga.edge_len_m(e))
        {
            return None;
        }
        let starts = self.b_nodes_at(pa, way, None, true);
        let (mut seen, mut todo) = (starts.clone(), starts);
        while let Some(m) = todo.pop().filter(|_| seen.len() <= 200) {
            if gb.nodes[m as usize] == pb {
                return None;
            }
            for o in gb
                .incident(m)
                .iter()
                .filter(|&&f| gb.osm_way(f) == way && Self::same(ea, &gb.edges[f as usize]))
                .map(|&f| gb.edges[f as usize].other(m))
            {
                if !seen.contains(&o) {
                    seen.push(o);
                    todo.push(o);
                }
            }
        }
        Some(what)
    }
    fn verbose(
        &self,
        edges: &[(u32, f32, f32)],
        sn: Snap,
        snap_b: Option<Snap>,
        b_target: Snap,
        prof: &WalkProfile,
        a_cost: WalkCost,
    ) {
        let (ga, gb) = (self.ra.graph(), self.rb.graph());
        for &(e, f0, f1) in edges {
            let (ed, pa, pb) = edge_pts(ga, e);
            eprintln!(
                "A edge {e} {:?} way {} flags {:#x} levels {}/{} {:.1} m [{f0:.2}..{f1:.2}] {} -> {}: in B {:?}",
                ed.kind,
                ga.osm_way(e),
                ed.flags,
                ed.level_a,
                ed.level_b,
                ga.edge_len_m(e),
                ll6(pa),
                ll6(pb),
                self.b_has(e)
            );
        }
        eprintln!("A snap {sn:?}\nB snap {snap_b:?}");
        let Some((sb, pb)) = snap_b.and_then(|sb| self.rb.route(&sb, &b_target, prof).map(|pb| (sb, pb))) else {
            return;
        };
        eprintln!(
            "A {:.0} s, B {:.0} s on its own graph",
            walk_secs(a_cost.var_m, a_cost.fix_s, 1.3),
            walk_secs(pb.cost.var_m, pb.cost.fix_s, 1.3)
        );
        let mids: Vec<Snap> = edges.iter().map(|&(e, _, _)| self.ra.snap_at(e, 0.5)).collect();
        let tbs: Vec<Option<Snap>> = mids.iter().map(|m| self.rb.snap(m.pos, &snap_opts(0.2, Some(*prof)))).collect();
        let (ca, mut last) = (self.ra.one_to_many(&sn, &mids, prof, 3600.0), 0f32);
        let cb = self.rb.one_to_many(&sb, &tbs.iter().map(|t| t.unwrap_or(mids[0])).collect::<Vec<_>>(), prof, 3600.0);
        for (k, &(e, _, _)) in edges.iter().enumerate() {
            let (x, y) = (ca[k].map(|c| c.secs(1.3)), cb[k].map(|c| c.secs(1.3)));
            let d = y.unwrap_or(9e9) - x.unwrap_or(0.0);
            if (d - last).abs() > 3.0 {
                let (ed, pa, pb) = edge_pts(ga, e);
                eprintln!(
                    "  edge {k} way {} {:?} {} -> {}: A {x:?} B {y:?} (B snap {:?})",
                    ga.osm_way(e),
                    ed.kind,
                    ll6(pa),
                    ll6(pb),
                    tbs[k].map(|t| (t.edge, gb.osm_way(t.edge)))
                );
                last = d;
            }
        }
    }
    fn graph_cause(&self, edges: &[(u32, f32, f32)]) -> Option<String> {
        let (ga, gb) = (self.ra.graph(), self.rb.graph());
        if let Some((e, what)) = edges.iter().find_map(|&(e, _, _)| self.b_has(e).map(|w| (e, w))) {
            return Some(format!(
                "graph: {what} (way {}, {:?}, at {})",
                ga.osm_way(e),
                ga.edges[e as usize].kind,
                ll6(edge_pts(ga, e).1)
            ));
        }
        for w in edges.windows(2) {
            let (((e1, p1a, p1b), (e2, p2a, p2b)), (w1, w2)) =
                ((edge_pts(ga, w[0].0), edge_pts(ga, w[1].0)), (ga.osm_way(w[0].0), ga.osm_way(w[1].0)));
            let Some(n) = [e1.a, e1.b].into_iter().find(|n| *n == e2.a || *n == e2.b) else {
                let b_end = |way, ps: [LatLon; 2]| {
                    ps.into_iter().flat_map(|p| self.b_nodes_at(p, way, None, false)).collect::<Vec<_>>()
                };
                let (b1, b2) = (b_end(w1, [p1a, p1b]), b_end(w2, [p2a, p2b]));
                if !b1.iter().any(|&x| has_lift(gb, x, |o| b2.contains(&o))) {
                    return Some(format!(
                        "graph: a lift A rides is not in B as it is (from way {w1} to way {w2}, at {})",
                        ll6(p1b)
                    ));
                }
                continue;
            };
            let pos = ga.nodes[n as usize];
            let (n1, n2) =
                (self.b_nodes_at(pos, w1, Some(e1.kind), true), self.b_nodes_at(pos, w2, Some(e2.kind), true));
            if !n1.is_empty() && !n2.is_empty() && !n1.iter().any(|m| n2.contains(m)) {
                return Some(format!(
                    "graph: two edges joined at a node in A are not in B (ways {w1} and {w2}, at {})",
                    ll6(pos)
                ));
            }
            if let Some(&m) =
                n1.iter().find(|m| n2.contains(m)).filter(|&&m| gb.node_flags[m as usize] != ga.node_flags[n as usize])
            {
                return Some(format!(
                    "graph: a node's tags changed ({:#x} → {:#x}, at {})",
                    ga.node_flags[n as usize],
                    gb.node_flags[m as usize],
                    ll6(pos)
                ));
            }
        }
        None
    }
}
fn explain(a_dir: &Path, b_dir: &Path) -> Result<()> {
    let (tt, ra, rb): (Timetable, _, _) = (
        load_built(b_dir, "timetable.bin", TIMETABLE_SCHEMA)?,
        load_router(&a_dir.join("built/walkgraph.bin"))?,
        load_router(&b_dir.join("built/walkgraph.bin"))?,
    );
    let ((la, lb), mut at) =
        ((load_links_and_fp(a_dir)?.0, load_links_and_fp(b_dir)?.0), FxHashMap::<(i32, i32), Vec<u32>>::default());
    for e in 0..rb.graph().edges.len() as u32 {
        for p in rb.graph().edge_geom(e) {
            at.entry((p.lat, p.lon)).or_default().push(e);
        }
    }
    let ctx = ExplainCtx { ra, rb, at };
    let (ga, gb) = (ctx.ra.graph(), ctx.rb.graph());
    let (by_id, st_by_id): (FxHashMap<&str, usize>, FxHashMap<&str, usize>) = (
        tt.stops.iter().enumerate().map(|(i, s)| (s.gtfs_id.as_str(), i)).collect(),
        tt.stations.iter().enumerate().map(|(i, s)| (s.gtfs_id.as_str(), i)).collect(),
    );
    let moved = |sa: Snap, sb: Snap| sa.pos.dist_m(&sb.pos) > 0.5 || ga.osm_way(sa.edge) != gb.osm_way(sb.edge);
    jsonl(|v| {
        let (prof, stop, pt) =
            (profile_of(&v["options"]), *by_id.get(v["stop"].as_str().unwrap_or("")).context("stop")?, &v["point"]);
        let (a_link, b_link) = (&la[stop], &lb[stop]);
        let relinked =
            a_link.matched == LinkMatch::None || b_link.matched == LinkMatch::None || moved(a_link.snap, b_link.snap);
        let start = |r: &WalkRouter| -> Result<Option<Snap>> {
            Ok(if let Some(id) = pt["id"].as_str() {
                let st = &tt.stations[*st_by_id.get(id.trim_start_matches("st:")).context("station")?];
                let o = SnapOptions {
                    max_dist_m: 120.0,
                    level: Some(0),
                    profile: Some(prof),
                    exclude_kinds: NO_STEP_KINDS | (1 << EdgeKind::Platform as u8),
                };
                r.snap(st.pos, &o).or_else(|| kante_link::ends::snap_main(r, st.pos, &prof))
            } else {
                kante_link::ends::snap_main(
                    r,
                    LatLon::from_deg(pt["lat"].as_f64().unwrap_or(0.0), pt["lon"].as_f64().unwrap_or(0.0)),
                    &prof,
                )
            })
        };
        let (from_stop, snap, snap_b) = match v["from_stop"].as_str().and_then(|id| by_id.get(id).copied()) {
            Some(f) => (
                true,
                (la[f].matched != LinkMatch::None).then_some(la[f].snap),
                (lb[f].matched != LinkMatch::None).then_some(lb[f].snap),
            ),
            None => (false, start(&ctx.ra)?, start(&ctx.rb)?),
        };
        let mut cause = match (from_stop, snap, snap_b) {
            (true, Some(x), Some(y)) if !moved(x, y) => String::new(),
            (true, _, _) => "relinked (the first boarding point)".into(),
            (false, Some(sa), Some(sb)) if moved(sa, sb) => {
                let pa = edge_pts(ga, sa.edge).1;
                let crumb = ctx
                    .at
                    .get(&(pa.lat, pa.lon))
                    .into_iter()
                    .flatten()
                    .any(|&f| gb.osm_way(f) == ga.osm_way(sa.edge) && !ctx.rb.usable(f, &prof));
                format!(
                    "snap: B starts elsewhere ({}{:?}, way {}, {:.1} m) than A ({:?}, way {}, {:.1} m)",
                    if crumb { "A's way is cut off by stairs in B, so on " } else { "" },
                    gb.edges[sb.edge as usize].kind,
                    gb.osm_way(sb.edge),
                    sb.dist_m,
                    ga.edges[sa.edge as usize].kind,
                    ga.osm_way(sa.edge),
                    sa.dist_m
                )
            }
            _ => String::new(),
        };
        let mut reproduced = false;
        if let Some((sn, path)) = snap.and_then(|sn| ctx.ra.route(&sn, &a_link.snap, &prof).map(|p| (sn, p))) {
            let secs = walk_secs(path.cost.var_m + sn.dist_m + a_link.snap.dist_m, path.cost.fix_s, prof.speed_mps)
                .ceil() as i64
                + 30;
            reproduced = v["a_secs"].as_i64().is_some_and(|a| (a - secs).abs() <= 1);
            let edges = ctx.ra.route_edges(&sn, &a_link.snap, &prof).unwrap_or_default();
            if std::env::var_os("COMPARE_VERBOSE").is_some() {
                ctx.verbose(&edges, sn, snap_b, b_link.snap, &prof, path.cost);
            }
            if cause.is_empty() {
                if let Some(c) = ctx.graph_cause(&edges) {
                    cause = c;
                }
            }
        }
        cause = match (relinked, cause.is_empty()) {
            (true, true) => "relinked".into(),
            (true, false) => format!("relinked; {cause}"),
            (false, true) => "unexplained".into(),
            _ => cause,
        };
        let sj = |s: &Snap| json!([s.edge, s.frac, s.dist_m]);
        Ok(json!({ "key": v["key"], "cause": cause, "reproduced": reproduced,
            "b_start": snap_b.map(|s| sj(&s)), "b_target": sj(&b_link.snap), "options": v["options"], "limit": v["limit"] }))
    })
}
fn footpaths(a_dir: &Path, b_dir: &Path) -> Result<()> {
    let (tt, (_, fa0, fa1), (_, fb0, fb1)): (Timetable, _, _) =
        (load_built(b_dir, "timetable.bin", TIMETABLE_SCHEMA)?, load_links_and_fp(a_dir)?, load_links_and_fp(b_dir)?);
    let by_id: FxHashMap<&str, u32> =
        tt.stops.iter().enumerate().map(|(i, s)| (s.gtfs_id.as_str(), i as u32)).collect();
    let secs = |f: &Footpaths, a: u32, b: u32| f.get(a, b).map(|(v, fx)| walk_secs(v as f32, fx as f32, 1.3));
    jsonl(|v| {
        let (xa, xb) = if v["set"].as_str() == Some("step_free") { (&fa1, &fb1) } else { (&fa0, &fb0) };
        let ab = by_id.get(v["from"].as_str().unwrap_or("")).zip(by_id.get(v["to"].as_str().unwrap_or("")));
        Ok(
            json!({ "key": v["key"], "a": ab.and_then(|(&a, &b)| secs(xa, a, b)), "b": ab.and_then(|(&a, &b)| secs(xb, a, b)) }),
        )
    })
}
fn link(data: &Path, id: &str) -> Result<()> {
    let (tt, (links, _, _), g): (Timetable, _, WalkGraph) = (
        load_built(data, "timetable.bin", TIMETABLE_SCHEMA)?,
        load_links_and_fp(data)?,
        load_built(data, "walkgraph.bin", WALKGRAPH_SCHEMA)?,
    );
    for (i, s) in tt.stops.iter().enumerate().filter(|(_, s)| s.gtfs_id == id) {
        let (l, e) = (&links[i], &g.edges[links[i].snap.edge as usize]);
        println!(
            "{i} {} {:?}: edge {} {:?} way {} levels {}/{} flags {:#x} at {:.7},{:.7} ({:.1} m off), level {}",
            s.label,
            l.matched,
            l.snap.edge,
            e.kind,
            g.osm_way(l.snap.edge),
            e.level_a,
            e.level_b,
            e.flags,
            l.snap.pos.lat_deg(),
            l.snap.pos.lon_deg(),
            l.snap.dist_m,
            l.level
        );
    }
    Ok(())
}
fn lift_pairs(a: &Path, b: &Path) -> Result<()> {
    let ((ga, gb), mut c, mut out): ((WalkGraph, WalkGraph), _, _) =
        ((io::load(a, WALKGRAPH_SCHEMA)?, io::load(b, WALKGRAPH_SCHEMA)?), [0usize; 3], std::io::stdout().lock());
    let grid = node_grid(&gb);
    for (e, ed) in ga.edges.iter().enumerate().filter(|(_, ed)| ed.kind == EdgeKind::Lift) {
        c[0] += 1;
        let (at, wa, wb) = (ga.nodes[ed.a as usize], ways_at(&ga, ed.a), ways_at(&ga, ed.b));
        let near =
            dedup([ed.a, ed.b].into_iter().flat_map(|n| near_nodes(&grid, &gb, ga.nodes[n as usize], 5.0)).collect());
        let (ways_b, idx, mut comp): (Vec<Vec<i64>>, FxHashMap<u32, usize>, _) = (
            near.iter().map(|&n| ways_at(&gb, n)).collect(),
            near.iter().enumerate().map(|(i, &n)| (n, i)).collect(),
            kante_core::Dsu::new(near.len()),
        );
        for (i, &n) in near.iter().enumerate() {
            for &f in gb
                .incident(n)
                .iter()
                .filter(|&&f| !matches!(gb.edges[f as usize].kind, EdgeKind::Steps | EdgeKind::Escalator))
            {
                if let Some(&j) = idx.get(&gb.edges[f as usize].other(n)) {
                    comp.union(i as u32, j as u32);
                }
            }
        }
        let has_w =
            |w: i64| ways_b.iter().enumerate().filter(|(_, v)| v.contains(&w)).map(|(i, _)| i).collect::<Vec<_>>();
        for (&x, &y) in wa.iter().flat_map(|x| wb.iter().filter(move |&&y| y != *x).map(move |y| (x, y))) {
            c[1] += 1;
            let (cx, cy) = (has_w(x), has_w(y));
            if !cx.iter().any(|&i| cy.iter().any(|&j| comp.find(i as u32) == comp.find(j as u32))) {
                c[2] += 1;
                let (m1, m2) = (
                    if cx.is_empty() { " (the first not within 5 m in B)" } else { "" },
                    if cy.is_empty() { " (the second not within 5 m in B)" } else { "" },
                );
                writeln!(
                    out,
                    "not joined: lift edge {e} (way {}, levels {}/{}) at {}: way {x} ↔ way {y}{m1}{m2}",
                    ga.osm_way(e as u32),
                    ed.level_a,
                    ed.level_b,
                    ll6(at)
                )?;
            }
        }
    }
    Ok(writeln!(out, "{} lift edges in A, {} pairs of ways they join; {} not joined in B", c[0], c[1], c[2])?)
}
fn edges(graph: &Path, lat: f64, lon: f64, r: f32) -> Result<()> {
    let (g, p, mut out): (WalkGraph, _, _) =
        (io::load(graph, WALKGRAPH_SCHEMA)?, LatLon::from_deg(lat, lon), std::io::stdout().lock());
    for e in (0..g.edges.len() as u32).filter(|&e| g.edge_geom(e).iter().any(|q| q.dist_m(&p) <= r)) {
        let (ed, a, b) = edge_pts(&g, e);
        writeln!(
            out,
            "{e} {:?} way {} levels {}/{} flags {:#x} {:.1} m  {} -> {} (nodes {} {}, node flags {:#x} {:#x})",
            ed.kind,
            g.osm_way(e),
            ed.level_a,
            ed.level_b,
            ed.flags,
            g.edge_len_m(e),
            ll6(a),
            ll6(b),
            ed.a,
            ed.b,
            g.node_flags[ed.a as usize],
            g.node_flags[ed.b as usize]
        )?;
    }
    Ok(())
}

fn main() -> Result<()> {
    let a: Vec<String> = std::env::args().skip(1).collect();
    let arg = |i: usize| a.get(i).map_or("", String::as_str);
    let f4 = |i: usize| -> Result<[f64; 4]> {
        Ok([arg(i).parse()?, arg(i + 1).parse()?, arg(i + 2).parse()?, arg(i + 3).parse()?])
    };
    match arg(0) {
        "sample" => sample(arg(1).as_ref(), arg(2).parse().unwrap_or(20000), arg(3).parse().unwrap_or(1)),
        "through" => through(arg(1).as_ref()), "metrics" => metrics(arg(1).as_ref()), "geo" => geo(arg(1).as_ref()),
        "lifts" => lifts(arg(1).as_ref(), arg(2).as_ref()), "lift-pairs" => lift_pairs(arg(1).as_ref(), arg(2).as_ref()),
        "edges" => edges(arg(1).as_ref(), arg(2).parse()?, arg(3).parse()?, arg(4).parse().unwrap_or(30.0)),
        "link" => link(arg(1).as_ref(), arg(2)), "hop" => hop(arg(1).as_ref(), arg(2).as_ref(), f4(3)?), "segment" => segment(arg(1).as_ref(), f4(2)?),
        "explain" => explain(arg(1).as_ref(), arg(2).as_ref()), "footpaths" => footpaths(arg(1).as_ref(), arg(2).as_ref()),
        "doors" => doors(arg(1).as_ref(), arg(2).parse().unwrap_or(30), arg(3).parse().unwrap_or(1)),
        _ => bail!("usage: compare sample <data> <points> <seed> | through <data> < walks.jsonl | lifts <graph a> <graph b> | doors <data> <n> <seed>"),
    }
}
