//! Joins the timetable to the walking network.
//!
//! For every timetable Stop (boarding point) this crate decides
//!
//! 1. **where on the pedestrian network it is** ([`StopLink::snap`], `level`),
//! 2. **which side of the road or track it is on** ([`SideInfo`]),
//! 3. **which other Stops can be walked to** ([`Footpaths`]), once for an
//!    unrestricted walker and once step-free, as speed-independent
//!    `var_m`/`fix_s` pairs.
//!
//! The registry SLOID stays the identity of a boarding point; OSM only
//! contributes geometry. Labels are never invented or changed here.
//!
//! # 1. Where a stop stands
//!
//! **Which OSM object** ([`LinkMatch`]): the platform object with the same
//! `ref:sloid` within 150 m (`Sloid`); else an object of a compatible mode
//! whose `ref` equals the stop's sign label — a combined label such as
//! "41/42" matches either part — within 80 m (rail) / 60 m (others), 15 m if
//! its `uic_ref` names another station (`Label`); else an unsigned platform
//! object within 20 m. Platform ways beat platform nodes beat stop positions,
//! then the nearer one wins.
//!
//! **Where on the network**:
//!
//! - A platform way or area that is part of the network: the nearest point of
//!   *its own* edges. This is what puts track 7 on platform 7/8, the RBS
//!   tracks on level −2 and the PostAuto bays on the deck.
//! - Otherwise (platform node, stop position, `railway=platform_edge` line,
//!   no object at all) the best *standing place* near the pole — the registry
//!   coordinate, or the matched OSM platform node where that gives the better
//!   place (it is handicapped by 0.3 × its distance from the registry point,
//!   since a `highway=bus_stop` node may sit on the lane) — on the object's
//!   level (untagged = ground: a street stop is never dropped into
//!   the underpass below it). Candidates are the nearest edges within 30 m,
//!   then 80 m, as a last resort 200 m; stairs, escalators and lifts are
//!   never used. The best candidate has the lowest
//!
//!   ```text
//!   distance + ½·(distance beyond 10 m) + kind + crossing
//!   ```
//!
//!   `kind`: platform −6 m for rail/tram stops and −2 m otherwise (+8 m if
//!   the platform belongs to another mode — a bus stop does not wait on the
//!   railway platform next to it); sidewalk,
//!   footway, pedestrian area, corridor 0; path +4; road +9 (+5 with a
//!   tagged sidewalk); main road +14 (+8); crossing +12. So a pavement a few
//!   metres away beats the carriageway the registry point may lie on, but a
//!   stop on a road without any mapped pavement stays on that road instead of
//!   moving to a path 30 m away (the old rule did that for about 1 600 stops).
//!   `crossing`: +25 m if the straight line from the pole to the candidate
//!   crosses a road centre line, +30 m for a tram track, +60 m for a railway —
//!   a stop does not hop to the pavement across the street or the platform
//!   across the tracks while there is anything on its own side. (Lines within
//!   1.5 m of the pole are ignored: a registry point on the centre line has
//!   no side. A tram stop whose point lies on the track is boarded from the
//!   street; for it road lanes do not count.)
//! - Edges of the main network are preferred over isolated fragments.
//!
//! # 2. Side of the road
//!
//! The reference line is the nearest line of the stop's own kind: railway
//! (25 m) for trains, tram track (15 m) then road (30 m) for trams, road
//! (30 m) for buses; road tunnels are skipped when a surface road is in
//! reach. The side is the *perpendicular* one — the line's bearing ± 90°,
//! named with eight compass words; a street running north-east has a
//! north-west and a south-east side, which four words could not say. It is
//! judged from the registry point when that is at least 2 m off the line.
//! The standing point is used instead when the stop was matched to an OSM
//! platform by id or label, and as a fallback when a boarding point with its
//! own coordinate stands by an OSM platform object within 12 m. Otherwise a
//! registry point on the centre line has no side: the nearest pavement to it
//! is a coin flip.
//!
//! `street` is only filled when the statement is true for the whole street:
//! the stop lies on that same side of every carriageway carrying the name
//! within 40 m (a dual carriageway has two). For a tram stop the line is the
//! track and the name that of the road within 25 m, under the same test;
//! railway stops never get a street. A stop between two tracks (island
//! platform) has no side.
//!
//! # 3. Footpaths
//!
//! For each stop, a bounded search to every linked stop within reach, plus
//! the registry-to-network distances at both ends. Where no walk is found, a
//! pair in the same station (≤ 450 m apart) or with an unlinked end (≤ 250 m)
//! gets an estimate of 1.5 × beeline + 10 m, so a change inside a station is
//! never lost. In the step-free set such an estimate is never better than the
//! unrestricted walk and, where the unrestricted walk exists (the map shows
//! only stairs), carries two lift rides. These estimates are *not verified*
//! step-free; the walk router finds no path for them.
//!
//! # 4. Buildings, doors and the ends of a walk
//!
//! [`doors`] builds every building and its doors (mapped entrances, else points
//! of the official building address register from [`register`]); [`ends`]
//! decides where a walk from or to a place joins the network, for the stop
//! search and the walk drawn alike. Rules: `kante/docs/WALK-ENDS.md`.

pub mod doors;
pub mod ends;
pub mod register;
pub mod register_at;
pub mod register_de;
pub mod register_tiles;
#[cfg(test)]
mod test_world;

use kante_core::flat::{Arr, Strs};
use kante_core::geo::grid::cell_of;
use kante_core::geo::{conformal, planar, project_on_segment, BBox, LatLon};
use kante_core::*;
use kante_walk::{SnapOptions, WalkCost, WalkRouter};
use rayon::prelude::*;
use rustc_hash::{FxHashMap, FxHashSet};
use serde::{Deserialize, Serialize};
use std::io::{BufWriter, Write};
use std::path::{Path, PathBuf};
use std::time::Duration;

#[inline]
fn pack_cell_key(cx: i32, cy: i32) -> u64 {
    (((cx ^ i32::MIN) as u32 as u64) << 32) | ((cy ^ i32::MIN) as u32 as u64)
}

#[inline]
fn morton_u64(x: i32, y: i32) -> u64 {
    let split = |v: u32| -> u64 {
        let mut x = v as u64;
        x = (x | (x << 16)) & 0x0000_FFFF_0000_FFFF;
        x = (x | (x << 8)) & 0x00FF_00FF_00FF_00FF;
        x = (x | (x << 4)) & 0x0F0F_0F0F_0F0F_0F0F;
        x = (x | (x << 2)) & 0x3333_3333_3333_3333;
        (x | (x << 1)) & 0x5555_5555_5555_5555
    };
    split((x ^ i32::MIN) as u32) | (split((y ^ i32::MIN) as u32) << 1)
}

#[inline]
fn trim_os_heap() {
    #[cfg(all(target_os = "linux", target_env = "gnu"))]
    // SAFETY: glibc `malloc_trim(0)` only releases free heap pages back to the OS.
    unsafe {
        extern "C" {
            fn malloc_trim(pad: usize) -> i32;
        }
        malloc_trim(0);
    }
}

#[inline]
fn mem_log(tag: &str) {
    if kante_core::mem::report() {
        eprintln!("   links-mem[{tag}]: {}; {}", kante_core::mem::line(), kante_core::mem::scratch_line());
    }
}

/// Schema of the build-side incremental link cache (`links-cache.bin`).
pub const LINKS_CACHE_SCHEMA: &str = "links-cache-v2";

/// Coarse conformal cell size (metres) used to hash local walk-graph neighbourhoods for incremental linking.
const WALK_HASH_CELL_M: f64 = 1024.0;

/// Per-stop incremental cache kept beside `links.bin` during `kante build` (never loaded by `kante serve`).
///
/// Keyed by strong 128-bit hashes of each stop's inputs (position, labels, mode, station, local walk-graph
/// neighbourhood hash, and for footpaths the canonically sorted list of neighbouring stops), so a timetable
/// update recomputes only stops that changed or whose neighbours changed, while remaining byte-for-byte
/// identical to a clean [`link`] run.
#[derive(Clone, Debug, Default, Serialize, Deserialize)]
pub struct LinkCache {
    pub graph_fp: u64,
    pub extract_fp: u64,
    pub attrs_fp: u64,
    pub slopes_fp: u64,
    pub max_transfer_s_bits: u32,
    /// Sorted 1 km conformal cells and their walk-graph+attrs+slopes hashes.
    pub cell_keys: Vec<[i32; 2]>,
    pub cell_hashes: Vec<[u64; 2]>,
    /// Cached [`StopLink`] keyed by 128-bit stop-link input hash.
    pub stop_links: Vec<([u64; 2], StopLink)>,
    /// Cached footpath rows keyed by 128-bit footpath input hash. Each entry stores
    /// `(neighbor_slot, var_m, fix_s)` where `neighbor_slot` indexes the canonically sorted neighbor list.
    pub fp_keys: Vec<[u64; 2]>,
    pub normal_off: Vec<u32>,
    pub normal_entries: Vec<(u32, u16, u16)>,
    pub step_free_off: Vec<u32>,
    pub step_free_entries: Vec<(u32, u16, u16)>,
}

/// Counts of reused vs freshly computed work in [`link_incremental`].
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct IncrementalStats {
    pub total_stops: usize,
    pub reused_links: usize,
    pub computed_links: usize,
    pub reused_footpaths: usize,
    pub computed_footpaths: usize,
}

/// Deterministic 128-bit hash builder (two independent FNV-1a / SplitMix64 lanes).
#[derive(Clone, Copy)]
struct Hasher128(u64, u64);

impl Hasher128 {
    fn new(seed: u64) -> Self {
        Hasher128(0xcbf2_9ce4_8422_2325 ^ seed, 0x9e37_79b9_7f4a_7c15 ^ seed.rotate_left(29))
    }
    #[inline]
    fn u64(&mut self, v: u64) {
        self.0 = (self.0 ^ v).wrapping_mul(0x0000_0100_0000_01b3);
        let z = v.wrapping_add(0x9e37_79b9_7f4a_7c15);
        self.1 = (self.1 ^ z.rotate_left(17)).wrapping_mul(0xbf58_476d_1ce4_e5b9);
    }
    #[inline]
    fn u32(&mut self, v: u32) {
        self.u64(v as u64);
    }
    #[inline]
    fn i32(&mut self, v: i32) {
        self.u64(v as u32 as u64);
    }
    #[inline]
    fn str(&mut self, s: &str) {
        self.u64(s.len() as u64);
        for c in s.as_bytes().chunks(8) {
            self.u64(c.iter().fold(0u64, |acc, &b| (acc << 8) | b as u64));
        }
    }
    #[inline]
    fn finish(self) -> [u64; 2] {
        let mix = |mut x: u64| {
            x ^= x >> 30;
            x = x.wrapping_mul(0xbf58_476d_1ce4_e5b9);
            x ^= x >> 27;
            x = x.wrapping_mul(0x94d0_49bb_1331_11eb);
            x ^ (x >> 31)
        };
        [mix(self.0), mix(self.1)]
    }
}

/// Fingerprint of an [`OsmExtract`] (platforms and carriageways).
fn extract_fingerprint(x: &OsmExtract) -> u64 {
    let mut h = Hasher128::new(0x4558_5452);
    h.u64(x.platforms.len() as u64);
    for p in &x.platforms {
        h.u64(((p.kind as u64) << 56) | ((p.osm_type as u64) << 48) | ((p.level as u8 as u64) << 40) | (p.modes as u64));
        h.u64(p.osm_id as u64);
        h.u64(((p.pos.lat as u32 as u64) << 32) | p.pos.lon as u32 as u64);
        h.u32(p.uic_ref);
        h.str(&p.sloid);
        h.str(&p.name);
        h.u64(p.refs.len() as u64);
        for r in &p.refs {
            h.str(r);
        }
        h.u64(p.edges.len() as u64);
        for &e in &p.edges {
            h.u32(e);
        }
    }
    h.u64(x.carriageways.len() as u64);
    for cw in &x.carriageways {
        h.u64(((cw.kind as u64) << 48) | ((cw.off_ground as u64) << 40) | ((cw.geom_len as u64) << 16) | (cw.name as u64 & 0xffff));
        h.u32(cw.geom_off);
        h.u32(cw.name);
    }
    h.u64(x.carriageway_geom.len() as u64);
    for p in &x.carriageway_geom {
        h.u64(((p.lat as u32 as u64) << 32) | p.lon as u32 as u64);
    }
    h.u64(x.carriageway_names.len() as u64);
    for n in &x.carriageway_names {
        h.str(n);
    }
    h.finish()[0]
}

/// Per-1km conformal cell hash of the walk graph, its attributes and slopes.
struct WalkCellHashes {
    keys: Vec<[i32; 2]>,
    hashes: Vec<[u64; 2]>,
}

impl WalkCellHashes {
    fn build(g: &WalkGraph) -> Self {
        let has_attrs = g.attrs.fits(g);
        let has_slopes = g.slopes.len() == g.edges.len();
        const CHUNK: usize = 8192;
        let merged: FxHashMap<(i32, i32), [u64; 2]> = g
            .edges
            .par_chunks(CHUNK)
            .enumerate()
            .fold(FxHashMap::default, |mut local: FxHashMap<(i32, i32), [u64; 2]>, (ci, es)| {
                for (j, ed) in es.iter().enumerate() {
                    let e = (ci * CHUNK + j) as u32;
                    let mut h = Hasher128::new(e as u64);
                    h.u64(((ed.a as u64) << 32) | ed.b as u64);
                    h.u64(((ed.len_dm as u64) << 32) | ((ed.flags as u64) << 16) | ((ed.kind as u64) << 8) | ed.steps as u64);
                    h.u64(((ed.level_a as u8 as u64) << 48) | ((ed.level_b as u8 as u64) << 40) | ((ed.geom_len as u64) << 32) | ed.geom_off as u64);
                    if let Some(&w) = g.edge_way.get(e as usize) {
                        h.u64(w as u64);
                    }
                    let pa = g.nodes[ed.a as usize];
                    let pb = g.nodes[ed.b as usize];
                    h.u64(((pa.lat as u32 as u64) << 32) | pa.lon as u32 as u64);
                    h.u64(((pb.lat as u32 as u64) << 32) | pb.lon as u32 as u64);
                    let fa = g.node_flags.get(ed.a as usize).copied().unwrap_or(0);
                    let fb = g.node_flags.get(ed.b as usize).copied().unwrap_or(0);
                    h.u64(((fa as u64) << 8) | fb as u64);
                    if has_attrs {
                        let ea = g.attrs.edge(e);
                        h.u64(((ea as u64) << 16) | ((g.attrs.node(ed.a) as u64) << 8) | g.attrs.node(ed.b) as u64);
                        if ea & EA_HOURS != 0 {
                            if let Ok(i) = g.attrs.edge_hours.binary_search_by_key(&e, |x| x.0) {
                                if let Some(s) = g.attrs.hours.get(g.attrs.edge_hours[i].1 as usize) {
                                    h.str(s);
                                }
                            }
                        }
                    }
                    if has_slopes {
                        let sl = g.slopes[e as usize];
                        let (a0, a1, a2) = sl.dir(false);
                        let (b0, b1, b2) = sl.dir(true);
                        h.u64(((a0 as u64) << 48) | ((a1 as u64) << 32) | ((a2 as u64) << 16) | b0 as u64);
                        h.u64(((b1 as u64) << 16) | b2 as u64);
                    }
                    for p in g.edge_geom(e) {
                        h.u64(((p.lat as u32 as u64) << 32) | p.lon as u32 as u64);
                    }
                    let eh = h.finish();
                    // Mix edge hash into the 1 km cells of its endpoints (order-independent XOR).
                    let ca = {
                        let (x, y) = conformal::xy(pa);
                        cell_of(WALK_HASH_CELL_M, x, y)
                    };
                    let cb = {
                        let (x, y) = conformal::xy(pb);
                        cell_of(WALK_HASH_CELL_M, x, y)
                    };
                    let mix_into = |m: &mut FxHashMap<(i32, i32), [u64; 2]>, c: (i32, i32)| {
                        let slot = m.entry(c).or_insert([0, 0]);
                        slot[0] ^= eh[0];
                        slot[1] ^= eh[1];
                    };
                    mix_into(&mut local, ca);
                    if cb != ca {
                        mix_into(&mut local, cb);
                    }
                }
                local
            })
            .reduce(FxHashMap::default, |mut a, b| {
                if a.len() < b.len() {
                    let mut b = b;
                    for (k, v) in a {
                        let slot = b.entry(k).or_insert([0, 0]);
                        slot[0] ^= v[0];
                        slot[1] ^= v[1];
                    }
                    return b;
                }
                for (k, v) in b {
                    let slot = a.entry(k).or_insert([0, 0]);
                    slot[0] ^= v[0];
                    slot[1] ^= v[1];
                }
                a
            });
        let mut pairs: Vec<([i32; 2], [u64; 2])> = merged.into_iter().map(|((x, y), v)| ([x, y], v)).collect();
        pairs.sort_unstable_by_key(|p| p.0);
        let keys = pairs.iter().map(|p| p.0).collect();
        let hashes = pairs.into_iter().map(|p| p.1).collect();
        WalkCellHashes { keys, hashes }
    }

    fn local_hash(&self, p: LatLon, radius_m: f64) -> [u64; 2] {
        let mut h = Hasher128::new(0x5741_4c4b);
        if p.is_none() || self.keys.is_empty() {
            return h.finish();
        }
        let (x, y) = conformal::xy(p);
        let r = conformal::radius_bound(p, radius_m);
        let (cx0, cy0) = cell_of(WALK_HASH_CELL_M, x - r, y - r);
        let (cx1, cy1) = cell_of(WALK_HASH_CELL_M, x + r, y + r);
        for cx in cx0..=cx1 {
            let lo = self.keys.partition_point(|k| *k < [cx, cy0]);
            for (i, k) in self.keys[lo..].iter().enumerate() {
                if *k > [cx, cy1] {
                    break;
                }
                let ch = self.hashes[lo + i];
                h.i32(k[0]);
                h.i32(k[1]);
                h.u64(ch[0]);
                h.u64(ch[1]);
            }
        }
        h.finish()
    }
}

fn stop_link_key(tt: &Timetable, s: StopIdx, didok: u32, graph_fp: u64, extract_fp: u64, attrs_fp: u64, walk_local: [u64; 2]) -> [u64; 2] {
    let stop = &tt.stops[s as usize];
    let mut h = Hasher128::new(0x5354_4f50);
    h.i32(stop.pos.lat);
    h.i32(stop.pos.lon);
    h.str(tt.stop_sloid(s));
    h.str(tt.stop_label(s));
    h.u32(((stop.modes as u32) << 8) | (stop.precision as u32));
    h.u32(didok);
    h.u64(graph_fp);
    h.u64(extract_fp);
    h.u64(attrs_fp);
    h.u64(walk_local[0]);
    h.u64(walk_local[1]);
    h.finish()
}

/// Canonical per-neighbor tuple independent of `StopIdx` so re-indexed timetables still hit cache.
#[inline]
fn neighbor_canon(tt: &Timetable, links: &[FlatStopLink], origin_station: StationIdx, t: StopIdx) -> (i32, i32, bool, u8, u32, u32, i32, i32, u32) {
    let st = &tt.stops[t as usize];
    let l = &links[t as usize];
    let matched = l.matched != LinkMatch::None;
    (
        st.pos.lat,
        st.pos.lon,
        st.station == origin_station,
        matched as u8,
        if matched { l.snap_edge } else { u32::MAX },
        if matched { l.snap_frac.to_bits() } else { 0 },
        if matched { l.snap_pos.lat } else { 0 },
        if matched { l.snap_pos.lon } else { 0 },
        if matched { l.snap_dist_m.to_bits() } else { 0 },
    )
}

fn footpath_key(stop: &Stop, from: &FlatStopLink, max_s: f32, walk_local: [u64; 2], tt: &Timetable, links: &[FlatStopLink], sorted_near: &[StopIdx]) -> [u64; 2] {
    let mut h = Hasher128::new(0x464f_4f54);
    h.u32(max_s.to_bits());
    h.u64(walk_local[0]);
    h.u64(walk_local[1]);
    h.i32(stop.pos.lat);
    h.i32(stop.pos.lon);
    let matched = from.matched != LinkMatch::None;
    h.u32(matched as u32);
    if matched {
        h.u32(from.snap_edge);
        h.u32(from.snap_frac.to_bits());
        h.i32(from.snap_pos.lat);
        h.i32(from.snap_pos.lon);
        h.u32(from.snap_dist_m.to_bits());
    }
    h.u64(sorted_near.len() as u64);
    for &t in sorted_near {
        let c = neighbor_canon(tt, links, stop.station, t);
        h.i32(c.0);
        h.i32(c.1);
        h.u32(((c.2 as u32) << 8) | c.3 as u32);
        h.u32(c.4);
        h.u32(c.5);
        h.i32(c.6);
        h.i32(c.7);
        h.u32(c.8);
    }
    h.finish()
}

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

/// Compact flat grid in the conformal frame ([`conformal::xy`]), queried with
/// the local conformal radius bound so results are exact at any latitude and
/// visited in exact column-then-row, ascending-index order.
struct Grid {
    cell: f64,
    keys: Vec<u64>,
    vals: Vec<u32>,
}

impl Grid {
    fn new(points: impl Iterator<Item = (u32, LatLon)>, cell: f32) -> Grid {
        let cell = cell as f64;
        let mut entries: Vec<(u64, u32)> = points
            .filter(|(_, p)| !p.is_none())
            .map(|(i, p)| {
                let (x, y) = conformal::xy(p);
                let (cx, cy) = cell_of(cell, x, y);
                (pack_cell_key(cx, cy), i)
            })
            .collect();
        entries.par_sort_unstable();
        let mut keys = Vec::with_capacity(entries.len());
        let mut vals = Vec::with_capacity(entries.len());
        for (k, v) in entries {
            keys.push(k);
            vals.push(v);
        }
        Grid { cell, keys, vals }
    }
    fn around(&self, p: &LatLon, radius: f32, mut f: impl FnMut(u32)) {
        if self.keys.is_empty() {
            return;
        }
        let (x, y) = conformal::xy(*p);
        let r = conformal::radius_bound(*p, radius as f64) + 1.0;
        let (x0, y0) = cell_of(self.cell, x - r, y - r);
        let (x1, y1) = cell_of(self.cell, x + r, y + r);
        for cx in x0..=x1 {
            let lo = pack_cell_key(cx, y0);
            let hi = pack_cell_key(cx, y1);
            let start = self.keys.partition_point(|&k| k < lo);
            for i in start..self.keys.len() {
                if self.keys[i] > hi {
                    break;
                }
                f(self.vals[i]);
            }
        }
    }
}

/// Nearest point of an edge polyline to `p`: (fraction of the edge length from node a, point, distance).
fn project_on_edge(g: &WalkGraph, e: u32, p: &LatLon) -> (f32, LatLon, f32) {
    let geom = g.edge_geom(e);
    let mut best = (0.0f32, geom[0], f32::MAX);
    let mut walked = 0.0f32;
    let mut total = 0.0f32;
    for w in geom.windows(2) {
        let seg = w[0].dist_m(&w[1]);
        let (t, d) = project_on_segment(p, &w[0], &w[1]);
        if d < best.2 {
            best = (walked + t * seg, w[0].lerp(&w[1], t), d);
        }
        walked += seg;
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
    let mut want = 0u8;
    if stop_modes & (Mode::Bus.bit() | Mode::OnDemand.bit()) != 0 {
        want |= 1;
    }
    if stop_modes & Mode::Tram.bit() != 0 {
        want |= 2 | 8;
    }
    if stop_modes & (Mode::Rail.bit() | Mode::RackRail.bit()) != 0 {
        want |= 4 | 8;
    }
    if stop_modes & Mode::Metro.bit() != 0 {
        want |= 8 | 4 | 2;
    }
    if stop_modes & Mode::Boat.bit() != 0 {
        want |= 16;
    }
    if stop_modes & (Mode::Funicular.bit() | Mode::Cableway.bit() | Mode::Lift.bit()) != 0 {
        want |= 32 | 4;
    }
    want == 0 || want & osm_modes != 0
}

/// Does a sign label match one of an OSM object's refs? A combined label
/// ("41/42", "A/B") matches if any of its parts does.
fn label_matches(label: &str, refs: &[String]) -> bool {
    !label.is_empty() && label.split('/').map(str::trim).filter(|p| !p.is_empty()).any(|part| refs.iter().any(|r| r.eq_ignore_ascii_case(part)))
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
    /// Sorted `(walk_edge, platform_idx)` pairs (last platform wins on duplicate edge).
    by_edge: Vec<(u32, u32)>,
    grid: Grid,
}

impl<'a> PlatformIndex<'a> {
    fn new(extract: &'a OsmExtract, graph: &'a WalkGraph) -> Self {
        let mut by_sloid: FxHashMap<&str, Vec<u32>> = FxHashMap::default();
        let mut n_edge_refs = 0usize;
        for (i, p) in extract.platforms.iter().enumerate() {
            if !p.sloid.is_empty() {
                by_sloid.entry(p.sloid.as_str()).or_default().push(i as u32);
            }
            n_edge_refs += p.edges.len();
        }
        let mut by_edge: Vec<(u32, u32)> = Vec::with_capacity(n_edge_refs);
        for (i, p) in extract.platforms.iter().enumerate() {
            for &e in &p.edges {
                by_edge.push((e, i as u32));
            }
        }
        // Sort ascending by `(edge, platform_idx)` and keep the last entry per edge (exact `HashMap::insert` semantics).
        by_edge.par_sort_unstable();
        if !by_edge.is_empty() {
            let mut w = 0usize;
            for r in 0..by_edge.len() {
                if r + 1 == by_edge.len() || by_edge[r].0 != by_edge[r + 1].0 {
                    by_edge[w] = by_edge[r];
                    w += 1;
                }
            }
            by_edge.truncate(w);
            by_edge.shrink_to_fit();
        }
        let grid = Grid::new(extract.platforms.iter().enumerate().map(|(i, p)| (i as u32, p.pos)), 200.0);
        PlatformIndex { extract, graph, by_sloid, by_edge, grid }
    }

    #[inline]
    fn platform_of_edge(&self, edge: u32) -> Option<u32> {
        self.by_edge.binary_search_by_key(&edge, |&(e, _)| e).ok().map(|i| self.by_edge[i].1)
    }

    /// Distance from `p` to the platform: to its outline for mapped ways, to the point otherwise.
    fn distance(&self, pi: u32, p: &LatLon) -> f32 {
        let pl = &self.extract.platforms[pi as usize];
        if pl.kind == PlatformKind::PlatformWay && !pl.edges.is_empty() {
            pl.edges.iter().map(|&e| project_on_edge(self.graph, e, p).2).fold(f32::MAX, f32::min)
        } else {
            pl.pos.dist_m(p)
        }
    }

    /// Pick the OSM object that represents `stop`, if any.
    fn find(&self, stop: &Stop, sloid: &str, label: &str, didok: u32) -> Option<(u32, LinkMatch)> {
        let better = |a: (u8, f32), b: (u8, f32)| a.0 < b.0 || (a.0 == b.0 && a.1 < b.1);

        // 1. Same registry id.
        if let Some(list) = self.by_sloid.get(sloid) {
            let mut best: Option<(u32, (u8, f32))> = None;
            for &pi in list {
                let d = self.distance(pi, &stop.pos);
                if d > 150.0 {
                    continue; // a mistagged object far away is worse than no match
                }
                let key = (kind_rank(self.extract.platforms[pi as usize].kind), d);
                if best.is_none_or(|b| better(key, b.1)) {
                    best = Some((pi, key));
                }
            }
            if let Some((pi, _)) = best {
                return Some((pi, LinkMatch::Sloid));
            }
        }

        let railish = stop.modes & (Mode::Rail.bit() | Mode::RackRail.bit() | Mode::Metro.bit()) != 0;
        let mut by_label: Option<(u32, (u8, f32))> = None;
        let mut nearest: Option<(u32, (u8, f32))> = None;
        // Long rail platforms have their centroid far from any one point on them.
        let search = if railish { 420.0 } else { 90.0 };
        self.grid.around(&stop.pos, search, |pi| {
            let pl = &self.extract.platforms[pi as usize];
            if !modes_compatible(stop.modes, pl.modes) {
                return;
            }
            if pl.pos.dist_m(&stop.pos) > search {
                return;
            }
            let d = self.distance(pi, &stop.pos);
            let foreign = pl.uic_ref != 0 && didok != 0 && pl.uic_ref != didok;
            let key = (kind_rank(pl.kind), d);
            if label_matches(label, &pl.refs) {
                let limit = if foreign { 15.0 } else if railish { 80.0 } else { 60.0 };
                if d <= limit && by_label.is_none_or(|b| better(key, b.1)) {
                    by_label = Some((pi, key));
                }
            } else if pl.kind != PlatformKind::StopPosition && !foreign && d <= 20.0 {
                // Only trust plain proximity when the object does not claim to be a different sign.
                let unsigned = pl.refs.is_empty() || label.is_empty();
                if unsigned && nearest.is_none_or(|b| better(key, b.1)) {
                    nearest = Some((pi, key));
                }
            }
        });
        by_label.map(|b| (b.0, LinkMatch::Label)).or(nearest.map(|b| (b.0, LinkMatch::Nearest)))
    }
}

/// Connected components of the walk graph, kept as a 1-bit-per-node bitset
/// (`3.6 MB` for DACH instead of `234 MB`). Mapped platforms are often small
/// islands that share no node with the surrounding footways; linking prefers
/// the main network (`>= 150` edges).
struct Components {
    is_main_node: Vec<u64>,
}

impl Components {
    fn new(g: &WalkGraph) -> Self {
        let n = g.nodes.len();
        let mut dsu = kante_core::Dsu::new(n);
        for e in &g.edges {
            dsu.union(e.a, e.b);
        }
        let mut edges = vec![0u32; n];
        for e in &g.edges {
            let r = dsu.find(e.a);
            edges[r as usize] += 1;
        }
        let mut is_main_node = vec![0u64; n.div_ceil(64)];
        for i in 0..n {
            if edges[dsu.find(i as u32) as usize] >= 150 {
                is_main_node[i >> 6] |= 1u64 << (i & 63);
            }
        }
        Components { is_main_node }
    }
    /// Is this edge part of a network big enough to get anywhere?
    #[inline]
    fn is_main(&self, g: &WalkGraph, edge: u32) -> bool {
        let a = g.edges[edge as usize].a as usize;
        (self.is_main_node[a >> 6] >> (a & 63)) & 1 != 0
    }
}

/// One carriageway segment near a stop, in the stop's local frame.
#[derive(Clone, Copy)]
struct Seg {
    /// Index into `OsmExtract::carriageways`.
    cw: u32,
    kind: CarriagewayKind,
    name: u32,
    a: (f32, f32),
    b: (f32, f32),
}

/// A point projected onto a line.
#[derive(Clone, Copy)]
struct Proj {
    cw: u32,
    name: u32,
    dist: f32,
    /// Bearing of the segment a → b, degrees clockwise from north.
    bearing: f32,
    /// The point is to the left of a → b.
    left: bool,
    /// The foot of the perpendicular lies inside the segment (not at an end).
    inside: bool,
    /// Nearest point on the line.
    at: (f32, f32),
}

impl Proj {
    /// Bearing from the line towards the point, perpendicular to the line.
    fn side_bearing(&self) -> f32 {
        (self.bearing + if self.left { 270.0 } else { 90.0 }).rem_euclid(360.0)
    }
}

fn project(p: (f32, f32), s: &Seg) -> Proj {
    let raw = planar::seg_param(p, s.a, s.b);
    let at = planar::lerp(s.a, s.b, raw.clamp(0.0, 1.0));
    let (dx, dy) = (s.b.0 - s.a.0, s.b.1 - s.a.1);
    let bearing = dx.atan2(dy).to_degrees().rem_euclid(360.0);
    Proj { cw: s.cw, name: s.name, dist: planar::dist(p, at), bearing, left: planar::orient(s.a, s.b, p) > 0.0, inside: raw > 0.0 && raw < 1.0, at }
}

fn angle_between(a: f32, b: f32) -> f32 {
    let d = (a - b).rem_euclid(360.0);
    d.min(360.0 - d)
}

/// Carriageway segments (roads, tram tracks, railways) near a spatial batch of
/// stops: flat sorted `(packed_cell_key, carriageway, segment)` array built
/// with a fast integer bbox pre-filter so memory is bounded by batch size.
struct Lines<'a> {
    extract: &'a OsmExtract,
    entries: Vec<(u64, u32, u16)>,
}

impl<'a> Lines<'a> {
    /// Metres indexed around each stop (about 128 m at 46.8°N = 2 cells of 64 m; 3 cells at 54°N).
    const RADIUS_M: f64 = 128.0;
    const CELL_M: f64 = 64.0;

    fn margin(p: LatLon) -> i32 {
        (conformal::scale_at(p.lat_deg()) * Self::RADIUS_M / Self::CELL_M).ceil().max(2.0) as i32
    }

    fn new(extract: &'a OsmExtract, stops: &[Stop]) -> Self {
        let mut wanted: FxHashSet<u64> = FxHashSet::default();
        let mut bbox = BBox::empty();
        for s in stops {
            if s.pos.is_none() {
                continue;
            }
            bbox.extend(&s.pos);
            let (x, y) = conformal::xy(s.pos);
            let (cx, cy) = cell_of(Self::CELL_M, x, y);
            let m = Self::margin(s.pos);
            for dx in -m..=m {
                for dy in -m..=m {
                    wanted.insert(pack_cell_key(cx + dx, cy + dy));
                }
            }
        }
        if wanted.is_empty() {
            return Lines { extract, entries: Vec::new() };
        }
        // Conservative lat/lon pad (> 440 m in lat, > 500 m in lon even at 56°N) around batch stops.
        let pad_min_lat = bbox.min.lat.saturating_sub(45_000);
        let pad_max_lat = bbox.max.lat.saturating_add(45_000);
        let pad_min_lon = bbox.min.lon.saturating_sub(90_000);
        let pad_max_lon = bbox.max.lon.saturating_add(90_000);

        const CHUNK: usize = 4096;
        let mut entries: Vec<(u64, u32, u16)> = extract
            .carriageways
            .par_chunks(CHUNK)
            .enumerate()
            .fold(Vec::new, |mut out: Vec<(u64, u32, u16)>, (chunk_i, cws)| {
                let base = chunk_i * CHUNK;
                for (j, cw) in cws.iter().enumerate() {
                    let geom = &extract.carriageway_geom[cw.geom_off as usize..cw.geom_off as usize + cw.geom_len as usize];
                    if geom.len() < 2 {
                        continue;
                    }
                    let (mut min_lat, mut max_lat, mut min_lon, mut max_lon) = (i32::MAX, i32::MIN, i32::MAX, i32::MIN);
                    for p in geom {
                        min_lat = min_lat.min(p.lat);
                        max_lat = max_lat.max(p.lat);
                        min_lon = min_lon.min(p.lon);
                        max_lon = max_lon.max(p.lon);
                    }
                    if max_lat < pad_min_lat || min_lat > pad_max_lat || max_lon < pad_min_lon || min_lon > pad_max_lon {
                        continue;
                    }
                    let ci = (base + j) as u32;
                    for (si, w) in geom.windows(2).enumerate() {
                        let (ax, ay) = conformal::xy(w[0]);
                        let (bx, by) = conformal::xy(w[1]);
                        seg_cells(Self::CELL_M, (ax, ay), (bx, by), |c| {
                            let k = pack_cell_key(c.0, c.1);
                            if wanted.contains(&k) {
                                out.push((k, ci, si as u16));
                            }
                        });
                    }
                }
                out
            })
            .reduce(Vec::new, |mut a, b| {
                if a.len() < b.len() {
                    let mut b = b;
                    b.extend(a);
                    b
                } else {
                    a.extend(b);
                    a
                }
            });
        entries.par_sort_unstable();
        Lines { extract, entries }
    }

    /// Every indexed segment around `p` (at least 128 m each way at any latitude), in `p`'s local frame.
    fn around(&self, p: &LatLon) -> (LocalFrame, Vec<Seg>) {
        let frame = LocalFrame::new(*p);
        let mut out: Vec<Seg> = Vec::new();
        if p.is_none() || self.entries.is_empty() {
            return (frame, out);
        }
        let (x, y) = conformal::xy(*p);
        let (cx, cy) = cell_of(Self::CELL_M, x, y);
        let m = Self::margin(*p);
        let mut seen: FxHashSet<(u32, u16)> = FxHashSet::default();
        for dx in -m..=m {
            let lo = pack_cell_key(cx + dx, cy - m);
            let hi = pack_cell_key(cx + dx, cy + m);
            let start = self.entries.partition_point(|&(k, _, _)| k < lo);
            for &(k, ci, si) in &self.entries[start..] {
                if k > hi {
                    break;
                }
                if !seen.insert((ci, si)) {
                    continue;
                }
                let cw = &self.extract.carriageways[ci as usize];
                let a = self.extract.carriageway_geom[cw.geom_off as usize + si as usize];
                let b = self.extract.carriageway_geom[cw.geom_off as usize + si as usize + 1];
                out.push(Seg { cw: ci, kind: cw.kind, name: cw.name, a: frame.xy32(a), b: frame.xy32(b) });
            }
        }
        (frame, out)
    }
}

/// The cells (`size` across) segment a–b is indexed in: its box when that is small, as always, else only the cells
/// it passes through, so a long diagonal costs its length and not its box.
fn seg_cells(size: f64, a: (f64, f64), b: (f64, f64), mut f: impl FnMut((i32, i32))) {
    let cell = |x: f64, y: f64| kante_core::geo::grid::cell_of(size, x, y);
    let (x0, y0) = cell(a.0.min(b.0), a.1.min(b.1));
    let (x1, y1) = cell(a.0.max(b.0), a.1.max(b.1));
    let whole_box = (x1 as i64 - x0 as i64) * (y1 as i64 - y0 as i64) <= 400;
    for cx in x0..=x1 {
        let (r0, r1) = if whole_box {
            (y0, y1)
        } else {
            // the rows it spans within this column (a big box has x1 > x0, so a.0 != b.0)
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

/// Metres added to a snap candidate that lies across a carriageway from the pole.
/// `in_street`: the pole itself stands in the roadway, so road lanes do not count.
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
        let t = (wx * sy - wy * sx) / den; // along p → q
        let u = (wx * ry - wy * rx) / den; // along the carriageway segment
        // Not the line the pole itself stands on, and not the line the candidate is on.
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

/// How good a place to wait an edge is, in metres of extra distance.
fn standing_penalty(ed: &WalkEdge, on_rails: bool) -> f32 {
    let sidewalk = ed.flags & EF_HAS_SIDEWALK != 0;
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
            if sidewalk {
                5.0
            } else {
                9.0
            }
        }
        EdgeKind::RoadBusy => {
            if sidewalk {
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

fn link_stop(stop: &Stop, sloid: &str, label: &str, didok: u32, idx: &PlatformIndex, comps: &Components, router: &WalkRouter, segs: &(LocalFrame, Vec<Seg>)) -> StopLink {
    let none = StopLink { matched: LinkMatch::None, snap: Snap { edge: NONE, frac: 0.0, pos: stop.pos, dist_m: 0.0 }, level: LEVEL_NONE, osm_id: 0, osm_type: 0, side: no_side() };
    if stop.pos.is_none() {
        return none;
    }
    let g = router.graph();
    let found = idx.find(stop, sloid, label, didok);
    let platform = found.map(|(pi, _)| &idx.extract.platforms[pi as usize]);

    // Stand on the mapped platform itself when it is part of the network.
    if let Some(pl) = platform {
        if pl.kind == PlatformKind::PlatformWay && !pl.edges.is_empty() {
            let mut best: Option<(u32, f32, LatLon, f32)> = None;
            for &e in &pl.edges {
                let (frac, pos, d) = project_on_edge(g, e, &stop.pos);
                if best.is_none_or(|b| d < b.3) {
                    best = Some((e, frac, pos, d));
                }
            }
            if let Some((edge, frac, pos, dist_m)) = best.filter(|b| comps.is_main(g, b.0)) {
                let ed = &g.edges[edge as usize];
                let level = if pl.level != LEVEL_NONE { pl.level } else { ed.level_a };
                return StopLink { matched: found.unwrap().1, snap: Snap { edge, frac, pos, dist_m }, level, osm_id: pl.osm_id, osm_type: pl.osm_type, side: no_side() };
            }
        }
    }

    // Otherwise the best place a person can stand near the pole. The pole is
    // the registry coordinate, or the matched platform node when that gives
    // the better place (the registry point of a stop often lies on the lane,
    // an OSM `highway=bus_stop` node sometimes does too).
    let level = platform.map_or(LEVEL_NONE, |pl| pl.level);
    let node_pole = platform.filter(|pl| pl.kind == PlatformKind::PlatformNode).map(|pl| pl.pos);
    // Unknown level means ground level: never drop a street stop into the
    // underpass below it.
    let lvl = Some(if level == LEVEL_NONE { 0 } else { level });
    let on_rails = stop.modes & (Mode::Rail.bit() | Mode::RackRail.bit() | Mode::Metro.bit() | Mode::Tram.bit() | Mode::Funicular.bit()) != 0;
    let (frame, segs) = segs;
    let stages: [(f32, Option<Level2>); 5] = [(30.0, lvl), (30.0, None), (80.0, lvl), (80.0, None), (200.0, None)];
    for (max_dist_m, level_filter) in stages {
        let opts = SnapOptions { max_dist_m, level: level_filter, profile: None, exclude_kinds: VERTICAL };
        let mut best: Option<(f32, Snap)> = None;
        for (pole, handicap) in std::iter::once((stop.pos, 0.0)).chain(node_pole.map(|p| (p, 0.3 * p.dist_m(&stop.pos)))) {
            let at = frame.xy32(pole);
            // A tram stop whose point lies on the track is boarded from the
            // street: the pavement beyond the traffic lane is its waiting place.
            let in_street = segs.iter().any(|s| s.kind == CarriagewayKind::TramTrack && project(at, s).dist <= 2.0);
            for snap in router.snap_candidates(pole, &opts, 24) {
                let ed = &g.edges[snap.edge as usize];
                let d = snap.dist_m;
                // A platform of another mode (the railway platform beside a
                // bus stop) is not this stop's waiting place.
                let foreign = ed.kind == EdgeKind::Platform && idx.platform_of_edge(snap.edge).is_some_and(|pi| !modes_compatible(stop.modes, idx.extract.platforms[pi as usize].modes));
                let score = handicap + d + 0.5 * (d - 10.0).max(0.0)
                    + if foreign { 8.0 } else { standing_penalty(ed, on_rails) }
                    + crossing_penalty(segs, at, frame.xy32(snap.pos), in_street)
                    // an isolated fragment only when nothing else is in reach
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
                matched: found.map(|f| f.1).unwrap_or(LinkMatch::Nearest),
                snap,
                level: if level != LEVEL_NONE { level } else { ed.level_a },
                osm_id: platform.map(|p| p.osm_id).unwrap_or(0),
                osm_type: platform.map(|p| p.osm_type).unwrap_or(0),
                side: no_side(),
            };
        }
    }
    none
}

/// Is the carriageway at this point a road tunnel? Judged from the walk
/// graph (the extract does not say); `false` when no walkable road lies there.
fn in_tunnel(router: &WalkRouter, at: LatLon) -> bool {
    let only_roads = !(kind_bit(EdgeKind::Road) | kind_bit(EdgeKind::RoadBusy));
    let c = router.snap_candidates(at, &SnapOptions { max_dist_m: 1.0, level: None, profile: None, exclude_kinds: only_roads }, 4);
    let g = router.graph();
    !c.is_empty() && c.iter().all(|s| g.edges[s.edge as usize].flags & EF_TUNNEL != 0)
}

/// Which side of its road or track a stop is on (see the crate docs, §2).
fn side_of(stop: &Stop, link: &StopLink, lines: &Lines, router: &WalkRouter, segs: &(LocalFrame, Vec<Seg>)) -> SideInfo {
    if stop.pos.is_none() {
        return no_side();
    }
    let tram = stop.modes & Mode::Tram.bit() != 0;
    let rail = stop.modes & (Mode::Rail.bit() | Mode::RackRail.bit() | Mode::Metro.bit() | Mode::Funicular.bit()) != 0;
    let road = stop.modes & (Mode::Bus.bit() | Mode::OnDemand.bit()) != 0;
    if !(tram || rail || road) {
        return no_side();
    }
    let (frame, segs) = segs;
    let g = router.graph();
    let reg = frame.xy32(stop.pos);
    // The standing point is evidence of the side only when something other
    // than our own snapping put it there: an OSM platform matched by id or
    // label, or — for a boarding point with its own coordinate — an OSM
    // platform object within 12 m. The nearest pavement to a registry point
    // that lies on the centre line is a coin flip, not a side.
    let identified = matches!(link.matched, LinkMatch::Sloid | LinkMatch::Label);
    let beside_object = link.matched == LinkMatch::Nearest && link.osm_id != 0 && stop.precision == Precision::Edge && link.snap.dist_m <= 12.0;
    let on_foot = link.matched != LinkMatch::None && !matches!(g.edges[link.snap.edge as usize].kind, EdgeKind::Road | EdgeKind::RoadBusy | EdgeKind::Crossing);
    let stand = (on_foot && link.snap.dist_m <= 30.0 && (identified || beside_object)).then(|| frame.xy32(link.snap.pos));
    let trust_stand = identified;

    // Nearest point of each carriageway of kind `k` to `p`, nearest first.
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
        // Break exact distance ties (e.g. two carriageways meeting at a shared junction node)
        // by carriageway index (`cw`, which follows OSM way ID order and is therefore monotone
        // across Swiss-only and multi-country extracts), never by `FxHashMap` bucket order.
        v.sort_by(|a, b| a.dist.total_cmp(&b.dist).then(a.cw.cmp(&b.cw)));
        v
    };
    let on = |cw: u32, p: (f32, f32)| -> Option<Proj> { segs.iter().filter(|s| s.cw == cw).map(|s| project(p, s)).min_by(|a, b| a.dist.total_cmp(&b.dist)) };
    // The point the side is judged from, projected on carriageway `cw`.
    let reference = |cw: u32| -> Option<((f32, f32), Proj)> {
        let pr = on(cw, reg).filter(|p| p.dist >= 2.0).map(|p| (reg, p));
        let ps = stand.and_then(|s| on(cw, s).filter(|p| p.dist >= 1.0 && p.dist <= 30.0).map(|p| (s, p)));
        if trust_stand {
            ps.or(pr)
        } else {
            pr.or(ps)
        }
    };
    // True if `point` is on side `bearing` of every carriageway named `name` within 40 m.
    let whole_street = |name: u32, point: (f32, f32), bearing: f32| -> bool {
        nearest(CarriagewayKind::Road, point).iter().filter(|p| p.name == name && p.dist <= 40.0).all(|p| p.dist >= 1.0 && angle_between(p.side_bearing(), bearing) <= 60.0)
    };
    let name_of = |i: u32| lines.extract.carriageway_names[i as usize].clone();
    let compass = |b: f32| (((b + 22.5) / 45.0) as usize % 8) as u8;

    let order: &[(CarriagewayKind, f32)] = if rail {
        &[(CarriagewayKind::RailTrack, 25.0), (CarriagewayKind::TramTrack, 15.0)]
    } else if tram && !road {
        &[(CarriagewayKind::TramTrack, 15.0), (CarriagewayKind::Road, 30.0)]
    } else if tram {
        &[(CarriagewayKind::TramTrack, 12.0), (CarriagewayKind::Road, 30.0)]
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
            // A road tunnel under the stop is not the stop's road.
            let to_ll = |at: (f32, f32)| frame.ll32(at);
            if let Some(surface) = cands.iter().take(4).find(|p| !in_tunnel(router, to_ll(p.at))) {
                line = *surface;
            }
        }
        let mut info = SideInfo { street: String::new(), place: String::new(), side: 255, ref_kind: k as u8, dist_m: line.dist, line_bearing: (line.bearing % 180.0) as i16 };
        // The named street or square the stop is at, even when no side can be stated for it.
        if let Some(named) = nearest(CarriagewayKind::Road, reg).into_iter().find(|p| p.name != 0 && p.dist <= 25.0) {
            info.place = name_of(named.name);
        }
        let Some((point, mut pr)) = reference(line.cw) else {
            // On the centre line: no side, but the street is still the stop's street.
            if k == CarriagewayKind::Road && line.name != 0 {
                info.street = name_of(line.name);
            }
            return info;
        };
        match k {
            CarriagewayKind::Road => {
                if pr.name == 0 {
                    // An unnamed lane (bus station, slip road): describe the named street beside it, if any.
                    if let Some(named) = nearest(k, point).into_iter().find(|p| p.name != 0 && p.dist <= 25.0 && p.dist >= 1.0) {
                        pr = named;
                    }
                }
                if pr.name != 0 && whole_street(pr.name, point, pr.side_bearing()) {
                    info.street = name_of(pr.name);
                }
            }
            CarriagewayKind::TramTrack | CarriagewayKind::RailTrack => {
                // Between two tracks (island platform): neither side.
                let reach = if k == CarriagewayKind::TramTrack { 12.0 } else { 20.0 };
                let island = nearest(k, point).iter().any(|o| o.cw != pr.cw && o.inside && o.dist >= 1.0 && o.dist <= reach && angle_between(o.side_bearing(), pr.side_bearing()) > 120.0);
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
        info.side = compass(pr.side_bearing());
        info.dist_m = pr.dist;
        info.line_bearing = (pr.bearing % 180.0) as i16;
        return info;
    }
    no_side()
}

/// Computes one stop's footpaths for `profile`, returning `(neighbor_slot, var_m, fix_s)` where
/// `neighbor_slot` indexes `near`. `better`: the stop's own unrestricted footpaths when computing step-free.
fn footpaths_for_stop(
    tt: &Timetable,
    router: &WalkRouter,
    links: &[FlatStopLink],
    s: StopIdx,
    near: &[StopIdx],
    profile: &WalkProfile,
    max_s: f32,
    better: Option<&[(u32, u16, u16)]>,
) -> Vec<(u32, u16, u16)> {
    let stop = &tt.stops[s as usize];
    if stop.pos.is_none() || near.is_empty() {
        return Vec::new();
    }
    let mut out: Vec<(u32, u16, u16)> = Vec::new();
    let mut reached = vec![false; near.len()];
    let from = &links[s as usize];
    let from_snap = from.snap();
    if from.matched != LinkMatch::None {
        let target_slots: Vec<usize> = (0..near.len()).filter(|&k| links[near[k] as usize].matched != LinkMatch::None).collect();
        let snaps: Vec<Snap> = target_slots.iter().map(|&k| links[near[k] as usize].snap()).collect();
        let costs = router.one_to_many(&from_snap, &snaps, profile, max_s);
        let mut push = |ti: usize, c: WalkCost, out: &mut Vec<(u32, u16, u16)>| {
            let var = c.var_m + from_snap.dist_m + snaps[ti].dist_m;
            if walk_secs(var, c.fix_s, profile.speed_mps) > max_s {
                return false;
            }
            let slot = target_slots[ti];
            reached[slot] = true;
            out.push((slot as u32, var.ceil().min(65535.0) as u16, c.fix_s.ceil().min(65535.0) as u16));
            true
        };
        let mut left: Vec<usize> = Vec::new();
        for (ti, c) in costs.into_iter().enumerate() {
            if !c.is_some_and(|c| push(ti, c, &mut out)) {
                left.push(ti);
            }
        }
        // a stop the walk this walker prefers does not reach in time (a steep climb feels longer than it
        // takes, and the search is bounded by how it feels): the quickest walk, when that is in time
        if !left.is_empty() {
            let sub: Vec<Snap> = left.iter().map(|&ti| snaps[ti]).collect();
            for (j, r) in router.quickest_many(&[(from_snap, 0.0, 0.0)], &sub, profile, max_s).into_iter().enumerate() {
                if let Some((_, c)) = r {
                    push(left[j], c, &mut out);
                }
            }
        }
    }
    // A change inside one station that takes longer than the bound (a step-free way round, a long
    // underpass): timed by the quickest walk there is, up to three times the bound, rather than by an
    // estimate from the straight line that may be far too short for the walk drawn.
    let mut long: FxHashMap<usize, (f32, f32)> = FxHashMap::default();
    if from.matched != LinkMatch::None {
        let far: Vec<usize> = (0..near.len())
            .filter(|&slot| {
                let t = near[slot];
                !reached[slot] && links[t as usize].matched != LinkMatch::None && tt.stops[t as usize].station == stop.station && tt.stops[t as usize].pos.dist_m(&stop.pos) <= 450.0
            })
            .collect();
        if !far.is_empty() {
            let snaps: Vec<Snap> = far.iter().map(|&slot| links[near[slot] as usize].snap()).collect();
            for (j, r) in router.quickest_many(&[(from_snap, 0.0, 0.0)], &snaps, profile, 3.0 * max_s).into_iter().enumerate() {
                if let Some((_, c)) = r {
                    long.insert(far[j], (c.var_m + from_snap.dist_m + snaps[j].dist_m, c.fix_s));
                }
            }
        }
    }
    // Never lose a change inside one station, or around a stop that has
    // no mapped paths: estimate from the straight line instead.
    for (slot, &t) in near.iter().enumerate() {
        if reached[slot] {
            continue;
        }
        if let Some(&(var, fix)) = long.get(&slot) {
            out.push((slot as u32, var.ceil().min(65535.0) as u16, fix.ceil().min(65535.0) as u16));
            continue;
        }
        let other = &tt.stops[t as usize];
        let d = other.pos.dist_m(&stop.pos);
        let same_station = other.station == stop.station;
        let unlinked = from.matched == LinkMatch::None || links[t as usize].matched == LinkMatch::None;
        if (same_station && d <= 450.0) || (unlinked && d <= 250.0) {
            let (mut var, mut fix) = (d * 1.5 + 10.0, 0.0f32);
            // Step-free, but the map only knows a way with stairs: not
            // faster than that way, plus a lift down and a lift up.
            if let Some((_, v, f)) = better.and_then(|b| b.iter().find(|x| x.0 == slot as u32).copied()) {
                var = var.max(v as f32);
                fix = f as f32 + 2.0 * LIFT_S;
            }
            // A pair inside one station is kept even when the estimate
            // exceeds the bound; the journey planner applies its own limit.
            if same_station || walk_secs(var, fix, profile.speed_mps) <= max_s {
                out.push((slot as u32, var.ceil().min(65535.0) as u16, fix.ceil().min(65535.0) as u16));
            }
        }
    }
    out
}

fn unpack_stop_link(l: &FlatStopLink, side_strings: &Strs) -> StopLink {
    StopLink {
        matched: l.matched,
        snap: l.snap(),
        level: l.level,
        osm_id: l.osm_id,
        osm_type: l.osm_type,
        side: SideInfo {
            street: side_strings.get(l.side_street as usize).unwrap_or("").to_string(),
            place: side_strings.get(l.side_place as usize).unwrap_or("").to_string(),
            side: l.side_side,
            ref_kind: l.side_ref_kind,
            dist_m: l.side_dist_m,
            line_bearing: l.side_line_bearing,
        },
    }
}

/// Groups stop indices into spatial batches along a Morton curve of conformal tiles of `tile_m` metres,
/// capping each batch at `batch_size` stops.
fn spatial_batches(tt: &Timetable, indices: &[usize], tile_m: f64, batch_size: usize) -> Vec<Vec<usize>> {
    let mut keyed: Vec<(u64, usize)> = Vec::with_capacity(indices.len());
    for &i in indices {
        let p = tt.stops[i].pos;
        let k = if p.is_none() {
            u64::MAX
        } else {
            let (x, y) = conformal::xy(p);
            let (cx, cy) = cell_of(tile_m, x, y);
            morton_u64(cx, cy)
        };
        keyed.push((k, i));
    }
    keyed.sort_unstable_by_key(|&(k, i)| (k, i));
    let cap = batch_size.max(1);
    let mut out = Vec::with_capacity(keyed.len().div_ceil(cap));
    for chunk in keyed.chunks(cap) {
        out.push(chunk.iter().map(|&(_, i)| i).collect());
    }
    out
}

const LINK_BATCH_TILE_M: f64 = 32_768.0;
const LINK_BATCH_STOPS: usize = 32_768;
const FP_BATCH_TILE_M: f64 = 8_192.0;
const FP_BATCH_STOPS: usize = 4_096;

/// Step 1 of linking: computes or reuses every stop's [`FlatStopLink`] in spatial batches so the carriageway
/// spatial index (`Lines`) only ever covers one tile cluster at a time.
#[allow(clippy::too_many_arguments)]
fn compute_stop_links(
    tt: &Timetable,
    router: &WalkRouter,
    extract: &OsmExtract,
    graph_fp: u64,
    extract_fp: u64,
    attrs_fp: u64,
    cell_hashes: &WalkCellHashes,
    prev: Option<&LinkCache>,
    precomputed_comps: Option<Components>,
) -> (Arr<FlatStopLink>, Strs, Vec<[u64; 2]>, usize, usize) {
    let graph = router.graph();
    let prev_links: FxHashMap<[u64; 2], &StopLink> = match prev {
        Some(c) if c.graph_fp == graph_fp && c.extract_fp == extract_fp && c.attrs_fp == attrs_fp => {
            c.stop_links.iter().map(|(k, v)| (*k, v)).collect()
        }
        _ => FxHashMap::default(),
    };
    let n = tt.stops.len();
    let link_keys: Vec<[u64; 2]> = (0..n as StopIdx)
        .into_par_iter()
        .map(|s| {
            let stop = &tt.stops[s as usize];
            let didok = tt.stations[stop.station as usize].didok;
            let wl = cell_hashes.local_hash(stop.pos, 250.0);
            stop_link_key(tt, s, didok, graph_fp, extract_fp, attrs_fp, wl)
        })
        .collect();

    let mut links: Vec<Option<StopLink>> = vec![None; n];
    let mut missed: Vec<usize> = Vec::new();
    for i in 0..n {
        if let Some(&l) = prev_links.get(&link_keys[i]) {
            links[i] = Some(l.clone());
        } else {
            missed.push(i);
        }
    }
    drop(prev_links);
    let reused_links = n - missed.len();
    let computed_links = missed.len();
    if !missed.is_empty() {
        // Only link stops inside the area the graph covers (plus a margin).
        let mut area = BBox::empty();
        for p in graph.nodes.iter().step_by(16) {
            area.extend(p);
        }
        let area = BBox { min: LatLon { lat: area.min.lat - 20_000, lon: area.min.lon - 30_000 }, max: LatLon { lat: area.max.lat + 20_000, lon: area.max.lon + 30_000 } };
        let idx = PlatformIndex::new(extract, graph);
        let comps = precomputed_comps.unwrap_or_else(|| Components::new(graph));
        mem_log("step1-idx-ready");
        let batches = spatial_batches(tt, &missed, LINK_BATCH_TILE_M, LINK_BATCH_STOPS);
        for batch in &batches {
            let batch_stops: Vec<Stop> = batch.iter().map(|&i| tt.stops[i]).collect();
            let lines = Lines::new(extract, &batch_stops);
            drop(batch_stops);
            let computed: Vec<StopLink> = batch
                .par_iter()
                .map(|&i| {
                    let s = i as StopIdx;
                    let stop = &tt.stops[i];
                    let sloid = tt.stop_sloid(s);
                    let label = tt.stop_label(s);
                    let didok = tt.stations[stop.station as usize].didok;
                    if !area.contains(&stop.pos) {
                        return link_stop(&Stop { pos: LatLon::NONE, ..*stop }, sloid, label, didok, &idx, &comps, router, &(LocalFrame::new(stop.pos), Vec::new()));
                    }
                    let segs = lines.around(&stop.pos);
                    let mut l = link_stop(stop, sloid, label, didok, &idx, &comps, router, &segs);
                    l.side = side_of(stop, &l, &lines, router, &segs);
                    l
                })
                .collect();
            for (&i, l) in batch.iter().zip(computed) {
                links[i] = Some(l);
            }
        }
    }
    let links: Vec<StopLink> = links.into_iter().map(Option::unwrap).collect();
    let (flat_links, side_strings) = LinkData::pack_links(&links);
    (flat_links, side_strings, link_keys, reused_links, computed_links)
}

#[derive(Clone, Copy, Default)]
struct SpillRec {
    off: u64,
    norm_len: u32,
    sf_len: u32,
}

struct TempFileGuard(PathBuf);

impl Drop for TempFileGuard {
    fn drop(&mut self) {
        let _ = std::fs::remove_file(&self.0);
    }
}

#[inline]
fn write_entries(w: &mut impl Write, rows: &[(u32, u16, u16)]) -> std::io::Result<()> {
    let mut buf = [0u8; 8];
    for &(a, b, c) in rows {
        buf[0..4].copy_from_slice(&a.to_le_bytes());
        buf[4..6].copy_from_slice(&b.to_le_bytes());
        buf[6..8].copy_from_slice(&c.to_le_bytes());
        w.write_all(&buf)?;
    }
    Ok(())
}

#[inline]
fn decode_entry(bytes: &[u8], idx: usize) -> (u32, u16, u16) {
    let o = idx * 8;
    let a = u32::from_le_bytes(bytes[o..o + 4].try_into().unwrap());
    let b = u16::from_le_bytes(bytes[o + 4..o + 6].try_into().unwrap());
    let c = u16::from_le_bytes(bytes[o + 6..o + 8].try_into().unwrap());
    (a, b, c)
}

struct SpillSummary {
    fp_keys: Vec<[u64; 2]>,
    recs: Vec<SpillRec>,
    total_norm: usize,
    total_sf: usize,
    total_bytes: u64,
    reused_footpaths: usize,
    computed_footpaths: usize,
}

struct BatchFpRow {
    stop: usize,
    fp_key: [u64; 2],
    reused: bool,
    norm_slots: Vec<(u32, u16, u16)>,
    sf_slots: Vec<(u32, u16, u16)>,
    norm_row: Vec<(StopIdx, u16, u16)>,
    sf_row: Vec<(StopIdx, u16, u16)>,
}

/// Step 2 of linking: computes or reuses footpaths in spatial batches and spills each stop's normal/step-free
/// rows and cache slots to `spill_path` so per-stop results never accumulate in memory.
#[allow(clippy::too_many_arguments)]
fn footpaths_batched_to_spill(
    tt: &Timetable,
    router: &WalkRouter,
    flat_links: &[FlatStopLink],
    cell_hashes: &WalkCellHashes,
    opts: &LinkOptions,
    prev: Option<&LinkCache>,
    spill_path: &Path,
) -> anyhow::Result<SpillSummary> {
    let n = tt.stops.len();
    let grid = Grid::new(tt.stops.iter().enumerate().map(|(i, s)| (i as u32, s.pos)), 300.0);
    let normal_prof = WalkProfile::normal(DEFAULT_SPEED_MPS);
    let step_free_prof = WalkProfile::step_free(DEFAULT_SPEED_MPS);
    let radius = opts.max_transfer_s * DEFAULT_SPEED_MPS;
    // Walk search bound can reach up to ~3 * radius for same-station fallback or slack; hash covers it.
    let walk_hash_r = (3.0 * radius as f64).max(1024.0);
    let prev_fp: FxHashMap<[u64; 2], usize> = match prev {
        Some(c) if c.max_transfer_s_bits == opts.max_transfer_s.to_bits() => {
            c.fp_keys.iter().enumerate().map(|(i, &k)| (k, i)).collect()
        }
        _ => FxHashMap::default(),
    };

    let all_stops: Vec<usize> = (0..n).collect();
    let batches = spatial_batches(tt, &all_stops, FP_BATCH_TILE_M, FP_BATCH_STOPS);
    drop(all_stops);

    let mut w = BufWriter::with_capacity(4 << 20, std::fs::File::create(spill_path)?);
    let mut fp_keys: Vec<[u64; 2]> = vec![[0, 0]; n];
    let mut recs: Vec<SpillRec> = vec![SpillRec::default(); n];
    let mut total_norm = 0usize;
    let mut total_sf = 0usize;
    let mut total_bytes = 0u64;
    let mut reused_footpaths = 0usize;
    let mut computed_footpaths = 0usize;

    for (bi, batch) in batches.iter().enumerate() {
        let rows: Vec<BatchFpRow> = batch
            .par_iter()
            .map(|&i| {
                let s = i as u32;
                let stop = &tt.stops[i];
                if stop.pos.is_none() {
                    return BatchFpRow { stop: i, fp_key: [0, 0], reused: true, norm_slots: Vec::new(), sf_slots: Vec::new(), norm_row: Vec::new(), sf_row: Vec::new() };
                }
                let mut near: Vec<StopIdx> = Vec::new();
                grid.around(&stop.pos, radius, |t| {
                    if t != s && tt.stops[t as usize].pos.dist_m(&stop.pos) <= radius {
                        near.push(t);
                    }
                });
                near.sort_unstable_by_key(|&t| neighbor_canon(tt, flat_links, stop.station, t));
                let wl = cell_hashes.local_hash(stop.pos, walk_hash_r);
                let fp_key = footpath_key(stop, &flat_links[i], opts.max_transfer_s, wl, tt, flat_links, &near);
                let (reused, norm_slots, sf_slots) = match (prev, prev_fp.get(&fp_key)) {
                    (Some(c), Some(&pi)) => {
                        let ns = c.normal_entries[c.normal_off[pi] as usize..c.normal_off[pi + 1] as usize].to_vec();
                        let sfs = c.step_free_entries[c.step_free_off[pi] as usize..c.step_free_off[pi + 1] as usize].to_vec();
                        (true, ns, sfs)
                    }
                    _ => {
                        let ns = footpaths_for_stop(tt, router, flat_links, s, &near, &normal_prof, opts.max_transfer_s, None);
                        let sfs = footpaths_for_stop(tt, router, flat_links, s, &near, &step_free_prof, opts.max_transfer_s, Some(&ns));
                        (false, ns, sfs)
                    }
                };
                let mut norm_row: Vec<(StopIdx, u16, u16)> = norm_slots.iter().map(|&(slot, v, f)| (near[slot as usize], v, f)).collect();
                norm_row.sort_unstable();
                let mut sf_row: Vec<(StopIdx, u16, u16)> = sf_slots.iter().map(|&(slot, v, f)| (near[slot as usize], v, f)).collect();
                sf_row.sort_unstable();
                BatchFpRow { stop: i, fp_key, reused, norm_slots, sf_slots, norm_row, sf_row }
            })
            .collect();

        for r in rows {
            if r.reused {
                reused_footpaths += 1;
            } else {
                computed_footpaths += 1;
            }
            fp_keys[r.stop] = r.fp_key;
            let nl = r.norm_row.len();
            let sl = r.sf_row.len();
            total_norm += nl;
            total_sf += sl;
            if nl > 0 || sl > 0 {
                recs[r.stop] = SpillRec { off: total_bytes, norm_len: nl as u32, sf_len: sl as u32 };
                write_entries(&mut w, &r.norm_row)?;
                write_entries(&mut w, &r.sf_row)?;
                write_entries(&mut w, &r.norm_slots)?;
                write_entries(&mut w, &r.sf_slots)?;
                total_bytes += 16 * (nl as u64 + sl as u64);
            }
        }
        kante_core::pool::trim(Duration::ZERO);
        if (bi + 1) % 8 == 0 {
            trim_os_heap();
        }
    }
    w.flush()?;
    drop(w);
    Ok(SpillSummary { fp_keys, recs, total_norm, total_sf, total_bytes, reused_footpaths, computed_footpaths })
}

/// Summary returned by [`build_links_files`].
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct BuildLinksSummary {
    pub total_stops: usize,
    pub linked_stops: usize,
    pub normal_footpaths: usize,
    pub step_free_footpaths: usize,
    pub stats: IncrementalStats,
}

/// Memory-bounded build of `links.bin`, `walkislands.bin`, and `links-cache.bin`.
///
/// Loads `osm-extract.bin` only for Step 1 (stop linking in spatial batches), drops it before Step 2
/// (footpaths in spatial batches spilled to a temporary file beside `links_path`, with walk search scratch
/// trimmed after each batch), then assembles and writes `links.bin`, `walkislands.bin`, and `links-cache.bin`
/// sequentially so none of their working sets overlap in memory. Output files are byte-for-byte identical to
/// [`link_incremental`] followed by [`WalkRouter::islands_for_stops`].
#[allow(clippy::too_many_arguments)]
pub fn build_links_files(
    tt: &Timetable,
    router: &WalkRouter,
    extract_path: &Path,
    opts: &LinkOptions,
    links_path: &Path,
    islands_path: &Path,
    cache_path: &Path,
    force: bool,
) -> anyhow::Result<BuildLinksSummary> {
    assert!(tt.stops.len() < u32::MAX as usize, "timetable stop count exceeds u32::MAX");
    let graph = router.graph();
    let graph_fp = graph_fingerprint(graph);
    let attrs_fp = attrs_fingerprint(&graph.attrs);
    let slopes_fp = slopes_fingerprint(&graph.slopes);
    let n = tt.stops.len();

    // Stage 0: optional previous cache, local walk cell hashes, and (on a clean build) connected components
    // BEFORE loading OsmExtract so Components' transient union-find never overlaps OsmExtract on the heap.
    let prev: Option<LinkCache> = (!force && cache_path.exists())
        .then(|| kante_core::io::load::<LinkCache>(cache_path, LINKS_CACHE_SCHEMA).ok())
        .flatten();
    let cell_hashes = match prev.as_ref() {
        Some(c) if c.graph_fp == graph_fp && c.attrs_fp == attrs_fp && c.slopes_fp == slopes_fp && !c.cell_keys.is_empty() => {
            WalkCellHashes { keys: c.cell_keys.clone(), hashes: c.cell_hashes.clone() }
        }
        _ => WalkCellHashes::build(graph),
    };
    let precomputed_comps = if prev.is_none() { Some(Components::new(graph)) } else { None };
    trim_os_heap();
    mem_log("after-stage0-comps");

    // Stage 1: load OsmExtract, compute/reuse stop links in spatial batches, pack into FlatStopLink,
    // and drop OsmExtract + PlatformIndex + Components before footpaths start.
    let (extract_fp, flat_links, side_strings, link_keys, reused_links, computed_links) = {
        let extract: OsmExtract = kante_core::io::load(extract_path, EXTRACT_SCHEMA)?;
        assert!(extract.platforms.len() < u32::MAX as usize, "OSM extract platform count exceeds u32::MAX");
        assert!(extract.carriageways.len() < u32::MAX as usize, "OSM extract carriageway count exceeds u32::MAX");
        let extract_fp = extract_fingerprint(&extract);
        mem_log("after-load-extract");
        let (flat_links, side_strings, link_keys, reused_links, computed_links) =
            compute_stop_links(tt, router, &extract, graph_fp, extract_fp, attrs_fp, &cell_hashes, prev.as_ref(), precomputed_comps);
        (extract_fp, flat_links, side_strings, link_keys, reused_links, computed_links)
    };
    trim_os_heap();
    mem_log("after-step1-links");

    // Stage 2: spatial-batched footpaths spilled to a temp file beside `links_path`.
    let spill_path = links_path.with_extension("fp.tmp");
    let spill_guard = TempFileGuard(spill_path.clone());
    let spill = footpaths_batched_to_spill(tt, router, &flat_links, &cell_hashes, opts, prev.as_ref(), &spill_path)?;
    // Drop previous cache mapping before overwriting cache_path later (required on Windows) and to free RAM.
    drop(prev);
    kante_core::pool::trim(Duration::ZERO);
    trim_os_heap();
    mem_log("after-step2-footpaths");

    let spill_map: Option<kante_core::flat::Mapping> = if spill.total_bytes > 0 {
        let f = std::fs::File::open(&spill_path)?;
        Some(kante_core::flat::Mapping::open(&f)?)
    } else {
        None
    };
    let spill_bytes: &[u8] = spill_map.as_ref().map(|m| m.bytes()).unwrap_or(&[]);

    // Stage 3: assemble LinkData (normal, step_free, and inline merge_few) from the spill file and save links.bin.
    let linked_stops = flat_links.iter().filter(|l| l.matched != LinkMatch::None).count();
    let stop_edges: Vec<u32> = flat_links.iter().filter(|l| l.matched != LinkMatch::None).map(|l| l.snap_edge).collect();
    let (flat_links, side_strings) = {
        let mut normal_off = Vec::with_capacity(n + 1);
        let mut normal_to = Vec::with_capacity(spill.total_norm);
        let mut normal_var = Vec::with_capacity(spill.total_norm);
        let mut normal_fix = Vec::with_capacity(spill.total_norm);

        let mut sf_off = Vec::with_capacity(n + 1);
        let mut sf_to = Vec::with_capacity(spill.total_sf);
        let mut sf_var = Vec::with_capacity(spill.total_sf);
        let mut sf_fix = Vec::with_capacity(spill.total_sf);

        let mut few_off = Vec::with_capacity(n + 1);
        let mut few_to = Vec::with_capacity(spill.total_norm);
        let mut few_var = Vec::with_capacity(spill.total_norm);
        let mut few_fix = Vec::with_capacity(spill.total_norm);

        let t_secs = |v: u16, f: u16| walk_secs(v as f32, f as f32, DEFAULT_SPEED_MPS);
        let mut sf_buf: Vec<(StopIdx, u16, u16)> = Vec::new();
        for rec in &spill.recs {
            normal_off.push(u32::try_from(normal_to.len()).expect("Footpaths.normal exceeds u32::MAX entries"));
            sf_off.push(u32::try_from(sf_to.len()).expect("Footpaths.step_free exceeds u32::MAX entries"));
            few_off.push(u32::try_from(few_to.len()).expect("Footpaths.few exceeds u32::MAX entries"));

            let nl = rec.norm_len as usize;
            let sl = rec.sf_len as usize;
            if nl == 0 && sl == 0 {
                continue;
            }
            let norm_off_b = rec.off as usize;
            let sf_off_b = norm_off_b + nl * 8;
            let norm_slice = &spill_bytes[norm_off_b..sf_off_b];
            let sf_slice = &spill_bytes[sf_off_b..sf_off_b + sl * 8];

            sf_buf.clear();
            for j in 0..sl {
                let (to, v, f) = decode_entry(sf_slice, j);
                sf_to.push(to);
                sf_var.push(v);
                sf_fix.push(f);
                sf_buf.push((to, v, f));
            }
            for j in 0..nl {
                let (to, v, f) = decode_entry(norm_slice, j);
                normal_to.push(to);
                normal_var.push(v);
                normal_fix.push(f);
                let (mut bv, mut bf) = (v, f);
                if let Some(&(_, sv, sf)) = sf_buf.iter().find(|&&(st, _, _)| st == to) {
                    if t_secs(sv, sf) <= t_secs(v, f) * 1.35 + 40.0 {
                        (bv, bf) = (sv, sf);
                    }
                }
                few_to.push(to);
                few_var.push(bv);
                few_fix.push(bf);
            }
        }
        normal_off.push(u32::try_from(normal_to.len()).expect("Footpaths.normal exceeds u32::MAX entries"));
        sf_off.push(u32::try_from(sf_to.len()).expect("Footpaths.step_free exceeds u32::MAX entries"));
        few_off.push(u32::try_from(few_to.len()).expect("Footpaths.few exceeds u32::MAX entries"));

        let mut walk_bbox = BBox::empty();
        for p in graph.nodes.iter().step_by(64) {
            walk_bbox.extend(p);
        }
        let data = LinkData {
            links: flat_links,
            side_strings,
            normal: Footpaths { off: normal_off.into(), to: normal_to.into(), var_m: normal_var.into(), fix_s: normal_fix.into(), derived: Default::default() },
            step_free: Footpaths { off: sf_off.into(), to: sf_to.into(), var_m: sf_var.into(), fix_s: sf_fix.into(), derived: Default::default() },
            few: Footpaths { off: few_off.into(), to: few_to.into(), var_m: few_var.into(), fix_s: few_fix.into(), derived: Default::default() },
            graph: graph_fp,
            timetable: tt.stops_fingerprint(),
            slopes: slopes_fp,
            walk_bbox,
        };
        mem_log("before-save-links");
        kante_core::io::save(links_path, LINKS_SCHEMA, &data)?;
        let LinkData { links: flat_links, side_strings, .. } = data;
        (flat_links, side_strings)
    };
    trim_os_heap();
    mem_log("after-save-links");

    // Stage 4: connected components (walkislands.bin).
    {
        let islands = router.islands_for_stops(&stop_edges);
        mem_log("after-islands");
        kante_core::io::save(islands_path, kante_walk::WALKISLANDS_SCHEMA, &islands)?;
    }
    drop(stop_edges);
    trim_os_heap();
    mem_log("after-save-islands");

    // Stage 5: assemble LinkCache from the spill file, drop spill mapping, and save links-cache.bin.
    {
        let stop_links: Vec<([u64; 2], StopLink)> = link_keys
            .into_iter()
            .zip(flat_links.iter())
            .map(|(k, l)| (k, unpack_stop_link(l, &side_strings)))
            .collect();
        drop(flat_links);
        drop(side_strings);

        let mut normal_off: Vec<u32> = Vec::with_capacity(n + 1);
        let mut normal_entries: Vec<(u32, u16, u16)> = Vec::with_capacity(spill.total_norm);
        let mut step_free_off: Vec<u32> = Vec::with_capacity(n + 1);
        let mut step_free_entries: Vec<(u32, u16, u16)> = Vec::with_capacity(spill.total_sf);

        for rec in &spill.recs {
            normal_off.push(u32::try_from(normal_entries.len()).expect("LinkCache.normal_entries exceeds u32::MAX"));
            step_free_off.push(u32::try_from(step_free_entries.len()).expect("LinkCache.step_free_entries exceeds u32::MAX"));
            let nl = rec.norm_len as usize;
            let sl = rec.sf_len as usize;
            if nl == 0 && sl == 0 {
                continue;
            }
            let nslots_b = rec.off as usize + (nl + sl) * 8;
            let sfslots_b = nslots_b + nl * 8;
            let nslots = &spill_bytes[nslots_b..sfslots_b];
            let sfslots = &spill_bytes[sfslots_b..sfslots_b + sl * 8];
            for j in 0..nl {
                normal_entries.push(decode_entry(nslots, j));
            }
            for j in 0..sl {
                step_free_entries.push(decode_entry(sfslots, j));
            }
        }
        normal_off.push(u32::try_from(normal_entries.len()).expect("LinkCache.normal_entries exceeds u32::MAX"));
        step_free_off.push(u32::try_from(step_free_entries.len()).expect("LinkCache.step_free_entries exceeds u32::MAX"));

        drop(spill_map);
        drop(spill_guard);

        let cache = LinkCache {
            graph_fp,
            extract_fp,
            attrs_fp,
            slopes_fp,
            max_transfer_s_bits: opts.max_transfer_s.to_bits(),
            cell_keys: cell_hashes.keys,
            cell_hashes: cell_hashes.hashes,
            stop_links,
            fp_keys: spill.fp_keys,
            normal_off,
            normal_entries,
            step_free_off,
            step_free_entries,
        };
        mem_log("before-save-cache");
        kante_core::io::save(cache_path, LINKS_CACHE_SCHEMA, &cache)?;
    }
    trim_os_heap();
    mem_log("after-save-cache");

    Ok(BuildLinksSummary {
        total_stops: n,
        linked_stops,
        normal_footpaths: spill.total_norm,
        step_free_footpaths: spill.total_sf,
        stats: IncrementalStats {
            total_stops: n,
            reused_links,
            computed_links,
            reused_footpaths: spill.reused_footpaths,
            computed_footpaths: spill.computed_footpaths,
        },
    })
}

pub fn link(tt: &Timetable, router: &WalkRouter, extract: &OsmExtract, opts: &LinkOptions) -> LinkData {
    link_incremental(tt, router, extract, opts, None).0
}

/// Incremental [`link`]: reuses per-stop [`StopLink`]s and [`Footpaths`] from `prev` whenever a stop's inputs,
/// its local walk-graph neighbourhood, and (for footpaths) its neighbouring stops did not change.
/// Produces output byte-for-byte identical to a clean [`link`] call.
pub fn link_incremental(tt: &Timetable, router: &WalkRouter, extract: &OsmExtract, opts: &LinkOptions, prev: Option<&LinkCache>) -> (LinkData, LinkCache, IncrementalStats) {
    assert!(tt.stops.len() < u32::MAX as usize, "timetable stop count exceeds u32::MAX");
    assert!(extract.platforms.len() < u32::MAX as usize, "OSM extract platform count exceeds u32::MAX");
    assert!(extract.carriageways.len() < u32::MAX as usize, "OSM extract carriageway count exceeds u32::MAX");
    let graph = router.graph();
    let graph_fp = graph_fingerprint(graph);
    let extract_fp = extract_fingerprint(extract);
    let attrs_fp = attrs_fingerprint(&graph.attrs);
    let slopes_fp = slopes_fingerprint(&graph.slopes);

    let cell_hashes = match prev {
        Some(c) if c.graph_fp == graph_fp && c.attrs_fp == attrs_fp && c.slopes_fp == slopes_fp && !c.cell_keys.is_empty() => {
            WalkCellHashes { keys: c.cell_keys.clone(), hashes: c.cell_hashes.clone() }
        }
        _ => WalkCellHashes::build(graph),
    };

    let n = tt.stops.len();
    let (flat_links, side_strings, link_keys, reused_links, computed_links) =
        compute_stop_links(tt, router, extract, graph_fp, extract_fp, attrs_fp, &cell_hashes, prev, None);

    // 2. Per-stop footpaths (normal + step-free), keyed by stop link, local walk hash, and canonically sorted neighbors.
    let grid = Grid::new(tt.stops.iter().enumerate().map(|(i, s)| (i as u32, s.pos)), 300.0);
    let normal_prof = WalkProfile::normal(DEFAULT_SPEED_MPS);
    let step_free_prof = WalkProfile::step_free(DEFAULT_SPEED_MPS);
    let radius = opts.max_transfer_s * DEFAULT_SPEED_MPS;
    // Walk search bound can reach up to ~3 * radius for same-station fallback or slack; hash covers it.
    let walk_hash_r = (3.0 * radius as f64).max(1024.0);
    let prev_fp: FxHashMap<[u64; 2], usize> = match prev {
        Some(c) if c.max_transfer_s_bits == opts.max_transfer_s.to_bits() => {
            c.fp_keys.iter().enumerate().map(|(i, &k)| (k, i)).collect()
        }
        _ => FxHashMap::default(),
    };

    let all_stops: Vec<usize> = (0..n).collect();
    let batches = spatial_batches(tt, &all_stops, FP_BATCH_TILE_M, FP_BATCH_STOPS);
    let mut per_stop: Vec<Option<BatchFpRow>> = (0..n).map(|_| None).collect();
    for batch in &batches {
        let rows: Vec<BatchFpRow> = batch
            .par_iter()
            .map(|&i| {
                let s = i as u32;
                let stop = &tt.stops[i];
                if stop.pos.is_none() {
                    return BatchFpRow { stop: i, fp_key: [0, 0], reused: true, norm_slots: Vec::new(), sf_slots: Vec::new(), norm_row: Vec::new(), sf_row: Vec::new() };
                }
                let mut near: Vec<StopIdx> = Vec::new();
                grid.around(&stop.pos, radius, |t| {
                    if t != s && tt.stops[t as usize].pos.dist_m(&stop.pos) <= radius {
                        near.push(t);
                    }
                });
                near.sort_unstable_by_key(|&t| neighbor_canon(tt, &flat_links, stop.station, t));
                let wl = cell_hashes.local_hash(stop.pos, walk_hash_r);
                let fp_key = footpath_key(stop, &flat_links[i], opts.max_transfer_s, wl, tt, &flat_links, &near);
                let (reused, norm_slots, sf_slots) = match (prev, prev_fp.get(&fp_key)) {
                    (Some(c), Some(&pi)) => {
                        let ns = c.normal_entries[c.normal_off[pi] as usize..c.normal_off[pi + 1] as usize].to_vec();
                        let sfs = c.step_free_entries[c.step_free_off[pi] as usize..c.step_free_off[pi + 1] as usize].to_vec();
                        (true, ns, sfs)
                    }
                    _ => {
                        let ns = footpaths_for_stop(tt, router, &flat_links, s, &near, &normal_prof, opts.max_transfer_s, None);
                        let sfs = footpaths_for_stop(tt, router, &flat_links, s, &near, &step_free_prof, opts.max_transfer_s, Some(&ns));
                        (false, ns, sfs)
                    }
                };
                let mut norm_row: Vec<(StopIdx, u16, u16)> = norm_slots.iter().map(|&(slot, v, f)| (near[slot as usize], v, f)).collect();
                norm_row.sort_unstable();
                let mut sf_row: Vec<(StopIdx, u16, u16)> = sf_slots.iter().map(|&(slot, v, f)| (near[slot as usize], v, f)).collect();
                sf_row.sort_unstable();
                BatchFpRow { stop: i, fp_key, reused, norm_slots, sf_slots, norm_row, sf_row }
            })
            .collect();
        for r in rows {
            let s = r.stop;
            per_stop[s] = Some(r);
        }
        kante_core::pool::trim(Duration::ZERO);
    }

    let mut normal = Footpaths { off: Vec::with_capacity(n + 1).into(), ..Default::default() };
    let mut step_free = Footpaths { off: Vec::with_capacity(n + 1).into(), ..Default::default() };
    let mut fp_keys: Vec<[u64; 2]> = Vec::with_capacity(n);
    let mut normal_off: Vec<u32> = Vec::with_capacity(n + 1);
    let mut normal_entries: Vec<(u32, u16, u16)> = Vec::new();
    let mut step_free_off: Vec<u32> = Vec::with_capacity(n + 1);
    let mut step_free_entries: Vec<(u32, u16, u16)> = Vec::new();
    let mut reused_footpaths = 0usize;
    let mut computed_footpaths = 0usize;

    for row in per_stop.into_iter().map(Option::unwrap) {
        if row.reused {
            reused_footpaths += 1;
        } else {
            computed_footpaths += 1;
        }
        normal.off.push(u32::try_from(normal.to.len()).expect("Footpaths.normal exceeds u32::MAX entries"));
        for (t, v, f) in row.norm_row {
            normal.to.push(t);
            normal.var_m.push(v);
            normal.fix_s.push(f);
        }
        step_free.off.push(u32::try_from(step_free.to.len()).expect("Footpaths.step_free exceeds u32::MAX entries"));
        for (t, v, f) in row.sf_row {
            step_free.to.push(t);
            step_free.var_m.push(v);
            step_free.fix_s.push(f);
        }
        fp_keys.push(row.fp_key);
        normal_off.push(u32::try_from(normal_entries.len()).expect("LinkCache.normal_entries exceeds u32::MAX"));
        normal_entries.extend(row.norm_slots);
        step_free_off.push(u32::try_from(step_free_entries.len()).expect("LinkCache.step_free_entries exceeds u32::MAX"));
        step_free_entries.extend(row.sf_slots);
    }
    normal.off.push(u32::try_from(normal.to.len()).expect("Footpaths.normal exceeds u32::MAX entries"));
    step_free.off.push(u32::try_from(step_free.to.len()).expect("Footpaths.step_free exceeds u32::MAX entries"));
    normal_off.push(u32::try_from(normal_entries.len()).expect("LinkCache.normal_entries exceeds u32::MAX"));
    step_free_off.push(u32::try_from(step_free_entries.len()).expect("LinkCache.step_free_entries exceeds u32::MAX"));

    let stop_links: Vec<([u64; 2], StopLink)> = link_keys
        .into_iter()
        .zip(flat_links.iter())
        .map(|(k, l)| (k, unpack_stop_link(l, &side_strings)))
        .collect();
    let cache = LinkCache {
        graph_fp,
        extract_fp,
        attrs_fp,
        slopes_fp,
        max_transfer_s_bits: opts.max_transfer_s.to_bits(),
        cell_keys: cell_hashes.keys,
        cell_hashes: cell_hashes.hashes,
        stop_links,
        fp_keys,
        normal_off,
        normal_entries,
        step_free_off,
        step_free_entries,
    };
    let few = Footpaths::merge_few(&normal, &step_free);
    let mut walk_bbox = kante_core::geo::BBox::empty();
    for n in graph.nodes.iter().step_by(64) {
        walk_bbox.extend(n);
    }
    let data = LinkData {
        links: flat_links,
        side_strings,
        normal,
        step_free,
        few,
        graph: graph_fp,
        timetable: tt.stops_fingerprint(),
        slopes: slopes_fp,
        walk_bbox,
    };
    let stats = IncrementalStats { total_stops: n, reused_links, computed_links, reused_footpaths, computed_footpaths };
    (data, cache, stats)
}

/// Human-readable summary of how well the linking went, for the build log.
/// The first line is the overall count; the rest breaks it down by mode and
/// lists the stops of the 30 busiest stations that stand more than 25 m from
/// their registry coordinate, so a regression in the matching rules shows up
/// as a diff of this text.
pub fn report(tt: &Timetable, data: &LinkData) -> String {
    use std::fmt::Write;
    let mut by = [0usize; 4];
    let mut far = 0;
    let mut side = 0;
    // per mode: [sloid, label, nearest, unlinked, far, with side]
    let mut modes: Vec<(Mode, [usize; 6])> = Mode::ALL.iter().map(|m| (*m, [0; 6])).collect();
    let mut none_mode = [0usize; 6];
    for (stop, l) in tt.stops.iter().zip(data.links.iter()) {
        by[l.matched as usize] += 1;
        let is_far = l.matched != LinkMatch::None && l.snap_dist_m > 25.0;
        far += is_far as usize;
        side += (l.side_side <= 7) as usize;
        // A stop counts under its first mode (rail before tram before bus …).
        let row = match modes.iter_mut().find(|(m, _)| stop.modes & m.bit() != 0) {
            Some((_, row)) => row,
            None => &mut none_mode,
        };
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
    let mut lines: Vec<String> = Vec::new();
    for &i in busiest.iter().take(30) {
        let name = tt.station_name(i as StationIdx);
        for &s in tt.station_stops(i as StationIdx) {
            let l = &data.links[s as usize];
            if l.matched == LinkMatch::None {
                lines.push(format!("{name} [{}]: unlinked", tt.stop_label(s)));
            } else if l.snap_dist_m > 25.0 {
                lines.push(format!("{name} [{}]: {:.0} m ({:?})", tt.stop_label(s), l.snap_dist_m, l.matched));
            }
        }
    }
    let _ = write!(out, "\n  30 busiest stations: {} stops unlinked or more than 25 m from their registry point{}", lines.len(), if lines.is_empty() { "" } else { ":" });
    for l in lines {
        let _ = write!(out, "\n    {l}");
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::Arc;

    const LAT0: f64 = 46.948;
    const LON0: f64 = 7.44;
    fn pt(x: f32, y: f32) -> LatLon {
        LocalFrame::at_deg(LAT0, LON0).ll((x as f64, y as f64))
    }

    /// A small world: nodes, walk edges and carriageways given in metres.
    #[derive(Default)]
    struct World {
        g: WalkGraph,
        x: OsmExtract,
        tt: Timetable,
    }

    impl World {
        fn new() -> World {
            let mut w = World::default();
            w.g.names.push(String::new());
            w.x.carriageway_names.push(String::new());
            w
        }
        fn node(&mut self, x: f32, y: f32) -> u32 {
            self.g.nodes.push(pt(x, y));
            self.g.node_flags.push(0);
            self.g.nodes.len() as u32 - 1
        }
        fn edge(&mut self, a: u32, b: u32, kind: EdgeKind, level: Level2) -> u32 {
            let off = self.g.geom.len() as u32;
            let (pa, pb) = (self.g.nodes[a as usize], self.g.nodes[b as usize]);
            self.g.geom.extend([pa, pb]);
            self.g.edges.push(WalkEdge { a, b, geom_off: off, geom_len: 2, kind, level_a: level, level_b: level, steps: 0, flags: 0, len_dm: (pa.dist_m(&pb) * 10.0).round() as u32, name: 0 });
            self.g.edge_way.push(self.g.edges.len() as i64);
            self.g.edges.len() as u32 - 1
        }
        /// A straight way of `n` edges from (x0, y) to (x1, y); returns its edges.
        fn way(&mut self, x0: f32, x1: f32, y: f32, n: usize, kind: EdgeKind, level: Level2) -> Vec<u32> {
            let nodes: Vec<u32> = (0..=n).map(|i| self.node(x0 + (x1 - x0) * i as f32 / n as f32, y)).collect();
            nodes.windows(2).map(|w| self.edge(w[0], w[1], kind, level)).collect()
        }
        fn line(&mut self, kind: CarriagewayKind, name: &str, pts: &[(f32, f32)]) {
            let name = if name.is_empty() {
                0
            } else {
                self.x.carriageway_names.push(name.to_string());
                self.x.carriageway_names.len() as u32 - 1
            };
            let off = self.x.carriageway_geom.len() as u32;
            self.x.carriageway_geom.extend(pts.iter().map(|&(x, y)| pt(x, y)));
            self.x.carriageways.push(Carriageway { kind, geom_off: off, geom_len: pts.len() as u16, name, off_ground: false });
        }
        fn stop(&mut self, x: f32, y: f32, label: &str, mode: Mode) -> usize {
            if self.tt.stations.is_empty() {
                let gi = self.tt.push_meta_str("st");
                let nm = self.tt.push_meta_str("Test");
                self.tt.stations.push(Station { gtfs_id: gi, name: nm, pos: pt(0.0, 0.0), didok: 8500001, weight: 1, modes: 0, pad: 0 });
            }
            let i = self.tt.stops.len();
            let gi = self.tt.push_meta_str(&format!("s{i}"));
            let sl = self.tt.push_meta_str(&format!("ch:1:sloid:1:0:{i}"));
            let lb = self.tt.push_meta_str(label);
            let sec = self.tt.push_meta_str("");
            self.tt.stops.push(Stop { gtfs_id: gi, sloid: sl, station: 0, pos: pt(x, y), label: lb, sectors: sec, precision: Precision::Edge, compass: -1, access: QuayAccess::Unknown, modes: mode.bit(), pad: [0; 2] });
            self.tt.rebuild_station_stops();
            i
        }
        fn link(mut self) -> (LinkData, WalkGraph) {
            let n = self.g.nodes.len();
            let mut off = vec![0u32; n + 1];
            for ed in &self.g.edges {
                off[ed.a as usize + 1] += 1;
                off[ed.b as usize + 1] += 1;
            }
            for i in 1..=n {
                off[i] += off[i - 1];
            }
            let mut adj = vec![0u32; off[n] as usize];
            let mut cur = off.clone();
            for (e, ed) in self.g.edges.iter().enumerate() {
                for node in [ed.a, ed.b] {
                    adj[cur[node as usize] as usize] = e as u32;
                    cur[node as usize] += 1;
                }
            }
            self.g.adj_off = off.into();
            self.g.adj = adj.into();
            let router = WalkRouter::new(Arc::new(self.g.clone()));
            (link(&self.tt, &router, &self.x, &LinkOptions::default()), self.g)
        }
    }

    /// Joins the west ends of several ways so that they form one network
    /// (and makes it big enough to count as the main one).
    fn join(w: &mut World, firsts: &[u32]) {
        for pair in firsts.windows(2) {
            let (a, b) = (w.g.edges[pair[0] as usize].a, w.g.edges[pair[1] as usize].a);
            w.edge(a, b, EdgeKind::Footway, LEVEL_NONE);
        }
    }

    /// A long diagonal segment is indexed along its length (it was dropped once its box passed 400 cells), and
    /// only there; a long straight one as before.
    #[test]
    fn long_segments_are_indexed_where_they_run() {
        let cells = |a, b| {
            let mut v = Vec::new();
            seg_cells(64.0, a, b, |c| v.push(c));
            v
        };
        let diag = cells((10.0, 10.0), (3000.0, 2000.0));
        assert!(diag.contains(&(23, 15)), "its middle (1505, 1005)");
        assert!(diag.contains(&(0, 0)) && diag.contains(&(46, 31)), "both ends");
        assert!(!diag.contains(&(0, 31)) && !diag.contains(&(46, 0)), "not its box's far corners");
        assert!(diag.len() < 200, "{} cells", diag.len());
        let back = cells((3000.0, 2000.0), (10.0, 10.0));
        assert_eq!(back.len(), diag.len());
        assert_eq!(cells((0.0, 5.0), (6400.0, 5.0)).len(), 101);
        assert_eq!(cells((5.0, 0.0), (5.0, 6400.0)).len(), 101);
        assert_eq!(cells((1.0, 1.0), (200.0, 130.0)).len(), 4 * 3, "a short one keeps its box");
    }

    #[test]
    fn labels() {
        let refs = |v: &[&str]| v.iter().map(|s| s.to_string()).collect::<Vec<_>>();
        assert!(label_matches("7", &refs(&["7", "8"])));
        assert!(label_matches("k1", &refs(&["K1"])));
        assert!(label_matches("41/42", &refs(&["41", "42"])) && label_matches("41/42", &refs(&["42"])));
        assert!(!label_matches("4", &refs(&["41", "42"])) && !label_matches("", &refs(&[""])) && !label_matches("/", &refs(&["1"])));
    }

    #[test]
    fn stays_on_its_own_side_of_the_road() {
        // A main road W–E without pavement on the south side: a pavement 5 m
        // north of the centre line, a field path 28 m south of it.
        let mut w = World::new();
        let road = w.way(0.0, 400.0, 0.0, 80, EdgeKind::RoadBusy, LEVEL_NONE);
        let pavement = w.way(0.0, 400.0, 5.0, 80, EdgeKind::Sidewalk, LEVEL_NONE);
        let path = w.way(0.0, 400.0, -28.0, 80, EdgeKind::Path, LEVEL_NONE);
        join(&mut w, &[road[0], pavement[0], path[0]]);
        w.line(CarriagewayKind::Road, "Hauptstrasse", &[(0.0, 0.0), (400.0, 0.0)]);
        let south = w.stop(200.0, -4.0, "", Mode::Bus);
        let north = w.stop(210.0, 4.0, "", Mode::Bus);
        let centre = w.stop(120.0, 0.3, "", Mode::Bus);
        let (data, g) = w.link();
        let kind = |i: usize| g.edges[data.links[i].snap_edge as usize].kind;
        // The south stop stays on its road: not across it, not on the path.
        assert_eq!(kind(south), EdgeKind::RoadBusy);
        assert!((data.links[south].snap_dist_m - 4.0).abs() < 0.3);
        assert_eq!((data.links[south].side_side, data.side_street(&data.links[south]), data.links[south].side_ref_kind), (4, "Hauptstrasse", 0));
        assert_eq!(kind(north), EdgeKind::Sidewalk);
        assert_eq!((data.links[north].side_side, data.side_street(&data.links[north])), (0, "Hauptstrasse"));
        // On the centre line: stands on the pavement, but claims no side.
        assert_eq!(kind(centre), EdgeKind::Sidewalk);
        assert_eq!((data.links[centre].side_side, data.side_street(&data.links[centre])), (255, "Hauptstrasse"));
        // All three reach each other, there and back alike.
        for a in 0..3u32 {
            for b in 0..3u32 {
                if a != b {
                    assert_eq!(data.normal.get(a, b), data.normal.get(b, a));
                    assert!(data.normal.get(a, b).is_some() && data.step_free.get(a, b).is_some());
                }
            }
        }
    }

    #[test]
    fn platforms_levels_and_tracks() {
        // Two side platforms either side of a double track, an underpass
        // footway on level −1 right below the northern one, and a bus stop
        // beside the southern platform.
        let mut w = World::new();
        let p1 = w.way(0.0, 300.0, 6.0, 60, EdgeKind::Platform, LEVEL_NONE);
        let p2 = w.way(0.0, 300.0, -6.0, 60, EdgeKind::Platform, LEVEL_NONE);
        let under = w.way(0.0, 300.0, 6.5, 60, EdgeKind::Footway, -2);
        let street = w.way(0.0, 300.0, -16.0, 60, EdgeKind::Sidewalk, LEVEL_NONE);
        join(&mut w, &[p1[0], p2[0], under[0], street[0]]);
        for (y, name) in [(2.0, ""), (-2.0, "")] {
            w.line(CarriagewayKind::RailTrack, name, &[(0.0, y), (300.0, y)]);
        }
        w.line(CarriagewayKind::Road, "Bahnhofstrasse", &[(0.0, -20.0), (300.0, -20.0)]);
        for (edges, r, modes) in [(&p1, "1", 4u8), (&p2, "2", 4u8)] {
            w.x.platforms.push(OsmPlatform { kind: PlatformKind::PlatformWay, osm_type: 1, osm_id: 100 + modes as i64 + r.parse::<i64>().unwrap(), pos: pt(150.0, if r == "1" { 6.0 } else { -6.0 }), level: LEVEL_NONE, refs: vec![r.to_string()], name: String::new(), sloid: String::new(), uic_ref: 0, modes, edges: edges.to_vec() });
        }
        w.x.platforms.sort_by_key(|p| (p.osm_type, p.osm_id));
        // Registry points on the platform edges, 3.5 m from the platform lines.
        let t1 = w.stop(100.0, 2.6, "1", Mode::Rail);
        let t2 = w.stop(100.0, -2.6, "2", Mode::Rail);
        // An unsigned rail stop on the southern edge: nearest platform, not across the tracks.
        let t0 = w.stop(180.0, -1.0, "", Mode::Rail);
        let bus = w.stop(60.0, -11.0, "", Mode::Bus);
        let (data, g) = w.link();
        let edge = |i: usize| data.links[i].snap_edge;
        assert!(p1.contains(&edge(t1)) && data.links[t1].matched == LinkMatch::Label);
        assert!(p2.contains(&edge(t2)) && data.links[t2].matched == LinkMatch::Label);
        // Never the underpass 0.5 m beside the platform line.
        assert!(g.edges[edge(t1) as usize].level_a == LEVEL_NONE);
        assert!(p2.contains(&edge(t0)), "{:?}", g.edges[edge(t0) as usize].kind);
        // The bus stop waits on the pavement, not on the railway platform 5 m away.
        assert!(street.contains(&edge(bus)), "{:?}", g.edges[edge(bus) as usize].kind);
        // Side platforms: track 1 is north of the tracks, track 2 south; no street for trains.
        assert_eq!((data.links[t1].side_side, data.links[t1].side_ref_kind, data.side_street(&data.links[t1])), (0, 2, ""));
        assert_eq!(data.links[t2].side_side, 4);
        assert_eq!((data.links[bus].side_side, data.side_street(&data.links[bus])), (0, "Bahnhofstrasse"));
    }

    #[test]
    fn geometry_helpers() {
        let seg = |kind, a, b| Seg { cw: 0, kind, name: 0, a, b };
        let road = [seg(CarriagewayKind::Road, (-50.0, 0.0), (50.0, 0.0))];
        // across the road / on the same side / onto the road itself / pole on the line
        assert_eq!(crossing_penalty(&road, (0.0, -4.0), (3.0, 6.0), false), 25.0);
        assert_eq!(crossing_penalty(&road, (0.0, -4.0), (10.0, -9.0), false), 0.0);
        assert_eq!(crossing_penalty(&road, (0.0, -4.0), (0.0, 0.0), false), 0.0);
        assert_eq!(crossing_penalty(&road, (0.0, -0.5), (0.0, 6.0), false), 0.0);
        assert_eq!(crossing_penalty(&road, (0.0, -4.0), (3.0, 6.0), true), 0.0);
        let rail = [seg(CarriagewayKind::RailTrack, (-50.0, 0.0), (50.0, 0.0))];
        assert_eq!(crossing_penalty(&rail, (0.0, -3.0), (0.0, 8.0), true), 60.0);
        // West → east line: a point to the north is on its left, side bearing north.
        let p = project((10.0, 5.0), &road[0]);
        assert!(p.left && p.inside && (p.dist - 5.0).abs() < 1e-3 && angle_between(p.side_bearing(), 0.0) < 0.1 && (p.bearing - 90.0).abs() < 0.1);
        let q = project((60.0, -5.0), &road[0]);
        assert!(!q.left && !q.inside && angle_between(q.side_bearing(), 180.0) < 0.1);
        assert!((angle_between(350.0, 10.0) - 20.0).abs() < 1e-3);
    }

    #[test]
    fn grid_and_lines_are_exact_at_flensburg_latitude() {
        let f = LocalFrame::at_deg(54.7836, 9.4321);
        let p0 = f.ll((0.0, 0.0));
        // 920 m east: within 936 m (720 s * 1.3 m/s), but in legacy Swiss xy() it looked like 1093 m and was missed.
        let p1 = f.ll((920.0, 0.0));
        let g = Grid::new([(0u32, p0), (1u32, p1)].into_iter(), 300.0);
        let mut found = Vec::new();
        g.around(&p0, 936.0, |i| found.push(i));
        assert!(found.contains(&1), "920 m east stop must be found within 936 m at 54.8°N: {found:?}");
    }

    #[test]
    fn incremental_link_is_byte_identical_to_clean_run() {
        // Two separate neighbourhoods 2 km apart: cluster A around x=0..300, cluster B around x=2000..2300.
        let mut w = World::new();
        let wa = w.way(0.0, 300.0, 0.0, 60, EdgeKind::Footway, LEVEL_NONE);
        let wb = w.way(2000.0, 2300.0, 0.0, 60, EdgeKind::Footway, LEVEL_NONE);
        let bridge = w.way(300.0, 2000.0, 0.0, 60, EdgeKind::Footway, LEVEL_NONE);
        join(&mut w, &[wa[0], bridge[0], wb[0]]);
        w.line(CarriagewayKind::Road, "A-Strasse", &[(0.0, -5.0), (300.0, -5.0)]);
        w.line(CarriagewayKind::Road, "B-Strasse", &[(2000.0, -5.0), (2300.0, -5.0)]);
        // Stops in cluster A (0, 1, 2) and cluster B (3, 4).
        w.stop(50.0, 1.0, "A1", Mode::Bus);
        w.stop(150.0, 1.0, "A2", Mode::Bus);
        w.stop(250.0, 1.0, "A3", Mode::Bus);
        w.stop(2050.0, 1.0, "B1", Mode::Bus);
        w.stop(2200.0, 1.0, "B2", Mode::Bus);

        // Finalise WalkGraph adjacency.
        let n = w.g.nodes.len();
        let mut off = vec![0u32; n + 1];
        for ed in &w.g.edges {
            off[ed.a as usize + 1] += 1;
            off[ed.b as usize + 1] += 1;
        }
        for i in 1..=n {
            off[i] += off[i - 1];
        }
        let mut adj = vec![0u32; off[n] as usize];
        let mut cur = off.clone();
        for (e, ed) in w.g.edges.iter().enumerate() {
            for node in [ed.a, ed.b] {
                adj[cur[node as usize] as usize] = e as u32;
                cur[node as usize] += 1;
            }
        }
        w.g.adj_off = off.into();
        w.g.adj = adj.into();
        let router = WalkRouter::new(Arc::new(w.g.clone()));
        let opts = LinkOptions::default();

        // 1. Initial clean run.
        let (clean1, cache1, st1) = link_incremental(&w.tt, &router, &w.x, &opts, None);
        assert_eq!((st1.reused_links, st1.computed_links, st1.reused_footpaths, st1.computed_footpaths), (0, 5, 0, 5));

        // 2. Identical timetable: 100% cache hit, byte-for-byte identical.
        let (inc_same, _, st_same) = link_incremental(&w.tt, &router, &w.x, &opts, Some(&cache1));
        assert_eq!((st_same.reused_links, st_same.computed_links, st_same.reused_footpaths, st_same.computed_footpaths), (5, 0, 5, 0));
        let dir = std::env::temp_dir().join(format!("kante-link-inc-test-{}", std::process::id()));
        let p_a = dir.join("a.bin");
        let p_b = dir.join("b.bin");
        kante_core::io::save(&p_a, LINKS_SCHEMA, &clean1).unwrap();
        kante_core::io::save(&p_b, LINKS_SCHEMA, &inc_same).unwrap();
        assert_eq!(std::fs::read(&p_a).unwrap(), std::fs::read(&p_b).unwrap(), "identical timetable must be byte-for-byte identical");

        // 3. Mutate timetable: insert a new stop at index 0 (shifts every StopIdx by +1!),
        //    move A2 by 25 m, remove A3; leave cluster B (B1, B2) untouched 2 km away.
        let mut tt2 = w.tt.clone();
        let gi = tt2.push_meta_str("s_new");
        let sl = tt2.push_meta_str("ch:1:sloid:1:0:99");
        let lb = tt2.push_meta_str("A0");
        let sec = tt2.push_meta_str("");
        tt2.stops.to_mut().remove(2); // remove A3
        tt2.stops.to_mut()[1].pos = pt(175.0, 1.0); // move A2
        tt2.stops.to_mut().insert(
            0,
            Stop {
                gtfs_id: gi,
                sloid: sl,
                station: 0,
                pos: pt(20.0, 1.0),
                label: lb,
                sectors: sec,
                precision: Precision::Edge,
                compass: -1,
                access: QuayAccess::Unknown,
                modes: Mode::Bus.bit(),
                pad: [0; 2],
            },
        );
        tt2.rebuild_station_stops();

        let (inc2, _, st2) = link_incremental(&tt2, &router, &w.x, &opts, Some(&cache1));
        let clean2 = link(&tt2, &router, &w.x, &opts);
        // Unchanged stops (A1, B1, B2) reuse StopLink; cluster B (B1, B2) reuses Footpaths despite index shift;
        // cluster A stops (A0, A1, A2) recompute Footpaths because neighbours changed!
        assert_eq!(st2.reused_links, 3, "A1, B1, B2 links reused: {st2:?}");
        assert_eq!(st2.computed_links, 2, "A0 and moved A2 links recomputed: {st2:?}");
        assert_eq!(st2.reused_footpaths, 2, "B1 and B2 footpaths reused despite StopIdx shift: {st2:?}");
        assert_eq!(st2.computed_footpaths, 3, "A0, A1 (neighbour moved/removed), A2 footpaths recomputed: {st2:?}");
        kante_core::io::save(&p_a, LINKS_SCHEMA, &clean2).unwrap();
        kante_core::io::save(&p_b, LINKS_SCHEMA, &inc2).unwrap();
        assert_eq!(std::fs::read(&p_a).unwrap(), std::fs::read(&p_b).unwrap(), "incremental run must be byte-for-byte identical to clean run");
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn build_links_files_matches_link_incremental_byte_for_byte() {
        let mut w = World::new();
        w.way(0.0, 200.0, 0.0, 8, EdgeKind::Footway, 0);
        w.way(5000.0, 5200.0, 0.0, 8, EdgeKind::Footway, 0);
        w.line(CarriagewayKind::Road, "Hauptstrasse", &[(0.0, -5.0), (200.0, -5.0)]);
        w.line(CarriagewayKind::Road, "Bahnhofstrasse", &[(5000.0, -5.0), (5200.0, -5.0)]);
        w.stop(20.0, 0.0, "A", Mode::Bus);
        w.stop(80.0, 0.0, "B", Mode::Bus);
        w.stop(5030.0, 0.0, "C", Mode::Bus);
        w.stop(5100.0, 0.0, "D", Mode::Bus);
        let n = w.g.nodes.len();
        let mut off = vec![0u32; n + 1];
        for ed in &w.g.edges {
            off[ed.a as usize + 1] += 1;
            off[ed.b as usize + 1] += 1;
        }
        for i in 0..n {
            off[i + 1] += off[i];
        }
        let mut cur = off.clone();
        let mut adj = vec![0u32; w.g.edges.len() * 2];
        for (ei, ed) in w.g.edges.iter().enumerate() {
            adj[cur[ed.a as usize] as usize] = ei as u32;
            cur[ed.a as usize] += 1;
            adj[cur[ed.b as usize] as usize] = ei as u32;
            cur[ed.b as usize] += 1;
        }
        w.g.adj_off = off.into();
        w.g.adj = adj.into();
        let router = WalkRouter::new(Arc::new(w.g));
        let opts = LinkOptions { max_transfer_s: 300.0 };

        let dir = std::env::temp_dir().join(format!("kante-link-files-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let extract_p = dir.join("osm-extract.bin");
        kante_core::io::save(&extract_p, EXTRACT_SCHEMA, &w.x).unwrap();

        let (ref_links, ref_cache, _) = link_incremental(&w.tt, &router, &w.x, &opts, None);
        let ref_edges: Vec<u32> = ref_links.links.iter().filter(|l| l.matched != LinkMatch::None).map(|l| l.snap_edge).collect();
        let ref_islands = router.islands_for_stops(&ref_edges);
        let p_ref_links = dir.join("ref-links.bin");
        let p_ref_islands = dir.join("ref-islands.bin");
        let p_ref_cache = dir.join("ref-cache.bin");
        kante_core::io::save(&p_ref_links, LINKS_SCHEMA, &ref_links).unwrap();
        kante_core::io::save(&p_ref_islands, kante_walk::WALKISLANDS_SCHEMA, &ref_islands).unwrap();
        kante_core::io::save(&p_ref_cache, LINKS_CACHE_SCHEMA, &ref_cache).unwrap();

        let p_links = dir.join("links.bin");
        let p_islands = dir.join("walkislands.bin");
        let p_cache = dir.join("links-cache.bin");
        let s1 = build_links_files(&w.tt, &router, &extract_p, &opts, &p_links, &p_islands, &p_cache, true).unwrap();
        assert_eq!(s1.stats.computed_links, 4);
        assert_eq!(s1.stats.computed_footpaths, 4);
        assert_eq!(std::fs::read(&p_links).unwrap(), std::fs::read(&p_ref_links).unwrap(), "clean links.bin must match");
        assert_eq!(std::fs::read(&p_islands).unwrap(), std::fs::read(&p_ref_islands).unwrap(), "clean walkislands.bin must match");
        assert_eq!(std::fs::read(&p_cache).unwrap(), std::fs::read(&p_ref_cache).unwrap(), "clean links-cache.bin must match");

        // Incremental run reusing everything unchanged must remain byte-for-byte identical.
        let s2 = build_links_files(&w.tt, &router, &extract_p, &opts, &p_links, &p_islands, &p_cache, false).unwrap();
        assert_eq!(s2.stats.reused_links, 4);
        assert_eq!(s2.stats.reused_footpaths, 4);
        assert_eq!(std::fs::read(&p_links).unwrap(), std::fs::read(&p_ref_links).unwrap(), "incremental links.bin must match");
        assert_eq!(std::fs::read(&p_islands).unwrap(), std::fs::read(&p_ref_islands).unwrap(), "incremental walkislands.bin must match");
        assert_eq!(std::fs::read(&p_cache).unwrap(), std::fs::read(&p_ref_cache).unwrap(), "incremental links-cache.bin must match");

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn side_of_is_invariant_to_extra_distant_carriageways() {
        // Two named streets meet at a shared junction node (0, 10) right beside a bus stop at (0, 0),
        // giving an exact distance tie (10 m). Adding unrelated carriageways elsewhere in the map
        // shifts every carriageway's index (`cw`) and used to scramble `FxHashMap<u32, Proj>` bucket
        // order in `side_of`, flipping the chosen street and compass side.
        let build = |extra_distant: usize| {
            let mut w = World::new();
            w.way(-50.0, 50.0, 0.0, 4, EdgeKind::Sidewalk, 0);
            for k in 0..extra_distant {
                let x = 50_000.0 + k as f32 * 20.0;
                w.line(CarriagewayKind::Road, "Distantstrasse", &[(x, 0.0), (x + 10.0, 0.0)]);
            }
            // Unnamed lane right beside the stop, plus two named streets meeting at (0, 10).
            w.line(CarriagewayKind::Road, "", &[(-20.0, 5.0), (20.0, 5.0)]);
            w.line(CarriagewayKind::Road, "Hornbachstrasse", &[(20.0, 10.0), (0.0, 10.0)]);
            w.line(CarriagewayKind::Road, "Bellerivestrasse", &[(0.0, 10.0), (0.0, 30.0)]);
            w.stop(0.0, 0.0, "A", Mode::Bus);
            let (data, _) = w.link();
            let l = &data.links[0];
            (l.side_side, data.side_street(l).to_string(), data.side_place(l).to_string(), l.side_line_bearing)
        };
        let baseline = build(0);
        assert_ne!(baseline.0, 255, "expected a resolved side");
        for extra in [1, 2, 3, 5, 7, 13, 31, 64, 127] {
            assert_eq!(
                build(extra),
                baseline,
                "side_of changed when {extra} unrelated distant carriageways were added"
            );
        }
    }

    /// Real-extract proof at Bremen (53.08°N) and shifted north to Flensburg (54.78°N):
    /// indexed WalkRouter::snap_candidates matches brute force over all edges on every query.
    #[test]
    #[ignore]
    fn bremen_and_flensburg_snap_matches_brute_force() {
        let path = std::env::var("KANTE_BREMEN_PBF")
            .unwrap_or_else(|_| r"C:\Users\samue\dach-data\raw\osm\bremen-latest.osm.pbf".to_string());
        let pbf = std::path::PathBuf::from(&path);
        assert!(pbf.exists(), "missing real extract at {}", pbf.display());
        let (g, _extract) = kante_osm::import(&kante_osm::OsmOptions { pbfs: vec![pbf], bbox: None }).unwrap();
        let n_edges = g.edges.len();
        assert!(n_edges > 50_000, "expected full Bremen walk graph, got {n_edges} edges");

        let check_graph = |label: &str, graph: WalkGraph| {
            let t0 = std::time::Instant::now();
            let router = WalkRouter::new(Arc::new(graph));
            let build_s = t0.elapsed().as_secs_f32();
            let stats = router.index_stats();
            let g = router.graph();
            // Pick 200 query points: deterministic spread over nodes + random offsets up to 300 m.
            let mut seed = 0x5478_1234u64;
            let mut next_f = || -> f64 {
                seed = seed.wrapping_mul(6364136223846793005).wrapping_add(1442695040888963407);
                ((seed >> 11) as f64) / ((1u64 << 53) as f64)
            };
            let t_snap = std::time::Instant::now();
            let mut checked = 0usize;
            for i in 0..200usize {
                let base = g.nodes[(i * 997) % g.nodes.len()];
                let lf = LocalFrame::new(base);
                let ang = next_f() * std::f64::consts::TAU;
                let dist = next_f() * 300.0;
                let p = lf.ll((dist * ang.cos(), dist * ang.sin()));
                let max_dist_m = [60.0, 250.0, 600.0, 1000.0][i % 4];
                let opts = SnapOptions { max_dist_m, level: None, profile: None, exclude_kinds: 0 };
                let got = router.snap_candidates(p, &opts, 6);

                let pf = LocalFrame::new(p);
                let mut bf: Vec<(f32, u32)> = Vec::new();
                for e in 0..g.edges.len() as u32 {
                    let pts = g.edge_geom(e);
                    let mut best = f32::INFINITY;
                    let (mut ax, mut ay) = pf.xy32(pts[0]);
                    if pts.len() == 1 {
                        best = (ax * ax + ay * ay).sqrt();
                    } else {
                        for q in &pts[1..] {
                            let (bx, by) = pf.xy32(*q);
                            let t = planar::seg_t((0.0, 0.0), (ax, ay), (bx, by));
                            let (qx, qy) = planar::lerp((ax, ay), (bx, by), t);
                            best = best.min((qx * qx + qy * qy).sqrt());
                            ax = bx;
                            ay = by;
                        }
                    }
                    if best <= max_dist_m {
                        bf.push((best, e));
                    }
                }
                bf.sort_by(|a, b| a.0.total_cmp(&b.0).then(a.1.cmp(&b.1)));
                bf.truncate(6);
                assert_eq!(got.len(), bf.len(), "{label} query {i}: got {} vs bf {}", got.len(), bf.len());
                for (a, b) in got.iter().zip(&bf) {
                    assert!(
                        (a.dist_m - b.0).abs() < 1e-3,
                        "{label} query {i} at ({:.5},{:.5}) r={max_dist_m}: indexed edge {} dist {} vs brute force edge {} dist {}",
                        p.lat_deg(),
                        p.lon_deg(),
                        a.edge,
                        a.dist_m,
                        b.1,
                        b.0
                    );
                }
                checked += 1;
            }
            eprintln!(
                "{label}: {n_edges} edges, index build {build_s:.2}s, cell={:.1}m, cells={}, entries={}, {checked} queries 0 mismatches ({:.2}s incl brute-force)",
                stats.grid_cell_m,
                stats.grid_cells,
                stats.grid_entries,
                t_snap.elapsed().as_secs_f32()
            );
        };

        // 1. Bremen at its real latitude (~53.08°N)
        check_graph("Bremen (53.1N)", g.clone());

        // 2. Same graph shifted north by +1.7° to Flensburg latitude (~54.78°N)
        let mut g_flensburg = g;
        let shift = 17_000_000i32; // +1.7°
        for p in g_flensburg.nodes.to_mut() {
            p.lat += shift;
        }
        for p in g_flensburg.geom.to_mut() {
            p.lat += shift;
        }
        check_graph("Flensburg-shifted (54.8N)", g_flensburg);
    }
}
