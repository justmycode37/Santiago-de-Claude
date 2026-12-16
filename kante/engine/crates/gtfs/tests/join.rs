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
    let stops = "stop_id,stop_name,stop_lat,stop_lon,location_type,parent_station,platform_code,level_id\r\n".to_string()
        + &q(&[
            &["ch:1:sloid:3424", "Schaffhausen", "47.6980", "8.6330", "", "", "", ""],
            &["de:08335:1000", "Singen (Hohentwiel)", "47.7588", "8.8405", "1", "", "", ""],
            &["de:08335:1000:1:3", "Singen (Hohentwiel)", "47.7589", "8.8406", "", "de:08335:1000", "3", ""],
            &["de:08335:2000:1:1", "Radolfzell", "47.7352", "8.9692", "", "", "1", "E"],
            &["de:08335:6554:1:2", "Konstanz", "47.6590", "9.1770", "", "", "2", ""],
            &["de:08111:6115:1:9", "Stuttgart Hbf", "48.7840", "9.1820", "", "", "9", "U1"],
            &["ch:1:sloid:90100", "Schaffhausen, Bushof", "47.6975", "8.6320", "", "", "", ""],
            // 40 m from the Swiss feed's "Bietingen, Zoll", under another name
            &["de:08335:5001", "Bietingen Zollamt", "47.7303", "8.7203", "", "", "", ""],
            &["de:08335:5002", "Singen, Busbahnhof", "47.7591", "8.8411", "", "", "", ""],
            // an entrance, of no station
            &["000010124205", "Singen (Hohentwiel)", "47.7587", "8.8404", "2", "", "", "E"],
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
            &["dbus", "09:28:00", "09:28:00", "de:08111:6115:1:9", "3"],
            &["dbus", "09:30:00", "09:30:00", "000010124205", "4"],
            &["dbus", "09:36:00", "09:36:00", "de:08335:5002", "5"],
        ]);
    vec![
        ("agency.txt", "agency_id,agency_name,agency_url,agency_timezone\r\n".to_string() + &q(&[&["DB-x", "DB Fernverkehr", "", "Europe/Berlin"]])),
        (
            "routes.txt",
            "route_id,agency_id,route_short_name,route_long_name,route_type,route_color,route_text_color\r\n".to_string()
                + &q(&[&["IC", "DB-x", "IC 87", "", "102", "EC0016", "ffffff"], &["S6", "DB-x", "S6", "", "109", "FFFFFF", "000000"], &["B33", "DB-x", "33", "", "3", "", ""]]),
        ),
        ("stops.txt", stops),
        ("levels.txt", "level_id,level_index\r\n".to_string() + &q(&[&["U1", "-1"], &["E", "0"], &["Z", "0.5"]])),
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
    inputs_of(dir, &swiss(), &german())
}

fn inputs_of(dir: &Path, swiss: &[(&str, String)], german: &[(&str, String)]) -> Vec<FeedInput> {
    let (ch, de) = (dir.join("ch.zip"), dir.join("de.zip"));
    write_zip(&ch, swiss);
    write_zip(&de, german);
    let input = |id: &str, country: &str, zip: PathBuf, kind| FeedInput {
        id: id.into(),
        name: id.into(),
        countries: vec![country.into()],
        timezone: "Europe/Zurich".into(),
        credit: String::new(),
        zip,
        kind,
        registries: Vec::new(),
        min_headway_s: 300,
        infer_continuations: kind == FeedKind::Ifopt,
        colours: Vec::new(),
    };
    vec![input("ch", "ch", ch, FeedKind::Swiss), input("delfi", "de", de, FeedKind::Ifopt)]
}

fn joined(name: &str, today: Option<&str>) -> (Imported, Timetable) {
    let dir = temp_dir(name);
    let inputs = inputs(&dir);
    let alone = import_feeds(&inputs[..1], None).unwrap().timetable;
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
    assert!(alone.trip_aliases.is_empty() && alone.station_aliases.is_empty() && alone.line_colors.is_empty() && alone.stop_levels.is_empty());
    assert!(alone.station_names.is_empty() && alone.station_towns.is_empty() && alone.call_stops.is_empty() && alone.stop_change_secs.is_empty());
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
    // … and what the Swiss feed calls it still finds it; a name both feeds write alike is no other name
    let other = |st| tt.station_alt_names(st).iter().map(|n| (tt.str(n.name), n.feed, n.kind)).collect::<Vec<_>>();
    assert_eq!(other(b), [("Bietingen, Zoll", 0, NAME_OTHER_FEED)]);
    assert!(other(sh).is_empty() && other(singen).is_empty());
    assert!(tt.station_towns.is_empty(), "no registry, no towns");
    // a change at a stop that stands for a whole station takes its time (the feeds here give none: 300 s where
    // trains call, 180 s elsewhere); at a platform, and in Switzerland, the footpaths say it
    let change = |id: &str| tt.stop_change_secs((0..tt.stops.len() as u32).find(|&s| tt.stop_gtfs_id(s) == id).unwrap());
    assert_eq!((change("8014281"), change("de:08335:5001"), change("de:08335:1000:1:3"), change("ch:1:sloid:3424:1:2")), (300, 180, 0, 0));
    assert_eq!(tt.stop_change_secs.len(), tt.stops.len());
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

/// Germany's feed counts IC 480 to the day before (its times past 24:00): its live data names that day, and the
/// alias says how many days later the Swiss trip that stands for it counts the run.
#[test]
fn a_train_one_feed_counts_to_the_day_before() {
    let dir = temp_dir("daybefore");
    let de: Vec<(&str, String)> = german()
        .into_iter()
        .map(|(name, text)| {
            let mut text = text.replace("\"IC\",\"WK\",\"d480\"", "\"IC\",\"DAILY\",\"d480\"");
            for (a, b) in [("08:40:00", "32:40:00"), ("08:55:00\",\"08:58:00", "32:55:00\",\"32:58:00"), ("10:30:00\",\"10:30:00\",\"de:08111", "34:30:00\",\"34:30:00\",\"de:08111")] {
                text = text.replace(&format!("\"d480\",\"{a}"), &format!("\"d480\",\"{b}"));
            }
            (name, text)
        })
        .collect();
    let imp = import_feeds(&inputs_of(&dir, &swiss(), &de), None).unwrap();
    let _ = std::fs::remove_dir_all(&dir);
    let tt = &imp.timetable;
    let c = trip(tt, "c480");
    let piece = trip(tt, "delfi:d480#1-2");
    let shifted = |t| tt.aliases_of_trip(t).iter().map(|a| (tt.str(a.id), a.from, a.to, a.days)).collect::<Vec<_>>();
    assert_eq!(shifted(c), [("d480", 1, TripAlias::WHOLE, 1)]);
    assert_eq!(shifted(piece), [("d480", 0, TripAlias::WHOLE, 0)]);
    // the Swiss trip runs on Monday, Germany's live data names Sunday
    let a = tt.aliases_of_trip(c)[0];
    let monday = parse_date(MON).unwrap();
    assert!(a.service == NONE || tt.service_active(a.service, monday));
    assert!(runs(tt, c, MON) && runs(tt, piece, "2026-01-04"));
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
    // Germany's bus has a stop time at an entrance of no station: no vehicle calls there. And one in Stuttgart,
    // 110 km off, eight minutes before Singen: it does not go there. Both are left out and said.
    let line = &imp.join.feeds[1];
    assert_eq!((line.calls_left_out, line.calls_at_station, line.calls_impossible, line.trips_impossible), (1, 0, 1, 0));
    assert!((0..tt.stops.len() as u32).all(|s| !tt.stop_gtfs_id(s).contains("000010124205")));
    assert!(imp.join.joined.iter().any(|(k, n)| k == "ch / delfi by time, bus" && *n == 1), "{:?}", imp.join.joined);
    // lines of Germany get their category from the route type and the name
    let category = |t: TripIdx| tt.line_category(tt.trip_line_idx(t));
    assert_eq!((category(d), category(trip(tt, "delfi:d800")), category(trip(tt, "delfi:d600#1-2"))), ("B", "IC", "S"));
    // … and keep the colours their feed gives them: not what GTFS takes for none (white, black text); the Swiss
    // feed gives none (its lines' colours come from its region's list, which these feeds have none of)
    let color = |t: TripIdx| tt.line_color(tt.trip_line_idx(t));
    let none = (String::new(), String::new());
    assert_eq!(color(trip(tt, "delfi:d800")), ("EC0016".to_string(), "FFFFFF".to_string()));
    assert_eq!((color(trip(tt, "delfi:d600#1-2")), color(d), color(trip(tt, "c800"))), (none.clone(), none.clone(), none));
    assert_eq!(tt.line_colors.len(), tt.lines.len());
    // a boarding point's floor where its feed says it: one below the street, at the street, and nothing said
    // (the Swiss feed's stops have none: their floors come from the map)
    let level = |id: &str| tt.stop_level((0..tt.stops.len() as u32).find(|&s| tt.stop_gtfs_id(s) == id).expect(id));
    assert_eq!((level("de:08111:6115:1:9"), level("de:08335:2000:1:1"), level("de:08335:6554:1:2")), (Some(-1.0), Some(0.0), None));
    assert_eq!(tt.stop_levels.len(), tt.stops.len());
    assert!((0..tt.stops.len() as u32).filter(|&s| tt.stop_feed(s) == 0).all(|s| tt.stop_level(s).is_none()));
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

/// The Swiss feed's trains name no platform in Germany. DELFI's copies of them, which are gone, did: their word goes
/// with the Swiss trip's call, on the days they ran.
#[test]
fn the_other_feeds_platform_at_a_call() {
    let (imp, _) = joined("platform", None);
    let tt = &imp.timetable;
    let shown = |id: &str, pos: usize, date: &str| tt.call_stop_on(trip(tt, id), pos, parse_date(date).unwrap()).map(|x| (tt.stop_label(x.stop), x.feed));
    // S6 600, Singen to Radolfzell: tracks 3 and 1, as DELFI's 600 has them
    assert_eq!((shown("c600", 0, MON), shown("c600", 1, MON)), (Some(("3", 1)), Some(("1", 1))));
    // … in January: DELFI's feed ends there, the Swiss one runs on
    assert_eq!(shown("c600", 0, "2026-02-02"), None);
    // IC 480 at Singen on the days DELFI's runs (Monday to Friday); nothing at Schaffhausen, where it names its own
    assert_eq!((shown("c480", 2, MON), shown("c480", 2, SAT), shown("c480", 1, MON)), (Some(("3", 1)), None, None));
    // the trip's own stop stays what it was, and nothing is said of a call in Switzerland
    for c in tt.call_stops.iter() {
        let own = tt.pattern_stops(tt.trips[c.trip as usize].pattern)[c.pos as usize];
        assert!(tt.stop_label(own).is_empty() && tt.stops[own as usize].station == tt.stops[c.stop as usize].station);
        assert_eq!((tt.trip_feed(c.trip), &tt.station_country[tt.stops[own as usize].station as usize]), (0, b"de"));
    }
    assert_eq!(imp.join.call_stops, tt.call_stops.len() as u64);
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

// ---------------------------------------------------------------------------
// A second pair of feeds: the train two feeds cut where the other does not call, the train one feed has twice,
// stations that are one place
// ---------------------------------------------------------------------------

fn files(agency: &str, routes: &[&[&str]], stops_head: &str, stops: &[&[&str]], trips: &[&[&str]], stop_times: &[&[&str]], id: &str) -> Vec<(&'static str, String)> {
    vec![
        ("agency.txt", "agency_id,agency_name,agency_url,agency_timezone\r\n".to_string() + &q(&[&[agency, agency, "", "Europe/Zurich"]])),
        ("routes.txt", "route_id,agency_id,route_short_name,route_long_name,route_type\r\n".to_string() + &q(routes)),
        ("stops.txt", stops_head.to_string() + &q(stops)),
        ("calendar.txt", CALENDAR.to_string() + &q(&[&["DAILY", "1", "1", "1", "1", "1", "1", "1", "20260101", "20260131"]])),
        ("trips.txt", TRIPS.to_string() + &q(trips)),
        ("stop_times.txt", STOP_TIMES.to_string() + &q(stop_times)),
        ("feed_info.txt", FEED_INFO.to_string() + &q(&[&[id, "", "DE", "20260101", "20260131", id]])),
    ]
}

/// EC 197 as the Swiss feed has it: Zürich to Bregenz without a call at St. Margrethen. And a bus from the stop in
/// front of St. Gallen's station.
fn swiss_ec() -> Vec<(&'static str, String)> {
    files(
        "11",
        &[&["EC", "11", "EC", "", "102"], &["S5", "11", "S5", "", "109"], &["B151", "11", "151", "", "700"]],
        "stop_id,stop_name,stop_lat,stop_lon,location_type,parent_station,platform_code,original_stop_id,didok\r\n",
        &[
            &["Parent8503000", "Zürich HB", "47.3780", "8.5400", "1", "", "", "ch:1:sloid:3000", "8503000"],
            &["ch:1:sloid:3000:1:7", "Zürich HB", "47.3781", "8.5401", "", "Parent8503000", "7", "ch:1:sloid:3000:1:7", "8503000"],
            &["Parent8506302", "St. Gallen", "47.4233", "9.3695", "1", "", "", "ch:1:sloid:6302", "8506302"],
            &["ch:1:sloid:6302:1:2", "St. Gallen", "47.4233", "9.3696", "", "Parent8506302", "2", "ch:1:sloid:6302:1:2", "8506302"],
            &["Parent8102301", "Bregenz", "47.5030", "9.7400", "1", "", "", "", "8102301"],
            &["8102301", "Bregenz", "47.5030", "9.7400", "", "Parent8102301", "", "", "8102301"],
            &["Parent8003693", "Lindau Reutin (D)", "47.5531", "9.7042", "1", "", "", "", "8003693"],
            &["8003693", "Lindau Reutin (D)", "47.5531", "9.7042", "", "Parent8003693", "", "", "8003693"],
            // the bus stop in front of the station: a station of its own, 90 m from the trains'
            &["Parent8589001", "St. Gallen, Bahnhof", "47.4226", "9.3701", "1", "", "", "ch:1:sloid:89001", "8589001"],
            &["ch:1:sloid:89001:0:1", "St. Gallen, Bahnhof", "47.4226", "9.3701", "", "Parent8589001", "A", "ch:1:sloid:89001:0:1", "8589001"],
            &["Parent8589002", "Xdorf", "47.4400", "9.4000", "1", "", "", "ch:1:sloid:89002", "8589002"],
            &["ch:1:sloid:89002:0:1", "Xdorf", "47.4400", "9.4000", "", "Parent8589002", "", "ch:1:sloid:89002:0:1", "8589002"],
            &["Parent8589003", "Ydorf", "47.4500", "9.4300", "1", "", "", "ch:1:sloid:89003", "8589003"],
            &["ch:1:sloid:89003:0:1", "Ydorf", "47.4500", "9.4300", "", "Parent8589003", "", "ch:1:sloid:89003:0:1", "8589003"],
        ],
        &[&["EC", "DAILY", "c197", "Bregenz", "197", ""], &["S5", "DAILY", "c5", "Lindau", "5", ""], &["B151", "DAILY", "cbus", "Ydorf", "", ""]],
        &[
            &["c197", "17:32:00", "17:32:00", "ch:1:sloid:3000:1:7", "1"],
            &["c197", "18:30:00", "18:32:00", "ch:1:sloid:6302:1:2", "2"],
            &["c197", "18:58:00", "18:58:00", "8102301", "3"],
            &["c5", "07:00:00", "07:00:00", "ch:1:sloid:6302:1:2", "1"],
            &["c5", "07:40:00", "07:40:00", "8003693", "2"],
            &["cbus", "09:00:00", "09:00:00", "ch:1:sloid:89001:0:1", "1"],
            &["cbus", "09:10:00", "09:10:00", "ch:1:sloid:89002:0:1", "2"],
            &["cbus", "09:20:00", "09:20:00", "ch:1:sloid:89003:0:1", "3"],
        ],
        "ch",
    )
}

/// … and as DELFI has it: Zürich to St. Margrethen, St. Margrethen to Lindau (twice: from two operators, one of
/// them with the platform), Lindau to München. Its bus leaves from the station itself.
fn german_ec() -> Vec<(&'static str, String)> {
    let part_b = |id: &'static str, lindau: &'static str| -> Vec<[&'static str; 5]> {
        vec![[id, "18:50:00", "18:50:00", "ch:1:sloid:6400", "1"], [id, "18:58:00", "19:02:00", "at:48:100", "2"], [id, "19:08:00", "19:08:00", lindau, "3"]]
    };
    let mut stop_times: Vec<[&str; 5]> = vec![
        ["dA", "17:32:00", "17:32:00", "ch:1:sloid:3000", "1"],
        ["dA", "18:30:00", "18:32:00", "ch:1:sloid:6302", "2"],
        ["dA", "18:50:00", "18:50:00", "ch:1:sloid:6400", "3"],
    ];
    stop_times.extend(part_b("dB1", "de:09776:1"));
    stop_times.extend(part_b("dB2", "de:09776:1:1:3"));
    stop_times.extend([
        ["dC", "19:10:00", "19:10:00", "de:09776:1:1:3", "1"],
        ["dC", "21:05:00", "21:05:00", "de:09162:6:1:11", "2"],
        ["dbus", "09:00:00", "09:00:00", "ch:1:sloid:6302", "1"],
        ["dbus", "09:10:00", "09:10:00", "de:08999:2", "2"],
        ["dbus", "09:20:00", "09:20:00", "de:08999:3", "3"],
        ["dbus", "09:30:00", "09:30:00", "de:08999:4", "4"],
    ]);
    let stop_times: Vec<&[&str]> = stop_times.iter().map(|r| &r[..]).collect();
    files(
        "DB-x",
        &[&["EC", "DB-x", "EC", "", "102"], &["B151", "DB-x", "151", "", "3"]],
        "stop_id,stop_name,stop_lat,stop_lon,location_type,parent_station,platform_code\r\n",
        &[
            &["ch:1:sloid:3000", "Zürich HB", "47.3780", "8.5400", "", "", ""],
            &["ch:1:sloid:6302", "St. Gallen", "47.4233", "9.3695", "", "", ""],
            &["ch:1:sloid:6400", "St. Margrethen SG", "47.4531", "9.6381", "", "", ""],
            &["at:48:100", "Bregenz", "47.5031", "9.7401", "", "", ""],
            &["de:09776:1", "Lindau-Reutin", "47.5529", "9.7040", "1", "", ""],
            &["de:09776:1:1:3", "Lindau-Reutin", "47.5529", "9.7041", "", "de:09776:1", "3"],
            &["de:09162:6:1:11", "München Hbf", "48.1402", "11.5586", "", "", "11"],
            &["de:08999:2", "Xdorf", "47.4401", "9.4001", "", "", ""],
            &["de:08999:3", "Ydorf", "47.4501", "9.4301", "", "", ""],
            &["de:08999:4", "Zdorf", "47.4600", "9.4600", "", "", ""],
        ],
        &[
            &["EC", "DAILY", "dA", "St. Margrethen", "EC 197", ""],
            &["EC", "DAILY", "dB1", "Lindau", "000197", ""],
            &["EC", "DAILY", "dB2", "Lindau", "197", ""],
            &["EC", "DAILY", "dC", "München", "197", ""],
            &["B151", "DAILY", "dbus", "Zdorf", "", ""],
        ],
        &stop_times,
        "delfi",
    )
}

fn joined_ec(name: &str) -> Imported {
    let dir = temp_dir(name);
    let imported = import_feeds(&inputs_of(&dir, &swiss_ec(), &german_ec()), None).unwrap();
    verify(&imported.timetable).unwrap();
    let _ = std::fs::remove_dir_all(&dir);
    imported
}

fn next(tt: &Timetable, t: TripIdx) -> Vec<&str> {
    tt.continuations_from(t).iter().filter(|x| tt.service_active(x.service, parse_date(MON).unwrap())).map(|x| tt.trip_gtfs_id(x.to)).collect()
}

/// The registry says which town a stop is in: a name that leaves the town out is shown with it, found by what the
/// feed writes and by what the other feed calls the station.
#[test]
fn a_town_in_front_of_a_name() {
    let dir = temp_dir("town");
    let mut german = german_ec();
    let stops = german.iter_mut().find(|f| f.0 == "stops.txt").unwrap();
    stops.1 = stops.1.replace("München Hbf", "Hauptbahnhof").replace("\"Xdorf\"", "\"Xdorf, Mitte\"");
    let mut swiss = swiss_ec();
    let stops = swiss.iter_mut().find(|f| f.0 == "stops.txt").unwrap();
    stops.1 = stops.1.replace("\"Xdorf\"", "\"Xdorf, Mitte\"") + &q(&[&["Parent8000261", "München Hbf", "48.1403", "11.5585", "1", "", "", "", "8000261"], &["8000261", "München Hbf", "48.1403", "11.5585", "", "Parent8000261", "", "", "8000261"]]);
    let times = swiss.iter_mut().find(|f| f.0 == "stop_times.txt").unwrap();
    times.1 += &q(&[&["c5", "09:40:00", "09:40:00", "8000261", "3"]]);
    let mut inputs = inputs_of(&dir, &swiss, &german);
    let zhv = dir.join("zhv.csv");
    std::fs::write(
        &zhv,
        "\"Type\";\"DHID\";\"Parent\";\"Name\";\"Latitude\";\"Longitude\";\"MunicipalityCode\";\"Municipality\"\n\
         \"S\";\"de:09162:6\";\"\";\"Hauptbahnhof\";\"48,1402\";\"11,5586\";\"09162000\";\"München\"\n\
         \"S\";\"de:09776:1\";\"\";\"Lindau-Reutin\";\"47,5529\";\"9,7040\";\"09776116\";\"Lindau (Bodensee)\"\n\
         \"S\";\"de:08999:2\";\"\";\"Xdorf, Mitte\";\"47,4401\";\"9,4001\";\"08999001\";\"Ystadt\"\n",
    )
    .unwrap();
    inputs[1].registries = vec![kante_gtfs::RegistryInput { id: "zhv".into(), format: "zhv".into(), path: zhv }];
    let imp = import_feeds(&inputs, None).unwrap();
    let tt = &imp.timetable;
    verify(tt).unwrap();
    let _ = std::fs::remove_dir_all(&dir);
    let other = |st| tt.station_alt_names(st).iter().map(|n| (tt.str(n.name), n.feed, n.kind)).collect::<Vec<_>>();
    // "Hauptbahnhof" in München: shown with the town, the Swiss feed's station of that name (joined by the name
    // shown), and found by "München Hbf"
    let (m, s) = station(tt, "München Hauptbahnhof");
    assert_eq!((s.didok, tt.station_gtfs_id(m), tt.station_town(m)), (8000261, "de:09162:6", "München"));
    assert_eq!(other(m), [("München Hbf", 0, NAME_OTHER_FEED), ("Hauptbahnhof", 1, NAME_AS_WRITTEN)]);
    // a name that says its town stays as it is ("Lindau-Reutin" in Lindau (Bodensee))
    let (l, _) = station(tt, "Lindau-Reutin");
    assert_eq!((tt.station_town(l), other(l)), ("Lindau (Bodensee)", vec![("Lindau Reutin (D)", 0, NAME_OTHER_FEED)]));
    // a village's stop in the town it belongs to: joined by the name as both feeds write it
    let (x, s) = station(tt, "Ystadt Xdorf, Mitte");
    assert_eq!((s.didok, tt.station_town(x), other(x)), (8589002, "Ystadt", vec![("Xdorf, Mitte", 0, NAME_OTHER_FEED)]));
    // no town where the registry has none (Switzerland's, Austria's stations in a German registry)
    assert_eq!((tt.station_town(station(tt, "Zürich HB").0), tt.station_town(station(tt, "Bregenz").0)), ("", ""));
    assert_eq!(tt.station_towns.len(), tt.stations.len());
}

#[test]
fn a_train_cut_where_the_other_feed_does_not_call() {
    let imp = joined_ec("ec");
    let tt = &imp.timetable;
    // the Swiss feed's train as it is, and after it what the Swiss feed has not: Bregenz to Lindau, Lindau to München
    assert_eq!(on(tt, MON), ["c197", "c5", "cbus", "delfi:dB2#1-2", "delfi:dC", "delfi:dbus#2-3"]);
    let (c, piece, rest) = (trip(tt, "c197"), trip(tt, "delfi:dB2#1-2"), trip(tt, "delfi:dC"));
    assert_eq!(calls(tt, c), ["Zürich HB", "St. Gallen", "Bregenz"]);
    assert_eq!(calls(tt, piece), ["Bregenz", "Lindau-Reutin"]);
    assert_eq!(tt.trip_times(piece).to_vec(), [hm(18, 58), hm(19, 2), hm(19, 8), hm(19, 8)]);
    // one ride from Zürich to München
    assert_eq!((next(tt, c), next(tt, piece), next(tt, rest)), (vec!["delfi:dB2#1-2"], vec!["delfi:dC"], vec![]));
    // DELFI's first part ends at St. Margrethen, where the Swiss train does not call, between St. Gallen and
    // Bregenz: it is the Swiss train to its end. The second shares Bregenz alone with it: its beginning is too.
    assert!(no_trip(tt, "delfi:dA") && no_trip(tt, "delfi:dB2") && no_trip(tt, "delfi:dB2#0-1"));
    assert!((0..tt.stations.len() as u32).all(|s| tt.station_name(s) != "St. Margrethen SG" || tt.station_stops(s).iter().all(|&p| tt.stop_patterns(p).is_empty())));
    assert_eq!(imp.join.ends_given, 3, "dA's end, dB1's and dB2's beginning");
    // every id of DELFI's finds the train
    assert_eq!(aliases(tt, c), [("dA", 0, TripAlias::WHOLE), ("dB1", 1, TripAlias::WHOLE), ("dB2", 1, TripAlias::WHOLE)]);
    assert_eq!(aliases(tt, piece), [("dB1", 0, TripAlias::WHOLE), ("dB2", 0, TripAlias::WHOLE)]);
}

#[test]
fn a_train_one_feed_has_twice() {
    let imp = joined_ec("twice");
    let tt = &imp.timetable;
    // dB1 and dB2 are the same train with the same times: the one that names the platform at Lindau is kept
    assert!(no_trip(tt, "delfi:dB1") && no_trip(tt, "delfi:dB1#1-2"));
    let piece = trip(tt, "delfi:dB2#1-2");
    assert_eq!(tt.stop_label(tt.pattern_stops(tt.trips[piece as usize].pattern)[1]), "3");
    assert_eq!(imp.join.joined.iter().find(|(k, _)| k == "delfi / delfi by number, rail").map(|x| x.1), Some(1), "{:?}", imp.join.joined);
    assert_eq!(imp.join.feeds[1].trips_gone, 2, "dA and dB1");
}

#[test]
fn stations_that_are_one_place() {
    let imp = joined_ec("place");
    let tt = &imp.timetable;
    // two train stations on each other whose names begin alike are one, though the names differ
    let (lindau, s) = station(tt, "Lindau-Reutin");
    assert_eq!((s.didok, tt.station_feed(lindau)), (8003693, 1));
    assert_eq!(calls(tt, trip(tt, "c5")), ["St. Gallen", "Lindau-Reutin"]);
    assert_eq!(imp.join.feeds[1].joined, [2, 0, 4, 0], "by key; by name Bregenz, Xdorf, Ydorf and by place Lindau");
    // the bus stop in front of the station stays a station of its own …
    let (front, _) = station(tt, "St. Gallen, Bahnhof");
    assert_ne!(front, station(tt, "St. Gallen").0);
    // … but DELFI's bus, which leaves from the station, is seen to begin with the Swiss feed's: the Swiss feed's
    // runs, and DELFI's from where that ends
    assert_eq!(calls(tt, trip(tt, "cbus")), ["St. Gallen, Bahnhof", "Xdorf", "Ydorf"]);
    assert_eq!(calls(tt, trip(tt, "delfi:dbus#2-3")), ["Ydorf", "Zdorf"]);
    assert!(no_trip(tt, "delfi:dbus"));
    assert_eq!(next(tt, trip(tt, "cbus")), ["delfi:dbus#2-3"]);
    assert!(imp.join.unclean.is_empty(), "{:?}", imp.join.unclean);
}

/// Two feeds end one bus at two stops of one station, minutes apart: one bus. Two buses that come from two villages
/// and run the last stops together: two.
#[test]
fn a_bus_two_feeds_end_at_two_stops_of_one_place() {
    let dir = temp_dir("bus-ends");
    let (mut swiss, mut german) = (swiss_ec(), german_ec());
    let add = |feed: &mut Vec<(&'static str, String)>, file: &str, rows: &[&[&str]]| feed.iter_mut().find(|f| f.0 == file).unwrap().1 += &q(rows);
    let mut stops: Vec<[String; 9]> = Vec::new();
    for (n, name, lat, lon) in [("89010", "Wdorf, Post", "47.5000", "9.5000"), ("89011", "Wdorf, Mitte", "47.5050", "9.5050"), ("89012", "Wdorf, Bahnhof", "47.5100", "9.5100"), ("89013", "Vdorf", "47.5300", "9.5000")] {
        let (parent, sloid) = (format!("Parent85{n}"), format!("ch:1:sloid:{n}"));
        stops.push([parent.clone(), name.into(), lat.into(), lon.into(), "1".into(), String::new(), String::new(), sloid.clone(), format!("85{n}")]);
        stops.push([format!("{sloid}:0:1"), name.into(), lat.into(), lon.into(), String::new(), parent, String::new(), format!("{sloid}:0:1"), format!("85{n}")]);
    }
    let rows: Vec<Vec<&str>> = stops.iter().map(|r| r.iter().map(|f| f.as_str()).collect()).collect();
    add(&mut swiss, "stops.txt", &rows.iter().map(|r| &r[..]).collect::<Vec<_>>());
    add(&mut swiss, "trips.txt", &[&["B151", "DAILY", "cw1", "Wdorf", "", ""], &["B151", "DAILY", "cw2", "Wdorf", "", ""]]);
    add(
        &mut swiss,
        "stop_times.txt",
        &[
            &["cw1", "10:00:00", "10:00:00", "ch:1:sloid:89010:0:1", "1"],
            &["cw1", "10:05:00", "10:05:00", "ch:1:sloid:89011:0:1", "2"],
            &["cw1", "10:10:00", "10:10:00", "ch:1:sloid:89012:0:1", "3"],
            &["cw2", "11:00:00", "11:00:00", "ch:1:sloid:89013:0:1", "1"],
            &["cw2", "11:05:00", "11:05:00", "ch:1:sloid:89010:0:1", "2"],
            &["cw2", "11:10:00", "11:10:00", "ch:1:sloid:89011:0:1", "3"],
        ],
    );
    add(
        &mut german,
        "stops.txt",
        &[
            &["de:08999:10", "Wdorf, Post", "47.5001", "9.5001", "", "", ""],
            &["de:08999:11", "Wdorf, Mitte", "47.5051", "9.5051", "", "", ""],
            // 110 m from the Swiss feed's "Wdorf, Bahnhof"
            &["de:08999:12", "Wdorf Busbahnhof", "47.5110", "9.5100", "", "", ""],
            &["de:08999:14", "Udorf", "47.4800", "9.5200", "", "", ""],
        ],
    );
    add(&mut german, "trips.txt", &[&["B151", "DAILY", "dw1", "Wdorf", "", ""], &["B151", "DAILY", "dw2", "Wdorf", "", ""]]);
    add(
        &mut german,
        "stop_times.txt",
        &[
            &["dw1", "10:00:00", "10:00:00", "de:08999:10", "1"],
            &["dw1", "10:05:00", "10:05:00", "de:08999:11", "2"],
            &["dw1", "10:13:00", "10:13:00", "de:08999:12", "3"],
            &["dw2", "11:00:00", "11:00:00", "de:08999:14", "1"],
            &["dw2", "11:05:00", "11:05:00", "de:08999:10", "2"],
            &["dw2", "11:10:00", "11:10:00", "de:08999:11", "3"],
        ],
    );
    let imp = import_feeds(&inputs_of(&dir, &swiss, &german), None).unwrap();
    let tt = &imp.timetable;
    verify(tt).unwrap();
    let _ = std::fs::remove_dir_all(&dir);
    // DELFI's bus is the Swiss feed's to its end, three minutes later at another stop of the station
    let c = trip(tt, "cw1");
    assert_eq!(calls(tt, c), ["Wdorf, Post", "Wdorf, Mitte", "Wdorf, Bahnhof"]);
    assert!(no_trip(tt, "delfi:dw1") && no_trip(tt, "delfi:dw1#2-3"));
    assert_eq!(aliases(tt, c), [("dw1", 0, TripAlias::WHOLE)]);
    // the two that come from Vdorf and from Udorf are left as they are
    assert_eq!(calls(tt, trip(tt, "cw2"))[0], "Vdorf");
    assert_eq!(calls(tt, trip(tt, "delfi:dw2"))[0], "Udorf");
    assert_eq!(imp.join.unclean, [("ch / delfi by time, bus".to_string(), 1)]);
    assert_eq!(imp.join.ends_given, 4, "the train's three, and the bus's end");
}

/// Switzerland keeps the rides inside it for its own feed's trips (`Region::inland`): the calls of Germany's trips
/// that stand on Swiss ground say so, and those of the Swiss feed's trips a traveller stays seated through with one
/// of Germany's (a seated ride is judged whole); nothing else in the timetable does. Ground is the country's
/// outline, not the stop's id or its feed.
#[test]
fn another_feeds_calls_inside_switzerland() {
    let mut de = german();
    let mut add = |name: &str, rows: &[&[&str]]| de.iter_mut().find(|f| f.0 == name).unwrap().1.push_str(&q(rows));
    add(
        "stops.txt",
        &[
            // DELFI's own stops in Switzerland, with no country in their ids
            &["000320001", "Zurich Bus Station", "47.380855", "8.537436", "", "", "", ""],
            &["000320002", "Basel SBB (Meret Oppenheim-Street)", "47.545929", "7.588816", "", "", "", ""],
            // Büsingen: Germany, with Switzerland all around and a Swiss number
            &["ch:1:sloid:1101300", "Büsingen, Kirche", "47.696150", "8.687697", "", "", "", ""],
            // a station on the border (at Thayngen): the station and its track 1 inside, its track 2 just outside
            &["de:08335:7777", "Grenzhalt", "47.6864445", "8.6634604", "1", "", "", ""],
            &["de:08335:7777:1:1", "Grenzhalt", "47.6864445", "8.6634604", "", "de:08335:7777", "1", ""],
            &["de:08335:7777:1:2", "Grenzhalt", "47.6863598", "8.6638377", "", "de:08335:7777", "2", ""],
        ],
    );
    add("routes.txt", &[&["FLX", "DB-x", "N401", "", "3", "", ""]]);
    add("trips.txt", &[&["FLX", "DAILY", "dflix", "Stuttgart", "", ""], &["FLX", "DAILY", "dgr1", "Zürich", "", ""], &["FLX", "DAILY", "dgr2", "Zürich", "", ""]]);
    add(
        "stop_times.txt",
        &[
            &["dflix", "01:00:00", "01:00:00", "de:08335:6554:1:2", "1"],
            &["dflix", "01:45:00", "01:45:00", "ch:1:sloid:1101300", "2"],
            &["dflix", "02:40:00", "02:45:00", "000320001", "3"],
            &["dflix", "03:55:00", "04:00:00", "000320002", "4"],
            &["dflix", "06:30:00", "06:30:00", "de:08111:6115:1:9", "5"],
            &["dgr1", "07:00:00", "07:00:00", "de:08335:6554:1:2", "1"],
            &["dgr1", "07:30:00", "07:30:00", "de:08335:7777:1:1", "2"],
            &["dgr1", "08:30:00", "08:30:00", "000320001", "3"],
            &["dgr2", "09:00:00", "09:00:00", "de:08335:6554:1:2", "1"],
            &["dgr2", "09:30:00", "09:30:00", "de:08335:7777:1:2", "2"],
            &["dgr2", "10:30:00", "10:30:00", "000320001", "3"],
        ],
    );
    let dir = temp_dir("inland");
    let inputs = inputs_of(&dir, &swiss(), &de);
    let alone = import_feeds(&inputs[..1], None).unwrap().timetable;
    let imp = import_feeds(&inputs, None).unwrap();
    verify(&imp.timetable).unwrap();
    let _ = std::fs::remove_dir_all(&dir);
    let tt = &imp.timetable;
    let numbers = |t: TripIdx| tt.pattern_flags(tt.trips[t as usize].pattern).iter().map(|&f| inland_of(f)).collect::<Vec<_>>();
    let marked = |t: TripIdx| tt.patterns[tt.trips[t as usize].pattern as usize].marks & PATTERN_INLAND != 0;
    // the coach: Konstanz, Büsingen (Germany), Zürich and Basel (Switzerland: region 1 of the table), Stuttgart
    let coach = trip(tt, "delfi:dflix");
    assert_eq!(calls(tt, coach), ["Konstanz", "Büsingen, Kirche", "Zurich Bus Station", "Basel SBB (Meret Oppenheim-Street)", "Stuttgart Hbf"]);
    assert_eq!((numbers(coach), marked(coach)), (vec![0, 0, 1, 1, 0], true));
    assert_eq!(region::inland_code(region::parse("ch").unwrap()[0]), 1);
    let p = tt.trips[coach as usize].pattern;
    let refused: Vec<_> = (0..5).flat_map(|i| (i + 1..5).map(move |j| (i, j))).filter(|&(i, j)| !tt.ride_offered(p, i, j)).collect();
    assert_eq!(refused, [(2, 3)], "Zürich to Basel, and nothing else");
    // A call is on its station's side of the border, whichever track: so a change of track (live data keeps the
    // station) cannot take it across.
    assert_eq!(calls(tt, trip(tt, "delfi:dgr2")), ["Konstanz", "Grenzhalt", "Zurich Bus Station"]);
    assert_eq!((numbers(trip(tt, "delfi:dgr1")), numbers(trip(tt, "delfi:dgr2"))), (vec![0, 1, 1], vec![0, 1, 1]));
    // Germany's trains at Schaffhausen: one call inside, so every ride on them is offered as before
    for id in ["delfi:d800", "delfi:d480", "delfi:dbus"] {
        let t = trip(tt, id);
        assert!(marked(t) && numbers(t).iter().filter(|&&n| n == 1).count() == 1 && numbers(t)[if id == "delfi:d800" { 1 } else { 0 }] == 1, "{id}: {:?}", numbers(t));
        let (p, n) = (tt.trips[t as usize].pattern, numbers(t).len());
        assert!((0..n).all(|i| (i + 1..n).all(|j| tt.ride_offered(p, i, j))));
    }
    // a piece beyond the border has none
    assert!(!marked(trip(tt, "delfi:d480#1-2")) && numbers(trip(tt, "delfi:d480#1-2")) == [0, 0]);
    // The Swiss feed's IC 480 goes on as that piece, seated: its calls in Switzerland have the number, so a ride
    // boarded there is judged whole. On the Swiss trip alone every ride is offered. No other trip of the Swiss feed
    // has a number, at home or abroad.
    let c480 = trip(tt, "c480");
    assert_eq!(tt.continuations_from(c480).iter().map(|x| x.to).collect::<Vec<_>>(), [trip(tt, "delfi:d480#1-2")]);
    assert_eq!((numbers(c480), marked(c480)), (vec![1, 1, 0], true));
    let p = tt.trips[c480 as usize].pattern;
    assert!((0..3).all(|i| (i + 1..3).all(|j| tt.ride_offered(p, i, j))));
    assert!(!tt.trip_foreign_to(c480, 1) && tt.trip_foreign_to(coach, 1));
    for t in (0..tt.trips.len() as u32).filter(|&t| tt.trip_feed(t) == 0 && tt.trips[t as usize].pattern != p) {
        assert!(!marked(t) && numbers(t).iter().all(|&n| n == 0), "{}", tt.trip_gtfs_id(t));
    }
    // the report counts them by operator
    let lines: Vec<_> = imp.join.inland.iter().map(|l| (l.region.as_str(), l.operator.as_str(), l.trips, l.trips_twice)).collect();
    assert_eq!(lines, [("ch", "DB Fernverkehr", 6, 3)]);
    assert!(imp.join.to_string().contains("rides inside ch are its own feeds' alone"), "{}", imp.join);
    // Switzerland alone: no mark, no number, nothing in the report
    assert!(alone.patterns.iter().all(|p| p.marks == 0) && alone.pattern_flags.iter().all(|&f| inland_of(f) == 0));
}

/// A feed imported alone, under the region table's word on inferred continuations.
fn alone_of(name: &str, files: &[(&str, String)]) -> Imported {
    let dir = temp_dir(name);
    let input = inputs_of(&dir, &swiss_ec(), files).remove(1);
    assert!(input.infer_continuations);
    let imp = import_feeds(&[input], None).unwrap();
    verify(&imp.timetable).unwrap();
    let _ = std::fs::remove_dir_all(&dir);
    imp
}

fn next_on<'a>(tt: &'a Timetable, t: TripIdx, date: &str) -> Vec<&'a str> {
    let mut v: Vec<&str> = tt.continuations_from(t).iter().filter(|x| tt.service_active(x.service, parse_date(date).unwrap())).map(|x| tt.trip_gtfs_id(x.to)).collect();
    v.sort();
    v
}

/// A feed that may have its continuations inferred has its trains in parts tied whatever the number or order of the
/// feeds: here alone, first in the table.
#[test]
fn a_feed_alone_has_its_trains_in_parts_tied() {
    let imp = alone_of("alone-chain", &german_ec());
    let tt = &imp.timetable;
    assert_eq!(next_on(tt, trip(tt, "dA"), MON), ["dB1", "dB2"]);
    assert_eq!((next_on(tt, trip(tt, "dB1"), MON), next_on(tt, trip(tt, "dB2"), MON)), (vec!["dC"], vec!["dC"]));
    assert_eq!(imp.join.chain_links, 4);
}

/// A feed alone keeps its continuations sorted by `from` for `continuations_from`'s search, with the trains it gives
/// in parts chained after its blocks: here the bus's block has the later trips, the chained train the earlier ones.
#[test]
fn a_feed_alone_has_its_continuations_sorted() {
    let mut de = german_ec();
    // (the bus and a second trip of its block, from where it ends)
    let trips = &mut de.iter_mut().find(|f| f.0 == "trips.txt").unwrap().1;
    *trips = trips.replace(&q(&[&["B151", "DAILY", "dbus", "Zdorf", "", ""]]), &q(&[&["B151", "DAILY", "dbus", "Zdorf", "", "K9"], &["B151", "DAILY", "dbus2", "Ydorf", "", "K9"]]));
    de.iter_mut().find(|f| f.0 == "stop_times.txt").unwrap().1.push_str(&q(&[&["dbus2", "09:40:00", "09:40:00", "de:08999:4", "1"], &["dbus2", "09:50:00", "09:50:00", "de:08999:3", "2"]]));
    let imp = alone_of("alone-sorted", &de);
    let tt = &imp.timetable;
    assert_eq!(next_on(tt, trip(tt, "dbus"), MON), ["dbus2"]);
    assert_eq!(next_on(tt, trip(tt, "dA"), MON), ["dB1", "dB2"]);
    assert!(trip(tt, "dA") < trip(tt, "dbus"), "the chained train before the block, by trip");
}

/// A block is one vehicle: after a trip, it goes on as the block's next trip to leave that day, and no other.
#[test]
fn a_block_goes_on_as_its_next_trip_of_the_day() {
    let mut de = files(
        "DB-x",
        &[&["B151", "DB-x", "151", "", "3"]],
        "stop_id,stop_name,stop_lat,stop_lon,location_type,parent_station,platform_code\r\n",
        &[
            &["de:08999:2", "Xdorf", "47.4401", "9.4001", "", "", ""],
            &["de:08999:3", "Ydorf", "47.4501", "9.4301", "", "", ""],
            &["de:08999:4", "Zdorf", "47.4600", "9.4600", "", "", ""],
            &["de:08999:5", "Wdorf", "47.4700", "9.4900", "", "", ""],
        ],
        &[
            &["B151", "DAILY", "x1", "Ydorf", "", "K1"],
            &["B151", "DAILY", "y1", "Zdorf", "", "K1"],
            &["B151", "DAILY", "y2", "Wdorf", "", "K1"],
            &["B151", "DAILY", "x2", "Ydorf", "", "K1"],
            &["B151", "WK", "z1", "Zdorf", "", "K1"],
            &["B151", "DAILY", "z2", "Wdorf", "", "K1"],
        ],
        &[
            &["x1", "09:00:00", "09:00:00", "de:08999:2", "1"],
            &["x1", "10:00:00", "10:00:00", "de:08999:3", "2"],
            &["y1", "10:05:00", "10:05:00", "de:08999:3", "1"],
            &["y1", "10:30:00", "10:30:00", "de:08999:4", "2"],
            &["y2", "10:10:00", "10:10:00", "de:08999:3", "1"],
            &["y2", "10:40:00", "10:40:00", "de:08999:5", "2"],
            &["x2", "11:00:00", "11:00:00", "de:08999:2", "1"],
            &["x2", "12:00:00", "12:00:00", "de:08999:3", "2"],
            &["z1", "12:05:00", "12:05:00", "de:08999:3", "1"],
            &["z1", "12:30:00", "12:30:00", "de:08999:4", "2"],
            &["z2", "12:10:00", "12:10:00", "de:08999:3", "1"],
            &["z2", "12:40:00", "12:40:00", "de:08999:5", "2"],
        ],
        "delfi",
    );
    de.iter_mut().find(|f| f.0 == "calendar.txt").unwrap().1.push_str(&q(&[&["WK", "1", "1", "1", "1", "1", "0", "0", "20260101", "20260131"]]));
    let imp = alone_of("block", &de);
    let tt = &imp.timetable;
    // y2 leaves after y1 on every day x1 runs: the vehicle is y1's
    assert_eq!((next_on(tt, trip(tt, "x1"), MON), next_on(tt, trip(tt, "x1"), SAT)), (vec!["y1"], vec!["y1"]));
    // z1 runs on weekdays alone: on Saturday the vehicle goes on as z2
    assert_eq!((next_on(tt, trip(tt, "x2"), MON), next_on(tt, trip(tt, "x2"), SAT)), (vec!["z1"], vec!["z2"]));
}
