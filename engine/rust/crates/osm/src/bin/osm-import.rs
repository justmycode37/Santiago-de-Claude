//! Development tool: import an OSM PBF into `walkgraph*.bin` + `osm-extract*.bin`, print statistics, and run Bern self-checks.
use anyhow::{bail, Context, Result};
use kante_core::{
    geo::{BBox, LatLon},
    walk::*,
};
use kante_osm::{import_with_stats, stats, OsmOptions};
use osmpbf::{Element, ElementReader};
use std::{
    collections::{HashMap, HashSet},
    path::{Path, PathBuf},
    time::Instant,
};
type Pt = (f64, f64, Option<Level2>);
fn peak_rss_mb() -> f64 {
    std::fs::read_to_string("/proc/self/status")
        .ok()
        .and_then(|s| {
            s.lines().find(|l| l.starts_with("VmHWM:")).and_then(|l| l.split_whitespace().nth(1)?.parse::<f64>().ok())
        })
        .map_or(0.0, |kb| kb / 1024.0)
}
fn mem_mb(g: &WalkGraph, x: &OsmExtract) -> (f64, f64) {
    use std::mem::size_of;
    let gm = g.nodes.len() * size_of::<LatLon>()
        + g.node_flags.len()
        + (g.adj_off.len() + g.adj.len() + g.edge_way.len()) * 4
        + g.edges.len() * size_of::<WalkEdge>()
        + g.long_edge_len_dm.len() * size_of::<[u32; 2]>()
        + g.way_ids.len() * 8
        + g.geom.len() * size_of::<LatLon>()
        + g.names.iter().map(|s| s.len() + 24).sum::<usize>();
    let xm = x
        .platforms
        .iter()
        .map(|p| {
            size_of::<OsmPlatform>()
                + p.edges.len() * 4
                + p.name.len()
                + p.sloid.len()
                + p.refs.iter().map(|r| r.len() + 24).sum::<usize>()
        })
        .sum::<usize>()
        + x.carriageways.len() * size_of::<Carriageway>()
        + x.carriageway_geom.len() * size_of::<LatLon>()
        + x.carriageway_names.iter().map(|s| s.len() + 24).sum::<usize>();
    (gm as f64 / 1_048_576.0, xm as f64 / 1_048_576.0)
}
fn run_pair(g: &WalkGraph, comps: &stats::Components, main: u32, f: Pt, t: Pt) {
    for (sf, label) in [(false, "normal"), (true, "step-free")] {
        let (a, b) = (
            stats::snap(g, LatLon::from_deg(f.0, f.1), f.2, sf, Some((comps, main))),
            stats::snap(g, LatLon::from_deg(t.0, t.1), t.2, sf, Some((comps, main))),
        );
        match a.zip(b) {
            Some((a, b)) => match stats::route(g, a, b, sf) {
                Some(r) => print!("  {label}:\n{}", stats::describe(&r)),
                None => println!("  {label}: NO ROUTE"),
            },
            None => println!("  {label}: could not snap"),
        }
    }
}
fn parse_pt(s: &str) -> Result<Pt> {
    let v: Vec<&str> = s.split(',').collect();
    if v.len() < 2 {
        bail!("point is lat,lon[,level]");
    }
    let level = v.get(2).map(|l| l.trim().parse::<f32>().map(|x| (x * 2.0).round() as Level2)).transpose()?;
    Ok((v[0].trim().parse()?, v[1].trim().parse()?, level))
}

fn main() -> Result<()> {
    let (mut pbf, mut out_dir) =
        (PathBuf::from("../data/raw/osm/switzerland-latest.osm.pbf"), PathBuf::from("../data/built"));
    let (mut suffix, mut bbox, mut routes) = (String::new(), None::<BBox>, Vec::<(Pt, Pt)>::new());
    let (mut save, mut load, mut validate, mut platforms, mut odd, mut args) =
        (true, false, false, false, false, std::env::args().skip(1));
    while let Some(a) = args.next() {
        match a.as_str() {
            "--pbf" => pbf = args.next().context("--pbf FILE")?.into(),
            "--out-dir" => out_dir = args.next().context("--out-dir DIR")?.into(),
            "--suffix" => suffix = args.next().context("--suffix S")?,
            "--bbox" => {
                let v: Vec<f64> = args
                    .next()
                    .context("--bbox a,b,c,d")?
                    .split(',')
                    .map(|x| x.trim().parse())
                    .collect::<Result<_, _>>()?;
                if v.len() != 4 {
                    bail!("--bbox minlat,minlon,maxlat,maxlon");
                }
                bbox = Some(BBox::from_deg(v[0], v[1], v[2], v[3]));
            }
            "--bern" => (bbox, suffix) = (Some(BBox::from_deg(46.90, 7.35, 47.00, 7.52)), "-bern".into()),
            "--no-save" => save = false,
            "--load" => load = true,
            "--validate" => validate = true,
            "--platforms" => platforms = true,
            "--odd" => odd = true,
            "--route" => {
                let (a, b) = (args.next().context("--route FROM TO")?, args.next().context("--route FROM TO")?);
                routes.push((parse_pt(&a)?, parse_pt(&b)?));
                load = true;
            }
            "--keys" => return keys(&pbf),
            "--dump" => {
                return dump(
                    &pbf,
                    &args
                        .next()
                        .context("--dump w1,n2,r3")?
                        .split(',')
                        .map(|s| s.trim().to_string())
                        .collect::<Vec<_>>(),
                )
            }
            other => bail!("unknown argument {other}"),
        }
    }
    let (gpath, xpath, t0) = (
        out_dir.join(format!("walkgraph{suffix}.bin")),
        out_dir.join(format!("osm-extract{suffix}.bin")),
        Instant::now(),
    );
    let (g, x) = if load {
        let (g, x): (WalkGraph, OsmExtract) =
            (kante_core::io::load(&gpath, WALKGRAPH_SCHEMA)?, kante_core::io::load(&xpath, EXTRACT_SCHEMA)?);
        println!("loaded {} and {} in {:.1} s", gpath.display(), xpath.display(), t0.elapsed().as_secs_f32());
        (g, x)
    } else {
        let (g, x, st) = import_with_stats(&OsmOptions { pbfs: vec![pbf.clone()], bbox })?;
        println!("import of {} took {:.1} s (relations {:.1}, ways {:.1}, nodes {:.1}, build {:.1}); peak RSS {:.0} MB\n{st:#?}",
            pbf.display(), t0.elapsed().as_secs_f32(), st.secs_relations, st.secs_ways, st.secs_nodes, st.secs_build, peak_rss_mb());
        if save {
            let t = Instant::now();
            kante_core::io::save(&gpath, WALKGRAPH_SCHEMA, &g)?;
            kante_core::io::save(&xpath, EXTRACT_SCHEMA, &x)?;
            println!(
                "wrote {} ({:.1} MB) and {} ({:.1} MB) in {:.1} s",
                gpath.display(),
                std::fs::metadata(&gpath)?.len() as f64 / 1_048_576.0,
                xpath.display(),
                std::fs::metadata(&xpath)?.len() as f64 / 1_048_576.0,
                t.elapsed().as_secs_f32()
            );
        }
        (g, x)
    };
    let ((gm, xm), ck) = (mem_mb(&g, &x), |k: CarriagewayKind| x.carriageways.iter().filter(|c| c.kind == k).count());
    println!(
        "\n== totals\ngraph: {} nodes, {} edges, {} geometry points, {} names; ~{gm:.0} MB in RAM\n\
         extract: {} platform objects, {} carriageways ({} points, {} names); ~{xm:.0} MB in RAM\n\
         carriageways: road {}, tram track {}, rail track {}",
        g.nodes.len(),
        g.edges.len(),
        g.geom.len(),
        g.names.len(),
        x.platforms.len(),
        x.carriageways.len(),
        x.carriageway_geom.len(),
        x.carriageway_names.len(),
        ck(CarriagewayKind::Road),
        ck(CarriagewayKind::TramTrack),
        ck(CarriagewayKind::RailTrack)
    );
    let comps = stats::components(&g);
    print!("{}{}", stats::report(&g, &x, None, false), stats::connectivity(&g, &comps, None, 0));
    let problems = stats::check(&g, &x);
    if problems.is_empty() {
        println!("self-check: ok");
    } else {
        println!("self-check: {} PROBLEMS", problems.len());
        for p in problems.iter().take(20) {
            println!("  {p}");
        }
    }
    let (station, main) = (
        BBox::from_deg(46.9445, 7.4330, 46.9510, 7.4470),
        (0..comps.edges.len()).max_by_key(|&i| comps.edges[i]).unwrap_or(0) as u32,
    );
    if odd {
        print!("{}", stats::odd_junctions(&g, Some(&station)));
    }
    for &(f, t) in &routes {
        println!("{f:?} → {t:?}");
        run_pair(&g, &comps, main, f, t);
    }
    if validate {
        println!("\n== Bern station box (46.9445–46.9510, 7.4330–7.4470)");
        print!(
            "{}{}",
            stats::report(&g, &x, Some(&station), platforms),
            stats::connectivity(&g, &comps, Some(&station), 15)
        );
        println!("\n== test walks (plain edge length; reference from route_tests.txt)");
        for (name, f, t, reference) in [
            (
                "city bay G → SBB track 7 (boarding point coordinates)",
                (46.948604, 7.440440, None),
                (46.948566, 7.436830, Some(0)),
                "205 m / 245 m step-free to the nearest point of platform 7/8",
            ),
            (
                "PostAuto bay T (level 2) → bay K1 (boarding point coordinates)",
                (46.948959, 7.438580, Some(4)),
                (46.946875, 7.440772, None),
                "383 m / 397 m step-free",
            ),
            (
                "bay L → RBS track 21 (level -2) (boarding point coordinates)",
                (46.947298, 7.440548, None),
                (46.949650, 7.439890, Some(-4)),
                "287 m / 321 m step-free to the near end of platform 21/22",
            ),
            (
                "bay G stop node → top of the stairs onto platform 7/8",
                (46.948645, 7.440426, None),
                (46.9491680, 7.4384082, Some(0)),
                "205 m / 245 m step-free (step-free reference ends at the ramp instead)",
            ),
            (
                "bay T stop node (level 2) → top of the stairs onto platform 7/8",
                (46.949047, 7.438581, Some(4)),
                (46.9491680, 7.4384082, Some(0)),
                "218 m / 251 m step-free (step-free reference ends at the ramp instead)",
            ),
            (
                "top of the stairs on platform 12/13 → bay Z stop node",
                (46.9494131, 7.4380997, Some(0)),
                (46.949060, 7.440749, None),
                "253 m / 285 m step-free (step-free reference starts at the ramp instead)",
            ),
        ] {
            println!("{name}   [reference {reference}]");
            run_pair(&g, &comps, main, f, t);
        }
    }
    Ok(())
}
fn dump(pbf: &Path, ids: &[String]) -> Result<()> {
    let mut want: [HashSet<i64>; 3] = Default::default();
    for id in ids {
        let (k, n) = id.split_at(1);
        want[match k {
            "n" => 0,
            "w" => 1,
            "r" => 2,
            _ => bail!("ids look like w123, n123, r123"),
        }]
        .insert(n.parse()?);
    }
    let out = ElementReader::from_path(pbf)?.par_map_reduce(
        |el| {
            let fmt =
                |tags: Vec<(&str, &str)>| tags.iter().map(|(k, v)| format!("{k}={v}")).collect::<Vec<_>>().join(" | ");
            match el {
                Element::Way(w) if want[1].contains(&w.id()) => {
                    let refs: Vec<i64> = w.refs().collect();
                    vec![format!("way {} [{} nodes: {:?}] {}", w.id(), refs.len(), refs, fmt(w.tags().collect()))]
                }
                Element::Node(n) if want[0].contains(&n.id()) => {
                    vec![format!("node {} {:.7},{:.7} {}", n.id(), n.lat(), n.lon(), fmt(n.tags().collect()))]
                }
                Element::DenseNode(n) if want[0].contains(&n.id()) => {
                    vec![format!("node {} {:.7},{:.7} {}", n.id(), n.lat(), n.lon(), fmt(n.tags().collect()))]
                }
                Element::Relation(r) if want[2].contains(&r.id()) => {
                    let m: Vec<String> = r
                        .members()
                        .map(|m| format!("{:?}:{}:{}", m.member_type, m.member_id, m.role().unwrap_or("")))
                        .collect();
                    vec![format!("relation {} members {:?} {}", r.id(), m, fmt(r.tags().collect()))]
                }
                _ => Vec::new(),
            }
        },
        Vec::new,
        |mut a, b| {
            a.extend(b);
            a
        },
    )?;
    for l in out {
        println!("{l}");
    }
    Ok(())
}
fn keys(pbf: &Path) -> Result<()> {
    use kante_osm::tags::{node_platform_kind, Tags};
    let out = ElementReader::from_path(pbf)?.par_map_reduce(
        |el| {
            let mut m: HashMap<String, u64> = HashMap::new();
            let mut add = |kind: &str, tags: Vec<(&str, &str)>| {
                *m.entry(format!("{kind} (objects)")).or_default() += 1;
                for (k, _) in tags {
                    if k.starts_with("ref")
                        || k.contains("uic")
                        || k.contains("IFOPT")
                        || k.contains("sloid")
                        || matches!(k, "level" | "layer" | "local_ref")
                    {
                        *m.entry(format!("{kind} {k}")).or_default() += 1;
                    }
                }
            };
            match el {
                Element::DenseNode(n) if node_platform_kind(&Tags::collect(n.tags())).is_some() => {
                    add("node", n.tags().collect())
                }
                Element::Way(w) if Tags::collect(w.tags()).is_platform() => add("way", w.tags().collect()),
                Element::Relation(r) if Tags::collect(r.tags()).is_platform() => add("relation", r.tags().collect()),
                _ => {}
            }
            m
        },
        HashMap::new,
        |mut a, b| {
            for (k, v) in b {
                *a.entry(k).or_default() += v;
            }
            a
        },
    )?;
    let mut v: Vec<_> = out.into_iter().collect();
    v.sort();
    for (k, n) in v {
        println!("{n:>8}  {k}");
    }
    Ok(())
}
