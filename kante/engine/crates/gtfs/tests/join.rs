//! Two small hand-written feeds, a Swiss one and a German one, that share stations and journeys: every rule of
//! the join (docs/dach/join.md) on a case small enough to read.
//!
//! The Swiss feed runs to Singen and Radolfzell; the German one has the same stations under its own ids, the same
//! trains under its own trip ids, and a bus the Swiss feed has too.

use kante_core::time::parse_date;
use kante_core::*;
use kante_gtfs::{import, import_feeds, verify, FeedInput, FeedKind, ImportOptions, Imported, Limits, LIMITS};
use std::io::Write;
use std::path::{Path, PathBuf};

fn q(rows: &[&[&str]]) -> String {
    rows.iter().map(|r| r.iter().map(|f| format!("\"{}\"", f.replace('"', "\"\""))).collect::<Vec<_>>().join(",") + "\r\n").collect()
}

fn write_zip(path: &Path, files: &[(&str, String)]) {
    let mut w = zip::ZipWriter::new(std::fs::File::create(path).unwrap());
    let opts = zip::write::SimpleFileOptions::default().compression_method(zip::CompressionMethod::Deflated);
    for (name, body) in files {
        w.start_file(*name, opts).unwrap();
        w.write_all(body.as_bytes()).unwrap();
    }
    w.finish().unwrap();
}

fn temp_dir(name: &str) -> PathBuf {
    let d = std::env::temp_dir().join(format!("kante-gtfs-join-{}-{}", name, std::process::id()));
    let _ = std::fs::remove_dir_all(&d);
    std::fs::create_dir_all(&d).unwrap();
    d
}

const CALENDAR: &str = "service_id,monday,tuesday,wednesday,thursday,friday,saturday,sunday,start_date,end_date\r\n";
const TRIPS: &str = "route_id,service_id,trip_id,trip_headsign,trip_short_name,block_id\r\n";
const STOP_TIMES: &str = "trip_id,arrival_time,departure_time,stop_id,stop_sequence\r\n";
const FEED_INFO: &str = "feed_publisher_name,feed_publisher_url,feed_lang,feed_start_date,feed_end_date,feed_version\r\n";

/// The Swiss feed: January and February 2026.
fn swiss() -> Vec<(&'static str, String)> {
    let stops = "stop_id,stop_name,stop_lat,stop_lon,location_type,parent_station,platform_code,original_stop_id,didok\r\n".to_string()
        + &q(&[
            &["Parent8503000", "Zürich HB", "47.3780", "8.5400", "1", "", "", "ch:1:sloid:3000", "8503000"],
            &["ch:1:sloid:3000:1:7", "Zürich HB", "47.3781", "8.5401", "", "Parent8503000", "7", "ch:1:sloid:3000:1:7", "8503000"],
            &["Parent8503424", "Schaffhausen", "47.6980", "8.6330", "1", "", "", "ch:1:sloid:3424", "8503424"],
            &["ch:1:sloid:3424:1:2", "Schaffhausen", "47.6981", "8.6331", "", "Parent8503424", "2", "ch:1:sloid:3424:1:2", "8503424"],
            // abroad: the station and nothing more
            &["Parent8014281", "Singen (Hohentwiel)", "47.7585", "8.8400", "1", "", "", "", "8014281"],
            &["8014281", "Singen (Hohentwiel)", "47.7585", "8.8400", "", "Parent8014281", "", "", "8014281"],
            &["Parent8014300", "Radolfzell", "47.7350", "8.9690", "1", "", "", "", "8014300"],
            &["8014300", "Radolfzell", "47.7350", "8.9690", "", "Parent8014300", "", "", "8014300"],
            // the bus
            &["Parent8590100", "Schaffhausen, Bushof", "47.6975", "8.6320", "1", "", "", "ch:1:sloid:90100", "8590100"],
            &["ch:1:sloid:90100:0:1", "Schaffhausen, Bushof", "47.6975", "8.6320", "", "Parent8590100", "A", "ch:1:sloid:90100:0:1", "8590100"],
            &["Parent8090201", "Bietingen, Zoll", "47.7300", "8.7200", "1", "", "", "", "8090201"],
            &["8090201", "Bietingen, Zoll", "47.7300", "8.7200", "", "Parent8090201", "", "", "8090201"],
            &["Parent8090202", "Singen, Busbahnhof", "47.7590", "8.8410", "1", "", "", "", "8090202"],
            &["8090202", "Singen, Busbahnhof", "47.7590", "8.8410", "", "Parent8090202", "", "", "8090202"],
        ]);
    let trips = TRIPS.to_string()
        + &q(&[
            &["IC", "DAILY", "c480", "Singen", "480", ""],
            &["S6", "DAILY", "c600", "Radolfzell", "600", ""],
            &["IC", "DAILY", "c800", "Radolfzell", "800", ""],
            &["B33", "WK", "cbus", "Singen", "", ""],
        ]);
    let stop_times = STOP_TIMES.to_string()
        + &q(&[
            &["c480", "08:00:00", "08:00:00", "ch:1:sloid:3000:1:7", "1"],
            &["c480", "08:38:00", "08:40:00", "ch:1:sloid:3424:1:2", "2"],
            &["c480", "08:55:00", "08:55:00", "8014281", "3"],
            &["c600", "10:00:00", "10:00:00", "8014281", "1"],
            &["c600", "10:10:00", "10:10:00", "8014300", "2"],
            &["c800", "12:00:00", "12:00:00", "ch:1:sloid:3000:1:7", "1"],
            &["c800", "12:38:00", "12:40:00", "ch:1:sloid:3424:1:2", "2"],
            &["c800", "12:55:00", "12:56:00", "8014281", "3"],
            &["c800", "13:05:00", "13:05:00", "8014300", "4"],
            &["cbus", "09:00:00", "09:00:00", "ch:1:sloid:90100:0:1", "1"],
            &["cbus", "09:20:00", "09:20:00", "8090201", "2"],
            &["cbus", "09:35:00", "09:35:00", "8090202", "3"],
        ]);
    vec![
        ("agency.txt", "agency_id,agency_name,agency_url,agency_timezone\r\n".to_string() + &q(&[&["11", "SBB", "", "Europe/Zurich"]])),
        (
            "routes.txt",
            "route_id,agency_id,route_short_name,route_long_name,route_desc,route_type\r\n".to_string()
                + &q(&[&["IC", "11", "IC", "", "IC", "102"], &["S6", "11", "S6", "", "S", "109"], &["B33", "11", "33", "", "B", "700"]]),
        ),
        ("stops.txt", stops),
        (
            "calendar.txt",
            CALENDAR.to_string() + &q(&[&["DAILY", "1", "1", "1", "1", "1", "1", "1", "20260101", "20260228"], &["WK", "1", "1", "1", "1", "1", "0", "0", "20260101", "20260228"]]),
        ),
        // a Wednesday without the Swiss trains
        ("calendar_dates.txt", "service_id,date,exception_type\r\n".to_string() + &q(&[&["DAILY", "20260114", "2"]])),
        ("trips.txt", trips),
        ("stop_times.txt", stop_times),
        ("feed_info.txt", FEED_INFO.to_string() + &q(&[&["ch", "", "DE", "20260101", "20260228", "ch-test"]])),
    ]
}

/// The German feed: January 2026 only.
fn german() -> Vec<(&'static str, String)> {
    let stops = "stop_id,stop_name,stop_lat,stop_lon,location_type,parent_station,platform_code\r\n".to_string()
        + &q(&[
            &["ch:1:sloid:3424", "Schaffhausen", "47.6980", "8.6330", "", "", ""],
            &["de:08335:1000", "Singen (Hohentwiel)", "47.7588", "8.8405", "1", "", ""],
            &["de:08335:1000:1:3", "Singen (Hohentwiel)", "47.7589", "8.8406", "", "de:08335:1000", "3"],
            &["de:08335:2000:1:1", "Radolfzell", "47.7352", "8.9692", "", "", "1"],
            &["de:08335:6554:1:2", "Konstanz", "47.6590", "9.1770", "", "", "2"],
            &["de:08111:6115:1:9", "Stuttgart Hbf", "48.7840", "9.1820", "", "", "9"],
            &["ch:1:sloid:90100", "Schaffhausen, Bushof", "47.6975", "8.6320", "", "", ""],
            // 40 m from the Swiss feed's "Bietingen, Zoll", under another name
            &["de:08335:5001", "Bietingen Zollamt", "47.7303", "8.7203", "", "", ""],
            &["de:08335:5002", "Singen, Busbahnhof", "47.7591", "8.8411", "", "", ""],
        ]);
    let trips = TRIPS.to_string()
        + &q(&[
            &["IC", "WK", "d480", "Stuttgart Hbf", "IC 480", ""],
            &["S6", "DAILY", "d600", "Konstanz", "600", ""],
            &["IC", "DAILY", "d800", "Stuttgart Hbf", "00800", ""],
            &["B33", "DAILY", "dbus", "Singen", "", ""],
        ]);
    let stop_times = STOP_TIMES.to_string()
        + &q(&[
            // begins where the Swiss train's last stretch begins, and runs on to Stuttgart
            &["d480", "08:40:00", "08:40:00", "ch:1:sloid:3424", "1"],
            &["d480", "08:55:00", "08:58:00", "de:08335:1000:1:3", "2"],
            &["d480", "10:30:00", "10:30:00", "de:08111:6115:1:9", "3"],
            // the Swiss feed's train in Germany, and further
            &["d600", "10:00:00", "10:00:00", "de:08335:1000:1:3", "1"],
            &["d600", "10:10:00", "10:11:00", "de:08335:2000:1:1", "2"],
            &["d600", "10:30:00", "10:30:00", "de:08335:6554:1:2", "3"],
            // shares the middle with the Swiss feed's 800, and neither begins or ends there
            &["d800", "12:00:00", "12:00:00", "de:08335:6554:1:2", "1"],
            &["d800", "12:38:00", "12:40:00", "ch:1:sloid:3424", "2"],
            &["d800", "12:55:00", "12:56:00", "de:08335:1000:1:3", "3"],
            &["d800", "14:30:00", "14:30:00", "de:08111:6115:1:9", "4"],
            // the bus, a minute off
            &["dbus", "09:00:00", "09:00:00", "ch:1:sloid:90100", "1"],
            &["dbus", "09:21:00", "09:21:00", "de:08335:5001", "2"],
            &["dbus", "09:36:00", "09:36:00", "de:08335:5002", "3"],
        ]);
    vec![
        ("agency.txt", "agency_id,agency_name,agency_url,agency_timezone\r\n".to_string() + &q(&[&["DB-x", "DB Fernverkehr", "", "Europe/Berlin"]])),
        (
            "routes.txt",
            "route_id,agency_id,route_short_name,route_long_name,route_type\r\n".to_string()
                + &q(&[&["IC", "DB-x", "IC 87", "", "102"], &["S6", "DB-x", "S6", "", "109"], &["B33", "DB-x", "33", "", "3"]]),
        ),
        ("stops.txt", stops),
        (
            "calendar.txt",
            CALENDAR.to_string() + &q(&[&["DAILY", "1", "1", "1", "1", "1", "1", "1", "20260101", "20260131"], &["WK", "1", "1", "1", "1", "1", "0", "0", "20260101", "20260131"]]),
        ),
        ("trips.txt", trips),
        ("stop_times.txt", stop_times),
        ("feed_info.txt", FEED_INFO.to_string() + &q(&[&["delfi", "", "DE", "20260101", "20260131", "de-test"]])),
    ]
}

fn inputs(dir: &Path) -> Vec<FeedInput> {
    let (ch, de) = (dir.join("ch.zip"), dir.join("de.zip"));
    write_zip(&ch, &swiss());
    write_zip(&de, &german());
    let input = |id: &str, country: &str, zip: PathBuf, kind| FeedInput {
        id: id.into(),
        name: id.into(),
        countries: vec![country.into()],
        timezone: "Europe/Zurich".into(),
        credit: String::new(),
        zip,
        kind,
        registry: None,
        min_headway_s: 300,
    };
    vec![input("ch", "ch", ch, FeedKind::Swiss), input("delfi", "de", de, FeedKind::Ifopt)]
}

fn joined(name: &str, today: Option<&str>) -> (Imported, Timetable) {
    let dir = temp_dir(name);
    let inputs = inputs(&dir);
    let alone = import(&ImportOptions { gtfs_zip: inputs[0].zip.clone(), atlas_dir: None, min_headway_s: 300 }).unwrap();
    let imported = import_feeds(&inputs, today.map(|d| parse_date(d).unwrap())).unwrap();
    verify(&imported.timetable).unwrap();
    let _ = std::fs::remove_dir_all(&dir);
    (imported, alone)
}

fn hm(h: i32, m: i32) -> i32 {
    h * 3600 + m * 60
}

fn trip(tt: &Timetable, id: &str) -> TripIdx {
    (0..tt.trips.len() as u32).find(|&t| tt.trip_gtfs_id(t) == id).unwrap_or_else(|| panic!("no trip {id}: {:?}", (0..tt.trips.len() as u32).map(|t| tt.trip_gtfs_id(t)).collect::<Vec<_>>()))
}

fn no_trip(tt: &Timetable, id: &str) -> bool {
    (0..tt.trips.len() as u32).all(|t| tt.trip_gtfs_id(t) != id)
}

/// The names of the stations a trip calls at.
fn calls(tt: &Timetable, t: TripIdx) -> Vec<&str> {
    tt.pattern_stops(tt.trips[t as usize].pattern).iter().map(|&s| tt.station_name(tt.stops[s as usize].station)).collect()
}

fn runs(tt: &Timetable, t: TripIdx, date: &str) -> bool {
    tt.trip_active(t, parse_date(date).unwrap())
}

/// The trips that run on `date`, by id, sorted.
fn on(tt: &Timetable, date: &str) -> Vec<String> {
    let mut v: Vec<String> = (0..tt.trips.len() as u32).filter(|&t| runs(tt, t, date)).map(|t| tt.trip_gtfs_id(t).to_string()).collect();
    v.sort();
    v
}

fn station<'a>(tt: &'a Timetable, name: &str) -> (StationIdx, &'a Station) {
    let found: Vec<usize> = (0..tt.stations.len()).filter(|&i| tt.station_name(i as StationIdx) == name).collect();
    assert_eq!(found.len(), 1, "stations named {name}: {:?}", (0..tt.stations.len() as u32).map(|i| tt.station_name(i)).collect::<Vec<_>>());
    (found[0] as StationIdx, &tt.stations[found[0]])
}

fn aliases<'a>(tt: &'a Timetable, t: TripIdx) -> Vec<(&'a str, u16, u16)> {
    tt.aliases_of_trip(t).iter().map(|a| (tt.str(a.id), a.from, a.to)).collect()
}

const MON: &str = "2026-01-05";
const SAT: &str = "2026-01-10";
/// The Wednesday the Swiss feed's trains do not run.
const WED: &str = "2026-01-14";

#[test]
fn the_swiss_feed_stays_as_it_is() {
    let (imp, alone) = joined("swiss", None);
    let tt = &imp.timetable;
    // its stations, stops, patterns and trips are the first ones, in the same order, under the same ids
    assert!(tt.stations.len() > alone.stations.len() && tt.trips.len() > alone.trips.len());
    for (i, s) in alone.stations.iter().enumerate() {
        let (theirs, i) = (alone.station_stops(i as u32), i as u32);
        assert_eq!((tt.stations[i as usize].didok, &tt.station_stops(i)[..theirs.len()]), (s.didok, theirs), "station {i}");
    }
    for (i, s) in alone.stops.iter().enumerate() {
        let n = i as u32;
        assert_eq!((tt.stop_gtfs_id(n), tt.stops[i].station, tt.stop_label(n)), (alone.stop_gtfs_id(n), s.station, alone.stop_label(n)), "stop {i}");
    }
    for p in 0..alone.patterns.len() as u32 {
        let (a, b) = (&tt.patterns[p as usize], &alone.patterns[p as usize]);
        assert_eq!((tt.pattern_stops(p), a.trips_off, a.n_trips), (alone.pattern_stops(p), b.trips_off, b.n_trips), "pattern {p}");
    }
    for t in 0..alone.trips.len() as u32 {
        assert_eq!(tt.trip_gtfs_id(t), alone.trip_gtfs_id(t));
        assert_eq!(tt.trip_times(t).to_vec(), alone.trip_times(t).to_vec());
        assert_eq!(calls(tt, t).len(), calls(&alone, t).len());
        assert_eq!(tt.trip_feed(t), 0);
        for date in [MON, SAT, WED] {
            assert_eq!(runs(tt, t, date), runs(&alone, t, date));
        }
    }
    assert_eq!(tt.feeds.iter().map(|f| f.id.as_str()).collect::<Vec<_>>(), ["ch", "delfi"]);
    assert_eq!(tt.feeds[1].countries, ["de"]);
    // a feed alone has no feed table to speak of and no join
    assert!(alone.trip_aliases.is_empty() && alone.station_aliases.is_empty());
}

#[test]
fn stations_are_joined_by_key_name_and_calls() {
    let (imp, alone) = joined("stations", None);
    let tt = &imp.timetable;
    // key: the German feed's `ch:1:sloid:3424` is the Swiss feed's Schaffhausen, which stays the Swiss feed's
    let (sh, s) = station(tt, "Schaffhausen");
    assert_eq!(s.didok, 8503424);
    assert_eq!((tt.station_gtfs_id(sh), tt.station_key(sh), tt.station_feed(sh)), ("Parent8503424", "ch:1:sloid:3424", 0));
    // name: Singen is one station, at the Swiss feed's number, known by Germany's record, and the Swiss id finds it
    let (singen, s) = station(tt, "Singen (Hohentwiel)");
    assert_eq!(singen, station(&alone, "Singen (Hohentwiel)").0);
    assert_eq!((tt.station_gtfs_id(singen), tt.station_key(singen), tt.station_country(singen), tt.station_feed(singen)), ("de:08335:1000", "de:08335:1000", "de", 1));
    assert_eq!(s.didok, 8014281, "the number only the Swiss feed gives stays");
    assert_eq!(tt.aliases_of_station(singen).iter().map(|a| (tt.str(a.id), a.feed)).collect::<Vec<_>>(), [("Parent8014281", 0)]);
    // its boarding points: the Swiss feed's (the station, no platform) and Germany's platform 3
    let stops: Vec<(&str, &str, Precision)> = tt.station_stops(singen).iter().map(|&p| (tt.stop_gtfs_id(p), tt.stop_label(p), tt.stops[p as usize].precision)).collect();
    assert!(stops.contains(&("8014281", "", Precision::Station)) && stops.contains(&("de:08335:1000:1:3", "3", Precision::Edge)), "{stops:?}");
    // calls: the bus calls at "Bietingen, Zoll" and at "Bietingen Zollamt" at the same minute, 40 m apart
    assert!((0..tt.stations.len() as u32).all(|s| tt.station_name(s) != "Bietingen, Zoll"));
    let (b, s) = station(tt, "Bietingen Zollamt");
    assert_eq!((b, s.didok), (station(&alone, "Bietingen, Zoll").0, 8090201));
    // what only Germany's feed has is new, after the Swiss feed's
    assert!(station(tt, "Stuttgart Hbf").0 as usize >= alone.stations.len());
    let line = &imp.join.feeds[1];
    assert_eq!(line.joined, [2, 0, 3, 1], "by key, override, name, calls");
    assert_eq!(line.stations, 2, "Konstanz and Stuttgart");
    assert_eq!(imp.join.unjoined_busy, 0);
}

#[test]
fn two_feeds_cut_one_train_differently() {
    let (imp, _) = joined("cut", None);
    let tt = &imp.timetable;
    // IC 480: Zürich to Singen in the Swiss feed, Schaffhausen to Stuttgart in Germany's ("IC 480" is 480)
    let c = trip(tt, "c480");
    assert_eq!(calls(tt, c), ["Zürich HB", "Schaffhausen", "Singen (Hohentwiel)"]);
    // Germany's is the stretch the Swiss feed has not: from Singen on, with Germany's times and platform
    let piece = trip(tt, "delfi:d480#1-2");
    assert_eq!(calls(tt, piece), ["Singen (Hohentwiel)", "Stuttgart Hbf"]);
    assert_eq!(tt.trip_times(piece).to_vec(), [hm(8, 55), hm(8, 58), hm(10, 30), hm(10, 30)]);
    assert_eq!(tt.stop_label(tt.pattern_stops(tt.trips[piece as usize].pattern)[0]), "3");
    assert_eq!((tt.trip_feed(piece), tt.trip_raw_id(piece)), (1, "d480"));
    assert_eq!(tt.trips[piece as usize].flags & TRIP_PIECE, TRIP_PIECE);
    // one ride: who sits in the Swiss feed's train at Singen stays seated
    let cont: Vec<TripIdx> = tt.continuations_from(c).iter().filter(|x| tt.service_active(x.service, parse_date(MON).unwrap())).map(|x| x.to).collect();
    assert_eq!(cont, [piece]);
    // Germany's trip id finds both: the Swiss trip from Schaffhausen to Singen, the piece beyond
    assert_eq!(aliases(tt, c), [("d480", 1, TripAlias::WHOLE)]);
    assert_eq!(aliases(tt, piece), [("d480", 0, TripAlias::WHOLE)]);
    // each once a day: Monday the Swiss trip and the piece; Saturday Germany's does not run at all
    assert!(runs(tt, c, MON) && runs(tt, piece, MON));
    assert!(runs(tt, c, SAT) && !runs(tt, piece, SAT));
    assert!(tt.continuations_from(c).iter().all(|x| !tt.service_active(x.service, parse_date(SAT).unwrap())));
}

#[test]
fn a_day_one_feed_runs_and_the_other_does_not() {
    let (imp, _) = joined("days", None);
    let tt = &imp.timetable;
    // the Wednesday without the Swiss trains: Germany's 480 runs whole, under its own id
    let whole = trip(tt, "delfi:d480");
    assert_eq!(calls(tt, whole), ["Schaffhausen", "Singen (Hohentwiel)", "Stuttgart Hbf"]);
    assert!(runs(tt, whole, WED) && !runs(tt, whole, MON) && !runs(tt, whole, SAT));
    assert!(!runs(tt, trip(tt, "delfi:d480#1-2"), WED) && !runs(tt, trip(tt, "c480"), WED));
    assert_eq!(tt.trips[whole as usize].flags & TRIP_PIECE, 0);
    assert_eq!(on(tt, WED), ["cbus", "delfi:d480", "delfi:d600", "delfi:d800"]);
    // in February Germany's feed is over, and the Swiss trains run as ever
    assert_eq!(on(tt, "2026-02-03"), ["c480", "c600", "c800", "cbus"]);
    let line = &imp.join.feeds[1];
    assert_eq!((line.trips_read, line.trips_gone, line.trips_cut, line.pieces, line.trips_fewer_days), (4, 0, 2, 2, 1));
}

#[test]
fn a_bus_pair_without_numbers() {
    let (imp, _) = joined("bus", None);
    let tt = &imp.timetable;
    // the same bus a minute apart, on the same line: the Swiss feed's on the days it runs, Germany's on the others
    let (c, d) = (trip(tt, "cbus"), trip(tt, "delfi:dbus"));
    assert_eq!(calls(tt, c), ["Schaffhausen, Bushof", "Bietingen Zollamt", "Singen, Busbahnhof"]);
    assert_eq!(calls(tt, d), calls(tt, c));
    assert!(runs(tt, c, MON) && !runs(tt, d, MON));
    assert!(!runs(tt, c, SAT) && runs(tt, d, SAT));
    assert_eq!(tt.trip_times(d).to_vec(), [hm(9, 0), hm(9, 0), hm(9, 21), hm(9, 21), hm(9, 36), hm(9, 36)], "times are one feed's, never mixed");
    assert_eq!(aliases(tt, c), [("dbus", 0, TripAlias::WHOLE)]);
    assert!(imp.join.joined.iter().any(|(k, n)| k == "ch / delfi by time, bus" && *n == 1), "{:?}", imp.join.joined);
    // lines of Germany get their category from the route type and the name
    let category = |t: TripIdx| tt.line_category(tt.trip_line_idx(t));
    assert_eq!((category(d), category(trip(tt, "delfi:d800")), category(trip(tt, "delfi:d600#1-2"))), ("B", "IC", "S"));
}

#[test]
fn a_swiss_trip_in_germany_wins() {
    let (imp, _) = joined("abroad", None);
    let tt = &imp.timetable;
    // S6 600 runs from Singen to Radolfzell in the Swiss feed, all of it in Germany: it is the Swiss feed's
    let c = trip(tt, "c600");
    assert_eq!(calls(tt, c), ["Singen (Hohentwiel)", "Radolfzell"]);
    assert!(no_trip(tt, "delfi:d600#0-1"));
    let piece = trip(tt, "delfi:d600#1-2");
    assert_eq!(calls(tt, piece), ["Radolfzell", "Konstanz"]);
    assert_eq!(tt.trip_times(piece).to_vec(), [hm(10, 10), hm(10, 11), hm(10, 30), hm(10, 30)]);
    assert_eq!(on(tt, MON), ["c480", "c600", "c800", "cbus", "delfi:d480#1-2", "delfi:d600#1-2", "delfi:d800"]);
    // Saturday: Germany's 600 is still the Swiss feed's to Radolfzell; its 480 and the Swiss bus do not run
    assert_eq!(on(tt, SAT), ["c480", "c600", "c800", "delfi:d600#1-2", "delfi:d800", "delfi:dbus"]);
}

#[test]
fn trains_that_share_only_their_middle_are_left() {
    let (imp, _) = joined("middle", None);
    let tt = &imp.timetable;
    // 800: Zürich to Radolfzell here, Konstanz to Stuttgart there; neither begins or ends where they meet
    let (c, d) = (trip(tt, "c800"), trip(tt, "delfi:d800"));
    assert_eq!(calls(tt, c).len(), 4);
    assert_eq!(calls(tt, d), ["Konstanz", "Schaffhausen", "Singen (Hohentwiel)", "Stuttgart Hbf"]);
    assert!(runs(tt, c, MON) && runs(tt, d, MON));
    assert!(aliases(tt, c).is_empty() && tt.continuations_from(c).is_empty());
    assert_eq!(imp.join.unclean, [("ch / delfi by number, rail".to_string(), 1)]);
    assert_eq!(imp.join.joined.iter().find(|(k, _)| k == "ch / delfi by number, rail").map(|x| x.1), Some(2));
    // one of three left: over the limit where three trains are enough to say so, and the build fails
    assert!(imp.join.check().is_ok());
    let strict = Limits { rail_pairs_floor: 1, ..LIMITS };
    let err = imp.join.check_against(&strict).unwrap_err().to_string();
    assert!(err.contains("1 of 3 pairs of trains"), "{err}");
}

#[test]
fn an_expired_feed_is_named() {
    // on 10 February Germany's feed ended ten days ago
    let (imp, _) = joined("expired", Some("2026-02-10"));
    let lines: Vec<(&str, bool)> = imp.join.feeds.iter().map(|f| (f.id.as_str(), f.expired)).collect();
    assert_eq!(lines, [("ch", false), ("delfi", true)]);
    assert_eq!(imp.join.feeds[1].end, parse_date("2026-01-31").unwrap());
    assert_eq!(imp.timetable.feeds[1].end_date, parse_date("2026-01-31").unwrap());
    assert_eq!(imp.join.warnings.len(), 1);
    assert!(imp.join.warnings[0].contains("delfi") && imp.join.warnings[0].contains("2026-01-31"), "{}", imp.join.warnings[0]);
    // its trips are in the timetable all the same
    assert!(imp.join.feeds[1].trips > 0);
    assert!(format!("{}", imp.join).contains("EXPIRED"));
    // in January nothing has expired
    let (imp, _) = joined("valid", Some("2026-01-20"));
    assert!(imp.join.warnings.is_empty() && imp.join.feeds.iter().all(|f| !f.expired));
}
