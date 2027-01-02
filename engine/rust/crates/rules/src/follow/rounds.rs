//! When the live times are asked for, how closely the journey is watched, when it is over, and how it comes back.
use super::tests::{ask, journey, App};
use serde_json::{json, Value};

const MIN: i64 = 60_000;
/// By the clock of `journey`: it goes from 0 to here, and its train from 390 to 600 s.
const END: i64 = 760_000;

/// The question of this moment, if there is one.
fn asked(app: &mut App, now: i64) -> Option<Value> {
    Some(app.tick(now)["hear"].clone()).filter(|h| !h.is_null())
}
fn answer(app: &mut App, now: i64, hear: &Value, ok: bool) -> Value {
    app.did(now, json!({"heard":{"id":hear["id"],"answer":ok.then_some("")}}))
}
/// Every second until `to`, with an answer to each question at once. When it was asked, and how it was at last.
fn on(app: &mut App, from: i64, to: i64) -> (Vec<i64>, Value) {
    let (mut all, mut last) = (vec![], Value::Null);
    for now in (from..=to).step_by(1000) {
        last = app.tick(now);
        if !last["hear"].is_null() {
            all.push(now / 1000);
            last = answer(app, now, &last["hear"].clone(), true);
        }
        if last["show"]["over"] == true {
            return (all, last);
        }
    }
    (all, last)
}
/// Its times are live, and heard at this moment.
fn live(app: &mut App, at: i64) {
    let leg = &mut app.q["steps"][1]["legs"][0];
    (leg["live"], leg["heard"]) = (json!(true), json!(at));
}

#[test]
fn it_is_asked_for_every_half_minute() {
    let mut app = journey();
    let first = asked(&mut app, 0).unwrap();
    // Not again before the answer, and then from when it was asked.
    assert!(asked(&mut app, 40_000).is_none());
    assert!(answer(&mut app, 41_000, &first, true)["hear"]["id"].is_number(), "the phone slept until then");
    let (all, _) = on(&mut journey(), 0, 100_000);
    assert_eq!(all, [0, 30, 60, 90]);
    let (mut app, mut saving) = (journey(), journey());
    saving.q["lowPower"] = json!(true);
    for (app, wait) in [(&mut app, 60_000), (&mut saving, 120_000)] {
        let hear = asked(app, 0).unwrap();
        assert!(answer(app, 1000, &hear, false)["hear"].is_null());
        assert!(asked(app, wait - 1000).is_none() && asked(app, wait).is_some(), "after one that failed");
    }
}

#[test]
fn nothing_is_asked_long_before_it_begins() {
    let mut app = journey();
    let (all, _) = on(&mut app, -40 * MIN, -29 * MIN);
    // (half an hour before is where its live times begin to matter)
    assert_eq!(all, [-1770, -1740]);
}

#[test]
fn what_the_engine_knows_nothing_of_is_not_asked_for_for_ever() {
    // Its train is there at 600 s. Until it is heard of after that it may be late.
    let mut app = journey();
    on(&mut app, 0, 590_000);
    app.q["steps"][1]["legs"][0]["heard"] = json!(590_000);
    assert!(asked(&mut app, 630_000).is_some());
    let mut app = journey();
    on(&mut app, 0, 720_000);
    app.q["steps"][1]["legs"][0]["heard"] = json!(721_000);
    assert!(on(&mut app, 722_000, END + 20 * MIN).0.is_empty());
}

#[test]
fn only_the_answer_to_the_last_question_counts() {
    let mut app = journey();
    let first = asked(&mut app, 0).unwrap();
    // They are on another vehicle now.
    app.q["steps"][1]["legs"][0]["key"] = json!("s|d");
    let second = asked(&mut app, 2000).unwrap();
    assert!(answer(&mut app, 3000, &first, true)["hear"].is_null());
    assert!(asked(&mut app, 50_000).is_none(), "the second is still out");
    assert!(answer(&mut app, 51_000, &second, true)["hear"]["id"].is_number());
    // Another plan is asked for at once.
    app.q["journey"] = json!(2);
    assert!(asked(&mut app, 52_000).is_some());
}

#[test]
fn it_is_asked_for_as_soon_as_they_look_at_it_again() {
    let mut app = journey();
    on(&mut app, 0, 1000);
    app.q["hidden"] = json!(true);
    assert!(asked(&mut app, 5000).is_none());
    app.q["hidden"] = json!(false);
    assert!(asked(&mut app, 9000).is_some());
}

#[test]
fn a_short_gap_in_the_network_is_not_said() {
    let mut app = journey();
    on(&mut app, 0, 1000);
    live(&mut app, 1000);
    let notice = |app: &mut App, now: i64| app.tick(now)["show"]["notice"].clone();
    app.q["online"] = json!(false);
    assert_eq!(notice(&mut app, 2000), "none");
    assert_eq!(notice(&mut app, 11_900), "none");
    assert_eq!(notice(&mut app, 12_000), "offline");
    app.q["online"] = json!(true);
    // Back: it is asked for at once, and what is said stays until the answer has come.
    let out = app.tick(13_000);
    assert!(out["hear"]["id"].is_number());
    assert_eq!(out["show"]["notice"], "none", "its times are not old yet");
    answer(&mut app, 13_500, &out["hear"], true);
    // In and out again: not at every flicker.
    let mut all = vec![];
    for s in 14..=22 {
        app.q["online"] = json!(s % 2 == 0);
        let out = app.tick(s * 1000);
        if !out["hear"].is_null() {
            all.push(s);
            answer(&mut app, s * 1000, &out["hear"], true);
        }
    }
    assert_eq!(all, [18]);
}

#[test]
fn what_is_asked_for_is_not_given_up_in_a_tunnel() {
    let mut app = journey();
    let hear = asked(&mut app, 0).unwrap();
    app.q["online"] = json!(false);
    app.tick(1000);
    app.q["online"] = json!(true);
    assert!(asked(&mut app, 7000).is_none());
    // (an answer after all: it need not be asked for again. None: at once)
    let mut other = journey();
    let (of_other, _) = (asked(&mut other, 0).unwrap(), other.with(1000, json!({"online":false})));
    assert!(answer(&mut app, 8000, &hear, true)["hear"].is_null());
    assert!(answer(&mut other, 8000, &of_other, false)["hear"]["id"].is_number());
}

#[test]
fn old_live_times_are_said_to_be_old() {
    let mut app = journey();
    let hear = asked(&mut app, 0).unwrap();
    live(&mut app, 0);
    assert_eq!(answer(&mut app, 1000, &hear, true)["show"]["notice"], "none");
    // While it is asked for nobody says so yet.
    let hear = asked(&mut app, 75_000).unwrap();
    let out = answer(&mut app, 76_000, &hear, false);
    assert_eq!(out["show"]["notice"], "stale");
    let out = app.tick(140_000);
    assert!(out["hear"]["id"].is_number());
    assert_eq!(out["show"]["notice"], "stale", "what is said stays until the answer");
}

#[test]
fn it_is_over_half_an_hour_after_its_end() {
    let (_, last) = on(&mut journey(), 0, END + 40 * MIN);
    assert_eq!(last["show"]["over"], true);
    assert_eq!(last["show"]["precision"], "off");
    let (_, last) = on(&mut journey(), 0, END + 30 * MIN);
    assert_eq!(last["show"]["over"], false);
    // The phone slept for hours: it is asked for before it is over, and may have become later.
    let mut app = journey();
    on(&mut app, 0, END);
    let out = app.tick(END + 300 * MIN);
    assert_eq!(out["show"]["over"], false);
    assert!(out["hear"]["id"].is_number());
    let mut later = journey();
    on(&mut later, 0, 1000);
    let hear = asked(&mut later, END + 40 * MIN).unwrap();
    later.q["end"] = json!(END + 20 * MIN);
    assert_eq!(answer(&mut later, END + 40 * MIN, &hear, true)["show"]["over"], false);
    assert_eq!(answer(&mut app, END + 300 * MIN, &out["hear"], false)["show"]["over"], true, "nobody says otherwise");
}

#[test]
fn it_is_over_ten_minutes_after_they_arrived() {
    let mut app = journey();
    on(&mut app, 0, 1000);
    for s in 0..40 {
        app.at(610_000 + s * 1000, [0.002, 0.022]);
    }
    assert_eq!(app.tick(650_000)["show"]["settled"], true);
    assert_eq!(on(&mut app, 651_000, 1_200_000).1["show"]["over"], false);
    assert_eq!(on(&mut app, 1_201_000, 1_260_000).1["show"]["over"], true);
    // (also while an offer of the same day would still run)
    assert_eq!(app.tick(1_300_000)["show"]["precision"], "off");
}

#[test]
fn one_that_is_only_open_does_not_end_and_wants_no_position() {
    let mut app = journey();
    app.q["browsing"] = json!(true);
    let (all, last) = on(&mut app, 0, END + 40 * MIN);
    assert!(all.len() > 50, "{all:?}");
    assert_eq!((&last["show"]["over"], &last["show"]["precision"]), (&json!(false), &json!("off")));
    app.q["seen"] = json!(false);
    app.q["journey"] = json!(2);
    assert!(asked(&mut app, 0).is_none(), "out of sight nobody reads it");
    app.q["browsing"] = json!(false);
    assert!(asked(&mut app, 1000).is_some());
}

#[test]
fn the_moments_move_with_the_clock() {
    let mut app = journey();
    on(&mut app, 0, 1000);
    // The clock of the journey is put back by ten minutes: not ten minutes without live times.
    app.offset = -600_000;
    assert!(asked(&mut app, -590_000).is_none());
    assert!(asked(&mut app, -570_000).is_some());
}

#[test]
fn positions_are_asked_for_as_closely_as_the_step_allows() {
    let precision = |app: &mut App, now: i64, hidden: bool| {
        app.with(now, json!({"hidden":hidden}))["show"]["precision"].as_str().unwrap().to_owned()
    };
    let mut app = journey();
    for (now, hidden, is) in [
        (-120 * MIN, true, "off"),
        (-50 * MIN, true, "coarse"),
        (-50 * MIN, false, "precise"),
        (-10 * MIN, true, "precise"),
        (END + 31 * MIN, true, "coarse"),
    ] {
        assert_eq!(precision(&mut app, now, hidden), is, "at {now}");
    }
    assert_eq!(precision(&mut journey(), END + 31 * MIN, false), "off");
    // In the train, with a while to go: the rest of its way is long only with its end further off.
    let mut app = journey();
    app.q["steps"][1]["t1"] = json!(900_000);
    app.at(380_000, [0., 0.002]);
    app.at(395_000, [0., 0.0035]);
    app.at(400_000, [0., 0.005]);
    assert_eq!(app.at(402_000, [0., 0.0055])["show"]["boarded"], true);
    assert_eq!(precision(&mut app, 403_000, true), "ride");
    assert_eq!(precision(&mut app, 403_000, false), "precise");
    app.q["rough"] = json!(true);
    assert_eq!(precision(&mut app, 403_000, false), "coarse");
    app.q["rough"] = json!(false);
    app.q["steps"][1]["t1"] = json!(570_000);
    assert_eq!(precision(&mut app, 404_000, true), "precise", "soon to get off");
}

#[test]
fn the_screen_stays_on_but_for_a_long_ride() {
    let awake =
        |app: &mut App, now: i64, saving: bool| app.with(now, json!({"lowPower":saving}))["show"]["awake"] == true;
    let mut app = journey();
    assert!(!awake(&mut app, -301_000, false) && awake(&mut app, -300_000, false));
    // (without a position: by the clock)
    assert!(awake(&mut app, 100_000, true), "on foot");
    assert!(awake(&mut app, 300_000, false) && !awake(&mut app, 300_000, true), "they wait");
    assert!(!awake(&mut app, 400_000, false), "on a ride");
    assert!(awake(&mut app, 430_000, true), "soon to get off");
    assert!(awake(&mut app, END + 120_000, false) && !awake(&mut app, END + 121_000, false));
    app.at(380_000, [0., 0.002]);
    assert!(awake(&mut app, 381_000, false) && !awake(&mut app, 381_000, true), "at the stop");
}

/// 0.01 degrees are 1.1 km.
const FAR: [f64; 2] = [0.05, 0.01];
#[test]
fn two_fixes_say_that_they_are_somewhere_else() {
    let back = || {
        let mut app = journey();
        app.q["returned"] = json!(true);
        app
    };
    let elsewhere = |out: &Value| out["show"]["elsewhere"] == true;
    let mut app = back();
    assert!(!elsewhere(&app.at(100_000, FAR)));
    assert!(!elsewhere(&app.at(104_000, FAR)), "too soon after the first");
    assert!(elsewhere(&app.at(105_000, FAR)));
    // Nobody is there so fast: that one was wrong, and the next one agrees.
    let mut app = back();
    app.at(100_000, FAR);
    assert!(!elsewhere(&app.at(105_000, [0.1, 0.01])));
    assert!(elsewhere(&app.at(111_000, [0.1, 0.01])));
    // One on the way is enough.
    let mut app = back();
    app.at(100_000, [0., 0.001]);
    app.at(110_000, FAR);
    assert!(!elsewhere(&app.at(120_000, FAR)));
    // Too rough, too old, or nobody asks.
    let fix = |t: i64, acc: f64| json!({"fixes":[{"ll":FAR,"t":t,"acc":acc}]});
    let mut app = back();
    for s in 0..3 {
        assert!(!elsewhere(&app.with(100_000 + s * 10_000, fix(100_000 + s * 10_000, 60.))));
        assert!(!elsewhere(&app.with(101_000 + s * 10_000, fix(70_500 + s * 10_000, 6.))));
    }
    let mut app = journey();
    app.at(100_000, FAR);
    assert!(!elsewhere(&app.at(110_000, FAR)));
    // Before it goes on again one look is all there is.
    let mut app = back();
    let mut look = fix(100_000, 6.);
    look["peek"] = json!(true);
    assert!(elsewhere(&app.with(100_000, look)));
    assert!(!elsewhere(&app.tick(100_000)));
}

#[test]
fn what_becomes_of_it_after_the_app_was_ended() {
    let back = |more: Value| {
        let mut q = json!({"now":0,"end":1000,"asks":true});
        q.as_object_mut().unwrap().extend(more.as_object().unwrap().clone());
        ask("back", &q)["is"].as_str().unwrap().to_owned()
    };
    let late = 1000 + 31 * MIN;
    let hours = 1000 + 361 * MIN;
    for (given, is) in [
        (json!({}), "go"),
        (json!({"elsewhere":true}), "offer"),
        (json!({"busy":true}), "offer"),
        (json!({"busy":true,"elsewhere":true,"wanted":true}), "go"),
        (json!({"partial":true}), "offer"),
        (json!({"partial":true,"wanted":true}), "go"),
        // It should be over: what does the engine say?
        (json!({"now":1000}), "hear"),
        (json!({"now":1000,"wanted":true}), "hear"),
        (json!({"now":1000,"heard":true}), "over"),
        (json!({"now":1000,"heard":true,"end":9000}), "offer"),
        (json!({"now":1000,"heard":true,"end":9000,"wanted":true}), "go"),
        (json!({"now":1000,"partial":true}), "over"),
        (json!({"now":hours}), "over"),
        // Nobody can be asked: it goes on for as long as it would have.
        (json!({"asks":false,"now":1000}), "go"),
        (json!({"asks":false,"now":late}), "over"),
        (json!({"end":null,"since":0,"now":359 * MIN}), "go"),
        (json!({"end":null,"since":0,"now":361 * MIN}), "over"),
    ] {
        assert_eq!(back(given.clone()), is, "{given}");
    }
}

#[test]
fn a_long_delay_on_the_first_ride_keeps_live_times_and_notices_going() {
    let mut app = journey();
    app.q["planned"] = json!(0);
    let first = asked(&mut app, 0).unwrap();
    live(&mut app, 0);
    answer(&mut app, 1000, &first, true);
    let delay = 45 * MIN;
    for i in 0..3 {
        app.q["steps"][i]["t0"] = json!(app.q["steps"][i]["t0"].as_i64().unwrap() + delay);
        app.q["steps"][i]["t1"] = json!(app.q["steps"][i]["t1"].as_i64().unwrap() + delay);
    }
    app.q["end"] = json!(END + delay);
    // Still inside the planned trip window: live updates, stale/offline notices and screen-on continue.
    let out = app.tick(40_000);
    assert_eq!(out["show"]["live"], true);
    assert!(out["hear"]["id"].is_number(), "polling must continue despite +45 min delay: {out}");
    assert_eq!(out["show"]["awake"], true);
    app.q["online"] = json!(false);
    app.tick(41_000);
    assert_eq!(app.tick(55_000)["show"]["notice"], "offline");
}
