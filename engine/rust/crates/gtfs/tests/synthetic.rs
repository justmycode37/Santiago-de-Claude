//! End-to-end synthetic feed test covering stop/station grouping, atlas join, calendars, patterns, frequencies, transfers, repairs, errors.

use kante_core::{time::parse_date, *};
use kante_gtfs::{import, import_with_report, verify, ImportOptions};
use std::{
    io::Write,
    path::{Path, PathBuf},
};

fn csv(hdr: &str, rows: &str) -> String {
    let body: String = rows
        .lines()
        .map(str::trim)
        .filter(|l| !l.is_empty())
        .map(|l| l.split('|').map(|f| format!("\"{}\"", f.replace('"', "\"\""))).collect::<Vec<_>>().join(",") + "\r\n")
        .collect();
    format!("{hdr}\r\n{body}")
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
    let d = std::env::temp_dir().join(format!("kante-gtfs-test-{name}-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&d);
    std::fs::create_dir_all(&d).unwrap();
    d
}
macro_rules! c { ($($k:ident = $v:literal),* $(,)?) => { $(const $k: &str = $v;)* }; }
c!(
    E15 = "ch:1:sloid:1:1:5",
    GEN = "ch:1:sloid:1_gen:ch:1:sloid:1:1:5_pf:5A-C",
    S1 = "ch:1:sloid:1",
    B1 = "ch:1:sloid:2:0:1",
    B2 = "ch:1:sloid:2:0:2",
    S3 = "ch:1:sloid:3",
    UNUSED = "ch:1:sloid:3:0:9"
);
fn hm(h: i32, m: i32) -> i32 {
    h * 3600 + m * 60
}
fn feed() -> Vec<(&'static str, String)> {
    vec![
        ("agency.txt", csv("agency_id,agency_name,agency_url,agency_timezone", "A1|Test \"Bahn\" AG||Europe/Zurich")),
        ("routes.txt", csv("route_id,agency_id,route_short_name,route_long_name,route_desc,route_type", "R1|A1|S1||S|109\nR2|A1|10||B|700\nR3|A9||Gondel|GB|1300")),
        ("stops.txt", csv("stop_id,stop_name,stop_lat,stop_lon,location_type,parent_station,platform_code,original_stop_id,didok", &format!(
            "P1|Alpha|46.0000|7.0000|1|||{S1}|8500001\n{E15}|Alpha|46.0010|7.0000||P1|5|{E15}|8500001\n\
             {GEN}|Alpha|46.0010|7.0000||P1|5A-C|{E15}|8500001\n{S1}|Alpha|46.0000|7.0000||P1||{S1}|8500001\n\
             P2|Beta, Bahnhof|46.1000|7.1000|1|||ch:1:sloid:2|8500002\n{B1}|Beta, Bahnhof|46.1001|7.1001||P2||{B1}|8500002\n\
             {B2}|Beta, Bahnhof|46.1000|7.1000||P2||{B2}|8500002\nP3|Gamma|46.2000|7.2000|1|||{S3}|8500003\n\
             {S3}|Gamma|46.2000|7.2000||P3||{S3}|8500003\n{UNUSED}|Gamma|46.2001|7.2001||P3|9|{UNUSED}|8500003\n\
             L1|Lone|46.3000|7.3000||||L1|x\nP4|Nowhere|46.4|7.4|1||||"
        ))),
        ("calendar.txt", csv("service_id,monday,tuesday,wednesday,thursday,friday,saturday,sunday,start_date,end_date",
            "WK|1|1|1|1|1|0|0|20260101|20260131\nSA|0|0|0|0|0|1|0|20251201|20260117\nTraCal_1|0|0|0|0|0|0|0|20260101|20260131")),
        ("calendar_dates.txt", csv("service_id,date,exception_type", "WK|20260102|2\nWK|20260103|1\nX1|20260110|1\nTraCal_1|20260105|1\nWK|20270101|1")),
        ("trips.txt", csv("route_id,service_id,trip_id,trip_headsign,trip_short_name,direction_id,block_id,original_trip_id,hints",
            "R1|WK|t1|Gamma|101|0||ch:1:sjyid:1:101|\nR1|WK|t2|Gamma|102|0||ch:1:sjyid:1:102|2 NF VB VR\n\
             R1|WK|t3|Gamma|103|0||ch:1:sjyid:1:103|VB VN VR\nR1|SA|t4|Gamma \"Nord\"||0||ch:1:sjyid:1:101|\n\
             R2|X1|t5|Beta||0|||VK\nR3|WK|t6|Lone||0|||VS\nR1|WK|t7|Alpha|107|1|||VT\n\
             R9|WK|t8||||||\nR1|ZZ|t9||||||\nR1|WK|t10||||||\nR1|WK|t11||||||\nR2|WK|t12|Gamma||0|||")),
        ("stop_times.txt", csv("trip_id,arrival_time,departure_time,stop_id,stop_sequence,pickup_type,drop_off_type", &format!(
            "t1|08:00:00|08:01:00|{E15}|1|0|0\nt1|08:10:00|08:10:00|{B1}|2|0|0\nt1|08:20:00|08:20:00|{S3}|5|0|0\n\
             t2|08:30:00|08:30:00|{S3}|3|0|0\nt2|08:05:00|08:05:00|{E15}|1|0|0\nt2|08:12:00|08:12:00|{B1}|2|0|0\n\
             t3|08:06:00|08:06:00|{E15}|1|0|0\nt3|08:13:00|08:13:00|{B1}|2|0|0\nt3|08:25:00|08:25:00|{S3}|3|0|0\n\
             t4|08:00:00|08:01:00|{GEN}|1|0|0\nt4|08:10:00|08:10:00|{B1}|2|0|0\nt4|08:20:00|08:20:00|{S3}|3|0|0\n\
             t5|24:50:00|25:00:00|L1|1|0|1\nt5|25:30:00|25:30:00|{B2}|2|1|2\nt6|00:00:00|00:00:00|{S3}|1|0|0\nt6|00:04:00|00:04:00|L1|2|0|0\n\
             t7|08:22:00|08:22:00|{S3}|1|0|0\nt7|08:40:00|08:40:00|{S1}|2|0|0\nt11|09:00:00|09:00:00|{S3}|1|0|0\n\
             t12|09:00:00|09:00:00|L1|1|3|0\nt12|||{B2}|2|0|0\nt12|09:20:00||{S3}|3|0|0\nt12|09:15:00|09:16:00|{S1}|4|0|0\n\
             t1|08:00:00|08:00:00|nope|9|0|0\nnope|08:00:00|08:00:00|{S3}|1|0|0"
        ))),
        ("frequencies.txt", csv("trip_id,start_time,end_time,headway_secs,exact_times", "t6|08:00:00|09:00:00|60|0\nt6|10:00:00|10:30:00|900|0\nnope|10:00:00|10:30:00|900|0")),
        ("transfers.txt", csv("from_stop_id,to_stop_id,from_route_id,to_route_id,from_trip_id,to_trip_id,transfer_type,min_transfer_time,service_id", &format!(
            "{E15}|{B1}|||||2|180|\n{E15}|{B1}|||||2|120|\n{S3}|{S3}|||||2|60|\n{S3}|nope|||||2|60|\n{S3}|{UNUSED}|||||2|60|\n\
             {E15}|{B1}|R1|R1|t1|t2|2|300|\n{S3}|{S3}|R1|R1|t1|t7|4||TraCal_1\n{S3}|{S3}|R1|R1|t1|nope|4||TraCal_1\n\
             {S3}|{S3}|R1|R1|t1|t6|4||TraCal_1\n{S3}|{S3}|||||1||"
        ))),
        ("feed_info.txt", csv("feed_publisher_name,feed_publisher_url,feed_lang,feed_start_date,feed_end_date,feed_version", "x||DE|20260101|20260131|v-test")),
    ]
}

fn write_atlas(dir: &Path) {
    for (name, body) in [
        ("traffic-point.csv", "\u{feff}sloid;designation;designationOperational;compassDirection;trafficPointElementType;wgs84East;wgs84North;parentSloidServicePoint\n\
            ch:1:sloid:1:1:5;5;05;;BOARDING_PLATFORM;7.0005;46.0015;ch:1:sloid:1\n\
            ch:1:sloid:2:0:1;K1;25;90.0;BOARDING_PLATFORM;7.1002;46.1002;ch:1:sloid:2\n\
            ch:1:sloid:2:0:2;;02;;BOARDING_PLATFORM;;;ch:1:sloid:2\n"),
        ("sectors.csv", "sloid;type;trafficPointSloid;designation;wgs84East;wgs84North\n\
            a;SECTOR;ch:1:sloid:1:1:5;A;7.0010;46.0020\nb;SECTOR;ch:1:sloid:1:1:5;B;7.0020;46.0030\n\
            c;SECTOR;ch:1:sloid:1:1:5;C;7.0030;46.0040\nd;SECTOR;ch:1:sloid:1:1:5;D;7.0040;46.0050\n"),
        ("prm-platform.csv", "sloid;vehicleAccess\nch:1:sloid:2:0:1;PLATFORM_ACCESS_WITHOUT_ASSISTANCE\n\
            ch:1:sloid:2:0:2;TO_BE_COMPLETED\nch:1:sloid:1:1:5;PLATFORM_ACCESS_WITH_ASSISTANCE_WHEN_NOTIFIED\n"),
    ] { std::fs::write(dir.join(name), body).unwrap(); }
}

#[test]
fn imports_synthetic_feed() {
    let (dir, opts) = (temp_dir("full"), |dir: &Path, atlas: Option<PathBuf>, hw| ImportOptions {
        gtfs_zip: dir.join("gtfs.zip"),
        atlas_dir: atlas,
        min_headway_s: hw,
    });
    write_zip(&dir.join("gtfs.zip"), &feed());
    write_atlas(&dir);
    let (tt, rep) = import_with_report(&opts(&dir, Some(dir.clone()), 300)).unwrap();
    verify(&tt).unwrap();
    assert_eq!(
        (rep.agencies, rep.routes, rep.trip_rows, rep.stop_rows, rep.stop_time_rows, rep.stop_times_resorted),
        (1, 3, 12, 12, 25, true)
    );
    assert_eq!(
        [
            rep.trips_unknown_route,
            rep.trips_unknown_service,
            rep.trips_without_stop_times,
            rep.trips_single_stop,
            rep.stop_times_unknown_trip,
            rep.stop_times_unknown_stop,
            rep.routes_unknown_agency,
            rep.calendar_dates_out_of_range,
            rep.services_only_in_calendar_dates,
            rep.transfers_type2_unknown_stop,
            rep.transfers_type2_not_a_stop,
            rep.transfers_type2_duplicates,
            rep.transfers_type2_trip_specific,
            rep.trip_specific_longer,
            rep.transfers_type1,
        ],
        [1; 15]
    );
    assert_eq!(
        (tt.feed_version.as_str(), tt.start_date, tt.n_days, tt.agencies.len(), tt.agencies[0].name.as_str()),
        ("v-test", parse_date("20260101").unwrap(), 31, 2, "Test \"Bahn\" AG")
    );
    assert_eq!(
        tt.lines.iter().map(|l| (l.name.as_str(), l.category.as_str(), l.mode)).collect::<Vec<_>>(),
        [("S1", "S", Mode::Rail), ("10", "B", Mode::Bus), ("Gondel", "GB", Mode::Cableway)]
    );
    assert_eq!(
        tt.stations.iter().map(|s| s.name.as_str()).collect::<Vec<_>>(),
        ["Alpha", "Beta, Bahnhof", "Gamma", "Lone"]
    );
    assert_eq!(
        (
            rep.stations_without_stops,
            tt.stations[0].didok,
            tt.stations[3].didok,
            tt.stations[0].gtfs_id.as_str(),
            tt.stations[3].gtfs_id.as_str(),
            tt.stops.len()
        ),
        (1, 8500001, 0, "P1", "L1", 7)
    );
    let stop = |id: &str| tt.stops.iter().position(|s| s.gtfs_id == id).unwrap() as u32;
    let st_of = |id: &str| &tt.stops[stop(id) as usize];
    assert!(tt.stops.iter().all(|s| s.gtfs_id != UNUSED));
    for (id, label, sectors, sloid, prec, compass, access, pos) in [
        (E15, "5", "", E15, Precision::Edge, -1, QuayAccess::AssistedOnNotice, LatLon::from_deg(46.0015, 7.0005)),
        (GEN, "5", "A-C", E15, Precision::Edge, -1, QuayAccess::AssistedOnNotice, LatLon::from_deg(46.0030, 7.0020)),
        (S1, "", "", S1, Precision::Station, -1, QuayAccess::Unknown, LatLon::from_deg(46.0000, 7.0000)),
        (B1, "K1", "", B1, Precision::Edge, 90, QuayAccess::Autonomous, LatLon::from_deg(46.1002, 7.1002)),
        (B2, "", "", B2, Precision::EdgeAtStation, -1, QuayAccess::Unknown, tt.stations[1].pos),
        ("L1", "", "", "L1", Precision::Station, -1, QuayAccess::Unknown, LatLon::from_deg(46.3000, 7.3000)),
    ] {
        let s = st_of(id);
        assert_eq!(
            (s.label.as_str(), s.sectors.as_str(), s.sloid.as_str(), s.precision, s.compass, s.access, s.pos),
            (label, sectors, sloid, prec, compass, access, pos),
            "{id}"
        );
    }
    assert_eq!((st_of(E15).station, tt.stations[0].stops.len()), (0, 3));
    assert_eq!(
        (st_of(B1).modes, st_of("L1").modes, tt.stations[2].modes),
        (
            Mode::Rail.bit(),
            Mode::Bus.bit() | Mode::Cableway.bit(),
            Mode::Rail.bit() | Mode::Bus.bit() | Mode::Cableway.bit()
        )
    );
    assert!(tt.stations[0].weight > tt.stations[3].weight && tt.stations[3].weight > 0);
    let (trip, d) = (
        |id: &str| (0..tt.trips.len() as u32).find(|&t| tt.trip_gtfs_id(t) == id).unwrap(),
        |s: &str| parse_date(s).unwrap(),
    );
    let [t1, t2, t3, t4, t5, t7, t12] = ["t1", "t2", "t3", "t4", "t5", "t7", "t12"].map(trip);
    for (tr, day, want) in [
        (t1, "20260101", true),
        (t1, "20260102", false),
        (t1, "20260103", true),
        (t1, "20260104", false),
        (t1, "20260130", true),
        (t1, "20260131", false),
        (t1, "20260201", false),
        (t4, "20260110", true),
        (t4, "20260117", true),
        (t4, "20260124", false),
        (t5, "20260110", true),
        (t5, "20260111", false),
    ] {
        assert_eq!(tt.trip_active(tr, d(day)), want);
    }
    let p1 = tt.trips[t1 as usize].pattern;
    assert_eq!(
        (
            rep.trip_rows_active(&tt, d("20260105")),
            tt.day_index(d("20260110")).trips.len(),
            tt.trips[t2 as usize].pattern,
            t2,
            tt.patterns[p1 as usize].n_trips
        ),
        (8, 2, p1, t1 + 1, 2)
    );
    assert!(
        tt.trip_line(t1).name == "S1"
            && tt.pattern_stops(p1) == [stop(E15), stop(B1), stop(S3)]
            && tt.trips[t3 as usize].pattern != p1
            && tt.trips[t4 as usize].pattern != p1
    );
    assert_eq!(tt.trip_times(t1).to_vec(), [hm(8, 0), hm(8, 1), hm(8, 10), hm(8, 10), hm(8, 20), hm(8, 20)]);
    assert_eq!(tt.trip_times(t2).to_vec(), [hm(8, 5), hm(8, 5), hm(8, 12), hm(8, 12), hm(8, 30), hm(8, 30)]);
    let (tr1, tr4) = (&tt.trips[t1 as usize], &tt.trips[t4 as usize]);
    assert_eq!(
        (
            tt.str(tr1.headsign),
            tt.str(tr1.short_name),
            tt.str(tr1.sjyid),
            tt.str(tr4.headsign),
            tr4.short_name,
            tr4.sjyid,
            &tt.strings[0]
        ),
        ("Gamma", "101", "ch:1:sjyid:1:101", "Gamma \"Nord\"", 0, tr1.sjyid, "")
    );
    assert_eq!(
        tt.pattern_flags(tt.trips[t5 as usize].pattern),
        [FLAG_NO_DROPOFF, FLAG_NO_PICKUP | FLAG_DROPOFF_ON_REQUEST]
    );
    assert_eq!(tt.trip_times(t5).to_vec(), [hm(24, 50), hm(25, 0), hm(25, 30), hm(25, 30)]);
    assert_eq!(
        tt.trip_times(t12).to_vec(),
        [hm(9, 0), hm(9, 0), hm(9, 10), hm(9, 10), hm(9, 20), hm(9, 20), hm(9, 20), hm(9, 20)]
    );
    assert_eq!(
        (tt.pattern_flags(tt.trips[t12 as usize].pattern)[0], rep.times_interpolated, rep.times_clamped),
        (FLAG_PICKUP_ON_REQUEST, 2, 1)
    );
    assert!((0..tt.trips.len() as u32).all(|t| tt.trip_gtfs_id(t) != "t6"));
    let freq: Vec<u32> =
        (0..tt.trips.len() as u32).filter(|&t| tt.trips[t as usize].flags & TRIP_FREQUENCY != 0).collect();
    let want: Vec<i32> = (0..13).map(|k| hm(8, 0) + k * 300).chain([hm(10, 0), hm(10, 15), hm(10, 30)]).collect();
    assert_eq!(
        (freq.len(), rep.frequency_templates, rep.frequency_trips_materialised, rep.frequency_unknown_trip),
        (16, 1, 16, 1)
    );
    assert!(freq.iter().map(|&t| tt.dep(t, 0)).eq(want) && freq.iter().all(|&t| tt.arr(t, 1) - tt.dep(t, 0) == 240));
    assert!(freq
        .windows(2)
        .all(|w| w[1] == w[0] + 1 && tt.trips[w[0] as usize].pattern == tt.trips[w[1] as usize].pattern));
    assert_eq!(
        (tt.trips[freq[0] as usize].headway_s, tt.trips[freq[15] as usize].headway_s, tt.trip_gtfs_id(freq[1])),
        (60, 900, "t6@08:05:00".into())
    );
    let bikes = |t: u32| (tt.trips[t as usize].flags & TRIP_BIKES) >> TRIP_BIKES_SHIFT;
    assert_eq!(
        (
            [t1, t2, t3, t5, t7, freq[0]].map(bikes),
            tt.trips[t1 as usize].flags,
            tt.trips[t1 as usize].headway_s,
            tt.trips[freq[0] as usize].flags & TRIP_FREQUENCY
        ),
        ([0, BIKES_RESERVATION, BIKES_NONE, BIKES_ALLOWED, 0, BIKES_RESERVATION], 0, 0, TRIP_FREQUENCY)
    );
    assert_eq!(
        (
            tt.continuations.len(),
            tt.continuations[0].from,
            tt.continuations[0].to,
            tt.continuations_from(t1).len(),
            rep.continuations_unknown_trip
        ),
        (1, t1, t7, 1, 2)
    );
    assert!(
        tt.service_active(tt.continuations[0].service, d("20260105"))
            && !tt.service_active(tt.continuations[0].service, d("20260106"))
    );
    assert_eq!(
        (
            tt.official_transfer(stop(E15), stop(B1)),
            tt.official_transfer(stop(S3), stop(S3)),
            tt.official_transfer(stop(B1), stop(E15)),
            tt.official_transfers.len()
        ),
        (Some(120), Some(60), None, 2)
    );
    let at_b1 = tt.stop_patterns(stop(B1));
    assert!(at_b1.len() == 3 && at_b1.iter().all(|&(p, pos)| pos == 1 && tt.pattern_stops(p)[1] == stop(B1)));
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
    assert!(verify(&with_times(&[(first + 1, 4, hm(8, 15)), (first + 1, 5, hm(8, 15))]))
        .unwrap_err()
        .to_string()
        .contains("overtakes"));
    assert!(verify(&with_times(&[(first, 3, hm(7, 0))])).unwrap_err().to_string().contains("backwards"));
    for (mutator, needle) in [
        ((|b: &mut Timetable| b.patterns[1].trips_off += 1) as fn(&mut Timetable), "contiguous"),
        (|b| b.pattern_stops[0] = 999, ""),
        (|b| b.official_transfers.swap(0, 1), ""),
    ] {
        let mut bad = tt.clone();
        mutator(&mut bad);
        assert!(verify(&bad).unwrap_err().to_string().contains(needle));
    }
    let tt2 = import(&opts(&dir, None, 300)).unwrap();
    verify(&tt2).unwrap();
    let find = |id: &str| tt2.stops.iter().find(|s| s.gtfs_id == id).unwrap();
    assert_eq!(
        (
            find(E15).pos,
            find(GEN).label.as_str(),
            find(GEN).sectors.as_str(),
            find(B1).label.as_str(),
            find(B1).precision,
            find(B2).precision,
            tt2.trips.len()
        ),
        (LatLon::from_deg(46.0010, 7.0000), "5", "A-C", "", Precision::Edge, Precision::EdgeAtStation, tt.trips.len())
    );
    let tt3 = import(&opts(&dir, Some(dir.clone()), 60)).unwrap();
    assert_eq!(tt3.trips.iter().filter(|t| t.flags & TRIP_FREQUENCY != 0).count(), 64);
    let _ = std::fs::remove_dir_all(&dir);
}
#[test]
fn clear_errors() {
    let dir = temp_dir("errors");
    let opts = |zip: &Path| ImportOptions { gtfs_zip: zip.to_path_buf(), atlas_dir: None, min_headway_s: 300 };
    assert!(format!("{:#}", import(&opts(&dir.join("missing.zip"))).unwrap_err()).contains("missing.zip"));
    let zip = dir.join("no-member.zip");
    write_zip(&zip, &feed().into_iter().filter(|(n, _)| *n != "stop_times.txt").collect::<Vec<_>>());
    assert!(format!("{:#}", import(&opts(&zip)).unwrap_err()).contains("no member stop_times.txt"));
    for (member, column) in [
        ("stop_times.txt", "stop_sequence"),
        ("trips.txt", "service_id"),
        ("stops.txt", "stop_lat"),
        ("routes.txt", "route_type"),
        ("calendar.txt", "friday"),
        ("transfers.txt", "transfer_type"),
    ] {
        let zip = dir.join("no-column.zip");
        let files: Vec<_> = feed()
            .into_iter()
            .map(|(n, b)| if n == member { (n, b.replacen(column, "renamed", 1)) } else { (n, b) })
            .collect();
        write_zip(&zip, &files);
        let err = format!("{:#}", import(&opts(&zip)).unwrap_err());
        assert!(err.contains(member) && err.contains(&format!("missing column '{column}'")));
    }
    let zip = dir.join("minimal.zip");
    let keep = ["agency.txt", "routes.txt", "stops.txt", "calendar.txt", "trips.txt", "stop_times.txt"];
    write_zip(&zip, &feed().into_iter().filter(|(n, _)| keep.contains(n)).collect::<Vec<_>>());
    let tt = import(&opts(&zip)).unwrap();
    verify(&tt).unwrap();
    assert_eq!((tt.start_date, tt.end_date()), (parse_date("20251201").unwrap(), parse_date("20260131").unwrap()));
    assert!(
        tt.continuations.is_empty()
            && tt.official_transfers.is_empty()
            && tt.trips.iter().all(|t| t.flags & TRIP_FREQUENCY == 0)
    );
    let _ = std::fs::remove_dir_all(&dir);
}
