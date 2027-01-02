use super::*;
use serde_json::{json, Value};
use std::cell::RefCell;

/// The parts of the following, each asked for itself.
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
enum Part {
    Follow(Box<Followed>),
    Snap(Snapped),
    Clock(travel::Clock),
    Riding(travel::Riding),
    Route(Route),
    Missed(Departure),
    Rolling(Rolling),
    Walk(Walk),
    Progress(Progress),
    Reached(Reached),
}
#[derive(Deserialize)]
struct Snapped {
    layout: Vec<projection::Step>,
    #[serde(flatten)]
    request: projection::Request,
}
#[derive(Deserialize)]
struct Followed {
    layout: Vec<projection::Step>,
    // Which of the memories left so far it goes on from.
    state: Option<usize>,
    #[serde(flatten)]
    input: follow::Input,
}
thread_local!(static MEMORIES: RefCell<Vec<follow::Memory>> = const { RefCell::new(Vec::new()) });

fn ask(q: Value) -> Value {
    match serde_json::from_value(q).unwrap() {
        Part::Follow(q) => MEMORIES.with_borrow_mut(|all| {
            let mut m = q.state.map(|i| all[i].clone()).unwrap_or_default();
            let (effects, view) = q.input.advance(&q.layout, &mut m).unwrap();
            let out = json!({"state":all.len(), "track":m.track, "permanent":m.permanent, "riding":m.riding,
                "early":m.early, "gone":m.gone, "passed":m.passed, "effects":effects, "view":view,
                "exits":view.exits.iter().map(|e| &e.look).collect::<Vec<_>>()});
            all.push(m);
            out
        }),
        Part::Snap(q) => {
            let p = q.request.project(&q.layout);
            json!({"best":p.best, "carried":p.carried, "jump":p.jump, "fresh":p.fresh, "walkTol":p.walk_tol, "tol":p.tol})
        }
        Part::Clock(q) => json!(q.timed()),
        Part::Riding(q) => json!(q.shown()),
        Part::Route(q) => {
            let (counts, track, arrived, permanent) = q.decide();
            let mut out = json!(counts);
            out["track"] = json!(track);
            out["arrived"] = json!(arrived);
            out["permanent"] = json!(permanent);
            out
        }
        Part::Missed(q) => json!(q.missed()),
        Part::Rolling(q) => json!(q.rolling()),
        Part::Walk(q) => json!(q.times()),
        Part::Progress(q) => json!(q.follow()),
        Part::Reached(q) => json!(q.reached()),
    }
}
/// A question that apps ask too.
fn question(q: Value) -> Value {
    let answer: Value = serde_json::from_str(&crate::answer(&json!({"tracking":q}).to_string())).unwrap();
    assert!(answer["wrong"].is_null(), "{answer}");
    answer["is"].clone()
}

#[test]
fn poor_accuracy_requires_time_and_confirmation_both_ways() {
    let mut previous = Value::Null;
    for (at, near, fresh, track, off) in [
        (0, 200, true, false, false),
        (1000, 50, true, true, false),
        (2000, 200, true, true, false),
        (3000, 200, true, true, false),
        (3000, 200, false, true, false),
        (9999, 200, true, true, false),
        (10000, 200, true, true, true),
        (11000, 50, true, true, true),
        (11000, 50, false, true, true),
        (12000, 50, true, true, false),
    ] {
        let out = ask(json!({"route":{"previous":previous,"at":at,"fresh":fresh,"rawAcc":80,"near":near,
            "tol":100,"startsElsewhere":true,"finish":{"leftKm":1,"finalWalk":true,"pastRides":false}}}));
        assert_eq!(out["track"], track);
        assert_eq!(out["off"], off, "{at}: {out}");
        previous = if track { out } else { Value::Null };
    }
    assert_eq!(previous["offCount"], 0);
}

#[test]
fn arrival_waits_for_the_vehicle_then_requires_a_real_fix_to_stick() {
    let arrive = |speed, until, end| {
        ask(json!({"route":{"fresh":true,"at":1000,"rawAcc":10,"near":0,
        "tol":65,"startsElsewhere":false,"finish":{"leftKm":0.02,"finalWalk":true,"pastRides":false,
        "lastRideLeftKm":0.02,"rideSpeed":speed,"untilArrival":until,"endM":end}}}))
    };
    assert_eq!(arrive(0, 1, 10)["arrived"], false);
    assert_eq!(arrive(2, 0, 10)["arrived"], false);
    assert_eq!(arrive(0, 0, 25)["arrived"], false);
    assert_eq!(arrive(0, 0, 24)["permanent"], true);
    let on_line = ask(json!({"route":{"fresh":true,"at":1000,"rawAcc":10,"near":0,"tol":45,
        "startsElsewhere":true,"finish":{"leftKm":0.01,"finalWalk":true,"pastRides":true}}}));
    assert_eq!(on_line["arrived"], true);
    assert_eq!(on_line["permanent"], false);
}

#[test]
fn waiting_for_a_vehicle_is_not_missing_it() {
    let mut q = json!({"age":1000,"late":180000,"aboard":false,"forecast":true,"measured":false,"stopKm":0});
    let missed = |q: &Value| ask(json!({"missed":q}));
    assert_eq!(missed(&q), false);
    q["watched"] = json!(true);
    assert_eq!(missed(&q), false);
    q["late"] = json!(240000);
    assert_eq!(missed(&q), true);
    q["vehicleKm"] = json!(0.4);
    assert_eq!(missed(&q), false);
    q["measured"] = json!(true);
    assert_eq!(missed(&q), true);
    q["aboard"] = json!(true);
    assert_eq!(missed(&q), false);
    q["aboard"] = json!(false);
    q["age"] = json!(20001);
    assert_eq!(missed(&q), false);
}

#[test]
fn a_single_jump_cannot_establish_boarding() {
    let rolling = |mid, speed| {
        ask(json!({"rolling":{"departure":1000,"last":9000,"speed":speed,
        "samples":[{"at":1000,"acc":40,"d":5,"km":0.1},{"at":5000,"acc":40,"d":5,"km":mid},
                   {"at":9000,"acc":40,"d":5,"km":0.18}]}}))
    };
    assert_eq!(rolling(0.14, 6), true);
    assert_eq!(rolling(0.14, 2), false);
    assert_eq!(rolling(0.11, 6), false);
}

#[test]
fn a_redrawn_walk_preserves_elapsed_progress_and_past_arrival() {
    let mut walk = json!({"pace":1.5,"doneKm":0.03,"onKm":0.05,"now":40000,"fixAt":20000,
        "pieces":[{"km":0.1,"seconds":60,"metres":120},{"km":0.1,"straight":true}]});
    let times = ask(json!({"walk":walk}));
    assert_eq!(times["eta"], 152500.);
    assert_eq!(times["walkS"], 170.);
    assert_eq!(times["minutes"], 3);
    walk["pastEta"] = json!(1234);
    assert_eq!(ask(json!({"walk":walk}))["eta"], 1234.);
    let progress = ask(json!({"progress":{"at":10000,"leftM":20,"sPerM":0.75,
        "endM":25,"scheduled":6000,"seen":8500}}));
    assert_eq!(progress, json!([25000., 8500.]));
    let at = |along| {
        ask(json!({"reached":{"at":10000,"scheduled":6000,"seen":8500,"train":true,
        "alongKm":along,"endKm":0.1}}))
    };
    assert_eq!(at(0.19), 8500.);
    assert!(at(0.2).is_null());
}

#[test]
fn raw_accuracy_and_motion_limits_apply_to_clipped_projections() {
    let snap = |at, mode| {
        ask(json!({"snap":{
            "layout":[{"start":0,"mode":mode,"points":[[0,0,0],[0,0.04,4]]}],
            "now":5000,"point":[0,0.03],"departures":[0],"reference":3,
            "fix":{"at":at,"before":1000,"previous":{"i":0,"km":2},"acc":8,"rawAcc":80}
        }}))
    };
    let again = snap(1000, "local");
    assert_eq!(again["best"]["km"], 2.);
    assert_eq!(again["fresh"], false);
    let next = snap(2000, "local");
    assert_eq!(next["best"]["km"], 2.148);
    assert_eq!(next["walkTol"], 100.);
    assert_eq!(next["tol"], 110.);
    assert_eq!(snap(2000, "train")["best"]["km"], 2.19);
}

#[test]
fn jumping_requires_three_distinct_consistent_fixes() {
    let mut jump = Value::Null;
    for (at, km, take) in [
        (1000, 2., false),
        (2000, 2.01, false),
        (2000, 2.01, false),
        (3000, 3., false),
        (4000, 3.01, false),
        (5000, 3.02, true),
    ] {
        let snap = ask(json!({"snap":{
            "layout":[{"start":0,"mode":"foot","points":[[0,0,0],[0,0.04,4]]}],
            "point":[0,km/100.],"departures":[null],"reference":0,"now":at,
            "fix":{"at":at,"before":0,"previous":{"i":0,"km":1},"acc":10,"rawAcc":10,"jump":jump}
        }}));
        assert_eq!(snap["best"]["km"].as_f64().unwrap() > 1.9, take, "{snap}");
        jump = snap["jump"].clone();
    }
    assert!(jump.is_null());
}

#[test]
fn live_times_and_alighting_change_the_match_without_redrawing_geometry() {
    let mut input = json!({
        "layout":[{"start":0,"mode":"train","points":[[0,0,0]]},
                  {"start":0,"mode":"foot","points":[[0.001,0,0]]}],
        "point":[0,0],"departures":[61000,null],"reference":0,"now":0
    });
    let first = ask(json!({"snap":input}));
    assert_eq!(first["best"]["i"], 1);
    input["now"] = json!(1000);
    assert_eq!(ask(json!({"snap":input}))["best"]["i"], 0);
    input["first"] = json!(1);
    assert_eq!(ask(json!({"snap":input}))["best"]["i"], 1);
}

#[test]
fn walked_prefix_is_excluded_and_guessed_tail_counts_only_at_the_end() {
    let at = |lon| {
        ask(json!({"snap":{
            "layout":[{"start":2,"mode":"foot","points":[[0,0,0],[0,0.01,1],[0,0.02,2]],
                       "walked":1,"guesses":[[1,2]]}],
            "now":0,"point":[0,lon],"departures":[null],"reference":2
        }}))["best"]
            .clone()
    };
    assert_eq!(at(0.)["kmIn"], 1.);
    assert_eq!(at(0.015)["walkedKmIn"], 1.);
    assert_eq!(at(0.02)["walkedKmIn"], 2.);
}

#[test]
fn clock_waits_at_a_transfer_and_marks_only_the_last_timed_step_ended() {
    let at = |now| {
        ask(json!({"clock":{"now":now,"steps":[
            {"length":0.2,"t0":1000,"t1":4000,"walkMs":1000},
            {"length":0},
            {"length":2,"t0":5000,"t1":7000,"vehicleKm":1.4}
        ]}}))
    };
    assert!(at(999).is_null());
    assert_eq!(at(1500)["kmIn"], 0.1);
    for t in [2000, 3000, 4000, 4999] {
        assert_eq!(at(t), json!({"i":0,"kmIn":0.2,"ended":false}));
    }
    assert_eq!(at(5500)["kmIn"], 1.4);
    assert_eq!(at(7000), json!({"i":2,"kmIn":2.,"ended":true}));
}

#[test]
fn a_tunnel_advances_the_display_for_one_fix_and_ride_only() {
    let mut q = json!({"i":0,"at":5000,"age":15000,"now":20000,"kmIn":0.3,"t0":1000,"t1":40000,
                       "length":2,"off":false,"missed":false,"arrived":false,"vehicleKm":1.8});
    let ride = |q: &Value| ask(json!({"riding":q}));
    assert_eq!(ride(&q)["kmIn"], 0.3);
    q["age"] = json!(15001);
    q["previous"] = ride(&q);
    assert_eq!(q["previous"]["kmIn"], 1.8);
    q["vehicleKm"] = json!(1.);
    assert_eq!(ride(&q)["kmIn"], 1.8);
    q["i"] = json!(1);
    assert_eq!(ride(&q)["kmIn"], 1.);
    q["i"] = json!(0);
    q["at"] = json!(5001);
    assert_eq!(ride(&q)["kmIn"], 1.);
    q["now"] = json!(40000);
    assert_eq!(ride(&q)["kmIn"], 2.);
    q["missed"] = json!(true);
    assert_eq!(ride(&q)["boarded"], false);
    assert_eq!(ride(&q)["kmIn"], 0.3);
}

#[test]
fn station_progress_rejects_jitter_and_limits_large_moves() {
    let mut q = json!({"at":30,"dt":1,"steps":10,"along":0,"furthest":0});
    for (at, steps, along, furthest, then) in
        [(30, 10, 30., 30., 10), (27, 11, 30., 30., 10), (50, 12, 34.5, 34.5, 12), (20, 14, 30., 34.5, 12)]
    {
        q["at"] = json!(at);
        q["steps"] = json!(steps);
        q["dt"] = json!(1);
        q = question(json!({"along":q}));
        assert_eq!(q, json!({"along":along,"joined":30.,"furthest":furthest,"stepsThen":then}));
    }
}

#[test]
fn pressure_jumps_do_not_move_a_stationary_traveller_between_floors() {
    let mut q = json!({"floor":-4,"reference":-4,"slope":false,"counts":true,"steps":0,"steppedAt":0,
                       "estimate":-4,"probability":1,"lifts":{"floors":[-4,0]}});
    for (now, h) in [(0, 10.), (1, 10.), (2, 14.), (3, 14.), (4, 14.), (5, 14.)] {
        q["now"] = json!(now);
        q["at"] = json!(now);
        q["height"] = json!(h);
        let out = question(json!({"height":q}));
        assert_eq!(out["z"], -4.);
        q["state"] = out["state"].clone();
    }
    assert_eq!(q["state"]["heard"]["at"], 2.);
    assert_eq!(q["state"]["zero"], -18.);
    q["lifts"]["lift"] = json!(1.);
    q["now"] = json!(6);
    q["at"] = json!(6);
    q["height"] = json!(16.);
    assert_eq!(question(json!({"height":q}))["z"], -2.);
}

#[test]
fn vehicle_evidence_overrides_a_parallel_walk_only_when_the_ride_can_be_under_way() {
    let mut q = json!({
        "layout":[{"start":0,"mode":"foot","points":[[0,0,0],[0,0.02,2]]},
                  {"start":2,"mode":"local","points":[[0.0002,0,0],[0.0002,0.02,2]]},
                  {"start":4,"mode":"foot","points":[[0.0002,0.02,0]]}],
        "point":[0,0.01],"departures":[null,100000,null],"reference":0,"now":39999,
        "fix":{"at":40000,"before":39000,"previous":{"i":0,"km":1},"acc":10,"rawAcc":10,"vehicle":{"speed":6}}
    });
    let project = |q: &Value| ask(json!({"snap":q}));
    assert_eq!(project(&q)["carried"], false);
    q["now"] = json!(41000);
    let on = project(&q);
    assert_eq!(on["carried"], true);
    assert_eq!(on["best"]["i"], 1);
    assert_eq!(on["best"]["kmIn"], 0.028);
    q["now"] = json!(60000);
    assert_eq!(project(&q)["carried"], false);
    q["fix"]["vehicle"]["underWay"] = json!(1);
    assert_eq!(project(&q)["best"]["d"], 0.);
    q["fix"]["vehicle"]["gotOff"] = json!(1);
    q["fix"]["vehicle"]["offAt"] = json!(50000);
    let off = project(&q);
    assert_eq!(off["carried"], false);
    assert_eq!(off["best"]["i"], 2);
    assert_eq!(off["best"]["kmIn"], 0.);
}

fn journey() -> Value {
    json!({"now":100000,"version":0,"steps":[
        {"t0":0,"t1":150000,"routed":true,"next":1,"to":[0,0.002]},
        {"t0":200000,"t1":600000,"key":"R|2","from":[0,0.002],"to":[0,0.022],"vehicleKm":1.7,
        "calls":[{"at":200000},{"at":400000},{"at":600000}]},
        {"t0":600000,"t1":760000,"routed":true,"finalWalk":true,"to":[0.002,0.022]}],
        "layout":[{"start":0,"mode":"foot","points":[[0,0,0],[0,0.002,0.222]]},
        {"start":0.222,"mode":"train","points":[[0,0.002,0],[0,0.012,1.112],[0,0.022,2.224]],"stops":[0,1.112,2.224]},
        {"start":2.446,"mode":"foot","points":[[0,0.022,0],[0.002,0.022,0.222]]}]})
}
fn advance(q: &mut Value, at: i64, pos: Option<[f64; 2]>) -> Value {
    q["now"] = json!(at);
    if let Some(p) = pos {
        q["fix"] = json!({"point":p,"acc":6,"raw":{"ll":p,"t":at,"acc":6}});
    }
    let out = ask(json!({"follow":q}));
    q["state"] = out["state"].clone();
    out
}
#[test]
fn follows_fixes_and_clock_without_turning_the_display_into_evidence() {
    let mut q = journey();
    let p = advance(&mut q, 100000, Some([0., 0.001]));
    assert_eq!(p["track"]["snap"]["i"], 0);
    assert_eq!(p["view"]["gps"], true);
    let waiting = advance(&mut q, 180000, Some([0., 0.002]));
    assert_eq!(waiting["view"]["waiting"], 1);
    let on = advance(&mut q, 300000, Some([0., 0.01]));
    assert_eq!(on["riding"], json!([1]));
    assert_eq!(on["view"]["boarded"], true);
    let tunnel = advance(&mut q, 340000, None);
    assert_eq!(tunnel["view"]["progress"]["kmIn"], 1.7);
    assert!(
        (tunnel["track"]["snap"]["kmIn"].as_f64().unwrap() - on["track"]["snap"]["kmIn"].as_f64().unwrap()).abs()
            < 1e-9
    );
    assert_eq!(tunnel["view"]["getOffNext"], true);
    let blind = advance(&mut q, 420000, None);
    assert!(blind["track"].is_null());
    assert_eq!(blind["view"]["gps"], false);
    q["vehicle"] = json!({"gotOff":1,"offAt":590000});
    let off = advance(&mut q, 590000, None);
    assert_eq!(off["track"]["snap"]["i"], 2);
    assert_eq!(off["effects"]["unseen"], true);
    let arrived = advance(&mut q, 760000, Some([0.002, 0.022]));
    assert_eq!(arrived["permanent"], true);
    let later = advance(&mut q, 780000, Some([0., 0.012]));
    assert_eq!(later["track"]["arrived"], true);
    assert_eq!(later["view"]["canAlert"], false);
}
#[test]
fn one_local_walk_request_per_deviation_and_no_duplicate_fixes() {
    let mut q = journey();
    q["reroute"] = json!(0);
    advance(&mut q, 100000, Some([0., 0.001]));
    advance(&mut q, 103000, Some([0.001, 0.001]));
    let repeated = advance(&mut q, 105000, None);
    assert_eq!(repeated["track"]["offCount"], 1);
    assert!(repeated["effects"]["walk"]["fromKm"].is_null());
    let asked = advance(&mut q, 107000, Some([0.001, 0.001]));
    assert!(asked["effects"]["walk"]["fromKm"].is_number());
    assert_eq!(asked["track"]["off"], false);
    let held = advance(&mut q, 109000, None);
    assert!(held["effects"]["walk"]["fromKm"].is_null());
    let timed_out = advance(&mut q, 118000, None);
    assert_eq!(timed_out["track"]["off"], true);
    assert_eq!(timed_out["view"]["notices"], json!(["OFF_ROUTE"]));
}
#[test]
fn a_station_match_does_not_ask_again_at_once_for_a_way_that_failed() {
    let mut q = journey();
    q["reroute"] = json!(0);
    // (time enough that the train is not missed meanwhile)
    q["steps"][1]["t0"] = json!(390000);
    q["steps"][1]["calls"][0]["at"] = json!(390000);
    advance(&mut q, 100000, Some([0., 0.001]));
    advance(&mut q, 103000, Some([0.001, 0.001]));
    let asked = advance(&mut q, 107000, Some([0.001, 0.001]));
    assert!(asked["effects"]["walk"]["fromKm"].is_number());
    q["station"] = json!({"step":0,"at":107000,"goal":"R|2","there":false,"elsewhere":false,"walkedAt":107000,
        "advance":{"metres":60,"fromKm":0}});
    advance(&mut q, 107000, None);
    let id = u32::try_from(asked["effects"]["walk"]["id"].as_u64().unwrap()).unwrap();
    let failed = crate::guidance::Answer { id, current: Some(0), superseded: true, ..Default::default() };
    MEMORIES.with_borrow_mut(|all| {
        all.last_mut().unwrap().guide.next(0, 0, 107500., crate::guidance::Event::Answer(Box::new(failed)));
    });
    q["station"]["advance"] = Value::Null;
    advance(&mut q, 108000, Some([0.001, 0.001]));
    q["station"] = Value::Null;
    let mut again = |at: i64| {
        (0..3).any(|k| {
            let out = advance(&mut q, at + 2000 * k, Some([0.001, 0.001 + 1e-5 * k as f64]));
            out["effects"]["walk"]["fromKm"].is_number()
        })
    };
    assert!(!again(112000));
    assert!(again(138000));
}
/// In the last coach they stay behind the stop's point, and by their place it always comes in some seconds.
#[test]
fn a_train_that_stands_short_of_the_stops_point_is_there_from_its_time_on() {
    let there = |now: i64, late: i64| {
        let mut q = journey();
        q["steps"][1]["t1"] = json!(600000 + late);
        q["steps"][1]["calls"] = json!([{"at":200000,"dep":200000},{"at":400000,"dep":400000},{"at":600000 + late}]);
        advance(&mut q, 300000, Some([0., 0.01]));
        advance(&mut q, 500000, Some([0., 0.018]));
        let mut out = Value::Null;
        for k in 0..12 {
            let (at, p) = (now + k * 1000, [0., 0.0212]);
            q["recent"] = (0..=k).map(|j| json!({"ll":p,"t":now + j * 1000,"acc":6,"speed":0})).collect();
            q["now"] = json!(at);
            q["fix"] = json!({"point":p,"acc":6,"raw":{"ll":p,"t":at,"acc":6,"speed":0}});
            out = advance(&mut q, at, None);
        }
        let exit = &out["view"]["exits"][0];
        assert!(exit["comesAt"].as_f64().unwrap() > (now + 11000) as f64, "{exit}");
        out["exits"][0]["is_there"].clone()
    };
    assert_eq!(there(600000, 0), true);
    assert_eq!(there(580000, 0), false);
    assert_eq!(there(600000, 60000), false);
}
#[test]
fn measured_miss_survives_signal_loss_until_a_changed_departure() {
    let mut q = journey();
    q["steps"][1]["measured"] = json!(true);
    let missed = advance(&mut q, 310000, Some([0., 0.001]));
    assert_eq!(missed["gone"], 1);
    assert_eq!(missed["track"]["missed"], 1);
    q["steps"][1]["measured"] = json!(false);
    let blind = advance(&mut q, 420000, None);
    assert_eq!(blind["view"]["missed"], 1);
    assert_eq!(blind["view"]["canAlert"], false);
    q["steps"][1]["t0"] = json!(500000);
    let delayed = advance(&mut q, 421000, Some([0., 0.001]));
    assert!(delayed["gone"].is_null());
    assert!(delayed["track"]["missed"].is_null());
}
#[test]
fn early_exit_and_station_evidence_are_scoped_to_the_followed_trip() {
    let mut q = journey();
    q["vehicle"] = json!({"early":1,"earlyAt":390000});
    let early = advance(&mut q, 400000, Some([0., 0.012]));
    assert_eq!(early["track"]["off"], true);
    assert_eq!(early["view"]["canAlert"], false);
    let mut other = journey();
    let first = advance(&mut other, 100000, Some([0., 0.001]));
    assert!(first["early"].is_null());
    other["station"] = json!({"step":0,"at":101000,"goal":"R|2","there":true,"elsewhere":false,"walkedAt":101000});
    let at_stop = advance(&mut other, 101000, Some([0., 0.001]));
    assert_eq!(at_stop["view"]["waiting"], 1);
    assert_eq!(at_stop["track"]["snap"]["kmIn"], 0.222);
}

#[test]
fn station_cloud_uses_weighted_median_and_reuses_only_geometry() {
    let q = json!({"graph":{"levels":[[0,0],[1,4]],"edges":[]},"state":{"floor":0},
        "fix":[0,0],"level":0,"acc":50,"z":0,"now":40,"along":0,
        "line":{"route":[[0,0,0,0],[50,0,0,50]]},
        "sensor":{"xy":[20,1],"sigma":4,"level":0,"prob":1,"steps":16,"counts":true,"pressure":true,
        "guesses":[[10,0,0,1],[15,0,0,3],[40,1,0,1],[45,1,4,20]]}});
    let on = question(json!({"locate":q}));
    assert_eq!(on["result"]["at"], 15.);
    let lost = question(
        json!({"locate":{"id":on["id"],"state":{"floor":0},"fix":[30,0],"level":0,"acc":50,"now":50,"along":0}}),
    );
    assert!(lost["result"]["at"].is_null());
    assert_eq!(lost["state"]["isOn"], false);
}

#[test]
fn pressure_places_a_walker_between_floors_and_holds_the_return_threshold() {
    let mut q = json!({"graph":{"levels":[[0,0],[1,4]],"edges":[{"i":7,"a":[0,0,0,0],"b":[10,0,1,4],"flat":2,"main":true,"lift":false}]},
        "line":{"route":[[0,0,0,0],[10,0,4,10]]},"state":{"floor":0},
        "level":0,"fix":[4,0],"acc":80,"z":2,"now":20,"along":4});
    let up = question(json!({"locate":q}));
    assert_eq!(up["result"]["at"], 5.);
    assert_eq!(up["state"]["floor"], 1.);
    q["state"] = up["state"].clone();
    q["z"] = json!(1.8);
    let hold = question(json!({"locate":q}));
    assert_eq!(hold["state"]["floor"], 1.);
    q["z"] = json!(1.);
    assert_eq!(question(json!({"locate":q}))["state"]["floor"], 0.);
}

#[test]
fn next_stop_alarm_survives_restart_and_moves_only_on_real_evidence() {
    let mut q = json!({"state":{},"now":10,"looks":[{"key":"a","at":300,"departure":100,"want":true,"far":false,"near":false}]});
    let booked = question(json!({"stops":q}));
    assert_eq!(booked["state"]["a"]["fire"], 210.);
    q["state"] = booked["state"].clone();
    assert_eq!(question(json!({"stops":q}))["orders"], json!([]));
    q["now"] = json!(220);
    q["looks"][0]["far"] = json!(true);
    let delayed = question(json!({"stops":q}));
    assert_eq!(delayed["state"]["a"]["fire"], 510.);
    q["state"] = delayed["state"].clone();
    q["looks"][0]["want"] = json!(false);
    assert_eq!(question(json!({"stops":q}))["orders"], json!([{"key":"a","book":false}]));
}

#[test]
fn a_stop_seen_from_a_vehicle_is_distinct_from_an_early_exit() {
    let mut q = journey();
    q["steps"][1]["legs"] = json!([{"key":"R","stops":[{"seq":10,"call":0},{"seq":12,"call":1},{"seq":13,"call":2}]}]);
    q["steps"][1]["calls"][1]["dep"] = json!(400000);
    let on = advance(&mut q, 320000, Some([0., 0.01]));
    assert_eq!(on["view"]["onward"]["aboard"]["nextSeq"], 12);
    assert_eq!(on["view"]["exits"][0]["before"], true);
    assert_eq!(on["exits"][0]["is_far"], true);
    q["vehicle"] = json!({"standing":1,"carriedOn":1});
    let there = advance(&mut q, 570000, None);
    assert_eq!(there["exits"][0]["is_there"], true);
    // It stands there with them in it still: that is for `isThere` to say. `wasOn` is for who is off it already.
    assert_eq!(there["exits"][0]["is_ahead"], true);
    assert_eq!(there["exits"][0]["was_on"], false);
    q["vehicle"] = json!({"gotOff":1,"offAt":580000});
    let left = advance(&mut q, 580000, None);
    assert_eq!(left["exits"][0]["was_on"], true);
    assert_eq!(left["exits"][0]["is_ahead"], false);
    let mut q = journey();
    q["restore"] = json!({"early":1,"riding":[1]});
    let early = advance(&mut q, 520000, None);
    assert_eq!(early["exits"][0]["is_ahead"], false);
    assert_eq!(early["exits"][0]["was_on"], false);
    let mut q = journey();
    assert_eq!(advance(&mut q, 320000, None)["view"]["i"], 1);
    let mut q = journey();
    q["restore"] = json!({"passed":1});
    let out = advance(&mut q, 320000, None);
    assert_eq!(out["passed"], 1);
    assert_eq!(out["view"]["i"], 2, "off it already, whatever the timetable says");
    q["restore"] = Value::Null;
    q["vehicle"] = json!({"detected":true,"carriedOn":1});
    assert!(advance(&mut q, 321000, None)["passed"].is_null(), "and in it again");
}

#[test]
fn another_way_starts_where_they_are_best_known_to_be() {
    let start = |out: &Value| out["view"]["onward"]["start"].clone();
    let ride = || {
        let mut q = journey();
        q["steps"][1]["legs"] =
            json!([{"key":"R","stops":[{"seq":10,"call":0},{"seq":12,"call":1},{"seq":13,"call":2}]}]);
        q
    };
    let mut q = ride();
    assert_eq!(start(&advance(&mut q, 100_000, Some([0., 0.001]))), "position");
    assert_eq!(start(&advance(&mut q, 195_000, None)), "restart", "long since the last fix, on no ride yet");
    let on = advance(&mut q, 320_000, Some([0., 0.01]));
    assert_eq!(start(&on), "vehicle");
    let t1 = q["steps"][1]["t1"].as_i64().unwrap();
    assert_eq!(start(&advance(&mut q, t1 + 1000, None)), "stop", "off it by the timetable");
    let mut q = ride();
    q["steps"][1]["cancelled"] = json!(true);
    assert!(start(&advance(&mut q, 320_000, None)).is_null(), "never seen, and that one does not run");
    assert_eq!(start(&advance(&mut q, 320_000, Some([0., 0.01]))), "position");
}

#[test]
fn untouched_walk_preserves_projection_when_a_later_line_changes() {
    let mut q = journey();
    let a = advance(&mut q, 100000, Some([0., 0.001]));
    q["version"] = json!(1);
    q["changedFrom"] = json!(2);
    let b = advance(&mut q, 100000, None);
    assert_eq!(a["track"]["snap"], b["track"]["snap"]);
    assert_eq!(b["track"]["version"], 1);
    q["changedFrom"] = json!(0);
    assert!(advance(&mut q, 220000, None)["track"].is_null());
}

#[test]
fn station_takes_over_from_the_last_fix_on_the_train() {
    let mut q = journey();
    q["steps"][2]["rate"] = json!(0.8);
    advance(&mut q, 570000, Some([0., 0.0219]));
    q["fix"]["raw"]["speed"] = json!(18);
    assert!(advance(&mut q, 571000, None)["view"]["stationFix"].is_null());
    q["vehicle"] = json!({"gotOff":1,"offAt":590000,"offPlace":[0,0.0218]});
    let left = advance(&mut q, 591000, None);
    assert_eq!(left["view"]["dot"], json!([0.0, 0.0218]));
    assert!(left["view"]["stationFix"]["speed"].is_null());
    q["station"] = json!({"step":2,"at":592000,"there":false,"elsewhere":false,"walkedAt":591000,
        "advance":{"metres":70,"previous":69,"fromKm":0}});
    let inside = advance(&mut q, 592000, None);
    assert_eq!(inside["track"]["snap"]["kmIn"], 0.07);
    assert_eq!(inside["effects"]["stationWalk"], json!([69., 591000.]));
    assert_eq!(inside["effects"]["eta"][1], 713600.);
    assert!(inside["view"]["dot"][0].as_f64().unwrap() > 0.0005);
}

#[test]
fn camera_and_alarm_share_the_current_ride_and_exit() {
    let mut q = journey();
    let before = advance(&mut q, 310000, None);
    assert_eq!(before["view"]["cameraAboard"], false);
    assert_eq!(before["view"]["exits"][0]["prepare"], 480000.);
    assert_eq!(advance(&mut q, 330000, None)["view"]["cameraAboard"], true);
    assert_eq!(advance(&mut q, 479999, None)["view"]["due"], false);
    assert_eq!(advance(&mut q, 480000, None)["view"]["due"], true);
    q["steps"][1]["skipTo"] = json!(true);
    let closed = advance(&mut q, 481000, None);
    assert_eq!(closed["view"]["due"], false);
    assert!(closed["view"]["exits"][0]["prepare"].is_null());
}

#[test]
fn due_waits_for_the_stop_to_be_near_and_survives_a_late_arrival() {
    let min = 60_000_i64;
    let arr = 56 * min; // non-stop 56-min ride over 100 km
    let nonstop = || {
        json!({
            "now": 0, "version": 1, "end": arr, "pace": 1.3,
            "layout": [{"start": 0.0, "mode": "train", "points": [[0.0, 0.0, 0.0], [0.0, 0.9, 100.0]], "stops": [0.0, 100.0]}],
            "steps": [{
                "t0": 0, "t1": arr, "key": "IC8|1", "line": "IC8", "from": [0.0, 0.0], "to": [0.0, 0.9],
                "calls": [{"at": 0, "dep": 0, "station": "zh"}, {"at": arr, "station": "be"}]
            }]
        })
    };
    // Non-stop hour with GPS: not due 53 min early, not prematurely during a growing delay,
    // still due past t1 while approaching before the stop, and off once at the stop past t1.
    let mut q = nonstop();
    advance(&mut q, 0, Some([0.0, 0.0]));
    advance(&mut q, 2 * min, Some([0.0, 0.03]));
    let early = advance(&mut q, 3 * min, Some([0.0, 0.05]));
    assert_eq!((&early["view"]["boarded"], &early["view"]["due"]), (&json!(true), &json!(false)));
    assert_eq!(advance(&mut q, 55 * min, Some([0.0, 0.74]))["view"]["due"], false);
    assert_eq!(advance(&mut q, 60 * min, Some([0.0, 0.88]))["view"]["due"], true);
    assert_eq!(advance(&mut q, 61 * min, Some([0.0, 0.90]))["view"]["due"], false);

    // Early arrival by GPS: fires once measured position is within ~2 min even before t1 - 2 min.
    let mut fast = nonstop();
    advance(&mut fast, 0, Some([0.0, 0.0]));
    advance(&mut fast, 2 * min, Some([0.0, 0.03]));
    assert_eq!(advance(&mut fast, 50 * min, Some([0.0, 0.88]))["view"]["due"], true);

    // GPS lost in a tunnel mid-ride: waits until 2 min before arrival.
    let mut tunnel = nonstop();
    advance(&mut tunnel, 0, Some([0.0, 0.0]));
    advance(&mut tunnel, 2 * min, Some([0.0, 0.03]));
    advance(&mut tunnel, 40 * min, Some([0.0, 0.64]));
    assert_eq!(advance(&mut tunnel, 41 * min, None)["view"]["due"], false);
    assert_eq!(advance(&mut tunnel, 54 * min, None)["view"]["due"], true);

    // Short hop (<2 min) after an intermediate stop: does not fire while standing at the penultimate stop.
    let mut short = json!({
        "now": 0, "version": 1, "end": 180_000, "pace": 1.3,
        "layout": [{"start": 0.0, "mode": "local",
            "points": [[0.0, 0.0, 0.0], [0.0, 0.005, 0.556], [0.0, 0.010, 1.112]], "stops": [0.0, 0.556, 1.112]}],
        "steps": [{
            "t0": 0, "t1": 180_000, "key": "T|1", "line": "T", "from": [0.0, 0.0], "to": [0.0, 0.010],
            "calls": [
                {"at": 0, "dep": 0, "station": "a"},
                {"at": 90_000, "dep": 100_000, "station": "b"},
                {"at": 180_000, "station": "c"}
            ]
        }]
    });
    advance(&mut short, 0, Some([0.0, 0.0]));
    advance(&mut short, 45_000, Some([0.0, 0.0025]));
    let standing = advance(&mut short, 92_000, Some([0.0, 0.005]));
    assert_eq!((&standing["view"]["getOffNext"], &standing["view"]["due"]), (&json!(true), &json!(false)));
    assert_eq!(advance(&mut short, 110_000, Some([0.0, 0.006]))["view"]["due"], true);
}
