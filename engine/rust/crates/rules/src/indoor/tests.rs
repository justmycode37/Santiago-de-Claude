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

struct Handle(u32);

impl Handle {
    fn open(model: Value, options: Value) -> Self {
        Self(ask(json!({"open":{"model":model,"options":options}})).as_u64().unwrap() as u32)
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
    assert_eq!(ask(json!({"open":{"model":model}})), Value::Null);
    assert_eq!(ask(json!({"open":{"model":station(),"options":{"particles":0}}})), Value::Null);
    let empty = Handle::open(json!({"levels":[],"edges":[],"nodes":[]}), json!({}));
    assert_eq!(empty.event(json!({"kind":"landmark","candidates":[{"x":1,"y":2}]}))["state"], "unknown");
}

#[test]
fn recently_used_sessions_survive_abandoned_handles() {
    let make =
        || Filter::new(serde_json::from_value(json!({"model":station(),"options":{"particles":1}})).unwrap()).unwrap();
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
