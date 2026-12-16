//! Prebuilt read-in-place routing tables for [`crate::Router`] (`raptorindex.bin`).
//!
//! Built once by `kante build` from `timetable.bin` and mapped into memory via
//! [`kante_core::io::load`], so the engine holds no per-date or per-trip day
//! tables on the heap and answers any service date without a cold-date scan.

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

/// Bits of a packed stop departure that hold the index into
/// `RaptorIndex::static_boardable(stop)`. Supports up to 8,192 boardable patterns
/// per stop and departure times up to 524,287 s (~145.6 h); any stop that does not
/// fit overflows individually without disabling the fast path for other stops.
pub(crate) const ENT_BITS: u32 = 13;
pub(crate) const ENT_MASK: u32 = (1 << ENT_BITS) - 1;
pub(crate) const MAX_PACKED_TIME: Secs = 1 << (32 - ENT_BITS);

/// Sentinel in `day_pat_var`: pattern has no active trips on that day.
pub(crate) const PAT_VAR_EMPTY: u8 = 255;
/// Maximum exact per-pattern day variants kept per pattern (`0..8`). Patterns
/// with more than 8 exact day variants are bucketed into the global
/// [`NUM_DAY_CLUSTERS`] schedule regimes; non-exact variants carry a flag bit
/// and filter trips via `Timetable::trip_active` at query time.
const MAX_PAT_VARS: usize = 8;
const PAT_VAR_EXACT_FLAG: u32 = 1 << 31;
pub(crate) const PAT_VAR_LEN_MASK: u32 = (1 << 31) - 1;

/// Sentinel in `day_stop_var`: stop has no active boardable patterns on that day.
pub(crate) const STOP_VAR_EMPTY: u8 = 255;
/// Maximum exact per-stop day variants kept per stop (`0..16`). Hubs with more
/// than 16 exact day variants are bucketed into the global [`NUM_DAY_CLUSTERS`]
/// schedule regimes instead of falling back to the 5× year-union `static_board`.
const MAX_STOP_VARS: usize = 16;
const NUM_DAY_CLUSTERS: usize = 16;
const NUM_BUCKETS: usize = NUM_DAY_CLUSTERS + 1;
/// Minimum boardable patterns in a stop variant before materializing `stop_var_sd`
/// (scanning `<= 4` `Boardable` entries directly beats binary-searching `stop_var_sd`).
pub(crate) const MIN_SD_BOARD_LEN: usize = 5;
const STOP_CHUNK: usize = 16_384;
const STOP_VAR_OV_FLAG: u32 = 1 << 31;
const STOP_VAR_EXACT_FLAG: u32 = 1 << 30;
const STOP_VAR_LEN_MASK: u32 = (1 << 30) - 1;

/// One distinct non-empty active-pattern / departure-list day variant of a stop.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[repr(C)]
pub struct StopVar {
    pub sd_off: u32,
    pub sd_len: u32,
    pub board_off: u32,
    /// Bits `0..30`: `board_len`; bit 30: exact per-day variant (no `day_pat_bits` check needed);
    /// bit 31: `sd` overflowed `ENT_BITS` or `MAX_PACKED_TIME`.
    pub board_len_flags: u32,
}
kante_core::flat_struct!(StopVar: u32, u32, u32, u32);

impl StopVar {
    #[inline(always)]
    pub fn board_len(self) -> usize {
        (self.board_len_flags & STOP_VAR_LEN_MASK) as usize
    }
    #[inline(always)]
    pub fn is_exact(self) -> bool {
        (self.board_len_flags & STOP_VAR_EXACT_FLAG) != 0
    }
    #[inline(always)]
    pub fn sd_overflow(self) -> bool {
        (self.board_len_flags & STOP_VAR_OV_FLAG) != 0
    }
}

/// Agglomeratively cluster service days (`0..n_days`) into at most `k` schedule regimes
/// minimizing redundant active pattern-days `(pop(A|B)*(nA+nB) - pop(A)*nA - pop(B)*nB)`.
fn cluster_service_days(day_pat_bits: &[u64], n_days: usize, pat_words: usize, k: usize) -> Vec<u8> {
    use std::cmp::Reverse;
    use std::collections::BinaryHeap;
    if n_days == 0 {
        return Vec::new();
    }
    if n_days <= k || pat_words == 0 {
        return (0..n_days).map(|d| (d % k.max(1)) as u8).collect();
    }
    // Deduplicate identical day bitsets first.
    struct Group { bits: Vec<u64>, days: Vec<usize>, pop: u64, alive: bool }
    let mut g: Vec<Group> = Vec::new();
    let mut seen: FxHashMap<&[u64], usize> = FxHashMap::default();
    for d in 0..n_days {
        let row = &day_pat_bits[d * pat_words..(d + 1) * pat_words];
        if let Some(&gi) = seen.get(row) {
            g[gi].days.push(d);
        } else {
            seen.insert(row, g.len());
            let pop: u64 = row.iter().map(|w| w.count_ones() as u64).sum();
            g.push(Group { bits: row.to_vec(), days: vec![d], pop, alive: true });
        }
    }
    let m = g.len();
    let mut rem = m;
    if rem > k {
        let pair_cost = |a: &Group, b: &Group| -> (u64, u64) {
            let up: u64 = a.bits.iter().zip(&b.bits).map(|(&x, &y)| (x | y).count_ones() as u64).sum();
            let (na, nb) = (a.days.len() as u64, b.days.len() as u64);
            (up * (na + nb) - a.pop * na - b.pop * nb, up)
        };
        let initial: Vec<_> = (0..m)
            .into_par_iter()
            .flat_map_iter(|i| (i + 1..m).map(move |j| (i, j)))
            .map(|(i, j)| {
                let (cost, up) = pair_cost(&g[i], &g[j]);
                (Reverse(cost), i, j, up)
            })
            .collect();
        let mut heap = BinaryHeap::from(initial);
        while rem > k {
            let Some((_, i, j, up)) = heap.pop() else { break };
            if !g[i].alive || !g[j].alive {
                continue;
            }
            g[i].alive = false;
            g[j].alive = false;
            let nid = g.len();
            let bits: Vec<u64> = g[i].bits.iter().zip(&g[j].bits).map(|(&x, &y)| x | y).collect();
            let mut days = std::mem::take(&mut g[i].days);
            days.extend_from_slice(&g[j].days);
            g[j].days.clear();
            g.push(Group { bits, days, pop: up, alive: true });
            for o in 0..nid {
                if g[o].alive {
                    let (c2, u2) = pair_cost(&g[nid], &g[o]);
                    heap.push((Reverse(c2), o, nid, u2));
                }
            }
            rem -= 1;
        }
    }
    let mut day_cluster = vec![0u8; n_days];
    for (ci, grp) in g.iter().filter(|x| x.alive).enumerate() {
        for &d in &grp.days {
            day_cluster[d] = ci as u8;
        }
    }
    day_cluster
}

/// Coarse temporal + weekday cluster key so all active data of any single service
/// date lands in 2–3 contiguous L3-cache-friendly blocks instead of scattering across
/// hundreds of fine `(season, weekday_mask)` fragments.
#[inline]
fn temporal_cluster_key(wmask: u8, cnt: u16, first_d: u16, last_d: u16, id: usize) -> u64 {
    let bucket: u64 = if cnt >= 180 && (wmask & 0b001_1111) == 0b001_1111 {
        0 // All-year weekday / daily core (single contiguous hot block on every Mon–Fri)
    } else if cnt >= 80 && (wmask & 0b001_1111) != 0 {
        1 // Half-year / seasonal weekday
    } else if cnt >= 30 && (wmask & 0b010_0000) != 0 && (wmask & 0b001_1111) == 0 {
        2 // Saturday / weekend
    } else if cnt >= 30 && (wmask & 0b100_0000) != 0 && (wmask & 0b001_1111) == 0 {
        3 // Sunday / holiday
    } else {
        let mid_month = ((first_d as u64 + last_d as u64) / 2) / 30;
        4 + mid_month.min(15)
    };
    (bucket << 32) | (id as u64)
}

/// A pattern that can be boarded at a stop (pickup allowed, not the last stop).
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[repr(C)]
pub struct Boardable {
    pub pattern: PatternIdx,
    pub pos: u16,
    /// `Mode::bit` of the pattern's line.
    pub mode: u16,
}
kante_core::flat_struct!(Boardable: u32, u16, u16);

/// Static per-pattern metadata with its most frequent day-variant (`lv == 0`)
/// stored inline so common service days avoid a second lookup into `pat_vars`.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[repr(C)]
pub struct PatMeta {
    /// First entry of this pattern's non-primary variants (`lv >= 1`) in `RaptorIndex::pat_vars`.
    pub var_off: u32,
    /// Earliest and latest time of any trip of the pattern (service-day seconds).
    pub min: Secs,
    pub max: Secs,
    /// `Mode::bit` of the pattern's line.
    pub mode: u16,
    pub pad: u16,
    /// Inline variant 0 (`lv == 0`, most frequent service day).
    pub v0_col: u64,
    pub v0_trip: u32,
    /// Bits `0..31`: `n_trips`; bit 31: exact per-day variant (no `trip_active` check needed).
    pub v0_n: u32,
}
kante_core::flat_struct!(PatMeta: u32, i32, i32, u16, u16, u64, u32, u32);

impl PatMeta {
    #[inline(always)]
    pub fn v0_n_trips(self) -> u32 {
        self.v0_n & PAT_VAR_LEN_MASK
    }
    #[inline(always)]
    pub fn v0_exact(self) -> bool {
        (self.v0_n & PAT_VAR_EXACT_FLAG) != 0
    }
}

/// One distinct non-empty set of active trips of a pattern (`lv >= 1`).
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[repr(C)]
pub struct PatVar {
    /// Start of this variant's column-major departures in `RaptorIndex::var_deps`.
    pub col_off: u64,
    /// Start of this variant's trips in `RaptorIndex::var_trips`.
    pub trip_off: u32,
    /// Bits `0..31`: number of active trips; bit 31: exact per-day variant.
    pub n_trips: u32,
}
kante_core::flat_struct!(PatVar: u64, u32, u32);

impl PatVar {
    #[inline(always)]
    pub fn len(self) -> u32 {
        self.n_trips & PAT_VAR_LEN_MASK
    }
    #[inline(always)]
    pub fn is_exact(self) -> bool {
        (self.n_trips & PAT_VAR_EXACT_FLAG) != 0
    }
}

/// Prebuilt routing tables read in place from `raptorindex.bin`.
#[derive(Clone, Serialize, Deserialize)]
pub struct RaptorIndex {
    pub feed_version: String,
    pub start_date: Date,
    pub n_days: u32,
    pub n_stops: u32,
    pub n_patterns: u32,
    pub n_trips: u32,
    /// Earliest and latest boardable departure per service day (`n_days`), for exact day-range pruning.
    pub day_t_min: Arr<Secs>,
    pub day_t_max: Arr<Secs>,

    /// Bitset over trips: has at least one in-seat continuation.
    pub has_cont: Arr<u64>,

    /// Number of `u64` words per service day in `day_pat_bits` (`n_patterns.div_ceil(64)`).
    pub pat_words: u32,
    /// Per service day bitset of active patterns (`n_days * pat_words`, ~13.5 kB/day for CH).
    pub day_pat_bits: Arr<u64>,

    /// Static per-pattern metadata (`n_patterns`), with variant 0 inlined.
    pub pat_meta: Arr<PatMeta>,
    /// Day-major `[day * n_patterns + pattern]` → local variant index (`0..16`, `PAT_VAR_EMPTY = 255`).
    pub day_pat_var: Arr<u8>,
    /// Non-primary (`lv >= 1`) pattern day variants, grouped by pattern (`PatMeta::var_off`).
    pub pat_vars: Arr<PatVar>,
    /// Active trips per variant (`trip_off .. + n_trips`), frequency-tiered (all v0 contiguous first).
    pub var_trips: Arr<TripIdx>,
    /// Column-major scheduled departures per variant (`col_off + pos * n_trips .. + n_trips`),
    /// frequency-tiered (all v0 contiguous first for L3/TLB locality).
    pub var_deps: Arr<Secs>,

    /// Static boardable `(pattern, pos, mode)` per stop (all days, CSR by stop).
    pub static_board_off: Arr<u32>,
    pub static_board: Arr<Boardable>,
    /// Exact `[min_dep, max_dep]` scheduled departure span per stop across all boardable patterns (`[MAX, MIN]` if none).
    /// Lets `scan_round` skip `d = 0` (previous service day) and `d = 2` (next service day) in O(1) before touching stop variants.
    pub stop_span: Arr<[Secs; 2]>,
    /// Day-major `[day * n_stops + stop]` → local stop-variant index (`0..16`, `STOP_VAR_EMPTY = 255`).
    pub day_stop_var: Arr<u8>,
    /// Inline primary stop variant (`lv == 0`, most frequent service day) per stop (`n_stops`).
    pub stop_v0: Arr<StopVar>,
    /// Per-stop CSR offsets into non-primary `stop_vars` (`lv >= 1`, `n_stops + 1`).
    pub stop_var_off: Arr<u32>,
    /// Non-primary (`lv >= 1`) per-stop day variants, clustered by schedule regime in stop-ID order.
    pub stop_vars: Arr<StopVar>,
    /// Per-stop-variant `Boardable` slices (bucketed by schedule regime in stop-ID order for L3/`RssFile` locality).
    pub stop_var_board: Arr<Boardable>,
    /// Per-stop-variant packed departures `((dep << ENT_BITS) | local_board_idx)`, bucketed by schedule regime in stop-ID order.
    pub stop_var_sd: Arr<u32>,

    /// Stop-based bounding box per pattern (`n_patterns`, read in place for `vehicles()`).
    pub pat_bbox: Arr<BBox>,
    /// Maximum scheduled dwell at stop 0 (`dep(0) - arr(0) >= 0`) per pattern (`n_patterns`).
    pub pat_max_dwell0: Arr<Secs>,
    /// Static tiled spatial index (`VEH_CELL = 0.05°`) mapping map cells → patterns touching them.
    pub pat_grid: TiledGrid<PatternIdx>,

    /// Precomputed lower-bound station graph (read in place for target pruning; 0 MB heap).
    pub lb_stop_st: Arr<u32>,
    pub lb_off: Arr<u32>,
    pub lb_from: Arr<u32>,
    pub lb_w: Arr<Secs>,
    /// Interleaved 4-second-resolution ALT landmark distances per station (`n_stations`).
    pub lm: Arr<LmRow>,
    /// Precomputed station-level footpath graphs (e.g. `normal`, `step_free`, `few`), read in place.
    pub lb_walks: Vec<MappedWalks>,
}

struct BuiltPat {
    meta: PatMeta,
    max_dwell0: Secs,
    day_var: Vec<u8>,
    /// `(trips, exact)` per capped variant, sorted by descending day-usage frequency.
    variants: Vec<(Vec<TripIdx>, bool)>,
    var_span: Vec<(Secs, Secs)>,
}

/// Shared exact-or-clustered variant assignment for both patterns (`max_exact = 8`)
/// and stops (`max_exact = 16`).
struct VariantPlan {
    day_var: Vec<u8>,
    /// `(raw_ids, exact, day_count, primary_cluster)` sorted by descending day frequency.
    groups: Vec<(Vec<u32>, bool, u16, u8)>,
}

fn plan_day_variants(raw_day_var: &[u32], n_raw: usize, freqs: &[u32], day_cluster: &[u8], max_exact: usize) -> VariantPlan {
    let n_days = raw_day_var.len();
    let mut day_var = vec![255u8; n_days];
    if n_raw == 0 {
        return VariantPlan { day_var, groups: Vec::new() };
    }
    let mut groups = Vec::new();
    if n_raw <= max_exact {
        let mut order: Vec<usize> = (0..n_raw).collect();
        order.sort_unstable_by(|&a, &b| freqs[b].cmp(&freqs[a]).then(a.cmp(&b)));
        let mut remap = vec![0u8; n_raw];
        for (new_i, &old_i) in order.iter().enumerate() {
            remap[old_i] = new_i as u8;
        }
        let mut c_counts = vec![[0u16; NUM_DAY_CLUSTERS]; n_raw];
        let mut tot_cnt = vec![0u16; n_raw];
        for (d, &old) in raw_day_var.iter().enumerate() {
            if old != u32::MAX {
                let nv = remap[old as usize];
                day_var[d] = nv;
                c_counts[nv as usize][day_cluster[d] as usize] += 1;
                tot_cnt[nv as usize] += 1;
            }
        }
        groups.reserve(n_raw);
        for (i, &old_i) in order.iter().enumerate() {
            let best_c = (0..NUM_DAY_CLUSTERS).max_by_key(|&c| c_counts[i][c]).unwrap_or(0) as u8;
            groups.push((vec![old_i as u32], true, tot_cnt[i], best_c));
        }
    } else {
        let mut cl_raws: [Vec<u32>; NUM_DAY_CLUSTERS] = std::array::from_fn(|_| Vec::new());
        let mut cl_cnt = [0u16; NUM_DAY_CLUSTERS];
        for (d, &raw) in raw_day_var.iter().enumerate() {
            if raw == u32::MAX {
                continue;
            }
            let c = day_cluster[d] as usize;
            cl_cnt[c] += 1;
            cl_raws[c].push(raw);
        }
        let mut order: Vec<usize> = (0..NUM_DAY_CLUSTERS).filter(|&c| cl_cnt[c] > 0).collect();
        order.sort_unstable_by(|&a, &b| cl_cnt[b].cmp(&cl_cnt[a]).then(a.cmp(&b)));
        let mut cl_remap = [255u8; NUM_DAY_CLUSTERS];
        for (new_i, &c) in order.iter().enumerate() {
            cl_remap[c] = new_i as u8;
        }
        for (d, &raw) in raw_day_var.iter().enumerate() {
            if raw != u32::MAX {
                day_var[d] = cl_remap[day_cluster[d] as usize];
            }
        }
        groups.reserve(order.len());
        for &c in &order {
            let mut raws = std::mem::take(&mut cl_raws[c]);
            raws.sort_unstable();
            raws.dedup();
            let exact = raws.len() == 1;
            groups.push((raws, exact, cl_cnt[c], c as u8));
        }
    }
    VariantPlan { day_var, groups }
}

/// Emit every `(cx, cy)` cell touched by the straight segment `a`–`b` in `1e-7` degree units.
fn push_segment_cells(a: LatLon, b: LatLon, cell: f64, out: &mut Vec<(i32, i32)>) {
    if a.is_none() || b.is_none() {
        return;
    }
    let (x0, y0) = (a.lon as f64, a.lat as f64);
    let (x1, y1) = (b.lon as f64, b.lat as f64);
    let (cx0, cy0) = cell_of(cell, x0.min(x1), y0.min(y1));
    let (cx1, cy1) = cell_of(cell, x0.max(x1), y0.max(y1));
    let area = (cx1 as i64 - cx0 as i64 + 1) * (cy1 as i64 - cy0 as i64 + 1);
    if area <= 16 {
        for cx in cx0..=cx1 {
            for cy in cy0..=cy1 {
                out.push((cx, cy));
            }
        }
        return;
    }
    let dx = x1 - x0;
    let dy = y1 - y0;
    if dx.abs() < 1e-9 {
        for cy in cy0..=cy1 {
            out.push((cx0, cy));
        }
        return;
    }
    for cx in cx0..=cx1 {
        let lo_x = cx as f64 * cell;
        let hi_x = (cx + 1) as f64 * cell;
        let t_a = ((lo_x - x0) / dx).clamp(0.0, 1.0);
        let t_b = ((hi_x - x0) / dx).clamp(0.0, 1.0);
        let ya = y0 + dy * t_a.min(t_b);
        let yb = y0 + dy * t_a.max(t_b);
        let (_, r0) = cell_of(cell, lo_x, ya.min(yb));
        let (_, r1) = cell_of(cell, lo_x, ya.max(yb));
        for cy in r0.max(cy0)..=r1.min(cy1) {
            out.push((cx, cy));
        }
    }
}

/// Deduplicate active per-day keys (`0..n_days`), returning `(raw_day_var, keys, freqs)`.
fn dedup_days<K: Eq + std::hash::Hash>(n_days: usize, mut key_of: impl FnMut(usize) -> Option<K>) -> (Vec<u32>, Vec<K>, Vec<u32>) {
    let mut raw_day_var = vec![u32::MAX; n_days];
    let mut seen: FxHashMap<K, u32> = FxHashMap::default();
    let mut freqs: Vec<u32> = Vec::new();
    for (d, dv) in raw_day_var.iter_mut().enumerate() {
        let Some(key) = key_of(d) else { continue };
        let id = *seen.entry(key).or_insert_with(|| {
            let v = freqs.len() as u32;
            freqs.push(0);
            v
        });
        freqs[id as usize] += 1;
        *dv = id;
    }
    let mut slots: Vec<Option<K>> = (0..freqs.len()).map(|_| None).collect();
    for (k, id) in seen {
        slots[id as usize] = Some(k);
    }
    let keys = slots.into_iter().map(Option::unwrap).collect();
    (raw_day_var, keys, freqs)
}

fn collect_trips(trip_svc: &[u32], trips_off: u32, mut has: impl FnMut(u32) -> bool) -> Vec<TripIdx> {
    trip_svc
        .iter()
        .enumerate()
        .filter(|&(_, &si)| has(si))
        .map(|(j, _)| trips_off + j as u32)
        .collect()
}

fn build_pattern(tt: &Timetable, p: usize, day_cluster: &[u8]) -> BuiltPat {
    let pat = &tt.patterns[p];
    let n_days = tt.n_days as usize;
    let m = pat.n_trips as usize;
    let mode = tt.lines[pat.line as usize].mode.bit();
    let (min, max) = if m == 0 {
        (0, 0)
    } else {
        let (first, last) = (tt.trip_times(pat.trips_off), tt.trip_times(pat.trips_off + pat.n_trips - 1));
        (first.iter().min().unwrap_or(0), last.iter().max().unwrap_or(0))
    };
    let meta = PatMeta { var_off: 0, min, max, mode, pad: 0, v0_col: 0, v0_trip: 0, v0_n: 0 };
    let mut max_dwell0 = 0 as Secs;
    if pat.n_stops > 0 {
        for j in 0..pat.n_trips {
            let tm = tt.trip_times(pat.trips_off + j);
            max_dwell0 = max_dwell0.max((tm.get(1) - tm.get(0)).max(0));
        }
    }
    if m == 0 || n_days == 0 {
        return BuiltPat { meta, max_dwell0, day_var: vec![PAT_VAR_EMPTY; n_days], variants: Vec::new(), var_span: Vec::new() };
    }

    let mut svcs: Vec<ServiceIdx> = (0..m).map(|j| tt.trips[pat.trips_off as usize + j].service).collect();
    svcs.sort_unstable();
    svcs.dedup();
    let trip_svc: Vec<u32> = (0..m).map(|j| svcs.binary_search(&tt.trips[pat.trips_off as usize + j].service).unwrap() as u32).collect();

    let (day_var, variants): (Vec<u8>, Vec<(Vec<TripIdx>, bool)>) = if svcs.len() <= 64 {
        let (raw, keys, freqs) = dedup_days(n_days, |d| {
            let date = tt.start_date + d as Date;
            let smask = svcs.iter().enumerate().fold(0u64, |acc, (si, &svc)| acc | ((tt.service_active(svc, date) as u64) << si));
            (smask != 0).then_some(smask)
        });
        let plan = plan_day_variants(&raw, keys.len(), &freqs, day_cluster, MAX_PAT_VARS);
        let variants = plan
            .groups
            .into_iter()
            .map(|(raws, exact, _, _)| {
                let mask = raws.into_iter().fold(0u64, |acc, r| acc | keys[r as usize]);
                (collect_trips(&trip_svc, pat.trips_off, |si| (mask >> si) & 1 != 0), exact)
            })
            .collect();
        (plan.day_var, variants)
    } else {
        let words = svcs.len().div_ceil(64);
        let (raw, keys, freqs) = dedup_days(n_days, |d| {
            let date = tt.start_date + d as Date;
            let mut smask = vec![0u64; words];
            let mut any = false;
            for (si, &svc) in svcs.iter().enumerate() {
                if tt.service_active(svc, date) {
                    smask[si >> 6] |= 1u64 << (si & 63);
                    any = true;
                }
            }
            any.then_some(smask)
        });
        let plan = plan_day_variants(&raw, keys.len(), &freqs, day_cluster, MAX_PAT_VARS);
        let variants = plan
            .groups
            .into_iter()
            .map(|(raws, exact, _, _)| {
                let mut mask = vec![0u64; words];
                for r in raws {
                    for (dst, &src) in mask.iter_mut().zip(&keys[r as usize]) {
                        *dst |= src;
                    }
                }
                (collect_trips(&trip_svc, pat.trips_off, |si| (mask[si as usize >> 6] >> (si & 63)) & 1 != 0), exact)
            })
            .collect();
        (plan.day_var, variants)
    };

    let var_span = variants
        .iter()
        .map(|(trips, _)| {
            let (first, last) = (tt.trip_times(trips[0]), tt.trip_times(*trips.last().unwrap()));
            (first.iter().min().unwrap_or(0), last.iter().max().unwrap_or(0))
        })
        .collect();
    BuiltPat { meta, max_dwell0, day_var, variants, var_span }
}

/// Build the packed `(dep << ENT_BITS) | local_bi` departure list for one stop variant.
/// Skipped for `board_len < MIN_SD_BOARD_LEN` (scanning `<= 4` `Boardable` entries directly
/// avoids cold `stop_var_sd` faults and saves ~200–300 MB on DACH).
fn build_stop_sd(
    all: &[Boardable],
    board_len: usize,
    pairs: impl Iterator<Item = (u32, u32, u8)>,
    pat_meta: &[PatMeta],
    pat_vars: &[PatVar],
    var_deps: &[Secs],
) -> (Vec<u32>, bool) {
    if board_len > (1 << ENT_BITS) {
        return (Vec::new(), true);
    }
    if board_len < MIN_SD_BOARD_LEN {
        return (Vec::new(), false);
    }
    let mut sd = Vec::new();
    for (local_bi, bi, lv) in pairs {
        let b = all[bi as usize];
        let meta = pat_meta[b.pattern as usize];
        let (col_off, m) = if lv == 0 {
            (meta.v0_col, meta.v0_n_trips() as usize)
        } else {
            let v = pat_vars[meta.var_off as usize + lv as usize - 1];
            (v.col_off, v.len() as usize)
        };
        let start = col_off as usize + b.pos as usize * m;
        for &dep in &var_deps[start..start + m] {
            if !(0..MAX_PACKED_TIME).contains(&dep) {
                return (Vec::new(), true);
            }
            sd.push(((dep as u32) << ENT_BITS) | local_bi);
        }
    }
    sd.sort_unstable();
    sd.dedup();
    (sd, false)
}

struct BuiltStopVar {
    board: Vec<Boardable>,
    sd: Vec<u32>,
    ov: bool,
    exact: bool,
    bucket: u8,
}

struct BuiltStop {
    day_var: Vec<u8>,
    vars: Vec<BuiltStopVar>,
    span: [Secs; 2],
}

#[allow(clippy::too_many_arguments)]
fn build_stop(
    all: &[Boardable],
    n_days: usize,
    np: usize,
    day_pat_var: &[u8],
    day_cluster: &[u8],
    pat_meta: &[PatMeta],
    pat_vars: &[PatVar],
    var_deps: &[Secs],
) -> BuiltStop {
    if all.is_empty() || n_days == 0 {
        return BuiltStop { day_var: vec![STOP_VAR_EMPTY; n_days], vars: Vec::new(), span: [Secs::MAX, Secs::MIN] };
    }
    let mut s_min = Secs::MAX;
    let mut s_max = Secs::MIN;
    let mut add_span = |col_off: u64, m: usize, pos: usize| {
        if m > 0 {
            let start = col_off as usize + pos * m;
            s_min = s_min.min(var_deps[start]);
            s_max = s_max.max(var_deps[start + m - 1]);
        }
    };
    for &b in all {
        let p = b.pattern as usize;
        let pos = b.pos as usize;
        let meta = pat_meta[p];
        add_span(meta.v0_col, meta.v0_n_trips() as usize, pos);
        let v_hi = if p + 1 < np { pat_meta[p + 1].var_off as usize } else { pat_vars.len() };
        for v in &pat_vars[meta.var_off as usize..v_hi] {
            add_span(v.col_off, v.len() as usize, pos);
        }
    }

    let (raw_day_var, keys, freqs) = dedup_days(n_days, |d| {
        let row = &day_pat_var[d * np..(d + 1) * np];
        let cur: Vec<(u32, u8)> = all
            .iter()
            .enumerate()
            .filter_map(|(bi, &b)| {
                let lv = row[b.pattern as usize];
                (lv != PAT_VAR_EMPTY).then_some((bi as u32, lv))
            })
            .collect();
        (!cur.is_empty()).then_some(cur)
    });

    let plan = plan_day_variants(&raw_day_var, keys.len(), &freqs, day_cluster, MAX_STOP_VARS);
    let mut vars = Vec::with_capacity(plan.groups.len());
    for (raws, exact, cnt, best_c) in plan.groups {
        let merged;
        let pairs: &[(u32, u8)] = if raws.len() == 1 {
            &keys[raws[0] as usize]
        } else {
            let mut v = Vec::new();
            for r in raws {
                v.extend_from_slice(&keys[r as usize]);
            }
            v.sort_unstable();
            v.dedup();
            merged = v;
            &merged
        };
        let mut board: Vec<Boardable> = Vec::new();
        let mut bi_to_local: Vec<(u32, u32)> = Vec::new();
        for &(bi, _) in pairs {
            if bi_to_local.last().is_none_or(|&(last_bi, _)| last_bi != bi) {
                bi_to_local.push((bi, board.len() as u32));
                board.push(all[bi as usize]);
            }
        }
        let mut li = 0usize;
        let (sd, ov) = build_stop_sd(
            all,
            board.len(),
            pairs.iter().map(|&(bi, lv)| {
                while bi_to_local[li].0 < bi {
                    li += 1;
                }
                (bi_to_local[li].1, bi, lv)
            }),
            pat_meta,
            pat_vars,
            var_deps,
        );
        let bucket = if cnt >= 180 { 0 } else { 1 + best_c };
        vars.push(BuiltStopVar { board, sd, ov, exact, bucket });
    }
    BuiltStop { day_var: plan.day_var, vars, span: [s_min, s_max] }
}

/// Flatten bucketed arrays into one contiguous `Vec` while releasing each bucket immediately.
fn flatten_buckets<T>(buckets: &mut [Vec<T>; NUM_BUCKETS]) -> Vec<T> {
    let total: usize = buckets.iter().map(Vec::len).sum();
    let mut out = std::mem::take(&mut buckets[0]);
    out.reserve_exact(total.saturating_sub(out.len()));
    for b in &mut buckets[1..] {
        out.append(b);
        b.shrink_to_fit();
    }
    out
}

impl RaptorIndex {
    /// Build the precomputed routing tables from `tt` (without precomputed footpath sets).
    pub fn build(tt: &Timetable) -> Self {
        Self::build_with_footpaths(tt, &[])
    }

    /// Build all routing tables for `tt`, including the lower-bound station graph,
    /// ALT landmarks, and precomputed station-level footpath graphs for `fps`.
    pub fn build_with_footpaths(tt: &Timetable, fps: &[&Footpaths]) -> Self {
        let np = tt.patterns.len();
        let ns = tt.stops.len();
        let nt = tt.trips.len();
        let n_days = tt.n_days as usize;

        // 1. In-seat continuation trip bitset.
        let mut has_cont = vec![0u64; nt / 64 + 1];
        for c in tt.continuations.iter() {
            has_cont[c.from as usize >> 6] |= 1 << (c.from & 63);
        }

        // 2. Per-day active-pattern bitsets and global schedule-regime clustering
        //    (shared by both pattern-variant and stop-variant capping).
        let pat_words = np.div_ceil(64);
        let sw = tt.service_words as usize;
        let mut day_pat_bits = vec![0u64; n_days * pat_words];
        if np > 0 && n_days > 0 && sw > 0 {
            let mut pat_day_bits = vec![0u64; np * sw];
            pat_day_bits.par_chunks_mut(sw).enumerate().for_each(|(p, dst)| {
                let pat = &tt.patterns[p];
                let mut prev = kante_core::NONE;
                for j in 0..pat.n_trips as usize {
                    let svc = tt.trips[pat.trips_off as usize + j].service;
                    if svc != kante_core::NONE && svc != prev {
                        prev = svc;
                        let src = &tt.service_bits[svc as usize * sw..(svc as usize + 1) * sw];
                        for w in 0..sw {
                            dst[w] |= src[w];
                        }
                    }
                }
            });
            day_pat_bits.par_chunks_mut(pat_words).enumerate().for_each(|(d, row)| {
                let (dw, db) = (d >> 6, d & 63);
                for p in 0..np {
                    if (pat_day_bits[p * sw + dw] >> db) & 1 != 0 {
                        row[p >> 6] |= 1u64 << (p & 63);
                    }
                }
            });
        }
        let day_cluster = cluster_service_days(&day_pat_bits, n_days, pat_words, NUM_DAY_CLUSTERS);

        // 3. Per-pattern day variants (parallel across patterns, capped to <= MAX_PAT_VARS exact
        //    or <= NUM_DAY_CLUSTERS regime-clustered variants), then drop `built_pats` before stops.
        let built_pats: Vec<BuiltPat> = (0..np).into_par_iter().map(|p| build_pattern(tt, p, &day_cluster)).collect();

        let mut pat_meta = Vec::with_capacity(np);
        let mut pat_max_dwell0 = Vec::with_capacity(np);
        let mut pat_vars = Vec::new();
        for bp in &built_pats {
            let mut meta = bp.meta;
            meta.var_off = pat_vars.len() as u32;
            if let Some((v0, exact)) = bp.variants.first() {
                meta.v0_n = (v0.len() as u32) | if *exact { PAT_VAR_EXACT_FLAG } else { 0 };
            }
            pat_meta.push(meta);
            pat_max_dwell0.push(bp.max_dwell0);
            for (trips, exact) in bp.variants.iter().skip(1) {
                let n_trips = (trips.len() as u32) | if *exact { PAT_VAR_EXACT_FLAG } else { 0 };
                pat_vars.push(PatVar { col_off: 0, trip_off: 0, n_trips });
            }
        }

        // Temporal + weekday-clustered packing of `var_deps` / `var_trips` so all active
        // variants of any given service date sit in a few contiguous L3-friendly blocks.
        let mut var_keys: Vec<(u64, usize, usize)> = Vec::with_capacity(pat_meta.len() + pat_vars.len());
        let start_dow = (tt.start_date.rem_euclid(7)) as usize;
        for (p, bp) in built_pats.iter().enumerate() {
            let nv = bp.variants.len();
            if nv == 0 {
                continue;
            }
            let mut wmask = vec![0u8; nv];
            let mut cnt = vec![0u16; nv];
            let mut first_d = vec![u16::MAX; nv];
            let mut last_d = vec![0u16; nv];
            for (d, &lv) in bp.day_var.iter().enumerate() {
                if lv != PAT_VAR_EMPTY {
                    let i = lv as usize;
                    wmask[i] |= 1u8 << ((start_dow + d) % 7);
                    cnt[i] += 1;
                    if first_d[i] == u16::MAX {
                        first_d[i] = d as u16;
                    }
                    last_d[i] = d as u16;
                }
            }
            for lv in 0..nv {
                let key = temporal_cluster_key(wmask[lv], cnt[lv], first_d[lv], last_d[lv], p);
                var_keys.push((key, p, lv));
            }
        }
        var_keys.par_sort_unstable_by_key(|x| x.0);
        let var_order: Vec<(usize, usize)> = var_keys.into_iter().map(|(_, p, lv)| (p, lv)).collect();
        let mut total_trips = 0u32;
        let mut total_deps = 0u64;
        for &(p, lv) in &var_order {
            let m = built_pats[p].variants[lv].0.len() as u32;
            let n_stops = tt.patterns[p].n_stops as u64;
            if lv == 0 {
                pat_meta[p].v0_col = total_deps;
                pat_meta[p].v0_trip = total_trips;
            } else {
                let vi = pat_meta[p].var_off as usize + lv - 1;
                pat_vars[vi].col_off = total_deps;
                pat_vars[vi].trip_off = total_trips;
            }
            total_trips += m;
            total_deps += m as u64 * n_stops;
        }

        let mut day_pat_var = vec![PAT_VAR_EMPTY; n_days * np];
        let mut day_t_min = vec![Secs::MAX; n_days];
        let mut day_t_max = vec![Secs::MIN; n_days];
        if np > 0 && n_days > 0 {
            day_pat_var
                .par_chunks_mut(np)
                .zip(day_t_min.par_iter_mut().zip(day_t_max.par_iter_mut()))
                .enumerate()
                .for_each(|(d, (row, (dmin, dmax)))| {
                    let (mut mn, mut mx) = (Secs::MAX, Secs::MIN);
                    for (p, bp) in built_pats.iter().enumerate() {
                        let lv = bp.day_var[d];
                        row[p] = lv;
                        if lv != PAT_VAR_EMPTY {
                            let (a, b) = bp.var_span[lv as usize];
                            mn = mn.min(a);
                            mx = mx.max(b);
                        }
                    }
                    *dmin = mn;
                    *dmax = mx;
                });
        }

        let mut var_trips = Vec::with_capacity(total_trips as usize);
        for &(p, lv) in &var_order {
            var_trips.extend_from_slice(&built_pats[p].variants[lv].0);
        }

        let mut var_deps = vec![0 as Secs; total_deps as usize];
        let mut slices: Vec<(usize, usize, &mut [Secs])> = Vec::with_capacity(var_order.len());
        let mut rem = var_deps.as_mut_slice();
        for &(p, lv) in &var_order {
            let len = built_pats[p].variants[lv].0.len() * tt.patterns[p].n_stops as usize;
            let (head, tail) = rem.split_at_mut(len);
            slices.push((p, lv, head));
            rem = tail;
        }
        slices.into_par_iter().for_each(|(p, lv, block)| {
            let trips = &built_pats[p].variants[lv].0;
            let m = trips.len();
            let n = tt.patterns[p].n_stops as usize;
            let mut pref_max = Secs::MIN;
            for (j, &t) in trips.iter().enumerate() {
                let tm = tt.trip_times(t);
                let pairs = tm.rel.as_chunks::<2>().0;
                let mut end = Secs::MIN;
                for (i, d) in pairs.iter().enumerate() {
                    let a = d[0] + tm.start;
                    let dep = d[1] + tm.start;
                    if i + 1 < n {
                        block[i * m + j] = dep;
                    }
                    end = end.max(a).max(dep);
                }
                pref_max = pref_max.max(end);
                if n > 0 {
                    // Column `n - 1` is never boarded (`pos + 1 < n_stops`): store prefix-max trip end
                    // so `vehicles()` can binary-search the first still-running trip in O(log m).
                    block[(n - 1) * m + j] = pref_max;
                }
            }
        });
        // Release all per-pattern build buffers before building stop tables.
        drop((built_pats, var_order));

        // 4. Static per-stop boardable patterns (sorted by pattern for bitset & queue_pos page locality).
        let mut static_board_off = Vec::with_capacity(ns + 1);
        let mut static_board = Vec::new();
        static_board_off.push(0u32);
        let has_sp = tt.stop_pattern_off.len() == ns + 1;
        for s in 0..ns as StopIdx {
            let start = static_board.len();
            if has_sp {
                for sp in tt.stop_patterns(s) {
                    let (p, pos) = (sp.pattern, sp.pos);
                    let pat = &tt.patterns[p as usize];
                    if pos + 1 < pat.n_stops && tt.pattern_flags[pat.stops_off as usize + pos as usize] & FLAG_NO_PICKUP == 0 {
                        static_board.push(Boardable { pattern: p, pos, mode: tt.lines[pat.line as usize].mode.bit() });
                    }
                }
            }
            static_board[start..].sort_unstable_by_key(|b| (b.pattern, b.pos));
            static_board_off.push(static_board.len() as u32);
        }

        // 5. Build per-stop day variants in chunks (`STOP_CHUNK`) directly into Bucket 0 (daily core)
        //    + Buckets 1..=16 (schedule regime) in stop-ID order, bounding peak build heap.
        let mut stop_span = vec![[Secs::MAX, Secs::MIN]; ns];
        let mut day_stop_var = vec![STOP_VAR_EMPTY; n_days * ns];
        let empty_sv = StopVar { sd_off: 0, sd_len: 0, board_off: 0, board_len_flags: 0 };
        let mut stop_v0 = vec![empty_sv; ns];
        let mut v0_bucket = vec![255u8; ns];
        let mut stop_var_off = Vec::with_capacity(ns + 1);
        stop_var_off.push(0u32);
        let mut stop_vars = Vec::new();
        let mut vars_bucket: Vec<u8> = Vec::new();
        let mut bucket_board: [Vec<Boardable>; NUM_BUCKETS] = std::array::from_fn(|_| Vec::new());
        let mut bucket_sd: [Vec<u32>; NUM_BUCKETS] = std::array::from_fn(|_| Vec::new());

        for chunk_start in (0..ns).step_by(STOP_CHUNK) {
            let chunk_end = (chunk_start + STOP_CHUNK).min(ns);
            let chunk: Vec<BuiltStop> = (chunk_start..chunk_end)
                .into_par_iter()
                .map(|s| {
                    let all = &static_board[static_board_off[s] as usize..static_board_off[s + 1] as usize];
                    build_stop(all, n_days, np, &day_pat_var, &day_cluster, &pat_meta, &pat_vars, &var_deps)
                })
                .collect();
            if n_days > 0 {
                day_stop_var.par_chunks_mut(ns).enumerate().for_each(|(d, row)| {
                    for (off, bs) in chunk.iter().enumerate() {
                        row[chunk_start + off] = bs.day_var[d];
                    }
                });
            }
            for (off, bs) in chunk.into_iter().enumerate() {
                let s = chunk_start + off;
                stop_span[s] = bs.span;
                for (lv, v) in bs.vars.into_iter().enumerate() {
                    let b = v.bucket as usize;
                    let board_off = u32::try_from(bucket_board[b].len()).expect("stop_var_board exceeds u32::MAX");
                    let sd_off = u32::try_from(bucket_sd[b].len()).expect("stop_var_sd exceeds u32::MAX");
                    let mut blf = v.board.len() as u32;
                    if v.exact {
                        blf |= STOP_VAR_EXACT_FLAG;
                    }
                    if v.ov {
                        blf |= STOP_VAR_OV_FLAG;
                    }
                    let sv = StopVar { sd_off, sd_len: v.sd.len() as u32, board_off, board_len_flags: blf };
                    bucket_board[b].extend_from_slice(&v.board);
                    bucket_sd[b].extend_from_slice(&v.sd);
                    if lv == 0 {
                        stop_v0[s] = sv;
                        v0_bucket[s] = v.bucket;
                    } else {
                        stop_vars.push(sv);
                        vars_bucket.push(v.bucket);
                    }
                }
                stop_var_off.push(stop_vars.len() as u32);
            }
        }
        let mut board_base = [0u32; NUM_BUCKETS];
        let mut sd_base = [0u32; NUM_BUCKETS];
        let (mut b_acc, mut s_acc) = (0usize, 0usize);
        for b in 0..NUM_BUCKETS {
            board_base[b] = u32::try_from(b_acc).expect("stop_var_board exceeds u32::MAX");
            sd_base[b] = u32::try_from(s_acc).expect("stop_var_sd exceeds u32::MAX");
            b_acc += bucket_board[b].len();
            s_acc += bucket_sd[b].len();
        }
        for (sv, &b) in stop_v0.iter_mut().zip(&v0_bucket) {
            if (b as usize) < NUM_BUCKETS {
                sv.board_off += board_base[b as usize];
                sv.sd_off += sd_base[b as usize];
            }
        }
        for (sv, &b) in stop_vars.iter_mut().zip(&vars_bucket) {
            sv.board_off += board_base[b as usize];
            sv.sd_off += sd_base[b as usize];
        }
        drop((v0_bucket, vars_bucket));
        let stop_var_board = flatten_buckets(&mut bucket_board);
        let stop_var_sd = flatten_buckets(&mut bucket_sd);

        // 5. Static pattern bounding boxes and tiled spatial grid (`VEH_CELL = 0.05°`) for local `vehicles()`.
        let pat_spatial: Vec<(BBox, Vec<(u64, PatternIdx)>)> = (0..np)
            .into_par_iter()
            .map(|p| {
                let pat = &tt.patterns[p];
                let stops = tt.pattern_stops(p as PatternIdx);
                let mut bbox = BBox::empty();
                for &s in stops {
                    let pos = tt.stops[s as usize].pos;
                    if !pos.is_none() {
                        bbox.extend(&pos);
                    }
                }
                if pat.n_trips == 0 || stops.len() < 2 {
                    return (bbox, Vec::new());
                }
                let mut cells = Vec::with_capacity(stops.len() * 2);
                for w in stops.windows(2) {
                    push_segment_cells(tt.stops[w[0] as usize].pos, tt.stops[w[1] as usize].pos, VEH_CELL, &mut cells);
                }
                cells.sort_unstable();
                cells.dedup();
                let packed = cells.into_iter().map(|(cx, cy)| (pack_cell_key(cx, cy), p as PatternIdx)).collect();
                (bbox, packed)
            })
            .collect();
        let mut pat_bbox = Vec::with_capacity(np);
        let total_grid_entries: usize = pat_spatial.iter().map(|(_, v)| v.len()).sum();
        let mut grid_entries = Vec::with_capacity(total_grid_entries);
        for (bbox, entries) in pat_spatial {
            pat_bbox.push(bbox);
            grid_entries.extend_from_slice(&entries);
        }
        grid_entries.par_sort_unstable_by(|a, b| a.0.cmp(&b.0).then(a.1.cmp(&b.1)));
        let pat_grid = TiledGrid::from_sorted_packed(VEH_CELL, grid_entries);

        // 6. Lower-bound station graph, ALT landmarks, and precomputed station footpath graphs.
        let (lb_stop_st, lb_off, lb_from, lb_w, lm, lb_walks) = build_graph_and_landmarks(tt, fps);

        RaptorIndex {
            feed_version: tt.feed_version.clone(),
            start_date: tt.start_date,
            n_days: tt.n_days,
            n_stops: ns as u32,
            n_patterns: np as u32,
            n_trips: nt as u32,
            day_t_min: day_t_min.into(),
            day_t_max: day_t_max.into(),
            has_cont: has_cont.into(),
            pat_words: pat_words as u32,
            day_pat_bits: day_pat_bits.into(),
            pat_meta: pat_meta.into(),
            day_pat_var: day_pat_var.into(),
            pat_vars: pat_vars.into(),
            var_trips: var_trips.into(),
            var_deps: var_deps.into(),
            static_board_off: static_board_off.into(),
            static_board: static_board.into(),
            stop_span: stop_span.into(),
            day_stop_var: day_stop_var.into(),
            stop_v0: stop_v0.into(),
            stop_var_off: stop_var_off.into(),
            stop_vars: stop_vars.into(),
            stop_var_board: stop_var_board.into(),
            stop_var_sd: stop_var_sd.into(),
            pat_bbox: pat_bbox.into(),
            pat_max_dwell0: pat_max_dwell0.into(),
            pat_grid,
            lb_stop_st: lb_stop_st.into(),
            lb_off: lb_off.into(),
            lb_from: lb_from.into(),
            lb_w: lb_w.into(),
            lm: lm.into(),
            lb_walks,
        }
    }

    /// Whether this index matches `tt`.
    pub fn matches(&self, tt: &Timetable) -> bool {
        self.feed_version == tt.feed_version
            && self.start_date == tt.start_date
            && self.n_days == tt.n_days
            && self.n_stops as usize == tt.stops.len()
            && self.n_patterns as usize == tt.patterns.len()
            && self.n_trips as usize == tt.trips.len()
            && self.stop_span.len() == tt.stops.len()
            && self.stop_v0.len() == tt.stops.len()
            && self.lb_stop_st.len() == tt.stops.len()
            && self.lb_off.len() == tt.stations.len() + 1
            && self.lm.len() == tt.stations.len()
    }

    #[inline]
    pub(crate) fn day_index(&self, date: Date) -> Option<usize> {
        let d = date - self.start_date;
        (d >= 0 && (d as u32) < self.n_days).then_some(d as usize)
    }

    #[inline]
    pub(crate) fn trip_has_cont(&self, t: TripIdx) -> bool {
        (self.has_cont[t as usize >> 6] >> (t & 63)) & 1 == 1
    }

    #[inline]
    pub(crate) fn static_boardable(&self, s: StopIdx) -> &[Boardable] {
        &self.static_board[self.static_board_off[s as usize] as usize..self.static_board_off[s as usize + 1] as usize]
    }

    #[inline]
    pub(crate) fn day_pat_bits_row(&self, day_idx: usize) -> &[u64] {
        let w = self.pat_words as usize;
        &self.day_pat_bits[day_idx * w..(day_idx + 1) * w]
    }

    #[inline]
    pub(crate) fn day_stop_var_row(&self, day_idx: usize) -> &[u8] {
        let ns = self.n_stops as usize;
        &self.day_stop_var[day_idx * ns..(day_idx + 1) * ns]
    }

    #[inline]
    pub(crate) fn stop_var(&self, s: StopIdx, lv: u8) -> StopVar {
        if lv == 0 {
            self.stop_v0[s as usize]
        } else {
            self.stop_vars[self.stop_var_off[s as usize] as usize + lv as usize - 1]
        }
    }

    #[inline]
    pub(crate) fn stop_var_board_slice(&self, sv: StopVar) -> &[Boardable] {
        let off = sv.board_off as usize;
        &self.stop_var_board[off..off + sv.board_len()]
    }

    #[cfg(test)]
    pub(crate) fn stop_sd_overflow_on(&self, date: Date, s: StopIdx) -> bool {
        let Some(di) = self.day_index(date) else { return false };
        let lv = self.day_stop_var_row(di)[s as usize];
        lv != STOP_VAR_EMPTY && self.stop_var(s, lv).sd_overflow()
    }

    /// Total number of distinct non-empty pattern day variants (including inline v0).
    pub fn variant_count(&self) -> usize {
        self.pat_meta.iter().filter(|m| m.v0_n_trips() > 0).count() + self.pat_vars.len()
    }

    /// Approximate size of all flat arrays in bytes (on disk, or on heap when not mapped).
    pub fn array_bytes(&self) -> usize {
        use std::mem::size_of;
        (self.day_t_min.len() + self.day_t_max.len() + self.var_trips.len() + self.var_deps.len()
            + self.static_board_off.len() + self.stop_var_off.len() + self.stop_var_sd.len()
            + self.pat_max_dwell0.len() + self.lb_stop_st.len() + self.lb_off.len() + self.lb_from.len() + self.lb_w.len()) * 4
            + (self.has_cont.len() + self.day_pat_bits.len() + self.stop_span.len()) * 8
            + self.day_pat_var.len() + self.day_stop_var.len()
            + self.pat_meta.len() * size_of::<PatMeta>() + self.pat_vars.len() * size_of::<PatVar>()
            + (self.static_board.len() + self.stop_var_board.len()) * size_of::<Boardable>()
            + (self.stop_v0.len() + self.stop_vars.len()) * size_of::<StopVar>()
            + self.pat_bbox.len() * size_of::<BBox>() + self.lm.len() * size_of::<LmRow>()
            + self.pat_grid.byte_size() + self.lb_walks.iter().map(MappedWalks::array_bytes).sum::<usize>()
    }

    /// Bytes held on the heap by the lower-bound graph, ALT landmarks, and prebuilt footpath sets (0 when mapped).
    pub fn lb_heap_bytes(&self) -> usize {
        self.lb_stop_st.heap_bytes() + self.lb_off.heap_bytes() + self.lb_from.heap_bytes()
            + self.lb_w.heap_bytes() + self.lm.heap_bytes()
            + self.lb_walks.iter().map(MappedWalks::heap_bytes).sum::<usize>()
    }

    /// Bytes currently held on the heap (0 when loaded via `io::load` / mmap).
    pub fn heap_bytes(&self) -> usize {
        self.day_t_min.heap_bytes() + self.day_t_max.heap_bytes() + self.has_cont.heap_bytes()
            + self.day_pat_bits.heap_bytes() + self.pat_meta.heap_bytes() + self.day_pat_var.heap_bytes()
            + self.pat_vars.heap_bytes() + self.var_trips.heap_bytes() + self.var_deps.heap_bytes()
            + self.static_board_off.heap_bytes() + self.static_board.heap_bytes() + self.stop_span.heap_bytes()
            + self.day_stop_var.heap_bytes() + self.stop_v0.heap_bytes() + self.stop_var_off.heap_bytes()
            + self.stop_vars.heap_bytes() + self.stop_var_board.heap_bytes() + self.stop_var_sd.heap_bytes()
            + self.pat_bbox.heap_bytes() + self.pat_max_dwell0.heap_bytes() + self.pat_grid.heap_bytes()
            + self.lb_heap_bytes()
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
        let a = b.stop("A");
        let mid = b.stop("M");
        let c = b.stop("C");
        let d1 = b.stop("D1");
        let d2 = b.stop("D2");
        let d3 = b.stop("D3");
        let l = b.line("L", Mode::Rail);
        let p1 = b.pattern(l, &[a, mid]);
        let p2 = b.pattern(l, &[mid, c]);
        let p3 = b.pattern(l, &[mid, a]);
        let p4 = b.pattern(l, &[mid, d1]);
        let p5 = b.pattern(l, &[mid, d2]);
        let p6 = b.pattern(l, &[mid, d3]);
        b.trip(p1, &[hm(8, 0), hm(8, 10)]);
        b.trip(p1, &[hm(9, 0), hm(9, 10)]);
        b.trip(p2, &[hm(8, 15), hm(8, 30)]);
        b.trip(p2, &[MAX_PACKED_TIME + 100, MAX_PACKED_TIME + 200]);
        for p in [p3, p4, p5, p6] {
            b.trip(p, &[hm(8, 20), hm(8, 30)]);
        }
        let built = b.build();
        let tt = Arc::new(built.tt);

        let ix = Router::index(&tt);
        let dir = std::env::temp_dir().join(format!("kante-raptor-ix-test-{}", std::process::id()));
        let path = dir.join("raptorindex.bin");
        io::save(&path, RAPTORINDEX_SCHEMA, &ix).unwrap();
        let mapped: RaptorIndex = io::load(&path, RAPTORINDEX_SCHEMA).unwrap();
        assert_eq!(mapped.heap_bytes(), 0, "mapped index must hold 0 bytes on heap");
        assert!(mapped.var_deps.is_mapped());
        assert!(mapped.day_pat_var.is_mapped());

        let fp = footpaths(tt.stops.len(), &[]);
        let rt_mem = Router::new(tt.clone());
        let rt_map = Router::with_index(tt.clone(), mapped).expect("index matches");
        // Stop A has only 1 boardable pattern (<= 4), so `stop_var_sd` is skipped cleanly.
        let di = rt_map.index_ref().day_index(D0).unwrap();
        let a_sv = rt_map.index_ref().stop_var(a, rt_map.index_ref().day_stop_var_row(di)[a as usize]);
        assert_eq!(a_sv.sd_len, 0, "low-degree stop (board_len <= 4) should skip stop_var_sd");
        assert!(!rt_map.index_ref().stop_sd_overflow_on(D0, a), "stop A should stay on the packed fast path");
        assert!(rt_map.index_ref().stop_sd_overflow_on(D0, mid), "stop M (5 patterns, > MAX_PACKED_TIME) should overflow on its own");

        let acc = [(a, 0)];
        let egr = [(c, 0)];
        let mut q = Query::new(D0, hm(7, 30), &acc, &egr, &fp);
        q.window = 7200;
        let js_mem = rt_mem.plan(&q);
        let js_map = rt_map.plan(&q);
        assert_eq!(js_mem, js_map);
        assert!(!js_map.is_empty());

        drop(rt_map);
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn capped_non_exact_pat_vars_preserve_exact_results() {
        // 24 distinct service days on one pattern (> MAX_PAT_VARS = 8 and > NUM_DAY_CLUSTERS = 16),
        // so regime clustering merges days into non-exact pattern variants.
        let mut b = Builder::new();
        let (a, z) = (b.stop_at("A", 0.0, 0.0), b.stop_at("Z", 3000.0, 0.0));
        let l = b.line("L", Mode::Rail);
        let p = b.pattern(l, &[a, z]);
        let mut day_trip = Vec::new();
        for d in 0..24u32 {
            let svc = b.service(&[d]);
            let ds = d as Secs;
            let t = b.trip_on(p, svc, &[(hm(8, 0) + ds * 60, hm(8, 0) + ds * 60), (hm(8, 20) + ds * 60, hm(8, 20) + ds * 60)]);
            day_trip.push((d as Date, t));
        }
        // Common trip running all 24 days at 09:00 so every day has 2 active trips out of 25 in the union.
        let all_days: Vec<u32> = (0..24).collect();
        let svc_all = b.service(&all_days);
        let t_common = b.trip_on(p, svc_all, &[(hm(9, 0), hm(9, 0)), (hm(9, 20), hm(9, 20))]);
        let mut built = b.build();
        built.tt.n_days = 24;
        let tt = Arc::new(built.tt);
        let rt = Router::new(tt.clone());
        let ix = rt.index_ref();
        assert!(ix.variant_count() <= NUM_DAY_CLUSTERS, "pattern variants must be capped to <= {NUM_DAY_CLUSTERS}");
        let meta = ix.pat_meta[0];
        let any_non_exact = !meta.v0_exact() || ix.pat_vars.iter().any(|v| !v.is_exact());
        assert!(any_non_exact, "24 distinct days must produce at least one non-exact clustered PatVar");

        let fp = footpaths(tt.stops.len(), &[]);
        let bbox = BBox::around(LatLon::from_xy(1500.0, 0.0), 5000.0);
        for &(d, ti) in &day_trip {
            let date = D0 + d;
            let expected_trip = built.trips[ti];
            let common_trip = built.trips[t_common];
            // 1. Departures on `date` must return ONLY the 2 trips active on `date` (not the other 23 in the union).
            let deps = rt.departures(&[a], date, hm(7, 30), 10, None);
            let dep_trips: Vec<TripIdx> = deps.iter().filter(|e| e.date == date).map(|e| e.trip).collect();
            assert_eq!(dep_trips, vec![expected_trip, common_trip], "departures mismatch on day {d}");
            // 2. Range plan must find ONLY those 2 departures.
            let (acc, egr) = ([(a, 0)], [(z, 0)]);
            let mut q = Query::new(date, hm(7, 30), &acc, &egr, &fp);
            q.window = 7200;
            let js = rt.plan(&q);
            let plan_deps: Vec<Secs> = js.iter().map(|j| j.dep).collect();
            assert_eq!(plan_deps, vec![hm(8, 0) + d * 60, hm(9, 0)], "plan mismatch on day {d}");
            // 3. Vehicles at 08:10 + d min must return ONLY `expected_trip`.
            let vehs = rt.vehicles(&bbox, date, hm(8, 10) + d * 60, None);
            assert_eq!(vehs.len(), 1, "vehicles count mismatch on day {d}: {vehs:?}");
            assert_eq!(vehs[0].trip, expected_trip, "vehicles trip mismatch on day {d}");
        }
    }
}
