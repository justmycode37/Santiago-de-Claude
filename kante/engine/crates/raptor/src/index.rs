//! Prebuilt read-in-place routing tables for [`crate::Router`] (`raptorindex.bin`), built once by
//! `kante build` from `timetable.bin` and mapped via [`kante_core::io::load`] (zero per-date heap, no cold-date scan).

use crate::lower_bounds::{build_graph_and_landmarks, LmRow, MappedWalks};
use kante_core::flat::Arr;
use kante_core::geo::grid::{cell_of, pack_cell_key, TiledGrid};
use kante_core::geo::{BBox, LatLon};
use kante_core::time::{Date, Secs};
use kante_core::{Footpaths, PatternIdx, ServiceIdx, StopIdx, Timetable, TripIdx, FLAG_NO_PICKUP};
use rayon::prelude::*;
use rustc_hash::FxHashMap;
use serde::{Deserialize, Serialize};

/// Schema tag for `raptorindex.bin`; bump whenever the layout changes.
pub const RAPTORINDEX_SCHEMA: &str = "raptorindex-v11";

/// Grid cell size for `RaptorIndex::pat_grid` in `1e-7` degrees (0.05° ≈ 5.5 km N–S × 3.8 km E–W).
pub(crate) const VEH_CELL: f64 = 500_000.0;

/// Bits of a packed stop departure holding the index into `RaptorIndex::static_boardable(stop)`
/// (<= 8,192 patterns/stop, dep <= 524,287 s ≈ 145.6 h; overflowing stops fall back individually).
pub(crate) const ENT_BITS: u32 = 13;
pub(crate) const ENT_MASK: u32 = (1 << ENT_BITS) - 1;
pub(crate) const MAX_PACKED_TIME: Secs = 1 << (32 - ENT_BITS);

/// Sentinel in `day_pat_var`: pattern has no active trips on that day.
pub(crate) const PAT_VAR_EMPTY: u8 = 255;
/// Max exact per-pattern day variants (`0..8`); patterns above this bucket into [`NUM_DAY_CLUSTERS`]
/// schedule regimes and filter trips via `Timetable::trip_active` at query time.
const MAX_PAT_VARS: usize = 8;
const PAT_VAR_EXACT_FLAG: u32 = 1 << 31;
pub(crate) const PAT_VAR_LEN_MASK: u32 = (1 << 31) - 1;

/// Sentinel in `day_stop_var`: stop has no active boardable patterns on that day.
pub(crate) const STOP_VAR_EMPTY: u8 = 255;
/// Max exact per-stop day variants (`0..16`); hubs above this bucket into [`NUM_DAY_CLUSTERS`] regimes.
const MAX_STOP_VARS: usize = 16;
const NUM_DAY_CLUSTERS: usize = 16;
const NUM_BUCKETS: usize = NUM_DAY_CLUSTERS + 1;
/// Min boardable patterns in a stop variant before materializing `stop_var_sd` (`<= 4` scans beat bsearch).
pub(crate) const MIN_SD_BOARD_LEN: usize = 5;
const STOP_CHUNK: usize = 16_384;
const STOP_VAR_OV_FLAG: u32 = 1 << 31;
const STOP_VAR_EXACT_FLAG: u32 = 1 << 30;
const STOP_VAR_LEN_MASK: u32 = (1 << 30) - 1;

/// One distinct non-empty active-pattern / departure-list day variant of a stop.
/// `board_len_flags`: bits `0..30` = `board_len`, bit 30 = exact (no `day_pat_bits` check), bit 31 = `sd` overflow.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[repr(C)]
pub struct StopVar { pub sd_off: u32, pub sd_len: u32, pub board_off: u32, pub board_len_flags: u32 }
kante_core::flat_struct!(StopVar: u32, u32, u32, u32);

impl StopVar {
    #[inline(always)] pub fn board_len(self) -> usize { (self.board_len_flags & STOP_VAR_LEN_MASK) as usize }
    #[inline(always)] pub fn is_exact(self) -> bool { (self.board_len_flags & STOP_VAR_EXACT_FLAG) != 0 }
    #[inline(always)] pub fn sd_overflow(self) -> bool { (self.board_len_flags & STOP_VAR_OV_FLAG) != 0 }
}

/// Agglomeratively cluster service days (`0..n_days`) into `<= k` schedule regimes
/// minimizing redundant active pattern-days `(pop(A|B)*(nA+nB) - pop(A)*nA - pop(B)*nB)`.
fn cluster_service_days(day_pat_bits: &[u64], n_days: usize, pat_words: usize, k: usize) -> Vec<u8> {
    use std::cmp::Reverse;
    if n_days == 0 { return Vec::new(); }
    if n_days <= k || pat_words == 0 { return (0..n_days).map(|d| (d % k.max(1)) as u8).collect(); }
    struct Group { bits: Vec<u64>, days: Vec<usize>, pop: u64, alive: bool }
    let (mut g, mut seen): (Vec<Group>, FxHashMap<&[u64], usize>) = (Vec::new(), FxHashMap::default());
    for (d, row) in day_pat_bits.chunks_exact(pat_words).enumerate() {
        if let Some(&gi) = seen.get(row) { g[gi].days.push(d); } else {
            seen.insert(row, g.len());
            g.push(Group { bits: row.to_vec(), days: vec![d], pop: row.iter().map(|w| w.count_ones() as u64).sum(), alive: true });
        }
    }
    let mut rem = g.len();
    if rem > k {
        let pair_cost = |a: &Group, b: &Group| {
            let up: u64 = a.bits.iter().zip(&b.bits).map(|(&x, &y)| (x | y).count_ones() as u64).sum();
            let (na, nb) = (a.days.len() as u64, b.days.len() as u64);
            (up * (na + nb) - a.pop * na - b.pop * nb, up)
        };
        let mut heap: std::collections::BinaryHeap<_> = (0..rem).into_par_iter()
            .flat_map_iter(|i| (i + 1..rem).map(move |j| (i, j)))
            .map(|(i, j)| { let (c, up) = pair_cost(&g[i], &g[j]); (Reverse(c), i, j, up) }).collect::<Vec<_>>().into();
        while rem > k {
            let Some((_, i, j, up)) = heap.pop() else { break };
            if !g[i].alive || !g[j].alive { continue; }
            (g[i].alive, g[j].alive) = (false, false);
            let (nid, bits, mut days) = (g.len(), g[i].bits.iter().zip(&g[j].bits).map(|(&x, &y)| x | y).collect(), std::mem::take(&mut g[i].days));
            days.extend_from_slice(&g[j].days); g[j].days.clear();
            g.push(Group { bits, days, pop: up, alive: true });
            for o in 0..nid { if g[o].alive { let (c2, u2) = pair_cost(&g[nid], &g[o]); heap.push((Reverse(c2), o, nid, u2)); } }
            rem -= 1;
        }
    }
    let mut day_cluster = vec![0u8; n_days];
    for (ci, grp) in g.iter().filter(|x| x.alive).enumerate() { for &d in &grp.days { day_cluster[d] = ci as u8; } }
    day_cluster
}

/// Coarse temporal + weekday cluster key so a single service date lands in 2–3 L3-friendly blocks.
#[inline]
fn temporal_cluster_key(wmask: u8, cnt: u16, first_d: u16, last_d: u16, id: usize) -> u64 {
    let bucket: u64 = if cnt >= 180 && (wmask & 0b001_1111) == 0b001_1111 { 0 }
        else if cnt >= 80 && (wmask & 0b001_1111) != 0 { 1 }
        else if cnt >= 30 && (wmask & 0b010_0000) != 0 && (wmask & 0b001_1111) == 0 { 2 }
        else if cnt >= 30 && (wmask & 0b100_0000) != 0 && (wmask & 0b001_1111) == 0 { 3 }
        else { 4 + (((first_d as u64 + last_d as u64) / 2) / 30).min(15) };
    (bucket << 32) | (id as u64)
}

/// A pattern boardable at a stop (pickup allowed, not the last stop); `mode` is `Mode::bit`.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[repr(C)]
pub struct Boardable { pub pattern: PatternIdx, pub pos: u16, pub mode: u16 }
kante_core::flat_struct!(Boardable: u32, u16, u16);

/// Static per-pattern metadata with inline variant 0 (`lv == 0`, most frequent service day).
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[repr(C)]
pub struct PatMeta {
    pub var_off: u32, // First non-primary variant (`lv >= 1`) in `RaptorIndex::pat_vars`.
    pub min: Secs, pub max: Secs, // Earliest/latest trip time of the pattern (service-day seconds).
    pub mode: u16, pub pad: u16, // `Mode::bit` of the pattern's line.
    pub v0_col: u64, pub v0_trip: u32, // Inline variant 0 column/trip offsets.
    pub v0_n: u32, // Bits `0..31`: `n_trips`; bit 31: exact per-day variant (no `trip_active` check).
}
kante_core::flat_struct!(PatMeta: u32, i32, i32, u16, u16, u64, u32, u32);
impl PatMeta {
    #[inline(always)] pub fn v0_n_trips(self) -> u32 { self.v0_n & PAT_VAR_LEN_MASK }
    #[inline(always)] pub fn v0_exact(self) -> bool { (self.v0_n & PAT_VAR_EXACT_FLAG) != 0 }
}

/// One distinct non-empty set of active trips of a pattern (`lv >= 1`).
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[repr(C)]
pub struct PatVar {
    pub col_off: u64, // Column-major departures offset in `RaptorIndex::var_deps`.
    pub trip_off: u32, // Active trips offset in `RaptorIndex::var_trips`.
    pub n_trips: u32, // Bits `0..31`: active trip count; bit 31: exact per-day variant.
}
kante_core::flat_struct!(PatVar: u64, u32, u32);
impl PatVar {
    #[inline(always)] pub fn len(self) -> u32 { self.n_trips & PAT_VAR_LEN_MASK }
    #[inline(always)] pub fn is_exact(self) -> bool { (self.n_trips & PAT_VAR_EXACT_FLAG) != 0 }
}

/// Prebuilt routing tables read in place from `raptorindex.bin`.
#[derive(Clone, Serialize, Deserialize)]
pub struct RaptorIndex {
    pub feed_version: String, pub start_date: Date, pub n_days: u32,
    pub n_stops: u32, pub n_patterns: u32, pub n_trips: u32,
    /// Earliest/latest boardable departure per service day (`n_days`), for exact day-range pruning.
    pub day_t_min: Arr<Secs>, pub day_t_max: Arr<Secs>,
    /// Bitset over trips with at least one in-seat continuation.
    pub has_cont: Arr<u64>,
    /// Per-day active-pattern bitset (`n_days * pat_words`, `pat_words = n_patterns.div_ceil(64)`).
    pub pat_words: u32, pub day_pat_bits: Arr<u64>,
    /// Static per-pattern metadata (`n_patterns`, v0 inline) and day-major `[day * n_patterns + p]` variant index.
    pub pat_meta: Arr<PatMeta>, pub day_pat_var: Arr<u8>,
    /// Non-primary (`lv >= 1`) pattern day variants, frequency-tiered trips, and column-major departures.
    pub pat_vars: Arr<PatVar>, pub var_trips: Arr<TripIdx>, pub var_deps: Arr<Secs>,
    /// Static boardable `(pattern, pos, mode)` per stop (CSR) and exact `[min_dep, max_dep]` span per stop.
    pub static_board_off: Arr<u32>, pub static_board: Arr<Boardable>, pub stop_span: Arr<[Secs; 2]>,
    /// Day-major `[day * n_stops + stop]` variant index, inline v0, non-primary CSR variants, and regime-bucketed slices.
    pub day_stop_var: Arr<u8>, pub stop_v0: Arr<StopVar>, pub stop_var_off: Arr<u32>,
    pub stop_vars: Arr<StopVar>, pub stop_var_board: Arr<Boardable>, pub stop_var_sd: Arr<u32>,
    /// Pattern stop bounding boxes, max dwell at stop 0, and tiled spatial grid (`VEH_CELL = 0.05°`) for `vehicles()`.
    pub pat_bbox: Arr<BBox>, pub pat_max_dwell0: Arr<Secs>, pub pat_grid: TiledGrid<PatternIdx>,
    /// Precomputed lower-bound station graph, 4s-resolution ALT landmarks (`n_stations`), and footpath graphs (0 MB heap).
    pub lb_stop_st: Arr<u32>, pub lb_off: Arr<u32>, pub lb_from: Arr<u32>, pub lb_w: Arr<Secs>,
    pub lm: Arr<LmRow>, pub lb_walks: Vec<MappedWalks>,
}

struct BuiltPat { meta: PatMeta, max_dwell0: Secs, day_var: Vec<u8>, variants: Vec<(Vec<TripIdx>, bool)>, var_span: Vec<(Secs, Secs)> }

/// Shared exact-or-clustered variant assignment for patterns (`max_exact = 8`) and stops (`max_exact = 16`).
/// `groups`: `(raw_ids, exact, day_count, primary_cluster)` sorted by descending day frequency.
struct VariantPlan { day_var: Vec<u8>, groups: Vec<(Vec<u32>, bool, u16, u8)> }

fn plan_day_variants(raw_day_var: &[u32], n_raw: usize, freqs: &[u32], day_cluster: &[u8], max_exact: usize) -> VariantPlan {
    let mut day_var = vec![255u8; raw_day_var.len()];
    if n_raw == 0 { return VariantPlan { day_var, groups: Vec::new() }; }
    let groups = if n_raw <= max_exact {
        let mut order: Vec<usize> = (0..n_raw).collect();
        order.sort_unstable_by(|&a, &b| freqs[b].cmp(&freqs[a]).then(a.cmp(&b)));
        let (mut remap, mut c_counts, mut tot) = (vec![0u8; n_raw], vec![[0u16; NUM_DAY_CLUSTERS]; n_raw], vec![0u16; n_raw]);
        for (ni, &oi) in order.iter().enumerate() { remap[oi] = ni as u8; }
        for (d, &old) in raw_day_var.iter().enumerate() {
            if old != u32::MAX {
                let nv = remap[old as usize];
                day_var[d] = nv; c_counts[nv as usize][day_cluster[d] as usize] += 1; tot[nv as usize] += 1;
            }
        }
        order.iter().enumerate().map(|(i, &oi)| (vec![oi as u32], true, tot[i], (0..NUM_DAY_CLUSTERS).max_by_key(|&c| c_counts[i][c]).unwrap_or(0) as u8)).collect()
    } else {
        let (mut cl_raws, mut cl_cnt): ([Vec<u32>; NUM_DAY_CLUSTERS], [u16; NUM_DAY_CLUSTERS]) = (std::array::from_fn(|_| Vec::new()), [0; NUM_DAY_CLUSTERS]);
        for (d, &raw) in raw_day_var.iter().enumerate() { if raw != u32::MAX { let c = day_cluster[d] as usize; cl_cnt[c] += 1; cl_raws[c].push(raw); } }
        let mut order: Vec<usize> = (0..NUM_DAY_CLUSTERS).filter(|&c| cl_cnt[c] > 0).collect();
        order.sort_unstable_by(|&a, &b| cl_cnt[b].cmp(&cl_cnt[a]).then(a.cmp(&b)));
        let mut cl_remap = [255u8; NUM_DAY_CLUSTERS];
        for (ni, &c) in order.iter().enumerate() { cl_remap[c] = ni as u8; }
        for (d, &raw) in raw_day_var.iter().enumerate() { if raw != u32::MAX { day_var[d] = cl_remap[day_cluster[d] as usize]; } }
        order.into_iter().map(|c| {
            let mut raws = std::mem::take(&mut cl_raws[c]); raws.sort_unstable(); raws.dedup();
            let exact = raws.len() == 1; (raws, exact, cl_cnt[c], c as u8)
        }).collect()
    };
    VariantPlan { day_var, groups }
}

/// Emit every `(cx, cy)` cell touched by the straight segment `a`–`b` in `1e-7` degree units.
fn push_segment_cells(a: LatLon, b: LatLon, cell: f64, out: &mut Vec<(i32, i32)>) {
    if a.is_none() || b.is_none() { return; }
    let ((x0, y0), (x1, y1)) = ((a.lon as f64, a.lat as f64), (b.lon as f64, b.lat as f64));
    let ((cx0, cy0), (cx1, cy1)) = (cell_of(cell, x0.min(x1), y0.min(y1)), cell_of(cell, x0.max(x1), y0.max(y1)));
    let (dx, dy) = (x1 - x0, y1 - y0);
    if (cx1 as i64 - cx0 as i64 + 1) * (cy1 as i64 - cy0 as i64 + 1) <= 16 || dx.abs() < 1e-9 {
        for cx in cx0..=cx1 { for cy in cy0..=cy1 { out.push((cx, cy)); } }
        return;
    }
    for cx in cx0..=cx1 {
        let (lo_x, hi_x) = (cx as f64 * cell, (cx + 1) as f64 * cell);
        let (t_a, t_b) = (((lo_x - x0) / dx).clamp(0.0, 1.0), ((hi_x - x0) / dx).clamp(0.0, 1.0));
        let (ya, yb) = (y0 + dy * t_a.min(t_b), y0 + dy * t_a.max(t_b));
        let ((_, r0), (_, r1)) = (cell_of(cell, lo_x, ya.min(yb)), cell_of(cell, lo_x, ya.max(yb)));
        for cy in r0.max(cy0)..=r1.min(cy1) { out.push((cx, cy)); }
    }
}

/// Deduplicate active per-day keys (`0..n_days`), returning `(raw_day_var, keys, freqs)`.
fn dedup_days<K: Eq + std::hash::Hash>(n_days: usize, mut key_of: impl FnMut(usize) -> Option<K>) -> (Vec<u32>, Vec<K>, Vec<u32>) {
    let (mut raw_day_var, mut seen, mut freqs) = (vec![u32::MAX; n_days], FxHashMap::default(), Vec::new());
    for (d, dv) in raw_day_var.iter_mut().enumerate() {
        let Some(key) = key_of(d) else { continue };
        let id = *seen.entry(key).or_insert_with(|| { freqs.push(0); freqs.len() as u32 - 1 });
        freqs[id as usize] += 1; *dv = id;
    }
    let mut slots: Vec<Option<K>> = (0..freqs.len()).map(|_| None).collect();
    for (k, id) in seen { slots[id as usize] = Some(k); }
    (raw_day_var, slots.into_iter().map(Option::unwrap).collect(), freqs)
}

fn plan_pat_variants<K: Eq + std::hash::Hash>(
    n_days: usize, day_cluster: &[u8], trip_svc: &[u32], trips_off: u32,
    key_of: impl FnMut(usize) -> Option<K>, mut trips_of: impl FnMut(&[K], &[u32], &[u32]) -> Vec<TripIdx>,
) -> (Vec<u8>, Vec<(Vec<TripIdx>, bool)>) {
    let (raw, keys, freqs) = dedup_days(n_days, key_of);
    let plan = plan_day_variants(&raw, keys.len(), &freqs, day_cluster, MAX_PAT_VARS);
    let vars = plan.groups.into_iter().map(|(raws, exact, _, _)| (trips_of(&keys, &raws, trip_svc).into_iter().map(|j| trips_off + j).collect(), exact)).collect();
    (plan.day_var, vars)
}

fn build_pattern(tt: &Timetable, p: usize, day_cluster: &[u8]) -> BuiltPat {
    let pat = &tt.patterns[p];
    let (n_days, m, mode) = (tt.n_days as usize, pat.n_trips as usize, tt.lines[pat.line as usize].mode.bit());
    let (min, max) = if m == 0 { (0, 0) } else {
        (tt.trip_times(pat.trips_off).iter().min().unwrap_or(0), tt.trip_times(pat.trips_off + pat.n_trips - 1).iter().max().unwrap_or(0))
    };
    let meta = PatMeta { var_off: 0, min, max, mode, pad: 0, v0_col: 0, v0_trip: 0, v0_n: 0 };
    let max_dwell0 = if pat.n_stops > 0 {
        (0..pat.n_trips).map(|j| { let tm = tt.trip_times(pat.trips_off + j); (tm.get(1) - tm.get(0)).max(0) }).max().unwrap_or(0)
    } else { 0 };
    if m == 0 || n_days == 0 {
        return BuiltPat { meta, max_dwell0, day_var: vec![PAT_VAR_EMPTY; n_days], variants: Vec::new(), var_span: Vec::new() };
    }
    let mut svcs: Vec<ServiceIdx> = (0..m).map(|j| tt.trips[pat.trips_off as usize + j].service).collect();
    svcs.sort_unstable(); svcs.dedup();
    let trip_svc: Vec<u32> = (0..m).map(|j| svcs.binary_search(&tt.trips[pat.trips_off as usize + j].service).unwrap() as u32).collect();

    let (day_var, variants) = if svcs.len() <= 64 {
        plan_pat_variants(n_days, day_cluster, &trip_svc, pat.trips_off, |d| {
            let smask = svcs.iter().enumerate().fold(0u64, |acc, (si, &svc)| acc | ((tt.service_active(svc, tt.start_date + d as Date) as u64) << si));
            (smask != 0).then_some(smask)
        }, |keys, raws, ts| {
            let mask = raws.iter().fold(0u64, |acc, &r| acc | keys[r as usize]);
            ts.iter().enumerate().filter(|&(_, &si)| (mask >> si) & 1 != 0).map(|(j, _)| j as u32).collect()
        })
    } else {
        let words = svcs.len().div_ceil(64);
        plan_pat_variants(n_days, day_cluster, &trip_svc, pat.trips_off, |d| {
            let mut smask = vec![0u64; words];
            for (si, &svc) in svcs.iter().enumerate() {
                if tt.service_active(svc, tt.start_date + d as Date) { smask[si >> 6] |= 1u64 << (si & 63); }
            }
            smask.iter().any(|&w| w != 0).then_some(smask)
        }, |keys, raws, ts| {
            let mut mask = vec![0u64; words];
            for &r in raws { for (dst, &src) in mask.iter_mut().zip(&keys[r as usize]) { *dst |= src; } }
            ts.iter().enumerate().filter(|&(_, &si)| (mask[si as usize >> 6] >> (si & 63)) & 1 != 0).map(|(j, _)| j as u32).collect()
        })
    };
    let var_span = variants.iter().map(|(trips, _)| {
        (tt.trip_times(trips[0]).iter().min().unwrap_or(0), tt.trip_times(*trips.last().unwrap()).iter().max().unwrap_or(0))
    }).collect();
    BuiltPat { meta, max_dwell0, day_var, variants, var_span }
}

/// Build the packed `(dep << ENT_BITS) | local_bi` departure list for one stop variant.
/// Skipped for `board_len < MIN_SD_BOARD_LEN` (scanning `<= 4` `Boardable` entries directly
/// avoids cold `stop_var_sd` faults and saves ~200–300 MB on DACH).
fn build_stop_sd(
    all: &[Boardable], board_len: usize, pairs: impl Iterator<Item = (u32, u32, u8)>,
    pat_meta: &[PatMeta], pat_vars: &[PatVar], var_deps: &[Secs],
) -> (Vec<u32>, bool) {
    if board_len > (1 << ENT_BITS) { return (Vec::new(), true); }
    if board_len < MIN_SD_BOARD_LEN { return (Vec::new(), false); }
    let mut sd = Vec::new();
    for (local_bi, bi, lv) in pairs {
        let b = all[bi as usize];
        let meta = pat_meta[b.pattern as usize];
        let (col_off, m) = if lv == 0 { (meta.v0_col, meta.v0_n_trips() as usize) }
            else { let v = pat_vars[meta.var_off as usize + lv as usize - 1]; (v.col_off, v.len() as usize) };
        let start = col_off as usize + b.pos as usize * m;
        for &dep in &var_deps[start..start + m] {
            if !(0..MAX_PACKED_TIME).contains(&dep) { return (Vec::new(), true); }
            sd.push(((dep as u32) << ENT_BITS) | local_bi);
        }
    }
    sd.sort_unstable(); sd.dedup();
    (sd, false)
}

struct BuiltStopVar { board: Vec<Boardable>, sd: Vec<u32>, ov: bool, exact: bool, bucket: u8 }
struct BuiltStop { day_var: Vec<u8>, vars: Vec<BuiltStopVar>, span: [Secs; 2] }

#[allow(clippy::too_many_arguments)]
fn build_stop(
    all: &[Boardable], n_days: usize, np: usize, day_pat_var: &[u8], day_cluster: &[u8],
    pat_meta: &[PatMeta], pat_vars: &[PatVar], var_deps: &[Secs],
) -> BuiltStop {
    if all.is_empty() || n_days == 0 {
        return BuiltStop { day_var: vec![STOP_VAR_EMPTY; n_days], vars: Vec::new(), span: [Secs::MAX, Secs::MIN] };
    }
    let (mut s_min, mut s_max) = (Secs::MAX, Secs::MIN);
    let mut add_span = |col: u64, m: usize, pos: usize| if m > 0 { let s = col as usize + pos * m; s_min = s_min.min(var_deps[s]); s_max = s_max.max(var_deps[s + m - 1]); };
    for &b in all {
        let (p, pos, meta) = (b.pattern as usize, b.pos as usize, pat_meta[b.pattern as usize]);
        add_span(meta.v0_col, meta.v0_n_trips() as usize, pos);
        let v_hi = if p + 1 < np { pat_meta[p + 1].var_off as usize } else { pat_vars.len() };
        for v in &pat_vars[meta.var_off as usize..v_hi] { add_span(v.col_off, v.len() as usize, pos); }
    }
    let (raw_day_var, keys, freqs) = dedup_days(n_days, |d| {
        let row = &day_pat_var[d * np..(d + 1) * np];
        let cur: Vec<_> = all.iter().enumerate()
            .filter_map(|(bi, &b)| { let lv = row[b.pattern as usize]; (lv != PAT_VAR_EMPTY).then_some((bi as u32, lv)) }).collect();
        (!cur.is_empty()).then_some(cur)
    });
    let plan = plan_day_variants(&raw_day_var, keys.len(), &freqs, day_cluster, MAX_STOP_VARS);
    let vars = plan.groups.into_iter().map(|(raws, exact, cnt, best_c)| {
        let merged;
        let pairs: &[(u32, u8)] = if raws.len() == 1 { &keys[raws[0] as usize] } else {
            let mut v = Vec::new();
            for r in raws { v.extend_from_slice(&keys[r as usize]); }
            v.sort_unstable(); v.dedup(); merged = v; &merged
        };
        let (mut board, mut bi_to_local) = (Vec::new(), Vec::new());
        for &(bi, _) in pairs {
            if bi_to_local.last().is_none_or(|&(last, _)| last != bi) { bi_to_local.push((bi, board.len() as u32)); board.push(all[bi as usize]); }
        }
        let mut li = 0usize;
        let (sd, ov) = build_stop_sd(
            all, board.len(),
            pairs.iter().map(|&(bi, lv)| { while bi_to_local[li].0 < bi { li += 1; } (bi_to_local[li].1, bi, lv) }),
            pat_meta, pat_vars, var_deps,
        );
        BuiltStopVar { board, sd, ov, exact, bucket: if cnt >= 180 { 0 } else { 1 + best_c } }
    }).collect();
    BuiltStop { day_var: plan.day_var, vars, span: [s_min, s_max] }
}

/// Flatten bucketed arrays into one contiguous `Vec`, releasing each bucket immediately.
fn flatten_buckets<T>(buckets: &mut [Vec<T>; NUM_BUCKETS]) -> Vec<T> {
    let total: usize = buckets.iter().map(Vec::len).sum();
    let mut out = std::mem::take(&mut buckets[0]);
    out.reserve_exact(total.saturating_sub(out.len()));
    for b in &mut buckets[1..] { out.append(b); b.shrink_to_fit(); }
    out
}

impl RaptorIndex {
    /// Build precomputed routing tables from `tt` (without precomputed footpath sets).
    pub fn build(tt: &Timetable) -> Self { Self::build_with_footpaths(tt, &[]) }

    /// Build all routing tables for `tt`: lower-bound station graph, ALT landmarks, and footpath graphs for `fps`.
    pub fn build_with_footpaths(tt: &Timetable, fps: &[&Footpaths]) -> Self {
        let (np, ns, nt, n_days) = (tt.patterns.len(), tt.stops.len(), tt.trips.len(), tt.n_days as usize);

        // 1. In-seat continuation trip bitset.
        let mut has_cont = vec![0u64; nt / 64 + 1];
        for c in tt.continuations.iter() { has_cont[c.from as usize >> 6] |= 1 << (c.from & 63); }

        // 2. Per-day active-pattern bitsets and global schedule-regime clustering (shared by pat & stop capping).
        let (pat_words, sw) = (np.div_ceil(64), tt.service_words as usize);
        let mut day_pat_bits = vec![0u64; n_days * pat_words];
        if np > 0 && n_days > 0 && sw > 0 {
            let mut pat_day_bits = vec![0u64; np * sw];
            pat_day_bits.par_chunks_mut(sw).enumerate().for_each(|(p, dst)| {
                let (pat, mut prev) = (&tt.patterns[p], kante_core::NONE);
                for j in 0..pat.n_trips as usize {
                    let svc = tt.trips[pat.trips_off as usize + j].service;
                    if svc != kante_core::NONE && svc != prev {
                        prev = svc;
                        for (d, &s) in dst.iter_mut().zip(&tt.service_bits[svc as usize * sw..(svc as usize + 1) * sw]) { *d |= s; }
                    }
                }
            });
            day_pat_bits.par_chunks_mut(pat_words).enumerate().for_each(|(d, row)| {
                let (dw, db) = (d >> 6, d & 63);
                for p in 0..np { if (pat_day_bits[p * sw + dw] >> db) & 1 != 0 { row[p >> 6] |= 1u64 << (p & 63); } }
            });
        }
        let day_cluster = cluster_service_days(&day_pat_bits, n_days, pat_words, NUM_DAY_CLUSTERS);

        // 3. Per-pattern day variants (parallel, capped to <= MAX_PAT_VARS exact or <= NUM_DAY_CLUSTERS regimes).
        let built_pats: Vec<BuiltPat> = (0..np).into_par_iter().map(|p| build_pattern(tt, p, &day_cluster)).collect();
        let (mut pat_meta, mut pat_max_dwell0, mut pat_vars) = (Vec::with_capacity(np), Vec::with_capacity(np), Vec::new());
        let enc_len = |len: usize, exact: bool| (len as u32) | if exact { PAT_VAR_EXACT_FLAG } else { 0 };
        for bp in &built_pats {
            let mut meta = bp.meta;
            meta.var_off = pat_vars.len() as u32;
            if let Some((v0, exact)) = bp.variants.first() { meta.v0_n = enc_len(v0.len(), *exact); }
            pat_meta.push(meta);
            pat_max_dwell0.push(bp.max_dwell0);
            pat_vars.extend(bp.variants.iter().skip(1).map(|(tr, ex)| PatVar { col_off: 0, trip_off: 0, n_trips: enc_len(tr.len(), *ex) }));
        }

        // Temporal + weekday-clustered packing of `var_deps` / `var_trips` into L3-friendly blocks.
        let (mut var_keys, start_dow) = (Vec::with_capacity(pat_meta.len() + pat_vars.len()), tt.start_date.rem_euclid(7) as usize);
        for (p, bp) in built_pats.iter().enumerate() {
            if bp.variants.is_empty() { continue; }
            let mut st = vec![(0u8, 0u16, u16::MAX, 0u16); bp.variants.len()];
            for (d, &lv) in bp.day_var.iter().enumerate() {
                if lv != PAT_VAR_EMPTY {
                    let s = &mut st[lv as usize];
                    s.0 |= 1u8 << ((start_dow + d) % 7); s.1 += 1; s.2 = s.2.min(d as u16); s.3 = d as u16;
                }
            }
            var_keys.extend(st.iter().enumerate().map(|(lv, &(wm, c, fd, ld))| (temporal_cluster_key(wm, c, fd, ld, p), p, lv)));
        }
        var_keys.par_sort_unstable_by_key(|x| x.0);
        let var_order: Vec<(usize, usize)> = var_keys.into_iter().map(|(_, p, lv)| (p, lv)).collect();
        let (mut total_trips, mut total_deps) = (0u32, 0u64);
        for &(p, lv) in &var_order {
            let (m, n_stops) = (built_pats[p].variants[lv].0.len() as u32, tt.patterns[p].n_stops as u64);
            if lv == 0 { (pat_meta[p].v0_col, pat_meta[p].v0_trip) = (total_deps, total_trips); }
            else { let v = &mut pat_vars[pat_meta[p].var_off as usize + lv - 1]; (v.col_off, v.trip_off) = (total_deps, total_trips); }
            total_trips += m; total_deps += m as u64 * n_stops;
        }

        let (mut day_pat_var, mut day_t_min, mut day_t_max) = (vec![PAT_VAR_EMPTY; n_days * np], vec![Secs::MAX; n_days], vec![Secs::MIN; n_days]);
        if np > 0 && n_days > 0 {
            day_pat_var.par_chunks_mut(np).zip(day_t_min.par_iter_mut().zip(day_t_max.par_iter_mut())).enumerate().for_each(|(d, (row, (dmin, dmax)))| {
                let (mut mn, mut mx) = (Secs::MAX, Secs::MIN);
                for (p, bp) in built_pats.iter().enumerate() {
                    row[p] = bp.day_var[d];
                    if row[p] != PAT_VAR_EMPTY { let (a, b) = bp.var_span[row[p] as usize]; (mn, mx) = (mn.min(a), mx.max(b)); }
                }
                (*dmin, *dmax) = (mn, mx);
            });
        }

        let mut var_trips = Vec::with_capacity(total_trips as usize);
        for &(p, lv) in &var_order { var_trips.extend_from_slice(&built_pats[p].variants[lv].0); }
        let (mut var_deps, mut slices) = (vec![0 as Secs; total_deps as usize], Vec::with_capacity(var_order.len()));
        let mut rem = var_deps.as_mut_slice();
        for &(p, lv) in &var_order {
            let (head, tail) = rem.split_at_mut(built_pats[p].variants[lv].0.len() * tt.patterns[p].n_stops as usize);
            slices.push((p, lv, head)); rem = tail;
        }
        slices.into_par_iter().for_each(|(p, lv, block)| {
            let (trips, n, mut pref_max) = (&built_pats[p].variants[lv].0, tt.patterns[p].n_stops as usize, Secs::MIN);
            let m = trips.len();
            for (j, &t) in trips.iter().enumerate() {
                let (tm, mut end) = (tt.trip_times(t), Secs::MIN);
                for (i, d) in tm.rel.as_chunks::<2>().0.iter().enumerate() {
                    let (a, dep) = (d[0] + tm.start, d[1] + tm.start);
                    if i + 1 < n { block[i * m + j] = dep; }
                    end = end.max(a).max(dep);
                }
                pref_max = pref_max.max(end);
                // Column `n - 1` is never boarded: store prefix-max trip end for O(log m) `vehicles()` lookup.
                if n > 0 { block[(n - 1) * m + j] = pref_max; }
            }
        });
        drop((built_pats, var_order)); // Release per-pattern build buffers before stops.

        // 4. Static per-stop boardable patterns (sorted by pattern for bitset & queue_pos page locality).
        let (mut static_board_off, mut static_board, has_sp) = (Vec::with_capacity(ns + 1), Vec::new(), tt.stop_pattern_off.len() == ns + 1);
        static_board_off.push(0u32);
        for s in 0..ns as StopIdx {
            let start = static_board.len();
            if has_sp {
                for sp in tt.stop_patterns(s) {
                    let pat = &tt.patterns[sp.pattern as usize];
                    if sp.pos + 1 < pat.n_stops && tt.pattern_flags[pat.stops_off as usize + sp.pos as usize] & FLAG_NO_PICKUP == 0 {
                        static_board.push(Boardable { pattern: sp.pattern, pos: sp.pos, mode: tt.lines[pat.line as usize].mode.bit() });
                    }
                }
            }
            static_board[start..].sort_unstable_by_key(|b| (b.pattern, b.pos));
            static_board_off.push(static_board.len() as u32);
        }

        // 5. Per-stop day variants in chunks (`STOP_CHUNK`) into Bucket 0 (daily) + 1..=16 (regime) in stop-ID order.
        let (mut stop_span, mut day_stop_var) = (vec![[Secs::MAX, Secs::MIN]; ns], vec![STOP_VAR_EMPTY; n_days * ns]);
        let mut stop_v0 = vec![StopVar { sd_off: 0, sd_len: 0, board_off: 0, board_len_flags: 0 }; ns];
        let (mut v0_bucket, mut stop_var_off, mut stop_vars, mut vars_bucket) = (vec![255u8; ns], Vec::with_capacity(ns + 1), Vec::new(), Vec::new());
        stop_var_off.push(0u32);
        let (mut bucket_board, mut bucket_sd): ([Vec<Boardable>; NUM_BUCKETS], [Vec<u32>; NUM_BUCKETS]) = (std::array::from_fn(|_| Vec::new()), std::array::from_fn(|_| Vec::new()));

        for chunk_start in (0..ns).step_by(STOP_CHUNK) {
            let chunk: Vec<BuiltStop> = (chunk_start..(chunk_start + STOP_CHUNK).min(ns)).into_par_iter().map(|s| {
                let all = &static_board[static_board_off[s] as usize..static_board_off[s + 1] as usize];
                build_stop(all, n_days, np, &day_pat_var, &day_cluster, &pat_meta, &pat_vars, &var_deps)
            }).collect();
            if n_days > 0 {
                day_stop_var.par_chunks_mut(ns).enumerate().for_each(|(d, row)| {
                    for (off, bs) in chunk.iter().enumerate() { row[chunk_start + off] = bs.day_var[d]; }
                });
            }
            for (off, bs) in chunk.into_iter().enumerate() {
                let s = chunk_start + off;
                stop_span[s] = bs.span;
                for (lv, v) in bs.vars.into_iter().enumerate() {
                    let b = v.bucket as usize;
                    let blf = (v.board.len() as u32) | if v.exact { STOP_VAR_EXACT_FLAG } else { 0 } | if v.ov { STOP_VAR_OV_FLAG } else { 0 };
                    let sv = StopVar {
                        sd_off: u32::try_from(bucket_sd[b].len()).expect("stop_var_sd exceeds u32::MAX"), sd_len: v.sd.len() as u32,
                        board_off: u32::try_from(bucket_board[b].len()).expect("stop_var_board exceeds u32::MAX"), board_len_flags: blf,
                    };
                    bucket_board[b].extend_from_slice(&v.board); bucket_sd[b].extend_from_slice(&v.sd);
                    if lv == 0 { (stop_v0[s], v0_bucket[s]) = (sv, v.bucket); } else { stop_vars.push(sv); vars_bucket.push(v.bucket); }
                }
                stop_var_off.push(stop_vars.len() as u32);
            }
        }
        let (mut board_base, mut sd_base, mut b_acc, mut s_acc) = ([0u32; NUM_BUCKETS], [0u32; NUM_BUCKETS], 0usize, 0usize);
        for b in 0..NUM_BUCKETS {
            board_base[b] = u32::try_from(b_acc).expect("stop_var_board exceeds u32::MAX"); b_acc += bucket_board[b].len();
            sd_base[b] = u32::try_from(s_acc).expect("stop_var_sd exceeds u32::MAX"); s_acc += bucket_sd[b].len();
        }
        for (svs, bkts) in [(&mut stop_v0[..], &v0_bucket[..]), (&mut stop_vars[..], &vars_bucket[..])] {
            for (sv, &b) in svs.iter_mut().zip(bkts) {
                if (b as usize) < NUM_BUCKETS { sv.board_off += board_base[b as usize]; sv.sd_off += sd_base[b as usize]; }
            }
        }
        drop((v0_bucket, vars_bucket));
        let (stop_var_board, stop_var_sd) = (flatten_buckets(&mut bucket_board), flatten_buckets(&mut bucket_sd));

        // 6. Static pattern bounding boxes and tiled spatial grid (`VEH_CELL = 0.05°`) for local `vehicles()`.
        let pat_spatial: Vec<(BBox, Vec<(u64, PatternIdx)>)> = (0..np).into_par_iter().map(|p| {
            let (pat, stops, mut bbox) = (&tt.patterns[p], tt.pattern_stops(p as PatternIdx), BBox::empty());
            for &s in stops { let pos = tt.stops[s as usize].pos; if !pos.is_none() { bbox.extend(&pos); } }
            if pat.n_trips == 0 || stops.len() < 2 { return (bbox, Vec::new()); }
            let mut cells = Vec::with_capacity(stops.len() * 2);
            for w in stops.windows(2) { push_segment_cells(tt.stops[w[0] as usize].pos, tt.stops[w[1] as usize].pos, VEH_CELL, &mut cells); }
            cells.sort_unstable(); cells.dedup();
            (bbox, cells.into_iter().map(|(cx, cy)| (pack_cell_key(cx, cy), p as PatternIdx)).collect())
        }).collect();
        let (mut pat_bbox, mut grid_entries) = (Vec::with_capacity(np), Vec::with_capacity(pat_spatial.iter().map(|(_, v)| v.len()).sum()));
        for (bbox, entries) in pat_spatial { pat_bbox.push(bbox); grid_entries.extend_from_slice(&entries); }
        grid_entries.par_sort_unstable_by(|a, b| a.0.cmp(&b.0).then(a.1.cmp(&b.1)));
        let pat_grid = TiledGrid::from_sorted_packed(VEH_CELL, grid_entries);

        // 7. Lower-bound station graph, ALT landmarks, and precomputed station footpath graphs.
        let (lb_stop_st, lb_off, lb_from, lb_w, lm, lb_walks) = build_graph_and_landmarks(tt, fps);

        RaptorIndex {
            feed_version: tt.feed_version.clone(), start_date: tt.start_date, n_days: tt.n_days,
            n_stops: ns as u32, n_patterns: np as u32, n_trips: nt as u32,
            day_t_min: day_t_min.into(), day_t_max: day_t_max.into(), has_cont: has_cont.into(),
            pat_words: pat_words as u32, day_pat_bits: day_pat_bits.into(), pat_meta: pat_meta.into(),
            day_pat_var: day_pat_var.into(), pat_vars: pat_vars.into(), var_trips: var_trips.into(), var_deps: var_deps.into(),
            static_board_off: static_board_off.into(), static_board: static_board.into(), stop_span: stop_span.into(),
            day_stop_var: day_stop_var.into(), stop_v0: stop_v0.into(), stop_var_off: stop_var_off.into(),
            stop_vars: stop_vars.into(), stop_var_board: stop_var_board.into(), stop_var_sd: stop_var_sd.into(),
            pat_bbox: pat_bbox.into(), pat_max_dwell0: pat_max_dwell0.into(), pat_grid,
            lb_stop_st: lb_stop_st.into(), lb_off: lb_off.into(), lb_from: lb_from.into(), lb_w: lb_w.into(), lm: lm.into(), lb_walks,
        }
    }

    /// Whether this index matches `tt`.
    pub fn matches(&self, tt: &Timetable) -> bool {
        self.feed_version == tt.feed_version && self.start_date == tt.start_date && self.n_days == tt.n_days
            && self.n_stops as usize == tt.stops.len() && self.n_patterns as usize == tt.patterns.len() && self.n_trips as usize == tt.trips.len()
            && self.stop_span.len() == tt.stops.len() && self.stop_v0.len() == tt.stops.len()
            && self.lb_stop_st.len() == tt.stops.len() && self.lb_off.len() == tt.stations.len() + 1 && self.lm.len() == tt.stations.len()
    }

    #[inline] pub(crate) fn day_index(&self, date: Date) -> Option<usize> { let d = date - self.start_date; (d >= 0 && (d as u32) < self.n_days).then_some(d as usize) }
    #[inline] pub(crate) fn trip_has_cont(&self, t: TripIdx) -> bool { (self.has_cont[t as usize >> 6] >> (t & 63)) & 1 == 1 }
    #[inline] pub(crate) fn static_boardable(&self, s: StopIdx) -> &[Boardable] { &self.static_board[self.static_board_off[s as usize] as usize..self.static_board_off[s as usize + 1] as usize] }
    #[inline] pub(crate) fn day_pat_bits_row(&self, day_idx: usize) -> &[u64] { let w = self.pat_words as usize; &self.day_pat_bits[day_idx * w..(day_idx + 1) * w] }
    #[inline] pub(crate) fn day_stop_var_row(&self, day_idx: usize) -> &[u8] { let ns = self.n_stops as usize; &self.day_stop_var[day_idx * ns..(day_idx + 1) * ns] }
    #[inline] pub(crate) fn stop_var(&self, s: StopIdx, lv: u8) -> StopVar {
        if lv == 0 { self.stop_v0[s as usize] } else { self.stop_vars[self.stop_var_off[s as usize] as usize + lv as usize - 1] }
    }
    #[inline] pub(crate) fn stop_var_board_slice(&self, sv: StopVar) -> &[Boardable] { let off = sv.board_off as usize; &self.stop_var_board[off..off + sv.board_len()] }
    #[cfg(test)]
    pub(crate) fn stop_sd_overflow_on(&self, date: Date, s: StopIdx) -> bool {
        self.day_index(date).is_some_and(|di| { let lv = self.day_stop_var_row(di)[s as usize]; lv != STOP_VAR_EMPTY && self.stop_var(s, lv).sd_overflow() })
    }
    /// Total number of distinct non-empty pattern day variants (including inline v0).
    pub fn variant_count(&self) -> usize { self.pat_meta.iter().filter(|m| m.v0_n_trips() > 0).count() + self.pat_vars.len() }

    /// Approximate size of all flat arrays in bytes (on disk, or on heap when not mapped).
    pub fn array_bytes(&self) -> usize {
        use std::mem::size_of;
        (self.day_t_min.len() + self.day_t_max.len() + self.var_trips.len() + self.var_deps.len()
            + self.static_board_off.len() + self.stop_var_off.len() + self.stop_var_sd.len() + self.pat_max_dwell0.len()
            + self.lb_stop_st.len() + self.lb_off.len() + self.lb_from.len() + self.lb_w.len()) * 4
            + (self.has_cont.len() + self.day_pat_bits.len() + self.stop_span.len()) * 8
            + self.day_pat_var.len() + self.day_stop_var.len()
            + self.pat_meta.len() * size_of::<PatMeta>() + self.pat_vars.len() * size_of::<PatVar>()
            + (self.static_board.len() + self.stop_var_board.len()) * size_of::<Boardable>()
            + (self.stop_v0.len() + self.stop_vars.len()) * size_of::<StopVar>()
            + self.pat_bbox.len() * size_of::<BBox>() + self.lm.len() * size_of::<LmRow>()
            + self.pat_grid.byte_size() + self.lb_walks.iter().map(MappedWalks::array_bytes).sum::<usize>()
    }

    /// Bytes on heap for lower-bound graph, ALT landmarks, and prebuilt footpath sets (0 when mapped).
    pub fn lb_heap_bytes(&self) -> usize {
        self.lb_stop_st.heap_bytes() + self.lb_off.heap_bytes() + self.lb_from.heap_bytes()
            + self.lb_w.heap_bytes() + self.lm.heap_bytes() + self.lb_walks.iter().map(MappedWalks::heap_bytes).sum::<usize>()
    }

    /// Bytes currently held on the heap (0 when loaded via `io::load` / mmap).
    pub fn heap_bytes(&self) -> usize {
        self.day_t_min.heap_bytes() + self.day_t_max.heap_bytes() + self.has_cont.heap_bytes() + self.day_pat_bits.heap_bytes()
            + self.pat_meta.heap_bytes() + self.day_pat_var.heap_bytes() + self.pat_vars.heap_bytes() + self.var_trips.heap_bytes()
            + self.var_deps.heap_bytes() + self.static_board_off.heap_bytes() + self.static_board.heap_bytes() + self.stop_span.heap_bytes()
            + self.day_stop_var.heap_bytes() + self.stop_v0.heap_bytes() + self.stop_var_off.heap_bytes() + self.stop_vars.heap_bytes()
            + self.stop_var_board.heap_bytes() + self.stop_var_sd.heap_bytes() + self.pat_bbox.heap_bytes() + self.pat_max_dwell0.heap_bytes()
            + self.pat_grid.heap_bytes() + self.lb_heap_bytes()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::testutil::{footpaths, hm, Builder, D0};
    use crate::{Query, Router};
    use kante_core::{io, Mode};
    use std::sync::Arc;

    #[test]
    fn mapped_round_trip_and_per_stop_overflow() {
        let mut b = Builder::new();
        let ([a, mid, c, d1, d2, d3], l) = (["A", "M", "C", "D1", "D2", "D3"].map(|n| b.stop(n)), b.line("L", Mode::Rail));
        let [p1, p2] = [[a, mid], [mid, c]].map(|st| b.pattern(l, &st));
        for times in [[hm(8, 0), hm(8, 10)], [hm(9, 0), hm(9, 10)]] { b.trip(p1, &times); }
        for times in [[hm(8, 15), hm(8, 30)], [MAX_PACKED_TIME + 100, MAX_PACKED_TIME + 200]] { b.trip(p2, &times); }
        for dst in [a, d1, d2, d3] { let p = b.pattern(l, &[mid, dst]); b.trip(p, &[hm(8, 20), hm(8, 30)]); }
        let (tt, dir) = (Arc::new(b.build().tt), std::env::temp_dir().join(format!("kante-raptor-ix-test-{}", std::process::id())));
        let path = dir.join("raptorindex.bin");
        io::save(&path, RAPTORINDEX_SCHEMA, &Router::index(&tt)).unwrap();
        let mapped: RaptorIndex = io::load(&path, RAPTORINDEX_SCHEMA).unwrap();
        assert_eq!(mapped.heap_bytes(), 0, "mapped index must hold 0 bytes on heap");
        assert!(mapped.var_deps.is_mapped() && mapped.day_pat_var.is_mapped());
        let (fp, rt_mem, rt_map) = (footpaths(tt.stops.len(), &[]), Router::new(tt.clone()), Router::with_index(tt.clone(), mapped).expect("index matches"));
        let di = rt_map.index_ref().day_index(D0).unwrap();
        assert_eq!(rt_map.index_ref().stop_var(a, rt_map.index_ref().day_stop_var_row(di)[a as usize]).sd_len, 0, "low-degree stop (board_len <= 4) should skip stop_var_sd");
        assert!(!rt_map.index_ref().stop_sd_overflow_on(D0, a), "stop A should stay on the packed fast path");
        assert!(rt_map.index_ref().stop_sd_overflow_on(D0, mid), "stop M (5 patterns, > MAX_PACKED_TIME) should overflow on its own");
        let (acc, egr) = ([(a, 0)], [(c, 0)]);
        let mut q = Query::new(D0, hm(7, 30), &acc, &egr, &fp); q.window = 7200;
        let js_map = rt_map.plan(&q);
        assert_eq!(rt_mem.plan(&q), js_map); assert!(!js_map.is_empty());
        drop(rt_map); let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn capped_non_exact_pat_vars_preserve_exact_results() {
        // 24 distinct service days (> MAX_PAT_VARS = 8 and > NUM_DAY_CLUSTERS = 16) force non-exact clustered PatVars.
        let mut b = Builder::new();
        let ((a, z), l) = ((b.stop_at("A", 0.0, 0.0), b.stop_at("Z", 3000.0, 0.0)), b.line("L", Mode::Rail));
        let p = b.pattern(l, &[a, z]);
        let day_trip: Vec<_> = (0..24u32).map(|d| {
            let (svc, t0, t1) = (b.service(&[d]), hm(8, 0) + d as Secs * 60, hm(8, 20) + d as Secs * 60);
            (d as Date, b.trip_on(p, svc, &[(t0, t0), (t1, t1)]))
        }).collect();
        let svc_all = b.service(&(0..24).collect::<Vec<_>>());
        let t_common = b.trip_on(p, svc_all, &[(hm(9, 0), hm(9, 0)), (hm(9, 20), hm(9, 20))]);
        let mut built = b.build(); built.tt.n_days = 24;
        let tt = Arc::new(built.tt);
        let rt = Router::new(tt.clone());
        let ix = rt.index_ref();
        assert!(ix.variant_count() <= NUM_DAY_CLUSTERS, "pattern variants must be capped to <= {NUM_DAY_CLUSTERS}");
        assert!(!ix.pat_meta[0].v0_exact() || ix.pat_vars.iter().any(|v| !v.is_exact()), "24 distinct days must produce at least one non-exact clustered PatVar");
        let (fp, bbox, acc, egr) = (footpaths(tt.stops.len(), &[]), BBox::around(LatLon::from_xy(1500.0, 0.0), 5000.0), [(a, 0)], [(z, 0)]);
        for &(d, ti) in &day_trip {
            let (date, expected_trip, common_trip) = (D0 + d, built.trips[ti], built.trips[t_common]);
            let dep_trips: Vec<_> = rt.departures(&[a], date, hm(7, 30), 10, None).into_iter().filter(|e| e.date == date).map(|e| e.trip).collect();
            assert_eq!(dep_trips, vec![expected_trip, common_trip], "departures mismatch on day {d}");
            let mut q = Query::new(date, hm(7, 30), &acc, &egr, &fp); q.window = 7200;
            assert_eq!(rt.plan(&q).iter().map(|j| j.dep).collect::<Vec<_>>(), vec![hm(8, 0) + d * 60, hm(9, 0)], "plan mismatch on day {d}");
            let vehs = rt.vehicles(&bbox, date, hm(8, 10) + d * 60, None);
            assert_eq!((vehs.len(), vehs.first().map(|v| v.trip)), (1, Some(expected_trip)), "vehicles mismatch on day {d}: {vehs:?}");
        }
    }
}
