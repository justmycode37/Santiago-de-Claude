//! What the vehicles of a followed journey do to it, whoever says so: the engine, the place of the one they are in, or another one that they got on.
use super::laid_tests::{journey as plan, quay, ride, stop, told, words};
use super::pb::{Held, Journey, Kind, Line, RefreshRequest, RefreshResponse, RideLeg, Trip};
use crate::follow::tests::App;
use crate::geo::Place;
use crate::own;
use base64::{engine::general_purpose::STANDARD, Engine};
use prost::Message;
use serde_json::{json, Value};

/// So many metres along the street of the stops.
fn at(m: f64) -> [f64; 2] {
    [47., 8.5 + m / 75_800.]
}
/// The 12 by three stops, 600 m and a minute apart. Each vehicle has its own numbers for them, from `seq` on.
fn of_12(id: &str, seq: u32, dep: u32) -> RideLeg {
    let call = |k: u32, s: &str| {
        let t = dep + 60 * k;
        stop(seq + k, quay(s, "1", 600. * f64::from(k)), if k > 0 { t } else { 0 }, if k < 2 { t } else { 0 })
    };
    let line = Some(Line { name: "12".into(), category: "B".into(), mode: 3 });
    RideLeg { line, ..ride(id, &[call(0, "a"), call(1, "b"), call(2, "c")]) }
}
/// With the 12 at 1600, and on with the 20.
fn journey() -> Journey {
    let on = ride("on", &[stop(1, quay("c", "2", 1200.), 0, 2020), stop(2, quay("e", "1", 5000.), 2500, 0)]);
    plan(1600, 2500, vec![Kind::Ride(of_12("plan", 1, 1600)), Kind::Ride(on)])
}
fn trip_of(r: &RideLeg, late: u32) -> Trip {
    let mut calls: Vec<_> = r.calls().cloned().collect();
    for c in &mut calls {
        (c.arr, c.dep) = (c.arr.map(|t| t + late), c.dep.map(|t| t + late));
    }
    let (trip_id, service_date) = (r.trip_id.clone(), r.service_date.clone());
    Trip { trip_id, service_date, line: r.line.clone(), calls, ..Default::default() }
}
fn answer(trips: &[Trip]) -> String {
    let trips = trips.iter().map(Message::encode_to_vec).collect();
    words(&RefreshResponse { trips, said: vec![], realtime: true })
}
struct Goes {
    app: App,
    s: i64,
    /// What was asked for and has no answer yet.
    hear: Value,
}
impl Goes {
    fn new() -> Self {
        let mut trip = told(&journey());
        trip["vias"] = json!([]);
        Self { app: App::on(json!([]), trip), s: 0, hear: Value::Null }
    }
    fn heard(&mut self, out: Value) -> Value {
        if !out["hear"].is_null() {
            self.hear = out["hear"].clone();
        }
        out
    }
    fn did(&mut self, did: Value) -> Value {
        let out = self.app.did(self.s * 1000, did);
        self.heard(out)
    }
    /// The engine answers the last question with these.
    fn answered(&mut self, trips: &[Trip]) -> Value {
        let id = self.hear["id"].clone();
        self.did(json!({"heard":{"id":id,"answer":answer(trips)}}))
    }
    fn fix(&mut self, s: i64, m: f64) -> Value {
        self.s = s;
        let out = self.app.at(s * 1000, at(m));
        self.heard(out)
    }
    /// They wait at the stop, and go with a 12 that is not theirs, at 1000. What is said as it takes the place of the planned one.
    fn on_another(&mut self) -> Value {
        let other = of_12("other", 11, 1000);
        (900..1000).step_by(10).for_each(|s| drop(self.fix(s, 0.)));
        let calls: Vec<_> = (0..3)
            .map(|k| {
                json!({"seq":11 + k,"station":format!("st:{}", ["a", "b", "c"][k]),"ll":[at(600. * k as f64)[1], 47],
                "arr":1000 + 60 * k,"dep":1000 + 60 * k})
            })
            .collect();
        let known = json!({"trips":[{"key":"other|d","line":"3|B|12","calls":calls}]}).to_string();
        for s in (1000..1120).step_by(4) {
            let mut out = self.fix(s, (s - 1000) as f64 * 10.);
            if !out["look"].is_null() {
                let words = super::known(&known, vec![trip_of(&other, 0).encode_to_vec()]);
                out = self.did(json!({"trips":{"id":out["look"]["id"],"answer":words}}));
            }
            if !out["onto"].is_null() {
                return out;
            }
        }
        panic!("it is not noticed");
    }
}
/// The journey, where the reply has another one than before.
fn shown(out: &Value) -> Option<Journey> {
    let words = out["show"]["trip"]["shown"]["journey"].as_str()?;
    Some(Journey::decode(&*STANDARD.decode(words).unwrap()).unwrap())
}
fn vehicle(out: &Value) -> Option<(String, u32)> {
    let j = shown(out)?;
    let r = j.legs[0].ride()?;
    Some((r.trip_id.clone(), r.to.as_ref()?.arr?))
}
fn is(id: &str, arr: u32) -> Option<(String, u32)> {
    Some((id.into(), arr))
}

/// One step tells of it, with all that the journey is then: and a better way on from there is looked for and offered, as with any other vehicle.
#[test]
fn the_ride_goes_on_with_the_vehicle_they_are_in() {
    let mut it = Goes::new();
    let out = it.on_another();
    assert_eq!(out["onto"], json!({"step":0,"which":"earlier"}));
    assert_eq!(vehicle(&out), is("other", 1120));
    assert_eq!(out["show"]["track"]["i"], 0);
    let plan = &out["plan"];
    assert_eq!((&plan["key"], &plan["taking"]), (&json!("other|d"), &json!(false)));
    let way = json!({"arrival":1_900_000,"exit":13}).to_string();
    let out = it.did(json!({"way":{"id":plan["id"],"way":way}}));
    assert_eq!((&out["show"]["offer"]["kind"], &out["show"]["offer"]["later"]), (&json!("taken"), &json!(-10)));
    assert_eq!((vehicle(&out), &out["onto"]), (None, &Value::Null), "it is told once");
}

/// An answer that was asked for with the planned one is none for the vehicle they are in: the engine is asked again at once.
#[test]
fn what_was_asked_of_the_planned_one_is_not_for_the_other() {
    let mut it = Goes::new();
    it.fix(890, 0.);
    let before = it.hear.take();
    assert!(before["id"].is_number());
    it.on_another();
    let after = it.hear.clone();
    assert_ne!(after["id"], before["id"]);
    let late = trip_of(&of_12("plan", 1, 1600), 300);
    let out = it.did(json!({"heard":{"id":before["id"],"answer":answer(&[late])}}));
    assert_eq!(vehicle(&out), None);
    let out = it.answered(&[trip_of(&of_12("other", 11, 1000), 30)]);
    assert_eq!(vehicle(&out), is("other", 1150));
}

/// An answer is read once, and what it says is there from then on.
#[test]
fn live_times_are_shown_with_the_answer_that_has_them() {
    let mut it = Goes::new();
    let first = it.fix(1000, 0.);
    assert_eq!(vehicle(&first), is("plan", 1720));
    assert_eq!(vehicle(&it.fix(1001, 0.)), None, "nothing new");
    let out = it.answered(&[trip_of(&of_12("plan", 1, 1600), 120)]);
    assert_eq!(vehicle(&out), is("plan", 1840));
    assert_eq!(out["show"]["trip"]["steps"][0]["t0"], 1720.);
    assert_eq!((&first["show"]["checked"], &out["show"]["checked"]), (&Value::Null, &json!(1_000_000.)));
    assert_eq!(vehicle(&it.answered(&[trip_of(&of_12("plan", 1, 1600), 240)])), None, "nobody waits for that");
    assert_eq!(vehicle(&it.fix(1002, 0.)), None);
}

/// A feed may leave out a vehicle whose last live times still stand: then not all of it is of now.
#[test]
fn an_answer_without_a_vehicle_that_had_live_times_checks_nothing() {
    let mut it = Goes::new();
    it.fix(1000, 0.);
    let mut late = trip_of(&of_12("plan", 1, 1600), 120);
    late.calls[2].live = true;
    it.answered(&[late]);
    it.fix(1031, 0.);
    assert_eq!(it.answered(&[])["show"]["checked"], 1_000_000.);
    it.fix(1062, 0.);
    assert_eq!(it.answered(&[trip_of(&of_12("plan", 1, 1600), 120)])["show"]["checked"], 1_062_000.);
}

/// The next ride goes before they can be there. Once they are past that, it is no news.
#[test]
fn a_ride_out_of_reach_is_said() {
    let mut it = Goes::new();
    it.fix(1000, 0.);
    assert_eq!(it.answered(&[])["show"]["trip"]["lost"], Value::Null);
    it.fix(1031, 0.);
    let out = it.answered(&[trip_of(&of_12("plan", 1, 1600), 600)]);
    assert!(out["show"]["trip"]["lost"].is_number(), "{}", out["show"]["trip"]);
}

/// The clock is put right by an hour: what was heard a moment ago is not old by that.
#[test]
fn what_was_heard_moves_with_the_clock() {
    let mut it = Goes::new();
    it.fix(1000, 0.);
    it.answered(&[trip_of(&of_12("plan", 1, 1600), 60)]);
    it.app.offset = 3_600_000;
    let out = it.fix(1001 + 3600, 0.);
    assert!(shown(&out).is_some());
    let q = STANDARD.decode(it.fix(1060 + 3600, 0.)["hear"]["question"].as_str().unwrap()).unwrap();
    let Some(Held::Ride(r)) = &RefreshRequest::decode(&*q).unwrap().journeys[0].legs[0].kind else { panic!() };
    assert_eq!((r.last_dep, r.last_at), (Some(1660), Some(4600)));
}

/// The one they are in says when it comes where, until the place of the phone counts no more.
#[test]
fn the_place_of_their_vehicle_makes_its_times_until_it_is_forgotten() {
    let mut it = Goes::new();
    let id = 99_000 + it.app.q["id"].as_u64().unwrap() as u32;
    let track = |op: &str, s: i64, mut q: Value| {
        (q["tracker"], q["op"], q["engine"], q["device"]) = (json!(id), json!(op), json!(s), json!(s));
        own::answer(&json!({ "track": q }).to_string()).unwrap()
    };
    let hops = [0, 1].map(|k| {
        let (a, b) = (at(600. * k as f64), at(600. * (k + 1) as f64));
        let path = crate::geo::encode(&[a, b].map(|p| Place { lat: p[0], lon: p[1] }));
        json!({"from":a,"to":b,"dep":1600 + 60 * k,"arr":1660 + 60 * k,"seq":k + 2,"mode":"tram","way":{"path":path}})
    });
    let plan = json!({"id":"plan|d","hops":hops,"length":40,"isSure":true,"from":1,"to":3});
    track("plan", 1600, json!({ "plan": plan }));
    it.app.q["own"] = json!(id);
    it.fix(1600, 0.);
    it.answered(&[trip_of(&of_12("plan", 1, 1600), 0)]);
    // (it leaves at 1690, and is a minute and a half late)
    let mut last = None;
    for s in 1620..1760 {
        let speed = ((s - 1690) as f64).clamp(0., 10.);
        let m = (1690..=s).map(|t| ((t - 1690) as f64).min(10.)).sum::<f64>();
        let fix = json!({"at":at(m),"accuracy":6,"t":s,"speed":speed,"course":90});
        track("fix", s, json!({"dot":at(m),"fix":fix}));
        last = vehicle(&it.fix(s, m)).or(last);
    }
    let (_, arr) = last.unwrap();
    assert!((1800..1900).contains(&arr), "{arr}");
    track("forget", 1760, json!({}));
    it.s = 1760;
    assert_eq!(vehicle(&it.did(json!({"forget":{"switched":false}}))), is("plan", 1720), "at once");
}
