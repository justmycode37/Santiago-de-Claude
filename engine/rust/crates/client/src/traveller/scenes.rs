//! Days that went wrong once.
use super::*;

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
    day.go(&[Go(40 * 60)]);
    assert!(town::apart(day.w.me.at, town::GOAL) < 5.);
    assert_eq!(day.show()["track"]["arrived"], true);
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
    let marks = &day.show()["marks"][0];
    assert!(marks["eta"].is_number(), "{marks}");
    assert_eq!((&day.show()["track"]["off"], &day.show()["asking"]), (&json!(false), &json!(false)));
    day.go(&[Go(70 * 60)]);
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
