//! The network vehicles run on, from OpenStreetMap: rails, tram tracks, roads buses may use, ferry lines and
//! aerialways, joined at their junctions, with the public transport route relations (PTv2: `type=route`,
//! `route=bus|tram|train|…`, `ref`=the line) whose ways they are.
//!
//! An edge is a piece of one way between two junctions (a node more than one way uses, or a way's end), with its
//! polyline. Coordinates are WGS84 ([`LatLon`]); distances and headings are measured in true local metres
//! ([`LatLon::dist_m`], [`LocalFrame`]), and the spatial grid uses conformal cells ([`conformal`]). Only the build
//! uses this: the server loads the finished paths ([`crate::Shapes`]), not the network.

use anyhow::{bail, Context, Result};
use kante_core::flat::{Arr, Strs};
use kante_core::geo::grid::{raster_seg, TiledGrid};
use kante_core::geo::{conformal, LatLon};
#[cfg(test)]
use kante_core::geo::LocalFrame;
use osmpbf::{BlobDecode, BlobReader, PrimitiveBlock, RelMemberType};
use rayon::prelude::*;
use rustc_hash::FxHashMap;
use serde::{Deserialize, Serialize};
use std::path::{Path, PathBuf};

/// Schema of the cached shapes network (`shapes-net.bin`), built from OSM PBFs once per map update
/// and read in place on timetable updates without reopening any PBF file.
pub const SHAPES_NET_SCHEMA: &str = "shapes-net-v1";

// Way classes.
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

// Edge flags. "Forward" is from node a to node b.
pub const F_FWD: u8 = 1;
pub const F_BWD: u8 = 2;
/// Allowed, but against a one-way: costs extra.
pub const F_FWD_WRONG: u8 = 4;
pub const F_BWD_WRONG: u8 = 8;
/// A restricted road, a parking aisle, a siding or yard track: costs extra.
pub const F_PENAL: u8 = 16;

// Kinds of route relation (bits).
pub const RK_BUS: u8 = 1;
pub const RK_TRAM: u8 = 2;
pub const RK_TRAIN: u8 = 4;
pub const RK_SUBWAY: u8 = 8;
pub const RK_FERRY: u8 = 16;
pub const RK_FUNI: u8 = 32;
pub const RK_AERIAL: u8 = 64;

pub fn route_kind(route: &str) -> u8 {
    match route {
        "bus" | "trolleybus" | "coach" | "share_taxi" | "minibus" => RK_BUS,
        "tram" => RK_TRAM,
        "train" => RK_TRAIN,
        "subway" | "light_rail" | "monorail" => RK_SUBWAY,
        "ferry" => RK_FERRY,
        "funicular" => RK_FUNI,
        "aerialway" | "gondola" | "cable_car" | "chair_lift" => RK_AERIAL,
        _ => 0,
    }
}

/// A line name as a route relation's `ref` or the timetable writes it, compared without spaces, dashes and case:
/// "IC 1" = "IC1", "S 3" = "s3".
pub fn norm_ref(s: &str) -> String {
    s.chars().filter(|c| !c.is_whitespace() && *c != '-' && *c != '_').flat_map(|c| c.to_uppercase()).collect()
}

/// A platform number as `railway:track_ref` or a stop's label writes it: "07" = "7", "3a" = "3A".
pub fn norm_track(s: &str) -> String {
    let t = s.trim().trim_start_matches('0');
    let t = if t.is_empty() && !s.trim().is_empty() { "0" } else { t };
    t.chars().filter(|c| !c.is_whitespace()).flat_map(|c| c.to_uppercase()).collect()
}

pub const NO_TRACK: u32 = u32::MAX;

#[derive(Serialize, Deserialize)]
pub struct Net {
    /// Content fingerprint of this network (ties cached shapes to this map).
    pub fp: u64,
    /// Junction positions, WGS84.
    pub node_pos: Arr<LatLon>,
    pub ea: Arr<u32>,
    pub eb: Arr<u32>,
    /// True metres.
    pub e_len: Arr<f32>,
    pub e_class: Arr<u8>,
    pub e_flags: Arr<u8>,
    /// The way record the edge is a piece of.
    pub e_way: Arr<u32>,
    /// Edge `e`'s polyline is `pts[e_geom[e]..e_geom[e + 1]]`, from `ea` to `eb`.
    pub e_geom: Arr<u32>,
    pub pts: Arr<LatLon>,
    /// Directed edges (`e * 2 + dir`, dir 0 = from a to b) leaving each node.
    pub adj_off: Arr<u32>,
    pub adj: Arr<u32>,
    /// Per way record: index into `tracks` of its `railway:track_ref`, or [`NO_TRACK`].
    pub way_track: Arr<u32>,
    pub tracks: Strs,
    /// Per way record: the kinds of route relation it is a member of.
    pub way_kinds: Arr<u8>,
    /// Per route relation: OSM id, kind bitmask (`RK_*`), normalised line ref.
    pub rel_id: Arr<i64>,
    pub rel_kind: Arr<u8>,
    pub rel_ref: Strs,
    /// Relation `r`'s member ways, in member order: `rel_mem[rel_mem_off[r]..rel_mem_off[r + 1]]` (way records).
    pub rel_mem_off: Arr<u32>,
    pub rel_mem: Arr<u32>,
    /// Per way record: `[relation, position in its member list]`, `way_rel[way_rel_off[w]..way_rel_off[w + 1]]`.
    pub way_rel_off: Arr<u32>,
    pub way_rel: Arr<[u32; 2]>,
    pub grid: Grid,
}

/// Saves a [`Net`] to `shapes-net.bin` (flat arrays read in place).
pub fn save(path: &Path, net: &Net) -> Result<()> {
    kante_core::io::save(path, SHAPES_NET_SCHEMA, net)
}

/// Loads a cached [`Net`] from `shapes-net.bin`, mapping its arrays in place.
pub fn load_cache(path: &Path) -> Result<Net> {
    kante_core::io::load(path, SHAPES_NET_SCHEMA)
}

#[allow(clippy::too_many_arguments)]
fn net_fingerprint(
    node_pos: &[LatLon],
    ea: &[u32],
    eb: &[u32],
    e_class: &[u8],
    e_flags: &[u8],
    e_way: &[u32],
    e_geom: &[u32],
    pts: &[LatLon],
    way_track: &[u32],
    tracks: &Strs,
    rel_id: &[i64],
    rel_kind: &[u8],
    rel_ref: &Strs,
    rel_mem_off: &[u32],
    rel_mem: &[u32],
) -> u64 {
    let mut h = kante_core::hash::Hasher128::new(0x5348_4150);
    h.u64(node_pos.len() as u64);
    h.u64(ea.len() as u64);
    h.u64(pts.len() as u64);
    h.u64(way_track.len() as u64);
    h.u64(rel_id.len() as u64);
    h.u64(rel_mem.len() as u64);
    for (i, (&a, &b)) in ea.iter().zip(eb).enumerate() {
        h.u64(((a as u64) << 32) | b as u64);
        h.u64(((e_way[i] as u64) << 16) | ((e_class[i] as u64) << 8) | e_flags[i] as u64);
    }
    for &o in e_geom {
        h.u32(o);
    }
    for p in pts {
        h.u64(((p.lat as u32 as u64) << 32) | p.lon as u32 as u64);
    }
    for &t in way_track {
        h.u32(t);
    }
    h.u64(tracks.len() as u64);
    for i in 0..tracks.len() {
        h.str(&tracks[i]);
    }
    for (i, &id) in rel_id.iter().enumerate() {
        h.u64(id as u64);
        h.u64(rel_kind[i] as u64);
    }
    h.u64(rel_ref.len() as u64);
    for i in 0..rel_ref.len() {
        h.str(&rel_ref[i]);
    }
    for &o in rel_mem_off {
        h.u32(o);
    }
    for &m in rel_mem {
        h.u32(m);
    }
    let [lo, hi] = h.finish();
    lo ^ hi
}

/// Fixed cell size for the shapes spatial grid (100 conformal metres, `8 × 8` tiles = 800 m).
const GRID_CELL_M: f64 = 100.0;
const GRID_EPS: f64 = 0.2;

/// Segments by fixed 100 conformal-metre cells in a sparse two-level [`TiledGrid`].
/// Only populated `8 × 8` tiles are stored, so the grid does not grow dense with the bounding box.
#[derive(serde::Serialize, serde::Deserialize)]
pub struct Grid {
    pub tiled: TiledGrid<[u32; 2]>,
}

impl Grid {
    pub fn build(ne: usize, e_geom: &[u32], pts: &[LatLon]) -> Grid {
        if ne == 0 || pts.is_empty() {
            return Grid { tiled: TiledGrid::empty(GRID_CELL_M) };
        }
        const CHUNK: usize = 4096;
        let chunks: Vec<Vec<(u64, [u32; 2])>> = (0..ne)
            .into_par_iter()
            .chunks(CHUNK)
            .map(|es| {
                let mut out: Vec<(u64, [u32; 2])> = Vec::with_capacity(es.len() * 3);
                let mut tmp: Vec<u64> = Vec::new();
                for e in es {
                    let g = &pts[e_geom[e] as usize..e_geom[e + 1] as usize];
                    for s in 0..g.len().saturating_sub(1) {
                        tmp.clear();
                        raster_seg(GRID_CELL_M, GRID_EPS, g[s], g[s + 1], &mut tmp);
                        tmp.sort_unstable();
                        tmp.dedup();
                        out.extend(tmp.iter().map(|&k| (k, [e as u32, s as u32])));
                    }
                }
                out
            })
            .collect();
        let total: usize = chunks.iter().map(Vec::len).sum();
        let mut entries: Vec<(u64, [u32; 2])> = Vec::with_capacity(total);
        for ch in chunks {
            entries.extend(ch);
        }
        entries.par_sort_unstable();
        Grid { tiled: TiledGrid::from_sorted_packed(GRID_CELL_M, entries) }
    }

    /// Every (edge, segment) in the cells around `p` within `r` true metres (a segment may come more than once).
    pub fn around(&self, p: LatLon, r: f32, mut f: impl FnMut(u32, u32)) {
        if self.tiled.is_empty() {
            return;
        }
        let (px, py) = conformal::xy(p);
        let rc = conformal::radius_bound(p, r as f64) + 1.0;
        self.tiled.for_box(px - rc, py - rc, px + rc, py + rc, |[e, s]| f(e, s));
    }
}

#[inline]
pub fn dist(a: LatLon, b: LatLon) -> f32 {
    a.dist_m(&b)
}

impl Net {
    pub fn n_edges(&self) -> usize {
        self.ea.len()
    }
    #[inline]
    pub fn geom(&self, e: usize) -> &[LatLon] {
        &self.pts[self.e_geom[e] as usize..self.e_geom[e + 1] as usize]
    }
    #[inline]
    pub fn leaving(&self, n: u32) -> &[u32] {
        &self.adj[self.adj_off[n as usize] as usize..self.adj_off[n as usize + 1] as usize]
    }
    /// Directed edge `de`'s start and end node.
    #[inline]
    pub fn de_nodes(&self, de: u32) -> (u32, u32) {
        let e = (de >> 1) as usize;
        if de & 1 == 0 {
            (self.ea[e], self.eb[e])
        } else {
            (self.eb[e], self.ea[e])
        }
    }
    /// The direction (unit vector in local east/north metres) a vehicle on directed edge `de` leaves its start / reaches its end with.
    pub fn de_heading(&self, de: u32, at_end: bool) -> [f32; 2] {
        let g = self.geom((de >> 1) as usize);
        let fwd = de & 1 == 0;
        let end = if fwd == at_end { g.len() - 1 } else { 0 };
        let cos_lat = g[end].lat_deg().to_radians().cos();
        self.de_heading_cos(de, at_end, cos_lat)
    }
    /// Same as [`Self::de_heading`], reusing a precomputed `cos(lat_rad)` at the junction end.
    #[inline]
    pub fn de_heading_cos(&self, de: u32, at_end: bool, cos_lat: f64) -> [f32; 2] {
        let g = self.geom((de >> 1) as usize);
        let n = g.len();
        let fwd = de & 1 == 0;
        // the segment at the asked end, as driven, past repeated points (none left: the end points, heading [0, 0])
        let end = if fwd == at_end { n - 1 } else { 0 };
        let other = |k: usize| if end == 0 { k } else { n - 1 - k };
        let k = (1..n).find(|&k| g[other(k)] != g[end]).unwrap_or(1);
        let (near, far) = (g[end], g[other(k)]);
        let (p, q) = if at_end { (far, near) } else { (near, far) };
        const DEG_M: f64 = 1e-7 * 111_195.0;
        let dx = ((q.lon - p.lon) as f64 * DEG_M * cos_lat) as f32;
        let dy = ((q.lat - p.lat) as f64 * DEG_M) as f32;
        let l = (dx * dx + dy * dy).sqrt().max(1e-6);
        [dx / l, dy / l]
    }
    /// True metres from `a` along edge `e` to the point at fraction `t` of segment `seg`.
    pub fn offset_of(&self, e: usize, seg: usize, t: f32) -> f32 {
        let g = self.geom(e);
        let mut m = 0.0;
        for k in 0..seg {
            m += dist(g[k], g[k + 1]);
        }
        m + t * dist(g[seg], g[seg + 1])
    }
    /// The polyline of edge `e` between offsets `from` and `to` (metres from `a`; `from > to` runs backwards).
    pub fn cut(&self, e: usize, from: f32, to: f32, out: &mut Vec<LatLon>) {
        let g = self.geom(e);
        let point_at = |m: f32| -> LatLon {
            let mut acc = 0.0;
            for k in 0..g.len() - 1 {
                let l = dist(g[k], g[k + 1]);
                if acc + l >= m || k == g.len() - 2 {
                    let t = if l > 0.0 { ((m - acc) / l).clamp(0.0, 1.0) } else { 0.0 };
                    return g[k].lerp(&g[k + 1], t);
                }
                acc += l;
            }
            g[g.len() - 1]
        };
        let (lo, hi) = (from.min(to), from.max(to));
        let mut part = vec![point_at(lo)];
        let mut acc = 0.0;
        for k in 0..g.len() - 1 {
            acc += dist(g[k], g[k + 1]);
            if acc > lo && acc < hi && k + 1 < g.len() - 1 {
                part.push(g[k + 1]);
            }
        }
        part.push(point_at(hi));
        if from > to {
            part.reverse();
        }
        out.extend(part);
    }
}

// ---------------------------------------------------------------- reading the PBF

/// `f` on every data block of the files `pbfs`: what each file gives, in the files' order (a file's own blocks in any
/// order). An object in several of the files is seen in each; it is merged by id below, as the first file has it
/// (Switzerland's daily extract before the month-old cuts of the countries around), the same on every build.
fn for_each_block<T: Send>(pbfs: &[PathBuf], f: impl Fn(&PrimitiveBlock) -> Option<T> + Sync + Send) -> Result<Vec<Vec<T>>> {
    let mut out = Vec::new();
    for pbf in pbfs {
        let reader = BlobReader::from_path(pbf).with_context(|| format!("open {}", pbf.display()))?;
        let res: Result<Vec<Option<T>>> = reader
            .par_bridge()
            .map(|blob| -> Result<Option<T>> {
                let blob = blob?;
                match blob.decode()? {
                    BlobDecode::OsmData(block) => Ok(f(&block)),
                    _ => Ok(None),
                }
            })
            .collect();
        out.push(res?.into_iter().flatten().collect());
    }
    Ok(out)
}

struct RelRaw {
    id: i64,
    kind: u8,
    line_ref: String,
    ways: Vec<i64>,
}

struct WayRec {
    id: i64,
    class: u8,
    flags: u8,
    track: String,
    refs: Vec<i64>,
}

/// Which graph classes a way belongs to (a way can be both a road and a tram track), and its `railway:track_ref`.
/// `kinds`: the kinds of route relation the way is a member of (a bus route on a footway makes it a bus way).
pub(crate) fn classify<'a>(tags: impl Iterator<Item = (&'a str, &'a str)>, kinds: u8) -> (Vec<(u8, u8)>, String) {
    let (mut highway, mut railway, mut route, mut oneway, mut junction, mut aerialway) = ("", "", "", "", "", "");
    let (mut access, mut vehicle, mut motor_vehicle, mut bus, mut psv, mut service, mut track) = ("", "", "", "", "", "", "");
    let (mut area, mut tram_oneway, mut construction) = (false, "", "");
    let mut contra = false; // buses may run against the one-way
    for (k, v) in tags {
        match k {
            "highway" => highway = v,
            "railway" => railway = v,
            "route" => route = v,
            "aerialway" => aerialway = v,
            "oneway" => oneway = v,
            "railway:oneway" | "oneway:tram" => tram_oneway = v,
            "junction" => junction = v,
            "access" => access = v,
            "vehicle" => vehicle = v,
            "motor_vehicle" => motor_vehicle = v,
            "bus" => bus = v,
            "psv" => psv = v,
            "service" => service = v,
            "railway:track_ref" => track = v,
            "construction" | "construction:railway" => construction = v,
            "area" => area = v == "yes",
            "oneway:bus" | "oneway:psv" => contra |= v == "no",
            "busway" | "busway:left" | "busway:right" | "busway:both" => contra |= v == "opposite_lane" || v == "opposite",
            "lanes:bus:backward" | "lanes:psv:backward" => contra = true,
            "bus:backward" | "psv:backward" => contra |= v == "yes" || v == "designated",
            _ => {}
        }
    }
    let mut out = Vec::new();
    let both = F_FWD | F_BWD;
    if area {
        return (out, String::new());
    }

    // track being rebuilt (or still tagged so after it reopened): usable, at a cost
    let (railway, rebuilt) = if railway == "construction" && !construction.is_empty() { (construction, true) } else { (railway, false) };
    let rail_class = match railway {
        "rail" => Some(RAIL),
        "narrow_gauge" => Some(NARROW),
        "light_rail" | "monorail" => Some(LIGHT),
        "tram" => Some(TRAM),
        "subway" => Some(SUBWAY),
        "funicular" => Some(FUNI),
        _ => None,
    };
    if let Some(c) = rail_class {
        let siding = matches!(service, "yard" | "siding" | "spur");
        let mut f = both | if siding || rebuilt { F_PENAL } else { 0 };
        // a tram track mapped one way (a turning loop, a single track per direction): the other way costs extra
        if c == TRAM {
            match if tram_oneway.is_empty() { oneway } else { tram_oneway } {
                "yes" | "true" | "1" => f |= F_BWD_WRONG,
                "-1" | "reverse" => f |= F_FWD_WRONG,
                _ => {}
            }
        }
        out.push((c, f));
    }
    if route == "ferry" {
        out.push((FERRY, both));
    }
    if matches!(aerialway, "cable_car" | "gondola" | "mixed_lift" | "chair_lift" | "funicular") {
        out.push((AERIAL, both));
    }

    let yes = |v: &str| matches!(v, "yes" | "designated" | "official" | "permissive");
    let bus_ok = yes(bus) || yes(psv) || kinds & RK_BUS != 0;
    let road_class = match highway {
        "motorway" | "motorway_link" => Some(MOTORWAY),
        "trunk" | "trunk_link" => Some(TRUNK),
        "primary" | "primary_link" => Some(PRIMARY),
        "secondary" | "secondary_link" => Some(SECONDARY),
        "tertiary" | "tertiary_link" => Some(TERTIARY),
        "unclassified" | "road" => Some(UNCLASSIFIED),
        "residential" => Some(RESIDENTIAL),
        "living_street" => Some(LIVING),
        "service" => Some(SERVICE),
        "busway" | "bus_guideway" => Some(BUSWAY),
        "pedestrian" if bus_ok => Some(LIVING),
        "track" | "path" | "footway" | "cycleway" if bus_ok => Some(TRACK),
        _ => None,
    };
    if let Some(c) = road_class {
        let no = |v: &str| matches!(v, "no" | "private");
        let restricted = !bus_ok && (no(access) || no(vehicle) || no(motor_vehicle) || bus == "no");
        let aisle = c == SERVICE && matches!(service, "parking_aisle" | "driveway" | "drive-through");
        let roundabout = matches!(junction, "roundabout" | "circular");
        let dir = match oneway {
            "yes" | "true" | "1" => 1,
            "-1" | "reverse" => -1,
            "no" | "false" | "0" => 0,
            _ => {
                if highway == "motorway" || roundabout {
                    1
                } else {
                    0
                }
            }
        };
        let strict = c == MOTORWAY || roundabout;
        let mut f = if dir == 0 || (contra && !strict) {
            both
        } else if dir == 1 {
            if strict {
                F_FWD
            } else {
                both | F_BWD_WRONG
            }
        } else if strict {
            F_BWD
        } else {
            both | F_FWD_WRONG
        };
        if restricted || aisle {
            f |= F_PENAL;
        }
        out.push((c, f));
    }
    let track = if rail_class.is_some() { norm_track(track.split(';').next().unwrap_or("")) } else { String::new() };
    (out, track)
}

/// The way records of every file (the file's index, the record), each way as the first file that has it has it: all
/// its records from that file (a way can be in two classes), none from the others; by id, then class.
fn first_file_ways(mut v: Vec<(usize, WayRec)>) -> Vec<WayRec> {
    v.sort_unstable_by(|a, b| a.1.id.cmp(&b.1.id).then(a.0.cmp(&b.0)).then(a.1.class.cmp(&b.1.class)));
    let mut out: Vec<WayRec> = Vec::with_capacity(v.len());
    let mut first = (i64::MIN, 0usize); // (way id, the file it is taken from)
    for (f, w) in v {
        if w.id != first.0 {
            first = (w.id, f);
        } else if f != first.1 || out.last().is_some_and(|l| l.class == w.class) {
            continue;
        }
        out.push(w);
    }
    out
}

/// Node positions (index into the node table, position) of every file, in the files' order: each node where the
/// first file that has it puts it.
fn first_file_pos(n: usize, found: impl IntoIterator<Item = (u32, LatLon)>) -> Vec<LatLon> {
    let mut pos = vec![LatLon::NONE; n];
    for (i, p) in found {
        if pos[i as usize].is_none() {
            pos[i as usize] = p;
        }
    }
    pos
}

/// The network of the extracts `pbfs`, read as one.
pub fn load(pbfs: &[PathBuf]) -> Result<Net> {
    let t0 = std::time::Instant::now();
    // 1. route relations
    let mut rels: Vec<RelRaw> = for_each_block(pbfs, |block| {
        let mut v = Vec::new();
        for g in block.groups() {
            for r in g.relations() {
                let (mut ty, mut route, mut rf) = ("", "", "");
                for (k, val) in r.tags() {
                    match k {
                        "type" => ty = val,
                        "route" => route = val,
                        "ref" => rf = val,
                        _ => {}
                    }
                }
                if ty != "route" {
                    continue;
                }
                let kind = route_kind(route);
                if kind == 0 {
                    continue;
                }
                let ways: Vec<i64> = r
                    .members()
                    .filter(|m| m.member_type == RelMemberType::Way && !m.role().unwrap_or("").starts_with("platform"))
                    .map(|m| m.member_id)
                    .collect();
                if !ways.is_empty() {
                    v.push(RelRaw { id: r.id(), kind, line_ref: norm_ref(rf), ways });
                }
            }
        }
        (!v.is_empty()).then_some(v)
    })?
    .into_iter()
    .flatten()
    .flatten()
    .collect();
    rels.sort_by_key(|r| r.id); // (stable: the files' order)
    rels.dedup_by_key(|r| r.id); // a relation in two of the files once, the first file's
    // way id → kinds of the relations it is in
    let mut member_kinds: Vec<(i64, u8)> = rels.iter().flat_map(|r| r.ways.iter().map(move |&w| (w, r.kind))).collect();
    member_kinds.sort_unstable();
    member_kinds.dedup();
    let kinds_of = |id: i64| -> u8 {
        let i = member_kinds.partition_point(|x| x.0 < id);
        member_kinds[i..].iter().take_while(|x| x.0 == id).fold(0, |a, x| a | x.1)
    };
    eprintln!("   {} route relations ({:.1}s)", rels.len(), t0.elapsed().as_secs_f32());

    // 2. ways
    let ways = for_each_block(pbfs, |block| {
        let mut v = Vec::new();
        for g in block.groups() {
            for w in g.ways() {
                let (cls, track) = classify(w.tags(), kinds_of(w.id()));
                if cls.is_empty() {
                    continue;
                }
                let refs: Vec<i64> = w.refs().collect();
                if refs.len() < 2 {
                    continue;
                }
                for (class, flags) in cls {
                    v.push(WayRec { id: w.id(), class, flags, track: track.clone(), refs: refs.clone() });
                }
            }
        }
        (!v.is_empty()).then_some(v)
    })?;
    let ways = first_file_ways(ways.into_iter().enumerate().flat_map(|(f, file)| file.into_iter().flatten().map(move |w| (f, w))).collect());
    if ways.len() >= u32::MAX as usize {
        bail!("shapes network has {} ways, exceeding u32::MAX", ways.len());
    }
    eprintln!("   {} way records ({:.1}s)", ways.len(), t0.elapsed().as_secs_f32());

    // 3. nodes
    let mut ids: Vec<i64> = ways.iter().flat_map(|w| w.refs.iter().copied()).collect();
    ids.par_sort_unstable();
    ids.dedup();
    let n = ids.len();
    if n >= u32::MAX as usize {
        bail!("shapes network has {n} unique OSM nodes, exceeding u32::MAX");
    }
    let ids_ref = &ids;
    let found = for_each_block(pbfs, |block| {
        let mut v = Vec::new();
        for g in block.groups() {
            for nd in g.dense_nodes() {
                if let Ok(i) = ids_ref.binary_search(&nd.id()) {
                    v.push((i as u32, LatLon::from_deg(nd.lat(), nd.lon())));
                }
            }
            for nd in g.nodes() {
                if let Ok(i) = ids_ref.binary_search(&nd.id()) {
                    v.push((i as u32, LatLon::from_deg(nd.lat(), nd.lon())));
                }
            }
        }
        (!v.is_empty()).then_some(v)
    })?;
    let pos = first_file_pos(n, found.into_iter().flatten().flatten());
    eprintln!("   {} nodes ({:.1}s)", n, t0.elapsed().as_secs_f32());

    // junctions: nodes used by more than one way record (or twice by one), and every way's ends
    let mut uses = vec![0u8; n];
    let idx: Vec<Vec<u32>> = ways.par_iter().map(|w| w.refs.iter().map(|r| ids.binary_search(r).unwrap() as u32).collect()).collect();
    for wi in &idx {
        for &i in wi {
            uses[i as usize] = uses[i as usize].saturating_add(1);
        }
        uses[wi[0] as usize] = uses[wi[0] as usize].saturating_add(1);
        uses[wi[wi.len() - 1] as usize] = uses[wi[wi.len() - 1] as usize].saturating_add(1);
    }
    let mut node_of = vec![u32::MAX; n];
    let mut node_pos: Vec<LatLon> = Vec::new();
    let mut junction = |i: u32, node_pos: &mut Vec<LatLon>| -> u32 {
        if node_of[i as usize] == u32::MAX {
            node_of[i as usize] = node_pos.len() as u32;
            node_pos.push(pos[i as usize]);
        }
        node_of[i as usize]
    };
    let (mut ea, mut eb, mut e_len, mut e_class, mut e_flags, mut e_way, mut e_geom, mut pts) =
        (Vec::new(), Vec::new(), Vec::new(), Vec::new(), Vec::new(), Vec::new(), vec![0u32], Vec::new());
    let mut tracks: Vec<String> = Vec::new();
    let mut track_ix: FxHashMap<String, u32> = FxHashMap::default();
    let mut way_track = Vec::with_capacity(ways.len());
    for w in &ways {
        way_track.push(if w.track.is_empty() {
            NO_TRACK
        } else {
            *track_ix.entry(w.track.clone()).or_insert_with(|| {
                tracks.push(w.track.clone());
                tracks.len() as u32 - 1
            })
        });
    }
    for (wn, wi) in idx.iter().enumerate() {
        let w = &ways[wn];
        let mut start: Option<u32> = None; // raw node index where the current edge began
        let mut chain: Vec<LatLon> = Vec::new();
        let mut len = 0.0f32;
        for (k, &i) in wi.iter().enumerate() {
            let p = pos[i as usize];
            if p.is_none() {
                // a node outside the extract: the edge ends at the node before
                if let (Some(s), true) = (start, chain.len() >= 2) {
                    let last = wi[k - 1];
                    let (a, b) = (junction(s, &mut node_pos), junction(last, &mut node_pos));
                    ea.push(a);
                    eb.push(b);
                    e_len.push(len);
                    e_class.push(w.class);
                    e_flags.push(w.flags);
                    e_way.push(wn as u32);
                    pts.extend_from_slice(&chain);
                    e_geom.push(u32::try_from(pts.len()).context("shapes geometry points exceed u32::MAX")?);
                }
                start = None;
                chain.clear();
                len = 0.0;
                continue;
            }
            if let Some(&q) = chain.last() {
                len += dist(q, p);
            }
            if start.is_none() {
                start = Some(i);
            }
            chain.push(p);
            let is_end = k + 1 == wi.len();
            if chain.len() >= 2 && (uses[i as usize] >= 2 || is_end) {
                let s = start.unwrap();
                if s != i || len > 0.0 {
                    let (a, b) = (junction(s, &mut node_pos), junction(i, &mut node_pos));
                    ea.push(a);
                    eb.push(b);
                    e_len.push(len.max(0.01));
                    e_class.push(w.class);
                    e_flags.push(w.flags);
                    e_way.push(wn as u32);
                    pts.extend_from_slice(&chain);
                    e_geom.push(u32::try_from(pts.len()).context("shapes geometry points exceed u32::MAX")?);
                }
                start = Some(i);
                chain.clear();
                chain.push(p);
                len = 0.0;
            }
        }
    }
    drop(idx);
    drop(pos);
    let ne = ea.len();
    let nn = node_pos.len();
    if ne >= (u32::MAX / 2) as usize {
        bail!("shapes network has {ne} edges, exceeding directed-edge u32 limit ({})", u32::MAX / 2);
    }
    if nn >= u32::MAX as usize {
        bail!("shapes network has {nn} junctions, exceeding u32::MAX");
    }
    if pts.len() > u32::MAX as usize {
        bail!("shapes network has {} geometry points, exceeding u32::MAX", pts.len());
    }

    let mut adj_off = vec![0u32; nn + 1];
    for e in 0..ne {
        adj_off[ea[e] as usize + 1] += 1;
        adj_off[eb[e] as usize + 1] += 1;
    }
    for i in 0..nn {
        adj_off[i + 1] += adj_off[i];
    }
    let mut fill = adj_off.clone();
    let mut adj = vec![0u32; 2 * ne];
    for e in 0..ne {
        let (a, b) = (ea[e] as usize, eb[e] as usize);
        adj[fill[a] as usize] = (e as u32) << 1;
        fill[a] += 1;
        adj[fill[b] as usize] = (e as u32) << 1 | 1;
        fill[b] += 1;
    }

    // relations: member ways as way records, in member order
    let way_ids: Vec<i64> = ways.iter().map(|w| w.id).collect();
    let mut rel_id = Vec::with_capacity(rels.len());
    let mut rel_kind = Vec::with_capacity(rels.len());
    let mut rel_ref = Strs::new();
    let mut rel_mem_off = vec![0u32];
    let mut rel_mem = Vec::new();
    for r in &rels {
        for &w in &r.ways {
            let i = way_ids.partition_point(|&x| x < w);
            for j in i..way_ids.len() {
                if way_ids[j] != w {
                    break;
                }
                rel_mem.push(j as u32);
            }
        }
        rel_mem_off.push(u32::try_from(rel_mem.len()).context("shapes rel_mem exceeds u32::MAX")?);
        rel_id.push(r.id);
        rel_kind.push(r.kind);
        rel_ref.push(&r.line_ref);
    }
    let nw = ways.len();
    let mut way_kinds = vec![0u8; nw];
    let mut way_rel_off = vec![0u32; nw + 1];
    for (ri, &rk) in rel_kind.iter().enumerate() {
        for &w in &rel_mem[rel_mem_off[ri] as usize..rel_mem_off[ri + 1] as usize] {
            way_kinds[w as usize] |= rk;
            way_rel_off[w as usize + 1] += 1;
        }
    }
    for i in 0..nw {
        way_rel_off[i + 1] = way_rel_off[i + 1].checked_add(way_rel_off[i]).context("shapes way_rel exceeds u32::MAX")?;
    }
    let mut fill = way_rel_off.clone();
    let mut way_rel = vec![[0u32; 2]; way_rel_off[nw] as usize];
    for ri in 0..rel_id.len() {
        let (a, b) = (rel_mem_off[ri] as usize, rel_mem_off[ri + 1] as usize);
        for (pos, &w) in rel_mem[a..b].iter().enumerate() {
            way_rel[fill[w as usize] as usize] = [ri as u32, pos as u32];
            fill[w as usize] += 1;
        }
    }
    drop(ways);

    // the sparse tiled grid over segments (conformal coordinates)
    let grid = Grid::build(ne, &e_geom, &pts);
    let tracks_strs: Strs = tracks.iter().map(|s| s.as_str()).collect();
    let fp = net_fingerprint(
        &node_pos,
        &ea,
        &eb,
        &e_class,
        &e_flags,
        &e_way,
        &e_geom,
        &pts,
        &way_track,
        &tracks_strs,
        &rel_id,
        &rel_kind,
        &rel_ref,
        &rel_mem_off,
        &rel_mem,
    );
    eprintln!(
        "   network: {} junctions, {} edges, {} points, {} route relations, {} grid tiles ({:.1} MB); {:.1}s",
        nn,
        ne,
        pts.len(),
        rel_id.len(),
        grid.tiled.tiles(),
        grid.tiled.byte_size() as f64 / 1e6,
        t0.elapsed().as_secs_f32()
    );
    Ok(Net {
        fp,
        node_pos: node_pos.into(),
        ea: ea.into(),
        eb: eb.into(),
        e_len: e_len.into(),
        e_class: e_class.into(),
        e_flags: e_flags.into(),
        e_way: e_way.into(),
        e_geom: e_geom.into(),
        pts: pts.into(),
        adj_off: adj_off.into(),
        adj: adj.into(),
        way_track: way_track.into(),
        tracks: tracks_strs,
        way_kinds: way_kinds.into(),
        rel_id: rel_id.into(),
        rel_kind: rel_kind.into(),
        rel_ref,
        rel_mem_off: rel_mem_off.into(),
        rel_mem: rel_mem.into(),
        way_rel_off: way_rel_off.into(),
        way_rel: way_rel.into(),
        grid,
    })
}


/// A network made by hand, for tests: `ways` are (class, flags, track_ref, point indices), `rels` (kind, ref, way
/// indices in order). Points are metres in the Swiss frame; use [`from_parts_at`] for another latitude.
#[cfg(test)]
pub fn from_parts(points: &[[f32; 2]], ways: &[(u8, u8, &str, Vec<usize>)], rels: &[(u8, &str, Vec<usize>)]) -> Net {
    from_parts_at(LocalFrame::swiss(), points, ways, rels)
}

/// [`from_parts`] with points given in `frame` (metres east/north of `frame.origin`).
#[cfg(test)]
pub fn from_parts_at(frame: LocalFrame, points: &[[f32; 2]], ways: &[(u8, u8, &str, Vec<usize>)], rels: &[(u8, &str, Vec<usize>)]) -> Net {
    let ll_points: Vec<LatLon> = points.iter().map(|p| frame.ll((p[0] as f64, p[1] as f64))).collect();
    let mut uses = vec![0u8; ll_points.len()];
    for w in ways {
        for &i in &w.3 {
            uses[i] += 1;
        }
        uses[w.3[0]] += 1;
        uses[*w.3.last().unwrap()] += 1;
    }
    let mut node_of = vec![u32::MAX; ll_points.len()];
    let mut node_pos = Vec::new();
    let (mut ea, mut eb, mut e_len, mut e_class, mut e_flags, mut e_way, mut e_geom, mut pts) =
        (Vec::new(), Vec::new(), Vec::new(), Vec::new(), Vec::new(), Vec::new(), vec![0u32], Vec::new());
    let mut tracks = Vec::new();
    let mut way_track = Vec::new();
    for (wn, w) in ways.iter().enumerate() {
        way_track.push(if w.2.is_empty() {
            NO_TRACK
        } else {
            tracks.push(norm_track(w.2));
            tracks.len() as u32 - 1
        });
        let mut j = |i: usize, node_pos: &mut Vec<LatLon>| {
            if node_of[i] == u32::MAX {
                node_of[i] = node_pos.len() as u32;
                node_pos.push(ll_points[i]);
            }
            node_of[i]
        };
        let mut start = w.3[0];
        let mut chain = vec![ll_points[start]];
        for (k, &i) in w.3.iter().enumerate().skip(1) {
            chain.push(ll_points[i]);
            if uses[i] >= 2 || k + 1 == w.3.len() {
                ea.push(j(start, &mut node_pos));
                eb.push(j(i, &mut node_pos));
                e_len.push(chain.windows(2).map(|s| dist(s[0], s[1])).sum());
                e_class.push(w.0);
                e_flags.push(w.1);
                e_way.push(wn as u32);
                pts.extend_from_slice(&chain);
                e_geom.push(pts.len() as u32);
                start = i;
                chain = vec![ll_points[i]];
            }
        }
    }
    let ne = ea.len();
    let nn = node_pos.len();
    let mut adj_off = vec![0u32; nn + 1];
    for e in 0..ne {
        adj_off[ea[e] as usize + 1] += 1;
        adj_off[eb[e] as usize + 1] += 1;
    }
    for i in 0..nn {
        adj_off[i + 1] += adj_off[i];
    }
    let mut fill = adj_off.clone();
    let mut adj = vec![0u32; 2 * ne];
    for e in 0..ne {
        adj[fill[ea[e] as usize] as usize] = (e as u32) << 1;
        fill[ea[e] as usize] += 1;
        adj[fill[eb[e] as usize] as usize] = (e as u32) << 1 | 1;
        fill[eb[e] as usize] += 1;
    }
    let mut rel_id = Vec::new();
    let mut rel_kind = Vec::new();
    let mut rel_ref = Strs::new();
    let mut rel_mem_off = vec![0u32];
    let mut rel_mem = Vec::new();
    let nw = ways.len();
    let mut way_kinds = vec![0u8; nw];
    let mut lists: Vec<Vec<[u32; 2]>> = vec![Vec::new(); nw];
    for (ri, r) in rels.iter().enumerate() {
        for (p, &w) in r.2.iter().enumerate() {
            rel_mem.push(w as u32);
            way_kinds[w] |= r.0;
            lists[w].push([ri as u32, p as u32]);
        }
        rel_mem_off.push(rel_mem.len() as u32);
        rel_id.push(ri as i64 + 1);
        rel_kind.push(r.0);
        rel_ref.push(&norm_ref(r.1));
    }
    let mut way_rel_off = vec![0u32];
    let mut way_rel = Vec::new();
    for l in lists {
        way_rel.extend(l);
        way_rel_off.push(way_rel.len() as u32);
    }
    let grid = Grid::build(ne, &e_geom, &pts);
    let tracks_strs: Strs = tracks.iter().map(|s| s.as_str()).collect();
    let fp = net_fingerprint(
        &node_pos,
        &ea,
        &eb,
        &e_class,
        &e_flags,
        &e_way,
        &e_geom,
        &pts,
        &way_track,
        &tracks_strs,
        &rel_id,
        &rel_kind,
        &rel_ref,
        &rel_mem_off,
        &rel_mem,
    );
    Net {
        fp,
        node_pos: node_pos.into(),
        ea: ea.into(),
        eb: eb.into(),
        e_len: e_len.into(),
        e_class: e_class.into(),
        e_flags: e_flags.into(),
        e_way: e_way.into(),
        e_geom: e_geom.into(),
        pts: pts.into(),
        adj_off: adj_off.into(),
        adj: adj.into(),
        way_track: way_track.into(),
        tracks: tracks_strs,
        way_kinds: way_kinds.into(),
        rel_id: rel_id.into(),
        rel_kind: rel_kind.into(),
        rel_ref,
        rel_mem_off: rel_mem_off.into(),
        rel_mem: rel_mem.into(),
        way_rel_off: way_rel_off.into(),
        way_rel: way_rel.into(),
        grid,
    }
}

#[cfg(test)]
mod first_file_tests {
    use super::*;

    fn way(id: i64, class: u8, refs: &[i64]) -> WayRec {
        WayRec { id, class, flags: 0, track: String::new(), refs: refs.to_vec() }
    }

    /// A way in two of the files is the first file's, all its classes and nothing of the other's, in whatever order
    /// the records come.
    #[test]
    fn ways_from_the_first_file() {
        let recs = || {
            vec![
                (1, way(10, 1, &[1, 2])),
                (1, way(10, 2, &[1, 2])),
                (1, way(5, 1, &[2, 4])),
                (0, way(10, 1, &[1, 2, 3])),
                (0, way(10, 1, &[1, 2, 3])),
                (0, way(7, 3, &[3, 5])),
            ]
        };
        let got = |v: Vec<(usize, WayRec)>| first_file_ways(v).into_iter().map(|w| (w.id, w.class, w.refs)).collect::<Vec<_>>();
        let want = vec![(5, 1, vec![2, 4]), (7, 3, vec![3, 5]), (10, 1, vec![1, 2, 3])];
        assert_eq!(got(recs()), want);
        let mut r = recs();
        r.reverse();
        assert_eq!(got(r), want);
    }

    #[test]
    fn nodes_where_the_first_file_puts_them() {
        let p1 = LatLon::from_deg(47.0, 8.0);
        let p2 = LatLon::from_deg(47.1, 8.1);
        let p9 = LatLon::from_deg(48.0, 9.0);
        let pos = first_file_pos(3, [(1, p1), (2, p2), (1, p9)]);
        assert_eq!(pos[1], p1);
        assert_eq!(pos[2], p2);
        assert!(pos[0].is_none());
    }

    #[test]
    fn net_fingerprint_covers_tracks_relations_and_way_mapping() {
        let pts = [[0.0, 0.0], [100.0, 0.0], [200.0, 0.0]];
        let base = from_parts(&pts, &[(RAIL, F_FWD | F_BWD, "1", vec![0, 1, 2])], &[(RK_TRAIN, "S1", vec![0])]);
        let diff_track = from_parts(&pts, &[(RAIL, F_FWD | F_BWD, "2", vec![0, 1, 2])], &[(RK_TRAIN, "S1", vec![0])]);
        let diff_ref = from_parts(&pts, &[(RAIL, F_FWD | F_BWD, "1", vec![0, 1, 2])], &[(RK_TRAIN, "S2", vec![0])]);
        let diff_kind = from_parts(&pts, &[(RAIL, F_FWD | F_BWD, "1", vec![0, 1, 2])], &[(RK_TRAM, "S1", vec![0])]);
        let diff_mem = from_parts(&pts, &[(RAIL, F_FWD | F_BWD, "1", vec![0, 1, 2])], &[(RK_TRAIN, "S1", vec![])]);
        // Two separate ways sharing junction 1 vs one way split at 1 (different e_way).
        let two_ways = from_parts(
            &pts,
            &[(RAIL, F_FWD | F_BWD, "1", vec![0, 1]), (RAIL, F_FWD | F_BWD, "1", vec![1, 2])],
            &[(RK_TRAIN, "S1", vec![0, 1])],
        );
        let one_way_split = from_parts(
            &pts,
            &[(RAIL, F_FWD | F_BWD, "1", vec![0, 1, 2]), (RAIL, F_FWD | F_BWD, "1", vec![1, 2])],
            &[(RK_TRAIN, "S1", vec![0])],
        );
        assert_ne!(base.fp, diff_track.fp, "tracks/way_track change must change fp");
        assert_ne!(base.fp, diff_ref.fp, "rel_ref change must change fp");
        assert_ne!(base.fp, diff_kind.fp, "rel_kind change must change fp");
        assert_ne!(base.fp, diff_mem.fp, "rel_mem change must change fp");
        assert_ne!(two_ways.fp, one_way_split.fp, "e_way change must change fp");
    }
}
