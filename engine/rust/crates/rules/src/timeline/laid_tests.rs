//! Journeys in the engine's own messages, and what an app gets to show of them.
use super::pb::{
    Coord, Journey, Kind, Leg, Quay, RideLeg, Said, SaidChange, SaidRide, StopCall, Trip, Walk, WalkPoint,
};
use super::{raw, rows::Found};
use crate::geo::{decode_at, encode_at, Place, FINE};
use base64::{engine::general_purpose::STANDARD, Engine};
use prost::Message;
use serde_json::{json, Value};

/// So many metres along a street.
pub(super) fn at(m: f64) -> Place {
    Place { lat: 47., lon: 8.5 + m / 75_800. }
}
fn coord(m: f64) -> Option<Coord> {
    Some(Coord { lat_e7: (at(m).lat * 1e7).round() as i32, lon_e7: (at(m).lon * 1e7).round() as i32 })
}
pub(super) fn words(m: &impl Message) -> String {
    STANDARD.encode(m.encode_to_vec())
}
/// Platform `label` of a station there.
pub(super) fn quay(station: &str, label: &str, m: f64) -> Option<Quay> {
    let (id, station_id) = (format!("{station}:{label}"), format!("st:{station}"));
    Some(Quay {
        id,
        station_id,
        label: label.into(),
        pos: coord(m),
        precision: 1,
        level: Some(0.),
        ..Default::default()
    })
}
pub(super) fn stop(seq: u32, quay: Option<Quay>, arr: u32, dep: u32) -> StopCall {
    let t = |t: u32| (t > 0).then_some(t);
    StopCall { seq, quay, arr: t(arr), aimed_arr: t(arr), dep: t(dep), aimed_dep: t(dep), ..Default::default() }
}
pub(super) fn ride(trip: &str, calls: &[StopCall]) -> RideLeg {
    let [from, intermediate @ .., to] = calls else { panic!("where to?") };
    let (from, intermediate, to) = (Some(from.clone()), intermediate.to_vec(), Some(to.clone()));
    RideLeg { trip_id: trip.into(), service_date: "d".into(), from, to, intermediate, ..Default::default() }
}
/// A way that the engine knows, at 1 m/s.
pub(super) fn walk(kind: i32, dep: u32, from: f64, to: f64) -> Walk {
    let took = (to - from).abs() as u32;
    let point = |m: f64| Some(WalkPoint { pos: coord(m), quay: None });
    Walk {
        kind,
        from: point(from),
        to: point(to),
        dep,
        arr: dep + took,
        duration_s: took as i32,
        distance_m: took,
        geometry: encode_at(&[at(from), at((from + to) / 2.), at(to)], FINE),
        ..Default::default()
    }
}
pub(super) fn journey(dep: u32, arr: u32, legs: Vec<Kind>) -> Journey {
    Journey { dep, arr, legs: legs.into_iter().map(|k| Leg { kind: Some(k) }).collect() }
}
/// On foot to a, by train to platform 3 of b, over to platform 6, on to c, and 200 m on foot.
pub(super) fn trip() -> Journey {
    journey(
        900,
        3200,
        vec![
            Kind::Walk(walk(1, 900, 0., 100.)),
            Kind::Ride(ride("t1", &[stop(1, quay("a", "1", 100.), 0, 1060), stop(2, quay("b", "3", 5000.), 2000, 0)])),
            Kind::Walk(walk(2, 2000, 5000., 5060.)),
            Kind::Ride(ride("t2", &[stop(4, quay("b", "6", 5060.), 0, 2400), stop(7, quay("c", "1", 9000.), 3000, 0)])),
            Kind::Walk(walk(4, 3000, 9000., 9200.)),
        ],
    )
}
pub(super) fn told(j: &Journey) -> Value {
    json!({"journey":words(j),"pace":1})
}
/// What a test says beside the journey (`heard`, `said`) is in it, as the rules keep it.
pub(super) fn kept(mut q: Value) -> Value {
    let words = |v: &Value| v.as_str().and_then(|w| STANDARD.decode(w).ok());
    if q["heard"].is_null() && q["said"].is_null() {
        return q;
    }
    let (Some(plan), heard, said) = (words(&q["journey"]), q["heard"].take(), words(&q["said"])) else { return q };
    let mut known = raw::message(1, &plan);
    for h in heard.as_array().into_iter().flatten() {
        let mut one = raw::message(1, &words(&h["trip"]).unwrap());
        raw::put_double(&mut one, 2, h["at"].as_f64().unwrap());
        raw::put(&mut known, 2, one);
    }
    let mut all = plan;
    said.iter().for_each(|s| raw::put(&mut all, 11, s));
    raw::put(&mut all, 1003, known);
    q["journey"] = json!(STANDARD.encode(all));
    let more = q.as_object_mut().unwrap();
    more.retain(|k, _| k != "heard" && k != "said");
    q
}
fn open(q: Value) -> super::Trip {
    serde_json::from_value::<super::Told>(kept(q)).unwrap().opened().unwrap().2
}
fn ask(mut q: Value) -> Value {
    q["trip"] = kept(q["trip"].take());
    json!(serde_json::from_value::<super::rows::Lay>(q).unwrap().laid())
}
pub(super) fn lay(trip: &Value, now: u32) -> Value {
    ask(json!({"trip":trip,"now":now}))
}
pub(super) fn heard(r: &RideLeg, change: impl FnOnce(&mut Trip)) -> Value {
    let calls = r.calls().cloned().collect();
    let mut t = Trip { trip_id: r.trip_id.clone(), service_date: "d".into(), calls, ..Default::default() };
    change(&mut t);
    json!({"trip":words(&t),"at":1000})
}
/// The ride to c, as it was heard later.
pub(super) fn second(change: impl FnOnce(&mut Trip)) -> Value {
    let Some(Kind::Ride(r)) = trip().legs.swap_remove(3).kind else { unreachable!() };
    heard(&r, change)
}
pub(super) fn all<'a>(laid: &'a Value, of: &str) -> Vec<&'a Value> {
    laid["steps"].as_array().unwrap().iter().map(|s| &s[of]).collect()
}
/// How many metres along the street each point of a step is.
pub(super) fn line(laid: &Value, step: usize) -> Vec<f64> {
    let path = decode_at(laid["lines"][step]["path"].as_str().unwrap(), FINE);
    path.iter().map(|p| ((p.lon - 8.5) * 75_800.).round()).collect()
}

#[test]
fn a_journey_is_laid_out_with_all_its_times_and_lines() {
    let laid = lay(&told(&trip()), 0);
    assert_eq!(all(&laid, "kind"), ["walk", "ride", "change", "ride", "walk", "arrive"]);
    assert_eq!(
        all(&laid, "t0"),
        [&json!(900.), &json!(1060.), &json!(2000.), &json!(2400.), &json!(3000.), &Value::Null]
    );
    assert_eq!(all(&laid, "t1"), [1000., 2000., 2060., 3000., 3180., 3180.]);
    assert_eq!(all(&laid, "legs"), [&json!([0]), &json!([1]), &json!([2]), &json!([3]), &json!([4]), &json!([])]);
    assert_eq!((&laid["start"], &laid["end"]), (&json!(900.), &json!(3180.)));
    let change = &laid["steps"][2];
    assert_eq!((&change["from"], &change["next"], &change["walkS"]), (&json!(0), &json!(1), &json!(60.)));
    assert_eq!((&change["room"], &change["spare"]["spare"]), (&json!(400.), &json!(340.)));
    assert!(all(&laid, "due").iter().all(|d| **d == false), "nothing has changed");
    assert_eq!(line(&laid, 1), [100., 5000.], "nobody knows its way");
    assert_eq!(laid["lines"][1]["hasWay"], false);
    assert_eq!(line(&laid, 4), [9000., 9100., 9200.]);
    assert_eq!(laid["lines"][4]["breaks"], json!([0]));
    let bare = ask(json!({"trip":told(&trip()),"now":0,"bare":true}));
    assert!(bare["lines"].is_null());
    assert_eq!(bare["steps"], laid["steps"]);
    assert!(lay(&json!({"journey":"not a journey"}), 0).is_null());
}
#[test]
fn a_journey_with_nothing_in_it_is_no_trouble() {
    let none = told(&journey(900, 900, vec![]));
    assert_eq!(all(&lay(&none, 0), "kind"), ["walk", "arrive"]);
    let step = json!({"step":{"id":990_001,"journey":1,"version":1,"now":0,"pace":1,"options":"","trip":none}});
    assert_eq!(crate::follow::answer(&step.to_string()).err(), None);
}
#[test]
fn a_ride_without_its_stops_is_shown_all_the_same() {
    let ends = || [stop(1, quay("a", "1", 100.), 0, 1060), stop(2, quay("b", "3", 5000.), 2000, 0)];
    let no_end = RideLeg { to: None, ..ride("t", &ends()) };
    let no_start = RideLeg { from: None, ..ride("t", &ends()) };
    for r in [RideLeg::default(), no_end, no_start] {
        let heard = heard(&ride("t", &ends()), |_| ());
        let mut j = told(&journey(900, 2000, vec![Kind::Walk(walk(1, 900, 0., 100.)), Kind::Ride(r)]));
        assert_eq!(all(&lay(&j, 0), "kind"), ["walk", "ride", "arrive"]);
        j["heard"] = json!([heard]);
        assert_eq!(all(&lay(&j, 1500), "kind"), ["walk", "ride", "arrive"]);
    }
}

/// They stay in it where it goes on by another number. Each of its legs keeps its own half of the stop between them.
#[test]
fn a_ride_one_stays_in_is_one_step_along_its_own_way() {
    let mut a = ride("t1", &[stop(1, quay("a", "", 0.), 0, 100), stop(2, quay("b", "", 1000.), 200, 0)]);
    (a.path, a.path_at) = (encode_at(&[at(0.), at(400.), at(1000.)], FINE), vec![0, 2]);
    let mut b = ride("t2", &[stop(5, quay("b", "", 1000.), 0, 260), stop(6, quay("c", "", 1900.), 400, 0)]);
    (b.path, b.path_at, b.stay_on_board) = (encode_at(&[at(1000.), at(1900.)], FINE), vec![0, 1], true);
    let mut q = told(&journey(100, 400, vec![Kind::Ride(a), Kind::Ride(b.clone())]));
    q["heard"] = json!([heard(&b, |t| t.calls[1].arr = Some(460))]);
    let laid = lay(&q, 0);
    assert_eq!(all(&laid, "kind"), ["ride", "arrive"]);
    assert_eq!(laid["steps"][0]["legs"], json!([0, 1]));
    assert_eq!(laid["steps"][0]["t1"], 460.);
    assert_eq!(line(&laid, 0), [0., 0., 400., 1000., 1900., 1900.]);
    assert_eq!(laid["lines"][0]["stopAt"], json!([1, 3, 4]));
    assert_eq!(laid["lines"][0]["hasWay"], true);
}

/// Another platform: the walk there is not known until somebody has answered, and an answer to the old one says nothing.
#[test]
fn a_walk_is_asked_for_again_when_its_platform_changes() {
    let moved = |label: &str, m: f64| {
        let q = quay("b", label, m);
        second(move |t| t.calls[0].quay = q)
    };
    let mut q = told(&trip());
    let before = lay(&q, 0)["steps"][2]["ends"].clone();
    q["heard"] = json!([moved("8", 5160.)]);
    let laid = lay(&q, 0);
    let walk = &laid["steps"][2];
    assert_eq!((&walk["due"], &walk["newWay"], &walk["unknown"]), (&json!(true), &json!(true), &json!(true)));
    assert_eq!(walk["walkS"], 60., "as long as the one that was planned, until more is known");
    assert_eq!(line(&laid, 2), [5000., 5160.]);
    assert_eq!(line(&laid, 3)[0], 5160., "the train leaves from there");

    let answer = words(&self::walk(2, 0, 5000., 5160.));
    let way = |ends: &Value, walk: Option<&str>| json!({"step":2,"ends":ends,"walk":walk});
    q["ways"] = json!([way(&before, Some(&answer))]);
    assert_eq!(lay(&q, 0)["steps"][2]["due"], true, "that was for platform 6");
    q["ways"] = json!([way(&walk["ends"], Some(&answer))]);
    let routed = lay(&q, 0);
    let known = &routed["steps"][2];
    assert_eq!((&known["due"], &known["routed"], &known["newWay"]), (&json!(false), &json!(true), &json!(false)));
    assert_eq!((&known["walkS"], &known["minutes"]), (&json!(160.), &json!(3)));
    assert_eq!(line(&routed, 2), [5000., 5080., 5160.]);

    // The station's own way comes after that one.
    let own = json!({"step":2,"ends":walk["ends"],"walk":words(&Walk { duration_s: 150, ..self::walk(2, 0, 5000., 5160.) }),"station":true});
    q["ways"].as_array_mut().unwrap().push(own);
    let inside = lay(&q, 0)["steps"][2].clone();
    assert_eq!((&inside["indoor"], &inside["walkS"], &inside["way"]), (&json!(true), &json!(150.), &json!(1)));

    // Nobody had a way: it is reckoned by the distance, and asked for once more.
    q["ways"] = json!([way(&walk["ends"], None)]);
    let guessed = lay(&q, 0)["steps"][2].clone();
    assert_eq!(
        (&guessed["due"], &guessed["estimated"], &guessed["newWay"]),
        (&json!(true), &json!(true), &json!(true))
    );
    assert!((guessed["walkS"].as_f64().unwrap() - 160. * 1.35).abs() < 1., "{guessed}");

    // It goes on at the same platform after all.
    q["ways"] = json!([]);
    q["heard"] = json!([moved("3", 5000.)]);
    let same = lay(&q, 0)["steps"][2].clone();
    assert_eq!((&same["due"], &same["walkS"], &same["minutes"]), (&json!(false), &json!(0.), &json!(0)));
    // Where only the station is known of the new one, it is at the same place as all the others, and there may be a way.
    q["heard"] = json!([second(|t| {
        t.calls[0].quay = quay("b", "3", 5000.).map(|q| Quay { precision: 3, ..q });
    })]);
    let vague = lay(&q, 0)["steps"][2].clone();
    assert_eq!((&vague["lost"], &vague["walkS"]), (&json!(true), &json!(60.)));
}

/// With less time for a change its way may be another one: that is asked for with the time there is now, once.
#[test]
fn a_change_with_another_time_for_it_is_asked_for_once() {
    let mut q = told(&trip());
    q["heard"] = json!([second(|t| t.calls[0].dep = Some(2520))]);
    let walk = lay(&q, 0)["steps"][2].clone();
    assert_eq!((&walk["due"], &walk["room"]), (&json!(true), &json!(520.)));
    assert_eq!((&walk["routed"], &walk["walkS"]), (&json!(true), &json!(60.)), "the way it has is still one");
    let answer = words(&self::walk(2, 0, 5000., 5060.));
    q["ways"] = json!([{"step":2,"ends":walk["ends"],"walk":answer}]);
    assert_eq!(lay(&q, 0)["steps"][2]["due"], false);
    q["heard"] = json!([second(|t| t.calls[0].dep = Some(2460))]);
    assert_eq!(lay(&q, 0)["steps"][2]["due"], true);
}

/// What is behind them on their way stays, whatever becomes of the platform they came from.
#[test]
fn a_way_from_where_they_were_goes_on_from_there() {
    let mut q = told(&trip());
    let ends = lay(&q, 0)["steps"][2]["ends"].clone();
    let walked = json!([{"points":[at(5000.), at(5030.)]}]);
    let way = json!({"points":[at(5030.), at(5060.)],"metres":33,"seconds":40});
    q["ways"] = json!([{"step":2,"ends":ends,"lines":[way],"walked":walked}]);
    let laid = lay(&q, 0);
    assert_eq!(line(&laid, 2), [5000., 5030., 5030., 5060.]);
    assert_eq!((&laid["lines"][2]["walked"], &laid["lines"][2]["breaks"]), (&json!(2), &json!([2])));
    assert_eq!((&laid["steps"][2]["walkS"], &laid["steps"][2]["due"]), (&json!(40.), &json!(false)));
    let Some(Kind::Ride(first)) = trip().legs.swap_remove(1).kind else { unreachable!() };
    q["heard"] = json!([heard(&first, |t| t.calls[1].quay = quay("b", "4", 4980.))]);
    assert_eq!(lay(&q, 0)["steps"][2]["due"], false);
    q["heard"] = json!([second(|t| t.calls[0].quay = quay("b", "8", 5160.))]);
    let moved = lay(&q, 0);
    assert_eq!(moved["steps"][2]["due"], true);
    assert_eq!(line(&moved, 2), [5000., 5030., 5030., 5160.]);
}

/// The first walk is done when the engine wants them there. One that takes longer begins sooner.
#[test]
fn they_set_out_by_what_the_engine_said_last() {
    let mut q = told(&trip());
    let first = |q: &Value| {
        let laid = lay(q, 0);
        assert_eq!(laid["start"], laid["steps"][0]["t0"]);
        [laid["steps"][0]["t0"].as_f64().unwrap(), laid["steps"][0]["t1"].as_f64().unwrap()]
    };
    let rides = [1, 3].map(|first_leg| SaidRide { first_leg, ..Default::default() }).to_vec();
    let mut said = Said { leave: 960, be_there: Some(1060), rides, ..Default::default() };
    q["said"] = json!(words(&said));
    assert_eq!(first(&q), [960., 1060.]);
    said.be_there = None;
    q["said"] = json!(words(&said));
    assert_eq!(first(&q), [960., 1060.], "as much later as all of it");
    let ends = lay(&q, 0)["steps"][0]["ends"].clone();
    q["ways"] = json!([{"step":0,"ends":ends,"walk":words(&walk(1, 0, -50., 100.))}]);
    assert_eq!(first(&q), [910., 1060.]);
}

/// A stay at a place beside the stop: a walk there and one on from it, each with the ride it leads to.
#[test]
fn a_place_on_the_way_has_a_walk_to_it_and_one_from_it() {
    let mut j = trip();
    let on = Kind::Walk(walk(6, 2160, 5100., 5060.));
    j.legs[2] = Leg { kind: Some(Kind::Walk(walk(5, 2000, 5000., 5100.))) };
    j.legs.insert(3, Leg { kind: Some(on) });
    let mut q = told(&j);
    q["vias"] = json!([{"place":{"title":"Café","point":at(5100.)},"stayS":60}]);
    let laid = lay(&q, 0);
    assert_eq!(all(&laid, "kind"), ["walk", "ride", "walk", "walk", "ride", "walk", "arrive"]);
    assert_eq!((&laid["steps"][2]["via"], &laid["steps"][3]["via"]), (&json!("to"), &json!("from")));
    assert_eq!((&laid["steps"][3]["onward"], &laid["steps"][3]["spare"]["spare"]), (&json!(4), &json!(200.)));
    assert_eq!(laid["steps"][3]["t0"], 2160., "as planned");
    assert_eq!(laid["steps"][3]["spare"]["stayS"], 60.);
    let via = &laid["vias"][0];
    assert_eq!((&via["arrival"], &via["behind"]), (&json!(2100.), &json!(false)), "{via}");
    // The first train is late: the stay is not cut short.
    let Some(Kind::Ride(first)) = trip().legs.swap_remove(1).kind else { unreachable!() };
    q["heard"] = json!([heard(&first, |t| t.calls[1].arr = Some(2220))]);
    let late = lay(&q, 0);
    assert_eq!(late["steps"][3]["t0"], 2380.);
    assert_eq!(
        (&late["steps"][3]["spare"]["spare"], &late["steps"][3]["spare"]["level"]),
        (&json!(-20.), &json!("missed"))
    );
}

/// A train on another platform: what the walk to it is worth goes by where that one is, and between two platforms by its name too.
#[test]
fn each_walk_is_asked_for_again_where_its_platform_has_gone() {
    let sectors = |s: &str, m: f64| Quay { sectors: Some(s.into()), ..quay("b", "6", m).unwrap() };
    let below = |label: &str, m: f64| Quay { level: Some(-1.), ..quay("b", label, m).unwrap() };
    let named = |label: &str, m: f64| quay("b", label, m).unwrap();
    for (what, to, due, new_way, walk_s) in [
        ("as planned", named("6", 5060.), false, false, 60.),
        ("another sector", sectors("CD", 5090.), true, false, 60.),
        ("another name at the same place", named("8", 5060.), true, true, 60.),
        ("another platform", named("8", 5160.), true, true, 60.),
        ("the one they get off at", named("3", 5000.), false, false, 0.),
        ("below that one", below("21", 5000.), true, true, 60.),
    ] {
        let mut q = told(&trip());
        q["heard"] = json!([second(|t| t.calls[0].quay = Some(to))]);
        let walk = lay(&q, 0)["steps"][2].clone();
        assert_eq!((&walk["due"], &walk["newWay"]), (&json!(due), &json!(new_way)), "{what}: {walk}");
        assert_eq!(walk["walkS"], walk_s, "{what}");
    }
    // To the first train and from the last one the walk goes on as it is where only the name changed, but a station may have another way there.
    let of = |k: usize| match trip().legs.swap_remove(k).kind {
        Some(Kind::Ride(r)) => r,
        _ => unreachable!(),
    };
    for (leg, call, station, m, step) in [(1, 0, "a", 100., 0), (3, 1, "c", 9000., 4)] {
        for (far, level, lost) in [(0., 0., false), (0., -1., true), (50., 0., true)] {
            let mut q = told(&trip());
            let to = Quay { level: Some(level), ..quay(station, "9", m + far).unwrap() };
            q["heard"] = json!([heard(&of(leg), |t| t.calls[call].quay = Some(to))]);
            let walk = lay(&q, 0)["steps"][step].clone();
            let is = [&walk["due"], &walk["lost"], &walk["newWay"]];
            assert_eq!(is, [&json!(true), &json!(lost), &json!(false)], "{station} {far} {level}");
        }
    }
}

/// `trip` while it is followed: a step has been reached at a time and a place, or was still ahead of them then.
fn followed(q: &Value, now: f64, at: usize, change: impl FnOnce(&mut [Found])) -> Value {
    let trip = open(q.clone());
    let mut found = vec![Found::default(); 8];
    change(&mut found);
    let at = super::At { step: Some(at), ..Default::default() };
    json!(trip.lay(super::When { now, engine: now }, &found, &at))
}
fn left(laid: &Value, step: usize) -> (f64, &str) {
    let of = &laid["steps"][step]["spare"];
    (of["spare"].as_f64().unwrap(), of["level"].as_str().unwrap())
}

/// The ride on leaves at 2400, and the walk to it takes a minute.
#[test]
fn a_change_goes_by_where_they_are_on_it() {
    let mut q = told(&trip());
    assert_eq!(left(&followed(&q, 2000., 1, |_| ()), 2), (340., "ok"));
    // From where they are it takes so long that the train has gone.
    let far = followed(&q, 2340., 2, |f| (f[2].eta, f[2].walk_s) = (Some(2580.), Some(240.)));
    assert_eq!(left(&far, 2), (-180., "missed"));
    // They want to stay a minute at the station across the street.
    let Some(Kind::Ride(mut on)) = trip().legs.swap_remove(3).kind else { unreachable!() };
    on.from.as_mut().unwrap().quay = quay("x", "6", 5060.);
    let mut j = trip();
    j.legs[3] = Leg { kind: Some(Kind::Ride(on)) };
    q = told(&j);
    q["vias"] = json!([{"place":{"id":"st:x"},"stayS":60}]);
    assert_eq!(left(&followed(&q, 2000., 1, |_| ()), 2), (280., "ok"));
    let there = |t: f64| move |f: &mut [Found]| f[2].got = Some((t, at(5060.)));
    assert_eq!(left(&followed(&q, 2300., 3, there(2290.)), 2), (50., "tight"));
    assert_eq!(left(&followed(&q, 2530., 3, there(2520.)), 2), (-180., "missed"));
    for (now, spare, level) in [(2050., 280., "ok"), (2100., 240., "ok"), (2340., 0., "tight"), (2341., -1., "missed")]
    {
        let laid = followed(&q, now, 2, |f| f[2].seen = Some(now));
        assert_eq!(left(&laid, 2), (spare, level), "{now}: they still walk");
    }
}

/// Where the platform has changed since they came to the old one, they are not there any more.
#[test]
fn they_have_come_to_a_platform_only_while_it_is_the_one() {
    let mut q = told(&trip());
    let got = |q: &Value| followed(q, 2100., 2, |f| f[2].got = Some((2060., at(5060.))))["steps"][2]["got"].clone();
    assert_eq!(got(&q), 2060.);
    q["heard"] = json!([second(|t| t.calls[0].quay = quay("b", "8", 5160.))]);
    assert_eq!(got(&q), Value::Null);
}

/// The last walk begins when the last train is there, and the whole of it ends with the walk.
#[test]
fn the_end_follows_the_last_ride() {
    let mut q = told(&trip());
    q["heard"] = json!([second(|t| t.calls[1].arr = Some(3600))]);
    let laid = lay(&q, 0);
    assert_eq!((&laid["steps"][4]["t0"], &laid["end"]), (&json!(3600.), &json!(3780.)));
    assert_eq!(laid["steps"][5]["t1"], 3780.);
    let seen = followed(&q, 3700., 3, |f| f[3].seen = Some(3700.));
    assert_eq!(
        (&seen["steps"][4]["t0"], &seen["end"]),
        (&json!(3700.), &json!(3900.)),
        "to the minute: they still sit in it"
    );
}

/// On foot to a place beside b and on from it, by what they were seen to do.
#[test]
fn the_walks_of_a_place_on_the_way_go_by_where_they_are() {
    let mut j = trip();
    j.legs[2] = Leg { kind: Some(Kind::Walk(walk(5, 2000, 5000., 5100.))) };
    j.legs.insert(3, Leg { kind: Some(Kind::Walk(walk(6, 2160, 5100., 5060.))) });
    let mut q = told(&j);
    q["vias"] = json!([{"place":{"title":"Café","point":at(5100.)},"stayS":60}]);
    let times = |l: &Value, k: usize| [&l["steps"][k]["t0"], &l["steps"][k]["end"]].map(|t| t.as_f64().unwrap());
    let there = followed(&q, 2160., 3, |f| f[2].got = Some((2150., at(5100.))));
    assert_eq!((times(&there, 2)[1], times(&there, 3)), (2150., [2210., 2250.]), "a minute there, and the walk");
    assert_eq!((left(&there, 3), &there["vias"][0]["since"]), ((150., "ok"), &json!(2150.)));
    let walking = followed(&q, 2320., 2, |f| f[2].eta = Some(2340.));
    assert_eq!((times(&walking, 2)[1], left(&walking, 3)), (2340., (-40., "missed")));
    assert_eq!(walking["vias"][0]["arrival"], 2340.);
    let on = followed(&q, 2390., 3, |f| f[3].eta = Some(2410.));
    assert_eq!(left(&on, 3).0, -10.);
}

/// What is a stay of the engine's only, as nobody told of a via: the last walk begins when it says, whether there is a walk to the place or not.
#[test]
fn the_last_walk_waits_for_a_stay_nobody_told_of() {
    for there in [vec![], vec![Kind::Walk(walk(5, 3000, 9000., 9100.))]] {
        let mut j = trip();
        j.legs.truncate(4);
        j.legs
            .extend(there.into_iter().chain([Kind::Walk(walk(6, 3600, 9100., 9000.))]).map(|k| Leg { kind: Some(k) }));
        let mut q = told(&j);
        let rides = [1, 3].map(|first_leg| SaidRide { first_leg, ..Default::default() }).to_vec();
        q["said"] = json!(words(&Said { leave: 900, free_at: Some(3660), rides, ..Default::default() }));
        let laid = lay(&q, 0);
        let last = laid["steps"].as_array().unwrap().iter().rev().nth(1).unwrap();
        assert_eq!((&last["t0"], &last["t1"]), (&json!(3660.), &json!(3780.)), "{last}");
    }
}

/// Only they can know whether they have been at a place, and only where they may have been there they are asked.
#[test]
fn they_are_asked_of_a_via_only_they_can_know_they_have_been_at() {
    use super::{Asking, At, Followed, When};
    // A stay of ten minutes at a place, begun at 160 s, and another place after it.
    let asked = |id: &str, m: f64, now: f64, vias: usize, asking: Asking| {
        let mut legs = vec![walk(5, 100, -60., 0.), walk(4, 760, 0., 60.)];
        if vias > 1 {
            legs = vec![walk(5, 100, -60., 0.), walk(5, 760, 0., 900.), walk(4, 2260, 900., 960.)];
        }
        let mut wishes = vec![json!({"place":{"id":id,"point":at(0.)},"stayS":600})];
        wishes.resize(vias, json!({"place":{"id":"","point":at(900.)},"stayS":600}));
        let mut q = told(&journey(100, 2320, legs.into_iter().map(Kind::Walk).collect()));
        q["vias"] = json!(wishes);
        let trip = open(q);
        let at = At { step: Some(usize::from(now > 160.)), here: Some(at(m)), ..Default::default() };
        let laid = trip.lay(When { now, engine: now }, &[], &at);
        let seen = Followed::of(&trip, &laid, now, at).see(0, asking).unwrap();
        (seen.ask, seen.behind, seen.remaining)
    };
    let ask = |id: &str, m: f64, now: f64, vias: usize, asking: Asking| asked(id, m, now, vias, asking).0;
    let none = Asking::default();
    assert_eq!(asked("", 0., 400., 1, none), (false, false, 360.));
    assert!(ask("", 0., 900., 1, none), "the stay is over");
    let on_board = Asking { on_board: true, ..none };
    assert!(ask("", 0., 400., 1, on_board), "they got on there");
    assert!(!ask("st:a", 0., 400., 1, on_board), "a vehicle waits at a stop");
    assert!(!ask("", 0., 130., 1, on_board), "not there yet");
    let here = Asking { from_here: true, ..none };
    assert!(!ask("", 0., 400., 1, here), "a single one is planned through from there");
    assert!(ask("", 0., 400., 1, Asking { among: true, ..here }));
    assert!(ask("", 20., 130., 2, here), "near is enough");
    assert!(!ask("", 40., 130., 2, here));
    assert!(!ask("", 0., 130., 2, none));
    assert!(!ask("st:a", 0., 130., 2, here));
    // The journey has changed and leads to neither of them any more.
    let left = |m: f64| {
        let mut q = told(&journey(100, 160, vec![Kind::Walk(walk(4, 100, -60., 0.))]));
        let wish = |m: f64| json!({"place":{"id":"","point":at(m)},"stayS":600});
        q["vias"] = json!([wish(0.), wish(900.)]);
        let trip = open(q);
        let at = At { step: Some(0), here: Some(at(m)), ..Default::default() };
        let laid = trip.lay(When { now: 130., engine: 130. }, &[], &at);
        Followed::of(&trip, &laid, 130., at).see(0, here).map(|s| s.ask)
    };
    assert_eq!((left(20.), left(40.)), (Some(true), None));
}

/// A via at a stop is found in the ride that stops there, at the change there, and not where it does not stop.
#[test]
fn a_stop_on_the_way_is_found_where_it_is() {
    let mut j = trip();
    let Some(Kind::Ride(first)) = &mut j.legs[1].kind else { unreachable!() };
    first.intermediate.push(stop(9, quay("v", "1", 2500.), 1500, 1520));
    (first.from.as_mut().unwrap().seq, first.to.as_mut().unwrap().seq) = (8, 10);
    let first = first.clone();
    let mut q = told(&j);
    for (station, step, at, arrival, seated) in
        [("v", 1, json!(1), Value::Null, true), ("b", 2, Value::Null, json!(2000.), false)]
    {
        q["vias"] = json!([{"place":{"id":format!("st:{station}")},"stayS":0}]);
        let laid = lay(&q, 0);
        let via = &laid["vias"][0];
        assert_eq!((&via["i"], &via["stop"], &via["arrival"]), (&json!(step), &at, &arrival), "{station} {via}");
        assert_eq!(via["seated"], seated, "{station}");
    }
    q["vias"] = json!([{"place":{"id":"st:v"},"stayS":0}]);
    q["heard"] = json!([heard(&first, |t| t.calls[1].skipped = true)]);
    assert!(lay(&q, 0)["vias"][0].is_null());
}

/// Each stay of several is where the journey has it: two at one change, one where a train ends before the walk to another, one station twice, and a stop
/// that is walked to from a place.
#[test]
fn each_of_several_stays_is_in_its_place() {
    let to = |trip: &str, a: &str, m: f64, dep: u32, b: &str, n: f64, arr: u32| {
        Kind::Ride(ride(trip, &[stop(1, quay(a, "1", m), 0, dep), stop(2, quay(b, "1", n), arr, 0)]))
    };
    let first = || to("t1", "a", 100., 1060, "b", 5000., 2000);
    let cafe = |m: f64| json!({"place":{"title":"Café","point":at(m)},"stayS":60});
    let (by_b, by_a) = (cafe(5100.), cafe(50.));
    let b = json!({"place":{"id":"st:b"},"stayS":60});
    let (a, c) = (json!({"place":{"id":"st:a"},"stayS":60}), json!({"place":{"id":"st:c"},"stayS":60}));
    let there = || [Kind::Walk(walk(5, 2060, 5000., 5100.)), Kind::Walk(walk(6, 2300, 5100., 5000.))];
    let [out, back] = there();
    let [early, on] = [Kind::Walk(walk(5, 900, 0., 50.)), Kind::Walk(walk(6, 1010, 50., 100.))];
    for (what, legs, vias, at, spare) in [
        (
            "two at one change",
            vec![first(), Kind::Walk(walk(2, 2060, 5000., 5060.)), to("t2", "c", 5060., 2400, "d", 9000., 3000)],
            vec![&b, &c],
            vec![(0, 1, Some(2000.)), (0, 1, Some(2120.))],
            (1, 220.),
        ),
        (
            "one where the train ends, and one at a place",
            vec![first(), out, back, to("t2", "b", 5000., 2500, "d", 9000., 3000)],
            vec![&b, &by_b],
            vec![(1, 0, Some(2000.)), (0, 1, Some(2160.))],
            (2, 180.),
        ),
        (
            "a station twice",
            vec![first(), to("t2", "b", 5000., 2100, "c", 9000., 2500), to("t3", "c", 9000., 2700, "b", 5000., 3200)],
            vec![&b, &c, &b],
            vec![(0, 1, Some(2000.)), (0, 3, Some(2500.)), (1, 4, Some(3200.))],
            (1, 40.),
        ),
        (
            "a place, and the stop that is walked to from there",
            vec![early, on, to("t1", "a", 100., 1160, "b", 5000., 2000)],
            vec![&by_a, &a],
            vec![(0, 0, Some(950.)), (0, 2, Some(1060.))],
            (1, 40.),
        ),
    ] {
        let mut q = told(&journey(900, 3200, legs));
        q["vias"] = json!(vias);
        let laid = lay(&q, 0);
        let found: Vec<_> = (0..vias.len())
            .map(|n| &laid["vias"][n])
            .map(|v| (v["stop"].as_u64().unwrap_or(0), v["i"].as_u64().unwrap_or(99), v["arrival"].as_f64()))
            .collect();
        assert_eq!(found, at, "{what}");
        assert_eq!(laid["steps"][spare.0]["spare"]["spare"], spare.1, "{what}: {}", laid["steps"][spare.0]);
    }
}

/// A change can be made as long as the engine says so: the station's own way may take longer than the time there is.
#[test]
fn a_change_is_worth_what_the_engine_says_of_it() {
    let rides = [1, 3].map(|first_leg| SaidRide { first_leg, ..Default::default() }).to_vec();
    let of = |room: u32, missed: Option<i32>, edit: &dyn Fn(&mut Value)| {
        let mut q = told(&trip());
        q["heard"] = json!([second(|t| t.calls[0].dep = Some(2000 + room))]);
        let (tight_over_s, spare_s) = (Some(room as i32 - 120), Some(room as i32 - 60));
        let change = SaidChange { level: 1, spare_s, tight_over_s, missed_over_s: missed, ..Default::default() };
        q["said"] =
            json!(words(&Said { leave: 900, rides: rides.clone(), changes: vec![change], ..Default::default() }));
        edit(&mut q);
        let laid = lay(&q, 0);
        let (spare, level) = left(&laid, 2);
        (spare, level.to_string())
    };
    let own = |q: &mut Value| {
        let ends = lay(q, 0)["steps"][2]["ends"].clone();
        let way = Walk { duration_s: 191, ..walk(2, 2000, 5000., 5060.) };
        q["ways"] = json!([{"step":2,"ends":ends,"walk":words(&way),"station":true}]);
    };
    let as_it_is = |_: &mut Value| ();
    let is = |spare: f64, level: &str| (spare, level.to_string());
    assert_eq!(of(400, Some(400), &as_it_is), is(340., "ok"));
    assert_eq!(of(180, None, &own), is(-11., "tight"), "the engine's own walk still fits");
    assert_eq!(of(120, Some(120), &own), is(-71., "missed"));
    // Nothing is said of it: it is tight at most, until the next train leaves before the other is there.
    let unsaid = |q: &mut Value| q["said"] = Value::Null;
    for (room, level) in [(600, "ok"), (150, "tight"), (30, "tight"), (0, "tight")] {
        assert_eq!(of(room, None, &unsaid).1, level, "{room}");
    }
    // On the way it is said of one that cannot be made any more, and only of that.
    let is_said = |dep: u32| {
        let mut q = told(&trip());
        q["heard"] = json!([second(|t| t.calls[0].dep = Some(dep))]);
        let trip = open(q);
        let laid = trip.lay(super::When { now: 0., engine: 0. }, &[], &super::At::default());
        trip.live(&laid, 0.).iter().map(|s| s.tight).collect::<Vec<_>>()
    };
    assert_eq!(is_said(1990), [false, false, true, false, false, false]);
    assert!(!is_said(2030).contains(&true));
}

/// Whoever goes to a train that does not run sets out when they would have: the one that comes in its place may be earlier.
#[test]
fn a_cancelled_ride_does_not_move_the_walk_to_it() {
    let Some(Kind::Ride(first)) = trip().legs.swap_remove(1).kind else { unreachable!() };
    let mut q = told(&trip());
    q["heard"] = json!([heard(&first, |t| (t.cancelled, t.calls[0].dep) = (true, Some(1240)))]);
    assert_eq!(lay(&q, 0)["steps"][0]["t0"], 900.);
}

/// On another vehicle than planned nothing the engine said of the planned one counts any more: not when they are free to go on, either.
#[test]
fn what_was_said_of_another_vehicle_is_over() {
    let mut q = told(&trip());
    q["heard"] = json!([second(|t| t.calls[1].arr = Some(2700))]);
    let end = |rides: &[u32]| {
        let rides = rides.iter().map(|&first_leg| SaidRide { first_leg, ..Default::default() }).collect();
        let mut q = q.clone();
        q["said"] = json!(words(&Said { leave: 900, free_at: Some(3000), rides, ..Default::default() }));
        lay(&q, 0)["end"].as_f64().unwrap()
    };
    assert_eq!((end(&[1, 3]), end(&[1])), (3180., 2880.));
    // It is there ten minutes before the planned one, and the walk on from it was planned for that.
    let mut j = trip();
    let Some(Kind::Ride(on)) = &mut j.legs[3].kind else { unreachable!() };
    (on.trip_id, on.to.as_mut().unwrap().arr) = ("t3".into(), Some(2400));
    let rides = vec![SaidRide { first_leg: 1, ..Default::default() }];
    q = told(&j);
    q["said"] = json!(words(&Said { leave: 900, rides, ..Default::default() }));
    assert_eq!(lay(&q, 0)["end"], 2580.);
}
