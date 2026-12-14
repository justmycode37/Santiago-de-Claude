//! The `platforms` tile set, format `pf1` (docs/dach/contracts.md "Tiles", docs/dach/tiles.md): every station the
//! timetable's trips call at, whole, in the tile of its own position, with each of its boarding points as the
//! planner has it. The messages are `PlatformTile`, `PlatformStation`, `PlatformEdge` of `kante/proto/kante/v1/engine.proto`
//! (stream T's block), written out here by hand so that this crate does not need the server's generated code; the
//! server's tests decode what this writes with the generated types.

use crate::store::{StoreHead, Writer};
use anyhow::Result;
use kante_core::timetable::{Mode, Precision, StationIdx, StopIdx, Timetable};
use std::path::Path;

pub const KIND: &str = "platforms";
/// The tiles' format and its version: their file extension. A changed message is a new one (`pf2`), which an older
/// app passes over.
pub const FORMAT: &str = "pf1";
/// The set's one zoom: a tile is about 7 km across at 47° N, 5 km at 54° N.
pub const ZOOM: u8 = 12;
/// The store in `data/built`.
pub const FILE: &str = "platforms.tiles";
/// The manifest's name for what [`build`] writes: bumped whenever the store's layout or the tiles' content changes.
pub const SCHEMA: &str = "platform-tiles-v2";

/// One tile: its stations, in the order of their ids. The numbers and types are those of stream H's reader
/// (src/platform-tile.ts) and of `PlatformTile` in engine.proto.
#[derive(Clone, PartialEq, prost::Message)]
pub struct PlatformTile {
    #[prost(message, repeated, tag = "1")]
    pub stations: Vec<PlatformStation>,
}

/// A station, whole.
#[derive(Clone, PartialEq, prost::Message)]
pub struct PlatformStation {
    /// "st:Parentch:1:sloid:7000", "st:de:11000:900003201": as `Place.id`.
    #[prost(string, tag = "1")]
    pub id: String,
    #[prost(string, tag = "2")]
    pub name: String,
    /// Its own position: what it is filed under.
    #[prost(message, optional, tag = "3")]
    pub pos: Option<Coord>,
    /// Every mode of the lines that call there (`Mode`s), as `Place.modes`.
    #[prost(int32, repeated, tag = "4")]
    pub modes: Vec<i32>,
    /// Its boarding points that trips call at, in the order of their ids.
    #[prost(message, repeated, tag = "5")]
    pub edges: Vec<PlatformEdge>,
}

/// A boarding point, as `Quay` has it.
#[derive(Clone, PartialEq, prost::Message)]
pub struct PlatformEdge {
    /// `Quay.id`.
    #[prost(string, tag = "1")]
    pub id: String,
    /// `Quay.sloid`: its id in its country's registry; empty when it has none.
    #[prost(string, tag = "2")]
    pub sloid: String,
    /// "7", "H"; empty when it has no name.
    #[prost(string, tag = "3")]
    pub label: String,
    /// "A-C": the sectors of the platform the train stops in; empty when none.
    #[prost(string, tag = "4")]
    pub sectors: String,
    #[prost(message, optional, tag = "5")]
    pub pos: Option<Coord>,
    /// Degrees clockwise from north, 0 to 359 (whole degrees): the way the vehicles that stop there travel; absent
    /// when not known.
    #[prost(float, optional, tag = "6")]
    pub bearing: Option<f32>,
    /// The floor (0 street level); absent when not known.
    #[prost(float, optional, tag = "7")]
    pub level: Option<f32>,
    /// `QuayPrecision`.
    #[prost(int32, tag = "8")]
    pub precision: i32,
    /// Who placed it: "atlas", "zhv", "feed", "osm", "override"; empty when not recorded.
    #[prost(string, tag = "9")]
    pub source: String,
    /// The modes of the lines that call there (`Mode`s; added by T, H's reader passes over it).
    #[prost(int32, repeated, tag = "10")]
    pub modes: Vec<i32>,
}

/// `Coord`: degrees × 10⁷.
#[derive(Clone, Copy, PartialEq, prost::Message)]
pub struct Coord {
    #[prost(sfixed32, tag = "1")]
    pub lat_e7: i32,
    #[prost(sfixed32, tag = "2")]
    pub lon_e7: i32,
}

/// The API's number of a mode (`Mode` in engine.proto: the engine's plus one).
pub fn mode_number(m: Mode) -> i32 {
    m as i32 + 1
}

/// The modes of a bit set ([`Mode::bit`]), as the API numbers them, in the engine's order.
pub fn mode_numbers(bits: u16) -> Vec<i32> {
    Mode::ALL.iter().filter(|m| bits & m.bit() != 0).map(|&m| mode_number(m)).collect()
}

/// The `QuayPrecision` of a precision.
pub fn precision_number(p: Precision) -> i32 {
    match p {
        Precision::Edge => 1,
        Precision::EdgeAtStation => 2,
        Precision::Station => 3,
    }
}

/// What [`build`] wrote.
#[derive(Clone, Debug)]
pub struct Summary {
    pub head: StoreHead,
    pub stations: u64,
    pub quays: u64,
    /// Stations and boarding points left out: no trip calls there.
    pub idle_stations: u64,
    pub idle_quays: u64,
    /// The largest tile: x, y, bytes as they are.
    pub largest: (u32, u32, usize),
}

/// Whether a trip calls at stop `s`.
fn called(tt: &Timetable, s: StopIdx) -> bool {
    let off = &tt.stop_pattern_off;
    (s as usize + 1) < off.len() && off[s as usize + 1] > off[s as usize]
}

/// Writes the `platforms` set of `tt` to the store at `path`. `level` gives a boarding point's floor where the
/// engine knows it (the links' `level`). Holds one tile at a time besides a sort key per station.
pub fn build(tt: &Timetable, level: &dyn Fn(StopIdx) -> Option<f32>, path: &Path, brotli_quality: u32) -> Result<Summary> {
    let mut idle_quays = 0u64;
    let mut keyed: Vec<(u32, u32, StationIdx)> = Vec::new();
    for (i, st) in tt.stations.iter().enumerate() {
        let stops = tt.station_stops(i as StationIdx);
        let used = stops.iter().filter(|&&s| called(tt, s)).count();
        idle_quays += (stops.len() - used) as u64;
        if used > 0 {
            let (x, y) = crate::tile_of(st.pos.lat, st.pos.lon, ZOOM);
            keyed.push((x, y, i as StationIdx));
        }
    }
    let idle_stations = (tt.stations.len() - keyed.len()) as u64;
    // grid order, then the stations' ids: the same stops give the same bytes whatever their order in the timetable
    keyed.sort_unstable_by(|a, b| (a.0, a.1, tt.station_gtfs_id(a.2)).cmp(&(b.0, b.1, tt.station_gtfs_id(b.2))));
    let mut w = Writer::create(path, KIND, FORMAT, ZOOM)?;
    w.brotli_quality = brotli_quality;
    let (mut stations, mut quays, mut largest) = (0u64, 0u64, (0, 0, 0));
    // made one by one, compressed a batch at a time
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
    Ok(Summary { head, stations, quays, idle_stations, idle_quays, largest })
}

/// A station with the boarding points trips call at.
pub fn station(tt: &Timetable, st: StationIdx, level: &dyn Fn(StopIdx) -> Option<f32>) -> PlatformStation {
    let s = &tt.stations[st as usize];
    let mut used: Vec<StopIdx> = tt.station_stops(st).iter().copied().filter(|&q| called(tt, q)).collect();
    used.sort_by(|&a, &b| tt.stop_gtfs_id(a).cmp(tt.stop_gtfs_id(b)));
    // a station whose boarding points all say 0° has no direction: 0° there is the registry's placeholder (as the
    // Swiss file has it, tools/build_platforms.py)
    let with_bearing: Vec<i16> = used.iter().map(|&q| tt.stops[q as usize].compass).filter(|c| (0..360).contains(c)).collect();
    let placeholder = !with_bearing.is_empty() && with_bearing.iter().all(|&c| c == 0);
    let mut bits = 0u16;
    let edges = used
        .iter()
        .map(|&q| {
            let stop = &tt.stops[q as usize];
            bits |= stop.modes;
            let (id, sloid, sectors) = (tt.stop_gtfs_id(q), tt.stop_sloid(q), tt.stop_sectors(q));
            PlatformEdge {
                id: id.to_string(),
                sloid: sloid.to_string(),
                label: tt.stop_label(q).to_string(),
                sectors: sectors.to_string(),
                pos: Some(Coord { lat_e7: stop.pos.lat, lon_e7: stop.pos.lon }),
                bearing: ((0..360).contains(&stop.compass) && !placeholder).then_some(stop.compass as f32),
                level: level(q),
                precision: precision_number(stop.precision),
                source: tt.stop_source(q).as_str().to_string(),
                modes: mode_numbers(stop.modes),
            }
        })
        .collect();
    PlatformStation {
        id: format!("st:{}", tt.station_gtfs_id(st)),
        name: tt.station_name(st).to_string(),
        pos: Some(Coord { lat_e7: s.pos.lat, lon_e7: s.pos.lon }),
        modes: mode_numbers(bits),
        edges,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::store::Store;
    use kante_core::geo::LatLon;
    use kante_core::timetable::{PosSource, QuayAccess, Station, Stop, StopPattern};
    use prost::Message;

    struct Dir(std::path::PathBuf);
    impl Drop for Dir {
        fn drop(&mut self) {
            let _ = std::fs::remove_dir_all(&self.0);
        }
    }
    fn temp(name: &str) -> Dir {
        let d = std::env::temp_dir().join(format!("kante-ptiles-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&d);
        std::fs::create_dir_all(&d).unwrap();
        Dir(d)
    }

    /// A station: id, name, position, and its boarding points (id, label, position, compass, called at).
    struct St<'a>(&'a str, &'a str, (f64, f64), Vec<(&'a str, &'a str, (f64, f64), i16, bool)>);

    fn timetable(stations: &[St]) -> Timetable {
        let mut tt = Timetable::default();
        let mut off = vec![0u32];
        let mut sources = Vec::new();
        let mut per_station = Vec::new();
        for (i, St(id, name, (lat, lon), stops)) in stations.iter().enumerate() {
            let mut idx = Vec::new();
            for (qid, label, (qlat, qlon), compass, called) in stops {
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
                if *called {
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
        let d = temp("whole");
        let tt = timetable(&swiss());
        let sum = build(&tt, &|q| (q == 0).then_some(-1.0), &d.0.join("p"), 1).unwrap();
        assert_eq!((sum.stations, sum.quays, sum.idle_stations, sum.idle_quays), (2, 3, 1, 2));
        let tiles = read(&d.0.join("p"));
        assert_eq!(tiles.iter().map(|t| (t.0, t.1)).collect::<Vec<_>>(), vec![(2132, 1441), (2145, 1434)]);
        let bern = &tiles[0].2.stations[0];
        assert_eq!((bern.id.as_str(), bern.name.as_str()), ("st:Parentch:1:sloid:7000", "Bern"));
        assert_eq!(bern.modes, vec![mode_number(Mode::Rail), mode_number(Mode::Bus)]);
        // the boarding points trips call at, in the order of their ids; the idle one left out
        let q: Vec<_> = bern.edges.iter().map(|q| (q.id.as_str(), q.label.as_str(), q.bearing, q.level)).collect();
        assert_eq!(q, vec![("ch:1:sloid:7000:3:5", "5", Some(250.0), Some(-1.0)), ("ch:1:sloid:7000:3:6", "6", Some(70.0), None)]);
        let q = &bern.edges[0];
        assert_eq!((q.sloid.as_str(), q.sectors.as_str(), q.precision, q.source.as_str()), ("ch:1:sloid:7000:3:5", "A-C", 1, "atlas"));
        assert_eq!(q.pos, Some(Coord { lat_e7: 469_489_700, lon_e7: 74_380_000 }));
        // all 0°: a placeholder, not north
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
        // the same stops in another order in the timetable: the same set
        let mut rev = swiss();
        rev.reverse();
        for s in &mut rev {
            s.3.reverse();
        }
        let c = build(&timetable(&rev), &|_| None, &d.0.join("c"), 11).unwrap();
        assert_eq!((a.head.hash, a.head.raw_bytes), (c.head.hash, c.head.raw_bytes));
        assert_eq!(std::fs::read(d.0.join("a")).unwrap(), std::fs::read(d.0.join("c")).unwrap());
        // a boarding point moved by a centimetre: another path
        let mut moved = swiss();
        moved[0].3[0].2 .0 += 1e-7;
        let m = build(&timetable(&moved), &|_| None, &d.0.join("m"), 1).unwrap();
        assert_ne!(m.head.hash, b.head.hash);
    }

    #[test]
    fn a_station_on_a_tile_edge() {
        // 8.4375° is the west edge of x = 2144 at zoom 12: a station there is in 2144, one just west in 2143, and
        // their boarding points (one across the edge) stay with them
        let d = temp("edge");
        let tt = timetable(&[
            St("Parentch:1:sloid:1", "On the edge", (47.0, 8.4375), vec![("ch:1:sloid:1:0:1", "1", (47.0, 8.4374), 90, true), ("ch:1:sloid:1:0:2", "2", (47.0, 8.4376), 270, true)]),
            St("Parentch:1:sloid:2", "Just west", (47.0, 8.4374999), vec![("ch:1:sloid:2:0:1", "1", (47.0, 8.4376), 90, true)]),
        ]);
        build(&tt, &|_| None, &d.0.join("p"), 1).unwrap();
        let tiles = read(&d.0.join("p"));
        let at: Vec<_> = tiles.iter().map(|(x, _, t)| (*x, t.stations.iter().map(|s| (s.name.as_str(), s.edges.len())).collect::<Vec<_>>())).collect();
        assert_eq!(at, vec![(2143, vec![("Just west", 1)]), (2144, vec![("On the edge", 2)])]);
        assert_eq!(crate::tile_of(470_000_000, 84_375_000, ZOOM), (2144, tiles[1].1));
    }

    #[test]
    fn empty_tiles_and_an_empty_timetable() {
        let d = temp("empty");
        let sum = build(&Timetable::default(), &|_| None, &d.0.join("p"), 1).unwrap();
        assert_eq!((sum.head.tiles, sum.stations, sum.head.bounds), (0, 0, [0; 4]));
        let s = Store::open(&d.0.join("p")).unwrap();
        assert!(s.is_empty() && s.get(2132, 1442).is_none());
        // a set with tiles: the tiles round them are empty
        build(&timetable(&swiss()), &|_| None, &d.0.join("q"), 1).unwrap();
        let s = Store::open(&d.0.join("q")).unwrap();
        assert!(s.get(2132, 1441).is_some() && s.get(2133, 1441).is_none() && s.get(2132, 1442).is_none());
    }

    #[test]
    fn a_station_with_sixty_boarding_points() {
        let d = temp("sixty");
        let ids: Vec<String> = (0..60).map(|i| format!("ch:1:sloid:9:{}:{i}", i / 10)).collect();
        let labels: Vec<String> = (0..60).map(|i| format!("{}", i + 1)).collect();
        let stops = (0..60).map(|i| (ids[i].as_str(), labels[i].as_str(), (46.9 + i as f64 * 1e-4, 7.4 - i as f64 * 1e-4), (i * 6) as i16, true)).collect();
        build(&timetable(&[St("Parentch:1:sloid:9", "Big", (46.903, 7.397), stops)]), &|_| None, &d.0.join("p"), 1).unwrap();
        let tiles = read(&d.0.join("p"));
        assert_eq!(tiles.len(), 1);
        let st = &tiles[0].2.stations[0];
        assert_eq!(st.edges.len(), 60);
        let mut want = ids.clone();
        want.sort();
        assert_eq!(st.edges.iter().map(|q| q.id.clone()).collect::<Vec<_>>(), want);
        assert!(st.edges.iter().all(|q| q.bearing.is_some_and(|b| (0.0..360.0).contains(&b))));
    }

    #[test]
    fn ids_that_are_not_swiss() {
        let d = temp("de");
        let tt = timetable(&[St(
            "de:11000:900003201",
            "Berlin Hauptbahnhof",
            (52.525592, 13.369545),
            vec![("de:11000:900003201:2:8", "8", (52.5250, 13.3690), 90, true), ("delfi:123456", "", (52.525592, 13.369545), -1, true)],
        )]);
        build(&tt, &|_| None, &d.0.join("p"), 1).unwrap();
        let tiles = read(&d.0.join("p"));
        assert_eq!((tiles[0].0, tiles[0].1), crate::tile_of(525_255_920, 133_695_450, ZOOM));
        let st = &tiles[0].2.stations[0];
        assert_eq!(st.id, "st:de:11000:900003201");
        let q: Vec<_> = st.edges.iter().map(|q| (q.id.as_str(), q.sloid.as_str(), q.precision, q.source.as_str())).collect();
        // a call on the station alone: its point at the station, with the precision that says so, no platform made
        // up; no registry id: empty
        assert_eq!(q, vec![("de:11000:900003201:2:8", "de:11000:900003201:2:8", 1, "zhv"), ("delfi:123456", "", 3, "feed")]);
        assert_eq!(st.edges[1].label, "");
    }

    #[test]
    fn mode_numbers_as_the_api_has_them() {
        let b = |ms: &[Mode]| ms.iter().fold(0u16, |a, m| a | m.bit());
        assert_eq!(mode_numbers(b(&[Mode::Bus, Mode::Rail])), vec![1, 3]);
        assert_eq!(mode_numbers(0), Vec::<i32>::new());
    }
}
