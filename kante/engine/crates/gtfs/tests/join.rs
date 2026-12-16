//! Two small hand-written feeds, a Swiss one and a German one, that share stations and journeys: every rule of
//! the join (kante/docs/JOIN.md) on a case small enough to read.
//!
//! The Swiss feed runs to Singen and Radolfzell; the German one has the same stations under its own ids, the same
//! trains under its own trip ids, and a bus the Swiss feed has too.

use kante_core::time::parse_date;
use kante_core::*;
use kante_gtfs::{import_feeds, verify, FeedInput, FeedKind, Imported, Limits, LIMITS};
use std::io::Write;
use std::path::{Path, PathBuf};
use std::sync::OnceLock;

fn q(rows: &[&[&str]], cols: usize) -> String {
    rows.iter().map(|r| (0..cols.max(r.len())).map(|i| format!("\"{}\"", r.get(i).copied().unwrap_or("").replace('"', "\"\""))).collect::<Vec<_>>().join(",") + "\r\n").collect()
}

/// Concise declarative GTFS fixture builder: combines `trips.txt` and `stop_times.txt` per trip and writes a zip.
struct MiniFeed { files: Vec<(&'static str, String)>, stop_cols: usize }

impl MiniFeed {
    fn new(id: &str, ver: &str, ag: (&str, &str, &str), rhead: &str, routes: &[&[&str]], shead: &str, end: &str, wk: bool) -> Self {
        let mut cal = "service_id,monday,tuesday,wednesday,thursday,friday,saturday,sunday,start_date,end_date\r\n".to_string()
            + &q(&[&["DAILY", "1", "1", "1", "1", "1", "1", "1", "20260101", end]], 0);
        if wk { cal += &q(&[&["WK", "1", "1", "1", "1", "1", "0", "0", "20260101", end]], 0); }
        Self {
            stop_cols: shead.bytes().filter(|&b| b == b',').count() + 1,
            files: vec![
                ("agency.txt", "agency_id,agency_name,agency_url,agency_timezone\r\n".to_string() + &q(&[&[ag.0, ag.1, "", ag.2]], 0)),
                ("routes.txt", rhead.to_string() + &q(routes, 0)), ("stops.txt", shead.to_string()), ("calendar.txt", cal),
                ("trips.txt", "route_id,service_id,trip_id,trip_headsign,trip_short_name,block_id\r\n".into()),
                ("stop_times.txt", "trip_id,arrival_time,departure_time,stop_id,stop_sequence\r\n".into()),
                ("feed_info.txt", "feed_publisher_name,feed_publisher_url,feed_lang,feed_start_date,feed_end_date,feed_version\r\n".to_string() + &q(&[&[id, "", "DE", "20260101", end, ver]], 0)),
            ],
        }
    }
    fn file(&mut self, name: &str) -> &mut String { &mut self.files.iter_mut().find(|f| f.0 == name).unwrap().1 }
    fn replace(mut self, file: &str, from: &str, to: &str) -> Self { let f = self.file(file); *f = f.replace(from, to); self }
    fn add_file(mut self, name: &'static str, head: &str, rows: &[&[&str]]) -> Self { self.files.push((name, head.to_string() + &q(rows, 0))); self }
    fn stops(mut self, rows: &[&[&str]]) -> Self { let c = self.stop_cols; self.file("stops.txt").push_str(&q(rows, c)); self }
    /// Append Swiss parent+quay pairs; `coords` is `"lat,lon[/clat,clon]"`, `sp` is `""` (abroad) or `"sloid[|plat]"`.
    fn ch_stops(mut self, specs: &[(&str, &str, &str, &str)]) -> Self {
        let out = self.file("stops.txt");
        for &(didok, name, coords, sp) in specs {
            let (p, c) = coords.split_once('/').unwrap_or((coords, coords));
            let ((lat, lon), (clat, clon), parent, (sloid, plat)) = (p.split_once(',').unwrap(), c.split_once(',').unwrap(), format!("Parent{didok}"), sp.split_once('|').unwrap_or((sp, "")));
            let (op, ch, oc) = if sloid.is_empty() { (String::new(), didok.into(), String::new()) } else {
                let full = format!("ch:1:sloid:{sloid}");
                (format!("ch:1:sloid:{}", sloid.split(':').next().unwrap()), full.clone(), full)
            };
            out.push_str(&q(&[&[&parent, name, lat, lon, "1", "", "", &op, didok], &[&ch, name, clat, clon, "", &parent, plat, &oc, didok]], 0));
        }
        self
    }
    /// Add trips and calls (`id` may be `"id/block"`; calls are `"HH:MM[-HH:MM]@stop, ..."`, `@s:` expands to `ch:1:sloid:`).
    fn trips(mut self, list: &[(&str, &str, &str, &str, &str)]) -> Self {
        for &(route, svc, id_blk, short, calls) in list {
            let (id, block) = id_blk.split_once('/').unwrap_or((id_blk, ""));
            self.file("trips.txt").push_str(&q(&[&[route, svc, id, "", short, block]], 0));
            let st = self.file("stop_times.txt");
            for (i, item) in calls.split(", ").enumerate() {
                let (times, stop) = item.split_once('@').unwrap();
                let (a, d) = times.split_once('-').unwrap_or((times, times));
                let stop = stop.strip_prefix("s:").map(|s| format!("ch:1:sloid:{s}")).unwrap_or_else(|| stop.into());
                st.push_str(&q(&[&[id, &format!("{a}:00"), &format!("{d}:00"), &stop, &(i + 1).to_string()]], 0));
            }
        }
        self
    }
    fn write_zip(&self, path: &Path) {
        let mut w = zip::ZipWriter::new(std::fs::File::create(path).unwrap());
        let opts = zip::write::SimpleFileOptions::default().compression_method(zip::CompressionMethod::Deflated);
        for (name, body) in &self.files {
            w.start_file(*name, opts).unwrap();
            w.write_all(body.as_bytes()).unwrap();
        }
        w.finish().unwrap();
    }
}

const CH_STOPS: &str = "stop_id,stop_name,stop_lat,stop_lon,location_type,parent_station,platform_code,original_stop_id,didok\r\n";
const DE_STOPS: &str = "stop_id,stop_name,stop_lat,stop_lon,location_type,parent_station,platform_code\r\n";
const ROUTES_PLAIN: &str = "route_id,agency_id,route_short_name,route_long_name,route_type\r\n";
/// Monday, Saturday, and the Wednesday the Swiss feed's trains do not run.
const MON: &str = "2026-01-05";
const SAT: &str = "2026-01-10";
const WED: &str = "2026-01-14";

struct TempDir(PathBuf);
impl Drop for TempDir { fn drop(&mut self) { let _ = std::fs::remove_dir_all(&self.0); } }
fn tmp(name: &str) -> TempDir {
    let d = std::env::temp_dir().join(format!("kante-gtfs-join-{name}-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&d);
    std::fs::create_dir_all(&d).unwrap();
    TempDir(d)
}

/// The Swiss feed: January and February 2026.
fn swiss() -> MiniFeed {
    MiniFeed::new("ch", "ch-test", ("11", "SBB", "Europe/Zurich"), "route_id,agency_id,route_short_name,route_long_name,route_desc,route_type\r\n",
        &[&["IC", "11", "IC", "", "IC", "102"], &["S6", "11", "S6", "", "S", "109"], &["B33", "11", "33", "", "B", "700"]], CH_STOPS, "20260228", true)
        .ch_stops(&[
            ("8503000", "Zürich HB", "47.3780,8.5400/47.3781,8.5401", "3000:1:7|7"), ("8503424", "Schaffhausen", "47.6980,8.6330/47.6981,8.6331", "3424:1:2|2"),
            // abroad: the station and nothing more; then the bus
            ("8014281", "Singen (Hohentwiel)", "47.7585,8.8400", ""), ("8014300", "Radolfzell", "47.7350,8.9690", ""),
            ("8590100", "Schaffhausen, Bushof", "47.6975,8.6320", "90100:0:1|A"), ("8090201", "Bietingen, Zoll", "47.7300,8.7200", ""), ("8090202", "Singen, Busbahnhof", "47.7590,8.8410", ""),
        ])
        .trips(&[
            ("IC", "DAILY", "c480", "480", "08:00@s:3000:1:7, 08:38-08:40@s:3424:1:2, 08:55@8014281"), ("S6", "DAILY", "c600", "600", "10:00@8014281, 10:10@8014300"),
            ("IC", "DAILY", "c800", "800", "12:00@s:3000:1:7, 12:38-12:40@s:3424:1:2, 12:55-12:56@8014281, 13:05@8014300"),
            ("B33", "WK", "cbus", "", "09:00@s:90100:0:1, 09:20@8090201, 09:35@8090202"),
        ])
        .add_file("calendar_dates.txt", "service_id,date,exception_type\r\n", &[&["DAILY", "20260114", "2"]]) // Wednesday without Swiss trains
}

/// The German feed: January 2026 only.
fn german() -> MiniFeed {
    MiniFeed::new("delfi", "de-test", ("DB-x", "DB Fernverkehr", "Europe/Berlin"), "route_id,agency_id,route_short_name,route_long_name,route_type,route_color,route_text_color\r\n",
        &[&["IC", "DB-x", "IC 87", "", "102", "EC0016", "ffffff"], &["S6", "DB-x", "S6", "", "109", "FFFFFF", "000000"], &["B33", "DB-x", "33", "", "3", "", ""]],
        "stop_id,stop_name,stop_lat,stop_lon,location_type,parent_station,platform_code,level_id\r\n", "20260131", true)
        .stops(&[
            &["ch:1:sloid:3424", "Schaffhausen", "47.6980", "8.6330"], &["de:08335:1000", "Singen (Hohentwiel)", "47.7588", "8.8405", "1"],
            &["de:08335:1000:1:3", "Singen (Hohentwiel)", "47.7589", "8.8406", "", "de:08335:1000", "3"], &["de:08335:2000:1:1", "Radolfzell", "47.7352", "8.9692", "", "", "1", "E"],
            &["de:08335:6554:1:2", "Konstanz", "47.6590", "9.1770", "", "", "2"], &["de:08111:6115:1:9", "Stuttgart Hbf", "48.7840", "9.1820", "", "", "9", "U1"],
            &["ch:1:sloid:90100", "Schaffhausen, Bushof", "47.6975", "8.6320"],
            // 40 m from "Bietingen, Zoll" under another name; Singen Busbahnhof; an entrance of no station
            &["de:08335:5001", "Bietingen Zollamt", "47.7303", "8.7203"], &["de:08335:5002", "Singen, Busbahnhof", "47.7591", "8.8411"], &["000010124205", "Singen (Hohentwiel)", "47.7587", "8.8404", "2", "", "", "E"],
        ])
        .trips(&[
            // 480 extends to Stuttgart; 600 continues past Radolfzell; 800 shares only the middle; bus 1 min off
            ("IC", "WK", "d480", "IC 480", "08:40@s:3424, 08:55-08:58@de:08335:1000:1:3, 10:30@de:08111:6115:1:9"),
            ("S6", "DAILY", "d600", "600", "10:00@de:08335:1000:1:3, 10:10-10:11@de:08335:2000:1:1, 10:30@de:08335:6554:1:2"),
            ("IC", "DAILY", "d800", "00800", "12:00@de:08335:6554:1:2, 12:38-12:40@s:3424, 12:55-12:56@de:08335:1000:1:3, 14:30@de:08111:6115:1:9"),
            ("B33", "DAILY", "dbus", "", "09:00@s:90100, 09:21@de:08335:5001, 09:28@de:08111:6115:1:9, 09:30@000010124205, 09:36@de:08335:5002"),
        ])
        .add_file("levels.txt", "level_id,level_index\r\n", &[&["U1", "-1"], &["E", "0"], &["Z", "0.5"]])
}

/// EC 197 as the Swiss feed has it (Zürich to Bregenz without St. Margrethen) and a bus from St. Gallen, Bahnhof.
fn swiss_ec() -> MiniFeed {
    MiniFeed::new("ch", "ch", ("11", "11", "Europe/Zurich"), ROUTES_PLAIN,
        &[&["EC", "11", "EC", "", "102"], &["S5", "11", "S5", "", "109"], &["B151", "11", "151", "", "700"]], CH_STOPS, "20260131", false)
        .ch_stops(&[
            ("8503000", "Zürich HB", "47.3780,8.5400/47.3781,8.5401", "3000:1:7|7"), ("8506302", "St. Gallen", "47.4233,9.3695/47.4233,9.3696", "6302:1:2|2"),
            ("8102301", "Bregenz", "47.5030,9.7400", ""), ("8003693", "Lindau Reutin (D)", "47.5531,9.7042", ""),
            // the bus stop in front of the station: a station of its own, 90 m from the trains'
            ("8589001", "St. Gallen, Bahnhof", "47.4226,9.3701", "89001:0:1|A"), ("8589002", "Xdorf", "47.4400,9.4000", "89002:0:1"), ("8589003", "Ydorf", "47.4500,9.4300", "89003:0:1"),
        ])
        .trips(&[
            ("EC", "DAILY", "c197", "197", "17:32@s:3000:1:7, 18:30-18:32@s:6302:1:2, 18:58@8102301"), ("S5", "DAILY", "c5", "5", "07:00@s:6302:1:2, 07:40@8003693"),
            ("B151", "DAILY", "cbus", "", "09:00@s:89001:0:1, 09:10@s:89002:0:1, 09:20@s:89003:0:1"),
        ])
}

/// … and as DELFI has it: Zürich–St. Margrethen, St. Margrethen–Lindau (twice, one with platform), Lindau–München;
/// its bus leaves from St. Gallen station itself.
fn german_ec() -> MiniFeed {
    MiniFeed::new("delfi", "delfi", ("DB-x", "DB-x", "Europe/Zurich"), ROUTES_PLAIN, &[&["EC", "DB-x", "EC", "", "102"], &["B151", "DB-x", "151", "", "3"]], DE_STOPS, "20260131", false)
        .stops(&[
            &["ch:1:sloid:3000", "Zürich HB", "47.3780", "8.5400"], &["ch:1:sloid:6302", "St. Gallen", "47.4233", "9.3695"],
            &["ch:1:sloid:6400", "St. Margrethen SG", "47.4531", "9.6381"], &["at:48:100", "Bregenz", "47.5031", "9.7401"],
            &["de:09776:1", "Lindau-Reutin", "47.5529", "9.7040", "1"], &["de:09776:1:1:3", "Lindau-Reutin", "47.5529", "9.7041", "", "de:09776:1", "3"],
            &["de:09162:6:1:11", "München Hbf", "48.1402", "11.5586", "", "", "11"],
            &["de:08999:2", "Xdorf", "47.4401", "9.4001"], &["de:08999:3", "Ydorf", "47.4501", "9.4301"], &["de:08999:4", "Zdorf", "47.4600", "9.4600"],
        ])
        .trips(&[
            ("EC", "DAILY", "dA", "EC 197", "17:32@s:3000, 18:30-18:32@s:6302, 18:50@s:6400"), ("EC", "DAILY", "dB1", "000197", "18:50@s:6400, 18:58-19:02@at:48:100, 19:08@de:09776:1"),
            ("EC", "DAILY", "dB2", "197", "18:50@s:6400, 18:58-19:02@at:48:100, 19:08@de:09776:1:1:3"), ("EC", "DAILY", "dC", "197", "19:10@de:09776:1:1:3, 21:05@de:09162:6:1:11"),
            ("B151", "DAILY", "dbus", "", "09:00@s:6302, 09:10@de:08999:2, 09:20@de:08999:3, 09:30@de:08999:4"),
        ])
}

fn feed_input(dir: &Path, id: &str, c: &str, feed: &MiniFeed, kind: FeedKind) -> FeedInput {
    let zip = dir.join(format!("{id}.zip"));
    feed.write_zip(&zip);
    FeedInput {
        id: id.into(), name: id.into(), countries: vec![c.into()], timezone: "Europe/Zurich".into(), credit: String::new(),
        zip, kind, registries: Vec::new(), min_headway_s: 300, infer_continuations: kind == FeedKind::Ifopt, colours: Vec::new(),
    }
}

fn run_join(name: &str, ch: &MiniFeed, de: &MiniFeed, today: Option<&str>, zhv: Option<&str>) -> (Imported, Timetable) {
    let dir = tmp(name);
    let mut inputs = vec![feed_input(&dir.0, "ch", "ch", ch, FeedKind::Swiss), feed_input(&dir.0, "delfi", "de", de, FeedKind::Ifopt)];
    if let Some(csv) = zhv {
        let p = dir.0.join("zhv.csv");
        std::fs::write(&p, csv).unwrap();
        inputs[1].registries.push(kante_gtfs::RegistryInput { id: "zhv".into(), format: "zhv".into(), path: p });
    }
    let (alone, imp) = (import_feeds(&inputs[..1], None).unwrap().timetable, import_feeds(&inputs, today.map(|d| parse_date(d).unwrap())).unwrap());
    verify(&imp.timetable).unwrap();
    (imp, alone)
}

/// A feed imported alone, under the region table's word on inferred continuations.
fn alone_of(name: &str, de: &MiniFeed) -> Imported {
    let dir = tmp(name);
    let input = feed_input(&dir.0, "delfi", "de", de, FeedKind::Ifopt);
    assert!(input.infer_continuations);
    let imp = import_feeds(&[input], None).unwrap();
    verify(&imp.timetable).unwrap();
    imp
}

fn base() -> &'static (Imported, Timetable) { static C: OnceLock<(Imported, Timetable)> = OnceLock::new(); C.get_or_init(|| run_join("base", &swiss(), &german(), None, None)) }
fn base_ec() -> &'static Imported { static C: OnceLock<Imported> = OnceLock::new(); C.get_or_init(|| run_join("base-ec", &swiss_ec(), &german_ec(), None, None).0) }
fn hm(h: i32, m: i32) -> i32 { h * 3600 + m * 60 }

/// Concise query helpers over a built `Timetable`.
struct View<'a>(&'a Timetable);
impl<'a> View<'a> {
    fn trip(&self, id: &str) -> TripIdx {
        (0..self.0.trips.len() as u32).find(|&t| self.0.trip_gtfs_id(t) == id)
            .unwrap_or_else(|| panic!("no trip {id}: {:?}", (0..self.0.trips.len() as u32).map(|t| self.0.trip_gtfs_id(t)).collect::<Vec<_>>()))
    }
    fn no_trip(&self, id: &str) -> bool { (0..self.0.trips.len() as u32).all(|t| self.0.trip_gtfs_id(t) != id) }
    fn calls(&self, t: TripIdx) -> Vec<&'a str> { self.0.pattern_stops(self.0.trips[t as usize].pattern).iter().map(|&s| self.0.station_name(self.0.stops[s as usize].station)).collect() }
    fn times(&self, t: TripIdx) -> Vec<i32> { self.0.trip_times(t).to_vec() }
    fn runs(&self, t: TripIdx, date: &str) -> bool { self.0.trip_active(t, parse_date(date).unwrap()) }
    fn days(&self, t: TripIdx) -> [bool; 3] { [self.runs(t, MON), self.runs(t, SAT), self.runs(t, WED)] }
    fn on(&self, date: &str) -> Vec<&'a str> { let mut v: Vec<_> = (0..self.0.trips.len() as u32).filter(|&t| self.runs(t, date)).map(|t| self.0.trip_gtfs_id(t)).collect(); v.sort(); v }
    fn station(&self, name: &str) -> (StationIdx, &'a Station) {
        let found: Vec<usize> = (0..self.0.stations.len()).filter(|&i| self.0.station_name(i as StationIdx) == name).collect();
        assert_eq!(found.len(), 1, "stations named {name}: {:?}", (0..self.0.stations.len() as u32).map(|i| self.0.station_name(i)).collect::<Vec<_>>());
        (found[0] as StationIdx, &self.0.stations[found[0]])
    }
    fn aliases(&self, t: TripIdx) -> Vec<(&'a str, u16, u16)> { self.0.aliases_of_trip(t).iter().map(|a| (self.0.str(a.id), a.from, a.to)).collect() }
    fn next_on(&self, t: TripIdx, date: &str) -> Vec<&'a str> { let mut v: Vec<_> = self.0.continuations_from(t).iter().filter(|x| self.0.service_active(x.service, parse_date(date).unwrap())).map(|x| self.0.trip_gtfs_id(x.to)).collect(); v.sort(); v }
    fn alt_names(&self, st: StationIdx) -> Vec<(&'a str, u8, u8)> { self.0.station_alt_names(st).iter().map(|n| (self.0.str(n.name), n.feed, n.kind)).collect() }
    fn stop_idx(&self, id: &str) -> StopIdx { (0..self.0.stops.len() as u32).find(|&s| self.0.stop_gtfs_id(s) == id).expect(id) }
    fn pat_label(&self, t: TripIdx, pos: usize) -> &'a str { self.0.stop_label(self.0.pattern_stops(self.0.trips[t as usize].pattern)[pos]) }
}

#[test]
fn the_swiss_feed_stays_as_it_is() {
    let (imp, alone) = base();
    let (tt, v, va) = (&imp.timetable, View(&imp.timetable), View(alone));
    // its stations, stops, patterns and trips are the first ones, in the same order, under the same ids
    assert!(tt.stations.len() > alone.stations.len() && tt.trips.len() > alone.trips.len());
    for (i, s) in alone.stations.iter().enumerate() { let u = i as u32; assert_eq!((tt.stations[i].didok, &tt.station_stops(u)[..alone.station_stops(u).len()]), (s.didok, alone.station_stops(u)), "station {u}"); }
    for (i, s) in alone.stops.iter().enumerate() { let n = i as u32; assert_eq!((tt.stop_gtfs_id(n), tt.stops[i].station, tt.stop_label(n)), (alone.stop_gtfs_id(n), s.station, alone.stop_label(n)), "stop {i}"); }
    for p in 0..alone.patterns.len() as u32 { let (a, b) = (&tt.patterns[p as usize], &alone.patterns[p as usize]); assert_eq!((tt.pattern_stops(p), a.trips_off, a.n_trips), (alone.pattern_stops(p), b.trips_off, b.n_trips), "pattern {p}"); }
    for t in 0..alone.trips.len() as u32 { assert_eq!((tt.trip_gtfs_id(t), v.times(t), v.calls(t).len(), tt.trip_feed(t), v.days(t)), (alone.trip_gtfs_id(t), va.times(t), va.calls(t).len(), 0, va.days(t))); }
    assert_eq!((tt.feeds.iter().map(|f| f.id.as_str()).collect::<Vec<_>>(), &tt.feeds[1].countries), (vec!["ch", "delfi"], &vec!["de".into()]));
    // a feed alone has no feed table to speak of and no join
    assert!(alone.trip_aliases.is_empty() && alone.station_aliases.is_empty() && alone.line_colors.is_empty() && alone.stop_levels.is_empty());
    assert!(alone.station_names.is_empty() && alone.station_towns.is_empty() && alone.call_stops.is_empty() && alone.stop_change_secs.is_empty());
}

#[test]
fn stations_are_joined_by_key_name_and_calls() {
    let (imp, alone) = base();
    let (tt, v, va) = (&imp.timetable, View(&imp.timetable), View(alone));
    // key: Schaffhausen stays Swiss; name: Singen joins at Swiss idx, Germany's record, Swiss id aliases it
    let ((sh, sh_s), (singen, si_s)) = (v.station("Schaffhausen"), v.station("Singen (Hohentwiel)"));
    assert_eq!((sh_s.didok, tt.station_gtfs_id(sh), tt.station_key(sh), tt.station_feed(sh)), (8503424, "Parent8503424", "ch:1:sloid:3424", 0));
    assert_eq!((singen, tt.station_gtfs_id(singen), tt.station_key(singen), tt.station_country(singen), tt.station_feed(singen)), (va.station("Singen (Hohentwiel)").0, "de:08335:1000", "de:08335:1000", "de", 1));
    assert_eq!(si_s.didok, 8014281, "the number only the Swiss feed gives stays");
    assert_eq!(tt.aliases_of_station(singen).iter().map(|a| (tt.str(a.id), a.feed)).collect::<Vec<_>>(), [("Parent8014281", 0)]);
    let stops: Vec<_> = tt.station_stops(singen).iter().map(|&p| (tt.stop_gtfs_id(p), tt.stop_label(p), tt.stops[p as usize].precision)).collect();
    assert!(stops.contains(&("8014281", "", Precision::Station)) && stops.contains(&("de:08335:1000:1:3", "3", Precision::Edge)), "{stops:?}");
    // calls: "Bietingen, Zoll" and "Bietingen Zollamt" at the same minute, 40 m apart; Swiss name stays as alt name
    assert!((0..tt.stations.len() as u32).all(|s| tt.station_name(s) != "Bietingen, Zoll"));
    let (b, bs) = v.station("Bietingen Zollamt");
    assert_eq!((b, bs.didok, v.alt_names(b)), (va.station("Bietingen, Zoll").0, 8090201, vec![("Bietingen, Zoll", 0, NAME_OTHER_FEED)]));
    assert!(v.alt_names(sh).is_empty() && v.alt_names(singen).is_empty() && tt.station_towns.is_empty(), "no registry, no towns");
    // station-wide change times (300 s rail, 180 s other); platforms & Switzerland use footpaths (0)
    for (id, want) in [("8014281", 300), ("de:08335:5001", 180), ("de:08335:1000:1:3", 0), ("ch:1:sloid:3424:1:2", 0)] { assert_eq!(tt.stop_change_secs(v.stop_idx(id)), want, "{id}"); }
    assert_eq!(tt.stop_change_secs.len(), tt.stops.len());
    assert!(v.station("Stuttgart Hbf").0 as usize >= alone.stations.len());
    assert_eq!((imp.join.feeds[1].joined, imp.join.feeds[1].stations, imp.join.unjoined_busy), ([2, 0, 3, 1], 2, 0), "by key/override/name/calls; Konstanz & Stuttgart");
}

/// Base join matrix: cut trains (IC 480), Swiss trips winning in Germany (S6 600), days one feed runs (Wed/Feb),
/// bus pair without numbers + impossible/entrance calls + line colours & stop levels, and middle-only overlaps (IC 800).
#[test]
fn base_trips_cuts_days_bus_and_middle() {
    let imp = &base().0;
    let (tt, v, w) = (&imp.timetable, View(&imp.timetable), TripAlias::WHOLE);
    for (id, calls, days, aliases, next_mon, next_sat) in [
        ("c480", &["Zürich HB", "Schaffhausen", "Singen (Hohentwiel)"][..], [true, true, false], &[("d480", 1, w)][..], &["delfi:d480#1-2"][..], &[][..]),
        ("delfi:d480#1-2", &["Singen (Hohentwiel)", "Stuttgart Hbf"], [true, false, false], &[("d480", 0, w)], &[], &[]),
        ("delfi:d480", &["Schaffhausen", "Singen (Hohentwiel)", "Stuttgart Hbf"], [false, false, true], &[], &[], &[]),
        ("c600", &["Singen (Hohentwiel)", "Radolfzell"], [true, true, false], &[("d600", 0, w)], &["delfi:d600#1-2"], &["delfi:d600#1-2"]),
        ("delfi:d600#1-2", &["Radolfzell", "Konstanz"], [true, true, false], &[("d600", 0, w)], &[], &[]),
        ("c800", &["Zürich HB", "Schaffhausen", "Singen (Hohentwiel)", "Radolfzell"], [true, true, false], &[], &[], &[]),
        ("delfi:d800", &["Konstanz", "Schaffhausen", "Singen (Hohentwiel)", "Stuttgart Hbf"], [true, true, true], &[], &[], &[]),
        ("cbus", &["Schaffhausen, Bushof", "Bietingen Zollamt", "Singen, Busbahnhof"], [true, false, true], &[("dbus", 0, w)], &[], &[]),
        ("delfi:dbus", &["Schaffhausen, Bushof", "Bietingen Zollamt", "Singen, Busbahnhof"], [false, true, false], &[], &[], &[]),
    ] {
        let t = v.trip(id);
        assert_eq!((v.calls(t), v.days(t), v.aliases(t), v.next_on(t, MON), v.next_on(t, SAT)), (calls.to_vec(), days, aliases.to_vec(), next_mon.to_vec(), next_sat.to_vec()), "{id}");
    }
    // piece metadata & exact times (never mixed across feeds); Swiss S6 600 replaces Germany's first leg
    let (p480, w480, p600, dbus) = (v.trip("delfi:d480#1-2"), v.trip("delfi:d480"), v.trip("delfi:d600#1-2"), v.trip("delfi:dbus"));
    assert!(v.no_trip("delfi:d600#0-1"));
    assert_eq!((tt.trip_feed(p480), tt.trip_raw_id(p480), tt.trips[p480 as usize].flags & TRIP_PIECE, tt.trips[w480 as usize].flags & TRIP_PIECE, v.pat_label(p480, 0)), (1, "d480", TRIP_PIECE, 0, "3"));
    assert_eq!((v.times(p480), v.times(p600)), (vec![hm(8, 55), hm(8, 58), hm(10, 30), hm(10, 30)], vec![hm(10, 10), hm(10, 11), hm(10, 30), hm(10, 30)]));
    assert_eq!(v.times(dbus), [hm(9, 0), hm(9, 0), hm(9, 21), hm(9, 21), hm(9, 36), hm(9, 36)], "times are one feed's, never mixed");
    for (date, want) in [
        (MON, &["c480", "c600", "c800", "cbus", "delfi:d480#1-2", "delfi:d600#1-2", "delfi:d800"][..]),
        (SAT, &["c480", "c600", "c800", "delfi:d600#1-2", "delfi:d800", "delfi:dbus"]),
        (WED, &["cbus", "delfi:d480", "delfi:d600", "delfi:d800"]), ("2026-02-03", &["c480", "c600", "c800", "cbus"]),
    ] { assert_eq!(v.on(date), want, "{date}"); }
    // line categories & colours, stop levels (Swiss stops have none), and join report + limit check
    for (id, cat, col) in [("delfi:dbus", "B", ("", "")), ("delfi:d800", "IC", ("EC0016", "FFFFFF")), ("delfi:d600#1-2", "S", ("", "")), ("c800", "IC", ("", ""))] {
        let li = tt.trip_line_idx(v.trip(id));
        assert_eq!((tt.line_category(li), tt.line_color(li)), (cat, (col.0.into(), col.1.into())), "{id}");
    }
    for (id, want) in [("de:08111:6115:1:9", Some(-1.0)), ("de:08335:2000:1:1", Some(0.0)), ("de:08335:6554:1:2", None)] { assert_eq!(tt.stop_level(v.stop_idx(id)), want, "{id}"); }
    assert_eq!((tt.line_colors.len(), tt.stop_levels.len()), (tt.lines.len(), tt.stops.len()));
    assert!((0..tt.stops.len() as u32).all(|s| !tt.stop_gtfs_id(s).contains("000010124205") && (tt.stop_feed(s) != 0 || tt.stop_level(s).is_none())));
    let l = &imp.join.feeds[1];
    assert_eq!((l.trips_read, l.trips_gone, l.trips_cut, l.pieces, l.trips_fewer_days, l.calls_left_out, l.calls_at_station, l.calls_impossible, l.trips_impossible), (4, 0, 2, 2, 1, 1, 0, 1, 0));
    assert_eq!(imp.join.unclean, [("ch / delfi by number, rail".to_string(), 1)]);
    for (key, n) in [("ch / delfi by time, bus", 1), ("ch / delfi by number, rail", 2)] { assert_eq!(imp.join.joined.iter().find(|(k, _)| k == key).map(|x| x.1), Some(n), "{:?}", imp.join.joined); }
    assert!(imp.join.check().is_ok());
    let err = imp.join.check_against(&Limits { rail_pairs_floor: 1, ..LIMITS }).unwrap_err().to_string();
    assert!(err.contains("1 of 3 pairs of trains"), "{err}");
}

/// The Swiss feed's trains name no platform in Germany. DELFI's copies of them, which are gone, did: their word goes
/// with the Swiss trip's call, on the days they ran.
#[test]
fn the_other_feeds_platform_at_a_call() {
    let imp = &base().0;
    let (tt, v) = (&imp.timetable, View(&imp.timetable));
    for (id, pos, date, want) in [
        ("c600", 0, MON, Some(("3", 1))), ("c600", 1, MON, Some(("1", 1))), ("c600", 0, "2026-02-02", None),
        ("c480", 2, MON, Some(("3", 1))), ("c480", 2, SAT, None), ("c480", 1, MON, None),
    ] { assert_eq!(tt.call_stop_on(v.trip(id), pos, parse_date(date).unwrap()).map(|x| (tt.stop_label(x.stop), x.feed)), want, "{id}@{pos} {date}"); }
    // the trip's own stop stays what it was, and nothing is said of a call in Switzerland
    for c in tt.call_stops.iter() {
        let own = tt.pattern_stops(tt.trips[c.trip as usize].pattern)[c.pos as usize];
        assert!(tt.stop_label(own).is_empty() && tt.stops[own as usize].station == tt.stops[c.stop as usize].station);
        assert_eq!((tt.trip_feed(c.trip), &tt.station_country[tt.stops[own as usize].station as usize]), (0, b"de"));
    }
    assert_eq!(imp.join.call_stops, tt.call_stops.len() as u64);
}

/// Germany's feed counts IC 480 to the day before (times past 24:00): its live data names that day, and the alias
/// says how many days later the Swiss trip that stands for it counts the run.
#[test]
fn a_train_one_feed_counts_to_the_day_before() {
    let de = german().replace("trips.txt", "\"IC\",\"WK\",\"d480\"", "\"IC\",\"DAILY\",\"d480\"").replace("stop_times.txt", "\"d480\",\"08:", "\"d480\",\"32:")
        .replace("stop_times.txt", "32:55:00\",\"08:58:00", "32:55:00\",\"32:58:00").replace("stop_times.txt", "\"d480\",\"10:30:00\",\"10:30:00", "\"d480\",\"34:30:00\",\"34:30:00");
    let tt = run_join("daybefore", &swiss(), &de, None, None).0.timetable;
    let v = View(&tt);
    let (c, piece) = (v.trip("c480"), v.trip("delfi:d480#1-2"));
    let shifted = |t| tt.aliases_of_trip(t).iter().map(|a| (tt.str(a.id), a.from, a.to, a.days)).collect::<Vec<_>>();
    assert_eq!((shifted(c), shifted(piece)), (vec![("d480", 1, TripAlias::WHOLE, 1)], vec![("d480", 0, TripAlias::WHOLE, 0)]));
    let a = tt.aliases_of_trip(c)[0];
    assert!((a.service == NONE || tt.service_active(a.service, parse_date(MON).unwrap())) && v.runs(c, MON) && v.runs(piece, "2026-01-04"));
}

#[test]
fn an_expired_feed_is_named() {
    // on 10 February Germany's feed ended ten days ago; its trips stay in the timetable; in January nothing expired
    let ((imp, _), (valid, _)) = (run_join("expired", &swiss(), &german(), Some("2026-02-10"), None), run_join("valid", &swiss(), &german(), Some("2026-01-20"), None));
    let end = parse_date("2026-01-31").unwrap();
    assert_eq!(imp.join.feeds.iter().map(|f| (f.id.as_str(), f.expired)).collect::<Vec<_>>(), [("ch", false), ("delfi", true)]);
    assert_eq!((imp.join.feeds[1].end, imp.timetable.feeds[1].end_date, imp.join.warnings.len()), (end, end, 1));
    assert!(imp.join.warnings[0].contains("delfi") && imp.join.warnings[0].contains("2026-01-31"), "{}", imp.join.warnings[0]);
    assert!(imp.join.feeds[1].trips > 0 && format!("{}", imp.join).contains("EXPIRED") && valid.join.warnings.is_empty() && valid.join.feeds.iter().all(|f| !f.expired));
}

/// The registry says which town a stop is in: a name that leaves the town out is shown with it, found by what the
/// feed writes and by what the other feed calls the station.
#[test]
fn a_town_in_front_of_a_name() {
    let mut ch = swiss_ec().replace("stops.txt", "\"Xdorf\"", "\"Xdorf, Mitte\"").ch_stops(&[("8000261", "München Hbf", "48.1403,11.5585", "")]);
    ch.file("stop_times.txt").push_str(&q(&[&["c5", "09:40:00", "09:40:00", "8000261", "3"]], 0));
    let de = german_ec().replace("stops.txt", "München Hbf", "Hauptbahnhof").replace("stops.txt", "\"Xdorf\"", "\"Xdorf, Mitte\"");
    let zhv = "\"Type\";\"DHID\";\"Parent\";\"Name\";\"Latitude\";\"Longitude\";\"MunicipalityCode\";\"Municipality\"\n\
        \"S\";\"de:09162:6\";\"\";\"Hauptbahnhof\";\"48,1402\";\"11,5586\";\"09162000\";\"München\"\n\
        \"S\";\"de:09776:1\";\"\";\"Lindau-Reutin\";\"47,5529\";\"9,7040\";\"09776116\";\"Lindau (Bodensee)\"\n\
        \"S\";\"de:08999:2\";\"\";\"Xdorf, Mitte\";\"47,4401\";\"9,4001\";\"08999001\";\"Ystadt\"\n";
    let (imp, _) = run_join("town", &ch, &de, None, Some(zhv));
    let (tt, v) = (&imp.timetable, View(&imp.timetable));
    // town prepended where omitted; preserved where present; village joined by written name; none outside registry
    for (name, didok, gtfs_id, town, alts) in [
        ("München Hauptbahnhof", Some(8000261), Some("de:09162:6"), "München", vec![("München Hbf", 0, NAME_OTHER_FEED), ("Hauptbahnhof", 1, NAME_AS_WRITTEN)]),
        ("Lindau-Reutin", None, None, "Lindau (Bodensee)", vec![("Lindau Reutin (D)", 0, NAME_OTHER_FEED)]),
        ("Ystadt Xdorf, Mitte", Some(8589002), None, "Ystadt", vec![("Xdorf, Mitte", 0, NAME_OTHER_FEED)]),
    ] {
        let (st, s) = v.station(name);
        assert_eq!((didok.map(|_| s.didok), gtfs_id.map(|_| tt.station_gtfs_id(st)), tt.station_town(st), v.alt_names(st)), (didok, gtfs_id, town, alts), "{name}");
    }
    assert_eq!((tt.station_town(v.station("Zürich HB").0), tt.station_town(v.station("Bregenz").0), tt.station_towns.len()), ("", "", tt.stations.len()));
}

/// EC 197 matrix: train cut where the other feed does not call (St. Margrethen), duplicate train inside one feed
/// (dB2 with platform wins over dB1), and stations at one place (Lindau-Reutin joined; St. Gallen bus stop separate).
#[test]
fn ec_cut_duplicate_and_one_place() {
    let (imp, w) = (base_ec(), TripAlias::WHOLE);
    let (tt, v) = (&imp.timetable, View(&imp.timetable));
    assert_eq!(v.on(MON), ["c197", "c5", "cbus", "delfi:dB2#1-2", "delfi:dC", "delfi:dbus#2-3"]);
    for (id, calls, next, aliases) in [
        ("c197", &["Zürich HB", "St. Gallen", "Bregenz"][..], &["delfi:dB2#1-2"][..], Some(&[("dA", 0, w), ("dB1", 1, w), ("dB2", 1, w)][..])),
        ("delfi:dB2#1-2", &["Bregenz", "Lindau-Reutin"], &["delfi:dC"], Some(&[("dB1", 0, w), ("dB2", 0, w)])),
        ("delfi:dC", &["Lindau-Reutin", "München Hbf"], &[], None), ("c5", &["St. Gallen", "Lindau-Reutin"], &[], None),
        ("cbus", &["St. Gallen, Bahnhof", "Xdorf", "Ydorf"], &["delfi:dbus#2-3"], None), ("delfi:dbus#2-3", &["Ydorf", "Zdorf"], &[], None),
    ] {
        let t = v.trip(id);
        assert_eq!((v.calls(t), v.next_on(t, MON)), (calls.to_vec(), next.to_vec()), "{id}");
        if let Some(want) = aliases { assert_eq!(v.aliases(t), want, "{id}"); }
    }
    let piece = v.trip("delfi:dB2#1-2");
    assert_eq!((v.times(piece), v.pat_label(piece, 1)), (vec![hm(18, 58), hm(19, 2), hm(19, 8), hm(19, 8)], "3"));
    for gone in ["delfi:dA", "delfi:dB1", "delfi:dB1#1-2", "delfi:dB2", "delfi:dB2#0-1", "delfi:dbus"] { assert!(v.no_trip(gone), "expected {gone} to be absent"); }
    assert!((0..tt.stations.len() as u32).all(|s| tt.station_name(s) != "St. Margrethen SG" || tt.station_stops(s).iter().all(|&p| tt.stop_patterns(p).is_empty())));
    let (lindau, s) = v.station("Lindau-Reutin");
    assert_eq!((s.didok, tt.station_feed(lindau)), (8003693, 1));
    assert_ne!(v.station("St. Gallen, Bahnhof").0, v.station("St. Gallen").0);
    assert_eq!((imp.join.ends_given, imp.join.feeds[1].trips_gone, imp.join.feeds[1].joined), (3, 2, [2, 0, 4, 0]), "ends_given; dA+dB1 gone; joined counts");
    assert_eq!(imp.join.joined.iter().find(|(k, _)| k == "delfi / delfi by number, rail").map(|x| x.1), Some(1), "{:?}", imp.join.joined);
    assert!(imp.join.unclean.is_empty(), "{:?}", imp.join.unclean);
}

/// Two feeds end one bus at two stops of one station, minutes apart: one bus. Two buses that come from two villages
/// and run the last stops together: two.
#[test]
fn a_bus_two_feeds_end_at_two_stops_of_one_place() {
    let ch = swiss_ec()
        .ch_stops(&[("8589010", "Wdorf, Post", "47.5000,9.5000", "89010:0:1"), ("8589011", "Wdorf, Mitte", "47.5050,9.5050", "89011:0:1"), ("8589012", "Wdorf, Bahnhof", "47.5100,9.5100", "89012:0:1"), ("8589013", "Vdorf", "47.5300,9.5000", "89013:0:1")])
        .trips(&[("B151", "DAILY", "cw1", "", "10:00@s:89010:0:1, 10:05@s:89011:0:1, 10:10@s:89012:0:1"), ("B151", "DAILY", "cw2", "", "11:00@s:89013:0:1, 11:05@s:89010:0:1, 11:10@s:89011:0:1")]);
    let de = german_ec()
        // 110 m from the Swiss feed's "Wdorf, Bahnhof"
        .stops(&[&["de:08999:10", "Wdorf, Post", "47.5001", "9.5001"], &["de:08999:11", "Wdorf, Mitte", "47.5051", "9.5051"], &["de:08999:12", "Wdorf Busbahnhof", "47.5110", "9.5100"], &["de:08999:14", "Udorf", "47.4800", "9.5200"]])
        .trips(&[("B151", "DAILY", "dw1", "", "10:00@de:08999:10, 10:05@de:08999:11, 10:13@de:08999:12"), ("B151", "DAILY", "dw2", "", "11:00@de:08999:14, 11:05@de:08999:10, 11:10@de:08999:11")]);
    let (imp, _) = run_join("bus-ends", &ch, &de, None, None);
    let (v, c) = (View(&imp.timetable), View(&imp.timetable).trip("cw1"));
    // DELFI's bus is the Swiss feed's to its end (3 min later, another stop); Vdorf/Udorf buses stay separate
    assert_eq!((v.calls(c), v.no_trip("delfi:dw1"), v.no_trip("delfi:dw1#2-3"), v.aliases(c)), (vec!["Wdorf, Post", "Wdorf, Mitte", "Wdorf, Bahnhof"], true, true, vec![("dw1", 0, TripAlias::WHOLE)]));
    assert_eq!((v.calls(v.trip("cw2"))[0], v.calls(v.trip("delfi:dw2"))[0], imp.join.unclean.clone()), ("Vdorf", "Udorf", vec![("ch / delfi by time, bus".into(), 1)]));
    assert_eq!(imp.join.ends_given, 4, "the train's three, and the bus's end");
}

/// Switzerland keeps the rides inside it for its own feed's trips (`Region::inland`): the calls of Germany's trips
/// that stand on Swiss ground say so, and those of the Swiss feed's trips a traveller stays seated through with one
/// of Germany's (a seated ride is judged whole); nothing else in the timetable does. Ground is the country's
/// outline, not the stop's id or its feed.
#[test]
fn another_feeds_calls_inside_switzerland() {
    let mut de = german().stops(&[
        // DELFI's own stops in Switzerland (no country in id); Büsingen (Germany, Swiss number); border station
        &["000320001", "Zurich Bus Station", "47.380855", "8.537436"], &["000320002", "Basel SBB (Meret Oppenheim-Street)", "47.545929", "7.588816"],
        &["ch:1:sloid:1101300", "Büsingen, Kirche", "47.696150", "8.687697"], &["de:08335:7777", "Grenzhalt", "47.6864445", "8.6634604", "1"],
        &["de:08335:7777:1:1", "Grenzhalt", "47.6864445", "8.6634604", "", "de:08335:7777", "1"], &["de:08335:7777:1:2", "Grenzhalt", "47.6863598", "8.6638377", "", "de:08335:7777", "2"],
    ]);
    de.file("routes.txt").push_str(&q(&[&["FLX", "DB-x", "N401", "", "3", "", ""]], 0));
    let de = de.trips(&[
        ("FLX", "DAILY", "dflix", "", "01:00@de:08335:6554:1:2, 01:45@s:1101300, 02:40-02:45@000320001, 03:55-04:00@000320002, 06:30@de:08111:6115:1:9"),
        ("FLX", "DAILY", "dgr1", "", "07:00@de:08335:6554:1:2, 07:30@de:08335:7777:1:1, 08:30@000320001"),
        ("FLX", "DAILY", "dgr2", "", "09:00@de:08335:6554:1:2, 09:30@de:08335:7777:1:2, 10:30@000320001"),
    ]);
    let (imp, alone) = run_join("inland", &swiss(), &de, None, None);
    let (tt, v) = (&imp.timetable, View(&imp.timetable));
    let info = |t: TripIdx| (tt.patterns[tt.trips[t as usize].pattern as usize].marks & PATTERN_INLAND != 0, tt.pattern_flags(tt.trips[t as usize].pattern).iter().map(|&f| inland_of(f)).collect::<Vec<_>>());
    let all_offered = |t: TripIdx, n: usize| { let p = tt.trips[t as usize].pattern; (0..n).all(|i| (i + 1..n).all(|j| tt.ride_offered(p, i, j))) };
    // coach: Konstanz, Büsingen (DE), Zürich & Basel (CH: region 1), Stuttgart; only Zürich->Basel is refused
    let (coach, c480) = (v.trip("delfi:dflix"), v.trip("c480"));
    assert_eq!((v.calls(coach), info(coach), region::inland_code(region::parse("ch").unwrap()[0])),
        (vec!["Konstanz", "Büsingen, Kirche", "Zurich Bus Station", "Basel SBB (Meret Oppenheim-Street)", "Stuttgart Hbf"], (true, vec![0, 0, 1, 1, 0]), 1));
    let p = tt.trips[coach as usize].pattern;
    assert_eq!((0..5).flat_map(|i| (i + 1..5).map(move |j| (i, j))).filter(|&(i, j)| !tt.ride_offered(p, i, j)).collect::<Vec<_>>(), [(2, 3)], "Zürich to Basel, and nothing else");
    // border tracks share their station's side; single-call DE trips offer every ride; piece beyond border has none
    assert_eq!((v.calls(v.trip("delfi:dgr2")), info(v.trip("delfi:dgr1")).1, info(v.trip("delfi:dgr2")).1, info(v.trip("delfi:d480#1-2"))),
        (vec!["Konstanz", "Grenzhalt", "Zurich Bus Station"], vec![0, 1, 1], vec![0, 1, 1], (false, vec![0, 0])));
    for (id, idx) in [("delfi:d800", 1), ("delfi:d480", 0), ("delfi:dbus", 0)] {
        let (t, (m, nums)) = (v.trip(id), info(v.trip(id)));
        assert!(m && nums.iter().filter(|&&n| n == 1).count() == 1 && nums[idx] == 1 && all_offered(t, nums.len()), "{id}: {nums:?}");
    }
    // Swiss IC 480 seated with Germany's piece gets the number; other Swiss trips do not
    assert_eq!((tt.continuations_from(c480).iter().map(|x| x.to).collect::<Vec<_>>(), info(c480)), (vec![v.trip("delfi:d480#1-2")], (true, vec![1, 1, 0])));
    assert!(all_offered(c480, 3) && !tt.trip_foreign_to(c480, 1) && tt.trip_foreign_to(coach, 1));
    for t in (0..tt.trips.len() as u32).filter(|&t| tt.trip_feed(t) == 0 && tt.trips[t as usize].pattern != tt.trips[c480 as usize].pattern) { assert_eq!(info(t), (false, vec![0; v.calls(t).len()]), "{}", tt.trip_gtfs_id(t)); }
    assert_eq!(imp.join.inland.iter().map(|l| (l.region.as_str(), l.operator.as_str(), l.trips, l.trips_twice)).collect::<Vec<_>>(), [("ch", "DB Fernverkehr", 6, 3)]);
    assert!(imp.join.to_string().contains("rides inside ch are its own feeds' alone"), "{}", imp.join);
    assert!(alone.patterns.iter().all(|p| p.marks == 0) && alone.pattern_flags.iter().all(|&f| inland_of(f) == 0));
}

/// Single-feed continuations: inferred train chains (even alone), sorted order when mixed with blocks, and a block
/// linking each trip only to its next departure of the day.
#[test]
fn alone_continuations_and_blocks() {
    let imp = alone_of("alone-chain", &german_ec());
    let v = View(&imp.timetable);
    assert_eq!((v.next_on(v.trip("dA"), MON), v.next_on(v.trip("dB1"), MON), v.next_on(v.trip("dB2"), MON), imp.join.chain_links), (vec!["dB1", "dB2"], vec!["dC"], vec!["dC"], 4));
    // sorted by `from` for binary search when chained trains precede block trips
    let de = german_ec().replace("trips.txt", "\"dbus\",\"\",\"\",\"\"", "\"dbus\",\"\",\"\",\"K9\"").trips(&[("B151", "DAILY", "dbus2/K9", "", "09:40@de:08999:4, 09:50@de:08999:3")]);
    let v = View(&alone_of("alone-sorted", &de).timetable);
    assert_eq!((v.next_on(v.trip("dbus"), MON), v.next_on(v.trip("dA"), MON)), (vec!["dbus2"], vec!["dB1", "dB2"]));
    assert!(v.trip("dA") < v.trip("dbus"), "the chained train before the block, by trip");
    // block: y2 leaves after y1 every day x1 runs; z1 runs weekdays alone so Sat goes on as z2
    let blk = MiniFeed::new("delfi", "delfi", ("DB-x", "DB-x", "Europe/Zurich"), ROUTES_PLAIN, &[&["B151", "DB-x", "151", "", "3"]], DE_STOPS, "20260131", true)
        .stops(&[&["de:08999:2", "Xdorf", "47.4401", "9.4001"], &["de:08999:3", "Ydorf", "47.4501", "9.4301"], &["de:08999:4", "Zdorf", "47.4600", "9.4600"], &["de:08999:5", "Wdorf", "47.4700", "9.4900"]])
        .trips(&[
            ("B151", "DAILY", "x1/K1", "", "09:00@de:08999:2, 10:00@de:08999:3"), ("B151", "DAILY", "y1/K1", "", "10:05@de:08999:3, 10:30@de:08999:4"),
            ("B151", "DAILY", "y2/K1", "", "10:10@de:08999:3, 10:40@de:08999:5"), ("B151", "DAILY", "x2/K1", "", "11:00@de:08999:2, 12:00@de:08999:3"),
            ("B151", "WK", "z1/K1", "", "12:05@de:08999:3, 12:30@de:08999:4"), ("B151", "DAILY", "z2/K1", "", "12:10@de:08999:3, 12:40@de:08999:5"),
        ]);
    let v = View(&alone_of("block", &blk).timetable);
    assert_eq!((v.next_on(v.trip("x1"), MON), v.next_on(v.trip("x1"), SAT), v.next_on(v.trip("x2"), MON), v.next_on(v.trip("x2"), SAT)), (vec!["y1"], vec!["y1"], vec!["z1"], vec!["z2"]));
}
