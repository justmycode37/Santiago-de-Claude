//! Joins the timetable to the walking network: stop snapping (`StopLink`),
//! precomputed footpaths (`Footpaths`), Swiss address register reader (`register`), and walk-end selection (`ends`).
use kante_core::{
    flat::Arr,
    geo::{project_on_segment, BBox, CellGrid, LatLon},
    *,
};
use kante_walk::{SnapOptions, WalkCost, WalkRouter};
use rayon::prelude::*;
use rustc_hash::{FxHashMap, FxHashSet};

macro_rules! cdef { ($v:vis $t:ty; $($n:ident = $e:expr),+ $(,)?) => { $($v const $n: $t = $e;)+ }; }

pub struct LinkOptions {
    pub max_transfer_s: f32,
}
impl Default for LinkOptions {
    fn default() -> Self {
        LinkOptions { max_transfer_s: 720.0 }
    }
}

const fn kind_bit(k: EdgeKind) -> u32 {
    1 << k as u8
}
pub(crate) const VERTICAL: u32 = kind_bit(EdgeKind::Steps) | kind_bit(EdgeKind::Escalator) | kind_bit(EdgeKind::Lift);

pub(crate) fn edge_way(g: &WalkGraph, e: u32) -> u32 {
    g.edge_way.get(e as usize).copied().unwrap_or(0)
}
pub(crate) fn dedup<T: Ord>(mut v: Vec<T>) -> Vec<T> {
    v.sort_unstable();
    v.dedup();
    v
}
fn nodes_bbox(nodes: &[LatLon], step: usize) -> BBox {
    let mut bb = BBox::empty();
    for p in nodes.iter().step_by(step) {
        bb.extend(p);
    }
    bb
}

struct IdGrid(CellGrid<u32>);
impl IdGrid {
    fn from_points(points: impl Iterator<Item = (u32, LatLon)>, cell: f32) -> Self {
        let mut g = CellGrid::new(cell as f64);
        for (i, p) in points.filter(|(_, p)| !p.is_none()) {
            g.insert(p.xy().0 as f64, p.xy().1 as f64, i);
        }
        IdGrid(g)
    }
    fn around_ll(&self, p: &LatLon, radius: f32, f: impl FnMut(u32)) {
        self.0.around(p.xy().0 as f64, p.xy().1 as f64, (radius * 1.03 + 1.0) as f64, f);
    }
}

fn project_on_edge(g: &WalkGraph, e: u32, p: &LatLon) -> (f32, LatLon, f32) {
    let (geom, mut best, mut total) = (g.edge_geom(e), (0.0f32, g.edge_geom(e)[0], f32::MAX), 0.0f32);
    for w in geom.windows(2) {
        let (seg, (t, d)) = (w[0].dist_m(&w[1]), project_on_segment(p, &w[0], &w[1]));
        if d < best.2 {
            best = (total + t * seg, w[0].lerp(&w[1], t), d);
        }
        total += seg;
    }
    if best.2 == f32::MAX {
        best.2 = geom[0].dist_m(p);
    }
    (if total > 0.0 { (best.0 / total).clamp(0.0, 1.0) } else { 0.0 }, best.1, best.2)
}

fn modes_compatible(stop_modes: u16, osm_modes: u8) -> bool {
    if osm_modes == 0 || stop_modes == 0 {
        return true;
    }
    let want = [
        (Mode::Bus.bit() | Mode::OnDemand.bit(), 1u8),
        (Mode::Tram.bit(), 10),
        (Mode::Rail.bit() | Mode::RackRail.bit(), 12),
        (Mode::Metro.bit(), 14),
        (Mode::Boat.bit(), 16),
        (Mode::Funicular.bit() | Mode::Cableway.bit() | Mode::Lift.bit(), 36),
    ]
    .into_iter()
    .fold(0u8, |w, (bits, mask)| if stop_modes & bits != 0 { w | mask } else { w });
    want == 0 || want & osm_modes != 0
}

fn label_matches(label: &str, refs: &[String]) -> bool {
    !label.is_empty()
        && label
            .split('/')
            .map(str::trim)
            .filter(|p| !p.is_empty())
            .any(|part| refs.iter().any(|r| r.eq_ignore_ascii_case(part)))
}

fn update_best(best: &mut Option<(u32, (u8, f32))>, pi: u32, key: (u8, f32)) {
    if best.is_none_or(|b| key.0 < b.1 .0 || (key.0 == b.1 .0 && key.1 < b.1 .1)) {
        *best = Some((pi, key));
    }
}

struct PlatformIndex<'a> {
    extract: &'a OsmExtract,
    graph: &'a WalkGraph,
    by_sloid: FxHashMap<&'a str, Vec<u32>>,
    by_edge: FxHashMap<u32, u32>,
    grid: IdGrid,
}
impl<'a> PlatformIndex<'a> {
    fn new(extract: &'a OsmExtract, graph: &'a WalkGraph) -> Self {
        let (mut by_sloid, mut by_edge) = (FxHashMap::<&str, Vec<u32>>::default(), FxHashMap::default());
        for (i, p) in extract.platforms.iter().enumerate() {
            if !p.sloid.is_empty() {
                by_sloid.entry(p.sloid.as_str()).or_default().push(i as u32);
            }
            by_edge.extend(p.edges.iter().map(|&e| (e, i as u32)));
        }
        PlatformIndex {
            extract,
            graph,
            by_sloid,
            by_edge,
            grid: IdGrid::from_points(extract.platforms.iter().enumerate().map(|(i, p)| (i as u32, p.pos)), 200.0),
        }
    }
    fn distance(&self, pi: u32, p: &LatLon) -> f32 {
        let pl = &self.extract.platforms[pi as usize];
        if pl.kind == PlatformKind::PlatformWay && !pl.edges.is_empty() {
            pl.edges.iter().map(|&e| project_on_edge(self.graph, e, p).2).fold(f32::MAX, f32::min)
        } else {
            pl.pos.dist_m(p)
        }
    }
    fn find(&self, stop: &Stop, didok: u32) -> Option<(u32, LinkMatch)> {
        if let Some((pi, _)) = self.by_sloid.get(stop.sloid.as_str()).and_then(|list| {
            list.iter()
                .filter_map(|&pi| {
                    Some((pi, (self.extract.platforms[pi as usize].kind as u8, self.distance(pi, &stop.pos))))
                        .filter(|x| x.1 .1 <= 150.0)
                })
                .min_by(|a, b| a.1 .0.cmp(&b.1 .0).then(a.1 .1.total_cmp(&b.1 .1)))
        }) {
            return Some((pi, LinkMatch::Sloid));
        }
        let railish = stop.modes & (Mode::Rail.bit() | Mode::RackRail.bit() | Mode::Metro.bit()) != 0;
        let (mut by_label, mut nearest, search) = (None, None, if railish { 420.0 } else { 90.0 });
        self.grid.around_ll(&stop.pos, search, |pi| {
            let pl = &self.extract.platforms[pi as usize];
            if !modes_compatible(stop.modes, pl.modes) || pl.pos.dist_m(&stop.pos) > search {
                return;
            }
            let (d, foreign) = (self.distance(pi, &stop.pos), pl.uic_ref != 0 && didok != 0 && pl.uic_ref != didok);
            let key = (pl.kind as u8, d);
            if label_matches(&stop.label, &pl.refs) {
                if d <= if foreign {
                    15.0
                } else if railish {
                    80.0
                } else {
                    60.0
                } {
                    update_best(&mut by_label, pi, key);
                }
            } else if pl.kind != PlatformKind::StopPosition
                && !foreign
                && d <= 20.0
                && (pl.refs.is_empty() || stop.label.is_empty())
            {
                update_best(&mut nearest, pi, key);
            }
        });
        by_label.map(|b| (b.0, LinkMatch::Label)).or(nearest.map(|b| (b.0, LinkMatch::Nearest)))
    }
}

struct Components {
    of_node: Vec<u32>,
    edges: Vec<u32>,
}
impl Components {
    fn new(g: &WalkGraph) -> Self {
        let mut dsu = kante_core::Dsu::new(g.nodes.len());
        for e in &g.edges {
            dsu.union(e.a, e.b);
        }
        let (of_node, mut edges) = (dsu.roots(), vec![0u32; g.nodes.len()]);
        for e in &g.edges {
            edges[of_node[e.a as usize] as usize] += 1;
        }
        Components { of_node, edges }
    }
    fn is_main(&self, g: &WalkGraph, edge: u32) -> bool {
        self.edges[self.of_node[g.edges[edge as usize].a as usize] as usize] >= 150
    }
}

fn standing_penalty(ed: &WalkEdge, on_rails: bool) -> f32 {
    let sw = ed.flags & EF_HAS_SIDEWALK != 0;
    match ed.kind {
        EdgeKind::Platform => {
            if on_rails {
                -6.0
            } else {
                -2.0
            }
        }
        EdgeKind::Sidewalk | EdgeKind::Footway | EdgeKind::Pedestrian | EdgeKind::Corridor => 0.0,
        EdgeKind::Path => 4.0,
        EdgeKind::Road => {
            if sw {
                5.0
            } else {
                9.0
            }
        }
        EdgeKind::RoadBusy => {
            if sw {
                8.0
            } else {
                14.0
            }
        }
        EdgeKind::Crossing => 12.0,
        EdgeKind::Steps | EdgeKind::Escalator | EdgeKind::Lift => 1e6,
    }
}

fn link_stop(stop: &Stop, didok: u32, idx: &PlatformIndex, comps: &Components, router: &WalkRouter) -> StopLink {
    let none = StopLink {
        matched: LinkMatch::None,
        snap: Snap { edge: NONE, frac: 0.0, pos: stop.pos, dist_m: 0.0 },
        level: LEVEL_NONE,
        osm_id: 0,
        osm_type: 0,
    };
    if stop.pos.is_none() {
        return none;
    }
    let (g, found) = (router.graph(), idx.find(stop, didok));
    let platform = found.map(|(pi, _)| &idx.extract.platforms[pi as usize]);
    let mk = |matched, snap: Snap, level| StopLink {
        matched,
        snap,
        level: if level != LEVEL_NONE { level } else { g.edges[snap.edge as usize].level_a },
        osm_id: platform.map_or(0, |p| p.osm_id),
        osm_type: platform.map_or(0, |p| p.osm_type),
    };
    if let Some(pl) = platform.filter(|pl| pl.kind == PlatformKind::PlatformWay && !pl.edges.is_empty()) {
        if let Some((edge, (frac, pos, dist_m))) = pl
            .edges
            .iter()
            .map(|&e| (e, project_on_edge(g, e, &stop.pos)))
            .min_by(|a, b| a.1 .2.total_cmp(&b.1 .2))
            .filter(|b| comps.is_main(g, b.0))
        {
            return mk(found.unwrap().1, Snap { edge, frac, pos, dist_m }, pl.level);
        }
    }
    let (level, node_pole) = (
        platform.map_or(LEVEL_NONE, |pl| pl.level),
        platform.filter(|pl| pl.kind == PlatformKind::PlatformNode).map(|pl| pl.pos),
    );
    let (lvl, on_rails) = (
        Some(if level == LEVEL_NONE { 0 } else { level }),
        stop.modes
            & (Mode::Rail.bit() | Mode::RackRail.bit() | Mode::Metro.bit() | Mode::Tram.bit() | Mode::Funicular.bit())
            != 0,
    );
    for (max_dist_m, level_filter) in [(30.0, lvl), (30.0, None), (80.0, lvl), (80.0, None), (200.0, None)] {
        let (opts, mut best) = (
            SnapOptions { max_dist_m, level: level_filter, profile: None, exclude_kinds: VERTICAL },
            None::<(f32, Snap)>,
        );
        for (pole, handicap) in
            std::iter::once((stop.pos, 0.0)).chain(node_pole.map(|p| (p, 0.3 * p.dist_m(&stop.pos))))
        {
            for snap in router.snap_candidates(pole, &opts, 24) {
                let (ed, d) = (&g.edges[snap.edge as usize], snap.dist_m);
                let foreign = ed.kind == EdgeKind::Platform
                    && idx
                        .by_edge
                        .get(&snap.edge)
                        .is_some_and(|&pi| !modes_compatible(stop.modes, idx.extract.platforms[pi as usize].modes));
                let score = handicap
                    + d
                    + 0.5 * (d - 10.0).max(0.0)
                    + if foreign { 8.0 } else { standing_penalty(ed, on_rails) }
                    + if comps.is_main(g, snap.edge) { 0.0 } else { 1000.0 };
                if best.is_none_or(|b| score < b.0) {
                    best = Some((score, snap));
                }
            }
        }
        if let Some((_, mut snap)) = best {
            snap.dist_m = snap.pos.dist_m(&stop.pos);
            return mk(found.map_or(LinkMatch::Nearest, |f| f.1), snap, level);
        }
    }
    none
}

fn footpaths(
    tt: &Timetable,
    router: &WalkRouter,
    links: &[FlatStopLink],
    profile: &WalkProfile,
    max_s: f32,
    better: Option<&Footpaths>,
) -> Footpaths {
    let (n, radius, pack) = (tt.stops.len(), max_s * profile.speed_mps, |v: f32| v.ceil().min(65535.0) as u16);
    let grid = IdGrid::from_points(tt.stops.iter().enumerate().map(|(i, s)| (i as u32, s.pos)), 300.0);
    let rows: Vec<Vec<(StopIdx, u16, u16)>> = (0..n as u32)
        .into_par_iter()
        .map(|s| {
            let stop = &tt.stops[s as usize];
            if stop.pos.is_none() {
                return Vec::new();
            }
            let mut near = Vec::new();
            grid.around_ll(&stop.pos, radius, |t| {
                if t != s && tt.stops[t as usize].pos.dist_m(&stop.pos) <= radius {
                    near.push(t);
                }
            });
            near.sort_unstable();
            let (mut out, mut reached, from, from_snap) =
                (Vec::new(), FxHashSet::default(), &links[s as usize], links[s as usize].snap());
            if from.matched != LinkMatch::None {
                let record = |reached: &mut FxHashSet<StopIdx>,
                              out: &mut Vec<(StopIdx, u16, u16)>,
                              t: StopIdx,
                              snap_d: f32,
                              c: WalkCost,
                              bound: Option<f32>| {
                    let var = c.var_m + from_snap.dist_m + snap_d;
                    if bound.is_some_and(|b| walk_secs(var, c.fix_s, profile.speed_mps) > b) {
                        return false;
                    }
                    reached.insert(t);
                    out.push((t, pack(var), pack(c.fix_s)));
                    true
                };
                let run_quick = |reached: &mut FxHashSet<StopIdx>,
                                 out: &mut Vec<(StopIdx, u16, u16)>,
                                 ids: &[StopIdx],
                                 limit: f32,
                                 bound: Option<f32>| {
                    if ids.is_empty() {
                        return;
                    }
                    let sub: Vec<Snap> = ids.iter().map(|&t| links[t as usize].snap()).collect();
                    for (j, r) in
                        router.quickest_many(&[(from_snap, 0.0, 0.0)], &sub, profile, limit).into_iter().enumerate()
                    {
                        if let Some((_, c)) = r {
                            record(reached, out, ids[j], sub[j].dist_m, c, bound);
                        }
                    }
                };
                let targets: Vec<StopIdx> =
                    near.iter().copied().filter(|&t| links[t as usize].matched != LinkMatch::None).collect();
                let snaps: Vec<Snap> = targets.iter().map(|&t| links[t as usize].snap()).collect();
                let left: Vec<StopIdx> = router
                    .one_to_many(&from_snap, &snaps, profile, max_s)
                    .into_iter()
                    .enumerate()
                    .filter_map(|(k, c)| {
                        (!c.is_some_and(|c| {
                            record(&mut reached, &mut out, targets[k], snaps[k].dist_m, c, Some(max_s))
                        }))
                        .then_some(targets[k])
                    })
                    .collect();
                run_quick(&mut reached, &mut out, &left, max_s, Some(max_s));
                let far: Vec<StopIdx> = near
                    .iter()
                    .copied()
                    .filter(|&t| {
                        !reached.contains(&t)
                            && links[t as usize].matched != LinkMatch::None
                            && tt.stops[t as usize].station == stop.station
                            && tt.stops[t as usize].pos.dist_m(&stop.pos) <= 450.0
                    })
                    .collect();
                run_quick(&mut reached, &mut out, &far, 3.0 * max_s, None);
            }
            for &t in near.iter().filter(|t| !reached.contains(t)) {
                let (other, d) = (&tt.stops[t as usize], tt.stops[t as usize].pos.dist_m(&stop.pos));
                let (same_station, unlinked) = (
                    other.station == stop.station,
                    from.matched == LinkMatch::None || links[t as usize].matched == LinkMatch::None,
                );
                if (same_station && d <= 450.0) || (unlinked && d <= 250.0) {
                    let (mut var, mut fix) = (d * 1.5 + 10.0, 0.0f32);
                    if let Some((v, f)) = better.and_then(|b| b.get(s, t)) {
                        (var, fix) = (var.max(v as f32), f as f32 + 2.0 * LIFT_S);
                    }
                    if same_station || walk_secs(var, fix, profile.speed_mps) <= max_s {
                        out.push((t, pack(var), pack(fix)));
                    }
                }
            }
            out.sort_unstable();
            out
        })
        .collect();
    let (mut off, mut edges) = (Vec::with_capacity(n + 1), Vec::with_capacity(rows.iter().map(Vec::len).sum()));
    for row in rows {
        off.push(edges.len() as u32);
        edges.extend(row.into_iter().map(|(to, var_m, fix_s)| FootpathEdge { to, var_m, fix_s }));
    }
    off.push(edges.len() as u32);
    Footpaths { off: off.into(), edges: edges.into(), derived: Default::default() }
}

fn compute_stop_links(tt: &Timetable, router: &WalkRouter, extract: &OsmExtract) -> Arr<FlatStopLink> {
    let (graph, bb) = (router.graph(), nodes_bbox(&router.graph().nodes, 16));
    let area = BBox {
        min: LatLon { lat: bb.min.lat - 20_000, lon: bb.min.lon - 30_000 },
        max: LatLon { lat: bb.max.lat + 20_000, lon: bb.max.lon + 30_000 },
    };
    let (idx, comps) = (PlatformIndex::new(extract, graph), Components::new(graph));
    let links: Vec<StopLink> = tt
        .stops
        .par_iter()
        .map(|stop| {
            let didok = tt.stations[stop.station as usize].didok;
            if !area.contains(&stop.pos) {
                return link_stop(&Stop { pos: LatLon::NONE, ..stop.clone() }, didok, &idx, &comps, router);
            }
            link_stop(stop, didok, &idx, &comps, router)
        })
        .collect();
    LinkData::pack_links(&links)
}

fn assemble_link_data(tt: &Timetable, router: &WalkRouter, links: Arr<FlatStopLink>, opts: &LinkOptions) -> LinkData {
    let graph = router.graph();
    let normal = footpaths(tt, router, &links, &WalkProfile::normal(DEFAULT_SPEED_MPS), opts.max_transfer_s, None);
    let step_free =
        footpaths(tt, router, &links, &WalkProfile::step_free(DEFAULT_SPEED_MPS), opts.max_transfer_s, Some(&normal));
    let few = Footpaths::merge_few(&normal, &step_free);
    LinkData {
        links,
        normal,
        step_free,
        few,
        graph: graph_fingerprint(graph),
        timetable: tt.stops_fingerprint(),
        walk_bbox: nodes_bbox(&graph.nodes, 64),
    }
}

pub fn link(tt: &Timetable, router: &WalkRouter, extract: &OsmExtract, opts: &LinkOptions) -> LinkData {
    assemble_link_data(tt, router, compute_stop_links(tt, router, extract), opts)
}

/// [`link`] taking `extract` by value so it is dropped before footpath routing begins.
pub fn link_from(tt: &Timetable, router: &WalkRouter, extract: OsmExtract, opts: &LinkOptions) -> LinkData {
    let fl = compute_stop_links(tt, router, &extract);
    drop(extract);
    assemble_link_data(tt, router, fl, opts)
}

/// Human-readable summary of how well the linking went, for the build log.
pub fn report(tt: &Timetable, data: &LinkData) -> String {
    let mut by = [0usize; 5];
    for l in data.links.iter() {
        by[l.matched as usize] += 1;
        if l.matched != LinkMatch::None && l.snap_dist_m > 25.0 {
            by[4] += 1;
        }
    }
    format!(
        "{} stops: {} by sloid, {} by label, {} by nearest edge, {} unlinked ({} > 25 m); footpaths {} normal / {} step-free",
        tt.stops.len(), by[1], by[2], by[3], by[0], by[4], data.normal.len(), data.step_free.len()
    )
}

/// Official Swiss building address register (swisstopo "Amtliches Gebäudeadressverzeichnis").
pub mod register {
    use anyhow::{bail, Context, Result};
    pub use kante_core::swiss::lv95_to_wgs84;
    use kante_core::{
        geo::{BBox, LatLon},
        swiss::{split_csv, LV95_E, LV95_N},
    };
    use std::{
        io::{BufRead, BufReader},
        path::Path,
    };

    #[derive(Clone, Copy, Debug)]
    pub struct Row<'a> {
        pub pos: LatLon,
        pub street: &'a str,
        pub number: &'a str,
        pub postcode: &'a str,
        pub locality: &'a str,
        pub municipality: &'a str,
        pub canton: &'a str,
    }
    pub const MIN_ADDRESSES: usize = 1_000_000;

    pub fn for_each(zip_path: &Path, bbox: Option<&BBox>, mut f: impl FnMut(&Row)) -> Result<usize> {
        let mut z = zip::ZipArchive::new(
            std::fs::File::open(zip_path).with_context(|| format!("open {}", zip_path.display()))?,
        )
        .with_context(|| format!("{} is not a zip file", zip_path.display()))?;
        let name = (0..z.len())
            .filter_map(|i| z.by_index(i).ok().and_then(|e| e.name().ok().map(|n| n.into_owned())))
            .find(|n| n.ends_with(".csv"))
            .context("no .csv in the register's zip")?;
        let mut lines = BufReader::with_capacity(1 << 20, z.by_name(&name)?).lines();
        let head = lines.next().context("empty register")??;
        let cols: Vec<&str> = head.trim_start_matches('\u{feff}').split(';').collect();
        let (opt, col) = (
            |c: &str| cols.iter().position(|x| *x == c),
            |c: &str| cols.iter().position(|x| *x == c).with_context(|| format!("register: no column {c}")),
        );
        let (status, number, east, north, street) =
            (col("ADR_STATUS")?, col("ADR_NUMBER")?, col("ADR_EASTING")?, col("ADR_NORTHING")?, col("STN_LABEL")?);
        let ((zip_label, com, canton), mut valid, mut r) =
            ((opt("ZIP_LABEL"), opt("COM_NAME"), opt("COM_CANTON")), 0usize, Vec::with_capacity(cols.len()));
        for line in lines {
            split_csv(&line?, b';', &mut r);
            if r.len() != cols.len() || r[status] != "real" || r[number].is_empty() {
                continue;
            }
            let (Ok(e), Ok(n)) = (r[east].trim().parse::<f64>(), r[north].trim().parse::<f64>()) else { continue };
            if !(LV95_E.contains(&e) && LV95_N.contains(&n)) {
                continue;
            }
            valid += 1;
            let pos = lv95_to_wgs84(e, n);
            if bbox.is_some_and(|b| !b.contains(&pos)) {
                continue;
            }
            let ((postcode, locality), get) =
                (zip_label.map_or(("", ""), |i| split_zip_label(&r[i])), |i: Option<usize>| {
                    i.map_or("", |i| r[i].trim())
                });
            f(&Row {
                pos,
                street: r[street].trim(),
                number: r[number].trim(),
                postcode,
                locality,
                municipality: get(com),
                canton: get(canton),
            });
        }
        if valid < MIN_ADDRESSES {
            bail!(
                "{}: only {valid} real addresses with coordinates in Switzerland; the file looks cut short or broken",
                zip_path.display()
            );
        }
        Ok(valid)
    }
    pub(crate) fn split_zip_label(s: &str) -> (&str, &str) {
        let s = s.trim();
        match s.split_once(' ') {
            Some((pc, loc)) if pc.len() == 4 && pc.bytes().all(|b| b.is_ascii_digit()) => (pc, loc.trim()),
            _ => ("", s),
        }
    }
}

/// Walk-end snapping, reachability, and polyline drawing on [`WalkRouter`].
pub mod ends {
    use super::{dedup, edge_way, VERTICAL};
    use kante_core::{geo::LatLon, walk::*};
    use kante_walk::{SnapOptions, WalkCost, WalkPath, WalkRouter};
    use rayon::prelude::*;

    cdef!(pub f32; OFF_GROUND_M = 40.0, GUESS_M = 20.0, MAINLAND_M = 1000.0);
    cdef!(usize; MAINLAND_WAYS = 2, PREFER_AT_MOST = 8);
    const NO_STEP: u32 = VERTICAL;

    #[derive(Clone, Copy, Debug)]
    pub struct Join {
        pub snap: Snap,
        pub extra_m: f32,
        pub pen_s: f32,
        pub unsure: bool,
        pub doubt: u8,
    }

    #[derive(Clone, Debug, Default)]
    pub struct End {
        pub pos: LatLon,
        pub joins: Vec<Join>,
        pub on_track: bool,
        pub heading: Option<kante_walk::Heading>,
    }

    fn on_ground(g: &WalkGraph, s: &Snap) -> bool {
        let f = g.edges[s.edge as usize].flags;
        f & EF_BRIDGE == 0 && (f & EF_TUNNEL == 0 || f & EF_COVERED != 0)
    }
    fn off_floor(g: &WalkGraph, s: &Snap) -> bool {
        !on_ground(g, s) && s.dist_m > 3.0
    }
    fn line_join(router: &WalkRouter, pos: LatLon, s: Snap, profile: &WalkProfile, off_pen: bool) -> Join {
        let (g, speed) = (router.graph(), profile.speed_mps.max(0.05));
        let floor = off_floor(g, &s);
        let doubt = if floor {
            2
        } else if s.dist_m > GUESS_M {
            1
        } else {
            0
        };
        let busy_pen = if g.edges[s.edge as usize].kind == EdgeKind::RoadBusy { s.dist_m * 0.5 / speed } else { 0.0 };
        let pen_s = busy_pen + if off_pen && floor { OFF_GROUND_M / speed } else { 0.0 };
        let _ = pos;
        Join { snap: s, extra_m: s.dist_m, pen_s, unsure: doubt > 0, doubt }
    }

    pub fn snap_point(router: &WalkRouter, pos: LatLon, profile: &WalkProfile) -> Option<Snap> {
        const NO_BUSY: u32 = NO_STEP | (1 << EdgeKind::RoadBusy as u8);
        for (max_dist_m, level, exclude_kinds, ground) in [
            (10.0, Some(0), NO_BUSY, true),
            (3.0, None, NO_BUSY, false),
            (60.0, Some(0), NO_BUSY, true),
            (250.0, Some(0), NO_STEP, true),
            (60.0, None, NO_BUSY, false),
            (250.0, None, NO_STEP, false),
        ] {
            let o = SnapOptions { max_dist_m, level, profile: Some(*profile), exclude_kinds };
            let s = if ground {
                router.snap_candidates(pos, &o, 8).into_iter().find(|s| on_ground(router.graph(), s))
            } else {
                router.snap(pos, &o)
            };
            if s.is_some() {
                return s;
            }
        }
        None
    }

    pub fn snap_main(router: &WalkRouter, pos: LatLon, profile: &WalkProfile) -> Option<Snap> {
        let base = SnapOptions {
            max_dist_m: 60.0,
            level: None,
            profile: Some(*profile),
            exclude_kinds: NO_STEP | (1 << EdgeKind::RoadBusy as u8),
        };
        router
            .snap(pos, &base)
            .or_else(|| router.snap(pos, &SnapOptions { max_dist_m: 250.0, exclude_kinds: NO_STEP, ..base }))
    }

    fn distinct_ways(g: &WalkGraph, cands: Vec<Snap>, ways: &mut Vec<u32>, limit: usize) -> Vec<Snap> {
        let mut out = Vec::new();
        for s in cands {
            if out.len() == limit {
                break;
            }
            let way = edge_way(g, s.edge);
            if way != 0 && ways.contains(&way) {
                continue;
            }
            ways.push(way);
            out.push(s);
        }
        out
    }

    pub fn point_candidates(router: &WalkRouter, pos: LatLon, profile: &WalkProfile) -> Vec<Snap> {
        let (g, mut out) = (router.graph(), Vec::<Snap>::new());
        let add = |s: Snap, out: &mut Vec<Snap>| {
            let way = g.edge_way.get(s.edge as usize).copied();
            if !out.iter().any(|o| {
                o.edge == s.edge || (o.pos.dist_m(&s.pos) < 1.0 && g.edge_way.get(o.edge as usize).copied() == way)
            }) {
                out.push(s);
            }
        };
        for s in [snap_main(router, pos, profile), snap_point(router, pos, profile)].into_iter().flatten() {
            add(s, &mut out);
        }
        let near = out.iter().map(|s| s.dist_m).fold(f32::INFINITY, f32::min);
        let opts = SnapOptions {
            max_dist_m: if near.is_finite() { (near + 20.0).max(40.0) } else { 40.0 },
            level: None,
            profile: Some(*profile),
            exclude_kinds: NO_STEP,
        };
        let mut ways: Vec<u32> = out.iter().filter_map(|s| g.edge_way.get(s.edge as usize).copied()).collect();
        for s in distinct_ways(g, router.snap_candidates(pos, &opts, 32), &mut ways, 6) {
            add(s, &mut out);
        }
        out
    }

    pub fn station_candidates(router: &WalkRouter, pos: LatLon, profile: &WalkProfile) -> Vec<Snap> {
        let opts = SnapOptions {
            max_dist_m: 120.0,
            level: Some(0),
            profile: Some(*profile),
            exclude_kinds: NO_STEP | (1 << EdgeKind::Platform as u8),
        };
        let mut out = distinct_ways(router.graph(), router.snap_candidates(pos, &opts, 32), &mut Vec::new(), 5);
        if out.is_empty() {
            out.extend(snap_main(router, pos, profile));
        }
        out
    }

    impl End {
        pub fn station(router: &WalkRouter, pos: LatLon, profile: &WalkProfile) -> End {
            let joins = station_candidates(router, pos, profile)
                .into_iter()
                .map(|s| line_join(router, pos, s, profile, false))
                .collect();
            End { pos, joins, ..Default::default() }.off_islands(router, profile)
        }
        pub fn off_islands(mut self, router: &WalkRouter, profile: &WalkProfile) -> End {
            let opts =
                SnapOptions { max_dist_m: MAINLAND_M, level: None, profile: Some(*profile), exclude_kinds: NO_STEP };
            if self.joins.is_empty() {
                let Some(s) = router.snap(self.pos, &opts) else { return self };
                self.joins.push(line_join(router, self.pos, s, profile, false));
            }
            if self.joins.iter().any(|j| !router.on_island(j.snap.edge)) {
                return self;
            }
            for s in
                distinct_ways(router.graph(), router.snap_mainland(self.pos, &opts, 16), &mut Vec::new(), MAINLAND_WAYS)
            {
                self.joins.push(line_join(router, self.pos, s, profile, false));
            }
            self
        }
        pub fn exact(pos: LatLon, snap: Option<Snap>) -> End {
            let joins = snap
                .map(|s| Join { snap: s, extra_m: s.dist_m, pen_s: 0.0, unsure: false, doubt: 0 })
                .into_iter()
                .collect();
            End { pos, joins, ..Default::default() }
        }
        pub fn stop(router: &WalkRouter, pos: LatLon, snap: Option<Snap>, on_track: bool) -> End {
            let mut end = End { on_track, ..End::exact(pos, snap) };
            if let (Some(j), false) = (end.joins.first_mut(), on_track) {
                j.doubt = u8::from(j.snap.dist_m > GUESS_M);
                j.unsure = j.doubt > 0;
            }
            end.off_islands(router, &WalkProfile::normal(DEFAULT_SPEED_MPS))
        }
        pub fn free(router: &WalkRouter, pos: LatLon, profile: &WalkProfile) -> End {
            End::exact(pos, snap_main(router, pos, profile)).off_islands(router, profile)
        }
        pub fn place(router: &WalkRouter, pos: LatLon, profile: &WalkProfile) -> End {
            let joins = point_candidates(router, pos, profile)
                .into_iter()
                .map(|s| line_join(router, pos, s, profile, true))
                .collect();
            End { pos, joins, ..Default::default() }.off_islands(router, profile)
        }
        fn doubts(&self) -> Vec<u8> {
            dedup(self.joins.iter().map(|j| j.doubt).collect())
        }
        fn up_to(&self, doubt: u8) -> End {
            End { joins: self.joins.iter().filter(|j| j.doubt <= doubt).copied().collect(), ..self.clone() }
        }
        pub fn sources(&self) -> Vec<(Snap, f32, f32)> {
            self.joins.iter().map(|j| (j.snap, j.extra_m, j.pen_s)).collect()
        }
    }

    pub fn reach_costs(
        router: &WalkRouter,
        end: &End,
        targets: &[Snap],
        profile: &WalkProfile,
        max_s: f32,
        limit_s: f32,
    ) -> Vec<Option<(WalkCost, usize)>> {
        let mut out: Vec<Option<(WalkCost, usize)>> = vec![None; targets.len()];
        for lv in end.doubts() {
            let left: Vec<usize> = (0..targets.len()).filter(|&i| out[i].is_none()).collect();
            if left.is_empty() {
                break;
            }
            let index: Vec<usize> = (0..end.joins.len()).filter(|&k| end.joins[k].doubt == lv).collect();
            let src: Vec<_> =
                index.iter().map(|&k| (end.joins[k].snap, end.joins[k].extra_m, end.joins[k].pen_s)).collect();
            for (j, r) in
                reach_from(router, &src, &left.iter().map(|&i| targets[i]).collect::<Vec<_>>(), profile, max_s, limit_s)
                    .into_iter()
                    .enumerate()
            {
                out[left[j]] = r.map(|(c, k)| (c, index[k]));
            }
        }
        out
    }

    fn preferred(src: &[(Snap, f32, f32)], doubt: &[u8]) -> Vec<usize> {
        let mut k: Vec<usize> = (0..src.len()).collect();
        k.sort_by(|&x, &y| doubt[x].cmp(&doubt[y]).then(src[x].1.total_cmp(&src[y].1)).then(x.cmp(&y)));
        dedup(
            k.chunk_by(|&x, &y| doubt[x] == doubt[y]).flat_map(|lv| lv.iter().take(PREFER_AT_MOST).copied()).collect(),
        )
    }

    fn reach_from(
        router: &WalkRouter,
        src: &[(Snap, f32, f32)],
        targets: &[Snap],
        profile: &WalkProfile,
        max_s: f32,
        limit_s: f32,
    ) -> Vec<Option<(WalkCost, usize)>> {
        let (speed, mut out, mut won_by) =
            (profile.speed_mps.max(0.05), vec![None; targets.len()], vec![None; targets.len()]);
        let with_target = |c: WalkCost, t: &Snap| WalkCost { var_m: c.var_m + t.dist_m, fix_s: c.fix_s };
        let within = |c: WalkCost| walk_secs(c.var_m, c.fix_s, speed).ceil() <= limit_s;
        for (i, (k, c, _)) in router
            .many_to_many_raw(src, targets, profile, max_s)
            .into_iter()
            .enumerate()
            .filter_map(|(i, r)| r.map(|r| (i, r)))
        {
            won_by[i] = Some(k);
            let c = with_target(c, &targets[i]);
            if within(c) {
                out[i] = Some((c, k));
            }
        }
        let left: Vec<usize> = (0..targets.len()).filter(|&i| out[i].is_none()).collect();
        if left.is_empty() {
            return out;
        }
        let sub: Vec<Snap> = left.iter().map(|&i| targets[i]).collect();
        let quick: Vec<(usize, WalkCost, usize)> = router
            .quickest_many(src, &sub, profile, limit_s)
            .into_iter()
            .enumerate()
            .filter_map(|(j, r)| {
                r.and_then(|(k, c)| Some(with_target(c, &sub[j])).filter(|&c| within(c)).map(|c| (left[j], c, k)))
            })
            .collect();
        let pref: Vec<usize> = quick.iter().map(|q| q.0).filter(|&i| won_by[i].is_some()).collect();
        let mut best: Vec<Option<(f32, WalkCost, usize)>> = vec![None; pref.len()];
        if !pref.is_empty() && src.len() > 1 {
            let ks = preferred(src, &vec![0; src.len()]);
            let runs: Vec<_> = ks
                .par_iter()
                .map(|&k| {
                    let idxs: Vec<usize> =
                        pref.iter().enumerate().filter(|&(_, &i)| won_by[i] != Some(k)).map(|(j, _)| j).collect();
                    let res = if idxs.is_empty() {
                        Vec::new()
                    } else {
                        router.many_to_many_raw(
                            &src[k..=k],
                            &idxs.iter().map(|&j| targets[pref[j]]).collect::<Vec<_>>(),
                            profile,
                            max_s,
                        )
                    };
                    (idxs, res)
                })
                .collect();
            for (k, (idxs, run)) in ks.into_iter().zip(runs) {
                for (j, (_, c, gen)) in idxs.into_iter().zip(run).filter_map(|(j, r)| r.map(|r| (j, r))) {
                    let c = with_target(c, &targets[pref[j]]);
                    if within(c) && best[j].is_none_or(|b| gen < b.0) {
                        best[j] = Some((gen, c, k));
                    }
                }
            }
        }
        for (i, c, k) in quick {
            out[i] = Some(pref.iter().position(|&p| p == i).and_then(|j| best[j]).map_or((c, k), |b| (b.1, b.2)));
        }
        out
    }

    #[derive(Clone, Debug)]
    pub struct Walk {
        pub from: Join,
        pub to: Join,
        pub path: WalkPath,
        pub secs: f32,
        pub dist_m: f32,
    }

    pub fn walk(router: &WalkRouter, a: &End, b: &End, profile: &WalkProfile) -> Option<Walk> {
        walk_within(router, a, b, profile, None)
    }

    fn walk_of(a: &End, b: &End, i: usize, j: usize, path: WalkPath, profile: &WalkProfile) -> Walk {
        let (from, to) = (a.joins[i], b.joins[j]);
        let extra = from.extra_m + to.extra_m;
        Walk {
            from,
            to,
            dist_m: path.dist_m + extra,
            secs: walk_secs(path.cost.var_m + extra, path.cost.fix_s, profile.speed_mps.max(0.05)),
            path,
        }
    }

    pub fn walk_within(
        router: &WalkRouter,
        a: &End,
        b: &End,
        profile: &WalkProfile,
        limit_s: Option<f32>,
    ) -> Option<Walk> {
        let (da, db) = (a.doubts(), b.doubts());
        let mut pairs: Vec<(u8, u8)> = da.iter().flat_map(|&x| db.iter().map(move |&y| (x, y))).collect();
        pairs.sort_by_key(|&(x, y)| (x.max(y), x + y, x));
        pairs.pop();
        for (x, y) in pairs {
            if let Some(w) = walk_ends(router, &a.up_to(x), &b.up_to(y), profile, limit_s)
                .filter(|w| limit_s.is_none_or(|l| w.secs.ceil() <= l.ceil() + 1e-3))
            {
                return Some(w);
            }
        }
        walk_ends(router, a, b, profile, limit_s)
    }

    fn walk_ends(router: &WalkRouter, a: &End, b: &End, profile: &WalkProfile, limit_s: Option<f32>) -> Option<Walk> {
        let (sa, sb) = (a.sources(), b.sources());
        let best = router
            .route_between_heading(&sa, &sb, profile, a.heading.as_ref())
            .map(|(i, j, path, _)| walk_of(a, b, i, j, path, profile));
        let quick =
            || router.quickest_between(&sa, &sb, profile).map(|(i, j, path, _)| walk_of(a, b, i, j, path, profile));
        let Some(limit) = limit_s else { return best.or_else(quick) };
        let within = |w: &Walk| w.secs.ceil() <= limit.ceil() + 1e-3;
        if best.as_ref().is_some_and(within) {
            return best;
        }
        let quickest = quick();
        if !quickest.as_ref().is_some_and(within) {
            return quickest.or(best);
        }
        let mut pick: Option<(f32, Walk)> = None;
        if sa.len() * sb.len() > 1 {
            let (pa, pb) = (
                preferred(&sa, &a.joins.iter().map(|j| j.doubt).collect::<Vec<_>>()),
                preferred(&sb, &b.joins.iter().map(|j| j.doubt).collect::<Vec<_>>()),
            );
            for (&i, &j) in pa.iter().flat_map(|i| pb.iter().map(move |j| (i, j))) {
                if let Some((_, _, path, gen)) =
                    router.route_between_heading(&sa[i..=i], &sb[j..=j], profile, a.heading.as_ref())
                {
                    let w = walk_of(a, b, i, j, path, profile);
                    if within(&w) && pick.as_ref().is_none_or(|p| gen < p.0) {
                        pick = Some((gen, w));
                    }
                }
            }
        }
        pick.map(|p| p.1).or(quickest)
    }

    #[derive(Clone, Debug)]
    pub struct Drawn {
        pub geometry: Vec<LatLon>,
        pub levels: Vec<Level2>,
        pub head: u32,
        pub path_end: u32,
        pub approx_start: Option<u32>,
        pub approx_end: Option<u32>,
        pub step_free: bool,
    }

    pub fn draw(a: &End, b: &End, w: &Walk) -> Drawn {
        let p = &w.path;
        let (lv0, lv1) =
            (p.levels.first().copied().unwrap_or(LEVEL_NONE), p.levels.last().copied().unwrap_or(LEVEL_NONE));
        let head: Vec<LatLon> = if w.from.snap.dist_m > 1.5 && !a.on_track { vec![a.pos] } else { Vec::new() };
        let tail: Vec<LatLon> = if w.to.snap.dist_m > 1.5 && !b.on_track { vec![b.pos] } else { Vec::new() };
        let (n_head, mut levels, mut geometry) = (head.len() as u32, vec![lv0; head.len()], head);
        geometry.extend_from_slice(&p.geometry);
        levels.extend_from_slice(&p.levels);
        let path_end = geometry.len() as u32 - 1;
        geometry.extend(tail);
        levels.extend(std::iter::repeat_n(lv1, geometry.len() - 1 - path_end as usize));
        let guess = |j: &Join, e: &End| j.unsure || (j.snap.dist_m > GUESS_M && !e.on_track);
        let (approx_start, approx_end) = (
            (n_head > 0 && guess(&w.from, a)).then_some(n_head),
            (geometry.len() - 1 > path_end as usize && guess(&w.to, b)).then_some(path_end),
        );
        let step_free = p.stairs_up == 0
            && p.stairs_down == 0
            && p.escalators == 0
            && p.unmapped_level_changes == 0
            && !w.from.unsure
            && !w.to.unsure
            && approx_start.is_none()
            && approx_end.is_none();
        Drawn { geometry, levels, head: n_head, path_end, approx_start, approx_end, step_free }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::Arc;

    fn pt(x: f32, y: f32) -> LatLon {
        LatLon::from_xy(x, y)
    }

    #[test]
    fn stop_linking_footpaths_and_walk_ends() {
        let mut g = WalkGraph { names: [""].into_iter().collect(), ..Default::default() };
        // Build a 160-edge main component along y=0 so Components::is_main passes.
        for i in 0..=160 {
            g.nodes.push(pt(i as f32 * 5.0, 0.0));
            g.node_flags.push(0);
        }
        for i in 0..160u32 {
            let geom_off = g.geom.len() as u32;
            g.geom.push(g.nodes[i as usize]);
            g.geom.push(g.nodes[i as usize + 1]);
            g.edges.push(WalkEdge {
                a: i,
                b: i + 1,
                geom_off,
                name: 0,
                flags: 0,
                len_dm: 50,
                kind: EdgeKind::Footway,
                level_a: 0,
                level_b: 0,
                steps: 0,
            });
            g.edge_way.push(1);
        }
        let router = WalkRouter::new(Arc::new(g));
        let mut tt = Timetable {
            stops: vec![
                Stop {
                    gtfs_id: "s0".into(),
                    sloid: "ch:1:sloid:1:0:1".into(),
                    station: 0,
                    pos: pt(10.0, 1.0),
                    label: "1".into(),
                    sectors: String::new(),
                    precision: Precision::Edge,
                    compass: -1,
                    access: QuayAccess::Autonomous,
                    modes: Mode::Bus.bit(),
                },
                Stop {
                    gtfs_id: "s1".into(),
                    sloid: "ch:1:sloid:1:0:2".into(),
                    station: 0,
                    pos: pt(110.0, 1.0),
                    label: "2".into(),
                    sectors: String::new(),
                    precision: Precision::Edge,
                    compass: -1,
                    access: QuayAccess::Autonomous,
                    modes: Mode::Bus.bit(),
                },
            ],
            stations: vec![Station {
                gtfs_id: "st0".into(),
                name: "Test".into(),
                pos: pt(60.0, 0.0),
                didok: 8500001,
                stops: vec![0, 1],
                weight: 10,
                modes: Mode::Bus.bit(),
            }],
            ..Default::default()
        };
        tt.stop_pattern_off = vec![0, 0, 0].into();
        let extract = OsmExtract {
            platforms: vec![OsmPlatform {
                kind: PlatformKind::PlatformNode,
                osm_type: 0,
                osm_id: 42,
                pos: pt(10.0, 0.5),
                level: 0,
                refs: vec!["1".into()],
                name: "Test".into(),
                sloid: "ch:1:sloid:1:0:1".into(),
                uic_ref: 8500001,
                modes: 1,
                edges: vec![],
            }],
        };
        let data = link(&tt, &router, &extract, &LinkOptions::default());
        assert_eq!(data.links[0].matched, LinkMatch::Sloid);
        assert_eq!(data.links[1].matched, LinkMatch::Nearest);
        let (var_m, _) = data.normal.get(0, 1).unwrap();
        assert!((98..=108).contains(&var_m), "var_m={var_m}");
        assert!(report(&tt, &data).contains("2 stops"));

        let prof = WalkProfile::normal(DEFAULT_SPEED_MPS);
        let a = ends::End::place(&router, pt(10.0, 4.0), &prof);
        let b = ends::End::place(&router, pt(110.0, 4.0), &prof);
        let w = ends::walk(&router, &a, &b, &prof).unwrap();
        let drawn = ends::draw(&a, &b, &w);
        assert!(drawn.step_free && drawn.geometry.len() >= 4 && (w.dist_m - 108.0).abs() < 3.0);
        assert_eq!(register::split_zip_label("3000 Bern"), ("3000", "Bern"));
        assert_eq!(register::split_zip_label("Bern"), ("", "Bern"));
    }
}
