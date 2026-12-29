//! The timetable of the whole country, and what of the map is needed before any part of it is.
use anyhow::{ensure, Result};
#[cfg(not(target_arch = "wasm32"))]
use kante_answer::file::put;
use kante_answer::file::{get, get_steps, get_vec, put_steps, In, Out};
use kante_core::ground::Cell;
use kante_core::*;
use kante_search::{near::NearCatalog, shards};
use kante_shapes::Shapes;
use serde::{Deserialize, Serialize};

/// `lifts`: of the whole walking network, see `WalkRouter::part`. `trips`: `Timetable::trips_fingerprint`.
#[derive(Serialize, Deserialize)]
pub struct Map {
    pub cells: Vec<Cell>,
    pub lifts: (f32, Vec<f32>),
    pub walk_bbox: BBox,
    pub walks_abroad: bool,
    pub trips: u64,
    pub near: Option<NearCatalog>,
    pub text: Option<shards::Catalog>,
}

pub struct Base {
    pub map: Map,
    pub tt: Timetable,
    pub links: kante_answer::state::StopLinks,
    pub paths: Footpaths,
    pub shapes: Shapes,
}

/// Reads only the 16-byte header of a compressed client file (`KANTE-B1` + release id) without unpacking it.
pub fn peek_release(data: &[u8]) -> Result<u64> {
    use std::io::Read;
    let mut r = flate2::bufread::GzDecoder::new(data);
    let (mut magic, mut own) = ([0u8; 8], [0u8; 8]);
    r.read_exact(&mut magic)?;
    r.read_exact(&mut own)?;
    ensure!(&magic == b"KANTE-B1", "a file for another version of the app");
    Ok(u64::from_le_bytes(own))
}

/// The file `base`, and of which release it is.
pub fn read(data: &[u8]) -> Result<(u64, Base)> {
    kante_answer::file::read(data, 0, |r| {
        Ok(Base {
            map: get(r)?,
            tt: get_timetable(r)?,
            links: get_links(r)?,
            paths: get_footpaths(r)?,
            shapes: get_shapes(r)?,
        })
    })
}

#[cfg(not(target_arch = "wasm32"))]
pub fn put_timetable(w: &mut Out, tt: &Timetable) -> Result<()> {
    let mut rest = tt.clone();
    (rest.trips, rest.trip_times, rest.times) = Default::default();
    (rest.strings, rest.stop_patterns) = Default::default();
    put(w, &rest)?;
    // The words of the trips without their ids, in the order they are first used in.
    let (mut words, mut at) = (vec![""], rustc_hash::FxHashMap::<&str, u32>::from_iter([("", 0)]));
    let mut of = |i: StrIdx| {
        let s = tt.str(i);
        *at.entry(s).or_insert_with(|| {
            words.push(s);
            words.len() as u32 - 1
        }) as i32
    };
    let (heads, names): (Vec<i32>, Vec<i32>) = tt.trips.iter().map(|t| (of(t.headsign), of(t.short_name))).unzip();
    put(w, &words)?;
    put_steps(w, tt.trips.iter().map(|t| t.service as i32))?;
    for col in [heads, names] {
        put_steps(w, col.into_iter())?;
    }
    put_steps(w, tt.trips.iter().map(|t| i32::from(t.headway_s) << 8 | i32::from(t.flags)))?;
    put_steps(w, tt.trip_times.iter().map(|t| t.off as i32))?;
    put_steps(w, tt.trip_times.iter().map(|t| t.start))?;
    put_steps(w, tt.times.iter().copied())?;
    let ids = trip_ids::TripIds::encode((0..tt.trips.len() as u32).map(|t| tt.str(tt.trips[t as usize].gtfs_id)));
    put(w, &(&ids.templates, &ids.literal))?;
    for col in [&ids.keys, &ids.numbers] {
        put_steps(w, col.iter().map(|&v| i32::from(v)))?;
    }
    Ok(())
}

pub fn get_timetable(r: &mut In) -> Result<Timetable> {
    let mut tt: Timetable = get(r)?;
    tt.strings = get::<Vec<String>>(r)?.into();
    let none = Trip {
        pattern: 0,
        service: 0,
        headsign: 0,
        short_name: 0,
        gtfs_id: 0,
        sjyid: 0,
        headway_s: 0,
        flags: 0,
        pad: 0,
    };
    let mut trips = get_vec(r, |service| Trip { service: service as u32, ..none })?;
    let n = trips.len();
    get_steps(r, n, |i, v| trips[i].headsign = v as u32)?;
    get_steps(r, n, |i, v| trips[i].short_name = v as u32)?;
    get_steps(r, n, |i, v| (trips[i].headway_s, trips[i].flags) = ((v >> 8) as u16, v as u8))?;
    let mut times = get_vec(r, |off| TripTimes { off: off as u32, start: 0 })?;
    ensure!(times.len() == n, "times cut short");
    get_steps(r, n, |i, v| times[i].start = v)?;
    tt.times = get_vec(r, |t| t)?.into();
    let (templates, literal) = get(r)?;
    let (keys, numbers) = (get_vec(r, |v| v as u16)?, get_vec(r, |v| v as u16)?);
    ensure!(keys.len() == n && numbers.len() == n, "ids cut short");
    tt.ids = Some(std::sync::Arc::new(trip_ids::TripIds {
        templates,
        literal,
        keys: keys.into(),
        numbers: numbers.into(),
        ..Default::default()
    }));
    let mut cursor = tt.stop_pattern_off.to_vec();
    let mut stop_patterns = vec![(0, 0); tt.pattern_stops.len()];
    for (p, pat) in tt.patterns.iter().enumerate() {
        for t in &mut trips[pat.trips_off as usize..(pat.trips_off + pat.n_trips) as usize] {
            t.pattern = p as u32;
        }
        for i in 0..pat.n_stops {
            let at = &mut cursor[tt.pattern_stops[pat.stops_off as usize + i as usize] as usize];
            stop_patterns[*at as usize] = (p as u32, i);
            *at += 1;
        }
    }
    (tt.trips, tt.trip_times, tt.stop_patterns) = (trips.into(), times.into(), stop_patterns.into());
    Ok(tt)
}

/// Where the boarding points join the walking network. Which edge that is comes with the map.
#[cfg(not(target_arch = "wasm32"))]
pub fn put_links(w: &mut Out, l: &LinkData) -> Result<()> {
    put(w, &l.links.iter().map(|&l| FlatStopLink { osm_id: 0, snap_edge: u32::MAX, ..l }).collect::<Vec<_>>())?;
    put(w, &l.side_strings)
}
pub fn get_links(r: &mut In) -> Result<kante_answer::state::StopLinks> {
    let mut links: flat::Arr<FlatStopLink> = get(r)?;
    for l in links.iter_mut() {
        l.snap_edge = u32::MAX;
    }
    Ok(kante_answer::state::StopLinks { links, side_strings: get(r)? })
}

pub fn put_footpaths(w: &mut Out, f: &Footpaths) -> Result<()> {
    put_steps(w, f.off.iter().map(|&v| v as i32))?;
    put_steps(w, f.edges.iter().map(|e| e.to as i32))?;
    put_steps(w, f.edges.iter().map(|e| i32::from(e.var_m)))?;
    put_steps(w, f.edges.iter().map(|e| i32::from(e.fix_s)))
}
pub fn get_footpaths(r: &mut In) -> Result<Footpaths> {
    let off = get_vec(r, |v| v as u32)?;
    let mut edges = get_vec(r, |to| FootpathEdge { to: to as u32, var_m: 0, fix_s: 0 })?;
    let n = edges.len();
    get_steps(r, n, |i, v| edges[i].var_m = v as u16)?;
    get_steps(r, n, |i, v| edges[i].fix_s = v as u16)?;
    Ok(Footpaths { off: off.into(), edges: edges.into(), ..Default::default() })
}

/// The lines the vehicles run along, without their points (`kante_shapes::Block`).
#[cfg(not(target_arch = "wasm32"))]
pub fn put_shapes(w: &mut Out, s: &Shapes) -> Result<()> {
    for col in [&s.pattern_shape, &s.shape_off, &s.shape_hops] {
        put_steps(w, col.iter().map(|&v| v as i32))?;
    }
    put(w, &(&s.relation, &s.hop_kind, &s.hop_m))
}
pub fn get_shapes(r: &mut In) -> Result<Shapes> {
    let mut col = || Ok::<_, anyhow::Error>(flat::Arr::from(get_vec(r, |v| v as u32)?));
    let (pattern_shape, shape_off, shape_hops) = (col()?, col()?, col()?);
    let (relation, hop_kind, hop_m) = get(r)?;
    Ok(Shapes { pattern_shape, shape_off, shape_hops, relation, hop_kind, hop_m, ..Default::default() })
}

/// The base unpacked in a file, on a phone: its large arrays are read where they lie, which takes none of the app's own memory.
#[cfg(not(target_arch = "wasm32"))]
pub mod kept {
    use super::*;
    use anyhow::{bail, Context};
    use std::collections::HashMap;
    use std::io::{Read, Write};
    use std::path::{Path, PathBuf};
    use std::sync::atomic::{AtomicU32, Ordering::Relaxed};
    use std::sync::{Mutex, OnceLock};

    /// One more with every change to how any of it is laid out, and to what `read` above makes of the file `base`.
    const LAYOUT: u32 = 4;
    const BINC_LIMIT: u64 = 512 << 20;
    const STOP_PATTERNS_WINDOW: usize = 65_536;

    type Desc = (u64, u64);
    type StrsDesc = (Desc, Desc);

    macro_rules! define_kept_pair {
        (
            $desc_name:ident, $mapped_name:ident {
                $( $field:ident : $desc_ty:ty => $mapped_ty:ty ),* $(,)?
            }
        ) => {
            #[derive(Serialize)]
            struct $desc_name {
                $( $field: $desc_ty, )*
            }
            #[derive(Deserialize)]
            struct $mapped_name {
                $( $field: $mapped_ty, )*
            }
        };
    }

    define_kept_pair!(KeptNearDesc, KeptNearMapped {
        cells: Desc => flat::Arr<[i32; 2]>,
        origin: LatLon => LatLon,
        sources: Vec<String> => Vec<String>,
    });

    define_kept_pair!(KeptCatalogDesc, KeptCatalogMapped {
        feed: String => String,
        keys_str: StrsDesc => flat::Strs,
        keys_val: Desc => flat::Arr<u32>,
        categories: StrsDesc => flat::Strs,
        split: StrsDesc => flat::Strs,
        modes: Desc => flat::Arr<u16>,
    });

    define_kept_pair!(KeptIdsDesc, KeptIdsMapped {
        run_start: Desc => flat::Arr<u32>,
        run_key: Desc => flat::Arr<u16>,
        numbers: Desc => flat::Arr<u16>,
        tpl_prefix: StrsDesc => flat::Strs,
        tpl_suffix: StrsDesc => flat::Strs,
        lit_trips: Desc => flat::Arr<u32>,
        lit_strs: StrsDesc => flat::Strs,
    });

    define_kept_pair!(KeptBaseDesc, KeptBaseMapped {
        map_cells: Desc => flat::Arr<[i32; 3]>,
        map_lifts: (f32, Vec<f32>) => (f32, Vec<f32>),
        map_walk_bbox: BBox => BBox,
        map_walks_abroad: bool => bool,
        map_trips: u64 => u64,
        map_near: Option<KeptNearDesc> => Option<KeptNearMapped>,
        map_text: Option<KeptCatalogDesc> => Option<KeptCatalogMapped>,
        feed_version: String => String,
        start_date: time::Date => time::Date,
        n_days: u32 => u32,
        meta: Desc => flat::Arr<u8>,
        patterns: Desc => flat::Arr<Pattern>,
        pattern_stops: Desc => flat::Arr<StopIdx>,
        pattern_flags: Desc => flat::Arr<u8>,
        trips: Desc => flat::Arr<Trip>,
        trip_times: Desc => flat::Arr<TripTimes>,
        times: Desc => flat::Arr<time::Secs>,
        strings: StrsDesc => flat::Strs,
        service_words: u32 => u32,
        service_bits: Desc => flat::Arr<u64>,
        stop_pattern_off: Desc => flat::Arr<u32>,
        stop_patterns: Desc => flat::Arr<(PatternIdx, u16)>,
        continuations: Desc => flat::Arr<Continuation>,
        official_transfers: Desc => flat::Arr<OfficialTransfer>,
        ids: Option<KeptIdsDesc> => Option<KeptIdsMapped>,
        links: Desc => flat::Arr<FlatStopLink>,
        side_strings: StrsDesc => flat::Strs,
        fp_off: Desc => flat::Arr<u32>,
        fp_edges: Desc => flat::Arr<FootpathEdge>,
        sh_timetable: u64 => u64,
        sh_pattern_shape: Desc => flat::Arr<u32>,
        sh_shape_off: Desc => flat::Arr<u32>,
        sh_shape_hops: Desc => flat::Arr<u32>,
        sh_relation: Desc => flat::Arr<i64>,
        sh_hop_kind: Desc => flat::Arr<u8>,
        sh_hop_m: Desc => flat::Arr<f32>,
    });

    /// Compact, lossless byte encoding for `agencies`, `lines`, `stations`, and `stops` in `base.kept`.
    /// Replaces 8-byte fixint bincode lengths and repeated stop/sloid prefixes with varints and prefix deltas.
    mod meta {
        use super::*;

        fn write_uvar(w: &mut impl Write, mut v: u64) -> Result<()> {
            let mut buf = [0u8; 10];
            let mut n = 0;
            loop {
                let mut byte = (v & 0x7f) as u8;
                v >>= 7;
                if v != 0 {
                    byte |= 0x80;
                }
                buf[n] = byte;
                n += 1;
                if v == 0 {
                    break;
                }
            }
            w.write_all(&buf[..n])?;
            Ok(())
        }

        fn read_uvar(r: &mut &[u8]) -> Result<u64> {
            let (mut out, mut shift) = (0u64, 0u32);
            loop {
                let (&b, rest) = r.split_first().context("truncated meta")?;
                *r = rest;
                ensure!(shift < 64 && (shift < 63 || b <= 1), "meta varint overflow");
                out |= u64::from(b & 0x7f) << shift;
                if b & 0x80 == 0 {
                    return Ok(out);
                }
                shift += 7;
            }
        }

        fn read_len(r: &mut &[u8], min_item_bytes: usize) -> Result<usize> {
            let n = usize::try_from(read_uvar(r)?)?;
            ensure!(n.checked_mul(min_item_bytes).is_some_and(|b| b <= r.len()), "meta count out of range");
            Ok(n)
        }

        #[inline]
        fn zigzag_enc(v: i64) -> u64 {
            ((v << 1) ^ (v >> 63)) as u64
        }
        #[inline]
        fn zigzag_dec(v: u64) -> i64 {
            ((v >> 1) as i64) ^ -((v & 1) as i64)
        }

        fn write_str(w: &mut impl Write, s: &str) -> Result<()> {
            write_uvar(w, s.len() as u64)?;
            w.write_all(s.as_bytes())?;
            Ok(())
        }

        fn read_str(r: &mut &[u8]) -> Result<String> {
            let n = usize::try_from(read_uvar(r)?)?;
            ensure!(n <= r.len(), "truncated meta string");
            let (bytes, rest) = r.split_at(n);
            *r = rest;
            let s = std::str::from_utf8(bytes).context("invalid utf-8 in meta")?;
            Ok(if n == 0 { String::new() } else { s.to_owned() })
        }

        fn write_prefix_str(w: &mut impl Write, prev: &str, s: &str) -> Result<()> {
            let shared = prev.as_bytes().iter().zip(s.as_bytes()).take_while(|(a, b)| a == b).count();
            let suffix = &s.as_bytes()[shared..];
            write_uvar(w, shared as u64)?;
            write_uvar(w, suffix.len() as u64)?;
            w.write_all(suffix)?;
            Ok(())
        }

        fn read_prefix_str(r: &mut &[u8], prev: &str) -> Result<String> {
            let shared = usize::try_from(read_uvar(r)?)?;
            let suf_len = usize::try_from(read_uvar(r)?)?;
            ensure!(shared <= prev.len() && suf_len <= r.len(), "bad meta prefix string");
            let (suffix, rest) = r.split_at(suf_len);
            *r = rest;
            let total = shared.checked_add(suf_len).context("meta string length overflow")?;
            if total == 0 {
                return Ok(String::new());
            }
            let mut out = Vec::with_capacity(total);
            out.extend_from_slice(&prev.as_bytes()[..shared]);
            out.extend_from_slice(suffix);
            String::from_utf8(out).context("invalid utf-8 in meta")
        }

        fn write_agency(w: &mut impl Write, a: &Agency) -> Result<()> {
            write_str(w, &a.gtfs_id)?;
            write_str(w, &a.name)
        }

        fn write_line(w: &mut impl Write, prev_route: &mut String, l: &Line) -> Result<()> {
            write_prefix_str(w, prev_route, &l.gtfs_route_id)?;
            prev_route.clear();
            prev_route.push_str(&l.gtfs_route_id);
            write_str(w, &l.name)?;
            write_str(w, &l.category)?;
            w.write_all(&[l.mode as u8])?;
            write_uvar(w, u64::from(l.route_type))?;
            write_uvar(w, u64::from(l.agency))
        }

        #[derive(Default)]
        struct StationState {
            prev_id: String,
            prev_name: String,
            prev_lat: i64,
            prev_lon: i64,
            prev_didok: i64,
            prev_stop: i64,
        }

        fn write_station(w: &mut impl Write, st: &mut StationState, s: &Station) -> Result<()> {
            write_prefix_str(w, &st.prev_id, &s.gtfs_id)?;
            st.prev_id.clear();
            st.prev_id.push_str(&s.gtfs_id);
            write_prefix_str(w, &st.prev_name, &s.name)?;
            st.prev_name.clear();
            st.prev_name.push_str(&s.name);
            let (lat, lon, didok) = (i64::from(s.pos.lat), i64::from(s.pos.lon), i64::from(s.didok));
            write_uvar(w, zigzag_enc(lat - st.prev_lat))?;
            write_uvar(w, zigzag_enc(lon - st.prev_lon))?;
            write_uvar(w, zigzag_enc(didok - st.prev_didok))?;
            (st.prev_lat, st.prev_lon, st.prev_didok) = (lat, lon, didok);
            write_uvar(w, s.stops.len() as u64)?;
            for &stop in &s.stops {
                let sv = i64::from(stop);
                write_uvar(w, zigzag_enc(sv - st.prev_stop))?;
                st.prev_stop = sv;
            }
            write_uvar(w, u64::from(s.weight))?;
            write_uvar(w, u64::from(s.modes))
        }

        #[derive(Default)]
        struct StopState {
            prev_id: String,
            prev_sloid: String,
            prev_station: i64,
            prev_lat: i64,
            prev_lon: i64,
        }

        fn write_stop(w: &mut impl Write, st: &mut StopState, s: &Stop) -> Result<()> {
            write_prefix_str(w, &st.prev_id, &s.gtfs_id)?;
            st.prev_id.clear();
            st.prev_id.push_str(&s.gtfs_id);
            write_prefix_str(w, &st.prev_sloid, &s.sloid)?;
            st.prev_sloid.clear();
            st.prev_sloid.push_str(&s.sloid);
            let (station, lat, lon) = (i64::from(s.station), i64::from(s.pos.lat), i64::from(s.pos.lon));
            write_uvar(w, zigzag_enc(station - st.prev_station))?;
            write_uvar(w, zigzag_enc(lat - st.prev_lat))?;
            write_uvar(w, zigzag_enc(lon - st.prev_lon))?;
            (st.prev_station, st.prev_lat, st.prev_lon) = (station, lat, lon);
            write_str(w, &s.label)?;
            write_str(w, &s.sectors)?;
            let packed = (s.precision as u8) | ((s.access as u8) << 2);
            w.write_all(&[packed])?;
            write_uvar(w, zigzag_enc(i64::from(s.compass)))?;
            write_uvar(w, u64::from(s.modes))
        }

        /// Streams `agencies`, `lines`, `stations`, and `stops` from `base.bin` directly into `w` with O(1) heap.
        /// Returns `(n_stations, n_stops)`.
        pub(super) fn stream_from_bin(r: &mut In, w: &mut impl Write) -> Result<(usize, usize)> {
            let n_agencies = get_len(r, 1)?;
            write_uvar(w, n_agencies as u64)?;
            for _ in 0..n_agencies {
                let a: Agency = get(r)?;
                write_agency(w, &a)?;
            }
            let n_lines = get_len(r, 1)?;
            write_uvar(w, n_lines as u64)?;
            let mut prev_route = String::new();
            for _ in 0..n_lines {
                let l: Line = get(r)?;
                write_line(w, &mut prev_route, &l)?;
            }
            let n_stations = get_len(r, 1)?;
            write_uvar(w, n_stations as u64)?;
            let mut st_state = StationState::default();
            for _ in 0..n_stations {
                let s: Station = get(r)?;
                write_station(w, &mut st_state, &s)?;
            }
            let n_stops = get_len(r, 1)?;
            write_uvar(w, n_stops as u64)?;
            let mut stop_state = StopState::default();
            for _ in 0..n_stops {
                let s: Stop = get(r)?;
                write_stop(w, &mut stop_state, &s)?;
            }
            Ok((n_stations, n_stops))
        }

        pub(super) fn encode_from_tt(tt: &Timetable, w: &mut impl Write) -> Result<()> {
            write_uvar(w, tt.agencies.len() as u64)?;
            for a in &tt.agencies {
                write_agency(w, a)?;
            }
            write_uvar(w, tt.lines.len() as u64)?;
            let mut prev_route = String::new();
            for l in &tt.lines {
                write_line(w, &mut prev_route, l)?;
            }
            write_uvar(w, tt.stations.len() as u64)?;
            let mut st_state = StationState::default();
            for s in &tt.stations {
                write_station(w, &mut st_state, s)?;
            }
            write_uvar(w, tt.stops.len() as u64)?;
            let mut stop_state = StopState::default();
            for s in &tt.stops {
                write_stop(w, &mut stop_state, s)?;
            }
            Ok(())
        }

        pub(super) fn decode(mut r: &[u8]) -> Result<(Vec<Agency>, Vec<Line>, Vec<Station>, Vec<Stop>)> {
            let n_agencies = read_len(&mut r, 2)?;
            let mut agencies = Vec::with_capacity(n_agencies);
            for _ in 0..n_agencies {
                agencies.push(Agency { gtfs_id: read_str(&mut r)?, name: read_str(&mut r)? });
            }

            let n_lines = read_len(&mut r, 7)?;
            let mut lines = Vec::with_capacity(n_lines);
            let mut prev_route = String::new();
            for _ in 0..n_lines {
                let gtfs_route_id = read_prefix_str(&mut r, &prev_route)?;
                prev_route.clear();
                prev_route.push_str(&gtfs_route_id);
                let name = read_str(&mut r)?;
                let category = read_str(&mut r)?;
                let (&m, rest) = r.split_first().context("truncated meta line")?;
                r = rest;
                let mode = *Mode::ALL.get(m as usize).context("bad line mode")?;
                let route_type = u16::try_from(read_uvar(&mut r)?)?;
                let agency = u32::try_from(read_uvar(&mut r)?)?;
                lines.push(Line { gtfs_route_id, name, category, mode, route_type, agency });
            }

            let n_stations = read_len(&mut r, 10)?;
            let mut stations = Vec::with_capacity(n_stations);
            let (mut prev_id, mut prev_name) = (String::new(), String::new());
            let (mut prev_lat, mut prev_lon, mut prev_didok, mut prev_stop) = (0i64, 0i64, 0i64, 0i64);
            for _ in 0..n_stations {
                let gtfs_id = read_prefix_str(&mut r, &prev_id)?;
                prev_id.clear();
                prev_id.push_str(&gtfs_id);
                let name = read_prefix_str(&mut r, &prev_name)?;
                prev_name.clear();
                prev_name.push_str(&name);
                prev_lat = prev_lat.checked_add(zigzag_dec(read_uvar(&mut r)?)).context("station lat overflow")?;
                prev_lon = prev_lon.checked_add(zigzag_dec(read_uvar(&mut r)?)).context("station lon overflow")?;
                prev_didok = prev_didok.checked_add(zigzag_dec(read_uvar(&mut r)?)).context("didok overflow")?;
                let pos = LatLon { lat: i32::try_from(prev_lat)?, lon: i32::try_from(prev_lon)? };
                let didok = u32::try_from(prev_didok)?;
                let n_st_stops = read_len(&mut r, 1)?;
                let mut stops = Vec::with_capacity(n_st_stops);
                for _ in 0..n_st_stops {
                    prev_stop = prev_stop.checked_add(zigzag_dec(read_uvar(&mut r)?)).context("stop idx overflow")?;
                    stops.push(u32::try_from(prev_stop)?);
                }
                let weight = u32::try_from(read_uvar(&mut r)?)?;
                let modes = u16::try_from(read_uvar(&mut r)?)?;
                stations.push(Station { gtfs_id, name, pos, didok, stops, weight, modes });
            }

            let n_stops = read_len(&mut r, 12)?;
            let mut stops = Vec::with_capacity(n_stops);
            let (mut prev_id, mut prev_sloid) = (String::new(), String::new());
            let (mut prev_station, mut prev_lat, mut prev_lon) = (0i64, 0i64, 0i64);
            for _ in 0..n_stops {
                let gtfs_id = read_prefix_str(&mut r, &prev_id)?;
                prev_id.clear();
                prev_id.push_str(&gtfs_id);
                let sloid = read_prefix_str(&mut r, &prev_sloid)?;
                prev_sloid.clear();
                prev_sloid.push_str(&sloid);
                prev_station = prev_station.checked_add(zigzag_dec(read_uvar(&mut r)?)).context("station overflow")?;
                prev_lat = prev_lat.checked_add(zigzag_dec(read_uvar(&mut r)?)).context("stop lat overflow")?;
                prev_lon = prev_lon.checked_add(zigzag_dec(read_uvar(&mut r)?)).context("stop lon overflow")?;
                let station = u32::try_from(prev_station)?;
                let pos = LatLon { lat: i32::try_from(prev_lat)?, lon: i32::try_from(prev_lon)? };
                let label = read_str(&mut r)?;
                let sectors = read_str(&mut r)?;
                let (&packed, rest) = r.split_first().context("truncated meta stop")?;
                r = rest;
                let precision = match packed & 3 {
                    0 => Precision::Edge,
                    1 => Precision::EdgeAtStation,
                    2 => Precision::Station,
                    _ => bail!("bad stop precision"),
                };
                let access = match packed >> 2 {
                    0 => QuayAccess::Unknown,
                    1 => QuayAccess::Autonomous,
                    2 => QuayAccess::Assisted,
                    3 => QuayAccess::AssistedOnNotice,
                    4 => QuayAccess::NotAccessible,
                    _ => bail!("bad stop access"),
                };
                let compass = i16::try_from(zigzag_dec(read_uvar(&mut r)?))?;
                let modes = u16::try_from(read_uvar(&mut r)?)?;
                stops.push(Stop { gtfs_id, sloid, station, pos, label, sectors, precision, compass, access, modes });
            }
            ensure!(r.is_empty(), "trailing meta bytes");
            Ok((agencies, lines, stations, stops))
        }
    }

    fn get_len(r: &mut impl Read, elem_size: usize) -> Result<usize> {
        let n: u64 = get(r)?;
        ensure!(n <= BINC_LIMIT / elem_size.max(1) as u64, "too long a column");
        Ok(usize::try_from(n)?)
    }

    fn get_str_into(r: &mut impl Read, buf: &mut Vec<u8>) -> Result<()> {
        let n = get_len(r, 1)?;
        buf.resize(n, 0);
        r.read_exact(buf)?;
        ensure!(std::str::from_utf8(buf).is_ok(), "invalid utf-8");
        Ok(())
    }

    fn get_opt_tag(r: &mut impl Read) -> Result<bool> {
        let tag: u8 = get(r)?;
        ensure!(tag <= 1, "invalid option tag");
        Ok(tag == 1)
    }

    fn stream_raw_bytes(r: &mut impl Read, w: &mut io::StreamWriter, len: usize) -> Result<Desc> {
        if len == 0 {
            return Ok((0, 0));
        }
        w.write_bytes_stream(|out| {
            let mut buf = [0u8; 64 << 10];
            let mut rem = len;
            while rem > 0 {
                let take = rem.min(buf.len());
                r.read_exact(&mut buf[..take])?;
                out.write_all(&buf[..take])?;
                rem -= take;
            }
            Ok(())
        })
    }

    fn write_strs_ref(w: &mut io::StreamWriter, s: &flat::Strs) -> Result<StrsDesc> {
        let (off, bytes) = s.parts();
        Ok((w.write_slice(off.as_slice())?, w.write_slice(bytes.as_slice())?))
    }

    fn stream_footpaths(r: &mut In, w: &mut io::StreamWriter, expected_stops: Option<usize>) -> Result<(Desc, Desc)> {
        let n_off = get_len(r, 4)?;
        if let Some(ns) = expected_stops {
            ensure!(n_off == ns + 1, "footpath offsets do not match stops");
        }
        let mut last = 0i32;
        let off_desc = w.write_arr_from::<u32>(n_off as u64, |_| {
            last = last.wrapping_add(get::<i32>(r)?);
            Ok(last as u32)
        })?;
        let n_edges = get_len(r, std::mem::size_of::<FootpathEdge>())?;
        last = 0;
        let edges_desc = w.write_arr_from::<FootpathEdge>(n_edges as u64, |_| {
            last = last.wrapping_add(get::<i32>(r)?);
            Ok(FootpathEdge { to: last as u32, var_m: 0, fix_s: 0 })
        })?;
        ensure!(get_len(r, 2)? == n_edges, "columns of different lengths");
        last = 0;
        w.patch_arr::<FootpathEdge>(edges_desc, |_, chunk| {
            for e in chunk {
                last = last.wrapping_add(get::<i32>(r)?);
                e.var_m = last as u16;
            }
            Ok(())
        })?;
        ensure!(get_len(r, 2)? == n_edges, "columns of different lengths");
        last = 0;
        w.patch_arr::<FootpathEdge>(edges_desc, |_, chunk| {
            for e in chunk {
                last = last.wrapping_add(get::<i32>(r)?);
                e.fix_s = last as u16;
            }
            Ok(())
        })?;
        Ok((off_desc, edges_desc))
    }

    /// Identity of a file already verified in this process.
    ///
    /// Why this is enough without re-hashing on every open in the same process:
    /// - Kept files are never modified or truncated in place: writes go to a unique `<pid>-<n>.part` file,
    ///   embed a 256-bit checksum, call `sync_all()`, and atomically replace `path` via `rename()` (followed by
    ///   syncing the parent directory on Unix).
    /// - `load` opens `path` first, calls `fstat` (`file.metadata()`) on that open descriptor, and maps the same
    ///   descriptor, so there is no TOCTOU window between the stamp check and `mmap`.
    /// - Replacing the file via `rename` or remove+create changes `ino`; truncating or appending changes `len`,
    ///   `mtime`, and `ctime`; an in-place write changes `mtime` and `ctime`. Any mismatch triggers a full
    ///   read-back checksum.
    /// - Writing evicts `path` from the table and never pre-populates it, so the first `load` right after writing
    ///   always runs one full checksum pass over what actually landed on disk.
    /// - Across app restarts or device reboots the in-memory table starts empty, so each kept file gets one full
    ///   checksum verification per process start.
    /// - Every mapped slice and header range is bounds- and alignment-checked against the mapping on load.
    #[derive(Clone, Copy, PartialEq, Eq)]
    struct Stamp {
        #[cfg(unix)]
        dev: u64,
        #[cfg(unix)]
        ino: u64,
        len: u64,
        #[cfg(unix)]
        mtime: (i64, i64),
        #[cfg(unix)]
        ctime: (i64, i64),
    }

    impl Stamp {
        fn of(file: &std::fs::File) -> Result<Self> {
            let meta = file.metadata()?;
            #[cfg(unix)]
            {
                use std::os::unix::fs::MetadataExt;
                Ok(Stamp {
                    dev: meta.dev(),
                    ino: meta.ino(),
                    len: meta.len(),
                    mtime: (meta.mtime(), meta.mtime_nsec()),
                    ctime: (meta.ctime(), meta.ctime_nsec()),
                })
            }
            #[cfg(not(unix))]
            Ok(Stamp { len: meta.len() })
        }
        fn supports_fast_reopen() -> bool {
            cfg!(unix)
        }
    }

    static VERIFIED: OnceLock<Mutex<HashMap<(PathBuf, String), Stamp>>> = OnceLock::new();
    #[cfg(test)]
    static FULL_CHECKS: std::sync::atomic::AtomicUsize = std::sync::atomic::AtomicUsize::new(0);

    fn verified() -> &'static Mutex<HashMap<(PathBuf, String), Stamp>> {
        VERIFIED.get_or_init(|| Mutex::new(HashMap::new()))
    }

    fn forget_verified(path: &Path) {
        verified().lock().unwrap().retain(|(p, _), _| p != path);
    }

    fn schema(path: &Path, release: u64) -> String {
        let what = path.file_stem().unwrap_or_default().to_string_lossy();
        format!("app-{what}-{}-{LAYOUT}-{}-{release:016x}", crate::FORMAT, flat::tuple_layout_tag())
    }

    /// Checked as a whole once after writing and once per process start; subsequent opens in the same process
    /// verify the pinned descriptor's `(dev, ino, len, mtime, ctime)` plus header/trailer and array bounds.
    fn load<T: serde::de::DeserializeOwned>(path: &Path, release: u64) -> Result<T> {
        let schema = schema(path, release);
        let mut file = std::fs::File::open(path)?;
        let stamp = Stamp::of(&file)?;
        let key = (path.to_path_buf(), schema.clone());
        let known = Stamp::supports_fast_reopen() && verified().lock().unwrap().get(&key) == Some(&stamp);
        if !known {
            #[cfg(test)]
            FULL_CHECKS.fetch_add(1, Relaxed);
            io::verify_checked(&mut file)?;
            ensure!(Stamp::of(&file)? == stamp, "changed while checking");
        }
        let value = io::load_checked_file(&file, path, &schema)?;
        if !known && Stamp::supports_fast_reopen() {
            verified().lock().unwrap().insert(key, stamp);
        }
        Ok(value)
    }

    fn write_part(path: &Path, release: u64, body: impl FnOnce(io::StreamWriter) -> Result<()>) -> Result<()> {
        static TIMES: AtomicU32 = AtomicU32::new(0);
        let folder = path.parent().context("no folder")?;
        let (mine, n) = (format!("{}-", std::process::id()), TIMES.fetch_add(1, Relaxed));
        let left = |f: &PathBuf| f.extension().is_some_and(|x| x == "part" || x == "tmp");
        // (of an app that ended while it wrote)
        for f in std::fs::read_dir(folder).into_iter().flatten().flatten().map(|f| f.path()).filter(left) {
            if !f.file_name().is_some_and(|n| n.to_string_lossy().starts_with(&mine)) {
                let _ = std::fs::remove_file(f);
            }
        }
        let part = folder.join(format!("{mine}{n}.part"));
        let schema = schema(path, release);
        let run = || -> Result<()> {
            let writer = io::StreamWriter::create(&part, &schema)?;
            body(writer)?;
            forget_verified(path);
            std::fs::rename(&part, path)?;
            #[cfg(unix)]
            if let Ok(dir) = std::fs::File::open(folder) {
                let _ = dir.sync_all();
            }
            let _ = std::fs::remove_file(path.with_extension("sum"));
            Ok(())
        };
        // (half of one on a full disk would only take what is left of it)
        run().inspect_err(|_| {
            for f in [part.with_extension("tmp"), part.clone()] {
                let _ = std::fs::remove_file(f);
            }
        })
    }

    /// Under a name of its own until it is whole and on the disk: what another engine has mapped is never written to.
    fn save<T: Serialize>(path: &Path, release: u64, value: &T) -> Result<()> {
        static TIMES: AtomicU32 = AtomicU32::new(0);
        let folder = path.parent().context("no folder")?;
        let (mine, n) = (format!("{}-", std::process::id()), TIMES.fetch_add(1, Relaxed));
        let left = |f: &PathBuf| f.extension().is_some_and(|x| x == "part" || x == "tmp");
        for f in std::fs::read_dir(folder).into_iter().flatten().flatten().map(|f| f.path()).filter(left) {
            if !f.file_name().is_some_and(|n| n.to_string_lossy().starts_with(&mine)) {
                let _ = std::fs::remove_file(f);
            }
        }
        let part = folder.join(format!("{mine}{n}.part"));
        let write = || -> Result<()> {
            io::save_checked(&part, &schema(path, release), value)?;
            forget_verified(path);
            std::fs::rename(&part, path)?;
            #[cfg(unix)]
            if let Ok(dir) = std::fs::File::open(folder) {
                let _ = dir.sync_all();
            }
            let _ = std::fs::remove_file(path.with_extension("sum"));
            Ok(())
        };
        write().inspect_err(|_| {
            for f in [part.with_extension("tmp"), part.clone()] {
                let _ = std::fs::remove_file(f);
            }
        })
    }

    fn is_storage_io(err: &anyhow::Error) -> bool {
        err.chain().any(|c| {
            c.downcast_ref::<std::io::Error>().is_some_and(|io| {
                !matches!(
                    io.kind(),
                    std::io::ErrorKind::UnexpectedEof
                        | std::io::ErrorKind::InvalidData
                        | std::io::ErrorKind::InvalidInput
                )
            })
        })
    }

    /// Streams `base.bin` directly into `path` (`base.kept`) using small fixed buffers (~1-2 MB peak heap).
    pub fn unpack(path: &Path, release: u64, data: &[u8]) -> Result<()> {
        write_part(path, release, |mut w| {
            let mut r = std::io::BufReader::with_capacity(64 << 10, flate2::bufread::GzDecoder::new(data));
            let (mut magic, mut own) = ([0u8; 8], [0u8; 8]);
            r.read_exact(&mut magic).context("not a file of Kante's")?;
            r.read_exact(&mut own)?;
            ensure!(&magic == b"KANTE-B1", "a file for another version of the app");
            ensure!(u64::from_le_bytes(own) == release, "a file of another release");

            // 1. Map
            let n_cells = get_len(&mut r, 12)?;
            let map_cells = w.write_arr_from::<[i32; 3]>(n_cells as u64, |_| {
                let (x, y, s): Cell = get(&mut r)?;
                Ok([x, y, s])
            })?;
            let map_lifts: (f32, Vec<f32>) = get(&mut r)?;
            let map_walk_bbox: BBox = get(&mut r)?;
            let map_walks_abroad: bool = get(&mut r)?;
            let map_trips: u64 = get(&mut r)?;
            let map_near = if get_opt_tag(&mut r)? {
                let n = get_len(&mut r, 8)?;
                let cells = w.write_arr_from::<[i32; 2]>(n as u64, |_| {
                    let (y, x): (i32, i32) = get(&mut r)?;
                    Ok([y, x])
                })?;
                let origin: LatLon = get(&mut r)?;
                let sources: Vec<String> = get(&mut r)?;
                Some(KeptNearDesc { cells, origin, sources })
            } else {
                None
            };
            let map_text = if get_opt_tag(&mut r)? {
                let feed: String = get(&mut r)?;
                let n_keys = get_len(&mut r, 4)?;
                let mut vals = Vec::with_capacity(n_keys);
                let keys_str = w.write_strs_stream(n_keys, |_, buf| {
                    get_str_into(&mut r, buf)?;
                    vals.push(get::<u32>(&mut r)?);
                    Ok(())
                })?;
                let keys_val = w.write_slice(&vals)?;
                drop(vals);
                let n_cats = get_len(&mut r, 1)?;
                let categories = w.write_strs_stream(n_cats, |_, buf| get_str_into(&mut r, buf))?;
                let n_split = get_len(&mut r, 1)?;
                let split = w.write_strs_stream(n_split, |_, buf| get_str_into(&mut r, buf))?;
                let n_modes = get_len(&mut r, 2)?;
                let modes = w.write_arr_from::<u16>(n_modes as u64, |_| get(&mut r))?;
                Some(KeptCatalogDesc { feed, keys_str, keys_val, categories, split, modes })
            } else {
                None
            };

            // 2. Timetable (`put(w, &rest)` then columnar trip/time/id data)
            let feed_version: String = get(&mut r)?;
            let start_date: time::Date = get(&mut r)?;
            let n_days: u32 = get(&mut r)?;
            let (mut n_stations, mut n_stops) = (0usize, 0usize);
            let meta = w.write_bytes_stream(|out| {
                (n_stations, n_stops) = meta::stream_from_bin(&mut r, out)?;
                Ok(())
            })?;
            if let Some(cat) = &map_text {
                ensure!(cat.modes.1 as usize == n_stations, "catalog modes do not match stations");
            }
            let n_patterns = get_len(&mut r, std::mem::size_of::<Pattern>())?;
            let (mut trips_contiguous, mut expected_trip) = (true, 0u32);
            let patterns = w.write_arr_from::<Pattern>(n_patterns as u64, |_| {
                let p: Pattern = get(&mut r)?;
                if p.trips_off != expected_trip {
                    trips_contiguous = false;
                }
                expected_trip = p.trips_off.saturating_add(p.n_trips);
                Ok(p)
            })?;
            let n_ps = get_len(&mut r, 4)?;
            let pattern_stops = w.write_arr_from::<StopIdx>(n_ps as u64, |_| get(&mut r))?;
            let n_pf = get_len(&mut r, 1)?;
            ensure!(n_pf == n_ps, "pattern flags length mismatch");
            let pattern_flags = stream_raw_bytes(&mut r, &mut w, n_pf)?;
            // `put_timetable` clears `trips`, `trip_times`, `times`, `strings`, and `stop_patterns` in `rest`.
            ensure!(
                get_len(&mut r, 1)? == 0
                    && get_len(&mut r, 1)? == 0
                    && get_len(&mut r, 1)? == 0
                    && get_len(&mut r, 1)? == 0
                    && get_len(&mut r, 1)? == 0,
                "unexpected inline trip data"
            );
            let service_words: u32 = get(&mut r)?;
            let n_sb = get_len(&mut r, 8)?;
            let service_bits = w.write_arr_from::<u64>(n_sb as u64, |_| get(&mut r))?;
            let n_spo = get_len(&mut r, 4)?;
            ensure!((n_stops == 0 && n_spo == 0) || n_spo == n_stops + 1, "stop_pattern_off length mismatch");
            let stop_pattern_off = w.write_arr_from::<u32>(n_spo as u64, |_| get(&mut r))?;
            ensure!(get_len(&mut r, 1)? == 0, "unexpected inline stop_patterns");
            let n_cont = get_len(&mut r, std::mem::size_of::<Continuation>())?;
            let continuations = w.write_arr_from::<Continuation>(n_cont as u64, |_| get(&mut r))?;
            let n_ot = get_len(&mut r, std::mem::size_of::<OfficialTransfer>())?;
            let official_transfers = w.write_arr_from::<OfficialTransfer>(n_ot as u64, |_| get(&mut r))?;

            let n_words = get_len(&mut r, 1)?;
            let strings = w.write_strs_stream(n_words, |_, buf| get_str_into(&mut r, buf))?;

            let none = Trip {
                pattern: 0,
                service: 0,
                headsign: 0,
                short_name: 0,
                gtfs_id: 0,
                sjyid: 0,
                headway_s: 0,
                flags: 0,
                pad: 0,
            };
            let n_trips = get_len(&mut r, std::mem::size_of::<Trip>())?;
            let mut last = 0i32;
            let trips = w.write_arr_from::<Trip>(n_trips as u64, |_| {
                last = last.wrapping_add(get::<i32>(&mut r)?);
                Ok(Trip { service: last as u32, ..none })
            })?;
            ensure!(get_len(&mut r, 4)? == n_trips, "columns of different lengths");
            last = 0;
            w.patch_arr::<Trip>(trips, |_, chunk| {
                for t in chunk {
                    last = last.wrapping_add(get::<i32>(&mut r)?);
                    t.headsign = last as u32;
                }
                Ok(())
            })?;
            ensure!(get_len(&mut r, 4)? == n_trips, "columns of different lengths");
            last = 0;
            w.patch_arr::<Trip>(trips, |_, chunk| {
                for t in chunk {
                    last = last.wrapping_add(get::<i32>(&mut r)?);
                    t.short_name = last as u32;
                }
                Ok(())
            })?;
            ensure!(get_len(&mut r, 4)? == n_trips, "columns of different lengths");
            last = 0;
            w.patch_arr::<Trip>(trips, |_, chunk| {
                for t in chunk {
                    last = last.wrapping_add(get::<i32>(&mut r)?);
                    (t.headway_s, t.flags) = ((last >> 8) as u16, last as u8);
                }
                Ok(())
            })?;

            ensure!(get_len(&mut r, 4)? == n_trips, "times cut short");
            last = 0;
            let trip_times = w.write_arr_from::<TripTimes>(n_trips as u64, |_| {
                last = last.wrapping_add(get::<i32>(&mut r)?);
                Ok(TripTimes { off: last as u32, start: 0 })
            })?;
            ensure!(get_len(&mut r, 4)? == n_trips, "columns of different lengths");
            last = 0;
            w.patch_arr::<TripTimes>(trip_times, |_, chunk| {
                for tt in chunk {
                    last = last.wrapping_add(get::<i32>(&mut r)?);
                    tt.start = last;
                }
                Ok(())
            })?;
            let n_times = get_len(&mut r, 4)?;
            last = 0;
            let times = w.write_arr_from::<time::Secs>(n_times as u64, |_| {
                last = last.wrapping_add(get::<i32>(&mut r)?);
                Ok(last)
            })?;

            // Compact mapped TripIds: flat template strings + RLE template keys + mapped numbers.
            let n_tpl = get_len(&mut r, 2)?;
            let (mut tpl_prefix_s, mut tpl_suffix_s) = (flat::Strs::new(), flat::Strs::new());
            let mut tmp = Vec::new();
            for _ in 0..n_tpl {
                get_str_into(&mut r, &mut tmp)?;
                tpl_prefix_s.push(std::str::from_utf8(&tmp)?);
                get_str_into(&mut r, &mut tmp)?;
                tpl_suffix_s.push(std::str::from_utf8(&tmp)?);
            }
            let tpl_prefix = write_strs_ref(&mut w, &tpl_prefix_s)?;
            let tpl_suffix = write_strs_ref(&mut w, &tpl_suffix_s)?;
            drop((tpl_prefix_s, tpl_suffix_s));

            let n_lit = get_len(&mut r, 4)?;
            let (mut lit_trips_v, mut lit_strs_s) = (Vec::with_capacity(n_lit), flat::Strs::new());
            for _ in 0..n_lit {
                let trip = get::<u32>(&mut r)?;
                ensure!(lit_trips_v.last().is_none_or(|&prev| prev < trip), "unsorted literal trips");
                lit_trips_v.push(trip);
                get_str_into(&mut r, &mut tmp)?;
                lit_strs_s.push(std::str::from_utf8(&tmp)?);
            }
            drop(tmp);
            let lit_trips = w.write_slice(&lit_trips_v)?;
            let lit_strs = write_strs_ref(&mut w, &lit_strs_s)?;
            drop((lit_trips_v, lit_strs_s));

            ensure!(get_len(&mut r, 2)? == n_trips, "ids cut short");
            let (mut run_start_v, mut run_key_v) = (Vec::<u32>::new(), Vec::<u16>::new());
            last = 0;
            for i in 0..n_trips {
                last = last.wrapping_add(get::<i32>(&mut r)?);
                let k = last as u16;
                if run_key_v.last() != Some(&k) {
                    run_start_v.push(i as u32);
                    run_key_v.push(k);
                }
            }
            let run_start = w.write_slice(&run_start_v)?;
            let run_key = w.write_slice(&run_key_v)?;
            drop((run_start_v, run_key_v));

            ensure!(get_len(&mut r, 2)? == n_trips, "ids cut short");
            last = 0;
            let numbers = w.write_arr_from::<u16>(n_trips as u64, |_| {
                last = last.wrapping_add(get::<i32>(&mut r)?);
                Ok(last as u16)
            })?;
            let ids = Some(KeptIdsDesc { run_start, run_key, numbers, tpl_prefix, tpl_suffix, lit_trips, lit_strs });

            // Derived timetable arrays: fill `trips[t].pattern` and build `stop_patterns` using <= 1 MB RAM.
            fill_trip_patterns(
                &mut w,
                patterns,
                trips,
                n_patterns,
                n_trips,
                trips_contiguous && expected_trip as usize == n_trips,
            )?;
            let stop_patterns =
                build_stop_patterns(&mut w, patterns, pattern_stops, stop_pattern_off, n_patterns, n_stops, n_ps)?;

            // 3. StopLinks
            let n_links = get_len(&mut r, std::mem::size_of::<FlatStopLink>())?;
            ensure!(n_links == n_stops, "links do not match stops");
            let links = w.write_arr_from::<FlatStopLink>(n_links as u64, |_| {
                let mut l: FlatStopLink = get(&mut r)?;
                l.snap_edge = u32::MAX;
                Ok(l)
            })?;
            let n_sso = get_len(&mut r, 4)?;
            let sso = w.write_arr_from::<u32>(n_sso as u64, |_| get(&mut r))?;
            let n_ssb = get_len(&mut r, 1)?;
            let ssb = stream_raw_bytes(&mut r, &mut w, n_ssb)?;
            let side_strings = (sso, ssb);

            // 4. Footpaths
            let (fp_off, fp_edges) = stream_footpaths(&mut r, &mut w, Some(n_stops))?;

            // 5. Shapes
            let mut read_u32_steps = |w: &mut io::StreamWriter| -> Result<Desc> {
                let n = get_len(&mut r, 4)?;
                let mut acc = 0i32;
                w.write_arr_from::<u32>(n as u64, |_| {
                    acc = acc.wrapping_add(get::<i32>(&mut r)?);
                    Ok(acc as u32)
                })
            };
            let sh_pattern_shape = read_u32_steps(&mut w)?;
            let sh_shape_off = read_u32_steps(&mut w)?;
            let sh_shape_hops = read_u32_steps(&mut w)?;
            let n_rel = get_len(&mut r, 8)?;
            let sh_relation = w.write_arr_from::<i64>(n_rel as u64, |_| get(&mut r))?;
            let n_hk = get_len(&mut r, 1)?;
            let sh_hop_kind = stream_raw_bytes(&mut r, &mut w, n_hk)?;
            let n_hm = get_len(&mut r, 4)?;
            ensure!(n_hm == n_hk, "shapes hop_m mismatch");
            let sh_hop_m = w.write_arr_from::<f32>(n_hm as u64, |_| get(&mut r))?;

            ensure!(r.read(&mut [0])? == 0, "more in the file than expected");

            let header = KeptBaseDesc {
                map_cells,
                map_lifts,
                map_walk_bbox,
                map_walks_abroad,
                map_trips,
                map_near,
                map_text,
                feed_version,
                start_date,
                n_days,
                meta,
                patterns,
                pattern_stops,
                pattern_flags,
                trips,
                trip_times,
                times,
                strings,
                service_words,
                service_bits,
                stop_pattern_off,
                stop_patterns,
                continuations,
                official_transfers,
                ids,
                links,
                side_strings,
                fp_off,
                fp_edges,
                sh_timetable: 0,
                sh_pattern_shape,
                sh_shape_off,
                sh_shape_hops,
                sh_relation,
                sh_hop_kind,
                sh_hop_m,
            };
            w.finish(&header)
        })
    }

    fn fill_trip_patterns(
        w: &mut io::StreamWriter,
        patterns: Desc,
        trips: Desc,
        n_patterns: usize,
        n_trips: usize,
        contiguous: bool,
    ) -> Result<()> {
        if n_trips == 0 || n_patterns == 0 {
            return Ok(());
        }
        let empty_pat = Pattern { line: 0, stops_off: 0, n_stops: 0, trips_off: 0, n_trips: 0 };
        let empty_trip = Trip {
            pattern: 0,
            service: 0,
            headsign: 0,
            short_name: 0,
            gtfs_id: 0,
            sjyid: 0,
            headway_s: 0,
            flags: 0,
            pad: 0,
        };
        let mut pat_buf = vec![empty_pat; 2048.min(n_patterns)];
        let mut trip_buf = vec![empty_trip; 2048.min(n_trips)];
        if contiguous {
            let (mut pat_lo, mut pat_hi, mut p) = (0usize, 0usize, 0usize);
            let mut t0 = 0usize;
            while t0 < n_trips {
                let take = trip_buf.len().min(n_trips - t0);
                w.read_arr_slice(trips, t0, &mut trip_buf[..take])?;
                for (k, trip) in trip_buf[..take].iter_mut().enumerate() {
                    let t = (t0 + k) as u32;
                    loop {
                        ensure!(p < n_patterns, "trip has no pattern");
                        if p >= pat_hi {
                            let pn = pat_buf.len().min(n_patterns - p);
                            w.read_arr_slice(patterns, p, &mut pat_buf[..pn])?;
                            (pat_lo, pat_hi) = (p, p + pn);
                        }
                        let pat = pat_buf[p - pat_lo];
                        if t < pat.trips_off.saturating_add(pat.n_trips) {
                            ensure!(t >= pat.trips_off, "trip outside pattern range");
                            trip.pattern = p as PatternIdx;
                            break;
                        }
                        p += 1;
                    }
                }
                w.write_at(trips.0 + (t0 * std::mem::size_of::<Trip>()) as u64, &trip_buf[..take])?;
                t0 += take;
            }
            return Ok(());
        }
        let mut p0 = 0usize;
        while p0 < n_patterns {
            let pn = pat_buf.len().min(n_patterns - p0);
            w.read_arr_slice(patterns, p0, &mut pat_buf[..pn])?;
            for (k, &pat) in pat_buf[..pn].iter().enumerate() {
                let p = (p0 + k) as PatternIdx;
                let (to, nt) = (pat.trips_off as usize, pat.n_trips as usize);
                ensure!(to.checked_add(nt).is_some_and(|e| e <= n_trips), "pattern trips out of range");
                let mut done = 0usize;
                while done < nt {
                    let take = trip_buf.len().min(nt - done);
                    let at = to + done;
                    w.read_arr_slice(trips, at, &mut trip_buf[..take])?;
                    for trip in &mut trip_buf[..take] {
                        trip.pattern = p;
                    }
                    w.write_at(trips.0 + (at * std::mem::size_of::<Trip>()) as u64, &trip_buf[..take])?;
                    done += take;
                }
            }
            p0 += pn;
        }
        Ok(())
    }

    fn build_stop_patterns(
        w: &mut io::StreamWriter,
        patterns: Desc,
        pattern_stops: Desc,
        stop_pattern_off: Desc,
        n_patterns: usize,
        n_stops: usize,
        n_ps: usize,
    ) -> Result<Desc> {
        if n_ps == 0 {
            if n_stops > 0 {
                let mut off = vec![0u32; n_stops + 1];
                w.read_arr_slice(stop_pattern_off, 0, &mut off)?;
                ensure!(off.iter().all(|&o| o == 0), "stop_pattern_off mismatch");
            }
            return Ok((0, 0));
        }
        ensure!(n_stops > 0, "pattern stops without stops");
        let mut off = vec![0u32; n_stops + 1];
        w.read_arr_slice(stop_pattern_off, 0, &mut off)?;
        ensure!(
            off[0] == 0 && off[n_stops] as usize == n_ps && off.windows(2).all(|x| x[0] <= x[1]),
            "invalid stop_pattern_off"
        );
        let out_desc = w.reserve_arr::<(PatternIdx, u16)>(n_ps as u64)?;
        let empty_pat = Pattern { line: 0, stops_off: 0, n_stops: 0, trips_off: 0, n_trips: 0 };
        let mut pat_buf = vec![empty_pat; 2048.min(n_patterns.max(1))];
        let mut ps_buf = vec![0u32; 16_384.min(n_ps)];
        let (mut ps_lo, mut ps_hi) = (0usize, 0usize);
        let mut out_buf = Vec::<(PatternIdx, u16)>::new();
        let mut cursor = Vec::<u32>::new();
        let mut s_lo = 0usize;
        while s_lo < n_stops {
            while s_lo < n_stops && off[s_lo] == off[s_lo + 1] {
                s_lo += 1;
            }
            if s_lo == n_stops {
                break;
            }
            let mut s_hi = s_lo + 1;
            while s_hi < n_stops && (off[s_hi + 1] - off[s_lo]) as usize <= STOP_PATTERNS_WINDOW {
                s_hi += 1;
            }
            let slot_lo = off[s_lo] as usize;
            let out_len = (off[s_hi] - off[s_lo]) as usize;
            out_buf.resize(out_len, (0, 0));
            cursor.clear();
            cursor.extend(off[s_lo..s_hi].iter().map(|&o| o - off[s_lo]));
            let mut p0 = 0usize;
            while p0 < n_patterns {
                let pn = pat_buf.len().min(n_patterns - p0);
                w.read_arr_slice(patterns, p0, &mut pat_buf[..pn])?;
                for (k, &pat) in pat_buf[..pn].iter().enumerate() {
                    let p = (p0 + k) as PatternIdx;
                    let (so, ns) = (pat.stops_off as usize, pat.n_stops as usize);
                    ensure!(so.checked_add(ns).is_some_and(|e| e <= n_ps), "pattern stops out of range");
                    if ns == 0 {
                        continue;
                    }
                    if so < ps_lo || so + ns > ps_hi {
                        if ns > ps_buf.len() {
                            ps_buf.resize(ns, 0);
                        }
                        let take = ps_buf.len().min(n_ps - so);
                        w.read_arr_slice(pattern_stops, so, &mut ps_buf[..take])?;
                        (ps_lo, ps_hi) = (so, so + take);
                    }
                    for (i, &s) in ps_buf[so - ps_lo..so - ps_lo + ns].iter().enumerate() {
                        let su = s as usize;
                        ensure!(su < n_stops, "pattern stop out of range");
                        if su >= s_lo && su < s_hi {
                            let c = &mut cursor[su - s_lo];
                            ensure!(*c < off[su + 1] - off[s_lo], "stop_pattern_off mismatch");
                            out_buf[*c as usize] = (p, i as u16);
                            *c += 1;
                        }
                    }
                }
                p0 += pn;
            }
            for (c, &end) in cursor.iter().zip(&off[s_lo + 1..=s_hi]) {
                ensure!(*c == end - off[s_lo], "stop_pattern_off incomplete");
            }
            w.write_at(out_desc.0 + (slot_lo * std::mem::size_of::<(PatternIdx, u16)>()) as u64, &out_buf[..out_len])?;
            s_lo = s_hi;
        }
        Ok(out_desc)
    }

    pub fn write(path: &Path, release: u64, b: &Base) -> Result<()> {
        write_part(path, release, |mut w| {
            let map_cells = w.write_arr_from::<[i32; 3]>(b.map.cells.len() as u64, |i| {
                let (x, y, s) = b.map.cells[i];
                Ok([x, y, s])
            })?;
            let map_near = match &b.map.near {
                Some(n) => {
                    let (cells, origin, sources) = n.to_mapped();
                    Some(KeptNearDesc { cells: w.write_slice(cells.as_slice())?, origin, sources: sources.to_vec() })
                }
                None => None,
            };
            let map_text = match &b.map.text {
                Some(c) => {
                    let (feed, keys_str, keys_val, categories, split, modes) = c.to_mapped();
                    Some(KeptCatalogDesc {
                        feed: feed.to_owned(),
                        keys_str: write_strs_ref(&mut w, keys_str)?,
                        keys_val: w.write_slice(keys_val.as_slice())?,
                        categories: write_strs_ref(&mut w, categories)?,
                        split: write_strs_ref(&mut w, split)?,
                        modes: w.write_slice(modes.as_slice())?,
                    })
                }
                None => None,
            };
            let meta = w.write_bytes_stream(|out| meta::encode_from_tt(&b.tt, out))?;
            let patterns = w.write_slice(b.tt.patterns.as_slice())?;
            let pattern_stops = w.write_slice(b.tt.pattern_stops.as_slice())?;
            let pattern_flags = w.write_slice(b.tt.pattern_flags.as_slice())?;
            let trips = w.write_slice(b.tt.trips.as_slice())?;
            let trip_times = w.write_slice(b.tt.trip_times.as_slice())?;
            let times = w.write_slice(b.tt.times.as_slice())?;
            let strings = write_strs_ref(&mut w, &b.tt.strings)?;
            let service_bits = w.write_slice(b.tt.service_bits.as_slice())?;
            let stop_pattern_off = w.write_slice(b.tt.stop_pattern_off.as_slice())?;
            let stop_patterns = w.write_slice(b.tt.stop_patterns.as_slice())?;
            let continuations = w.write_slice(b.tt.continuations.as_slice())?;
            let official_transfers = w.write_slice(b.tt.official_transfers.as_slice())?;
            let ids = match &b.tt.ids {
                Some(i) if i.is_compact() => Some(KeptIdsDesc {
                    run_start: w.write_slice(i.run_start.as_slice())?,
                    run_key: w.write_slice(i.run_key.as_slice())?,
                    numbers: w.write_slice(i.numbers.as_slice())?,
                    tpl_prefix: write_strs_ref(&mut w, &i.tpl_prefix)?,
                    tpl_suffix: write_strs_ref(&mut w, &i.tpl_suffix)?,
                    lit_trips: w.write_slice(i.lit_trips.as_slice())?,
                    lit_strs: write_strs_ref(&mut w, &i.lit_strs)?,
                }),
                Some(i) => {
                    let (mut rs, mut rk) = (Vec::<u32>::new(), Vec::<u16>::new());
                    for (idx, &k) in i.keys.iter().enumerate() {
                        if rk.last() != Some(&k) {
                            rs.push(idx as u32);
                            rk.push(k);
                        }
                    }
                    let tpl_p: flat::Strs = i.templates.iter().map(|(a, _)| a.as_str()).collect();
                    let tpl_s: flat::Strs = i.templates.iter().map(|(_, b)| b.as_str()).collect();
                    let lit_t: Vec<u32> = i.literal.keys().copied().collect();
                    let lit_s: flat::Strs = i.literal.values().map(String::as_str).collect();
                    Some(KeptIdsDesc {
                        run_start: w.write_slice(&rs)?,
                        run_key: w.write_slice(&rk)?,
                        numbers: w.write_slice(i.numbers.as_slice())?,
                        tpl_prefix: write_strs_ref(&mut w, &tpl_p)?,
                        tpl_suffix: write_strs_ref(&mut w, &tpl_s)?,
                        lit_trips: w.write_slice(&lit_t)?,
                        lit_strs: write_strs_ref(&mut w, &lit_s)?,
                    })
                }
                None => None,
            };
            let links = w.write_arr_from::<FlatStopLink>(b.links.links.len() as u64, |i| {
                Ok(FlatStopLink { snap_edge: u32::MAX, ..b.links.links[i] })
            })?;
            let side_strings = write_strs_ref(&mut w, &b.links.side_strings)?;
            let fp_off = w.write_slice(b.paths.off.as_slice())?;
            let fp_edges = w.write_slice(b.paths.edges.as_slice())?;
            let sh_pattern_shape = w.write_slice(b.shapes.pattern_shape.as_slice())?;
            let sh_shape_off = w.write_slice(b.shapes.shape_off.as_slice())?;
            let sh_shape_hops = w.write_slice(b.shapes.shape_hops.as_slice())?;
            let sh_relation = w.write_slice(b.shapes.relation.as_slice())?;
            let sh_hop_kind = w.write_slice(b.shapes.hop_kind.as_slice())?;
            let sh_hop_m = w.write_slice(b.shapes.hop_m.as_slice())?;

            let header = KeptBaseDesc {
                map_cells,
                map_lifts: b.map.lifts.clone(),
                map_walk_bbox: b.map.walk_bbox,
                map_walks_abroad: b.map.walks_abroad,
                map_trips: b.map.trips,
                map_near,
                map_text,
                feed_version: b.tt.feed_version.clone(),
                start_date: b.tt.start_date,
                n_days: b.tt.n_days,
                meta,
                patterns,
                pattern_stops,
                pattern_flags,
                trips,
                trip_times,
                times,
                strings,
                service_words: b.tt.service_words,
                service_bits,
                stop_pattern_off,
                stop_patterns,
                continuations,
                official_transfers,
                ids,
                links,
                side_strings,
                fp_off,
                fp_edges,
                sh_timetable: b.shapes.timetable,
                sh_pattern_shape,
                sh_shape_off,
                sh_shape_hops,
                sh_relation,
                sh_hop_kind,
                sh_hop_m,
            };
            w.finish(&header)
        })
    }

    pub fn read(path: &Path, release: u64) -> Result<Base> {
        let k: KeptBaseMapped = load(path, release)?;
        let (agencies, lines, stations, stops) = meta::decode(k.meta.as_slice())?;
        let near = k.map_near.map(|n| NearCatalog::from_mapped(n.cells, n.origin, n.sources));
        let text = k
            .map_text
            .map(|c| shards::Catalog::from_mapped(c.feed, c.keys_str, c.keys_val, c.categories, c.split, c.modes));
        let ids = k.ids.map(|i| {
            std::sync::Arc::new(trip_ids::TripIds::from_compact(
                i.run_start,
                i.run_key,
                i.numbers,
                i.tpl_prefix,
                i.tpl_suffix,
                i.lit_trips,
                i.lit_strs,
            ))
        });
        let map = Map {
            cells: k.map_cells.iter().map(|&[x, y, s]| (x, y, s)).collect(),
            lifts: k.map_lifts,
            walk_bbox: k.map_walk_bbox,
            walks_abroad: k.map_walks_abroad,
            trips: k.map_trips,
            near,
            text,
        };
        let tt = Timetable {
            feed_version: k.feed_version,
            start_date: k.start_date,
            n_days: k.n_days,
            agencies,
            lines,
            stations,
            stops,
            patterns: k.patterns,
            pattern_stops: k.pattern_stops,
            pattern_flags: k.pattern_flags,
            trips: k.trips,
            trip_times: k.trip_times,
            times: k.times,
            strings: k.strings,
            service_words: k.service_words,
            service_bits: k.service_bits,
            stop_pattern_off: k.stop_pattern_off,
            stop_patterns: k.stop_patterns,
            continuations: k.continuations,
            official_transfers: k.official_transfers,
            ids,
        };
        let paths = Footpaths { off: k.fp_off, edges: k.fp_edges, ..Default::default() };
        let shapes = Shapes {
            timetable: k.sh_timetable,
            pattern_shape: k.sh_pattern_shape,
            shape_off: k.sh_shape_off,
            shape_hops: k.sh_shape_hops,
            relation: k.sh_relation,
            hop_kind: k.sh_hop_kind,
            hop_m: k.sh_hop_m,
            ..Default::default()
        };
        ensure!(
            k.links.len() == tt.stops.len()
                && paths.off.len() == tt.stops.len() + 1
                && ((tt.stops.is_empty() && tt.stop_pattern_off.is_empty())
                    || tt.stop_pattern_off.len() == tt.stops.len() + 1)
                && tt.stop_patterns.len() == tt.pattern_stops.len()
                && tt.pattern_flags.len() == tt.pattern_stops.len()
                && tt.trip_times.len() == tt.trips.len()
                && tt.ids.as_ref().is_none_or(|i| {
                    i.numbers.len() == tt.trips.len()
                        && i.run_start.len() == i.run_key.len()
                        && (tt.trips.is_empty() == i.run_start.is_empty())
                        && i.tpl_prefix.len() == i.tpl_suffix.len()
                        && i.lit_trips.len() == i.lit_strs.len()
                })
                && shapes.hop_m.len() == shapes.hop_kind.len()
                && map.text.as_ref().is_none_or(|c| {
                    let (_, ks, kv, _, _, modes) = c.to_mapped();
                    ks.len() == kv.len() && modes.len() == tt.stations.len()
                }),
            "inconsistent kept base"
        );
        Ok(Base {
            map,
            tt,
            links: kante_answer::state::StopLinks { links: k.links, side_strings: k.side_strings },
            paths,
            shapes,
        })
    }

    /// Opens an existing valid `base.kept`, or streams `data` (`base.bin`) into `path` and maps it.
    pub fn open(path: &Path, release: u64, data: Option<&[u8]>) -> Result<Option<Base>> {
        if let Ok(b) = read(path, release) {
            return Ok(Some(b));
        }
        let Some(data) = data else { return Ok(None) };
        let own = peek_release(data)?;
        ensure!(own == release, "a file of another release");
        // Free any corrupt or older-layout kept file at `path` before streaming the new one so disk usage does not double.
        let _ = std::fs::remove_file(path);
        let _ = std::fs::remove_file(path.with_extension("sum"));
        forget_verified(path);
        match unpack(path, release, data) {
            Ok(()) => Ok(Some(read(path, release)?)),
            Err(err) if is_storage_io(&err) => {
                // (a full disk or unwritable folder falls back to in-memory decoding)
                let (own, b) = super::read(data)?;
                ensure!(own == release, "a file of another release");
                Ok(Some(b))
            }
            Err(err) => Err(err),
        }
    }

    /// The same for the walks between stops that only some questions need.
    pub fn footpaths(path: &Path, release: u64, f: Footpaths) -> Footpaths {
        let read = || load(path, release);
        read().or_else(|_| save(path, release, &f).and_then(|()| read())).unwrap_or(f)
    }

    /// Streams a compressed `footpaths/{few,step-free}.bin` directly into a checked `.kept` file and maps it.
    pub fn footpaths_from_bin(path: &Path, release: u64, data: &[u8]) -> Result<Footpaths> {
        if let Ok(f) = load(path, release) {
            return Ok(f);
        }
        let own = peek_release(data)?;
        ensure!(own == release, "a file of another release");
        let _ = std::fs::remove_file(path);
        let _ = std::fs::remove_file(path.with_extension("sum"));
        forget_verified(path);
        let res = write_part(path, release, |mut w| {
            let mut r = std::io::BufReader::with_capacity(64 << 10, flate2::bufread::GzDecoder::new(data));
            let (mut magic, mut own) = ([0u8; 8], [0u8; 8]);
            r.read_exact(&mut magic).context("not a file of Kante's")?;
            r.read_exact(&mut own)?;
            ensure!(&magic == b"KANTE-B1" && u64::from_le_bytes(own) == release, "wrong footpaths file");
            let (off, edges) = stream_footpaths(&mut r, &mut w, None)?;
            ensure!(r.read(&mut [0])? == 0, "more in the file than expected");
            w.finish(&(off, edges))
        });
        match res {
            Ok(()) => load(path, release),
            Err(err) if is_storage_io(&err) => Ok(kante_answer::file::read(data, release, get_footpaths)?.1),
            Err(err) => Err(err),
        }
    }

    #[cfg(test)]
    mod tests {
        use super::*;

        fn walks(to: u32) -> Footpaths {
            let edges = vec![FootpathEdge { to, var_m: 70, fix_s: 9 }; 2];
            Footpaths { off: vec![0, 1, 2].into(), edges: edges.into(), ..Default::default() }
        }
        fn first(f: &Footpaths) -> (bool, u32, usize) {
            (f.edges.is_mapped(), f.edges[0].to, f.edges.len())
        }

        #[test]
        fn what_is_damaged_or_another_file_is_made_anew() {
            let folder = std::env::temp_dir().join(format!("kante-kept-{}", std::process::id()));
            let _ = std::fs::remove_dir_all(&folder);
            std::fs::create_dir_all(&folder).unwrap();
            std::fs::write(folder.join("1-0.part"), "of an app that ended").unwrap();
            let (few, free) = (folder.join("few.kept"), folder.join("step-free.kept"));

            // First write: full read-back check runs once after writing.
            let checks = FULL_CHECKS.load(Relaxed);
            let one = footpaths(&few, 7, walks(1));
            assert_eq!(first(&one), (true, 1, 2));
            assert!(!folder.join("1-0.part").exists());
            assert_eq!(FULL_CHECKS.load(Relaxed), checks + 1);

            // Repeated opening in the same process uses the cheap inode/size/mtime check: no full hash.
            assert_eq!(first(&footpaths(&few, 7, walks(2))), (true, 1, 2));
            assert_eq!(first(&footpaths(&few, 7, walks(2))), (true, 1, 2));
            assert_eq!(FULL_CHECKS.load(Relaxed), checks + 1);

            // Simulated process restart: full check runs once, then repeated opens skip it again.
            forget_verified(&few);
            assert_eq!(first(&footpaths(&few, 7, walks(2))), (true, 1, 2));
            assert_eq!(FULL_CHECKS.load(Relaxed), checks + 2);
            assert_eq!(first(&footpaths(&few, 7, walks(2))), (true, 1, 2));
            assert_eq!(FULL_CHECKS.load(Relaxed), checks + 2);

            // Damaged (one byte flipped in a recreated file): rejected and rebuilt.
            let mut bytes = std::fs::read(&few).unwrap();
            let at = bytes.windows(4).position(|w| w == [1, 0, 0, 0]).unwrap();
            std::fs::remove_file(&few).unwrap();
            bytes[at] = 5;
            std::fs::write(&few, &bytes).unwrap();
            assert_eq!(first(&footpaths(&few, 7, walks(3))), (true, 3, 2));

            // Truncated file: rejected and rebuilt.
            let bytes = std::fs::read(&few).unwrap();
            std::fs::remove_file(&few).unwrap();
            std::fs::write(&few, &bytes[..bytes.len() / 2]).unwrap();
            assert_eq!(first(&footpaths(&few, 7, walks(9))), (true, 9, 2));

            // Half-written file (0 bytes and tiny garbage): rejected and rebuilt.
            std::fs::remove_file(&few).unwrap();
            std::fs::write(&few, b"KANTE\0\0\x03").unwrap();
            assert_eq!(first(&footpaths(&few, 7, walks(10))), (true, 10, 2));

            // Old format (layout 2 / magic v2 + legacy .sum): recognized and replaced cleanly.
            let legacy_schema = format!("app-few-{}-2-{:016x}", crate::FORMAT, 7u64);
            std::fs::remove_file(&few).unwrap();
            io::save(&few, &legacy_schema, &walks(11)).unwrap();
            std::fs::write(few.with_extension("sum"), [0u8; 8]).unwrap();
            assert_eq!(first(&footpaths(&few, 7, walks(12))), (true, 12, 2));
            assert!(!few.with_extension("sum").exists());

            // Another release; another file swapped under its name.
            assert_eq!(first(&footpaths(&few, 8, walks(4))), (true, 4, 2));
            footpaths(&free, 8, walks(6));
            std::fs::rename(&free, &few).unwrap();
            assert_eq!(first(&footpaths(&few, 8, walks(4))), (true, 4, 2));

            // The one that was open all the time still reads its original unlinked inode safely.
            assert_eq!(first(&one), (true, 1, 2));
            assert!(!std::fs::read_dir(&folder).unwrap().flatten().any(|f| f.path().extension().unwrap() == "part"));
            std::fs::remove_dir_all(folder).unwrap();
        }

        fn sample_base_bin(release: u64) -> Vec<u8> {
            let mut strings = flat::Strs::new();
            for s in ["", "Zürich HB", "S1", "t.TA.1.ch", "t.TA.2.ch", "t.TA.0007.ch", "literal-id", "Bern"] {
                strings.push(s);
            }
            let stops = vec![
                Stop {
                    gtfs_id: "8503000:0:1".into(),
                    sloid: "ch:1:sloid:3000:0:1".into(),
                    station: 0,
                    pos: LatLon::from_deg(47.378, 8.540),
                    label: "1".into(),
                    sectors: "A-B".into(),
                    precision: Precision::Edge,
                    compass: 90,
                    access: QuayAccess::Autonomous,
                    modes: Mode::Rail.bit(),
                },
                Stop {
                    gtfs_id: "8503000:0:2".into(),
                    sloid: "ch:1:sloid:3000:0:2".into(),
                    station: 0,
                    pos: LatLon::from_deg(47.3782, 8.5405),
                    label: "2".into(),
                    sectors: String::new(),
                    precision: Precision::EdgeAtStation,
                    compass: -1,
                    access: QuayAccess::Assisted,
                    modes: Mode::Rail.bit() | Mode::Tram.bit(),
                },
                Stop {
                    gtfs_id: "8507000".into(),
                    sloid: String::new(),
                    station: 1,
                    pos: LatLon::from_deg(46.949, 7.439),
                    label: String::new(),
                    sectors: String::new(),
                    precision: Precision::Station,
                    compass: 0,
                    access: QuayAccess::NotAccessible,
                    modes: Mode::Bus.bit(),
                },
            ];
            let stations = vec![
                Station {
                    gtfs_id: "8503000".into(),
                    name: "Zürich HB".into(),
                    pos: LatLon::from_deg(47.378, 8.540),
                    didok: 8503000,
                    stops: vec![0, 1],
                    weight: 1000,
                    modes: Mode::Rail.bit() | Mode::Tram.bit(),
                },
                Station {
                    gtfs_id: "8507000".into(),
                    name: "Bern".into(),
                    pos: LatLon::from_deg(46.949, 7.439),
                    didok: 8507000,
                    stops: vec![2],
                    weight: 800,
                    modes: Mode::Bus.bit(),
                },
            ];
            let agencies = vec![Agency { gtfs_id: "11".into(), name: "SBB".into() }];
            let lines = vec![
                Line {
                    gtfs_route_id: "11-1-j26-1".into(),
                    name: "IC 1".into(),
                    category: "IC".into(),
                    mode: Mode::Rail,
                    route_type: 102,
                    agency: 0,
                },
                Line {
                    gtfs_route_id: "11-2-j26-1".into(),
                    name: "B 10".into(),
                    category: "B".into(),
                    mode: Mode::Bus,
                    route_type: 700,
                    agency: 0,
                },
            ];
            let patterns = vec![
                Pattern { line: 0, stops_off: 0, n_stops: 2, trips_off: 0, n_trips: 3 },
                Pattern { line: 1, stops_off: 2, n_stops: 2, trips_off: 3, n_trips: 0 },
                Pattern { line: 1, stops_off: 4, n_stops: 2, trips_off: 3, n_trips: 1 },
            ];
            let mut tt = Timetable {
                feed_version: "2026-test".into(),
                start_date: 20_500,
                n_days: 30,
                agencies,
                lines,
                stations,
                stops,
                patterns: patterns.into(),
                pattern_stops: vec![0, 2, 1, 2, 2, 1].into(),
                pattern_flags: vec![0, 1, 2, 0, 4, 8].into(),
                trips: vec![
                    Trip {
                        pattern: 0,
                        service: 0,
                        headsign: 7,
                        short_name: 2,
                        gtfs_id: 3,
                        sjyid: 0,
                        headway_s: 0,
                        flags: 2,
                        pad: 0,
                    },
                    Trip {
                        pattern: 0,
                        service: 0,
                        headsign: 7,
                        short_name: 2,
                        gtfs_id: 4,
                        sjyid: 0,
                        headway_s: 600,
                        flags: 1,
                        pad: 0,
                    },
                    Trip {
                        pattern: 0,
                        service: 1,
                        headsign: 7,
                        short_name: 0,
                        gtfs_id: 5,
                        sjyid: 0,
                        headway_s: 0,
                        flags: 0,
                        pad: 0,
                    },
                    Trip {
                        pattern: 2,
                        service: 1,
                        headsign: 1,
                        short_name: 2,
                        gtfs_id: 6,
                        sjyid: 0,
                        headway_s: 0,
                        flags: 4,
                        pad: 0,
                    },
                ]
                .into(),
                trip_times: Default::default(),
                times: Default::default(),
                strings,
                service_words: 1,
                service_bits: vec![0b101, 0b111].into(),
                stop_pattern_off: vec![0, 1, 3, 6].into(),
                stop_patterns: vec![(0, 0), (1, 0), (2, 1), (0, 1), (1, 1), (2, 0)].into(),
                continuations: vec![Continuation { from: 0, to: 3, service: 0 }].into(),
                official_transfers: vec![OfficialTransfer { from: 0, to: 1, secs: 180 }].into(),
                ids: None,
            };
            tt.set_times(&[
                36000, 36000, 39600, 39600, 39600, 39600, 43200, 43200, 43200, 43200, 46800, 46800, 50400, 50400,
                52200, 52200,
            ]);
            let link = |lat, lon, street| FlatStopLink {
                osm_id: 99,
                snap_edge: 12,
                snap_frac: 0.5,
                snap_pos: LatLon::from_deg(lat, lon),
                snap_dist_m: 3.5,
                side_street: street,
                side_place: 0,
                side_dist_m: 2.0,
                side_line_bearing: 45,
                matched: LinkMatch::Sloid,
                level: 0,
                osm_type: 1,
                side_side: 2,
                side_ref_kind: 0,
                pad: 0,
            };
            let links = LinkData {
                graph: 1,
                slopes: 2,
                links: vec![link(47.378, 8.540, 1), link(47.3782, 8.5405, 1), link(46.949, 7.439, 0)].into(),
                side_strings: ["", "Bahnhofquai"].into_iter().collect(),
                ..Default::default()
            };
            let paths = Footpaths {
                off: vec![0, 1, 2, 2].into(),
                edges: vec![
                    FootpathEdge { to: 1, var_m: 120, fix_s: 15 },
                    FootpathEdge { to: 0, var_m: 120, fix_s: 15 },
                ]
                .into(),
                ..Default::default()
            };
            let shapes = Shapes {
                pattern_shape: vec![0, kante_shapes::NONE, 1].into(),
                shape_off: vec![0, 1, 2].into(),
                shape_hops: vec![0, 1].into(),
                relation: vec![12345, -67890].into(),
                hop_kind: vec![1, 2].into(),
                hop_m: vec![56100.5, 4200.25].into(),
                ..Default::default()
            };
            let map = Map {
                cells: vec![(1, 2, 1000), (-3, 4, 4000)],
                lifts: (1.5, vec![10.0, 20.0]),
                walk_bbox: BBox::from_deg(46.5, 7.0, 47.5, 9.0),
                walks_abroad: true,
                trips: tt.trips_fingerprint(),
                near: Some(NearCatalog::from_mapped(
                    vec![[10, 20], [11, 21]].into(),
                    LatLon::from_deg(47.0, 8.0),
                    vec!["osm".into()],
                )),
                text: Some(shards::Catalog::from_mapped(
                    "2026-test".into(),
                    ["ber", "zuric"].into_iter().collect(),
                    vec![0, 1].into(),
                    ["station", "street"].into_iter().collect(),
                    ["zur"].into_iter().collect(),
                    vec![Mode::Rail.bit(), Mode::Bus.bit()].into(),
                )),
            };
            kante_answer::file::write(release, |w| {
                put(w, &map)?;
                put_timetable(w, &tt)?;
                put_links(w, &links)?;
                put_footpaths(w, &paths)?;
                put_shapes(w, &shapes)
            })
            .unwrap()
        }

        fn assert_bases_equal(a: &Base, b: &Base) {
            assert_eq!(a.map.cells, b.map.cells);
            assert_eq!(a.map.lifts, b.map.lifts);
            assert_eq!(a.map.walk_bbox.min, b.map.walk_bbox.min);
            assert_eq!(a.map.walk_bbox.max, b.map.walk_bbox.max);
            assert_eq!(a.map.walks_abroad, b.map.walks_abroad);
            assert_eq!(a.map.trips, b.map.trips);
            assert_eq!(
                a.map.near.as_ref().map(|n| (n.to_mapped().0.as_slice(), n.to_mapped().1, n.to_mapped().2)),
                b.map.near.as_ref().map(|n| (n.to_mapped().0.as_slice(), n.to_mapped().1, n.to_mapped().2)),
            );
            let (ta, tb) = (a.map.text.as_ref().unwrap(), b.map.text.as_ref().unwrap());
            assert_eq!(ta.feed(), tb.feed());
            assert_eq!(ta.keys("zurich bern"), tb.keys("zurich bern"));
            assert_eq!((ta.modes(0), ta.modes(1)), (tb.modes(0), tb.modes(1)));

            assert_eq!(a.tt.feed_version, b.tt.feed_version);
            assert_eq!(
                (a.tt.start_date, a.tt.n_days, a.tt.service_words),
                (b.tt.start_date, b.tt.n_days, b.tt.service_words)
            );
            assert_eq!(a.tt.agencies.len(), b.tt.agencies.len());
            for (x, y) in a.tt.agencies.iter().zip(&b.tt.agencies) {
                assert_eq!((&x.gtfs_id, &x.name), (&y.gtfs_id, &y.name));
            }
            assert_eq!(a.tt.lines.len(), b.tt.lines.len());
            for (x, y) in a.tt.lines.iter().zip(&b.tt.lines) {
                assert_eq!(
                    (&x.gtfs_route_id, &x.name, &x.category, x.mode, x.route_type, x.agency),
                    (&y.gtfs_route_id, &y.name, &y.category, y.mode, y.route_type, y.agency)
                );
            }
            assert_eq!(a.tt.stations.len(), b.tt.stations.len());
            for (x, y) in a.tt.stations.iter().zip(&b.tt.stations) {
                assert_eq!(
                    (&x.gtfs_id, &x.name, x.pos, x.didok, &x.stops, x.weight, x.modes),
                    (&y.gtfs_id, &y.name, y.pos, y.didok, &y.stops, y.weight, y.modes)
                );
            }
            assert_eq!(a.tt.stops.len(), b.tt.stops.len());
            for (x, y) in a.tt.stops.iter().zip(&b.tt.stops) {
                assert_eq!(
                    (
                        &x.gtfs_id,
                        &x.sloid,
                        x.station,
                        x.pos,
                        &x.label,
                        &x.sectors,
                        x.precision,
                        x.compass,
                        x.access,
                        x.modes
                    ),
                    (
                        &y.gtfs_id,
                        &y.sloid,
                        y.station,
                        y.pos,
                        &y.label,
                        &y.sectors,
                        y.precision,
                        y.compass,
                        y.access,
                        y.modes
                    ),
                );
            }
            assert_eq!(a.tt.patterns.len(), b.tt.patterns.len());
            for (x, y) in a.tt.patterns.iter().zip(&b.tt.patterns) {
                assert_eq!(
                    (x.line, x.stops_off, x.n_stops, x.trips_off, x.n_trips),
                    (y.line, y.stops_off, y.n_stops, y.trips_off, y.n_trips)
                );
            }
            assert_eq!(a.tt.pattern_stops, b.tt.pattern_stops);
            assert_eq!(a.tt.pattern_flags, b.tt.pattern_flags);
            assert_eq!(a.tt.trips.len(), b.tt.trips.len());
            for (x, y) in a.tt.trips.iter().zip(&b.tt.trips) {
                assert_eq!(
                    (x.pattern, x.service, x.headsign, x.short_name, x.headway_s, x.flags),
                    (y.pattern, y.service, y.headsign, y.short_name, y.headway_s, y.flags),
                );
            }
            assert_eq!(a.tt.trip_times, b.tt.trip_times);
            assert_eq!(a.tt.times, b.tt.times);
            assert_eq!(a.tt.strings, b.tt.strings);
            assert_eq!(a.tt.service_bits, b.tt.service_bits);
            assert_eq!(a.tt.stop_pattern_off, b.tt.stop_pattern_off);
            assert_eq!(a.tt.stop_patterns, b.tt.stop_patterns);
            assert_eq!(a.tt.continuations.len(), b.tt.continuations.len());
            assert_eq!(a.tt.official_transfers.len(), b.tt.official_transfers.len());
            for t in 0..a.tt.trips.len() as u32 {
                let id = b.tt.trip_gtfs_id(t);
                assert_eq!(a.tt.trip_gtfs_id(t), id);
                assert_eq!(a.tt.ids.as_ref().unwrap().find(&id), Some(t));
            }
            assert_eq!(a.links.links.len(), b.links.links.len());
            assert!(a.links.links.iter().all(|l| l.snap_edge == u32::MAX));
            assert_eq!(a.links.side_strings, b.links.side_strings);
            assert_eq!((&a.paths.off, &a.paths.edges), (&b.paths.off, &b.paths.edges));
            assert_eq!(
                (
                    &a.shapes.pattern_shape,
                    &a.shapes.shape_off,
                    &a.shapes.shape_hops,
                    &a.shapes.relation,
                    &a.shapes.hop_kind,
                    &a.shapes.hop_m
                ),
                (
                    &b.shapes.pattern_shape,
                    &b.shapes.shape_off,
                    &b.shapes.shape_hops,
                    &b.shapes.relation,
                    &b.shapes.hop_kind,
                    &b.shapes.hop_m
                ),
            );
        }

        #[test]
        fn streaming_unpack_matches_in_memory_read_and_handles_corruption() {
            let folder = std::env::temp_dir().join(format!("kante-base-stream-{}", std::process::id()));
            let _ = std::fs::remove_dir_all(&folder);
            std::fs::create_dir_all(&folder).unwrap();
            let rel = 0x0123_4567_89ab_cdef;
            let bin = sample_base_bin(rel);
            assert_eq!(peek_release(&bin).unwrap(), rel);
            let (own, expected) = super::super::read(&bin).unwrap();
            assert_eq!(own, rel);

            let path = folder.join("base.kept");
            assert!(open(&path, rel, None).unwrap().is_none());

            let checks = FULL_CHECKS.load(Relaxed);
            let actual = open(&path, rel, Some(&bin)).unwrap().unwrap();
            assert_eq!(FULL_CHECKS.load(Relaxed), checks + 1);
            assert_bases_equal(&actual, &expected);
            assert!(
                actual.tt.trips.is_mapped()
                    && actual.tt.patterns.is_mapped()
                    && actual.tt.stop_patterns.is_mapped()
                    && actual.tt.official_transfers.is_mapped()
                    && actual.tt.ids.as_ref().unwrap().is_compact()
                    && actual.tt.ids.as_ref().unwrap().run_start.is_mapped()
                    && actual.links.links.is_mapped()
                    && actual.paths.edges.is_mapped()
                    && actual.shapes.shape_hops.is_mapped()
            );

            // Repeated open in the same process skips full checksum.
            let again = open(&path, rel, None).unwrap().unwrap();
            assert_eq!(FULL_CHECKS.load(Relaxed), checks + 1);
            assert_bases_equal(&again, &expected);

            // `write` + `read` round-trip produces the same compact layout.
            let alt = folder.join("alt.kept");
            write(&alt, rel, &expected).unwrap();
            assert_bases_equal(&read(&alt, rel).unwrap(), &expected);

            // Corrupt `base.bin` and wrong release are rejected without leaving `.part` behind.
            assert!(open(&folder.join("bad.kept"), rel + 1, Some(&bin)).is_err());
            assert!(open(&folder.join("bad.kept"), rel, Some(&bin[..bin.len() / 2])).is_err());

            // Streaming footpaths unpack + corrupt rejection.
            let fp_bin = kante_answer::file::write(rel, |w| put_footpaths(w, &expected.paths)).unwrap();
            let fp_path = folder.join("few.kept");
            let fp = footpaths_from_bin(&fp_path, rel, &fp_bin).unwrap();
            assert!(fp.edges.is_mapped() && fp.off == expected.paths.off && fp.edges == expected.paths.edges);
            assert!(footpaths_from_bin(&folder.join("bad-fp.kept"), rel, &fp_bin[..fp_bin.len() / 2]).is_err());

            std::fs::remove_dir_all(folder).unwrap();
        }
    }
}
