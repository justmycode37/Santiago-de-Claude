use kante_sight::door::Door;
use serde_json::{json, Value};

fn ask(d: &mut Door, op: &str, q: Value) -> Value {
    d.ask(op, &serde_json::to_vec(&q).unwrap()).unwrap()
}

#[test]
fn a_reset_cannot_give_an_old_read_to_a_new_vehicle() {
    let d = &mut Door::default();
    ask(
        d,
        "departures",
        json!({"departures":[{"line":"10","destination":"Rüti"},{"line":"9","destination":"Wabern"}],"wanted":0}),
    );
    let frame = |at: f64| json!({"at":at,"dets":[{"box":[0,0,1,1],"score":1}]});
    let read = |at: f64| json!({"at":1.2,"capturedAt":at,"texts":[["10 Rüti",1,0.1,0.1,0.5,0.1]]});
    ask(d, "frame", frame(1.0));
    assert_eq!(ask(d, "words", read(1.0))["tracks"][0]["answer"]["shows"], "wanted");
    ask(d, "reset", json!({}));
    ask(d, "frame", frame(1.1));
    assert_eq!(ask(d, "words", read(1.0))["tracks"][0]["reason"], "no_read");
    assert_eq!(ask(d, "words", read(1.1))["tracks"][0]["answer"]["shows"], "wanted");
}
mod common;
use common::{list, num, str};

/// A replacement taking over a label, a late picture after a crossing, two looks counted twice,
/// a changed board retaining a departed service, or targeting a known box before an unread one.
#[test]
fn recorded_vehicles_keep_only_their_own_evidence() {
    let runs = common::json("shared/ar-cases/vehicle-replays.json");
    assert!(list(&runs).len() >= 45);
    for (n, run) in list(&runs).iter().enumerate() {
        let d = &mut Door::default();
        let ride = &run["ride"];
        let mut dets = Value::Null;
        let mut last = f64::NEG_INFINITY;
        let mut complete_until = f64::NEG_INFINITY;
        let board = |b: &Value| {
            let mut rows = vec![ride.clone()];
            let mut runs = vec![];
            for e in list(&b["entries"]) {
                if e["cancelled"] != true {
                    let mut row = e.clone();
                    row["destination"] = e["headsign"].clone();
                    rows.push(row);
                    runs.push(json!({
                        "planned": e["tripId"] == ride["tripId"] && e["serviceDate"] == ride["serviceDate"],
                        "pickup": e["pickup"] != false, "departs": !e["dep"].is_null(), "servesTo":e["servesTo"],
                    }));
                }
            }
            json!({"departures":rows,"wanted":0,"before":list(&ride["stopsBefore"]),"at":num(&b["at"]),
                "boarding":{"at":b["at"],"complete":b["complete"]==true,"runs":runs}})
        };
        let mut view = ask(d, "departures", board(&Value::Null));
        for (i, s) in list(&run["steps"]).iter().enumerate() {
            let at = num(&s["at"]);
            let where_ = format!("scenario {n} step {i} at {at}");
            match str(&s["op"]) {
                "board" => {
                    let b = &s["board"];
                    complete_until = if b["complete"] == true { at + 40.0 } else { f64::NEG_INFINITY };
                    view = ask(d, "departures", board(b));
                }
                "detections" => {
                    if at > last {
                        dets = s["dets"].clone();
                        last = at;
                    }
                    view = ask(d, "frame", s.clone());
                }
                "words" => {
                    let texts: Vec<_> = list(&s["texts"])
                        .iter()
                        .map(|t| {
                            let b = &t["box"];
                            json!([t["text"], t["score"], b[0], b[1], b[2], b[3]])
                        })
                        .collect();
                    view = ask(
                        d,
                        "words",
                        json!({"at":at,"capturedAt":s["capturedAt"],"texts":texts,"remember":at<=complete_until}),
                    );
                }
                "target" => {
                    let target = ask(d, "target", json!({"at":at,"road":true}));
                    let b = target["index"].as_u64().map(|j| &dets[j as usize]["box"]).unwrap_or(&Value::Null);
                    assert_eq!(b, &s["target"], "{where_}");
                }
                _ => {}
            }
            let labels = ask(d, "labels", json!({"at":at}));
            assert_eq!(list(&labels["tracks"]).len(), list(&s["labels"]).len(), "{where_}");
            for (actual, expected) in list(&labels["tracks"]).iter().zip(list(&s["labels"])) {
                assert_eq!(actual["kind"], expected["kind"], "{where_} {actual}");
                assert_eq!(actual["reason"], expected["reason"], "{where_} {actual}");
            }
            let shown = if at <= num(&view["visibleUntil"]) { list(&view["tracks"]) } else { &[] };
            assert_eq!(shown.len(), list(&s["labels"]).len(), "{where_}");
            for (t, l) in shown.iter().zip(list(&s["labels"])) {
                assert_eq!(t["id"], l["track"], "{where_}");
                assert_eq!(dets[num(&t["index"]) as usize]["box"], l["box"], "{where_}");
                let why = str(&l["reason"]);
                if why == "expired" {
                    assert!(t["reason"] == "expired" || num(&t["until"]) < at, "{where_} {t}");
                } else if l["kind"] == "none" && why != "one_frame_only" {
                    assert_eq!(t["reason"], why, "{where_} {t}");
                } else {
                    let shows = &t["answer"]["shows"];
                    assert!(num(&t["until"]) >= at, "{where_} {t}");
                    if l["kind"] == "green" || why == "multiple_matching_vehicles" {
                        assert_eq!(shows, "wanted", "{where_}");
                    }
                    if l["kind"] == "red" || why == "one_frame_only" {
                        assert!(shows == "other" || shows == "outOfService", "{where_}");
                        assert_eq!(num(&t["frames"]) >= 2.0, l["kind"] == "red", "{where_}");
                    }
                }
            }
        }
    }
}

/// A detector result from the past must not move a current label, and a long blind interval
/// cannot be interpolated even when both end boxes are identical.
#[test]
fn no_ocr_across_a_gap_or_outside_the_capture_window() {
    let d = &mut Door::default();
    ask(
        d,
        "departures",
        json!({"departures":[{"line":"10","destination":"Rüti"},{"line":"9","destination":"Wabern"}],"wanted":0}),
    );
    let frame = |at: f64| json!({"at":at,"dets":[{"box":[0,0,1,1],"score":1}]});
    for at in 0..=5 {
        ask(d, "frame", frame(f64::from(at)));
    }
    let old = ask(d, "frame", json!({"at":4.5,"dets":[]}));
    assert_eq!(old["tracks"][0]["id"], 1);
    for at in [0.0, 4.5, 5.1] {
        let read = ask(d, "words", json!({"at":5,"capturedAt":at,"texts":[["10 Rüti",1,0.1,0.1,0.5,0.1]]}));
        assert_eq!(read["tracks"][0]["reason"], "no_read", "{at}");
    }
}

/// The same place after a gap may be a different bus, even without an intervening empty frame.
#[test]
fn a_lost_vehicle_has_no_successor() {
    let d = &mut Door::default();
    for (at, id) in [(0.0, 1), (1.2, 1), (2.41, 2)] {
        let view = ask(d, "frame", json!({"at":at,"dets":[{"box":[0,0,1,1],"score":1}]}));
        assert_eq!(view["tracks"][0]["id"], id);
    }
}

/// An expired display must not fight a new reading, even while the detector kept seeing the box.
#[test]
fn expiry_releases_the_old_display() {
    let d = &mut Door::default();
    ask(
        d,
        "departures",
        json!({"departures":[{"line":"10","destination":"Rüti"},{"line":"9","destination":"Wabern"}],"wanted":0}),
    );
    let words =
        |at: u32, name: &str| json!({"at":at,"capturedAt":at,"remember":true,"texts":[[name,1,0.1,0.1,0.5,0.1]]});
    for at in 0..=21 {
        let v = ask(d, "frame", json!({"at":at,"dets":[{"box":[0,0,1,1],"score":1}]}));
        if at == 0 {
            ask(d, "words", words(at, "10 Rüti"));
        } else if at <= 20 {
            assert_eq!(v["tracks"][0]["answer"]["shows"], "wanted");
        }
    }
    assert_eq!(ask(d, "words", words(21, "9 Wabern"))["tracks"][0]["answer"]["shows"], "other");
}

/// A labelled pass in the benchmark counts each picture once, and stale evidence never wins.
#[test]
fn benchmark_does_not_double_count_or_use_stale_pictures() {
    let d = &mut Door::default();
    ask(d, "departures", json!({"departures":[{"line":"10","destination":"Rüti"}],"wanted":0}));
    let pic = |at: f64| json!({"at":at,"seen":{"texts":[["10 Rüti",1,0.1,0.1,0.5,0.1]],"quality":1}});
    for (times, now, expected) in
        [([0.0, 0.0, 1.0], 1.0, false), ([0.0, 0.5, 1.0], 1.0, true), ([0.0, 0.5, 1.0], 1.9, false)]
    {
        let result = ask(d, "consensus", json!({"at":now,"pictures":times.map(pic)}));
        assert_eq!(result["answer"]["shows"] == "wanted", expected);
    }
}

/// Two equally likely successors, far enough apart that the crossing rule cannot save us.
#[test]
fn neither_rival_inherits_the_label() {
    let d = &mut Door::default();
    ask(
        d,
        "departures",
        json!({"departures":[{"line":"10","destination":"Rüti"},{"line":"9","destination":"Wabern"}],"wanted":0}),
    );
    let det = |x: f64| json!({"box":[x,0.3,0.3,0.4],"score":1});
    ask(d, "frame", json!({"at":0,"dets":[det(0.3)]}));
    let v = ask(d, "words", json!({"at":0,"capturedAt":0,"texts":[["10 Rüti",1,0.32,0.33,0.2,0.04]]}));
    assert_eq!(v["tracks"][0]["answer"]["shows"], "wanted");
    let split = ask(d, "frame", json!({"at":0.3,"dets":[det(0.21),det(0.39)]}));
    for t in list(&split["tracks"]) {
        assert_eq!(t["reason"], "no_read");
    }
}

/// Same-frame OCR would be discarded for both overlapping boxes. A later picture can still be read.
#[test]
fn a_contested_crop_must_not_starve_a_readable_vehicle() {
    let d = &mut Door::default();
    let det = |x: f64, w: f64| json!({"box":[x,0.1,w,0.5],"score":1});
    ask(d, "frame", json!({"at":1,"dets":[det(0.0,0.5),det(0.1,0.5)]}));
    assert_eq!(ask(d, "target", json!({"at":1,"road":false}))["index"], Value::Null);
    assert_eq!(ask(d, "target", json!({"at":1.1,"road":false}))["index"], 0);
    ask(d, "frame", json!({"at":1.2,"dets":[det(0.0,0.5),det(0.1,0.5),det(0.7,0.2)]}));
    assert_eq!(ask(d, "target", json!({"at":1.2,"road":false}))["index"], 2);
    assert_eq!(ask(d, "target", json!({"at":1.2,"road":true}))["index"], 0);
}

/// A crop cannot lend its text to a neighbouring vehicle, even if the reader returned text there.
#[test]
fn a_crop_reads_one_box_and_schedules_the_other() {
    let d = &mut Door::default();
    ask(
        d,
        "departures",
        json!({"departures":[{"line":"10","destination":"Ostermundigen, Rüti"},{"line":"9","destination":"Wabern, Tram-Endstation"}],"wanted":0}),
    );
    let boxes = json!([{"box":[0.1,0.1,0.6,0.55],"score":0.92},{"box":[0.71,0.1,0.28,0.6],"score":0.87}]);
    ask(d, "frame", json!({"at":0.1,"dets":boxes,"raw":true}));
    let target = json!({"at":0.1,"road":false});
    assert_eq!(ask(d, "target", target.clone())["index"], 0);
    let texts = json!([["10 Rüti", 0.98, 0.2, 0.15, 0.29, 0.05], ["9 Wabern", 0.98, 0.75, 0.13, 0.2, 0.08]]);
    let v = ask(d, "words", json!({"at":0.1,"capturedAt":0.1,"texts":texts,"region":[0,0,0.7,1],"remember":true}));
    assert_eq!(v["tracks"][0]["answer"]["shows"], "wanted");
    assert_eq!(v["tracks"][1]["reason"], "no_read");
    assert_eq!(ask(d, "target", target)["index"], 1);
}

/// A clear line number and a weaker matching destination make two pictures. Refreshing or
/// reordering the very same board must not lose the second vote or keep the old row index.
#[test]
fn a_weaker_agreeing_picture_survives_board_refresh() {
    let d = &mut Door::default();
    let ride = json!({"line":"10","destination":"Rüti"});
    let nine = json!({"line":"9","destination":"Wabern, Tram-Endstation"});
    let other = json!({"line":"7","destination":"Ostring"});
    let rows = json!([ride, nine, other]);
    let board = |at: f64, departures: Value| json!({"at":at,"departures":departures,"wanted":0});
    ask(d, "departures", board(0.0, rows.clone()));
    let frame = |at: f64, score: f64| json!({"at":at,"dets":[{"box":[0,0.1,0.5,0.1],"score":score}]});
    let read = |at: f64, score: f64, name: &str| json!({"at":at,"capturedAt":at,"remember":true,"texts":[[name,score,0.05,0.1,0.1,0.02]]});
    ask(d, "frame", frame(0.0, 0.7));
    let first = ask(d, "words", read(0.0, 0.7, "9 Wabern"));
    assert_eq!(first["tracks"][0]["frames"], 1);
    ask(d, "frame", frame(0.5, 0.3));
    let vote = ask(d, "words", read(0.5, 0.3, "Wabern"));
    assert_eq!(vote["tracks"][0]["until"], 20.5);
    let refreshed = ask(d, "departures", board(0.6, rows));
    let reordered = ask(d, "departures", board(0.7, json!([ride, other, nine])));
    for (v, row) in [(&vote, 1), (&refreshed, 1), (&reordered, 2)] {
        let t = &v["tracks"][0];
        assert_eq!(t["frames"], 2, "{vote} -> {refreshed} -> {reordered}");
        assert_eq!(t["answer"]["shows"], "other");
        assert_eq!(t["answer"]["sure"], first["tracks"][0]["answer"]["sure"]);
        assert_eq!(t["answer"]["departures"], json!([[row]]));
        assert_eq!(t["until"], vote["tracks"][0]["until"]);
    }
    let removed = ask(d, "departures", board(0.8, json!([ride, other])));
    assert_eq!(removed["tracks"][0]["reason"], "no_read");
    let restored = ask(d, "departures", board(0.9, json!([ride, other, nine])));
    assert_eq!(restored["tracks"][0]["reason"], "no_read");
    ask(d, "frame", frame(1.0, 0.7));
    assert_eq!(ask(d, "words", read(1.0, 0.7, "9 Wabern"))["tracks"][0]["frames"], 1);
    // Outside the two-second vote, one weak read cannot revive the old picture.
    ask(d, "frame", frame(2.0, 0.7));
    ask(d, "frame", frame(3.1, 0.3));
    let late = ask(d, "words", read(3.1, 0.3, "Wabern"));
    assert_eq!(late["tracks"][0]["reason"], "insufficient_temporal_evidence");
}
