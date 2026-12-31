use super::*;

fn ask(body: Value) -> Value {
    let answer: Value = serde_json::from_str(&crate::answer(&json!({"indoor":body}).to_string())).unwrap();
    assert!(answer.get("wrong").is_none(), "{answer}");
    answer["is"].clone()
}

fn station() -> Value {
    json!({
        "levels":[[-1,-5,0.5],[0,0,0.5]],
        "nodes":[[-30,0,-5,0],[0,0,-5,0],[10,0,0,1],[40,0,0,1],[0,30,-5,0]],
        "edges":[[0,1,0,false,true,30,90],[1,2,1,false,true,10_f64.hypot(5.),90],
            [2,3,0,false,true,30,90],[1,4,0,false,true,30,0]]
    })
}

fn filter(model: Value, options: Value) -> Option<Filter> {
    Filter::new(serde_json::from_value(model).unwrap(), serde_json::from_value(options).unwrap())
}

struct Handle(u32);

impl Handle {
    fn open(model: Value, options: Value) -> Self {
        Self(SESSIONS.lock().unwrap().insert(filter(model, options).unwrap()))
    }
    fn event(&self, mut e: Value) -> Value {
        e["id"] = json!(self.0);
        ask(json!({"event":e}))
    }
}

impl Drop for Handle {
    fn drop(&mut self) {
        ask(json!({"close":self.0}));
    }
}

fn close(value: &Value, want: f64) {
    assert!((value.as_f64().unwrap() - want).abs() < 1e-7, "got {value}, wanted {want}");
}

#[test]
fn seeded_stair_replay_matches_pre_migration_trace() {
    // Recorded on this four-edge graph with the original web filter and its
    // unrestricted stride, including a resample, a sign, GPS and a pause.
    let f = Handle::open(station(), json!({"particles":256,"seed":12345,"baroSigma":0.7,"stairsStep":null}));
    let at = f.event(json!({"kind":"prior","x":-8,"y":0,"r":3,"li":0}));
    close(&at["x"], -7.995353129477735);
    f.event(json!({"kind":"pressure","t":0,"z":100}));
    let checkpoints = [
        (-2.3105227759381783, 1., 1.409021335106407),
        (2.7449253481184637, 0.9334658039853451, 1.2526581337834168),
        (8.137048049526229, 0.9926351794780953, 1.1497442394954593),
        (13.722838114654357, 1., 1.5957592444104827),
    ];
    for i in 1..=32 {
        let t = i as f64 * 0.6;
        f.event(json!({"kind":"step","t":t,"heading":90,"headingSigma":15,"length":0.7}));
        let z = 100. + ((i as f64 - 11.) * 0.7 * 5. / 10_f64.hypot(5.)).clamp(0., 5.);
        let at = f.event(json!({"kind":"pressure","t":t,"z":z}));
        if i % 8 == 0 {
            let (x, prob, sigma) = checkpoints[i / 8 - 1];
            close(&at["x"], x);
            close(&at["levelProb"], prob);
            close(&at["sigma"], sigma);
        }
    }
    let sign = f.event(json!({"kind":"landmark","t":20,"candidates":[{"x":16,"y":0,"sigma":3,"li":1}]}));
    close(&sign["x"], 14.554659416819195);
    let gps = f.event(json!({"kind":"gps","t":21,"x":18,"y":2,"acc":10}));
    close(&gps["x"], 14.612309256961423);
    let gap = f.event(json!({"kind":"gap","t":25,"dt":4}));
    close(&gap["x"], 16.37158448940931);
    assert_eq!(gap["level"], 0.);
    assert_eq!(gap["confident"], true);
    assert_eq!(gap["knowsHeight"], true);
    assert_eq!(gap["evidence"]["sign"]["candidates"], 1);
}

#[test]
fn unknown_until_placed_and_closed_handles_reveal_no_previous_location() {
    let f = Handle::open(station(), json!({"particles":12,"seed":3}));
    for e in [
        json!({"kind":"step","t":0}),
        json!({"kind":"tick","t":1}),
        json!({"kind":"pressure","hPa":950,"t":2}),
        json!({"kind":"gps","x":500,"y":500,"acc":10,"t":3}),
    ] {
        let unknown = f.event(e);
        assert_eq!(unknown["state"], "unknown");
        assert_eq!(unknown["knowsHeight"], false);
    }
    assert_eq!(ask(json!({"guesses":f.0})), json!([]));
    let at = f.event(json!({"kind":"gps","x":-20,"y":0,"acc":5,"t":4}));
    assert_eq!(at["initialised"], true);
    assert_eq!(at["state"], "tracking");
    for field in ["x", "y", "li", "level", "levelProb", "sigma"] {
        assert!(at[field].is_number(), "{field}: {at}");
    }
    for (key, probability) in at["levelProbs"].as_object().unwrap() {
        assert!(key.parse::<f64>().unwrap().is_finite());
        assert!(probability.is_number());
    }
    let cloud = ask(json!({"cloud":{"id":f.0,"max":4}}));
    assert_eq!(cloud.as_array().unwrap().len(), 4);
    let guesses = ask(json!({"guesses":f.0}));
    assert_eq!(serde_json::from_value::<Vec<[f64; 4]>>(guesses).unwrap().len(), 12);
    let id = f.0;
    drop(f);
    assert_eq!(ask(json!({"event":{"kind":"estimate","id":id}})), Value::Null);
    assert_eq!(ask(json!({"snapshot":id})), Value::Null);
    assert_eq!(ask(json!({"cloud":{"id":id}})), Value::Null);
}

#[test]
fn staircase_stride_and_pressure_jump_follow_live_session_defaults() {
    let f = Handle::open(station(), json!({"seed":42,"particles":512}));
    let place = json!({"kind":"start","places":[[1,0]]});
    f.event(place.clone());
    for t in 0..10 {
        f.event(json!({"kind":"step","length":0.7,"heading":90,"t":t}));
    }
    let at = f.event(json!({"kind":"estimate"}));
    assert_eq!(at["li"], 0);
    assert!(at["x"].as_f64().unwrap() < 5.);
    for t in 10..22 {
        f.event(json!({"kind":"step","length":0.7,"heading":90,"t":t}));
    }
    assert_eq!(f.event(json!({"kind":"estimate"}))["li"], 1);
    f.event(place);
    for t in 22..28 {
        f.event(json!({"kind":"pressure","hPa":960.-(t-22) as f64,"t":t}));
    }
    assert_eq!(f.event(json!({"kind":"estimate"}))["evidence"]["baro"], "disturbed");
    let anchored = f.event(json!({"kind":"pressure","hPa":955,"t":60}));
    assert_eq!(anchored["evidence"]["baro"], "re-anchored");
    assert_eq!(anchored["li"], 0);
    let reset = f.event(json!({"kind":"start","levels":[1]}));
    assert_eq!(reset["knowsHeight"], false);
    assert_eq!(reset["evidence"], json!({}));
}

#[test]
fn motion_boards_the_matching_lift_and_waiting_can_change_floors() {
    let model = json!({
        "levels":[[0,0,0.5],[1,5,0.5]],"nodes":[[0,0,0,0],[0,0,5,1],[1,0,0,0],[1,0,5,1]],
        "edges":[[0,1,3,false,true,0.05,0],[0,2,0,false,true,1,90],[1,3,0,false,true,1,90]]
    });
    let f = Handle::open(model, json!({"particles":50,"seed":9}));
    f.event(json!({"kind":"start","places":[[1,0]]}));
    f.event(json!({"kind":"motion","t":0,"dir":"up"}));
    assert!(ask(json!({"snapshot":f.0}))["ride"].as_array().unwrap().iter().all(|v| v == 1));
    let at = f.event(json!({"kind":"tick","t":6}));
    assert_eq!(at["li"], 1);
    assert_eq!(at["confident"], true);
}

#[test]
fn invalid_graph_or_particle_count_cannot_create_a_partial_session() {
    let mut model = station();
    model["edges"][0][1] = json!(200);
    assert!(filter(model, json!({})).is_none());
    assert!(filter(station(), json!({"particles":0})).is_none());
    assert_eq!(ask(json!({"open":{"station":1u64<<40,"day":"2026-12-08"}})), Value::Null);
    let empty = Handle::open(json!({"levels":[],"edges":[],"nodes":[]}), json!({}));
    assert_eq!(empty.event(json!({"kind":"landmark","candidates":[{"x":1,"y":2}]}))["state"], "unknown");
}

#[test]
fn recently_used_sessions_survive_abandoned_handles() {
    let make = || filter(station(), json!({"particles":1})).unwrap();
    let mut sessions = Sessions { next: 0, live: VecDeque::new() };
    let first = sessions.insert(make());
    let second = sessions.insert(make());
    for _ in 2..MAX_SESSIONS {
        sessions.insert(make());
    }
    assert!(sessions.get(first).is_some());
    sessions.insert(make());
    assert!(sessions.get(second).is_none());
    assert!(sessions.get(first).is_some());
    assert_eq!(sessions.live.len(), MAX_SESSIONS);
}

#[test]
fn a_delayed_timer_never_extends_a_visit() {
    let retain = |age: f64, same: bool, limit: Option<f64>| {
        ask(json!({"retain":{"elapsedMs":age,"sameStation":same,"limitMs":limit}}))
    };
    assert_eq!(retain(0., true, None), true);
    assert_eq!(retain(599_999.9, true, None), true);
    assert_eq!(retain(600_000., true, None), false);
    assert_eq!(retain(600_001., true, Some(3_600_000.)), false);
    assert_eq!(retain(0., false, None), false);
    assert_eq!(retain(-0.1, true, None), false);
    assert_eq!(retain(59.9, true, Some(60.)), true);
    assert_eq!(retain(60., true, Some(60.)), false);
    assert_eq!(retain(0., true, Some(0.)), false);
}

fn load(model: Value) -> Value {
    let answer: Value =
        serde_json::from_str(&crate::answer(&json!({"ways":{"load":{"model":model}}}).to_string())).unwrap();
    answer["is"]["id"].clone()
}

fn read(text: &str, station: &Value, day: &str) -> Value {
    let q = json!({"sign-match":{"op":"match","text":text,"station":station,"day":day}});
    serde_json::from_str::<Value>(&crate::answer(&q.to_string())).unwrap()["is"]["observations"].clone()
}

#[test]
fn a_station_on_a_day_places_signs_and_people_by_its_open_ways() {
    let shut = json!({"from":"2026-12-01","until":"2026-12-14"});
    let id = load(json!({"key":"x","bbox":[0,-10,100,10],
        "levels":[{"id":0,"z":0},{"id":-1,"z":-5}],
        "graph":{"nodes":[[0,0,0],[40,0,0],[100,0,-1],[0,8,-1]],"edges":[
            {"a":0,"b":1,"kind":"walk"},{"a":1,"b":2,"kind":"stairs","closed":shut},{"a":2,"b":3,"kind":"walk"}]},
        // Platform 1 of the trains, and that of a tram under it.
        "stops":[{"ref":"1","level":0,"xy":[20,0]},{"ref":"1","level":-1,"xy":[60,8]}],
        "sectors":[{"ref":"1","name":"A","xy":[10,0]},{"ref":"1","name":"B","xy":[70,8]}],
        "areas":[{"kind":"platform","level":0,"refs":["1"],"ring":[[-5,-3],[45,-3],[45,3],[-5,3]]},
            {"kind":"floor","level":-1,"name":"Main passage","ring":[[0,-10],[90,-10],[90,10],[0,10]],"closed":shut}],
        "entrances":[{"name":"Station square","level":0,"xy":[0,0]}]}));
    let (open, works) = ("2026-12-14", "2026-12-05");
    // Each sector lies on the floor of the platform beside it, whichever of the two comes last in the file.
    assert_eq!(read("Gleis 1 Sektor A", &id, open)[0]["candidates"][0]["li"], 1);
    assert_eq!(read("Gleis 1 Sektor B", &id, open)[0]["candidates"][0]["li"], 0);
    assert_eq!(read("Main passage", &id, open)[0]["candidates"].as_array().unwrap().len(), 3);
    assert_eq!(read("Main passage", &id, works), json!([]));
    assert_eq!(read("Exit Station square", &id, works)[0]["kind"], "exit");
    let outside = |x: f64, y: f64| {
        let q = json!({"station":{"outside":{"station":id,"x":x,"y":y}}}).to_string();
        serde_json::from_str::<Value>(&crate::answer(&q)).unwrap()["is"].clone()
    };
    assert_eq!((outside(50., 5.), outside(103., 14.)), (json!(0.), json!(5.)));

    let f = ask(json!({"open":{"station":id,"day":works,"options":{"particles":400,"seed":4}}}));
    let event = |e: Value| {
        let mut e = e;
        e["id"] = f.clone();
        ask(json!({"event":e}))
    };
    // Who got off a train is somewhere along its platform. Half of the guesses stay where the door was.
    event(json!({"kind":"prior","x":2,"y":1,"level":0,"r":3,"along":true}));
    let cloud = ask(json!({"cloud":{"id":f,"max":400}}));
    let xs: Vec<_> = cloud.as_array().unwrap().iter().map(|p| p[0].as_f64().unwrap()).collect();
    assert!(xs.iter().all(|x| (0. ..=40.).contains(x)) && xs.iter().any(|&x| x > 35.));
    let near = xs.iter().filter(|&&x| x <= 5.1).count();
    assert!((160..320).contains(&near), "{near}");
    ask(json!({ "close": f }));
}

#[test]
fn every_published_station_can_be_walked_in_and_names_its_platforms() {
    let dir = concat!(env!("CARGO_MANIFEST_DIR"), "/../../../../data/stations3d");
    let mut stations = 0;
    for f in std::fs::read_dir(dir).unwrap() {
        let name = f.unwrap().file_name().into_string().unwrap();
        let Some(key) = name.strip_suffix(".js").filter(|k| !k.contains(['.', '_']) && !k.contains("index")) else {
            continue;
        };
        let id = load(json!(std::fs::read_to_string(format!("{dir}/{name}")).unwrap()));
        let model = crate::ways::get(id.as_u64().unwrap_or_else(|| panic!("{key}"))).unwrap();
        let survey = model.survey("2026-12-28");
        assert!(filter_of(&survey).is_some(), "{key}");
        assert!(survey.landmarks.iter().any(|l| l.kind == "platform"), "{key}");
        stations += 1;
    }
    assert!(stations > 50, "{stations}");
}
fn filter_of(s: &Survey) -> Option<Filter> {
    Filter::new(s.graph.clone(), serde_json::from_value(json!({"particles":1})).unwrap())
}
