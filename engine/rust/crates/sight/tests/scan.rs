//! Replay the same camera questions as ScanSession and stopvision, with time supplied by the caller.
use kante_sight::door::Door;
use serde_json::{json, Value};

fn ask(op: &str, q: &Value) -> Value {
    Door::default().ask(op, &serde_json::to_vec(q).unwrap()).unwrap()
}

#[test]
fn geographic_lead_is_independent_of_the_sign_and_previous_leader() {
    let candidate =
        |distance| json!({"distance":distance,"edges":[[7.,47.001]],"ocrNamed":false,"lines":0,"relative":0.});
    let mut q = json!({"view":{"position":[7.,47.],"accuracy":10,"heading":355,"headingAccuracy":4,"fov":60,"still":false},
        "candidates":[candidate(10),candidate(20)],"previous":1});
    let top = &ask("rank", &q)["ranked"][0];
    assert_eq!(top["index"], 1);
    assert_eq!(top["aheadEdge"], 0);
    assert_eq!(top["geoTop"], false);
    q["candidates"][1]["distance"] = json!(100);
    assert_eq!(ask("rank", &q)["ranked"][0]["index"], 0);
    q["candidates"][1]["ocr"] = json!(0.92);
    q["candidates"][1]["ocrAge"] = json!(11.9);
    q["candidates"][1]["ocrNamed"] = json!(true);
    assert_eq!(ask("rank", &q)["ranked"][0]["index"], 1);
    q["candidates"][1]["ocrAge"] = json!(12);
    assert_eq!(ask("rank", &q)["ranked"][0]["index"], 0);
    q["view"]["still"] = json!(true);
    let top = &ask("rank", &q)["ranked"][0];
    assert_eq!(top["index"], 1);
    assert!(top["ahead"].is_null());
}

#[test]
fn fresh_sign_precedes_photos_and_label_precedes_destination() {
    let mut q = json!({"view":{"position":[7.,47.],"heading":0,"headingAccuracy":5,"fov":60,"still":false},
        "edges":[[7.,47.001],[7.,46.999]], "label":{"index":1,"age":19,"maybe":false},
        "destination":{"index":0,"age":10,"maybe":true},"sureAge":11,"photoAge":5,"streak":3,"geoTop":true});
    let answer = ask("inspect", &q);
    assert_eq!(answer["how"], "sign");
    assert_eq!(answer["edge"]["why"], "platformRead");
    q["label"]["age"] = json!(20);
    q["sureAge"] = json!(12);
    let answer = ask("inspect", &q);
    assert_eq!(answer["how"], "photo");
    assert_eq!(answer["edge"]["why"], "destinationRead");
    q["destination"]["age"] = json!(20);
    q["photoAge"] = json!(6);
    let answer = ask("inspect", &q);
    assert!(answer["how"].is_null());
    assert_eq!(answer["edge"], json!({"index":0,"why":"onlySide","maybe":true}));
    q["view"]["headingAccuracy"] = json!(31);
    assert!(ask("inspect", &q)["edge"].is_null());
}

#[test]
fn street_level_opposing_kerbs_and_ambiguous_pairs() {
    let mut q = json!({"position":[7.00009,47.],"accuracy":3,"road":true,
        "edges":[{"ll":[7.0001,47.],"bearing":0},{"ll":[6.9999,47.],"bearing":180}]});
    let answer = ask("standing", &q);
    assert_eq!(answer["index"], 0);
    assert_eq!(answer["maybe"], false);
    q["accuracy"] = json!(10);
    assert_eq!(ask("standing", &q)["unsure"], true);
    q["heading"] = json!(270);
    q["seen"] = json!(1);
    let answer = ask("standing", &q);
    assert_eq!(answer["index"], 0);
    assert_eq!(answer["across"], true);
    q["edges"][1]["level"] = json!(-1);
    assert!(ask("standing", &q).is_null());
    q["edges"][1]["level"] = json!(0);
    let duplicate = q["edges"][1].clone();
    q["edges"].as_array_mut().unwrap().push(duplicate);
    assert!(ask("standing", &q).is_null());
}

#[test]
fn only_unique_photo_references_can_extend_a_live_streak() {
    let shared = json!({"id":"both","similarity":0.98,"provenance":"wd"});
    let mut q = json!({"still":false,"heading":1,"albums":[
        {"streak":2,"photos":[shared,{"id":"own","similarity":0.7,"provenance":"geo","heading":359}]},
        {"streak":1,"photos":[shared,{"id":"other","similarity":0.62,"provenance":"wd"}]}]});
    let result = ask("photos", &q);
    let best = &result["matches"][0];
    assert_eq!(best["photo"], 1);
    assert_eq!(best["streak"], 3);
    assert_eq!(result["matches"][1]["streak"], 0);
    q["still"] = json!(true);
    assert_eq!(ask("photos", &q)["matches"][0]["streak"], 0);
    q["still"] = json!(false);
    q["albums"].as_array_mut().unwrap().pop();
    assert_eq!(ask("photos", &q)["matches"][0]["streak"], 0);
}

#[test]
fn route_prefers_label_then_unambiguous_departure_bearing() {
    let mut q = json!({"line":"9","destination":"Wankdorf Bahnhof","keys":["A","B"],"bearings":[10,90],
        "runs":[{"line":"9","destination":"Wabern","key":"A"},
        {"line":"9","destination":"Bern, Wankdorf Bahnhof","key":"B","bearing":355}]});
    assert_eq!(ask("route", &q), json!({"run":1,"edge":1}));
    q["runs"][1]["key"] = json!("");
    assert_eq!(ask("route", &q)["edge"], 0);
    q["bearings"][1] = json!(55);
    assert!(ask("route", &q)["edge"].is_null());
    q["destination"] = Value::Null;
    assert_eq!(ask("route", &q)["run"], 0);
}

#[test]
fn lookalike_cannot_confirm_a_through_service() {
    let ride = json!({"line":"10","destination":"Rüti"});
    let mut q = json!({"wanted":0,"departures":[ride,ride,ride],"boarding":{"at":0,"complete":true,
        "runs":[{"planned":true,"pickup":true,"departs":true},
                {"planned":false,"pickup":true,"departs":true,"servesTo":true}]}});
    assert_eq!(ask("departures", &q)["canBoard"], true);
    q["boarding"]["through"] = json!(true);
    assert_eq!(ask("departures", &q)["canBoard"], false);
    q["boarding"]["runs"].as_array_mut().unwrap().pop();
    assert_eq!(ask("departures", &q)["canBoard"], false);
}

#[test]
fn a_weak_frame_does_not_extend_a_clear_name_or_replace_an_explicit_post() {
    let mut door = Door::default();
    let mut ask = |q: Value| door.ask("accumulate", &serde_json::to_vec(&q).unwrap()).unwrap();
    let frame = |at, sure| {
        json!({"at":at,"still":false,"name":{"id":"A","score":if sure {0.95} else {0.75}},
        "sure":sure,"edge":{"maybe":!sure}})
    };
    let clear = ask(frame(10., true));
    assert_eq!(clear["target"], "A");
    assert_eq!(clear["acceptEdge"], true);
    let weak = ask(frame(21.9, false));
    assert_eq!(weak["updates"], clear["updates"]);
    assert_eq!(weak["acceptEdge"], false);
    assert_eq!(ask(frame(20., true)), json!({"stale":true}));
    let next = ask(frame(22., false));
    assert_eq!(next["updates"][0]["read"], json!({"score":0.75,"at":22.,"named":true,"sure":false}));
    assert_eq!(next["acceptEdge"], false);
    assert_eq!(ask(frame(30., false))["acceptEdge"], true);
    let mut conflict = frame(31., true);
    conflict["conflict"] = json!(true);
    assert!(ask(conflict)["target"].is_null());
}

#[test]
fn sign_choices_keep_fresh_stops_in_order_and_revoke_ambiguous_recognition() {
    let mut door = Door::default();
    let frame = |at: f64, ids: &[usize], earlier: Vec<String>| {
        json!({"at":at,"still":false,"sure":false,"likely":"1","earlier":earlier,
               "others":ids.iter().map(|i| json!({"id":i.to_string(),"score":0.77})).collect::<Vec<_>>()})
    };
    let mut ask = |q: Value| door.ask("accumulate", &serde_json::to_vec(&q).unwrap()).unwrap();
    ask(json!({"at":0,"still":false,"sure":true,"name":{"id":"1","score":0.94}}));
    let old = ask(frame(1., &[1, 2, 3, 4, 5, 6, 7, 8, 9], vec![]));
    assert_eq!(old["updates"][0]["read"], json!({"score":0.94,"at":0.,"named":false,"sure":false}));
    assert!(old["target"].is_null());
    assert_eq!(old["candidates"].as_array().unwrap().len(), 8);
    let read = ask(frame(2., &[10, 11, 12, 13, 14, 15, 2], (1..=8).map(|i| i.to_string()).collect()));
    assert_eq!(read["candidates"], json!(["10", "11", "12", "13", "14", "15", "2", "1", "3", "4", "5", "6"]));
    let later = ask(frame(12., &[4], vec!["1".into(), "3".into()]));
    assert_eq!(later["candidates"], json!(["4", "3"]));
    door.ask("clearSigns", b"{}").unwrap();
    let cleared = door.ask("accumulate", &serde_json::to_vec(&frame(0., &[9], vec!["3".into()])).unwrap()).unwrap();
    assert_eq!(cleared["candidates"], json!(["9"]));
}

#[test]
fn indoor_queue_and_repeat_gate_are_bounded_and_repeats_do_not_refresh() {
    assert_eq!(ask("pendingSigns", &json!({"now":150.,"times":[29,30,31,32,151]}))["keep"], json!([1, 2, 3]));
    assert_eq!(ask("pendingSigns", &json!({"now":150.,"times":[30,31,32,33,34,35]}))["keep"], json!([1, 2, 3, 4, 5]));
    let mut seen = json!({});
    for (at, repeat) in [(1., false), (16., true), (16.01, false), (28., true)] {
        let answer = ask("repeatSign", &json!({"key":"gleis 4","at":at,"now":at,"seen":seen}));
        assert_eq!(answer["repeated"], repeat);
        seen = answer["seen"].clone();
    }
    let delayed = ask("repeatSign", &json!({"key":"gleis 4","at":10.,"now":29.,"seen":seen}));
    assert_eq!(delayed["repeated"], true);
}

#[test]
fn a_single_reference_can_suggest_but_cannot_establish_recognition() {
    let mut q = json!({"still":false,"albums":[{"photos":[{"id":"a","similarity":0.8,"provenance":"wd"}],
        "suggested":1,"streak":2}]});
    let one = ask("photos", &q);
    assert_eq!(one["suggestion"]["show"], false);
    assert_eq!(one["suggestion"]["streak"], 2);
    assert_eq!(one["matches"][0]["streak"], 0);
    q["albums"][0]["suggested"] = json!(2);
    assert_eq!(ask("photos", &q)["suggestion"]["show"], true);
    q["still"] = json!(true);
    assert_eq!(ask("photos", &q)["suggestion"]["streak"], 0);
}

#[test]
fn only_current_live_signs_enter_an_indoor_session() {
    let mut q = json!({"live":true,"still":false,"vehicles":false,"age":8.});
    assert_eq!(ask("cameraSign", &q)["accept"], true);
    for (field, bad) in [
        ("still", json!(true)),
        ("vehicles", json!(true)),
        ("live", json!(false)),
        ("age", json!(8.001)),
        ("age", json!(-0.1)),
    ] {
        let old = q[field].take();
        q[field] = bad;
        assert_eq!(ask("cameraSign", &q)["accept"], false);
        q[field] = old;
    }
}

#[test]
fn old_signs_wait_for_a_nearby_fresh_fix_and_cannot_cross_an_away_fix() {
    let mut q = json!({"now":150.,"times":[29,30,75,150,151],"fix":{"at":120.,"accuracy":40.,"outside":10.}});
    let answer = ask("pendingSigns", &q);
    assert_eq!(answer["take"], json!([1, 2, 3]));
    assert_eq!(answer["weight"], 0.6);
    for (field, bad) in [
        ("at", json!(119.9)),
        ("at", json!(151.)),
        ("accuracy", json!(40.01)),
        ("accuracy", Value::Null),
        ("accuracy", json!(-1.)),
        ("outside", json!(10.01)),
        ("outside", Value::Null),
    ] {
        let old = q["fix"][field].take();
        q["fix"][field] = bad;
        assert_eq!(ask("pendingSigns", &q)["take"], json!([]));
        q["fix"][field] = old;
    }
    q["fix"]["outside"] = json!(100.);
    let far = ask("pendingSigns", &q);
    assert_eq!(far["far"], 120.);
    assert_eq!(far["keep"], json!([3]));
    q["far"] = far["far"].clone();
    q["fix"] = json!({"at":150.,"accuracy":5.,"outside":0.});
    assert_eq!(ask("pendingSigns", &q)["take"], json!([3]));
    q["far"] = Value::Null;
    assert_eq!(ask("pendingSigns", &q)["take"], json!([2, 3]));
}
