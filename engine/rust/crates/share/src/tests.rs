use super::{rides::checked, *};

const NOW: u32 = 1_798_400_000; // 27 December 2026
const DEP: u32 = 1_798_461_900;

fn station(n: u32) -> End {
    End { id: Some(format!("{SLOID}{n}")), ..End::default() }
}
fn point(lat: f64, lon: f64) -> End {
    End { lat: Some(lat), lon: Some(lon), ..End::default() }
}
fn ride(from: u32, dep: u32, to: u32, line: &str) -> Ride {
    Ride { from: format!("{SLOID}{from}"), dep, to: format!("{SLOID}{to}"), line: line.into() }
}
fn trip(from: End, to: End, rides: &[Ride]) -> Trip {
    Trip { from, to, via: vec![], rides: Some(Ride::write(rides)), at: NOW, arrive_by: false }
}
/// What comes out of a link: the lines are only their checks, and the times whole minutes.
fn sent(t: &Trip) -> (String, Trip) {
    let link = write(t).unwrap();
    let got = read(&link, NOW).unwrap();
    let mut want = Ride::read(t.rides.as_ref().unwrap()).unwrap();
    for r in &mut want {
        (r.dep, r.line) = (r.dep / 60 * 60, checked(r.check().unwrap()));
    }
    assert_eq!((&got.rides, &got.via), (&Some(Ride::write(&want)), &t.via));
    (link, got)
}

/// Whoever changes these characters breaks the links that were sent.
#[test]
fn a_trip_is_a_few_characters() {
    let rides = [ride(3000, DEP, 218, "IC 8"), ride(218, DEP + 2400, 7000, "IC1"), ride(7000, DEP + 6000, 8590, "12")];
    for (n, link) in [(1, "Jsru3aQDnx5"), (2, "RFZc5nLA2Kx5D4nM"), (3, "1fF1mzIXP0Qw9FW6LhfwYX")] {
        let to = End { id: Some(rides[n - 1].to.clone()), ..End::default() };
        let (got, t) = sent(&trip(station(3000), to.clone(), &rides[..n]));
        assert_eq!((got.as_str(), t.from, t.to, t.at), (link, station(3000), to, DEP - 60));
    }
}

#[test]
fn previews_never_receive_points() {
    let mut t = trip(station(3000), station(218), &[ride(3000, DEP, 218, "IC8")]);
    assert_eq!(send(&t).unwrap(), "/j/Jsru3aQDnx5");
    t.via.push(Via { end: point(47., 8.), stay: 120 });
    assert_eq!(send(&t).unwrap(), format!("/j/Jsru3aQDnx5#{}", write(&t).unwrap()));
    t.from = point(46., 7.);
    t.to = point(47.5, 8.5);
    assert_eq!(send(&t).unwrap(), format!("/j/Jsru3aQDnx5#{}", write(&t).unwrap()));
    t.rides = Some(String::new());
    assert_eq!(send(&t).unwrap(), format!("#{}", write(&t).unwrap()));
}

#[test]
fn all_there_can_be_said_comes_out_again() {
    let rides = [
        ride(99_999, DEP + 25, 1_400_123, "S3"),
        Ride { from: "st:Parent8711300".into(), dep: DEP + 86_400, to: "st:de:08311:6508".into(), line: String::new() },
        ride(1_600_000, DEP + 86_400, 0, "Ü"),
    ];
    let mut t = trip(point(46.948_1, 7.447_425), point(47.0, 8.0), &rides);
    t.via = vec![Via { end: station(1), stay: 0 }, Via { end: point(46.5, 7.5), stay: 43_200 }];
    let (_, got) = sent(&t);
    assert_eq!((got.from, got.to, got.at), (point(46.948_1, 7.447_425), point(47.0, 8.0), DEP - 960));
    // On foot: the time itself.
    let (_, got) = sent(&trip(station(3000), point(47.0, 8.0), &[]));
    assert_eq!((got.at, got.from, got.to), (NOW / 60 * 60, station(3000), point(47.0, 8.0)));
}

#[test]
fn what_cannot_be_said_is_not_written() {
    let one = ride(1, DEP, 2, "1");
    let with = |from: End, rides: &[Ride]| write(&trip(from, station(2), rides));
    assert_eq!(with(point(60.0, 8.0), std::slice::from_ref(&one)), None);
    assert_eq!(with(End::default(), std::slice::from_ref(&one)), None);
    assert_eq!(with(station(1), &vec![one.clone(); 16]), None);
    assert_eq!(with(station(1), &[one.clone(), Ride { dep: DEP - 60, ..one.clone() }]), None);
    assert_eq!(with(station(1), &[one.clone(), Ride { dep: DEP + 4 * 86_400, ..one }]), None);
    for rides in [Some("ch:1:x|2026-12-28|1|4".into()), None] {
        assert_eq!(write(&Trip { rides, ..trip(station(1), station(2), &[]) }), None);
    }
}

#[test]
fn a_link_that_is_not_whole_is_none_or_quite_another_trip() {
    let t = trip(station(3000), station(7000), &[ride(3000, DEP, 218, "IC8"), ride(218, DEP + 2400, 7000, "IC1")]);
    let link = write(&t).unwrap();
    for n in 0..link.len() {
        assert!(read(&link[..n], NOW).is_none_or(|c| c.from != t.from), "{n}");
    }
    for none in [
        "",
        "a",
        "settings",
        "Jsru3aQDnx",
        "-",
        "a b",
        "hikes/x",
        "go=share",
        "s=Ab3dE6fG9h",
        "r=",
        "r=d1~2",
        &"z".repeat(5000),
    ] {
        assert_eq!(read(none, NOW), None, "{none}");
    }
    // Whatever comes in: only what an app would write.
    let mut n = 1u64;
    for _ in 0..20_000 {
        n = n.wrapping_mul(6_364_136_223_846_793_005).wrapping_add(1);
        let text: String = (0..n >> 59).map(|i| char::from(b"0Zaz9Qm"[(n >> i & 0xff) as usize % 7])).collect();
        if let Some(t) = read(&text, NOW) {
            assert_eq!(write(&t), Some(text));
        }
    }
}

#[test]
fn the_year_is_the_one_nearest_to_now() {
    let link = write(&trip(station(1), station(2), &[ride(1, DEP, 2, "1")])).unwrap();
    for years in [-1.9, 0.0, 1.9] {
        let now = (f64::from(DEP) + years * 365.0 * 86_400.0) as u32;
        assert_eq!(read(&link, now).unwrap().at, DEP - 60, "{years}");
    }
}

#[test]
fn a_line_is_known_by_its_name_or_its_check() {
    assert!(same_line("S 3", "S3") && same_line("S3", &checked(line_check("s 3"))));
    assert!(!same_line("S3", "S4") && !same_line("S3", &checked(line_check("S4"))) && !same_line("S3", "~x"));
    assert_eq!(Ride::read("st:1|5|st:2|a|b"), None);
    assert_eq!(ride(1, 5, 2, "Schiff 1|2").to_string(), format!("{SLOID}1|5|{SLOID}2|Schiff12"));
}

#[test]
fn an_older_link_still_says_from_where_to_where_and_when() {
    let link = "r=dtqqrk0~1549ulj~Bern+Bahnhof~Bern~Z%C3%BCrich%2C+HB~~st:Parentch:1:sloid:3000~7.439~46.949~8.54~47.378~Olten~~5k~7.9~47.35";
    let t = read(link, NOW).unwrap();
    assert_eq!((t.from.title.as_deref(), t.to.title.as_deref()), (Some("Bern Bahnhof"), Some("Zürich, HB")));
    assert_eq!((t.rides, t.at, t.via[0].stay), (None, u32::from_str_radix("tqqrk0", 36).unwrap(), 200));
    assert_eq!((t.from.lat, t.to.id), (Some(46.949), station(3000).id));
    assert_eq!(read(&link.replace('~', "%7E"), NOW).unwrap().via, t.via);
    let its_own = read(&link.replace("Olten", "Olten%7EOst"), NOW).unwrap(); // (one of a title)
    assert_eq!(its_own.via[0].end.title.as_deref(), Some("Olten~Ost"));
}

#[test]
fn the_snapshot_reads_without_the_timetable_or_todays_date() {
    const LINK: &str = "j1.Jsru3aQDnx5.E9pXjpfgSfJxRoXA2MSB4P30USrO";
    let mut snap = snapshot::open(LINK).unwrap();
    let schedule = &mut snap.schedule;
    assert_eq!((&*schedule.from, &*schedule.to), ("Zürich HB", "Olten"));
    assert_eq!((schedule.rides[0].dep, schedule.rides[0].arr), (DEP, DEP + 1800));
    assert_eq!(schedule.rides[0].from.pos, Some([4737820, 854000]));
    assert_eq!(schedule.rides[0].to.platform, "7");
    assert_eq!(schedule.rides[0].towards, "Bern");
    let t = read(LINK, DEP + 10 * 365 * 86400).unwrap();
    assert_eq!(t.rides, Some(ride(3000, DEP, 218, "IC8").to_string()));
    assert_eq!(snapshot::pack(&t, schedule).as_deref(), Some(LINK));
    for i in 0..LINK.len() {
        assert!(snapshot::open(&LINK[..i]).is_none());
        let mut bad = LINK.to_string();
        bad.replace_range(i..=i, if LINK.as_bytes()[i] == b'x' { "y" } else { "x" });
        assert!(snapshot::open(&bad).is_none());
    }
    for bad in ["j1.", "j1.☃.x", "j1...000", &"x".repeat(1801)] {
        assert!(snapshot::open(bad).is_none());
    }
    schedule.rides[0].line = "IC1".into();
    assert!(snapshot::pack(&t, schedule).is_none());
}

#[test]
fn a_snapshot_keeps_seconds_and_literal_names() {
    let t = trip(station(3000), station(218), &[ride(3000, DEP + 23, 218, "IC8")]);
    let mut schedule = snapshot::open("j1.Jsru3aQDnx5.E9pXjpfgSfJxRoXA2MSB4P30USrO").unwrap().schedule;
    schedule.rides[0].dep += 23;
    schedule.rides[0].from.name = "Étoile près du marché".into();
    schedule.rides[0].from.platform = "A-12".into();
    schedule.rides[0].to.pos = Some([4737000, 850000]);
    schedule.rides[0].arr += 1234;
    let link = snapshot::pack(&t, &schedule).unwrap();
    assert_eq!(snapshot::open(&link).unwrap().schedule, schedule);
    schedule.rides.clear();
    assert!(
        snapshot::pack(&trip(station(3000), station(218), &[]), &schedule).is_none(),
        "on foot there is no timetable"
    );
}
