//! Boarding-point shelter classification and nearest indoor refuge CSV (`engine/tools/outside`).
//! usage: shelter <data dir> > shelter.csv
use anyhow::{Context, Result};
use kante_core::geo::{planar, BBox, CellGrid, LatLon};
use kante_core::*;
use osmpbf::{BlobDecode, BlobReader, Element, PrimitiveBlock};
use rayon::prelude::*;
use rustc_hash::{FxHashMap, FxHashSet};
use std::{io::Write, path::Path, sync::Arc};
const REFUGE_MAX_S: f32 = 240.0;
const SPEED: f32 = 1.3;
const SHELTER_NEAR_M: f32 = 15.0;
const DETOUR: f32 = 1.4;
#[derive(Default)]
struct Osm {
    sheltered: FxHashSet<(u8, i64)>,
    shelter_pts: Vec<LatLon>,
    waiting_pts: Vec<LatLon>,
    outlines: Vec<Vec<i64>>,
    way_points: Vec<(i64, bool)>,
}
fn scan_tags<'a>(
    kind: u8,
    id: i64,
    tags: impl Iterator<Item = (&'a str, &'a str)>,
    o: &mut Osm,
    pos: Option<LatLon>,
    refs: &[i64],
) {
    let (mut stopish, mut covered, mut shelter, mut waiting, mut roof) = (false, false, false, false, false);
    for (k, v) in tags {
        match (k, v) {
            ("highway", "bus_stop" | "platform")
            | ("public_transport", "platform" | "stop_position")
            | ("railway", "platform" | "tram_stop") => stopish = true,
            ("shelter" | "covered", "yes" | "roof" | "arcade" | "booth") => covered = true,
            ("amenity", "shelter") => shelter = true,
            ("amenity", "waiting_room") => waiting = true,
            ("building", "roof" | "train_station" | "transportation") => roof = true,
            _ => {}
        }
    }
    if stopish && covered {
        o.sheltered.insert((kind, id));
    }
    if let (0, Some(p)) = (kind, pos) {
        if shelter {
            o.shelter_pts.push(p);
        }
        if waiting {
            o.waiting_pts.push(p);
        }
    } else if kind == 1 {
        if refs.len() >= 4 && refs.first() == refs.last() && (shelter || roof) {
            o.outlines.push(refs.to_vec());
        }
        if (shelter || waiting) && !refs.is_empty() {
            o.way_points.push((refs[0], waiting));
        }
    }
}
fn scan_pbf<T: Send>(pbf: &Path, f: impl Fn(&PrimitiveBlock) -> T + Sync) -> Result<Vec<T>> {
    let reader = BlobReader::from_path(pbf).with_context(|| format!("open {}", pbf.display()))?;
    Ok(reader
        .par_bridge()
        .filter_map(|b| match b.ok()?.decode().ok()? {
            BlobDecode::OsmData(d) => Some(f(&d)),
            _ => None,
        })
        .collect())
}
fn read_osm(pbf: &Path) -> Result<(Osm, FxHashMap<i64, LatLon>)> {
    let parts = scan_pbf(pbf, |block| {
        let mut o = Osm::default();
        for e in block.elements() {
            match e {
                Element::Node(n) => {
                    scan_tags(0, n.id(), n.tags(), &mut o, Some(LatLon::from_deg(n.lat(), n.lon())), &[])
                }
                Element::DenseNode(n) => {
                    scan_tags(0, n.id(), n.tags(), &mut o, Some(LatLon::from_deg(n.lat(), n.lon())), &[])
                }
                Element::Way(w) => scan_tags(1, w.id(), w.tags(), &mut o, None, &w.refs().collect::<Vec<_>>()),
                Element::Relation(_) => {}
            }
        }
        o
    })?;
    let mut osm = Osm::default();
    for p in parts {
        osm.sheltered.extend(p.sheltered);
        osm.shelter_pts.extend(p.shelter_pts);
        osm.waiting_pts.extend(p.waiting_pts);
        osm.outlines.extend(p.outlines);
        osm.way_points.extend(p.way_points);
    }
    let want: FxHashSet<i64> =
        osm.outlines.iter().flatten().copied().chain(osm.way_points.iter().map(|w| w.0)).collect();
    let node_pos = |e: Element| match e {
        Element::Node(n) if want.contains(&n.id()) => Some((n.id(), LatLon::from_deg(n.lat(), n.lon()))),
        Element::DenseNode(n) if want.contains(&n.id()) => Some((n.id(), LatLon::from_deg(n.lat(), n.lon()))),
        _ => None,
    };
    let pos: FxHashMap<i64, LatLon> =
        scan_pbf(pbf, |b| b.elements().filter_map(node_pos).collect::<Vec<_>>())?.into_iter().flatten().collect();
    for &(n, waiting) in &osm.way_points {
        if let Some(&p) = pos.get(&n) {
            if waiting {
                osm.waiting_pts.push(p);
            } else {
                osm.shelter_pts.push(p);
            }
        }
    }
    Ok((osm, pos))
}
fn pt_grid(pts: &[LatLon]) -> CellGrid<LatLon> {
    let mut g = CellGrid::new(50.0);
    for &p in pts {
        g.insert(p.xy().0 as f64, p.xy().1 as f64, p);
    }
    g
}
fn nearest_pt(grid: &CellGrid<LatLon>, p: &LatLon, r: f32) -> Option<f32> {
    let mut best: Option<f32> = None;
    grid.around(p.xy().0 as f64, p.xy().1 as f64, r as f64 * 1.03 + 1.0, |q| {
        let d = p.dist_m(&q);
        if d <= r && best.is_none_or(|b| d < b) {
            best = Some(d);
        }
    });
    best
}

fn main() -> Result<()> {
    let data = std::path::PathBuf::from(std::env::args().nth(1).context("usage: shelter <data dir>")?);
    let (tt, links): (Timetable, LinkData) = (
        io::load(&data.join("built/timetable.bin"), TIMETABLE_SCHEMA)?,
        io::load(&data.join("built/links.bin"), LINKS_SCHEMA)?,
    );
    let router = kante_walk::WalkRouter::new(Arc::new(io::load::<WalkGraph>(
        &data.join("built/walkgraph.bin"),
        WALKGRAPH_SCHEMA,
    )?));
    let (g, t0) = (router.graph().clone(), std::time::Instant::now());
    let (osm, pos) = read_osm(&data.join("raw/osm/switzerland-latest.osm.pbf"))?;
    eprintln!(
        "osm: {} sheltered stops/platforms, {} shelters, {} waiting rooms, {} outlines ({:.0} s)",
        osm.sheltered.len(),
        osm.shelter_pts.len(),
        osm.waiting_pts.len(),
        osm.outlines.len(),
        t0.elapsed().as_secs_f32()
    );
    let ((shelters, waiting), (mut rings, mut ring_grid)) =
        ((pt_grid(&osm.shelter_pts), pt_grid(&osm.waiting_pts)), (Vec::new(), CellGrid::new(200.0)));
    for refs in &osm.outlines {
        let Some(r): Option<Vec<_>> =
            refs.iter().map(|n| pos.get(n).map(|p| (p.xy().0 as f64, p.xy().1 as f64))).collect()
        else {
            continue;
        };
        let bb = r.iter().fold([f64::MAX, f64::MAX, f64::MIN, f64::MIN], |b, p| {
            [b[0].min(p.0), b[1].min(p.1), b[2].max(p.0), b[3].max(p.1)]
        });
        ring_grid.insert_box(bb[0], bb[1], bb[2], bb[3], rings.len() as u32);
        rings.push((r, bb));
    }
    let in_outline = |p: &LatLon| {
        let (x, y) = (p.xy().0 as f64, p.xy().1 as f64);
        ring_grid.cell(ring_grid.cell_of(x, y)).iter().any(|&i| {
            let (r, bb) = &rings[i as usize];
            x >= bb[0] && x <= bb[2] && y >= bb[1] && y <= bb[3] && planar::in_ring((x, y), r)
        })
    };
    let indoor = |e: &WalkEdge| e.flags & EF_INDOOR != 0 || e.kind == EdgeKind::Corridor;
    let underground = |e: &WalkEdge| {
        (e.flags & EF_TUNNEL != 0 && e.flags & EF_COVERED == 0)
            || (e.level_a.max(e.level_b) != LEVEL_NONE && e.level_a.max(e.level_b) < 0)
    };
    let profile = WalkProfile::normal(SPEED);
    let rows: Vec<String> = (0..tt.stops.len())
        .into_par_iter()
        .map(|s| {
            let (stop, station, link) = (&tt.stops[s], &tt.stations[tt.stops[s].station as usize], links.links.get(s));
            let snap = link.filter(|l| l.matched != LinkMatch::None).map(FlatStopLink::snap);
            let edge = snap.map(|sn| &g.edges[sn.edge as usize]);
            let either = |f: &dyn Fn(&LatLon) -> bool| f(&stop.pos) || snap.is_some_and(|sn| f(&sn.pos));
            let (class, source) = if edge.is_some_and(indoor) {
                ("indoor", "way")
            } else if edge.is_some_and(underground) {
                ("underground", "way")
            } else if edge.is_some_and(|e| e.flags & EF_COVERED != 0) {
                ("roof", "way")
            } else if link
                .is_some_and(|l| l.osm_id != 0 && l.osm_type <= 1 && osm.sheltered.contains(&(l.osm_type, l.osm_id)))
            {
                ("roof", "tag")
            } else if either(&|p| nearest_pt(&shelters, p, SHELTER_NEAR_M).is_some()) {
                ("roof", "shelter")
            } else if either(&in_outline) {
                ("roof", "outline")
            } else {
                ("open", "")
            };
            let mut refuge = (class == "indoor").then_some((0.0f32, "way"));
            if let (None, Some(sn)) = (refuge, snap) {
                let mut snaps: Vec<_> = router
                    .edges_in(&BBox::around(sn.pos, REFUGE_MAX_S * SPEED))
                    .into_iter()
                    .filter(|&e| indoor(&g.edges[e as usize]))
                    .map(|e| router.snap_at(e, 0.5))
                    .collect();
                snaps.sort_by(|a, b| a.pos.dist_m(&sn.pos).total_cmp(&b.pos.dist_m(&sn.pos)));
                snaps.truncate(200);
                if !snaps.is_empty() {
                    let best = router
                        .one_to_many(&sn, &snaps, &profile, REFUGE_MAX_S)
                        .into_iter()
                        .flatten()
                        .map(|c| c.secs(SPEED))
                        .fold(f32::MAX, f32::min);
                    if best < f32::MAX {
                        refuge = Some((best, "way"));
                    }
                }
            }
            if let Some(d) = nearest_pt(&waiting, &snap.map_or(stop.pos, |s| s.pos), REFUGE_MAX_S * SPEED / DETOUR) {
                let t = d * DETOUR / SPEED;
                if refuge.is_none_or(|r| t < r.0) {
                    refuge = Some((t, "waiting_room"));
                }
            }
            let (rs, rk) = refuge.map(|(t, k)| (format!("{t:.0}"), k)).unwrap_or_default();
            format!(
                "{s},{},{},{},{},{},{},{class},{source},{rs},{rk}",
                stop.gtfs_id,
                stop.sloid,
                station.didok,
                station.name.replace([',', '"'], " "),
                stop.label.replace(',', " "),
                stop.modes
            )
        })
        .collect();
    let mut out = std::io::BufWriter::new(std::io::stdout().lock());
    writeln!(out, "stop,gtfs_id,sloid,didok,station,label,modes,class,source,refuge_s,refuge")?;
    for r in rows {
        writeln!(out, "{r}")?;
    }
    eprintln!("{} boarding points ({:.0} s)", tt.stops.len(), t0.elapsed().as_secs_f32());
    Ok(())
}
