//! OSM vehicle network (rails, tram tracks, bus roads, ferries, aerialways) and PTv2 route relations.

use anyhow::{Context, Result};
use kante_core::geo::{planar, LatLon};
use osmpbf::{BlobDecode, BlobReader, PrimitiveBlock, RelMemberType};
use rayon::prelude::*;
use rustc_hash::FxHashMap;
use std::path::PathBuf;

pub const MOTORWAY: u8 = 0;
pub const TRUNK: u8 = 1;
pub const PRIMARY: u8 = 2;
pub const SECONDARY: u8 = 3;
pub const TERTIARY: u8 = 4;
pub const UNCLASSIFIED: u8 = 5;
pub const RESIDENTIAL: u8 = 6;
pub const LIVING: u8 = 7;
pub const SERVICE: u8 = 8;
pub const BUSWAY: u8 = 9;
pub const TRACK: u8 = 10;
pub const RAIL: u8 = 11;
pub const NARROW: u8 = 12;
pub const LIGHT: u8 = 13;
pub const TRAM: u8 = 14;
pub const SUBWAY: u8 = 15;
pub const FUNI: u8 = 16;
pub const FERRY: u8 = 17;
pub const AERIAL: u8 = 18;
pub const NCLASS: usize = 19;

pub const F_FWD: u8 = 1;
pub const F_BWD: u8 = 2;
pub const F_FWD_WRONG: u8 = 4;
pub const F_BWD_WRONG: u8 = 8;
pub const F_PENAL: u8 = 16;

pub const RK_BUS: u8 = 1;
pub const RK_TRAM: u8 = 2;
pub const RK_TRAIN: u8 = 4;
pub const RK_SUBWAY: u8 = 8;
pub const RK_FERRY: u8 = 16;
pub const RK_FUNI: u8 = 32;
pub const RK_AERIAL: u8 = 64;

pub const NO_TRACK: u32 = u32::MAX;

pub fn route_kind(route: &str) -> u8 {
    match route {
        "bus" | "trolleybus" | "coach" | "share_taxi" | "minibus" => RK_BUS,
        "tram" => RK_TRAM, "train" => RK_TRAIN, "subway" | "light_rail" | "monorail" => RK_SUBWAY,
        "ferry" => RK_FERRY, "funicular" => RK_FUNI,
        "aerialway" | "gondola" | "cable_car" | "chair_lift" => RK_AERIAL, _ => 0,
    }
}
pub fn norm_ref(s: &str) -> String { s.chars().filter(|c| !c.is_whitespace() && *c != '-' && *c != '_').flat_map(char::to_uppercase).collect() }
pub fn norm_track(s: &str) -> String {
    let t = s.trim().trim_start_matches('0');
    let t = if t.is_empty() && !s.trim().is_empty() { "0" } else { t };
    t.chars().filter(|c| !c.is_whitespace()).flat_map(char::to_uppercase).collect()
}

pub struct RouteRel { pub id: i64, pub kind: u8, pub line_ref: String }

pub struct Net {
    pub node_xy: Vec<[f32; 2]>, pub ea: Vec<u32>, pub eb: Vec<u32>,
    pub e_len: Vec<f32>, pub e_class: Vec<u8>, pub e_flags: Vec<u8>, pub e_way: Vec<u32>, pub e_geom: Vec<u32>,
    pub pts: Vec<[f32; 2]>, pub adj_off: Vec<u32>, pub adj: Vec<u32>,
    pub way_track: Vec<u32>, pub tracks: Vec<String>, pub way_kinds: Vec<u8>,
    pub rels: Vec<RouteRel>, pub rel_mem_off: Vec<u32>, pub rel_mem: Vec<u32>,
    pub way_rel_off: Vec<u32>, pub way_rel: Vec<(u32, u32)>, pub grid: Grid,
}

/// Segments indexed by 100 m cells.
pub struct Grid { pub x0: f32, pub y0: f32, pub cell: f32, pub nx: usize, pub ny: usize, pub off: Vec<u32>, pub items: Vec<(u32, u32)> }

impl Grid {
    pub fn build(ne: usize, e_geom: &[u32], pts: &[[f32; 2]]) -> Grid {
        let cell = 100.0;
        if ne == 0 || pts.is_empty() { return Grid { x0: 0.0, y0: 0.0, cell, nx: 0, ny: 0, off: vec![0], items: Vec::new() }; }
        let (mut x0, mut y0, mut x1, mut y1) = (f32::MAX, f32::MAX, f32::MIN, f32::MIN);
        for p in pts { (x0, y0, x1, y1) = (x0.min(p[0]), y0.min(p[1]), x1.max(p[0]), y1.max(p[1])); }
        let (nx, ny) = (((x1 - x0) / cell) as usize + 1, ((y1 - y0) / cell) as usize + 1);
        let ncells = nx * ny;
        let each = |f: &mut dyn FnMut(usize, u32, u32)| {
            let cx = |x: f32| (((x - x0) / cell).floor().max(0.0) as usize).min(nx - 1);
            let cy = |y: f32| (((y - y0) / cell).floor().max(0.0) as usize).min(ny - 1);
            for e in 0..ne {
                for (s, w) in pts[e_geom[e] as usize..e_geom[e + 1] as usize].windows(2).enumerate() {
                    for y in cy(w[0][1].min(w[1][1]))..=cy(w[0][1].max(w[1][1])) {
                        for x in cx(w[0][0].min(w[1][0]))..=cx(w[0][0].max(w[1][0])) { f(y * nx + x, e as u32, s as u32); }
                    }
                }
            }
        };
        let mut off = vec![0u32; ncells + 1];
        each(&mut |c, _, _| off[c + 1] += 1);
        for i in 0..ncells { off[i + 1] = off[i + 1].checked_add(off[i]).expect("shapes grid items exceed u32::MAX"); }
        let mut items = vec![(0u32, 0u32); off[ncells] as usize];
        each(&mut |c, e, s| {
            items[off[c] as usize] = (e, s);
            off[c] += 1;
        });
        off.copy_within(0..ncells, 1);
        off[0] = 0;
        Grid { x0, y0, cell, nx, ny, off, items }
    }
    #[inline] pub fn cx(&self, x: f32) -> usize { (((x - self.x0) / self.cell).floor().max(0.0) as usize).min(self.nx - 1) }
    #[inline] pub fn cy(&self, y: f32) -> usize { (((y - self.y0) / self.cell).floor().max(0.0) as usize).min(self.ny - 1) }
    pub fn around(&self, p: [f32; 2], r: f32, mut f: impl FnMut(u32, u32)) {
        if self.nx == 0 { return; }
        for y in self.cy(p[1] - r)..=self.cy(p[1] + r) {
            for x in self.cx(p[0] - r)..=self.cx(p[0] + r) {
                let c = y * self.nx + x;
                for &(e, s) in &self.items[self.off[c] as usize..self.off[c + 1] as usize] { f(e, s); }
            }
        }
    }
}

#[inline] pub fn project(p: [f32; 2], a: [f32; 2], b: [f32; 2]) -> (f32, f32) {
    let (t, _, d) = planar::project(p.into(), a.into(), b.into());
    (d, t)
}
#[inline] pub fn dist(a: [f32; 2], b: [f32; 2]) -> f32 { planar::dist(a.into(), b.into()) }
pub fn xy(p: &LatLon) -> [f32; 2] {
    let (x, y) = p.xy();
    [x, y]
}

impl Net {
    pub fn n_edges(&self) -> usize { self.ea.len() }
    #[inline] pub fn geom(&self, e: usize) -> &[[f32; 2]] { &self.pts[self.e_geom[e] as usize..self.e_geom[e + 1] as usize] }
    #[inline] pub fn leaving(&self, n: u32) -> &[u32] { &self.adj[self.adj_off[n as usize] as usize..self.adj_off[n as usize + 1] as usize] }
    #[inline] pub fn de_nodes(&self, de: u32) -> (u32, u32) {
        let e = (de >> 1) as usize;
        if de & 1 == 0 { (self.ea[e], self.eb[e]) } else { (self.eb[e], self.ea[e]) }
    }
    pub fn de_heading(&self, de: u32, at_end: bool) -> [f32; 2] {
        let g = self.geom((de >> 1) as usize);
        let n = g.len();
        let end = if (de & 1 == 0) == at_end { n - 1 } else { 0 };
        let other = |k: usize| if end == 0 { k } else { n - 1 - k };
        let k = (1..n).find(|&k| g[other(k)] != g[end]).unwrap_or(1);
        let (p, q) = if at_end { (g[other(k)], g[end]) } else { (g[end], g[other(k)]) };
        let (dx, dy) = (q[0] - p[0], q[1] - p[1]);
        let l = (dx * dx + dy * dy).sqrt().max(1e-6);
        [dx / l, dy / l]
    }
    pub fn offset_of(&self, e: usize, seg: usize, t: f32) -> f32 {
        let g = self.geom(e);
        (0..seg).map(|k| dist(g[k], g[k + 1])).sum::<f32>() + t * dist(g[seg], g[seg + 1])
    }
    pub fn cut(&self, e: usize, from: f32, to: f32, out: &mut Vec<[f32; 2]>) {
        let g = self.geom(e);
        let point_at = |m: f32| -> [f32; 2] {
            let mut acc = 0.0;
            for k in 0..g.len() - 1 {
                let l = dist(g[k], g[k + 1]);
                if acc + l >= m || k == g.len() - 2 {
                    let t = if l > 0.0 { ((m - acc) / l).clamp(0.0, 1.0) } else { 0.0 };
                    return [g[k][0] + t * (g[k + 1][0] - g[k][0]), g[k][1] + t * (g[k + 1][1] - g[k][1])];
                }
                acc += l;
            }
            g[g.len() - 1]
        };
        let (lo, hi) = (from.min(to), from.max(to));
        let (mut part, mut acc) = (vec![point_at(lo)], 0.0);
        for k in 0..g.len() - 1 {
            acc += dist(g[k], g[k + 1]);
            if acc > lo && acc < hi && k + 1 < g.len() - 1 { part.push(g[k + 1]); }
        }
        part.push(point_at(hi));
        if from > to { part.reverse(); }
        out.extend(part);
    }
}
fn for_each_block<T: Send>(pbfs: &[PathBuf], f: impl Fn(&PrimitiveBlock) -> Option<T> + Sync + Send) -> Result<Vec<Vec<T>>> {
    pbfs.iter().map(|pbf| {
        let reader = BlobReader::from_path(pbf).with_context(|| format!("open {}", pbf.display()))?;
        let res: Result<Vec<Option<T>>> = reader.par_bridge().map(|b| Ok(match b?.decode()? { BlobDecode::OsmData(blk) => f(&blk), _ => None })).collect();
        Ok(res?.into_iter().flatten().collect())
    }).collect()
}
struct RelRaw { id: i64, kind: u8, line_ref: String, ways: Vec<i64> }
struct WayRec { id: i64, class: u8, flags: u8, track: String, refs: Vec<i64> }

mod way_tags {
    kante_core::osm_tags! {
        pub struct WayTags<'a> {
            highway: "highway", railway: "railway", route: "route", aerialway: "aerialway", oneway: "oneway",
            junction: "junction", access: "access", vehicle: "vehicle", motor_vehicle: "motor_vehicle",
            bus: "bus", psv: "psv", service: "service", track: "railway:track_ref", area: "area",
            r_oneway: "railway:oneway", t_oneway: "oneway:tram", constr: "construction", c_rail: "construction:railway",
            ow_bus: "oneway:bus", ow_psv: "oneway:psv", bw: "busway", bw_l: "busway:left", bw_r: "busway:right", bw_b: "busway:both",
            lb_b: "lanes:bus:backward", lp_b: "lanes:psv:backward", bb: "bus:backward", pb: "psv:backward",
        }
    }
}
pub(crate) fn classify<'a>(tags: impl Iterator<Item = (&'a str, &'a str)>, kinds: u8) -> (Vec<(u8, u8)>, String) {
    let t = way_tags::WayTags::collect(tags);
    let (mut out, both) = (Vec::new(), F_FWD | F_BWD);
    if t.area == "yes" { return (out, String::new()); }
    let construction = if !t.c_rail.is_empty() { t.c_rail } else { t.constr };
    let (railway, rebuilt) = if t.railway == "construction" && !construction.is_empty() { (construction, true) } else { (t.railway, false) };
    let rail_class = match railway {
        "rail" => Some(RAIL), "narrow_gauge" => Some(NARROW), "light_rail" | "monorail" => Some(LIGHT),
        "tram" => Some(TRAM), "subway" => Some(SUBWAY), "funicular" => Some(FUNI), _ => None,
    };
    if let Some(c) = rail_class {
        let mut f = both | if matches!(t.service, "yard" | "siding" | "spur") || rebuilt { F_PENAL } else { 0 };
        if c == TRAM {
            let tw = [t.t_oneway, t.r_oneway, t.oneway].into_iter().find(|s| !s.is_empty()).unwrap_or("");
            match tw { "yes" | "true" | "1" => f |= F_BWD_WRONG, "-1" | "reverse" => f |= F_FWD_WRONG, _ => {} }
        }
        out.push((c, f));
    }
    if t.route == "ferry" { out.push((FERRY, both)); }
    if matches!(t.aerialway, "cable_car" | "gondola" | "mixed_lift" | "chair_lift" | "funicular") { out.push((AERIAL, both)); }
    let yes = |v: &str| matches!(v, "yes" | "designated" | "official" | "permissive");
    let bus_ok = yes(t.bus) || yes(t.psv) || kinds & RK_BUS != 0;
    let road_class = match t.highway {
        "motorway" | "motorway_link" => Some(MOTORWAY), "trunk" | "trunk_link" => Some(TRUNK), "primary" | "primary_link" => Some(PRIMARY),
        "secondary" | "secondary_link" => Some(SECONDARY), "tertiary" | "tertiary_link" => Some(TERTIARY), "unclassified" | "road" => Some(UNCLASSIFIED),
        "residential" => Some(RESIDENTIAL), "living_street" => Some(LIVING), "service" => Some(SERVICE), "busway" | "bus_guideway" => Some(BUSWAY),
        "pedestrian" if bus_ok => Some(LIVING), "track" | "path" | "footway" | "cycleway" if bus_ok => Some(TRACK), _ => None,
    };
    if let Some(c) = road_class {
        let no = |v: &str| matches!(v, "no" | "private");
        let restricted = !bus_ok && (no(t.access) || no(t.vehicle) || no(t.motor_vehicle) || t.bus == "no");
        let aisle = c == SERVICE && matches!(t.service, "parking_aisle" | "driveway" | "drive-through");
        let roundabout = matches!(t.junction, "roundabout" | "circular");
        let contra = t.ow_bus == "no" || t.ow_psv == "no" || !t.lb_b.is_empty() || !t.lp_b.is_empty()
            || [t.bw, t.bw_l, t.bw_r, t.bw_b].iter().any(|&v| matches!(v, "opposite_lane" | "opposite"))
            || [t.bb, t.pb].iter().any(|&v| matches!(v, "yes" | "designated"));
        let dir = match t.oneway { "yes" | "true" | "1" => 1, "-1" | "reverse" => -1, "no" | "false" | "0" => 0, _ => i32::from(t.highway == "motorway" || roundabout) };
        let strict = c == MOTORWAY || roundabout;
        let mut f = match (dir, contra && !strict, strict) {
            (0, _, _) | (_, true, _) => both, (1, _, true) => F_FWD, (1, _, false) => both | F_BWD_WRONG,
            (_, _, true) => F_BWD, (_, _, false) => both | F_FWD_WRONG,
        };
        if restricted || aisle { f |= F_PENAL; }
        out.push((c, f));
    }
    let track = if rail_class.is_some() { norm_track(t.track.split(';').next().unwrap_or("")) } else { String::new() };
    (out, track)
}
fn first_file_ways(mut v: Vec<(usize, WayRec)>) -> Vec<WayRec> {
    v.sort_unstable_by(|a, b| a.1.id.cmp(&b.1.id).then(a.0.cmp(&b.0)).then(a.1.class.cmp(&b.1.class)));
    let (mut out, mut first) = (Vec::with_capacity(v.len()), (i64::MIN, 0usize));
    for (f, w) in v {
        if w.id != first.0 { first = (w.id, f); }
        else if f != first.1 || out.last().is_some_and(|l: &WayRec| l.class == w.class) { continue; }
        out.push(w);
    }
    out
}
fn first_file_pos(n: usize, found: impl IntoIterator<Item = (u32, [f32; 2])>) -> Vec<[f32; 2]> {
    let mut pos = vec![[f32::NAN; 2]; n];
    for (i, p) in found { if pos[i as usize][0].is_nan() { pos[i as usize] = p; } }
    pos
}
fn assemble_net(pos: &[[f32; 2]], ways: &[(u8, u8, String, Vec<u32>)], rels: Vec<(RouteRel, Vec<u32>)>) -> Result<Net> {
    let mut uses = vec![0u8; pos.len()];
    for (_, _, _, wi) in ways {
        for &i in wi { uses[i as usize] = uses[i as usize].saturating_add(1); }
        uses[wi[0] as usize] = uses[wi[0] as usize].saturating_add(1);
        uses[*wi.last().unwrap() as usize] = uses[*wi.last().unwrap() as usize].saturating_add(1);
    }
    let (mut node_of, mut node_xy) = (vec![u32::MAX; pos.len()], Vec::new());
    let (mut ea, mut eb, mut e_len, mut e_class, mut e_flags, mut e_way, mut e_geom, mut pts) = (Vec::new(), Vec::new(), Vec::new(), Vec::new(), Vec::new(), Vec::new(), vec![0u32], Vec::new());
    let (mut tracks, mut track_ix, mut way_track) = (Vec::new(), FxHashMap::default(), Vec::with_capacity(ways.len()));
    for (_, _, tr, _) in ways {
        way_track.push(if tr.is_empty() { NO_TRACK } else {
            *track_ix.entry(tr.as_str()).or_insert_with(|| {
                tracks.push(tr.clone());
                tracks.len() as u32 - 1
            })
        });
    }
    let mut emit = |s: u32, t: u32, len: f32, class: u8, flags: u8, wn: u32, chain: &[[f32; 2]]| -> Result<()> {
        let mut junc = |i: u32| {
            if node_of[i as usize] == u32::MAX {
                node_of[i as usize] = node_xy.len() as u32;
                node_xy.push(pos[i as usize]);
            }
            node_of[i as usize]
        };
        ea.push(junc(s));
        eb.push(junc(t));
        e_len.push(len);
        e_class.push(class);
        e_flags.push(flags);
        e_way.push(wn);
        pts.extend_from_slice(chain);
        e_geom.push(u32::try_from(pts.len()).context("shapes geometry points exceed u32::MAX")?);
        Ok(())
    };
    for (wn, (class, flags, _, wi)) in ways.iter().enumerate() {
        let (mut start, mut chain, mut len) = (None, Vec::new(), 0.0f32);
        for (k, &i) in wi.iter().enumerate() {
            let p = pos[i as usize];
            if p[0].is_nan() {
                if let (Some(s), true) = (start, chain.len() >= 2) { emit(s, wi[k - 1], len, *class, *flags, wn as u32, &chain)?; }
                (start, len) = (None, 0.0);
                chain.clear();
                continue;
            }
            if let Some(&q) = chain.last() { len += dist(q, p); }
            start.get_or_insert(i);
            chain.push(p);
            if chain.len() >= 2 && (uses[i as usize] >= 2 || k + 1 == wi.len()) {
                let s = start.unwrap();
                if s != i || len > 0.0 { emit(s, i, len.max(0.01), *class, *flags, wn as u32, &chain)?; }
                (start, len) = (Some(i), 0.0);
                chain.clear();
                chain.push(p);
            }
        }
    }
    let (ne, nn, nw) = (ea.len(), node_xy.len(), ways.len());
    anyhow::ensure!(ne < (u32::MAX / 2) as usize && nn < u32::MAX as usize && pts.len() <= u32::MAX as usize, "shapes network exceeds u32 limits");
    let mut adj_off = vec![0u32; nn + 1];
    for e in 0..ne {
        adj_off[ea[e] as usize + 1] += 1;
        adj_off[eb[e] as usize + 1] += 1;
    }
    for i in 0..nn { adj_off[i + 1] += adj_off[i]; }
    let (mut fill, mut adj) = (adj_off.clone(), vec![0u32; 2 * ne]);
    for e in 0..ne {
        let (a, b) = (ea[e] as usize, eb[e] as usize);
        (adj[fill[a] as usize], fill[a]) = ((e as u32) << 1, fill[a] + 1);
        (adj[fill[b] as usize], fill[b]) = ((e as u32) << 1 | 1, fill[b] + 1);
    }
    let (mut out_rels, mut rel_mem_off, mut rel_mem) = (Vec::with_capacity(rels.len()), vec![0u32], Vec::new());
    let (mut way_kinds, mut way_rel_off) = (vec![0u8; nw], vec![0u32; nw + 1]);
    for (r, members) in rels {
        for &w in &members {
            way_kinds[w as usize] |= r.kind;
            way_rel_off[w as usize + 1] += 1;
        }
        rel_mem.extend(members);
        rel_mem_off.push(u32::try_from(rel_mem.len()).context("shapes rel_mem exceeds u32::MAX")?);
        out_rels.push(r);
    }
    for i in 0..nw { way_rel_off[i + 1] = way_rel_off[i + 1].checked_add(way_rel_off[i]).context("shapes way_rel exceeds u32::MAX")?; }
    let (mut fill, mut way_rel) = (way_rel_off.clone(), vec![(0u32, 0u32); way_rel_off[nw] as usize]);
    for ri in 0..out_rels.len() {
        for (p, &w) in rel_mem[rel_mem_off[ri] as usize..rel_mem_off[ri + 1] as usize].iter().enumerate() {
            (way_rel[fill[w as usize] as usize], fill[w as usize]) = ((ri as u32, p as u32), fill[w as usize] + 1);
        }
    }
    let grid = Grid::build(ne, &e_geom, &pts);
    Ok(Net { node_xy, ea, eb, e_len, e_class, e_flags, e_way, e_geom, pts, adj_off, adj, way_track, tracks, way_kinds, rels: out_rels, rel_mem_off, rel_mem, way_rel_off, way_rel, grid })
}

pub fn load(pbfs: &[PathBuf]) -> Result<Net> {
    let t0 = std::time::Instant::now();
    let mut rels: Vec<RelRaw> = for_each_block(pbfs, |block| {
        let mut v = Vec::new();
        for g in block.groups() {
            for r in g.relations() {
                let (mut ty, mut route, mut rf) = ("", "", "");
                for (k, val) in r.tags() { match k { "type" => ty = val, "route" => route = val, "ref" => rf = val, _ => {} } }
                let kind = if ty == "route" { route_kind(route) } else { 0 };
                if kind == 0 { continue; }
                let ways: Vec<i64> = r.members().filter(|m| m.member_type == RelMemberType::Way && !m.role().unwrap_or("").starts_with("platform")).map(|m| m.member_id).collect();
                if !ways.is_empty() { v.push(RelRaw { id: r.id(), kind, line_ref: norm_ref(rf), ways }); }
            }
        }
        (!v.is_empty()).then_some(v)
    })?.into_iter().flatten().flatten().collect();
    rels.sort_by_key(|r| r.id);
    rels.dedup_by_key(|r| r.id);
    let mut member_kinds: Vec<(i64, u8)> = rels.iter().flat_map(|r| r.ways.iter().map(move |&w| (w, r.kind))).collect();
    member_kinds.sort_unstable();
    member_kinds.dedup();
    let kinds_of = |id: i64| -> u8 {
        let i = member_kinds.partition_point(|x| x.0 < id);
        member_kinds[i..].iter().take_while(|x| x.0 == id).fold(0, |a, x| a | x.1)
    };
    eprintln!("   {} route relations ({:.1}s)", rels.len(), t0.elapsed().as_secs_f32());
    let ways = for_each_block(pbfs, |block| {
        let mut v = Vec::new();
        for g in block.groups() {
            for w in g.ways() {
                let (cls, track) = classify(w.tags(), kinds_of(w.id()));
                if cls.is_empty() { continue; }
                let refs: Vec<i64> = w.refs().collect();
                if refs.len() < 2 { continue; }
                for (class, flags) in cls { v.push(WayRec { id: w.id(), class, flags, track: track.clone(), refs: refs.clone() }); }
            }
        }
        (!v.is_empty()).then_some(v)
    })?;
    let ways = first_file_ways(ways.into_iter().enumerate().flat_map(|(f, file)| file.into_iter().flatten().map(move |w| (f, w))).collect());
    drop(member_kinds);
    anyhow::ensure!(ways.len() < u32::MAX as usize, "shapes network has {} ways, exceeding u32::MAX", ways.len());
    eprintln!("   {} way records ({:.1}s)", ways.len(), t0.elapsed().as_secs_f32());
    let mut ids: Vec<i64> = ways.iter().flat_map(|w| w.refs.iter().copied()).collect();
    ids.par_sort_unstable();
    ids.dedup();
    let n = ids.len();
    anyhow::ensure!(n < u32::MAX as usize, "shapes network has {n} unique OSM nodes, exceeding u32::MAX");
    let ids_ref = &ids;
    let found = for_each_block(pbfs, |block| {
        let mut v = Vec::new();
        for g in block.groups() {
            for nd in g.dense_nodes() { if let Ok(i) = ids_ref.binary_search(&nd.id()) { v.push((i as u32, xy(&LatLon::from_deg(nd.lat(), nd.lon())))); } }
            for nd in g.nodes() { if let Ok(i) = ids_ref.binary_search(&nd.id()) { v.push((i as u32, xy(&LatLon::from_deg(nd.lat(), nd.lon())))); } }
        }
        (!v.is_empty()).then_some(v)
    })?;
    let pos = first_file_pos(n, found.into_iter().flatten().flatten());
    eprintln!("   {} nodes ({:.1}s)", n, t0.elapsed().as_secs_f32());
    let way_ids: Vec<i64> = ways.iter().map(|w| w.id).collect();
    let norm_ways: Vec<_> = ways.into_par_iter().map(|w| (w.class, w.flags, w.track, w.refs.iter().map(|r| ids.binary_search(r).unwrap() as u32).collect())).collect();
    drop(ids);
    let norm_rels: Vec<_> = rels.into_iter().map(|r| {
        let mut mem = Vec::new();
        for w in r.ways {
            let i = way_ids.partition_point(|&x| x < w);
            for (j, &wid) in way_ids[i..].iter().enumerate() {
                if wid != w { break; }
                mem.push((i + j) as u32);
            }
        }
        (RouteRel { id: r.id, kind: r.kind, line_ref: r.line_ref }, mem)
    }).collect();
    let net = assemble_net(&pos, &norm_ways, norm_rels)?;
    eprintln!("   network: {} junctions, {} edges, {} points, {} route relations; {:.1}s", net.node_xy.len(), net.ea.len(), net.pts.len(), net.rels.len(), t0.elapsed().as_secs_f32());
    Ok(net)
}

#[cfg(test)]
pub fn from_parts(points: &[[f32; 2]], ways: &[(u8, u8, &str, Vec<usize>)], rels: &[(u8, &str, Vec<usize>)]) -> Net {
    let norm_ways: Vec<_> = ways.iter().map(|(c, f, tr, idx)| (*c, *f, norm_track(tr), idx.iter().map(|&i| i as u32).collect())).collect();
    let norm_rels: Vec<_> = rels.iter().enumerate().map(|(ri, (k, rf, ws))| (RouteRel { id: ri as i64 + 1, kind: *k, line_ref: norm_ref(rf) }, ws.iter().map(|&w| w as u32).collect())).collect();
    assemble_net(points, &norm_ways, norm_rels).unwrap()
}

#[cfg(test)]
mod first_file_tests {
    use super::*;

    #[test]
    fn ways_and_nodes_from_the_first_file() {
        let way = |id, class, refs: &[i64]| WayRec { id, class, flags: 0, track: String::new(), refs: refs.to_vec() };
        let recs = || vec![(1, way(10, 1, &[1, 2])), (1, way(10, 2, &[1, 2])), (1, way(5, 1, &[2, 4])), (0, way(10, 1, &[1, 2, 3])), (0, way(10, 1, &[1, 2, 3])), (0, way(7, 3, &[3, 5]))];
        let got = |v: Vec<(usize, WayRec)>| first_file_ways(v).into_iter().map(|w| (w.id, w.class, w.refs)).collect::<Vec<_>>();
        let want = vec![(5, 1, vec![2, 4]), (7, 3, vec![3, 5]), (10, 1, vec![1, 2, 3])];
        assert_eq!(got(recs()), want);
        let mut r = recs();
        r.reverse();
        assert_eq!(got(r), want);
        let pos = first_file_pos(3, [(1, [1.0, 1.0]), (2, [2.0, 2.0]), (1, [9.0, 9.0])]);
        assert!(pos[1] == [1.0, 1.0] && pos[2] == [2.0, 2.0] && pos[0][0].is_nan());
    }
}
