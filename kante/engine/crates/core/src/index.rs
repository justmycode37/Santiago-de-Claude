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

use crate::flat::{Arr, Flat, Strs};
use crate::geo::conformal;
use crate::geo::grid::{cell_of, pack_cell_key, TiledGrid};
use crate::geo::LatLon;
use crate::text;
use crate::timetable::{FeedIdx, StationIdx, StopIdx, Timetable, TripAlias, TripIdx};
use serde::{Deserialize, Serialize};
use std::cmp::Reverse;

/// Schema tag for `ttindex.bin`; bump on any layout change in this module.
pub const TTINDEX_SCHEMA: &str = "ttindex-v1";
/// Bit 31 set in `station_id_keys` values marks an index into `Timetable::station_aliases`.
const ALIAS_BIT: u32 = 1 << 31;
/// Maximum number of busiest stations cached for startup warming (`warm.rs` caps at 500).
const MAX_BUSIEST: usize = 500;
/// Stop grid cell size in conformal metres (250 m at `REF_LAT = 46.8°`).
const STOP_GRID_CELL_M: f64 = 250.0;

#[inline]
fn fnv_ci(mut h: u64, s: &str) -> u64 {
    for &b in s.as_bytes() { h = (h ^ b.to_ascii_lowercase() as u64).wrapping_mul(0x0000_0100_0000_01b3); }
    h = (h ^ (h >> 30)).wrapping_mul(0xbf58_476d_1ce4_e5b9);
    h = (h ^ (h >> 27)).wrapping_mul(0x94d0_49bb_1331_11eb);
    h ^ (h >> 31)
}

/// 64-bit FNV-1a over ASCII-lowercased bytes with a SplitMix64 finalizer.
#[inline] pub fn hash64_ci(s: &str) -> u64 { fnv_ci(0xcbf2_9ce4_8422_2325, s) }
/// Same as [`hash64_ci`], salted with a feed index (for per-feed trip aliases).
#[inline] pub fn hash64_ci_feed(feed: FeedIdx, s: &str) -> u64 {
    fnv_ci(0xcbf2_9ce4_8422_2325 ^ ((feed as u64 + 1).wrapping_mul(0x9e37_79b9_7f4a_7c15)), s)
}

/// The service-point number after `ch:1:sloid:`, if `s` is a Swiss SLOID.
pub fn sloid_number(s: &str) -> Option<u32> {
    const P: &[u8] = b"ch:1:sloid:";
    let b = s.as_bytes();
    if b.len() <= P.len() || !b[..P.len()].eq_ignore_ascii_case(P) { return None; }
    let digits = &s[P.len()..];
    let end = digits.bytes().position(|c| !c.is_ascii_digit()).unwrap_or(digits.len());
    (1..=9).contains(&end).then(|| digits[..end].parse().ok()).flatten()
}

/// A trailing all-digit component: `8507000`, `ch:1:ScheduledStopPoint:8301318`.
pub fn trailing_number(s: &str) -> Option<u32> {
    let tail = s.rsplit(':').next()?;
    (1..=9).contains(&tail.len()).then(|| tail.bytes().all(|c| c.is_ascii_digit()).then(|| tail.parse().ok())).flatten().flatten()
}

/// Sorted parallel `(key, value)` arrays mapped in place from `ttindex.bin`.
#[derive(Clone, Default, Serialize, Deserialize)]
pub struct FlatMap<K: Flat, V: Flat> {
    pub keys: Arr<K>,
    pub vals: Arr<V>,
}

impl<K: Flat, V: Flat> FlatMap<K, V> {
    pub fn from_pairs(v: Vec<(K, V)>) -> Self {
        let (mut keys, mut vals) = (Vec::with_capacity(v.len()), Vec::with_capacity(v.len()));
        for (k, val) in v { keys.push(k); vals.push(val); }
        Self { keys: keys.into(), vals: vals.into() }
    }
    fn from_sorted(mut v: Vec<(K, V)>) -> Self where K: Ord, V: Ord { v.sort_unstable(); Self::from_pairs(v) }
    fn from_dedup(mut v: Vec<(K, V)>) -> Self where K: Ord { v.sort_by_key(|&(k, _)| k); v.dedup_by_key(|x| x.0); Self::from_pairs(v) }
    #[inline] pub fn len(&self) -> usize { self.keys.len() }
    #[inline] pub fn is_empty(&self) -> bool { self.keys.is_empty() }
    #[inline] pub fn heap_bytes(&self) -> usize { self.keys.heap_bytes() + self.vals.heap_bytes() }
    #[inline] pub fn get(&self, k: &K) -> Option<V> where K: Ord { self.keys.binary_search(k).ok().map(|i| self.vals[i]) }
    #[inline]
    pub fn bucket(&self, h: K) -> &[V] where K: Ord {
        let lo = self.keys.partition_point(|&k| k < h);
        let mut hi = lo;
        while hi < self.keys.len() && self.keys[hi] == h { hi += 1; }
        &self.vals[lo..hi]
    }
}

impl<V: Flat> FlatMap<u64, V> {
    #[inline] pub fn str_bucket(&self, s: &str) -> &[V] { if s.is_empty() { &[] } else { self.bucket(hash64_ci(s)) } }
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
    pub trip_gtfs_keys: FlatMap<u64, TripIdx>,
    /// Trip aliases by `hash64_ci_feed(feed, raw_id)`, sorted by `(hash, alias_idx)`.
    pub trip_aliases: FlatMap<u64, u32>,
    /// Trips with non-empty `sjyid`, sorted by `(hash64_ci(sjyid), exact_sjyid, trip)` so exact matches are contiguous.
    pub sjyid_keys: FlatMap<u64, TripIdx>,
    /// Stations by `hash64_ci(gtfs_id)` and `StationAlias`es by `hash64_ci(alias.id)`.
    /// Values without [`ALIAS_BIT`] are `StationIdx`; values with [`ALIAS_BIT`] index `tt.station_aliases`.
    pub station_id_keys: FlatMap<u64, u32>,
    /// Stations with non-empty `station_key`, sorted by `(hash64_ci(key), station)`.
    pub station_keys: FlatMap<u64, StationIdx>,
    /// Stops by `hash64_ci(gtfs_id)`, sorted by `(hash, stop)`.
    pub stop_id_keys: FlatMap<u64, StopIdx>,
    /// Stops with non-empty `sloid`, sorted by `(hash64_ci(sloid), stop)`.
    pub stop_sloids: FlatMap<u64, StopIdx>,
    /// Sorted `(didok, station)` pairs (from `Station::didok` and numeric `Stop::sloid` fallbacks).
    pub didoks: FlatMap<u32, StationIdx>,
    /// Sorted `(sloid_number, station)` pairs (from `ch:1:sloid:<N>` on stops).
    pub sloid_nums: FlatMap<u32, StationIdx>,
    /// Sparse two-level spatial grid over all stops with coordinates, in conformal metres (`250 m` cells).
    pub stop_grid: TiledGrid<StopIdx>,
    /// Normalised station names (`text::normalize`), for fallback search when `search.bin` is absent.
    pub station_norm: Strs,
    /// Up to [`MAX_BUSIEST`] busiest stations by `(Reverse(weight), station)`.
    pub busiest_stations: Arr<StationIdx>,
}

fn push_ci(v: &mut Vec<(u64, u32)>, s: &str, idx: u32) {
    if !s.is_empty() { v.push((hash64_ci(s), idx)); }
}

impl TimetableIndex {
    /// Builds all lookup tables from `tt`. Run once during `kante build` (or on the fly for tests).
    pub fn build(tt: &Timetable) -> Self {
        // 1. Trips by gtfs_id and sjyid.
        let (mut gtfs, mut sjyid) = (Vec::with_capacity(tt.trips.len()), Vec::new());
        for (i, t) in tt.trips.iter().enumerate() {
            push_ci(&mut gtfs, tt.str(t.gtfs_id), i as TripIdx);
            push_ci(&mut sjyid, tt.str(t.sjyid), i as TripIdx);
        }
        gtfs.sort_unstable_by(|a, b| a.0.cmp(&b.0).then_with(|| tt.trip_gtfs_id(a.1).cmp(tt.trip_gtfs_id(b.1))).then(a.1.cmp(&b.1)));
        sjyid.sort_unstable_by(|a, b| a.0.cmp(&b.0).then_with(|| tt.str(tt.trips[a.1 as usize].sjyid).cmp(tt.str(tt.trips[b.1 as usize].sjyid))).then(a.1.cmp(&b.1)));

        // 2. Trip aliases.
        let t_alias: Vec<_> = tt.trip_aliases.iter().enumerate()
            .filter_map(|(i, a)| Some(tt.str(a.id)).filter(|s| !s.is_empty()).map(|id| (hash64_ci_feed(a.feed, id), i as u32)))
            .collect();

        // 3. Stations: gtfs_id + aliases, station_key, didok, station_norm.
        let (mut st_id, mut st_key) = (Vec::with_capacity(tt.stations.len() + tt.station_aliases.len()), Vec::with_capacity(tt.stations.len()));
        let (mut didok, mut station_norm) = (Vec::new(), Strs::new());
        for i in 0..tt.stations.len() as StationIdx {
            push_ci(&mut st_id, tt.station_gtfs_id(i), i);
            push_ci(&mut st_key, tt.station_key(i), i);
            if tt.stations[i as usize].didok != 0 { didok.push((tt.stations[i as usize].didok, i)); }
            station_norm.push(text::normalize(tt.station_name(i)));
        }
        for (i, a) in tt.station_aliases.iter().enumerate() { push_ci(&mut st_id, tt.str(a.id), (i as u32) | ALIAS_BIT); }

        // 4. Stops: gtfs_id, sloid, sloid_number, didok fallback, conformal TiledGrid.
        let (mut sp_id, mut sp_sloid) = (Vec::with_capacity(tt.stops.len()), Vec::with_capacity(tt.stops.len()));
        let (mut sloid_num, mut grid_entries) = (Vec::new(), Vec::with_capacity(tt.stops.len()));
        for (i, s) in tt.stops.iter().enumerate() {
            let si = i as StopIdx;
            push_ci(&mut sp_id, tt.stop_gtfs_id(si), si);
            let sl = tt.stop_sloid(si);
            if !sl.is_empty() {
                sp_sloid.push((hash64_ci(sl), si));
                if let Some(n) = sloid_number(sl) { sloid_num.push((n, s.station)); }
                else if let Some(n) = trailing_number(sl) { didok.push((n, s.station)); }
            }
            if !s.pos.is_none() {
                let (x, y) = conformal::xy(s.pos);
                let (cx, cy) = cell_of(STOP_GRID_CELL_M, x, y);
                grid_entries.push((pack_cell_key(cx, cy), si));
            }
        }
        grid_entries.sort_unstable_by_key(|&(k, _)| k);

        // 5. Top busiest stations (bounded heap, O(N log K)).
        let mut top = std::collections::BinaryHeap::with_capacity(MAX_BUSIEST + 1);
        for (i, st) in tt.stations.iter().enumerate() {
            let entry = (Reverse(st.weight), i as StationIdx);
            if top.len() < MAX_BUSIEST { top.push(entry); }
            else if top.peek().is_some_and(|&worst| entry < worst) { top.pop(); top.push(entry); }
        }
        let mut busiest: Vec<StationIdx> = top.into_iter().map(|(_, s)| s).collect();
        busiest.sort_unstable_by_key(|&s| (Reverse(tt.stations[s as usize].weight), s));

        TimetableIndex {
            n_stations: tt.stations.len() as u32, n_stops: tt.stops.len() as u32, n_trips: tt.trips.len() as u32,
            n_trip_aliases: tt.trip_aliases.len() as u32, n_station_aliases: tt.station_aliases.len() as u32,
            trip_gtfs_keys: FlatMap::from_pairs(gtfs), trip_aliases: FlatMap::from_sorted(t_alias),
            sjyid_keys: FlatMap::from_pairs(sjyid),
            // Sort so direct station ids precede aliases on equal hash.
            station_id_keys: FlatMap::from_sorted(st_id), station_keys: FlatMap::from_sorted(st_key),
            stop_id_keys: FlatMap::from_sorted(sp_id), stop_sloids: FlatMap::from_sorted(sp_sloid),
            // Preserve first-seen station for each didok / sloid_num (stations before stop fallbacks).
            didoks: FlatMap::from_dedup(didok), sloid_nums: FlatMap::from_dedup(sloid_num),
            stop_grid: TiledGrid::from_sorted_packed(STOP_GRID_CELL_M, grid_entries),
            station_norm, busiest_stations: busiest.into(),
        }
    }

    /// Whether this index matches the timetable's counts.
    pub fn fits(&self, tt: &Timetable) -> bool {
        (self.n_stations as usize, self.n_stops as usize, self.n_trips as usize, self.n_trip_aliases as usize, self.n_station_aliases as usize)
            == (tt.stations.len(), tt.stops.len(), tt.trips.len(), tt.trip_aliases.len(), tt.station_aliases.len())
    }

    /// Bytes held on the heap (0 when mapped from `ttindex.bin`).
    pub fn heap_bytes(&self) -> usize {
        self.trip_gtfs_keys.heap_bytes() + self.trip_aliases.heap_bytes() + self.sjyid_keys.heap_bytes()
            + self.station_id_keys.heap_bytes() + self.station_keys.heap_bytes() + self.stop_id_keys.heap_bytes()
            + self.stop_sloids.heap_bytes() + self.didoks.heap_bytes() + self.sloid_nums.heap_bytes()
            + self.stop_grid.heap_bytes() + self.station_norm.heap_bytes() + self.busiest_stations.heap_bytes()
    }

    /// Exact trip lookup by `Trip::gtfs_id`.
    pub fn find_trip(&self, tt: &Timetable, id: &str) -> Option<TripIdx> {
        self.trip_gtfs_keys.str_bucket(id).iter().copied().find(|&t| tt.trip_gtfs_id(t) == id)
    }
    /// ASCII case-insensitive trip lookup by `Trip::gtfs_id` (used by live matching).
    pub fn find_trip_ci(&self, tt: &Timetable, id: &str) -> Option<TripIdx> {
        self.trip_gtfs_keys.str_bucket(id).iter().copied().find(|&t| tt.trip_gtfs_id(t).eq_ignore_ascii_case(id))
    }
    /// All [`TripAlias`] stretches for `(feed, raw_id)` (ASCII case-insensitive).
    pub fn find_trip_aliases<'a>(&'a self, tt: &'a Timetable, feed: FeedIdx, raw_id: &'a str) -> impl Iterator<Item = &'a TripAlias> + 'a {
        let vals = if raw_id.is_empty() { &[] } else { self.trip_aliases.bucket(hash64_ci_feed(feed, raw_id)) };
        vals.iter().map(|&i| &tt.trip_aliases[i as usize]).filter(move |a| a.feed == feed && tt.str(a.id).eq_ignore_ascii_case(raw_id))
    }
    /// Exact lookup of trips carrying this Swiss journey id (`Trip::sjyid`).
    pub fn find_sjyid<'a>(&'a self, tt: &'a Timetable, id: &str) -> &'a [TripIdx] {
        let (run, sj) = (self.sjyid_keys.str_bucket(id), |t: TripIdx| tt.str(tt.trips[t as usize].sjyid));
        &run[run.partition_point(|&t| sj(t) < id)..run.partition_point(|&t| sj(t) <= id)]
    }
    /// ASCII case-insensitive lookup of trips carrying this journey id (used by live matching).
    pub fn find_sjyid_ci<'a>(&'a self, tt: &'a Timetable, id: &'a str) -> impl Iterator<Item = TripIdx> + 'a {
        self.sjyid_keys.str_bucket(id).iter().copied().filter(move |&t| tt.str(tt.trips[t as usize].sjyid).eq_ignore_ascii_case(id))
    }
    /// Station lookup by `Station::gtfs_id` or `StationAlias::id` (canonical ids take precedence over aliases).
    pub fn find_station(&self, tt: &Timetable, id: &str) -> Option<StationIdx> {
        let mut alias_hit = None;
        for &v in self.station_id_keys.str_bucket(id) {
            if v & ALIAS_BIT == 0 {
                if tt.station_gtfs_id(v) == id { return Some(v); }
            } else if alias_hit.is_none() {
                let a = &tt.station_aliases[(v & !ALIAS_BIT) as usize];
                if tt.str(a.id) == id { alias_hit = Some(a.station); }
            }
        }
        alias_hit
    }
    /// Station lookup by registry key (`ch:1:sloid:7000`, `de:11000:900003201`, `at:49:1349`), case-insensitive.
    pub fn find_station_key(&self, tt: &Timetable, key: &str) -> Option<StationIdx> {
        self.station_keys.str_bucket(key).iter().copied().find(|&st| tt.station_key(st).eq_ignore_ascii_case(key))
    }
    /// Exact stop lookup by `Stop::gtfs_id`.
    pub fn find_stop(&self, tt: &Timetable, id: &str) -> Option<StopIdx> {
        self.stop_id_keys.str_bucket(id).iter().copied().find(|&s| tt.stop_gtfs_id(s) == id)
    }
    /// All stops whose `Stop::sloid` equals `sloid`, in ascending `StopIdx` order.
    pub fn stops_by_sloid<'a>(&'a self, tt: &'a Timetable, sloid: &'a str) -> impl Iterator<Item = StopIdx> + 'a {
        self.stop_sloids.str_bucket(sloid).iter().copied().filter(move |&s| tt.stop_sloid(s) == sloid)
    }
    /// Stops whose `Stop::sloid` or `Stop::gtfs_id` matches `r` (ASCII case-insensitive), without duplicates.
    pub fn stops_of_ref_ci<'a>(&'a self, tt: &'a Timetable, r: &'a str) -> impl Iterator<Item = StopIdx> + 'a {
        let (sl_vals, id_vals) = if r.is_empty() { (&[][..], &[][..]) } else { let h = hash64_ci(r); (self.stop_sloids.bucket(h), self.stop_id_keys.bucket(h)) };
        let by_sloid = sl_vals.iter().copied().filter(move |&s| tt.stop_sloid(s).eq_ignore_ascii_case(r));
        let by_id = id_vals.iter().copied().filter(move |&s| tt.stop_gtfs_id(s).eq_ignore_ascii_case(r) && !tt.stop_sloid(s).eq_ignore_ascii_case(r));
        by_sloid.chain(by_id)
    }
    #[inline] pub fn station_by_didok(&self, didok: u32) -> Option<StationIdx> { self.didoks.get(&didok) }
    #[inline] pub fn station_by_sloid_num(&self, num: u32) -> Option<StationIdx> { self.sloid_nums.get(&num) }

    /// Calls `f` for every stop in cells within `radius_m` true metres of `p` (a superset; filter by `dist_m`).
    pub fn stops_around(&self, p: LatLon, radius_m: f32, f: impl FnMut(StopIdx)) {
        let ((x, y), r) = (conformal::xy(p), conformal::radius_bound(p, radius_m as f64));
        let ((a, b), (c, d)) = (self.stop_grid.cell_of(x - r, y - r), self.stop_grid.cell_of(x + r, y + r));
        if (c as i64 - a as i64) * (d as i64 - b as i64) <= 250_000 { self.stop_grid.for_box(x - r, y - r, x + r, y + r, f); }
    }
    /// Up to `n` busiest stations (by `Station::weight` descending).
    pub fn busiest(&self, n: usize) -> &[StationIdx] { &self.busiest_stations[..n.min(self.busiest_stations.len())] }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{io, timetable::*};

    #[test]
    fn mapped_index_roundtrip_and_lookups() {
        let mut tt = Timetable { feed_version: "test".into(), start_date: 20_000, n_days: 10, ..Default::default() };
        let (st0_id, st0_name, st1_id, st1_name) = (tt.push_meta_str("Parentch:1:sloid:7000"), tt.push_meta_str("Bern"), tt.push_meta_str("de:11000:900003201"), tt.push_meta_str("Berlin Hbf"));
        let (pos_bern, pos_berlin) = (LatLon::from_deg(46.949, 7.439), LatLon::from_deg(52.525, 13.369));
        tt.stations = vec![
            Station { gtfs_id: st0_id, name: st0_name, pos: pos_bern, didok: 8507000, weight: 500, modes: 1, pad: 0 },
            Station { gtfs_id: st1_id, name: st1_name, pos: pos_berlin, didok: 0, weight: 900, modes: 1, pad: 0 },
        ].into();
        tt.station_keys = ["ch:1:sloid:7000", "de:11000:900003201"].into_iter().collect();
        let (sp0_id, sp0_sl, sp1_id, sp2_id) = (tt.push_meta_str("ch:1:sloid:7000:3:5_pf:5A"), tt.push_meta_str("ch:1:sloid:7000:3:5"), tt.push_meta_str("ch:1:sloid:7000:3:5_pf:5B"), tt.push_meta_str("de:11000:900003201:2:8"));
        let mk_stop = |gtfs_id, sloid, station, pos| Stop { gtfs_id, sloid, station, pos, label: 0, sectors: 0, compass: -1, modes: 1, precision: Precision::Edge, access: QuayAccess::Unknown, pad: [0; 2] };
        tt.stops = vec![mk_stop(sp0_id, sp0_sl, 0, pos_bern), mk_stop(sp1_id, sp0_sl, 0, pos_bern), mk_stop(sp2_id, sp2_id, 1, pos_berlin)].into();
        tt.rebuild_station_stops();
        tt.strings = ["", "t1", "CH:1:sjyid:100", "delfi:999", "old-st-id", "raw-alias"].into_iter().collect();
        let mk_trip = |gtfs_id, sjyid, feed| Trip { pattern: 0, service: 0, headsign: 0, short_name: 0, gtfs_id, sjyid, headway_s: 0, flags: 0, feed };
        tt.trips = vec![mk_trip(1, 2, 0), mk_trip(3, 0, 1)].into();
        tt.station_aliases = vec![StationAlias { id: 4, station: 1, feed: 0, pad: [0; 3] }].into();
        tt.trip_aliases = vec![TripAlias { id: 5, trip: 0, service: NONE, from: 0, to: 5, feed: 1, days: 0, pad: [0; 2] }].into();

        let ix = TimetableIndex::build(&tt);
        assert!(ix.fits(&tt));
        let dir = std::env::temp_dir().join(format!("kante-ttindex-test-{}", std::process::id()));
        let p = dir.join("ttindex.bin");
        io::save(&p, TTINDEX_SCHEMA, &ix).unwrap();
        let m: TimetableIndex = io::load(&p, TTINDEX_SCHEMA).unwrap();
        assert_eq!(m.heap_bytes(), 0, "mapped index holds zero heap bytes");

        assert_eq!((m.find_trip(&tt, "t1"), m.find_trip(&tt, "T1"), m.find_trip_ci(&tt, "T1"), m.find_trip(&tt, "delfi:999")), (Some(0), None, Some(0), Some(1)));
        assert_eq!((m.find_sjyid(&tt, "CH:1:sjyid:100"), m.find_sjyid_ci(&tt, "ch:1:sjyid:100").collect::<Vec<_>>()), (&[0][..], vec![0]));
        assert_eq!((m.find_trip_aliases(&tt, 1, "RAW-ALIAS").count(), m.find_trip_aliases(&tt, 0, "raw-alias").count()), (1, 0));
        assert_eq!((m.find_station(&tt, "Parentch:1:sloid:7000"), m.find_station(&tt, "old-st-id"), m.find_station_key(&tt, "de:11000:900003201"), m.find_stop(&tt, "de:11000:900003201:2:8")), (Some(0), Some(1), Some(1), Some(2)));
        assert_eq!((m.stops_by_sloid(&tt, "ch:1:sloid:7000:3:5").collect::<Vec<_>>(), m.stops_of_ref_ci(&tt, "CH:1:SLOID:7000:3:5").collect::<Vec<_>>()), (vec![0, 1], vec![0, 1]));
        assert_eq!((m.station_by_didok(8507000), m.station_by_sloid_num(7000), m.busiest(2), &m.station_norm[0]), (Some(0), Some(0), &[1, 0][..], "bern"));
        // Conformal spatial lookup works both in Switzerland and in Berlin (52.5°N).
        let near = |pos| { let mut v = Vec::new(); m.stops_around(pos, 500.0, |s| v.push(s)); v.sort_unstable(); v };
        assert_eq!((near(pos_berlin), near(pos_bern)), (vec![2], vec![0, 1]));
        drop(m);
        let _ = std::fs::remove_dir_all(&dir);
    }
}
