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
    assert_eq!(steps[1]["labels"][0]["transferStay"], 30.);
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
    let changed = ask(json!({"transfers":{"parts":[{"arr":100},{"durationS":150,"measured":true},
        {"dep":500,"stayS":180,"stationWalk":120}]}}));
    assert_eq!(changed[0]["spare"], 70.);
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

#[test]
fn tracking_wait_is_separate_from_the_walk_and_its_reserved_margin() {
    let mut q = json!({"leave":90,"beThere":180,"margin":30,"legs":[
        {"walk":{"dep":100,"durationS":110}},{"dep":200,"arr":270},
        {"walk":{"kind":2,"dep":260,"durationS":60},"eta":350.25},{"dep":380,"arr":450}]});
    let windows = ask(json!({"schedule":q}));
    assert_eq!(windows[0]["start"], 70.);
    assert_eq!(windows[2]["start"], 270.);
    assert_eq!(windows[2]["finish"], 330.);
    assert_eq!(windows[2]["until"], 380.);
    assert_eq!(windows[2]["slack"], 20.);
    q["tracking"] = json!(true);
    assert_eq!(ask(json!({"schedule":q}))[0]["start"], 100., "the first walk keeps its leave time");
}

#[test]
fn the_walk_on_from_a_via_waits_for_the_stay_and_a_late_ride() {
    let start = |arr: u32, tracking: bool| {
        ask(json!({"schedule":{"tracking":tracking,"legs":[{"dep":10,"arr":arr},
            {"walk":{"kind":5,"dep":100,"durationS":20}},{"walk":{"kind":6,"dep":200,"durationS":30}},
            {"dep":300,"arr":400}]}}))[2]["start"]
            .clone()
    };
    assert_eq!(start(100, true), 200.);
    assert_eq!(start(250, true), 250.);
    assert_eq!(start(250, false), 200., "a late ride does not stay in the plan once it recovers");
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
        json!({"first":1,"last":3,"track":{"first":3,"last":9,"pathAt":[0,2,6],"straightHops":[1]}})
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
