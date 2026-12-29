//! Dev tool: quality checks on the linker's output against real data.
//! Set `KANTE_LINKS=<links.bin>` to inspect an existing file instead of relinking.
use kante_core::{geo::CellGrid, *};
use kante_walk::{SnapOptions, WalkRouter};
use rustc_hash::FxHashMap;
use std::{collections::BTreeMap, sync::Arc};
struct Ctx {
    tt: Timetable,
    router: WalkRouter,
    extract: OsmExtract,
    data: LinkData,
}
impl Ctx {
    fn st(&self, s: &Stop) -> &Station {
        &self.tt.stations[s.station as usize]
    }
    fn linked(&self, i: usize) -> bool {
        self.data.links[i].matched != LinkMatch::None
    }
}
const SIDES: [&str; 8] = ["N", "NE", "E", "SE", "S", "SW", "W", "NW"];
fn main_mode(m: u16) -> &'static str {
    Mode::ALL.iter().find(|x| m & x.bit() != 0).map_or("none", |x| x.as_str())
}
fn lv(l: Level2) -> String {
    if l == LEVEL_NONE {
        "–".into()
    } else {
        format!("{}", l as f32 / 2.0)
    }
}
fn secs(v: u16, f: u16) -> f32 {
    walk_secs(v as f32, f as f32, DEFAULT_SPEED_MPS)
}
fn unlinked(c: &Ctx) {
    let (mut classes, mut by_mode) = (BTreeMap::<&str, (usize, Vec<String>)>::new(), BTreeMap::<&str, usize>::new());
    let opts = SnapOptions { max_dist_m: 2000.0, level: None, profile: None, exclude_kinds: 0 };
    for (_, s) in c.tt.stops.iter().enumerate().filter(|&(i, _)| !c.linked(i)) {
        let st = c.st(s);
        let class = if s.pos.is_none() {
            "no coordinate"
        } else if (470_400_001..472_800_000).contains(&s.pos.lat) && (94_700_001..96_400_000).contains(&s.pos.lon) {
            "Liechtenstein (Swiss-numbered, but not in the Swiss OSM extract)"
        } else if st.didok / 100_000 != 85 {
            if c.data.walk_bbox.contains(&s.pos) {
                "foreign stop inside the graph's bounding box (no ways there)"
            } else {
                "foreign stop outside the graph"
            }
        } else {
            *by_mode.entry(main_mode(s.modes)).or_default() += 1;
            match c.router.snap(s.pos, &opts).map(|x| x.dist_m) {
                None => "Swiss: no way within 2 km",
                Some(d) if d > 500.0 => "Swiss: nearest way 500 m – 2 km",
                Some(d) if d > 200.0 => "Swiss: nearest way 200–500 m",
                Some(d) if d > 80.0 => "Swiss: nearest way 80–200 m",
                Some(_) => "Swiss: a way within 80 m but not linked",
            }
        };
        let e = classes.entry(class).or_default();
        e.0 += 1;
        if e.1.len() < 12 {
            e.1.push(format!(
                "{} [{}] {:.5},{:.5} {}",
                st.name,
                s.label,
                s.pos.lat_deg(),
                s.pos.lon_deg(),
                main_mode(s.modes)
            ));
        }
    }
    println!("{} unlinked stops", classes.values().map(|e| e.0).sum::<usize>());
    for (k, (cnt, ex)) in &classes {
        println!("{cnt:>6}  {k}");
        for e in ex {
            println!("          {e}");
        }
    }
    println!("unlinked Swiss stops by mode: {by_mode:?}");
}
fn stops_csv(c: &Ctx) {
    let (tt, w, mut deps) = (&c.tt, c.tt.service_words as usize, vec![0u64; c.tt.stops.len()]);
    for p in &tt.patterns {
        let n: u64 = (p.trips_off..p.trips_off + p.n_trips)
            .map(|t| {
                tt.service_bits[tt.trips[t as usize].service as usize * w..][..w]
                    .iter()
                    .map(|b| b.count_ones() as u64)
                    .sum::<u64>()
            })
            .sum();
        for k in (0..(p.n_stops as usize).saturating_sub(1))
            .filter(|&k| tt.pattern_flags[p.stops_off as usize + k] & FLAG_NO_PICKUP == 0)
        {
            deps[tt.pattern_stops[p.stops_off as usize + k] as usize] += n;
        }
    }
    println!("stop,station_id,station,didok,lat,lon,deps_per_day,linked,snap_m,changes");
    for (i, s) in tt.stops.iter().enumerate() {
        let (st, l, ch) =
            (c.st(s), &c.data.links[i], c.data.normal.from(i as StopIdx).filter(|&(t, _, _)| t as usize != i).count());
        println!(
            "{},{},\"{}\",{},{:.6},{:.6},{:.2},{},{:.1},{ch}",
            s.gtfs_id,
            st.gtfs_id,
            st.name.replace('"', "'"),
            st.didok,
            s.pos.lat_deg(),
            s.pos.lon_deg(),
            deps[i] as f64 / tt.n_days.max(1) as f64,
            c.linked(i) as u8,
            l.snap_dist_m
        );
    }
}
fn stop_line(c: &Ctx, s: StopIdx) -> String {
    let (g, stop, l) = (c.router.graph(), &c.tt.stops[s as usize], &c.data.links[s as usize]);
    let edge = if c.linked(s as usize) {
        let ed = &g.edges[l.snap_edge as usize];
        format!(
            "{:?}{} lvl {}/{} way {}",
            ed.kind,
            if ed.flags & EF_AREA != 0 { "+area" } else { "" },
            lv(ed.level_a),
            lv(ed.level_b),
            g.osm_way(l.snap_edge)
        )
    } else {
        "-".into()
    };
    let pl = (l.osm_id != 0)
        .then(|| c.extract.platforms.binary_search_by(|p| (p.osm_type, p.osm_id).cmp(&(l.osm_type, l.osm_id))).ok())
        .flatten()
        .map(|i| &c.extract.platforms[i])
        .map_or_else(
            || "no osm object".into(),
            |p| {
                format!(
                    "{:?} {}/{} refs {:?} lvl {} modes {:#04x} uic {}",
                    p.kind,
                    p.osm_type,
                    p.osm_id,
                    p.refs,
                    lv(p.level),
                    p.modes,
                    p.uic_ref
                )
            },
        );
    format!("{:>6}{:<5} {:<5} {:.6},{:.6} {:<13} {:<7} {:>5.1} m  level {:<4} on {:<44} | {pl} | side {} of '{}' ({:.0} m, kind {}) | fp {}/{}",
        stop.label, stop.sectors, main_mode(stop.modes), stop.pos.lat_deg(), stop.pos.lon_deg(), format!("{:?}", stop.precision), format!("{:?}", l.matched),
        l.snap_dist_m, lv(l.level), edge, SIDES.get(l.side_side as usize).unwrap_or(&"?"), c.data.side_street(l), l.side_dist_m, l.side_ref_kind,
        c.data.normal.from(s).count(), c.data.step_free.from(s).count())
}
fn hub(c: &Ctx, names: &[String]) {
    for (si, st) in names.iter().flat_map(|name| c.tt.stations.iter().enumerate().filter(move |(_, s)| &s.name == name))
    {
        println!(
            "\n== {} (station {si}, didok {}, {:.6},{:.6})",
            st.name,
            st.didok,
            st.pos.lat_deg(),
            st.pos.lon_deg()
        );
        let mut stops = st.stops.clone();
        stops.sort_by_key(|&s| (&c.tt.stops[s as usize].label, &c.tt.stops[s as usize].sectors));
        for s in stops {
            println!("  {}", stop_line(c, s));
        }
    }
}
fn standing(c: &Ctx) {
    let mut by_mode: BTreeMap<&str, BTreeMap<String, usize>> = BTreeMap::new();
    for (i, s) in c.tt.stops.iter().enumerate().filter(|&(i, _)| c.linked(i)) {
        let kind = format!("{:?}", c.router.graph().edges[c.data.links[i].snap_edge as usize].kind);
        *by_mode.entry(main_mode(s.modes)).or_default().entry(kind).or_default() += 1;
    }
    for (m, kinds) in &by_mode {
        println!("  {m:<10} {}", kinds.iter().map(|(k, n)| format!("{k} {n}")).collect::<Vec<_>>().join(", "));
    }
}
fn far(c: &Ctx, n: usize) {
    let mut v: Vec<u32> = (0..c.tt.stops.len() as u32)
        .filter(|&s| c.linked(s as usize) && c.data.links[s as usize].snap_dist_m > 25.0)
        .collect();
    v.sort_by(|a, b| c.data.links[*b as usize].snap_dist_m.total_cmp(&c.data.links[*a as usize].snap_dist_m));
    let mut hist: BTreeMap<String, usize> = BTreeMap::new();
    for &s in &v {
        let (stop, l) = (&c.tt.stops[s as usize], &c.data.links[s as usize]);
        let band = if l.snap_dist_m > 80.0 {
            ">80"
        } else if l.snap_dist_m > 50.0 {
            "50–80"
        } else {
            "25–50"
        };
        *hist
            .entry(format!(
                "{:<9} {:<8} {:<13} {band}",
                main_mode(stop.modes),
                format!("{:?}", l.matched),
                format!("{:?}", stop.precision)
            ))
            .or_default() += 1;
    }
    let step = (v.len() / n.max(1)).max(1);
    println!("{} stops snapped more than 25 m from their registry coordinate", v.len());
    for (k, cnt) in &hist {
        println!("  {cnt:>5}  {k}");
    }
    println!("every {step}th, farthest first:");
    for &s in v.iter().step_by(step) {
        let stop = &c.tt.stops[s as usize];
        println!(
            "  {:<34} {:.5},{:.5} {}",
            c.st(stop).name.chars().take(34).collect::<String>(),
            stop.pos.lat_deg(),
            stop.pos.lon_deg(),
            stop_line(c, s)
        );
    }
}
fn sides(c: &Ctx, show: usize) {
    let (x, mut grid) = (&c.extract, CellGrid::new(100.0));
    for (ci, cw) in x.carriageways.iter().enumerate().filter(|(_, cw)| cw.kind == CarriagewayKind::Road && cw.name != 0)
    {
        for (si, w) in
            x.carriageway_geom[cw.geom_off as usize..cw.geom_off as usize + cw.geom_len as usize].windows(2).enumerate()
        {
            let (a, b) = (w[0].xy(), w[1].xy());
            grid.insert_box(
                a.0.min(b.0) as f64,
                a.1.min(b.1) as f64,
                a.0.max(b.0) as f64,
                a.1.max(b.1) as f64,
                (ci as u32, si as u16),
            );
        }
    }
    let (mut by_kind, mut st, mut bad, mut sample) = ([[0usize; 3]; 3], [0usize; 5], Vec::new(), Vec::new());
    for (i, s) in c.tt.stops.iter().enumerate() {
        let ((l, street), has_side) =
            ((&c.data.links[i], c.data.side_street(&c.data.links[i])), c.data.links[i].side_side <= 7);
        if l.side_ref_kind <= 2 {
            let row = &mut by_kind[l.side_ref_kind as usize];
            row[if has_side { 0 } else { 2 }] += 1;
            row[1] += (has_side && !street.is_empty()) as usize;
        }
        if !has_side {
            continue;
        }
        if street.is_empty() {
            st[4] += 1;
            continue;
        }
        st[0] += 1;
        let (claimed, (px, py), mut per) =
            (l.side_side as f32 * 45.0, s.pos.xy(), FxHashMap::<u32, (f32, f32)>::default());
        grid.around(px as f64, py as f64, 100.0, |(ci, si)| {
            let (cw, g) = (&x.carriageways[ci as usize], &x.carriageway_geom);
            if x.carriageway_names[cw.name as usize] != street {
                return;
            }
            let (a, b) = (g[cw.geom_off as usize + si as usize], g[cw.geom_off as usize + si as usize + 1]);
            let (t, d) = geo::project_on_segment(&s.pos, &a, &b);
            if t > 0.01 && t < 0.99 {
                let e = per.entry(ci).or_insert((f32::MAX, 0.0));
                if d < e.0 {
                    *e = (d, a.lerp(&b, t).bearing_deg(&s.pos));
                }
            }
        });
        let near: Vec<(f32, f32)> = per.values().copied().filter(|p| p.0 <= 40.0).collect();
        let fmt = || {
            format!(
                "{} [{}] {:.6},{:.6} {} side of {street} ({:?}, registry {:.1} m from its snap); registry point is {}",
                c.st(s).name,
                s.label,
                s.pos.lat_deg(),
                s.pos.lon_deg(),
                SIDES[l.side_side as usize],
                l.matched,
                l.snap_dist_m,
                near.iter().map(|p| format!("{:.0} m at {:.0}°", p.0, p.1)).collect::<Vec<_>>().join(" / ")
            )
        };
        if near
            .iter()
            .any(|p| p.0 >= 2.0 && (p.1 - claimed).rem_euclid(360.0).min((claimed - p.1).rem_euclid(360.0)) > 90.0)
        {
            st[3] += 1;
            if bad.len() < show {
                bad.push(fmt());
            }
        } else if near.iter().all(|p| p.0 < 2.0) {
            st[2] += 1;
        } else {
            st[1] += 1;
            if i % 2011 == 0 && sample.len() < show {
                sample.push(fmt());
            }
        }
    }
    println!("reference line     with side  …and street   line found, no side");
    for (k, name) in ["road", "tram track", "railway"].iter().enumerate() {
        println!("  {name:<12} {:>12} {:>13} {:>21}", by_kind[k][0], by_kind[k][1], by_kind[k][2]);
    }
    println!("{} stops name a street; {} have a side without a street name\n\
         \x20 {} agree with the registry point seen from every carriageway of that name within 40 m\n\
         \x20 {} cannot be checked this way (registry point within 2 m of the line; side came from the standing point)\n\
         \x20 {} are contradicted by the registry point", st[0], st[4], st[1], st[2], st[3]);
    for b in &bad {
        println!("    ✗ {b}");
    }
    println!("random agreeing examples:");
    for b in &sample {
        println!("    ✓ {b}");
    }
}
fn footpaths(c: &Ctx) {
    let (tt, n) = (&c.tt, c.tt.stops.len());
    for (name, fp) in [("normal", &c.data.normal), ("step-free", &c.data.step_free)] {
        let bytes = fp.off.len() * 4 + fp.edges.len() * std::mem::size_of::<FootpathEdge>();
        let mut counts: Vec<usize> = (0..n as u32).map(|s| fp.from(s).count()).collect();
        counts.sort_unstable();
        let (with, q) = (counts.iter().filter(|&&cnt| cnt > 0).count(), |p: f64| counts[((n - 1) as f64 * p) as usize]);
        println!("\n{name}: {} footpaths, {:.1} MB; {with} of {n} stops have any; per stop: median {}, p90 {}, p99 {}, max {}",
            fp.len(), bytes as f64 / 1e6, q(0.5), q(0.9), q(0.99), q(1.0));
        let (mut m, mut worst) = ([0usize; 10], Vec::new());
        for s in 0..n as u32 {
            let (a, mut prev) = (&tt.stops[s as usize], None);
            for (t, var, fix) in fp.from(s) {
                let (b, d, t_s) = (&tt.stops[t as usize], a.pos.dist_m(&tt.stops[t as usize].pos), secs(var, fix));
                let flags = [
                    (6, prev.is_some_and(|p| p >= t)),
                    (5, t == s),
                    (3, (var as f32) < d - 3.0),
                    (4, t_s > 721.0),
                    (9, var == (d * 1.5 + 10.0).ceil() as u16),
                ];
                for (k, ok) in flags {
                    m[k] += ok as usize;
                }
                prev = Some(t);
                if let Some((v2, f2)) = fp.get(t, s) {
                    let (back, diff) = (secs(v2, f2), (secs(v2, f2) - t_s).abs());
                    m[1] += (diff > 2.0) as usize;
                    if diff > 60.0 {
                        m[2] += 1;
                        if worst.len() < 400 {
                            worst.push((
                                diff,
                                format!(
                                    "{} [{}] → {} [{}]: {t_s:.0} s there, {back:.0} s back",
                                    c.st(a).name,
                                    a.label,
                                    c.st(b).name,
                                    b.label
                                ),
                            ));
                        }
                    }
                } else {
                    m[0] += 1;
                }
            }
            for &t in c
                .st(a)
                .stops
                .iter()
                .filter(|&&t| t != s && !a.pos.is_none() && tt.stops[t as usize].pos.dist_m(&a.pos) <= 450.0)
            {
                (m[8], m[7]) = (m[8] + 1, m[7] + fp.get(s, t).is_none() as usize);
            }
        }
        println!("  order and identity: {} rows out of order, {} self loops\n\
             \x20 symmetry: {} have no way back, {} differ by more than 2 s from the way back, {} by more than a minute", m[6], m[5], m[0], m[1], m[2]);
        worst.sort_by(|a, b| b.0.total_cmp(&a.0));
        for (_, w) in worst.iter().take(4) {
            println!("    {w}");
        }
        println!(
            "  values: {} shorter than the beeline between the registry points, {} longer than the 720 s bound\n\
             \x20 same station (≤ 450 m apart): {} of {} pairs missing; {} footpaths are beeline estimates",
            m[3], m[4], m[7], m[8], m[9]
        );
    }
    let (mut s, mut dup) = ([0usize; 3], [0usize; 3]);
    for (a, b, var, fix) in (0..n as u32).flat_map(|a| c.data.step_free.from(a).map(move |(b, v, f)| (a, b, v, f))) {
        if let Some((v, f)) = c.data.normal.get(a, b) {
            let d = secs(v, f) - secs(var, fix);
            (s[1], s[2]) = (s[1] + (d > 2.0) as usize, s[2] + (d > 30.0) as usize);
        } else {
            s[0] += 1;
        }
    }
    for st in &tt.stations {
        let mut by: FxHashMap<(u32, u32), (usize, usize)> = FxHashMap::default();
        for &k in st.stops.iter().filter(|&&k| c.linked(k as usize)) {
            let l = &c.data.links[k as usize];
            let e = by.entry((l.snap_edge, (l.snap_frac * 1e6) as u32)).or_default();
            if e.0 > 0 {
                e.1 += c.data.normal.from(k).count();
            }
            e.0 += 1;
        }
        for &(cnt, saved) in by.values().filter(|v| v.0 > 1) {
            dup = [dup[0] + 1, dup[1] + cnt - 1, dup[2] + saved];
        }
    }
    println!("\nstep-free vs normal: {} step-free footpaths have no normal counterpart; {} are more than 2 s faster than the normal one ({} more than 30 s)\n\
         identical standing points within a station: {} groups, {} surplus stops; their normal footpaths: {} ({:.1} % of all)",
        s[0], s[1], s[2], dup[0], dup[1], dup[2], 100.0 * dup[2] as f64 / c.data.normal.len().max(1) as f64);
}

fn main() -> anyhow::Result<()> {
    let a: Vec<String> = std::env::args().skip(1).collect();
    if a.len() < 4 {
        anyhow::bail!("usage: link-qa <timetable.bin> <walkgraph.bin> <osm-extract.bin> unlinked | far [N] | hub NAME... | sides [N] | footpaths");
    }
    let (tt, extract): (Timetable, OsmExtract) =
        (io::load(a[0].as_ref(), TIMETABLE_SCHEMA)?, io::load(a[2].as_ref(), kante_core::walk::EXTRACT_SCHEMA)?);
    let router = WalkRouter::new(Arc::new(io::load::<WalkGraph>(a[1].as_ref(), WALKGRAPH_SCHEMA)?));
    let data: LinkData = std::env::var_os("KANTE_LINKS").map_or_else(
        || Ok(kante_link::link(&tt, &router, &extract, &kante_link::LinkOptions::default())),
        |f| io::load(f.as_ref(), LINKS_SCHEMA),
    )?;
    eprintln!("{}", kante_link::report(&tt, &data));
    let (c, num) = (Ctx { tt, router, extract, data }, |d: usize| a.get(4).and_then(|x| x.parse().ok()).unwrap_or(d));
    match a[3].as_str() {
        "unlinked" => unlinked(&c),
        "hub" => hub(&c, &a[4..]),
        "standing" => standing(&c),
        "footpaths" => footpaths(&c),
        "sides" => sides(&c, num(20)),
        "far" => far(&c, num(40)),
        "stops" => stops_csv(&c),
        "find" => {
            for st in
                c.tt.stations
                    .iter()
                    .filter(|s| a[4..].iter().all(|w| s.name.to_lowercase().contains(&w.to_lowercase())))
                    .take(40)
            {
                println!("{} | {} stops | {}", st.name, st.stops.len(), main_mode(st.modes));
            }
        }
        other => anyhow::bail!("unknown command {other}"),
    }
    Ok(())
}
