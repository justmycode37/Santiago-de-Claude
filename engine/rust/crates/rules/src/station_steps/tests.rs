use super::*;

fn ask(q: Value) -> Value {
    said(json!({ "station-steps": q }))
}

fn journey(q: &Value) -> Value {
    said(json!({"station":{"journey":q}}))
}

fn said(question: Value) -> Value {
    let answer: Value = serde_json::from_str(&crate::answer(&question.to_string())).unwrap();
    assert!(answer.get("wrong").is_none(), "{answer}");
    answer["is"].clone()
}

fn path(points: Value, kinds: &[&str]) -> Value {
    let edges: Vec<_> = kinds.iter().enumerate().map(|(i, k)| json!({"a":i,"b":i+1,"kind":k})).collect();
    json!({"graph":{"nodes":points,"edges":edges},"levels":[{"id":0,"z":0},{"id":-1,"z":-5,"name":"Underpass"}]})
}

fn load(m: Value, solid: Value) -> Value {
    let q = serde_json::from_value(json!({"load":{"model":m,"solid":solid}})).unwrap();
    ways::answer(q).unwrap()["id"].clone()
}

fn steps(m: &Value) -> Vec<Value> {
    let g = kante_ways::Station::new(m).unwrap();
    let names = Landmarks::new(m, &g.stop_nodes);
    let r = g
        .route(&json!({"node":0}), &json!({"node":m["graph"]["edges"].as_array().unwrap().len()}), &Prefs::default())
        .unwrap();
    words::steps(&names, &r, false, true)
}

#[test]
fn landings_warning_and_direction_share_the_graph_walk() {
    let mut m = path(
        json!([[0, 0, 0], [4, 0, 0], [10, 0, -0.5], [12, 0, -0.5], [18, 0, -1], [56, 0, -1], [56, 10, 0]]),
        &["walk", "stairs", "walk", "stairs", "walk", "stairs"],
    );
    m["stops"] = json!([{"name":"Central","mode":"train","ref":"7","node":6,"nodes":[6],"level":0}]);
    let id = load(m, Value::Null);
    let q = json!({"id":id,"what":"steps","from":{"node":0},"to":{"node":6},"prefs":{"stepFree":true},"localize":true});
    let response = ask(json!({"ask":q}));
    let r = &response["directions"];
    let s = &r["steps"];
    assert_eq!(s[0]["text"], "Take the stairs down to the underpass");
    assert_eq!(s[0]["warn"], true);
    assert_eq!(s[0]["to"], 4);
    assert_eq!(s[1]["text"], "Walk 40 m through the underpass");
    assert_eq!(s[1]["prep"], "through");
    assert_eq!(s[2]["text"], "Turn left and take the stairs up to platform 7");
    assert_eq!(s[3]["arrival"]["berth"], "Platform");
    assert_eq!(s[3]["text"], "Platform 7");
    assert_eq!(r["notice"], "No step-free way here: this route has stairs.");
    assert_eq!(r["said"], json!([{"kind":"stepFree","items":["stairs"]}]));
    let mut exact = q;
    exact["exact"] = json!(true);
    assert_eq!(ask(json!({"ask":exact}))["directions"]["steps"][1]["text"], "Walk 38 m through the underpass");
}

#[test]
fn turns_need_twenty_metres_on_both_sides_and_do_not_repeat_the_landmark() {
    let mut m = path(json!([[0, 0, 0], [20, 0, 0], [20, 20, 0]]), &["walk", "walk"]);
    m["areas"] =
        json!([{"kind":"floor","name":"Main hall and shops","level":0,"ring":[[-1,-1],[30,-1],[30,30],[-1,30]]}]);
    let s = steps(&m);
    assert_eq!(s[0]["text"], "Walk 20 m through the main hall and shops");
    assert_eq!(s[1]["turn"], "left");
    assert_eq!(s[1]["place"], "the main hall and shops");
    assert_eq!(s[1]["text"], "Turn left and walk 20 m");
    assert!(s[1].get("prep").is_none());
    m["graph"]["nodes"][2][1] = json!(19.9);
    assert_eq!(steps(&m).len(), 2);
}

#[test]
fn station_names_holes_and_outdoor_edges() {
    let mut m = path(json!([[0, 0, 0], [25, 0, 0], [50, 0, 0], [75, 0, 0]]), &["walk", "walk", "walk"]);
    m["name"] = json!("Thun");
    m["areas"] = json!([{"kind":"floor","name":"Thun Bahnhof","level":0,"ring":[[-1,-1],[80,-1],[80,1],[-1,1]]},
        {"kind":"floor","name":"Underpass","level":0,"ring":[[-1,-1],[80,-1],[80,1],[-1,1]],
         "holes":[[[26,-0.5],[49,-0.5],[49,0.5],[26,0.5]]]}]);
    m["graph"]["edges"][1]["name"] = json!("Marktplatz");
    m["graph"]["edges"][2]["outdoor"] = json!(true);
    m["graph"]["edges"][2]["name"] = json!("Bahnhofstrasse");
    let s = steps(&m);
    assert_eq!(s[0]["place"], "the underpass");
    assert_eq!(s[1]["text"], "Keep straight on for 30 m across Marktplatz");
    assert_eq!(s[2]["text"], "Keep straight on for 30 m along Bahnhofstrasse");
}

#[test]
fn shared_platform_prefers_destination_number_and_speaks_the_sector() {
    let mut m = path(json!([[0, 0, 0], [40, 0, 0]]), &["walk"]);
    m["areas"] = json!([{"kind":"platform","level":0,"refs":["10","9"],"ring":[[-1,-1],[41,-1],[41,1],[-1,1]]}]);
    m["stops"] = json!([{"node":1,"nodes":[1],"ref":"9","mode":"train","level":0}]);
    let g = kante_ways::Station::new(&m).unwrap();
    let names = Landmarks::new(&m, &g.stop_nodes);
    let mut r = g.route(&json!({"node":0}), &json!({"node":1}), &Prefs::default()).unwrap();
    r.dst_cand.sectors = Some(vec!["A".into(), "B".into(), "C".into()]);
    let s = words::steps(&names, &r, false, false);
    assert_eq!(s[0]["text"], "Walk 40 m along platform 9 to sectors A–C");
    assert_eq!(s[1]["text"], "Platform 9, sectors A–C");
    assert_eq!(s[1]["sector"], "A–C");
    r.incomplete = true;
    let s = words::steps(&names, &r, false, false);
    assert_eq!(s[0]["place"], "platform 9/10");
    assert_eq!(s[1]["text"], "As close as the route can get");
}

#[test]
fn projection_preserves_progress_and_avoids_jumping_a_lift() {
    let mut f = json!({"points":[[0,0,0],[40,0,0],[40,0,-1],[0,0,-1]],"dists":[0,40,40,80],
        "xy":[5,0],"level":-1,"steps":[{"kind":"walk","from":0,"to":1},{"kind":"elevator","from":1,"to":2},{"kind":"walk","from":2,"to":3}]});
    let next = |f: &Value| ask(json!({"follow":f}));
    assert_eq!(next(&f)["snap"]["step"], 2);
    f["hint"] = json!({"index":0,"along":6,"t":0.15,"progress":7});
    let result = next(&f);
    assert_eq!(result["snap"]["index"], 0);
    assert_eq!(result["snap"]["progress"], 7.);
    assert_eq!(result["onWay"], false);
    f["hint"] = Value::Null;
    f["xy"] = json!([40, 0]);
    f["level"] = json!(-0.5);
    assert_eq!(next(&f)["snap"]["t"], 0.5);
}

#[test]
fn two_fixes_or_three_metres_after_manual_hold() {
    let mut f = json!({"points":[[0,0,0],[10,0,0],[20,0,0]],"dists":[0,10,20],
        "xy":[12,0],"steps":[{"kind":"walk","from":0,"to":1},{"kind":"walk","from":1,"to":2}],"current":0});
    let next = |f: &Value| ask(json!({"follow":f}));
    let one = next(&f);
    assert!(one["turn"].is_null());
    f["candidate"] = one["candidate"].clone();
    f["seen"] = one["seen"].clone();
    assert_eq!(next(&f)["turn"], 1);
    f["seen"] = json!(0);
    f["xy"] = json!([14, 0]);
    f["manualAgo"] = json!(20);
    assert!(next(&f)["turn"].is_null());
    f["manualAgo"] = json!(20.1);
    assert_eq!(next(&f)["turn"], 1);
    f["accuracy"] = json!(41);
    assert_eq!(next(&f)["onWay"], false);
    f["bbox"] = json!([200, 0, 210, 10]);
    assert!(next(&f)["away"].as_f64().unwrap() > 150.);
}

#[test]
fn planned_walk_clips_to_layout_and_uses_the_selected_visit() {
    let mut q = json!({"bbox":[-20,-20,20,20],"heights":[[0,0],[-1,-5]],"boarding":true,"fallbackLevel":0,
        "walks":[{"coords":[[-50,0],[-10,0]]},{"approx":true,"coords":[[-10,0],[4,0]]},
            {"coords":[[4,0],[4,0],[50,0]],"levels":[-1,0,null],
             "dirs":[{"coords":[[4,0],[4,0]],"connector":"lift","text":"Use lift B"}]}]});
    let r = journey(&q);
    assert_eq!(r["steps"][0]["kind"], "elevator");
    assert_eq!(r["steps"][0]["text"], "Use lift B");
    assert_eq!(r["steps"][0]["dir"], "up");
    assert_eq!(r["dists"], json!([0., 0., 28.]));
    q["boarding"] = json!(false);
    q["rounded"] = json!(true);
    let r = journey(&q);
    assert_eq!(r["length"], 22);
    assert_eq!(r["steps"][0]["seconds"], 17);
    assert_eq!(r["points"][0][0], -32.);
}

#[test]
fn a_few_centimetres_between_two_straight_lines_are_no_walk() {
    let route = |end: f64, level: i32| {
        journey(&json!({"bbox":[-20,-20,20,20],"heights":[[0,0],[1,5]],"boarding":true,"fallbackLevel":0,
            "walks":[{"coords":[[-9,0],[0,0],[end,0],[9,0]],"levels":[0,0,level,level],"approxTo":1,"approxFrom":2}]}))
    };
    assert!(route(0.4, 0).is_null());
    assert_eq!(route(0.6, 0)["points"].as_array().unwrap().len(), 2);
    assert_eq!(route(0.4, 1)["points"][1][2], 1., "a lift is one");
}

#[test]
fn floor_signs_recognise_half_levels_and_turns_at_the_same_distance() {
    let mut q = json!({"floors":[{"id":0},{"id":0.5},{"id":1}],"steps":[
        {"kind":"walk","at":0,"level":0.5,"toLevel":0.5},
        {"kind":"walk","at":10,"level":0.5,"toLevel":0.5,"turn":"right"},
        {"kind":"elevator","at":30,"level":0.5,"toLevel":1},
        {"kind":"arrive","at":30,"level":1,"toLevel":1}]});
    let c = ask(json!({"cues":q}));
    assert_eq!(c[0]["next"], 2);
    assert!(c[0]["cueUntil"].is_null());
    assert_eq!(c[1]["cueUntil"], 10.5);
    assert_eq!(c[2]["begin"], c[3]["begin"]);
    assert_eq!(c[2]["next"], 2);
    q["floors"] = json!([{"id": 0}, {"id": 1}]);
    let c = ask(json!({"cues":q}));
    assert!(c[0]["next"].is_null());
    assert_eq!(c[2]["changes"], false);
    assert_eq!(c[2]["next"], 2);
    // Zürich HB: the signs over Löwenstrasse say −4, the survey −5. Between two floors the number goes along.
    q["floors"] = json!([{"id":-5,"number":-4},{"id":-4,"number":-3},{"id":-1},{"id":0}]);
    q["steps"] = json!([{"kind":"elevator","level":-1,"toLevel":-5},{"kind":"stairs","level":-4.5,"toLevel":1}]);
    let c = ask(json!({"cues":q}));
    assert_eq!((&c[0]["number"], &c[0]["toNumber"]), (&json!(-1.), &json!(-4.)));
    assert_eq!((&c[1]["number"], &c[1]["toNumber"]), (&json!(-3.5), &json!(1.)));
    assert!(ask(json!({"beacon":4})).is_null());
    assert_eq!(ask(json!({"beacon":7.5})), 10);
    assert_eq!(ask(json!({"beacon":105})), 110);
}

#[test]
fn drawn_route_preserves_step_boundaries_and_stationary_routes_have_one_piece() {
    let m = path(
        json!([[2, 10, 0], [14.5, 13.5, 0], [25.5, 13.5, 0], [36, 10, 0], [44, 10, -1]]),
        &["walk", "walk", "walk", "stairs"],
    );
    let solid = json!({"slabs":[{"level":0,"rings":[[[0,0],[40,0],[40,20],[0,20],[0,0]],
        [[15,7],[25,7],[25,13],[15,13],[15,7]]]}]});
    let id = load(m, solid);
    let route = |what: &str, to: usize| {
        ask(json!({"ask":{"id":id,"what":what,"from":{"node":0},"to":{"node":to},"localize":true}}))["directions"]
            .clone()
    };
    let plain = route("route", 4);
    let drawn = route("walk", 4);
    assert_eq!(drawn["laid"], true);
    let edges = drawn["edges"].as_array().unwrap();
    assert!(edges.len() > 4);
    assert_eq!(drawn["points"].as_array().unwrap().len(), edges.len() + 1);
    for (i, s) in plain["steps"].as_array().unwrap().iter().enumerate() {
        for bound in ["from", "to"] {
            let before = s[bound].as_u64().unwrap() as usize;
            let after = drawn["steps"][i][bound].as_u64().unwrap() as usize;
            assert_eq!(drawn["graph"][before]["index"], after);
            assert_eq!(plain["dists"][before], drawn["dists"][after]);
        }
    }
    let still = route("walk", 0);
    assert_eq!(still["same"], true);
    assert_eq!(still["edges"], json!([-1]));
    assert_eq!(still["dists"], json!([0., 0.]));
    assert_eq!(still["steps"][0]["to"], 1);
}
