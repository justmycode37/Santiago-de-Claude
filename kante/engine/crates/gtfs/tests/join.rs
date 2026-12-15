//! End-to-end multi-feed join tests covering every rule of `kante/docs/JOIN.md`.

use kante_core::time::parse_date;
use kante_core::*;
use kante_gtfs::{import_feeds, verify, FeedInput, FeedKind, Imported, Limits, LIMITS};
use std::io::Write;
use std::path::{Path, PathBuf};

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
    let d = std::env::temp_dir().join(format!("kante-gtfs-join-{name}-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&d);
    std::fs::create_dir_all(&d).unwrap();
    d
}

fn append(feed: &mut [(&'static str, String)], file: &str, extra: &str) {
    feed.iter_mut().find(|f| f.0 == file).unwrap().1.push_str(extra);
}

const CAL_H: &str = "service_id,monday,tuesday,wednesday,thursday,friday,saturday,sunday,start_date,end_date\n";
const TRIP_H: &str = "route_id,service_id,trip_id,trip_headsign,trip_short_name,block_id\n";
const ST_H: &str = "trip_id,arrival_time,departure_time,stop_id,stop_sequence\n";
const FI_H: &str = "feed_publisher_name,feed_publisher_url,feed_lang,feed_start_date,feed_end_date,feed_version\n";
const MON: &str = "2026-01-05";
const SAT: &str = "2026-01-10";
const WED: &str = "2026-01-14";

fn swiss() -> Vec<(&'static str, String)> {
    vec![
        ("agency.txt", "agency_id,agency_name,agency_url,agency_timezone\n11,SBB,,Europe/Zurich\n".into()),
        ("routes.txt", "route_id,agency_id,route_short_name,route_long_name,route_desc,route_type\nIC,11,IC,,IC,102\nS6,11,S6,,S,109\nB33,11,33,,B,700\n".into()),
        ("stops.txt", concat!(
            "stop_id,stop_name,stop_lat,stop_lon,location_type,parent_station,platform_code,original_stop_id,didok\n",
            "Parent8503000,Zürich HB,47.3780,8.5400,1,,,ch:1:sloid:3000,8503000\n",
            "ch:1:sloid:3000:1:7,Zürich HB,47.3781,8.5401,,Parent8503000,7,ch:1:sloid:3000:1:7,8503000\n",
            "Parent8503424,Schaffhausen,47.6980,8.6330,1,,,ch:1:sloid:3424,8503424\n",
            "ch:1:sloid:3424:1:2,Schaffhausen,47.6981,8.6331,,Parent8503424,2,ch:1:sloid:3424:1:2,8503424\n",
            "Parent8014281,Singen (Hohentwiel),47.7585,8.8400,1,,,,8014281\n",
            "8014281,Singen (Hohentwiel),47.7585,8.8400,,Parent8014281,,,8014281\n",
            "Parent8014300,Radolfzell,47.7350,8.9690,1,,,,8014300\n",
            "8014300,Radolfzell,47.7350,8.9690,,Parent8014300,,,8014300\n",
            "Parent8590100,\"Schaffhausen, Bushof\",47.6975,8.6320,1,,,ch:1:sloid:90100,8590100\n",
            "ch:1:sloid:90100:0:1,\"Schaffhausen, Bushof\",47.6975,8.6320,,Parent8590100,A,ch:1:sloid:90100:0:1,8590100\n",
            "Parent8090201,\"Bietingen, Zoll\",47.7300,8.7200,1,,,,8090201\n",
            "8090201,\"Bietingen, Zoll\",47.7300,8.7200,,Parent8090201,,,8090201\n",
            "Parent8090202,\"Singen, Busbahnhof\",47.7590,8.8410,1,,,,8090202\n",
            "8090202,\"Singen, Busbahnhof\",47.7590,8.8410,,Parent8090202,,,8090202\n",
        ).into()),
        ("calendar.txt", format!("{CAL_H}DAILY,1,1,1,1,1,1,1,20260101,20260228\nWK,1,1,1,1,1,0,0,20260101,20260228\n")),
        ("calendar_dates.txt", "service_id,date,exception_type\nDAILY,20260114,2\n".into()),
        ("trips.txt", format!("{TRIP_H}IC,DAILY,c480,Singen,480,\nS6,DAILY,c600,Radolfzell,600,\nIC,DAILY,c800,Radolfzell,800,\nB33,WK,cbus,Singen,,\n")),
        ("stop_times.txt", format!("{ST_H}\
            c480,08:00:00,08:00:00,ch:1:sloid:3000:1:7,1\nc480,08:38:00,08:40:00,ch:1:sloid:3424:1:2,2\nc480,08:55:00,08:55:00,8014281,3\n\
            c600,10:00:00,10:00:00,8014281,1\nc600,10:10:00,10:10:00,8014300,2\n\
            c800,12:00:00,12:00:00,ch:1:sloid:3000:1:7,1\nc800,12:38:00,12:40:00,ch:1:sloid:3424:1:2,2\nc800,12:55:00,12:56:00,8014281,3\nc800,13:05:00,13:05:00,8014300,4\n\
            cbus,09:00:00,09:00:00,ch:1:sloid:90100:0:1,1\ncbus,09:20:00,09:20:00,8090201,2\ncbus,09:35:00,09:35:00,8090202,3\n")),
        ("feed_info.txt", format!("{FI_H}ch,,DE,20260101,20260228,ch-test\n")),
    ]
}

fn german() -> Vec<(&'static str, String)> {
    vec![
        ("agency.txt", "agency_id,agency_name,agency_url,agency_timezone\nDB-x,DB Fernverkehr,,Europe/Berlin\n".into()),
        ("routes.txt", "route_id,agency_id,route_short_name,route_long_name,route_type,route_color,route_text_color\nIC,DB-x,IC 87,,102,EC0016,ffffff\nS6,DB-x,S6,,109,FFFFFF,000000\nB33,DB-x,33,,3,,\n".into()),
        ("stops.txt", concat!(
            "stop_id,stop_name,stop_lat,stop_lon,location_type,parent_station,platform_code,level_id\n",
            "ch:1:sloid:3424,Schaffhausen,47.6980,8.6330,,,,\n",
            "de:08335:1000,Singen (Hohentwiel),47.7588,8.8405,1,,,\n",
            "de:08335:1000:1:3,Singen (Hohentwiel),47.7589,8.8406,,de:08335:1000,3,\n",
            "de:08335:2000:1:1,Radolfzell,47.7352,8.9692,,,1,E\n",
            "de:08335:6554:1:2,Konstanz,47.6590,9.1770,,,2,\n",
            "de:08111:6115:1:9,Stuttgart Hbf,48.7840,9.1820,,,9,U1\n",
            "ch:1:sloid:90100,\"Schaffhausen, Bushof\",47.6975,8.6320,,,,\n",
            "de:08335:5001,Bietingen Zollamt,47.7303,8.7203,,,,\n",
            "de:08335:5002,\"Singen, Busbahnhof\",47.7591,8.8411,,,,\n",
            "000010124205,Singen (Hohentwiel),47.7587,8.8404,2,,,E\n",
        ).into()),
        ("levels.txt", "level_id,level_index\nU1,-1\nE,0\nZ,0.5\n".into()),
        ("calendar.txt", format!("{CAL_H}DAILY,1,1,1,1,1,1,1,20260101,20260131\nWK,1,1,1,1,1,0,0,20260101,20260131\n")),
        ("trips.txt", format!("{TRIP_H}IC,WK,d480,Stuttgart Hbf,IC 480,\nS6,DAILY,d600,Konstanz,600,\nIC,DAILY,d800,Stuttgart Hbf,00800,\nB33,DAILY,dbus,Singen,,\n")),
        ("stop_times.txt", format!("{ST_H}\
            d480,08:40:00,08:40:00,ch:1:sloid:3424,1\nd480,08:55:00,08:58:00,de:08335:1000:1:3,2\nd480,10:30:00,10:30:00,de:08111:6115:1:9,3\n\
            d600,10:00:00,10:00:00,de:08335:1000:1:3,1\nd600,10:10:00,10:11:00,de:08335:2000:1:1,2\nd600,10:30:00,10:30:00,de:08335:6554:1:2,3\n\
            d800,12:00:00,12:00:00,de:08335:6554:1:2,1\nd800,12:38:00,12:40:00,ch:1:sloid:3424,2\nd800,12:55:00,12:56:00,de:08335:1000:1:3,3\nd800,14:30:00,14:30:00,de:08111:6115:1:9,4\n\
            dbus,09:00:00,09:00:00,ch:1:sloid:90100,1\ndbus,09:21:00,09:21:00,de:08335:5001,2\ndbus,09:28:00,09:28:00,de:08111:6115:1:9,3\ndbus,09:30:00,09:30:00,000010124205,4\ndbus,09:36:00,09:36:00,de:08335:5002,5\n")),
        ("feed_info.txt", format!("{FI_H}delfi,,DE,20260101,20260131,de-test\n")),
    ]
}

fn feed_files(agency: &str, routes: &str, stops: &str, trips: &str, stop_times: &str, id: &str) -> Vec<(&'static str, String)> {
    vec![
        ("agency.txt", format!("agency_id,agency_name,agency_url,agency_timezone\n{agency},{agency},,Europe/Zurich\n")),
        ("routes.txt", format!("route_id,agency_id,route_short_name,route_long_name,route_type\n{routes}")),
        ("stops.txt", stops.into()),
        ("calendar.txt", format!("{CAL_H}DAILY,1,1,1,1,1,1,1,20260101,20260131\n")),
        ("trips.txt", format!("{TRIP_H}{trips}")),
        ("stop_times.txt", format!("{ST_H}{stop_times}")),
        ("feed_info.txt", format!("{FI_H}{id},,DE,20260101,20260131,{id}\n")),
    ]
}

fn swiss_ec() -> Vec<(&'static str, String)> {
    feed_files(
        "11",
        "EC,11,EC,,102\nS5,11,S5,,109\nB151,11,151,,700\n",
        concat!(
            "stop_id,stop_name,stop_lat,stop_lon,location_type,parent_station,platform_code,original_stop_id,didok\n",
            "Parent8503000,Zürich HB,47.3780,8.5400,1,,,ch:1:sloid:3000,8503000\n",
            "ch:1:sloid:3000:1:7,Zürich HB,47.3781,8.5401,,Parent8503000,7,ch:1:sloid:3000:1:7,8503000\n",
            "Parent8506302,St. Gallen,47.4233,9.3695,1,,,ch:1:sloid:6302,8506302\n",
            "ch:1:sloid:6302:1:2,St. Gallen,47.4233,9.3696,,Parent8506302,2,ch:1:sloid:6302:1:2,8506302\n",
            "Parent8102301,Bregenz,47.5030,9.7400,1,,,,8102301\n8102301,Bregenz,47.5030,9.7400,,Parent8102301,,,8102301\n",
            "Parent8003693,Lindau Reutin (D),47.5531,9.7042,1,,,,8003693\n8003693,Lindau Reutin (D),47.5531,9.7042,,Parent8003693,,,8003693\n",
            "Parent8589001,\"St. Gallen, Bahnhof\",47.4226,9.3701,1,,,ch:1:sloid:89001,8589001\n",
            "ch:1:sloid:89001:0:1,\"St. Gallen, Bahnhof\",47.4226,9.3701,,Parent8589001,A,ch:1:sloid:89001:0:1,8589001\n",
            "Parent8589002,Xdorf,47.4400,9.4000,1,,,ch:1:sloid:89002,8589002\nch:1:sloid:89002:0:1,Xdorf,47.4400,9.4000,,Parent8589002,,ch:1:sloid:89002:0:1,8589002\n",
            "Parent8589003,Ydorf,47.4500,9.4300,1,,,ch:1:sloid:89003,8589003\nch:1:sloid:89003:0:1,Ydorf,47.4500,9.4300,,Parent8589003,,ch:1:sloid:89003:0:1,8589003\n",
        ),
        "EC,DAILY,c197,Bregenz,197,\nS5,DAILY,c5,Lindau,5,\nB151,DAILY,cbus,Ydorf,,\n",
        "c197,17:32:00,17:32:00,ch:1:sloid:3000:1:7,1\nc197,18:30:00,18:32:00,ch:1:sloid:6302:1:2,2\nc197,18:58:00,18:58:00,8102301,3\n\
         c5,07:00:00,07:00:00,ch:1:sloid:6302:1:2,1\nc5,07:40:00,07:40:00,8003693,2\n\
         cbus,09:00:00,09:00:00,ch:1:sloid:89001:0:1,1\ncbus,09:10:00,09:10:00,ch:1:sloid:89002:0:1,2\ncbus,09:20:00,09:20:00,ch:1:sloid:89003:0:1,3\n",
        "ch",
    )
}

fn german_ec() -> Vec<(&'static str, String)> {
    feed_files(
        "DB-x",
        "EC,DB-x,EC,,102\nB151,DB-x,151,,3\n",
        concat!(
            "stop_id,stop_name,stop_lat,stop_lon,location_type,parent_station,platform_code\n",
            "ch:1:sloid:3000,Zürich HB,47.3780,8.5400,,,\nch:1:sloid:6302,St. Gallen,47.4233,9.3695,,,\n",
            "ch:1:sloid:6400,St. Margrethen SG,47.4531,9.6381,,,\nat:48:100,Bregenz,47.5031,9.7401,,,\n",
            "de:09776:1,Lindau-Reutin,47.5529,9.7040,1,,\nde:09776:1:1:3,Lindau-Reutin,47.5529,9.7041,,de:09776:1,3\n",
            "de:09162:6:1:11,München Hbf,48.1402,11.5586,,,11\nde:08999:2,Xdorf,47.4401,9.4001,,,\n",
            "de:08999:3,Ydorf,47.4501,9.4301,,,\nde:08999:4,Zdorf,47.4600,9.4600,,,\n",
        ),
        "EC,DAILY,dA,St. Margrethen,EC 197,\nEC,DAILY,dB1,Lindau,000197,\nEC,DAILY,dB2,Lindau,197,\nEC,DAILY,dC,München,197,\nB151,DAILY,dbus,Zdorf,,\n",
        "dA,17:32:00,17:32:00,ch:1:sloid:3000,1\ndA,18:30:00,18:32:00,ch:1:sloid:6302,2\ndA,18:50:00,18:50:00,ch:1:sloid:6400,3\n\
         dB1,18:50:00,18:50:00,ch:1:sloid:6400,1\ndB1,18:58:00,19:02:00,at:48:100,2\ndB1,19:08:00,19:08:00,de:09776:1,3\n\
         dB2,18:50:00,18:50:00,ch:1:sloid:6400,1\ndB2,18:58:00,19:02:00,at:48:100,2\ndB2,19:08:00,19:08:00,de:09776:1:1:3,3\n\
         dC,19:10:00,19:10:00,de:09776:1:1:3,1\ndC,21:05:00,21:05:00,de:09162:6:1:11,2\n\
         dbus,09:00:00,09:00:00,ch:1:sloid:6302,1\ndbus,09:10:00,09:10:00,de:08999:2,2\ndbus,09:20:00,09:20:00,de:08999:3,3\ndbus,09:30:00,09:30:00,de:08999:4,4\n",
        "delfi",
    )
}

fn inputs_of(dir: &Path, ch: &[(&str, String)], de: &[(&str, String)]) -> Vec<FeedInput> {
    let (ch_p, de_p) = (dir.join("ch.zip"), dir.join("de.zip"));
    write_zip(&ch_p, ch);
    write_zip(&de_p, de);
    let mk = |id: &str, country: &str, zip: PathBuf, kind| FeedInput {
        id: id.into(), name: id.into(), countries: vec![country.into()], timezone: "Europe/Zurich".into(),
        credit: String::new(), zip, kind, registry: None, min_headway_s: 300, infer_continuations: kind == FeedKind::Ifopt, colours: Vec::new(),
    };
    vec![mk("ch", "ch", ch_p, FeedKind::Swiss), mk("delfi", "de", de_p, FeedKind::Ifopt)]
}

fn hm(h: i32, m: i32) -> i32 { h * 3600 + m * 60 }
fn trip(tt: &Timetable, id: &str) -> TripIdx {
    (0..tt.trips.len() as u32).find(|&t| tt.trip_gtfs_id(t) == id).unwrap_or_else(|| panic!("no trip {id}"))
}
fn no_trip(tt: &Timetable, id: &str) -> bool { (0..tt.trips.len() as u32).all(|t| tt.trip_gtfs_id(t) != id) }
fn calls(tt: &Timetable, t: TripIdx) -> Vec<&str> {
    tt.pattern_stops(tt.trips[t as usize].pattern).iter().map(|&s| tt.station_name(tt.stops[s as usize].station)).collect()
}
fn runs(tt: &Timetable, t: TripIdx, date: &str) -> bool { tt.trip_active(t, parse_date(date).unwrap()) }
fn on<'a>(tt: &'a Timetable, date: &str) -> Vec<&'a str> {
    let mut v: Vec<&str> = (0..tt.trips.len() as u32).filter(|&t| runs(tt, t, date)).map(|t| tt.trip_gtfs_id(t)).collect();
    v.sort();
    v
}
fn station<'a>(tt: &'a Timetable, name: &str) -> (StationIdx, &'a Station) {
    let found: Vec<usize> = (0..tt.stations.len()).filter(|&i| tt.station_name(i as StationIdx) == name).collect();
    assert_eq!(found.len(), 1, "stations named {name}");
    (found[0] as StationIdx, &tt.stations[found[0]])
}
fn aliases(tt: &Timetable, t: TripIdx) -> Vec<(&str, u16, u16)> {
    tt.aliases_of_trip(t).iter().map(|a| (tt.str(a.id), a.from, a.to)).collect()
}
fn next_on<'a>(tt: &'a Timetable, t: TripIdx, date: &str) -> Vec<&'a str> {
    let mut v: Vec<&str> = tt.continuations_from(t).iter().filter(|x| tt.service_active(x.service, parse_date(date).unwrap())).map(|x| tt.trip_gtfs_id(x.to)).collect();
    v.sort();
    v
}

#[test]
fn swiss_and_german_join() {
    let dir = temp_dir("main");
    let ins = inputs_of(&dir, &swiss(), &german());
    let alone = import_feeds(&ins[..1], None).unwrap().timetable;
    let imp = import_feeds(&ins, None).unwrap();
    let tt = &imp.timetable;
    verify(tt).unwrap();
    let _ = std::fs::remove_dir_all(&dir);

    // Swiss feed stays first and unchanged
    assert!(tt.stations.len() > alone.stations.len() && tt.trips.len() > alone.trips.len());
    for (i, s) in alone.stations.iter().enumerate() {
        let theirs = alone.station_stops(i as u32);
        assert_eq!((tt.stations[i].didok, &tt.station_stops(i as u32)[..theirs.len()]), (s.didok, theirs));
    }
    for (i, s) in alone.stops.iter().enumerate() {
        assert_eq!((tt.stop_gtfs_id(i as u32), tt.stops[i].station, tt.stop_label(i as u32)), (alone.stop_gtfs_id(i as u32), s.station, alone.stop_label(i as u32)));
    }
    for p in 0..alone.patterns.len() as u32 {
        let (a, b) = (&tt.patterns[p as usize], &alone.patterns[p as usize]);
        assert_eq!((tt.pattern_stops(p), a.trips_off, a.n_trips), (alone.pattern_stops(p), b.trips_off, b.n_trips));
    }
    for t in 0..alone.trips.len() as u32 {
        assert_eq!((tt.trip_gtfs_id(t), tt.trip_times(t).to_vec(), calls(tt, t).len(), tt.trip_feed(t)), (alone.trip_gtfs_id(t), alone.trip_times(t).to_vec(), calls(&alone, t).len(), 0));
        for d in [MON, SAT, WED] { assert_eq!(runs(tt, t, d), runs(&alone, t, d)); }
    }
    assert_eq!((tt.feeds.iter().map(|f| f.id.as_str()).collect::<Vec<_>>(), &tt.feeds[1].countries), (vec!["ch", "delfi"], &vec!["de".to_string()]));
    assert!(alone.trip_aliases.is_empty() && alone.station_aliases.is_empty() && alone.line_colors.is_empty() && alone.stop_levels.is_empty() && alone.station_names.is_empty() && alone.station_towns.is_empty() && alone.call_stops.is_empty() && alone.stop_change_secs.is_empty());

    // Stations joined by key, name, calls; ownership, aliases, alt names, change times
    let (sh, s) = station(tt, "Schaffhausen");
    assert_eq!((s.didok, tt.station_gtfs_id(sh), tt.station_key(sh), tt.station_feed(sh)), (8503424, "Parent8503424", "ch:1:sloid:3424", 0));
    let (singen, s) = station(tt, "Singen (Hohentwiel)");
    assert_eq!((singen, tt.station_gtfs_id(singen), tt.station_key(singen), tt.station_country(singen), tt.station_feed(singen), s.didok), (station(&alone, "Singen (Hohentwiel)").0, "de:08335:1000", "de:08335:1000", "de", 1, 8014281));
    assert_eq!(tt.aliases_of_station(singen).iter().map(|a| (tt.str(a.id), a.feed)).collect::<Vec<_>>(), [("Parent8014281", 0)]);
    let stops: Vec<_> = tt.station_stops(singen).iter().map(|&p| (tt.stop_gtfs_id(p), tt.stop_label(p), tt.stops[p as usize].precision)).collect();
    assert!(stops.contains(&("8014281", "", Precision::Station)) && stops.contains(&("de:08335:1000:1:3", "3", Precision::Edge)));
    let (b, s) = station(tt, "Bietingen Zollamt");
    assert!((0..tt.stations.len() as u32).all(|s| tt.station_name(s) != "Bietingen, Zoll") && (b, s.didok) == (station(&alone, "Bietingen, Zoll").0, 8090201));
    let other = |st| tt.station_alt_names(st).iter().map(|n| (tt.str(n.name), n.feed, n.kind)).collect::<Vec<_>>();
    assert!(other(b) == [("Bietingen, Zoll", 0, NAME_OTHER_FEED)] && other(sh).is_empty() && other(singen).is_empty() && tt.station_towns.is_empty());
    let change = |id: &str| tt.stop_change_secs((0..tt.stops.len() as u32).find(|&s| tt.stop_gtfs_id(s) == id).unwrap());
    assert_eq!((change("8014281"), change("de:08335:5001"), change("de:08335:1000:1:3"), change("ch:1:sloid:3424:1:2"), tt.stop_change_secs.len()), (300, 180, 0, 0, tt.stops.len()));
    assert!(station(tt, "Stuttgart Hbf").0 as usize >= alone.stations.len());
    let line = &imp.join.feeds[1];
    assert_eq!((line.joined, line.stations, imp.join.unjoined_busy), ([2, 0, 3, 1], 2, 0));

    // Cut train (IC 480): piece, continuation, aliases, day differences
    let (c, piece) = (trip(tt, "c480"), trip(tt, "delfi:d480#1-2"));
    assert_eq!((calls(tt, c), calls(tt, piece)), (vec!["Zürich HB", "Schaffhausen", "Singen (Hohentwiel)"], vec!["Singen (Hohentwiel)", "Stuttgart Hbf"]));
    assert_eq!((tt.trip_times(piece).to_vec(), tt.stop_label(tt.pattern_stops(tt.trips[piece as usize].pattern)[0]), tt.trip_feed(piece), tt.trip_raw_id(piece), tt.trips[piece as usize].flags & TRIP_PIECE), (vec![hm(8, 55), hm(8, 58), hm(10, 30), hm(10, 30)], "3", 1, "d480", TRIP_PIECE));
    assert_eq!((next_on(tt, c, MON), next_on(tt, c, SAT)), (vec!["delfi:d480#1-2"], vec![]));
    assert_eq!((aliases(tt, c), aliases(tt, piece)), (vec![("d480", 1, TripAlias::WHOLE)], vec![("d480", 0, TripAlias::WHOLE)]));
    assert!(runs(tt, c, MON) && runs(tt, piece, MON) && runs(tt, c, SAT) && !runs(tt, piece, SAT));

    // Wednesday without CH trains; February after DE feed ends
    let whole = trip(tt, "delfi:d480");
    assert_eq!((calls(tt, whole), tt.trips[whole as usize].flags & TRIP_PIECE), (vec!["Schaffhausen", "Singen (Hohentwiel)", "Stuttgart Hbf"], 0));
    assert!(runs(tt, whole, WED) && !runs(tt, whole, MON) && !runs(tt, whole, SAT) && !runs(tt, piece, WED) && !runs(tt, c, WED));
    assert_eq!((on(tt, WED), on(tt, "2026-02-03")), (vec!["cbus", "delfi:d480", "delfi:d600", "delfi:d800"], vec!["c480", "c600", "c800", "cbus"]));
    assert_eq!((line.trips_read, line.trips_gone, line.trips_cut, line.pieces, line.trips_fewer_days), (4, 0, 2, 2, 1));

    // Bus pair by time, entrance/impossible-call drops, categories, colours, levels
    let (cb, db) = (trip(tt, "cbus"), trip(tt, "delfi:dbus"));
    assert_eq!((calls(tt, cb), calls(tt, db)), (vec!["Schaffhausen, Bushof", "Bietingen Zollamt", "Singen, Busbahnhof"], vec!["Schaffhausen, Bushof", "Bietingen Zollamt", "Singen, Busbahnhof"]));
    assert!(runs(tt, cb, MON) && !runs(tt, db, MON) && !runs(tt, cb, SAT) && runs(tt, db, SAT));
    assert_eq!((tt.trip_times(db).to_vec(), aliases(tt, cb)), (vec![hm(9, 0), hm(9, 0), hm(9, 21), hm(9, 21), hm(9, 36), hm(9, 36)], vec![("dbus", 0, TripAlias::WHOLE)]));
    assert_eq!((line.calls_left_out, line.calls_at_station, line.calls_impossible, line.trips_impossible), (1, 0, 1, 0));
    assert!((0..tt.stops.len() as u32).all(|s| !tt.stop_gtfs_id(s).contains("000010124205")) && imp.join.joined.iter().any(|(k, n)| k == "ch / delfi by time, bus" && *n == 1));
    let cat = |t: TripIdx| tt.line_category(tt.trip_line_idx(t));
    let col = |t: TripIdx| tt.line_color(tt.trip_line_idx(t));
    let none = (String::new(), String::new());
    assert_eq!((cat(db), cat(trip(tt, "delfi:d800")), cat(trip(tt, "delfi:d600#1-2"))), ("B", "IC", "S"));
    assert_eq!((col(trip(tt, "delfi:d800")), col(trip(tt, "delfi:d600#1-2")), col(db), col(trip(tt, "c800")), tt.line_colors.len()), (("EC0016".into(), "FFFFFF".into()), none.clone(), none.clone(), none, tt.lines.len()));
    let lvl = |id: &str| tt.stop_level((0..tt.stops.len() as u32).find(|&s| tt.stop_gtfs_id(s) == id).unwrap());
    assert_eq!((lvl("de:08111:6115:1:9"), lvl("de:08335:2000:1:1"), lvl("de:08335:6554:1:2"), tt.stop_levels.len()), (Some(-1.0), Some(0.0), None, tt.stops.len()));
    assert!((0..tt.stops.len() as u32).filter(|&s| tt.stop_feed(s) == 0).all(|s| tt.stop_level(s).is_none()));

    // Swiss trip abroad wins (S6 600) + call_stops platforms from loser
    let (c600, p600) = (trip(tt, "c600"), trip(tt, "delfi:d600#1-2"));
    assert!(no_trip(tt, "delfi:d600#0-1") && calls(tt, c600) == ["Singen (Hohentwiel)", "Radolfzell"] && calls(tt, p600) == ["Radolfzell", "Konstanz"]);
    assert_eq!((tt.trip_times(p600).to_vec(), on(tt, MON), on(tt, SAT)), (vec![hm(10, 10), hm(10, 11), hm(10, 30), hm(10, 30)], vec!["c480", "c600", "c800", "cbus", "delfi:d480#1-2", "delfi:d600#1-2", "delfi:d800"], vec!["c480", "c600", "c800", "delfi:d600#1-2", "delfi:d800", "delfi:dbus"]));
    let shown = |id: &str, pos: usize, d: &str| tt.call_stop_on(trip(tt, id), pos, parse_date(d).unwrap()).map(|x| (tt.stop_label(x.stop), x.feed));
    assert_eq!((shown("c600", 0, MON), shown("c600", 1, MON), shown("c600", 0, "2026-02-02")), (Some(("3", 1)), Some(("1", 1)), None));
    assert_eq!((shown("c480", 2, MON), shown("c480", 2, SAT), shown("c480", 1, MON), imp.join.call_stops), (Some(("3", 1)), None, None, tt.call_stops.len() as u64));
    for cs in tt.call_stops.iter() {
        let own = tt.pattern_stops(tt.trips[cs.trip as usize].pattern)[cs.pos as usize];
        assert!(tt.stop_label(own).is_empty() && tt.stops[own as usize].station == tt.stops[cs.stop as usize].station && tt.trip_feed(cs.trip) == 0 && &tt.station_country[tt.stops[own as usize].station as usize] == b"de");
    }

    // Middle-only overlap (800) stays unclean and trips check_against
    let (c800, d800) = (trip(tt, "c800"), trip(tt, "delfi:d800"));
    assert!(calls(tt, c800).len() == 4 && calls(tt, d800) == ["Konstanz", "Schaffhausen", "Singen (Hohentwiel)", "Stuttgart Hbf"] && runs(tt, c800, MON) && runs(tt, d800, MON) && aliases(tt, c800).is_empty() && tt.continuations_from(c800).is_empty());
    assert_eq!((imp.join.unclean.clone(), imp.join.joined.iter().find(|(k, _)| k == "ch / delfi by number, rail").map(|x| x.1)), (vec![("ch / delfi by number, rail".into(), 1)], Some(2)));
    assert!(imp.join.check().is_ok());
    assert!(imp.join.check_against(&Limits { rail_pairs_floor: 1, ..LIMITS }).unwrap_err().to_string().contains("1 of 3 pairs of trains"));
}

#[test]
fn day_before_and_expiry() {
    let dir = temp_dir("daybefore");
    let de: Vec<_> = german().into_iter().map(|(n, mut t)| {
        t = t.replace("IC,WK,d480", "IC,DAILY,d480");
        for (a, b) in [("08:40:00", "32:40:00"), ("08:55:00,08:58:00", "32:55:00,32:58:00"), ("10:30:00,10:30:00,de:08111", "34:30:00,34:30:00,de:08111")] {
            t = t.replace(&format!("d480,{a}"), &format!("d480,{b}"));
        }
        (n, t)
    }).collect();
    let imp = import_feeds(&inputs_of(&dir, &swiss(), &de), Some(parse_date("2026-02-10").unwrap())).unwrap();
    let tt = &imp.timetable;
    let (c, piece) = (trip(tt, "c480"), trip(tt, "delfi:d480#1-2"));
    let shifted = |t| tt.aliases_of_trip(t).iter().map(|a| (tt.str(a.id), a.from, a.to, a.days)).collect::<Vec<_>>();
    assert_eq!((shifted(c), shifted(piece)), (vec![("d480", 1, TripAlias::WHOLE, 1)], vec![("d480", 0, TripAlias::WHOLE, 0)]));
    let a = tt.aliases_of_trip(c)[0];
    assert!((a.service == NONE || tt.service_active(a.service, parse_date(MON).unwrap())) && runs(tt, c, MON) && runs(tt, piece, "2026-01-04"));
    // Expired feed warning on 2026-02-10, none on 2026-01-20
    assert_eq!(imp.join.feeds.iter().map(|f| (f.id.as_str(), f.expired)).collect::<Vec<_>>(), [("ch", false), ("delfi", true)]);
    assert!(imp.join.warnings.len() == 1 && imp.join.warnings[0].contains("delfi") && imp.join.warnings[0].contains("2026-01-31") && imp.join.feeds[1].trips > 0 && format!("{}", imp.join).contains("EXPIRED"));
    let valid = import_feeds(&inputs_of(&dir, &swiss(), &de), Some(parse_date("2026-01-20").unwrap())).unwrap();
    assert!(valid.join.warnings.is_empty() && valid.join.feeds.iter().all(|f| !f.expired));
    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn ec_overhang_twins_and_places() {
    let dir = temp_dir("ec");
    let imp = import_feeds(&inputs_of(&dir, &swiss_ec(), &german_ec()), None).unwrap();
    let tt = &imp.timetable;
    verify(tt).unwrap();
    let _ = std::fs::remove_dir_all(&dir);

    // Overhanging cut train (EC 197), same-feed duplicate (dB1/dB2), and place join (Lindau, St. Gallen)
    assert_eq!(on(tt, MON), ["c197", "c5", "cbus", "delfi:dB2#1-2", "delfi:dC", "delfi:dbus#2-3"]);
    let (c, piece, rest) = (trip(tt, "c197"), trip(tt, "delfi:dB2#1-2"), trip(tt, "delfi:dC"));
    assert_eq!((calls(tt, c), calls(tt, piece), tt.trip_times(piece).to_vec()), (vec!["Zürich HB", "St. Gallen", "Bregenz"], vec!["Bregenz", "Lindau-Reutin"], vec![hm(18, 58), hm(19, 2), hm(19, 8), hm(19, 8)]));
    assert_eq!((next_on(tt, c, MON), next_on(tt, piece, MON), next_on(tt, rest, MON)), (vec!["delfi:dB2#1-2"], vec!["delfi:dC"], vec![]));
    assert!(no_trip(tt, "delfi:dA") && no_trip(tt, "delfi:dB1") && no_trip(tt, "delfi:dB1#1-2") && no_trip(tt, "delfi:dB2") && no_trip(tt, "delfi:dB2#0-1"));
    assert!((0..tt.stations.len() as u32).all(|s| tt.station_name(s) != "St. Margrethen SG" || tt.station_stops(s).iter().all(|&p| tt.stop_patterns(p).is_empty())));
    assert_eq!((imp.join.ends_given, aliases(tt, c), aliases(tt, piece)), (3, vec![("dA", 0, TripAlias::WHOLE), ("dB1", 1, TripAlias::WHOLE), ("dB2", 1, TripAlias::WHOLE)], vec![("dB1", 0, TripAlias::WHOLE), ("dB2", 0, TripAlias::WHOLE)]));
    assert_eq!((tt.stop_label(tt.pattern_stops(tt.trips[piece as usize].pattern)[1]), imp.join.feeds[1].trips_gone), ("3", 2));
    assert_eq!(imp.join.joined.iter().find(|(k, _)| k == "delfi / delfi by number, rail").map(|x| x.1), Some(1));
    let (lindau, s) = station(tt, "Lindau-Reutin");
    assert_eq!((s.didok, tt.station_feed(lindau), calls(tt, trip(tt, "c5")), imp.join.feeds[1].joined), (8003693, 1, vec!["St. Gallen", "Lindau-Reutin"], [2, 0, 4, 0]));
    assert!(station(tt, "St. Gallen, Bahnhof").0 != station(tt, "St. Gallen").0 && no_trip(tt, "delfi:dbus") && imp.join.unclean.is_empty());
    assert_eq!((calls(tt, trip(tt, "cbus")), calls(tt, trip(tt, "delfi:dbus#2-3")), next_on(tt, trip(tt, "cbus"), MON)), (vec!["St. Gallen, Bahnhof", "Xdorf", "Ydorf"], vec!["Ydorf", "Zdorf"], vec!["delfi:dbus#2-3"]));
}

#[test]
fn town_prefix_and_bus_ends() {
    let dir = temp_dir("town-bus");
    let (mut ch, mut de) = (swiss_ec(), german_ec());
    let s = &mut de.iter_mut().find(|f| f.0 == "stops.txt").unwrap().1;
    *s = s.replace("München Hbf", "Hauptbahnhof").replace(",Xdorf,", ",\"Xdorf, Mitte\",");
    let s = &mut ch.iter_mut().find(|f| f.0 == "stops.txt").unwrap().1;
    *s = s.replace(",Xdorf,", ",\"Xdorf, Mitte\",") + "Parent8000261,München Hbf,48.1403,11.5585,1,,,,8000261\n8000261,München Hbf,48.1403,11.5585,,Parent8000261,,,8000261\n";
    append(&mut ch, "stop_times.txt", "c5,09:40:00,09:40:00,8000261,3\n");
    // Bus ends at two stops of one place (cw1/dw1 -> 1 bus) vs two villages (cw2/dw2 -> 2 buses)
    for (n, name, lat, lon) in [("89010", "Wdorf, Post", "47.5000", "9.5000"), ("89011", "Wdorf, Mitte", "47.5050", "9.5050"), ("89012", "Wdorf, Bahnhof", "47.5100", "9.5100"), ("89013", "Vdorf", "47.5300", "9.5000")] {
        append(&mut ch, "stops.txt", &format!("Parent85{n},\"{name}\",{lat},{lon},1,,,ch:1:sloid:{n},85{n}\nch:1:sloid:{n}:0:1,\"{name}\",{lat},{lon},,Parent85{n},,ch:1:sloid:{n}:0:1,85{n}\n"));
    }
    append(&mut ch, "trips.txt", "B151,DAILY,cw1,Wdorf,,\nB151,DAILY,cw2,Wdorf,,\n");
    append(&mut ch, "stop_times.txt", "cw1,10:00:00,10:00:00,ch:1:sloid:89010:0:1,1\ncw1,10:05:00,10:05:00,ch:1:sloid:89011:0:1,2\ncw1,10:10:00,10:10:00,ch:1:sloid:89012:0:1,3\ncw2,11:00:00,11:00:00,ch:1:sloid:89013:0:1,1\ncw2,11:05:00,11:05:00,ch:1:sloid:89010:0:1,2\ncw2,11:10:00,11:10:00,ch:1:sloid:89011:0:1,3\n");
    append(&mut de, "stops.txt", "de:08999:10,\"Wdorf, Post\",47.5001,9.5001,,,\nde:08999:11,\"Wdorf, Mitte\",47.5051,9.5051,,,\nde:08999:12,Wdorf Busbahnhof,47.5110,9.5100,,,\nde:08999:14,Udorf,47.4800,9.5200,,,\n");
    append(&mut de, "trips.txt", "B151,DAILY,dw1,Wdorf,,\nB151,DAILY,dw2,Wdorf,,\n");
    append(&mut de, "stop_times.txt", "dw1,10:00:00,10:00:00,de:08999:10,1\ndw1,10:05:00,10:05:00,de:08999:11,2\ndw1,10:13:00,10:13:00,de:08999:12,3\ndw2,11:00:00,11:00:00,de:08999:14,1\ndw2,11:05:00,11:05:00,de:08999:10,2\ndw2,11:10:00,11:10:00,de:08999:11,3\n");
    let mut ins = inputs_of(&dir, &ch, &de);
    let zhv = dir.join("zhv.csv");
    std::fs::write(&zhv, "\"Type\";\"DHID\";\"Parent\";\"Name\";\"Latitude\";\"Longitude\";\"MunicipalityCode\";\"Municipality\"\n\"S\";\"de:09162:6\";\"\";\"Hauptbahnhof\";\"48,1402\";\"11,5586\";\"09162000\";\"München\"\n\"S\";\"de:09776:1\";\"\";\"Lindau-Reutin\";\"47,5529\";\"9,7040\";\"09776116\";\"Lindau (Bodensee)\"\n\"S\";\"de:08999:2\";\"\";\"Xdorf, Mitte\";\"47,4401\";\"9,4001\";\"08999001\";\"Ystadt\"\n").unwrap();
    ins[1].registry = Some(zhv);
    let imp = import_feeds(&ins, None).unwrap();
    let tt = &imp.timetable;
    verify(tt).unwrap();
    let _ = std::fs::remove_dir_all(&dir);

    let other = |st| tt.station_alt_names(st).iter().map(|n| (tt.str(n.name), n.feed, n.kind)).collect::<Vec<_>>();
    let (m, s) = station(tt, "München Hauptbahnhof");
    assert_eq!((s.didok, tt.station_gtfs_id(m), tt.station_town(m), other(m)), (8000261, "de:09162:6", "München", vec![("München Hbf", 0, NAME_OTHER_FEED), ("Hauptbahnhof", 1, NAME_AS_WRITTEN)]));
    let (l, _) = station(tt, "Lindau-Reutin");
    assert_eq!((tt.station_town(l), other(l)), ("Lindau (Bodensee)", vec![("Lindau Reutin (D)", 0, NAME_OTHER_FEED)]));
    let (x, s) = station(tt, "Ystadt Xdorf, Mitte");
    assert_eq!((s.didok, tt.station_town(x), other(x)), (8589002, "Ystadt", vec![("Xdorf, Mitte", 0, NAME_OTHER_FEED)]));
    assert_eq!((tt.station_town(station(tt, "Zürich HB").0), tt.station_town(station(tt, "Bregenz").0), tt.station_towns.len()), ("", "", tt.stations.len()));
    let c = trip(tt, "cw1");
    assert!(calls(tt, c) == ["Wdorf, Post", "Wdorf, Mitte", "Wdorf, Bahnhof"] && no_trip(tt, "delfi:dw1") && no_trip(tt, "delfi:dw1#2-3") && aliases(tt, c) == [("dw1", 0, TripAlias::WHOLE)]);
    assert_eq!((calls(tt, trip(tt, "cw2"))[0], calls(tt, trip(tt, "delfi:dw2"))[0], imp.join.unclean.clone(), imp.join.ends_given), ("Vdorf", "Udorf", vec![("ch / delfi by time, bus".into(), 1)], 4));
}

#[test]
fn another_feeds_calls_inside_switzerland() {
    let mut de = german();
    append(&mut de, "stops.txt", "000320001,Zurich Bus Station,47.380855,8.537436,,,,\n000320002,Basel SBB (Meret Oppenheim-Street),47.545929,7.588816,,,,\nch:1:sloid:1101300,\"Büsingen, Kirche\",47.696150,8.687697,,,,\nde:08335:7777,Grenzhalt,47.6864445,8.6634604,1,,,\nde:08335:7777:1:1,Grenzhalt,47.6864445,8.6634604,,de:08335:7777,1,\nde:08335:7777:1:2,Grenzhalt,47.6863598,8.6638377,,de:08335:7777,2,\n");
    append(&mut de, "routes.txt", "FLX,DB-x,N401,,3,,\n");
    append(&mut de, "trips.txt", "FLX,DAILY,dflix,Stuttgart,,\nFLX,DAILY,dgr1,Zürich,,\nFLX,DAILY,dgr2,Zürich,,\n");
    append(&mut de, "stop_times.txt", "dflix,01:00:00,01:00:00,de:08335:6554:1:2,1\ndflix,01:45:00,01:45:00,ch:1:sloid:1101300,2\ndflix,02:40:00,02:45:00,000320001,3\ndflix,03:55:00,04:00:00,000320002,4\ndflix,06:30:00,06:30:00,de:08111:6115:1:9,5\ndgr1,07:00:00,07:00:00,de:08335:6554:1:2,1\ndgr1,07:30:00,07:30:00,de:08335:7777:1:1,2\ndgr1,08:30:00,08:30:00,000320001,3\ndgr2,09:00:00,09:00:00,de:08335:6554:1:2,1\ndgr2,09:30:00,09:30:00,de:08335:7777:1:2,2\ndgr2,10:30:00,10:30:00,000320001,3\n");
    let dir = temp_dir("inland");
    let ins = inputs_of(&dir, &swiss(), &de);
    let alone = import_feeds(&ins[..1], None).unwrap().timetable;
    let imp = import_feeds(&ins, None).unwrap();
    let tt = &imp.timetable;
    verify(tt).unwrap();
    let _ = std::fs::remove_dir_all(&dir);
    let numbers = |t: TripIdx| tt.pattern_flags(tt.trips[t as usize].pattern).iter().map(|&f| inland_of(f)).collect::<Vec<_>>();
    let marked = |t: TripIdx| tt.patterns[tt.trips[t as usize].pattern as usize].marks & PATTERN_INLAND != 0;
    let coach = trip(tt, "delfi:dflix");
    assert_eq!((calls(tt, coach), numbers(coach), marked(coach), region::inland_code(region::parse("ch").unwrap()[0])), (vec!["Konstanz", "Büsingen, Kirche", "Zurich Bus Station", "Basel SBB (Meret Oppenheim-Street)", "Stuttgart Hbf"], vec![0, 0, 1, 1, 0], true, 1));
    let p = tt.trips[coach as usize].pattern;
    assert_eq!((0..5).flat_map(|i| (i + 1..5).map(move |j| (i, j))).filter(|&(i, j)| !tt.ride_offered(p, i, j)).collect::<Vec<_>>(), [(2, 3)]);
    assert_eq!((calls(tt, trip(tt, "delfi:dgr2")), numbers(trip(tt, "delfi:dgr1")), numbers(trip(tt, "delfi:dgr2"))), (vec!["Konstanz", "Grenzhalt", "Zurich Bus Station"], vec![0, 1, 1], vec![0, 1, 1]));
    for id in ["delfi:d800", "delfi:d480", "delfi:dbus"] {
        let t = trip(tt, id);
        let (p, n) = (tt.trips[t as usize].pattern, numbers(t).len());
        assert!(marked(t) && numbers(t).iter().filter(|&&x| x == 1).count() == 1 && numbers(t)[if id == "delfi:d800" { 1 } else { 0 }] == 1 && (0..n).all(|i| (i + 1..n).all(|j| tt.ride_offered(p, i, j))));
    }
    assert!(!marked(trip(tt, "delfi:d480#1-2")) && numbers(trip(tt, "delfi:d480#1-2")) == [0, 0]);
    let c480 = trip(tt, "c480");
    let p = tt.trips[c480 as usize].pattern;
    assert_eq!((tt.continuations_from(c480).iter().map(|x| x.to).collect::<Vec<_>>(), numbers(c480), marked(c480)), (vec![trip(tt, "delfi:d480#1-2")], vec![1, 1, 0], true));
    assert!((0..3).all(|i| (i + 1..3).all(|j| tt.ride_offered(p, i, j))) && !tt.trip_foreign_to(c480, 1) && tt.trip_foreign_to(coach, 1));
    assert!((0..tt.trips.len() as u32).filter(|&t| tt.trip_feed(t) == 0 && tt.trips[t as usize].pattern != p).all(|t| !marked(t) && numbers(t).iter().all(|&n| n == 0)));
    assert_eq!(imp.join.inland.iter().map(|l| (l.region.as_str(), l.operator.as_str(), l.trips, l.trips_twice)).collect::<Vec<_>>(), [("ch", "DB Fernverkehr", 6, 3)]);
    assert!(imp.join.to_string().contains("rides inside ch are its own feeds' alone") && alone.patterns.iter().all(|p| p.marks == 0) && alone.pattern_flags.iter().all(|&f| inland_of(f) == 0));
}

fn alone_of(name: &str, files: &[(&str, String)]) -> Imported {
    let dir = temp_dir(name);
    let input = inputs_of(&dir, &swiss_ec(), files).remove(1);
    let imp = import_feeds(&[input], None).unwrap();
    verify(&imp.timetable).unwrap();
    let _ = std::fs::remove_dir_all(&dir);
    imp
}

#[test]
fn standalone_chaining_and_blocks() {
    let mut de = german_ec();
    let t = &mut de.iter_mut().find(|f| f.0 == "trips.txt").unwrap().1;
    *t = t.replace("B151,DAILY,dbus,Zdorf,,\n", "B151,DAILY,dbus,Zdorf,,K9\nB151,DAILY,dbus2,Ydorf,,K9\n");
    append(&mut de, "stop_times.txt", "dbus2,09:40:00,09:40:00,de:08999:4,1\ndbus2,09:50:00,09:50:00,de:08999:3,2\n");
    let imp = alone_of("alone-chain", &de);
    let tt = &imp.timetable;
    assert_eq!((next_on(tt, trip(tt, "dA"), MON), next_on(tt, trip(tt, "dB1"), MON), next_on(tt, trip(tt, "dB2"), MON), next_on(tt, trip(tt, "dbus"), MON), imp.join.chain_links), (vec!["dB1", "dB2"], vec!["dC"], vec!["dC"], vec!["dbus2"], 4));
    assert!(trip(tt, "dA") < trip(tt, "dbus"));

    let mut blk = feed_files(
        "DB-x", "B151,DB-x,151,,3\n",
        "stop_id,stop_name,stop_lat,stop_lon,location_type,parent_station,platform_code\nde:08999:2,Xdorf,47.4401,9.4001,,,\nde:08999:3,Ydorf,47.4501,9.4301,,,\nde:08999:4,Zdorf,47.4600,9.4600,,,\nde:08999:5,Wdorf,47.4700,9.4900,,,\n",
        "B151,DAILY,x1,Ydorf,,K1\nB151,DAILY,y1,Zdorf,,K1\nB151,DAILY,y2,Wdorf,,K1\nB151,DAILY,x2,Ydorf,,K1\nB151,WK,z1,Zdorf,,K1\nB151,DAILY,z2,Wdorf,,K1\n",
        "x1,09:00:00,09:00:00,de:08999:2,1\nx1,10:00:00,10:00:00,de:08999:3,2\ny1,10:05:00,10:05:00,de:08999:3,1\ny1,10:30:00,10:30:00,de:08999:4,2\ny2,10:10:00,10:10:00,de:08999:3,1\ny2,10:40:00,10:40:00,de:08999:5,2\nx2,11:00:00,11:00:00,de:08999:2,1\nx2,12:00:00,12:00:00,de:08999:3,2\nz1,12:05:00,12:05:00,de:08999:3,1\nz1,12:30:00,12:30:00,de:08999:4,2\nz2,12:10:00,12:10:00,de:08999:3,1\nz2,12:40:00,12:40:00,de:08999:5,2\n",
        "delfi",
    );
    append(&mut blk, "calendar.txt", "WK,1,1,1,1,1,0,0,20260101,20260131\n");
    let tt = &alone_of("block", &blk).timetable;
    assert_eq!((next_on(tt, trip(tt, "x1"), MON), next_on(tt, trip(tt, "x1"), SAT), next_on(tt, trip(tt, "x2"), MON), next_on(tt, trip(tt, "x2"), SAT)), (vec!["y1"], vec!["y1"], vec!["z1"], vec!["z2"]));
}
