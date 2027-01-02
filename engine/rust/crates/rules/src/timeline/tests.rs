use serde_json::{json, Value};

fn ask(q: Value) -> Value {
    let reply = crate::answer(&json!({"timeline":q}).to_string());
    let value: Value = serde_json::from_str(&reply).unwrap();
    assert!(value.get("wrong").is_none(), "{reply}");
    value["is"].clone()
}

#[test]
fn original_indices_survive_a_through_service_and_empty_transfer() {
    let a = ask(json!({"assemble":{"legs":[
        {"calls":[{"seq":2,"dep":10},{"seq":5,"skipped":true},{"seq":6,"arr":75,"aimedArr":70}]},
        {"through":true,"calls":[{"seq":1,"arr":78,"dep":80},{"seq":4,"arr":130,"aimedArr":120}]},
        {"walk":{"kind":2}},
        {"through":true,"calls":[{"seq":2,"dep":140},{"seq":6,"arr":210,"aimedArr":180}]},
        {"walk":{"dep":240,"arr":245,"durationS":5,"distanceM":12}}
    ]}}));
    let parts = a["parts"].as_array().unwrap();
    assert_eq!(parts.len(), 3);
    let ride = &parts[0];
    assert_eq!(ride["last"], 1);
    assert_eq!(ride["stops"].as_array().unwrap().len(), 3);
    assert_eq!(ride["stops"][1]["dep"], 80);
    assert_eq!(ride["stops"][1]["arr"], 75);
    assert_eq!(ride["stops"][1]["aimedArr"], 70);
    assert_eq!(ride["indices"][1]["stop"], 1);
    assert_eq!(ride["indices"][2]["stop"], 1);
    assert_eq!(parts[1]["first"], 3);
    assert_eq!(parts[2]["waitS"], 30.);
    assert_eq!(a["arrival"], 240.);
}

#[test]
fn restoration_keeps_other_service_times_and_reindexes_both_halves() {
    let update = ask(json!({"update":{"leg":0,"count":2,"first":1,"last":4,
        "stops":[{"dep":60},{"arr":120,"dep":125,"aimedDep":115},{"arr":130}],
        "indices":[{"leg":0,"seq":1,"stop":0},{"leg":0,"seq":4,"stop":1},
            {"leg":1,"seq":1,"stop":1},{"leg":1,"seq":3,"stop":2}],
        "calls":[{"seq":0},{"seq":2,"skipped":true},{"seq":3,"arr":50,"dep":75},
            {"seq":4,"arr":127,"dep":150},{"seq":5}]}}));
    assert_eq!(update["inserted"], json!([1]));
    assert_eq!(update["indices"][2]["stop"], 2);
    assert_eq!(update["stops"][1]["arr"], 60);
    assert_eq!(update["stops"][2]["dep"], 127);
    assert_eq!(update["stops"][2]["aimedDep"], 115);
    assert_eq!(update["stops"][3]["old"], 2);
}

#[test]
fn ordered_vias_at_two_stops_one_change_and_a_pair_of_walks() {
    let steps = ask(json!({"layout":{"parts":[
        {"stops":[{"id":"st:a"},{"id":"st:b"},{"id":"st:b"},{"id":"st:c"}]},
        {"stops":[{"id":"st:c"},{"id":"st:d"}]},
        {"walk":{"kind":5,"durationS":60,"to":{"lat":47.1}}},
        {"walk":{"kind":6,"from":{"lat":47.1},"durationS":120}}
    ],"vias":[{"station":"st:b"},{"station":"st:b"},{"station":"st:c","stayS":30},{"point":{"lat":47.1}}]}}));
    assert_eq!(steps[0]["vias"][0]["stop"], 1);
    assert_eq!(steps[0]["vias"][1]["stop"], 2);
    assert_eq!(steps[1]["kind"], "change");
    assert_eq!(steps[3]["vias"][0]["walk"], "to");
    assert_eq!(steps[4]["vias"][0]["walk"], "from");
    assert!(steps[4]["prevRide"].is_null());
    assert_eq!(steps[4]["finalWalk"], true);
    assert_eq!(steps[5]["kind"], "arrive");
}

#[test]
fn change_stays_and_replacement_walks_use_the_current_observations() {
    let mut input = json!({"step":{"kind":"change","off":{"id":"st:a"},"on":{"id":"st:b"},
        "arrival":100,"departure":500,"minutes":2,"walkS":120,"t1":220,
        "anchors":[{"n":2},{"n":1}]},"vias":[{"station":"st:a","stayS":60},{"station":"st:b","stayS":120}],
        "extraS":60,"end":220});
    let t = ask(json!({"connection":input}));
    assert_eq!(t["stayS"], 180.);
    assert_eq!(t["room"], 160.);
    assert_eq!(t["spare"], 100.);
    input["end"] = json!(400);
    assert_eq!(ask(json!({"connection":input}))["level"], "missed");
}

#[test]
fn shifts_do_not_accumulate_and_a_seen_arrival_overrides_the_old_exit() {
    let t = ask(json!({"retime":{"now":400,"steps":[
        {"kind":"walk","t0":100,"t1":160,"shift":45,"previousShift":30},
        {"kind":"ride","departure":200,"arrival":300,"got":330},
        {"kind":"walk","finalWalk":true,"arrival":300,"waitS":15,"freeAt":310,"walkS":70},
        {"kind":"arrive"}]}}));
    assert_eq!(t[0]["t0"], 115.);
    assert_eq!(t[0]["shift"], 45.);
    assert_eq!(t[2]["t0"], 345.);
    assert_eq!(t[3]["t1"], 420.);
}

#[test]
fn via_keeps_its_visit_and_a_skipped_anchor_is_not_another_visit() {
    let mut q = json!({"station":"st:a","n":1,"steps":[{"kind":"ride","stops":[
        {"id":"st:s"},{"id":"st:a"},{"id":"st:a"}],"anchors":[{"n":1,"stop":1}],
        "stopKm":[0,1,2]}],"place":0,"kmIn":0.98});
    let seated = ask(json!({"locate":q}));
    assert_eq!(seated["seated"], true);
    assert_eq!(seated["behind"], true);
    assert!(seated["arrival"].is_null());
    q["steps"][0]["stops"][1]["skipped"] = json!(true);
    assert!(ask(json!({"locate":q})).is_null());
}

fn ride(dep: u32, arr: u32, stations: [&str; 2]) -> Value {
    json!({"leg":{"calls":[{"seq":1,"dep":dep},{"seq":2,"arr":arr}]},"stations":stations,
        "board":{"id":stations[0]},"alight":{"id":stations[1]}})
}
fn foot(kind: i32, dep: f64, took: f64) -> Value {
    json!({"leg":{"walk":{"kind":kind,"dep":dep,"arr":dep + took,"durationS":took,"distanceM":took}}})
}

#[test]
fn tracking_wait_is_separate_from_the_walk_and_its_reserved_margin() {
    let mut walk = foot(2, 260., 60.);
    walk["eta"] = json!(350.25);
    let mut first = foot(1, 100., 110.);
    first["offered"] = json!({"dep":100,"arr":190});
    let mut q = json!({"leave":90,"margin":30,"legs":[first,ride(200, 270, ["st:a", "st:b"]),
        foot(2, 260., 60.),ride(380, 450, ["st:b", "st:c"])]});
    let windows = ask(json!({"itinerary":q}))["legs"].clone();
    assert_eq!(windows[0]["start"], 70., "it was offered with 90 s, so one is there at 180");
    assert_eq!(windows[0]["moveFirst"], true);
    assert_eq!(windows[2]["start"], 270.);
    assert_eq!(windows[2]["finish"], 330.);
    assert_eq!(windows[2]["until"], 380.);
    assert_eq!(windows[2]["slack"], 20.);
    assert_eq!(windows[2]["next"], 3);
    q["setOut"] = json!(true);
    q["legs"][2] = walk;
    let windows = ask(json!({"itinerary":q}))["legs"].clone();
    assert_eq!(windows[0]["start"], 100., "the first walk keeps its leave time");
    assert_eq!(windows[2]["finish"], 350.25);
    assert_eq!(windows[2]["until"], 380.);
}

#[test]
fn the_walk_on_from_a_via_waits_for_the_stay_and_a_late_ride() {
    let course = |arr: u32| {
        ask(json!({"itinerary":{"vias":[{"place":{"id":"st:x"},"stayS":60}],"legs":[ride(10, arr, ["st:a", "st:b"]),
            foot(5, 100., 20.),foot(6, 200., 30.),ride(400, 500, ["st:c", "st:d"])]}}))
    };
    let t = course(100);
    assert_eq!(t["legs"][2]["start"], 200., "as planned");
    assert_eq!(t["changes"][0]["spare"], 400. - 100. - 20. - 60. - 30.);
    assert_eq!(t["changes"][0]["stayS"], 60.);
    let late = course(300);
    assert_eq!(late["legs"][1]["start"], 300.);
    assert_eq!(late["legs"][2]["start"], 380.);
    assert_eq!(late["changes"][0]["spare"], -10.);
    assert_eq!(late["changes"][0]["level"], "missed");
    assert_eq!(late["legs"][1]["missed"], true);
    assert_eq!(course(280)["changes"][0]["level"], "tight");
}

/// As PlanLiveTest.kt has it: the journey names no via, so only the engine knows of the stay.
#[test]
fn the_last_walk_after_a_stay_nobody_told_of_begins_when_the_engine_says() {
    for to_via in [vec![], vec![foot(5, 600., 60.)]] {
        let mut legs = vec![ride(60, 860, ["st:a", "st:b"])];
        legs.extend(to_via);
        legs.push(foot(6, 2400., 200.));
        let course = ask(json!({"itinerary":{"legs":legs,"freeAt":2660}}));
        let walk = course["legs"].as_array().unwrap().last().unwrap();
        assert_eq!((&walk["start"], &walk["finish"]), (&json!(2660.), &json!(2860.)));
    }
}

#[test]
fn a_stay_at_a_place_is_not_cut_short_for_the_ride_on() {
    for (dep, level) in [(760, "missed"), (780, "tight"), (890, "ok")] {
        let spare = f64::from(dep) - 770.;
        let rows = ask(json!({"retime":{"vias":[{"station":"","stayS":60}],"steps":[
            {"kind":"ride","departure":360,"arrival":660},
            {"kind":"walk","via":"to","arrival":660,"walkS":20},
            {"kind":"walk","via":"from","t0":740,"t1":770,"walkS":30},
            {"kind":"ride","departure":dep,"arrival":4200}]}}));
        assert_eq!(rows[2]["viaSpare"], spare);
        assert_eq!(rows[2]["viaLevel"], level);
        let whole = ask(json!({"itinerary":{"vias":[{"place":{"title":"Café"},"stayS":60}],"legs":[
            ride(360, 660, ["st:q", "st:m"]),foot(5, 660., 20.),foot(6, 740., 30.),
            ride(dep, 4200, ["st:m", "st:u"])]}}));
        assert_eq!(whole["changes"][0]["spare"], spare);
        assert_eq!(whole["changes"][0]["level"], level);
    }
}

#[test]
fn a_change_goes_by_what_was_measured_and_offered() {
    let mut q = json!({"changes":[{"level":1,"spareS":40,"tightOverS":70,"missedOverS":70}],"legs":[
        ride(0, 100, ["st:a", "st:b"]),foot(2, 100., 60.),ride(200, 300, ["st:b", "st:c"])]});
    q["legs"][1]["offered"] = json!({"dep":100,"arr":160});
    let change = |q: &Value| ask(json!({"itinerary":q}))["changes"][0].clone();
    assert_eq!(change(&q)["spare"], 40.);
    assert_eq!(change(&q)["level"], "ok");
    q["legs"][1]["leg"]["walk"]["durationS"] = json!(120);
    assert_eq!(change(&q)["spare"], -20.);
    assert_eq!(change(&q)["level"], "missed");
    // Nobody knows the new way: only the engine or a ride that has gone rules it out.
    q["legs"][1]["leg"]["walk"]["unavailable"] = json!(true);
    assert_eq!(change(&q)["level"], "ok");
    q["changes"][0]["level"] = json!(3);
    assert_eq!(change(&q)["level"], "missed");
    // A walk put in since took no time then, and an empty one is no walk.
    q["changes"][0] = json!({"level":1,"spareS":100});
    q["legs"][1] = foot(2, 100., 0.);
    assert_eq!(change(&q)["spare"], 100.);
    q["legs"][1] = foot(2, 100., 30.);
    q["legs"][1]["offered"] = json!({"dep":100,"arr":100});
    assert_eq!(change(&q)["spare"], 70.);
}

#[test]
fn a_stop_on_the_way_is_reached_and_left_by_where_they_are_and_by_the_clock() {
    let stops = |ids: &[&str]| ids.iter().map(|id| json!({"id":id})).collect::<Vec<_>>();
    // On foot to a, by way of v to b, a change there, on to c, and a walk.
    let trip = json!([
        {"kind":"walk","t0":0,"t1":600},
        {"kind":"ride","stops":stops(&["st:a","st:v","st:b"]),"stopKm":[0,1.1,2.2],"t0":2400,"t1":4200},
        {"kind":"change","off":{"id":"st:b"},"on":{"id":"st:b"},"walkS":300,"minutes":5,"t0":4200,"t1":4500},
        {"kind":"ride","stops":stops(&["st:b","st:c"]),"stopKm":[0,1.1],"t0":6300,"t1":7800},
        {"kind":"walk","finalWalk":true,"t0":9600},
        {"kind":"arrive"}]);
    let spot = |station: &str, stay: u32, now: u32, place: Value, more: Value| {
        let mut q = json!({"steps":trip,"station":station,"n":1,"stayS":stay,"now":now,"place":place});
        q.as_object_mut().unwrap().extend(more.as_object().unwrap().clone());
        ask(json!({"locate":q}))
    };
    let on = |km: f64, moved: bool| json!({"kmIn":km,"movedOff":moved});
    for (station, step, more, behind) in [
        ("st:v", 1, on(1.0, true), false),
        ("st:v", 1, on(1.1, true), true),
        ("st:v", 3, on(0., false), true),
        ("st:b", 2, on(0.1, false), false),
        ("st:b", 3, on(0.1, false), false),
        ("st:b", 3, on(0.15, true), true),
        ("st:b", 4, on(0., false), true),
        ("st:a", 1, on(0.08, false), false),
        ("st:a", 1, on(0.15, true), true),
        ("st:c", 3, on(99., true), false),
        ("st:c", 4, on(0., false), false),
    ] {
        assert_eq!(spot(station, 0, 0, json!(step), more.clone())["behind"], behind, "{station} {step} {more}");
    }
    // They are at it once they were seen past the step that leads there, or by the times alone.
    for (station, now, place, since) in [
        ("st:a", 1800, json!(0), json!(null)),
        ("st:a", 1800, json!(1), json!(600.)),
        ("st:a", 1800, json!(null), json!(600.)),
        ("st:b", 5400, json!(1), json!(null)),
        ("st:b", 5400, json!(2), json!(4200.)),
        ("st:c", 8100, json!(4), json!(7800.)),
    ] {
        assert_eq!(spot(station, 1800, now, place.clone(), json!({}))["since"], since, "{station} {place}");
    }
    // A stay is over when it was long enough, or when they have gone from there.
    let here = |m: f64| json!({"kmIn":0.1,"here":{"lat":0.,"lon":0.01 + m / 111_195.}});
    let mut trip = trip.clone();
    (trip[3]["got"], trip[3]["point"]) = (json!(7800), json!({"lat":0.,"lon":0.01}));
    for (now, more, behind) in [(8400, here(0.), false), (8400, here(340.), true), (9600, here(0.), true)] {
        let mut more = more;
        more["steps"] = trip.clone();
        assert_eq!(spot("st:c", 1800, now, json!(4), more.clone())["behind"], behind, "{now} {more}");
    }
}

#[test]
fn each_via_of_an_itinerary_is_beside_its_ride_and_goes_by() {
    let mut q = json!({"now":900,"vias":[{"place":{"id":"st:b"},"stayS":120},{"place":{"id":"st:d"}}],"legs":[
        ride(0, 600, ["st:a", "st:b"]),foot(2, 600., 60.),
        {"leg":{"calls":[{"seq":1,"dep":1000},{"seq":2,"arr":1200},{"seq":3,"arr":1400}]},
            "stations":["st:c","st:d","st:e"]}]});
    let vias = |q: &Value| ask(json!({"itinerary":q}))["vias"].clone();
    let v = vias(&q);
    assert_eq!(v[0]["ride"], 0);
    assert_eq!(v[0]["row"], "alight");
    assert_eq!(v[1]["ride"], 2);
    assert_eq!(v[1]["stop"], 1);
    q["place"] = json!({"leg":0,"stopKm":[0,5]});
    assert_eq!(vias(&q)[0]["behind"], false, "they still sit in it");
    q["place"] = json!({"leg":2,"stopKm":[0,4,9],"kmIn":2,"movedOff":true});
    assert_eq!(vias(&q)[0]["behind"], true);
    assert_eq!(vias(&q)[1]["behind"], false);
    q["place"]["kmIn"] = json!(4.5);
    assert_eq!(vias(&q)[1]["behind"], true);
}

#[test]
fn they_are_asked_of_a_via_only_they_can_know_they_have_been_at() {
    // A stay of ten minutes at a place, begun at 160 s, and another place after it.
    let at = |m: f64| json!({"lat":47.3779,"lon":8.5392 + m / 75300.});
    let asked = |id: &str, m: f64, now: u32, vias: usize, asking: Value| {
        let walk = |kind: i32, dep: f64| {
            let mut w = foot(kind, dep, 60.);
            w["leg"]["walk"]["to"] = at(0.);
            w
        };
        let mut wishes = vec![json!({"place":{"id":id,"point":at(0.)},"stayS":600})];
        wishes.resize(vias, json!({"place":{"id":"","point":at(900.)},"stayS":600}));
        let mut legs = vec![walk(5, 100.), walk(4, 760.)];
        if vias > 1 {
            legs = vec![walk(5, 100.), walk(5, 760.), walk(4, 1420.)];
        }
        let q = json!({"now":now,"setOut":true,"legs":legs,"vias":wishes,
            "place":{"leg":i32::from(now > 160),"here":at(m)},"asking":asking});
        ask(json!({"itinerary":q}))["vias"][0].clone()
    };
    let none = json!({});
    let v = asked("", 0., 400, 1, none.clone());
    assert_eq!((&v["behind"], &v["ask"], &v["remaining"]), (&json!(false), &json!(false), &json!(360.)));
    assert_eq!(asked("", 0., 900, 1, none.clone())["ask"], true, "the stay is over");
    let on_board = json!({"onBoard":true});
    assert_eq!(asked("", 0., 400, 1, on_board.clone())["ask"], true, "they got on there");
    assert_eq!(asked("st:a", 0., 400, 1, on_board.clone())["ask"], false, "a vehicle waits at a stop");
    assert_eq!(asked("", 0., 130, 1, on_board)["ask"], false, "not there yet");
    let here = json!({"fromHere":true});
    assert_eq!(asked("", 0., 400, 1, here.clone())["ask"], false, "a single one is planned through from there");
    assert_eq!(asked("", 0., 400, 1, json!({"fromHere":true,"among":true}))["ask"], true);
    assert_eq!(asked("", 20., 130, 2, here.clone())["ask"], true, "near is enough");
    assert_eq!(asked("", 40., 130, 2, here.clone())["ask"], false);
    assert_eq!(asked("", 0., 130, 2, none)["ask"], false);
    assert_eq!(asked("st:a", 0., 130, 2, here)["ask"], false);
    // The journey has changed and leads to neither of them any more.
    let left = |m: f64| {
        let wish = |m: f64| json!({"place":{"id":"","point":at(m)},"stayS":600});
        let q = json!({"now":130,"setOut":true,"legs":[foot(4, 100., 60.)],"vias":[wish(0.),wish(900.)],
            "place":{"leg":0,"here":at(m)},"asking":{"fromHere":true}});
        ask(json!({"itinerary":q}))["vias"][0]["ask"].clone()
    };
    assert_eq!(left(20.), true);
    assert_eq!(left(40.), Value::Null);
}

fn end(title: &str, m: f64, id: &str) -> Value {
    json!({"title":title,"id":id,"point":{"lat":47.3779,"lon":8.5392 + m / 75300.}})
}

#[test]
fn one_station_by_its_names() {
    let same = |a: &str, b: &str, m: f64| {
        let ids = ["st:a", "st:b"];
        ask(json!({"distinct":{"places":[end(a, 0., ids[0]), end(b, m, ids[1])]}})) == json!([0])
    };
    for (a, b) in [
        ("Zürich HB", "Zürich, Bahnhofplatz/HB"),
        ("Zürich HB", "Zürich, Sihlquai/HB"),
        ("Zürich HB", "Sihlquai/HB, Zürich"),
        ("Bern", "Bern, Bahnhof"),
        ("Basel SBB", "Basel, Bahnhof SBB"),
        ("Genève", "Genève, gare Cornavin"),
        ("Lugano", "Lugano, Stazione"),
        ("Zürich Stadelhofen", "Zürich, Bahnhof Stadelhofen"),
    ] {
        assert!(same(a, b, 200.), "{a} / {b}");
    }
    for (a, b, m) in [
        ("Zürich HB", "Zürich, Löwenplatz", 100.),
        ("Bern", "Bern, Bärenplatz", 250.),
        ("Bern", "Bern, Bahnhof", 400.),
        ("Zürich HB", "Zürich Stadelhofen", 100.),
        ("Zürich HB", "Zürich, Sihlquai/HBX", 100.),
        ("Basel SBB", "Basel Bad Bf", 100.),
    ] {
        assert!(!same(a, b, m), "{a} / {b}");
    }
    let town = json!([end("Olten", 0., "st:o"), end("Olten", 100., "")]);
    assert_eq!(ask(json!({"distinct":{"places":town}})), json!([0, 1]), "the town is no stop");
    let there = json!([end("Thun", -9000., "st:t"), end("Zürich HB", 0., "st:h"), end("Thun", -9000., "st:t")]);
    assert_eq!(ask(json!({"distinct":{"places":there}})), json!([0, 1, 2]));
}

#[test]
fn the_row_of_a_stop_says_the_via_reached_on_foot_from_it() {
    let hb = |label: f64| end("Zürich HB", label, "st:hb");
    let mut q = json!({"n":1,"station":"st:platz","about":end("Zürich, Bahnhofplatz/HB", 60., "st:platz"),
        "origin":"Home","destination":"Uster","steps":[
        {"kind":"ride","board":end("Thun", -9000., "st:thun"),"alight":hb(0.)},
        {"kind":"walk","via":"to","t1":100},{"kind":"walk","via":"from"},
        {"kind":"ride","board":hb(150.),"alight":end("Uster", 20000., "st:uster")},{"kind":"arrive"}]});
    assert_eq!(ask(json!({"locate":q}))["host"], json!({"row":"alight","step":0}));
    q["about"] = end("Lunch", 60., "");
    assert!(ask(json!({"locate":q}))["host"].is_null());
    q["steps"] = json!([{"kind":"walk","via":"to"},{"kind":"walk","via":"from","finalWalk":true},{"kind":"arrive"}]);
    q["destination"] = json!("lunch");
    assert_eq!(ask(json!({"locate":q}))["host"], json!({"row":"end","step":2}));
    q["origin"] = json!("LUNCH");
    assert_eq!(ask(json!({"locate":q}))["host"]["row"], "start");
}

#[test]
fn another_vehicle_of_the_line_with_the_same_stops() {
    let stops = |ids: &[&str]| json!(ids.iter().map(|id| json!({"id":id})).collect::<Vec<_>>());
    let line = |trip: &str, name: &str| json!({"trip":trip,"date":"d","mode":1,"category":"S","name":name});
    let mut q = json!({"legs":1,"was":line("a", "3"),"trip":line("b", "3"),
        "stops":stops(&["st:b", "st:c"]),"calls":stops(&["st:a", "st:x", "st:b", "st:c", "st:d"])});
    q["calls"][1]["skipped"] = json!(true);
    assert_eq!(ask(json!({"swap":q})), json!({"first":2,"last":3}));
    for (key, value) in [
        ("legs", json!(2)),
        ("cancelled", json!(true)),
        ("trip", line("a", "3")),
        ("trip", line("b", "4")),
        ("stops", stops(&["st:b", ""])),
        ("stops", stops(&["st:b", "st:d"])),
        ("stops", stops(&["st:b"])),
        ("stops", stops(&[])),
        ("calls", stops(&["st:b"])),
    ] {
        let mut other = q.clone();
        other[key] = value;
        assert!(ask(json!({"swap":other})).is_null(), "{key}");
    }
    let turns = json!({"legs":[{"label":"S3","headsign":"x"},{"label":"S3","headsign":"x"},
        {"label":"S3","headsign":"y"},{"label":"S5","headsign":"y"}]});
    assert_eq!(ask(json!({"turns":turns})), json!([2, 3]));
}

#[test]
fn a_part_of_a_trip_keeps_its_path_only_where_every_stop_is_on_it() {
    let mut q = json!({"calls":[1,2,3,4],"from":2,"to":4,"pathAt":[0,3,5,9],"straightHops":[0,2],"points":10,
        "stops":[2,4]});
    assert_eq!(
        ask(json!({"cut":q})),
        json!({"first":1,"last":3,"track":{"first":3,"last":9,"pathAt":[0,2,6],"straightHops":[1]},"bearing":null})
    );
    q["stops"] = json!([2, 7]);
    assert!(ask(json!({"cut":q}))["track"].is_null());
    q["points"] = json!(9);
    q["stops"] = json!([]);
    assert!(ask(json!({"cut":q}))["track"].is_null());
    // A broken index only costs the path.
    q["points"] = json!(20);
    q["pathAt"][2] = json!(u32::MAX);
    assert!(ask(json!({"cut":q}))["track"].is_null());
    q["to"] = json!(1);
    assert!(ask(json!({"cut":q})).is_null());
}

#[test]
fn a_moved_platform_leaves_its_walks_to_be_routed_again() {
    let at = |m: f64| json!({"lat":47. + m / 111320.,"lon":8.5});
    let halt = |was: &str, now: &str, from: f64, to: f64| json!({"was":{"label":was},"now":{"label":now},"wasAt":at(from),"nowAt":at(to)});
    let row = |was: &str, now: &str, to: f64| {
        json!({"steps":[{"kind":"ride","alight":halt("1", "1", 0., 0.)},
            {"kind":"change","from":at(0.),"to":at(100.)},
            {"kind":"ride","board":halt(was, now, 100., to),"alight":halt("5", "5", 900., 900.)},
            {"kind":"walk","from":at(900.),"to":at(999.)},{"kind":"arrive"}]})
    };
    let moved = |q: Value| ask(json!({"moved":q}));
    assert_eq!(moved(row("6", "6", 100.)), json!({"rides":[],"walks":[]}));
    let walk = moved(row("6", "8", 150.));
    assert_eq!(walk["rides"], json!([{"step":2,"board":true,"alight":false}]));
    assert_eq!(walk["walks"], json!([{"step":1,"from":at(0.),"to":at(150.),"none":false,"platform":true}]));
    let named = moved(row("6", "8", 100.));
    assert_eq!(named["rides"][0]["board"], false, "at the same place");
    assert_eq!(named["walks"][0]["platform"], true, "but the old directions lead to the old platform");
    assert_eq!(moved(row("6A", "6 CD", 120.))["walks"][0]["platform"], false, "another sector");
    let after_all = moved(row("6", "1", 0.));
    assert_eq!(after_all["walks"][0]["none"], true);
    assert_eq!(after_all["walks"][0]["platform"], false);
    let mut floor = row("6", "1", 0.);
    floor["steps"][2]["board"]["floor"] = json!(-1);
    assert_eq!(moved(floor)["walks"][0]["none"], false);
    // On their way already they go on from where they are.
    let mut walked = row("6", "8", 150.);
    walked["steps"][1]["walked"] = json!(true);
    walked["steps"][1]["from"] = at(40.);
    assert_eq!(moved(walked.clone())["walks"][0]["from"], at(40.));
    walked["steps"][0]["alight"] = halt("1", "2", 0., 10.);
    walked["steps"][2]["board"] = halt("6", "6", 100., 100.);
    assert!(moved(walked)["walks"].as_array().unwrap().is_empty(), "the platform behind them says nothing");
    // The walk to the first ride and the last one go by the place alone.
    let mut last = row("6", "6", 100.);
    last["steps"][2]["alight"] = halt("5", "7", 900., 900.);
    assert!(moved(last.clone())["walks"].as_array().unwrap().is_empty());
    last["steps"][2]["alight"] = halt("5", "7", 900., 950.);
    assert_eq!(moved(last)["walks"][0]["from"], at(950.));
}

#[test]
fn a_plan_from_on_board_begins_at_the_stop_passed_last() {
    let q = json!({"trip":{"calls":[1,2,3,4],"from":2,"to":4,"pathAt":[0,3,5,9],"straightHops":[0,1],"points":10,
            "places":[{"lat":47.,"lon":8.},{"lat":47.1,"lon":8.},null,{"lat":47.1,"lon":8.2}]},
        "times":[{"dep":0.},{"arr":90.,"dep":100.},{"arr":200.},{"arr":300.}],"board":3,"dep":210.,"arr":400.});
    let ask_with = |change: &dyn Fn(&mut Value)| {
        let mut q = q.clone();
        change(&mut q);
        ask(json!({"aboard":q}))
    };
    assert_eq!(
        ask_with(&|_| ()),
        json!({"ride":{"first":1,"last":3,"track":{"first":3,"last":9,"pathAt":[0,2,6],"straightHops":[0]},
            "bearing":90.0},"dep":100.0,"durationS":300.0})
    );
    assert_eq!(ask_with(&|q| q["times"][1] = json!({"arr":90.}))["dep"], json!(90.0), "it ends there");
    assert_eq!(ask_with(&|q| q["times"] = json!([]))["dep"], json!(210.0), "nobody knows when");
    assert_eq!(ask_with(&|q| q["dep"] = json!(50.))["dep"], json!(50.0), "never later than planned");
    assert_eq!(ask_with(&|q| q["trip"]["places"] = json!([]))["ride"]["bearing"], Value::Null);
    assert!(ask_with(&|q| q["trip"]["points"] = json!(5))["ride"]["track"].is_null(), "from stop to stop");
    assert!(ask_with(&|q| q["board"] = json!(2)).is_null(), "it begins there already");
    assert!(ask_with(&|q| q["trip"]["from"] = json!(0)).is_null(), "the trip has no such call");
    assert!(ask_with(&|q| q["trip"]["to"] = json!(9)).is_null());
}

#[test]
fn a_late_walk_counts_where_it_still_leads_to_the_same_places() {
    let halt = |was: &str, now: &str| json!({"was":{"label":was},"now":{"label":now}});
    let moved = json!({"wasAt":{"lat":47.,"lon":8.},"nowAt":{"lat":47.,"lon":8.00001}});
    let late = |q: Value| ask(json!({"late":q}));
    let walk = |from: Value, to: Value| json!({"from":from,"to":to,"roomWas":300.2,"roomNow":299.9});
    assert_eq!(late(walk(halt("1", "1"), halt("6", "6"))), "keep");
    assert_eq!(late(walk(halt("1", "1"), halt("6", "8"))), "drop");
    assert_eq!(late(walk(halt("1", "1"), halt("6A", "6 CD"))), "drop", "another sector is another way");
    assert_eq!(late(walk(moved.clone(), Value::Null)), "drop");
    assert_eq!(late(json!({"to":{"wasAt":{"lat":47.,"lon":8.}}})), "keep", "the place is not known now");
    let mut behind = walk(halt("1", "2"), halt("6", "6"));
    assert_eq!(late(behind.clone()), "drop");
    behind["walked"] = json!(true);
    assert_eq!(late(behind.clone()), "keep");
    behind["roomNow"] = json!(240.);
    assert_eq!(late(behind.clone()), "again");
    behind["roomNow"] = Value::Null;
    assert_eq!(late(behind.clone()), "again");
    behind["gone"] = json!(true);
    assert_eq!(late(behind), "drop");
}
