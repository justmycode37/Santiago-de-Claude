//! Prebuilt read-in-place lookup index over a [`Timetable`] (`ttindex.bin`).
//!
//! Replaces the per-start heap hash maps and sorted arrays previously built separately by the server
//! (`station_ids`, `stop_ids`, `sloid_stops`, `station_norm`, `stop_grid`), the router (`IdMaps`), and
//! the live matcher (`StrIndex`, `sloid_station`, `didok_station`). Built once by `kante build` from
//! `timetable.bin` and mapped into memory via [`crate::io::load`], so private memory at start is 0 MB
//! regardless of network size.
//!
//! All string indexes use 64-bit ASCII case-insensitive hashes (FNV-1a + SplitMix64 finalizer) and verify
//! the string on a hash hit, so the same sorted array serves both exact API lookups and case-insensitive
//! live matching without collisions.

use crate::flat::{Arr, Strs};
use crate::geo::conformal;
use crate::geo::grid::{pack_cell_key, TiledGrid};
use crate::geo::{BBox, LatLon};
use crate::text;
use crate::timetable::{FeedIdx, StationIdx, StopIdx, Timetable, TripAlias, TripIdx};
use serde::{Deserialize, Serialize};

/// Schema tag for `ttindex.bin`; bump on any layout change in this module.
pub const TTINDEX_SCHEMA: &str = "ttindex-v1";

/// Bit 31 set in `station_id_vals` marks an index into `Timetable::station_aliases`.
const ALIAS_BIT: u32 = 1 << 31;

/// Maximum number of busiest stations cached for startup warming (`warm.rs` caps at 500).
const MAX_BUSIEST: usize = 500;

/// Stop grid cell size in conformal metres (250 m at `REF_LAT = 46.8°`).
const STOP_GRID_CELL_M: f64 = 250.0;

/// 64-bit FNV-1a over ASCII-lowercased bytes with a SplitMix64 finalizer.
#[inline]
pub fn hash64_ci(s: &str) -> u64 {
    let mut h: u64 = 0xcbf2_9ce4_8422_2325;
    for &b in s.as_bytes() {
        h ^= b.to_ascii_lowercase() as u64;
        h = h.wrapping_mul(0x0000_0100_0000_01b3);
    }
    mix64(h)
}

/// Same as [`hash64_ci`], salted with a feed index (for per-feed trip aliases).
#[inline]
pub fn hash64_ci_feed(feed: FeedIdx, s: &str) -> u64 {
    let mut h: u64 = 0xcbf2_9ce4_8422_2325 ^ ((feed as u64 + 1).wrapping_mul(0x9e37_79b9_7f4a_7c15));
    for &b in s.as_bytes() {
        h ^= b.to_ascii_lowercase() as u64;
        h = h.wrapping_mul(0x0000_0100_0000_01b3);
    }
    mix64(h)
}

#[inline]
fn mix64(mut h: u64) -> u64 {
    h ^= h >> 30;
    h = h.wrapping_mul(0xbf58_476d_1ce4_e5b9);
    h ^= h >> 27;
    h = h.wrapping_mul(0x94d0_49bb_1331_11eb);
    h ^ (h >> 31)
}

/// The service-point number after `ch:1:sloid:`, if `s` is a Swiss SLOID.
pub fn sloid_number(s: &str) -> Option<u32> {
    let b = s.as_bytes();
    const P: &[u8] = b"ch:1:sloid:";
    if b.len() <= P.len() || !b[..P.len()].eq_ignore_ascii_case(P) {
        return None;
    }
    let digits = &s[P.len()..];
    let end = digits.bytes().position(|c| !c.is_ascii_digit()).unwrap_or(digits.len());
    if end == 0 || end > 9 {
        return None;
    }
    digits[..end].parse().ok()
}

/// A trailing all-digit component: `8507000`, `ch:1:ScheduledStopPoint:8301318`.
pub fn trailing_number(s: &str) -> Option<u32> {
    let tail = s.rsplit(':').next()?;
    if tail.is_empty() || tail.len() > 9 || !tail.bytes().all(|c| c.is_ascii_digit()) {
        return None;
    }
    tail.parse().ok()
}

/// Shared mapped lookup index over a [`Timetable`].
#[derive(Clone, Default, Serialize, Deserialize)]
pub struct TimetableIndex {
    pub n_stations: u32,
    pub n_stops: u32,
    pub n_trips: u32,
    pub n_trip_aliases: u32,
    pub n_station_aliases: u32,

    /// Trips by `hash64_ci(gtfs_id)`, sorted by `(hash, gtfs_id, trip)`.
    pub trip_gtfs_keys: Arr<u64>,
    pub trip_gtfs_vals: Arr<TripIdx>,

    /// Trip aliases by `hash64_ci_feed(feed, raw_id)`, sorted by `(hash, alias_idx)`.
    pub trip_alias_keys: Arr<u64>,
    pub trip_alias_vals: Arr<u32>,

    /// Trips with non-empty `sjyid`, sorted by `(hash64_ci(sjyid), exact_sjyid, trip)` so exact matches are contiguous.
    pub sjyid_keys: Arr<u64>,
    pub sjyid_vals: Arr<TripIdx>,

    /// Stations by `hash64_ci(gtfs_id)` and `StationAlias`es by `hash64_ci(alias.id)`.
    /// Entries without [`ALIAS_BIT`] are `StationIdx`; entries with [`ALIAS_BIT`] index `tt.station_aliases`.
    pub station_id_keys: Arr<u64>,
    pub station_id_vals: Arr<u32>,

    /// Stations with non-empty `station_key`, sorted by `(hash64_ci(key), station)`.
    pub station_key_keys: Arr<u64>,
    pub station_key_vals: Arr<StationIdx>,

    /// Stops by `hash64_ci(gtfs_id)`, sorted by `(hash, stop)`.
    pub stop_id_keys: Arr<u64>,
    pub stop_id_vals: Arr<StopIdx>,

    /// Stops with non-empty `sloid`, sorted by `(hash64_ci(sloid), stop)`.
    pub stop_sloid_keys: Arr<u64>,
    pub stop_sloid_vals: Arr<StopIdx>,

    /// Sorted `(didok, station)` pairs (from `Station::didok` and numeric `Stop::sloid` fallbacks).
    pub didok_keys: Arr<u32>,
    pub didok_vals: Arr<StationIdx>,

    /// Sorted `(sloid_number, station)` pairs (from `ch:1:sloid:<N>` on stops).
    pub sloid_num_keys: Arr<u32>,
    pub sloid_num_vals: Arr<StationIdx>,

    /// Sparse two-level spatial grid over all stops with coordinates, in conformal metres (`250 m` cells).
    pub stop_grid: TiledGrid<StopIdx>,

    /// Normalised station names (`text::normalize`), for fallback search when `search.bin` is absent.
    pub station_norm: Strs,

    /// Up to [`MAX_BUSIEST`] busiest stations by `(Reverse(weight), station)`.
    pub busiest_stations: Arr<StationIdx>,
}

fn unzip_u64(v: Vec<(u64, u32)>) -> (Arr<u64>, Arr<u32>) {
    let mut keys = Vec::with_capacity(v.len());
    let mut vals = Vec::with_capacity(v.len());
    for (k, val) in v {
        keys.push(k);
        vals.push(val);
    }
    (keys.into(), vals.into())
}

fn unzip_u32(v: Vec<(u32, u32)>) -> (Arr<u32>, Arr<u32>) {
    let mut keys = Vec::with_capacity(v.len());
    let mut vals = Vec::with_capacity(v.len());
    for (k, val) in v {
        keys.push(k);
        vals.push(val);
    }
    (keys.into(), vals.into())
}

impl TimetableIndex {
    /// Builds all lookup tables from `tt`. Run once during `kante build` (or on the fly for tests).
    pub fn build(tt: &Timetable) -> Self {
        // 1. Trips by gtfs_id and sjyid.
        let mut gtfs: Vec<(u64, TripIdx)> = Vec::with_capacity(tt.trips.len());
        let mut sjyid: Vec<(u64, TripIdx)> = Vec::new();
        for (i, t) in tt.trips.iter().enumerate() {
            let ti = i as TripIdx;
            let g = tt.str(t.gtfs_id);
            if !g.is_empty() {
                gtfs.push((hash64_ci(g), ti));
            }
            let s = tt.str(t.sjyid);
            if !s.is_empty() {
                sjyid.push((hash64_ci(s), ti));
            }
        }
        gtfs.sort_unstable_by(|a, b| a.0.cmp(&b.0).then_with(|| tt.trip_gtfs_id(a.1).cmp(tt.trip_gtfs_id(b.1))).then(a.1.cmp(&b.1)));
        sjyid.sort_unstable_by(|a, b| {
            a.0.cmp(&b.0)
                .then_with(|| tt.str(tt.trips[a.1 as usize].sjyid).cmp(tt.str(tt.trips[b.1 as usize].sjyid)))
                .then(a.1.cmp(&b.1))
        });
        let (trip_gtfs_keys, trip_gtfs_vals) = unzip_u64(gtfs);
        let (sjyid_keys, sjyid_vals) = unzip_u64(sjyid);

        // 2. Trip aliases.
        let mut t_alias: Vec<(u64, u32)> = Vec::with_capacity(tt.trip_aliases.len());
        for (i, a) in tt.trip_aliases.iter().enumerate() {
            let id = tt.str(a.id);
            if !id.is_empty() {
                t_alias.push((hash64_ci_feed(a.feed, id), i as u32));
            }
        }
        t_alias.sort_unstable();
        let (trip_alias_keys, trip_alias_vals) = unzip_u64(t_alias);

        // 3. Stations: gtfs_id + aliases, station_key, didok, station_norm, busiest.
        let mut st_id: Vec<(u64, u32)> = Vec::with_capacity(tt.stations.len() + tt.station_aliases.len());
        let mut st_key: Vec<(u64, StationIdx)> = Vec::with_capacity(tt.stations.len());
        let mut didok: Vec<(u32, StationIdx)> = Vec::new();
        let mut station_norm = Strs::new();
        for i in 0..tt.stations.len() as StationIdx {
            let gid = tt.station_gtfs_id(i);
            if !gid.is_empty() {
                st_id.push((hash64_ci(gid), i));
            }
            let key = tt.station_key(i);
            if !key.is_empty() {
                st_key.push((hash64_ci(key), i));
            }
            let d = tt.stations[i as usize].didok;
            if d != 0 {
                didok.push((d, i));
            }
            station_norm.push(text::normalize(tt.station_name(i)));
        }
        for (i, a) in tt.station_aliases.iter().enumerate() {
            let id = tt.str(a.id);
            if !id.is_empty() {
                st_id.push((hash64_ci(id), (i as u32) | ALIAS_BIT));
            }
        }
        // Sort so direct station ids precede aliases on equal hash.
        st_id.sort_unstable();
        st_key.sort_unstable();
        let (station_id_keys, station_id_vals) = unzip_u64(st_id);
        let (station_key_keys, station_key_vals) = unzip_u64(st_key);

        // 4. Stops: gtfs_id, sloid, sloid_number, didok fallback, conformal TiledGrid.
        let mut sp_id: Vec<(u64, StopIdx)> = Vec::with_capacity(tt.stops.len());
        let mut sp_sloid: Vec<(u64, StopIdx)> = Vec::with_capacity(tt.stops.len());
        let mut sloid_num: Vec<(u32, StationIdx)> = Vec::new();
        let mut grid_entries: Vec<(u64, StopIdx)> = Vec::with_capacity(tt.stops.len());
        for (i, s) in tt.stops.iter().enumerate() {
            let si = i as StopIdx;
            let gid = tt.stop_gtfs_id(si);
            if !gid.is_empty() {
                sp_id.push((hash64_ci(gid), si));
            }
            let sl = tt.stop_sloid(si);
            if !sl.is_empty() {
                sp_sloid.push((hash64_ci(sl), si));
                if let Some(n) = sloid_number(sl) {
                    sloid_num.push((n, s.station));
                } else if let Some(n) = trailing_number(sl) {
                    didok.push((n, s.station));
                }
            }
            if !s.pos.is_none() {
                let (x, y) = conformal::xy(s.pos);
                let (cx, cy) = crate::geo::grid::cell_of(STOP_GRID_CELL_M, x, y);
                grid_entries.push((pack_cell_key(cx, cy), si));
            }
        }
        sp_id.sort_unstable();
        sp_sloid.sort_unstable();
        // Preserve first-seen station for each didok / sloid_num (stations before stop fallbacks).
        didok.sort_by_key(|&(k, _)| k);
        didok.dedup_by_key(|x| x.0);
        sloid_num.sort_by_key(|&(k, _)| k);
        sloid_num.dedup_by_key(|x| x.0);
        grid_entries.sort_unstable_by_key(|&(k, _)| k);
        let (stop_id_keys, stop_id_vals) = unzip_u64(sp_id);
        let (stop_sloid_keys, stop_sloid_vals) = unzip_u64(sp_sloid);
        let (didok_keys, didok_vals) = unzip_u32(didok);
        let (sloid_num_keys, sloid_num_vals) = unzip_u32(sloid_num);
        let stop_grid = TiledGrid::from_sorted_packed(STOP_GRID_CELL_M, grid_entries);

        // 5. Top busiest stations (bounded heap, O(N log K)).
        let mut top: std::collections::BinaryHeap<(u32, std::cmp::Reverse<StationIdx>)> = std::collections::BinaryHeap::with_capacity(MAX_BUSIEST + 1);
        for (i, st) in tt.stations.iter().enumerate() {
            let item = (st.weight, std::cmp::Reverse(i as StationIdx));
            if top.len() < MAX_BUSIEST {
                top.push((u32::MAX - item.0, std::cmp::Reverse(i as StationIdx)));
            } else if let Some(&(inv_w, std::cmp::Reverse(s_idx))) = top.peek() {
                let min_w = u32::MAX - inv_w;
                if st.weight > min_w || (st.weight == min_w && (i as StationIdx) < s_idx) {
                    top.pop();
                    top.push((u32::MAX - st.weight, std::cmp::Reverse(i as StationIdx)));
                }
            }
        }
        let mut busiest: Vec<StationIdx> = top.into_iter().map(|(_, std::cmp::Reverse(s))| s).collect();
        busiest.sort_unstable_by_key(|&s| (std::cmp::Reverse(tt.stations[s as usize].weight), s));

        TimetableIndex {
            n_stations: tt.stations.len() as u32,
            n_stops: tt.stops.len() as u32,
            n_trips: tt.trips.len() as u32,
            n_trip_aliases: tt.trip_aliases.len() as u32,
            n_station_aliases: tt.station_aliases.len() as u32,
            trip_gtfs_keys,
            trip_gtfs_vals,
            trip_alias_keys,
            trip_alias_vals,
            sjyid_keys,
            sjyid_vals,
            station_id_keys,
            station_id_vals,
            station_key_keys,
            station_key_vals,
            stop_id_keys,
            stop_id_vals,
            stop_sloid_keys,
            stop_sloid_vals,
            didok_keys,
            didok_vals,
            sloid_num_keys,
            sloid_num_vals,
            stop_grid,
            station_norm,
            busiest_stations: busiest.into(),
        }
    }

    /// Whether this index matches the timetable's counts.
    pub fn fits(&self, tt: &Timetable) -> bool {
        self.n_stations as usize == tt.stations.len()
            && self.n_stops as usize == tt.stops.len()
            && self.n_trips as usize == tt.trips.len()
            && self.n_trip_aliases as usize == tt.trip_aliases.len()
            && self.n_station_aliases as usize == tt.station_aliases.len()
    }

    /// Bytes held on the heap (0 when mapped from `ttindex.bin`).
    pub fn heap_bytes(&self) -> usize {
        self.trip_gtfs_keys.heap_bytes()
            + self.trip_gtfs_vals.heap_bytes()
            + self.trip_alias_keys.heap_bytes()
            + self.trip_alias_vals.heap_bytes()
            + self.sjyid_keys.heap_bytes()
            + self.sjyid_vals.heap_bytes()
            + self.station_id_keys.heap_bytes()
            + self.station_id_vals.heap_bytes()
            + self.station_key_keys.heap_bytes()
            + self.station_key_vals.heap_bytes()
            + self.stop_id_keys.heap_bytes()
            + self.stop_id_vals.heap_bytes()
            + self.stop_sloid_keys.heap_bytes()
            + self.stop_sloid_vals.heap_bytes()
            + self.didok_keys.heap_bytes()
            + self.didok_vals.heap_bytes()
            + self.sloid_num_keys.heap_bytes()
            + self.sloid_num_vals.heap_bytes()
            + self.stop_grid.heap_bytes()
            + self.station_norm.heap_bytes()
            + self.busiest_stations.heap_bytes()
    }

    #[inline]
    fn hash_range(keys: &[u64], h: u64) -> std::ops::Range<usize> {
        let lo = keys.partition_point(|&k| k < h);
        let mut hi = lo;
        while hi < keys.len() && keys[hi] == h {
            hi += 1;
        }
        lo..hi
    }

    /// Exact trip lookup by `Trip::gtfs_id`.
    pub fn find_trip(&self, tt: &Timetable, id: &str) -> Option<TripIdx> {
        if id.is_empty() {
            return None;
        }
        let r = Self::hash_range(&self.trip_gtfs_keys, hash64_ci(id));
        self.trip_gtfs_vals[r].iter().copied().find(|&t| tt.trip_gtfs_id(t) == id)
    }

    /// ASCII case-insensitive trip lookup by `Trip::gtfs_id` (used by live matching).
    pub fn find_trip_ci(&self, tt: &Timetable, id: &str) -> Option<TripIdx> {
        if id.is_empty() {
            return None;
        }
        let r = Self::hash_range(&self.trip_gtfs_keys, hash64_ci(id));
        self.trip_gtfs_vals[r].iter().copied().find(|&t| tt.trip_gtfs_id(t).eq_ignore_ascii_case(id))
    }

    /// All [`TripAlias`] stretches for `(feed, raw_id)` (ASCII case-insensitive).
    pub fn find_trip_aliases<'a>(&'a self, tt: &'a Timetable, feed: FeedIdx, raw_id: &'a str) -> impl Iterator<Item = &'a TripAlias> + 'a {
        let r = if raw_id.is_empty() { 0..0 } else { Self::hash_range(&self.trip_alias_keys, hash64_ci_feed(feed, raw_id)) };
        self.trip_alias_vals[r]
            .iter()
            .map(|&i| &tt.trip_aliases[i as usize])
            .filter(move |a| a.feed == feed && tt.str(a.id).eq_ignore_ascii_case(raw_id))
    }

    /// Exact lookup of trips carrying this Swiss journey id (`Trip::sjyid`).
    pub fn find_sjyid<'a>(&'a self, tt: &Timetable, id: &str) -> &'a [TripIdx] {
        if id.is_empty() {
            return &[];
        }
        let r = Self::hash_range(&self.sjyid_keys, hash64_ci(id));
        let run = &self.sjyid_vals[r];
        let sj = |t: TripIdx| tt.str(tt.trips[t as usize].sjyid);
        let a = run.partition_point(|&t| sj(t) < id);
        let b = run.partition_point(|&t| sj(t) <= id);
        &run[a..b]
    }

    /// ASCII case-insensitive lookup of trips carrying this journey id (used by live matching).
    pub fn find_sjyid_ci<'a>(&'a self, tt: &'a Timetable, id: &'a str) -> impl Iterator<Item = TripIdx> + 'a {
        let r = if id.is_empty() { 0..0 } else { Self::hash_range(&self.sjyid_keys, hash64_ci(id)) };
        self.sjyid_vals[r]
            .iter()
            .copied()
            .filter(move |&t| tt.str(tt.trips[t as usize].sjyid).eq_ignore_ascii_case(id))
    }

    /// Station lookup by `Station::gtfs_id` or `StationAlias::id` (canonical ids take precedence over aliases).
    pub fn find_station(&self, tt: &Timetable, id: &str) -> Option<StationIdx> {
        if id.is_empty() {
            return None;
        }
        let r = Self::hash_range(&self.station_id_keys, hash64_ci(id));
        let vals = &self.station_id_vals[r];
        let mut alias_hit = None;
        for &v in vals {
            if v & ALIAS_BIT == 0 {
                if tt.station_gtfs_id(v) == id {
                    return Some(v);
                }
            } else if alias_hit.is_none() {
                let a = &tt.station_aliases[(v & !ALIAS_BIT) as usize];
                if tt.str(a.id) == id {
                    alias_hit = Some(a.station);
                }
            }
        }
        alias_hit
    }

    /// Station lookup by registry key (`ch:1:sloid:7000`, `de:11000:900003201`, `at:49:1349`), case-insensitive.
    pub fn find_station_key(&self, tt: &Timetable, key: &str) -> Option<StationIdx> {
        if key.is_empty() {
            return None;
        }
        let r = Self::hash_range(&self.station_key_keys, hash64_ci(key));
        self.station_key_vals[r].iter().copied().find(|&st| tt.station_key(st).eq_ignore_ascii_case(key))
    }

    /// Exact stop lookup by `Stop::gtfs_id`.
    pub fn find_stop(&self, tt: &Timetable, id: &str) -> Option<StopIdx> {
        if id.is_empty() {
            return None;
        }
        let r = Self::hash_range(&self.stop_id_keys, hash64_ci(id));
        self.stop_id_vals[r].iter().copied().find(|&s| tt.stop_gtfs_id(s) == id)
    }

    /// All stops whose `Stop::sloid` equals `sloid`, in ascending `StopIdx` order.
    pub fn stops_by_sloid<'a>(&'a self, tt: &'a Timetable, sloid: &'a str) -> impl Iterator<Item = StopIdx> + 'a {
        let r = if sloid.is_empty() { 0..0 } else { Self::hash_range(&self.stop_sloid_keys, hash64_ci(sloid)) };
        self.stop_sloid_vals[r].iter().copied().filter(move |&s| tt.stop_sloid(s) == sloid)
    }

    /// Stops whose `Stop::sloid` or `Stop::gtfs_id` matches `r` (ASCII case-insensitive), without duplicates.
    pub fn stops_of_ref_ci<'a>(&'a self, tt: &'a Timetable, r: &'a str) -> impl Iterator<Item = StopIdx> + 'a {
        let h = if r.is_empty() { 0 } else { hash64_ci(r) };
        let r_sl = if r.is_empty() { 0..0 } else { Self::hash_range(&self.stop_sloid_keys, h) };
        let r_id = if r.is_empty() { 0..0 } else { Self::hash_range(&self.stop_id_keys, h) };
        let by_sloid = self.stop_sloid_vals[r_sl].iter().copied().filter(move |&s| tt.stop_sloid(s).eq_ignore_ascii_case(r));
        let by_id = self.stop_id_vals[r_id]
            .iter()
            .copied()
            .filter(move |&s| tt.stop_gtfs_id(s).eq_ignore_ascii_case(r) && !tt.stop_sloid(s).eq_ignore_ascii_case(r));
        by_sloid.chain(by_id)
    }

    #[inline]
    pub fn station_by_didok(&self, didok: u32) -> Option<StationIdx> {
        self.didok_keys.binary_search(&didok).ok().map(|i| self.didok_vals[i])
    }

    #[inline]
    pub fn station_by_sloid_num(&self, num: u32) -> Option<StationIdx> {
        self.sloid_num_keys.binary_search(&num).ok().map(|i| self.sloid_num_vals[i])
    }

    /// Calls `f` for every stop in cells within `radius_m` true metres of `p` (a superset; filter by `dist_m`).
    pub fn stops_around(&self, p: LatLon, radius_m: f32, f: impl FnMut(StopIdx)) {
        let (x, y) = conformal::xy(p);
        let r = conformal::radius_bound(p, radius_m as f64);
        let (a, b) = self.stop_grid.cell_of(x - r, y - r);
        let (c, d) = self.stop_grid.cell_of(x + r, y + r);
        if (c as i64 - a as i64) * (d as i64 - b as i64) > 250_000 {
            return;
        }
        self.stop_grid.for_box(x - r, y - r, x + r, y + r, f);
    }

    /// Calls `f` for every stop in cells touching `bbox` (a superset).
    pub fn stops_in_bbox(&self, bbox: &BBox, f: impl FnMut(StopIdx)) {
        let (x0, y0) = conformal::xy(bbox.min);
        let (x1, y1) = conformal::xy(bbox.max);
        let (a, b) = self.stop_grid.cell_of(x0, y0);
        let (c, d) = self.stop_grid.cell_of(x1, y1);
        if (c as i64 - a as i64) * (d as i64 - b as i64) > 250_000 {
            return;
        }
        self.stop_grid.for_box(x0, y0, x1, y1, f);
    }

    /// Up to `n` busiest stations (by `Station::weight` descending).
    pub fn busiest(&self, n: usize) -> &[StationIdx] {
        &self.busiest_stations[..n.min(self.busiest_stations.len())]
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::io;
    use crate::timetable::*;

    #[test]
    fn mapped_index_roundtrip_and_lookups() {
        let mut tt = Timetable { feed_version: "test".into(), start_date: 20_000, n_days: 10, ..Default::default() };
        let st0_id = tt.push_meta_str("Parentch:1:sloid:7000");
        let st0_name = tt.push_meta_str("Bern");
        let st1_id = tt.push_meta_str("de:11000:900003201");
        let st1_name = tt.push_meta_str("Berlin Hbf");
        let pos_bern = LatLon::from_deg(46.949, 7.439);
        let pos_berlin = LatLon::from_deg(52.525, 13.369);
        tt.stations = vec![
            Station { gtfs_id: st0_id, name: st0_name, pos: pos_bern, didok: 8507000, weight: 500, modes: 1, pad: 0 },
            Station { gtfs_id: st1_id, name: st1_name, pos: pos_berlin, didok: 0, weight: 900, modes: 1, pad: 0 },
        ]
        .into();
        tt.station_keys = ["ch:1:sloid:7000", "de:11000:900003201"].into_iter().collect();

        let sp0_id = tt.push_meta_str("ch:1:sloid:7000:3:5_pf:5A");
        let sp0_sl = tt.push_meta_str("ch:1:sloid:7000:3:5");
        let sp1_id = tt.push_meta_str("ch:1:sloid:7000:3:5_pf:5B");
        let sp2_id = tt.push_meta_str("de:11000:900003201:2:8");
        tt.stops = vec![
            Stop { gtfs_id: sp0_id, sloid: sp0_sl, station: 0, pos: pos_bern, label: 0, sectors: 0, compass: -1, modes: 1, precision: Precision::Edge, access: QuayAccess::Unknown, pad: [0; 2] },
            Stop { gtfs_id: sp1_id, sloid: sp0_sl, station: 0, pos: pos_bern, label: 0, sectors: 0, compass: -1, modes: 1, precision: Precision::Edge, access: QuayAccess::Unknown, pad: [0; 2] },
            Stop { gtfs_id: sp2_id, sloid: sp2_id, station: 1, pos: pos_berlin, label: 0, sectors: 0, compass: -1, modes: 1, precision: Precision::Edge, access: QuayAccess::Unknown, pad: [0; 2] },
        ]
        .into();
        tt.rebuild_station_stops();

        tt.strings = ["", "t1", "CH:1:sjyid:100", "delfi:999", "old-st-id", "raw-alias"].into_iter().collect();
        tt.trips = vec![
            Trip { pattern: 0, service: 0, headsign: 0, short_name: 0, gtfs_id: 1, sjyid: 2, headway_s: 0, flags: 0, feed: 0 },
            Trip { pattern: 0, service: 0, headsign: 0, short_name: 0, gtfs_id: 3, sjyid: 0, headway_s: 0, flags: 0, feed: 1 },
        ]
        .into();
        tt.station_aliases = vec![StationAlias { id: 4, station: 1, feed: 0, pad: [0; 3] }].into();
        tt.trip_aliases = vec![TripAlias { id: 5, trip: 0, service: NONE, from: 0, to: 5, feed: 1, days: 0, pad: [0; 2] }].into();

        let ix = TimetableIndex::build(&tt);
        assert!(ix.fits(&tt));
        let dir = std::env::temp_dir().join(format!("kante-ttindex-test-{}", std::process::id()));
        let p = dir.join("ttindex.bin");
        io::save(&p, TTINDEX_SCHEMA, &ix).unwrap();
        let m: TimetableIndex = io::load(&p, TTINDEX_SCHEMA).unwrap();
        assert_eq!(m.heap_bytes(), 0, "mapped index holds zero heap bytes");

        assert_eq!(m.find_trip(&tt, "t1"), Some(0));
        assert_eq!(m.find_trip(&tt, "T1"), None);
        assert_eq!(m.find_trip_ci(&tt, "T1"), Some(0));
        assert_eq!(m.find_trip(&tt, "delfi:999"), Some(1));
        assert_eq!(m.find_sjyid(&tt, "CH:1:sjyid:100"), &[0]);
        assert_eq!(m.find_sjyid_ci(&tt, "ch:1:sjyid:100").collect::<Vec<_>>(), vec![0]);
        assert_eq!(m.find_trip_aliases(&tt, 1, "RAW-ALIAS").count(), 1);
        assert_eq!(m.find_trip_aliases(&tt, 0, "raw-alias").count(), 0);
        assert_eq!(m.find_station(&tt, "Parentch:1:sloid:7000"), Some(0));
        assert_eq!(m.find_station(&tt, "old-st-id"), Some(1));
        assert_eq!(m.find_station_key(&tt, "de:11000:900003201"), Some(1));
        assert_eq!(m.find_stop(&tt, "de:11000:900003201:2:8"), Some(2));
        assert_eq!(m.stops_by_sloid(&tt, "ch:1:sloid:7000:3:5").collect::<Vec<_>>(), vec![0, 1]);
        assert_eq!(m.stops_of_ref_ci(&tt, "CH:1:SLOID:7000:3:5").collect::<Vec<_>>(), vec![0, 1]);
        assert_eq!(m.station_by_didok(8507000), Some(0));
        assert_eq!(m.station_by_sloid_num(7000), Some(0));
        assert_eq!(m.busiest(2), &[1, 0]);
        assert_eq!(&m.station_norm[0], "bern");

        // Conformal spatial lookup works both in Switzerland and in Berlin (52.5°N).
        let mut near_berlin = Vec::new();
        m.stops_around(pos_berlin, 500.0, |s| near_berlin.push(s));
        assert_eq!(near_berlin, vec![2]);
        let mut near_bern = Vec::new();
        m.stops_around(pos_bern, 500.0, |s| near_bern.push(s));
        near_bern.sort_unstable();
        assert_eq!(near_bern, vec![0, 1]);

        drop(m);
        let _ = std::fs::remove_dir_all(&dir);
    }
}
