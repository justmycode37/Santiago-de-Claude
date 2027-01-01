//! Joins the timetable to the walking network: stop snapping (`StopLink`), side-of-road (`SideInfo`),
//! precomputed footpaths (`Footpaths`), building doors (`doors`, `register`), and walk-end selection (`ends`).
use kante_core::{
    flat::{Arr, Strs},
    geo::{planar, project_on_segment, BBox, CellGrid, LatLon},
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
pub(crate) fn is_apart(g: &WalkGraph, e: u32) -> bool {
    g.attrs.fits(g) && g.attrs.edge(e) & EA_SIDEWALK_SEPARATE != 0 && g.edges[e as usize].flags & EF_HAS_SIDEWALK == 0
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
pub(crate) struct IdGrid(pub(crate) CellGrid<u32>);
impl IdGrid {
    pub(crate) fn new(cell: f64) -> Self {
        IdGrid(CellGrid::new(cell))
    }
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
    pub(crate) fn insert_box(&mut self, i: u32, [x0, y0, x1, y1]: [f32; 4]) {
        let (x0, y0, x1, y1) = (x0 as f64, y0 as f64, x1 as f64, y1 as f64);
        if self.0.box_cell_count(x0, y0, x1, y1) <= 2500 {
            self.0.insert_box(x0, y0, x1, y1, i);
        }
    }
    pub(crate) fn around_xy(&self, x: f32, y: f32, r: f32, out: &mut Vec<u32>) {
        out.clear();
        self.0.around(x as f64, y as f64, r as f64, |i| out.push(i));
        out.sort_unstable();
        out.dedup();
    }
    pub(crate) fn near_seg(&self, p: (f32, f32), q: (f32, f32), out: &mut Vec<u32>) {
        self.around_xy((p.0 + q.0) / 2.0, (p.1 + q.1) / 2.0, planar::dist(p, q) / 2.0 + 1.0, out);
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
#[derive(Clone, Copy)]
struct Seg {
    cw: u32,
    kind: CarriagewayKind,
    name: u32,
    a: (f32, f32),
    b: (f32, f32),
}
#[derive(Clone, Copy)]
struct Proj {
    cw: u32,
    name: u32,
    dist: f32,
    bearing: f32,
    left: bool,
    inside: bool,
    at: (f32, f32),
}
impl Proj {
    fn side_bearing(&self) -> f32 {
        (self.bearing + if self.left { 270.0 } else { 90.0 }).rem_euclid(360.0)
    }
}
fn project(p: (f32, f32), s: &Seg) -> Proj {
    let raw = planar::seg_param(p, s.a, s.b);
    let at = planar::lerp(s.a, s.b, raw.clamp(0.0, 1.0));
    let bearing = (s.b.0 - s.a.0).atan2(s.b.1 - s.a.1).to_degrees().rem_euclid(360.0);
    Proj {
        cw: s.cw,
        name: s.name,
        dist: planar::dist(p, at),
        bearing,
        left: planar::orient(s.a, s.b, p) > 0.0,
        inside: raw > 0.0 && raw < 1.0,
        at,
    }
}
fn angle_between(a: f32, b: f32) -> f32 {
    let d = (a - b).rem_euclid(360.0);
    d.min(360.0 - d)
}
struct Lines<'a> {
    extract: &'a OsmExtract,
    map: CellGrid<(u32, u16)>,
}
impl<'a> Lines<'a> {
    fn cells_around(c: (i32, i32)) -> impl Iterator<Item = (i32, i32)> {
        (-2..=2).flat_map(move |dx| (-2..=2).map(move |dy| (c.0 + dx, c.1 + dy)))
    }
    fn new(extract: &'a OsmExtract, stops: &[Stop]) -> Self {
        let mut map = CellGrid::new(64.0);
        let wanted: FxHashSet<(i32, i32)> = stops
            .iter()
            .filter(|s| !s.pos.is_none())
            .flat_map(|s| Self::cells_around(map.cell_of(s.pos.xy().0 as f64, s.pos.xy().1 as f64)))
            .collect();
        for (k, v) in extract
            .carriageways
            .par_iter()
            .enumerate()
            .map(|(ci, cw)| {
                let mut out = Vec::new();
                for (si, w) in extract.carriageway_geom
                    [cw.geom_off as usize..cw.geom_off as usize + cw.geom_len as usize]
                    .windows(2)
                    .enumerate()
                {
                    let ((ax, ay), (bx, by)) = (w[0].xy(), w[1].xy());
                    seg_cells(map.size(), (ax as f64, ay as f64), (bx as f64, by as f64), |c| {
                        if wanted.contains(&c) {
                            out.push((c, (ci as u32, si as u16)));
                        }
                    });
                }
                out
            })
            .collect::<Vec<_>>()
            .into_iter()
            .flatten()
        {
            map.push(k, v);
        }
        Lines { extract, map }
    }
    fn around(&self, p: &LatLon) -> (LocalFrame, Vec<Seg>) {
        let (frame, mut out, mut seen) = (LocalFrame::new(*p), Vec::new(), FxHashSet::default());
        if p.is_none() {
            return (frame, out);
        }
        for cell in Self::cells_around(self.map.cell_of(p.xy().0 as f64, p.xy().1 as f64)) {
            for &(ci, si) in self.map.cell(cell).iter().filter(|k| seen.insert(**k)) {
                let cw = &self.extract.carriageways[ci as usize];
                let g = &self.extract.carriageway_geom[cw.geom_off as usize + si as usize..];
                out.push(Seg { cw: ci, kind: cw.kind, name: cw.name, a: frame.xy32(g[0]), b: frame.xy32(g[1]) });
            }
        }
        (frame, out)
    }
}
fn seg_cells(size: f64, a: (f64, f64), b: (f64, f64), mut f: impl FnMut((i32, i32))) {
    let cell = |x: f64, y: f64| kante_core::geo::grid::cell_of(size, x, y);
    let ((x0, y0), (x1, y1)) = (cell(a.0.min(b.0), a.1.min(b.1)), cell(a.0.max(b.0), a.1.max(b.1)));
    let whole_box = (x1 as i64 - x0 as i64) * (y1 as i64 - y0 as i64) <= 400;
    for cx in x0..=x1 {
        let (r0, r1) = if whole_box {
            (y0, y1)
        } else {
            let y_at = |x: f64| a.1 + (b.1 - a.1) * (x - a.0) / (b.0 - a.0);
            let (l, r) = ((cx as f64 * size).max(a.0.min(b.0)), ((cx + 1) as f64 * size).min(a.0.max(b.0)));
            let (ya, yb) = (y_at(l), y_at(r));
            (cell(l, ya.min(yb)).1.max(y0), cell(l, ya.max(yb)).1.min(y1))
        };
        for cy in r0..=r1 {
            f((cx, cy));
        }
    }
}
fn crossing_penalty(segs: &[Seg], p: (f32, f32), q: (f32, f32), in_street: bool) -> f32 {
    let len = planar::dist(p, q);
    if len < 2.0 {
        return 0.0;
    }
    segs.iter()
        .filter(|s| planar::hit(p, q, s.a, s.b).is_some_and(|t| t * len > 1.5 && (1.0 - t) * len > 0.5))
        .map(|s| match s.kind {
            CarriagewayKind::Road if in_street => 0.0,
            CarriagewayKind::Road => 25.0,
            CarriagewayKind::TramTrack => 30.0,
            CarriagewayKind::RailTrack => 60.0,
        })
        .fold(0.0f32, f32::max)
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
fn no_side() -> SideInfo {
    SideInfo { side: 255, ref_kind: 255, line_bearing: -1, ..Default::default() }
}
fn link_stop(
    stop: &Stop,
    didok: u32,
    idx: &PlatformIndex,
    comps: &Components,
    router: &WalkRouter,
    (frame, segs): &(LocalFrame, Vec<Seg>),
) -> StopLink {
    let none = StopLink {
        matched: LinkMatch::None,
        snap: Snap { edge: NONE, frac: 0.0, pos: stop.pos, dist_m: 0.0 },
        level: LEVEL_NONE,
        osm_id: 0,
        osm_type: 0,
        side: no_side(),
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
        side: no_side(),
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
            let (at, in_street) = (
                frame.xy32(pole),
                segs.iter().any(|s| s.kind == CarriagewayKind::TramTrack && project(frame.xy32(pole), s).dist <= 2.0),
            );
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
                    + crossing_penalty(segs, at, frame.xy32(snap.pos), in_street)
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
fn in_tunnel(router: &WalkRouter, at: LatLon) -> bool {
    let c = router.snap_candidates(
        at,
        &SnapOptions {
            max_dist_m: 1.0,
            level: None,
            profile: None,
            exclude_kinds: !(kind_bit(EdgeKind::Road) | kind_bit(EdgeKind::RoadBusy)),
        },
        4,
    );
    !c.is_empty() && c.iter().all(|s| router.graph().edges[s.edge as usize].flags & EF_TUNNEL != 0)
}
fn side_of(
    stop: &Stop,
    link: &StopLink,
    lines: &Lines,
    router: &WalkRouter,
    (frame, segs): &(LocalFrame, Vec<Seg>),
) -> SideInfo {
    let (tram, rail, road) = (
        stop.modes & Mode::Tram.bit() != 0,
        stop.modes & (Mode::Rail.bit() | Mode::RackRail.bit() | Mode::Metro.bit() | Mode::Funicular.bit()) != 0,
        stop.modes & (Mode::Bus.bit() | Mode::OnDemand.bit()) != 0,
    );
    if stop.pos.is_none() || !(tram || rail || road) {
        return no_side();
    }
    let (g, reg, identified) =
        (router.graph(), frame.xy32(stop.pos), matches!(link.matched, LinkMatch::Sloid | LinkMatch::Label));
    let beside = link.matched == LinkMatch::Nearest
        && link.osm_id != 0
        && stop.precision == Precision::Edge
        && link.snap.dist_m <= 12.0;
    let on_foot = link.matched != LinkMatch::None
        && !matches!(g.edges[link.snap.edge as usize].kind, EdgeKind::Road | EdgeKind::RoadBusy | EdgeKind::Crossing);
    let stand = (on_foot && link.snap.dist_m <= 30.0 && (identified || beside)).then(|| frame.xy32(link.snap.pos));
    let nearest = |k: CarriagewayKind, p: (f32, f32)| -> Vec<Proj> {
        let mut per = FxHashMap::<u32, Proj>::default();
        for pr in segs.iter().filter(|s| s.kind == k).map(|s| project(p, s)) {
            per.entry(pr.cw)
                .and_modify(|e| {
                    if pr.dist < e.dist {
                        *e = pr;
                    }
                })
                .or_insert(pr);
        }
        let mut v: Vec<Proj> = per.into_values().collect();
        v.sort_by(|a, b| a.dist.total_cmp(&b.dist));
        v
    };
    let on = |cw: u32, p: (f32, f32)| {
        segs.iter().filter(|s| s.cw == cw).map(|s| project(p, s)).min_by(|a, b| a.dist.total_cmp(&b.dist))
    };
    let reference = |cw: u32| -> Option<((f32, f32), Proj)> {
        let pr = on(cw, reg).filter(|p| p.dist >= 2.0).map(|p| (reg, p));
        let ps = stand.and_then(|s| on(cw, s).filter(|p| p.dist >= 1.0 && p.dist <= 30.0).map(|p| (s, p)));
        if identified {
            ps.or(pr)
        } else {
            pr.or(ps)
        }
    };
    let whole_street = |name: u32, point: (f32, f32), bearing: f32| {
        nearest(CarriagewayKind::Road, point)
            .iter()
            .filter(|p| p.name == name && p.dist <= 40.0)
            .all(|p| p.dist >= 1.0 && angle_between(p.side_bearing(), bearing) <= 60.0)
    };
    let named_road = |p: (f32, f32), min_d: f32| {
        nearest(CarriagewayKind::Road, p).into_iter().find(|x| x.name != 0 && x.dist <= 25.0 && x.dist >= min_d)
    };
    let name_of = |i: u32| lines.extract.carriageway_names[i as usize].clone();
    let order: &[(CarriagewayKind, f32)] = if rail {
        &[(CarriagewayKind::RailTrack, 25.0), (CarriagewayKind::TramTrack, 15.0)]
    } else if tram {
        &[(CarriagewayKind::TramTrack, if road { 12.0 } else { 15.0 }), (CarriagewayKind::Road, 30.0)]
    } else {
        &[(CarriagewayKind::Road, 30.0)]
    };
    for &(k, limit) in order {
        let cands: Vec<Proj> = nearest(k, reg).into_iter().filter(|p| p.dist <= limit).collect();
        if cands.is_empty() {
            continue;
        }
        let line = if k == CarriagewayKind::Road {
            cands.iter().take(4).find(|p| !in_tunnel(router, frame.ll32(p.at))).copied().unwrap_or(cands[0])
        } else {
            cands[0]
        };
        let mut info = SideInfo {
            street: String::new(),
            place: named_road(reg, 0.0).map_or_else(String::new, |p| name_of(p.name)),
            side: 255,
            ref_kind: k as u8,
            dist_m: line.dist,
            line_bearing: (line.bearing % 180.0) as i16,
        };
        let Some((point, mut pr)) = reference(line.cw) else {
            if k == CarriagewayKind::Road && line.name != 0 {
                info.street = name_of(line.name);
            }
            return info;
        };
        if k == CarriagewayKind::Road {
            if pr.name == 0 {
                if let Some(n) = named_road(point, 1.0) {
                    pr = n;
                }
            }
            if pr.name != 0 && whole_street(pr.name, point, pr.side_bearing()) {
                info.street = name_of(pr.name);
            }
        } else {
            let reach = if k == CarriagewayKind::TramTrack { 12.0 } else { 20.0 };
            if nearest(k, point).iter().any(|o| {
                o.cw != pr.cw
                    && o.inside
                    && o.dist >= 1.0
                    && o.dist <= reach
                    && angle_between(o.side_bearing(), pr.side_bearing()) > 120.0
            }) {
                return SideInfo { dist_m: pr.dist, ..info };
            }
            if let Some(n) = (k == CarriagewayKind::TramTrack)
                .then(|| named_road(point, 0.0))
                .flatten()
                .filter(|n| whole_street(n.name, point, pr.side_bearing()))
            {
                info.street = name_of(n.name);
            }
        }
        return SideInfo {
            side: (((pr.side_bearing() + 22.5) / 45.0) as usize % 8) as u8,
            dist_m: pr.dist,
            line_bearing: (pr.bearing % 180.0) as i16,
            ..info
        };
    }
    no_side()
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
fn compute_stop_links(tt: &Timetable, router: &WalkRouter, extract: &OsmExtract) -> (Arr<FlatStopLink>, Strs) {
    let (graph, bb) = (router.graph(), nodes_bbox(&router.graph().nodes, 16));
    let area = BBox {
        min: LatLon { lat: bb.min.lat - 20_000, lon: bb.min.lon - 30_000 },
        max: LatLon { lat: bb.max.lat + 20_000, lon: bb.max.lon + 30_000 },
    };
    let (idx, comps, lines) =
        (PlatformIndex::new(extract, graph), Components::new(graph), Lines::new(extract, &tt.stops));
    let links: Vec<StopLink> = tt
        .stops
        .par_iter()
        .map(|stop| {
            let didok = tt.stations[stop.station as usize].didok;
            if !area.contains(&stop.pos) {
                return link_stop(
                    &Stop { pos: LatLon::NONE, ..stop.clone() },
                    didok,
                    &idx,
                    &comps,
                    router,
                    &(LocalFrame::new(stop.pos), Vec::new()),
                );
            }
            let segs = lines.around(&stop.pos);
            let mut l = link_stop(stop, didok, &idx, &comps, router, &segs);
            l.side = side_of(stop, &l, &lines, router, &segs);
            l
        })
        .collect();
    LinkData::pack_links(&links)
}
fn assemble_link_data(
    tt: &Timetable,
    router: &WalkRouter,
    flat_links: Arr<FlatStopLink>,
    side_strings: Strs,
    opts: &LinkOptions,
) -> LinkData {
    let graph = router.graph();
    let normal = footpaths(tt, router, &flat_links, &WalkProfile::normal(DEFAULT_SPEED_MPS), opts.max_transfer_s, None);
    let step_free = footpaths(
        tt,
        router,
        &flat_links,
        &WalkProfile::step_free(DEFAULT_SPEED_MPS),
        opts.max_transfer_s,
        Some(&normal),
    );
    let few = Footpaths::merge_few(&normal, &step_free);
    LinkData {
        links: flat_links,
        side_strings,
        normal,
        step_free,
        few,
        graph: graph_fingerprint(graph),
        timetable: tt.stops_fingerprint(),
        slopes: slopes_fingerprint(&graph.slopes),
        walk_bbox: nodes_bbox(&graph.nodes, 64),
    }
}
pub fn link(tt: &Timetable, router: &WalkRouter, extract: &OsmExtract, opts: &LinkOptions) -> LinkData {
    let (fl, ss) = compute_stop_links(tt, router, extract);
    assemble_link_data(tt, router, fl, ss, opts)
}

/// [`link`] taking `extract` by value so it is dropped before footpath routing begins.
pub fn link_from(tt: &Timetable, router: &WalkRouter, extract: OsmExtract, opts: &LinkOptions) -> LinkData {
    let (fl, ss) = compute_stop_links(tt, router, &extract);
    drop(extract);
    assemble_link_data(tt, router, fl, ss, opts)
}

/// Human-readable summary of how well the linking went, for the build log.
pub fn report(tt: &Timetable, data: &LinkData) -> String {
    use std::fmt::Write;
    let (mut by, mut none_mode, mut modes) =
        ([0usize; 6], [0usize; 6], Mode::ALL.iter().map(|m| (*m, [0; 6])).collect::<Vec<_>>());
    for (stop, l) in tt.stops.iter().zip(data.links.iter()) {
        let (m, far, side) = (
            l.matched as usize,
            (l.matched != LinkMatch::None && l.snap_dist_m > 25.0) as usize,
            (l.side_side <= 7) as usize,
        );
        let row = modes.iter_mut().find(|(k, _)| stop.modes & k.bit() != 0).map_or(&mut none_mode, |(_, r)| r);
        for dst in [&mut by, row] {
            (dst[m], dst[4], dst[5]) = (dst[m] + 1, dst[4] + far, dst[5] + side);
        }
    }
    let mut out = format!(
        "{} stops: {} by sloid, {} by label, {} by nearest edge, {} unlinked; {} snapped more than 25 m away; {} with a side of road; footpaths {} normal / {} step-free\n\
         \x20 {:<10} {:>7} {:>7} {:>8} {:>9} {:>6} {:>7}",
        tt.stops.len(), by[1], by[2], by[3], by[0], by[4], by[5], data.normal.len(), data.step_free.len(), "mode", "sloid", "label", "nearest", "unlinked", ">25 m", "side"
    );
    for (name, r) in modes
        .iter()
        .map(|(m, r)| (m.as_str(), r))
        .chain(std::iter::once(("(no line)", &none_mode)))
        .filter(|(_, r)| r.iter().sum::<usize>() > 0)
    {
        let _ = write!(out, "\n  {name:<10} {:>7} {:>7} {:>8} {:>9} {:>6} {:>7}", r[1], r[2], r[3], r[0], r[4], r[5]);
    }
    let mut busiest: Vec<usize> = (0..tt.stations.len()).collect();
    busiest.sort_by_key(|&i| std::cmp::Reverse(tt.stations[i].weight));
    let lines: Vec<String> = busiest
        .iter()
        .take(30)
        .flat_map(|&i| {
            let st = &tt.stations[i];
            st.stops.iter().filter_map(move |&s| {
                let (stop, l) = (&tt.stops[s as usize], &data.links[s as usize]);
                if l.matched == LinkMatch::None {
                    Some(format!("{} [{}]: unlinked", st.name, stop.label))
                } else if l.snap_dist_m > 25.0 {
                    Some(format!("{} [{}]: {:.0} m ({:?})", st.name, stop.label, l.snap_dist_m, l.matched))
                } else {
                    None
                }
            })
        })
        .collect();
    let _ = write!(
        out,
        "\n  30 busiest stations: {} stops unlinked or more than 25 m from their registry point{}",
        lines.len(),
        if lines.is_empty() { "" } else { ":" }
    );
    for l in lines {
        let _ = write!(out, "\n    {l}");
    }
    out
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
    #[derive(Clone, Debug)]
    pub struct Address {
        pub pos: LatLon,
        pub label: String,
    }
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
    pub fn read(zip_path: &Path, bbox: Option<&BBox>) -> Result<Vec<Address>> {
        let mut out = Vec::new();
        for_each(zip_path, bbox, |r| {
            out.push(Address { pos: r.pos, label: format!("{} {}", r.street, r.number).trim().to_string() })
        })?;
        Ok(out)
    }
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

/// Buildings and their doors: built once ([`build`] → [`Doors`]) and looked up at query time ([`DoorIndex`]).
pub mod doors {
    use crate::{dedup, is_apart, register::Address, IdGrid, VERTICAL};
    use kante_core::{
        geo::{grid::FrozenGrid, planar, LatLon},
        walk::*,
    };
    use kante_osm::buildings::{BuildingsRaw, EntranceRaw};
    use kante_walk::{SnapOptions, WalkRouter};
    use rayon::prelude::*;
    use rustc_hash::FxHashMap;
    const CELL: f64 = 50.0;
    const MAX_ATTACH: usize = 3;
    cdef!(pub f32; DETOUR_FACTOR = 4.0, WALL_M = 200.0);
    const ATTACH_MAX_M: f32 = 80.0;
    pub(crate) type P = (f32, f32);
    pub(crate) const NO_STEP: u32 = VERTICAL;
    pub fn line_weight_m(dist_m: f32, busy_road: bool, wall: bool) -> f32 {
        dist_m * if busy_road { DETOUR_FACTOR } else { 1.0 } * if wall { DETOUR_FACTOR } else { 1.0 }
            + if wall { WALL_M } else { 0.0 }
    }
    pub fn line_weight_crossing_m(dist_m: f32, busy_road: bool, wall: bool, crosses: Option<bool>) -> f32 {
        let w = line_weight_m(dist_m, busy_road, wall);
        match crosses {
            Some(true) if !busy_road => w * 2.0,
            Some(false) if !busy_road => w * 1.5,
            _ => w,
        }
    }
    pub fn crosses_carriageway(router: &WalkRouter, p: LatLon, q: LatLon, target: u32) -> Option<bool> {
        if !kante_walk::rules::is_on(kante_walk::rules::LINES) || p.dist_m(&q) < 1.0 {
            return None;
        }
        let (len, mut bb) = (p.dist_m(&q), kante_core::geo::BBox::empty());
        for pt in [p, q] {
            bb.extend(&pt);
        }
        let ((pp, qq), way, mut found) = ((p.xy(), q.xy()), router.edge_way(target), None);
        for e in router.edges_in(&bb) {
            let Some((kind, flags, level_a)) = router.edge_basic(e) else { continue };
            if e == target
                || !matches!(kind, EdgeKind::Road | EdgeKind::RoadBusy)
                || flags & (EF_TUNNEL | EF_BRIDGE | EF_INDOOR) != 0
                || !matches!(level_a, LEVEL_NONE | 0)
                || (way != 0 && router.edge_way(e) == way)
            {
                continue;
            }
            let hits = router.with_edge_geom(e, |pts| {
                pts.windows(2).any(|w| {
                    planar::hit(pp, qq, w[0].xy(), w[1].xy()).is_some_and(|t| t * len > 0.5 && t * len < len - 0.5)
                })
            });
            if hits {
                let busy = router.edge_is_busy_carriageway(e);
                found = Some(found.unwrap_or(false) || busy);
            }
        }
        found
    }
    pub fn addr_parts(addr: &str) -> (&str, Vec<&str>) {
        let mut parts = addr.split(", ");
        let first = parts.next().unwrap_or("");
        let (street, nb) = match first.rsplit_once(' ') {
            Some((s, n)) if n.chars().any(|c| c.is_ascii_digit()) => (s, n),
            _ => (first, ""),
        };
        (street, std::iter::once(nb).chain(parts).filter(|s| !s.is_empty()).collect())
    }
    pub fn addr_holds(door_addr: &str, addr: &str) -> bool {
        let ((s, nbs), (s2, nb2)) = (addr_parts(door_addr), addr_parts(addr));
        !s.is_empty() && same_street(s, s2) && nb2.len() == 1 && nbs.iter().any(|n| n.eq_ignore_ascii_case(nb2[0]))
    }
    fn same_street(a: &str, b: &str) -> bool {
        kante_core::text::normalize(a) == kante_core::text::normalize(b)
    }
    fn faces(router: &WalkRouter, plan: &Plan, pos: LatLon, addr: &str, scratch: &mut Vec<u32>) -> u8 {
        let (street, _) = addr_parts(addr);
        if street.is_empty() {
            return DOOR_FACES_UNKNOWN;
        }
        let (g, p) = (router.graph(), pos.xy());
        let roads =
            (1u32 << EdgeKind::Road as u8) | (1 << EdgeKind::RoadBusy as u8) | (1 << EdgeKind::Pedestrian as u8);
        for s in router.snap_candidates(
            pos,
            &SnapOptions { max_dist_m: 30.0, level: Some(0), profile: None, exclude_kinds: !roads },
            8,
        ) {
            let (ed, name) = (&g.edges[s.edge as usize], g.edge_name(s.edge));
            let off =
                ed.flags & (EF_BRIDGE | EF_INDOOR) != 0 || (ed.flags & EF_TUNNEL != 0 && ed.flags & EF_COVERED == 0);
            if !name.is_empty() && !off && !plan.through(p, s.pos.xy(), 0.0, scratch) {
                return if same_street(name, street) { DOOR_FACES_OWN } else { DOOR_FACES_OTHER };
            }
        }
        DOOR_FACES_UNKNOWN
    }
    fn unpack_pt(origin: LatLon, d: [i16; 2]) -> P {
        LatLon { lat: origin.lat + d[0] as i32 * 10, lon: origin.lon + d[1] as i32 * 10 }.xy()
    }
    fn seg_aabb(a: P, b: P) -> [f32; 4] {
        [a.0.min(b.0), a.1.min(b.1), a.0.max(b.0), a.1.max(b.1)]
    }
    fn pts_aabb(pts: impl Iterator<Item = P>) -> [f32; 4] {
        pts.fold([f32::MAX, f32::MAX, f32::MIN, f32::MIN], |b, (x, y)| {
            [b[0].min(x), b[1].min(y), b[2].max(x), b[3].max(y)]
        })
    }
    #[derive(Default)]
    struct ThroughScratch {
        ts: Vec<f32>,
        samples: Vec<f32>,
        pieces: Vec<(bool, bool)>,
    }
    #[derive(Default)]
    struct RingScratch {
        rings: Vec<Vec<P>>,
        th: ThroughScratch,
    }
    impl RingScratch {
        fn decode(&mut self, origin: LatLon, packed: &[[i16; 2]]) -> (usize, [f32; 4]) {
            let (mut n, mut bb) = (0usize, [f32::MAX, f32::MAX, f32::MIN, f32::MIN]);
            for ring in packed.split(|d| *d == RING_BREAK) {
                if n == self.rings.len() {
                    self.rings.push(Vec::with_capacity(ring.len()));
                }
                let buf = &mut self.rings[n];
                buf.clear();
                buf.extend(ring.iter().map(|&d| unpack_pt(origin, d)));
                if n == 0 {
                    bb = pts_aabb(buf.iter().copied());
                }
                n += 1;
            }
            (n, bb)
        }
    }
    fn through_one_building(
        p: P,
        q: P,
        len: f32,
        limit: f32,
        rings: &[Vec<P>],
        aabb: Option<[f32; 4]>,
        sc: &mut ThroughScratch,
    ) -> bool {
        if let Some([bx0, by0, bx1, by1]) = aabb {
            if bx1 < p.0.min(q.0) - 0.35
                || bx0 > p.0.max(q.0) + 0.35
                || by1 < p.1.min(q.1) - 0.35
                || by0 > p.1.max(q.1) + 0.35
            {
                return false;
            }
        }
        sc.ts.clear();
        sc.ts.extend(
            [0.0, 1.0].into_iter().chain(
                rings
                    .iter()
                    .flat_map(|r| planar::ring_segments(r))
                    .filter_map(|(u, v)| planar::hit(p, q, u, v).map(|t| t.clamp(0.0, 1.0))),
            ),
        );
        sc.ts.sort_by(f32::total_cmp);
        let ((pin, qin), (pon, qon)) = (
            (planar::in_rings(p, rings), planar::in_rings(q, rings)),
            (planar::rings_dist(p, rings) < 0.3, planar::rings_dist(q, rings) < 0.3),
        );
        let near_door = |t: f32| (pon && t * len < 0.5) || (qon && (1.0 - t) * len < 0.5);
        sc.pieces.clear();
        for w in sc.ts.windows(2) {
            let (a, b) = (w[0], w[1].min(limit));
            if (b - a) * len < 0.05 {
                continue;
            }
            let (m, mid) = ((a + b) / 2.0, planar::lerp(p, q, (a + b) / 2.0));
            let inn = planar::in_rings(mid, rings);
            if !near_door(m) && planar::rings_dist(mid, rings) > 0.2 {
                sc.pieces.push((inn, !inn));
                continue;
            }
            sc.samples.clear();
            let steps = (((b - a) * len) / 0.25).ceil().max(1.0) as usize;
            sc.samples.extend((0..=steps).map(|k| a + (b - a) * k as f32 / steps as f32));
            for (end, _) in [(0.0f32, pon), (1.0, qon)].into_iter().filter(|&(_, on)| on) {
                sc.samples.extend(
                    (0..=12)
                        .map(|k| if end == 0.0 { k as f32 * 0.05 / len } else { 1.0 - k as f32 * 0.05 / len })
                        .filter(|&t| t >= a && t <= b),
                );
            }
            let deep = sc.samples.iter().copied().fold(0f32, |deep, t| {
                let x = planar::lerp(p, q, t);
                let d = if planar::in_rings(x, rings) == inn { planar::rings_dist(x, rings) } else { 0.0 };
                if d <= 0.25 && near_door(t) {
                    deep
                } else {
                    deep.max(d)
                }
            });
            sc.pieces.push((inn && deep > 0.2, !inn && deep > 0.2));
        }
        if (pin || pon) && (qin || qon) && !(pon && qon) && !sc.pieces.iter().any(|x| x.1) {
            return false;
        }
        sc.pieces.iter().any(|x| x.0)
    }
    pub fn through_building<'a>(p: P, q: P, arcade_m: f32, buildings: impl Iterator<Item = &'a [Vec<P>]>) -> bool {
        let len = planar::dist(p, q);
        if len < 0.4 {
            return false;
        }
        let (limit, mut sc) = ((1.0 - arcade_m / len).max(0.0), ThroughScratch::default());
        buildings.into_iter().any(|rings| through_one_building(p, q, len, limit, rings, None, &mut sc))
    }
    struct Plan {
        rings: Vec<Vec<Vec<P>>>,
        grid: IdGrid,
    }
    impl Plan {
        fn new(raw: &BuildingsRaw) -> Self {
            let rings: Vec<Vec<Vec<P>>> = raw
                .buildings
                .par_iter()
                .map(|b| {
                    let o = b.outer[0];
                    let q = |p: &LatLon| {
                        LatLon {
                            lat: o.lat + ((p.lat - o.lat) as f64 / 10.0).round() as i32 * 10,
                            lon: o.lon + ((p.lon - o.lon) as f64 / 10.0).round() as i32 * 10,
                        }
                        .xy()
                    };
                    std::iter::once(&b.outer).chain(b.holes.iter()).map(|r| r.iter().map(q).collect()).collect()
                })
                .collect();
            let mut grid = IdGrid::new(CELL);
            for (i, r) in rings.iter().enumerate() {
                grid.insert_box(i as u32, pts_aabb(r[0].iter().copied()));
            }
            Plan { rings, grid }
        }
        fn in_any_but(&self, p: P, own: u32, scratch: &mut Vec<u32>) -> bool {
            self.grid.around_xy(p.0, p.1, 0.0, scratch);
            scratch.iter().any(|&b| b != own && planar::in_rings(p, &self.rings[b as usize]))
        }
        fn through(&self, p: P, q: P, arcade_m: f32, scratch: &mut Vec<u32>) -> bool {
            self.grid.near_seg(p, q, scratch);
            through_building(p, q, arcade_m, scratch.iter().map(|&b| self.rings[b as usize].as_slice()))
        }
    }
    pub fn extract_ground_rails(extract: &OsmExtract) -> Vec<[LatLon; 2]> {
        extract
            .carriageways
            .iter()
            .filter(|c| c.kind == CarriagewayKind::RailTrack && !c.off_ground)
            .flat_map(|c| {
                extract.carriageway_geom[c.geom_off as usize..c.geom_off as usize + c.geom_len as usize]
                    .windows(2)
                    .map(|w| [w[0], w[1]])
            })
            .collect()
    }
    struct Rails {
        segs: Vec<(P, P)>,
        grid: IdGrid,
    }
    impl Rails {
        fn from_segments(all_rails: &[[LatLon; 2]]) -> Self {
            let (segs, mut grid): (Vec<(P, P)>, _) =
                (all_rails.iter().map(|r| (r[0].xy(), r[1].xy())).collect(), IdGrid::new(CELL));
            for (i, &(a, b)) in segs.iter().enumerate() {
                grid.insert_box(i as u32, seg_aabb(a, b));
            }
            Rails { segs, grid }
        }
        fn cuts(&self, p: P, q: P, scratch: &mut Vec<u32>) -> bool {
            self.grid.near_seg(p, q, scratch);
            scratch.iter().any(|&s| planar::hit(p, q, self.segs[s as usize].0, self.segs[s as usize].1).is_some())
        }
    }
    fn facade_points(plan: &Plan, b: u32, q: P, scratch: &mut Vec<u32>) -> Vec<P> {
        let rings = &plan.rings[b as usize];
        let mut opts: Vec<(f32, P, P)> = planar::ring_segments(&rings[0])
            .filter_map(|(a, c)| {
                let ((dx, dy), l) = ((c.0 - a.0, c.1 - a.1), ((c.0 - a.0).powi(2) + (c.1 - a.1).powi(2)).sqrt());
                let ((t, _, d), m) = (planar::project(q, a, c), 0.5f32.min(l / 2.0) / l.max(0.5));
                (l >= 0.5).then(|| (d, planar::lerp(a, c, t.clamp(m, 1.0 - m)), (-dy / l, dx / l)))
            })
            .collect();
        opts.sort_by(|x, y| x.0.total_cmp(&y.0));
        let mut out: Vec<P> = Vec::new();
        for (d, at, (nx, ny)) in opts {
            if d > 12.0 || out.len() == 4 {
                break;
            }
            let sides: Vec<P> = [(at.0 + nx, at.1 + ny), (at.0 - nx, at.1 - ny)]
                .into_iter()
                .filter(|o| !planar::in_rings(*o, rings))
                .collect();
            if sides.len() == 1
                && !plan.in_any_but(sides[0], b, scratch)
                && out.iter().all(|&o| planar::dist(o, at) >= 3.0)
            {
                out.push(at);
            }
        }
        out
    }
    pub fn merge_addr(a: &str, b: &str) -> String {
        match b.rsplit_once(' ') {
            Some((street, nb)) if !street.is_empty() && a.starts_with(&format!("{street} ")) => format!("{a}, {nb}"),
            _ => format!("{a}, {b}"),
        }
    }
    #[derive(Default, Debug, Clone, Copy)]
    pub struct DoorStats {
        pub buildings: usize,
        pub osm_doors: usize,
        pub register_doors: usize,
        pub unattached: usize,
        pub through_only: usize,
    }
    fn attach_door(
        router: &WalkRouter,
        plan: &Plan,
        rails: &Rails,
        pos: LatLon,
        scratch: &mut Vec<u32>,
    ) -> Vec<DoorAttach> {
        let ((g, p), mut out) = ((router.graph(), pos.xy()), Vec::<(f32, f32, DoorAttach)>::new());
        let opts = SnapOptions { max_dist_m: ATTACH_MAX_M, level: Some(0), profile: None, exclude_kinds: NO_STEP };
        for s in router.snap_candidates(pos, &opts, 32) {
            if out.iter().filter(|&&(w, x, _)| w <= s.dist_m && x <= s.dist_m).count() >= MAX_ATTACH {
                break;
            }
            let (ed, way, q) = (&g.edges[s.edge as usize], g.edge_way.get(s.edge as usize).copied(), s.pos.xy());
            if (ed.flags & EF_TUNNEL != 0 && ed.flags & EF_COVERED == 0)
                || rails.cuts(p, q, scratch)
                || out.iter().any(|&(_, _, a)| {
                    a.edge == s.edge
                        || g.edge_way.get(a.edge as usize).copied() == way
                        || router.snap_at(a.edge, a.frac()).pos.dist_m(&s.pos) < 1.0
                })
            {
                continue;
            }
            let wall = plan.through(p, q, if ed.flags & EF_COVERED != 0 { 5.0 } else { 0.0 }, scratch);
            let (crosses, busy) = (crosses_carriageway(router, pos, s.pos, s.edge), ed.kind == EdgeKind::RoadBusy);
            out.push((
                line_weight_m(s.dist_m, busy, wall),
                line_weight_crossing_m(s.dist_m, busy || is_apart(g, s.edge), wall, crosses),
                DoorAttach::new(s.edge, s.frac, s.dist_m, wall, crosses),
            ));
        }
        out.sort_by(|a, b| a.0.total_cmp(&b.0));
        let best = out.iter().enumerate().min_by(|x, y| x.1 .1.total_cmp(&y.1 .1)).map(|x| x.0);
        let mut keep: Vec<(f32, DoorAttach)> = out.iter().take(MAX_ATTACH).map(|x| (x.1, x.2)).collect();
        if let Some(b) = best.filter(|&b| b >= MAX_ATTACH) {
            keep.push((out[b].1, out[b].2));
        }
        keep.sort_by(|a, b| a.0.total_cmp(&b.0));
        keep.into_iter().map(|x| x.1).collect()
    }
    pub fn build(
        raw: &BuildingsRaw,
        register: &[Address],
        router: &WalkRouter,
        extract: &OsmExtract,
    ) -> (Doors, DoorStats) {
        build_with_rails(raw, register, router, extract_ground_rails(extract))
    }
    pub fn build_with_rails(
        raw: &BuildingsRaw,
        register: &[Address],
        router: &WalkRouter,
        all_rails: Vec<[LatLon; 2]>,
    ) -> (Doors, DoorStats) {
        let (plan, rails, mut doors) = (Plan::new(raw), Rails::from_segments(&all_rails), raw.entrances.clone());
        let (mut st, mut has_door) = (
            DoorStats { buildings: raw.len(), osm_doors: raw.entrances.len(), ..Default::default() },
            vec![false; raw.len()],
        );
        for e in &raw.entrances {
            has_door[e.building as usize] = true;
        }
        let mut attach: Vec<Vec<DoorAttach>> =
            doors.par_iter().map_init(Vec::new, |s, d| attach_door(router, &plan, &rails, d.pos, s)).collect();
        let placed: Vec<_> = register
            .par_iter()
            .map_init(Vec::new, |scratch, a| {
                let q = a.pos.xy();
                plan.grid.around_xy(q.0, q.1, 8.0, scratch);
                let (out, d, b) = scratch
                    .iter()
                    .map(|&b| {
                        let r = &plan.rings[b as usize];
                        if planar::in_rings(q, r) {
                            (0u8, 0.0, b)
                        } else {
                            (1u8, planar::rings_dist(q, r), b)
                        }
                    })
                    .min_by(|x, y| x.0.cmp(&y.0).then(x.1.total_cmp(&y.1)))?;
                if (out == 1 && d > 8.0) || has_door[b as usize] {
                    return None;
                }
                let (mut s2, mut first) = (Vec::new(), None);
                for at in facade_points(&plan, b, q, &mut s2) {
                    let ways = attach_door(router, &plan, &rails, LatLon::from_xy(at.0, at.1), &mut s2);
                    if ways.iter().any(|w| !w.through()) {
                        return Some((b, at, a.label.as_str(), ways));
                    }
                    first.get_or_insert((at, ways));
                }
                first.map(|(at, ways)| (b, at, a.label.as_str(), ways))
            })
            .collect();
        let mut per_bld: FxHashMap<u32, Vec<usize>> = FxHashMap::default();
        for (b, at, label, ways) in placed.into_iter().flatten() {
            let list = per_bld.entry(b).or_default();
            if let Some(&i) = list.iter().find(|&&i| planar::dist(doors[i].pos.xy(), at) < 2.0) {
                doors[i].addr = merge_addr(&doors[i].addr, label);
            } else {
                list.push(doors.len());
                doors.push(EntranceRaw {
                    building: b,
                    pos: LatLon::from_xy(at.0, at.1),
                    kind: DoorKind::Address,
                    wheelchair: DOOR_WC_UNKNOWN,
                    addr: label.to_string(),
                });
                attach.push(ways);
                st.register_doors += 1;
            }
        }
        st.unattached = attach.iter().filter(|a| a.is_empty()).count();
        st.through_only = attach.iter().filter(|a| !a.is_empty() && a.iter().all(|x| x.through())).count();
        let facing: Vec<u8> =
            doors.par_iter().map_init(Vec::new, |s, d| faces(router, &plan, d.pos, &d.addr, s)).collect();
        let mut by_bld: Vec<Vec<usize>> = vec![Vec::new(); raw.len()];
        for (i, d) in doors.iter().enumerate() {
            by_bld[d.building as usize].push(i);
        }
        let mut out = Doors { graph: graph_fingerprint(router.graph()), rails: all_rails.into(), ..Default::default() };
        let (mut street_ix, mut addr_buf) = (FxHashMap::default(), Vec::new());
        for (b, bl) in raw.buildings.iter().enumerate() {
            let ds = &by_bld[b];
            let rings: Vec<&[LatLon]> =
                std::iter::once(bl.outer.as_slice()).chain(bl.holes.iter().map(Vec::as_slice)).collect();
            let Some(packed) = Doors::pack_rings(bl.outer[0], &rings)
                .filter(|r| r.len() <= u16::MAX as usize && ds.len() <= u16::MAX as usize)
            else {
                continue;
            };
            out.buildings.push(DoorBuilding {
                origin: bl.outer[0],
                ring_off: out.ring.len() as u32,
                door_off: out.doors.len() as u32,
            });
            out.ring.extend_from_slice(&packed);
            for &i in ds {
                let d = &doors[i];
                out.doors.push(Door {
                    pos: d.pos,
                    addr_off: addr_buf.len() as u32,
                    attach_off: out.attach.len() as u32,
                });
                out.door_flags.push(pack_door_flags(d.kind, d.wheelchair, facing[i]));
                Doors::encode_addr(
                    &d.addr[..d.addr.floor_char_boundary(u16::MAX as usize)],
                    &mut out.streets,
                    &mut street_ix,
                    &mut addr_buf,
                );
                out.attach.extend_from_slice(&attach[i]);
            }
        }
        out.addr = addr_buf.into();
        (out, st)
    }
    fn in_box(g: &FrozenGrid<u32>, [x0, y0, x1, y1]: [f32; 4]) -> Vec<u32> {
        let mut out = Vec::new();
        g.for_box(x0 as f64, y0 as f64, x1 as f64, y1 as f64, |i| out.push(i));
        dedup(out)
    }
    fn seg_box(a: LatLon, b: LatLon) -> (P, P, [f32; 4]) {
        let (p, q) = (a.xy(), b.xy());
        (p, q, [p.0.min(q.0) - 1.0, p.1.min(q.1) - 1.0, p.0.max(q.0) + 1.0, p.1.max(q.1) + 1.0])
    }
    #[derive(serde::Serialize, serde::Deserialize)]
    pub struct DoorIndex {
        pub doors: Doors,
        grid: FrozenGrid<u32>,
        rail_grid: FrozenGrid<u32>,
        pub register_doors: usize,
        /// `Some`: tile-native client store (`d/{id}.bin`). `None`: monolithic whole-country `doors`.
        #[serde(skip)]
        pub tiled: Option<std::sync::Arc<kante_walk::tiled::TiledStore>>,
    }
    pub(crate) fn leaves_in_doors(doors: &Doors, a: LatLon, q: LatLon, b: u32) -> bool {
        let ((p, q), (origin, packed), mut rs) = ((a.xy(), q.xy()), doors.ring_slice(b), RingScratch::default());
        let (len, (nr, _)) = (planar::dist(p, q).max(1e-3), rs.decode(origin, packed));
        let (rings, steps) = (&rs.rings[..nr], (len / 0.05).ceil() as usize);
        (0..=steps)
            .map(|k| planar::lerp(p, q, (k as f32 * 0.05).min(len) / len))
            .any(|x| !planar::in_rings(x, rings) && planar::rings_dist(x, rings) > 0.3)
    }
    impl DoorIndex {
        pub fn new(doors: Doors) -> Self {
            let (mut grid, mut rg) = (IdGrid::new(CELL), IdGrid::new(CELL));
            for b in 0..doors.buildings.len() as u32 {
                let (origin, packed) = doors.ring_slice(b);
                grid.insert_box(
                    b,
                    pts_aabb(packed.iter().take_while(|&&d| d != RING_BREAK).map(|&d| unpack_pt(origin, d))),
                );
            }
            for (i, r) in doors.rails.iter().enumerate() {
                rg.insert_box(i as u32, seg_aabb(r[0].xy(), r[1].xy()));
            }
            let register_doors =
                doors.door_flags.iter().filter(|&&f| DoorKind::from_u8(f & 0x0f) == DoorKind::Address).count();
            DoorIndex { doors, grid: grid.0.freeze(), rail_grid: rg.0.freeze(), register_doors, tiled: None }
        }
        pub fn tiled(store: std::sync::Arc<kante_walk::tiled::TiledStore>) -> Self {
            DoorIndex {
                doors: Doors::default(),
                grid: IdGrid::new(CELL).0.freeze(),
                rail_grid: IdGrid::new(CELL).0.freeze(),
                register_doors: 0,
                tiled: Some(store),
            }
        }
        pub fn door_pos(&self, door: u32) -> Option<LatLon> {
            if let Some(store) = &self.tiled {
                return store.detail_for_door(door).map(|(t, di)| t.door_part().doors.doors[di as usize].pos);
            }
            self.doors.doors.get(door as usize).map(|d| d.pos)
        }
        pub fn door_wheelchair(&self, door: u32) -> u8 {
            if let Some(store) = &self.tiled {
                return store
                    .detail_for_door(door)
                    .map_or(DOOR_WC_UNKNOWN, |(t, di)| t.door_part().doors.door_wheelchair(di));
            }
            if (door as usize) < self.doors.door_flags.len() {
                self.doors.door_wheelchair(door)
            } else {
                DOOR_WC_UNKNOWN
            }
        }
        pub fn door_meta(&self, door: u32) -> Option<(LatLon, DoorKind, String, u8)> {
            if let Some(store) = &self.tiled {
                return store.detail_for_door(door).map(|(t, di)| {
                    let dp = t.door_part();
                    (
                        dp.doors.doors[di as usize].pos,
                        dp.doors.door_kind(di),
                        dp.doors.addr_of(di).into_owned(),
                        dp.doors.door_wheelchair(di),
                    )
                });
            }
            let d = self.doors.doors.get(door as usize)?;
            Some((
                d.pos,
                self.doors.door_kind(door),
                self.doors.addr_of(door).into_owned(),
                self.doors.door_wheelchair(door),
            ))
        }
        pub(crate) fn tiled_buildings_at(&self, p: LatLon) -> Vec<(std::sync::Arc<kante_walk::tiled::DetailTile>, u32)> {
            let Some(store) = &self.tiled else { return Vec::new() };
            let geo_bb = kante_core::BBox { min: p, max: p };
            store.ground.covers_detail(&geo_bb);
            let (q, mut rs, mut out, mut seen) = (p.xy(), RingScratch::default(), Vec::new(), Vec::new());
            let mut tids = Vec::new();
            store.ground.index().tiles_in(&geo_bb, &mut tids);
            let dt = store.detail_tiles_read();
            for tid in tids {
                let Some(tile) = dt.get(tid as usize).and_then(|o| o.as_ref()).and_then(|s| s.get()) else { continue };
                store.ground.touch_detail(tid);
                let dp = tile.door_part();
                for b in in_box(dp.bldg_grid(), [q.0, q.1, q.0, q.1]) {
                    let gid = dp.bldg_ids[b as usize];
                    if seen.contains(&gid) {
                        continue;
                    }
                    let (origin, packed) = dp.doors.ring_slice(b);
                    let (nr, [bx0, by0, bx1, by1]) = rs.decode(origin, packed);
                    if nr > 0
                        && q.0 >= bx0
                        && q.0 <= bx1
                        && q.1 >= by0
                        && q.1 <= by1
                        && planar::in_rings(q, &rs.rings[..nr])
                    {
                        seen.push(gid);
                        out.push((tile.clone(), b));
                    }
                }
            }
            out
        }
        fn within(&self, g: &FrozenGrid<u32>, bb: [f32; 4]) -> Vec<u32> {
            in_box(g, bb)
        }
        pub fn crosses_track(&self, a: LatLon, b: LatLon) -> bool {
            let (p, q, bb) = seg_box(a, b);
            if let Some(store) = &self.tiled {
                let geo_bb =
                    kante_core::BBox { min: LatLon::from_xy(bb[0], bb[1]), max: LatLon::from_xy(bb[2], bb[3]) };
                store.ground.covers_detail(&geo_bb);
                let mut tids = Vec::new();
                store.ground.index().tiles_in(&geo_bb, &mut tids);
                let dt = store.detail_tiles_read();
                for tid in tids {
                    let Some(tile) = dt.get(tid as usize).and_then(|o| o.as_ref()).and_then(|s| s.get()) else {
                        continue;
                    };
                    store.ground.touch_detail(tid);
                    let dp = tile.door_part();
                    if in_box(dp.rail_grid(), bb).into_iter().any(|s| {
                        planar::hit(p, q, dp.doors.rails[s as usize][0].xy(), dp.doors.rails[s as usize][1].xy())
                            .is_some()
                    }) {
                        return true;
                    }
                }
                return false;
            }
            self.within(&self.rail_grid, bb).into_iter().any(|s| {
                planar::hit(p, q, self.doors.rails[s as usize][0].xy(), self.doors.rails[s as usize][1].xy()).is_some()
            })
        }
        pub fn fits(&self, g: &WalkGraph) -> bool {
            self.doors.graph == graph_fingerprint(g)
        }
        pub fn rings_of(&self, b: u32) -> Vec<Vec<(f32, f32)>> {
            self.doors.rings_of(b).iter().map(|r| r.iter().map(LatLon::xy).collect()).collect()
        }
        pub fn buildings_at(&self, p: LatLon) -> Vec<u32> {
            if self.tiled.is_some() {
                return self.tiled_buildings_at(p).into_iter().map(|(t, b)| t.door_part().bldg_ids[b as usize]).collect();
            }
            let (q, mut rs) = (p.xy(), RingScratch::default());
            self.within(&self.grid, [q.0, q.1, q.0, q.1])
                .into_iter()
                .filter(|&b| {
                    let (origin, packed) = self.doors.ring_slice(b);
                    let (nr, [bx0, by0, bx1, by1]) = rs.decode(origin, packed);
                    nr > 0
                        && q.0 >= bx0
                        && q.0 <= bx1
                        && q.1 >= by0
                        && q.1 <= by1
                        && planar::in_rings(q, &rs.rings[..nr])
                })
                .collect()
        }
        pub fn buildings_near(&self, a: LatLon, b: LatLon) -> Vec<u32> {
            self.within(&self.grid, seg_box(a, b).2)
        }
        pub fn through(&self, a: LatLon, b: LatLon, arcade_m: f32) -> bool {
            self.through_except(a, b, arcade_m, u32::MAX)
        }
        pub fn leaves(&self, a: LatLon, q: LatLon, b: u32) -> bool {
            leaves_in_doors(&self.doors, a, q, b)
        }
        pub fn through_except(&self, a: LatLon, b: LatLon, arcade_m: f32, skip: u32) -> bool {
            let (p, q, bb) = seg_box(a, b);
            let len = planar::dist(p, q);
            if len < 0.4 {
                return false;
            }
            let (limit, mut rs) = ((1.0 - arcade_m / len).max(0.0), RingScratch::default());
            if let Some(store) = &self.tiled {
                let geo_bb =
                    kante_core::BBox { min: LatLon::from_xy(bb[0], bb[1]), max: LatLon::from_xy(bb[2], bb[3]) };
                store.ground.covers_detail(&geo_bb);
                let mut tids = Vec::new();
                store.ground.index().tiles_in(&geo_bb, &mut tids);
                let dt = store.detail_tiles_read();
                for tid in tids {
                    let Some(tile) = dt.get(tid as usize).and_then(|o| o.as_ref()).and_then(|s| s.get()) else {
                        continue;
                    };
                    store.ground.touch_detail(tid);
                    let dp = tile.door_part();
                    for bi in in_box(dp.bldg_grid(), bb) {
                        if dp.bldg_ids[bi as usize] == skip {
                            continue;
                        }
                        let (origin, packed) = dp.doors.ring_slice(bi);
                        let (nr, aabb) = rs.decode(origin, packed);
                        if nr > 0 && through_one_building(p, q, len, limit, &rs.rings[..nr], Some(aabb), &mut rs.th) {
                            return true;
                        }
                    }
                }
                return false;
            }
            self.within(&self.grid, bb).into_iter().filter(|&bi| bi != skip).any(|bi| {
                let (origin, packed) = self.doors.ring_slice(bi);
                let (nr, aabb) = rs.decode(origin, packed);
                nr > 0 && through_one_building(p, q, len, limit, &rs.rings[..nr], Some(aabb), &mut rs.th)
            })
        }
        pub fn breakdown_mb(&self) -> [f32; 5] {
            let (d, mb) = (&self.doors, |b: usize| b as f32 / 1_048_576.0);
            [
                mb(size_of_val(&*d.buildings) + size_of_val(&*d.ring)),
                mb(size_of_val(&*d.doors) + d.door_flags.len()),
                mb(size_of_val(&*d.attach)),
                mb(d.addr.len() + d.streets.heap_bytes()),
                mb(self.grid.heap_bytes() + self.rail_grid.heap_bytes()),
            ]
        }
        pub fn heap_bytes(&self) -> usize {
            (self.breakdown_mb().iter().sum::<f32>() * 1_048_576.0) as usize
        }
    }
}

/// Where a walk leaves a point and joins the walking network (stop search and drawn walk alike).
pub mod ends {
    use crate::{
        dedup,
        doors::{
            addr_holds, crosses_carriageway, leaves_in_doors, line_weight_crossing_m, line_weight_m, DoorIndex, NO_STEP,
        },
    };
    use kante_core::{geo::LatLon, walk::*};
    use kante_walk::{SnapOptions, WalkCost, WalkPath, WalkRouter};
    use rayon::prelude::*;
    cdef!(pub f32; OFF_GROUND_M = 40.0, GUESS_M = 20.0, MAINLAND_M = 1000.0, DOOR_NOT_MAIN_M = 3.0, DOOR_OTHER_STREET_M = 15.0, DOOR_OTHER_ADDRESS_M = 20.0);
    cdef!(usize; MAINLAND_WAYS = 2, MAX_JOINS = 256, PREFER_AT_MOST = 8);
    #[derive(Clone, Copy, Debug)]
    pub struct Join {
        pub snap: Snap,
        pub extra_m: f32,
        pub pen_s: f32,
        pub door: Option<u32>,
        pub inside_m: f32,
        pub wall: bool,
        pub unsure: bool,
        pub doubt: u8,
    }
    impl Join {
        pub fn line_m(&self) -> f32 {
            self.snap.dist_m
        }
    }
    #[derive(Clone, Debug, Default)]
    pub struct End {
        pub pos: LatLon,
        pub joins: Vec<Join>,
        pub in_building: bool,
        pub no_step_free_door: bool,
        pub on_track: bool,
        pub heading: Option<kante_walk::Heading>,
    }
    fn line_pen(router: &WalkRouter, edge: u32, dist_m: f32, wall: bool, crosses: Option<bool>, speed: f32) -> f32 {
        let busy = router.edge_basic(edge).is_some_and(|(k, _, _)| k == EdgeKind::RoadBusy)
            || (kante_walk::rules::is_on(kante_walk::rules::LINES) && router.edge_is_apart(edge));
        (line_weight_crossing_m(dist_m, busy, wall, crosses) - dist_m) / speed
    }
    fn on_ground(router: &WalkRouter, s: &Snap) -> bool {
        router.edge_basic(s.edge).is_some_and(|(_, f, _)| f & EF_BRIDGE == 0 && (f & EF_TUNNEL == 0 || f & EF_COVERED != 0))
    }
    fn doubt_of(wall_or_floor: bool, dist_m: f32) -> u8 {
        if wall_or_floor {
            2
        } else if dist_m > GUESS_M {
            1
        } else {
            0
        }
    }
    fn off_floor(router: &WalkRouter, s: &Snap) -> bool {
        !on_ground(router, s) && s.dist_m > 3.0
    }
    fn wall_and_track(router: &WalkRouter, doors: Option<&DoorIndex>, pos: LatLon, s: &Snap) -> (bool, bool) {
        let arc = if router.edge_basic(s.edge).is_some_and(|(_, f, _)| f & EF_COVERED != 0) { 5.0 } else { 0.0 };
        doors.map_or((false, false), |ix| (ix.through(pos, s.pos, arc), ix.crosses_track(pos, s.pos)))
    }
    fn line_join_ex(
        router: &WalkRouter,
        doors: Option<&DoorIndex>,
        pos: LatLon,
        s: Snap,
        profile: &WalkProfile,
        floor: bool,
        off_pen: bool,
    ) -> Join {
        let (speed, (wall, track)) = (profile.speed_mps.max(0.05), wall_and_track(router, doors, pos, &s));
        let (doubt, crosses) =
            (doubt_of(wall || track || floor, s.dist_m), crosses_carriageway(router, pos, s.pos, s.edge));
        let pen_s = line_pen(router, s.edge, s.dist_m, wall || track, crosses, speed)
            + if off_pen && floor { OFF_GROUND_M / speed } else { 0.0 };
        Join { snap: s, extra_m: s.dist_m, pen_s, door: None, inside_m: 0.0, wall, unsure: doubt > 0, doubt }
    }
    fn line_join(router: &WalkRouter, doors: Option<&DoorIndex>, pos: LatLon, s: Snap, profile: &WalkProfile) -> Join {
        line_join_ex(router, doors, pos, s, profile, off_floor(router, &s), false)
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
                router.snap_candidates(pos, &o, 8).into_iter().find(|s| on_ground(router, s))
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
    fn distinct_ways(router: &WalkRouter, cands: Vec<Snap>, ways: &mut Vec<u32>, limit: usize) -> Vec<Snap> {
        let mut out = Vec::new();
        for s in cands {
            if out.len() == limit {
                break;
            }
            let way = router.edge_way(s.edge);
            if way != 0 && ways.contains(&way) {
                continue;
            }
            ways.push(way);
            out.push(s);
        }
        out
    }
    pub fn point_candidates(router: &WalkRouter, pos: LatLon, profile: &WalkProfile) -> Vec<Snap> {
        let mut out = Vec::<Snap>::new();
        let add = |s: Snap, out: &mut Vec<Snap>| {
            let way = router.edge_way(s.edge);
            if !out.iter().any(|o| {
                o.edge == s.edge || (o.pos.dist_m(&s.pos) < 1.0 && router.edge_way(o.edge) == way)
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
        let mut ways: Vec<u32> = out.iter().map(|s| router.edge_way(s.edge)).collect();
        for s in distinct_ways(router, router.snap_candidates(pos, &opts, 32), &mut ways, 6) {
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
        let mut out = distinct_ways(router, router.snap_candidates(pos, &opts, 32), &mut Vec::new(), 5);
        if out.is_empty() {
            out.extend(snap_main(router, pos, profile));
        }
        out
    }
    impl End {
        pub fn station(router: &WalkRouter, doors: Option<&DoorIndex>, pos: LatLon, profile: &WalkProfile) -> End {
            let joins = station_candidates(router, pos, profile)
                .into_iter()
                .map(|s| line_join(router, doors, pos, s, profile))
                .collect();
            End { pos, joins, ..Default::default() }.off_islands(router, doors, profile)
        }
        pub fn off_islands(mut self, router: &WalkRouter, doors: Option<&DoorIndex>, profile: &WalkProfile) -> End {
            let opts =
                SnapOptions { max_dist_m: MAINLAND_M, level: None, profile: Some(*profile), exclude_kinds: NO_STEP };
            if self.joins.is_empty() {
                let Some(s) = router.snap(self.pos, &opts) else { return self };
                self.joins.push(line_join(router, doors, self.pos, s, profile));
            }
            if self.joins.iter().any(|j| !router.on_island(j.snap.edge)) {
                return self;
            }
            for s in distinct_ways(router, router.snap_mainland(self.pos, &opts, 16), &mut Vec::new(), MAINLAND_WAYS) {
                self.joins.push(line_join(router, doors, self.pos, s, profile));
            }
            self
        }
        pub fn exact(pos: LatLon, snap: Option<Snap>) -> End {
            let joins = snap
                .map(|s| Join {
                    snap: s,
                    extra_m: s.dist_m,
                    pen_s: 0.0,
                    door: None,
                    inside_m: 0.0,
                    wall: false,
                    unsure: false,
                    doubt: 0,
                })
                .into_iter()
                .collect();
            End { pos, joins, ..Default::default() }
        }
        pub fn stop(
            router: &WalkRouter,
            doors: Option<&DoorIndex>,
            pos: LatLon,
            snap: Option<Snap>,
            on_track: bool,
        ) -> End {
            let mut end = End { on_track, ..End::exact(pos, snap) };
            if let (Some(j), false) = (end.joins.first_mut(), on_track) {
                let (wall, track) = wall_and_track(router, doors, pos, &j.snap);
                (j.wall, j.doubt) = (wall, doubt_of(wall || track, j.snap.dist_m));
                j.unsure = j.doubt > 0;
            }
            end.off_islands(router, doors, &WalkProfile::normal(DEFAULT_SPEED_MPS))
        }
        pub fn free(router: &WalkRouter, doors: Option<&DoorIndex>, pos: LatLon, profile: &WalkProfile) -> End {
            End::exact(pos, snap_main(router, pos, profile)).off_islands(router, doors, profile)
        }
        pub fn place(router: &WalkRouter, doors: Option<&DoorIndex>, pos: LatLon, profile: &WalkProfile) -> End {
            Self::place_at(router, doors, pos, profile, None)
        }
        pub fn place_at(
            router: &WalkRouter,
            doors: Option<&DoorIndex>,
            pos: LatLon,
            profile: &WalkProfile,
            addr: Option<&str>,
        ) -> End {
            let (speed, mut end) = (profile.speed_mps.max(0.05), End { pos, ..Default::default() });
            let up = snap_point(router, pos, profile).is_some_and(|f| !on_ground(router, &f) && f.dist_m <= 3.0);
            end.joins.extend(point_candidates(router, pos, profile).into_iter().map(|s| {
                line_join_ex(
                    router,
                    doors,
                    pos,
                    s,
                    profile,
                    if up { s.dist_m > 3.0 } else { off_floor(router, &s) },
                    true,
                )
            }));
            let Some(ix) = doors else { return end.off_islands(router, doors, profile) };
            let ((strict, prefs), mut barred, mut open) = (
                (profile.wheelchair || profile.is_step_free(), kante_walk::rules::is_on(kante_walk::rules::DOORS)),
                0,
                0,
            );
            let mut add_building = |d: &Doors, b_local: u32, b_global: u32, door_id: &dyn Fn(u32) -> u32| {
                end.in_building = true;
                let wanted = addr
                    .filter(|a| prefs && !a.is_empty() && d.doors_of(b_local).any(|di| addr_holds(&d.addr_of(di), a)));
                for di in d.doors_of(b_local) {
                    let (door, dkind, dwc, dfaces) =
                        (&d.doors[di as usize], d.door_kind(di), d.door_wheelchair(di), d.door_faces(di));
                    if strict && dwc == DOOR_WC_NO {
                        barred += 1;
                        continue;
                    }
                    open += 1;
                    let kind_m = dkind.penalty_m()
                        + if strict && dwc != DOOR_WC_YES { 5.0 } else { 0.0 }
                        + if prefs
                            && matches!(dkind, DoorKind::Yes | DoorKind::Shop | DoorKind::Home | DoorKind::Staircase)
                        {
                            DOOR_NOT_MAIN_M
                        } else {
                            0.0
                        }
                        + if prefs && dfaces == DOOR_FACES_OTHER { DOOR_OTHER_STREET_M } else { 0.0 }
                        + if wanted.is_some_and(|a| !addr_holds(&d.addr_of(di), a)) {
                            DOOR_OTHER_ADDRESS_M
                        } else {
                            0.0
                        };
                    let inside_m = pos.dist_m(&door.pos);
                    let inside_wall = inside_m > 0.4
                        && (ix.through_except(pos, door.pos, 0.0, b_global)
                            || leaves_in_doors(d, pos, door.pos, b_local));
                    let inside_pen =
                        if inside_wall { (line_weight_m(inside_m, false, true) - inside_m) / speed } else { 0.0 };
                    let global_di = door_id(di);
                    for a in d.attach_of(di) {
                        if !router.usable(a.edge, profile) {
                            continue;
                        }
                        let (snap, wall) = (
                            Snap { dist_m: a.dist_m(), ..router.snap_at(a.edge, a.frac()) },
                            a.through() || inside_wall,
                        );
                        let crosses = a.crosses().filter(|_| kante_walk::rules::is_on(kante_walk::rules::LINES));
                        let pen_s =
                            kind_m / speed + line_pen(router, a.edge, a.dist_m(), a.through(), crosses, speed) + inside_pen;
                        let doubt = doubt_of(wall || off_floor(router, &snap), a.dist_m());
                        end.joins.push(Join {
                            snap,
                            extra_m: inside_m + a.dist_m(),
                            pen_s,
                            door: Some(global_di),
                            inside_m,
                            wall,
                            unsure: doubt > 0,
                            doubt,
                        });
                    }
                }
            };
            if ix.tiled.is_some() {
                for (tile, b_local) in ix.tiled_buildings_at(pos) {
                    let dp = tile.door_part();
                    let b_global = dp.bldg_ids[b_local as usize];
                    add_building(&dp.doors, b_local, b_global, &|di| dp.door_ids[di as usize]);
                }
            } else {
                for b in ix.buildings_at(pos) {
                    add_building(&ix.doors, b, b, &|di| di);
                }
            }
            end.no_step_free_door = barred > 0 && open == 0;
            if end.joins.len() > MAX_JOINS {
                let (cost, own) =
                    (|j: &Join| j.extra_m / speed + j.pen_s, end.joins.iter().take_while(|j| j.door.is_none()).count());
                end.joins[own..].sort_by(|x, y| cost(x).total_cmp(&cost(y)));
                end.joins.truncate(MAX_JOINS.max(own));
            }
            end.off_islands(router, doors, profile)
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
    pub(crate) fn walk_of(a: &End, b: &End, i: usize, j: usize, path: WalkPath, profile: &WalkProfile) -> Walk {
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
        pub wall: bool,
        pub step_free: bool,
    }
    pub fn draw(doors: Option<&DoorIndex>, a: &End, b: &End, w: &Walk) -> Drawn {
        let (p, door_pos) = (&w.path, |d: u32| doors.and_then(|ix| ix.door_pos(d)));
        let (lv0, lv1) =
            (p.levels.first().copied().unwrap_or(LEVEL_NONE), p.levels.last().copied().unwrap_or(LEVEL_NONE));
        let mut head = match w.from.door.and_then(&door_pos) {
            Some(dp) => [(w.from.inside_m > 1.5, a.pos), (dp.dist_m(&w.from.snap.pos) > 0.05, dp)]
                .into_iter()
                .filter_map(|(ok, x)| ok.then_some(x))
                .collect(),
            None if w.from.snap.dist_m > 1.5 && !a.on_track => vec![a.pos],
            None => Vec::new(),
        };
        let mut tail = match w.to.door.and_then(&door_pos) {
            Some(dp) if dp.dist_m(&w.to.snap.pos) > 0.05 => vec![dp],
            None if w.to.snap.dist_m > 1.5 && !b.on_track => vec![b.pos],
            _ => Vec::new(),
        };
        let at_door = |j: &Join| j.door.and_then(&door_pos).is_some_and(|dp| dp.dist_m(&j.snap.pos) <= 0.05);
        let (path_last, real_head, real_tail) = (p.geometry.len().saturating_sub(1) as u32, head.len(), tail.len());
        let kerb_at = |v: u32| p.kerb.iter().any(|k| !k.fixed && (k.v0 == v || k.v1 == v));
        let (step_on, step_off) = (
            head.is_empty() && kerb_at(0) && !at_door(&w.from),
            tail.is_empty() && kerb_at(path_last) && !at_door(&w.to) && path_last > 0,
        );
        if step_on {
            head.push(p.geometry[0]);
        }
        if step_off {
            tail.push(p.geometry[path_last as usize]);
        }
        let (mut n_head, mut levels, mut geometry) = (head.len() as u32, vec![lv0; head.len()], head);
        geometry.extend_from_slice(&p.geometry);
        levels.extend_from_slice(&p.levels);
        let mut path_end = geometry.len() as u32 - 1;
        geometry.extend(tail);
        let pinned: Vec<u32> = [(at_door(&w.from), n_head), (at_door(&w.to), path_end)]
            .into_iter()
            .filter_map(|(ok, i)| ok.then_some(i))
            .collect();
        let on_line = geometry.clone();
        if kante_walk::kerb::apply(&mut geometry, &p.kerb, n_head, path_end, &pinned) {
            if let Some(ix) = doors {
                for _ in 0..8 {
                    let bad: Vec<usize> = (0..geometry.len() - 1)
                        .filter(|&k| {
                            (geometry[k], geometry[k + 1]) != (on_line[k], on_line[k + 1])
                                && ix.through(geometry[k], geometry[k + 1], 0.0)
                                && !ix.through(on_line[k], on_line[k + 1], 0.0)
                        })
                        .collect();
                    if bad.is_empty() {
                        break;
                    }
                    for k in bad {
                        geometry[k..=k + 1].copy_from_slice(&on_line[k..=k + 1]);
                    }
                }
            }
        }
        if step_off && geometry[path_end as usize] == geometry[path_end as usize + 1] {
            geometry.pop();
        }
        if step_on && geometry[0] == geometry[1] {
            geometry.remove(0);
            levels.remove(0);
            (n_head, path_end) = (n_head - 1, path_end - 1);
        }
        levels.extend(std::iter::repeat_n(lv1, geometry.len() - 1 - path_end as usize));
        let guess = |j: &Join, e: &End| j.unsure || (j.snap.dist_m > GUESS_M && !e.on_track);
        let (approx_start, approx_end) = (
            (real_head > 0 && guess(&w.from, a)).then_some(n_head),
            (real_tail > 0 && guess(&w.to, b)).then_some(path_end),
        );
        let barred =
            |j: &Join| j.door.and_then(|d| doors.map(|ix| ix.door_wheelchair(d) == DOOR_WC_NO)).unwrap_or(false);
        let step_free = p.stairs_up == 0
            && p.stairs_down == 0
            && p.escalators == 0
            && p.unmapped_level_changes == 0
            && !w.from.unsure
            && !w.to.unsure
            && approx_start.is_none()
            && approx_end.is_none()
            && !barred(&w.from)
            && !barred(&w.to)
            && !a.no_step_free_door
            && !b.no_step_free_door;
        Drawn {
            geometry,
            levels,
            head: n_head,
            path_end,
            approx_start,
            approx_end,
            wall: w.from.wall || w.to.wall,
            step_free,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{
        doors::{build, crosses_carriageway, merge_addr, through_building, DoorIndex, DoorStats, NO_STEP},
        ends::*,
        register::{read, split_zip_label, Address},
    };
    use kante_core::walk::{DOOR_WC_NO as WN, DOOR_WC_UNKNOWN as WU, DOOR_WC_YES as WY};
    use kante_osm::buildings::{BuildingRaw, BuildingsRaw, EntranceRaw};
    use std::sync::Arc;
    use DoorKind::{Main as DM, Yes as DY};
    type WaySpec = ((f32, f32), (f32, f32), usize, EdgeKind, u16);
    type BldgSpec = (f32, f32, f32, f32);
    type DoorSpec = (u32, f32, f32, DoorKind, u8);
    type BridgeCase<'a> = (&'a [WaySpec], (f32, f32), bool, bool);
    const NORMAL: WalkProfile = WalkProfile::normal(1.3);
    const STEP_FREE: WalkProfile = WalkProfile::step_free(1.3);
    const U_RING: [(f32, f32); 8] =
        [(0., 0.), (30., 0.), (30., 20.), (20., 20.), (20., 8.), (10., 8.), (10., 20.), (0., 20.)];
    fn pt(x: f32, y: f32) -> LatLon {
        LatLon::from_xy(x, y)
    }
    fn bern(x: f32, y: f32) -> LatLon {
        LocalFrame::at_deg(46.948, 7.44).ll((x as f64, y as f64))
    }
    fn fw(a: (f32, f32), b: (f32, f32), n: usize) -> WaySpec {
        (a, b, n, EdgeKind::Footway, 0)
    }
    fn sw(a: (f32, f32), b: (f32, f32), n: usize) -> WaySpec {
        (a, b, n, EdgeKind::Sidewalk, 0)
    }
    fn br(a: (f32, f32), b: (f32, f32), n: usize, f: u16) -> WaySpec {
        (a, b, n, EdgeKind::Footway, f)
    }
    #[derive(Default)]
    struct World {
        g: WalkGraph,
        x: OsmExtract,
        b: BuildingsRaw,
        tt: Timetable,
        local: bool,
    }
    struct Env {
        r: WalkRouter,
        ix: DoorIndex,
    }
    impl World {
        fn new() -> World {
            World {
                g: WalkGraph { names: [""].into_iter().collect(), ..Default::default() },
                x: OsmExtract { carriageway_names: vec![String::new()], ..Default::default() },
                ..Default::default()
            }
        }
        fn local() -> World {
            World { local: true, ..World::new() }
        }
        fn p(&self, x: f32, y: f32) -> LatLon {
            if self.local {
                bern(x, y)
            } else {
                pt(x, y)
            }
        }
        fn node(&mut self, x: f32, y: f32) -> u32 {
            let p = self.p(x, y);
            if !self.local {
                if let Some(i) = self.g.nodes.iter().position(|n| n.dist_m(&p) < 0.01) {
                    return i as u32;
                }
            }
            self.g.nodes.push(p);
            self.g.node_flags.push(0);
            self.g.nodes.len() as u32 - 1
        }
        fn edge_lvl(&mut self, a: u32, b: u32, kind: EdgeKind, flags: u16, lvl: Level2) -> u32 {
            let (off, pa, pb) = (self.g.geom.len() as u32, self.g.nodes[a as usize], self.g.nodes[b as usize]);
            self.g.geom.extend([pa, pb]);
            let ((len_dm, ov), e) =
                (WalkEdge::pack_len_dm((pa.dist_m(&pb) * 10.0).round() as u32), self.g.edges.len() as u32);
            if let Some(dm) = ov {
                self.g.long_edge_len_dm.push([e, dm]);
            }
            let steps = if !self.local && kind == EdgeKind::Steps { 10 } else { 0 };
            self.g.edges.push(WalkEdge {
                a,
                b,
                geom_off: off,
                name: 0,
                flags,
                len_dm,
                kind,
                level_a: lvl,
                level_b: lvl,
                steps,
            });
            self.g.edge_way.push(e + 1);
            e
        }
        fn way_pts(&mut self, a: (f32, f32), b: (f32, f32), n: usize) -> Vec<u32> {
            (0..=n)
                .map(|i| self.node(a.0 + (b.0 - a.0) * i as f32 / n as f32, a.1 + (b.1 - a.1) * i as f32 / n as f32))
                .collect()
        }
        fn way(&mut self, a: (f32, f32), b: (f32, f32), n: usize, kind: EdgeKind, flags: u16) -> Vec<u32> {
            let (ns, id) = (self.way_pts(a, b, n), 1000 + self.g.edges.len() as u32);
            for w in ns.windows(2) {
                let e = self.edge_lvl(w[0], w[1], kind, flags, LEVEL_NONE);
                self.g.edge_way[e as usize] = id;
            }
            ns
        }
        fn ways(&mut self, ws: &[WaySpec]) {
            for &(a, b, n, k, f) in ws {
                self.way(a, b, n, k, f);
            }
        }
        fn hway(&mut self, x0: f32, x1: f32, y: f32, n: usize, kind: EdgeKind, lvl: Level2) -> Vec<u32> {
            self.way_pts((x0, y), (x1, y), n).windows(2).map(|w| self.edge_lvl(w[0], w[1], kind, 0, lvl)).collect()
        }
        fn named_way(&mut self, a: (f32, f32), b: (f32, f32), n: usize, kind: EdgeKind, name: &str) {
            let first = self.g.edges.len();
            self.way(a, b, n, kind, 0);
            self.g.names.push(name);
            let ix = self.g.names.len() as u32 - 1;
            for e in &mut self.g.edges[first..] {
                e.name = ix;
            }
        }
        fn line(&mut self, kind: CarriagewayKind, name: &str, pts: &[(f32, f32)], off_ground: bool) {
            let name = if name.is_empty() {
                0
            } else {
                self.x.carriageway_names.push(name.to_string());
                self.x.carriageway_names.len() as u32 - 1
            };
            let (local, off) = (self.local, self.x.carriageway_geom.len() as u32);
            self.x.carriageway_geom.extend(pts.iter().map(|&(x, y)| if local { bern(x, y) } else { pt(x, y) }));
            self.x.carriageways.push(Carriageway { kind, geom_off: off, geom_len: pts.len() as u16, name, off_ground });
        }
        fn rail(&mut self, pts: &[(f32, f32)], off_ground: bool) {
            self.line(CarriagewayKind::RailTrack, "", pts, off_ground);
        }
        fn building(&mut self, x0: f32, y0: f32, x1: f32, y1: f32) -> u32 {
            self.poly(&[(x0, y0), (x1, y0), (x1, y1), (x0, y1)])
        }
        fn poly(&mut self, pts: &[(f32, f32)]) -> u32 {
            self.b.buildings.push(BuildingRaw { outer: pts.iter().map(|&(x, y)| pt(x, y)).collect(), holes: vec![] });
            self.b.buildings.len() as u32 - 1
        }
        fn door_ex(&mut self, b: u32, x: f32, y: f32, kind: DoorKind, wheelchair: u8, addr: String) {
            self.b.entrances.push(EntranceRaw { pos: pt(x, y), building: b, kind, wheelchair, addr });
        }
        fn door(&mut self, b: u32, x: f32, y: f32, kind: DoorKind, wc: u8) {
            self.door_ex(b, x, y, kind, wc, format!("Door {}", self.b.entrances.len()));
        }
        fn stop(&mut self, x: f32, y: f32, label: &str, mode: Mode) -> usize {
            if self.tt.stations.is_empty() {
                self.tt.stations.push(Station {
                    gtfs_id: "st".into(),
                    name: "Test".into(),
                    pos: self.p(0., 0.),
                    didok: 8500001,
                    stops: vec![],
                    weight: 1,
                    modes: 0,
                });
            }
            let i = self.tt.stops.len();
            self.tt.stations[0].stops.push(i as u32);
            self.tt.stops.push(Stop {
                gtfs_id: format!("s{i}"),
                sloid: format!("ch:1:sloid:1:0:{i}"),
                station: 0,
                pos: self.p(x, y),
                label: label.into(),
                sectors: String::new(),
                precision: Precision::Edge,
                compass: -1,
                access: QuayAccess::Unknown,
                modes: mode.bit(),
            });
            i
        }
        fn join_west(&mut self, firsts: &[u32]) {
            for p in firsts.windows(2) {
                self.edge_lvl(
                    self.g.edges[p[0] as usize].a,
                    self.g.edges[p[1] as usize].a,
                    EdgeKind::Footway,
                    0,
                    LEVEL_NONE,
                );
            }
        }
        fn attrs_minor(&mut self) {
            let (ne, nn) = (self.g.edges.len(), self.g.nodes.len());
            self.g.attrs = WalkAttrs {
                graph: 0,
                edge: vec![RC_MINOR; ne].into(),
                node: vec![0; nn].into(),
                kerb: vec![0; ne].into(),
                ..Default::default()
            };
        }
        fn build_adj(&mut self) {
            let (off, adj) = kante_core::util::build_csr(self.g.nodes.len(), self.g.edges.iter().map(|e| (e.a, e.b)));
            (self.g.adj_off, self.g.adj) = (off.into(), adj.into());
        }
        fn link_all(mut self) -> (LinkData, WalkGraph) {
            self.build_adj();
            (link(&self.tt, &WalkRouter::new(Arc::new(self.g.clone())), &self.x, &LinkOptions::default()), self.g)
        }
        fn router(mut self) -> (WalkRouter, OsmExtract, BuildingsRaw) {
            self.build_adj();
            (WalkRouter::new(Arc::new(self.g)), self.x, self.b)
        }
        fn finish(self) -> Env {
            self.finish_stats().0
        }
        fn finish_stats(self) -> (Env, DoorStats) {
            let (r, x, b) = self.router();
            let (doors, st) = build(&b, &[], &r, &x);
            (Env { r, ix: DoorIndex::new(doors) }, st)
        }
    }
    impl Env {
        fn snap(&self, x: f32, y: f32, p: &WalkProfile) -> Snap {
            self.r
                .snap(
                    pt(x, y),
                    &SnapOptions { max_dist_m: 100., level: None, profile: Some(*p), exclude_kinds: NO_STEP },
                )
                .unwrap()
        }
        fn place(&self, x: f32, y: f32, p: &WalkProfile) -> End {
            End::place(&self.r, Some(&self.ix), pt(x, y), p)
        }
        fn stop(&self, x: f32, y: f32, p: &WalkProfile) -> End {
            End::stop(&self.r, None, pt(x, y), Some(self.snap(x, y, p)), false)
        }
        fn walk(&self, a: &End, b: &End, p: &WalkProfile) -> Walk {
            walk(&self.r, a, b, p).unwrap()
        }
        fn draw(&self, a: &End, b: &End, w: &Walk) -> Drawn {
            draw(Some(&self.ix), a, b, w)
        }
        fn rw(&self, a: &End, b: &End, p: &WalkProfile, max_s: f32) -> (Option<f32>, Walk, Drawn) {
            let c = reach_costs(&self.r, a, &[b.joins[0].snap], p, max_s, max_s)[0].map(|c| c.0.secs(p.speed_mps));
            let w = walk_within(&self.r, a, b, p, c).expect("a walk");
            if let Some(c) = c {
                assert!((c - w.secs).abs() < 0.5, "stop search {c} s, drawn walk {} s", w.secs);
            }
            (c, w.clone(), self.draw(a, b, &w))
        }
        fn chk(&self, from: (f32, f32), to: (f32, f32), p: &WalkProfile, max_s: f32) -> (Option<f32>, Walk, Drawn) {
            self.rw(&self.place(from.0, from.1, p), &self.stop(to.0, to.1, p), p, max_s)
        }
        fn edge(&self, j: &Join) -> &WalkEdge {
            &self.r.graph().edges[j.snap.edge as usize]
        }
        fn dkind(&self, j: &Join) -> Option<DoorKind> {
            j.door.map(|d| self.ix.doors.door_kind(d))
        }
        fn island(&self, j: &Join) -> bool {
            self.r.on_island(j.snap.edge)
        }
    }
    fn door_pen(e: &End, door: u32) -> f32 {
        e.joins.iter().filter(|j| j.door == Some(door)).map(|j| j.pen_s).fold(f32::INFINITY, f32::min)
    }
    fn scene(ways: &[WaySpec], bldgs: &[BldgSpec], doors: &[DoorSpec]) -> Env {
        let mut w = World::new();
        w.ways(ways);
        for &(x0, y0, x1, y1) in bldgs {
            w.building(x0, y0, x1, y1);
        }
        for &(b, x, y, k, wc) in doors {
            w.door(b, x, y, k, wc);
        }
        w.finish()
    }
    fn box_world(sw_y: f32, bldgs: &[BldgSpec], doors: &[DoorSpec]) -> Env {
        scene(&[sw((-100., sw_y), (100., sw_y), 20)], bldgs, doors)
    }
    fn corner(doors: &[(f32, f32, DoorKind, &str)]) -> Env {
        let mut w = World::new();
        w.named_way((-60., -8.), (60., -8.), 6, EdgeKind::Road, "Hauptstrasse");
        w.named_way((28., -60.), (28., 60.), 6, EdgeKind::Road, "Nebengasse");
        w.ways(&[sw((-60., -3.), (23., -3.), 6), sw((23., -3.), (23., 60.), 6), fw((23., -3.), (28., -8.), 1)]);
        let b = w.building(0., 0., 20., 20.);
        for &(x, y, k, a) in doors {
            w.door_ex(b, x, y, k, WU, a.into());
        }
        w.finish()
    }
    #[test]
    fn linker_helpers_and_indexing() {
        let cells = |a, b| {
            let mut v = Vec::new();
            seg_cells(64., a, b, |c| v.push(c));
            v
        };
        let diag = cells((10., 10.), (3000., 2000.));
        assert!(
            diag.contains(&(23, 15))
                && diag.contains(&(0, 0))
                && diag.contains(&(46, 31))
                && !diag.contains(&(0, 31))
                && !diag.contains(&(46, 0))
                && diag.len() < 200
                && cells((3000., 2000.), (10., 10.)).len() == diag.len()
        );
        assert_eq!(
            (
                cells((0., 5.), (6400., 5.)).len(),
                cells((5., 0.), (5., 6400.)).len(),
                cells((1., 1.), (200., 130.)).len()
            ),
            (101, 101, 12)
        );
        for (lbl, rs, want) in [
            ("7", &["7", "8"][..], true),
            ("k1", &["K1"][..], true),
            ("41/42", &["41", "42"][..], true),
            ("41/42", &["42"][..], true),
            ("4", &["41", "42"][..], false),
            ("", &[""][..], false),
            ("/", &["1"][..], false),
        ] {
            assert_eq!(label_matches(lbl, &rs.iter().map(|s| s.to_string()).collect::<Vec<_>>()), want);
        }
        let seg = |kind, a, b| Seg { cw: 0, kind, name: 0, a, b };
        let road = [seg(CarriagewayKind::Road, (-50., 0.), (50., 0.))];
        for (p, q, st, want) in [
            ((0., -4.), (3., 6.), false, 25.),
            ((0., -4.), (10., -9.), false, 0.),
            ((0., -4.), (0., 0.), false, 0.),
            ((0., -0.5), (0., 6.), false, 0.),
            ((0., -4.), (3., 6.), true, 0.),
        ] {
            assert_eq!(crossing_penalty(&road, p, q, st), want);
        }
        assert_eq!(
            crossing_penalty(&[seg(CarriagewayKind::RailTrack, (-50., 0.), (50., 0.))], (0., -3.), (0., 8.), true),
            60.
        );
        let (p, q) = (project((10., 5.), &road[0]), project((60., -5.), &road[0]));
        assert!(
            p.left
                && p.inside
                && (p.dist - 5.).abs() < 1e-3
                && angle_between(p.side_bearing(), 0.) < 0.1
                && (p.bearing - 90.).abs() < 0.1
                && !q.left
                && !q.inside
                && angle_between(q.side_bearing(), 180.) < 0.1
                && (angle_between(350., 10.) - 20.).abs() < 1e-3
        );
    }
    #[test]
    fn stays_on_its_own_side_of_the_road() {
        let mut w = World::local();
        let (road, pave, path) = (
            w.hway(0., 400., 0., 80, EdgeKind::RoadBusy, LEVEL_NONE),
            w.hway(0., 400., 5., 80, EdgeKind::Sidewalk, LEVEL_NONE),
            w.hway(0., 400., -28., 80, EdgeKind::Path, LEVEL_NONE),
        );
        w.join_west(&[road[0], pave[0], path[0]]);
        w.line(CarriagewayKind::Road, "Hauptstrasse", &[(0., 0.), (400., 0.)], false);
        let (south, north, centre) =
            (w.stop(200., -4., "", Mode::Bus), w.stop(210., 4., "", Mode::Bus), w.stop(120., 0.3, "", Mode::Bus));
        let (d, g) = w.link_all();
        let row =
            |i: usize| (g.edges[d.links[i].snap_edge as usize].kind, d.links[i].side_side, d.side_street(&d.links[i]));
        assert_eq!(
            (row(south), d.links[south].side_ref_kind, row(north), row(centre)),
            (
                (EdgeKind::RoadBusy, 4, "Hauptstrasse"),
                0,
                (EdgeKind::Sidewalk, 0, "Hauptstrasse"),
                (EdgeKind::Sidewalk, 255, "Hauptstrasse")
            )
        );
        assert!((d.links[south].snap_dist_m - 4.).abs() < 0.3);
        for (a, b) in (0..3u32).flat_map(|a| (0..3u32).filter(move |&b| b != a).map(move |b| (a, b))) {
            assert!(
                d.normal.get(a, b) == d.normal.get(b, a)
                    && d.normal.get(a, b).is_some()
                    && d.step_free.get(a, b).is_some()
                    && d.few.get(a, b).is_some()
            );
        }
    }
    #[test]
    fn platforms_levels_and_tracks() {
        let mut w = World::local();
        let (p1, p2) = (
            w.hway(0., 300., 6., 60, EdgeKind::Platform, LEVEL_NONE),
            w.hway(0., 300., -6., 60, EdgeKind::Platform, LEVEL_NONE),
        );
        let (under, street) = (
            w.hway(0., 300., 6.5, 60, EdgeKind::Footway, -2),
            w.hway(0., 300., -16., 60, EdgeKind::Sidewalk, LEVEL_NONE),
        );
        w.join_west(&[p1[0], p2[0], under[0], street[0]]);
        for y in [2., -2.] {
            w.line(CarriagewayKind::RailTrack, "", &[(0., y), (300., y)], false);
        }
        w.line(CarriagewayKind::Road, "Bahnhofstrasse", &[(0., -20.), (300., -20.)], false);
        for (edges, r, y) in [(&p1, "1", 6.), (&p2, "2", -6.)] {
            w.x.platforms.push(OsmPlatform {
                kind: PlatformKind::PlatformWay,
                osm_type: 1,
                osm_id: 104 + r.parse::<i64>().unwrap(),
                pos: bern(150., y),
                level: LEVEL_NONE,
                refs: vec![r.into()],
                name: String::new(),
                sloid: String::new(),
                uic_ref: 0,
                modes: 4,
                edges: edges.to_vec(),
            });
        }
        w.x.platforms.sort_by_key(|p| (p.osm_type, p.osm_id));
        let (t1, t2, t0, bus) = (
            w.stop(100., 2.6, "1", Mode::Rail),
            w.stop(100., -2.6, "2", Mode::Rail),
            w.stop(180., -1., "", Mode::Rail),
            w.stop(60., -11., "", Mode::Bus),
        );
        let (d, g) = w.link_all();
        let edge = |i: usize| d.links[i].snap_edge;
        assert!(
            p1.contains(&edge(t1))
                && d.links[t1].matched == LinkMatch::Label
                && g.edges[edge(t1) as usize].level_a == LEVEL_NONE
                && p2.contains(&edge(t2))
                && d.links[t2].matched == LinkMatch::Label
                && p2.contains(&edge(t0))
                && street.contains(&edge(bus))
        );
        assert_eq!(
            (
                d.links[t1].side_side,
                d.links[t1].side_ref_kind,
                d.side_street(&d.links[t1]),
                d.links[t2].side_side,
                d.links[bus].side_side,
                d.side_street(&d.links[bus])
            ),
            (0, 2, "", 4, 0, "Bahnhofstrasse")
        );
    }
    #[test]
    fn register_csv_and_validation() {
        use std::io::Write;
        let dir = std::env::temp_dir().join(format!("kante-register-test-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("adr.csv.zip");
        for body in ["", "real;3;x;y;Bahnhofstrasse\n", "real;3;2600000;1200000;Bahnhofstrasse\n"] {
            let mut z = zip::ZipWriter::new(std::fs::File::create(&path).unwrap());
            z.start_file("adr.csv", zip::write::SimpleFileOptions::default()).unwrap();
            z.write_all(format!("ADR_STATUS;ADR_NUMBER;ADR_EASTING;ADR_NORTHING;STN_LABEL\n{body}").as_bytes())
                .unwrap();
            z.finish().unwrap();
            assert!(
                read(&path, None).is_err() && read(&path, Some(&BBox::from_deg(46., 7., 47., 8.))).is_err(),
                "{body:?}"
            );
        }
        std::fs::remove_dir_all(&dir).ok();
        let mut r = Vec::new();
        kante_core::swiss::split_csv(
            "1;Via dei Grotti;5;\"Cascina; \"\"Grotto\"\"\";6743 Bodio TI;Giornico;TI;real;2713438.037;1137585.965",
            b';',
            &mut r,
        );
        assert_eq!(
            (r.len(), r[3].as_str(), split_zip_label(&r[4]), split_zip_label("Bern")),
            (10, "Cascina; \"Grotto\"", ("6743", "Bodio TI"), ("", "Bern"))
        );
    }
    #[test]
    fn door_geometry_and_index() {
        for (a, b, want) in [
            ("Bahnhofstrasse 12", "Bahnhofstrasse 12a", "Bahnhofstrasse 12, 12a"),
            ("Bahnhofstrasse 12, 12a", "Bahnhofstrasse 14", "Bahnhofstrasse 12, 12a, 14"),
            ("Bahnhofstrasse 12", "Gartenweg 1", "Bahnhofstrasse 12, Gartenweg 1"),
        ] {
            assert_eq!(merge_addr(a, b), want);
        }
        let house = vec![vec![(0., 0.), (20., 0.), (20., 16.), (0., 16.)]];
        for (p, q, arc, want) in [
            ((0., 8.), (20., 8.), 0., true),
            ((10., 0.), (10., -6.), 0., false),
            ((1., -0.1), (19., -0.1), 0., false),
            ((10., 16.), (10., -2.), 0., true),
            ((10., 16.), (10., -2.), 5., true),
            ((10., 0.), (10., 3.), 5., false),
            ((10., 0.), (10., 8.), 0., false),
            ((10., 8.), (10., 0.), 0., false),
            ((10., 8.), (10., -5.), 0., true),
            ((10., -8.), (10., 0.), 0., false),
            ((4., 6.), (10., 0.), 0., false),
            ((30., 1.), (10., 0.), 0., true),
            ((-3., 0.3), (10., 0.), 0., true),
            ((10., 0.25), (10., -6.), 0., false),
            ((10., 0.31), (10., -6.), 0., true),
        ] {
            assert_eq!(through_building(p, q, arc, std::iter::once(house.as_slice())), want, "{p:?}->{q:?} arc={arc}");
        }
        let (u, court) =
            (vec![U_RING.to_vec()], vec![house[0].clone(), vec![(5., 4.), (15., 4.), (15., 12.), (5., 12.)]]);
        assert!(
            through_building((5., 15.), (23., 15.), 0., std::iter::once(u.as_slice()))
                && !through_building((5., 4.), (25., 4.), 0., std::iter::once(u.as_slice()))
                && !through_building((10., 8.), (14., 8.), 0., std::iter::once(court.as_slice()))
                && planar::hit((0., -5.), (0., 5.), (-10., 0.), (0., 0.)).is_some()
                && planar::hit((0., -5.), (0., 5.), (0., 0.), (10., 0.)).is_some()
        );
        let (ew, ev, eu) = (
            scene(&[sw((0., 0.), (100., 0.), 2)], &[], &[]),
            scene(&[sw((0., 0.), (100., 10.), 2)], &[], &[]),
            scene(&[((0., 0.), (100., 0.), 2, EdgeKind::Sidewalk, EF_WHEELCHAIR_NO)], &[], &[]),
        );
        assert!(
            ew.r.graph().edges.len() == ev.r.graph().edges.len()
                && ew.ix.fits(ew.r.graph())
                && !ew.ix.fits(ev.r.graph())
                && !ew.ix.fits(eu.r.graph())
        );
    }
    #[test]
    fn doors_attachment_and_register() {
        let mut w = World::new();
        w.ways(&[
            ((-100., -4.), (100., -4.), 4, EdgeKind::RoadBusy, 0),
            ((-100., -5.), (100., -5.), 4, EdgeKind::RoadBusy, 0),
            sw((-100., -6.), (100., -6.), 4),
        ]);
        let b = w.building(-10., 0., 10., 20.);
        w.door(b, 0., 0., DM, WU);
        w.door(b, 0., 20., DY, WU);
        for (x0, y0, sw_y, rail_y, off) in
            [(200., 10., 0., 5., false), (400., 10., 0., 5., true), (600., 0., -0.2, -0.1, false)]
        {
            let b = w.building(x0, y0, x0 + 20., y0 + 20.);
            w.door(b, x0 + 10., y0, DM, WU);
            w.way((x0 - 50., sw_y), (x0 + 50., sw_y), 4, EdgeKind::Sidewalk, 0);
            w.rail(&[(x0 - 50., rail_y), (x0 + 10., rail_y), (x0 + 50., rail_y)], off);
        }
        w.building(800., 0., 820., 20.);
        let (e, st) = w.finish_stats();
        let (front, back) = (e.ix.doors.attach_of(0), e.ix.doors.attach_of(1));
        assert!(
            e.r.graph().edges[front[0].edge as usize].kind == EdgeKind::Sidewalk
                && front.iter().all(|a| !a.through())
                && !back.is_empty()
                && back.iter().all(|a| a.through())
                && st.through_only == 1
                && e.ix.doors.attach_of(2).is_empty()
                && !e.ix.doors.attach_of(3).is_empty()
                && e.ix.doors.attach_of(4).is_empty()
                && (e.ix.doors.buildings.len(), e.ix.buildings_at(pt(810., 10.)).len()) == (5, 1)
        );
        let mut w = World::new();
        w.way((-100., -3.), (100., -3.), 10, EdgeKind::Sidewalk, 0);
        for (x0, y0, x1, y1) in
            [(0., 0., 20., 12.), (5., 12., 15., 18.), (-30., 12., 5., 30.), (15., 12., 40., 30.), (5., 21., 15., 40.)]
        {
            w.building(x0, y0, x1, y1);
        }
        let (r, x, b) = w.router();
        let reg = [
            Address { pos: pt(10., 10.), label: "Gartenweg 5".into() },
            Address { pos: pt(10., 17.), label: "Gartenweg 5.1".into() },
        ];
        let (d, st) = build(&b, &reg, &r, &x);
        let house =
            d.doors.iter().position(|x| x.pos.dist_m(&pt(10., 10.)) < 10.5 && x.pos.xy().1 < 11.).expect("house wall")
                as u32;
        let shed = d.doors.iter().position(|x| x.pos.dist_m(&pt(10., 18.)) < 0.5).expect("shed wall") as u32;
        assert!(
            st.register_doors == 2
                && !d.attach_of(house).is_empty()
                && d.attach_of(house).iter().all(|a| !a.through())
                && !d.attach_of(shed).is_empty()
                && d.attach_of(shed).iter().all(|a| a.through())
        );
    }
    #[test]
    fn door_selection_and_walls() {
        let e = scene(
            &[
                ((-100., -2.), (100., -2.), 10, EdgeKind::Sidewalk, EF_COVERED),
                br((150., 2.), (250., 2.), 10, EF_COVERED),
                fw((100., -2.), (150., 2.), 1),
            ],
            &[(0., 0., 20., 16.), (200., 0., 220., 16.)],
            &[(0, 10., 16., DM, WU), (1, 210., 3., DM, WY)],
        );
        assert!(
            e.ix.doors.attach_of(0).iter().all(|a| a.through()) && e.ix.doors.attach_of(1).iter().any(|a| !a.through())
        );
        for p in [NORMAL, STEP_FREE] {
            let (c, _, d) = e.chk((10., 12.), (50., -2.), &p, 600.);
            assert!(c.is_some() && d.wall && !d.step_free && d.approx_start.is_some());
        }
        let (_, w2, d2) = e.chk((210., 10.), (50., -2.), &STEP_FREE, 600.);
        assert!(w2.from.door.is_some() && !d2.wall && d2.step_free);
        let e = box_world(-3., &[(0., 0., 30., 16.)], &[(0, 25., 16., DY, WU), (0, 5., 0., DM, WY)]);
        for p in [NORMAL, STEP_FREE] {
            let (c, w1, d) = e.chk((25., 14.), (25., -3.), &p, 600.);
            assert!(c.is_some() && e.dkind(&w1.from) == Some(DM) && !d.wall && d.step_free && d.approx_start.is_none());
        }
        let e = box_world(-3., &[(0., 0., 20., 16.)], &[]);
        let (home, st) = (e.place(10., 8., &STEP_FREE), e.stop(50., -3., &STEP_FREE));
        let ((c, _, d), d2) = (e.rw(&home, &st, &STEP_FREE, 600.), e.rw(&st, &home, &STEP_FREE, 600.).2);
        assert!(
            home.in_building
                && home.joins.len() == 1
                && home.joins[0].wall
                && c.is_some()
                && d.wall
                && !d.step_free
                && d.approx_start == Some(1)
                && d2.wall
                && !d2.step_free
                && d2.approx_end.is_some()
        );
        let e = box_world(-0.3, &[(0., 0., 20., 16.)], &[(0, 10., 0., DM, WY)]);
        let (_, w1, d) = e.chk((3., 8.), (50., -0.3), &STEP_FREE, 600.);
        assert!(
            w1.from.door.is_some()
                && !d.wall
                && d.step_free
                && d.geometry.iter().any(|p| p.dist_m(&pt(10., 0.)) < 0.05)
                && d.geometry.windows(2).all(|s| !e.ix.through(s[0], s[1], 0.))
        );
        let b0 = (0., 0., 20., 16.);
        for (bldgs, wc, from, prof, want_wall, want_sf) in [
            (&[b0, (12., 4., 30., 12.)][..], WY, (15., 8.), STEP_FREE, true, false),
            (&[b0, (-20., 0., 0., 16.), (20., 0., 40., 16.)][..], WY, (0.2, 8.), STEP_FREE, false, true),
            (&[b0][..], WN, (10., 8.), NORMAL, false, false),
        ] {
            let e = box_world(-3., bldgs, &[(0, 10., 0., DM, wc)]);
            let (here, to) = (e.place(from.0, from.1, &prof), e.stop(60., -3., &prof));
            let w1 = e.walk(&here, &to, &prof);
            let d = e.draw(&here, &to, &w1);
            assert_eq!(
                (w1.from.wall, d.wall, d.step_free, d.approx_start.is_some()),
                (want_wall, want_wall, want_sf, want_wall)
            );
            if !want_wall {
                assert!(w1.from.door.is_some() && here.joins.iter().find(|j| j.door.is_some()).unwrap().doubt == 0);
            }
        }
        let jog = [(0., 0.), (8., 0.), (8., 2.), (9., 2.), (9., 0.), (20., 0.), (20., 16.), (0., 16.)];
        for (sw_ab, ring, dp, from, prof) in [
            (((-10., 25.), (100., 25.)), &U_RING[..], (25., 20.), (5., 15.), STEP_FREE),
            (((-10., -5.), (40., -5.)), &jog[..], (10., 0.), (6., 3.), NORMAL),
        ] {
            let mut w = World::new();
            w.way(sw_ab.0, sw_ab.1, 8, EdgeKind::Sidewalk, 0);
            w.poly(ring);
            w.door(0, dp.0, dp.1, DM, WY);
            let door = w.finish().place(from.0, from.1, &prof).joins.into_iter().find(|j| j.door.is_some()).unwrap();
            assert!(door.wall && door.doubt == 2);
        }
    }
    #[test]
    fn corner_door_facing_and_preferences() {
        let e = corner(&[
            (10., 0., DY, "Hauptstrasse 1"),
            (20., 10., DY, "Hauptstrasse 1"),
            (20., 14., DY, "Nebengasse 2"),
        ]);
        assert_eq!(
            (0..3).map(|d| e.ix.doors.door_faces(d)).collect::<Vec<_>>(),
            vec![DOOR_FACES_OWN, DOOR_FACES_OTHER, DOOR_FACES_OWN]
        );
        let end = corner(&[(10., 0., DY, "Hauptstrasse 1"), (20., 10., DY, "Hauptstrasse 1")]).place(10., 10., &NORMAL);
        assert!(door_pen(&end, 1) - door_pen(&end, 0) > DOOR_OTHER_STREET_M / 1.3 - 1.);
        let end = corner(&[(10., 0., DM, ""), (5., 0., DY, "")]).place(8., 10., &NORMAL);
        assert!(door_pen(&end, 1) - door_pen(&end, 0) > DOOR_NOT_MAIN_M / 1.3 - 0.5);
        let e = corner(&[(10., 0., DY, "Hauptstrasse 1"), (20., 14., DY, "Nebengasse 2")]);
        let [e1, e2, e3] = ["Nebengasse 2", "Hauptstrasse 1", "Bahnhofstrasse 9"]
            .map(|a| End::place_at(&e.r, Some(&e.ix), pt(12., 10.), &NORMAL, Some(a)));
        assert!(
            door_pen(&e1, 0) - door_pen(&e1, 1) > DOOR_OTHER_ADDRESS_M / 1.3 - 1.
                && door_pen(&e2, 1) - door_pen(&e2, 0) > DOOR_OTHER_ADDRESS_M / 1.3 - 1.
                && (door_pen(&e3, 0) - door_pen(&e3, 1)).abs() < 0.1
        );
    }
    #[test]
    fn point_and_door_reach_limits() {
        let e = scene(
            &[sw((-100., -3.), (100., -3.), 20), fw((-100., 103.), (100., 103.), 20)],
            &[(0., 0., 20., 100.)],
            &[(0, 10., 0., DM, WU)],
        );
        let (home, a, b2) = (e.place(10., 99., &NORMAL), e.stop(50., -3., &NORMAL), e.stop(50., 103., &NORMAL));
        let (c, (_, wb, db)) = (
            reach_costs(&e.r, &home, &[a.joins[0].snap, b2.joins[0].snap], &NORMAL, 900., 900.),
            e.rw(&home, &b2, &NORMAL, 900.),
        );
        assert!(
            home.joins.iter().any(|j| j.door.is_some())
                && home.joins.iter().any(|j| j.door.is_none())
                && c[0].is_some()
                && c[1].is_some()
                && wb.from.door.is_none()
                && db.wall
                && db.approx_start.is_some()
                && e.rw(&home, &a, &NORMAL, 900.).1.from.door.is_some()
        );
        let mut w = World::new();
        w.ways(&[
            fw((-20., 23.), (120., 23.), 10),
            sw((-20., -3.), (120., -3.), 10),
            ((120., -3.), (130., -3.), 1, EdgeKind::Steps, 0),
            sw((130., -3.), (190., -3.), 4),
        ]);
        let b = w.building(0., 0., 100., 20.);
        for i in 0..9 {
            w.door(b, 5. + 10. * i as f32, 20., DM, WU);
        }
        w.door(b, 50., 0., DoorKind::Garage, WU);
        let e = w.finish();
        let (c, w1, _) = e.chk((50., 15.), (80., -3.), &NORMAL, 600.);
        assert!(c.is_some() && e.dkind(&w1.from) == Some(DoorKind::Garage));
        let avoid = WalkProfile { stairs: StairsPref::Avoid, ..NORMAL };
        let (far, from) = (e.stop(180., -3., &avoid), e.place(50., 15., &avoid));
        let t = (0..from.joins.len())
            .filter_map(|k| {
                reach_costs(
                    &e.r,
                    &End { joins: vec![from.joins[k]], ..from.clone() },
                    &[far.joins[0].snap],
                    &avoid,
                    3600.,
                    3600.,
                )[0]
            })
            .map(|c| c.0.secs(1.3))
            .fold(f32::INFINITY, f32::min);
        assert!(
            reach_costs(&e.r, &from, &[far.joins[0].snap], &avoid, t + 1., t + 1.)[0].is_some()
                && reach_costs(&e.r, &from, &[far.joins[0].snap], &avoid, t - 2., t - 2.)[0].is_none()
        );
        let e = scene(
            &[sw((-100., -2.), (100., -2.), 20), fw((10., 13.), (60., 13.), 5), fw((60., 13.), (60., -2.), 1)],
            &[(0., 0., 20., 10.)],
            &[(0, 10., 10., DM, WU)],
        );
        let (home, to) = (e.place(10., 2., &NORMAL), e.stop(25., -2., &NORMAL));
        let (free, c) =
            (e.walk(&home, &to, &NORMAL), reach_costs(&e.r, &home, &[to.joins[0].snap], &NORMAL, 45., 45.)[0].unwrap());
        let secs = c.0.secs(1.3);
        let drawn = walk_within(&e.r, &home, &to, &NORMAL, Some(secs)).unwrap();
        let (d, alone) = (
            e.draw(&home, &to, &drawn),
            End { joins: home.joins.iter().filter(|j| j.door.is_none()).copied().collect(), ..home.clone() },
        );
        assert!(
            free.from.door.is_some()
                && free.secs > 60.
                && secs < 20.
                && home.joins[c.1].door.is_none()
                && (drawn.secs - secs).abs() < 0.5
                && drawn.from.door.is_none()
                && d.wall
                && d.approx_start.is_some()
                && !d.step_free
                && (reach_costs(&e.r, &alone, &[to.joins[0].snap], &NORMAL, 45., 45.)[0].unwrap().0.secs(1.3) - secs)
                    .abs()
                    < 0.01
        );
        let mut w = World::new();
        w.way((-20., -3.), (320., -3.), 20, EdgeKind::Sidewalk, 0);
        let b = w.building(0., 0., 300., 20.);
        for i in 0..300 {
            w.door(b, 0.5 + i as f32, 0., DY, WU);
        }
        let e = w.finish();
        let (here, main) = (e.place(150., 10., &NORMAL), snap_main(&e.r, pt(150., 10.), &NORMAL).unwrap());
        assert!(here.joins.len() <= 264 && here.joins.iter().any(|j| j.door.is_none() && j.snap.edge == main.edge));
    }
    #[test]
    fn bridge_and_ground_snapping() {
        for flags in [EF_BRIDGE, EF_BRIDGE | EF_COVERED] {
            let e = scene(
                &[
                    br((-100., 4.), (100., 4.), 4, flags),
                    fw((-100., 8.), (100., 8.), 4),
                    br((-100., 30.), (100., 30.), 4, EF_BRIDGE),
                ],
                &[],
                &[],
            );
            assert!(
                (snap_point(&e.r, pt(0., 0.), &NORMAL).unwrap().dist_m - 8.).abs() < 0.5
                    && (snap_point(&e.r, pt(0., 31.), &NORMAL).unwrap().dist_m - 1.).abs() < 0.5
            );
        }
        let cases: [BridgeCase; 4] = [
            (
                &[
                    ((-30., -1.82), (30., -1.82), 3, EdgeKind::Road, 0),
                    br((-50., 1.64), (50., 1.64), 5, EF_BRIDGE),
                    fw((50., 1.64), (300., 1.64), 10),
                ],
                (250., 1.64),
                true,
                false,
            ),
            (
                &[
                    br((-60., 1.64), (60., 1.64), 6, EF_BRIDGE),
                    fw((60., 1.64), (400., 1.64), 10),
                    fw((400., 1.64), (400., -26.), 1),
                    fw((-100., -26.), (400., -26.), 10),
                ],
                (300., -26.),
                true,
                false,
            ),
            (
                &[
                    fw((-300., 8.), (300., 8.), 12),
                    fw((300., 8.), (300., 25.), 1),
                    br((-300., 25.), (300., 25.), 12, EF_BRIDGE),
                    fw((-300., 25.), (-300., 200.), 4),
                ],
                (-300., 150.),
                false,
                false,
            ),
            (
                &[
                    br((-60., 1.64), (60., 1.64), 6, EF_BRIDGE),
                    fw((60., 1.64), (300., 1.64), 10),
                    ((-40., -1.82), (40., -1.82), 4, EdgeKind::Road, 0),
                    fw((40., -1.82), (60., 1.64), 1),
                    fw((-100., -26.), (500., -26.), 12),
                    fw((300., 1.64), (300., -26.), 1),
                ],
                (-80., -26.),
                false,
                true,
            ),
        ];
        for (ways, to_xy, want_bridge, check_far_doubt) in cases {
            let e = scene(ways, &[], &[]);
            if !want_bridge && !check_far_doubt {
                assert!((snap_point(&e.r, pt(0., 0.), &NORMAL).unwrap().dist_m - 8.).abs() < 0.5);
            }
            for p in [NORMAL, STEP_FREE] {
                let (here, to) = (e.place(0., 0., &p), e.stop(to_xy.0, to_xy.1, &p));
                let (w1, (c, w2, d)) = (e.walk(&here, &to, &p), e.rw(&here, &to, &p, 3600.));
                assert!(c.is_some() && !d.wall && e.draw(&here, &to, &w1).approx_start.is_none() && !w1.from.unsure);
                if check_far_doubt {
                    assert!(
                        here.joins.iter().any(|j| j.snap.dist_m > 20. && j.doubt == 1)
                            && w1.from.snap.dist_m < 2.
                            && w2.from.snap.dist_m < 2.
                    );
                } else {
                    assert_eq!(
                        (e.edge(&w1.from).flags & EF_BRIDGE != 0, e.edge(&w2.from).flags & EF_BRIDGE != 0),
                        (want_bridge, want_bridge)
                    );
                }
            }
        }
    }
    #[test]
    fn busy_road_and_detour_limits() {
        let e = scene(
            &[
                ((-100., -3.), (100., -3.), 20, EdgeKind::RoadBusy, 0),
                ((-100., -1.), (100., -1.), 20, EdgeKind::Sidewalk, EF_WHEELCHAIR_NO),
                fw((-100., -12.), (100., -12.), 20),
                fw((20., -12.), (30., -3.), 1),
            ],
            &[(-10., 0., 10., 20.)],
            &[(0, 0., 0., DM, WU)],
        );
        let home = e.place(0., 2., &STEP_FREE);
        let road: Vec<&Join> =
            home.joins.iter().filter(|j| j.door.is_some() && e.edge(j).kind == EdgeKind::RoadBusy).collect();
        assert!(
            !road.is_empty()
                && road.iter().all(|j| j.pen_s > 3. * j.line_m() / 1.3 - 0.1)
                && e.edge(&e.rw(&home, &e.stop(28., -3., &STEP_FREE), &STEP_FREE, 600.).1.from).kind
                    == EdgeKind::Footway
        );
        let e = scene(
            &[
                fw((-10., 0.), (0., 0.), 2),
                ((0., 0.), (100., 0.), 4, EdgeKind::RoadBusy, 0),
                fw((0., 0.), (0., 10.), 1),
                fw((0., 10.), (100., 10.), 4),
                fw((100., 10.), (100., 0.), 1),
                fw((100., 0.), (110., 0.), 2),
            ],
            &[],
            &[],
        );
        let (here0, to) = (e.place(-5., 1., &NORMAL), e.stop(105., 0., &NORMAL));
        let (p0, (c, w1, _)) = (e.walk(&here0, &to, &NORMAL).secs, e.rw(&here0, &to, &NORMAL, 95.));
        assert!(p0 > 95. && c.unwrap() <= 95. && (c.unwrap() - w1.secs).abs() < 0.5);
        let (limit, p) =
            (p0.floor(), WalkProfile { speed_mps: NORMAL.speed_mps * p0 / (p0.floor() + 0.0005), ..NORMAL });
        let here = e.place(-5., 1., &p);
        let preferred = e.walk(&here, &to, &p).secs;
        let quickest =
            e.r.quickest_between(&here.sources(), &to.sources(), &p)
                .map(|(i, j, q, _)| walk_of(&here, &to, i, j, q, &p).secs)
                .unwrap();
        let c = reach_costs(&e.r, &here, &[to.joins[0].snap], &p, limit, limit)[0]
            .map(|c| c.0.secs(p.speed_mps))
            .expect("reached");
        assert!(
            preferred > limit
                && preferred < limit + 0.001
                && quickest < limit - 5.
                && c.ceil() <= limit
                && reach_costs(&e.r, &here, &[to.joins[0].snap], &p, quickest.ceil() - 1., quickest.ceil() - 1.)[0]
                    .is_none()
        );
        let mut w = World::new();
        w.way((-60., 0.), (60., 0.), 6, EdgeKind::RoadBusy, 0);
        let (north, south) = (
            w.way((-60., 9.), (60., 9.), 6, EdgeKind::Sidewalk, 0),
            w.way((-60., -5.), (60., -5.), 6, EdgeKind::Sidewalk, 0),
        );
        let e = w.finish();
        let (end, on_way) = (e.place(0., 2., &NORMAL), |j: &Join, ns: &[u32]| ns.contains(&e.edge(j).a));
        let (n, s) = (
            end.joins.iter().find(|j| on_way(j, &north)).unwrap(),
            end.joins.iter().find(|j| on_way(j, &south)).unwrap(),
        );
        assert!(
            (n.line_m() - 7.).abs() < 0.1
                && (s.line_m() - 7.).abs() < 0.1
                && s.pen_s > n.pen_s + 5.
                && (
                    crosses_carriageway(&e.r, pt(0., 2.), s.snap.pos, s.snap.edge),
                    crosses_carriageway(&e.r, pt(0., 2.), n.snap.pos, n.snap.edge)
                ) == (Some(true), None)
        );
    }
    #[test]
    fn wall_and_track_doubt_tiers() {
        let mut w = World::new();
        w.ways(&[((25., 0.), (25., 30.), 3, EdgeKind::Corridor, EF_INDOOR), fw((25., 30.), (100., 30.), 3)]);
        w.poly(&U_RING);
        let (_, w1, d) = w.finish().chk((5., 15.), (90., 30.), &STEP_FREE, 600.);
        assert!(w1.from.wall && d.wall && d.approx_start.is_some() && !d.step_free);
        let e = scene(
            &[
                fw((-300., 38.), (200., 38.), 8),
                fw((-300., 38.), (-300., -57.), 4),
                fw((-300., -57.), (200., -57.), 8),
                fw((200., -57.), (900., -57.), 10),
            ],
            &[(-10., -40., 10., -20.)],
            &[],
        );
        for p in [NORMAL, STEP_FREE] {
            let (here, to) = (e.place(0., 0., &p), e.stop(850., -57., &p));
            let ((_, _, _, gen_wall), w1, (c, w2, _)) = (
                e.r.route_between(&here.sources(), &to.sources(), &p).unwrap(),
                e.walk(&here, &to, &p),
                e.rw(&here, &to, &p, 3600.),
            );
            let d = e.draw(&here, &to, &w1);
            assert!(
                here.joins.iter().any(|j| j.doubt == 1 && !j.wall)
                    && here.joins.iter().any(|j| j.doubt == 2 && j.wall)
                    && !w1.from.wall
                    && !d.wall
                    && d.approx_start.is_some()
                    && !d.step_free
                    && w1.secs > gen_wall
                    && c.is_some()
                    && !w2.from.wall
            );
        }
        let (c, w1, d) = scene(&[fw((-200., -57.), (900., -57.), 10)], &[(-10., -40., 10., -20.)], &[]).chk(
            (0., 0.),
            (850., -57.),
            &NORMAL,
            3600.,
        );
        assert!(c.is_some() && w1.from.unsure && d.approx_start.is_some() && !d.step_free);
        let e = scene(
            &[fw((-300., 15.), (300., 15.), 12), fw((-300., -30.), (300., -30.), 12)],
            &[(-10., -25., 10., -5.)],
            &[],
        );
        for p in [NORMAL, STEP_FREE] {
            let (here, targets, mut before) =
                (e.place(0., 0., &p), [e.snap(250., 15., &p), e.snap(20., -30., &p)], [false; 2]);
            for limit in [30., 60., 120., 300., 600., 1200.] {
                let c = reach_costs(&e.r, &here, &targets, &p, limit, limit);
                for (i, x) in c.iter().enumerate() {
                    assert!(x.is_some() || !before[i]);
                    before[i] = x.is_some();
                }
                assert!(
                    c[0].is_none_or(|(_, k)| !here.joins[k].unsure)
                        && c[1].is_none_or(|(_, k)| here.joins[k].unsure && here.joins[k].wall)
                );
            }
            let (_, w1, d) = e.rw(&here, &e.stop(20., -30., &p), &p, 1200.);
            assert!(before[0] && before[1] && w1.from.unsure && d.approx_start.is_some() && !d.step_free);
        }
        for (y, bldgs, to_y, want_wall) in [(20., &[(-10., 5., 10., 15.)][..], 21., true), (30., &[][..], 30., false)] {
            let e = scene(&[fw((-100., y), (100., y), 8)], bldgs, &[]);
            let link = e.snap(0., 0., &STEP_FREE);
            let (at, to) = (
                End::stop(&e.r, Some(&e.ix), pt(0., 0.), Some(link), false),
                End::stop(&e.r, Some(&e.ix), pt(80., to_y), Some(e.snap(80., y, &STEP_FREE)), false),
            );
            let d = e.draw(&at, &to, &e.walk(&at, &to, &STEP_FREE));
            assert!(d.approx_start.is_some() && !d.step_free && at.joins[0].wall == want_wall);
            if want_wall {
                assert!(
                    at.joins[0].unsure && !End::stop(&e.r, Some(&e.ix), pt(0., 0.), Some(link), true).joins[0].unsure
                );
            }
        }
        let mut w = World::new();
        w.ways(&[
            fw((-200., -2.), (200., -2.), 8),
            fw((-200., 10.), (200., 10.), 8),
            ((150., -2.), (150., 10.), 1, EdgeKind::Crossing, 0),
        ]);
        w.rail(&[(-300., 4.), (300., 4.)], false);
        let e = w.finish();
        for p in [NORMAL, STEP_FREE] {
            let (here, to) = (e.place(0., 0., &p), e.stop(0., 10., &p));
            let ((c1, w1, d1), (c2, w2, d2)) = (e.rw(&here, &to, &p, 3600.), e.rw(&here, &to, &p, 60.));
            assert!(
                here.joins.iter().any(|j| j.snap.dist_m > 9. && j.doubt == 2)
                    && c1.is_some()
                    && w1.from.doubt == 0
                    && d1.approx_start.is_none()
                    && w1.secs > 200.
                    && c2.is_some()
                    && w2.from.doubt == 2
                    && d2.approx_start.is_some()
                    && !d2.step_free
            );
        }
    }
    #[test]
    fn station_entry_and_stop_search_agreement() {
        let mut w = World::new();
        w.ways(&[
            sw((-50., -3.), (250., -3.), 30),
            fw((-50., 43.), (250., 43.), 30),
            ((-50., -3.), (-50., 43.), 4, EdgeKind::Steps, 0),
            br((250., -3.), (250., 43.), 4, EF_WHEELCHAIR_NO),
        ]);
        let kinds = [DM, DoorKind::Garage, DoorKind::Service, DY, DoorKind::Emergency];
        for i in 0..5 {
            let (x, b) = (40. * i as f32, w.building(40. * i as f32, 0., 40. * i as f32 + 30., 40.));
            w.door(b, x + 5., 0., kinds[i], if i % 2 == 0 { WY } else { WN });
            w.door(b, x + 25., 40., kinds[(i + 2) % 5], WU);
        }
        let (e, mut n) = (w.finish(), 0);
        for p in [NORMAL, STEP_FREE, WalkProfile { stairs: StairsPref::Avoid, ..NORMAL }] {
            for (k, (sx, sy)) in
                (0..20).flat_map(|k| [(-20., -3.), (120., 43.), (230., -3.)].into_iter().map(move |s| (k, s)))
            {
                let (home, to) = (e.place(3. + 9.7 * k as f32, 5. + (k * 7 % 30) as f32, &p), e.stop(sx, sy, &p));
                if walk(&e.r, &home, &to, &p).is_some() {
                    assert!(e.rw(&home, &to, &p, 3600.).0.is_some());
                    n += 1;
                }
            }
        }
        let e = scene(
            &[
                fw((-20., 1.4), (0., 1.4), 2),
                ((0., 1.4), (10., 1.4), 1, EdgeKind::Steps, 0),
                fw((10., 1.4), (60., 1.4), 5),
                fw((-50., -12.), (60., -12.), 11),
                fw((60., -12.), (60., 1.4), 1),
            ],
            &[],
            &[],
        );
        let station = End::station(&e.r, Some(&e.ix), pt(-5., 0.), &STEP_FREE);
        let (c, w1, _) = e.rw(&station, &e.stop(30., 1.4, &STEP_FREE), &STEP_FREE, 600.);
        assert!(
            n > 100 && station.joins.len() >= 2 && c.is_some() && w1.path.stairs_up == 0 && w1.path.stairs_down == 0
        );
    }
    #[test]
    fn kerb_drawing_along_roads() {
        let mk = |bldg: Option<BldgSpec>| {
            let mut w = World::new();
            w.way((0., 0.), (200., 0.), 4, EdgeKind::Road, 0);
            if let Some((x0, y0, x1, y1)) = bldg {
                w.building(x0, y0, x1, y1);
            }
            w.attrs_minor();
            w.finish()
        };
        let (e, near) = (mk(None), |p: LatLon, x: f32, y: f32| p.dist_m(&pt(x, y)) < 0.05);
        let to = e.place(180., -6., &NORMAL);
        let (_, _, d) = e.rw(&e.stop(20., -6., &NORMAL), &to, &NORMAL, 900.);
        assert!(
            near(d.geometry[0], 20., -6.)
                && near(*d.geometry.last().unwrap(), 180., -6.)
                && d.levels.len() == d.geometry.len()
                && d.head == 1
                && d.geometry[d.head as usize..=d.path_end as usize]
                    .iter()
                    .all(|p| (p.lat - pt(0., -2.5).lat).abs() <= 2)
        );
        let (_, w2, d) =
            e.rw(&End::stop(&e.r, None, pt(20., 0.), Some(e.snap(20., 0., &NORMAL)), false), &to, &NORMAL, 900.);
        assert!(
            d.head == 1
                && d.geometry.len() == w2.path.geometry.len() + 2
                && d.levels.len() == d.geometry.len()
                && near(d.geometry[0], 20., 0.)
                && near(d.geometry[1], 20., -2.5)
                && d.approx_start.is_none()
        );
        let e = mk(Some((40., -12., 160., -1.5)));
        let (_, _, d) = e.rw(&e.stop(20., -6., &NORMAL), &e.place(180., -6., &NORMAL), &NORMAL, 900.);
        assert!(d.geometry.windows(2).all(|s| !e.ix.through(s[0], s[1], 0.)));
    }
    #[test]
    fn island_escape_and_stop_islands() {
        let e =
            scene(&[fw((-150., 5.), (150., 5.), 10), ((-1000., -60.), (1000., -60.), 40, EdgeKind::Road, 0)], &[], &[]);
        assert!(e.r.on_island(e.snap(0., 5., &NORMAL).edge) && !e.r.on_island(e.snap(0., -60., &NORMAL).edge));
        for p in [NORMAL, STEP_FREE] {
            let (here, to) = (e.place(0., 0., &p), e.stop(600., -60., &p));
            let (c, w1, d) = e.rw(&here, &to, &p, 1200.);
            assert!(
                here.joins.iter().any(|j| !e.island(j) && j.unsure && j.doubt == 1)
                    && c.is_some()
                    && !e.island(&w1.from)
                    && (w1.from.line_m() - 60.).abs() < 1.
                    && d.approx_start.is_some()
                    && !d.step_free
            );
        }
        let (w1, off, to) = (
            e.walk(&e.place(-100., 0., &NORMAL), &e.stop(100., 5., &NORMAL), &NORMAL),
            e.place(0., -50., &NORMAL),
            e.stop(600., -60., &NORMAL),
        );
        assert!(
            e.island(&w1.from)
                && !w1.from.unsure
                && (w1.dist_m - 205.).abs() < 2.
                && off.joins.iter().any(|j| !e.island(j))
                && off.joins.len() == point_candidates(&e.r, pt(0., -50.), &NORMAL).len()
        );
        for end in [
            End::stop(&e.r, Some(&e.ix), pt(0., 6.), Some(e.snap(0., 5., &NORMAL)), false),
            End::free(&e.r, Some(&e.ix), pt(10., 4.), &NORMAL),
        ] {
            let w1 = e.walk(&end, &to, &NORMAL);
            assert!(end.joins.len() == 2 && !e.island(&end.joins[1]) && w1.from.unsure && !e.island(&w1.from));
        }
        let far = e.place(0., -460., &NORMAL);
        let (c, _, d) = e.rw(&far, &to, &NORMAL, 1200.);
        assert!(
            far.joins.len() == 1
                && far.joins[0].unsure
                && (far.joins[0].line_m() - 400.).abs() < 1.
                && c.is_some()
                && d.approx_start.is_some()
                && e.place(0., -1100., &NORMAL).joins.is_empty()
        );
        let mut e = scene(
            &[
                ((-750., 300.), (750., 300.), 30, EdgeKind::Corridor, EF_INDOOR),
                fw((-150., 5.), (150., 5.), 10),
                ((-1000., -60.), (1000., -60.), 40, EdgeKind::Road, 0),
            ],
            &[],
            &[],
        );
        let (pier, street, dock) = (e.snap(100., 5., &NORMAL), e.snap(600., -60., &NORMAL), e.snap(0., 300., &NORMAL));
        assert!(!e.r.on_island(dock.edge) && e.r.on_island(pier.edge));
        e.r.set_stops(&[pier.edge, street.edge]);
        let (c, w1, _) = e.chk((0., 290.), (600., -60.), &NORMAL, 1800.);
        let pway = e.r.graph().edge_way[pier.edge as usize];
        assert!(
            e.r.on_island(dock.edge)
                && !e.r.on_island(pier.edge)
                && !e.r.on_island(street.edge)
                && c.is_some()
                && !e.island(&w1.from)
                && e.place(-100., 0., &NORMAL).joins.iter().all(|j| e.island(j)
                    || j.snap.edge == pier.edge
                    || e.r.graph().edge_way[j.snap.edge as usize] == pway)
        );
    }
}
