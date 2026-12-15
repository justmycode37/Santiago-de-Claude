//! The `platforms` tile set (`pf1`, zoom 12; `docs/engine-contract.md`, "Platform tiles"): every station
//! called at by trips, whole, in the tile of its own position, with its active boarding points as
//! `PlatformTile` / `PlatformStation` / `PlatformEdge` protobuf messages (`kante_api`).

use crate::store::{StoreHead, Writer};
use anyhow::Result;
use kante_api::{Coord, PlatformEdge, PlatformStation, PlatformTile};
use kante_core::geo::LatLon;
use kante_core::timetable::{Mode, StationIdx, StopIdx, Timetable};
use std::path::Path;

pub const KIND: &str = "platforms";
/// Format version (file extension); bump to `pf2` if the protobuf schema changes incompatibly.
pub const FORMAT: &str = "pf1";
/// Single zoom level (~7 km across at 47° N, ~5 km at 54° N).
pub const ZOOM: u8 = 12;
pub const FILE: &str = "platforms.tiles";
/// Bumped whenever the store layout or tile content changes.
pub const SCHEMA: &str = "platform-tiles-v3";

fn modes(bits: u16) -> Vec<i32> {
    Mode::ALL.iter().filter(|m| bits & m.bit() != 0).map(|m| kante_api::mode(m.as_str()) as i32).collect()
}

fn coord(p: LatLon) -> Coord {
    Coord { lat_e7: p.lat, lon_e7: p.lon }
}

#[derive(Clone, Debug)]
pub struct Summary {
    pub head: StoreHead,
    pub stations: u64,
    pub quays: u64,
    pub idle_stations: u64,
    pub idle_quays: u64,
    pub placeless_stations: u64,
    /// Largest tile as `(x, y, raw_bytes)`.
    pub largest: (u32, u32, usize),
}

fn called(tt: &Timetable, s: StopIdx) -> bool {
    let off = &tt.stop_pattern_off;
    (s as usize + 1) < off.len() && off[s as usize + 1] > off[s as usize]
}

/// Writes the `platforms` tile store for `tt` at `path`, holding one tile (and a small compression batch) at a time.
pub fn build(tt: &Timetable, level: &dyn Fn(StopIdx) -> Option<f32>, path: &Path, brotli_quality: u32) -> Result<Summary> {
    let (mut idle_stations, mut idle_quays, mut placeless_stations) = (0u64, 0u64, 0u64);
    let mut keyed: Vec<(u32, u32, StationIdx)> = Vec::new();
    for (i, st) in tt.stations.iter().enumerate() {
        let stops = tt.station_stops(i as StationIdx);
        let used = stops.iter().filter(|&&s| called(tt, s)).count();
        idle_quays += (stops.len() - used) as u64;
        if used == 0 {
            idle_stations += 1;
        } else if st.pos.is_none() {
            placeless_stations += 1;
        } else {
            let (x, y) = crate::tile_of(st.pos.lat, st.pos.lon, ZOOM);
            keyed.push((x, y, i as StationIdx));
        }
    }
    // Grid order then station GTFS id so output bytes are independent of timetable order.
    keyed.sort_unstable_by(|a, b| (a.0, a.1, tt.station_gtfs_id(a.2)).cmp(&(b.0, b.1, tt.station_gtfs_id(b.2))));
    let mut w = Writer::create(path, KIND, FORMAT, ZOOM)?;
    w.brotli_quality = brotli_quality;
    let (mut stations, mut quays, mut largest) = (0u64, 0u64, (0, 0, 0));
    const BATCH: usize = 256;
    let mut batch: Vec<(u32, u32, Vec<u8>)> = Vec::with_capacity(BATCH);
    for group in keyed.chunk_by(|a, b| (a.0, a.1) == (b.0, b.1)) {
        let tile = PlatformTile { stations: group.iter().map(|&(_, _, st)| station(tt, st, level)).collect() };
        stations += tile.stations.len() as u64;
        quays += tile.stations.iter().map(|s| s.edges.len() as u64).sum::<u64>();
        let bytes = prost::Message::encode_to_vec(&tile);
        if bytes.len() > largest.2 {
            largest = (group[0].0, group[0].1, bytes.len());
        }
        batch.push((group[0].0, group[0].1, bytes));
        if batch.len() == BATCH {
            w.add_batch(&batch)?;
            batch.clear();
        }
    }
    w.add_batch(&batch)?;
    let head = w.finish(vec![("stations".into(), stations), ("quays".into(), quays)])?;
    Ok(Summary { head, stations, quays, idle_stations, idle_quays, placeless_stations, largest })
}

pub fn station(tt: &Timetable, st: StationIdx, level: &dyn Fn(StopIdx) -> Option<f32>) -> PlatformStation {
    let s = &tt.stations[st as usize];
    let mut used: Vec<StopIdx> = tt.station_stops(st).iter().copied().filter(|&q| called(tt, q)).collect();
    used.sort_by(|&a, &b| tt.stop_gtfs_id(a).cmp(tt.stop_gtfs_id(b)));
    // All 0° compass values across a station's stops means placeholder (no direction).
    let with_bearing: Vec<i16> = used.iter().map(|&q| tt.stops[q as usize].compass).filter(|c| (0..360).contains(c)).collect();
    let placeholder = !with_bearing.is_empty() && with_bearing.iter().all(|&c| c == 0);
    let mut bits = 0u16;
    let edges = used
        .iter()
        .map(|&q| {
            let stop = &tt.stops[q as usize];
            bits |= stop.modes;
            PlatformEdge {
                id: tt.stop_gtfs_id(q).to_string(),
                sloid: tt.stop_sloid(q).to_string(),
                label: tt.stop_label(q).to_string(),
                sectors: tt.stop_sectors(q).to_string(),
                pos: Some(coord(stop.pos)),
                bearing: ((0..360).contains(&stop.compass) && !placeholder).then_some(stop.compass as f32),
                level: level(q),
                precision: kante_api::precision(stop.precision.as_str()) as i32,
                source: tt.stop_source(q).as_str().to_string(),
                modes: modes(stop.modes),
            }
        })
        .collect();
    PlatformStation {
        id: format!("st:{}", tt.station_gtfs_id(st)),
        name: tt.station_name(st).to_string(),
        pos: Some(coord(s.pos)),
        modes: modes(bits),
        edges,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::store::{tests::temp, Store};
    use kante_core::timetable::{PosSource, Precision, QuayAccess, Station, Stop, StopPattern};
    use prost::Message;

    struct St<'a>(&'a str, &'a str, (f64, f64), Vec<(&'a str, &'a str, (f64, f64), i16, bool)>);

    fn timetable(stations: &[St]) -> Timetable {
        let mut tt = Timetable::default();
        let mut off = vec![0u32];
        let mut sources = Vec::new();
        let mut per_station = Vec::new();
        for (i, St(id, name, (lat, lon), stops)) in stations.iter().enumerate() {
            let mut idx = Vec::new();
            for (qid, label, (qlat, qlon), compass, is_called) in stops {
                idx.push(tt.stops.len() as u32);
                let gtfs_id = tt.push_meta_str(qid);
                let sloid = tt.push_meta_str(if qid.starts_with("de:") || qid.starts_with("ch:") { qid } else { "" });
                let label_i = tt.push_meta_str(label);
                let sectors = tt.push_meta_str(if label.is_empty() { "" } else { "A-C" });
                tt.stops.push(Stop {
                    gtfs_id,
                    sloid,
                    station: i as u32,
                    pos: LatLon::from_deg(*qlat, *qlon),
                    label: label_i,
                    sectors,
                    precision: if label.is_empty() { Precision::Station } else { Precision::Edge },
                    compass: *compass,
                    access: QuayAccess::Unknown,
                    modes: Mode::Bus.bit() | if label.is_empty() { 0 } else { Mode::Rail.bit() },
                    pad: [0; 2],
                });
                sources.push(if qid.starts_with("de:") {
                    PosSource::ZhvQuay
                } else if qid.starts_with("delfi:") {
                    PosSource::Feed
                } else {
                    PosSource::Atlas
                });
                if *is_called {
                    tt.stop_patterns.push(StopPattern::new(0, 0));
                }
                off.push(tt.stop_patterns.len() as u32);
            }
            let (gtfs_id, name) = (tt.push_meta_str(id), tt.push_meta_str(name));
            tt.stations.push(Station { gtfs_id, name, pos: LatLon::from_deg(*lat, *lon), didok: 0, weight: 0, modes: 0, pad: 0 });
            per_station.push(idx);
        }
        tt.set_station_stops(&per_station);
        tt.stop_pattern_off = off.into();
        tt.stop_source = sources.into();
        tt
    }

    fn swiss() -> Vec<St<'static>> {
        vec![
            St("Parentch:1:sloid:7000", "Bern", (46.948832, 7.439131), vec![
                ("ch:1:sloid:7000:3:5", "5", (46.94897, 7.43800), 250, true),
                ("ch:1:sloid:7000:3:6", "6", (46.94890, 7.43810), 70, true),
                ("ch:1:sloid:7000:9:99", "99", (46.94800, 7.43700), -1, false),
            ]),
            St("Parentch:1:sloid:3000", "Zürich HB", (47.378177, 8.540192), vec![("ch:1:sloid:3000:1:31", "31", (47.3780, 8.5405), 0, true)]),
            St("Parent8500000", "Nowhere", (46.5, 7.0), vec![("8500000", "", (46.5, 7.0), -1, false)]),
        ]
    }

    fn read(path: &Path) -> Vec<(u32, u32, PlatformTile)> {
        let s = Store::open(path).unwrap();
        (0..s.len())
            .map(|i| {
                let (x, y) = s.key(i);
                (x, y, PlatformTile::decode(s.get(x, y).unwrap().raw).unwrap())
            })
            .collect()
    }

    #[test]
    fn stations_whole_in_the_tile_of_their_own_place() {
        let d = temp("plat");
        let tt = timetable(&swiss());
        let sum = build(&tt, &|q| (q == 0).then_some(-1.0), &d.0.join("p"), 1).unwrap();
        assert_eq!((sum.stations, sum.quays, sum.idle_stations, sum.idle_quays, sum.placeless_stations), (2, 3, 1, 2, 0));
        let tiles = read(&d.0.join("p"));
        assert_eq!(tiles.iter().map(|t| (t.0, t.1)).collect::<Vec<_>>(), vec![(2132, 1441), (2145, 1434)]);
        let bern = &tiles[0].2.stations[0];
        assert_eq!((bern.id.as_str(), bern.name.as_str()), ("st:Parentch:1:sloid:7000", "Bern"));
        assert_eq!(bern.modes, vec![kante_api::Mode::Rail as i32, kante_api::Mode::Bus as i32]);
        let q: Vec<_> = bern.edges.iter().map(|q| (q.id.as_str(), q.label.as_str(), q.bearing, q.level)).collect();
        assert_eq!(q, vec![("ch:1:sloid:7000:3:5", "5", Some(250.0), Some(-1.0)), ("ch:1:sloid:7000:3:6", "6", Some(70.0), None)]);
        let q = &bern.edges[0];
        assert_eq!((q.sloid.as_str(), q.sectors.as_str(), q.precision, q.source.as_str()), ("ch:1:sloid:7000:3:5", "A-C", 1, "atlas"));
        assert_eq!(q.pos, Some(Coord { lat_e7: 469_489_700, lon_e7: 74_380_000 }));
        assert_eq!(tiles[1].2.stations[0].edges[0].bearing, None);
    }

    #[test]
    fn two_builds_give_the_same_bytes_and_path() {
        let d = temp("same");
        let tt = timetable(&swiss());
        let a = build(&tt, &|_| None, &d.0.join("a"), 11).unwrap();
        let b = build(&tt, &|_| None, &d.0.join("b"), 11).unwrap();
        assert_eq!(a.head, b.head);
        assert_eq!(std::fs::read(d.0.join("a")).unwrap(), std::fs::read(d.0.join("b")).unwrap());
        let mut rev = swiss();
        rev.reverse();
        for s in &mut rev {
            s.3.reverse();
        }
        let c = build(&timetable(&rev), &|_| None, &d.0.join("c"), 11).unwrap();
        assert_eq!((a.head.hash, a.head.raw_bytes), (c.head.hash, c.head.raw_bytes));
        assert_eq!(std::fs::read(d.0.join("a")).unwrap(), std::fs::read(d.0.join("c")).unwrap());
        let mut moved = swiss();
        moved[0].3[0].2 .0 += 1e-7;
        let m = build(&timetable(&moved), &|_| None, &d.0.join("m"), 1).unwrap();
        assert_ne!(m.head.hash, b.head.hash);
    }

    #[test]
    fn a_station_on_a_tile_edge() {
        let d = temp("edge");
        // Tile edge: 8.4375° is x = 2144 west edge at zoom 12
        let edge_tt = timetable(&[
            St("Parentch:1:sloid:1", "On the edge", (47.0, 8.4375), vec![("ch:1:sloid:1:0:1", "1", (47.0, 8.4374), 90, true), ("ch:1:sloid:1:0:2", "2", (47.0, 8.4376), 270, true)]),
            St("Parentch:1:sloid:2", "Just west", (47.0, 8.4374999), vec![("ch:1:sloid:2:0:1", "1", (47.0, 8.4376), 90, true)]),
        ]);
        build(&edge_tt, &|_| None, &d.0.join("e"), 1).unwrap();
        let et = read(&d.0.join("e"));
        let at: Vec<_> = et.iter().map(|(x, _, t)| (*x, t.stations.iter().map(|s| (s.name.as_str(), s.edges.len())).collect::<Vec<_>>())).collect();
        assert_eq!(at, vec![(2143, vec![("Just west", 1)]), (2144, vec![("On the edge", 2)])]);
        assert_eq!(crate::tile_of(470_000_000, 84_375_000, ZOOM), (2144, et[1].1));
    }

    #[test]
    fn empty_tiles_and_an_empty_timetable() {
        let d = temp("empty");
        let empty = build(&Timetable::default(), &|_| None, &d.0.join("p"), 1).unwrap();
        assert_eq!((empty.head.tiles, empty.stations, empty.head.bounds), (0, 0, [0; 4]));
        let zs = Store::open(&d.0.join("p")).unwrap();
        assert!(zs.is_empty() && zs.get(2132, 1442).is_none());
        build(&timetable(&swiss()), &|_| None, &d.0.join("q"), 1).unwrap();
        let qs = Store::open(&d.0.join("q")).unwrap();
        assert!(qs.get(2132, 1441).is_some() && qs.get(2133, 1441).is_none() && qs.get(2132, 1442).is_none());
    }

    #[test]
    fn a_station_without_a_place_is_left_out() {
        let d = temp("placeless");
        let mut pl = timetable(&swiss());
        let all = build(&pl, &|_| None, &d.0.join("a"), 1).unwrap();
        pl.stations[1].pos = LatLon::NONE;
        let ps = build(&pl, &|_| None, &d.0.join("pl"), 1).unwrap();
        assert_eq!((ps.stations, ps.quays, ps.idle_stations, ps.placeless_stations), (1, 2, 1, 1));
        let ptiles = read(&d.0.join("pl"));
        assert_eq!(ptiles.iter().map(|t| (t.0, t.1, t.2.stations[0].name.as_str())).collect::<Vec<_>>(), vec![(2132, 1441, "Bern")]);
        let bb = crate::tile_box(ZOOM, 2132, 1441);
        assert_eq!(ps.head.bounds, [(bb[0] * 1e7).floor(), (bb[1] * 1e7).floor(), (bb[2] * 1e7).ceil(), (bb[3] * 1e7).ceil()].map(|v| v as i32));
        assert!(all.head.bounds != ps.head.bounds && all.placeless_stations == 0);
    }

    #[test]
    fn a_station_with_sixty_boarding_points() {
        let d = temp("sixty");
        let ids: Vec<String> = (0..60).map(|i| format!("ch:1:sloid:9:{}:{i}", i / 10)).collect();
        let labels: Vec<String> = (0..60).map(|i| format!("{}", i + 1)).collect();
        let stops = (0..60).map(|i| (ids[i].as_str(), labels[i].as_str(), (46.9 + i as f64 * 1e-4, 7.4 - i as f64 * 1e-4), (i * 6) as i16, true)).collect();
        build(&timetable(&[St("Parentch:1:sloid:9", "Big", (46.903, 7.397), stops)]), &|_| None, &d.0.join("big"), 1).unwrap();
        let big_tiles = read(&d.0.join("big"));
        assert_eq!(big_tiles.len(), 1);
        let big = &big_tiles[0].2.stations[0];
        assert_eq!(big.edges.len(), 60);
        let mut want = ids.clone();
        want.sort();
        assert_eq!(big.edges.iter().map(|q| q.id.clone()).collect::<Vec<_>>(), want);
        assert!(big.edges.iter().all(|q| q.bearing.is_some_and(|b| (0.0..360.0).contains(&b))));
    }

    #[test]
    fn ids_that_are_not_swiss() {
        let d = temp("nonch");
        let de = timetable(&[St("de:11000:900003201", "Berlin Hauptbahnhof", (52.525592, 13.369545), vec![
            ("de:11000:900003201:2:8", "8", (52.5250, 13.3690), 90, true),
            ("delfi:123456", "", (52.525592, 13.369545), -1, true),
        ])]);
        build(&de, &|_| None, &d.0.join("de"), 1).unwrap();
        let dt = read(&d.0.join("de"));
        assert_eq!((dt[0].0, dt[0].1), crate::tile_of(525_255_920, 133_695_450, ZOOM));
        let st = &dt[0].2.stations[0];
        assert_eq!(st.id, "st:de:11000:900003201");
        let dq: Vec<_> = st.edges.iter().map(|q| (q.id.as_str(), q.sloid.as_str(), q.precision, q.source.as_str())).collect();
        assert_eq!(dq, vec![("de:11000:900003201:2:8", "de:11000:900003201:2:8", 1, "zhv"), ("delfi:123456", "", 3, "feed")]);
        assert_eq!(st.edges[1].label, "");
    }

    #[test]
    fn modes_as_the_api_has_them() {
        assert_eq!(modes(Mode::Bus.bit() | Mode::Rail.bit()), vec![kante_api::Mode::Rail as i32, kante_api::Mode::Bus as i32]);
        assert_eq!(modes(0), Vec::<i32>::new());
        assert_eq!(Mode::ALL.map(|m| modes(m.bit())[0]), [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11]);
    }
}
