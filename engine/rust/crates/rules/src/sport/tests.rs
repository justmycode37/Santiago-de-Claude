use super::{json, Question, Value};

fn ask(q: Value) -> Value {
    serde_json::from_value::<Question>(q).unwrap().answer()
}

fn valley() -> Value {
    json!({
        "lifts":[{"name":"A","kind":"gondola","seconds":240,"joined":false,"down":true,
                  "path":[[8,46],[8,46.01]]}],
        "ways":[{"name":"run","path":[[8,46.01],[8.01,46]],"difficulty":2,"twoWay":false}],
        "kmh":25,"limit":2,"noLiftDown":false,"from":[8,46],"to":[8,46.01],
        "starts":[[8,46],[8,46.01],[9,47]]
    })
}

#[test]
fn reverse_search_and_reach_respect_closures_and_grades() {
    let mut p = valley();
    assert_eq!(ask(json!({"times":p})), json!([360.0, 0.0, null]));
    let reach = ask(json!({"reach":p}));
    assert_eq!(reach[0]["lifts"], json!([0]));
    assert_eq!(reach[0]["downKm"], 0.0);
    assert!(reach[0]["km"].as_f64().unwrap() > 1.0);
    p["limit"] = json!(1);
    assert_eq!(ask(json!({"reach":p}))[0]["km"], 0.0);
    p["lifts"][0]["closed"] = json!(true);
    assert!(ask(json!({"route":p})).is_null());
}

#[test]
fn through_lift_charges_one_wait_in_either_direction() {
    let mut p = valley();
    p["lifts"]
        .as_array_mut()
        .unwrap()
        .push(json!({"name":"A","kind":"gondola","seconds":180,"joined":true,"down":true,
                  "path":[[8,46.01],[8,46.02]]}));
    p["to"] = json!([8, 46.02]);
    p["android"] = json!(true);
    let up = ask(json!({"route":p}));
    assert_eq!(up["s"], 540.0);
    assert_eq!(up["legs"].as_array().unwrap().len(), 1);
    p["from"] = json!([8, 46.02]);
    p["to"] = json!([8, 46]);
    let down = ask(json!({"route":p}));
    assert_eq!(down["s"], 540.0);
    assert_eq!(down["legs"][0]["c"], json!([[8.0, 46.02], [8.0, 46.01], [8.0, 46.0]]));
    p["noLiftDown"] = json!(true);
    assert!(ask(json!({"route":p})).is_null());
}

#[test]
fn bike_snaps_inside_a_segment_and_respects_direction() {
    let mut p = json!({"lifts":[], "ways":[{"name":"trail","path":[[8,46],[8,46.04]],"heights":[600,400],
                     "difficulty":2,"twoWay":false}], "kmh":16,"climb":600,"limit":2,"noLiftDown":false,
                     "from":[8,46.01],"to":[8,46.03]});
    let r = ask(json!({"route":p}));
    assert!((r["down"].as_f64().unwrap() - 100.0).abs() < 1e-7);
    p["from"] = json!([8, 46.03]);
    p["to"] = json!([8, 46.01]);
    assert!(ask(json!({"route":p})).is_null());
    p["ways"][0]["twoWay"] = json!(true);
    assert!((ask(json!({"route":p}))["up"].as_f64().unwrap() - 100.0).abs() < 1e-7);
}

#[test]
fn ski_speed_and_queue_boundaries() {
    assert!(ask(json!({"skiSpeed":[{"s":599,"m":3000,"d":3}]})).is_null());
    assert_eq!(ask(json!({"skiSpeed":[{"s":600,"m":3000,"d":3}]})), 24.0);
    let mut q =
        json!({"month":12,"day":24,"weekend":true,"hour":10,"minute":0,"kinds":["cable_car","chair_lift","other"]});
    assert_eq!(ask(json!({"waits":q})), json!([25, 16, 11]));
    q["hour"] = json!(17);
    assert_eq!(ask(json!({"waits":q})), json!([0, 0, 0]));
}

#[test]
fn lift_tops_at_one_stop_keep_the_quickest_reachable_one() {
    let mut p = valley();
    p["starts"] = json!([[8, 46.0098], [8, 46], [8, 46.01], [9, 47]]);
    assert_eq!(ask(json!({"skiStations":p})), json!([{"i":2,"s":0.0},{"i":1,"s":360.0}]));
    assert_eq!(ask(json!({"bikeStations":p["starts"]})), json!([0, 1, 3]));
}
