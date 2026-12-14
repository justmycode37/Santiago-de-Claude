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
pub const RAPTORINDEX_SCHEMA: &str = "raptorindex-v10";

/// Grid cell size for `RaptorIndex::pat_grid` in `1e-7` degrees (0.05° ≈ 5.5 km N–S × 3.8 km E–W).
pub(crate) const VEH_CELL: f64 = 500_000.0;

/// Bits of a packed stop departure that hold the index into
/// `RaptorIndex::static_boardable(stop)`. Supports up to 8,192 boardable patterns
/// per stop and departure times up to 524,287 s (~145.6 h); any stop that does not
/// fit overflows individually without disabling the fast path for other stops.
pub(crate) const ENT_BITS: u32 = 13;
pub(crate) const ENT_MASK: u32 = (1 << ENT_BITS) - 1;
pub(crate) const MAX_PACKED_TIME: Secs = 1 << (32 - ENT_BITS);

/// Sentinel in `day_stop_var`: stop has no active boardable patterns on that day.
pub(crate) const STOP_VAR_EMPTY: u8 = 255;
/// Maximum exact per-stop day variants kept per stop (`0..16`). Hubs with more
/// than 16 exact day variants are bucketed into the global [`NUM_DAY_CLUSTERS`]
/// schedule regimes instead of falling back to the 5× year-union `static_board`.
const MAX_STOP_VARS: usize = 16;
const NUM_DAY_CLUSTERS: usize = 16;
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
    let mut g_bits: Vec<Vec<u64>> = Vec::new();
    let mut g_days: Vec<Vec<usize>> = Vec::new();
    let mut g_pop: Vec<u64> = Vec::new();
    let mut g_n: Vec<u64> = Vec::new();
    let mut seen: FxHashMap<&[u64], usize> = FxHashMap::default();
    for d in 0..n_days {
        let row = &day_pat_bits[d * pat_words..(d + 1) * pat_words];
        if let Some(&gi) = seen.get(row) {
            g_days[gi].push(d);
            g_n[gi] += 1;
        } else {
            let gi = g_bits.len();
            seen.insert(row, gi);
            let pop: u64 = row.iter().map(|w| w.count_ones() as u64).sum();
            g_bits.push(row.to_vec());
            g_days.push(vec![d]);
            g_pop.push(pop);
            g_n.push(1);
        }
    }
    let m = g_bits.len();
    let mut alive = vec![true; m];
    let mut rem = m;
    if rem > k {
        let union_pop = |a: &[u64], b: &[u64]| -> u64 {
            a.iter().zip(b.iter()).map(|(&x, &y)| (x | y).count_ones() as u64).sum()
        };
        let initial: Vec<(Reverse<u64>, usize, usize, u64)> = (0..m)
            .into_par_iter()
            .flat_map_iter(|i| {
                let bi = &g_bits[i];
                let (pi, ni) = (g_pop[i], g_n[i]);
                let g_bits = &g_bits;
                let g_pop = &g_pop;
                let g_n = &g_n;
                (i + 1..m).map(move |j| {
                    let up = union_pop(bi, &g_bits[j]);
                    let cost = up * (ni + g_n[j]) - pi * ni - g_pop[j] * g_n[j];
                    (Reverse(cost), i, j, up)
                })
            })
            .collect();
        let mut heap: BinaryHeap<(Reverse<u64>, usize, usize, u64)> = BinaryHeap::from(initial);
        while rem > k {
            let Some((_, i, j, up)) = heap.pop() else { break };
            if !alive[i] || !alive[j] {
                continue;
            }
            alive[i] = false;
            alive[j] = false;
            let nid = g_bits.len();
            let nb: Vec<u64> = g_bits[i].iter().zip(&g_bits[j]).map(|(&x, &y)| x | y).collect();
            let mut nd = std::mem::take(&mut g_days[i]);
            nd.extend_from_slice(&g_days[j]);
            g_days[j].clear();
            let nn = g_n[i] + g_n[j];
            g_bits.push(nb);
            g_days.push(nd);
            g_pop.push(up);
            g_n.push(nn);
            alive.push(true);
            let nb_ref = &g_bits[nid];
            for o in 0..nid {
                if alive[o] {
                    let u2 = union_pop(nb_ref, &g_bits[o]);
                    let c2 = u2 * (nn + g_n[o]) - up * nn - g_pop[o] * g_n[o];
                    heap.push((Reverse(c2), o, nid, u2));
                }
            }
            rem -= 1;
        }
    }
    let mut day_cluster = vec![0u8; n_days];
    let mut ci = 0u8;
    for (i, &ok) in alive.iter().enumerate() {
        if ok {
            for &d in &g_days[i] {
                day_cluster[d] = ci;
            }
            ci += 1;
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
    pub v0_n: u32,
}
kante_core::flat_struct!(PatMeta: u32, i32, i32, u16, u16, u64, u32, u32);

/// One distinct non-empty set of active trips of a pattern (`lv >= 1`).
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[repr(C)]
pub struct PatVar {
    /// Start of this variant's column-major departures in `RaptorIndex::var_deps`.
    pub col_off: u64,
    /// Start of this variant's trips in `RaptorIndex::var_trips`.
    pub trip_off: u32,
    /// Number of active trips in this variant.
    pub n_trips: u32,
}
kante_core::flat_struct!(PatVar: u64, u32, u32);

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
    /// Day-major `[day * n_patterns + pattern]` → local variant index (`u16::MAX` = no trips on that day).
    pub day_pat_var: Arr<u16>,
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
    /// Interleaved 1-second-resolution ALT landmark distances per station (`n_stations`).
    pub lm: Arr<LmRow>,
    /// Precomputed station-level footpath graphs (e.g. `normal`, `step_free`, `few`), read in place.
    pub lb_walks: Vec<MappedWalks>,
}

struct BuiltPat {
    meta: PatMeta,
    max_dwell0: Secs,
    day_var: Vec<u16>,
    variants: Vec<Vec<TripIdx>>,
    var_span: Vec<(Secs, Secs)>,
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

/// Reorder `variants` by descending day-usage frequency and remap `day_var` accordingly.
fn sort_variants_by_freq<T>(day_var: &mut [u16], variants: &mut Vec<T>) {
    let nv = variants.len();
    if nv <= 1 {
        return;
    }
    let mut freq = vec![0u32; nv];
    for &lv in day_var.iter() {
        if lv != u16::MAX {
            freq[lv as usize] += 1;
        }
    }
    let mut order: Vec<usize> = (0..nv).collect();
    order.sort_unstable_by(|&a, &b| freq[b].cmp(&freq[a]).then(a.cmp(&b)));
    let mut remap = vec![0u16; nv];
    for (new_i, &old_i) in order.iter().enumerate() {
        remap[old_i] = new_i as u16;
    }
    for lv in day_var.iter_mut() {
        if *lv != u16::MAX {
            *lv = remap[*lv as usize];
        }
    }
    let mut old: Vec<Option<T>> = variants.drain(..).map(Some).collect();
    variants.extend(order.into_iter().map(|i| old[i].take().unwrap()));
}

fn build_pattern(tt: &Timetable, p: usize) -> BuiltPat {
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
            let d0 = (tm.get(1) - tm.get(0)).max(0);
            if d0 > max_dwell0 {
                max_dwell0 = d0;
            }
        }
    }
    if m == 0 || n_days == 0 {
        return BuiltPat { meta, max_dwell0, day_var: vec![u16::MAX; n_days], variants: Vec::new(), var_span: Vec::new() };
    }

    let mut svcs: Vec<ServiceIdx> = (0..m).map(|j| tt.trips[pat.trips_off as usize + j].service).collect();
    svcs.sort_unstable();
    svcs.dedup();
    let n_svcs = svcs.len();
    let trip_svc: Vec<u32> = (0..m)
        .map(|j| {
            let s = tt.trips[pat.trips_off as usize + j].service;
            svcs.binary_search(&s).unwrap() as u32
        })
        .collect();

    let mut day_var = vec![u16::MAX; n_days];
    let mut variants: Vec<Vec<TripIdx>> = Vec::new();

    if n_svcs <= 64 {
        let mut seen: FxHashMap<u64, u16> = FxHashMap::default();
        for d in 0..n_days {
            let date = tt.start_date + d as Date;
            let mut smask = 0u64;
            for (si, &svc) in svcs.iter().enumerate() {
                if tt.service_active(svc, date) {
                    smask |= 1u64 << si;
                }
            }
            if smask == 0 {
                continue;
            }
            let lv = match seen.get(&smask) {
                Some(&v) => v,
                None => {
                    let v = variants.len() as u16;
                    let mut active = Vec::new();
                    for (j, &si) in trip_svc.iter().enumerate() {
                        if (smask >> si) & 1 != 0 {
                            active.push(pat.trips_off + j as u32);
                        }
                    }
                    variants.push(active);
                    seen.insert(smask, v);
                    v
                }
            };
            day_var[d] = lv;
        }
    } else {
        let words = n_svcs.div_ceil(64);
        let mut seen: FxHashMap<Vec<u64>, u16> = FxHashMap::default();
        let mut smask = vec![0u64; words];
        for d in 0..n_days {
            let date = tt.start_date + d as Date;
            smask.fill(0);
            let mut any = false;
            for (si, &svc) in svcs.iter().enumerate() {
                if tt.service_active(svc, date) {
                    smask[si >> 6] |= 1u64 << (si & 63);
                    any = true;
                }
            }
            if !any {
                continue;
            }
            let lv = match seen.get(&smask) {
                Some(&v) => v,
                None => {
                    let v = variants.len() as u16;
                    let mut active = Vec::new();
                    for (j, &si) in trip_svc.iter().enumerate() {
                        if (smask[si as usize >> 6] >> (si & 63)) & 1 != 0 {
                            active.push(pat.trips_off + j as u32);
                        }
                    }
                    variants.push(active);
                    seen.insert(smask.clone(), v);
                    v
                }
            };
            day_var[d] = lv;
        }
    }

    sort_variants_by_freq(&mut day_var, &mut variants);
    let var_span: Vec<(Secs, Secs)> = variants
        .iter()
        .map(|trips| {
            let (first, last) = (tt.trip_times(trips[0]), tt.trip_times(*trips.last().unwrap()));
            (first.iter().min().unwrap_or(0), last.iter().max().unwrap_or(0))
        })
        .collect();
    BuiltPat { meta, max_dwell0, day_var, variants, var_span }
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

        // 2. Per-pattern day variants (parallel across patterns).
        let built_pats: Vec<BuiltPat> = (0..np).into_par_iter().map(|p| build_pattern(tt, p)).collect();

        // `pat_meta` holds variant 0 inline; `pat_vars` holds variants `lv >= 1`.
        let mut pat_meta = Vec::with_capacity(np);
        let mut pat_max_dwell0 = Vec::with_capacity(np);
        let mut pat_vars = Vec::new();
        for bp in &built_pats {
            let mut meta = bp.meta;
            meta.var_off = pat_vars.len() as u32;
            if let Some(v0) = bp.variants.first() {
                meta.v0_n = v0.len() as u32;
            }
            pat_meta.push(meta);
            pat_max_dwell0.push(bp.max_dwell0);
            for trips in bp.variants.iter().skip(1) {
                pat_vars.push(PatVar { col_off: 0, trip_off: 0, n_trips: trips.len() as u32 });
            }
        }

        // Temporal + weekday-clustered packing of `var_deps` / `var_trips` so all active
        // variants of any given service date sit in a few contiguous L3-friendly blocks
        // rather than scattered across the entire year's variants.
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
                if lv != u16::MAX {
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
            let m = built_pats[p].variants[lv].len() as u32;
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

        let pat_words = np.div_ceil(64);
        let mut day_pat_var = vec![u16::MAX; n_days * np];
        let mut day_pat_bits = vec![0u64; n_days * pat_words];
        let mut day_t_min = vec![Secs::MAX; n_days];
        let mut day_t_max = vec![Secs::MIN; n_days];
        if np > 0 && n_days > 0 {
            day_pat_var
                .par_chunks_mut(np)
                .zip(day_pat_bits.par_chunks_mut(pat_words))
                .zip(day_t_min.par_iter_mut().zip(day_t_max.par_iter_mut()))
                .enumerate()
                .for_each(|(d, ((row, bits), (dmin, dmax)))| {
                    let (mut mn, mut mx) = (Secs::MAX, Secs::MIN);
                    for (p, bp) in built_pats.iter().enumerate() {
                        let lv = bp.day_var[d];
                        row[p] = lv;
                        if lv != u16::MAX {
                            bits[p >> 6] |= 1u64 << (p & 63);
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
            var_trips.extend_from_slice(&built_pats[p].variants[lv]);
        }

        let mut var_deps = vec![0 as Secs; total_deps as usize];
        let mut slices: Vec<(usize, usize, &mut [Secs])> = Vec::with_capacity(var_order.len());
        let mut rem = var_deps.as_mut_slice();
        for &(p, lv) in &var_order {
            let len = built_pats[p].variants[lv].len() * tt.patterns[p].n_stops as usize;
            let (head, tail) = rem.split_at_mut(len);
            slices.push((p, lv, head));
            rem = tail;
        }
        slices.into_par_iter().for_each(|(p, lv, block)| {
            let trips = &built_pats[p].variants[lv];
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
        let pat_day_vars: Vec<Vec<u16>> = built_pats.into_iter().map(|bp| bp.day_var).collect();

        // 3. Static per-stop boardable patterns (sorted by pattern for bitset & queue_pos page locality).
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

        // 4. Cluster service days into <= NUM_DAY_CLUSTERS schedule regimes, then build per-stop day
        //    variants: exact (no `day_pat_bits` check at query time) whenever a stop has <= MAX_STOP_VARS
        //    distinct day variants, and regime-clustered (~1.5x instead of 5x year-union) for hubs with > 16.
        //    Pack `stop_var_board` and `stop_var_sd` into Bucket 0 (daily core) + Bucket 1..=16 (regime)
        //    in stop-ID order so any query date's working set is ~18 MB contiguous in stop-ID order.
        let day_cluster = cluster_service_days(&day_pat_bits, n_days, pat_words, NUM_DAY_CLUSTERS);
        struct BuiltStopVar {
            board: Vec<Boardable>,
            sd: Vec<u32>,
            ov: bool,
            exact: bool,
            sort_key: u64,
        }
        struct BuiltStop {
            day_var: Vec<u8>,
            vars: Vec<BuiltStopVar>,
            span: [Secs; 2],
        }
        let built_stops: Vec<BuiltStop> = (0..ns)
            .into_par_iter()
            .map(|s| {
                let all = &static_board[static_board_off[s] as usize..static_board_off[s + 1] as usize];
                if all.is_empty() || n_days == 0 {
                    return BuiltStop {
                        day_var: vec![STOP_VAR_EMPTY; n_days],
                        vars: Vec::new(),
                        span: [Secs::MAX, Secs::MIN],
                    };
                }
                let mut s_min = Secs::MAX;
                let mut s_max = Secs::MIN;
                for &b in all {
                    let p = b.pattern as usize;
                    let meta = pat_meta[p];
                    let pos = b.pos as usize;
                    if meta.v0_n > 0 {
                        let m = meta.v0_n as usize;
                        let start = meta.v0_col as usize + pos * m;
                        s_min = s_min.min(var_deps[start]);
                        s_max = s_max.max(var_deps[start + m - 1]);
                    }
                    let v_lo = meta.var_off as usize;
                    let v_hi = if p + 1 < np { pat_meta[p + 1].var_off as usize } else { pat_vars.len() };
                    for v in &pat_vars[v_lo..v_hi] {
                        let m = v.n_trips as usize;
                        if m > 0 {
                            let start = v.col_off as usize + pos * m;
                            s_min = s_min.min(var_deps[start]);
                            s_max = s_max.max(var_deps[start + m - 1]);
                        }
                    }
                }
                let mut raw_day_var = vec![u32::MAX; n_days];
                let mut seen: FxHashMap<Vec<(u32, u16)>, u32> = FxHashMap::default();
                let mut keys: Vec<Vec<(u32, u16)>> = Vec::new();
                let mut freqs: Vec<u32> = Vec::new();
                let mut cur: Vec<(u32, u16)> = Vec::with_capacity(all.len().min(64));
                for d in 0..n_days {
                    cur.clear();
                    for (bi, &b) in all.iter().enumerate() {
                        let lv = pat_day_vars[b.pattern as usize][d];
                        if lv != u16::MAX {
                            cur.push((bi as u32, lv));
                        }
                    }
                    if cur.is_empty() {
                        continue;
                    }
                    let id = match seen.get(&cur) {
                        Some(&v) => {
                            freqs[v as usize] += 1;
                            v
                        }
                        None => {
                            let v = keys.len() as u32;
                            let k = cur.clone();
                            keys.push(k.clone());
                            freqs.push(1);
                            seen.insert(k, v);
                            v
                        }
                    };
                    raw_day_var[d] = id;
                }

                let mut day_var = vec![STOP_VAR_EMPTY; n_days];
                let mut vars: Vec<BuiltStopVar> = Vec::new();
                if keys.len() <= MAX_STOP_VARS {
                    let mut order: Vec<usize> = (0..keys.len()).collect();
                    order.sort_unstable_by(|&a, &b| freqs[b].cmp(&freqs[a]).then(a.cmp(&b)));
                    let mut remap = vec![0u8; keys.len()];
                    for (new_i, &old_i) in order.iter().enumerate() {
                        remap[old_i] = new_i as u8;
                    }
                    let mut c_counts = vec![[0u16; NUM_DAY_CLUSTERS]; keys.len()];
                    let mut tot_cnt = vec![0u16; keys.len()];
                    for d in 0..n_days {
                        let old = raw_day_var[d];
                        if old != u32::MAX {
                            let nv = remap[old as usize];
                            day_var[d] = nv;
                            c_counts[nv as usize][day_cluster[d] as usize] += 1;
                            tot_cnt[nv as usize] += 1;
                        }
                    }
                    vars.reserve(order.len());
                    for (i, &old_i) in order.iter().enumerate() {
                        let key = &keys[old_i];
                        let board: Vec<Boardable> = key.iter().map(|&(bi, _)| all[bi as usize]).collect();
                        let mut sd = Vec::new();
                        let mut ov = false;
                        if board.len() > (1 << ENT_BITS) {
                            ov = true;
                        } else if board.len() > 1 {
                            'build_sd: for (local_bi, &(bi, lv)) in key.iter().enumerate() {
                                let b = all[bi as usize];
                                let p = b.pattern as usize;
                                let meta = pat_meta[p];
                                let (col_off, m) = if lv == 0 {
                                    (meta.v0_col, meta.v0_n as usize)
                                } else {
                                    let v = pat_vars[meta.var_off as usize + lv as usize - 1];
                                    (v.col_off, v.n_trips as usize)
                                };
                                let start = col_off as usize + b.pos as usize * m;
                                for &dep in &var_deps[start..start + m] {
                                    if !(0..MAX_PACKED_TIME).contains(&dep) {
                                        sd.clear();
                                        ov = true;
                                        break 'build_sd;
                                    }
                                    sd.push(((dep as u32) << ENT_BITS) | local_bi as u32);
                                }
                            }
                            if !ov {
                                sd.sort_unstable();
                                sd.dedup();
                            }
                        }
                        let bucket: u64 = if tot_cnt[i] >= 180 {
                            0
                        } else {
                            let best_c = (0..NUM_DAY_CLUSTERS).max_by_key(|&c| c_counts[i][c]).unwrap_or(0);
                            1 + best_c as u64
                        };
                        let sort_key = (bucket << 32) | (s as u64);
                        vars.push(BuiltStopVar { board, sd, ov, exact: true, sort_key });
                    }
                } else {
                    // Hub with > MAX_STOP_VARS exact day variants: group days by global schedule regime (<= 16).
                    let mut cl_pairs: Vec<Vec<(u32, u16)>> = vec![Vec::new(); NUM_DAY_CLUSTERS];
                    let mut cl_cnt = [0u16; NUM_DAY_CLUSTERS];
                    let mut cl_first_raw = [u32::MAX; NUM_DAY_CLUSTERS];
                    let mut cl_exact = [true; NUM_DAY_CLUSTERS];
                    for d in 0..n_days {
                        let raw = raw_day_var[d];
                        if raw == u32::MAX {
                            continue;
                        }
                        let c = day_cluster[d] as usize;
                        cl_cnt[c] += 1;
                        if cl_first_raw[c] == u32::MAX {
                            cl_first_raw[c] = raw;
                        } else if cl_first_raw[c] != raw {
                            cl_exact[c] = false;
                        }
                        cl_pairs[c].extend_from_slice(&keys[raw as usize]);
                    }
                    let mut order: Vec<usize> = (0..NUM_DAY_CLUSTERS).filter(|&c| cl_cnt[c] > 0).collect();
                    order.sort_unstable_by(|&a, &b| cl_cnt[b].cmp(&cl_cnt[a]).then(a.cmp(&b)));
                    let mut cl_remap = [STOP_VAR_EMPTY; NUM_DAY_CLUSTERS];
                    for (new_i, &c) in order.iter().enumerate() {
                        cl_remap[c] = new_i as u8;
                    }
                    for d in 0..n_days {
                        if raw_day_var[d] != u32::MAX {
                            day_var[d] = cl_remap[day_cluster[d] as usize];
                        }
                    }
                    vars.reserve(order.len());
                    for &c in &order {
                        let pairs = &mut cl_pairs[c];
                        pairs.sort_unstable();
                        pairs.dedup();
                        // Distinct boardable indices in this regime.
                        let mut board: Vec<Boardable> = Vec::new();
                        let mut bi_to_local: Vec<(u32, u32)> = Vec::new();
                        for &(bi, _) in pairs.iter() {
                            if bi_to_local.last().is_none_or(|&(last_bi, _)| last_bi != bi) {
                                let local = board.len() as u32;
                                board.push(all[bi as usize]);
                                bi_to_local.push((bi, local));
                            }
                        }
                        let mut sd = Vec::new();
                        let mut ov = false;
                        if board.len() > (1 << ENT_BITS) {
                            ov = true;
                        } else if board.len() > 1 {
                            let mut li = 0usize;
                            'cl_sd: for &(bi, lv) in pairs.iter() {
                                while bi_to_local[li].0 < bi {
                                    li += 1;
                                }
                                let local_bi = bi_to_local[li].1;
                                let b = all[bi as usize];
                                let p = b.pattern as usize;
                                let meta = pat_meta[p];
                                let (col_off, m) = if lv == 0 {
                                    (meta.v0_col, meta.v0_n as usize)
                                } else {
                                    let v = pat_vars[meta.var_off as usize + lv as usize - 1];
                                    (v.col_off, v.n_trips as usize)
                                };
                                let start = col_off as usize + b.pos as usize * m;
                                for &dep in &var_deps[start..start + m] {
                                    if !(0..MAX_PACKED_TIME).contains(&dep) {
                                        sd.clear();
                                        ov = true;
                                        break 'cl_sd;
                                    }
                                    sd.push(((dep as u32) << ENT_BITS) | local_bi);
                                }
                            }
                            if !ov {
                                sd.sort_unstable();
                                sd.dedup();
                            }
                        }
                        let bucket: u64 = if cl_cnt[c] >= 180 { 0 } else { 1 + c as u64 };
                        let sort_key = (bucket << 32) | (s as u64);
                        vars.push(BuiltStopVar { board, sd, ov, exact: cl_exact[c], sort_key });
                    }
                }
                BuiltStop { day_var, vars, span: [s_min, s_max] }
            })
            .collect();
        drop(pat_day_vars);

        let stop_span: Vec<[Secs; 2]> = built_stops.iter().map(|b| b.span).collect();
        let mut day_stop_var = vec![STOP_VAR_EMPTY; n_days * ns];
        if ns > 0 && n_days > 0 {
            day_stop_var.par_chunks_mut(ns).enumerate().for_each(|(d, row)| {
                for (s, bs) in built_stops.iter().enumerate() {
                    row[s] = bs.day_var[d];
                }
            });
        }
        let empty_sv = StopVar { sd_off: 0, sd_len: 0, board_off: 0, board_len_flags: 0 };
        let mut stop_v0 = vec![empty_sv; ns];
        let mut stop_var_off = Vec::with_capacity(ns + 1);
        let mut stop_vars = Vec::new();
        let mut sv_keys: Vec<(u64, usize, usize, usize)> = Vec::new();
        stop_var_off.push(0u32);
        for (s, bs) in built_stops.iter().enumerate() {
            for (lv, v) in bs.vars.iter().enumerate() {
                let mut blf = v.board.len() as u32;
                if v.exact {
                    blf |= STOP_VAR_EXACT_FLAG;
                }
                if v.ov {
                    blf |= STOP_VAR_OV_FLAG;
                }
                let sv = StopVar { sd_off: 0, sd_len: v.sd.len() as u32, board_off: 0, board_len_flags: blf };
                let sv_idx = if lv == 0 {
                    stop_v0[s] = sv;
                    usize::MAX
                } else {
                    let idx = stop_vars.len();
                    stop_vars.push(sv);
                    idx
                };
                sv_keys.push((v.sort_key, s, lv, sv_idx));
            }
            stop_var_off.push(stop_vars.len() as u32);
        }
        sv_keys.par_sort_unstable_by_key(|x| x.0);
        let total_sv_board: usize = built_stops.iter().flat_map(|b| b.vars.iter()).map(|v| v.board.len()).sum();
        let total_sv_sd: usize = built_stops.iter().flat_map(|b| b.vars.iter()).map(|v| v.sd.len()).sum();
        let mut stop_var_board = Vec::with_capacity(total_sv_board);
        let mut stop_var_sd = Vec::with_capacity(total_sv_sd);
        for (_, s, lv, sv_idx) in sv_keys {
            let v = &built_stops[s].vars[lv];
            let target = if sv_idx == usize::MAX { &mut stop_v0[s] } else { &mut stop_vars[sv_idx] };
            target.board_off = u32::try_from(stop_var_board.len()).expect("stop_var_board exceeds u32::MAX");
            target.sd_off = u32::try_from(stop_var_sd.len()).expect("stop_var_sd exceeds u32::MAX");
            stop_var_board.extend_from_slice(&v.board);
            stop_var_sd.extend_from_slice(&v.sd);
        }
        drop(built_stops);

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

    #[cfg(test)]
    pub(crate) fn stop_sd_overflow_on(&self, date: Date, s: StopIdx) -> bool {
        let Some(di) = self.day_index(date) else { return false };
        let lv = self.day_stop_var_row(di)[s as usize];
        if lv == STOP_VAR_EMPTY {
            return false;
        }
        let sv = if lv == 0 {
            self.stop_v0[s as usize]
        } else {
            self.stop_vars[self.stop_var_off[s as usize] as usize + lv as usize - 1]
        };
        sv.sd_overflow()
    }

    /// Resolve `(col_off, trip_off, n_trips)` of pattern `p` on `day_idx`.
    #[inline]
    pub(crate) fn pat_var_on(&self, day_idx: usize, p: PatternIdx) -> (u64, u32, u32) {
        let lv = self.day_pat_var[day_idx * self.n_patterns as usize + p as usize];
        if lv == u16::MAX {
            return (0, 0, 0);
        }
        let meta = self.pat_meta[p as usize];
        if lv == 0 {
            (meta.v0_col, meta.v0_trip, meta.v0_n)
        } else {
            let v = self.pat_vars[meta.var_off as usize + lv as usize - 1];
            (v.col_off, v.trip_off, v.n_trips)
        }
    }

    /// Active trips of pattern `p` on day index `day_idx`.
    #[allow(dead_code)]
    #[inline]
    pub(crate) fn pattern_day_trips(&self, day_idx: usize, p: PatternIdx) -> &[TripIdx] {
        let (_, trip_off, n_trips) = self.pat_var_on(day_idx, p);
        if n_trips == 0 {
            return &[];
        }
        &self.var_trips[trip_off as usize..trip_off as usize + n_trips as usize]
    }

    /// Total number of distinct non-empty pattern day variants (including inline v0).
    pub fn variant_count(&self) -> usize {
        self.pat_meta.iter().filter(|m| m.v0_n > 0).count() + self.pat_vars.len()
    }

    /// Approximate size of all flat arrays in bytes (on disk, or on heap when not mapped).
    pub fn array_bytes(&self) -> usize {
        self.day_t_min.len() * 4
            + self.day_t_max.len() * 4
            + self.has_cont.len() * 8
            + self.day_pat_bits.len() * 8
            + self.pat_meta.len() * std::mem::size_of::<PatMeta>()
            + self.day_pat_var.len() * 2
            + self.pat_vars.len() * std::mem::size_of::<PatVar>()
            + self.var_trips.len() * 4
            + self.var_deps.len() * 4
            + self.static_board_off.len() * 4
            + self.static_board.len() * std::mem::size_of::<Boardable>()
            + self.stop_span.len() * 8
            + self.day_stop_var.len()
            + self.stop_v0.len() * std::mem::size_of::<StopVar>()
            + self.stop_var_off.len() * 4
            + self.stop_vars.len() * std::mem::size_of::<StopVar>()
            + self.stop_var_board.len() * std::mem::size_of::<Boardable>()
            + self.stop_var_sd.len() * 4
            + self.pat_bbox.len() * std::mem::size_of::<BBox>()
            + self.pat_max_dwell0.len() * 4
            + self.pat_grid.byte_size()
            + self.lb_stop_st.len() * 4
            + self.lb_off.len() * 4
            + self.lb_from.len() * 4
            + self.lb_w.len() * 4
            + self.lm.len() * std::mem::size_of::<LmRow>()
            + self.lb_walks.iter().map(MappedWalks::array_bytes).sum::<usize>()
    }

    /// Bytes held on the heap by the lower-bound graph, ALT landmarks, and prebuilt footpath sets (0 when mapped).
    pub fn lb_heap_bytes(&self) -> usize {
        self.lb_stop_st.heap_bytes()
            + self.lb_off.heap_bytes()
            + self.lb_from.heap_bytes()
            + self.lb_w.heap_bytes()
            + self.lm.heap_bytes()
            + self.lb_walks.iter().map(MappedWalks::heap_bytes).sum::<usize>()
    }

    /// Bytes currently held on the heap (0 when loaded via `io::load` / mmap).
    pub fn heap_bytes(&self) -> usize {
        self.day_t_min.heap_bytes()
            + self.day_t_max.heap_bytes()
            + self.has_cont.heap_bytes()
            + self.day_pat_bits.heap_bytes()
            + self.pat_meta.heap_bytes()
            + self.day_pat_var.heap_bytes()
            + self.pat_vars.heap_bytes()
            + self.var_trips.heap_bytes()
            + self.var_deps.heap_bytes()
            + self.static_board_off.heap_bytes()
            + self.static_board.heap_bytes()
            + self.stop_span.heap_bytes()
            + self.day_stop_var.heap_bytes()
            + self.stop_v0.heap_bytes()
            + self.stop_var_off.heap_bytes()
            + self.stop_vars.heap_bytes()
            + self.stop_var_board.heap_bytes()
            + self.stop_var_sd.heap_bytes()
            + self.pat_bbox.heap_bytes()
            + self.pat_max_dwell0.heap_bytes()
            + self.pat_grid.heap_bytes()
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
        let l = b.line("L", Mode::Rail);
        let p1 = b.pattern(l, &[a, mid]);
        let p2 = b.pattern(l, &[mid, c]);
        let p3 = b.pattern(l, &[mid, a]);
        b.trip(p1, &[hm(8, 0), hm(8, 10)]);
        b.trip(p1, &[hm(9, 0), hm(9, 10)]);
        b.trip(p2, &[hm(8, 15), hm(8, 30)]);
        b.trip(p2, &[MAX_PACKED_TIME + 100, MAX_PACKED_TIME + 200]);
        b.trip(p3, &[hm(8, 20), hm(8, 30)]);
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
        assert!(!rt_map.index_ref().stop_sd_overflow_on(D0, a), "stop A should stay on the packed fast path");
        assert!(rt_map.index_ref().stop_sd_overflow_on(D0, mid), "stop M should overflow on its own");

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
}
