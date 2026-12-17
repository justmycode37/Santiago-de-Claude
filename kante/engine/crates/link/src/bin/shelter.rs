//! Boarding-point shelter classification and nearest indoor refuge CSV (`kante/tools/outside`).
//! usage: shelter <data dir> > shelter.csv
use anyhow::{Context, Result};
use kante_core::geo::{BBox, LatLon};
use kante_core::*;
use osmpbf::{BlobDecode, BlobReader, Element, PrimitiveBlock};
use rayon::prelude::*;
use rustc_hash::{FxHashMap, FxHashSet};
use std::io::Write;
use std::path::Path;
use std::sync::Arc;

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

fn scan_tags<'a>(kind: u8, id: i64, tags: impl Iterator<Item = (&'a str, &'a str)>, out: &mut Osm, pos: Option<LatLon>, refs: &[i64]) {
    let tags: Vec<(&str, &str)> = tags.collect();
    if tags.is_empty() {
        return;
    }
    let get = |k: &str| tags.iter().find(|(a, _)| *a == k).map(|&(_, v)| v);
    let stopish = matches!(get("highway"), Some("bus_stop" | "platform"))
        || matches!(get("public_transport"), Some("platform" | "stop_position"))
        || matches!(get("railway"), Some("platform" | "tram_stop"));
    let yes = |v: Option<&str>| matches!(v, Some("yes" | "roof" | "arcade" | "booth"));
    if stopish && (yes(get("shelter")) || yes(get("covered"))) {
        out.sheltered.insert((kind, id));
    }
    let (shelter, waiting) = (get("amenity") == Some("shelter"), get("amenity") == Some("waiting_room"));
    match (kind, pos) {
        (0, Some(p)) => {
            if shelter { out.shelter_pts.push(p); }
            if waiting { out.waiting_pts.push(p); }
        }
        (1, _) => {
            if refs.len() >= 4 && refs.first() == refs.last() && (shelter || matches!(get("building"), Some("roof" | "train_station" | "transportation"))) {
                out.outlines.push(refs.to_vec());
            }
            if (shelter || waiting) && !refs.is_empty() {
                out.way_points.push((refs[0], waiting));
            }
        }
        _ => {}
    }
}

fn scan_pbf<T: Send>(pbf: &Path, f: impl Fn(&PrimitiveBlock) -> T + Sync) -> Result<Vec<T>> {
    let reader = BlobReader::from_path(pbf).with_context(|| format!("open {}", pbf.display()))?;
    Ok(reader
        .par_bridge()
        .filter_map(|blob| match blob.ok()?.decode().ok()? {
            BlobDecode::OsmData(b) => Some(f(&b)),
            _ => None,
        })
        .collect())
}

fn read_osm(pbf: &Path) -> Result<(Osm, FxHashMap<i64, LatLon>)> {
    let parts = scan_pbf(pbf, |block| {
        let mut o = Osm::default();
        for e in block.elements() {
            match e {
                Element::Node(n) => scan_tags(0, n.id(), n.tags(), &mut o, Some(LatLon::from_deg(n.lat(), n.lon())), &[]),
                Element::DenseNode(n) => scan_tags(0, n.id(), n.tags(), &mut o, Some(LatLon::from_deg(n.lat(), n.lon())), &[]),
                Element::Way(w) => {
                    let refs: Vec<i64> = w.refs().collect();
                    scan_tags(1, w.id(), w.tags(), &mut o, None, &refs);
                }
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
    let want: FxHashSet<i64> = osm.outlines.iter().flatten().copied().chain(osm.way_points.iter().map(|w| w.0)).collect();
    let pos: FxHashMap<i64, LatLon> = scan_pbf(pbf, |block| {
        let mut v = Vec::new();
        for e in block.elements() {
            match e {
                Element::Node(n) if want.contains(&n.id()) => v.push((n.id(), LatLon::from_deg(n.lat(), n.lon()))),
                Element::DenseNode(n) if want.contains(&n.id()) => v.push((n.id(), LatLon::from_deg(n.lat(), n.lon()))),
                _ => {}
            }
        }
        v
    })?
    .into_iter()
    .flatten()
    .collect();
    for &(n, waiting) in &osm.way_points {
        if let Some(&p) = pos.get(&n) {
            if waiting { osm.waiting_pts.push(p); } else { osm.shelter_pts.push(p); }
        }
    }
    Ok((osm, pos))
}

struct Cells(FxHashMap<(i32, i32), Vec<LatLon>>);
impl Cells {
    fn new(pts: &[LatLon]) -> Self {
        let mut m: FxHashMap<(i32, i32), Vec<LatLon>> = FxHashMap::default();
        for &p in pts {
            m.entry(Self::key(&p)).or_default().push(p);
        }
        Cells(m)
    }
    fn key(p: &LatLon) -> (i32, i32) {
        let (x, y) = p.xy();
        ((x / 50.0).floor() as i32, (y / 50.0).floor() as i32)
    }
    fn nearest(&self, p: &LatLon, r: f32) -> Option<f32> {
        let ((cx, cy), k) = (Self::key(p), (r / 50.0).ceil() as i32);
        let mut best: Option<f32> = None;
        for dx in -k..=k {
            for dy in -k..=k {
                for q in self.0.get(&(cx + dx, cy + dy)).into_iter().flatten() {
                    let d = p.dist_m(q);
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
    let (mut c, mut j) = (false, ring.len() - 1);
    for (i, &a) in ring.iter().enumerate() {
        let b = ring[j];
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
    let router = kante_walk::WalkRouter::new(Arc::new(io::load::<WalkGraph>(&data.join("built/walkgraph.bin"), WALKGRAPH_SCHEMA)?));
    let links: LinkData = io::load(&data.join("built/links.bin"), LINKS_SCHEMA)?;
    let g = router.graph().clone();
    let t0 = std::time::Instant::now();
    let (osm, pos) = read_osm(&data.join("raw/osm/switzerland-latest.osm.pbf"))?;
    eprintln!(
        "osm: {} sheltered stops/platforms, {} shelters, {} waiting rooms, {} outlines ({:.0} s)",
        osm.sheltered.len(), osm.shelter_pts.len(), osm.waiting_pts.len(), osm.outlines.len(), t0.elapsed().as_secs_f32()
    );
    let (shelters, waiting) = (Cells::new(&osm.shelter_pts), Cells::new(&osm.waiting_pts));
    type RingBox = (Vec<(f64, f64)>, (f64, f64, f64, f64));
    let rings: Vec<RingBox> = osm
        .outlines
        .iter()
        .filter_map(|refs| {
            let r: Vec<(f64, f64)> = refs.iter().map(|n| pos.get(n).map(|p| (p.xy().0 as f64, p.xy().1 as f64))).collect::<Option<_>>()?;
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
        let (x, y) = p.xy();
        let (x, y) = (x as f64, y as f64);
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
            let (stop, station, link) = (&tt.stops[s], &tt.stations[tt.stops[s].station as usize], links.links.get(s));
            let snap = link.filter(|l| l.matched != LinkMatch::None).map(FlatStopLink::snap);
            let edge = snap.map(|sn| &g.edges[sn.edge as usize]);
            let below = |e: &WalkEdge| e.level_a.max(e.level_b) != LEVEL_NONE && e.level_a.max(e.level_b) < 0;
            let (class, source) = if edge.is_some_and(indoor_edge) {
                ("indoor", "way")
            } else if edge.is_some_and(|e| (e.flags & EF_TUNNEL != 0 && e.flags & EF_COVERED == 0) || below(e)) {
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
            let mut refuge = (class == "indoor").then_some((0.0f32, "way"));
            if refuge.is_none() {
                if let Some(sn) = snap {
                    let mut targets: Vec<(f32, u32)> = router
                        .edges_in(&BBox::around(sn.pos, REFUGE_MAX_S * SPEED))
                        .into_iter()
                        .filter(|&e| indoor_edge(&g.edges[e as usize]))
                        .map(|e| (router.snap_at(e, 0.5).pos.dist_m(&sn.pos), e))
                        .collect();
                    targets.sort_by(|a, b| a.0.total_cmp(&b.0));
                    targets.truncate(200);
                    if !targets.is_empty() {
                        let snaps: Vec<_> = targets.iter().map(|&(_, e)| router.snap_at(e, 0.5)).collect();
                        let best = router.one_to_many(&sn, &snaps, &profile, REFUGE_MAX_S).into_iter().flatten().map(|c| c.secs(SPEED)).fold(f32::MAX, f32::min);
                        if best < f32::MAX {
                            refuge = Some((best, "way"));
                        }
                    }
                }
            }
            if let Some(d) = waiting.nearest(&snap.map_or(stop.pos, |s| s.pos), REFUGE_MAX_S * SPEED / DETOUR) {
                let t = d * DETOUR / SPEED;
                if refuge.is_none_or(|r| t < r.0) {
                    refuge = Some((t, "waiting_room"));
                }
            }
            let (rs, rk) = refuge.map(|(t, k)| (format!("{t:.0}"), k)).unwrap_or_default();
            format!("{s},{},{},{},{},{},{},{class},{source},{rs},{rk}", stop.gtfs_id, stop.sloid, station.didok, station.name.replace([',', '"'], " "), stop.label.replace(',', " "), stop.modes)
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
