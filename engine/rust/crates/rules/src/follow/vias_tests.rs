//! What they are asked before another way leaves out a stop they wanted to make, and what that way goes by.
use super::tests::*;
use serde_json::{json, Value};

const VIA: [f64; 2] = [0., 0.002];
/// A quarter of an hour at a place 222 m to the east, then on to a train whose last stop is a via too, and a walk from there.
fn trip() -> App {
    let line =
        |mode: &str, points: Value, stops: Value| json!({"mode":mode,"points":points,"km":[0,0.222],"stops":stops});
    let steps = json!([
        {"t0":0,"t1":170000,"routed":true,"side":"to","to":VIA},
        {"t0":1070000,"t1":1240000,"routed":true,"side":"from","next":2,"to":[0,0.004]},
        {"t0":1300000,"t1":1600000,"key":"R|2","from":[0,0.004],"to":[0,0.006],"line":"R",
         "legs":[{"key":"r|d","to":2,"stops":[{"seq":1,"call":0},{"seq":2,"call":1}]}],
         "calls":[{"at":1300000,"dep":1300000,"station":"st:x"},{"at":1600000,"station":"st:y"}]},
        {"t0":1600000,"t1":1770000,"routed":true,"finalWalk":true,"to":[0.002,0.006]}]);
    let layout = json!([
        line("foot", json!([[0, 0], VIA]), json!([])),
        line("foot", json!([VIA, [0, 0.004]]), json!([])),
        line("train", json!([[0, 0.004], [0, 0.006]]), json!([0, 0.222])),
        line("foot", json!([[0, 0.006], [0.002, 0.006]]), json!([]))
    ]);
    let mut app = App::on(steps, layout);
    app.q["vias"] = json!([place(), {"station":"st:y"}]);
    app
}
fn place() -> Value {
    json!({"station":"","stayS":900,"point":{"lat":VIA[0],"lon":VIA[1]}})
}
/// They walk there and stay until this second.
fn there(until: i64) -> App {
    let mut app = trip();
    for s in (0..=until).step_by(5) {
        app.at(s * 1000, [0., 0.002_f64.min(s as f64 * 0.000_012)]);
    }
    app
}
fn asked(out: &Value) -> Option<u64> {
    out["show"]["question"]["via"].as_u64()
}
fn says(app: &mut App, now: i64, out: &Value, yes: bool) -> Value {
    app.did(now, json!({"been":{"id":out["show"]["question"]["id"],"yes":yes}}))
}
/// The vias of the way, by number, and their stays.
fn by(out: &Value) -> Vec<(u64, f64)> {
    let vias = out["another"]["vias"].as_array().unwrap_or_else(|| panic!("none is planned: {out}"));
    vias.iter().map(|v| (v["n"].as_u64().unwrap(), v["stayS"].as_f64().unwrap())).collect()
}
fn replan() -> Value {
    json!({"another":{}})
}

#[test]
fn a_via_still_to_come_stays_and_one_they_are_at_keeps_what_is_left_of_its_stay() {
    let mut app = there(60);
    let out = app.did(61_000, replan());
    assert_eq!((asked(&out), by(&out)), (None, vec![(0, 900.), (1, 0.)]));
    assert_eq!((&out["another"]["start"], &out["another"]["been"]), (&json!("position"), &json!(0)));
    assert_eq!((&out["show"]["been"], &out["show"]["staying"]), (&json!(0), &json!(900.)));
    // They came after two and a half minutes. The engine plans nothing through one of several from so near: only they know whether they are done with it.
    let mut app = there(465);
    let out = app.did(470_000, replan());
    assert_eq!((asked(&out), &out["another"]), (Some(0), &Value::Null));
    let out = says(&mut app, 471_000, &out, false);
    let left = by(&out)[0].1;
    assert!((560. ..590.).contains(&left) && out["show"]["staying"] == left, "{left}");
    // The only one is planned through.
    let mut app = there(465);
    app.q["vias"] = json!([place()]);
    assert_eq!(by(&app.did(470_000, replan())), [(0, left + 1.)]);
}

#[test]
fn one_that_looks_done_with_is_asked_about_before_it_is_left_out() {
    let gone = || {
        let mut app = there(1000);
        for s in (1005..1100).step_by(5) {
            app.at(s * 1000, [0., 0.002 + (s - 1000) as f64 * 0.000_012]);
        }
        app
    };
    let mut app = gone();
    let out = app.did(1_100_000, replan());
    assert_eq!((asked(&out), &out["show"]["been"]), (Some(0), &json!(1)));
    // It stands until they answer, and another number answers nothing.
    assert_eq!(asked(&app.tick(1_101_000)), Some(0));
    assert_eq!(asked(&app.did(1_102_000, json!({"been":{"id":99,"yes":true}}))), Some(0));
    let yes = says(&mut app, 1_103_000, &out, true);
    assert_eq!((by(&yes), &yes["another"]["been"], asked(&yes)), (vec![(1, 0.)], &json!(1), None));
    assert!(says(&mut app, 1_104_000, &out, true)["another"].is_null(), "once");
    // One that they say they have not been to has all of its stay.
    let mut app = gone();
    let out = app.did(1_100_000, replan());
    assert_eq!(by(&says(&mut app, 1_101_000, &out, false)), [(0, 900.), (1, 0.)]);
    // They chose something else, or go on by another plan.
    for (did, journey) in [(json!({"cancel":true}), 1), (json!({}), 2)] {
        let mut app = gone();
        let out = app.did(1_100_000, replan());
        app.q["journey"] = json!(journey);
        assert_eq!(asked(&app.did(1_101_000, did)), None);
        assert!(says(&mut app, 1_102_000, &out, true)["another"].is_null());
    }
}

#[test]
fn without_a_position_the_times_say_what_to_ask_about() {
    let mut app = trip();
    let out = app.did(1_400_000, replan());
    assert_eq!((asked(&out), &out["show"]["been"]), (Some(0), &json!(0)), "nothing is hidden by the clock alone");
    assert_eq!(by(&says(&mut app, 1_401_000, &out, true)), [(1, 0.)]);
}

#[test]
fn a_trip_goes_on_by_other_vias() {
    let pin = |m: f64| json!({"station":"","stayS":60,"point":{"lat":0.01,"lon":m}});
    let by_these = |vias: Value, behind: u64| json!({"another":{"vias":vias,"behind":behind}});
    // It has not begun: it keeps its time and its start.
    let mut app = trip();
    app.q["steps"][0]["t0"] = json!(50_000);
    let out = app.did(10_000, by_these(json!([place(), pin(1.)]), 0));
    assert_eq!((&out["another"]["start"], &out["another"]["leave"]), (&Value::Null, &json!(50_000.)));
    assert_eq!(by(&out), [(0, 900.), (1, 60.)]);
    assert!(app.did(11_000, replan())["another"]["leave"].is_null(), "from where they are, and now");
    // Under way, with what is left of the stay, also where another one comes before it.
    let mut app = there(465);
    let out = app.did(470_000, by_these(json!([pin(1.), place()]), 0));
    assert_eq!(asked(&out), Some(0), "they are at it, and leave it in");
    assert_eq!(by(&says(&mut app, 470_000, &out, false)), [(0, 60.), (1, 900.)]);
    let out = app.did(470_000, by_these(json!([place(), pin(1.)]), 0));
    let out = says(&mut app, 470_000, &out, false);
    assert!((560. ..590.).contains(&by(&out)[0].1), "{out}");
    assert_eq!(asked(&app.did(470_000, by_these(json!([pin(1.)]), 0))), None, "nothing to ask of one they take off");
    // One passed while the list was open is taken off too. One put back in by hand is not.
    let mut app = there(1000);
    for s in (1005..1100).step_by(5) {
        app.at(s * 1000, [0., 0.002 + (s - 1000) as f64 * 0.000_012]);
    }
    let out = app.did(1_100_000, by_these(json!([place(), pin(1.)]), 0));
    assert_eq!((by(&out), &out["another"]["been"]), (vec![(1, 60.)], &json!(1)));
    assert_eq!(by(&app.did(1_100_000, by_these(json!([place(), pin(1.)]), 1))), [(0, 900.), (1, 60.)]);
    assert!(by(&app.did(1_100_000, by_these(json!([]), 0))).is_empty());
}

/// The phone was locked: what they are asked goes by where they are now, and that may come in a moment.
#[test]
fn nobody_is_asked_before_a_position_that_is_about_to_come() {
    let locked = || {
        let mut app = there(60);
        (app.q["located"], app.q["seen"]) = (json!(true), json!(false));
        app.tick(1_400_000);
        app.q["seen"] = json!(true);
        app
    };
    let mut app = locked();
    let out = app.did(1_401_000, replan());
    assert_eq!((asked(&out), &out["another"]), (None, &Value::Null));
    assert_eq!(by(&app.at(1_403_000, [0., 0.001])), [(0, 900.), (1, 0.)], "they have not been there yet");
    let mut app = locked();
    app.did(1_401_000, replan());
    assert_eq!(asked(&app.tick(1_407_000)), Some(0), "none has come");
}

/// From the last stop of the train on the second one is behind them, and on the train the first.
#[test]
fn a_via_is_behind_who_went_on_by_train() {
    let mut app = there(1000);
    let on = |s: i64| if s < 1300 { [0., 0.004] } else { [0., 0.004 + 0.000_01 * (s - 1300) as f64] };
    for s in (1240..1420).step_by(5) {
        app.at(s * 1000, on(s));
    }
    let out = app.did(1_420_000, replan());
    assert_eq!((&out["show"]["been"], asked(&out)), (&json!(1), Some(0)));
    let out = says(&mut app, 1_421_000, &out, true);
    assert_eq!((&out["another"]["start"], by(&out)), (&json!("vehicle"), vec![(1, 0.)]));
}

/// Somebody has the journey open and does not follow it.
#[test]
fn who_only_looks_at_it_is_not_waited_for_and_begins_wherever_the_app_says() {
    let mut app = trip();
    (app.q["browsing"], app.q["located"]) = (json!(true), json!(true));
    let out = app.did(1_400_000, json!({"another":{"vias":[]}}));
    assert!(out["another"].is_object() && out["another"]["start"].is_null(), "{out}");
}
