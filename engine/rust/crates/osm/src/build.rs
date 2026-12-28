//! Turns classified OSM ways and nodes into a compact [`WalkGraph`] and [`OsmExtract`],
//! including polygon visibility (`area`), building footprints (`buildings`), and post-cut platform stitching/pruning (`stitch`).
use crate::{read::*, tags::*};
use kante_core::{
    geo::{planar, BBox, CellGrid, LatLon, LocalFrame},
    util::build_csr,
    walk::*,
    Dsu,
};
use rayon::prelude::*;
use rustc_hash::{FxHashMap, FxHashSet};
use std::ops::Range;

/// Polygon helpers in local planar metres (open rings).
pub mod area {
    use kante_core::geo::planar::{dist, in_ring, in_rings, orient, seg_dist, signed_area};
    use rustc_hash::FxHashMap;
    pub type P = (f64, f64);
    fn ring_segs(r: &[P]) -> impl Iterator<Item = (P, P)> + '_ {
        (0..r.len()).map(|i| (r[i], r[(i + 1) % r.len()]))
    }
    pub fn near(p: P, ring: &[P], tol: f64) -> bool {
        ring_segs(ring).any(|(u, v)| seg_dist(p, u, v) < tol)
    }
    pub fn near_any(p: P, rings: &[Vec<P>], tol: f64) -> bool {
        rings.iter().any(|r| near(p, r, tol))
    }
    fn samples(p: P, q: P) -> impl Iterator<Item = P> {
        let k = ((dist(p, q) / 2.0).ceil() as usize).clamp(3, 24);
        (0..k).map(move |i| {
            let t = (i as f64 + 0.5) / k as f64;
            (p.0 + (q.0 - p.0) * t, p.1 + (q.1 - p.1) * t)
        })
    }
    /// Distance between two open polygons: 0 when they overlap or touch.
    pub fn ring_distance(a: &[P], b: &[P]) -> f64 {
        if a.iter().any(|p| in_ring(*p, b)) || b.iter().any(|p| in_ring(*p, a)) {
            return 0.0;
        }
        let mut d = f64::INFINITY;
        for ((u, v), (x, y)) in ring_segs(a).flat_map(|s| ring_segs(b).map(move |t| (s, t))) {
            if proper_cross(u, v, x, y) {
                return 0.0;
            }
            d = d.min(seg_dist(u, x, y)).min(seg_dist(x, u, v));
        }
        d
    }
    fn proper_cross(p: P, q: P, u: P, v: P) -> bool {
        const TOL: f64 = 0.02;
        let opp = |a: f64, b: f64| (a > TOL && b < -TOL) || (a < -TOL && b > TOL);
        let (lpq, luv) = (dist(p, q).max(1e-9), dist(u, v).max(1e-9));
        opp(orient(p, q, u) / lpq, orient(p, q, v) / lpq) && opp(orient(u, v, p) / luv, orient(u, v, q) / luv)
    }
    pub fn segment_inside(p: P, q: P, rings: &[Vec<P>]) -> bool {
        let (minx, maxx, miny, maxy) =
            (p.0.min(q.0) - 0.05, p.0.max(q.0) + 0.05, p.1.min(q.1) - 0.05, p.1.max(q.1) + 0.05);
        let crosses = rings.iter().flat_map(|r| ring_segs(r)).any(|(u, v)| {
            u.0.max(v.0) >= minx
                && u.0.min(v.0) <= maxx
                && u.1.max(v.1) >= miny
                && u.1.min(v.1) <= maxy
                && proper_cross(p, q, u, v)
        });
        !crosses && samples(p, q).all(|s| in_rings(s, rings) || near_any(s, rings, 0.05))
    }
    /// Join ways end to end into open closed rings; unclosed ways are dropped.
    pub fn assemble_rings(ways: &[&[u32]]) -> Vec<Vec<u32>> {
        let (mut rings, mut used, mut ends) =
            (Vec::new(), vec![false; ways.len()], FxHashMap::<u32, Vec<u32>>::default());
        for (i, w) in ways.iter().enumerate() {
            if w.len() < 2 || w[0] == w[w.len() - 1] {
                used[i] = true;
                if w.len() >= 4 && w[0] == w[w.len() - 1] {
                    rings.push(w[..w.len() - 1].to_vec());
                }
            } else {
                for end in [w[0], w[w.len() - 1]] {
                    ends.entry(end).or_default().push(i as u32);
                }
            }
        }
        for start in 0..ways.len() {
            if used[start] {
                continue;
            }
            let (mut ring, _) = (ways[start].to_vec(), used[start] = true);
            loop {
                let tail = *ring.last().unwrap();
                if ring[0] == tail {
                    ring.pop();
                    if ring.len() >= 3 {
                        rings.push(ring);
                    }
                    break;
                }
                let Some(j) = ends.get(&tail).and_then(|c| c.iter().copied().find(|&j| !used[j as usize])) else {
                    break;
                };
                used[j as usize] = true;
                let w = ways[j as usize];
                if w[0] == tail {
                    ring.extend_from_slice(&w[1..]);
                } else {
                    ring.extend(w[..w.len() - 1].iter().rev());
                }
            }
        }
        rings
    }
    pub(crate) fn assemble_i64_rings(parts: &[&[i64]]) -> Vec<Vec<i64>> {
        let mut ids: Vec<i64> = parts.iter().flat_map(|p| p.iter().copied()).collect();
        crate::sort_dedup(&mut ids);
        let num: Vec<Vec<u32>> =
            parts.iter().map(|p| p.iter().map(|r| ids.binary_search(r).unwrap() as u32).collect()).collect();
        let slices: Vec<&[u32]> = num.iter().map(Vec::as_slice).collect();
        assemble_rings(&slices).into_iter().map(|r| r.into_iter().map(|i| ids[i as usize]).collect()).collect()
    }
    /// Reflex vertices of outer rings / convex vertices of holes, sharpest first.
    pub fn corner_vertices(rings: &[Vec<P>], min_deg: f64) -> Vec<(u32, u32, f64)> {
        let mut out = Vec::new();
        for (ri, ring) in rings.iter().enumerate() {
            let n = ring.len();
            if n < 3 {
                continue;
            }
            let others: Vec<Vec<P>> =
                rings.iter().enumerate().filter(|(j, _)| *j != ri).map(|(_, r)| r.clone()).collect();
            let s =
                signed_area(ring).signum() * if !others.is_empty() && in_rings(ring[0], &others) { -1.0 } else { 1.0 };
            for i in 0..n {
                let (a, b, c) = (ring[(i + n - 1) % n], ring[i], ring[(i + 1) % n]);
                let (cross, dot) = (
                    (b.0 - a.0) * (c.1 - b.1) - (b.1 - a.1) * (c.0 - b.0),
                    (b.0 - a.0) * (c.0 - b.0) + (b.1 - a.1) * (c.1 - b.1),
                );
                if s * cross < 0.0 {
                    let ang = cross.abs().atan2(dot).to_degrees();
                    if ang >= min_deg {
                        out.push((ri as u32, i as u32, ang));
                    }
                }
            }
        }
        out.sort_by(|x, y| y.2.partial_cmp(&x.2).unwrap().then(x.0.cmp(&y.0)).then(x.1.cmp(&y.1)));
        out
    }
    pub fn visibility_edges(rings: &[Vec<P>], cands: &[(u32, u32)], outline: bool, stretch: f64) -> Vec<(u32, u32)> {
        visibility_edges_around(rings, &[], cands, outline, stretch)
    }
    pub fn hits_obstacle(p: P, q: P, obstacles: &[Vec<P>]) -> bool {
        obstacles.iter().any(|r| {
            ring_segs(r).any(|(u, v)| proper_cross(p, q, u, v))
                || samples(p, q).any(|s| in_ring(s, r) && !near(s, r, 0.3))
        })
    }
    /// Greedy visibility spanner between `cands` inside `rings`, avoiding `obstacles`.
    pub fn visibility_edges_around(
        rings: &[Vec<P>],
        obstacles: &[Vec<P>],
        cands: &[(u32, u32)],
        outline: bool,
        stretch: f64,
    ) -> Vec<(u32, u32)> {
        let (c, pts) = (cands.len(), cands.iter().map(|&(r, v)| rings[r as usize][v as usize]).collect::<Vec<_>>());
        let mut d = vec![f64::INFINITY; c * c];
        for i in 0..c {
            d[i * c + i] = 0.0;
        }
        if outline {
            for (ri, ring) in rings.iter().enumerate() {
                let mut on: Vec<(u32, usize)> =
                    cands.iter().enumerate().filter(|(_, x)| x.0 as usize == ri).map(|(i, x)| (x.1, i)).collect();
                if on.len() < 2 {
                    continue;
                }
                on.sort_unstable();
                for k in 0..on.len() {
                    let ((va, ia), (vb, ib)) = (on[k], on[(k + 1) % on.len()]);
                    if ia == ib {
                        continue;
                    }
                    let (mut len, mut v) = (0.0, va as usize);
                    while v != vb as usize {
                        let w = (v + 1) % ring.len();
                        (len, v) = (len + dist(ring[v], ring[w]), w);
                    }
                    if len < d[ia * c + ib] {
                        (d[ia * c + ib], d[ib * c + ia]) = (len, len);
                    }
                }
            }
            for k in 0..c {
                for i in 0..c {
                    let dik = d[i * c + k];
                    if dik.is_finite() {
                        for j in 0..c {
                            d[i * c + j] = d[i * c + j].min(dik + d[k * c + j]);
                        }
                    }
                }
            }
        }
        let pts_ref = &pts;
        let mut pairs: Vec<_> = (0..c)
            .flat_map(|i| {
                (i + 1..c).filter_map(move |j| {
                    let l = dist(pts_ref[i], pts_ref[j]);
                    (l > 0.3).then_some((l, i as u32, j as u32))
                })
            })
            .collect();
        pairs.sort_by(|x, y| x.0.partial_cmp(&y.0).unwrap().then(x.1.cmp(&y.1)).then(x.2.cmp(&y.2)));
        let mut out = Vec::new();
        for (l, i, j) in pairs {
            let (i, j) = (i as usize, j as usize);
            if d[i * c + j] <= stretch * l
                || !segment_inside(pts[i], pts[j], rings)
                || hits_obstacle(pts[i], pts[j], obstacles)
            {
                continue;
            }
            out.push((i as u32, j as u32));
            let (di, dj): (Vec<f64>, Vec<f64>) =
                ((0..c).map(|x| d[x * c + i]).collect(), (0..c).map(|x| d[x * c + j]).collect());
            for x in 0..c {
                let (via_i, via_j) = (di[x] + l, dj[x] + l);
                if via_i.is_finite() || via_j.is_finite() {
                    for y in 0..c {
                        d[x * c + y] = d[x * c + y].min((via_i + dj[y]).min(via_j + di[y]));
                    }
                }
            }
        }
        out.sort_unstable();
        out
    }
}

/// Building outlines and mapped entrances (`kante-link::doors` turns them into `Doors`).
pub mod buildings {
    use super::area::assemble_i64_rings;
    use crate::read::{for_each_block, load_coords};
    use anyhow::Result;
    use kante_core::{
        geo::{in_ring_deg, BBox, LatLon},
        walk::*,
    };
    use rustc_hash::{FxHashMap, FxHashSet};
    use std::path::Path;
    #[derive(Clone, Debug)]
    pub struct EntranceRaw {
        pub pos: LatLon,
        pub building: u32,
        pub kind: DoorKind,
        pub wheelchair: u8,
        pub addr: String,
    }
    #[derive(Clone, Debug, Default)]
    pub struct BuildingRaw {
        pub outer: Vec<LatLon>,
        pub holes: Vec<Vec<LatLon>>,
    }
    #[derive(Clone, Debug, Default)]
    pub struct BuildingsRaw {
        pub buildings: Vec<BuildingRaw>,
        pub entrances: Vec<EntranceRaw>,
    }
    impl BuildingsRaw {
        pub fn len(&self) -> usize {
            self.buildings.len()
        }
        pub fn is_empty(&self) -> bool {
            self.buildings.is_empty()
        }
        #[inline]
        pub fn ring_of(&self, b: u32) -> &[LatLon] {
            &self.buildings[b as usize].outer
        }
    }
    fn is_building(v: &str) -> bool {
        !v.is_empty() && !matches!(v, "no" | "roof" | "construction" | "proposed" | "demolished")
    }
    pub fn door_kind(entrance: &str, door: &str, access: &str) -> Option<DoorKind> {
        if (entrance.is_empty() && door.is_empty()) || entrance == "no" || door == "no" {
            return None;
        }
        let k = match entrance {
            "main" => DoorKind::Main,
            "shop" => DoorKind::Shop,
            "home" => DoorKind::Home,
            "staircase" => DoorKind::Staircase,
            "service" => DoorKind::Service,
            "exit" => DoorKind::Exit,
            "emergency" => DoorKind::Emergency,
            "garage" => DoorKind::Garage,
            "private" => DoorKind::Private,
            _ => DoorKind::Yes,
        };
        Some(if matches!(access, "private" | "no") && k != DoorKind::Main { DoorKind::Private } else { k })
    }
    #[derive(Clone, Debug)]
    pub struct Piece {
        pub way: i64,
        pub rel: i64,
        pub inner: bool,
        pub refs: Vec<i64>,
    }
    pub type EntranceNode = (i64, LatLon, DoorKind, u8, String);
    pub fn assemble(
        mut pieces: Vec<Piece>,
        pos: impl Fn(i64) -> LatLon,
        mut ents: Vec<EntranceNode>,
        bbox: Option<&BBox>,
    ) -> BuildingsRaw {
        crate::sort_dedup_by(&mut pieces, |p| (p.rel, p.way, p.inner));
        let (entrance_ids, mut out, mut node_bld): (FxHashSet<i64>, _, FxHashMap<i64, u32>) =
            (ents.iter().map(|e| e.0).collect(), BuildingsRaw::default(), FxHashMap::default());
        let ok = |r: &[i64]| r.len() >= 3 && r.iter().all(|&i| !pos(i).is_none());
        let mut add = |out: &mut BuildingsRaw, outer: Vec<i64>, holes: Vec<Vec<i64>>| {
            let ring: Vec<LatLon> = outer.iter().map(|&i| pos(i)).collect();
            if bbox.is_some_and(|b| !ring.iter().any(|p| b.contains(p))) {
                return;
            }
            let b = out.buildings.len() as u32;
            for &i in outer.iter().chain(holes.iter().flatten()) {
                if entrance_ids.contains(&i) {
                    node_bld.entry(i).or_insert(b);
                }
            }
            out.buildings.push(BuildingRaw {
                outer: ring,
                holes: holes.iter().map(|h| h.iter().map(|&i| pos(i)).collect()).collect(),
            });
        };
        let mut k = 0;
        while k < pieces.len() {
            let (rel, mut end) = (pieces[k].rel, k + 1);
            while rel != 0 && end < pieces.len() && pieces[end].rel == rel {
                end += 1;
            }
            if rel == 0 {
                let r = pieces[k].refs[..pieces[k].refs.len() - 1].to_vec();
                if ok(&r) {
                    add(&mut out, r, Vec::new());
                }
            } else {
                let rings = |inner| {
                    assemble_i64_rings(
                        &pieces[k..end]
                            .iter()
                            .filter(|p| p.inner == inner)
                            .map(|p| p.refs.as_slice())
                            .collect::<Vec<_>>(),
                    )
                    .into_iter()
                    .filter(|r| ok(r))
                    .collect::<Vec<_>>()
                };
                let (outers, mut inners) = (rings(false), rings(true));
                for o in outers {
                    let ring: Vec<LatLon> = o.iter().map(|&i| pos(i)).collect();
                    let (mine, rest): (Vec<_>, Vec<_>) =
                        inners.into_iter().partition(|h| in_ring_deg(pos(h[0]), &ring));
                    inners = rest;
                    add(&mut out, o, mine);
                }
            }
            k = end;
        }
        crate::sort_dedup_by(&mut ents, |e| e.0);
        for (id, p, kind, wheelchair, addr) in ents {
            if let Some(&building) = node_bld.get(&id) {
                out.entrances.push(EntranceRaw { pos: p, building, kind, wheelchair, addr });
            }
        }
        out
    }
    pub fn import_buildings<P: AsRef<Path>>(pbfs: &[P], bbox: Option<&BBox>) -> Result<BuildingsRaw> {
        let rel_chunks = for_each_block(pbfs, |block| {
            let mut out = Vec::new();
            for r in block.groups().flat_map(|g| g.relations()) {
                let (mut mp, mut bld) = (false, false);
                for (k, v) in r.tags() {
                    match k {
                        "type" => mp = v == "multipolygon",
                        "building" => bld = is_building(v),
                        _ => {}
                    }
                }
                if mp && bld {
                    out.extend(
                        r.members()
                            .filter(|m| m.member_type == osmpbf::RelMemberType::Way)
                            .map(|m| (m.member_id, r.id(), m.role().unwrap_or("") == "inner")),
                    );
                }
            }
            (!out.is_empty()).then_some(out)
        })?;
        let mut member_of: FxHashMap<i64, Vec<(i64, bool)>> = FxHashMap::default();
        for (w, r, inner) in rel_chunks.into_iter().flatten() {
            member_of.entry(w).or_default().push((r, inner));
        }
        let way_chunks = for_each_block(pbfs, |block| {
            let mut out = Vec::new();
            for w in block.groups().flat_map(|g| g.ways()) {
                let (rels, bld) = (member_of.get(&w.id()), w.tags().any(|(k, v)| k == "building" && is_building(v)));
                if !bld && rels.is_none() {
                    continue;
                }
                let refs: Vec<i64> = w.refs().collect();
                if refs.len() < 2 {
                    continue;
                }
                if bld && refs.len() >= 4 && refs.first() == refs.last() && rels.is_none_or(|rs| rs.iter().all(|r| r.1))
                {
                    out.push(Piece { way: w.id(), rel: 0, inner: false, refs: refs.clone() });
                }
                for &(rel, inner) in rels.map(Vec::as_slice).unwrap_or(&[]) {
                    out.push(Piece { way: w.id(), rel, inner, refs: refs.clone() });
                }
            }
            (!out.is_empty()).then_some(out)
        })?;
        let pieces: Vec<Piece> = way_chunks.into_iter().flatten().collect();
        let mut ids: Vec<i64> = pieces.iter().flat_map(|p| p.refs.iter().copied()).collect();
        crate::sort_dedup(&mut ids);
        let (coords, ents) = load_coords(pbfs, &ids, |id, lat, lon, tags, ents| {
            if ids.binary_search(&id).is_err() {
                return;
            }
            let (mut ent, mut door, mut acc, mut wc, mut street, mut num) = ("", "", "", "", "", "");
            for (k, v) in tags {
                match k {
                    "entrance" => ent = v,
                    "door" => door = v,
                    "access" => acc = v,
                    "wheelchair" => wc = v,
                    "addr:street" | "addr:place" if street.is_empty() => street = v,
                    "addr:housenumber" => num = v,
                    _ => {}
                }
            }
            if let Some(kind) = door_kind(ent, door, acc) {
                let w = match wc {
                    "yes" | "designated" => DOOR_WC_YES,
                    "no" => DOOR_WC_NO,
                    "limited" => DOOR_WC_LIMITED,
                    _ => DOOR_WC_UNKNOWN,
                };
                let addr = [street, num].into_iter().filter(|s| !s.is_empty()).collect::<Vec<_>>().join(" ");
                ents.push((id, LatLon { lat, lon }, kind, w, addr));
            }
        })?;
        Ok(assemble(pieces, |id| ids.binary_search(&id).map_or(LatLon::NONE, |i| coords[i]), ents, bbox))
    }
}

mod stitch {
    use super::Builder;
    use crate::{
        read::{Ways, NO_IDX},
        tags::{R_CARR_RAIL, R_CARR_ROAD, R_CARR_TRAM},
    };
    use kante_core::{
        geo::{grid::box_cells, planar, project_on_segment, CellGrid, LatLon},
        walk::*,
        Dsu,
    };
    use rayon::prelude::*;
    use rustc_hash::{FxHashMap, FxHashSet};
    pub const STITCH_MAX_M: f32 = 25.0;
    pub const ANCHOR_M: f64 = 2000.0;
    pub const PRUNE_BELOW_M: f64 = 150.0;
    const CELL: f64 = 32.0;
    fn cells_of(a: LatLon, b: LatLon, pad: f32) -> impl Iterator<Item = (i32, i32)> {
        let ((ax, ay), (bx, by)) = (a.xy(), b.xy());
        box_cells(
            CELL,
            (ax.min(bx) - pad) as f64,
            (ay.min(by) - pad) as f64,
            (ax.max(bx) + pad) as f64,
            (ay.max(by) + pad) as f64,
        )
    }
    fn components_with(b: &Builder) -> (Vec<u32>, Vec<f64>, Vec<bool>, Vec<f64>) {
        let (n, mut dsu) = (b.gpos.len(), Dsu::new(b.gpos.len()));
        for (i, e) in b.edges.iter().enumerate() {
            if !b.dead[i] {
                dsu.union(e.a, e.b);
            }
        }
        let (mut id, mut comp, mut k) = (vec![NO_IDX; n], vec![0u32; n], 0u32);
        for i in 0..n as u32 {
            let r = dsu.find(i) as usize;
            if id[r] == NO_IDX {
                (id[r], k) = (k, k + 1);
            }
            comp[i as usize] = id[r];
        }
        let (mut len, mut ways, mut plat) = (vec![0f64; k as usize], vec![0f64; k as usize], vec![false; k as usize]);
        for (i, e) in b.edges.iter().enumerate() {
            if b.dead[i] {
                continue;
            }
            let (c, m) = (comp[e.a as usize] as usize, e.len_dm as f64 * 0.1);
            len[c] += m;
            if !(e.kind == EdgeKind::Platform && e.flags & EF_AREA != 0) {
                ways[c] += m;
            }
            if e.kind == EdgeKind::Platform {
                plat[c] = true;
            }
        }
        (comp, len, plat, ways)
    }
    #[inline]
    fn ground(l: Level2) -> Level2 {
        if l == LEVEL_NONE {
            0
        } else {
            l
        }
    }
    #[derive(Clone, Copy)]
    struct Cand {
        comp: u32,
        node: u32,
        edge: u32,
        seg: u32,
        t: f32,
        d: f32,
        cost: f32,
    }
    pub(super) fn seg_cross(p: LatLon, q: LatLon, u: LatLon, v: LatLon) -> bool {
        let k = (p.lat as f64 * 1e-7).to_radians().cos();
        let xy = |a: LatLon| ((a.lon - p.lon) as f64 * k, (a.lat - p.lat) as f64);
        planar::crosses((0.0, 0.0), xy(q), xy(u), xy(v))
    }
    pub(super) fn stitch_round(b: &mut Builder, ways: &Ways, keep: &[bool]) -> u64 {
        let ((comp, _, cplat, clen), mut frag_level) = (components_with(b), FxHashMap::<u32, Level2>::default());
        for (i, e) in b.edges.iter().enumerate() {
            if !b.dead[i] && cplat[comp[e.a as usize] as usize] && clen[comp[e.a as usize] as usize] < ANCHOR_M {
                frag_level.entry(e.a).or_insert(ground(e.level_a));
                frag_level.entry(e.b).or_insert(ground(e.level_b));
            }
        }
        if frag_level.is_empty() {
            return 0;
        }
        let mut grid = CellGrid::new(CELL);
        for &n in frag_level.keys() {
            grid.insert(b.gpos[n as usize].xy().0 as f64, b.gpos[n as usize].xy().1 as f64, n);
        }
        grid.sort_cells();
        let (edges, gpos, geom, dead) = (&b.edges, &b.gpos, &b.geom, &b.dead);
        let mut cands: Vec<Cand> = (0..edges.len() as u32)
            .into_par_iter()
            .flat_map_iter(|ei| {
                let (e, mut out) = (&edges[ei as usize], Vec::<Cand>::new());
                if dead[ei as usize]
                    || clen[comp[e.a as usize] as usize] < ANCHOR_M
                    || e.level_a != e.level_b
                    || matches!(e.kind, EdgeKind::Lift | EdgeKind::Steps | EdgeKind::Escalator)
                {
                    return out;
                }
                let (lv, pen) = (
                    ground(e.level_a),
                    match e.kind {
                        EdgeKind::Road => 3.0,
                        EdgeKind::RoadBusy => 6.0,
                        _ => 0.0,
                    },
                );
                let g = &geom[e.geom_off as usize..e.geom_off as usize + e.geom_len as usize];
                for (si, w) in g.windows(2).enumerate() {
                    for c in cells_of(w[0], w[1], STITCH_MAX_M + 2.0) {
                        for &n in grid.cell(c) {
                            if frag_level[&n] != lv {
                                continue;
                            }
                            let (t, d) = project_on_segment(&gpos[n as usize], &w[0], &w[1]);
                            if d <= STITCH_MAX_M {
                                let cand = Cand {
                                    comp: comp[n as usize],
                                    node: n,
                                    edge: ei,
                                    seg: si as u32,
                                    t,
                                    d,
                                    cost: d + pen,
                                };
                                match out.iter_mut().find(|x| x.node == n) {
                                    Some(x) if x.d <= d => {}
                                    Some(x) => *x = cand,
                                    None => out.push(cand),
                                }
                            }
                        }
                    }
                }
                out
            })
            .collect();
        if cands.is_empty() {
            return 0;
        }
        cands.sort_by(|x, y| {
            x.comp
                .cmp(&y.comp)
                .then(x.cost.partial_cmp(&y.cost).unwrap())
                .then(x.node.cmp(&y.node))
                .then(x.edge.cmp(&y.edge))
        });
        let marked: FxHashSet<(i32, i32)> = grid
            .cells()
            .flat_map(|((x, y), _)| (-1..=1).flat_map(move |dx| (-1..=1).map(move |dy| (x + dx, y + dy))))
            .collect();
        let mut cgrid = CellGrid::new(CELL);
        for (_, w) in ways
            .recs
            .iter()
            .enumerate()
            .filter(|&(i, w)| keep[i] && w.class.roles & (R_CARR_ROAD | R_CARR_TRAM | R_CARR_RAIL) != 0)
        {
            let roles = w.class.roles & (R_CARR_ROAD | R_CARR_TRAM | R_CARR_RAIL);
            let kind = if roles & R_CARR_RAIL != 0 {
                2u8
            } else if roles & R_CARR_TRAM != 0 {
                1
            } else {
                0
            };
            for s in ways.refs_of(w).windows(2) {
                let (p, q) = (b.nodes.coords[s[0] as usize], b.nodes.coords[s[1] as usize]);
                if !p.is_none() && !q.is_none() {
                    for c in cells_of(p, q, 0.0).filter(|c| marked.contains(c)) {
                        cgrid.push(c, (p, q, kind));
                    }
                }
            }
        }
        let crossing = |p: LatLon, q: LatLon| {
            cells_of(p, q, 0.0)
                .flat_map(|c| cgrid.cell(c))
                .filter(|&&(u, w, _)| seg_cross(p, q, u, w))
                .fold((false, false, false), |r, &(_, _, kind)| (r.0 || kind == 0, r.1 || kind == 1, r.2 || kind > 1))
        };
        let landing = |b: &Builder, c: &Cand| {
            let e = &b.edges[c.edge as usize];
            let g = &b.geom[e.geom_off as usize..e.geom_off as usize + e.geom_len as usize];
            g[c.seg as usize].lerp(&g[c.seg as usize + 1], c.t)
        };
        let (mut chosen, mut joined, mut i) = (Vec::new(), 0u64, 0);
        while i < cands.len() {
            let j = i + cands[i..].partition_point(|c| c.comp == cands[i].comp);
            let mut top: Vec<_> = cands[i..j.min(i + 40)]
                .iter()
                .filter_map(|&c| {
                    let land = landing(b, &c);
                    let (road, tram, rail) = crossing(b.gpos[c.node as usize], land);
                    (!rail).then_some((
                        Cand { cost: c.cost + if road { 20.0 } else { 0.0 } + if tram { 12.0 } else { 0.0 }, ..c },
                        land,
                    ))
                })
                .collect();
            top.sort_by(|x, y| x.0.cost.partial_cmp(&y.0.cost).unwrap());
            let mut picked: Vec<(Cand, LatLon)> = Vec::new();
            for (c, land) in top {
                if picked.len() >= 3 || picked.first().is_some_and(|f| c.cost > f.0.cost + 10.0) {
                    break;
                }
                if picked.iter().all(|(pc, pl)| {
                    b.gpos[pc.node as usize].dist_m(&b.gpos[c.node as usize]) >= 15.0 && pl.dist_m(&land) >= 8.0
                }) {
                    picked.push((c, land));
                }
            }
            joined += u64::from(!picked.is_empty());
            chosen.extend(picked.into_iter().map(|x| x.0));
            i = j;
        }
        chosen.sort_by(|x, y| x.edge.cmp(&y.edge).then(y.seg.cmp(&x.seg)).then(y.t.partial_cmp(&x.t).unwrap()));
        let chosen: Vec<(Cand, LatLon)> = chosen.into_iter().map(|c| (c, landing(b, &c))).collect();
        for (c, land) in chosen {
            let e = b.edges[c.edge as usize];
            let to = if land.dist_m(&b.gpos[e.a as usize]) < 1.5 {
                e.a
            } else if land.dist_m(&b.gpos[e.b as usize]) < 1.5 {
                e.b
            } else {
                b.split_edge(c.edge, c.seg, land)
            };
            if c.node != to {
                b.push_straight(
                    c.node,
                    to,
                    EdgeKind::Footway,
                    e.level_a,
                    e.level_a,
                    e.flags & (EF_INDOOR | EF_TUNNEL | EF_COVERED),
                    0,
                    0,
                    0,
                );
                b.stats.stitch_edges += 1;
            }
        }
        joined
    }
    pub(super) fn prune(b: &mut Builder) {
        let ((comp, clen, _, _), mut gone) = (components_with(b), FxHashSet::default());
        for i in 0..b.edges.len() {
            if !b.dead[i] && clen[comp[b.edges[i].a as usize] as usize] < PRUNE_BELOW_M {
                (b.dead[i], b.stats.pruned_edges) = (true, b.stats.pruned_edges + 1);
                gone.insert(comp[b.edges[i].a as usize]);
            }
        }
        b.stats.pruned_components = gone.len() as u64;
    }
}
use area::P;
#[derive(Clone, Debug, Default)]
pub struct BuildStats {
    pub relations_read: u64,
    pub ways_read: u64,
    pub nodes_read: u64,
    pub walk_ways: u64,
    pub ways_missing_nodes: u64,
    pub area_polygons: u64,
    pub area_edges: u64,
    pub lift_nodes: u64,
    pub lift_ways: u64,
    pub lift_edges: u64,
    pub lifts_unconnected: u64,
    pub lifts_private: u64,
    pub lifts_split_per_way: u64,
    pub multi_level_ways: u64,
    pub oriented_by_incline: u64,
    pub oriented_by_neighbours: u64,
    pub unoriented: u64,
    pub blocked_nodes: u64,
    pub closed_loops_split: u64,
    pub stitched_components: u64,
    pub stitch_edges: u64,
    pub pruned_edges: u64,
    pub pruned_components: u64,
    pub secs_relations: f32,
    pub secs_ways: f32,
    pub secs_nodes: f32,
    pub secs_build: f32,
    pub lifts_stacked: u64,
    pub inside_joins: u64,
}
pub struct Built {
    pub graph: WalkGraph,
    pub extract: OsmExtract,
    pub stats: BuildStats,
}
#[derive(Clone, Copy, Debug)]
pub struct BuildEdge {
    pub a: u32,
    pub b: u32,
    pub geom_off: u32,
    pub geom_len: u16,
    pub kind: EdgeKind,
    pub level_a: Level2,
    pub level_b: Level2,
    pub steps: u8,
    pub flags: u16,
    pub len_dm: u32,
    pub name: u32,
}
pub struct Csr {
    pub off: Vec<u32>,
    pub adj: Vec<u32>,
}
impl Csr {
    pub fn new(n_nodes: usize, edges: &[WalkEdge]) -> Csr {
        let (off, adj) = build_csr(n_nodes, edges.iter().map(|e| (e.a, e.b)));
        Csr { off, adj }
    }
    pub(crate) fn from_build(n_nodes: usize, edges: &[BuildEdge]) -> Csr {
        let (off, adj) = build_csr(n_nodes, edges.iter().map(|e| (e.a, e.b)));
        Csr { off, adj }
    }
    #[inline]
    pub fn incident(&self, n: u32) -> &[u32] {
        &self.adj[self.off[n as usize] as usize..self.off[n as usize + 1] as usize]
    }
}
pub struct Obstacles {
    rings: Vec<Vec<LatLon>>,
    grid: CellGrid<u32>,
}
fn deg_box(bb: &BBox) -> (f64, f64, f64, f64) {
    (bb.min.lon as f64, bb.min.lat as f64, bb.max.lon as f64, bb.max.lat as f64)
}
impl Obstacles {
    pub fn new(b: &buildings::BuildingsRaw) -> Self {
        let (rings, mut grid): (Vec<Vec<LatLon>>, _) =
            ((0..b.len() as u32).map(|i| b.ring_of(i).to_vec()).collect(), CellGrid::new(5000.0));
        for (i, r) in rings.iter().enumerate() {
            let (x0, y0, x1, y1) = deg_box(&crate::bbox_of(r));
            if grid.box_cell_count(x0, y0, x1, y1) <= 400 {
                grid.insert_box(x0, y0, x1, y1, i as u32);
            }
        }
        Obstacles { rings, grid }
    }
    fn within(&self, bb: &BBox, frame: &LocalFrame, area: &[Vec<P>]) -> Vec<Vec<P>> {
        let (mut ids, (x0, y0, x1, y1)) = (Vec::new(), deg_box(bb));
        self.grid.for_box(x0, y0, x1, y1, |i| ids.push(i));
        crate::sort_dedup(&mut ids);
        let outer = &area[0];
        ids.into_iter()
            .filter_map(|i| {
                let r: Vec<P> = self.rings[i as usize].iter().map(|p| frame.xy(*p)).collect();
                let hall = outer.iter().filter(|p| planar::in_ring(**p, &r) || area::near(**p, &r, 1.0)).count() * 10
                    >= outer.len() * 8;
                (!hall).then_some(r)
            })
            .collect()
    }
}
fn open_square(c: &WayClass) -> bool {
    c.kind != EdgeKind::Platform
        && c.flags & (EF_INDOOR | EF_TUNNEL | EF_BRIDGE | EF_COVERED) == 0
        && matches!(c.level.first, LEVEL_NONE | 0)
}
struct AreaDef {
    id: i64,
    class: WayClass,
    name: String,
    rings: Vec<Vec<u32>>,
    way: u32,
    rel: u32,
}
fn area_pairs(a: &AreaDef, coords: &[LatLon], cnt: &[u8], obstacles: Option<&Obstacles>) -> Vec<(u32, u32)> {
    let rings_idx: Vec<Vec<u32>> = a
        .rings
        .iter()
        .map(|r| r.iter().copied().filter(|&i| !coords[i as usize].is_none()).collect::<Vec<_>>())
        .filter(|r| r.len() >= 3)
        .collect();
    let total: usize = rings_idx.iter().map(Vec::len).sum();
    if rings_idx.is_empty() || total > 6000 {
        return Vec::new();
    }
    let frame = LocalFrame::new(coords[rings_idx[0][0] as usize]);
    let rings: Vec<Vec<P>> =
        rings_idx.iter().map(|r| r.iter().map(|&i| frame.xy(coords[i as usize])).collect()).collect();
    if rings.iter().map(|r| planar::signed_area(r).abs()).fold(0.0, f64::max) < 1.0 {
        return Vec::new();
    }
    let (walk, platform) = (a.class.roles & R_WALK != 0, a.class.kind == EdgeKind::Platform);
    let (need, mut seen, mut cands) = (if walk { 2 } else { 1 }, FxHashSet::default(), Vec::new());
    for (ri, r) in rings_idx.iter().enumerate() {
        for (vi, &i) in r.iter().enumerate() {
            if cnt[i as usize] >= need && seen.insert(i) {
                cands.push((ri as u32, vi as u32));
            }
        }
    }
    if cands.is_empty() && !platform {
        return Vec::new();
    }
    if cands.len() > 120 {
        let step = cands.len().div_ceil(120);
        cands = cands.into_iter().step_by(step).collect();
    }
    for (r, v, _) in area::corner_vertices(&rings, 30.0).into_iter().take(12) {
        if seen.insert(rings_idx[r as usize][v as usize]) {
            cands.push((r, v));
        }
    }
    if platform {
        if total <= 10 {
            for (ri, r) in rings_idx.iter().enumerate() {
                for (vi, &i) in r.iter().enumerate() {
                    if seen.insert(i) {
                        cands.push((ri as u32, vi as u32));
                    }
                }
            }
        } else {
            let ring = &rings[0];
            let far = |from: P| {
                ring.iter()
                    .enumerate()
                    .map(|(i, a)| (i, (a.0 - from.0).powi(2) + (a.1 - from.1).powi(2)))
                    .fold((0, -1.0f64), |best, x| if x.1 > best.1 { x } else { best })
                    .0
            }; // the first of equally far, as before
            let e1 = far(planar::centroid(ring));
            for v in [e1, far(ring[e1])] {
                if seen.insert(rings_idx[0][v]) {
                    cands.push((0, v as u32));
                }
            }
        }
    }
    if cands.len() < 2 {
        return Vec::new();
    }
    let blocked = match obstacles {
        Some(o) if open_square(&a.class) => {
            o.within(&crate::bbox_of(rings_idx.iter().flatten().map(|&i| &coords[i as usize])), &frame, &rings)
        }
        _ => Vec::new(),
    };
    area::visibility_edges_around(&rings, &blocked, &cands, walk, 1.04)
        .into_iter()
        .map(|(i, j)| {
            let (ca, cb) = (cands[i as usize], cands[j as usize]);
            (rings_idx[ca.0 as usize][ca.1 as usize], rings_idx[cb.0 as usize][cb.1 as usize])
        })
        .filter(|(x, y)| x != y)
        .collect()
}

/// Joins paths ending inside a platform or square to its outline and adds 20 m rungs across platforms.
fn join_inside(
    b: &mut Builder,
    areas: &[AreaDef],
    outline: &[Vec<u32>],
    area_edges: &[Range<u32>],
    coords: &[LatLon],
    obstacles: Option<&Obstacles>,
) -> u64 {
    const OFF_GROUND: u16 = EF_TUNNEL | EF_BRIDGE;
    const RUNG_M: f64 = 20.0;
    let (ground, cell) =
        (|l: Level2| if l == LEVEL_NONE { 0 } else { l }, |p: LatLon| ((p.lat as i64) / 3000, (p.lon as i64) / 4000));
    let (mut eligible, mut area_cells) = (Vec::new(), FxHashSet::default());
    for (ai, a) in areas.iter().enumerate() {
        if outline[ai].is_empty()
            || a.class.kind == EdgeKind::Lift
            || a.rings.iter().map(Vec::len).sum::<usize>() > 6000
        {
            continue;
        }
        let pts: Vec<Vec<LatLon>> = a
            .rings
            .iter()
            .map(|r| r.iter().map(|&i| coords[i as usize]).filter(|p| !p.is_none()).collect())
            .filter(|r: &Vec<_>| r.len() >= 3)
            .collect();
        if pts.is_empty() {
            continue;
        }
        let bb = crate::bbox_of(pts.iter().flatten());
        if bb.max.dist_m(&bb.min) <= 1000.0 {
            let (c0, c1) = (cell(bb.min), cell(bb.max));
            for cy in c0.0..=c1.0 {
                for cx in c0.1..=c1.1 {
                    area_cells.insert((cy, cx));
                }
            }
            eligible.push((ai, pts, bb));
        }
    }
    if area_cells.is_empty() {
        return 0;
    }
    let mut at: FxHashMap<u32, Vec<(Level2, u16)>> = FxHashMap::default();
    for e in b.edges.iter().filter(|e| e.kind != EdgeKind::Lift && e.flags & EF_AREA == 0) {
        for (n, lv) in [(e.a, e.level_a), (e.b, e.level_b)] {
            if area_cells.contains(&cell(b.gpos[n as usize])) {
                at.entry(n).or_default().push((ground(lv), e.flags & OFF_GROUND));
            }
        }
    }
    drop(area_cells);
    let mut grid: FxHashMap<(i64, i64), Vec<u32>> = FxHashMap::default();
    for &n in at.keys() {
        grid.entry(cell(b.gpos[n as usize])).or_default().push(n);
    }
    for v in grid.values_mut() {
        v.sort_unstable();
    }
    type Cut = (u32, u32, f64, LatLon);
    #[derive(Clone, Copy)]
    enum End {
        Node(u32),
        Cut(usize),
    }
    type Plan = (u32, Vec<Cut>, Vec<(End, End)>);
    let (edges, geom, gpos) = (&b.edges, &b.geom, &b.gpos);
    let plans: Vec<Plan> = eligible
        .into_par_iter()
        .filter_map(|(ai, pts, bb)| {
            let (a, frame) = (&areas[ai], LocalFrame::new(pts[0][0]));
            let rings: Vec<Vec<P>> = pts.iter().map(|r| r.iter().map(|p| frame.xy(*p)).collect()).collect();
            let blocked = match obstacles {
                Some(o) if open_square(&a.class) => o.within(&bb, &frame, &rings),
                _ => Vec::new(),
            };
            let clear = |p: P, q: P| area::segment_inside(p, q, &rings) && !area::hits_obstacle(p, q, &blocked);
            let lines: Vec<(u32, Vec<P>)> = outline[ai]
                .iter()
                .map(|&e| {
                    let ed = &edges[e as usize];
                    (
                        e,
                        geom[ed.geom_off as usize..ed.geom_off as usize + ed.geom_len as usize]
                            .iter()
                            .map(|p| frame.xy(*p))
                            .collect(),
                    )
                })
                .collect();
            let foot = |p: P, line: &[P]| {
                line.windows(2).enumerate().fold((f64::INFINITY, 0u32, 0.0, p), |best, (si, w)| {
                    let (t, q, d) = planar::project(p, w[0], w[1]);
                    if d < best.0 {
                        (d, si as u32, t, q)
                    } else {
                        best
                    }
                })
            };
            let ((mut cuts, mut lines_out), (level, off)) =
                ((Vec::new(), Vec::new()), (ground(a.class.level.first), a.class.flags & OFF_GROUND));
            let own: FxHashSet<u32> = outline[ai]
                .iter()
                .copied()
                .chain(area_edges[ai].clone())
                .flat_map(|e| [edges[e as usize].a, edges[e as usize].b])
                .collect();
            let (c0, c1) = (cell(bb.min), cell(bb.max));
            for cy in c0.0..=c1.0 {
                for &n in (c0.1..=c1.1).flat_map(|cx| grid.get(&(cy, cx)).map(Vec::as_slice).unwrap_or(&[])) {
                    if own.contains(&n) || !at[&n].iter().any(|&(l, f)| l == level && f == off) {
                        continue;
                    }
                    let p = frame.xy(gpos[n as usize]);
                    if !planar::in_rings(p, &rings) && !area::near_any(p, &rings, 0.05) {
                        continue;
                    }
                    let mut feet: Vec<_> = lines
                        .iter()
                        .map(|(e, l)| (*e, foot(p, l)))
                        .filter(|(_, f)| f.0 <= 60.0)
                        .map(|(e, f)| (f.0, e, f.1, f.2, f.3))
                        .collect();
                    feet.sort_by(|x, y| x.0.total_cmp(&y.0));
                    for (_, e, si, t, q) in feet.into_iter().filter(|&(_, _, _, _, q)| clear(p, q)).take(6) {
                        cuts.push((e, si, t, frame.ll(q)));
                        lines_out.push((End::Node(n), End::Cut(cuts.len() - 1)));
                    }
                }
            }
            if a.class.kind == EdgeKind::Platform {
                for (li, (e, line)) in lines.iter().enumerate() {
                    let (mut walked, mut next) = (0.0, RUNG_M / 2.0);
                    for (si, w) in line.windows(2).enumerate() {
                        let l = planar::dist(w[0], w[1]);
                        while next < walked + l && l > 1e-6 {
                            let t = (next - walked) / l;
                            let p = (w[0].0 + (w[1].0 - w[0].0) * t, w[0].1 + (w[1].1 - w[0].1) * t);
                            next += RUNG_M;
                            let mut here = None;
                            for (lj, (f, other)) in lines.iter().enumerate() {
                                if lj == li {
                                    continue;
                                }
                                let (d, sj, tj, q) = foot(p, other);
                                if d > 1.0 && d <= 40.0 && clear(p, q) {
                                    let k = *here.get_or_insert_with(|| {
                                        cuts.push((*e, si as u32, t, frame.ll(p)));
                                        cuts.len() - 1
                                    });
                                    cuts.push((*f, sj, tj, frame.ll(q)));
                                    lines_out.push((End::Cut(k), End::Cut(cuts.len() - 1)));
                                }
                            }
                        }
                        walked += l;
                    }
                }
            }
            (!lines_out.is_empty()).then_some((ai as u32, cuts, lines_out))
        })
        .collect();
    let mut all: Vec<(Cut, usize, usize)> = plans
        .iter()
        .enumerate()
        .flat_map(|(pi, (_, cuts, _))| cuts.iter().enumerate().map(move |(k, &c)| (c, pi, k)))
        .collect();
    all.sort_by(|x, y| x.0 .0.cmp(&y.0 .0).then(y.0 .1.cmp(&x.0 .1)).then(y.0 .2.total_cmp(&x.0 .2)));
    let mut node_of: Vec<Vec<u32>> = plans.iter().map(|p| vec![u32::MAX; p.1.len()]).collect();
    let mut last: Option<(u32, u32, f64, u32)> = None;
    for ((e, seg, t, pos), pi, k) in all {
        if let Some((le, ls, lt, ln)) = last {
            if le == e && ls == seg && (lt - t).abs() < 1e-4 {
                node_of[pi][k] = ln;
                continue;
            }
        }
        let ed = b.edges[e as usize];
        let n = if seg == 0 && t < 1e-6 {
            ed.a
        } else if seg == ed.geom_len as u32 - 2 && t > 1.0 - 1e-6 {
            ed.b
        } else if t < 1e-6 {
            b.split_edge(e, seg - 1, pos)
        } else {
            b.split_edge(e, seg, pos)
        };
        (node_of[pi][k], last) = (n, Some((e, seg, t, n)));
    }
    let mut made = 0;
    for (pi, (ai, _, lines)) in plans.iter().enumerate() {
        let (a, name) = (&areas[*ai as usize], b.name(&areas[*ai as usize].name));
        let flags = (a.class.flags
            & (EF_INDOOR | EF_TUNNEL | EF_BRIDGE | EF_COVERED | EF_WHEELCHAIR_NO | EF_WHEELCHAIR_YES | EF_ROUGH))
            | EF_AREA;
        for &(x, y) in lines {
            let res = |e: End| match e {
                End::Node(n) => n,
                End::Cut(k) => node_of[pi][k],
            };
            let (na, nb) = (res(x), res(y));
            if na != nb && na != u32::MAX && nb != u32::MAX {
                b.push_straight(
                    na,
                    nb,
                    a.class.kind,
                    a.class.level.first,
                    a.class.level.first,
                    flags,
                    name,
                    a.id,
                    a.class.layer,
                );
                made += 1;
            }
        }
    }
    made
}
pub(crate) struct Builder<'a> {
    pub(crate) ways: &'a Ways,
    pub(crate) nodes: &'a Nodes,
    node_of: Vec<u32>,
    pub(crate) gpos: Vec<LatLon>,
    pub(crate) gflags: Vec<u8>,
    pub(crate) gextra: Vec<u8>,
    pub(crate) edges: Vec<BuildEdge>,
    pub(crate) edge_way: Vec<i64>,
    pub(crate) e_rec: Vec<u32>,
    pub(crate) e_t: Vec<(f32, f32)>,
    pub(crate) dead: Vec<bool>,
    pub(crate) split_children: Vec<(u32, u32)>,
    pub(crate) e_layer: Vec<i8>,
    pub(crate) geom: Vec<LatLon>,
    names: Vec<String>,
    name_ix: FxHashMap<String, u32>,
    pub(crate) stats: BuildStats,
}
impl<'a> Builder<'a> {
    fn new(ways: &'a Ways, nodes: &'a Nodes, stats: BuildStats) -> Self {
        Self {
            ways,
            nodes,
            node_of: vec![NO_IDX; nodes.coords.len()],
            gpos: Vec::new(),
            gflags: Vec::new(),
            gextra: Vec::new(),
            edges: Vec::new(),
            edge_way: Vec::new(),
            e_rec: Vec::new(),
            e_t: Vec::new(),
            dead: Vec::new(),
            split_children: Vec::new(),
            e_layer: Vec::new(),
            geom: Vec::new(),
            names: vec![String::new()],
            name_ix: FxHashMap::default(),
            stats,
        }
    }
    fn push_node(&mut self, p: LatLon, flags: u8, extra: u8) -> u32 {
        let n = self.gpos.len() as u32;
        self.gpos.push(p);
        self.gflags.push(flags);
        self.gextra.push(extra);
        n
    }
    fn node(&mut self, idx: u32) -> u32 {
        if self.node_of[idx as usize] != NO_IDX {
            return self.node_of[idx as usize];
        }
        let (f, x) = self
            .nodes
            .tags
            .binary_search_by_key(&idx, |t| t.idx)
            .map_or((0, 0), |i| (self.nodes.tags[i].class.nf, self.nodes.tags[i].class.extra));
        let n = self.push_node(self.nodes.coords[idx as usize], f, x);
        self.node_of[idx as usize] = n;
        n
    }
    fn copy_node(&mut self, n: u32) -> u32 {
        self.push_node(self.gpos[n as usize], self.gflags[n as usize], self.gextra[n as usize])
    }
    pub(crate) fn push_meta(&mut self, way: i64, rec: u32, t: (f32, f32), layer: i8) {
        self.edge_way.push(way);
        self.e_rec.push(rec);
        self.e_t.push(t);
        self.e_layer.push(layer);
        self.dead.push(false);
    }
    #[allow(clippy::too_many_arguments)]
    pub(crate) fn push_straight(
        &mut self,
        a: u32,
        b: u32,
        kind: EdgeKind,
        level_a: Level2,
        level_b: Level2,
        flags: u16,
        name: u32,
        way: i64,
        layer: i8,
    ) {
        let (pa, pb, geom_off) = (self.gpos[a as usize], self.gpos[b as usize], self.geom.len() as u32);
        self.geom.extend([pa, pb]);
        self.edges.push(BuildEdge {
            a,
            b,
            geom_off,
            geom_len: 2,
            kind,
            level_a,
            level_b,
            steps: 0,
            flags,
            len_dm: (pa.dist_m(&pb) * 10.0).round() as u32,
            name,
        });
        self.push_meta(way, NO_IDX, (0.0, 1.0), layer);
    }
    pub(crate) fn split_edge(&mut self, e: u32, seg: u32, at: LatLon) -> u32 {
        let ed = self.edges[e as usize];
        let (off, n, m) = (ed.geom_off as usize, ed.geom_len as usize, self.push_node(at, 0, 0));
        let tail_off = self.geom.len() as u32;
        self.geom.push(at);
        for i in seg as usize + 1..n {
            self.geom.push(self.geom[off + i]);
        }
        let (tail_len, head_len) = ((n - seg as usize) as u16, seg as u16 + 2);
        self.geom[off + seg as usize + 1] = at;
        let head_m = kante_core::geo::polyline::length_m(&self.geom[off..off + head_len as usize]);
        let tail_m =
            kante_core::geo::polyline::length_m(&self.geom[tail_off as usize..tail_off as usize + tail_len as usize]);
        let share = if head_m + tail_m > 0.0 { head_m / (head_m + tail_m) } else { 0.5 };
        let (t0, t1) = self.e_t[e as usize];
        let tm = t0 + (t1 - t0) * share;
        let mut tail =
            BuildEdge { a: m, geom_off: tail_off, geom_len: tail_len, len_dm: (tail_m * 10.0).round() as u32, ..ed };
        if ed.steps > 0 {
            let hs = ((ed.steps as f32 * share).round() as u8).clamp(1, ed.steps.saturating_sub(1).max(1));
            (tail.steps, self.edges[e as usize].steps) = ((ed.steps - hs).max(1), hs);
        }
        let head = &mut self.edges[e as usize];
        (head.b, head.geom_len, head.len_dm) = (m, head_len, (head_m * 10.0).round() as u32);
        self.e_t[e as usize] = (t0, tm);
        let child = self.edges.len() as u32;
        self.edges.push(tail);
        self.push_meta(self.edge_way[e as usize], self.e_rec[e as usize], (tm, t1), self.e_layer[e as usize]);
        self.split_children.push((e, child));
        m
    }
    fn name(&mut self, s: &str) -> u32 {
        if s.is_empty() {
            0
        } else {
            *self.name_ix.entry(s.to_string()).or_insert_with(|| crate::push_idx(&mut self.names, s.to_string()))
        }
    }
    fn emit(&mut self, wi: usize, pts: &[(u32, LatLon)], cum: &[f32], total: f32) {
        let n = pts.len();
        if n < 2 {
            return;
        }
        if pts[0].0 == pts[n - 1].0 {
            if n >= 4 {
                self.stats.closed_loops_split += 1;
                let m = n / 2;
                self.emit(wi, &pts[..=m], &cum[..=m], total);
                self.emit(wi, &pts[m..], &cum[m..], total);
            } else if n == 3 {
                self.emit(wi, &pts[..2], &cum[..2], total);
            }
            return;
        }
        let (w, len_m) = (&self.ways.recs[wi], cum[n - 1] - cum[0]);
        let (c, a, b, geom_off) = (w.class, self.node(pts[0].0), self.node(pts[n - 1].0), self.geom.len() as u32);
        self.geom.extend(pts.iter().map(|p| p.1));
        let lv = if !c.level.is_multi() || w.closed || c.roles & R_AREA != 0 { c.level.first } else { LEVEL_NONE };
        let (mut flags, mut steps, (t0, t1)) =
            (c.flags, 0u8, if total > 0.0 { (cum[0] / total, cum[n - 1] / total) } else { (0.0, 1.0) });
        if matches!(c.kind, EdgeKind::Steps | EdgeKind::Escalator) {
            flags |= match c.incline.cmp(&0) {
                std::cmp::Ordering::Greater => EF_UP_AB,
                std::cmp::Ordering::Less => EF_UP_BA,
                _ => 0,
            };
            if c.kind == EdgeKind::Steps {
                steps = (if c.step_count > 0 { c.step_count as f32 * (t1 - t0) } else { len_m / 0.3 })
                    .round()
                    .clamp(1.0, 255.0) as u8;
            }
        }
        let name = self.name(&self.ways.names[w.name as usize]);
        self.edges.push(BuildEdge {
            a,
            b,
            geom_off,
            geom_len: n as u16,
            kind: c.kind,
            level_a: lv,
            level_b: lv,
            steps,
            flags,
            len_dm: (len_m * 10.0).round() as u32,
            name,
        });
        self.push_meta(w.id, wi as u32, (t0, t1), c.layer);
    }
    fn cut_way(
        &mut self,
        wi: usize,
        junction: &[bool],
        pts: &mut Vec<(u32, LatLon)>,
        cum: &mut Vec<f32>,
    ) -> Range<u32> {
        let (start, refs) = (self.edges.len() as u32, self.ways.refs_of(&self.ways.recs[wi]));
        let (mut total, mut prev, mut missing) = (0f32, None::<LatLon>, false);
        for &r in refs {
            let c = self.nodes.coords[r as usize];
            if c.is_none() {
                (prev, missing) = (None, true);
            } else {
                if let Some(p) = prev {
                    total += p.dist_m(&c);
                }
                prev = Some(c);
            }
        }
        if missing {
            self.stats.ways_missing_nodes += 1;
        }
        let (mut done, mut i) = (0f32, 0);
        while i < refs.len() {
            pts.clear();
            cum.clear();
            while i < refs.len() {
                let c = self.nodes.coords[refs[i] as usize];
                i += 1;
                if c.is_none() {
                    break;
                }
                if let Some(last) = pts.last() {
                    done += last.1.dist_m(&c);
                }
                pts.push((refs[i - 1], c));
                cum.push(done);
            }
            if pts.len() < 2 {
                continue;
            }
            let mut s = 0;
            for k in 1..pts.len() {
                if k == pts.len() - 1 || junction[pts[k].0 as usize] {
                    self.emit(wi, &pts[s..=k], &cum[s..=k], total);
                    s = k;
                }
            }
        }
        start..self.edges.len() as u32
    }
    fn end_level(&self, e: u32, node: u32) -> Level2 {
        let ed = &self.edges[e as usize];
        if ed.a == node {
            ed.level_a
        } else {
            ed.level_b
        }
    }
    fn evidence(&self, adj: &Csr, node: u32, skip: &Range<u32>, pending: &[bool]) -> (Vec<Level2>, bool) {
        let (mut lv, mut untagged) = (Vec::new(), false);
        for &e in adj.incident(node) {
            if !skip.contains(&e) && !pending[e as usize] {
                let l = self.end_level(e, node);
                if l == LEVEL_NONE {
                    untagged = true;
                } else {
                    lv.push(l);
                }
            }
        }
        (lv, untagged)
    }
    fn assign_levels(&mut self, adj: &Csr, range: &Range<u32>, la: Level2, lb: Level2, pending: &mut [bool]) {
        let (lo, hi) = (la.min(lb), la.max(lb));
        for e in range.clone() {
            let ((t0, t1), ed) = (self.e_t[e as usize], &mut self.edges[e as usize]);
            (ed.level_a, ed.level_b) = (
                (la as f32 + (lb as f32 - la as f32) * t0).round() as Level2,
                (la as f32 + (lb as f32 - la as f32) * t1).round() as Level2,
            );
            pending[e as usize] = false;
        }
        for e in range.start..range.end.saturating_sub(1) {
            let node = self.edges[e as usize].b;
            if self.edges[e as usize + 1].a != node {
                continue;
            }
            let inside: Vec<Level2> =
                self.evidence(adj, node, range, pending).0.into_iter().filter(|&l| l >= lo && l <= hi).collect();
            if let Some(&f) = inside.first().filter(|&&f| inside.iter().all(|&l| l == f)) {
                (self.edges[e as usize].level_b, self.edges[e as usize + 1].level_a) = (f, f);
            }
        }
        for e in range.clone() {
            let ed = &mut self.edges[e as usize];
            if matches!(ed.kind, EdgeKind::Steps | EdgeKind::Escalator) && ed.level_a != ed.level_b {
                ed.flags =
                    (ed.flags & !(EF_UP_AB | EF_UP_BA)) | if ed.level_b > ed.level_a { EF_UP_AB } else { EF_UP_BA };
            }
        }
    }
    fn orient_levels(&mut self, adj: &Csr, way_edges: &[Range<u32>]) {
        let (mut pending, mut todo) = (vec![false; self.edges.len()], Vec::new());
        for (wi, r) in way_edges.iter().enumerate() {
            let w = &self.ways.recs[wi];
            if !r.is_empty() && w.class.level.is_multi() && !w.closed && w.class.roles & R_AREA == 0 {
                for e in r.clone() {
                    pending[e as usize] = true;
                }
                todo.push(wi);
            }
        }
        self.stats.multi_level_ways = todo.len() as u64;
        for round in 0..4 {
            let mut left = Vec::new();
            for &wi in &todo {
                let (r, lv, inc) =
                    (way_edges[wi].clone(), self.ways.recs[wi].class.level, self.ways.recs[wi].class.incline);
                let up = if inc != 0 {
                    if round == 0 {
                        self.stats.oriented_by_incline += 1;
                    }
                    Some(inc > 0)
                } else {
                    let (na, nb) = (self.edges[r.start as usize].a, self.edges[r.end as usize - 1].b);
                    let ((sa, ua), (sb, ub)) =
                        (self.evidence(adj, na, &r, &pending), self.evidence(adj, nb, &r, &pending));
                    let up_s = (sa.contains(&lv.min) && !sa.contains(&lv.max)) as i32
                        + (sb.contains(&lv.max) && !sb.contains(&lv.min)) as i32;
                    let dn_s = (sa.contains(&lv.max) && !sa.contains(&lv.min)) as i32
                        + (sb.contains(&lv.min) && !sb.contains(&lv.max)) as i32;
                    let mean = |s: &[Level2], u: bool| {
                        if !s.is_empty() {
                            Some(s.iter().map(|&l| l as f32).sum::<f32>() / s.len() as f32)
                        } else if u {
                            Some(0.0)
                        } else {
                            None
                        }
                    };
                    let d = if up_s != dn_s {
                        Some(up_s > dn_s)
                    } else {
                        match (mean(&sa, ua), mean(&sb, ub)) {
                            (Some(x), Some(y)) if (x - y).abs() > 0.01 => Some(x < y),
                            (Some(x), None) if x <= lv.min as f32 => Some(true),
                            (Some(x), None) if x >= lv.max as f32 => Some(false),
                            (None, Some(y)) if y >= lv.max as f32 => Some(true),
                            (None, Some(y)) if y <= lv.min as f32 => Some(false),
                            _ => None,
                        }
                    };
                    if d.is_some() {
                        self.stats.oriented_by_neighbours += 1;
                    }
                    d
                };
                if let Some(u) = up {
                    self.assign_levels(
                        adj,
                        &r,
                        if u { lv.min } else { lv.max },
                        if u { lv.max } else { lv.min },
                        &mut pending,
                    );
                } else {
                    left.push(wi);
                }
            }
            let stalled = left.len() == todo.len();
            todo = left;
            if stalled || todo.is_empty() {
                break;
            }
        }
        self.stats.unoriented = todo.len() as u64;
        for wi in todo {
            let (r, lv) = (way_edges[wi].clone(), self.ways.recs[wi].class.level);
            let (la, lb) = if lv.first != lv.last { (lv.first, lv.last) } else { (lv.min, lv.max) };
            self.assign_levels(adj, &r, la, lb, &mut pending);
        }
    }
    fn rewire(&mut self, e: u32, from: u32, to: u32) {
        let ed = &mut self.edges[e as usize];
        if ed.a == from {
            ed.a = to;
        } else if ed.b == from {
            ed.b = to;
        }
    }
    fn lift_ports(&mut self, adj: &Csr, p: u32, node_lift: bool) -> Vec<(u32, Level2, i8)> {
        let (inc, mut groups) = (adj.incident(p).to_vec(), Vec::<((u8, i8), Vec<u32>)>::new());
        for &e in &inc {
            let lv = self.end_level(e, p);
            let key = if lv != LEVEL_NONE { (0u8, lv) } else { (1u8, self.e_layer[e as usize]) };
            match groups.iter_mut().find(|g| g.0 == key) {
                Some(g) => g.1.push(e),
                None => groups.push((key, vec![e])),
            }
        }
        groups.sort_by_key(|g| g.0);
        if node_lift && groups.len() == 1 && groups[0].0 .0 == 1 && (2..=6).contains(&inc.len()) {
            self.stats.lifts_split_per_way += 1;
            let key = groups[0].0;
            groups = inc.iter().map(|&e| (key, vec![e])).collect();
        }
        groups
            .iter()
            .enumerate()
            .map(|(gi, (key, es))| {
                let node = if gi == 0 { p } else { self.copy_node(p) };
                if node != p {
                    for &e in es {
                        self.rewire(e, p, node);
                    }
                }
                self.gflags[node as usize] |= NF_ELEVATOR;
                if key.0 == 0 {
                    (node, key.1, i8::MIN)
                } else {
                    (node, LEVEL_NONE, key.1)
                }
            })
            .collect()
    }
}
#[derive(Default)]
struct LiftDef {
    nodes: Vec<u32>,
    ring: Vec<P>,
    centre: P,
    levels: Vec<Level2>,
    flags: u16,
    private: bool,
    way_id: i64,
    node_lift: bool,
}
#[inline]
fn morton(p: LatLon) -> u64 {
    let spread = |v: u32| {
        [
            (16, 0x0000_FFFF_0000_FFFF),
            (8, 0x00FF_00FF_00FF_00FF),
            (4, 0x0F0F_0F0F_0F0F_0F0F),
            (2, 0x3333_3333_3333_3333),
            (1, 0x5555_5555_5555_5555),
        ]
        .into_iter()
        .fold(v as u64, |x, (s, m)| (x | (x << s)) & m)
    };
    spread((p.lon.wrapping_add(1_800_000_000) as u32) >> 7)
        | (spread((p.lat.wrapping_add(900_000_000) as u32) >> 7) << 1)
}
struct RawBuilt {
    gpos: Vec<LatLon>,
    gflags: Vec<u8>,
    edges: Vec<BuildEdge>,
    edge_way: Vec<i64>,
    geom: Vec<LatLon>,
    names: Vec<String>,
    dead: Vec<bool>,
    extract: OsmExtract,
    stats: BuildStats,
}
pub fn build(
    rels: &Relations,
    ways: &Ways,
    nodes: &Nodes,
    bbox: Option<&BBox>,
    obstacles: Option<&Obstacles>,
    stats: BuildStats,
) -> Built {
    finalize_raw(
        build_raw(rels, ways, nodes, bbox, obstacles, stats).expect("carriageway_geom exceeds u32 index limits"),
    )
    .expect("walk graph exceeds u32 index limits")
}
pub(crate) fn build_owned(
    rels: Relations,
    ways: Ways,
    nodes: Nodes,
    bbox: Option<&BBox>,
    obstacles: Option<&Obstacles>,
    stats: BuildStats,
) -> anyhow::Result<Built> {
    let raw = build_raw(&rels, &ways, &nodes, bbox, obstacles, stats)?;
    drop((rels, ways, nodes));
    finalize_raw(raw)
}
fn finalize_raw(raw: RawBuilt) -> anyhow::Result<Built> {
    let RawBuilt { gpos, gflags, edges, edge_way, geom, names, dead, mut extract, stats } = raw;
    let (graph, edge_map) = try_finalize(gpos, gflags, edges, edge_way, geom, names, &dead)?;
    for p in extract.platforms.iter_mut() {
        for e in p.edges.iter_mut() {
            *e = edge_map[*e as usize];
        }
        p.edges.retain(|&e| e != NO_IDX);
        crate::sort_dedup(&mut p.edges);
    }
    Ok(Built { graph, extract, stats })
}
fn build_raw(
    rels: &Relations,
    ways: &Ways,
    nodes: &Nodes,
    bbox: Option<&BBox>,
    obstacles: Option<&Obstacles>,
    mut stats: BuildStats,
) -> anyhow::Result<RawBuilt> {
    let ((nn, coords, recs), rec_of) =
        ((nodes.coords.len(), &nodes.coords, &ways.recs), |id: i64| ways.recs.binary_search_by_key(&id, |r| r.id).ok());
    let mut keep: Vec<bool> = recs
        .par_iter()
        .map(|w| {
            bbox.is_none_or(|b| {
                ways.refs_of(w).iter().any(|&i| !coords[i as usize].is_none() && b.contains(&coords[i as usize]))
            })
        })
        .collect();
    let mut rel_keep = vec![bbox.is_none(); rels.areas.len()];
    if bbox.is_some() {
        for (ri, r) in rels.areas.iter().enumerate() {
            rel_keep[ri] = r.outers.iter().chain(&r.inners).any(|id| rec_of(*id).is_some_and(|i| keep[i]));
            if rel_keep[ri] {
                for id in r.outers.iter().chain(&r.inners) {
                    if let Some(i) = rec_of(*id) {
                        keep[i] = true;
                    }
                }
            }
        }
    }
    let mut cnt = vec![0u8; nn];
    for (i, w) in recs.iter().enumerate() {
        if keep[i] && w.class.roles & R_WALK != 0 {
            let refs = ways.refs_of(w);
            for &r in &refs[..refs.len() - usize::from(w.closed)] {
                cnt[r as usize] = cnt[r as usize].saturating_add(1);
            }
        }
    }
    let mut junction: Vec<bool> = cnt.iter().map(|&c| c >= 2).collect();
    for t in &nodes.tags {
        if cnt[t.idx as usize] >= 1 && (t.class.nf != 0 || t.class.extra & X_BLOCK != 0) {
            junction[t.idx as usize] = true;
        }
    }
    for (i, w) in recs.iter().enumerate() {
        if keep[i] && w.class.roles & R_LIFT != 0 {
            for &r in ways.refs_of(w) {
                if cnt[r as usize] >= 1 {
                    junction[r as usize] = true;
                }
            }
        }
    }
    let mut areas: Vec<AreaDef> = recs
        .iter()
        .enumerate()
        .filter(|&(i, w)| keep[i] && w.closed && w.class.roles & R_AREA != 0 && w.class.roles & R_INHERITED == 0)
        .map(|(i, w)| AreaDef {
            id: w.id,
            class: w.class,
            name: ways.names[w.name as usize].clone(),
            rings: vec![ways.refs_of(w)[..w.refs_len as usize - 1].to_vec()],
            way: i as u32,
            rel: NO_IDX,
        })
        .collect();
    for (ri, r) in rels.areas.iter().enumerate().filter(|&(ri, _)| rel_keep[ri]) {
        let collect = |ids: &[i64]| {
            area::assemble_rings(
                &ids.iter().filter_map(|id| rec_of(*id)).map(|i| ways.refs_of(&recs[i])).collect::<Vec<_>>(),
            )
        };
        let mut rings = collect(&r.outers);
        if !rings.is_empty() {
            rings.extend(collect(&r.inners));
            areas.push(AreaDef { id: r.id, class: r.class, name: r.name.clone(), rings, way: NO_IDX, rel: ri as u32 });
        }
    }
    let pairs: Vec<Vec<(u32, u32)>> = areas.par_iter().map(|a| area_pairs(a, coords, &cnt, obstacles)).collect();
    for &(x, y) in pairs.iter().flatten() {
        (junction[x as usize], junction[y as usize]) = (true, true);
    }
    stats.area_polygons = areas.len() as u64;
    let (mut b, mut way_edges, mut pts, mut cum) =
        (Builder::new(ways, nodes, stats), vec![0..0u32; recs.len()], Vec::new(), Vec::new());
    for (i, _) in recs.iter().enumerate().filter(|&(i, w)| keep[i] && w.class.roles & R_WALK != 0) {
        way_edges[i] = b.cut_way(i, &junction, &mut pts, &mut cum);
        b.stats.walk_ways += !way_edges[i].is_empty() as u64;
    }
    drop((junction, cnt, pts, cum));
    let mut area_edges = Vec::with_capacity(areas.len());
    for (ai, a) in areas.iter().enumerate() {
        let (start, name) = (b.edges.len() as u32, b.name(&a.name));
        let flags = (a.class.flags
            & (EF_INDOOR | EF_TUNNEL | EF_BRIDGE | EF_COVERED | EF_WHEELCHAIR_NO | EF_WHEELCHAIR_YES | EF_ROUGH))
            | EF_AREA;
        for &(x, y) in &pairs[ai] {
            let (na, nb) = (b.node(x), b.node(y));
            if na != nb {
                b.push_straight(
                    na,
                    nb,
                    a.class.kind,
                    a.class.level.first,
                    a.class.level.first,
                    flags,
                    name,
                    a.id,
                    a.class.layer,
                );
            }
        }
        area_edges.push(start..b.edges.len() as u32);
        b.stats.area_edges += (b.edges.len() as u32 - start) as u64;
    }
    let adj = Csr::from_build(b.gpos.len(), &b.edges);
    b.orient_levels(&adj, &way_edges);
    drop(adj);
    let outline: Vec<Vec<u32>> = areas
        .iter()
        .map(|a| {
            if a.way != NO_IDX {
                way_edges[a.way as usize].clone().collect()
            } else {
                let r = &rels.areas[a.rel as usize];
                r.outers
                    .iter()
                    .chain(&r.inners)
                    .filter_map(|id| rec_of(*id))
                    .flat_map(|i| way_edges[i].clone())
                    .collect()
            }
        })
        .collect();
    b.stats.inside_joins += join_inside(&mut b, &areas, &outline, &area_edges, coords, obstacles);
    drop(outline);
    let adj = Csr::from_build(b.gpos.len(), &b.edges);
    for e in b.edges.iter_mut() {
        if e.kind == EdgeKind::Crossing && e.flags & (EF_SIGNALS | EF_MARKED) == 0 {
            if (b.gflags[e.a as usize] | b.gflags[e.b as usize]) & NF_CROSSING_SIGNALS != 0 {
                e.flags |= EF_SIGNALS;
            } else if (b.gextra[e.a as usize] | b.gextra[e.b as usize]) & X_MARKED != 0 {
                e.flags |= EF_MARKED;
            }
        }
    }
    let (mut lifts, mut on_lift_way) = (Vec::new(), FxHashSet::default());
    for (i, w) in recs.iter().enumerate() {
        if !keep[i] || w.class.roles & R_LIFT == 0 {
            continue;
        }
        let mut ns = Vec::new();
        for &r in ways.refs_of(w) {
            let n = b.node_of[r as usize];
            if n != NO_IDX && !ns.contains(&n) {
                ns.push(n);
            }
        }
        b.stats.lift_ways += 1;
        on_lift_way.extend(&ns);
        let ring: Vec<P> = ways
            .refs_of(w)
            .iter()
            .map(|&r| coords[r as usize])
            .filter(|p| !p.is_none())
            .map(|p| (p.xy().0 as f64, p.xy().1 as f64))
            .collect();
        let k = ring.len().max(1) as f64;
        let centre = (ring.iter().map(|p| p.0).sum::<f64>() / k, ring.iter().map(|p| p.1).sum::<f64>() / k);
        lifts.push(LiftDef {
            nodes: ns,
            ring,
            centre,
            levels: if w.lift != NO_IDX { ways.lift_levels[w.lift as usize].clone() } else { Vec::new() },
            flags: w.class.flags & (EF_WHEELCHAIR_NO | EF_WHEELCHAIR_YES),
            private: w.class.roles & R_LIFT_PRIVATE != 0,
            way_id: w.id,
            node_lift: false,
        });
    }
    {
        let one_floor: Vec<usize> = (0..lifts.len())
            .filter(|&i| !lifts[i].node_lift && lifts[i].levels.len() == 1 && lifts[i].ring.len() >= 3)
            .collect();
        let (mut cell, mut pairs) = (CellGrid::new(10.0), Vec::new());
        for &i in &one_floor {
            cell.insert(lifts[i].centre.0, lifts[i].centre.1, i);
        }
        for &i in &one_floor {
            let (cx, cy) = cell.cell_of(lifts[i].centre.0, lifts[i].centre.1);
            for dx in -1..=1 {
                for &j in (-1..=1).flat_map(|dy| cell.cell((cx + dx, cy + dy))) {
                    let (a, z) = (&lifts[i], &lifts[j]);
                    if j > i && a.levels != z.levels && a.private == z.private {
                        let d = area::ring_distance(&a.ring, &z.ring);
                        if d <= 0.5 {
                            pairs.push((d, planar::dist(a.centre, z.centre), i, j));
                        }
                    }
                }
            }
        }
        pairs.sort_by(|x, y| x.0.total_cmp(&y.0).then(x.1.total_cmp(&y.1)).then(x.2.cmp(&y.2)).then(x.3.cmp(&y.3)));
        let (mut into, mut floors): (Dsu, Vec<Vec<Level2>>) =
            (Dsu::new(lifts.len()), lifts.iter().map(|l| l.levels.clone()).collect());
        for (_, _, i, j) in pairs {
            let (a, c) = (into.find(i as u32) as usize, into.find(j as u32) as usize);
            if a == c || floors[a].iter().any(|l| floors[c].contains(l)) {
                continue;
            }
            into.union(a as u32, c as u32);
            let moved = std::mem::take(&mut floors[a.max(c)]);
            floors[a.min(c)].extend(moved);
        }
        let mut merged = 0;
        for i in 0..lifts.len() {
            let r = into.find(i as u32) as usize;
            if r == i {
                continue;
            }
            let other = std::mem::replace(&mut lifts[i], LiftDef { private: true, ..Default::default() });
            let keep = &mut lifts[r];
            for n in other.nodes {
                if !keep.nodes.contains(&n) {
                    keep.nodes.push(n);
                }
            }
            for l in other.levels {
                if !keep.levels.contains(&l) {
                    keep.levels.push(l);
                }
            }
            keep.flags |= other.flags;
            if keep.flags & EF_WHEELCHAIR_NO != 0 {
                keep.flags &= !EF_WHEELCHAIR_YES;
            }
            merged += 1;
        }
        lifts.retain(|l| !l.nodes.is_empty());
        b.stats.lifts_stacked += merged;
    }
    let mut lift_node_set = on_lift_way.clone();
    for t in nodes.tags.iter().filter(|t| t.class.nf & NF_ELEVATOR != 0) {
        let n = b.node_of[t.idx as usize];
        if n == NO_IDX {
            continue;
        }
        b.stats.lift_nodes += 1;
        if !on_lift_way.contains(&n) {
            lift_node_set.insert(n);
            let flags = if t.class.extra & X_WC_NO != 0 {
                EF_WHEELCHAIR_NO
            } else if t.class.extra & X_WC_YES != 0 {
                EF_WHEELCHAIR_YES
            } else {
                0
            };
            lifts.push(LiftDef {
                nodes: vec![n],
                levels: t.levels.clone(),
                flags,
                private: t.class.extra & X_LIFT_PRIVATE != 0,
                node_lift: true,
                ..Default::default()
            });
        }
    }
    for n in 0..b.gpos.len() as u32 {
        if b.gextra[n as usize] & X_BLOCK == 0 || lift_node_set.contains(&n) {
            continue;
        }
        let inc: Vec<u32> = adj.incident(n).to_vec();
        if inc.len() >= 2 {
            b.stats.blocked_nodes += 1;
            for &e in &inc[1..] {
                let m = b.copy_node(n);
                b.rewire(e, n, m);
            }
        }
    }
    let (debug, mut port_cache) =
        (std::env::var_os("KANTE_OSM_DEBUG").is_some(), FxHashMap::<u32, Vec<(u32, Level2, i8)>>::default());
    for lift in &lifts {
        let mut ports: Vec<(u32, Level2, i8)> = Vec::new();
        for &p in &lift.nodes {
            port_cache.entry(p).or_insert_with(|| b.lift_ports(&adj, p, lift.node_lift));
            ports.extend(&port_cache[&p]);
        }
        if lift.private {
            b.stats.lifts_private += 1;
            continue;
        }
        if debug {
            let at = lift.nodes.first().map_or(LatLon::NONE, |&n| b.gpos[n as usize]);
            eprintln!(
                "lift way {} node_lift {} at {:.6},{:.6} tag levels {:?} nodes {} ports {:?}",
                lift.way_id,
                lift.node_lift,
                at.lat_deg(),
                at.lon_deg(),
                lift.levels,
                lift.nodes.len(),
                ports.iter().map(|p| p.1).collect::<Vec<_>>()
            );
        }
        if ports.len() < 2 {
            b.stats.lifts_unconnected += 1;
            continue;
        }
        ports.truncate(16);
        let known: Vec<Level2> = ports.iter().map(|p| p.1).filter(|&l| l != LEVEL_NONE).collect();
        let none_ports: Vec<usize> = (0..ports.len()).filter(|&i| ports[i].1 == LEVEL_NONE).collect();
        let mut missing: Vec<Level2> = lift.levels.iter().copied().filter(|l| !known.contains(l)).collect();
        if none_ports.len() == 1 {
            if missing.len() == 1 {
                ports[none_ports[0]].1 = missing[0];
            } else if missing.contains(&0) {
                ports[none_ports[0]].1 = 0;
            }
        } else if none_ports.len() >= 2 {
            crate::sort_dedup(&mut missing);
            let mut by_layer = none_ports.clone();
            by_layer.sort_by_key(|&i| ports[i].2);
            if by_layer.windows(2).all(|w| ports[w[0]].2 != ports[w[1]].2) && missing.len() == by_layer.len() {
                for (k, &i) in by_layer.iter().enumerate() {
                    ports[i].1 = missing[k];
                }
            } else if missing.len() == 1
                && !known.is_empty()
                && by_layer.windows(2).all(|w| ports[w[0]].2 == ports[w[1]].2)
            {
                for &i in &none_ports {
                    ports[i].1 = missing[0];
                }
            }
        }
        let mut made = 0;
        for i in 0..ports.len() {
            for j in i + 1..ports.len() {
                let (mut x, mut y) = (ports[i], ports[j]);
                if x.0 == y.0 || (x.1 != LEVEL_NONE && x.1 == y.1) {
                    continue;
                }
                if y.1 != LEVEL_NONE && (x.1 == LEVEL_NONE || y.1 < x.1) {
                    std::mem::swap(&mut x, &mut y);
                }
                b.push_straight(x.0, y.0, EdgeKind::Lift, x.1, y.1, lift.flags | EF_INDOOR, 0, lift.way_id, 0);
                made += 1;
            }
        }
        if made == 0 {
            b.stats.lifts_unconnected += 1;
        }
        b.stats.lift_edges += made;
    }
    drop(adj);
    for _ in 0..2 {
        let joined = stitch::stitch_round(&mut b, ways, &keep);
        b.stats.stitched_components += joined;
        if joined == 0 {
            break;
        }
    }
    stitch::prune(&mut b);
    let mut children: FxHashMap<u32, Vec<u32>> = FxHashMap::default();
    for &(parent, child) in &b.split_children {
        children.entry(parent).or_default().push(child);
    }
    let with_children = |r: Range<u32>, out: &mut Vec<u32>| {
        for e in r {
            let mut stack = vec![e];
            while let Some(x) = stack.pop() {
                out.push(x);
                if let Some(c) = children.get(&x) {
                    stack.extend(c);
                }
            }
        }
    };
    let mk_plat = |kind, osm_type, osm_id, pos, info: &PlatInfo, edges| OsmPlatform {
        kind,
        osm_type,
        osm_id,
        pos,
        level: info.level,
        refs: info.refs.clone(),
        name: info.name.clone(),
        sloid: info.sloid.clone(),
        uic_ref: info.uic_ref,
        modes: info.modes,
        edges,
    };
    let (mut plats, area_of_way): (Vec<OsmPlatform>, FxHashMap<u32, usize>) =
        (Vec::new(), areas.iter().enumerate().filter(|(_, a)| a.way != NO_IDX).map(|(i, a)| (a.way, i)).collect());
    for (i, w) in recs.iter().enumerate() {
        if !keep[i] || w.class.roles & (R_PLATFORM | R_PLATFORM_EDGE) == 0 || w.plat == NO_IDX {
            continue;
        }
        let pts: Vec<LatLon> =
            ways.refs_of(w).iter().map(|&idx| coords[idx as usize]).filter(|c| !c.is_none()).collect();
        if pts.is_empty() {
            continue;
        }
        let pos = if w.closed && pts.len() >= 4 {
            let f = LocalFrame::new(pts[0]);
            f.ll(planar::centroid(&pts[..pts.len() - 1].iter().map(|p| f.xy(*p)).collect::<Vec<_>>()))
        } else {
            // half the f32 length, walked off segment by segment (a running f32 sum rounds elsewhere)
            let mut left = pts.windows(2).map(|s| s[0].dist_m(&s[1])).sum::<f32>() * 0.5;
            pts.windows(2)
                .find_map(|s| {
                    let d = s[0].dist_m(&s[1]);
                    if d >= left && d > 0.0 {
                        return Some(s[0].lerp(&s[1], left / d));
                    }
                    left -= d;
                    None
                })
                .unwrap_or(pts[pts.len() / 2])
        };
        let mut edges = Vec::new();
        if w.class.roles & R_PLATFORM != 0 {
            with_children(way_edges[i].clone(), &mut edges);
            if let Some(&ai) = area_of_way.get(&(i as u32)) {
                with_children(area_edges[ai].clone(), &mut edges);
            }
        }
        plats.push(mk_plat(PlatformKind::PlatformWay, 1, w.id, pos, &ways.plats[w.plat as usize], edges));
    }
    for (ai, a) in areas.iter().enumerate() {
        if a.rel == NO_IDX {
            continue;
        }
        let r = &rels.areas[a.rel as usize];
        let Some(info) = &r.plat else { continue };
        let Some((_, pos)) = a
            .rings
            .iter()
            .filter_map(|ring| {
                let pts: Vec<LatLon> = ring.iter().map(|&i| coords[i as usize]).filter(|c| !c.is_none()).collect();
                if pts.len() < 3 {
                    return None;
                }
                let f = LocalFrame::new(pts[0]);
                let xy: Vec<P> = pts.iter().map(|p| f.xy(*p)).collect();
                Some((planar::signed_area(&xy).abs(), f.ll(planar::centroid(&xy))))
            })
            .reduce(|best, x| if x.0 > best.0 { x } else { best })
        else {
            continue;
        }; // the first of equal areas, as before
        let mut edges = Vec::new();
        for id in r.outers.iter().chain(&r.inners) {
            if let Some(i) = rec_of(*id) {
                with_children(way_edges[i].clone(), &mut edges);
            }
        }
        with_children(area_edges[ai].clone(), &mut edges);
        plats.push(mk_plat(PlatformKind::PlatformWay, 2, r.id, pos, info, edges));
    }
    for s in &nodes.stops {
        plats.push(mk_plat(s.kind, 0, s.id, s.pos, &s.info, Vec::new()));
    }
    plats.sort_by_key(|p| (p.osm_type, p.osm_id));
    for p in plats.iter_mut() {
        if let Some(&m) = rels.route_modes.get(&(p.osm_type, p.osm_id)) {
            p.modes |= m;
        }
    }
    let ix: FxHashMap<(u8, i64), usize> = plats.iter().enumerate().map(|(i, p)| ((p.osm_type, p.osm_id), i)).collect();
    for sa in &rels.stop_areas {
        let members: Vec<usize> = sa.members.iter().filter_map(|m| ix.get(m).copied()).collect();
        if members.is_empty() {
            continue;
        }
        let union = members.iter().fold(sa.modes, |m, &i| m | plats[i].modes);
        for &i in &members {
            let p = &mut plats[i];
            if p.modes == 0 {
                p.modes = union;
            }
            if p.uic_ref == 0 {
                p.uic_ref = sa.uic_ref;
            }
            if p.name.is_empty() {
                p.name = sa.name.clone();
            }
        }
    }
    let (mut extract, mut name_ix) = (
        OsmExtract { platforms: plats, carriageway_names: vec![String::new()], ..Default::default() },
        FxHashMap::<&str, u32>::default(),
    );
    for (i, w) in recs.iter().enumerate() {
        let roles = w.class.roles & (R_CARR_ROAD | R_CARR_TRAM | R_CARR_RAIL);
        if !keep[i] || roles == 0 {
            continue;
        }
        let off = extract.carriageway_geom.len();
        extract.carriageway_geom.extend(ways.refs_of(w).iter().map(|&r| coords[r as usize]).filter(|c| !c.is_none()));
        let len = extract.carriageway_geom.len() - off;
        if !(2..=u16::MAX as usize).contains(&len) {
            extract.carriageway_geom.truncate(off);
            continue;
        }
        let s = ways.names[w.name as usize].as_str();
        let name = if s.is_empty() {
            0
        } else {
            *name_ix.entry(s).or_insert_with(|| crate::push_idx(&mut extract.carriageway_names, s.to_string()))
        };
        let (off_ground, off_u32) = (
            w.class.roles & R_OFF_GROUND != 0,
            u32::try_from(off).map_err(|_| anyhow::anyhow!("carriageway_geom exceeds u32::MAX ({off})"))?,
        );
        for (bit, kind) in [
            (R_CARR_ROAD, CarriagewayKind::Road),
            (R_CARR_TRAM, CarriagewayKind::TramTrack),
            (R_CARR_RAIL, CarriagewayKind::RailTrack),
        ] {
            if roles & bit != 0 {
                extract.carriageways.push(Carriageway {
                    kind,
                    geom_off: off_u32,
                    geom_len: len as u16,
                    name,
                    off_ground,
                });
            }
        }
    }
    let Builder { gpos, gflags, edges, edge_way, geom, names, stats, dead, .. } = b;
    Ok(RawBuilt { gpos, gflags, edges, edge_way, geom, names, dead, extract, stats })
}

/// Renumbers nodes/edges along a Z-order curve, drops unused nodes, packs 24-byte edges and way IDs.
pub fn finalize(
    gpos: Vec<LatLon>,
    gflags: Vec<u8>,
    edges: Vec<BuildEdge>,
    edge_way: Vec<i64>,
    geom: Vec<LatLon>,
    names: Vec<String>,
    dead: &[bool],
) -> (WalkGraph, Vec<u32>) {
    try_finalize(gpos, gflags, edges, edge_way, geom, names, dead).expect("walk graph exceeds u32 index limits")
}
pub fn try_finalize(
    gpos: Vec<LatLon>,
    gflags: Vec<u8>,
    edges: Vec<BuildEdge>,
    edge_way: Vec<i64>,
    geom: Vec<LatLon>,
    names: Vec<String>,
    dead: &[bool],
) -> anyhow::Result<(WalkGraph, Vec<u32>)> {
    anyhow::ensure!(
        gpos.len() < u32::MAX as usize
            && edges.len() < u32::MAX as usize
            && edges.len().saturating_mul(2) <= u32::MAX as usize,
        "walk graph exceeds u32 index limits"
    );
    let name_bytes: usize = names.iter().map(String::len).sum();
    anyhow::ensure!(name_bytes <= u32::MAX as usize, "walk graph names ({name_bytes} bytes) exceed 4 GiB Strs limit");
    let mut used = vec![false; gpos.len()];
    for (i, e) in edges.iter().enumerate() {
        if !dead[i] {
            (used[e.a as usize], used[e.b as usize]) = (true, true);
        }
    }
    let mut order: Vec<u32> = (0..gpos.len() as u32).filter(|&i| used[i as usize]).collect();
    drop(used);
    order.par_sort_by_key(|&i| (morton(gpos[i as usize]), i));
    let mut new_of = vec![NO_IDX; gpos.len()];
    for (new, &old) in order.iter().enumerate() {
        new_of[old as usize] = new as u32;
    }
    let (nodes, node_flags): (Vec<LatLon>, Vec<u8>) =
        (order.iter().map(|&i| gpos[i as usize]).collect(), order.iter().map(|&i| gflags[i as usize]).collect());
    drop((gpos, gflags, order));
    let mut eorder: Vec<u32> = (0..edges.len() as u32).filter(|&i| !dead[i as usize]).collect();
    eorder.par_sort_by_key(|&i| (new_of[edges[i as usize].a as usize].min(new_of[edges[i as usize].b as usize]), i));
    let live_geom: usize = eorder.iter().map(|&old| edges[old as usize].geom_len as usize).sum();
    anyhow::ensure!(
        live_geom <= u32::MAX as usize,
        "walk graph geometry ({live_geom} points) exceeds WalkEdge.geom_off u32 limit"
    );
    let (mut edge_map, mut out_edges, mut long_edge_len_dm, mut raw_ways, mut out_geom) = (
        vec![NO_IDX; edges.len()],
        Vec::with_capacity(eorder.len()),
        Vec::new(),
        Vec::with_capacity(eorder.len()),
        Vec::with_capacity(live_geom),
    );
    for (new, &old) in eorder.iter().enumerate() {
        edge_map[old as usize] = new as u32;
        let (e, geom_off) = (edges[old as usize], out_geom.len() as u32);
        out_geom.extend_from_slice(&geom[e.geom_off as usize..e.geom_off as usize + e.geom_len as usize]);
        let (len_dm, ov) = WalkEdge::pack_len_dm(e.len_dm);
        if let Some(dm) = ov {
            long_edge_len_dm.push([new as u32, dm]);
        }
        out_edges.push(WalkEdge {
            a: new_of[e.a as usize],
            b: new_of[e.b as usize],
            geom_off,
            name: e.name,
            flags: e.flags,
            len_dm,
            kind: e.kind,
            level_a: e.level_a,
            level_b: e.level_b,
            steps: e.steps,
        });
        raw_ways.push(edge_way[old as usize]);
    }
    drop((edges, edge_way, geom, eorder, new_of));
    let mut way_ids: Vec<i64> = raw_ways.iter().copied().filter(|&w| w != 0).collect();
    crate::par_dedup(&mut way_ids);
    way_ids.insert(0, 0);
    anyhow::ensure!(way_ids.len() <= u32::MAX as usize, "unique OSM ways ({}) exceed u32::MAX", way_ids.len());
    let out_way: Vec<u32> = raw_ways
        .par_iter()
        .map(|&w| if w == 0 { 0 } else { way_ids[1..].binary_search(&w).unwrap() as u32 + 1 })
        .collect();
    Ok((
        WalkGraph {
            nodes: nodes.into(),
            node_flags: node_flags.into(),
            edges: out_edges.into(),
            long_edge_len_dm: long_edge_len_dm.into(),
            edge_way: out_way.into(),
            way_ids: way_ids.into(),
            geom: out_geom.into(),
            names: names.into(),
            ..Default::default()
        },
        edge_map,
    ))
}

#[cfg(test)]
mod tests {
    use super::{area::*, buildings::*, *};
    use crate::stats;
    type Kv<'a> = &'a [(&'a str, &'a str)];
    const FOOT: Kv = &[("highway", "footway")];
    const FOOT0: Kv = &[("highway", "footway"), ("level", "0")];
    const PLAT: Kv = &[("railway", "platform"), ("area", "yes")];
    fn world(nodes_in: &[(i64, f64, f64, Kv)], ways_in: &[(i64, &[i64], Kv)]) -> Built {
        let (f, mut sorted) = (LocalFrame::new(LatLon::from_deg(46.95, 7.44)), nodes_in.iter().collect::<Vec<_>>());
        sorted.sort_by_key(|n| n.0);
        let (node_ids, coords): (Vec<i64>, Vec<LatLon>) =
            (sorted.iter().map(|n| n.0).collect(), sorted.iter().map(|n| f.ll((n.1, n.2))).collect());
        let (mut tags, mut stops) = (Vec::new(), Vec::new());
        for (i, n) in sorted.iter().enumerate() {
            let t = Tags::collect(n.3.iter().copied());
            let class = classify_node(&t);
            if class != NodeClass::default() {
                tags.push(NodeTag { idx: i as u32, class, levels: parse_levels(t.level) });
            }
            if let Some(kind) = node_platform_kind(&t) {
                stops.push(StopNode { id: n.0, pos: coords[i], kind, info: plat_info(&t) });
            }
        }
        let (mut ways, mut ws) = (
            Ways { names: vec![String::new()], node_ids: node_ids.clone(), ..Default::default() },
            ways_in.iter().collect::<Vec<_>>(),
        );
        ws.sort_by_key(|w| w.0);
        for w in ws {
            let (t, closed) = (Tags::collect(w.2.iter().copied()), w.1.len() >= 4 && w.1[0] == w.1[w.1.len() - 1]);
            let class = classify_way(&t, closed, false);
            assert!(class.roles != 0, "way {} is not used", w.0);
            let refs_off = ways.refs.len() as u32;
            ways.refs.extend(w.1.iter().map(|id| node_ids.binary_search(id).unwrap() as u32));
            let name = if t.name.is_empty() { 0 } else { crate::push_idx(&mut ways.names, t.name.to_string()) };
            let plat = if class.roles & (R_PLATFORM | R_PLATFORM_EDGE) != 0 {
                crate::push_idx(&mut ways.plats, plat_info(&t))
            } else {
                NO_IDX
            };
            let lift = if class.roles & R_LIFT != 0 {
                crate::push_idx(&mut ways.lift_levels, parse_levels(t.level))
            } else {
                NO_IDX
            };
            ways.recs.push(WayRec {
                id: w.0,
                class,
                name,
                refs_off,
                refs_len: w.1.len() as u32,
                plat,
                rel: NO_IDX,
                lift,
                closed,
            });
        }
        let built = build(
            &Relations::default(),
            &ways,
            &Nodes { coords, tags, stops, n_nodes: node_ids.len() as u64 },
            None,
            None,
            BuildStats::default(),
        );
        let problems = stats::check(&built.graph, &built.extract);
        assert!(problems.is_empty(), "{problems:?}");
        built
    }
    fn at(g: &WalkGraph, x: f64, y: f64) -> Vec<u32> {
        let p = LocalFrame::new(LatLon::from_deg(46.95, 7.44)).ll((x, y));
        (0..g.nodes.len() as u32).filter(|&n| g.nodes[n as usize].dist_m(&p) < 0.05).collect()
    }
    fn walk(g: &WalkGraph, from: (f64, f64), to: (f64, f64), step_free: bool) -> Option<stats::TestRoute> {
        let f = LocalFrame::new(LatLon::from_deg(46.95, 7.44));
        stats::route(
            g,
            stats::snap(g, f.ll(from), None, step_free, None)?,
            stats::snap(g, f.ll(to), None, step_free, None)?,
            step_free,
        )
    }
    #[test]
    fn area_buildings_and_stitch_geometry() {
        let sq = |x0: f64, y0: f64, s: f64| vec![(x0, y0), (x0 + s, y0), (x0 + s, y0 + s), (x0, y0 + s)];
        let rings = vec![sq(0., 0., 20.), sq(8., 8., 4.)];
        let hc = corner_vertices(&rings, 20.);
        assert!(
            planar::in_rings((2., 2.), &rings)
                && !planar::in_rings((10., 10.), &rings)
                && !planar::in_rings((30., 2.), &rings)
                && !segment_inside((0., 0.), (20., 20.), &rings)
                && !segment_inside((20., 0.), (0., 20.), &rings)
                && segment_inside((0., 0.), (20., 0.), &rings)
                && segment_inside((0., 0.), (8., 8.), &rings)
                && segment_inside((0., 0.), (20., 5.), &rings)
                && hc.len() == 4
                && hc.iter().all(|x| x.0 == 1)
        );
        let l = vec![vec![(0., 0.), (20., 0.), (20., 10.), (10., 10.), (10., 20.), (0., 20.)]];
        let (lc, cands) = (corner_vertices(&l, 20.), (0..6).map(|i| (0, i)).collect::<Vec<_>>());
        let (e, o) = (visibility_edges(&l, &cands, false, 1.0), visibility_edges(&l, &cands, true, 1.04));
        assert!(
            !segment_inside((20., 10.), (10., 20.), &l)
                && segment_inside((20., 0.), (0., 20.), &l)
                && segment_inside((0., 0.), (10., 10.), &l)
                && (lc.len(), lc[0].0, lc[0].1) == (1, 0, 3)
                && !e.contains(&(2, 4))
                && !e.contains(&(1, 5))
                && [(0, 3), (0, 2), (0, 1), (1, 3), (3, 5)].iter().all(|p| e.contains(p))
                && [(0, 3), (1, 3)].iter().all(|p| o.contains(p))
                && [(0, 1), (2, 4), (1, 5), (2, 3), (3, 4)].iter().all(|p| !o.contains(p))
        );
        let ring: Vec<P> = (0..12)
            .map(|i| {
                (
                    30. * (i as f64 / 12. * std::f64::consts::TAU).cos(),
                    30. * (i as f64 / 12. * std::f64::consts::TAU).sin(),
                )
            })
            .collect();
        let se =
            visibility_edges(std::slice::from_ref(&ring), &(0..12u32).map(|i| (0, i)).collect::<Vec<_>>(), true, 1.04);
        assert!(se.len() < 12 * 11 / 2 - 12);
        let mut d = vec![vec![f64::INFINITY; 12]; 12];
        for i in 0..12 {
            (d[i][i], d[i][(i + 1) % 12], d[(i + 1) % 12][i]) =
                (0.0, planar::dist(ring[i], ring[(i + 1) % 12]), planar::dist(ring[i], ring[(i + 1) % 12]));
        }
        for &(i, j) in &se {
            let l = planar::dist(ring[i as usize], ring[j as usize]);
            (d[i as usize][j as usize], d[j as usize][i as usize]) = (l, l);
        }
        for k in 0..12 {
            for i in 0..12 {
                for j in 0..12 {
                    d[i][j] = d[i][j].min(d[i][k] + d[k][j]);
                }
            }
        }
        for i in 0..12 {
            for j in 0..12 {
                assert!(d[i][j] <= 1.04 * planar::dist(ring[i], ring[j]) + 1e-9);
            }
        }
        let rings = assemble_rings(&[&[1, 2, 3], &[5, 4, 3], &[5, 6, 1], &[10, 11, 12, 10], &[20, 21]]);
        assert!(rings.len() == 2 && rings.contains(&vec![10, 11, 12]) && rings.contains(&vec![1, 2, 3, 4, 5, 6]));
        for (e, dr, ac, want) in [
            ("main", "", "", Some(DoorKind::Main)),
            ("", "hinged", "", Some(DoorKind::Yes)),
            ("yes", "", "private", Some(DoorKind::Private)),
            ("main", "", "private", Some(DoorKind::Main)),
            ("no", "", "", None),
            ("", "", "", None),
        ] {
            assert_eq!(door_kind(e, dr, ac), want);
        }
        let b_at = |id: i64| LatLon {
            lat: 469_000_000 + (id % 100) as i32 * 1000,
            lon: 74_000_000 + (id / 100) as i32 * 1000,
        };
        let piece = |way, rel, inner, refs: &[i64]| Piece { way, rel, inner, refs: refs.to_vec() };
        let b1 = assemble(
            vec![piece(1, 7, false, &[0, 1000, 1010, 10, 0]), piece(2, 7, true, &[404, 604, 606, 406, 404])],
            b_at,
            vec![(604, b_at(604), DoorKind::Yes, 0, String::new())],
            None,
        );
        let b2 = assemble(
            vec![
                piece(1, 7, false, &[500, 0, 10, 510]),
                piece(3, 7, false, &[510, 500]),
                piece(2, 8, false, &[500, 1000, 1010, 510]),
                piece(3, 8, false, &[510, 500]),
            ],
            b_at,
            vec![(500, b_at(500), DoorKind::Main, 0, String::new())],
            None,
        );
        let o = LatLon::from_deg(46.95, 7.44);
        let off = |lon: i32, lat: i32| LatLon { lat: o.lat + lat, lon: o.lon + lon };
        assert!(
            (b1.len(), b1.buildings[0].holes.len(), b1.entrances.len()) == (1, 1, 1)
                && (b2.len(), b2.entrances.len()) == (2, 1)
                && !stitch::seg_cross(off(0, 0), off(1000, 1300), off(496, 1800), off(1504, 800))
                && stitch::seg_cross(off(0, 0), off(2000, 2600), off(496, 1800), off(1504, 800))
        );
    }
    #[test]
    fn cuts_loops_barriers_and_stairs() {
        let b = world(
            &[
                (1, 0., 0., &[]),
                (2, 100., 10., &[]),
                (3, 200., 0., &[]),
                (4, 300., 0., &[]),
                (5, 200., -100., &[]),
                (6, 200., 100., &[]),
            ],
            &[
                (10, &[1, 2, 3, 4], &[("highway", "footway"), ("name", "Weg")]),
                (11, &[5, 3, 6], &[("highway", "path"), ("surface", "gravel")]),
            ],
        );
        let g = &b.graph;
        let long = (0..g.edges.len() as u32).find(|&e| g.edge_geom(e).len() == 3).unwrap();
        assert!(
            (g.nodes.len(), g.edges.len()) == (5, 4)
                && (g.edge_len_m(long) - 201.).abs() < 0.5
                && g.edge_name(long) == "Weg"
                && g.osm_way(long) == 10
                && g.incident(at(g, 200., 0.)[0]).len() == 4
                && g.edges.iter().find(|e| e.kind == EdgeKind::Path).unwrap().flags & EF_ROUGH != 0
                && g.edges.iter().all(|e| e.level_a == LEVEL_NONE && e.level_b == LEVEL_NONE)
        );
        let b = world(
            &[(1, 0., 0., &[]), (2, 100., 0., &[]), (3, 100., 100., &[]), (4, 0., 100., &[])],
            &[(10, &[1, 2, 3, 4, 1], FOOT)],
        );
        assert!((b.graph.edges.len(), b.graph.nodes.len()) == (2, 2) && b.graph.edges.iter().all(|e| e.a != e.b));
        let b = world(
            &[(1, 0., 0., &[]), (2, 200., 0., &[]), (3, 212., 0., &[]), (4, 400., 0., &[])],
            &[
                (10, &[1, 2], &[("highway", "footway"), ("indoor", "yes"), ("level", "-1")]),
                (11, &[3, 2], &[("highway", "steps"), ("level", "-1;0")]),
                (12, &[3, 4], FOOT),
            ],
        );
        let g = &b.graph;
        let (st, c, top) = (
            g.edges.iter().find(|e| e.kind == EdgeKind::Steps).unwrap(),
            g.edges.iter().find(|e| e.kind == EdgeKind::Corridor).unwrap(),
            at(g, 212., 0.)[0],
        );
        assert!(
            (if st.a == top { (st.level_a, st.level_b) } else { (st.level_b, st.level_a) }) == (0, -2)
                && st.flags & EF_UP_BA != 0
                && st.flags & EF_UP_AB == 0
                && st.steps == 40
                && (b.stats.oriented_by_neighbours, b.stats.unoriented) == (1, 0)
                && c.level_a == -2
                && c.level_b == -2
                && c.flags & EF_INDOOR != 0
                && walk(g, (0., 0.), (400., 0.), false).is_some()
                && walk(g, (0., 0.), (400., 0.), true).is_none()
        );
        let b = world(
            &[
                (1, 0., 0., &[]),
                (2, 10., 0., &[]),
                (3, 20., 0., &[]),
                (4, 300., 0., &[]),
                (5, 10., 200., &[]),
                (0, -300., 0., &[]),
            ],
            &[
                (
                    10,
                    &[1, 2, 3],
                    &[("highway", "steps"), ("conveying", "backward"), ("incline", "down"), ("level", "0;1")],
                ),
                (11, &[3, 4], FOOT0),
                (12, &[2, 5], &[("highway", "footway"), ("level", "0.5")]),
                (13, &[0, 1], &[("highway", "footway"), ("level", "1")]),
            ],
        );
        let (g, mid) = (&b.graph, at(&b.graph, 10., 0.)[0]);
        let esc: Vec<_> = g.edges.iter().filter(|e| e.kind == EdgeKind::Escalator).collect();
        assert!(
            esc.len() == 2
                && esc.iter().all(|e| e.flags & EF_ONEWAY_BA != 0
                    && e.flags & EF_ONEWAY_AB == 0
                    && e.flags & EF_UP_BA != 0
                    && e.steps == 0
                    && (if e.a == mid { e.level_a } else { e.level_b }) == 1)
                && walk(g, (300., 0.), (-300., 0.), false).is_some()
                && walk(g, (-300., 0.), (300., 0.), false).is_none()
        );
        let b = world(
            &[
                (1, 0., 0., &[]),
                (2, 200., 0., &[("barrier", "gate"), ("access", "private")]),
                (3, 400., 0., &[]),
                (4, 600., 0., &[("barrier", "stile")]),
                (5, 800., 0., &[]),
            ],
            &[(10, &[1, 2, 3, 4, 5], FOOT)],
        );
        let (g, stile) = (&b.graph, at(&b.graph, 600., 0.));
        assert!(
            (at(g, 200., 0.).len(), b.stats.blocked_nodes) == (2, 1)
                && walk(g, (0., 0.), (400., 0.), false).is_none()
                && stile.len() == 1
                && g.node_flags[stile[0] as usize] & NF_NO_WHEELCHAIR != 0
                && walk(g, (400., 0.), (800., 0.), false).is_some()
                && walk(g, (400., 0.), (800., 0.), true).is_none()
        );
        let (ways, nodes) =
            (Ways::default(), Nodes { coords: Vec::new(), tags: Vec::new(), stops: Vec::new(), n_nodes: 0 });
        let (mut b, f) =
            (Builder::new(&ways, &nodes, BuildStats::default()), LocalFrame::new(LatLon::from_deg(46.95, 7.44)));
        let (a, c) = (b.push_node(f.ll((0., 0.)), 0, 0), b.push_node(f.ll((30., 0.)), 0, 0));
        b.push_straight(a, c, EdgeKind::Steps, LEVEL_NONE, LEVEL_NONE, 0, 0, 10, 0);
        b.edges[0].steps = 40;
        b.split_edge(0, 0, f.ll((7.5, 0.)));
        assert_eq!(b.edges.iter().map(|e| e.steps).collect::<Vec<_>>(), vec![10, 30]);
    }
    #[test]
    fn lifts_nodes_areas_layers_and_stacking() {
        let b = world(
            &[
                (1, -200., 0., &[]),
                (2, 0., 200., &[]),
                (3, 200., 0., &[]),
                (5, 0., 0., &[("highway", "elevator"), ("wheelchair", "yes"), ("level", "0;1;2")]),
            ],
            &[
                (10, &[1, 5], FOOT0),
                (11, &[2, 5], &[("highway", "footway"), ("level", "1")]),
                (12, &[3, 5], &[("highway", "footway"), ("level", "2")]),
            ],
        );
        let (g, ports) = (&b.graph, at(&b.graph, 0., 0.));
        let (lifts, r): (Vec<_>, _) = (
            g.edges.iter().filter(|e| e.kind == EdgeKind::Lift).collect(),
            walk(g, (-200., 0.), (200., 0.), true).unwrap(),
        );
        assert!(
            ports.len() == 3
                && ports.iter().all(|&n| g.node_flags[n as usize] & NF_ELEVATOR != 0)
                && lifts.len() == 3
                && lifts.iter().all(|e| e.len_dm == 0 && e.level_a < e.level_b && e.flags & EF_WHEELCHAIR_YES != 0)
                && ports.iter().all(|&n| g.incident(n).len() == 3
                    && g.incident(n).iter().filter(|&&e| g.edges[e as usize].kind == EdgeKind::Lift).count() == 2)
                && r.lifts == 1
                && (r.dist_m - 400.).abs() < 1.0
        );
        let b = world(
            &[
                (1, -200., 0., &[]),
                (2, 202., 2., &[]),
                (20, 0., 0., &[]),
                (21, 2., 0., &[]),
                (22, 2., 2., &[]),
                (23, 0., 2., &[]),
            ],
            &[
                (10, &[1, 20], FOOT0),
                (11, &[2, 22], &[("highway", "footway"), ("level", "1")]),
                (12, &[20, 21, 22, 23, 20], &[("highway", "elevator"), ("level", "0;1")]),
            ],
        );
        let (g, li) = (&b.graph, b.graph.edges.iter().position(|e| e.kind == EdgeKind::Lift).unwrap());
        assert!(
            g.edges.len() == 3
                && (g.edges[li].level_a, g.edges[li].level_b, g.osm_way(li as u32)) == (0, 2, 12)
                && (g.edge_len_m(li as u32) - 2.8).abs() < 0.2
                && walk(g, (-200., 0.), (202., 2.), true).unwrap().lifts == 1
        );
        let b = world(
            &[
                (1, -200., 0., &[]),
                (2, 202., 0., &[]),
                (3, 202., 202., &[]),
                (4, -200., 202., &[]),
                (20, 0., 0., &[]),
                (21, 2., 0., &[]),
                (22, 2., 2., &[]),
                (23, 0., 2., &[]),
            ],
            &[
                (10, &[1, 20], FOOT0),
                (11, &[2, 21], &[("highway", "footway"), ("layer", "-1"), ("tunnel", "yes")]),
                (12, &[4, 23], &[("highway", "footway"), ("layer", "-1"), ("tunnel", "yes")]),
                (13, &[3, 22], &[("highway", "footway"), ("layer", "1"), ("bridge", "yes")]),
                (14, &[20, 21, 22, 23, 20], &[("highway", "elevator"), ("level", "0;1")]),
            ],
        );
        let ls: Vec<_> =
            b.graph.edges.iter().filter(|e| e.kind == EdgeKind::Lift).map(|e| (e.level_a, e.level_b)).collect();
        assert!(
            !ls.is_empty()
                && !ls.contains(&(2, 2))
                && walk(&b.graph, (202., 0.), (202., 202.), false).unwrap().lifts == 1
        );
        let b1 = world(
            &[(1, -200., 0., &[]), (2, 200., 0., &[]), (5, 0., 0., &[("highway", "elevator")])],
            &[(10, &[1, 5], FOOT), (11, &[5, 2], &[("highway", "footway"), ("bridge", "yes")])],
        );
        let b2 = world(
            &[(1, -200., 0., &[]), (2, 200., 0., &[]), (5, 0., 0., &[("highway", "elevator"), ("level", "2")])],
            &[(10, &[1, 5], FOOT), (11, &[5, 2], &[("highway", "footway"), ("tunnel", "yes")])],
        );
        assert!(
            (at(&b1.graph, 0., 0.).len(), b1.graph.edges.iter().filter(|e| e.kind == EdgeKind::Lift).count()) == (2, 1)
                && walk(&b1.graph, (-200., 0.), (200., 0.), true).unwrap().lifts == 1
                && (
                    b2.graph.edges.iter().filter(|e| e.kind == EdgeKind::Lift).count(),
                    walk(&b2.graph, (-200., 0.), (200., 0.), true).unwrap().lifts
                ) == (1, 1)
        );
        let sq = |x: f64, y: f64| vec![(x, y), (x + 2., y), (x + 2., y + 2.), (x, y + 2.)];
        let dia = |x: f64, y: f64| vec![(x + 1., y), (x + 2., y + 1.), (x + 1., y + 2.), (x, y + 1.)];
        type LiftOutline<'a> = (i64, &'a [P], &'a str, &'a str);
        let lift_world = |outlines: &[LiftOutline]| -> (Built, Vec<(Level2, Level2)>) {
            let (mut ns, mut ws) = (Vec::new(), Vec::new());
            for (k, (id, pts, lv, acc)) in outlines.iter().enumerate() {
                let ids: Vec<i64> = (0..pts.len()).map(|i| id * 100 + i as i64).collect();
                ns.extend(pts.iter().enumerate().map(|(i, p)| (ids[i], p.0, p.1, &[][..])));
                let mut tags = vec![("highway", "elevator"), ("level", *lv)];
                if !acc.is_empty() {
                    tags.push(("access", *acc));
                }
                ws.push((*id, ids.iter().copied().chain([ids[0]]).collect::<Vec<_>>(), tags));
                ns.push((id * 100 + 99, -200., k as f64 * 3., &[]));
                ws.push((id * 10 + 1, vec![id * 100 + 99, ids[0]], vec![("highway", "footway"), ("level", *lv)]));
            }
            let b = world(&ns, &ws.iter().map(|(i, r, t)| (*i, r.as_slice(), t.as_slice())).collect::<Vec<_>>());
            let mut l: Vec<_> =
                b.graph.edges.iter().filter(|e| e.kind == EdgeKind::Lift).map(|e| (e.level_a, e.level_b)).collect();
            l.sort();
            (b, l)
        };
        let (b, l) = lift_world(&[(1, &sq(0., 0.), "0", ""), (2, &sq(0., 0.1), "1", "")]);
        assert_eq!((b.stats.lifts_stacked, l), (1, vec![(0, 2)]));
        assert_eq!(lift_world(&[(1, &sq(0., 0.), "0", ""), (2, &sq(2.3, 0.), "1", "")]).1, vec![(0, 2)]);
        assert!(
            lift_world(&[(1, &dia(0., 0.), "0", ""), (2, &dia(1.5, 1.5), "1", "")]).1.is_empty()
                && lift_world(&[(1, &sq(0., 0.), "0", ""), (2, &sq(3., 0.), "1", "")]).1.is_empty()
                && lift_world(&[(1, &sq(0., 0.), "0", ""), (2, &sq(0., 0.), "1", "private")]).1.is_empty()
                && lift_world(&[(1, &sq(0., 0.), "0;1", ""), (2, &sq(0., 0.), "2", "")]).1.iter().all(|&x| x == (0, 2))
        );
        let (b, l) = lift_world(&[
            (1, &sq(0., 0.), "0", ""),
            (2, &sq(0., 0.), "1", ""),
            (3, &sq(2., 0.), "0", ""),
            (4, &sq(2., 0.), "2", ""),
        ]);
        assert_eq!((b.stats.lifts_stacked, l), (2, vec![(0, 2), (0, 4)]));
        let b = world(
            &[
                (1, -200., 0., &[]),
                (2, -200., 1., &[]),
                (3, 202., 2., &[]),
                (4, 202., 3., &[]),
                (20, 0., 0., &[]),
                (21, 2., 0., &[]),
                (22, 2., 2., &[]),
                (23, 0., 2., &[]),
                (30, 2.3, 0., &[]),
                (31, 4.3, 0., &[]),
                (32, 4.3, 2., &[]),
                (33, 2.3, 2., &[]),
            ],
            &[
                (10, &[1, 20], FOOT0),
                (11, &[2, 23], &[("highway", "footway"), ("level", "1")]),
                (12, &[3, 32], &[("highway", "footway"), ("level", "3")]),
                (13, &[4, 31], &[("highway", "footway"), ("level", "2")]),
                (14, &[20, 21, 22, 23, 20], &[("highway", "elevator"), ("level", "0;1")]),
                (15, &[30, 31, 32, 33, 30], &[("highway", "elevator"), ("level", "2;3")]),
            ],
        );
        assert!(b.stats.lifts_stacked == 0 && walk(&b.graph, (-200., 0.), (202., 2.), true).is_none());
    }
    #[test]
    fn areas_platforms_stitch_and_prune() {
        let b = world(
            &[
                (1, 0., 0., &[]),
                (2, 100., 0., &[]),
                (3, 100., 8., &[]),
                (4, 0., 8., &[]),
                (5, -100., 0., &[]),
                (6, 50., 30., &[]),
                (7, 50., 7.8, &[]),
            ],
            &[(10, &[1, 2, 3, 4, 1], PLAT), (11, &[5, 1], FOOT), (12, &[6, 7], FOOT)],
        );
        assert!(at(&b.graph, 50., 7.8).iter().any(|&n| b.graph.incident(n).iter().any(|&e| b.graph.edges[e as usize]
            .flags
            & EF_AREA
            != 0
            && b.graph.edge_len_m(e) < 0.5)));
        let b = world(
            &[
                (1, 0., 0., &[]),
                (2, 200., 0., &[]),
                (3, 200., 10., &[]),
                (4, 0., 10., &[]),
                (5, -100., 0., &[]),
                (6, 100., 5., &[]),
                (7, 110., 5., &[]),
                (8, 110., 100., &[]),
            ],
            &[
                (10, &[1, 2, 3, 4, 1], &[("railway", "platform"), ("area", "yes"), ("level", "0")]),
                (11, &[5, 1], FOOT0),
                (12, &[6, 7], &[("highway", "steps"), ("level", "-1;0")]),
                (13, &[7, 8], &[("highway", "footway"), ("level", "-1"), ("tunnel", "yes")]),
            ],
        );
        let g = &b.graph;
        let joined = |x: f64, y: f64| {
            at(g, x, y)
                .iter()
                .any(|&n| g.incident(n).iter().any(|&e| g.edges[e as usize].flags & EF_AREA != 0 && g.osm_way(e) == 10))
        };
        assert!(
            b.stats.inside_joins > 0
                && joined(100., 5.)
                && !joined(110., 5.)
                && walk(g, (200., 5.), (110., 100.), false).unwrap().dist_m < 230.
        );
        let b = world(
            &[(1, 0., 0., &[]), (2, 300., 0., &[]), (3, 300., 8., &[]), (4, 0., 8., &[]), (5, -100., 0., &[])],
            &[(10, &[1, 2, 3, 4, 1], PLAT), (11, &[5, 1], FOOT)],
        );
        assert!(walk(&b.graph, (150., 0.), (150., 8.), false).unwrap().dist_m < 25.);
        let b = world(
            &[
                (1, -1500., -2., &[]),
                (2, 1500., -2., &[]),
                (10, 0., 0., &[]),
                (11, 900., 0., &[]),
                (12, 900., 8., &[]),
                (13, 0., 8., &[]),
            ],
            &[(100, &[1, 2], &[("highway", "footway"), ("footway", "sidewalk")]), (101, &[10, 11, 12, 13, 10], PLAT)],
        );
        assert!(
            (b.stats.stitched_components, stats::components(&b.graph).edges.len()) == (1, 1)
                && walk(&b.graph, (450., 8.), (-1000., -2.), true).is_some()
        );
        let b = world(
            &[
                (1, 0., 0., &[]),
                (2, 100., 0., &[]),
                (3, 100., 100., &[]),
                (4, 0., 100., &[]),
                (5, -200., 0., &[]),
                (6, 300., 100., &[]),
            ],
            &[
                (
                    10,
                    &[1, 2, 3, 4, 1],
                    &[("highway", "pedestrian"), ("area", "yes"), ("name", "Platz"), ("level", "0")],
                ),
                (11, &[5, 1], FOOT),
                (12, &[3, 6], FOOT),
            ],
        );
        let (g, diag): (&WalkGraph, Vec<_>) =
            (&b.graph, (0..b.graph.edges.len()).filter(|&e| b.graph.edges[e].flags & EF_AREA != 0).collect());
        assert!(
            diag.len() == 1
                && g.edges[diag[0]].kind == EdgeKind::Pedestrian
                && (g.edge_len_m(diag[0] as u32) - 141.4).abs() < 0.3
                && g.edge_name(diag[0] as u32) == "Platz"
                && g.osm_way(diag[0] as u32) == 10
                && (walk(g, (-200., 0.), (300., 100.), false).unwrap().dist_m - 541.4).abs() < 1.0
        );
        let b = world(
            &[
                (1, -1200., 0., &[]),
                (2, 1200., 0., &[]),
                (10, 0., 2., &[]),
                (11, 20., 2., &[]),
                (12, 20., 5., &[]),
                (13, 0., 5., &[]),
                (20, 10., 6., &[("highway", "bus_stop"), ("name", "Dorf"), ("local_ref", "B"), ("uic_ref", "8500001")]),
            ],
            &[
                (100, &[1, 2], &[("highway", "footway"), ("footway", "sidewalk")]),
                (
                    101,
                    &[10, 11, 12, 13, 10],
                    &[
                        ("public_transport", "platform"),
                        ("bus", "yes"),
                        ("ref", "A"),
                        ("name", "Dorf"),
                        ("ref:sloid", "ch:1:sloid:1:0:1"),
                    ],
                ),
            ],
        );
        let (g, p, n) = (
            &b.graph,
            b.extract.platforms.iter().find(|p| p.osm_type == 1).unwrap(),
            b.extract.platforms.iter().find(|p| p.osm_type == 0).unwrap(),
        );
        let side: f32 = g
            .edges
            .iter()
            .enumerate()
            .filter(|(_, e)| e.kind == EdgeKind::Sidewalk)
            .map(|(i, _)| g.edge_len_m(i as u32))
            .sum();
        assert!(
            (b.stats.stitched_components, b.stats.stitch_edges, stats::components(g).edges.len()) == (1, 2, 1)
                && (0..g.edges.len() as u32).filter(|&i| g.osm_way(i) == 0).all(|i| g.edge_len_m(i) < 2.5)
                && !at(g, 0., 0.).is_empty()
                && !at(g, 20., 0.).is_empty()
                && (p.kind, p.osm_id, p.refs.as_slice(), p.name.as_str(), p.sloid.as_str(), p.modes)
                    == (PlatformKind::PlatformWay, 101, &["A".into()][..], "Dorf", "ch:1:sloid:1:0:1", M_BUS)
                && p.edges.iter().filter(|&&e| g.edges[e as usize].flags & EF_AREA != 0).count() == 2
                && (n.kind, n.osm_id, n.refs.as_slice(), n.uic_ref, n.modes)
                    == (PlatformKind::PlatformNode, 20, &["B".into()][..], 8500001, M_BUS)
                && (side - 2400.).abs() < 1.0
                && (walk(g, (-1200., 0.), (10., 5.), false).unwrap().dist_m - 1210.).abs() < 8.0
        );
        let b = world(
            &[
                (1, 0., 0., &[]),
                (2, 500., 0., &[]),
                (3, 0., 300., &[]),
                (4, 40., 300., &[]),
                (5, 0., -50., &[]),
                (6, 500., -50., &[]),
            ],
            &[
                (10, &[1, 2], &[("highway", "secondary"), ("name", "Hauptstrasse")]),
                (11, &[3, 4], FOOT),
                (12, &[5, 6], &[("railway", "tram")]),
            ],
        );
        assert!(
            (b.graph.edges.len(), b.graph.edges[0].kind, b.stats.pruned_edges, b.stats.pruned_components)
                == (1, EdgeKind::RoadBusy, 1, 1)
                && b.extract.carriageways.iter().map(|c| c.kind).collect::<Vec<_>>()
                    == vec![CarriagewayKind::Road, CarriagewayKind::TramTrack]
                && b.extract.carriageway_names[b.extract.carriageways[0].name as usize] == "Hauptstrasse"
        );
    }
}
