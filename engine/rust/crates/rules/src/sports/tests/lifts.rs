//! Which of LiftRadar's lifts is which, and the usual waits.
use super::super::lifts::*;
use super::super::wire::Told;
use super::*;
use kante_fares::day;

fn theirs(list: &[(&str, &str, &str)]) -> Vec<TheirLift> {
    let told = Some(Told { at: 0., read: false });
    list.iter().map(|(n, k, s)| TheirLift { name: (*n).into(), kind: (*k).into(), status: (*s).into(), told }).collect()
}
fn zermatt() -> Vec<TheirLift> {
    theirs(&[
        ("P1 • Zermatt - Furi (Matterhorn-Express)", "gondola", "open"),
        ("O1 • Zermatt - Furi (Pendelbahn)", "cable_car", "open"),
        ("U1 • Furgg - Sandiger Boden", "chairlift", "closed"),
        ("3S • Matterhorn Glacier Ride II", "gondola", "open"),
    ])
}
fn ours(name: &str, kind: &str) -> Lift {
    lift(name, kind, &[p(7.75, 46.), p(7.76, 46.01)])
}

#[test]
fn lifts_are_known_by_their_names() {
    let all = [
        ours("Zermatt - Furi", "gondola"),
        ours("Zermatt - Furi", "cable_car"),
        ours("Furgg - Sandiger Boden", "chair_lift"),
        ours("Matterhorn Glacier Ride II", "gondola"),
        ours("Furi - Trockener Steg", "gondola"),
        ours("", "chair_lift"),
    ];
    assert_eq!(matched(&all, &zermatt()), [Some(0), Some(1), Some(2), Some(3), None, None]);
    assert_eq!(matched(&[ours("Matterhorn-Express", "gondola")], &zermatt()), [Some(0)]);
    for (mine, name, same) in [
        ("Plateau Rosa 3", "X4 • Plateau Rosa 1", false),
        ("Plateau Rosa 3", "X4 • Plateau Rosa 3", true),
        ("Matterhorn Glacier Ride I", "3S • Matterhorn Glacier Ride II", false),
        ("Bambino II", "B • Bambino 02", true),
        ("Bambino II", "B • Bambino Ⅰ", false),
        ("Matterhorn Glacier Ride", "3S • Matterhorn Glacier Ride II", true),
    ] {
        assert_eq!(matched(&[ours(mine, "gondola")], &theirs(&[(name, "gondola", "open")]))[0].is_some(), same, "{mine}, {name}");
    }
    assert_eq!(matched(&[ours("Skilift Oberdorf", "platter")], &theirs(&[("F • Zauberteppich Oberdorf", "carpet", "open")])), [None]);
    let piece = |a: f64| lift("Furgg - Sandiger Boden", "chair_lift", &[p(7.7, a), p(7.7, a + 0.01)]);
    let (a, b, c) = (piece(46.), p(7.7, 46.01), p(7.7, 46.02));
    let pieces = [on(Lift { line: vec![c, p(7.7, 46.03)], ..a.clone() }), on(Lift { line: vec![b, c], ..a.clone() }), Lift { line: vec![p(7.7, 46.), b], ..a }];
    assert_eq!(matched(&pieces, &zermatt()), [Some(2); 3], "the pieces of one lift");
}

/// LiftRadar names a gondola by its ends, with its own name behind; the map by that one only.
#[test]
fn a_lift_by_its_own_name_beside_the_one_of_its_ends() {
    let up = |name: &str, kind: &str, lon: f64, top: f64| lift(name, kind, &[p(lon, 46.), p(lon, top)]);
    let (cable, express) = (up("Zermatt - Furi", "cable_car", 7.75, 46.03), up("Matterhorn Express 1", "gondola", 7.751, 46.03));
    assert_eq!(matched(&[cable.clone(), express.clone()], &zermatt()), [Some(1), Some(0)]);
    for (other, why) in [
        (up("Matterhorn Express 2", "gondola", 7.8, 46.03), "elsewhere"),
        (up("Matterhorn Express 1", "gondola", 7.751, 46.05), "it goes further"),
        (up("Matterhorn Express 1", "chair_lift", 7.751, 46.03), "another kind"),
    ] {
        assert_eq!(matched(&[cable.clone(), other], &zermatt()), [Some(1), None], "{why}");
    }
    assert_eq!(matched(&[express], &zermatt()), [None], "nothing says that it goes to Furi");
}

#[test]
fn a_lift_that_one_of_two_resorts_has_closed_is_closed() {
    let two = theirs(&[("Furi", "gondola", "open"), ("Furi", "drag_lift", "closed")]);
    let status = |a, b| agreed(vec![a, b]).into_iter().map(|l| l.status).collect::<Vec<_>>();
    assert_eq!(status(two, theirs(&[("Lift", "gondola", "closed")])), ["open", "closed", "closed"]);
    let (open, closed) = (theirs(&[("Furi (Gondelbahn)", "gondola", "open")]), theirs(&[("Furi", "gondola", "closed")]));
    assert_eq!(status(open.clone(), closed.clone()), ["closed", "closed"]);
    assert_eq!(status(closed, open), ["closed", "closed"]);
}

#[test]
fn the_resorts_of_an_area_and_nobody_elses_addresses() {
    let text = json!({"resorts":[
        {"id":"adelboden","country":"ch","location":{"lat":46.49,"lon":7.56},"linked_area":"adelboden-lenk"},
        {"id":"zermatt","country":"ch","location":{"lat":46.02,"lon":7.75}}, {"id":"saas-fee","country":"ch","location":{"lat":46.11,"lon":7.93}},
        {"id":"cervinia","country":"it","location":{"lat":45.94,"lon":7.63}}, {"id":"near","country":"ch","location":{"lat":45.99,"lon":7.85}}, {"id":5}, null]});
    let all = resorts(&text.to_string()).unwrap();
    let of = |id: &str, b: [f64; 4]| resorts_of(id, &Bounds(b), &all).into_iter().map(|r| r.id).collect::<Vec<_>>();
    assert_eq!(of("adelboden-lenk", [0., 0., 1., 1.]), ["adelboden"]);
    assert_eq!(of("zermatt", [7.65, 45.93, 7.84, 46.03]), ["zermatt", "near"]);
    let to = |d: &str| details(&json!({ "details": d }).to_string()).unwrap();
    assert_eq!(to("/json/ch/x/lifts.json").as_deref(), Some("https://liftradar.eu/json/ch/x/lifts.json"));
    for other in ["https://evil.example/x.json", "http://liftradar.eu/x", "//evil.example/x", "https://liftradar.eu@evil.example/", "\\\\evil.example/x"] {
        assert_eq!(to(other), None, "{other}");
    }
    assert_eq!((escaped("a b"), escaped("../../x")), ("a%20b".into(), "..%2F..%2Fx".into()));
}

#[test]
fn reports_are_told_while_they_are_fresh() {
    let noon = day::instant("2026-12-12T11:00:00Z").unwrap() as f64;
    let text = |key: &str| format!(r#"{{"{key}":"2026-12-12T09:40:00+01:00","lifts":[{{"name":"U1 • Furgg - Sandiger Boden","type":"chairlift","status":"closed"}},{{"type":"x"}}]}}"#);
    let all = [ours("Furgg - Sandiger Boden", "chair_lift"), ours("Other", "gondola")];
    for (key, read) in [("updated_at", false), ("fetched_at", true)] {
        let s = status(&all, vec![report(&text(key)).unwrap().unwrap()]).unwrap();
        let told = Told { at: day::instant("2026-12-12T09:40:00+01:00").unwrap() as f64, read };
        assert!(s.open == [Some(false), None] && s.told == [Some(told), None] && s.oldest == told);
        assert!(is_fresh(told.at, noon) && !is_fresh(told.at, noon + 86_400_000.));
        let today = day::swiss(noon as i64);
        assert_eq!(on_day(&s, today, noon), [Some(false), None]);
        assert_eq!(on_day(&s, today.map(|d| d + chrono::Days::new(1)), noon), [None, None]);
    }
    let early = report(&text("updated_at").replace("09:40", "08:29")).unwrap().unwrap();
    assert_eq!(on_day(&status(&all, vec![early]).unwrap(), day::swiss(noon as i64), noon), [None, None], "they do not run yet");
}

#[test]
fn usual_waits() {
    let at = |iso: &str| day::swiss_time(day::instant(iso).unwrap()).unwrap();
    let tuesday = |hm: &str, kind: &str| minutes(kind, at(&format!("2027-01-12T{hm}:00Z")));
    assert_eq!((tuesday("06:00", "gondola"), tuesday("17:00", "gondola")), (0, 0));
    assert!(minutes("gondola", at("2027-01-16T08:30:00Z")) > tuesday("08:30", "gondola"), "Saturday");
    assert!(tuesday("08:30", "gondola") > tuesday("11:30", "gondola") && tuesday("08:30", "gondola") > tuesday("08:30", "drag_lift"));
    assert!(minutes("cable_car", at("2027-02-13T08:30:00Z")) <= 25);
    let two = [ours("A", "gondola"), ours("B", "gondola")];
    let night = at("2027-01-12T06:00:00Z");
    assert_eq!(waits(&two, None, night), [Some(120.); 2], "the usual wait at night, not none");
    let s = Status { open: vec![Some(true), Some(false)], told: vec![None; 2], oldest: Told { at: 0., read: false } };
    assert_eq!(waits(&two, Some(&s), night), [Some(120.), None]);
    for (iso, open) in [("2027-01-12T07:29:00Z", false), ("2027-01-12T07:30:00Z", true), ("2027-01-12T15:30:00Z", true), ("2027-01-12T15:31:00Z", false)] {
        assert_eq!(are_open(at(iso)), open, "{iso}");
    }
}
