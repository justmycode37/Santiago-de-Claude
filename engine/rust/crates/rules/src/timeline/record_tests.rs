//! What is written into a journey while an app has it: live times, another vehicle, and what the engine is asked with.
use super::laid_tests::{all, at, heard, journey, kept, lay, line, quay, ride, second, stop, told, trip, walk, words};
use super::pb::{Held, HeldJourney, Journey, Kind, Line, LiveInfo, RefreshRequest, RefreshResponse, RideLeg, Trip};
use super::record::{OwnTimes, Record};
use super::{raw, tests, trip::Told, Lay};
use crate::geo::{decode_at, encode_at, FINE};
use crate::own::times::Time;
use base64::{engine::general_purpose::STANDARD, Engine};
use prost::Message;
use serde_json::{json, Value};

fn bytes(words: &Value) -> Vec<u8> {
    STANDARD.decode(words.as_str().unwrap()).unwrap()
}
fn read<M: Message + Default>(words: &Value) -> M {
    M::decode(&*bytes(words)).unwrap()
}
fn ask(question: &str, q: Value) -> Value {
    tests::ask(json!({question:q}))
}
fn rides(journey: &Value) -> Vec<RideLeg> {
    read::<Journey>(journey).legs.iter().filter_map(|l| l.ride().cloned()).collect()
}
/// A journey with this heard of it, as an app has it.
fn with(j: &Journey, heard: &[Value]) -> Value {
    let mut q = told(j);
    q["heard"] = json!(heard);
    kept(q)["journey"].take()
}
fn open(journey: &Value) -> Value {
    ask("open", json!({ "journey": journey }))
}
/// The engine answers with these trips (as in `heard`) to a question asked at this time.
fn hear(journey: &Value, trips: &[Value], now: u32, said: Option<Vec<u8>>, realtime: bool) -> Value {
    let trips = trips.iter().map(|t| bytes(&t["trip"])).collect();
    let answer = words(&RefreshResponse { trips, said: said.into_iter().collect(), realtime });
    ask("hear", json!({"journeys":[journey],"answer":answer,"now":now}))[0].take()
}
fn due(journey: &Value, now: u32) -> Value {
    ask("ask", json!({"journeys":[journey],"now":now}))
}
/// When each of its vehicles was heard of last, and how often it was asked for since.
fn known(j: &Value) -> Vec<(f64, u64)> {
    let all = bytes(&j["shown"]["journey"]);
    let known = raw::of(&all, 1003).last().unwrap().to_vec();
    let one = |h: &[u8]| {
        let at = f64::from_le_bytes(raw::of(h, 2).last().unwrap().try_into().unwrap());
        (at, raw::of(h, 3).last().map_or(0, raw::number))
    };
    raw::of(&known, 2).map(one).collect()
}
/// What the engine is asked of it.
fn held(journey: &Value) -> HeldJourney {
    let asked = ask("ask", json!({"journeys":[journey],"now":1000,"whole":true}));
    read::<RefreshRequest>(&asked["requests"][0]["question"]).journeys.swap_remove(0)
}
fn held_ride(journey: &Value, leg: usize) -> super::pb::HeldRide {
    let Some(Held::Ride(r)) = held(journey).legs[leg].kind.clone() else { panic!("no ride") };
    r
}
/// From a by way of b to c, each a kilometre on, by a way that the engine knows.
fn along(name: &str, line: &str) -> RideLeg {
    let calls = [0., 1000., 2000.].map(|m| (format!("s{m}"), m));
    let calls: Vec<_> = (1..).zip(&calls).map(|(n, (s, m))| stop(n, quay(s, "1", *m), 100 * n, 100 * n + 10)).collect();
    RideLeg {
        line: Some(Line { name: line.into(), category: "S".into(), mode: 1 }),
        path: encode_at(&[at(0.), at(500.), at(1000.), at(2000.)], FINE),
        path_at: vec![0, 2, 3],
        ..ride(name, &calls)
    }
}
/// The whole trip of such a ride, with a stop before it and one after.
fn whole(r: &RideLeg, change: impl FnOnce(&mut Trip)) -> Value {
    heard(r, |t| {
        t.line = r.line.clone();
        t.calls.insert(0, stop(0, quay("before", "1", -1000.), 0, 20));
        t.calls.push(stop(4, quay("after", "1", 3000.), 400, 0));
        t.path = encode_at(&[at(-1000.), at(0.), at(500.), at(1000.), at(2000.), at(3000.)], FINE);
        t.path_at = vec![0, 1, 3, 4, 5];
        change(t);
    })
}
fn metres(path: &str) -> Vec<f64> {
    decode_at(path, FINE).iter().map(|p| ((p.lon - 8.5) * 75_800.).round()).collect()
}

#[test]
fn live_times_are_in_the_rides_and_the_plan_stays_known() {
    let plan = trip();
    let j = with(&plan, &[]);
    assert!(open(&j)["journey"].is_null(), "it is shown as it was told");
    let late = second(|t| {
        (t.calls[0].dep, t.calls[1].arr, t.calls[1].live) = (Some(2460), Some(3060), true);
        t.live = 1;
    });
    let now = hear(&j, std::slice::from_ref(&late), 1000, None, true);
    assert_eq!((&now["news"], &now["checked"]), (&json!("some"), &json!(false)), "nothing of the first");
    let shown = &now["shown"];
    let on = &rides(&shown["journey"])[1];
    let (from, to) = (on.from.clone().unwrap(), on.to.clone().unwrap());
    assert_eq!((from.dep, from.aimed_dep, to.arr, to.live), (Some(2460), Some(2400), Some(3060), true));
    assert_eq!(from.quay, plan.legs[3].ride().unwrap().from.clone().unwrap().quay);
    // An app that reads it again has the same journey, and hears on.
    assert_eq!(open(&shown["journey"])["journey"], shown["journey"]);
    let laid = lay(&json!({"journey":shown["journey"],"pace":1}), 0);
    assert_eq!(laid["steps"], lay(&json!({"journey":with(&plan, &[late]),"pace":1}), 0)["steps"]);
    let again = hear(&shown["journey"], &[second(|_| ())], 1100, None, true);
    assert_eq!(rides(&again["shown"]["journey"])[1].to.clone().unwrap().arr, Some(3000), "on time again");
    assert!(open(&json!("not a journey")).is_null());
}

/// The apps kept it so before the rules did: what was heard beside the plan, and nothing of the rides around it.
#[test]
fn a_journey_kept_by_an_earlier_version_opens_by_what_was_heard() {
    let late = second(|t| t.calls[1].arr = Some(3060));
    let mut all = bytes(&with(&trip(), &[late]));
    raw::put(&mut all, 1001, b"vias");
    let shown = open(&json!(STANDARD.encode(all)));
    assert_eq!(rides(&shown["journey"])[1].to.clone().unwrap().arr, Some(3060));
    assert_eq!(raw::of(&bytes(&shown["journey"]), 1001).collect::<Vec<_>>(), [b"vias"], "the app's own stays in it");
    // On Android it was no more than the rides as they ran, and what the engine was to be asked with.
    let mut was = trip();
    let asked = held(&with(&was, &[]));
    let Some(Kind::Ride(r)) = &mut was.legs[1].kind else { unreachable!() };
    r.from.as_mut().unwrap().dep = Some(1300);
    let mut all = was.encode_to_vec();
    raw::put(&mut all, 1002, asked.encode_to_vec());
    let r = held_ride(&json!(STANDARD.encode(&all)), 1);
    let planned = trip().legs[1].ride().unwrap().from.as_ref().unwrap().dep;
    assert_eq!((r.dep, r.last_dep, r.last_at), (planned, Some(1300), None));
    assert!(open(&json!(STANDARD.encode(all))).is_object());
}

/// A stop that the plan does not have is made after all, or one it has is left out.
#[test]
fn a_ride_has_the_stops_it_makes_now() {
    let r = along("t", "3");
    let mut short = r.clone();
    short.intermediate.clear();
    (short.path, short.path_at) = (encode_at(&[at(0.), at(2000.)], FINE), vec![0, 1]);
    let more = journey(100, 300, vec![Kind::Ride(short)]);
    let shown = open(&with(&more, &[whole(&r, |_| ())]));
    let now = &rides(&shown["journey"])[0];
    assert_eq!(now.calls().map(|c| c.seq).collect::<Vec<_>>(), [1, 2, 3]);
    assert_eq!((metres(&now.path), &now.path_at), (vec![0., 500., 1000., 2000.], &vec![0, 2, 3]));

    let all = journey(100, 300, vec![Kind::Ride(r.clone())]);
    let shown = open(&with(&all, &[whole(&r, |t| t.calls[2].skipped = true)]));
    let now = &rides(&shown["journey"])[0];
    assert_eq!(now.calls().map(|c| (c.seq, c.skipped)).collect::<Vec<_>>(), [(1, false), (2, true), (3, false)]);
    let back = hear(&shown["journey"], &[whole(&r, |_| ())], 50, None, true);
    assert!(!rides(&back["shown"]["journey"])[0].intermediate[0].skipped, "it makes it after all");
}

/// Each leg keeps its own number for the stop where the vehicle goes on as another.
#[test]
fn a_ride_one_stays_in_keeps_its_legs_apart() {
    let a = ride("t1", &[stop(1, quay("a", "", 0.), 0, 100), stop(2, quay("b", "", 1000.), 200, 0)]);
    let calls = [(5, "b", 1000.), (6, "x", 1500.), (7, "c", 1900.)];
    let calls = calls.map(|(n, s, m)| stop(n, quay(s, "", m), 60 * n - 50, 60 * n - 40));
    let b = RideLeg { stay_on_board: true, headsign: "on".into(), ..ride("t2", &calls) };
    let (first, j) = (a.clone(), journey(100, 400, vec![Kind::Ride(a), Kind::Ride(b.clone())]));
    let shown = open(&with(&j, &[heard(&b, |t| (t.calls[0].dep, t.calls[1].skipped) = (Some(330), true))]));
    assert_eq!(shown["parts"], json!([{"first":0,"last":1,"waitS":0.,"turns":[1]}]));
    let now = rides(&shown["journey"]);
    let seqs: Vec<Vec<_>> = now.iter().map(|r| r.calls().map(|c| c.seq).collect()).collect();
    assert_eq!(seqs, [vec![1, 2], vec![5, 6, 7]]);
    assert!(now[1].intermediate[0].skipped);
    assert_eq!(now[1].from.as_ref().unwrap().dep, Some(330));
    // The first one is over where the other begins: then it is not missed.
    let both = hear(&shown["journey"], &[heard(&first, |_| ()), heard(&b, |_| ())], 120, None, true);
    let after = |now: u32| hear(&both["shown"]["journey"], &[heard(&b, |_| ())], now, None, true);
    let fails = |now: u32| known(&after(now)).iter().map(|h| h.1).sum::<u64>();
    assert_eq!((fails(150), fails(210)), (1, 0));
    // It goes on under the same name: nobody has to be told.
    let same = RideLeg { headsign: String::new(), ..b };
    let j = journey(100, 400, vec![Kind::Ride(first), Kind::Ride(same)]);
    assert_eq!(open(&with(&j, &[]))["parts"][0]["turns"], json!([]));
}

#[test]
fn a_vehicle_nothing_is_heard_of_any_more_is_over_or_was_not_answered() {
    let [first, late] = [&trip().legs[1], &trip().legs[3]].map(|l| heard(l.ride().unwrap(), |t| t.live = 1));
    let j = hear(&with(&trip(), &[]), &[first.clone(), late.clone()], 1000, None, true);
    assert_eq!((&j["live"], &j["news"]), (&json!(true), &json!("all")));
    let times = |j: &Value| known(j).iter().map(|h| h.0).collect::<Vec<_>>();
    // The first has got there, and the engine has nothing more of it.
    let on = hear(&j["shown"]["journey"], std::slice::from_ref(&late), 2100, None, true);
    assert_eq!((known(&on), &on["live"]), (vec![(2100., 0), (2100., 0)], &json!(true)));
    // It should still be under way: what was heard last stands, and it is asked for again.
    let missing = hear(&j["shown"]["journey"], std::slice::from_ref(&late), 1900, None, true);
    assert_eq!(known(&missing), [(1000., 1), (1900., 0)]);
    // Without live data the engine has the timetable alone, which does not say when one is there.
    let table = hear(&j["shown"]["journey"], &[late], 2100, None, false);
    assert_eq!((known(&table), &table["live"]), (vec![(1000., 1), (1000., 0)], &json!(false)));
    let silent = ask("hear", json!({"journeys":[j["shown"]["journey"]],"answer":null,"now":1100}))[0].take();
    assert_eq!((known(&silent), &silent["news"]), (vec![(1000., 1), (1000., 1)], &json!("none")));
    assert_eq!(times(&hear(&silent["shown"]["journey"], &[first], 1200, None, true))[0], 1200.);
    // No trip at all, though the engine was asked.
    assert!(ask("hear", json!({"journeys":["?"],"answer":null,"now":1}))[0].is_null());
}

#[test]
fn the_engine_is_asked_with_what_it_told_last() {
    let mut j = trip();
    let Some(Kind::Ride(r)) = &mut j.legs[3].kind else { unreachable!() };
    r.to.as_mut().unwrap().arr = Some(3030);
    let j = with(&j, &[second(|t| (t.calls[0].dep, t.calls[1].arr) = (Some(2460), Some(3060)))]);
    let all = held(&j);
    let Some(Held::Walk(w)) = &all.legs[0].kind else { panic!("on foot first") };
    assert_eq!((w.kind, w.dep, w.duration_s, w.distance_m), (1, 900, 100, 100));
    let r = held_ride(&j, 3);
    assert_eq!((r.trip_id.as_str(), r.from_seq, r.to_seq), ("t2", 4, 7));
    assert_eq!((r.dep, r.arr), (Some(2400), Some(3030)), "as it was planned");
    assert_eq!((r.last_dep, r.last_arr, r.last_at), (Some(2460), Some(3060), Some(1000)));
    let first = held_ride(&j, 1);
    assert_eq!((first.dep, first.last_dep, first.last_at), (Some(1060), None, None));
    // What the engine says of the journey is asked about again, and only a word of it counts.
    let of = |n: usize| {
        move |leave: u32| super::pb::Said { leave, rides: vec![Default::default(); n], ..Default::default() }
    };
    let said = |leave: u32| of(2)(leave).encode_to_vec();
    let now = hear(&j, &[], 1100, Some(said(905)), true);
    assert_eq!((&now["checked"], &now["news"]), (&json!(true), &json!("none")));
    let now = now["shown"]["journey"].clone();
    assert_eq!(held(&now).said, Some(said(905)));
    assert_eq!(read::<Journey>(&now).legs.len(), 5);
    let less = hear(&now, &[], 1150, Some(of(1)(905).encode_to_vec()), true);
    assert_eq!(less["checked"], false, "that is another journey");
    let now = hear(&now, &[], 1200, Some(vec![]), true)["shown"]["journey"].take();
    assert_eq!(held(&now).said, Some(said(905)));
}

#[test]
fn journeys_are_asked_for_again_when_it_is_time() {
    let j = with(&trip(), &[]);
    let day = 86_400;
    let later = Journey { dep: 900 + day, arr: 3200 + day, ..trip() };
    assert_eq!(due(&j, 950)["requests"][0]["of"], json!([0]));
    assert_eq!(due(&j, 950)["active"], true);
    let both = [
        second(|t| t.live_info = Some(LiveInfo { state: 1, ..Default::default() })),
        heard(trip().legs[1].ride().unwrap(), |_| ()),
    ];
    let heard = hear(&j, &both, 950, None, true)["shown"]["journey"].take();
    for (now, offline, notice) in [(951, false, "none"), (1025, false, "stale"), (1025, true, "offline")] {
        let is = ask("ask", json!({"journeys":[heard],"now":now,"offline":offline}));
        assert_eq!((&is["notice"], &is["delayS"]), (&json!(notice), &json!(30.)), "{now}");
    }
    // One that begins on board is asked for as any other.
    let mut on_board = trip();
    let Some(Kind::Ride(r)) = &mut on_board.legs[1].kind else { unreachable!() };
    r.onboard = true;
    assert_eq!(due(&with(&on_board, &[]), 950)["requests"][0]["of"], json!([0]));
    // (the first ride has got there)
    assert_eq!(due(&hear(&heard, &both, 2130, None, true)["shown"]["journey"], 2160)["requests"][0]["of"], json!([0]));
    assert_eq!(due(&hear(&heard, &both, 3130, None, true)["shown"]["journey"], 3160)["requests"], json!([]));
    // Nobody asks for one of another day unless an app wants all of it.
    assert_eq!(due(&j, 9 * day)["requests"], json!([]));
    let q = json!({"journeys":[j, words(&later), "?"],"now":9 * day,"whole":true});
    let all = ask("ask", q);
    assert_eq!(all["requests"][0]["of"], json!([0, 1]));
    assert_eq!(read::<RefreshRequest>(&all["requests"][0]["question"]).t, Some(9 * day));
    // Planned by live times, it is as old as the plan until something else is heard.
    let mut live = trip();
    let Some(Kind::Ride(r)) = &mut live.legs[1].kind else { unreachable!() };
    r.from.as_mut().unwrap().live = true;
    let planned = |came: u32| ask("ask", json!({"journeys":[with(&live, &[])],"now":950,"came":came}));
    assert_eq!((&planned(900)["notice"], &planned(870)["notice"]), (&json!("none"), &json!("stale")));
    // A reminder knows only when it begins.
    assert_eq!(ask("ask", json!({"now":950,"start":1000}))["active"], true);
    assert_eq!(ask("ask", json!({"now":950}))["active"], false);
}

/// They are on this trip in place of the vehicle planned for the ride that begins with this leg. Null: it is none for it.
fn on(journey: &Value, leg: usize, vehicle: &Value, at: f64) -> Value {
    let mut record = Record::read(journey.as_str().unwrap()).unwrap();
    let made = super::trip::Made::of(&record, &[], None).unwrap();
    let ride = made.rides.iter().find(|r| r.first == leg).unwrap();
    let trip = STANDARD.decode(vehicle["trip"].as_str().unwrap()).unwrap();
    crate::json(
        record.swap(ride, &trip, at).then(|| super::Shown::of(&record, &Told::default().read(&record, None).unwrap())),
    )
}

#[test]
fn another_vehicle_of_the_line_takes_the_place_of_the_planned_one() {
    let planned = along("t", "3");
    let said = super::pb::Said {
        leave: 50,
        rides: vec![super::pb::SaidRide { first_leg: 1, ..Default::default() }],
        ..Default::default()
    };
    let j = journey(50, 400, vec![Kind::Walk(walk(1, 50, 0., 50.)), Kind::Ride(planned.clone())]);
    let mut q = told(&j);
    (q["said"], q["heard"]) = (json!(words(&said)), json!([whole(&planned, |_| ())]));
    let j = kept(q)["journey"].take();
    let other = |change: &dyn Fn(&mut Trip)| {
        let vehicle = whole(&along("u", "3"), |t| {
            t.calls
                .iter_mut()
                .for_each(|c| (c.seq, c.dep, c.arr) = (c.seq + 10, c.dep.map(|t| t + 60), c.arr.map(|t| t + 60)));
            change(t);
        });
        on(&j, 1, &vehicle, 70.)
    };
    let shown = other(&|_| ());
    let now = &rides(&shown["journey"])[0];
    assert_eq!((now.trip_id.as_str(), now.calls().map(|c| c.seq).collect()), ("u", vec![11, 12, 13]));
    assert_eq!(now.from.as_ref().unwrap().dep, Some(170));
    assert_eq!((metres(&now.path), &now.path_at), (vec![0., 500., 1000., 2000.], &vec![0, 2, 3]));
    // It is asked for as that vehicle, which was planned for when the other one was: and the engine says anew what there is to say of it.
    let r = held_ride(&shown["journey"], 1);
    assert_eq!((r.trip_id.as_str(), r.from_seq, r.to_seq), ("u", 11, 13));
    assert_eq!((r.dep, r.last_dep, r.last_at), (Some(110), Some(170), Some(70)));
    let said = held(&shown["journey"]).said.unwrap();
    let said = super::pb::Said::decode(&*said).unwrap();
    assert_eq!((said.leave, said.rides.len()), (50, 0));
    // And back on the one that was planned.
    let back = whole(&planned, |_| ());
    let back = on(&shown["journey"], 1, &back, 80.);
    assert_eq!(rides(&back["journey"])[0].trip_id, "t");
    assert_eq!(held_ride(&back["journey"], 1).last_at, Some(80));

    type Change<'a> = &'a dyn Fn(&mut Trip);
    let none: [(&str, Change); 6] = [
        ("does not run", &|t| t.cancelled = true),
        ("is the same", &|t| t.trip_id = "t".into()),
        ("another line", &|t| t.line.as_mut().unwrap().name = "4".into()),
        ("leaves out a stop", &|t| t.calls[2].skipped = true),
        ("stops elsewhere", &|t| t.calls[3].quay = quay("else", "1", 2000.)),
        ("ends before", &|t| t.calls.truncate(3)),
    ];
    for (why, change) in none {
        assert!(other(change).is_null(), "{why}");
    }
    // A stop that only it makes is no reason against it.
    let more = other(&|t| {
        t.calls.insert(3, stop(99, quay("x", "1", 1500.), 0, 0));
        (t.calls[3].skipped, t.path_at) = (true, vec![]);
    });
    assert_eq!(rides(&more["journey"])[0].calls().count(), 3);
    assert_eq!(rides(&more["journey"])[0].path, "", "nobody knows its way");
}

#[test]
fn no_other_vehicle_is_taken_where_it_goes_on_as_another_trip() {
    let b = RideLeg { stay_on_board: true, ..along("t2", "3") };
    let j = with(&journey(100, 300, vec![Kind::Ride(along("t", "3")), Kind::Ride(b)]), &[]);
    let other = whole(&along("u", "3"), |_| ());
    assert!(on(&j, 0, &other, 70.).is_null());
}

#[test]
fn a_plan_from_on_board_begins_at_the_stop_passed_last() {
    let all = along("t", "3");
    let mut rest = ride("t", &all.calls().skip(1).cloned().collect::<Vec<_>>());
    rest.onboard = true;
    let j = Journey { dep: 210, arr: 400, ..journey(210, 400, vec![Kind::Ride(rest.clone())]) };
    let mut q = told(&j);
    q["said"] = json!(words(&super::pb::Said { leave: 210, ..Default::default() }));
    let on_board = kept(q)["journey"].take();
    let aboard = |from: u32, change: &dyn Fn(&mut Trip)| {
        let t = whole(&all, change);
        ask("aboard", json!({"journey":on_board,"trip":t["trip"],"at":150,"from":from}))
    };
    let shown = aboard(1, &|_| ());
    let now: Journey = read(&shown["journey"]);
    let on = now.legs[0].ride().unwrap();
    assert_eq!((now.dep, now.arr, raw::number(raw::of(&bytes(&shown["journey"]), 4).last().unwrap())), (110, 400, 290));
    let said = super::pb::Said::decode(raw::of(&bytes(&shown["journey"]), 11).last().unwrap()).unwrap();
    assert_eq!(said.leave, 110);
    assert_eq!((on.calls().map(|c| c.seq).collect::<Vec<_>>(), on.onboard), (vec![1, 2, 3], true));
    assert_eq!((metres(&on.path), &on.path_at), (vec![0., 500., 1000., 2000.], &vec![0, 2, 3]));
    let east = |journey: &Value| {
        let all = bytes(journey);
        let ride = raw::of(raw::of(&all, 8).next().unwrap(), 1).next().unwrap().to_vec();
        let east = raw::of(&ride, 19).next().map(|b| f32::from_le_bytes(b.try_into().unwrap()));
        east
    };
    assert_eq!(east(&shown["journey"]), Some(90.));
    assert_eq!(held_ride(&shown["journey"], 0).from_seq, 1);
    let begins = |from, change: &dyn Fn(&mut Trip)| {
        let j: Journey = read(&aboard(from, change)["journey"]);
        (j.dep, j.legs[0].ride().unwrap().from.as_ref().unwrap().seq)
    };
    assert_eq!(begins(1, &|t| (t.calls[1].arr, t.calls[1].dep) = (Some(90), None)), (90, 1), "it ends there");
    assert_eq!(begins(1, &|t| (t.calls[1].arr, t.calls[1].dep) = (None, None)), (210, 1), "nobody knows when");
    assert_eq!(begins(1, &|t| t.calls[1].dep = Some(250)), (210, 1), "never later than planned");
    assert_eq!(begins(2, &|_| ()), (210, 2), "it begins there already");
    assert_eq!(begins(0, &|t| t.calls.truncate(2)), (210, 2), "the trip does not have that part");
    let straight = aboard(1, &|t| t.path = String::new());
    assert!(rides(&straight["journey"])[0].path.is_empty());

    let leg = ask("board", json!({"ride":words(&rest),"trip":whole(&all, |_| ())["trip"],"from":0}));
    assert_eq!(read::<RideLeg>(&leg).calls().map(|c| c.seq).collect::<Vec<_>>(), [0, 1, 2, 3]);
    assert!(ask("board", json!({"ride":words(&rest),"trip":whole(&all, |_| ())["trip"],"from":7})).is_null());
}

/// What the place of the vehicle says goes before what the engine heard, and is no news of the engine's.
#[test]
fn the_vehicle_they_are_in_makes_its_own_times() {
    let r = along("t", "3");
    let live = LiveInfo { state: 2, ..Default::default() };
    let j = with(&journey(100, 300, vec![Kind::Ride(r.clone())]), &[whole(&r, |t| t.live_info = Some(live.clone()))]);
    let record = Record::read(j.as_str().unwrap()).unwrap();
    let own = |t: f64, is_seen: bool| OwnTimes {
        id: r.key(),
        is_seen,
        times: vec![Time { seq: 2, arr: t, dep: Some(t + 20.) }],
    };
    let made = Told::default().read(&record, Some(&own(260.7, true))).unwrap();
    let shown = read::<Journey>(&json!(record.write(&made.rides, None)));
    let ride = shown.legs[0].ride().unwrap();
    let c = &ride.intermediate[0];
    assert_eq!((c.arr, c.dep, c.aimed_arr, c.aimed_dep, c.live), (Some(260), Some(280), Some(200), Some(210), true));
    assert_eq!(ride.to.as_ref().unwrap().arr, Some(300), "its place says nothing of that one");
    assert_eq!(held_ride(&json!(record.write(&made.rides, None)), 0).last_arr, Some(300));
    let state = |own: &OwnTimes| record.corrected(own).unwrap().0.live_info.unwrap().state;
    assert_eq!((state(&own(260., true)), state(&own(260., false))), (1, 2));
    assert!(record.corrected(&OwnTimes { id: "other|d".into(), ..own(0., true) }).is_none());
    let calls: Vec<_> = ride.calls().cloned().collect();
    assert!(!own(274., true).is_news(&calls) && own(275., true).is_news(&calls));
}

/// A ride is out of reach where the walk to it takes longer than there is, and the first of them is the one to say.
#[test]
fn a_change_that_is_lost_is_the_first_one_still_ahead() {
    let lost = |change: &dyn Fn(&mut Journey), now: u32| {
        let mut j = trip();
        change(&mut j);
        lay(&told(&j), now)["lost"].clone()
    };
    let late = |by: u32| {
        move |j: &mut Journey| {
            let Some(Kind::Ride(r)) = &mut j.legs[1].kind else { unreachable!() };
            r.to.as_mut().unwrap().arr = Some(2000 + by);
        }
    };
    assert!(lost(&late(0), 0).is_null());
    assert!(lost(&late(340), 0).is_null(), "just so");
    assert!(!lost(&late(600), 0).is_null());
    assert!(lost(&late(600), 5000).is_null(), "that is long ago");
    let laid = lay(&told(&trip()), 0);
    assert_eq!((all(&laid, "kind")[2], line(&laid, 1).len()), (&json!("change"), 2));
}

/// A journey that is laid anew is not handed back where nothing of it is another one. An app reads all of it again when it is.
#[test]
fn a_journey_is_handed_back_only_when_it_is_another_one() {
    let r = along("t", "3");
    let j = with(&journey(100, 300, vec![Kind::Ride(r.clone())]), &[whole(&r, |t| t.calls[1].dep = Some(260))]);
    let lay = |journey: &Value| {
        let mut trip = told(&Journey::default());
        trip["journey"] = journey.clone();
        serde_json::from_value::<Lay>(json!({"trip":trip,"now":0,"bare":true}))
            .unwrap()
            .laid()
            .unwrap()
            .shown
            .unwrap()
            .journey
    };
    let shown = open(&j)["journey"].take();
    assert_eq!(lay(&shown), None);
    assert_eq!(lay(&json!(words(&journey(100, 300, vec![Kind::Ride(r)])))), None);
}
