//! Joins the timetable to the walking network: stop snapping (`StopLink`), side-of-road
//! (`SideInfo`), precomputed footpaths (`Footpaths`), building doors (`doors`, `register`),
//! and walk-end selection (`ends`). Rules: `kante/docs/WALK-ENDS.md`.

use kante_core::flat::{Arr, Strs};
use kante_core::geo::{planar, project_on_segment, BBox, CellGrid, LatLon};
use kante_core::*;
use kante_walk::{SnapOptions, WalkCost, WalkRouter};
use rayon::prelude::*;
use rustc_hash::{FxHashMap, FxHashSet};

pub struct LinkOptions {
    /// Footpaths are computed up to this walking time at `DEFAULT_SPEED_MPS`.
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
const VERTICAL: u32 = kind_bit(EdgeKind::Steps) | kind_bit(EdgeKind::Escalator) | kind_bit(EdgeKind::Lift);

struct Grid(CellGrid<u32>);

impl Grid {
    fn new(points: impl Iterator<Item = (u32, LatLon)>, cell: f32) -> Grid {
        let mut g = CellGrid::new(cell as f64);
        for (i, p) in points.filter(|(_, p)| !p.is_none()) {
            let (x, y) = p.xy();
            g.insert(x as f64, y as f64, i);
        }
        Grid(g)
    }
    fn around(&self, p: &LatLon, radius: f32, f: impl FnMut(u32)) {
        let (x, y) = p.xy();
        let r = radius * 1.03 + 1.0; // planar frame is up to 2 % off
        self.0.around(x as f64, y as f64, r as f64, f);
    }
}

fn project_on_edge(g: &WalkGraph, e: u32, p: &LatLon) -> (f32, LatLon, f32) {
    let geom = g.edge_geom(e);
    let (mut best, mut total) = ((0.0f32, geom[0], f32::MAX), 0.0f32);
    for w in geom.windows(2) {
        let seg = w[0].dist_m(&w[1]);
        let (t, d) = project_on_segment(p, &w[0], &w[1]);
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
    let table: [(u16, u8); 6] = [
        (Mode::Bus.bit() | Mode::OnDemand.bit(), 1),
        (Mode::Tram.bit(), 2 | 8),
        (Mode::Rail.bit() | Mode::RackRail.bit(), 4 | 8),
        (Mode::Metro.bit(), 8 | 4 | 2),
        (Mode::Boat.bit(), 16),
        (Mode::Funicular.bit() | Mode::Cableway.bit() | Mode::Lift.bit(), 32 | 4),
    ];
    let want = table.iter().fold(0u8, |w, &(bits, mask)| if stop_modes & bits != 0 { w | mask } else { w });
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

fn kind_rank(k: PlatformKind) -> u8 {
    match k {
        PlatformKind::PlatformWay => 0,
        PlatformKind::PlatformNode => 1,
        PlatformKind::StopPosition => 2,
    }
}

struct PlatformIndex<'a> {
    extract: &'a OsmExtract,
    graph: &'a WalkGraph,
    by_sloid: FxHashMap<&'a str, Vec<u32>>,
    by_edge: FxHashMap<u32, u32>,
    grid: Grid,
}

impl<'a> PlatformIndex<'a> {
    fn new(extract: &'a OsmExtract, graph: &'a WalkGraph) -> Self {
        let mut by_sloid: FxHashMap<&str, Vec<u32>> = FxHashMap::default();
        let mut by_edge: FxHashMap<u32, u32> = FxHashMap::default();
        for (i, p) in extract.platforms.iter().enumerate() {
            if !p.sloid.is_empty() {
                by_sloid.entry(p.sloid.as_str()).or_default().push(i as u32);
            }
            for &e in &p.edges {
                by_edge.insert(e, i as u32);
            }
        }
        let grid = Grid::new(extract.platforms.iter().enumerate().map(|(i, p)| (i as u32, p.pos)), 200.0);
        PlatformIndex { extract, graph, by_sloid, by_edge, grid }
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
        let better = |a: (u8, f32), b: (u8, f32)| a.0 < b.0 || (a.0 == b.0 && a.1 < b.1);
        if let Some(list) = self.by_sloid.get(stop.sloid.as_str()) {
            let mut best: Option<(u32, (u8, f32))> = None;
            for &pi in list {
                let d = self.distance(pi, &stop.pos);
                if d <= 150.0 {
                    let key = (kind_rank(self.extract.platforms[pi as usize].kind), d);
                    if best.is_none_or(|b| better(key, b.1)) {
                        best = Some((pi, key));
                    }
                }
            }
            if let Some((pi, _)) = best {
                return Some((pi, LinkMatch::Sloid));
            }
        }
        let railish = stop.modes & (Mode::Rail.bit() | Mode::RackRail.bit() | Mode::Metro.bit()) != 0;
        let (mut by_label, mut nearest) = (None::<(u32, (u8, f32))>, None::<(u32, (u8, f32))>);
        let search = if railish { 420.0 } else { 90.0 };
        self.grid.around(&stop.pos, search, |pi| {
            let pl = &self.extract.platforms[pi as usize];
            if !modes_compatible(stop.modes, pl.modes) || pl.pos.dist_m(&stop.pos) > search {
                return;
            }
            let d = self.distance(pi, &stop.pos);
            let foreign = pl.uic_ref != 0 && didok != 0 && pl.uic_ref != didok;
            let key = (kind_rank(pl.kind), d);
            if label_matches(&stop.label, &pl.refs) {
                let limit = if foreign { 15.0 } else if railish { 80.0 } else { 60.0 };
                if d <= limit && by_label.is_none_or(|b| better(key, b.1)) {
                    by_label = Some((pi, key));
                }
            } else if pl.kind != PlatformKind::StopPosition && !foreign && d <= 20.0 && (pl.refs.is_empty() || stop.label.is_empty()) && nearest.is_none_or(|b| better(key, b.1)) {
                nearest = Some((pi, key));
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
        let of_node = dsu.roots();
        let mut edges = vec![0u32; g.nodes.len()];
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
    Proj { cw: s.cw, name: s.name, dist: planar::dist(p, at), bearing, left: planar::orient(s.a, s.b, p) > 0.0, inside: raw > 0.0 && raw < 1.0, at }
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
    const MARGIN: i32 = 2;

    fn new(extract: &'a OsmExtract, stops: &[Stop]) -> Self {
        let mut map = CellGrid::new(64.0);
        let mut wanted: FxHashSet<(i32, i32)> = FxHashSet::default();
        for s in stops.iter().filter(|s| !s.pos.is_none()) {
            let (x, y) = s.pos.xy();
            let (cx, cy) = map.cell_of(x as f64, y as f64);
            for dx in -Self::MARGIN..=Self::MARGIN {
                for dy in -Self::MARGIN..=Self::MARGIN {
                    wanted.insert((cx + dx, cy + dy));
                }
            }
        }
        let chunks: Vec<Vec<_>> = extract
            .carriageways
            .par_iter()
            .enumerate()
            .map(|(ci, cw)| {
                let geom = &extract.carriageway_geom[cw.geom_off as usize..cw.geom_off as usize + cw.geom_len as usize];
                let mut out = Vec::new();
                for (si, w) in geom.windows(2).enumerate() {
                    let ((ax, ay), (bx, by)) = (w[0].xy(), w[1].xy());
                    seg_cells(map.size(), (ax as f64, ay as f64), (bx as f64, by as f64), |c| {
                        if wanted.contains(&c) {
                            out.push((c, (ci as u32, si as u16)));
                        }
                    });
                }
                out
            })
            .collect();
        for (k, v) in chunks.into_iter().flatten() {
            map.push(k, v);
        }
        Lines { extract, map }
    }

    fn around(&self, p: &LatLon) -> (LocalFrame, Vec<Seg>) {
        let frame = LocalFrame::new(*p);
        let mut out = Vec::new();
        if p.is_none() {
            return (frame, out);
        }
        let (x, y) = p.xy();
        let (cx, cy) = self.map.cell_of(x as f64, y as f64);
        let mut seen: FxHashSet<(u32, u16)> = FxHashSet::default();
        for dx in -Self::MARGIN..=Self::MARGIN {
            for dy in -Self::MARGIN..=Self::MARGIN {
                for &(ci, si) in self.map.cell((cx + dx, cy + dy)) {
                    if !seen.insert((ci, si)) {
                        continue;
                    }
                    let cw = &self.extract.carriageways[ci as usize];
                    let base = cw.geom_off as usize + si as usize;
                    let (a, b) = (self.extract.carriageway_geom[base], self.extract.carriageway_geom[base + 1]);
                    out.push(Seg { cw: ci, kind: cw.kind, name: cw.name, a: frame.xy32(a), b: frame.xy32(b) });
                }
            }
        }
        (frame, out)
    }
}

fn seg_cells(size: f64, a: (f64, f64), b: (f64, f64), mut f: impl FnMut((i32, i32))) {
    let cell = |x: f64, y: f64| kante_core::geo::grid::cell_of(size, x, y);
    let (x0, y0) = cell(a.0.min(b.0), a.1.min(b.1));
    let (x1, y1) = cell(a.0.max(b.0), a.1.max(b.1));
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
    let (rx, ry) = (q.0 - p.0, q.1 - p.1);
    let len = (rx * rx + ry * ry).sqrt();
    if len < 2.0 {
        return 0.0;
    }
    let mut worst = 0f32;
    for s in segs {
        let (sx, sy) = (s.b.0 - s.a.0, s.b.1 - s.a.1);
        let den = rx * sy - ry * sx;
        if den.abs() < 1e-6 {
            continue;
        }
        let (wx, wy) = (s.a.0 - p.0, s.a.1 - p.1);
        let (t, u) = ((wx * sy - wy * sx) / den, (wx * ry - wy * rx) / den);
        if !(0.0..=1.0).contains(&u) || t * len <= 1.5 || (1.0 - t) * len <= 0.5 {
            continue;
        }
        worst = worst.max(match s.kind {
            CarriagewayKind::Road if in_street => 0.0,
            CarriagewayKind::Road => 25.0,
            CarriagewayKind::TramTrack => 30.0,
            CarriagewayKind::RailTrack => 60.0,
        });
    }
    worst
}

fn standing_penalty(ed: &WalkEdge, on_rails: bool) -> f32 {
    let sw = ed.flags & EF_HAS_SIDEWALK != 0;
    match ed.kind {
        EdgeKind::Platform => if on_rails { -6.0 } else { -2.0 },
        EdgeKind::Sidewalk | EdgeKind::Footway | EdgeKind::Pedestrian | EdgeKind::Corridor => 0.0,
        EdgeKind::Path => 4.0,
        EdgeKind::Road => if sw { 5.0 } else { 9.0 },
        EdgeKind::RoadBusy => if sw { 8.0 } else { 14.0 },
        EdgeKind::Crossing => 12.0,
        EdgeKind::Steps | EdgeKind::Escalator | EdgeKind::Lift => 1e6,
    }
}

fn no_side() -> SideInfo {
    SideInfo { side: 255, ref_kind: 255, line_bearing: -1, ..Default::default() }
}

fn link_stop(stop: &Stop, didok: u32, idx: &PlatformIndex, comps: &Components, router: &WalkRouter, segs: &(LocalFrame, Vec<Seg>)) -> StopLink {
    let none = StopLink { matched: LinkMatch::None, snap: Snap { edge: NONE, frac: 0.0, pos: stop.pos, dist_m: 0.0 }, level: LEVEL_NONE, osm_id: 0, osm_type: 0, side: no_side() };
    if stop.pos.is_none() {
        return none;
    }
    let g = router.graph();
    let found = idx.find(stop, didok);
    let platform = found.map(|(pi, _)| &idx.extract.platforms[pi as usize]);

    if let Some(pl) = platform.filter(|pl| pl.kind == PlatformKind::PlatformWay && !pl.edges.is_empty()) {
        let best = pl
            .edges
            .iter()
            .map(|&e| {
                let (frac, pos, d) = project_on_edge(g, e, &stop.pos);
                (e, frac, pos, d)
            })
            .min_by(|a, b| a.3.total_cmp(&b.3));
        if let Some((edge, frac, pos, dist_m)) = best.filter(|b| comps.is_main(g, b.0)) {
            let level = if pl.level != LEVEL_NONE { pl.level } else { g.edges[edge as usize].level_a };
            return StopLink { matched: found.unwrap().1, snap: Snap { edge, frac, pos, dist_m }, level, osm_id: pl.osm_id, osm_type: pl.osm_type, side: no_side() };
        }
    }

    let level = platform.map_or(LEVEL_NONE, |pl| pl.level);
    let node_pole = platform.filter(|pl| pl.kind == PlatformKind::PlatformNode).map(|pl| pl.pos);
    let lvl = Some(if level == LEVEL_NONE { 0 } else { level });
    let on_rails = stop.modes & (Mode::Rail.bit() | Mode::RackRail.bit() | Mode::Metro.bit() | Mode::Tram.bit() | Mode::Funicular.bit()) != 0;
    let (frame, segs) = segs;
    for (max_dist_m, level_filter) in [(30.0, lvl), (30.0, None), (80.0, lvl), (80.0, None), (200.0, None)] {
        let opts = SnapOptions { max_dist_m, level: level_filter, profile: None, exclude_kinds: VERTICAL };
        let mut best: Option<(f32, Snap)> = None;
        for (pole, handicap) in std::iter::once((stop.pos, 0.0)).chain(node_pole.map(|p| (p, 0.3 * p.dist_m(&stop.pos)))) {
            let at = frame.xy32(pole);
            let in_street = segs.iter().any(|s| s.kind == CarriagewayKind::TramTrack && project(at, s).dist <= 2.0);
            for snap in router.snap_candidates(pole, &opts, 24) {
                let ed = &g.edges[snap.edge as usize];
                let d = snap.dist_m;
                let foreign = ed.kind == EdgeKind::Platform
                    && idx.by_edge.get(&snap.edge).is_some_and(|&pi| !modes_compatible(stop.modes, idx.extract.platforms[pi as usize].modes));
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
            let ed = &g.edges[snap.edge as usize];
            return StopLink {
                matched: found.map_or(LinkMatch::Nearest, |f| f.1),
                snap,
                level: if level != LEVEL_NONE { level } else { ed.level_a },
                osm_id: platform.map_or(0, |p| p.osm_id),
                osm_type: platform.map_or(0, |p| p.osm_type),
                side: no_side(),
            };
        }
    }
    none
}

fn in_tunnel(router: &WalkRouter, at: LatLon) -> bool {
    let only_roads = !(kind_bit(EdgeKind::Road) | kind_bit(EdgeKind::RoadBusy));
    let c = router.snap_candidates(at, &SnapOptions { max_dist_m: 1.0, level: None, profile: None, exclude_kinds: only_roads }, 4);
    let g = router.graph();
    !c.is_empty() && c.iter().all(|s| g.edges[s.edge as usize].flags & EF_TUNNEL != 0)
}

fn side_of(stop: &Stop, link: &StopLink, lines: &Lines, router: &WalkRouter, segs: &(LocalFrame, Vec<Seg>)) -> SideInfo {
    let tram = stop.modes & Mode::Tram.bit() != 0;
    let rail = stop.modes & (Mode::Rail.bit() | Mode::RackRail.bit() | Mode::Metro.bit() | Mode::Funicular.bit()) != 0;
    let road = stop.modes & (Mode::Bus.bit() | Mode::OnDemand.bit()) != 0;
    if stop.pos.is_none() || !(tram || rail || road) {
        return no_side();
    }
    let ((frame, segs), g) = (segs, router.graph());
    let reg = frame.xy32(stop.pos);
    let identified = matches!(link.matched, LinkMatch::Sloid | LinkMatch::Label);
    let beside_object = link.matched == LinkMatch::Nearest && link.osm_id != 0 && stop.precision == Precision::Edge && link.snap.dist_m <= 12.0;
    let on_foot = link.matched != LinkMatch::None && !matches!(g.edges[link.snap.edge as usize].kind, EdgeKind::Road | EdgeKind::RoadBusy | EdgeKind::Crossing);
    let stand = (on_foot && link.snap.dist_m <= 30.0 && (identified || beside_object)).then(|| frame.xy32(link.snap.pos));

    let nearest = |k: CarriagewayKind, p: (f32, f32)| -> Vec<Proj> {
        let mut per: FxHashMap<u32, Proj> = FxHashMap::default();
        for s in segs.iter().filter(|s| s.kind == k) {
            let pr = project(p, s);
            let e = per.entry(s.cw).or_insert(pr);
            if pr.dist < e.dist {
                *e = pr;
            }
        }
        let mut v: Vec<Proj> = per.into_values().collect();
        v.sort_by(|a, b| a.dist.total_cmp(&b.dist));
        v
    };
    let on = |cw: u32, p: (f32, f32)| segs.iter().filter(|s| s.cw == cw).map(|s| project(p, s)).min_by(|a, b| a.dist.total_cmp(&b.dist));
    let reference = |cw: u32| -> Option<((f32, f32), Proj)> {
        let pr = on(cw, reg).filter(|p| p.dist >= 2.0).map(|p| (reg, p));
        let ps = stand.and_then(|s| on(cw, s).filter(|p| p.dist >= 1.0 && p.dist <= 30.0).map(|p| (s, p)));
        if identified { ps.or(pr) } else { pr.or(ps) }
    };
    let whole_street = |name: u32, point: (f32, f32), bearing: f32| {
        nearest(CarriagewayKind::Road, point)
            .iter()
            .filter(|p| p.name == name && p.dist <= 40.0)
            .all(|p| p.dist >= 1.0 && angle_between(p.side_bearing(), bearing) <= 60.0)
    };
    let name_of = |i: u32| lines.extract.carriageway_names[i as usize].clone();
    let order: &[(CarriagewayKind, f32)] = if rail {
        &[(CarriagewayKind::RailTrack, 25.0), (CarriagewayKind::TramTrack, 15.0)]
    } else if tram {
        if road { &[(CarriagewayKind::TramTrack, 12.0), (CarriagewayKind::Road, 30.0)] } else { &[(CarriagewayKind::TramTrack, 15.0), (CarriagewayKind::Road, 30.0)] }
    } else {
        &[(CarriagewayKind::Road, 30.0)]
    };

    for &(k, limit) in order {
        let mut cands = nearest(k, reg);
        cands.retain(|p| p.dist <= limit);
        if cands.is_empty() {
            continue;
        }
        let mut line = cands[0];
        if k == CarriagewayKind::Road {
            if let Some(surface) = cands.iter().take(4).find(|p| !in_tunnel(router, frame.ll32(p.at))) {
                line = *surface;
            }
        }
        let mut info = SideInfo { street: String::new(), place: String::new(), side: 255, ref_kind: k as u8, dist_m: line.dist, line_bearing: (line.bearing % 180.0) as i16 };
        if let Some(named) = nearest(CarriagewayKind::Road, reg).into_iter().find(|p| p.name != 0 && p.dist <= 25.0) {
            info.place = name_of(named.name);
        }
        let Some((point, mut pr)) = reference(line.cw) else {
            if k == CarriagewayKind::Road && line.name != 0 {
                info.street = name_of(line.name);
            }
            return info;
        };
        match k {
            CarriagewayKind::Road => {
                if pr.name == 0 {
                    if let Some(named) = nearest(k, point).into_iter().find(|p| p.name != 0 && p.dist <= 25.0 && p.dist >= 1.0) {
                        pr = named;
                    }
                }
                if pr.name != 0 && whole_street(pr.name, point, pr.side_bearing()) {
                    info.street = name_of(pr.name);
                }
            }
            CarriagewayKind::TramTrack | CarriagewayKind::RailTrack => {
                let reach = if k == CarriagewayKind::TramTrack { 12.0 } else { 20.0 };
                let island = nearest(k, point)
                    .iter()
                    .any(|o| o.cw != pr.cw && o.inside && o.dist >= 1.0 && o.dist <= reach && angle_between(o.side_bearing(), pr.side_bearing()) > 120.0);
                if island {
                    info.dist_m = pr.dist;
                    return info;
                }
                if k == CarriagewayKind::TramTrack {
                    if let Some(named) = nearest(CarriagewayKind::Road, point).into_iter().find(|p| p.name != 0 && p.dist <= 25.0) {
                        if whole_street(named.name, point, pr.side_bearing()) {
                            info.street = name_of(named.name);
                        }
                    }
                }
            }
        }
        info.side = (((pr.side_bearing() + 22.5) / 45.0) as usize % 8) as u8;
        info.dist_m = pr.dist;
        info.line_bearing = (pr.bearing % 180.0) as i16;
        return info;
    }
    no_side()
}

fn footpaths(tt: &Timetable, router: &WalkRouter, links: &[FlatStopLink], profile: &WalkProfile, max_s: f32, better: Option<&Footpaths>) -> Footpaths {
    let n = tt.stops.len();
    let grid = Grid::new(tt.stops.iter().enumerate().map(|(i, s)| (i as u32, s.pos)), 300.0);
    let radius = max_s * profile.speed_mps;
    let pack = |v: f32| v.ceil().min(65535.0) as u16;
    let rows: Vec<Vec<(StopIdx, u16, u16)>> = (0..n as u32)
        .into_par_iter()
        .map(|s| {
            let stop = &tt.stops[s as usize];
            if stop.pos.is_none() {
                return Vec::new();
            }
            let mut near = Vec::new();
            grid.around(&stop.pos, radius, |t| {
                if t != s && tt.stops[t as usize].pos.dist_m(&stop.pos) <= radius {
                    near.push(t);
                }
            });
            near.sort_unstable();
            let (mut out, mut reached) = (Vec::new(), FxHashSet::default());
            let (from, from_snap) = (&links[s as usize], links[s as usize].snap());
            if from.matched != LinkMatch::None {
                let targets: Vec<StopIdx> = near.iter().copied().filter(|&t| links[t as usize].matched != LinkMatch::None).collect();
                let snaps: Vec<Snap> = targets.iter().map(|&t| links[t as usize].snap()).collect();
                let mut push = |k: usize, c: WalkCost, out: &mut Vec<(StopIdx, u16, u16)>| {
                    let var = c.var_m + from_snap.dist_m + snaps[k].dist_m;
                    if walk_secs(var, c.fix_s, profile.speed_mps) > max_s {
                        return false;
                    }
                    reached.insert(targets[k]);
                    out.push((targets[k], pack(var), pack(c.fix_s)));
                    true
                };
                let mut left = Vec::new();
                for (k, c) in router.one_to_many(&from_snap, &snaps, profile, max_s).into_iter().enumerate() {
                    if !c.is_some_and(|c| push(k, c, &mut out)) {
                        left.push(k);
                    }
                }
                if !left.is_empty() {
                    let sub: Vec<Snap> = left.iter().map(|&k| snaps[k]).collect();
                    for (j, r) in router.quickest_many(&[(from_snap, 0.0, 0.0)], &sub, profile, max_s).into_iter().enumerate() {
                        if let Some((_, c)) = r {
                            push(left[j], c, &mut out);
                        }
                    }
                }
            }
            let mut long: FxHashMap<StopIdx, (f32, f32)> = FxHashMap::default();
            if from.matched != LinkMatch::None {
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
                if !far.is_empty() {
                    let snaps: Vec<Snap> = far.iter().map(|&t| links[t as usize].snap()).collect();
                    for (j, r) in router.quickest_many(&[(from_snap, 0.0, 0.0)], &snaps, profile, 3.0 * max_s).into_iter().enumerate() {
                        if let Some((_, c)) = r {
                            long.insert(far[j], (c.var_m + from_snap.dist_m + snaps[j].dist_m, c.fix_s));
                        }
                    }
                }
            }
            for &t in &near {
                if reached.contains(&t) {
                    continue;
                }
                if let Some(&(var, fix)) = long.get(&t) {
                    out.push((t, pack(var), pack(fix)));
                    continue;
                }
                let other = &tt.stops[t as usize];
                let d = other.pos.dist_m(&stop.pos);
                let same_station = other.station == stop.station;
                let unlinked = from.matched == LinkMatch::None || links[t as usize].matched == LinkMatch::None;
                if (same_station && d <= 450.0) || (unlinked && d <= 250.0) {
                    let (mut var, mut fix) = (d * 1.5 + 10.0, 0.0f32);
                    if let Some((v, f)) = better.and_then(|b| b.get(s, t)) {
                        var = var.max(v as f32);
                        fix = f as f32 + 2.0 * LIFT_S;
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
    let total: usize = rows.iter().map(Vec::len).sum();
    let (mut off, mut edges) = (Vec::with_capacity(n + 1), Vec::with_capacity(total));
    for row in rows {
        off.push(edges.len() as u32);
        edges.extend(row.into_iter().map(|(to, var_m, fix_s)| FootpathEdge { to, var_m, fix_s }));
    }
    off.push(edges.len() as u32);
    Footpaths { off: off.into(), edges: edges.into(), derived: Default::default() }
}

fn compute_stop_links(tt: &Timetable, router: &WalkRouter, extract: &OsmExtract) -> (Arr<FlatStopLink>, Strs) {
    let graph = router.graph();
    let mut area = BBox::empty();
    for p in graph.nodes.iter().step_by(16) {
        area.extend(p);
    }
    let area = BBox { min: LatLon { lat: area.min.lat - 20_000, lon: area.min.lon - 30_000 }, max: LatLon { lat: area.max.lat + 20_000, lon: area.max.lon + 30_000 } };
    let (idx, comps, lines) = (PlatformIndex::new(extract, graph), Components::new(graph), Lines::new(extract, &tt.stops));
    let links: Vec<StopLink> = tt
        .stops
        .par_iter()
        .map(|stop| {
            let didok = tt.stations[stop.station as usize].didok;
            if !area.contains(&stop.pos) {
                return link_stop(&Stop { pos: LatLon::NONE, ..stop.clone() }, didok, &idx, &comps, router, &(LocalFrame::new(stop.pos), Vec::new()));
            }
            let segs = lines.around(&stop.pos);
            let mut l = link_stop(stop, didok, &idx, &comps, router, &segs);
            l.side = side_of(stop, &l, &lines, router, &segs);
            l
        })
        .collect();
    LinkData::pack_links(&links)
}

fn assemble_link_data(tt: &Timetable, router: &WalkRouter, flat_links: Arr<FlatStopLink>, side_strings: Strs, opts: &LinkOptions) -> LinkData {
    let graph = router.graph();
    let normal = footpaths(tt, router, &flat_links, &WalkProfile::normal(DEFAULT_SPEED_MPS), opts.max_transfer_s, None);
    let step_free = footpaths(tt, router, &flat_links, &WalkProfile::step_free(DEFAULT_SPEED_MPS), opts.max_transfer_s, Some(&normal));
    let few = Footpaths::merge_few(&normal, &step_free);
    let mut walk_bbox = BBox::empty();
    for p in graph.nodes.iter().step_by(64) {
        walk_bbox.extend(p);
    }
    LinkData { links: flat_links, side_strings, normal, step_free, few, graph: graph_fingerprint(graph), timetable: tt.stops_fingerprint(), slopes: slopes_fingerprint(&graph.slopes), walk_bbox }
}

pub fn link(tt: &Timetable, router: &WalkRouter, extract: &OsmExtract, opts: &LinkOptions) -> LinkData {
    let (flat_links, side_strings) = compute_stop_links(tt, router, extract);
    assemble_link_data(tt, router, flat_links, side_strings, opts)
}

/// [`link`] taking `extract` by value so it is dropped before footpath routing begins.
pub fn link_from(tt: &Timetable, router: &WalkRouter, extract: OsmExtract, opts: &LinkOptions) -> LinkData {
    let (flat_links, side_strings) = compute_stop_links(tt, router, &extract);
    drop(extract);
    assemble_link_data(tt, router, flat_links, side_strings, opts)
}

/// Human-readable summary of how well the linking went, for the build log.
pub fn report(tt: &Timetable, data: &LinkData) -> String {
    use std::fmt::Write;
    let (mut by, mut far, mut side) = ([0usize; 4], 0, 0);
    let mut modes: Vec<(Mode, [usize; 6])> = Mode::ALL.iter().map(|m| (*m, [0; 6])).collect();
    let mut none_mode = [0usize; 6];
    for (stop, l) in tt.stops.iter().zip(data.links.iter()) {
        by[l.matched as usize] += 1;
        let is_far = l.matched != LinkMatch::None && l.snap_dist_m > 25.0;
        far += is_far as usize;
        side += (l.side_side <= 7) as usize;
        let row = modes.iter_mut().find(|(m, _)| stop.modes & m.bit() != 0).map_or(&mut none_mode, |(_, r)| r);
        let col = match l.matched {
            LinkMatch::Sloid => 0,
            LinkMatch::Label => 1,
            LinkMatch::Nearest => 2,
            LinkMatch::None => 3,
        };
        row[col] += 1;
        row[4] += is_far as usize;
        row[5] += (l.side_side <= 7) as usize;
    }
    let mut out = format!(
        "{} stops: {} by sloid, {} by label, {} by nearest edge, {} unlinked; {} snapped more than 25 m away; {} with a side of road; footpaths {} normal / {} step-free",
        tt.stops.len(),
        by[LinkMatch::Sloid as usize],
        by[LinkMatch::Label as usize],
        by[LinkMatch::Nearest as usize],
        by[LinkMatch::None as usize],
        far,
        side,
        data.normal.len(),
        data.step_free.len()
    );
    let _ = write!(out, "\n  {:<10} {:>7} {:>7} {:>8} {:>9} {:>6} {:>7}", "mode", "sloid", "label", "nearest", "unlinked", ">25 m", "side");
    for (name, row) in modes.iter().map(|(m, r)| (m.as_str(), r)).chain(std::iter::once(("(no line)", &none_mode))) {
        if row.iter().sum::<usize>() > 0 {
            let _ = write!(out, "\n  {:<10} {:>7} {:>7} {:>8} {:>9} {:>6} {:>7}", name, row[0], row[1], row[2], row[3], row[4], row[5]);
        }
    }
    let mut busiest: Vec<usize> = (0..tt.stations.len()).collect();
    busiest.sort_by_key(|&i| std::cmp::Reverse(tt.stations[i].weight));
    let mut lines = Vec::new();
    for &i in busiest.iter().take(30) {
        let st = &tt.stations[i];
        for &s in &st.stops {
            let (stop, l) = (&tt.stops[s as usize], &data.links[s as usize]);
            if l.matched == LinkMatch::None {
                lines.push(format!("{} [{}]: unlinked", st.name, stop.label));
            } else if l.snap_dist_m > 25.0 {
                lines.push(format!("{} [{}]: {:.0} m ({:?})", st.name, stop.label, l.snap_dist_m, l.matched));
            }
        }
    }
    let _ = write!(out, "\n  30 busiest stations: {} stops unlinked or more than 25 m from their registry point{}", lines.len(), if lines.is_empty() { "" } else { ":" });
    for l in lines {
        let _ = write!(out, "\n    {l}");
    }
    out
}

/// Official Swiss building address register (swisstopo "Amtliches Gebäudeadressverzeichnis").
pub mod register {
    use anyhow::{bail, Context, Result};
    use kante_core::geo::{BBox, LatLon};
    pub use kante_core::swiss::lv95_to_wgs84;
    use kante_core::swiss::{split_csv, LV95_E, LV95_N};
    use std::io::{BufRead, BufReader};
    use std::path::Path;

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

    /// The register has ~3.2M real addresses; fewer than this indicates a truncated/wrong file.
    pub const MIN_ADDRESSES: usize = 1_000_000;

    pub fn read(zip_path: &Path, bbox: Option<&BBox>) -> Result<Vec<Address>> {
        let mut out = Vec::new();
        for_each(zip_path, bbox, |r| out.push(Address { pos: r.pos, label: format!("{} {}", r.street, r.number).trim().to_string() }))?;
        Ok(out)
    }

    pub fn for_each(zip_path: &Path, bbox: Option<&BBox>, mut f: impl FnMut(&Row)) -> Result<usize> {
        let file = std::fs::File::open(zip_path).with_context(|| format!("open {}", zip_path.display()))?;
        let mut z = zip::ZipArchive::new(file).with_context(|| format!("{} is not a zip file", zip_path.display()))?;
        let name = (0..z.len())
            .filter_map(|i| z.by_index(i).ok().and_then(|e| e.name().ok().map(|n| n.into_owned())))
            .find(|n| n.ends_with(".csv"))
            .context("no .csv in the register's zip")?;
        let mut lines = BufReader::with_capacity(1 << 20, z.by_name(&name)?).lines();
        let head = lines.next().context("empty register")??;
        let cols: Vec<&str> = head.trim_start_matches('\u{feff}').split(';').collect();
        let col = |c: &str| cols.iter().position(|x| *x == c).with_context(|| format!("register: no column {c}"));
        let opt = |c: &str| cols.iter().position(|x| *x == c);
        let (status, number, east, north, street) = (col("ADR_STATUS")?, col("ADR_NUMBER")?, col("ADR_EASTING")?, col("ADR_NORTHING")?, col("STN_LABEL")?);
        let (zip_label, com, canton) = (opt("ZIP_LABEL"), opt("COM_NAME"), opt("COM_CANTON"));
        let (mut valid, mut r) = (0usize, Vec::with_capacity(cols.len()));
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
            let (postcode, locality) = zip_label.map_or(("", ""), |i| split_zip_label(&r[i]));
            let get = |i: Option<usize>| i.map_or("", |i| r[i].trim());
            f(&Row { pos, street: r[street].trim(), number: r[number].trim(), postcode, locality, municipality: get(com), canton: get(canton) });
        }
        if valid < MIN_ADDRESSES {
            bail!("{}: only {valid} real addresses with coordinates in Switzerland; the file looks cut short or broken", zip_path.display());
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
    use crate::register::Address;
    use kante_core::geo::grid::FrozenGrid;
    use kante_core::geo::{planar, CellGrid, LatLon};
    use kante_core::walk::*;
    use kante_osm::buildings::BuildingsRaw;
    use kante_walk::{SnapOptions, WalkRouter};
    use rayon::prelude::*;
    use rustc_hash::FxHashMap;

    const CELL: f64 = 50.0;
    const ATTACH_MAX_M: f32 = 80.0;
    const MAX_ATTACH: usize = 3;
    pub const DETOUR_FACTOR: f32 = 4.0;
    pub const WALL_M: f32 = 200.0;

    pub(crate) type P = (f32, f32);
    pub(crate) const NO_STEP: u32 = (1 << EdgeKind::Steps as u8) | (1 << EdgeKind::Escalator as u8) | (1 << EdgeKind::Lift as u8);

    pub fn line_weight_m(dist_m: f32, busy_road: bool, wall: bool) -> f32 {
        let f = if busy_road { DETOUR_FACTOR } else { 1.0 } * if wall { DETOUR_FACTOR } else { 1.0 };
        dist_m * f + if wall { WALL_M } else { 0.0 }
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
        if !kante_walk::rules::is_on(kante_walk::rules::LINES) {
            return None;
        }
        let (g, len) = (router.graph(), p.dist_m(&q));
        if len < 1.0 {
            return None;
        }
        let mut bb = kante_core::geo::BBox::empty();
        bb.extend(&p);
        bb.extend(&q);
        let ((pp, qq), way) = ((p.xy(), q.xy()), g.edge_way.get(target as usize).copied().unwrap_or(0));
        let attrs = g.attrs.fits(g).then_some(&g.attrs);
        let mut found: Option<bool> = None;
        for e in router.edges_in(&bb) {
            let ed = &g.edges[e as usize];
            if e == target
                || !matches!(ed.kind, EdgeKind::Road | EdgeKind::RoadBusy)
                || ed.flags & (EF_TUNNEL | EF_BRIDGE | EF_INDOOR) != 0
                || !matches!(ed.level_a, LEVEL_NONE | 0)
                || (way != 0 && g.edge_way[e as usize] == way)
            {
                continue;
            }
            if g.edge_geom(e).windows(2).any(|w| planar::hit(pp, qq, w[0].xy(), w[1].xy()).is_some_and(|t| t * len > 0.5 && t * len < len - 0.5)) {
                let busy = ed.kind == EdgeKind::RoadBusy || attrs.is_some_and(|a| a.road(e) >= RC_TERTIARY || a.edge(e) & EA_SIDEWALK_SEPARATE != 0);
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
        let nbs = std::iter::once(nb).chain(parts).filter(|s| !s.is_empty()).collect();
        (street, nbs)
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
        let g = router.graph();
        let roads = (1u32 << EdgeKind::Road as u8) | (1 << EdgeKind::RoadBusy as u8) | (1 << EdgeKind::Pedestrian as u8);
        let opts = SnapOptions { max_dist_m: 30.0, level: Some(0), profile: None, exclude_kinds: !roads };
        let p = pos.xy();
        for s in router.snap_candidates(pos, &opts, 8) {
            let (ed, name) = (&g.edges[s.edge as usize], g.edge_name(s.edge));
            let off_ground = ed.flags & (EF_BRIDGE | EF_INDOOR) != 0 || (ed.flags & EF_TUNNEL != 0 && ed.flags & EF_COVERED == 0);
            if !name.is_empty() && !off_ground && !plan.through(p, s.pos.xy(), 0.0, scratch) {
                return if same_street(name, street) { DOOR_FACES_OWN } else { DOOR_FACES_OTHER };
            }
        }
        DOOR_FACES_UNKNOWN
    }

    struct BoxGrid(CellGrid<u32>);

    impl Default for BoxGrid {
        fn default() -> Self {
            BoxGrid(CellGrid::new(CELL))
        }
    }

    impl BoxGrid {
        fn insert(&mut self, i: u32, x0: f32, y0: f32, x1: f32, y1: f32) {
            let (x0, y0, x1, y1) = (x0 as f64, y0 as f64, x1 as f64, y1 as f64);
            if self.0.box_cell_count(x0, y0, x1, y1) <= 2500 {
                self.0.insert_box(x0, y0, x1, y1, i);
            }
        }
        fn around(&self, x: f32, y: f32, r: f32, out: &mut Vec<u32>) {
            out.clear();
            self.0.around(x as f64, y as f64, r as f64, |i| out.push(i));
            out.sort_unstable();
            out.dedup();
        }
    }

    #[derive(Default)]
    struct RingScratch {
        rings: Vec<Vec<P>>,
        ts: Vec<f32>,
        samples: Vec<f32>,
        pieces: Vec<(bool, bool)>,
    }

    impl RingScratch {
        fn decode(&mut self, origin: LatLon, packed: &[[i16; 2]]) -> (usize, [f32; 4]) {
            let (mut n, mut x0, mut y0, mut x1, mut y1) = (0usize, f32::MAX, f32::MAX, f32::MIN, f32::MIN);
            for ring in packed.split(|d| *d == RING_BREAK) {
                if n == self.rings.len() {
                    self.rings.push(Vec::with_capacity(ring.len()));
                }
                let buf = &mut self.rings[n];
                buf.clear();
                for d in ring {
                    let p = LatLon { lat: origin.lat + d[0] as i32 * 10, lon: origin.lon + d[1] as i32 * 10 }.xy();
                    if n == 0 {
                        (x0, y0, x1, y1) = (x0.min(p.0), y0.min(p.1), x1.max(p.0), y1.max(p.1));
                    }
                    buf.push(p);
                }
                n += 1;
            }
            (n, [x0, y0, x1, y1])
        }
    }

    #[allow(clippy::too_many_arguments)]
    fn through_one_building(p: P, q: P, len: f32, limit: f32, rings: &[Vec<P>], aabb: Option<[f32; 4]>, ts: &mut Vec<f32>, samples: &mut Vec<f32>, pieces: &mut Vec<(bool, bool)>) -> bool {
        if let Some([bx0, by0, bx1, by1]) = aabb {
            if bx1 < p.0.min(q.0) - 0.35 || bx0 > p.0.max(q.0) + 0.35 || by1 < p.1.min(q.1) - 0.35 || by0 > p.1.max(q.1) + 0.35 {
                return false;
            }
        }
        ts.clear();
        ts.extend([0.0, 1.0]);
        for r in rings {
            for i in 0..r.len() {
                if let Some(t) = planar::hit(p, q, r[i], r[(i + 1) % r.len()]) {
                    ts.push(t.clamp(0.0, 1.0));
                }
            }
        }
        ts.sort_by(f32::total_cmp);
        let (pin, qin) = (planar::in_rings(p, rings), planar::in_rings(q, rings));
        let (pon, qon) = (planar::rings_dist(p, rings) < 0.3, planar::rings_dist(q, rings) < 0.3);
        pieces.clear();
        for w in ts.windows(2) {
            let (a, b) = (w[0], w[1].min(limit));
            if (b - a) * len < 0.05 {
                continue;
            }
            let m = (a + b) / 2.0;
            let mid = (p.0 + (q.0 - p.0) * m, p.1 + (q.1 - p.1) * m);
            let inn = planar::in_rings(mid, rings);
            let near_door = (pon && m * len < 0.5) || (qon && (1.0 - m) * len < 0.5);
            if !near_door && planar::rings_dist(mid, rings) > 0.2 {
                pieces.push((inn, !inn));
                continue;
            }
            samples.clear();
            let steps = (((b - a) * len) / 0.25).ceil().max(1.0) as usize;
            samples.extend((0..=steps).map(|k| a + (b - a) * k as f32 / steps as f32));
            for (end, on) in [(0.0f32, pon), (1.0, qon)] {
                if on {
                    for k in 0..=12 {
                        let t = if end == 0.0 { k as f32 * 0.05 / len } else { 1.0 - k as f32 * 0.05 / len };
                        if t >= a && t <= b {
                            samples.push(t);
                        }
                    }
                }
            }
            let mut deep = 0f32;
            for &t in samples.iter() {
                let x = (p.0 + (q.0 - p.0) * t, p.1 + (q.1 - p.1) * t);
                if planar::in_rings(x, rings) != inn {
                    continue;
                }
                let d = planar::rings_dist(x, rings);
                if d <= 0.25 && ((pon && t * len < 0.5) || (qon && (1.0 - t) * len < 0.5)) {
                    continue;
                }
                deep = deep.max(d);
            }
            pieces.push((inn && deep > 0.2, !inn && deep > 0.2));
        }
        if (pin || pon) && (qin || qon) && !(pon && qon) && !pieces.iter().any(|x| x.1) {
            return false;
        }
        pieces.iter().any(|x| x.0)
    }

    pub fn through_building<'a>(p: P, q: P, arcade_m: f32, buildings: impl Iterator<Item = &'a [Vec<P>]>) -> bool {
        let len = planar::dist(p, q);
        if len < 0.4 {
            return false;
        }
        let limit = (1.0 - arcade_m / len).max(0.0);
        let (mut ts, mut samples, mut pieces) = (Vec::new(), Vec::new(), Vec::new());
        buildings.into_iter().any(|rings| through_one_building(p, q, len, limit, rings, None, &mut ts, &mut samples, &mut pieces))
    }

    struct Plan {
        rings: Vec<Vec<Vec<P>>>,
        grid: BoxGrid,
    }

    impl Plan {
        fn new(raw: &BuildingsRaw) -> Self {
            let rings: Vec<Vec<Vec<P>>> = raw
                .buildings
                .par_iter()
                .map(|b| {
                    let o = b.outer[0];
                    let q = |p: &LatLon| {
                        LatLon { lat: o.lat + ((p.lat - o.lat) as f64 / 10.0).round() as i32 * 10, lon: o.lon + ((p.lon - o.lon) as f64 / 10.0).round() as i32 * 10 }.xy()
                    };
                    std::iter::once(&b.outer).chain(b.holes.iter()).map(|r| r.iter().map(q).collect()).collect()
                })
                .collect();
            let mut grid = BoxGrid::default();
            for (i, r) in rings.iter().enumerate() {
                let (x0, y0, x1, y1) = r[0].iter().fold((f32::MAX, f32::MAX, f32::MIN, f32::MIN), |b, &(x, y)| (b.0.min(x), b.1.min(y), b.2.max(x), b.3.max(y)));
                grid.insert(i as u32, x0, y0, x1, y1);
            }
            Plan { rings, grid }
        }
        fn in_any_but(&self, p: P, own: u32, scratch: &mut Vec<u32>) -> bool {
            self.grid.around(p.0, p.1, 0.0, scratch);
            scratch.iter().any(|&b| b != own && planar::in_rings(p, &self.rings[b as usize]))
        }
        fn through(&self, p: P, q: P, arcade_m: f32, scratch: &mut Vec<u32>) -> bool {
            self.grid.around((p.0 + q.0) / 2.0, (p.1 + q.1) / 2.0, planar::dist(p, q) / 2.0 + 1.0, scratch);
            through_building(p, q, arcade_m, scratch.iter().map(|&b| self.rings[b as usize].as_slice()))
        }
    }

    pub fn extract_ground_rails(extract: &OsmExtract) -> Vec<[LatLon; 2]> {
        let mut out = Vec::new();
        for c in extract.carriageways.iter().filter(|c| c.kind == CarriagewayKind::RailTrack && !c.off_ground) {
            let g = &extract.carriageway_geom[c.geom_off as usize..c.geom_off as usize + c.geom_len as usize];
            out.extend(g.windows(2).map(|w| [w[0], w[1]]));
        }
        out
    }

    struct Rails {
        segs: Vec<(P, P)>,
        grid: BoxGrid,
    }

    impl Rails {
        fn from_segments(all_rails: &[[LatLon; 2]]) -> Self {
            let segs: Vec<(P, P)> = all_rails.iter().map(|r| (r[0].xy(), r[1].xy())).collect();
            let mut grid = BoxGrid::default();
            for (i, (a, b)) in segs.iter().enumerate() {
                grid.insert(i as u32, a.0.min(b.0), a.1.min(b.1), a.0.max(b.0), a.1.max(b.1));
            }
            Rails { segs, grid }
        }
        fn cuts(&self, p: P, q: P, scratch: &mut Vec<u32>) -> bool {
            self.grid.around((p.0 + q.0) / 2.0, (p.1 + q.1) / 2.0, planar::dist(p, q) / 2.0 + 1.0, scratch);
            scratch.iter().any(|&s| planar::hit(p, q, self.segs[s as usize].0, self.segs[s as usize].1).is_some())
        }
    }

    fn facade_points(plan: &Plan, b: u32, q: P, scratch: &mut Vec<u32>) -> Vec<P> {
        let rings = &plan.rings[b as usize];
        let ring = &rings[0];
        let mut opts: Vec<(f32, P, P)> = (0..ring.len())
            .filter_map(|i| {
                let (a, c) = (ring[i], ring[(i + 1) % ring.len()]);
                let (dx, dy) = (c.0 - a.0, c.1 - a.1);
                let l = (dx * dx + dy * dy).sqrt();
                if l < 0.5 {
                    return None;
                }
                let (t, _, d) = planar::project(q, a, c);
                let m = 0.5f32.min(l / 2.0) / l;
                let tp = t.clamp(m, 1.0 - m);
                Some((d, (a.0 + dx * tp, a.1 + dy * tp), (-dy / l, dx / l)))
            })
            .collect();
        opts.sort_by(|x, y| x.0.total_cmp(&y.0));
        let mut out: Vec<P> = Vec::new();
        for (d, at, (nx, ny)) in opts {
            if d > 12.0 || out.len() == 4 {
                break;
            }
            let sides: Vec<P> = [(at.0 + nx, at.1 + ny), (at.0 - nx, at.1 - ny)].into_iter().filter(|o| !planar::in_rings(*o, rings)).collect();
            if sides.len() == 1 && !plan.in_any_but(sides[0], b, scratch) && out.iter().all(|&o| planar::dist(o, at) >= 3.0) {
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

    struct DoorTmp {
        building: u32,
        pos: LatLon,
        kind: DoorKind,
        wheelchair: u8,
        addr: String,
    }

    #[derive(Default, Debug, Clone, Copy)]
    pub struct DoorStats {
        pub buildings: usize,
        pub osm_doors: usize,
        pub register_doors: usize,
        pub unattached: usize,
        pub through_only: usize,
    }

    fn attach_door(router: &WalkRouter, plan: &Plan, rails: &Rails, pos: LatLon, scratch: &mut Vec<u32>) -> Vec<DoorAttach> {
        let g = router.graph();
        let opts = SnapOptions { max_dist_m: ATTACH_MAX_M, level: Some(0), profile: None, exclude_kinds: NO_STEP };
        let p = pos.xy();
        let mut out: Vec<(f32, f32, DoorAttach)> = Vec::new();
        for s in router.snap_candidates(pos, &opts, 32) {
            if out.iter().filter(|(w, x, _)| *w <= s.dist_m && *x <= s.dist_m).count() >= MAX_ATTACH {
                break;
            }
            let ed = &g.edges[s.edge as usize];
            if ed.flags & EF_TUNNEL != 0 && ed.flags & EF_COVERED == 0 {
                continue;
            }
            let way = g.edge_way.get(s.edge as usize).copied();
            if out.iter().any(|(_, _, a)| a.edge == s.edge || g.edge_way.get(a.edge as usize).copied() == way || router.snap_at(a.edge, a.frac()).pos.dist_m(&s.pos) < 1.0) {
                continue;
            }
            let q = s.pos.xy();
            if rails.cuts(p, q, scratch) {
                continue;
            }
            let wall = plan.through(p, q, if ed.flags & EF_COVERED != 0 { 5.0 } else { 0.0 }, scratch);
            let crosses = crosses_carriageway(router, pos, s.pos, s.edge);
            let busy = ed.kind == EdgeKind::RoadBusy;
            let apart = g.attrs.fits(g) && g.attrs.edge(s.edge) & EA_SIDEWALK_SEPARATE != 0 && ed.flags & EF_HAS_SIDEWALK == 0;
            out.push((line_weight_m(s.dist_m, busy, wall), line_weight_crossing_m(s.dist_m, busy || apart, wall, crosses), DoorAttach::new(s.edge, s.frac, s.dist_m, wall, crosses)));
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

    pub fn build(raw: &BuildingsRaw, register: &[Address], router: &WalkRouter, extract: &OsmExtract) -> (Doors, DoorStats) {
        build_with_rails(raw, register, router, extract_ground_rails(extract))
    }

    pub fn build_with_rails(raw: &BuildingsRaw, register: &[Address], router: &WalkRouter, all_rails: Vec<[LatLon; 2]>) -> (Doors, DoorStats) {
        let (plan, rails) = (Plan::new(raw), Rails::from_segments(&all_rails));
        let mut st = DoorStats { buildings: raw.len(), osm_doors: raw.entrances.len(), ..Default::default() };
        let mut doors: Vec<DoorTmp> = raw.entrances.iter().map(|e| DoorTmp { building: e.building, pos: e.pos, kind: e.kind, wheelchair: e.wheelchair, addr: e.addr.clone() }).collect();
        let mut has_door = vec![false; raw.len()];
        for e in &raw.entrances {
            has_door[e.building as usize] = true;
        }
        let mut attach: Vec<Vec<DoorAttach>> = doors.par_iter().map_init(Vec::new, |s, d| attach_door(router, &plan, &rails, d.pos, s)).collect();
        let placed: Vec<_> = register
            .par_iter()
            .map_init(Vec::new, |scratch, a| {
                let q = a.pos.xy();
                plan.grid.around(q.0, q.1, 8.0, scratch);
                let owner = scratch
                    .iter()
                    .map(|&b| {
                        let r = &plan.rings[b as usize];
                        if planar::in_rings(q, r) { (0u8, 0.0, b) } else { (1u8, planar::rings_dist(q, r), b) }
                    })
                    .min_by(|x, y| x.0.cmp(&y.0).then(x.1.total_cmp(&y.1)));
                let (out, d, b) = owner?;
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
                continue;
            }
            list.push(doors.len());
            doors.push(DoorTmp { building: b, pos: LatLon::from_xy(at.0, at.1), kind: DoorKind::Address, wheelchair: DOOR_WC_UNKNOWN, addr: label.to_string() });
            attach.push(ways);
            st.register_doors += 1;
        }
        st.unattached = attach.iter().filter(|a| a.is_empty()).count();
        st.through_only = attach.iter().filter(|a| !a.is_empty() && a.iter().all(|x| x.through())).count();
        let facing: Vec<u8> = doors.par_iter().map_init(Vec::new, |s, d| faces(router, &plan, d.pos, &d.addr, s)).collect();
        let mut by_bld: Vec<Vec<usize>> = vec![Vec::new(); raw.len()];
        for (i, d) in doors.iter().enumerate() {
            by_bld[d.building as usize].push(i);
        }
        let (mut out, mut street_ix, mut addr_buf) = (Doors::default(), FxHashMap::default(), Vec::new());
        for (b, bl) in raw.buildings.iter().enumerate() {
            let ds = &by_bld[b];
            let rings: Vec<&[LatLon]> = std::iter::once(bl.outer.as_slice()).chain(bl.holes.iter().map(Vec::as_slice)).collect();
            let Some(packed) = Doors::pack_rings(bl.outer[0], &rings).filter(|r| r.len() <= u16::MAX as usize && ds.len() <= u16::MAX as usize) else { continue };
            out.buildings.push(DoorBuilding { origin: bl.outer[0], ring_off: out.ring.len() as u32, door_off: out.doors.len() as u32 });
            out.ring.extend_from_slice(&packed);
            for &i in ds {
                let (d, a) = (&doors[i], &attach[i]);
                let addr = &d.addr[..d.addr.floor_char_boundary(u16::MAX as usize)];
                out.doors.push(Door { pos: d.pos, addr_off: addr_buf.len() as u32, attach_off: out.attach.len() as u32 });
                out.door_flags.push(pack_door_flags(d.kind, d.wheelchair, facing[i]));
                Doors::encode_addr(addr, &mut out.streets, &mut street_ix, &mut addr_buf);
                out.attach.extend_from_slice(a);
            }
        }
        out.addr = addr_buf.into();
        out.graph = graph_fingerprint(router.graph());
        out.rails = all_rails.into();
        (out, st)
    }

    fn in_box(g: &FrozenGrid<u32>, x0: f32, y0: f32, x1: f32, y1: f32) -> Vec<u32> {
        let mut out = Vec::new();
        g.for_box(x0 as f64, y0 as f64, x1 as f64, y1 as f64, |i| out.push(i));
        out.sort_unstable();
        out.dedup();
        out
    }

    #[derive(serde::Serialize, serde::Deserialize)]
    pub struct DoorIndex {
        pub doors: Doors,
        grid: FrozenGrid<u32>,
        rail_grid: FrozenGrid<u32>,
        pub register_doors: usize,
    }

    impl DoorIndex {
        pub fn new(doors: Doors) -> Self {
            let mut grid = BoxGrid::default();
            for b in 0..doors.buildings.len() as u32 {
                let (origin, packed) = doors.ring_slice(b);
                let (x0, y0, x1, y1) = packed.iter().take_while(|&&d| d != RING_BREAK).fold((f32::MAX, f32::MAX, f32::MIN, f32::MIN), |bb, &d| {
                    let (x, y) = LatLon { lat: origin.lat + d[0] as i32 * 10, lon: origin.lon + d[1] as i32 * 10 }.xy();
                    (bb.0.min(x), bb.1.min(y), bb.2.max(x), bb.3.max(y))
                });
                grid.insert(b, x0, y0, x1, y1);
            }
            let register_doors = doors.door_flags.iter().filter(|&&f| DoorKind::from_u8(f & 0x0f) == DoorKind::Address).count();
            let mut rg = BoxGrid::default();
            for (i, r) in doors.rails.iter().enumerate() {
                let (a, b) = (r[0].xy(), r[1].xy());
                rg.insert(i as u32, a.0.min(b.0), a.1.min(b.1), a.0.max(b.0), a.1.max(b.1));
            }
            DoorIndex { doors, grid: grid.0.freeze(), rail_grid: rg.0.freeze(), register_doors }
        }
        pub fn crosses_track(&self, a: LatLon, b: LatLon) -> bool {
            let (p, q) = (a.xy(), b.xy());
            in_box(&self.rail_grid, p.0.min(q.0) - 1.0, p.1.min(q.1) - 1.0, p.0.max(q.0) + 1.0, p.1.max(q.1) + 1.0)
                .into_iter()
                .any(|s| {
                    let r = self.doors.rails[s as usize];
                    planar::hit(p, q, r[0].xy(), r[1].xy()).is_some()
                })
        }
        pub fn fits(&self, g: &WalkGraph) -> bool {
            self.doors.graph == graph_fingerprint(g)
        }
        pub fn rings_of(&self, b: u32) -> Vec<Vec<(f32, f32)>> {
            self.doors.rings_of(b).iter().map(|r| r.iter().map(LatLon::xy).collect()).collect()
        }
        pub fn buildings_at(&self, p: LatLon) -> Vec<u32> {
            let q = p.xy();
            let mut cand = in_box(&self.grid, q.0, q.1, q.0, q.1);
            if !cand.is_empty() {
                let mut rs = RingScratch::default();
                cand.retain(|&b| {
                    let (origin, packed) = self.doors.ring_slice(b);
                    let (nr, [bx0, by0, bx1, by1]) = rs.decode(origin, packed);
                    nr > 0 && q.0 >= bx0 && q.0 <= bx1 && q.1 >= by0 && q.1 <= by1 && planar::in_rings(q, &rs.rings[..nr])
                });
            }
            cand
        }
        pub fn buildings_near(&self, a: LatLon, b: LatLon) -> Vec<u32> {
            let (p, q) = (a.xy(), b.xy());
            in_box(&self.grid, p.0.min(q.0) - 1.0, p.1.min(q.1) - 1.0, p.0.max(q.0) + 1.0, p.1.max(q.1) + 1.0)
        }
        pub fn through(&self, a: LatLon, b: LatLon, arcade_m: f32) -> bool {
            self.through_except(a, b, arcade_m, u32::MAX)
        }
        pub fn leaves(&self, a: LatLon, q: LatLon, b: u32) -> bool {
            let (p, q) = (a.xy(), q.xy());
            let len = planar::dist(p, q).max(1e-3);
            let (origin, packed) = self.doors.ring_slice(b);
            let mut rs = RingScratch::default();
            let (nr, _) = rs.decode(origin, packed);
            let rings = &rs.rings[..nr];
            let steps = (len / 0.05).ceil() as usize;
            (0..=steps).map(|k| (k as f32 * 0.05).min(len) / len).any(|t| {
                let x = (p.0 + (q.0 - p.0) * t, p.1 + (q.1 - p.1) * t);
                !planar::in_rings(x, rings) && planar::rings_dist(x, rings) > 0.3
            })
        }
        pub fn through_except(&self, a: LatLon, b: LatLon, arcade_m: f32, skip: u32) -> bool {
            let (p, q) = (a.xy(), b.xy());
            let len = planar::dist(p, q);
            if len < 0.4 {
                return false;
            }
            let near = in_box(&self.grid, p.0.min(q.0) - 1.0, p.1.min(q.1) - 1.0, p.0.max(q.0) + 1.0, p.1.max(q.1) + 1.0);
            if near.is_empty() {
                return false;
            }
            let (limit, mut rs) = ((1.0 - arcade_m / len).max(0.0), RingScratch::default());
            near.into_iter().filter(|&bi| bi != skip).any(|bi| {
                let (origin, packed) = self.doors.ring_slice(bi);
                let (nr, aabb) = rs.decode(origin, packed);
                nr > 0 && through_one_building(p, q, len, limit, &rs.rings[..nr], Some(aabb), &mut rs.ts, &mut rs.samples, &mut rs.pieces)
            })
        }
        pub fn breakdown_mb(&self) -> [f32; 5] {
            use std::mem::size_of;
            let (d, mb) = (&self.doors, |b: usize| b as f32 / 1_048_576.0);
            [
                mb(d.buildings.len() * size_of::<DoorBuilding>() + d.ring.len() * size_of::<[i16; 2]>()),
                mb(d.doors.len() * size_of::<Door>() + d.door_flags.len()),
                mb(d.attach.len() * size_of::<DoorAttach>()),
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
    use crate::doors::{addr_holds, crosses_carriageway, line_weight_crossing_m, line_weight_m, DoorIndex, NO_STEP};
    use kante_core::geo::LatLon;
    use kante_core::walk::*;
    use kante_walk::{SnapOptions, WalkCost, WalkPath, WalkRouter};
    use rayon::prelude::*;

    pub const OFF_GROUND_M: f32 = 40.0;
    pub const GUESS_M: f32 = 20.0;
    pub const MAINLAND_M: f32 = 1000.0;
    pub const DOOR_NOT_MAIN_M: f32 = 3.0;
    pub const DOOR_OTHER_STREET_M: f32 = 15.0;
    pub const DOOR_OTHER_ADDRESS_M: f32 = 20.0;
    const MAINLAND_WAYS: usize = 2;
    const MAX_JOINS: usize = 256;
    const PREFER_AT_MOST: usize = 8;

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

    fn line_pen(g: &WalkGraph, edge: u32, dist_m: f32, wall: bool, crosses: Option<bool>, speed: f32) -> f32 {
        let apart = kante_walk::rules::is_on(kante_walk::rules::LINES) && g.attrs.fits(g) && g.attrs.edge(edge) & EA_SIDEWALK_SEPARATE != 0 && g.edges[edge as usize].flags & EF_HAS_SIDEWALK == 0;
        let busy = g.edges[edge as usize].kind == EdgeKind::RoadBusy || apart;
        (line_weight_crossing_m(dist_m, busy, wall, crosses) - dist_m) / speed
    }

    fn on_ground(g: &WalkGraph, s: &Snap) -> bool {
        let e = &g.edges[s.edge as usize];
        e.flags & EF_BRIDGE == 0 && (e.flags & EF_TUNNEL == 0 || e.flags & EF_COVERED != 0)
    }

    fn doubt_of(wall_or_floor: bool, dist_m: f32) -> u8 {
        if wall_or_floor { 2 } else if dist_m > GUESS_M { 1 } else { 0 }
    }

    fn off_floor(g: &WalkGraph, s: &Snap) -> bool {
        !on_ground(g, s) && s.dist_m > 3.0
    }

    fn line_join_ex(router: &WalkRouter, doors: Option<&DoorIndex>, pos: LatLon, s: Snap, profile: &WalkProfile, floor: bool, off_pen: bool) -> Join {
        let (g, speed) = (router.graph(), profile.speed_mps.max(0.05));
        let covered = g.edges[s.edge as usize].flags & EF_COVERED != 0;
        let wall = doors.is_some_and(|ix| ix.through(pos, s.pos, if covered { 5.0 } else { 0.0 }));
        let track = doors.is_some_and(|ix| ix.crosses_track(pos, s.pos));
        let doubt = doubt_of(wall || track || floor, s.dist_m);
        let crosses = crosses_carriageway(router, pos, s.pos, s.edge);
        let pen_s = line_pen(g, s.edge, s.dist_m, wall || track, crosses, speed) + if off_pen && floor { OFF_GROUND_M / speed } else { 0.0 };
        Join { snap: s, extra_m: s.dist_m, pen_s, door: None, inside_m: 0.0, wall, unsure: doubt > 0, doubt }
    }

    fn line_join(router: &WalkRouter, doors: Option<&DoorIndex>, pos: LatLon, s: Snap, profile: &WalkProfile) -> Join {
        let floor = off_floor(router.graph(), &s);
        line_join_ex(router, doors, pos, s, profile, floor, false)
    }

    pub fn snap_point(router: &WalkRouter, pos: LatLon, profile: &WalkProfile) -> Option<Snap> {
        let base = SnapOptions { max_dist_m: 60.0, level: Some(0), profile: Some(*profile), exclude_kinds: NO_STEP | (1 << EdgeKind::RoadBusy as u8) };
        let g = router.graph();
        let street = |o: &SnapOptions| router.snap_candidates(pos, o, 8).into_iter().find(|s| on_ground(g, s));
        street(&SnapOptions { max_dist_m: 10.0, ..base })
            .or_else(|| router.snap(pos, &SnapOptions { max_dist_m: 3.0, level: None, ..base }))
            .or_else(|| street(&base))
            .or_else(|| street(&SnapOptions { max_dist_m: 250.0, exclude_kinds: NO_STEP, ..base }))
            .or_else(|| router.snap(pos, &SnapOptions { level: None, ..base }))
            .or_else(|| router.snap(pos, &SnapOptions { max_dist_m: 250.0, level: None, exclude_kinds: NO_STEP, ..base }))
    }

    pub fn snap_main(router: &WalkRouter, pos: LatLon, profile: &WalkProfile) -> Option<Snap> {
        let base = SnapOptions { max_dist_m: 60.0, level: None, profile: Some(*profile), exclude_kinds: NO_STEP | (1 << EdgeKind::RoadBusy as u8) };
        router.snap(pos, &base).or_else(|| router.snap(pos, &SnapOptions { max_dist_m: 250.0, exclude_kinds: NO_STEP, ..base }))
    }

    fn distinct_ways(g: &WalkGraph, cands: Vec<Snap>, ways: &mut Vec<u32>, limit: usize) -> Vec<Snap> {
        let mut out = Vec::new();
        for s in cands {
            if out.len() == limit {
                break;
            }
            let way = g.edge_way.get(s.edge as usize).copied().unwrap_or(0);
            if way != 0 && ways.contains(&way) {
                continue;
            }
            ways.push(way);
            out.push(s);
        }
        out
    }

    pub fn point_candidates(router: &WalkRouter, pos: LatLon, profile: &WalkProfile) -> Vec<Snap> {
        let g = router.graph();
        let mut out: Vec<Snap> = Vec::new();
        let add = |s: Snap, out: &mut Vec<Snap>| {
            let way = g.edge_way.get(s.edge as usize).copied();
            if !out.iter().any(|o| o.edge == s.edge || (o.pos.dist_m(&s.pos) < 1.0 && g.edge_way.get(o.edge as usize).copied() == way)) {
                out.push(s);
            }
        };
        for s in [snap_main(router, pos, profile), snap_point(router, pos, profile)].into_iter().flatten() {
            add(s, &mut out);
        }
        let near = out.iter().map(|s| s.dist_m).fold(f32::INFINITY, f32::min);
        let reach = if near.is_finite() { (near + 20.0).max(40.0) } else { 40.0 };
        let opts = SnapOptions { max_dist_m: reach, level: None, profile: Some(*profile), exclude_kinds: NO_STEP };
        let mut ways: Vec<u32> = out.iter().filter_map(|s| g.edge_way.get(s.edge as usize).copied()).collect();
        let mut more = 0;
        for s in router.snap_candidates(pos, &opts, 32) {
            if more == 6 {
                break;
            }
            let way = g.edge_way.get(s.edge as usize).copied().unwrap_or(0);
            if way != 0 && ways.contains(&way) {
                continue;
            }
            ways.push(way);
            let before = out.len();
            add(s, &mut out);
            more += (out.len() > before) as usize;
        }
        out
    }

    pub fn station_candidates(router: &WalkRouter, pos: LatLon, profile: &WalkProfile) -> Vec<Snap> {
        let opts = SnapOptions { max_dist_m: 120.0, level: Some(0), profile: Some(*profile), exclude_kinds: NO_STEP | (1 << EdgeKind::Platform as u8) };
        let mut out = distinct_ways(router.graph(), router.snap_candidates(pos, &opts, 32), &mut Vec::new(), 5);
        if out.is_empty() {
            out.extend(snap_main(router, pos, profile));
        }
        out
    }

    impl End {
        pub fn station(router: &WalkRouter, doors: Option<&DoorIndex>, pos: LatLon, profile: &WalkProfile) -> End {
            let joins = station_candidates(router, pos, profile).into_iter().map(|s| line_join(router, doors, pos, s, profile)).collect();
            End { pos, joins, ..Default::default() }.off_islands(router, doors, profile)
        }

        pub fn off_islands(mut self, router: &WalkRouter, doors: Option<&DoorIndex>, profile: &WalkProfile) -> End {
            let opts = SnapOptions { max_dist_m: MAINLAND_M, level: None, profile: Some(*profile), exclude_kinds: NO_STEP };
            if self.joins.is_empty() {
                match router.snap(self.pos, &opts) {
                    Some(s) => self.joins.push(line_join(router, doors, self.pos, s, profile)),
                    None => return self,
                }
            }
            if self.joins.iter().any(|j| !router.on_island(j.snap.edge)) {
                return self;
            }
            for s in distinct_ways(router.graph(), router.snap_mainland(self.pos, &opts, 16), &mut Vec::new(), MAINLAND_WAYS) {
                self.joins.push(line_join(router, doors, self.pos, s, profile));
            }
            self
        }

        pub fn exact(pos: LatLon, snap: Option<Snap>) -> End {
            let joins = snap.map(|s| Join { snap: s, extra_m: s.dist_m, pen_s: 0.0, door: None, inside_m: 0.0, wall: false, unsure: false, doubt: 0 }).into_iter().collect();
            End { pos, joins, ..Default::default() }
        }

        pub fn stop(router: &WalkRouter, doors: Option<&DoorIndex>, pos: LatLon, snap: Option<Snap>, on_track: bool) -> End {
            let mut end = End { on_track, ..End::exact(pos, snap) };
            if let (Some(j), false) = (end.joins.first_mut(), on_track) {
                let covered = router.graph().edges[j.snap.edge as usize].flags & EF_COVERED != 0;
                let wall = doors.is_some_and(|ix| ix.through(pos, j.snap.pos, if covered { 5.0 } else { 0.0 }));
                let track = doors.is_some_and(|ix| ix.crosses_track(pos, j.snap.pos));
                j.wall = wall;
                j.doubt = doubt_of(wall || track, j.snap.dist_m);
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

        pub fn place_at(router: &WalkRouter, doors: Option<&DoorIndex>, pos: LatLon, profile: &WalkProfile, addr: Option<&str>) -> End {
            let (g, speed) = (router.graph(), profile.speed_mps.max(0.05));
            let mut end = End { pos, ..Default::default() };
            let up = snap_point(router, pos, profile).is_some_and(|f| !on_ground(g, &f) && f.dist_m <= 3.0);
            for s in point_candidates(router, pos, profile) {
                let floor = if up { s.dist_m > 3.0 } else { off_floor(g, &s) };
                end.joins.push(line_join_ex(router, doors, pos, s, profile, floor, true));
            }
            let Some(ix) = doors else { return end.off_islands(router, doors, profile) };
            let (d, strict, prefs) = (&ix.doors, profile.wheelchair || profile.is_step_free(), kante_walk::rules::is_on(kante_walk::rules::DOORS));
            let (mut barred, mut open) = (0, 0);
            for b in ix.buildings_at(pos) {
                end.in_building = true;
                let wanted = addr.filter(|a| prefs && !a.is_empty() && d.doors_of(b).any(|di| addr_holds(&d.addr_of(di), a)));
                for di in d.doors_of(b) {
                    let (door, dkind, dwc, dfaces) = (&d.doors[di as usize], d.door_kind(di), d.door_wheelchair(di), d.door_faces(di));
                    if strict && dwc == DOOR_WC_NO {
                        barred += 1;
                        continue;
                    }
                    open += 1;
                    let mut kind_m = dkind.penalty_m() + if strict && dwc != DOOR_WC_YES { 5.0 } else { 0.0 };
                    if prefs {
                        if matches!(dkind, DoorKind::Yes | DoorKind::Shop | DoorKind::Home | DoorKind::Staircase) {
                            kind_m += DOOR_NOT_MAIN_M;
                        }
                        if dfaces == DOOR_FACES_OTHER {
                            kind_m += DOOR_OTHER_STREET_M;
                        }
                        if wanted.is_some_and(|a| !addr_holds(&d.addr_of(di), a)) {
                            kind_m += DOOR_OTHER_ADDRESS_M;
                        }
                    }
                    let inside_m = pos.dist_m(&door.pos);
                    let inside_wall = inside_m > 0.4 && (ix.through_except(pos, door.pos, 0.0, b) || ix.leaves(pos, door.pos, b));
                    for a in d.attach_of(di).iter().filter(|a| router.usable(a.edge, profile)) {
                        let snap = Snap { dist_m: a.dist_m(), ..router.snap_at(a.edge, a.frac()) };
                        let wall = a.through() || inside_wall;
                        let inside_pen = if inside_wall { (line_weight_m(inside_m, false, true) - inside_m) / speed } else { 0.0 };
                        let crosses = a.crosses().filter(|_| kante_walk::rules::is_on(kante_walk::rules::LINES));
                        let pen_s = kind_m / speed + line_pen(g, a.edge, a.dist_m(), a.through(), crosses, speed) + inside_pen;
                        let doubt = doubt_of(wall || off_floor(g, &snap), a.dist_m());
                        end.joins.push(Join { snap, extra_m: inside_m + a.dist_m(), pen_s, door: Some(di), inside_m, wall, unsure: doubt > 0, doubt });
                    }
                }
            }
            end.no_step_free_door = barred > 0 && open == 0;
            if end.joins.len() > MAX_JOINS {
                let cost = |j: &Join| j.extra_m / speed + j.pen_s;
                let own = end.joins.iter().take_while(|j| j.door.is_none()).count();
                end.joins[own..].sort_by(|x, y| cost(x).total_cmp(&cost(y)));
                end.joins.truncate(MAX_JOINS.max(own));
            }
            end.off_islands(router, doors, profile)
        }

        fn doubts(&self) -> Vec<u8> {
            let mut v: Vec<u8> = self.joins.iter().map(|j| j.doubt).collect();
            v.sort_unstable();
            v.dedup();
            v
        }

        fn up_to(&self, doubt: u8) -> End {
            End { joins: self.joins.iter().filter(|j| j.doubt <= doubt).copied().collect(), ..self.clone() }
        }

        pub fn sources(&self) -> Vec<(Snap, f32, f32)> {
            self.joins.iter().map(|j| (j.snap, j.extra_m, j.pen_s)).collect()
        }
    }

    pub fn reach_costs(router: &WalkRouter, end: &End, targets: &[Snap], profile: &WalkProfile, max_s: f32, limit_s: f32) -> Vec<Option<(WalkCost, usize)>> {
        let mut out: Vec<Option<(WalkCost, usize)>> = vec![None; targets.len()];
        for lv in end.doubts() {
            let index: Vec<usize> = (0..end.joins.len()).filter(|&k| end.joins[k].doubt == lv).collect();
            let left: Vec<usize> = (0..targets.len()).filter(|&i| out[i].is_none()).collect();
            if left.is_empty() {
                break;
            }
            let sub: Vec<Snap> = left.iter().map(|&i| targets[i]).collect();
            let src: Vec<(Snap, f32, f32)> = index.iter().map(|&k| {
                let j = &end.joins[k];
                (j.snap, j.extra_m, j.pen_s)
            }).collect();
            for (j, r) in reach_from(router, &src, &sub, profile, max_s, limit_s).into_iter().enumerate() {
                out[left[j]] = r.map(|(c, k)| (c, index[k]));
            }
        }
        out
    }

    fn preferred(src: &[(Snap, f32, f32)], doubt: &[u8]) -> Vec<usize> {
        let mut k: Vec<usize> = (0..src.len()).collect();
        k.sort_by(|&x, &y| doubt[x].cmp(&doubt[y]).then(src[x].1.total_cmp(&src[y].1)).then(x.cmp(&y)));
        let mut out: Vec<usize> = k.chunk_by(|&x, &y| doubt[x] == doubt[y]).flat_map(|lv| lv.iter().take(PREFER_AT_MOST).copied()).collect();
        out.sort_unstable();
        out
    }

    fn reach_from(router: &WalkRouter, src: &[(Snap, f32, f32)], targets: &[Snap], profile: &WalkProfile, max_s: f32, limit_s: f32) -> Vec<Option<(WalkCost, usize)>> {
        let speed = profile.speed_mps.max(0.05);
        let with_target = |c: WalkCost, t: &Snap| WalkCost { var_m: c.var_m + t.dist_m, fix_s: c.fix_s };
        let within = |c: WalkCost| walk_secs(c.var_m, c.fix_s, speed).ceil() <= limit_s;
        let (mut out, mut won_by) = (vec![None; targets.len()], vec![None; targets.len()]);
        for (i, r) in router.many_to_many_raw(src, targets, profile, max_s).into_iter().enumerate() {
            if let Some((k, c, _)) = r {
                won_by[i] = Some(k);
                let c = with_target(c, &targets[i]);
                if within(c) {
                    out[i] = Some((c, k));
                }
            }
        }
        let left: Vec<usize> = (0..targets.len()).filter(|&i| out[i].is_none()).collect();
        if left.is_empty() {
            return out;
        }
        let sub: Vec<Snap> = left.iter().map(|&i| targets[i]).collect();
        let mut quick = Vec::new();
        for (j, r) in router.quickest_many(src, &sub, profile, limit_s).into_iter().enumerate() {
            if let Some((k, c)) = r {
                let c = with_target(c, &sub[j]);
                if within(c) {
                    quick.push((left[j], c, k));
                }
            }
        }
        let pref: Vec<usize> = quick.iter().map(|q| q.0).filter(|&i| won_by[i].is_some()).collect();
        let mut best: Vec<Option<(f32, WalkCost, usize)>> = vec![None; pref.len()];
        if !pref.is_empty() && src.len() > 1 {
            let ks = preferred(src, &vec![0; src.len()]);
            let runs: Vec<_> = ks
                .par_iter()
                .map(|&k| {
                    let idxs: Vec<usize> = pref.iter().enumerate().filter(|&(_, &i)| won_by[i] != Some(k)).map(|(j, _)| j).collect();
                    if idxs.is_empty() {
                        return (idxs, Vec::new());
                    }
                    let sub_k: Vec<Snap> = idxs.iter().map(|&j| targets[pref[j]]).collect();
                    (idxs, router.many_to_many_raw(std::slice::from_ref(&src[k]), &sub_k, profile, max_s))
                })
                .collect();
            for (k, (idxs, run)) in ks.into_iter().zip(runs) {
                for (j, r) in idxs.into_iter().zip(run) {
                    if let Some((_, c, gen)) = r {
                        let c = with_target(c, &targets[pref[j]]);
                        if within(c) && best[j].is_none_or(|b| gen < b.0) {
                            best[j] = Some((gen, c, k));
                        }
                    }
                }
            }
        }
        for (i, c, k) in quick {
            let chosen = pref.iter().position(|&p| p == i).and_then(|j| best[j]).map(|b| (b.1, b.2));
            out[i] = Some(chosen.unwrap_or((c, k)));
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
        let secs = walk_secs(path.cost.var_m + extra, path.cost.fix_s, profile.speed_mps.max(0.05));
        let dist_m = path.dist_m + extra;
        Walk { from, to, path, secs, dist_m }
    }

    pub fn walk_within(router: &WalkRouter, a: &End, b: &End, profile: &WalkProfile, limit_s: Option<f32>) -> Option<Walk> {
        let (da, db) = (a.doubts(), b.doubts());
        let mut pairs: Vec<(u8, u8)> = da.iter().flat_map(|&x| db.iter().map(move |&y| (x, y))).collect();
        pairs.sort_by_key(|&(x, y)| (x.max(y), x + y, x));
        pairs.pop();
        for (x, y) in pairs {
            if let Some(w) = walk_ends(router, &a.up_to(x), &b.up_to(y), profile, limit_s).filter(|w| limit_s.is_none_or(|l| w.secs.ceil() <= l.ceil() + 1e-3)) {
                return Some(w);
            }
        }
        walk_ends(router, a, b, profile, limit_s)
    }

    fn walk_ends(router: &WalkRouter, a: &End, b: &End, profile: &WalkProfile, limit_s: Option<f32>) -> Option<Walk> {
        let (sa, sb) = (a.sources(), b.sources());
        let best = router.route_between_heading(&sa, &sb, profile, a.heading.as_ref()).map(|(i, j, path, _)| walk_of(a, b, i, j, path, profile));
        let Some(limit) = limit_s else {
            return best.or_else(|| router.quickest_between(&sa, &sb, profile).map(|(i, j, path, _)| walk_of(a, b, i, j, path, profile)));
        };
        let within = |w: &Walk| w.secs.ceil() <= limit.ceil() + 1e-3;
        if best.as_ref().is_some_and(within) {
            return best;
        }
        let quickest = router.quickest_between(&sa, &sb, profile).map(|(i, j, path, _)| walk_of(a, b, i, j, path, profile));
        if !quickest.as_ref().is_some_and(within) {
            return quickest.or(best);
        }
        let mut pick: Option<(f32, Walk)> = None;
        if sa.len() * sb.len() > 1 {
            let doubts = |e: &End| e.joins.iter().map(|j| j.doubt).collect::<Vec<u8>>();
            let (pa, pb) = (preferred(&sa, &doubts(a)), preferred(&sb, &doubts(b)));
            for &i in &pa {
                for &j in &pb {
                    if let Some((_, _, path, gen)) = router.route_between_heading(&sa[i..=i], &sb[j..=j], profile, a.heading.as_ref()) {
                        let w = walk_of(a, b, i, j, path, profile);
                        if within(&w) && pick.as_ref().is_none_or(|p| gen < p.0) {
                            pick = Some((gen, w));
                        }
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
        let p = &w.path;
        let (lv0, lv1) = (p.levels.first().copied().unwrap_or(LEVEL_NONE), p.levels.last().copied().unwrap_or(LEVEL_NONE));
        let door_pos = |d: u32| doors.map(|ix| ix.doors.doors[d as usize].pos);
        let mut head = Vec::new();
        match w.from.door.and_then(&door_pos) {
            Some(dp) => {
                if w.from.inside_m > 1.5 {
                    head.push(a.pos);
                }
                if dp.dist_m(&w.from.snap.pos) > 0.05 {
                    head.push(dp);
                }
            }
            None if w.from.snap.dist_m > 1.5 && !a.on_track => head.push(a.pos),
            None => {}
        }
        let mut tail = Vec::new();
        match w.to.door.and_then(&door_pos) {
            Some(dp) if dp.dist_m(&w.to.snap.pos) > 0.05 => tail.push(dp),
            None if w.to.snap.dist_m > 1.5 && !b.on_track => tail.push(b.pos),
            _ => {}
        }
        let at_door = |j: &Join| j.door.and_then(&door_pos).is_some_and(|dp| dp.dist_m(&j.snap.pos) <= 0.05);
        let path_last = p.geometry.len().saturating_sub(1) as u32;
        let kerb_at = |v: u32| p.kerb.iter().any(|k| !k.fixed && (k.v0 == v || k.v1 == v));
        let (real_head, real_tail) = (head.len(), tail.len());
        let step_on = head.is_empty() && !p.kerb.is_empty() && kerb_at(0) && !at_door(&w.from);
        let step_off = tail.is_empty() && !p.kerb.is_empty() && kerb_at(path_last) && !at_door(&w.to) && path_last > 0;
        if step_on {
            head.push(p.geometry[0]);
        }
        if step_off {
            tail.push(p.geometry[path_last as usize]);
        }
        let mut n_head = head.len() as u32;
        let mut geometry = head;
        let mut levels = vec![lv0; geometry.len()];
        geometry.extend_from_slice(&p.geometry);
        levels.extend_from_slice(&p.levels);
        let mut path_end = geometry.len() as u32 - 1;
        geometry.extend(tail);
        let mut pinned = Vec::new();
        if at_door(&w.from) {
            pinned.push(n_head);
        }
        if at_door(&w.to) {
            pinned.push(path_end);
        }
        let drawn_on_line = geometry.clone();
        if kante_walk::kerb::apply(&mut geometry, &p.kerb, n_head, path_end, &pinned) {
            if let Some(ix) = doors {
                for _ in 0..8 {
                    let bad: Vec<usize> = (0..geometry.len() - 1)
                        .filter(|&k| (geometry[k], geometry[k + 1]) != (drawn_on_line[k], drawn_on_line[k + 1]))
                        .filter(|&k| ix.through(geometry[k], geometry[k + 1], 0.0) && !ix.through(drawn_on_line[k], drawn_on_line[k + 1], 0.0))
                        .collect();
                    if bad.is_empty() {
                        break;
                    }
                    for k in bad {
                        geometry[k] = drawn_on_line[k];
                        geometry[k + 1] = drawn_on_line[k + 1];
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
            n_head -= 1;
            path_end -= 1;
        }
        levels.extend(std::iter::repeat_n(lv1, geometry.len() - 1 - path_end as usize));
        let guess = |j: &Join, e: &End| j.unsure || (j.snap.dist_m > GUESS_M && !e.on_track);
        let approx_start = (real_head > 0 && guess(&w.from, a)).then_some(n_head);
        let approx_end = (real_tail > 0 && guess(&w.to, b)).then_some(path_end);
        let (wall, unsure) = (w.from.wall || w.to.wall, w.from.unsure || w.to.unsure);
        let barred = |j: &Join| j.door.and_then(|d| doors.map(|ix| ix.doors.door_wheelchair(d) == DOOR_WC_NO)).unwrap_or(false);
        let guessed = approx_start.is_some() || approx_end.is_some();
        let step_free = p.stairs_up == 0
            && p.stairs_down == 0
            && p.escalators == 0
            && p.unmapped_level_changes == 0
            && !unsure
            && !guessed
            && !barred(&w.from)
            && !barred(&w.to)
            && !a.no_step_free_door
            && !b.no_step_free_door;
        Drawn { geometry, levels, head: n_head, path_end, approx_start, approx_end, wall, step_free }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::doors::{build, crosses_carriageway, merge_addr, through_building, DoorIndex, DoorStats, NO_STEP};
    use crate::ends::*;
    use crate::register::{read, split_zip_label, Address};
    use kante_osm::buildings::{BuildingRaw, BuildingsRaw, EntranceRaw};
    use std::sync::Arc;

    const NORMAL: WalkProfile = WalkProfile::normal(1.3);
    const STEP_FREE: WalkProfile = WalkProfile::step_free(1.3);

    fn pt(x: f32, y: f32) -> LatLon {
        LatLon::from_xy(x, y)
    }
    fn bern(x: f32, y: f32) -> LatLon {
        LocalFrame::at_deg(46.948, 7.44).ll((x as f64, y as f64))
    }

    #[derive(Default)]
    struct World {
        g: WalkGraph,
        x: OsmExtract,
        b: BuildingsRaw,
        tt: Timetable,
        local: bool,
    }

    impl World {
        fn new() -> World {
            let mut w = World::default();
            w.g.names.push(String::new());
            w.x.carriageway_names.push(String::new());
            w
        }
        fn local() -> World {
            World { local: true, ..World::new() }
        }
        fn p(&self, x: f32, y: f32) -> LatLon {
            if self.local { bern(x, y) } else { pt(x, y) }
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
            let off = self.g.geom.len() as u32;
            let (pa, pb) = (self.g.nodes[a as usize], self.g.nodes[b as usize]);
            self.g.geom.extend([pa, pb]);
            let (len_dm, overflow) = WalkEdge::pack_len_dm((pa.dist_m(&pb) * 10.0).round() as u32);
            let e = self.g.edges.len() as u32;
            if let Some(dm) = overflow {
                self.g.long_edge_len_dm.push([e, dm]);
            }
            let steps = if !self.local && kind == EdgeKind::Steps { 10 } else { 0 };
            self.g.edges.push(WalkEdge { a, b, geom_off: off, name: 0, flags, len_dm, kind, level_a: lvl, level_b: lvl, steps });
            self.g.edge_way.push(e + 1);
            e
        }
        fn way(&mut self, a: (f32, f32), b: (f32, f32), n: usize, kind: EdgeKind, flags: u16) -> Vec<u32> {
            let ns: Vec<u32> = (0..=n).map(|i| self.node(a.0 + (b.0 - a.0) * i as f32 / n as f32, a.1 + (b.1 - a.1) * i as f32 / n as f32)).collect();
            let id = 1000 + self.g.edges.len() as u32;
            for w in ns.windows(2) {
                self.edge_lvl(w[0], w[1], kind, flags, LEVEL_NONE);
                *self.g.edge_way.last_mut().unwrap() = id;
            }
            ns
        }
        fn hway(&mut self, x0: f32, x1: f32, y: f32, n: usize, kind: EdgeKind, lvl: Level2) -> Vec<u32> {
            let ns: Vec<u32> = (0..=n).map(|i| self.node(x0 + (x1 - x0) * i as f32 / n as f32, y)).collect();
            ns.windows(2).map(|w| self.edge_lvl(w[0], w[1], kind, 0, lvl)).collect()
        }
        fn named_way(&mut self, a: (f32, f32), b: (f32, f32), n: usize, kind: EdgeKind, name: &str) -> Vec<u32> {
            let first = self.g.edges.len();
            let ns = self.way(a, b, n, kind, 0);
            self.g.names.push(name);
            let ix = self.g.names.len() as u32 - 1;
            for e in &mut self.g.edges[first..] {
                e.name = ix;
            }
            ns
        }
        fn line(&mut self, kind: CarriagewayKind, name: &str, pts: &[(f32, f32)], off_ground: bool) {
            let name = if name.is_empty() {
                0
            } else {
                self.x.carriageway_names.push(name.to_string());
                self.x.carriageway_names.len() as u32 - 1
            };
            let local = self.local;
            let off = self.x.carriageway_geom.len() as u32;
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
        fn door(&mut self, b: u32, x: f32, y: f32, kind: DoorKind, wheelchair: u8) {
            let addr = format!("Door {}", self.b.entrances.len());
            self.b.entrances.push(EntranceRaw { pos: pt(x, y), building: b, kind, wheelchair, addr });
        }
        fn door_addr(&mut self, b: u32, x: f32, y: f32, kind: DoorKind, addr: &str) {
            self.b.entrances.push(EntranceRaw { pos: pt(x, y), building: b, kind, wheelchair: DOOR_WC_UNKNOWN, addr: addr.to_string() });
        }
        fn stop(&mut self, x: f32, y: f32, label: &str, mode: Mode) -> usize {
            if self.tt.stations.is_empty() {
                self.tt.stations.push(Station { gtfs_id: "st".into(), name: "Test".into(), pos: self.p(0.0, 0.0), didok: 8500001, stops: vec![], weight: 1, modes: 0 });
            }
            let i = self.tt.stops.len();
            self.tt.stations[0].stops.push(i as u32);
            self.tt.stops.push(Stop {
                gtfs_id: format!("s{i}"), sloid: format!("ch:1:sloid:1:0:{i}"), station: 0, pos: self.p(x, y),
                label: label.into(), sectors: String::new(), precision: Precision::Edge, compass: -1, access: QuayAccess::Unknown, modes: mode.bit(),
            });
            i
        }
        fn join_west(&mut self, firsts: &[u32]) {
            for pair in firsts.windows(2) {
                let (a, b) = (self.g.edges[pair[0] as usize].a, self.g.edges[pair[1] as usize].a);
                self.edge_lvl(a, b, EdgeKind::Footway, 0, LEVEL_NONE);
            }
        }
        fn attrs_minor(&mut self) {
            let (ne, nn) = (self.g.edges.len(), self.g.nodes.len());
            self.g.attrs = WalkAttrs { graph: 0, edge: vec![RC_MINOR; ne].into(), node: vec![0; nn].into(), hours: Default::default(), edge_hours: Default::default(), kerb: vec![0; ne].into() };
        }
        fn build_adj(&mut self) {
            let n = self.g.nodes.len();
            let mut off = vec![0u32; n + 1];
            for ed in &self.g.edges {
                off[ed.a as usize + 1] += 1;
                off[ed.b as usize + 1] += 1;
            }
            for i in 1..=n {
                off[i] += off[i - 1];
            }
            let (mut adj, mut cur) = (vec![0u32; off[n] as usize], off.clone());
            for (e, ed) in self.g.edges.iter().enumerate() {
                for node in [ed.a, ed.b] {
                    adj[cur[node as usize] as usize] = e as u32;
                    cur[node as usize] += 1;
                }
            }
            self.g.adj_off = off.into();
            self.g.adj = adj.into();
        }
        fn link_all(mut self) -> (LinkData, WalkGraph) {
            self.build_adj();
            let router = WalkRouter::new(Arc::new(self.g.clone()));
            (link(&self.tt, &router, &self.x, &LinkOptions::default()), self.g)
        }
        fn router(mut self) -> (WalkRouter, OsmExtract, BuildingsRaw) {
            self.build_adj();
            (WalkRouter::new(Arc::new(self.g)), self.x, self.b)
        }
        fn finish(self) -> (WalkRouter, DoorIndex) {
            let (r, ix, _) = self.finish_with_stats();
            (r, ix)
        }
        fn finish_with_stats(self) -> (WalkRouter, DoorIndex, DoorStats) {
            let (router, x, b) = self.router();
            let (doors, st) = build(&b, &[], &router, &x);
            (router, DoorIndex::new(doors), st)
        }
    }

    fn snap(r: &WalkRouter, x: f32, y: f32, p: &WalkProfile) -> Snap {
        r.snap(pt(x, y), &SnapOptions { max_dist_m: 100.0, level: None, profile: Some(*p), exclude_kinds: NO_STEP }).unwrap()
    }
    fn place(r: &WalkRouter, ix: &DoorIndex, x: f32, y: f32, p: &WalkProfile) -> End {
        End::place(r, Some(ix), pt(x, y), p)
    }
    fn stop_end(r: &WalkRouter, x: f32, y: f32, p: &WalkProfile) -> End {
        End::stop(r, None, pt(x, y), Some(snap(r, x, y, p)), false)
    }
    fn reach_and_walk(r: &WalkRouter, ix: &DoorIndex, from: &End, to: &End, p: &WalkProfile, max_s: f32) -> (Option<f32>, Walk, Drawn) {
        let c = reach_costs(r, from, &[to.joins[0].snap], p, max_s, max_s)[0].map(|c| c.0.secs(p.speed_mps));
        let w = walk_within(r, from, to, p, c).expect("a walk");
        if let Some(c) = c {
            assert!((c - w.secs).abs() < 0.5, "stop search {c} s, drawn walk {} s", w.secs);
        }
        (c, w.clone(), draw(Some(ix), from, to, &w))
    }
    fn dkind(ix: &DoorIndex, j: &Join) -> Option<DoorKind> {
        j.door.map(|d| ix.doors.door_kind(d))
    }

    // ---- linker tests
    #[test]
    fn long_segments_are_indexed_where_they_run() {
        let cells = |a, b| {
            let mut v = Vec::new();
            seg_cells(64.0, a, b, |c| v.push(c));
            v
        };
        let diag = cells((10.0, 10.0), (3000.0, 2000.0));
        assert!(diag.contains(&(23, 15)) && diag.contains(&(0, 0)) && diag.contains(&(46, 31)));
        assert!(!diag.contains(&(0, 31)) && !diag.contains(&(46, 0)) && diag.len() < 200);
        assert_eq!(cells((3000.0, 2000.0), (10.0, 10.0)).len(), diag.len());
        assert_eq!(cells((0.0, 5.0), (6400.0, 5.0)).len(), 101);
        assert_eq!(cells((5.0, 0.0), (5.0, 6400.0)).len(), 101);
        assert_eq!(cells((1.0, 1.0), (200.0, 130.0)).len(), 12);
    }

    #[test]
    fn labels() {
        let refs = |v: &[&str]| v.iter().map(|s| s.to_string()).collect::<Vec<_>>();
        assert!(label_matches("7", &refs(&["7", "8"])) && label_matches("k1", &refs(&["K1"])));
        assert!(label_matches("41/42", &refs(&["41", "42"])) && label_matches("41/42", &refs(&["42"])));
        assert!(!label_matches("4", &refs(&["41", "42"])) && !label_matches("", &refs(&[""])) && !label_matches("/", &refs(&["1"])));
    }

    #[test]
    fn stays_on_its_own_side_of_the_road() {
        let mut w = World::local();
        let road = w.hway(0.0, 400.0, 0.0, 80, EdgeKind::RoadBusy, LEVEL_NONE);
        let pavement = w.hway(0.0, 400.0, 5.0, 80, EdgeKind::Sidewalk, LEVEL_NONE);
        let path = w.hway(0.0, 400.0, -28.0, 80, EdgeKind::Path, LEVEL_NONE);
        w.join_west(&[road[0], pavement[0], path[0]]);
        w.line(CarriagewayKind::Road, "Hauptstrasse", &[(0.0, 0.0), (400.0, 0.0)], false);
        let (south, north, centre) = (w.stop(200.0, -4.0, "", Mode::Bus), w.stop(210.0, 4.0, "", Mode::Bus), w.stop(120.0, 0.3, "", Mode::Bus));
        let (data, g) = w.link_all();
        let kind = |i: usize| g.edges[data.links[i].snap_edge as usize].kind;
        assert_eq!(kind(south), EdgeKind::RoadBusy);
        assert!((data.links[south].snap_dist_m - 4.0).abs() < 0.3);
        assert_eq!((data.links[south].side_side, data.side_street(&data.links[south]), data.links[south].side_ref_kind), (4, "Hauptstrasse", 0));
        assert_eq!(kind(north), EdgeKind::Sidewalk);
        assert_eq!((data.links[north].side_side, data.side_street(&data.links[north])), (0, "Hauptstrasse"));
        assert_eq!(kind(centre), EdgeKind::Sidewalk);
        assert_eq!((data.links[centre].side_side, data.side_street(&data.links[centre])), (255, "Hauptstrasse"));
        for a in 0..3u32 {
            for b in (0..3u32).filter(|&b| b != a) {
                assert_eq!(data.normal.get(a, b), data.normal.get(b, a));
                assert!(data.normal.get(a, b).is_some() && data.step_free.get(a, b).is_some() && data.few.get(a, b).is_some());
            }
        }
    }

    #[test]
    fn platforms_levels_and_tracks() {
        let mut w = World::local();
        let (p1, p2) = (w.hway(0.0, 300.0, 6.0, 60, EdgeKind::Platform, LEVEL_NONE), w.hway(0.0, 300.0, -6.0, 60, EdgeKind::Platform, LEVEL_NONE));
        let (under, street) = (w.hway(0.0, 300.0, 6.5, 60, EdgeKind::Footway, -2), w.hway(0.0, 300.0, -16.0, 60, EdgeKind::Sidewalk, LEVEL_NONE));
        w.join_west(&[p1[0], p2[0], under[0], street[0]]);
        for y in [2.0, -2.0] {
            w.line(CarriagewayKind::RailTrack, "", &[(0.0, y), (300.0, y)], false);
        }
        w.line(CarriagewayKind::Road, "Bahnhofstrasse", &[(0.0, -20.0), (300.0, -20.0)], false);
        for (edges, r, y) in [(&p1, "1", 6.0), (&p2, "2", -6.0)] {
            w.x.platforms.push(OsmPlatform {
                kind: PlatformKind::PlatformWay, osm_type: 1, osm_id: 104 + r.parse::<i64>().unwrap(), pos: bern(150.0, y),
                level: LEVEL_NONE, refs: vec![r.into()], name: String::new(), sloid: String::new(), uic_ref: 0, modes: 4, edges: edges.to_vec(),
            });
        }
        w.x.platforms.sort_by_key(|p| (p.osm_type, p.osm_id));
        let (t1, t2, t0, bus) = (w.stop(100.0, 2.6, "1", Mode::Rail), w.stop(100.0, -2.6, "2", Mode::Rail), w.stop(180.0, -1.0, "", Mode::Rail), w.stop(60.0, -11.0, "", Mode::Bus));
        let (data, g) = w.link_all();
        let edge = |i: usize| data.links[i].snap_edge;
        assert!(p1.contains(&edge(t1)) && data.links[t1].matched == LinkMatch::Label);
        assert!(p2.contains(&edge(t2)) && data.links[t2].matched == LinkMatch::Label);
        assert_eq!(g.edges[edge(t1) as usize].level_a, LEVEL_NONE);
        assert!(p2.contains(&edge(t0)) && street.contains(&edge(bus)));
        assert_eq!((data.links[t1].side_side, data.links[t1].side_ref_kind, data.side_street(&data.links[t1])), (0, 2, ""));
        assert_eq!(data.links[t2].side_side, 4);
        assert_eq!((data.links[bus].side_side, data.side_street(&data.links[bus])), (0, "Bahnhofstrasse"));
    }

    #[test]
    fn geometry_helpers() {
        let seg = |kind, a, b| Seg { cw: 0, kind, name: 0, a, b };
        let road = [seg(CarriagewayKind::Road, (-50.0, 0.0), (50.0, 0.0))];
        assert_eq!(crossing_penalty(&road, (0.0, -4.0), (3.0, 6.0), false), 25.0);
        for (p, q, st) in [((0.0, -4.0), (10.0, -9.0), false), ((0.0, -4.0), (0.0, 0.0), false), ((0.0, -0.5), (0.0, 6.0), false), ((0.0, -4.0), (3.0, 6.0), true)] {
            assert_eq!(crossing_penalty(&road, p, q, st), 0.0);
        }
        assert_eq!(crossing_penalty(&[seg(CarriagewayKind::RailTrack, (-50.0, 0.0), (50.0, 0.0))], (0.0, -3.0), (0.0, 8.0), true), 60.0);
        let (p, q) = (project((10.0, 5.0), &road[0]), project((60.0, -5.0), &road[0]));
        assert!(p.left && p.inside && (p.dist - 5.0).abs() < 1e-3 && angle_between(p.side_bearing(), 0.0) < 0.1 && (p.bearing - 90.0).abs() < 0.1);
        assert!(!q.left && !q.inside && angle_between(q.side_bearing(), 180.0) < 0.1 && (angle_between(350.0, 10.0) - 20.0).abs() < 1e-3);
    }

    // ---- register tests
    #[test]
    fn a_register_with_the_right_header_but_no_usable_rows_is_refused() {
        use std::io::Write;
        let dir = std::env::temp_dir().join(format!("kante-register-test-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("adr.csv.zip");
        for body in ["", "real;3;x;y;Bahnhofstrasse\n", "real;3;2600000;1200000;Bahnhofstrasse\n"] {
            let mut z = zip::ZipWriter::new(std::fs::File::create(&path).unwrap());
            z.start_file("adr.csv", zip::write::SimpleFileOptions::default()).unwrap();
            z.write_all(format!("ADR_STATUS;ADR_NUMBER;ADR_EASTING;ADR_NORTHING;STN_LABEL\n{body}").as_bytes()).unwrap();
            z.finish().unwrap();
            assert!(read(&path, None).is_err() && read(&path, Some(&BBox::from_deg(46.0, 7.0, 47.0, 8.0))).is_err(), "{body:?}");
        }
        std::fs::remove_dir_all(&dir).ok();
    }

    #[test]
    fn rows_with_quoted_names_are_read_whole() {
        let mut r = Vec::new();
        kante_core::swiss::split_csv("1;Via dei Grotti;5;\"Cascina; \"\"Grotto\"\"\";6743 Bodio TI;Giornico;TI;real;2713438.037;1137585.965", b';', &mut r);
        assert_eq!((r.len(), r[3].as_str(), split_zip_label(&r[4]), split_zip_label("Bern")), (10, "Cascina; \"Grotto\"", ("6743", "Bodio TI"), ("", "Bern")));
    }

    // ---- doors tests
    #[test]
    fn addresses_merge() {
        assert_eq!(merge_addr("Bahnhofstrasse 12", "Bahnhofstrasse 12a"), "Bahnhofstrasse 12, 12a");
        assert_eq!(merge_addr("Bahnhofstrasse 12, 12a", "Bahnhofstrasse 14"), "Bahnhofstrasse 12, 12a, 14");
        assert_eq!(merge_addr("Bahnhofstrasse 12", "Gartenweg 1"), "Bahnhofstrasse 12, Gartenweg 1");
    }

    #[test]
    fn lines_through_buildings() {
        let house = vec![vec![(0.0, 0.0), (20.0, 0.0), (20.0, 16.0), (0.0, 16.0)]];
        let cases = [
            ((0.0, 8.0), (20.0, 8.0), 0.0, true),
            ((10.0, 0.0), (10.0, -6.0), 0.0, false),
            ((1.0, -0.1), (19.0, -0.1), 0.0, false),
            ((10.0, 16.0), (10.0, -2.0), 0.0, true),
            ((10.0, 16.0), (10.0, -2.0), 5.0, true),
            ((10.0, 0.0), (10.0, 3.0), 5.0, false),
            ((10.0, 0.0), (10.0, 8.0), 0.0, false),
            ((10.0, 8.0), (10.0, 0.0), 0.0, false),
            ((10.0, 8.0), (10.0, -5.0), 0.0, true),
            ((10.0, -8.0), (10.0, 0.0), 0.0, false),
            ((4.0, 6.0), (10.0, 0.0), 0.0, false),
            ((30.0, 1.0), (10.0, 0.0), 0.0, true),
            ((-3.0, 0.3), (10.0, 0.0), 0.0, true),
            ((10.0, 0.25), (10.0, -6.0), 0.0, false),
            ((10.0, 0.31), (10.0, -6.0), 0.0, true),
        ];
        for (p, q, arc, want) in cases {
            assert_eq!(through_building(p, q, arc, std::iter::once(house.as_slice())), want, "{p:?}->{q:?} arc={arc}");
        }
        let u = vec![vec![(0.0, 0.0), (30.0, 0.0), (30.0, 20.0), (20.0, 20.0), (20.0, 8.0), (10.0, 8.0), (10.0, 20.0), (0.0, 20.0)]];
        assert!(through_building((5.0, 15.0), (23.0, 15.0), 0.0, std::iter::once(u.as_slice())));
        assert!(!through_building((5.0, 4.0), (25.0, 4.0), 0.0, std::iter::once(u.as_slice())));
        let court = vec![house[0].clone(), vec![(5.0, 4.0), (15.0, 4.0), (15.0, 12.0), (5.0, 12.0)]];
        assert!(!through_building((10.0, 8.0), (14.0, 8.0), 0.0, std::iter::once(court.as_slice())));
        assert!(planar::hit((0.0, -5.0), (0.0, 5.0), (-10.0, 0.0), (0.0, 0.0)).is_some());
        assert!(planar::hit((0.0, -5.0), (0.0, 5.0), (0.0, 0.0), (10.0, 0.0)).is_some());
    }

    #[test]
    fn doors_are_joined_by_the_cheapest_way_and_never_across_a_track_on_the_ground() {
        let mut w = World::new();
        w.way((-100.0, -4.0), (100.0, -4.0), 4, EdgeKind::RoadBusy, 0);
        w.way((-100.0, -5.0), (100.0, -5.0), 4, EdgeKind::RoadBusy, 0);
        w.way((-100.0, -6.0), (100.0, -6.0), 4, EdgeKind::Sidewalk, 0);
        let b = w.building(-10.0, 0.0, 10.0, 20.0);
        w.door(b, 0.0, 0.0, DoorKind::Main, DOOR_WC_UNKNOWN);
        w.door(b, 0.0, 20.0, DoorKind::Yes, DOOR_WC_UNKNOWN);
        for (x0, y0, sw_y, rail_y, off) in [(200.0, 10.0, 0.0, 5.0, false), (400.0, 10.0, 0.0, 5.0, true), (600.0, 0.0, -0.2, -0.1, false)] {
            let b = w.building(x0, y0, x0 + 20.0, y0 + 20.0);
            w.door(b, x0 + 10.0, y0, DoorKind::Main, DOOR_WC_UNKNOWN);
            w.way((x0 - 50.0, sw_y), (x0 + 50.0, sw_y), 4, EdgeKind::Sidewalk, 0);
            w.rail(&[(x0 - 50.0, rail_y), (x0 + 10.0, rail_y), (x0 + 50.0, rail_y)], off);
        }
        w.building(800.0, 0.0, 820.0, 20.0);
        let (r, ix, st) = w.finish_with_stats();
        let front = ix.doors.attach_of(0);
        assert_eq!(r.graph().edges[front[0].edge as usize].kind, EdgeKind::Sidewalk);
        assert!(front.iter().all(|a| !a.through()));
        let back = ix.doors.attach_of(1);
        assert!(!back.is_empty() && back.iter().all(|a| a.through()) && st.through_only == 1);
        assert!(ix.doors.attach_of(2).is_empty() && !ix.doors.attach_of(3).is_empty() && ix.doors.attach_of(4).is_empty());
        assert_eq!((ix.doors.buildings.len(), ix.buildings_at(pt(810.0, 10.0)).len()), (5, 1));
    }

    #[test]
    fn a_register_point_goes_on_the_wall_with_a_way_out() {
        let mut w = World::new();
        w.way((-100.0, -3.0), (100.0, -3.0), 10, EdgeKind::Sidewalk, 0);
        for (x0, y0, x1, y1) in [(0.0, 0.0, 20.0, 12.0), (5.0, 12.0, 15.0, 18.0), (-30.0, 12.0, 5.0, 30.0), (15.0, 12.0, 40.0, 30.0), (5.0, 21.0, 15.0, 40.0)] {
            w.building(x0, y0, x1, y1);
        }
        let (r, x, b) = w.router();
        let reg = [Address { pos: pt(10.0, 10.0), label: "Gartenweg 5".into() }, Address { pos: pt(10.0, 17.0), label: "Gartenweg 5.1".into() }];
        let (d, st) = build(&b, &reg, &r, &x);
        assert_eq!(st.register_doors, 2);
        let house = d.doors.iter().position(|x| x.pos.dist_m(&pt(10.0, 10.0)) < 10.5 && x.pos.xy().1 < 11.0).expect("house wall");
        assert!(!d.attach_of(house as u32).is_empty() && d.attach_of(house as u32).iter().all(|a| !a.through()));
        let shed = d.doors.iter().position(|x| x.pos.dist_m(&pt(10.0, 18.0)) < 0.5).expect("shed wall");
        assert!(!d.attach_of(shed as u32).is_empty() && d.attach_of(shed as u32).iter().all(|a| a.through()));
    }

    #[test]
    fn an_index_belongs_to_its_graph() {
        let mk = |y, f| {
            let mut w = World::new();
            w.way((0.0, 0.0), (100.0, y), 2, EdgeKind::Sidewalk, f);
            w.finish()
        };
        let ((rw, iw), (rv, _), (ru, _)) = (mk(0.0, 0), mk(10.0, 0), mk(0.0, EF_WHEELCHAIR_NO));
        assert_eq!(rw.graph().edges.len(), rv.graph().edges.len());
        assert!(iw.fits(rw.graph()) && !iw.fits(rv.graph()) && !iw.fits(ru.graph()));
    }

    // ---- ends tests
    const U_RING: [(f32, f32); 8] = [(0.0, 0.0), (30.0, 0.0), (30.0, 20.0), (20.0, 20.0), (20.0, 8.0), (10.0, 8.0), (10.0, 20.0), (0.0, 20.0)];

    fn busy_detour_world() -> (WalkRouter, DoorIndex) {
        let mut w = World::new();
        w.way((-10.0, 0.0), (0.0, 0.0), 2, EdgeKind::Footway, 0);
        w.way((0.0, 0.0), (100.0, 0.0), 4, EdgeKind::RoadBusy, 0);
        w.way((0.0, 0.0), (0.0, 10.0), 1, EdgeKind::Footway, 0);
        w.way((0.0, 10.0), (100.0, 10.0), 4, EdgeKind::Footway, 0);
        w.way((100.0, 10.0), (100.0, 0.0), 1, EdgeKind::Footway, 0);
        w.way((100.0, 0.0), (110.0, 0.0), 2, EdgeKind::Footway, 0);
        w.finish()
    }

    fn corner(doors: &[(f32, f32, DoorKind, &str)]) -> (WalkRouter, DoorIndex) {
        let mut w = World::new();
        w.named_way((-60.0, -8.0), (60.0, -8.0), 6, EdgeKind::Road, "Hauptstrasse");
        w.named_way((28.0, -60.0), (28.0, 60.0), 6, EdgeKind::Road, "Nebengasse");
        w.way((-60.0, -3.0), (23.0, -3.0), 6, EdgeKind::Sidewalk, 0);
        w.way((23.0, -3.0), (23.0, 60.0), 6, EdgeKind::Sidewalk, 0);
        w.way((23.0, -3.0), (28.0, -8.0), 1, EdgeKind::Footway, 0);
        let b = w.building(0.0, 0.0, 20.0, 20.0);
        for &(x, y, k, a) in doors {
            w.door_addr(b, x, y, k, a);
        }
        w.finish()
    }

    fn door_pen(e: &End, door: u32) -> f32 {
        e.joins.iter().filter(|j| j.door == Some(door)).map(|j| j.pen_s).fold(f32::INFINITY, f32::min)
    }

    fn island_world() -> (WalkRouter, DoorIndex) {
        let mut w = World::new();
        w.way((-150.0, 5.0), (150.0, 5.0), 10, EdgeKind::Footway, 0);
        w.way((-1000.0, -60.0), (1000.0, -60.0), 40, EdgeKind::Road, 0);
        let (r, ix) = w.finish();
        assert!(r.on_island(r.snap(pt(0.0, 5.0), &SnapOptions::default()).unwrap().edge));
        assert!(!r.on_island(r.snap(pt(0.0, -60.0), &SnapOptions::default()).unwrap().edge));
        (r, ix)
    }

    #[test]
    fn a_back_door_joined_through_the_house_to_a_covered_sidewalk_is_a_guess_and_not_step_free() {
        let mut w = World::new();
        w.way((-100.0, -2.0), (100.0, -2.0), 10, EdgeKind::Sidewalk, EF_COVERED);
        let b = w.building(0.0, 0.0, 20.0, 16.0);
        w.door(b, 10.0, 16.0, DoorKind::Main, DOOR_WC_UNKNOWN);
        w.way((150.0, 2.0), (250.0, 2.0), 10, EdgeKind::Footway, EF_COVERED);
        w.way((100.0, -2.0), (150.0, 2.0), 1, EdgeKind::Footway, 0);
        let c = w.building(200.0, 0.0, 220.0, 16.0);
        w.door(c, 210.0, 3.0, DoorKind::Main, DOOR_WC_YES);
        let (r, ix) = w.finish();
        assert!(ix.doors.attach_of(0).iter().all(|a| a.through()) && ix.doors.attach_of(1).iter().any(|a| !a.through()));
        for p in [NORMAL, STEP_FREE] {
            let (c, _, d) = reach_and_walk(&r, &ix, &place(&r, &ix, 10.0, 12.0, &p), &stop_end(&r, 50.0, -2.0, &p), &p, 600.0);
            assert!(c.is_some() && d.wall && !d.step_free && d.approx_start.is_some());
        }
        let (_, w2, d2) = reach_and_walk(&r, &ix, &place(&r, &ix, 210.0, 10.0, &STEP_FREE), &stop_end(&r, 50.0, -2.0, &STEP_FREE), &STEP_FREE, 600.0);
        assert!(w2.from.door.is_some() && !d2.wall && d2.step_free);
    }

    #[test]
    fn a_step_free_main_door_beats_a_back_door_through_the_house() {
        let mut w = World::new();
        w.way((-100.0, -3.0), (100.0, -3.0), 20, EdgeKind::Sidewalk, 0);
        let b = w.building(0.0, 0.0, 30.0, 16.0);
        w.door(b, 25.0, 16.0, DoorKind::Yes, DOOR_WC_UNKNOWN);
        w.door(b, 5.0, 0.0, DoorKind::Main, DOOR_WC_YES);
        let (r, ix) = w.finish();
        for p in [NORMAL, STEP_FREE] {
            let (c, w1, d) = reach_and_walk(&r, &ix, &place(&r, &ix, 25.0, 14.0, &p), &stop_end(&r, 25.0, -3.0, &p), &p, 600.0);
            assert!(c.is_some() && dkind(&ix, &w1.from) == Some(DoorKind::Main) && !d.wall && d.step_free && d.approx_start.is_none());
        }
    }

    #[test]
    fn a_stop_reached_only_from_the_point_is_reached_even_when_the_doors_reach_others() {
        let mut w = World::new();
        w.way((-100.0, -3.0), (100.0, -3.0), 20, EdgeKind::Sidewalk, 0);
        w.way((-100.0, 103.0), (100.0, 103.0), 20, EdgeKind::Footway, 0);
        let b = w.building(0.0, 0.0, 20.0, 100.0);
        w.door(b, 10.0, 0.0, DoorKind::Main, DOOR_WC_UNKNOWN);
        let (r, ix) = w.finish();
        let home = place(&r, &ix, 10.0, 99.0, &NORMAL);
        assert!(home.joins.iter().any(|j| j.door.is_some()) && home.joins.iter().any(|j| j.door.is_none()));
        let (a, b2) = (stop_end(&r, 50.0, -3.0, &NORMAL), stop_end(&r, 50.0, 103.0, &NORMAL));
        let c = reach_costs(&r, &home, &[a.joins[0].snap, b2.joins[0].snap], &NORMAL, 900.0, 900.0);
        assert!(c[0].is_some() && c[1].is_some());
        let (_, wb, db) = reach_and_walk(&r, &ix, &home, &b2, &NORMAL, 900.0);
        assert!(wb.from.door.is_none() && db.wall && db.approx_start.is_some());
        assert!(reach_and_walk(&r, &ix, &home, &a, &NORMAL, 900.0).1.from.door.is_some());
    }

    #[test]
    fn every_door_is_tried_and_the_whole_time_allowed_counts() {
        let mut w = World::new();
        w.way((-20.0, 23.0), (120.0, 23.0), 10, EdgeKind::Footway, 0);
        w.way((-20.0, -3.0), (120.0, -3.0), 10, EdgeKind::Sidewalk, 0);
        let b = w.building(0.0, 0.0, 100.0, 20.0);
        for i in 0..9 {
            w.door(b, 5.0 + 10.0 * i as f32, 20.0, DoorKind::Main, DOOR_WC_UNKNOWN);
        }
        w.door(b, 50.0, 0.0, DoorKind::Garage, DOOR_WC_UNKNOWN);
        w.way((120.0, -3.0), (130.0, -3.0), 1, EdgeKind::Steps, 0);
        w.way((130.0, -3.0), (190.0, -3.0), 4, EdgeKind::Sidewalk, 0);
        let (r, ix) = w.finish();
        let (c, w1, _) = reach_and_walk(&r, &ix, &place(&r, &ix, 50.0, 15.0, &NORMAL), &stop_end(&r, 80.0, -3.0, &NORMAL), &NORMAL, 600.0);
        assert!(c.is_some() && dkind(&ix, &w1.from) == Some(DoorKind::Garage));
        let avoid = WalkProfile { stairs: StairsPref::Avoid, ..NORMAL };
        let (far, from) = (stop_end(&r, 180.0, -3.0, &avoid), place(&r, &ix, 50.0, 15.0, &avoid));
        let t = (0..from.joins.len())
            .filter_map(|k| reach_costs(&r, &End { joins: vec![from.joins[k]], ..from.clone() }, &[far.joins[0].snap], &avoid, 3600.0, 3600.0)[0])
            .map(|c| c.0.secs(1.3))
            .fold(f32::INFINITY, f32::min);
        assert!(reach_costs(&r, &from, &[far.joins[0].snap], &avoid, t + 1.0, t + 1.0)[0].is_some());
        assert!(reach_costs(&r, &from, &[far.joins[0].snap], &avoid, t - 2.0, t - 2.0)[0].is_none());
    }

    #[test]
    fn a_point_in_a_building_without_doors_walks_out_through_its_wall_as_a_guess() {
        let mut w = World::new();
        w.way((-100.0, -3.0), (100.0, -3.0), 20, EdgeKind::Sidewalk, 0);
        w.building(0.0, 0.0, 20.0, 16.0);
        let (r, ix) = w.finish();
        let home = place(&r, &ix, 10.0, 8.0, &STEP_FREE);
        assert!(home.in_building && home.joins.len() == 1 && home.joins[0].wall);
        let st = stop_end(&r, 50.0, -3.0, &STEP_FREE);
        let (c, _, d) = reach_and_walk(&r, &ix, &home, &st, &STEP_FREE, 600.0);
        assert!(c.is_some() && d.wall && !d.step_free && d.approx_start == Some(1));
        let d2 = reach_and_walk(&r, &ix, &st, &home, &STEP_FREE, 600.0).2;
        assert!(d2.wall && !d2.step_free && d2.approx_end.is_some());
    }

    #[test]
    fn every_way_out_of_a_door_onto_a_main_road_counts_four_times() {
        let mut w = World::new();
        w.way((-100.0, -3.0), (100.0, -3.0), 20, EdgeKind::RoadBusy, 0);
        w.way((-100.0, -1.0), (100.0, -1.0), 20, EdgeKind::Sidewalk, EF_WHEELCHAIR_NO);
        w.way((-100.0, -12.0), (100.0, -12.0), 20, EdgeKind::Footway, 0);
        w.way((20.0, -12.0), (30.0, -3.0), 1, EdgeKind::Footway, 0);
        let b = w.building(-10.0, 0.0, 10.0, 20.0);
        w.door(b, 0.0, 0.0, DoorKind::Main, DOOR_WC_UNKNOWN);
        let (r, ix) = w.finish();
        let home = place(&r, &ix, 0.0, 2.0, &STEP_FREE);
        let g = r.graph();
        let road: Vec<&Join> = home.joins.iter().filter(|j| j.door.is_some() && g.edges[j.snap.edge as usize].kind == EdgeKind::RoadBusy).collect();
        assert!(!road.is_empty() && road.iter().all(|j| j.pen_s > 3.0 * j.line_m() / 1.3 - 0.1));
        assert_eq!(g.edges[reach_and_walk(&r, &ix, &home, &stop_end(&r, 28.0, -3.0, &STEP_FREE), &STEP_FREE, 600.0).1.from.snap.edge as usize].kind, EdgeKind::Footway);
    }

    #[test]
    fn a_point_is_put_on_the_ground_not_on_a_bridge_above_it() {
        for flags in [EF_BRIDGE, EF_BRIDGE | EF_COVERED] {
            let mut w = World::new();
            w.way((-100.0, 4.0), (100.0, 4.0), 4, EdgeKind::Footway, flags);
            w.way((-100.0, 8.0), (100.0, 8.0), 4, EdgeKind::Footway, 0);
            w.way((-100.0, 30.0), (100.0, 30.0), 4, EdgeKind::Footway, EF_BRIDGE);
            let (r, _) = w.finish();
            assert!((snap_point(&r, pt(0.0, 0.0), &NORMAL).unwrap().dist_m - 8.0).abs() < 0.5);
            assert!((snap_point(&r, pt(0.0, 31.0), &NORMAL).unwrap().dist_m - 1.0).abs() < 0.5);
        }
    }

    #[test]
    fn the_stop_search_and_the_drawn_walk_agree() {
        let mut w = World::new();
        w.way((-50.0, -3.0), (250.0, -3.0), 30, EdgeKind::Sidewalk, 0);
        w.way((-50.0, 43.0), (250.0, 43.0), 30, EdgeKind::Footway, 0);
        w.way((-50.0, -3.0), (-50.0, 43.0), 4, EdgeKind::Steps, 0);
        w.way((250.0, -3.0), (250.0, 43.0), 4, EdgeKind::Footway, EF_WHEELCHAIR_NO);
        let kinds = [DoorKind::Main, DoorKind::Garage, DoorKind::Service, DoorKind::Yes, DoorKind::Emergency];
        for i in 0..5 {
            let x = 40.0 * i as f32;
            let b = w.building(x, 0.0, x + 30.0, 40.0);
            w.door(b, x + 5.0, 0.0, kinds[i], if i % 2 == 0 { DOOR_WC_YES } else { DOOR_WC_NO });
            w.door(b, x + 25.0, 40.0, kinds[(i + 2) % 5], DOOR_WC_UNKNOWN);
        }
        let (r, ix) = w.finish();
        let mut n = 0;
        for p in [NORMAL, STEP_FREE, WalkProfile { stairs: StairsPref::Avoid, ..NORMAL }] {
            for k in 0..20 {
                let home = place(&r, &ix, 3.0 + 9.7 * k as f32, 5.0 + (k * 7 % 30) as f32, &p);
                for (sx, sy) in [(-20.0, -3.0), (120.0, 43.0), (230.0, -3.0)] {
                    let to = stop_end(&r, sx, sy, &p);
                    if walk(&r, &home, &to, &p).is_some() {
                        assert!(reach_and_walk(&r, &ix, &home, &to, &p, 3600.0).0.is_some());
                        n += 1;
                    }
                }
            }
        }
        assert!(n > 100);
    }

    #[test]
    fn a_walk_out_of_a_building_passes_its_door() {
        let mut w = World::new();
        w.way((-100.0, -0.3), (100.0, -0.3), 20, EdgeKind::Sidewalk, 0);
        let b = w.building(0.0, 0.0, 20.0, 16.0);
        w.door(b, 10.0, 0.0, DoorKind::Main, DOOR_WC_YES);
        let (r, ix) = w.finish();
        let (_, w1, d) = reach_and_walk(&r, &ix, &place(&r, &ix, 3.0, 8.0, &STEP_FREE), &stop_end(&r, 50.0, -0.3, &STEP_FREE), &STEP_FREE, 600.0);
        assert!(w1.from.door.is_some() && !d.wall && d.step_free);
        assert!(d.geometry.iter().any(|p| p.dist_m(&pt(10.0, 0.0)) < 0.05));
        assert!(d.geometry.windows(2).all(|s| !ix.through(s[0], s[1], 0.0)));
    }

    #[test]
    fn inside_to_the_door_through_another_building_is_a_guess() {
        let mut w = World::new();
        w.way((-100.0, -3.0), (100.0, -3.0), 20, EdgeKind::Sidewalk, 0);
        let a = w.building(0.0, 0.0, 20.0, 16.0);
        w.door(a, 10.0, 0.0, DoorKind::Main, DOOR_WC_YES);
        w.building(12.0, 4.0, 30.0, 12.0);
        let (r, ix) = w.finish();
        let (_, w1, d) = reach_and_walk(&r, &ix, &place(&r, &ix, 15.0, 8.0, &STEP_FREE), &stop_end(&r, 50.0, -3.0, &STEP_FREE), &STEP_FREE, 600.0);
        assert!(w1.from.wall && d.wall && !d.step_free && d.approx_start.is_some());
    }

    #[test]
    fn a_stop_the_point_reaches_within_the_limit_is_reached_whatever_a_door_costs() {
        let mut w = World::new();
        w.way((-100.0, -2.0), (100.0, -2.0), 20, EdgeKind::Sidewalk, 0);
        w.way((10.0, 13.0), (60.0, 13.0), 5, EdgeKind::Footway, 0);
        w.way((60.0, 13.0), (60.0, -2.0), 1, EdgeKind::Footway, 0);
        let b = w.building(0.0, 0.0, 20.0, 10.0);
        w.door(b, 10.0, 10.0, DoorKind::Main, DOOR_WC_UNKNOWN);
        let (r, ix) = w.finish();
        let (home, to) = (place(&r, &ix, 10.0, 2.0, &NORMAL), stop_end(&r, 25.0, -2.0, &NORMAL));
        let free = walk(&r, &home, &to, &NORMAL).unwrap();
        assert!(free.from.door.is_some() && free.secs > 60.0);
        let c = reach_costs(&r, &home, &[to.joins[0].snap], &NORMAL, 45.0, 45.0)[0].unwrap();
        let secs = c.0.secs(1.3);
        assert!(secs < 20.0 && home.joins[c.1].door.is_none());
        let drawn = walk_within(&r, &home, &to, &NORMAL, Some(secs)).unwrap();
        assert!((drawn.secs - secs).abs() < 0.5 && drawn.from.door.is_none());
        let d = draw(Some(&ix), &home, &to, &drawn);
        assert!(d.wall && d.approx_start.is_some() && !d.step_free);
        let alone = End { joins: home.joins.iter().filter(|j| j.door.is_none()).copied().collect(), ..home.clone() };
        assert!((reach_costs(&r, &alone, &[to.joins[0].snap], &NORMAL, 45.0, 45.0)[0].unwrap().0.secs(1.3) - secs).abs() < 0.01);
    }

    #[test]
    fn a_snap_that_leads_nowhere_is_not_taken() {
        let mut w = World::new();
        w.way((-30.0, -1.82), (30.0, -1.82), 3, EdgeKind::Road, 0);
        w.way((-50.0, 1.64), (50.0, 1.64), 5, EdgeKind::Footway, EF_BRIDGE);
        w.way((50.0, 1.64), (300.0, 1.64), 10, EdgeKind::Footway, 0);
        let (r, ix) = w.finish();
        for p in [NORMAL, STEP_FREE] {
            let (c, w1, d) = reach_and_walk(&r, &ix, &place(&r, &ix, 0.0, 0.0, &p), &stop_end(&r, 250.0, 1.64, &p), &p, 600.0);
            assert!(c.is_some() && !d.wall && d.approx_start.is_none() && r.graph().edges[w1.from.snap.edge as usize].flags & EF_BRIDGE != 0);
        }
    }

    #[test]
    fn a_line_across_the_open_side_of_a_u_is_through_a_building() {
        let mut w = World::new();
        w.way((25.0, 0.0), (25.0, 30.0), 3, EdgeKind::Corridor, EF_INDOOR);
        w.way((25.0, 30.0), (100.0, 30.0), 3, EdgeKind::Footway, 0);
        w.poly(&U_RING);
        let (r, ix) = w.finish();
        let (_, w1, d) = reach_and_walk(&r, &ix, &place(&r, &ix, 5.0, 15.0, &STEP_FREE), &stop_end(&r, 90.0, 30.0, &STEP_FREE), &STEP_FREE, 600.0);
        assert!(w1.from.wall && d.wall && d.approx_start.is_some() && !d.step_free);
    }

    #[test]
    fn a_station_is_entered_from_a_way_that_leads_on() {
        let mut w = World::new();
        w.way((-20.0, 1.4), (0.0, 1.4), 2, EdgeKind::Footway, 0);
        w.way((0.0, 1.4), (10.0, 1.4), 1, EdgeKind::Steps, 0);
        w.way((10.0, 1.4), (60.0, 1.4), 5, EdgeKind::Footway, 0);
        w.way((-50.0, -12.0), (60.0, -12.0), 11, EdgeKind::Footway, 0);
        w.way((60.0, -12.0), (60.0, 1.4), 1, EdgeKind::Footway, 0);
        let (r, ix) = w.finish();
        let station = End::station(&r, Some(&ix), pt(-5.0, 0.0), &STEP_FREE);
        assert!(station.joins.len() >= 2);
        let (c, w1, _) = reach_and_walk(&r, &ix, &station, &stop_end(&r, 30.0, 1.4, &STEP_FREE), &STEP_FREE, 600.0);
        assert!(c.is_some() && w1.path.stairs_up == 0 && w1.path.stairs_down == 0);
    }

    #[test]
    fn a_stop_some_walk_reaches_within_the_limit_is_reached_whatever_the_preferred_route_takes() {
        let (r, ix) = busy_detour_world();
        let (here, to) = (place(&r, &ix, -5.0, 1.0, &NORMAL), stop_end(&r, 105.0, 0.0, &NORMAL));
        assert!(walk(&r, &here, &to, &NORMAL).unwrap().secs > 95.0);
        let (c, w1, _) = reach_and_walk(&r, &ix, &here, &to, &NORMAL, 95.0);
        let c = c.expect("reached");
        assert!(c <= 95.0 && (c - w1.secs).abs() < 0.5);
    }

    #[test]
    fn many_doors_never_crowd_out_the_points_own_lines() {
        let mut w = World::new();
        w.way((-20.0, -3.0), (320.0, -3.0), 20, EdgeKind::Sidewalk, 0);
        let b = w.building(0.0, 0.0, 300.0, 20.0);
        for i in 0..300 {
            w.door(b, 0.5 + i as f32, 0.0, DoorKind::Yes, DOOR_WC_UNKNOWN);
        }
        let (r, ix) = w.finish();
        let here = place(&r, &ix, 150.0, 10.0, &NORMAL);
        let main = snap_main(&r, pt(150.0, 10.0), &NORMAL).unwrap();
        assert!(here.joins.len() <= 264 && here.joins.iter().any(|j| j.door.is_none() && j.snap.edge == main.edge));
    }

    #[test]
    fn a_line_through_a_building_is_taken_only_where_no_other_will_do() {
        let mut w = World::new();
        w.way((-300.0, 38.0), (200.0, 38.0), 8, EdgeKind::Footway, 0);
        w.way((-300.0, 38.0), (-300.0, -57.0), 4, EdgeKind::Footway, 0);
        w.way((-300.0, -57.0), (200.0, -57.0), 8, EdgeKind::Footway, 0);
        w.way((200.0, -57.0), (900.0, -57.0), 10, EdgeKind::Footway, 0);
        w.building(-10.0, -40.0, 10.0, -20.0);
        let (r, ix) = w.finish();
        for p in [NORMAL, STEP_FREE] {
            let (here, to) = (place(&r, &ix, 0.0, 0.0, &p), stop_end(&r, 850.0, -57.0, &p));
            assert!(here.joins.iter().any(|j| j.doubt == 1 && !j.wall) && here.joins.iter().any(|j| j.doubt == 2 && j.wall));
            let (_, _, _, gen_wall) = r.route_between(&here.sources(), &to.sources(), &p).unwrap();
            let w1 = walk(&r, &here, &to, &p).unwrap();
            let d = draw(Some(&ix), &here, &to, &w1);
            assert!(!w1.from.wall && !d.wall && d.approx_start.is_some() && !d.step_free && w1.secs > gen_wall);
            let (c, w2, _) = reach_and_walk(&r, &ix, &here, &to, &p, 3600.0);
            assert!(c.is_some() && !w2.from.wall);
        }
        let mut w = World::new();
        w.way((-200.0, -57.0), (900.0, -57.0), 10, EdgeKind::Footway, 0);
        w.building(-10.0, -40.0, 10.0, -20.0);
        let (r, ix) = w.finish();
        let (c, w1, d) = reach_and_walk(&r, &ix, &place(&r, &ix, 0.0, 0.0, &NORMAL), &stop_end(&r, 850.0, -57.0, &NORMAL), &NORMAL, 3600.0);
        assert!(c.is_some() && w1.from.unsure && d.approx_start.is_some() && !d.step_free);
    }

    #[test]
    fn a_line_through_a_building_serves_only_the_stops_no_other_line_reaches_and_more_time_never_loses_a_stop() {
        let mut w = World::new();
        w.way((-300.0, 15.0), (300.0, 15.0), 12, EdgeKind::Footway, 0);
        w.way((-300.0, -30.0), (300.0, -30.0), 12, EdgeKind::Footway, 0);
        w.building(-10.0, -25.0, 10.0, -5.0);
        let (r, ix) = w.finish();
        for p in [NORMAL, STEP_FREE] {
            let here = place(&r, &ix, 0.0, 0.0, &p);
            let targets = [snap(&r, 250.0, 15.0, &p), snap(&r, 20.0, -30.0, &p)];
            let mut before = [false; 2];
            for limit in [30.0, 60.0, 120.0, 300.0, 600.0, 1200.0] {
                let c = reach_costs(&r, &here, &targets, &p, limit, limit);
                for (i, x) in c.iter().enumerate() {
                    assert!(x.is_some() || !before[i]);
                    before[i] = x.is_some();
                }
                assert!(c[0].is_none_or(|(_, k)| !here.joins[k].unsure));
                assert!(c[1].is_none_or(|(_, k)| here.joins[k].unsure && here.joins[k].wall));
            }
            assert!(before[0] && before[1]);
            let (_, w1, d) = reach_and_walk(&r, &ix, &here, &stop_end(&r, 20.0, -30.0, &p), &p, 1200.0);
            assert!(w1.from.unsure && d.approx_start.is_some() && !d.step_free);
        }
    }

    #[test]
    fn a_point_on_a_footbridge_starts_on_it() {
        let mut w = World::new();
        w.way((-60.0, 1.64), (60.0, 1.64), 6, EdgeKind::Footway, EF_BRIDGE);
        w.way((60.0, 1.64), (400.0, 1.64), 10, EdgeKind::Footway, 0);
        w.way((400.0, 1.64), (400.0, -26.0), 1, EdgeKind::Footway, 0);
        w.way((-100.0, -26.0), (400.0, -26.0), 10, EdgeKind::Footway, 0);
        let (r, ix) = w.finish();
        for p in [NORMAL, STEP_FREE] {
            let (here, to) = (place(&r, &ix, 0.0, 0.0, &p), stop_end(&r, 300.0, -26.0, &p));
            let w1 = walk(&r, &here, &to, &p).unwrap();
            assert!(r.graph().edges[w1.from.snap.edge as usize].flags & EF_BRIDGE != 0 && draw(Some(&ix), &here, &to, &w1).approx_start.is_none());
            let (c, w2, _) = reach_and_walk(&r, &ix, &here, &to, &p, 3600.0);
            assert!(c.is_some() && r.graph().edges[w2.from.snap.edge as usize].flags & EF_BRIDGE != 0);
        }
    }

    #[test]
    fn a_point_on_the_ground_does_not_start_on_a_bridge_further_off() {
        let mut w = World::new();
        w.way((-300.0, 8.0), (300.0, 8.0), 12, EdgeKind::Footway, 0);
        w.way((300.0, 8.0), (300.0, 25.0), 1, EdgeKind::Footway, 0);
        w.way((-300.0, 25.0), (300.0, 25.0), 12, EdgeKind::Footway, EF_BRIDGE);
        w.way((-300.0, 25.0), (-300.0, 200.0), 4, EdgeKind::Footway, 0);
        let (r, ix) = w.finish();
        assert!((snap_point(&r, pt(0.0, 0.0), &NORMAL).unwrap().dist_m - 8.0).abs() < 0.5);
        for p in [NORMAL, STEP_FREE] {
            let w1 = walk(&r, &place(&r, &ix, 0.0, 0.0, &p), &stop_end(&r, -300.0, 150.0, &p), &p).unwrap();
            assert!(r.graph().edges[w1.from.snap.edge as usize].flags & EF_BRIDGE == 0 && !w1.from.unsure);
        }
    }

    #[test]
    fn a_point_between_a_footbridge_and_a_service_road_starts_on_one_of_them() {
        let mut w = World::new();
        w.way((-60.0, 1.64), (60.0, 1.64), 6, EdgeKind::Footway, EF_BRIDGE);
        w.way((60.0, 1.64), (300.0, 1.64), 10, EdgeKind::Footway, 0);
        w.way((-40.0, -1.82), (40.0, -1.82), 4, EdgeKind::Road, 0);
        w.way((40.0, -1.82), (60.0, 1.64), 1, EdgeKind::Footway, 0);
        w.way((-100.0, -26.0), (500.0, -26.0), 12, EdgeKind::Footway, 0);
        w.way((300.0, 1.64), (300.0, -26.0), 1, EdgeKind::Footway, 0);
        let (r, ix) = w.finish();
        for p in [NORMAL, STEP_FREE] {
            let (here, to) = (place(&r, &ix, 0.0, 0.0, &p), stop_end(&r, -80.0, -26.0, &p));
            assert!(here.joins.iter().any(|j| j.snap.dist_m > 20.0 && j.doubt == 1));
            let w1 = walk(&r, &here, &to, &p).unwrap();
            assert!(w1.from.snap.dist_m < 2.0 && draw(Some(&ix), &here, &to, &w1).approx_start.is_none());
            let (c, w2, _) = reach_and_walk(&r, &ix, &here, &to, &p, 3600.0);
            assert!(c.is_some() && w2.from.snap.dist_m < 2.0);
        }
    }

    #[test]
    fn a_stop_is_reached_when_the_walk_rounded_up_to_the_second_is_within_the_limit() {
        let (r, ix) = busy_detour_world();
        let (here0, to) = (place(&r, &ix, -5.0, 1.0, &NORMAL), stop_end(&r, 105.0, 0.0, &NORMAL));
        let p0 = walk(&r, &here0, &to, &NORMAL).unwrap().secs;
        let limit = p0.floor();
        let p = WalkProfile { speed_mps: NORMAL.speed_mps * p0 / (limit + 0.0005), ..NORMAL };
        let here = place(&r, &ix, -5.0, 1.0, &p);
        let preferred = walk(&r, &here, &to, &p).unwrap().secs;
        let quickest = r.quickest_between(&here.sources(), &to.sources(), &p).map(|(i, j, q, _)| walk_of(&here, &to, i, j, q, &p).secs).unwrap();
        assert!(preferred > limit && preferred < limit + 0.001 && quickest < limit - 5.0);
        let c = reach_costs(&r, &here, &[to.joins[0].snap], &p, limit, limit)[0].map(|c| c.0.secs(p.speed_mps)).expect("reached");
        assert!(c.ceil() <= limit && reach_costs(&r, &here, &[to.joins[0].snap], &p, quickest.ceil() - 1.0, quickest.ceil() - 1.0)[0].is_none());
    }

    #[test]
    fn a_boarding_points_line_to_its_link_through_a_building_is_a_guess() {
        let mut w = World::new();
        w.way((-100.0, 20.0), (100.0, 20.0), 8, EdgeKind::Footway, 0);
        w.building(-10.0, 5.0, 10.0, 15.0);
        let (r, ix) = w.finish();
        let link = snap(&r, 0.0, 0.0, &STEP_FREE);
        let at = End::stop(&r, Some(&ix), pt(0.0, 0.0), Some(link), false);
        assert!(at.joins[0].wall && at.joins[0].unsure);
        let to = End::stop(&r, Some(&ix), pt(80.0, 21.0), Some(snap(&r, 80.0, 20.0, &STEP_FREE)), false);
        let d = draw(Some(&ix), &at, &to, &walk(&r, &at, &to, &STEP_FREE).unwrap());
        assert!(d.approx_start.is_some() && !d.step_free && !End::stop(&r, Some(&ix), pt(0.0, 0.0), Some(link), true).joins[0].unsure);
    }

    #[test]
    fn a_line_across_a_railway_track_is_taken_only_where_nothing_else_reaches() {
        let mut w = World::new();
        w.way((-200.0, -2.0), (200.0, -2.0), 8, EdgeKind::Footway, 0);
        w.way((-200.0, 10.0), (200.0, 10.0), 8, EdgeKind::Footway, 0);
        w.way((150.0, -2.0), (150.0, 10.0), 1, EdgeKind::Crossing, 0);
        w.rail(&[(-300.0, 4.0), (300.0, 4.0)], false);
        let (r, ix) = w.finish();
        for p in [NORMAL, STEP_FREE] {
            let (here, to) = (place(&r, &ix, 0.0, 0.0, &p), stop_end(&r, 0.0, 10.0, &p));
            assert!(here.joins.iter().any(|j| j.snap.dist_m > 9.0 && j.doubt == 2));
            let (c, w1, d) = reach_and_walk(&r, &ix, &here, &to, &p, 3600.0);
            assert!(c.is_some() && w1.from.doubt == 0 && d.approx_start.is_none() && w1.secs > 200.0);
            let (c, w2, d) = reach_and_walk(&r, &ix, &here, &to, &p, 60.0);
            assert!(c.is_some() && w2.from.doubt == 2 && d.approx_start.is_some() && !d.step_free);
        }
    }

    #[test]
    fn a_walk_with_a_guessed_end_is_never_step_free() {
        let mut w = World::new();
        w.way((-100.0, 30.0), (100.0, 30.0), 8, EdgeKind::Footway, 0);
        let (r, ix) = w.finish();
        let (at, to) = (End::stop(&r, Some(&ix), pt(0.0, 0.0), Some(snap(&r, 0.0, 0.0, &STEP_FREE)), false), End::stop(&r, Some(&ix), pt(80.0, 30.0), Some(snap(&r, 80.0, 30.0, &STEP_FREE)), false));
        let d = draw(Some(&ix), &at, &to, &walk(&r, &at, &to, &STEP_FREE).unwrap());
        assert!(d.approx_start.is_some() && !d.step_free);
    }

    #[test]
    fn a_point_next_to_its_buildings_wall_leaves_by_its_own_door() {
        let mut w = World::new();
        w.way((-100.0, -3.0), (100.0, -3.0), 8, EdgeKind::Sidewalk, 0);
        let b = w.building(0.0, 0.0, 20.0, 16.0);
        w.building(-20.0, 0.0, 0.0, 16.0);
        w.building(20.0, 0.0, 40.0, 16.0);
        w.door(b, 10.0, 0.0, DoorKind::Main, DOOR_WC_YES);
        let (r, ix) = w.finish();
        let (here, to) = (place(&r, &ix, 0.2, 8.0, &STEP_FREE), stop_end(&r, 60.0, -3.0, &STEP_FREE));
        let door = here.joins.iter().find(|j| j.door.is_some()).unwrap();
        assert!(!door.wall && door.doubt == 0);
        let w1 = walk(&r, &here, &to, &STEP_FREE).unwrap();
        let d = draw(Some(&ix), &here, &to, &w1);
        assert!(w1.from.door.is_some() && d.step_free && d.approx_start.is_none());
    }

    #[test]
    fn a_walk_through_a_door_that_is_not_step_free_is_not_step_free_for_anyone() {
        let mut w = World::new();
        w.way((-100.0, -3.0), (100.0, -3.0), 8, EdgeKind::Sidewalk, 0);
        let b = w.building(0.0, 0.0, 20.0, 16.0);
        w.door(b, 10.0, 0.0, DoorKind::Main, DOOR_WC_NO);
        let (r, ix) = w.finish();
        let (here, to) = (place(&r, &ix, 10.0, 8.0, &NORMAL), stop_end(&r, 60.0, -3.0, &NORMAL));
        let w1 = walk(&r, &here, &to, &NORMAL).unwrap();
        assert!(w1.from.door.is_some() && !draw(Some(&ix), &here, &to, &w1).step_free);
    }

    #[test]
    fn a_line_inside_to_the_door_that_leaves_the_building_on_the_way_is_through_a_wall() {
        let mut w = World::new();
        w.way((-10.0, 25.0), (100.0, 25.0), 8, EdgeKind::Sidewalk, 0);
        w.poly(&U_RING);
        w.door(0, 25.0, 20.0, DoorKind::Main, DOOR_WC_YES);
        let (r, ix) = w.finish();
        let door = place(&r, &ix, 5.0, 15.0, &STEP_FREE).joins.into_iter().find(|j| j.door.is_some()).unwrap();
        assert!(door.wall && door.doubt == 2);
    }

    #[test]
    fn a_line_inside_to_the_door_through_a_jog_in_its_wall_is_through_a_wall() {
        let mut w = World::new();
        w.way((-10.0, -5.0), (40.0, -5.0), 5, EdgeKind::Sidewalk, 0);
        w.poly(&[(0.0, 0.0), (8.0, 0.0), (8.0, 2.0), (9.0, 2.0), (9.0, 0.0), (20.0, 0.0), (20.0, 16.0), (0.0, 16.0)]);
        w.door(0, 10.0, 0.0, DoorKind::Main, DOOR_WC_YES);
        let (r, ix) = w.finish();
        let door = place(&r, &ix, 6.0, 3.0, &NORMAL).joins.into_iter().find(|j| j.door.is_some()).unwrap();
        assert!(door.wall && door.doubt == 2);
    }

    #[test]
    fn a_door_knows_whether_it_looks_onto_its_address_street() {
        let (_, ix) = corner(&[(10.0, 0.0, DoorKind::Yes, "Hauptstrasse 1"), (20.0, 10.0, DoorKind::Yes, "Hauptstrasse 1"), (20.0, 14.0, DoorKind::Yes, "Nebengasse 2")]);
        assert_eq!((0..3).map(|d| ix.doors.door_faces(d)).collect::<Vec<_>>(), vec![DOOR_FACES_OWN, DOOR_FACES_OTHER, DOOR_FACES_OWN]);
    }

    #[test]
    fn the_front_door_of_its_address_and_the_main_door_are_preferred() {
        let (r, ix) = corner(&[(10.0, 0.0, DoorKind::Yes, "Hauptstrasse 1"), (20.0, 10.0, DoorKind::Yes, "Hauptstrasse 1")]);
        let e = End::place(&r, Some(&ix), pt(10.0, 10.0), &NORMAL);
        assert!(door_pen(&e, 1) - door_pen(&e, 0) > DOOR_OTHER_STREET_M / 1.3 - 1.0);
        let (r, ix) = corner(&[(10.0, 0.0, DoorKind::Main, ""), (5.0, 0.0, DoorKind::Yes, "")]);
        let e = End::place(&r, Some(&ix), pt(8.0, 10.0), &NORMAL);
        assert!(door_pen(&e, 1) - door_pen(&e, 0) > DOOR_NOT_MAIN_M / 1.3 - 0.5);
        let (r, ix) = corner(&[(10.0, 0.0, DoorKind::Yes, "Hauptstrasse 1"), (20.0, 14.0, DoorKind::Yes, "Nebengasse 2")]);
        let e1 = End::place_at(&r, Some(&ix), pt(12.0, 10.0), &NORMAL, Some("Nebengasse 2"));
        let e2 = End::place_at(&r, Some(&ix), pt(12.0, 10.0), &NORMAL, Some("Hauptstrasse 1"));
        let e3 = End::place_at(&r, Some(&ix), pt(12.0, 10.0), &NORMAL, Some("Bahnhofstrasse 9"));
        assert!(door_pen(&e1, 0) - door_pen(&e1, 1) > DOOR_OTHER_ADDRESS_M / 1.3 - 1.0);
        assert!(door_pen(&e2, 1) - door_pen(&e2, 0) > DOOR_OTHER_ADDRESS_M / 1.3 - 1.0);
        assert!((door_pen(&e3, 0) - door_pen(&e3, 1)).abs() < 0.1);
    }

    #[test]
    fn a_line_onto_the_network_across_a_busy_road_counts_more() {
        let mut w = World::new();
        w.way((-60.0, 0.0), (60.0, 0.0), 6, EdgeKind::RoadBusy, 0);
        let north = w.way((-60.0, 9.0), (60.0, 9.0), 6, EdgeKind::Sidewalk, 0);
        let south = w.way((-60.0, -5.0), (60.0, -5.0), 6, EdgeKind::Sidewalk, 0);
        let (r, ix) = w.finish();
        let on_way = |j: &Join, ns: &[u32]| ns.contains(&r.graph().edges[j.snap.edge as usize].a);
        let e = End::place(&r, Some(&ix), pt(0.0, 2.0), &NORMAL);
        let (n, s) = (e.joins.iter().find(|j| on_way(j, &north)).unwrap(), e.joins.iter().find(|j| on_way(j, &south)).unwrap());
        assert!((n.line_m() - 7.0).abs() < 0.1 && (s.line_m() - 7.0).abs() < 0.1 && s.pen_s > n.pen_s + 5.0);
        assert_eq!(crosses_carriageway(&r, pt(0.0, 2.0), s.snap.pos, s.snap.edge), Some(true));
        assert_eq!(crosses_carriageway(&r, pt(0.0, 2.0), n.snap.pos, n.snap.edge), None);
    }

    #[test]
    fn a_walk_along_a_road_is_drawn_at_its_edge_and_its_ends_stay() {
        let mut w = World::new();
        w.way((0.0, 0.0), (200.0, 0.0), 4, EdgeKind::Road, 0);
        w.attrs_minor();
        let (r, ix) = w.finish();
        let near = |p: LatLon, x: f32, y: f32| p.dist_m(&pt(x, y)) < 0.05;
        let to = End::place(&r, Some(&ix), pt(180.0, -6.0), &NORMAL);
        let (_, _, d) = reach_and_walk(&r, &ix, &stop_end(&r, 20.0, -6.0, &NORMAL), &to, &NORMAL, 900.0);
        assert!(near(d.geometry[0], 20.0, -6.0) && near(*d.geometry.last().unwrap(), 180.0, -6.0) && d.levels.len() == d.geometry.len() && d.head == 1);
        assert!(d.geometry[d.head as usize..=d.path_end as usize].iter().all(|p| (p.lat - pt(0.0, -2.5).lat).abs() <= 2));
        let from = End::stop(&r, None, pt(20.0, 0.0), Some(snap(&r, 20.0, 0.0, &NORMAL)), false);
        let (_, w2, d) = reach_and_walk(&r, &ix, &from, &to, &NORMAL, 900.0);
        assert_eq!((d.head, d.geometry.len(), d.levels.len()), (1, w2.path.geometry.len() + 2, d.geometry.len()));
        assert!(near(d.geometry[0], 20.0, 0.0) && near(d.geometry[1], 20.0, -2.5) && d.approx_start.is_none());
    }

    #[test]
    fn a_road_too_narrow_for_its_edge_is_drawn_on_its_line_where_a_building_stands() {
        let mut w = World::new();
        w.way((0.0, 0.0), (200.0, 0.0), 4, EdgeKind::Road, 0);
        w.building(40.0, -12.0, 160.0, -1.5);
        w.attrs_minor();
        let (r, ix) = w.finish();
        let (_, _, d) = reach_and_walk(&r, &ix, &stop_end(&r, 20.0, -6.0, &NORMAL), &End::place(&r, Some(&ix), pt(180.0, -6.0), &NORMAL), &NORMAL, 900.0);
        assert!(d.geometry.windows(2).all(|s| !ix.through(s[0], s[1], 0.0)));
    }

    #[test]
    fn a_point_on_an_island_of_the_network_walks_off_it_by_a_guessed_line() {
        let (r, ix) = island_world();
        for p in [NORMAL, STEP_FREE] {
            let (here, to) = (place(&r, &ix, 0.0, 0.0, &p), stop_end(&r, 600.0, -60.0, &p));
            assert!(here.joins.iter().any(|j| !r.on_island(j.snap.edge) && j.unsure && j.doubt == 1));
            let (c, w1, d) = reach_and_walk(&r, &ix, &here, &to, &p, 1200.0);
            assert!(c.is_some() && !r.on_island(w1.from.snap.edge) && (w1.from.line_m() - 60.0).abs() < 1.0 && d.approx_start.is_some() && !d.step_free);
        }
    }

    #[test]
    fn a_walk_on_an_island_stays_on_it() {
        let (r, ix) = island_world();
        let w1 = walk(&r, &place(&r, &ix, -100.0, 0.0, &NORMAL), &stop_end(&r, 100.0, 5.0, &NORMAL), &NORMAL).unwrap();
        assert!(r.on_island(w1.from.snap.edge) && !w1.from.unsure && (w1.dist_m - 205.0).abs() < 2.0);
    }

    #[test]
    fn a_point_off_the_islands_takes_no_more_lines() {
        let (r, ix) = island_world();
        let here = place(&r, &ix, 0.0, -50.0, &NORMAL);
        assert!(here.joins.iter().any(|j| !r.on_island(j.snap.edge)) && here.joins.len() == point_candidates(&r, pt(0.0, -50.0), &NORMAL).len());
    }

    #[test]
    fn a_boarding_point_linked_onto_an_island_and_a_point_taken_as_it_is_walk_off_it() {
        let (r, ix) = island_world();
        let to = stop_end(&r, 600.0, -60.0, &NORMAL);
        for e in [End::stop(&r, Some(&ix), pt(0.0, 6.0), Some(snap(&r, 0.0, 5.0, &NORMAL)), false), End::free(&r, Some(&ix), pt(10.0, 4.0), &NORMAL)] {
            assert!(e.joins.len() == 2 && !r.on_island(e.joins[1].snap.edge));
            let w1 = walk(&r, &e, &to, &NORMAL).unwrap();
            assert!(w1.from.unsure && !r.on_island(w1.from.snap.edge));
        }
    }

    #[test]
    fn a_point_farther_than_any_snap_from_a_way_walks_to_the_nearest_by_a_guessed_line() {
        let (r, ix) = island_world();
        let here = place(&r, &ix, 0.0, -460.0, &NORMAL);
        assert!(here.joins.len() == 1 && here.joins[0].unsure && (here.joins[0].line_m() - 400.0).abs() < 1.0);
        let (c, _, d) = reach_and_walk(&r, &ix, &here, &stop_end(&r, 600.0, -60.0, &NORMAL), &NORMAL, 1200.0);
        assert!(c.is_some() && d.approx_start.is_some() && place(&r, &ix, 0.0, -1100.0, &NORMAL).joins.is_empty());
    }

    #[test]
    fn told_the_stops_an_island_is_a_piece_no_boarding_point_is_on_whatever_its_size() {
        let mut w = World::new();
        w.way((-750.0, 300.0), (750.0, 300.0), 30, EdgeKind::Corridor, EF_INDOOR);
        w.way((-150.0, 5.0), (150.0, 5.0), 10, EdgeKind::Footway, 0);
        w.way((-1000.0, -60.0), (1000.0, -60.0), 40, EdgeKind::Road, 0);
        let (mut r, ix) = w.finish();
        let (pier, street, dock) = (snap(&r, 100.0, 5.0, &NORMAL), snap(&r, 600.0, -60.0, &NORMAL), snap(&r, 0.0, 300.0, &NORMAL));
        assert!(!r.on_island(dock.edge) && r.on_island(pier.edge));
        r.set_stops(&[pier.edge, street.edge]);
        assert!(r.on_island(dock.edge) && !r.on_island(pier.edge) && !r.on_island(street.edge));
        let (c, w1, _) = reach_and_walk(&r, &ix, &place(&r, &ix, 0.0, 290.0, &NORMAL), &stop_end(&r, 600.0, -60.0, &NORMAL), &NORMAL, 1800.0);
        assert!(c.is_some() && !r.on_island(w1.from.snap.edge));
        assert!(place(&r, &ix, -100.0, 0.0, &NORMAL).joins.iter().all(|j| {
            r.on_island(j.snap.edge) || j.snap.edge == pier.edge || r.graph().edge_way[j.snap.edge as usize] == r.graph().edge_way[pier.edge as usize]
        }));
    }
}
