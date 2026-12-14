//! Where a traveller waits at each boarding point, and how far the nearest indoor space is: the data the
//! "less time outside" study needs (`kante/tools/outside`).
//!
//! ```text
//! shelter <data dir> > shelter.csv
//! ```
//!
//! One row per boarding point of the timetable:
//!
//! - `class`: what the boarding point itself is under. `indoor` (its way on the walking network is an indoor way or
//!   a corridor), `underground` (a tunnel or a floor below street level: out of the wind and the weather, not
//!   heated), `roof` (a covered way, a shelter or covered platform in OpenStreetMap, an `amenity=shelter` within 15 m,
//!   or inside a roof, station or shelter outline), else `open`.
//! - `source`: which of these said so.
//! - `refuge_s`: seconds to walk (1.3 m/s, any stairs) from the boarding point to the nearest indoor way or corridor
//!   of the network, or a mapped waiting room (straight line × 1.4), within 240 s; empty when there is none.
//! - `refuge`: `way` or `waiting_room`.
//!
//! Inputs: `built/timetable.bin`, `built/walkgraph.bin`, `built/links.bin`, and the OpenStreetMap extract the graph
//! was built from (`raw/osm/switzerland-latest.osm.pbf`) for the shelter tags and outlines.
use anyhow::{Context, Result};
use kante_core::geo::{BBox, LatLon};
use kante_core::*;
use osmpbf::{BlobDecode, BlobReader, Element};
use rayon::prelude::*;
use rustc_hash::{FxHashMap, FxHashSet};
use std::io::Write;
use std::path::Path;
use std::sync::Arc;

const REFUGE_MAX_S: f32 = 240.0;
const SPEED: f32 = 1.3;
const SHELTER_NEAR_M: f32 = 15.0;
/// A waiting room is walked to along a line this much longer than the straight one.
const DETOUR: f32 = 1.4;

#[derive(Default)]
struct Osm {
    /// (0 node / 1 way, id) of stops and platforms tagged `shelter=yes` or `covered=yes`.
    sheltered: FxHashSet<(u8, i64)>,
    /// `amenity=shelter` nodes, and the first node of such ways (resolved to positions later).
    shelter_pts: Vec<LatLon>,
    waiting_pts: Vec<LatLon>,
    /// Closed ways of roofs, stations and shelters: their node ids.
    outlines: Vec<Vec<i64>>,
    /// Ways whose first node stands for them (shelters and waiting rooms drawn as outlines): (node, is waiting room).
    way_points: Vec<(i64, bool)>,
}

fn stopish(get: &dyn Fn(&str) -> Option<String>) -> bool {
    matches!(get("highway").as_deref(), Some("bus_stop" | "platform"))
        || matches!(get("public_transport").as_deref(), Some("platform" | "stop_position"))
        || matches!(get("railway").as_deref(), Some("platform" | "tram_stop"))
}

fn yes(v: Option<String>) -> bool {
    matches!(v.as_deref(), Some("yes" | "roof" | "arcade" | "booth"))
}

fn scan_tags<'a>(kind: u8, id: i64, tags: impl Iterator<Item = (&'a str, &'a str)>, out: &mut Osm, pos: Option<LatLon>, refs: &[i64]) {
    let tags: Vec<(&str, &str)> = tags.collect();
    if tags.is_empty() {
        return;
    }
    let get = |k: &str| tags.iter().find(|(a, _)| *a == k).map(|(_, v)| v.to_string());
    if stopish(&get) && (yes(get("shelter")) || yes(get("covered"))) {
        out.sheltered.insert((kind, id));
    }
    let amenity = get("amenity");
    let building = get("building");
    let shelter = amenity.as_deref() == Some("shelter");
    let waiting = amenity.as_deref() == Some("waiting_room");
    match (kind, pos) {
        (0, Some(p)) => {
            if shelter {
                out.shelter_pts.push(p);
            }
            if waiting {
                out.waiting_pts.push(p);
            }
        }
        (1, _) => {
            let closed = refs.len() >= 4 && refs.first() == refs.last();
            if closed && (shelter || matches!(building.as_deref(), Some("roof" | "train_station" | "transportation"))) {
                out.outlines.push(refs.to_vec());
            }
            if (shelter || waiting) && !refs.is_empty() {
                out.way_points.push((refs[0], waiting));
            }
        }
        _ => {}
    }
}

fn read_osm(pbf: &Path) -> Result<(Osm, FxHashMap<i64, LatLon>)> {
    let reader = BlobReader::from_path(pbf).with_context(|| format!("open {}", pbf.display()))?;
    let parts: Vec<Osm> = reader
        .par_bridge()
        .filter_map(|blob| {
            let block = match blob.ok()?.decode().ok()? {
                BlobDecode::OsmData(b) => b,
                _ => return None,
            };
            let mut o = Osm::default();
            for e in block.elements() {
                match e {
                    Element::Node(n) => scan_tags(0, n.id(), n.tags(), &mut o, Some(LatLon::from_deg(n.lat(), n.lon())), &[]),
                    Element::DenseNode(n) => scan_tags(0, n.id(), n.tags(), &mut o, Some(LatLon::from_deg(n.lat(), n.lon())), &[]),
                    Element::Way(w) => {
                        let refs: Vec<i64> = w.refs().collect();
                        scan_tags(1, w.id(), w.tags(), &mut o, None, &refs)
                    }
                    Element::Relation(_) => {}
                }
            }
            Some(o)
        })
        .collect();
    let mut osm = Osm::default();
    for p in parts {
        osm.sheltered.extend(p.sheltered);
        osm.shelter_pts.extend(p.shelter_pts);
        osm.waiting_pts.extend(p.waiting_pts);
        osm.outlines.extend(p.outlines);
        osm.way_points.extend(p.way_points);
    }
    // the positions of the outlines' and drawn shelters' nodes
    let want: FxHashSet<i64> = osm.outlines.iter().flatten().copied().chain(osm.way_points.iter().map(|w| w.0)).collect();
    let reader = BlobReader::from_path(pbf)?;
    let found: Vec<Vec<(i64, LatLon)>> = reader
        .par_bridge()
        .filter_map(|blob| {
            let block = match blob.ok()?.decode().ok()? {
                BlobDecode::OsmData(b) => b,
                _ => return None,
            };
            let mut v = Vec::new();
            for e in block.elements() {
                match e {
                    Element::Node(n) if want.contains(&n.id()) => v.push((n.id(), LatLon::from_deg(n.lat(), n.lon()))),
                    Element::DenseNode(n) if want.contains(&n.id()) => v.push((n.id(), LatLon::from_deg(n.lat(), n.lon()))),
                    _ => {}
                }
            }
            Some(v)
        })
        .collect();
    let pos: FxHashMap<i64, LatLon> = found.into_iter().flatten().collect();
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

/// Points by 50 m cell, for "any within r of p".
struct Cells(FxHashMap<(i32, i32), Vec<LatLon>>);
impl Cells {
    fn new(pts: &[LatLon]) -> Self {
        let mut m: FxHashMap<(i32, i32), Vec<LatLon>> = FxHashMap::default();
        for p in pts {
            m.entry(Self::key(p)).or_default().push(*p);
        }
        Cells(m)
    }
    fn key(p: &LatLon) -> (i32, i32) {
        let (x, y) = kante_core::geo::conformal::xy(*p);
        ((x / 50.0).floor() as i32, (y / 50.0).floor() as i32)
    }
    fn nearest(&self, p: &LatLon, r: f32) -> Option<f32> {
        let (cx, cy) = Self::key(p);
        let k = (kante_core::geo::conformal::radius_bound(*p, r as f64) / 50.0).ceil() as i32;
        let mut best: Option<f32> = None;
        for dx in -k..=k {
            for dy in -k..=k {
                for q in self.0.get(&(cx + dx, cy + dy)).into_iter().flatten() {
                    let d = p.dist_m(q) as f32;
                    if d <= r && best.is_none_or(|b| d < b) {
                        best = Some(d);
                    }
                }
            }
        }
        best
    }
}

fn inside(ring: &[(f64, f64)], p: (f64, f64)) -> bool {
    let mut c = false;
    let mut j = ring.len() - 1;
    for i in 0..ring.len() {
        let (a, b) = (ring[i], ring[j]);
        if (a.1 > p.1) != (b.1 > p.1) && p.0 < (b.0 - a.0) * (p.1 - a.1) / (b.1 - a.1) + a.0 {
            c = !c;
        }
        j = i;
    }
    c
}

fn main() -> Result<()> {
    let data = std::path::PathBuf::from(std::env::args().nth(1).context("usage: shelter <data dir>")?);
    let tt: Timetable = io::load(&data.join("built/timetable.bin"), TIMETABLE_SCHEMA)?;
    let g: WalkGraph = io::load(&data.join("built/walkgraph.bin"), WALKGRAPH_SCHEMA)?;
    let links: LinkData = io::load(&data.join("built/links.bin"), LINKS_SCHEMA)?;
    let router = kante_walk::WalkRouter::new(Arc::new(g));
    let g = router.graph().clone();
    let t0 = std::time::Instant::now();
    let (osm, pos) = read_osm(&data.join("raw/osm/switzerland-latest.osm.pbf"))?;
    eprintln!(
        "osm: {} sheltered stops/platforms, {} shelters, {} waiting rooms, {} outlines ({:.0} s)",
        osm.sheltered.len(),
        osm.shelter_pts.len(),
        osm.waiting_pts.len(),
        osm.outlines.len(),
        t0.elapsed().as_secs_f32()
    );
    let shelters = Cells::new(&osm.shelter_pts);
    let waiting = Cells::new(&osm.waiting_pts);
    // outlines in planar metres, with their boxes, by 200 m cell of their box
    let rings: Vec<(Vec<(f64, f64)>, (f64, f64, f64, f64))> = osm
        .outlines
        .iter()
        .filter_map(|refs| {
            let r: Option<Vec<(f64, f64)>> = refs.iter().map(|n| pos.get(n).map(|p| kante_core::geo::conformal::xy(*p))).collect();
            let r = r?;
            let bb = r.iter().fold((f64::MAX, f64::MAX, f64::MIN, f64::MIN), |b, p| (b.0.min(p.0), b.1.min(p.1), b.2.max(p.0), b.3.max(p.1)));
            Some((r, bb))
        })
        .collect();
    let mut ring_cells: FxHashMap<(i32, i32), Vec<u32>> = FxHashMap::default();
    for (i, (_, bb)) in rings.iter().enumerate() {
        for x in (bb.0 / 200.0).floor() as i32..=(bb.2 / 200.0).floor() as i32 {
            for y in (bb.1 / 200.0).floor() as i32..=(bb.3 / 200.0).floor() as i32 {
                ring_cells.entry((x, y)).or_default().push(i as u32);
            }
        }
    }
    let in_outline = |p: &LatLon| {
        let (x, y) = kante_core::geo::conformal::xy(*p);
        ring_cells.get(&((x / 200.0).floor() as i32, (y / 200.0).floor() as i32)).into_iter().flatten().any(|&i| {
            let (r, bb) = &rings[i as usize];
            x >= bb.0 && x <= bb.2 && y >= bb.1 && y <= bb.3 && inside(r, (x, y))
        })
    };
    let indoor_edge = |e: &WalkEdge| e.flags & EF_INDOOR != 0 || e.kind == EdgeKind::Corridor;
    let profile = WalkProfile::normal(SPEED);

    let rows: Vec<String> = (0..tt.stops.len())
        .into_par_iter()
        .map(|s| {
            let stop = &tt.stops[s];
            let station = &tt.stations[stop.station as usize];
            let link = links.links.get(s);
            let snap = link.filter(|l| l.matched != LinkMatch::None).map(|l| l.snap());
            let edge = snap.map(|sn| &g.edges[sn.edge as usize]);
            let below = |e: &WalkEdge| {
                let lv = e.level_a.max(e.level_b);
                lv != LEVEL_NONE && lv < 0
            };
            let (class, source) = if edge.is_some_and(indoor_edge) {
                ("indoor", "way")
            } else if edge.is_some_and(|e| e.flags & EF_TUNNEL != 0 && e.flags & EF_COVERED == 0 || below(e)) {
                ("underground", "way")
            } else if edge.is_some_and(|e| e.flags & EF_COVERED != 0) {
                ("roof", "way")
            } else if link.is_some_and(|l| l.osm_id != 0 && l.osm_type <= 1 && osm.sheltered.contains(&(l.osm_type, l.osm_id))) {
                ("roof", "tag")
            } else if shelters.nearest(&stop.pos, SHELTER_NEAR_M).is_some() || snap.is_some_and(|sn| shelters.nearest(&sn.pos, SHELTER_NEAR_M).is_some()) {
                ("roof", "shelter")
            } else if in_outline(&stop.pos) || snap.is_some_and(|sn| in_outline(&sn.pos)) {
                ("roof", "outline")
            } else {
                ("open", "")
            };
            // the nearest indoor way within reach, or a waiting room
            let mut refuge: Option<(f32, &str)> = None;
            if class == "indoor" {
                refuge = Some((0.0, "way"));
            } else if let Some(sn) = snap {
                let mut targets: Vec<(f32, u32)> = router
                    .edges_in(&BBox::around(sn.pos, REFUGE_MAX_S * SPEED))
                    .into_iter()
                    .filter(|&e| indoor_edge(&g.edges[e as usize]))
                    .map(|e| (router.snap_at(e, 0.5).pos.dist_m(&sn.pos) as f32, e))
                    .collect();
                targets.sort_by(|a, b| a.0.total_cmp(&b.0));
                targets.truncate(200);
                if !targets.is_empty() {
                    let snaps: Vec<_> = targets.iter().map(|&(_, e)| router.snap_at(e, 0.5)).collect();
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
            let base = snap.map(|s| s.pos).unwrap_or(stop.pos);
            if let Some(d) = waiting.nearest(&base, REFUGE_MAX_S * SPEED / DETOUR) {
                let t = d * DETOUR / SPEED;
                if refuge.is_none_or(|r| t < r.0) {
                    refuge = Some((t, "waiting_room"));
                }
            }
            let si = s as StopIdx;
            let name = tt.station_name(stop.station).replace([',', '"'], " ");
            let (rs, rk) = refuge.map(|(t, k)| (format!("{:.0}", t), k)).unwrap_or_default();
            format!(
                "{},{},{},{},{},{},{},{},{},{},{}",
                s, tt.stop_gtfs_id(si), tt.stop_sloid(si), station.didok, name, tt.stop_label(si).replace(',', " "), stop.modes, class, source, rs, rk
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
