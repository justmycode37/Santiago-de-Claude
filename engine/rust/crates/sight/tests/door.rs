//! The way in for the apps: what they ask, as they write it.

use kante_sight::door::Door;
use serde_json::{json, Value};

fn ask(door: &mut Door, what: &str, json: Value) -> Value {
    door.ask(what, json.to_string().as_bytes()).unwrap_or_else(|why| json!({ "error": why }))
}

#[test]
fn a_display() {
    let mut door = Door::default();
    let seen =
        json!({ "texts": [["9 Wabern", 0.9, 0.2, 0.2, 0.3, 0.05]], "vehicle": [0.1, 0.1, 0.6, 0.6], "score": 0.9 });
    let seen = ask(&mut door, "display", seen);
    assert_eq!(seen["quality"], 1.0);
    assert_eq!(ask(&mut door, "compare", seen.clone()), json!({ "error": "no departures given" }));
    let departures = json!([
        { "line": "10", "destination": "Ostermundigen, Rüti" },
        { "line": "9", "destination": "Wabern, Tram-Endstation" },
        { "line": "", "destination": "Wabern" },
        { "line": "Tram 9", "destination": "Wabern, Tramendstation", "vias": ["Bern, Eigerplatz"] },
    ]);
    let made = ask(&mut door, "departures", json!({ "departures": departures, "wanted": 0 }));
    assert_eq!(made["displays"][0], "10|ostermundigenruti");
    assert_eq!(made["displays"][2], Value::Null);
    let read = ask(&mut door, "compare", seen.clone());
    assert_eq!((&read["shows"], &read["number"], &read["endsBefore"]), (&json!("other"), &json!("same"), &Value::Null));
    assert!(read["departures"][0].as_array().unwrap().contains(&json!(1)) && read["sure"].as_f64().unwrap() > 0.6);
    ask(&mut door, "departures", json!({ "departures": departures, "wanted": 1 }));
    assert_eq!(ask(&mut door, "compare", seen)["shows"], "wanted");
}

#[test]
fn the_wanted_ride_and_its_runs_have_one_name() {
    let mut door = Door::default();
    let departures = json!([
        { "line": "9", "destination": "Wankdorf Bahnhof" },
        { "line": "9", "destination": "Bern, Wankdorf Bahnhof" },
        { "line": "9", "destination": "Wabern" },
    ]);
    let made = ask(&mut door, "departures", json!({ "departures": departures, "wanted": 0 }));
    assert_eq!(made["displays"][0], made["displays"][1]);
    assert_ne!(made["displays"][0], made["displays"][2]);
}

#[test]
fn a_sign() {
    let mut door = Door::default();
    let texts = json!([["Zytglogge", 0.95, 0.2, 0.2, 0.4, 0.1], ["Kante B", 0.95, 0.2, 0.32, 0.2, 0.05]]);
    let stop = json!({ "name": "Bern, Zytglogge", "distance": 20, "edges": ["A", "B"], "services": [{ "lines": ["9"], "destinations": ["Wabern"] }] });
    assert_eq!(ask(&mut door, "stops", json!({ "stops": [stop] })), json!({}));
    let read = ask(&mut door, "sign", json!({ "texts": texts, "aspect": 0.75, "position": [7.447, 46.948] }));
    assert_eq!((&read["stop"]["stop"], &read["sure"]), (&json!(0), &json!(true)));
    assert_eq!(read["edge"], json!({ "edge": 1, "destination": null, "maybe": false }));
    assert_eq!(
        ask(&mut door, "country", json!({ "names": ["Bern"], "at": [7.4] }))["error"],
        "not a place for each name"
    );
    let country = json!({ "names": ["Bern, Zytglogge", "Thun"], "at": [7.447, 46.948, 7.63, 46.75] });
    assert_eq!(ask(&mut door, "country", country), json!({}));
    let read = ask(&mut door, "sign", json!({ "texts": texts, "aspect": 0.75 }));
    assert_eq!(read["stop"]["stop"], 0);
}

#[test]
fn what_it_does_not_know() {
    let mut door = Door::default();
    assert_eq!(ask(&mut door, "weather", json!({})), json!({ "error": "weather: not known" }));
    assert!(ask(&mut door, "sign", json!({}))["error"].is_string());
}
