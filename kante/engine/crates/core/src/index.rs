//! Prebuilt read-in-place lookup index over a [`Timetable`] (`ttindex.bin`).
//! Uses 64-bit ASCII case-insensitive hashes (FNV-1a + SplitMix64) verified against the string on hit.

use crate::flat::{Arr, Flat, Strs};
use crate::geo::{conformal, grid::{cell_of, pack_cell_key, TiledGrid}, LatLon};
use crate::text;
use crate::timetable::{FeedIdx, StationIdx, StopIdx, Timetable, TripAlias, TripIdx};
use serde::{Deserialize, Serialize};
use std::cmp::Reverse;

/// Schema tag for `ttindex.bin`; bump on any layout change in this module.
pub const TTINDEX_SCHEMA: &str = "ttindex-v1";
const ALIAS_BIT: u32 = 1 << 31;
const MAX_BUSIEST: usize = 500;
const STOP_GRID_CELL_M: f64 = 250.0;

#[inline]
fn fnv_ci(mut h: u64, s: &str) -> u64 {
    for &b in s.as_bytes() {
        h ^= b.to_ascii_lowercase() as u64;
        h = h.wrapping_mul(0x0000_0100_0000_01b3);
    }
    h ^= h >> 30;
    h = h.wrapping_mul(0xbf58_476d_1ce4_e5b9);
    h ^= h >> 27;
    h = h.wrapping_mul(0x94d0_49bb_1331_11eb);
    h ^ (h >> 31)
}

#[inline]
pub fn hash64_ci(s: &str) -> u64 { fnv_ci(0xcbf2_9ce4_8422_2325, s) }

#[inline]
pub fn hash64_ci_feed(feed: FeedIdx, s: &str) -> u64 {
    fnv_ci(0xcbf2_9ce4_8422_2325 ^ ((feed as u64 + 1).wrapping_mul(0x9e37_79b9_7f4a_7c15)), s)
}

/// Service-point number after `ch:1:sloid:`, if `s` is a Swiss SLOID.
pub fn sloid_number(s: &str) -> Option<u32> {
    const P: &[u8] = b"ch:1:sloid:";
    let b = s.as_bytes();
    if b.len() <= P.len() || !b[..P.len()].eq_ignore_ascii_case(P) { return None; }
    let d = &s[P.len()..];
    let end = d.bytes().position(|c| !c.is_ascii_digit()).unwrap_or(d.len());
    (1..=9).contains(&end).then(|| d[..end].parse().ok()).flatten()
}

/// Trailing all-digit component (`8507000`, `ch:1:ScheduledStopPoint:8301318`).
pub fn trailing_number(s: &str) -> Option<u32> {
    let t = s.rsplit(':').next()?;
    ((1..=9).contains(&t.len()) && t.bytes().all(|c| c.is_ascii_digit())).then(|| t.parse().ok()).flatten()
}

#[derive(Clone, Default, Serialize, Deserialize)]
pub struct TimetableIndex {
    pub n_stations: u32,
    pub n_stops: u32,
    pub n_trips: u32,
    pub n_trip_aliases: u32,
    pub n_station_aliases: u32,
    pub trip_gtfs_keys: Arr<u64>,
    pub trip_gtfs_vals: Arr<TripIdx>,
    pub trip_alias_keys: Arr<u64>,
    pub trip_alias_vals: Arr<u32>,
    pub sjyid_keys: Arr<u64>,
    pub sjyid_vals: Arr<TripIdx>,
    pub station_id_keys: Arr<u64>,
    pub station_id_vals: Arr<u32>,
    pub station_key_keys: Arr<u64>,
    pub station_key_vals: Arr<StationIdx>,
    pub stop_id_keys: Arr<u64>,
    pub stop_id_vals: Arr<StopIdx>,
    pub stop_sloid_keys: Arr<u64>,
    pub stop_sloid_vals: Arr<StopIdx>,
    pub didok_keys: Arr<u32>,
    pub didok_vals: Arr<StationIdx>,
    pub sloid_num_keys: Arr<u32>,
    pub sloid_num_vals: Arr<StationIdx>,
    pub stop_grid: TiledGrid<StopIdx>,
    pub station_norm: Strs,
    pub busiest_stations: Arr<StationIdx>,
}

fn unzip<K: Flat>(v: Vec<(K, u32)>) -> (Arr<K>, Arr<u32>) {
    let (mut keys, mut vals) = (Vec::with_capacity(v.len()), Vec::with_capacity(v.len()));
    for (k, val) in v { keys.push(k); vals.push(val); }
    (keys.into(), vals.into())
}

impl TimetableIndex {
    pub fn build(tt: &Timetable) -> Self {
        let (mut gtfs, mut sjyid) = (Vec::with_capacity(tt.trips.len()), Vec::new());
        for (i, t) in tt.trips.iter().enumerate() {
            let ti = i as TripIdx;
            let (g, s) = (tt.str(t.gtfs_id), tt.str(t.sjyid));
            if !g.is_empty() { gtfs.push((hash64_ci(g), ti)); }
            if !s.is_empty() { sjyid.push((hash64_ci(s), ti)); }
        }
        gtfs.sort_unstable_by(|a, b| a.0.cmp(&b.0).then_with(|| tt.trip_gtfs_id(a.1).cmp(tt.trip_gtfs_id(b.1))).then(a.1.cmp(&b.1)));
        sjyid.sort_unstable_by(|a, b| a.0.cmp(&b.0).then_with(|| tt.str(tt.trips[a.1 as usize].sjyid).cmp(tt.str(tt.trips[b.1 as usize].sjyid))).then(a.1.cmp(&b.1)));

        let mut t_alias: Vec<_> = tt.trip_aliases.iter().enumerate()
            .filter_map(|(i, a)| { let id = tt.str(a.id); (!id.is_empty()).then(|| (hash64_ci_feed(a.feed, id), i as u32)) }).collect();
        t_alias.sort_unstable();

        let (mut st_id, mut st_key, mut didok) = (Vec::with_capacity(tt.stations.len() + tt.station_aliases.len()), Vec::with_capacity(tt.stations.len()), Vec::new());
        let mut station_norm = Strs::new();
        for i in 0..tt.stations.len() as StationIdx {
            let (gid, key, d) = (tt.station_gtfs_id(i), tt.station_key(i), tt.stations[i as usize].didok);
            if !gid.is_empty() { st_id.push((hash64_ci(gid), i)); }
            if !key.is_empty() { st_key.push((hash64_ci(key), i)); }
            if d != 0 { didok.push((d, i)); }
            station_norm.push(text::normalize(tt.station_name(i)));
        }
        for (i, a) in tt.station_aliases.iter().enumerate() {
            let id = tt.str(a.id);
            if !id.is_empty() { st_id.push((hash64_ci(id), (i as u32) | ALIAS_BIT)); }
        }
        st_id.sort_unstable();
        st_key.sort_unstable();

        let (mut sp_id, mut sp_sloid, mut sloid_num, mut grid) = (Vec::with_capacity(tt.stops.len()), Vec::with_capacity(tt.stops.len()), Vec::new(), Vec::with_capacity(tt.stops.len()));
        for (i, s) in tt.stops.iter().enumerate() {
            let si = i as StopIdx;
            let (gid, sl) = (tt.stop_gtfs_id(si), tt.stop_sloid(si));
            if !gid.is_empty() { sp_id.push((hash64_ci(gid), si)); }
            if !sl.is_empty() {
                sp_sloid.push((hash64_ci(sl), si));
                if let Some(n) = sloid_number(sl) { sloid_num.push((n, s.station)); }
                else if let Some(n) = trailing_number(sl) { didok.push((n, s.station)); }
            }
            if !s.pos.is_none() {
                let (x, y) = conformal::xy(s.pos);
                let (cx, cy) = cell_of(STOP_GRID_CELL_M, x, y);
                grid.push((pack_cell_key(cx, cy), si));
            }
        }
        sp_id.sort_unstable();
        sp_sloid.sort_unstable();
        // Stable sort preserves first-seen station (direct didoks before stop fallbacks).
        didok.sort_by_key(|&(k, _)| k); didok.dedup_by_key(|x| x.0);
        sloid_num.sort_by_key(|&(k, _)| k); sloid_num.dedup_by_key(|x| x.0);
        grid.sort_unstable_by_key(|&(k, _)| k);

        let mut top = std::collections::BinaryHeap::with_capacity(MAX_BUSIEST + 1);
        for (i, st) in tt.stations.iter().enumerate() {
            let idx = i as StationIdx;
            if top.len() < MAX_BUSIEST {
                top.push((u32::MAX - st.weight, Reverse(idx)));
            } else if let Some(&(inv_w, Reverse(s_idx))) = top.peek() {
                let min_w = u32::MAX - inv_w;
                if st.weight > min_w || (st.weight == min_w && idx < s_idx) {
                    top.pop();
                    top.push((u32::MAX - st.weight, Reverse(idx)));
                }
            }
        }
        let mut busiest: Vec<StationIdx> = top.into_iter().map(|(_, Reverse(s))| s).collect();
        busiest.sort_unstable_by_key(|&s| (Reverse(tt.stations[s as usize].weight), s));

        let (trip_gtfs_keys, trip_gtfs_vals) = unzip(gtfs);
        let (sjyid_keys, sjyid_vals) = unzip(sjyid);
        let (trip_alias_keys, trip_alias_vals) = unzip(t_alias);
        let (station_id_keys, station_id_vals) = unzip(st_id);
        let (station_key_keys, station_key_vals) = unzip(st_key);
        let (stop_id_keys, stop_id_vals) = unzip(sp_id);
        let (stop_sloid_keys, stop_sloid_vals) = unzip(sp_sloid);
        let (didok_keys, didok_vals) = unzip(didok);
        let (sloid_num_keys, sloid_num_vals) = unzip(sloid_num);
        TimetableIndex {
            n_stations: tt.stations.len() as u32, n_stops: tt.stops.len() as u32, n_trips: tt.trips.len() as u32,
            n_trip_aliases: tt.trip_aliases.len() as u32, n_station_aliases: tt.station_aliases.len() as u32,
            trip_gtfs_keys, trip_gtfs_vals, trip_alias_keys, trip_alias_vals, sjyid_keys, sjyid_vals,
            station_id_keys, station_id_vals, station_key_keys, station_key_vals, stop_id_keys, stop_id_vals,
            stop_sloid_keys, stop_sloid_vals, didok_keys, didok_vals, sloid_num_keys, sloid_num_vals,
            stop_grid: TiledGrid::from_sorted_packed(STOP_GRID_CELL_M, grid), station_norm, busiest_stations: busiest.into(),
        }
    }

    pub fn fits(&self, tt: &Timetable) -> bool {
        (self.n_stations as usize, self.n_stops as usize, self.n_trips as usize, self.n_trip_aliases as usize, self.n_station_aliases as usize)
            == (tt.stations.len(), tt.stops.len(), tt.trips.len(), tt.trip_aliases.len(), tt.station_aliases.len())
    }

    pub fn heap_bytes(&self) -> usize {
        self.trip_gtfs_keys.heap_bytes() + self.trip_gtfs_vals.heap_bytes() + self.trip_alias_keys.heap_bytes() + self.trip_alias_vals.heap_bytes()
            + self.sjyid_keys.heap_bytes() + self.sjyid_vals.heap_bytes() + self.station_id_keys.heap_bytes() + self.station_id_vals.heap_bytes()
            + self.station_key_keys.heap_bytes() + self.station_key_vals.heap_bytes() + self.stop_id_keys.heap_bytes() + self.stop_id_vals.heap_bytes()
            + self.stop_sloid_keys.heap_bytes() + self.stop_sloid_vals.heap_bytes() + self.didok_keys.heap_bytes() + self.didok_vals.heap_bytes()
            + self.sloid_num_keys.heap_bytes() + self.sloid_num_vals.heap_bytes()
            + self.stop_grid.heap_bytes() + self.station_norm.heap_bytes() + self.busiest_stations.heap_bytes()
    }

    #[inline]
    fn bucket<'a, T>(keys: &[u64], vals: &'a [T], h: u64) -> &'a [T] {
        let lo = keys.partition_point(|&k| k < h);
        let mut hi = lo;
        while hi < keys.len() && keys[hi] == h { hi += 1; }
        &vals[lo..hi]
    }
    #[inline]
    fn str_bucket<'a, T>(keys: &[u64], vals: &'a [T], s: &str) -> &'a [T] {
        if s.is_empty() { &[] } else { Self::bucket(keys, vals, hash64_ci(s)) }
    }

    pub fn find_trip(&self, tt: &Timetable, id: &str) -> Option<TripIdx> {
        Self::str_bucket(&self.trip_gtfs_keys, &self.trip_gtfs_vals, id).iter().copied().find(|&t| tt.trip_gtfs_id(t) == id)
    }
    pub fn find_trip_ci(&self, tt: &Timetable, id: &str) -> Option<TripIdx> {
        Self::str_bucket(&self.trip_gtfs_keys, &self.trip_gtfs_vals, id).iter().copied().find(|&t| tt.trip_gtfs_id(t).eq_ignore_ascii_case(id))
    }
    pub fn find_trip_aliases<'a>(&'a self, tt: &'a Timetable, feed: FeedIdx, raw_id: &'a str) -> impl Iterator<Item = &'a TripAlias> + 'a {
        let vals = if raw_id.is_empty() { &[][..] } else { Self::bucket(&self.trip_alias_keys, &self.trip_alias_vals, hash64_ci_feed(feed, raw_id)) };
        vals.iter().map(|&i| &tt.trip_aliases[i as usize]).filter(move |a| a.feed == feed && tt.str(a.id).eq_ignore_ascii_case(raw_id))
    }
    pub fn find_sjyid<'a>(&'a self, tt: &'a Timetable, id: &str) -> &'a [TripIdx] {
        let run = Self::str_bucket(&self.sjyid_keys, &self.sjyid_vals, id);
        let sj = |t: TripIdx| tt.str(tt.trips[t as usize].sjyid);
        let a = run.partition_point(|&t| sj(t) < id);
        &run[a..run.partition_point(|&t| sj(t) <= id)]
    }
    pub fn find_sjyid_ci<'a>(&'a self, tt: &'a Timetable, id: &'a str) -> impl Iterator<Item = TripIdx> + 'a {
        Self::str_bucket(&self.sjyid_keys, &self.sjyid_vals, id).iter().copied().filter(move |&t| tt.str(tt.trips[t as usize].sjyid).eq_ignore_ascii_case(id))
    }
    pub fn find_station(&self, tt: &Timetable, id: &str) -> Option<StationIdx> {
        let mut alias_hit = None;
        for &v in Self::str_bucket(&self.station_id_keys, &self.station_id_vals, id) {
            if v & ALIAS_BIT == 0 {
                if tt.station_gtfs_id(v) == id { return Some(v); }
            } else if alias_hit.is_none() {
                let a = &tt.station_aliases[(v & !ALIAS_BIT) as usize];
                if tt.str(a.id) == id { alias_hit = Some(a.station); }
            }
        }
        alias_hit
    }
    pub fn find_station_key(&self, tt: &Timetable, key: &str) -> Option<StationIdx> {
        Self::str_bucket(&self.station_key_keys, &self.station_key_vals, key).iter().copied().find(|&st| tt.station_key(st).eq_ignore_ascii_case(key))
    }
    pub fn find_stop(&self, tt: &Timetable, id: &str) -> Option<StopIdx> {
        Self::str_bucket(&self.stop_id_keys, &self.stop_id_vals, id).iter().copied().find(|&s| tt.stop_gtfs_id(s) == id)
    }
    pub fn stops_by_sloid<'a>(&'a self, tt: &'a Timetable, sloid: &'a str) -> impl Iterator<Item = StopIdx> + 'a {
        Self::str_bucket(&self.stop_sloid_keys, &self.stop_sloid_vals, sloid).iter().copied().filter(move |&s| tt.stop_sloid(s) == sloid)
    }
    pub fn stops_of_ref_ci<'a>(&'a self, tt: &'a Timetable, r: &'a str) -> impl Iterator<Item = StopIdx> + 'a {
        let by_sloid = Self::str_bucket(&self.stop_sloid_keys, &self.stop_sloid_vals, r).iter().copied().filter(move |&s| tt.stop_sloid(s).eq_ignore_ascii_case(r));
        let by_id = Self::str_bucket(&self.stop_id_keys, &self.stop_id_vals, r).iter().copied()
            .filter(move |&s| tt.stop_gtfs_id(s).eq_ignore_ascii_case(r) && !tt.stop_sloid(s).eq_ignore_ascii_case(r));
        by_sloid.chain(by_id)
    }
    #[inline] pub fn station_by_didok(&self, didok: u32) -> Option<StationIdx> { self.didok_keys.binary_search(&didok).ok().map(|i| self.didok_vals[i]) }
    #[inline] pub fn station_by_sloid_num(&self, num: u32) -> Option<StationIdx> { self.sloid_num_keys.binary_search(&num).ok().map(|i| self.sloid_num_vals[i]) }
    pub fn stops_around(&self, p: LatLon, radius_m: f32, f: impl FnMut(StopIdx)) {
        let ((x, y), r) = (conformal::xy(p), conformal::radius_bound(p, radius_m as f64));
        let ((a, b), (c, d)) = (self.stop_grid.cell_of(x - r, y - r), self.stop_grid.cell_of(x + r, y + r));
        if (c as i64 - a as i64) * (d as i64 - b as i64) <= 250_000 { self.stop_grid.for_box(x - r, y - r, x + r, y + r, f); }
    }
    pub fn busiest(&self, n: usize) -> &[StationIdx] { &self.busiest_stations[..n.min(self.busiest_stations.len())] }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{io, timetable::*};

    #[test]
    fn mapped_index_roundtrip_and_lookups() {
        let mut tt = Timetable { feed_version: "test".into(), start_date: 20_000, n_days: 10, ..Default::default() };
        let (st0_id, st0_name) = (tt.push_meta_str("Parentch:1:sloid:7000"), tt.push_meta_str("Bern"));
        let (st1_id, st1_name) = (tt.push_meta_str("de:11000:900003201"), tt.push_meta_str("Berlin Hbf"));
        let (bern, berlin) = (LatLon::from_deg(46.949, 7.439), LatLon::from_deg(52.525, 13.369));
        tt.stations = vec![
            Station { gtfs_id: st0_id, name: st0_name, pos: bern, didok: 8507000, weight: 500, modes: 1, pad: 0 },
            Station { gtfs_id: st1_id, name: st1_name, pos: berlin, didok: 0, weight: 900, modes: 1, pad: 0 },
        ].into();
        tt.station_keys = ["ch:1:sloid:7000", "de:11000:900003201"].into_iter().collect();
        let (sp0_id, sp0_sl, sp1_id, sp2_id) = (
            tt.push_meta_str("ch:1:sloid:7000:3:5_pf:5A"), tt.push_meta_str("ch:1:sloid:7000:3:5"),
            tt.push_meta_str("ch:1:sloid:7000:3:5_pf:5B"), tt.push_meta_str("de:11000:900003201:2:8"),
        );
        let mk_stop = |gtfs_id, sloid, station, pos| Stop { gtfs_id, sloid, station, pos, label: 0, sectors: 0, compass: -1, modes: 1, precision: Precision::Edge, access: QuayAccess::Unknown, pad: [0; 2] };
        tt.stops = vec![mk_stop(sp0_id, sp0_sl, 0, bern), mk_stop(sp1_id, sp0_sl, 0, bern), mk_stop(sp2_id, sp2_id, 1, berlin)].into();
        tt.rebuild_station_stops();
        tt.strings = ["", "t1", "CH:1:sjyid:100", "delfi:999", "old-st-id", "raw-alias"].into_iter().collect();
        tt.trips = vec![
            Trip { pattern: 0, service: 0, headsign: 0, short_name: 0, gtfs_id: 1, sjyid: 2, headway_s: 0, flags: 0, feed: 0 },
            Trip { pattern: 0, service: 0, headsign: 0, short_name: 0, gtfs_id: 3, sjyid: 0, headway_s: 0, flags: 0, feed: 1 },
        ].into();
        tt.station_aliases = vec![StationAlias { id: 4, station: 1, feed: 0, pad: [0; 3] }].into();
        tt.trip_aliases = vec![TripAlias { id: 5, trip: 0, service: NONE, from: 0, to: 5, feed: 1, days: 0, pad: [0; 2] }].into();

        let ix = TimetableIndex::build(&tt);
        assert!(ix.fits(&tt));
        let dir = std::env::temp_dir().join(format!("kante-ttindex-test-{}", std::process::id()));
        let p = dir.join("ttindex.bin");
        io::save(&p, TTINDEX_SCHEMA, &ix).unwrap();
        let m: TimetableIndex = io::load(&p, TTINDEX_SCHEMA).unwrap();
        assert_eq!(m.heap_bytes(), 0);
        assert_eq!((m.find_trip(&tt, "t1"), m.find_trip(&tt, "T1"), m.find_trip_ci(&tt, "T1"), m.find_trip(&tt, "delfi:999")), (Some(0), None, Some(0), Some(1)));
        assert_eq!(m.find_sjyid(&tt, "CH:1:sjyid:100"), &[0]);
        assert_eq!(m.find_sjyid_ci(&tt, "ch:1:sjyid:100").collect::<Vec<_>>(), [0]);
        assert_eq!((m.find_trip_aliases(&tt, 1, "RAW-ALIAS").count(), m.find_trip_aliases(&tt, 0, "raw-alias").count()), (1, 0));
        assert_eq!((m.find_station(&tt, "Parentch:1:sloid:7000"), m.find_station(&tt, "old-st-id"), m.find_station_key(&tt, "de:11000:900003201")), (Some(0), Some(1), Some(1)));
        assert_eq!(m.find_stop(&tt, "de:11000:900003201:2:8"), Some(2));
        assert_eq!(m.stops_by_sloid(&tt, "ch:1:sloid:7000:3:5").collect::<Vec<_>>(), [0, 1]);
        assert_eq!(m.stops_of_ref_ci(&tt, "CH:1:SLOID:7000:3:5").collect::<Vec<_>>(), [0, 1]);
        assert_eq!((m.station_by_didok(8507000), m.station_by_sloid_num(7000), m.busiest(2), &m.station_norm[0]), (Some(0), Some(0), &[1, 0][..], "bern"));
        let (mut near_berlin, mut near_bern) = (Vec::new(), Vec::new());
        m.stops_around(berlin, 500.0, |s| near_berlin.push(s));
        m.stops_around(bern, 500.0, |s| near_bern.push(s));
        near_bern.sort_unstable();
        assert_eq!((near_berlin, near_bern), (vec![2], vec![0, 1]));
        drop(m);
        let _ = std::fs::remove_dir_all(&dir);
    }
}
