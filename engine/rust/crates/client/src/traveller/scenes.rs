//! Days that went wrong once.
use super::*;
use crate::pb;
use base64::{engine::general_purpose::STANDARD, Engine};
use prost::Message;

const TRAM: &str = "T1-510|2026-12-29";
const TRAIN: &str = "IR-522|2026-12-29";

/// On the way, and everything works. The tram leaves at 8:30, the train at 8:42.
fn off_they_go() -> Day {
    let mut day = Day::new();
    day.go(&[Go(5)]);
    assert_eq!(day.keys(), [TRAM, TRAIN]);
    day
}
fn start(day: &Day) -> &Value {
    &day.show()["onward"]["start"]
}

#[test]
fn a_day_without_trouble_ends_where_they_wanted_to_go() {
    let mut day = off_they_go();
    day.go(&[Go(35 * 60)]);
    assert_eq!(day.w.me.aboard.as_ref().unwrap().0, "T1-510");
    assert_eq!(on(day.show())[0], json!([1]));
    day.go(&[Go(30 * 60)]);
    assert!(town::apart(day.w.me.at, town::GOAL) < 5.);
    assert_eq!(day.show()["track"]["arrived"], true);
    // Nobody has to end it.
    day.go(&[Go(11 * 60)]);
    assert!(day.phone.trip.is_none());
    day.is_well();
}

/// The train became later while the app was closed. What should be over is asked for first, and offered.
#[test]
fn a_journey_that_became_later_is_offered_after_a_restart() {
    for (net, offers) in [(true, true), (false, false)] {
        let mut day = off_they_go();
        day.go(&[Go(20 * 60), Net(false), Delay(1, 40), Go(50 * 60), Net(net), Slow(4000), Restart]);
        assert!(day.phone.trip.is_none() && !day.phone.offers, "it is asked for");
        day.go(&[Go(10)]);
        assert_eq!(day.phone.offers, offers, "with a network: {net}");
        day.go(&[GoOn, Go(5)]);
        assert_eq!(day.keys().len(), if offers { 2 } else { 0 });
        day.go(&[Go(40 * 60)]);
        assert!(!offers || day.show()["track"]["arrived"] == true);
        day.is_well();
    }
}

/// They took a train the other way, and the app was ended: it goes on by itself, until the first fixes have them somewhere else.
#[test]
fn what_goes_on_by_itself_is_offered_once_they_are_seen_elsewhere() {
    let mut day = off_they_go();
    day.w.me.at = [town::HOME[0] - 4000., town::HOME[1] - 4000.];
    day.go(&[Gps(false), Stray(225), Restart, Go(30)]);
    assert_eq!(day.keys(), [TRAM, TRAIN]);
    day.go(&[Gps(true), Go(10)]);
    assert!(day.phone.offers && day.phone.trip.is_none());
    day.go(&[GoOn, Go(60)]);
    assert_eq!(day.keys(), [TRAM, TRAIN], "they wanted to go on with it");
    day.is_well();
}

/// The live times are heard all along, out of a tunnel at once, and a short gap is not said.
#[test]
fn live_times_are_asked_for_again_as_soon_as_the_network_is_back() {
    let mut day = off_they_go();
    day.go(&[Delay(1, 1), Go(20 * 60), Net(false), Go(5)]);
    assert_eq!(day.show()["notice"], "none");
    day.go(&[Go(8)]);
    assert_eq!(day.show()["notice"], "offline");
    day.go(&[Delay(1, 3), Net(true), Go(4)]);
    assert_eq!(day.show()["notice"], "none");
    // (the engine reads its next file of them by then)
    day.go(&[Go(60)]);
    assert_eq!(phone::leaves(day.phone.trip.as_ref().unwrap().rides().nth(1).unwrap().1), town::at(8, 45));
    day.is_well();
}

/// The tram leaves without them while there is no position, and then the phone's clock is put back: only the clock says that they are on it.
#[test]
fn another_way_begins_where_they_left_the_first_also_by_a_clock_put_back() {
    for anew in [false, true] {
        let mut day = off_they_go();
        day.go(&[Anew(anew), Go(25 * 60), Stray(330), Go(280), Gps(false), Go(200)]);
        assert_eq!(start(&day), "restart");
        day.go(&[Clock(-30), Replan, Go(2)]);
        day.is_well();
        assert_ne!(day.keys()[0], TRAM);
    }
}

/// They took the bus over the hill in place of the train, and go on by it.
#[test]
fn another_vehicle_takes_the_place_of_the_one_planned() {
    let mut day = on_the_bus();
    day.go(&[Accept, Go(5)]);
    assert_eq!(
        (day.phone.ends.as_slice(), day.keys().as_slice()),
        (&["install"][..], &["B2-507|2026-12-29".into()][..])
    );
    day.go(&[Go(45 * 60)]);
    assert_eq!(day.show()["track"]["arrived"], true);
    day.is_well();
}
fn on_the_bus() -> Day {
    let mut day = off_they_go();
    day.go(&[Go(36 * 60), Hop, Go(300)]);
    assert!(day.show()["offer"]["id"].is_number(), "{}", day.show());
    day
}

/// They hear what became of an offer they took, whatever comes before its plan does.
#[test]
fn an_offer_they_took_is_never_forgotten() {
    for (then, said) in [(Options, "lost"), (Clock(-30), "lost"), (Fail(true), "rejected"), (Go(20), "install")] {
        let mut day = on_the_bus();
        day.go(&[Slow(15_000), Accept, then, Go(60)]);
        assert_eq!(day.phone.ends, [said], "after {then:?}");
        day.is_well();
    }
}

/// They cut across a field, and the way from there is theirs: the walk goes on along it and is not asked for again.
#[test]
fn a_walk_goes_on_from_where_they_went() {
    let mut day = off_they_go();
    day.go(&[Go(60), Stray(0), Go(90), Return, Go(60)]);
    let marks = &day.show()["trip"]["steps"][0];
    assert!(marks["eta"].is_number(), "{marks}");
    assert_eq!((&day.show()["track"]["off"], &day.show()["asking"]), (&json!(false), &json!(false)));
    day.go(&[Go(60 * 60)]);
    assert_eq!(day.show()["track"]["arrived"], true);
    day.is_well();
}

#[test]
fn what_was_asked_before_the_end_comes_to_nothing() {
    let mut day = off_they_go();
    day.go(&[Slow(9000), Replan, Go(2), End, Go(20)]);
    day.is_well();
    assert!(day.phone.trip.is_none());
}

#[test]
fn only_the_last_question_counts() {
    // (its answer comes after that to the one before, or is there first)
    for slow in [[8000, 9000], [20_000, 100]] {
        let mut day = off_they_go();
        day.go(&[Go(60), Slow(slow[0]), Replan, Go(4), Slow(slow[1]), Replan, Go(40)]);
        day.is_well();
        assert_eq!(day.phone.trip.as_ref().unwrap().asked, 3);
    }
}

/// The train leaves late, and nobody hears of it but the phone in it, by its place. What is shown and said goes by that, and what is kept and asked with by the engine.
#[test]
fn a_journey_goes_by_the_place_of_the_train_they_are_in() {
    let mut day = off_they_go();
    let now = |day: &Day| {
        let words = STANDARD.decode(&day.phone.trip.as_ref().unwrap().journey).unwrap();
        let j = pb::Journey::decode(&*words).unwrap();
        let heard =
            j.known.as_ref().unwrap().heard.iter().filter_map(|h| h.trip.as_ref()).find(|t| t.trip_id == "IR-522");
        let arr = |legs: &[pb::Leg]| legs.iter().filter_map(phone::ride).next_back().unwrap().to.as_ref().unwrap().arr;
        let heard = heard.and_then(|t| t.calls.last()).unwrap().arr;
        [arr(&j.legs), j.said.as_ref().map(|s| s.arrive), heard].map(|t| i64::from(t.unwrap()))
    };
    day.go(&[Delay(1, 1), Go(30 * 60), Net(false), Delay(1, 4)]);
    let was = now(&day);
    let id = 77;
    let own = |day: &Day, op: &str, more: Value| {
        let mut q = json!({"tracker":id,"op":op,"engine":day.w.clock_s(),"device":day.w.clock_s()});
        q.as_object_mut().unwrap().extend(more.as_object().unwrap().clone());
        phone::rule(json!({"own":{"track":q}}))
    };
    let calls = day.w.town.calls("IR-522");
    let hops = (1..calls.len()).map(|k| {
        let (a, b) = (calls[k - 1], calls[k]);
        json!({"from":town::place(a.0),"to":town::place(b.0),"dep":a.1 - 180,"arr":b.1 - 180,"seq":k,"mode":"rail"})
    });
    let plan = json!({"id":TRAIN,"hops":hops.collect::<Vec<_>>(),"length":150,"isSure":true,"from":0,"to":2});
    own(&day, "plan", json!({ "plan": plan }));
    day.phone.own = Some(id);
    for _ in 0..25 * 60 {
        day.go(&[Go(1)]);
        let (t, at) = *day.w.fixes.last().unwrap();
        let at = town::place(at);
        let speed = if day.w.me.aboard.is_some() { 20. } else { 0. };
        own(&day, "fix", json!({"dot":at,"fix":{"at":at,"accuracy":8,"t":t / 1000,"speed":speed,"course":90}}));
    }
    let is = now(&day);
    let [ride, said, heard] = [0, 1, 2].map(|i| is[i] - was[i]);
    assert!((160..=200).contains(&ride) && (160..=200).contains(&said), "three minutes later: {ride} s, said {said} s");
    assert_eq!(heard, 0, "by the engine it is where it was");
    day.go(&[Net(true)]);
    day.is_well();
}
