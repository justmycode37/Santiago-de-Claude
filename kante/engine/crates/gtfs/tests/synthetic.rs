//! End-to-end import of a small hand-written feed that exercises the rules of
//! the importer: stop/station grouping, labels and sectors, atlas join,
//! calendars, pattern splitting, frequencies, transfers, repairs and skips.

use kante_core::time::parse_date;
use kante_core::*;
use kante_gtfs::{import_feeds, verify, ColourInput, FeedInput};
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
        w.write_all(b"\xEF\xBB\xBF").unwrap();
        w.write_all(body.as_bytes()).unwrap();
    }
    w.finish().unwrap();
}

fn temp_dir(name: &str) -> PathBuf {
    let d = std::env::temp_dir().join(format!("kante-gtfs-test-{}-{}", name, std::process::id()));
    let _ = std::fs::remove_dir_all(&d);
    std::fs::create_dir_all(&d).unwrap();
    d
}

const E15: &str = "ch:1:sloid:1:1:5";
const GEN: &str = "ch:1:sloid:1_gen:ch:1:sloid:1:1:5_pf:5A-C";
const S1: &str = "ch:1:sloid:1";
const B1: &str = "ch:1:sloid:2:0:1";
const B2: &str = "ch:1:sloid:2:0:2";
const S3: &str = "ch:1:sloid:3";
const UNUSED: &str = "ch:1:sloid:3:0:9";

fn feed() -> Vec<(&'static str, String)> {
    let agency = "agency_id,agency_name,agency_url,agency_timezone\r\n".to_string() + &q(&[&["A1", "Test \"Bahn\" AG", "", "Europe/Zurich"]]);
    let routes = "route_id,agency_id,route_short_name,route_long_name,route_desc,route_type\r\n".to_string()
        + &q(&[&["R1", "A1", "S1", "", "S", "109"], &["R2", "A1", "10", "", "B", "700"], &["R3", "A9", "", "Gondel", "GB", "1300"]]);
    let stops = "stop_id,stop_name,stop_lat,stop_lon,location_type,parent_station,platform_code,original_stop_id,didok\r\n".to_string()
        + &q(&[
            &["P1", "Alpha", "46.0000", "7.0000", "1", "", "", S1, "8500001"],
            &[E15, "Alpha", "46.0010", "7.0000", "", "P1", "5", E15, "8500001"],
            &[GEN, "Alpha", "46.0010", "7.0000", "", "P1", "5A-C", E15, "8500001"],
            &[S1, "Alpha", "46.0000", "7.0000", "", "P1", "", S1, "8500001"],
            &["P2", "Beta, Bahnhof", "46.1000", "7.1000", "1", "", "", "ch:1:sloid:2", "8500002"],
            &[B1, "Beta, Bahnhof", "46.1001", "7.1001", "", "P2", "", B1, "8500002"],
            &[B2, "Beta, Bahnhof", "46.1000", "7.1000", "", "P2", "", B2, "8500002"],
            &["P3", "Gamma", "46.2000", "7.2000", "1", "", "", S3, "8500003"],
            &[S3, "Gamma", "46.2000", "7.2000", "", "P3", "", S3, "8500003"],
            &[UNUSED, "Gamma", "46.2001", "7.2001", "", "P3", "9", UNUSED, "8500003"],
            &["L1", "Lone", "46.3000", "7.3000", "", "", "", "L1", "x"],
            &["P4", "Nowhere", "46.4", "7.4", "1", "", "", "", ""],
        ]);
    let calendar = "service_id,monday,tuesday,wednesday,thursday,friday,saturday,sunday,start_date,end_date\r\n".to_string()
        + &q(&[
            &["WK", "1", "1", "1", "1", "1", "0", "0", "20260101", "20260131"],
            &["SA", "0", "0", "0", "0", "0", "1", "0", "20251201", "20260117"],
            &["TraCal_1", "0", "0", "0", "0", "0", "0", "0", "20260101", "20260131"],
        ]);
    let calendar_dates = "service_id,date,exception_type\r\n".to_string()
        + &q(&[
            &["WK", "20260102", "2"],
            &["WK", "20260103", "1"],
            &["X1", "20260110", "1"],
            &["TraCal_1", "20260105", "1"],
            &["WK", "20270101", "1"],
        ]);
    let trips = "route_id,service_id,trip_id,trip_headsign,trip_short_name,direction_id,block_id,original_trip_id,hints\r\n".to_string()
        + &q(&[
            &["R1", "WK", "t1", "Gamma", "101", "0", "", "ch:1:sjyid:1:101", ""],
            &["R1", "WK", "t2", "Gamma", "102", "0", "", "ch:1:sjyid:1:102", "2 NF VB VR"],
            &["R1", "WK", "t3", "Gamma", "103", "0", "", "ch:1:sjyid:1:103", "VB VN VR"],
            &["R1", "SA", "t4", "Gamma \"Nord\"", "", "0", "", "ch:1:sjyid:1:101", ""],
            &["R2", "X1", "t5", "Beta", "", "0", "", "", "VK"],
            &["R3", "WK", "t6", "Lone", "", "0", "", "", "VS"],
            &["R1", "WK", "t7", "Alpha", "107", "1", "", "", "VT"],
            &["R9", "WK", "t8", "", "", "", "", "", ""],
            &["R1", "ZZ", "t9", "", "", "", "", "", ""],
            &["R1", "WK", "t10", "", "", "", "", "", ""],
            &["R1", "WK", "t11", "", "", "", "", "", ""],
            &["R2", "WK", "t12", "Gamma", "", "0", "", "", ""],
        ]);
    let stop_times = "trip_id,arrival_time,departure_time,stop_id,stop_sequence,pickup_type,drop_off_type\r\n".to_string()
        + &q(&[
            &["t1", "08:00:00", "08:01:00", E15, "1", "0", "0"],
            &["t1", "08:10:00", "08:10:00", B1, "2", "0", "0"],
            &["t1", "08:20:00", "08:20:00", S3, "5", "0", "0"],
            // t2: rows out of order
            &["t2", "08:30:00", "08:30:00", S3, "3", "0", "0"],
            &["t2", "08:05:00", "08:05:00", E15, "1", "0", "0"],
            &["t2", "08:12:00", "08:12:00", B1, "2", "0", "0"],
            // t3 leaves after t2 and arrives before it
            &["t3", "08:06:00", "08:06:00", E15, "1", "0", "0"],
            &["t3", "08:13:00", "08:13:00", B1, "2", "0", "0"],
            &["t3", "08:25:00", "08:25:00", S3, "3", "0", "0"],
            &["t4", "08:00:00", "08:01:00", GEN, "1", "0", "0"],
            &["t4", "08:10:00", "08:10:00", B1, "2", "0", "0"],
            &["t4", "08:20:00", "08:20:00", S3, "3", "0", "0"],
            &["t5", "24:50:00", "25:00:00", "L1", "1", "0", "1"],
            &["t5", "25:30:00", "25:30:00", B2, "2", "1", "2"],
            &["t6", "00:00:00", "00:00:00", S3, "1", "0", "0"],
            &["t6", "00:04:00", "00:04:00", "L1", "2", "0", "0"],
            &["t7", "08:22:00", "08:22:00", S3, "1", "0", "0"],
            &["t7", "08:40:00", "08:40:00", S1, "2", "0", "0"],
            &["t11", "09:00:00", "09:00:00", S3, "1", "0", "0"],
            &["t12", "09:00:00", "09:00:00", "L1", "1", "3", "0"],
            &["t12", "", "", B2, "2", "0", "0"],
            &["t12", "09:20:00", "", S3, "3", "0", "0"],
            &["t12", "09:15:00", "09:16:00", S1, "4", "0", "0"],
            &["t1", "08:00:00", "08:00:00", "nope", "9", "0", "0"],
            &["nope", "08:00:00", "08:00:00", S3, "1", "0", "0"],
        ]);
    let frequencies = "trip_id,start_time,end_time,headway_secs,exact_times\r\n".to_string()
        + &q(&[&["t6", "08:00:00", "09:00:00", "60", "0"], &["t6", "10:00:00", "10:30:00", "900", "0"], &["nope", "10:00:00", "10:30:00", "900", "0"]]);
    let transfers = "from_stop_id,to_stop_id,from_route_id,to_route_id,from_trip_id,to_trip_id,transfer_type,min_transfer_time,service_id\r\n"
        .to_string()
        + &q(&[
            &[E15, B1, "", "", "", "", "2", "180", ""],
            &[E15, B1, "", "", "", "", "2", "120", ""],
            &[S3, S3, "", "", "", "", "2", "60", ""],
            &[S3, "nope", "", "", "", "", "2", "60", ""],
            &[S3, UNUSED, "", "", "", "", "2", "60", ""],
            &[E15, B1, "R1", "R1", "t1", "t2", "2", "300", ""],
            &[S3, S3, "R1", "R1", "t1", "t7", "4", "", "TraCal_1"],
            &[S3, S3, "R1", "R1", "t1", "nope", "4", "", "TraCal_1"],
            &[S3, S3, "R1", "R1", "t1", "t6", "4", "", "TraCal_1"],
            // guaranteed: a stop pair alone, a route pair, a trip pair; a trip the feed has not, a frequency template
            // (no trip of its own in the timetable), a stop without calls
            &[S3, S3, "", "", "", "", "1", "", ""],
            &[B1, S3, "R1", "R2", "", "", "1", "", ""],
            &[S3, S3, "R1", "R1", "t3", "t7", "1", "", ""],
            &[S3, S3, "", "", "nope", "t7", "1", "", ""],
            &[S3, S3, "", "", "t6", "t7", "1", "", ""],
            &[S3, UNUSED, "", "", "", "", "1", "", ""],
            // not possible between t3 and t7: inside the stop pair's guaranteed row
            &[S3, S3, "", "", "t3", "t7", "3", "", ""],
        ]);
    let feed_info = "feed_publisher_name,feed_publisher_url,feed_lang,feed_start_date,feed_end_date,feed_version\r\n".to_string()
        + &q(&[&["x", "", "DE", "20260101", "20260131", "v-test"]]);
    vec![
        ("agency.txt", agency),
        ("routes.txt", routes),
        ("stops.txt", stops),
        ("calendar.txt", calendar),
        ("calendar_dates.txt", calendar_dates),
        ("trips.txt", trips),
        ("stop_times.txt", stop_times),
        ("frequencies.txt", frequencies),
        ("transfers.txt", transfers),
        ("feed_info.txt", feed_info),
    ]
}

fn write_atlas(dir: &Path) {
    std::fs::write(
        dir.join("traffic-point.csv"),
        "\u{feff}sloid;designation;designationOperational;compassDirection;trafficPointElementType;wgs84East;wgs84North;parentSloidServicePoint\n\
         ch:1:sloid:1:1:5;5;05;;BOARDING_PLATFORM;7.0005;46.0015;ch:1:sloid:1\n\
         ch:1:sloid:2:0:1;K1;25;90.0;BOARDING_PLATFORM;7.1002;46.1002;ch:1:sloid:2\n\
         ch:1:sloid:2:0:2;;02;;BOARDING_PLATFORM;;;ch:1:sloid:2\n",
    )
    .unwrap();
    std::fs::write(
        dir.join("sectors.csv"),
        "sloid;type;trafficPointSloid;designation;wgs84East;wgs84North\n\
         a;SECTOR;ch:1:sloid:1:1:5;A;7.0010;46.0020\n\
         b;SECTOR;ch:1:sloid:1:1:5;B;7.0020;46.0030\n\
         c;SECTOR;ch:1:sloid:1:1:5;C;7.0030;46.0040\n\
         d;SECTOR;ch:1:sloid:1:1:5;D;7.0040;46.0050\n",
    )
    .unwrap();
    std::fs::write(
        dir.join("prm-platform.csv"),
        "sloid;vehicleAccess\nch:1:sloid:2:0:1;PLATFORM_ACCESS_WITHOUT_ASSISTANCE\nch:1:sloid:2:0:2;TO_BE_COMPLETED\nch:1:sloid:1:1:5;PLATFORM_ACCESS_WITH_ASSISTANCE_WHEN_NOTIFIED\n",
    )
    .unwrap();
}

fn hm(h: i32, m: i32) -> i32 {
    h * 3600 + m * 60
}

/// Switzerland's feed of the region table, its file at `zip` and the atlas exports in `atlas`.
fn input(zip: &Path, atlas: Option<&Path>, min_headway_s: u32) -> FeedInput {
    let mut i = FeedInput::of(&kante_core::region::CH.feeds[0], zip.to_path_buf(), min_headway_s).unwrap();
    i.registries.extend(atlas.map(|p| kante_gtfs::RegistryInput { id: "atlas".into(), format: "atlas".into(), path: p.to_path_buf() }));
    i
}

fn import(zip: &Path) -> anyhow::Result<Timetable> {
    import_feeds(&[input(zip, None, 300)], None).map(|i| i.timetable)
}

#[test]
fn imports_synthetic_feed() {
    let dir = temp_dir("full");
    let zip = dir.join("gtfs.zip");
    write_zip(&zip, &feed());
    write_atlas(&dir);
    let mut imported = import_feeds(&[input(&zip, Some(&dir), 300)], None).unwrap();
    let (tt, rep) = (imported.timetable, imported.reports.remove(0));
    assert!(imported.join.check().is_ok() && imported.join.warnings.is_empty());
    verify(&tt).unwrap();

    // ---- counts and skips
    assert_eq!((rep.agencies, rep.routes, rep.trip_rows, rep.stop_rows, rep.stop_time_rows), (1, 3, 12, 12, 25));
    assert_eq!((rep.trips_unknown_route, rep.trips_unknown_service), (1, 1));
    assert_eq!((rep.trips_without_stop_times, rep.trips_single_stop), (1, 1));
    assert_eq!((rep.stop_times_unknown_trip, rep.stop_times_unknown_stop), (1, 1));
    assert!(rep.stop_times_resorted);
    assert_eq!(rep.routes_unknown_agency, 1);
    assert_eq!(rep.calendar_dates_out_of_range, 1);
    assert_eq!(rep.services_only_in_calendar_dates, 1);
    assert_eq!(tt.feed_version, "v-test");

    // ---- the feed table and the side arrays of a timetable of one feed, the Swiss one (kante/docs/ARCHITECTURE.md, "Several feeds in one timetable")
    assert_eq!(tt.feeds.len(), 1);
    assert_eq!((tt.feeds[0].id.as_str(), tt.feeds[0].version.as_str(), tt.feeds[0].timezone.as_str()), ("ch", "v-test", "Europe/Zurich"));
    assert_eq!((tt.feeds[0].start_date, tt.feeds[0].end_date), (tt.start_date, tt.end_date()));
    assert_eq!(tt.feeds[0].countries, ["ch", "li"]);
    assert_eq!((tt.stop_feed.len(), tt.stop_source.len()), (tt.stops.len(), tt.stops.len()));
    assert_eq!((tt.station_feed.len(), tt.station_country.len(), tt.station_keys.len()), (tt.stations.len(), tt.stations.len(), tt.stations.len()));
    assert!(tt.trips.iter().all(|t| t.feed == 0) && tt.stop_feed.iter().all(|&f| f == 0) && tt.station_feed.iter().all(|&f| f == 0));
    assert!(tt.trip_aliases.is_empty() && tt.station_aliases.is_empty());
    // a station's key is the SLOID the feed gives its row (the rows "P1"…"P3" have it beside their id); "Lone" has
    // neither a SLOID nor a number: no key, no country
    let keys: Vec<(&str, &str, &str)> = (0..tt.stations.len() as StationIdx).map(|i| (tt.station_gtfs_id(i), tt.station_key(i), tt.station_country(i))).collect();
    assert_eq!(keys, [("P1", "ch:1:sloid:1", "ch"), ("P2", "ch:1:sloid:2", "ch"), ("P3", "ch:1:sloid:3", "ch"), ("L1", "", "")]);
    for (i, s) in tt.stops.iter().enumerate() {
        // a position of its own is the registry's; the stop's point is the feed's
        let src = tt.stop_source(i as u32);
        assert!(src == PosSource::Atlas || src == PosSource::Feed, "{}", tt.stop_gtfs_id(i as u32));
        if s.precision == Precision::Station {
            assert_eq!(src, PosSource::Feed, "{}", tt.stop_gtfs_id(i as u32));
        }
    }
    assert!(tt.stop_source.contains(&PosSource::Atlas));
    assert_eq!((tt.start_date, tt.n_days), (parse_date("20260101").unwrap(), 31));
    assert_eq!(tt.agencies.len(), 2);
    assert_eq!(tt.agency_name(0), "Test \"Bahn\" AG");
    assert_eq!((0..tt.lines.len() as LineIdx).map(|i| (tt.line_name(i), tt.line_category(i), tt.lines[i as usize].mode)).collect::<Vec<_>>(), vec![
        ("S1", "S", Mode::Rail),
        ("10", "B", Mode::Bus),
        ("Gondel", "GB", Mode::Cableway)
    ]);

    // ---- stations and stops
    let names: Vec<&str> = (0..tt.stations.len() as StationIdx).map(|i| tt.station_name(i)).collect();
    assert_eq!(names, vec!["Alpha", "Beta, Bahnhof", "Gamma", "Lone"]);
    assert_eq!(rep.stations_without_stops, 1);
    assert_eq!(tt.stations[0].didok, 8500001);
    assert_eq!(tt.stations[3].didok, 0);
    assert_eq!(tt.station_gtfs_id(0), "P1");
    assert_eq!(tt.station_gtfs_id(3), "L1");
    assert_eq!(tt.stops.len(), 7);
    let stop = |id: &str| (0..tt.stops.len() as u32).find(|&i| tt.stop_gtfs_id(i) == id).unwrap_or_else(|| panic!("no stop {id}"));
    assert!((0..tt.stops.len() as u32).all(|i| tt.stop_gtfs_id(i) != UNUSED));

    let e15_i = stop(E15);
    let e15 = &tt.stops[e15_i as usize];
    assert_eq!((tt.stop_label(e15_i), tt.stop_sectors(e15_i), e15.precision), ("5", "", Precision::Edge));
    assert_eq!(e15.pos, LatLon::from_deg(46.0015, 7.0005)); // atlas wins over GTFS
    assert_eq!(e15.access, QuayAccess::AssistedOnNotice);
    let gen_i = stop(GEN);
    let gen = &tt.stops[gen_i as usize];
    assert_eq!((tt.stop_label(gen_i), tt.stop_sectors(gen_i), tt.stop_sloid(gen_i)), ("5", "A-C", E15));
    assert_eq!(gen.pos, LatLon::from_deg(46.0030, 7.0020)); // centroid of sector points A, B, C
    assert_eq!(gen.precision, Precision::Edge);
    // the registry's sector signs stay, on the first boarding point with the id they hang on (track 5's parts
    // share it); the Swiss feed's lines have no colours
    let signs = |s| tt.sector_points_of(s).iter().map(|p| (p.name(), p.pos)).collect::<Vec<_>>();
    let on = e15_i.min(gen_i);
    assert_eq!(signs(on), [("A", LatLon::from_deg(46.0020, 7.0010)), ("B", LatLon::from_deg(46.0030, 7.0020)), ("C", LatLon::from_deg(46.0040, 7.0030)), ("D", LatLon::from_deg(46.0050, 7.0040))]);
    assert_eq!((tt.sector_points.len(), signs(e15_i.max(gen_i)).len()), (4, 0));
    assert!(tt.line_colors.is_empty() && tt.line_color(0) == (String::new(), String::new()));
    let s1_i = stop(S1);
    let s1 = &tt.stops[s1_i as usize];
    assert_eq!((tt.stop_label(s1_i), s1.precision, s1.compass, s1.access), ("", Precision::Station, -1, QuayAccess::Unknown));
    let b1_i = stop(B1);
    let b1 = &tt.stops[b1_i as usize];
    assert_eq!((tt.stop_label(b1_i), b1.precision, b1.compass, b1.access), ("K1", Precision::Edge, 90, QuayAccess::Autonomous));
    assert_eq!(b1.pos, LatLon::from_deg(46.1002, 7.1002));
    let b2_i = stop(B2);
    let b2 = &tt.stops[b2_i as usize];
    assert_eq!((tt.stop_label(b2_i), b2.precision, b2.access), ("", Precision::EdgeAtStation, QuayAccess::Unknown));
    assert_eq!(b2.pos, tt.stations[1].pos);
    assert_eq!(tt.stops[stop("L1") as usize].precision, Precision::Station);
    assert_eq!(tt.stops[stop(E15) as usize].station, 0);
    assert_eq!(tt.station_stops(0).len(), 3);
    assert_eq!(tt.stops[stop(B1) as usize].modes, Mode::Rail.bit());
    assert_eq!(tt.stops[stop("L1") as usize].modes, Mode::Bus.bit() | Mode::Cableway.bit());
    assert_eq!(tt.stations[2].modes, Mode::Rail.bit() | Mode::Bus.bit() | Mode::Cableway.bit());
    assert!(tt.stations[0].weight > tt.stations[3].weight && tt.stations[3].weight > 0);

    // ---- calendars
    let trip = |id: &str| (0..tt.trips.len() as u32).find(|&t| tt.trip_gtfs_id(t) == id).unwrap_or_else(|| panic!("no trip {id}"));
    let d = |s: &str| parse_date(s).unwrap();
    let t1 = trip("t1");
    assert!(tt.trip_active(t1, d("20260101"))); // Thursday
    assert!(!tt.trip_active(t1, d("20260102"))); // removed
    assert!(tt.trip_active(t1, d("20260103"))); // Saturday, added
    assert!(!tt.trip_active(t1, d("20260104")));
    assert!(tt.trip_active(t1, d("20260130")) && !tt.trip_active(t1, d("20260131")) && !tt.trip_active(t1, d("20260201")));
    let t4 = trip("t4");
    assert!(tt.trip_active(t4, d("20260110")) && tt.trip_active(t4, d("20260117")) && !tt.trip_active(t4, d("20260124")));
    let t5 = trip("t5");
    assert!(tt.trip_active(t5, d("20260110")) && !tt.trip_active(t5, d("20260111")));
    assert_eq!(rep.trip_rows_active(&tt, d("20260105")), 8); // every WK row of trips.txt: t1 t2 t3 t6 t7 t10 t11 t12
    assert_eq!(tt.day_index(d("20260110")).trips.len(), 2);

    // ---- patterns: t1, t2 together; t3 overtakes t2 and is split off
    let (t2, t3) = (trip("t2"), trip("t3"));
    let p1 = tt.trips[t1 as usize].pattern;
    assert_eq!(tt.trips[t2 as usize].pattern, p1);
    assert_ne!(tt.trips[t3 as usize].pattern, p1);
    assert_ne!(tt.trips[t4 as usize].pattern, p1);
    assert_eq!(t2, t1 + 1);
    assert_eq!(tt.pattern_stops(p1), &[stop(E15), stop(B1), stop(S3)]);
    assert_eq!(tt.trip_times(t1).to_vec(), [hm(8, 0), hm(8, 1), hm(8, 10), hm(8, 10), hm(8, 20), hm(8, 20)]);
    assert_eq!(tt.trip_times(t2).to_vec(), [hm(8, 5), hm(8, 5), hm(8, 12), hm(8, 12), hm(8, 30), hm(8, 30)]);
    assert_eq!(tt.patterns[p1 as usize].n_trips, 2);
    assert_eq!(tt.line_name(tt.trip_line_idx(t1)), "S1");
    let tr1 = &tt.trips[t1 as usize];
    assert_eq!((tt.str(tr1.headsign), tt.str(tr1.short_name), tt.str(tr1.sjyid)), ("Gamma", "101", "ch:1:sjyid:1:101"));
    let tr4 = &tt.trips[t4 as usize];
    assert_eq!(tt.str(tr4.headsign), "Gamma \"Nord\"");
    assert_eq!((tr4.short_name, tr4.sjyid), (0, tr1.sjyid)); // empty → index 0; shared sjyid interned once
    assert_eq!(&tt.strings[0], "");

    // flags and overnight times
    let p5 = tt.trips[t5 as usize].pattern;
    assert_eq!(tt.pattern_flags(p5), &[FLAG_NO_DROPOFF, FLAG_NO_PICKUP | FLAG_DROPOFF_ON_REQUEST]);
    assert_eq!(tt.trip_times(t5).to_vec(), [hm(24, 50), hm(25, 0), hm(25, 30), hm(25, 30)]);

    // repaired times: empty row interpolated, half-empty row copied, backwards row clamped
    let t12 = trip("t12");
    assert_eq!(tt.trip_times(t12).to_vec(), [hm(9, 0), hm(9, 0), hm(9, 10), hm(9, 10), hm(9, 20), hm(9, 20), hm(9, 20), hm(9, 20)]);
    assert_eq!(tt.pattern_flags(tt.trips[t12 as usize].pattern)[0], FLAG_PICKUP_ON_REQUEST);
    assert_eq!((rep.times_interpolated, rep.times_clamped), (2, 1));

    // ---- frequencies: 60 s window on a 300 s grid (13 trips) + 900 s window (3 trips)
    assert!((0..tt.trips.len() as u32).all(|t| tt.trip_gtfs_id(t) != "t6"));
    let freq: Vec<u32> = (0..tt.trips.len() as u32).filter(|&t| tt.trips[t as usize].flags & TRIP_FREQUENCY != 0).collect();
    assert_eq!(freq.len(), 16);
    assert_eq!((rep.frequency_templates, rep.frequency_trips_materialised, rep.frequency_unknown_trip), (1, 16, 1));
    let deps: Vec<i32> = freq.iter().map(|&t| tt.dep(t, 0)).collect();
    let mut want: Vec<i32> = (0..13).map(|k| hm(8, 0) + k * 300).collect();
    want.extend([hm(10, 0), hm(10, 15), hm(10, 30)]);
    assert_eq!(deps, want);
    assert!(freq.iter().all(|&t| tt.arr(t, 1) - tt.dep(t, 0) == 240));
    assert_eq!(tt.trips[freq[0] as usize].headway_s, 60);
    assert_eq!(tt.trips[freq[15] as usize].headway_s, 900);
    assert_eq!(tt.trip_gtfs_id(freq[1]), "t6@08:05:00");
    assert!(freq.windows(2).all(|w| w[1] == w[0] + 1 && tt.trips[w[0] as usize].pattern == tt.trips[w[1] as usize].pattern));
    assert_eq!(tt.trips[t1 as usize].flags, 0);
    // bikes, from `hints`: the worst code on the trip wins; VT (bike transport info) alone says nothing
    let bikes = |t: u32| (tt.trips[t as usize].flags & TRIP_BIKES) >> TRIP_BIKES_SHIFT;
    assert_eq!([t1, t2, t3, t5, trip("t7"), freq[0]].map(bikes), [0, BIKES_RESERVATION, BIKES_NONE, BIKES_ALLOWED, 0, BIKES_RESERVATION]);
    assert_eq!(tt.trips[freq[0] as usize].flags & TRIP_FREQUENCY, TRIP_FREQUENCY);
    assert_eq!(tt.trips[t1 as usize].headway_s, 0);

    // ---- transfers
    let t7 = trip("t7");
    assert_eq!(tt.continuations.len(), 1);
    let c = tt.continuations[0];
    assert_eq!((c.from, c.to), (t1, t7));
    assert!(tt.service_active(c.service, d("20260105")) && !tt.service_active(c.service, d("20260106")));
    assert_eq!(tt.continuations_from(t1).len(), 1);
    assert_eq!(rep.continuations_unknown_trip, 2); // unknown id, and a frequency template
    assert_eq!(tt.official_transfer(stop(E15), stop(B1)), Some(120));
    assert_eq!(tt.official_transfer(stop(S3), stop(S3)), Some(60));
    assert_eq!(tt.official_transfer(stop(B1), stop(E15)), None);
    assert_eq!(tt.official_transfers.len(), 2);
    assert_eq!((rep.transfers_type2_unknown_stop, rep.transfers_type2_not_a_stop, rep.transfers_type2_duplicates), (1, 1, 1));
    assert_eq!((rep.transfers_type2_trip_specific, rep.trip_specific_longer, rep.transfers_type1), (1, 1, 6));
    // guaranteed connections: each row by the narrowest side it names; a trip as the timetable's trip, a route as
    // its line
    let line = |name: &str| (0..tt.lines.len() as LineIdx).find(|&i| tt.line_name(i) == name).unwrap();
    let g = |fs, ts, (from_scope, from), (to_scope, to)| Guarantee { from_stop: stop(fs), to_stop: stop(ts), from, to, from_scope, to_scope, pad: [0; 2] };
    use GuaranteeScope::*;
    let mut want = vec![
        g(S3, S3, (Stop, NONE), (Stop, NONE)),
        g(B1, S3, (Line, line("S1")), (Line, line("10"))),
        g(S3, S3, (Trip, t3), (Trip, t7)),
    ];
    want.sort_unstable_by_key(|g| g.key());
    assert_eq!(tt.guarantees.to_vec(), want);
    assert_eq!(tt.guarantees_from(stop(S3)).len(), 2);
    assert_eq!((rep.guarantees_stop, rep.guarantees_line, rep.guarantees_trip), (1, 1, 1));
    assert_eq!((rep.transfers_type1_unknown, rep.guarantees_not_in_timetable), (1, 2));
    // the type 3 row between t3 and t7 at S3 is inside the stop pair's guaranteed row (and is the trip pair's own)
    assert_eq!(rep.transfers_type1_narrower, 1);

    // ---- stop → patterns index
    let at_b1: Vec<StopPattern> = tt.stop_patterns(stop(B1)).to_vec();
    assert_eq!(at_b1.len(), 3);
    assert!(at_b1.iter().all(|sp| sp.pos == 1 && tt.pattern_stops(sp.pattern)[1] == stop(B1)));

    // ---- verify catches broken tables
    // (the table with times changed: (trip, value, time))
    let with_times = |set: &[(u32, usize, i32)]| {
        let mut all = Vec::new();
        for t in 0..tt.trips.len() as u32 {
            let mut x = tt.trip_times(t).to_vec();
            for &(u, i, v) in set {
                if u == t {
                    x[i] = v;
                }
            }
            all.extend(x);
        }
        let mut bad = tt.clone();
        bad.set_times(&all);
        bad
    };
    let first = tt.patterns[p1 as usize].trips_off;
    // t2 now reaches Gamma before t1
    let bad = with_times(&[(first + 1, 4, hm(8, 15)), (first + 1, 5, hm(8, 15))]);
    assert!(verify(&bad).unwrap_err().to_string().contains("overtakes"));
    let bad = with_times(&[(first, 3, hm(7, 0))]);
    assert!(verify(&bad).unwrap_err().to_string().contains("backwards"));
    let mut bad = tt.clone();
    bad.patterns.to_mut()[1].trips_off += 1;
    assert!(verify(&bad).unwrap_err().to_string().contains("contiguous"));
    let mut bad = tt.clone();
    bad.pattern_stops.to_mut()[0] = 999;
    assert!(verify(&bad).is_err());
    let mut bad = tt.clone();
    bad.official_transfers.to_mut().swap(0, 1);
    assert!(verify(&bad).is_err());

    // ---- without atlas: GTFS coordinates, no registry labels
    let tt2 = import(&zip).unwrap();
    verify(&tt2).unwrap();
    let find_i = |id: &str| (0..tt2.stops.len() as u32).find(|&i| tt2.stop_gtfs_id(i) == id).unwrap();
    let find = |id: &str| &tt2.stops[find_i(id) as usize];
    assert_eq!(find(E15).pos, LatLon::from_deg(46.0010, 7.0000));
    assert_eq!((tt2.stop_label(find_i(GEN)), tt2.stop_sectors(find_i(GEN))), ("5", "A-C"));
    assert_eq!((tt2.stop_label(find_i(B1)), find(B1).precision), ("", Precision::Edge)); // edge by id, own GTFS coordinate
    assert_eq!(find(B2).precision, Precision::EdgeAtStation);
    assert_eq!(tt2.trips.len(), tt.trips.len());

    // ---- frequency floor is an option
    let tt3 = import_feeds(&[input(&zip, Some(&dir), 60)], None).unwrap().timetable;
    assert_eq!(tt3.trips.iter().filter(|t| t.flags & TRIP_FREQUENCY != 0).count(), 61 + 3);
    let _ = std::fs::remove_dir_all(&dir);
}

/// A line keeps the colour its feed gives it; else its feed's list gives it one: by operator and number, by where its
/// rides go where the operator has several lines of the number, else the operator's; else it has none.
#[test]
fn line_colours_from_the_lists() {
    let dir = temp_dir("colours");
    let zip = dir.join("gtfs.zip");
    // R2 (bus "10") coloured by the feed
    let files: Vec<_> = feed()
        .into_iter()
        .map(|(n, body)| if n == "routes.txt" { (n, body.replacen("route_type\r\n", "route_type,route_color\r\n", 1).replacen("\"700\"", "\"700\",\"FF0000\"", 1)) } else { (n, body) })
        .collect();
    write_zip(&zip, &files);
    let run = |list: &[u8]| {
        let path = dir.join("colours.tsv");
        std::fs::write(&path, list).unwrap();
        let mut input = input(&zip, None, 300);
        input.colours.push(ColourInput { id: "test".into(), format: "kante-colours".into(), path });
        let imported = import_feeds(&[input], None).unwrap();
        let tt = imported.timetable;
        verify(&tt).unwrap();
        let colour = |name: &str| tt.line_color((0..tt.lines.len() as LineIdx).find(|&i| tt.line_name(i) == name).unwrap()).0;
        (colour("S1"), colour("10"), imported.reports.into_iter().next().unwrap())
    };
    // S1's rides go to Gamma, and one to Alpha: the list's S1 to Gamma is the line's, and the ride to Alpha is counted
    let (s1, bus, rep) = run(b"# a list\ntest \"bahn\" ag\tS1\t00FF00\tGamma;Delta\ntest \"bahn\" ag\tS1\t0000FF\tOmega\ntest \"bahn\" ag\t10\t123456\n");
    assert_eq!((s1.as_str(), bus.as_str()), ("00FF00", "FF0000"));
    assert_eq!((rep.lines_own_colour, rep.lines_listed_colour.clone(), rep.lines_colour_split), (1, vec![("test".to_string(), 1)], 0));
    assert!(rep.rides_colour_unlisted >= 1, "{}", rep.rides_colour_unlisted);
    // two lines of the number among its rides: the operator's colour; a number the list does not have: none
    let (s1, _, rep) = run(b"Test \"Bahn\" AG\tS1\t00FF00\tGamma\nTest \"Bahn\" AG\tS1\t0000FF\tAlpha\ntest \"bahn\" ag\t*\tABCDEF\n");
    assert_eq!((s1.as_str(), rep.lines_colour_split), ("ABCDEF", 1));
    let (s1, _, _) = run(b"test \"bahn\" ag\tS2\t00FF00\n");
    assert_eq!(s1, "");
    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn clear_errors() {
    let dir = temp_dir("errors");
    let err = import(&dir.join("missing.zip")).unwrap_err();
    assert!(format!("{err:#}").contains("missing.zip"), "{err:#}");

    let zip = dir.join("no-member.zip");
    write_zip(&zip, &feed().into_iter().filter(|(n, _)| *n != "stop_times.txt").collect::<Vec<_>>());
    let err = import(&zip).unwrap_err();
    assert!(format!("{err:#}").contains("no member stop_times.txt"), "{err:#}");

    for (member, column) in [("stop_times.txt", "stop_sequence"), ("trips.txt", "service_id"), ("stops.txt", "stop_lat"), ("routes.txt", "route_type"), ("calendar.txt", "friday"), ("transfers.txt", "transfer_type")] {
        let zip = dir.join("no-column.zip");
        let files: Vec<_> = feed().into_iter().map(|(n, body)| if n == member { (n, body.replacen(column, "renamed", 1)) } else { (n, body) }).collect();
        write_zip(&zip, &files);
        let err = format!("{:#}", import(&zip).unwrap_err());
        assert!(err.contains(member) && err.contains(&format!("missing column '{column}'")), "{member}/{column}: {err}");
    }

    // Optional members may be absent; the calendar span then defines the feed range.
    let zip = dir.join("minimal.zip");
    let keep = ["agency.txt", "routes.txt", "stops.txt", "calendar.txt", "trips.txt", "stop_times.txt"];
    write_zip(&zip, &feed().into_iter().filter(|(n, _)| keep.contains(n)).collect::<Vec<_>>());
    let tt = import(&zip).unwrap();
    verify(&tt).unwrap();
    assert_eq!((tt.start_date, tt.end_date()), (parse_date("20251201").unwrap(), parse_date("20260131").unwrap()));
    assert!(tt.continuations.is_empty() && tt.official_transfers.is_empty());
    assert!(tt.trips.iter().all(|t| t.flags & TRIP_FREQUENCY == 0));
    let _ = std::fs::remove_dir_all(&dir);
}
