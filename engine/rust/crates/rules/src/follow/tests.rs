use super::*;
use std::sync::atomic::{AtomicU32, Ordering};

/// An app that does as it is told, on a device whose clock is that of the journey unless `offset` says otherwise.
pub(super) struct App {
    pub(super) q: Value,
    layout: Value,
    offset: i64,
    pub(super) kept: Value,
}
fn ask(what: &str, q: &Value) -> Value {
    serde_json::from_str(&crate::answer(&json!({"follow":{what:q}}).to_string())).unwrap()
}
fn send(q: &Value) -> Value {
    let out = ask("step", q);
    assert!(out["wrong"].is_null(), "{out}");
    out["is"].clone()
}
fn new_id() -> u32 {
    static NEXT: AtomicU32 = AtomicU32::new(5000);
    NEXT.fetch_add(1, Ordering::Relaxed)
}
impl App {
    pub(super) fn on(steps: Value, layout: Value) -> Self {
        let q = json!({"id":new_id(),"now":0,"seen":true,"online":true,"journey":1,"version":1,"steps":steps,"pace":1.3,
            "offers":true,"alight":true});
        Self { q, layout, offset: 0, kept: Value::Null }
    }
    pub(super) fn with(&mut self, now: i64, more: Value) -> Value {
        self.q["now"] = json!(now);
        self.q["offset"] = json!(self.offset);
        let mut q = self.q.clone();
        q.as_object_mut().unwrap().extend(more.as_object().unwrap().clone());
        let mut out = send(&q);
        if out["needsLayout"] == true {
            q["layout"] = self.layout.clone();
            out = send(&q);
        }
        if out["keep"].is_string() {
            self.kept = out["keep"].clone();
        }
        out
    }
    fn did(&mut self, now: i64, did: Value) -> Value {
        self.with(now, json!({ "did": did }))
    }
    pub(super) fn tick(&mut self, now: i64) -> Value {
        self.with(now, json!({}))
    }
    /// A fix of this moment.
    fn at(&mut self, now: i64, p: [f64; 2]) -> Value {
        let fix = json!({"ll":p,"t":now - self.offset,"acc":6});
        self.with(now, json!({ "fixes": [fix] }))
    }
}

/// A walk of 222 m to the east, a train of two hops, and a walk to the north.
fn journey() -> App {
    let line = |mode: &str, points: Value, km: Value| json!({"mode":mode,"points":points,"km":km});
    let mut ride = line("train", json!([[0, 0.002], [0, 0.012], [0, 0.022]]), json!([0, 1.112, 2.224]));
    ride["stops"] = json!([0, 1.112, 2.224]);
    let steps = json!([
        {"t0":0,"t1":150000,"routed":true,"next":1,"to":[0,0.002]},
        {"t0":390000,"t1":600000,"key":"R|2","from":[0,0.002],"to":[0,0.022],"line":"R",
         "legs":[{"key":"r|d","to":3,"stops":[{"seq":1,"call":0},{"seq":2,"call":1},{"seq":3,"call":2}]}],
         "calls":[{"at":390000,"dep":390000,"station":"x"},{"at":480000,"dep":480000,"station":"y"},{"at":600000,"station":"z"}]},
        {"t0":600000,"t1":760000,"routed":true,"finalWalk":true,"to":[0.002,0.022]}]);
    let layout = json!([
        line("foot", json!([[0, 0], [0, 0.002]]), json!([0, 0.222])),
        ride,
        line("foot", json!([[0, 0.022], [0.002, 0.022]]), json!([0, 0.222]))
    ]);
    App::on(steps, layout)
}
/// They go north from the middle of the first walk.
const AWAY: [f64; 2] = [0.001, 0.001];
fn asking() -> (App, Value) {
    let mut app = journey();
    app.at(100_000, [0., 0.001]);
    app.at(103_000, AWAY);
    let out = app.at(107_000, AWAY);
    assert!(out["walk"]["id"].is_number(), "{out}");
    (app, out["walk"].clone())
}

#[test]
fn lines_are_asked_for_once_and_before_anything_counts() {
    let mut app = journey();
    app.q["now"] = json!(100_000);
    let out = send(&app.q);
    assert_eq!((&out["needsLayout"], &out["show"]), (&json!(true), &Value::Null));
    assert_eq!(app.at(100_000, [0., 0.001])["show"]["track"]["i"], 0);
    assert_eq!(send(&app.q)["needsLayout"], false);
    app.q["version"] = json!(2);
    assert_eq!(send(&app.q)["needsLayout"], true);
    let short = json!({"layout":[app.layout[0]]});
    app.q.as_object_mut().unwrap().extend(short.as_object().unwrap().clone());
    assert!(ask("step", &app.q)["wrong"].is_string());
}

#[test]
fn a_look_ahead_leaves_no_trace() {
    let mut app = journey();
    app.at(100_000, [0., 0.001]);
    let later = app.with(610_000, json!({"peek":true}));
    assert_eq!(later["show"]["i"], 2);
    assert_eq!(app.tick(101_000)["show"]["track"]["i"], 0);
}

#[test]
fn a_new_walk_takes_the_place_of_the_old_line_with_what_is_behind_them() {
    let (mut app, ask) = asking();
    assert_eq!((&ask["step"], &ask["from"]), (&json!(0), &json!(AWAY)));
    let way = json!([AWAY, [0.001, 0.002], [0., 0.002]]);
    let out = app.did(108_000, json!({"walk":{"id":ask["id"],"line":way}}));
    assert!(out["show"].is_null());
    let walked = &out["take"]["walked"];
    assert_eq!(walked.as_array().unwrap().len(), 2, "{walked}");
    assert_eq!((&walked[0]["guess"], &walked[1]["guess"]), (&json!(false), &json!(true)));
    assert_eq!(walked[1]["points"], json!([[0., 0.001], AWAY]));
    app.layout[0] = json!({"mode":"foot","walked":4,
        "points":[[0,0],[0,0.001],[0,0.001],AWAY,AWAY,[0.001,0.002],[0,0.002]],
        "km":[0,0.111,0.111,0.222,0.222,0.333,0.444],"guesses":[{"a":0.111,"b":0.222}]});
    app.q["version"] = json!(2);
    app.q["steps"][0]["pieces"] = json!([{"km":0.222,"seconds":200,"metres":222}]);
    let out = app.tick(108_100);
    let t = &out["show"]["track"];
    assert_eq!((&t["i"], &t["off"]), (&json!(0), &json!(false)));
    assert!((t["kmIn"].as_f64().unwrap() - 0.222).abs() < 0.001, "{t}");
    let mark = &out["show"]["marks"][0];
    assert_eq!(mark["minutes"], 6);
    assert!((mark["eta"].as_f64().unwrap() - 307_000.).abs() < 1000., "{mark}");
    // It goes on along the new one, and is not asked for again.
    let on = app.at(120_000, [0.001, 0.0015]);
    assert!(on["walk"].is_null());
    assert!(on["show"]["marks"][0]["eta"].as_f64().unwrap() < 280_000.);
}

#[test]
fn pausing_walks_drops_the_late_answer_and_allows_a_fresh_request() {
    let (mut app, old) = asking();
    let answer = |ask: &Value| json!({"walk":{"id":ask["id"],"line":[AWAY,[0.,0.002]]}});
    app.q["seen"] = json!(false);
    app.q["walkPaused"] = json!(true);
    let paused = app.did(107_500, answer(&old));
    assert!(paused["take"].is_null());
    assert_eq!(paused["show"]["asking"], false);
    for t in [108_000, 112_000] {
        assert!(app.at(t, AWAY)["walk"].is_null());
    }

    app.q["seen"] = json!(true);
    app.q["walkPaused"] = json!(false);
    app.at(113_000, AWAY);
    let next = app.at(117_000, AWAY)["walk"].clone();
    assert!(next["id"].is_number());
    assert_ne!(old["id"], next["id"]);
    assert!(app.did(117_100, answer(&old))["take"].is_null());
    assert_eq!(app.did(117_200, answer(&next))["take"]["step"], 0);
}

#[test]
fn a_background_host_can_still_answer_a_walk() {
    let (mut app, ask) = asking();
    app.q["seen"] = json!(false);
    let out = app.did(107_500, json!({"walk":{"id":ask["id"],"line":[AWAY,[0.,0.002]]}}));
    assert_eq!(out["take"]["step"], 0);
}

#[test]
fn only_the_walk_asked_for_last_counts() {
    let (mut app, ask) = asking();
    let way = json!([AWAY, [0., 0.002]]);
    let other = ask["id"].as_u64().unwrap() + 1;
    assert!(app.did(107_500, json!({"walk":{"id":other,"line":way}}))["take"].is_null());
    // The clock and the settings are what it was asked with.
    let (mut late, ask) = asking();
    late.offset = 60_000;
    assert!(late.did(168_000, json!({"walk":{"id":ask["id"],"line":way}}))["take"].is_null());
    let (mut other, ask) = asking();
    other.q["options"] = json!("slower");
    assert!(other.did(108_000, json!({"walk":{"id":ask["id"],"line":way}}))["take"].is_null());
    // Another line of the same walk meanwhile.
    let (mut moved, ask) = asking();
    moved.layout[0]["points"][1] = json!([0.00001, 0.002]);
    moved.q["version"] = json!(2);
    assert!(moved.did(108_000, json!({"walk":{"id":ask["id"],"line":way}}))["take"].is_null());
    // The ride after it leaves from another platform.
    let (mut other, ask) = asking();
    other.q["steps"][1]["key"] = json!("1|other");
    assert!(other.did(108_000, json!({"walk":{"id":ask["id"],"line":way}}))["take"].is_null());
    // One of another walk is nothing to it.
    let (mut same, ask) = asking();
    same.layout[2]["points"][1] = json!([0.0021, 0.022]);
    same.q["version"] = json!(2);
    assert!(!same.did(108_000, json!({"walk":{"id":ask["id"],"line":way}}))["take"].is_null());
    // And one that failed is not asked for again at once.
    assert!(app.did(107_600, json!({"walk":{"id":ask["id"],"refused":true}}))["take"].is_null());
    assert!((0..4).all(|k| app.at(109_000 + 2000 * k, AWAY)["walk"].is_null()));
}

#[test]
fn a_newer_place_in_the_station_outranks_the_walk_asked_for() {
    let (mut app, ask) = asking();
    let inside = app.did(107_500, json!({"station":{"step":0,"metres":60}}));
    assert!((inside["show"]["track"]["kmIn"].as_f64().unwrap() - 0.06).abs() < 1e-9);
    assert!(app.did(108_000, json!({"walk":{"id":ask["id"],"line":[AWAY,[0,0.002]]}}))["take"].is_null());
    // … also one of the very moment it was asked for.
    let (mut same, ask) = asking();
    let now = same.q["now"].as_i64().unwrap();
    same.did(now, json!({"station":{"step":0,"metres":60}}));
    assert!(same.did(now + 1000, json!({"walk":{"id":ask["id"],"line":[AWAY,[0,0.002]]}}))["take"].is_null());
    let there = app.did(109_000, json!({"station":{"step":0,"metres":200,"there":true}}));
    assert_eq!(there["show"]["waiting"], 1);
    // It is of that walk only.
    assert_eq!(app.did(109_500, json!({"station":{"step":2,"metres":5}}))["show"]["track"]["i"], 0);
}

#[test]
fn a_station_s_new_way_begins_where_they_went() {
    let mut app = journey();
    app.at(100_000, [0., 0.001]);
    app.did(107_500, json!({"station":{"step":0,"metres":60}}));
    let past = json!({"points":[[0.0005,0.0006],[0.0005,0.001]],"levels":[0,-1]});
    let new = json!({"step":0,"metres":0,"strayed":{"to":[0.0005,0.0011],"level":-1,"joined":50,"past":past}});
    let out = app.did(109_000, json!({ "station": new }));
    let walked = out["take"]["walked"].as_array().unwrap();
    let guesses: Vec<_> = walked.iter().map(|w| w["guess"] == true).collect();
    assert_eq!(guesses, [false, true, false, true], "{walked:?}");
    let joined = walked[0]["points"][1][1].as_f64().unwrap();
    assert!((joined - 0.00045).abs() < 0.00001, "{joined}");
    assert_eq!(walked[1]["points"][1], walked[2]["points"][0]);
    assert_eq!((&walked[3]["points"][1], &walked[3]["levels"]), (&json!([0.0005, 0.0011]), &json!([-1., -1.])));
    // Nobody who is on another step has gone another way on this one.
    assert!(app.did(109_100, json!({"station":{"step":2,"metres":0,"strayed":{"to":[0,0]}}}))["take"].is_null());
}

#[test]
fn what_is_known_of_the_rides_outlives_the_app_and_another_plan() {
    let mut app = journey();
    app.at(100_000, [0., 0.001]);
    let on = app.at(500_000, [0., 0.014]);
    assert_eq!(on["show"]["riding"], json!([1]));
    let mut again = journey();
    again.q["kept"] = app.kept.clone();
    assert_eq!(again.tick(510_000)["show"]["riding"], json!([1]));
    // The same train without the first walk.
    for x in [&mut app.q["steps"], &mut app.layout] {
        x.as_array_mut().unwrap().remove(0);
    }
    app.q["journey"] = json!(2);
    let new = app.tick(501_000);
    assert_eq!(new["show"]["riding"], json!([0]));
    assert_eq!(new["show"]["track"]["i"], 0, "and so does the last fix");
}

#[test]
fn an_arrival_outlives_the_app_but_not_another_plan() {
    let mut app = journey();
    for s in 0..4 {
        app.at(760_000 + s * 1000, [0.002, 0.022]);
    }
    assert_eq!(app.tick(765_000)["show"]["settled"], true);
    let mut again = journey();
    again.q["kept"] = app.kept.clone();
    assert_eq!(again.tick(770_000)["show"]["settled"], true);
    again.q["journey"] = json!(2);
    assert_eq!(again.tick(771_000)["show"]["settled"], false);
}

#[test]
fn a_clock_put_back_does_not_make_new_fixes_old() {
    let mut app = journey();
    app.at(100_000, [0., 0.0005]);
    app.at(102_000, [0., 0.0006]);
    // The device goes back an hour, and only then hears how far it is off.
    app.tick(103_000 - 3_600_000);
    app.offset = 3_600_000;
    let out = app.at(104_000, [0., 0.0015]);
    let km = out["show"]["track"]["kmIn"].as_f64().unwrap();
    assert!((km - 0.166).abs() < 0.002, "{out}");
    let next = app.at(106_000, AWAY);
    assert!(next["walk"].is_null());
    assert!(app.at(110_000, AWAY)["walk"]["id"].is_number(), "each of them counts");
}

/// By the clock alone they would be on the train that left without them, and another way would begin there.
#[test]
fn where_they_left_the_way_outlives_a_clock_that_moves() {
    // (the iPhone measures its offset anew each time, some tenths of a millisecond more or less are the same clock)
    for (offset, by) in [(0., -30_000), (0.3, -30_000), (-2.4, -30_000), (30_000., 30_000)] {
        let onward =
            |out: &Value| (out["show"]["onward"]["start"].clone(), out["show"]["onward"]["restart"]["ll"].clone());
        let mut app = journey();
        for k in 0..5 {
            app.at(400_000 + k * 2000, AWAY);
        }
        let there = (json!("restart"), json!(AWAY));
        assert_eq!(onward(&app.tick(560_000)), there);
        for k in [0, 1000, 5000] {
            let out = app.with(560_000 + by + k, json!({ "offset": offset }));
            assert_eq!(onward(&out), there, "{offset} {by} {k}");
        }
        // Still on the way, where a position last had them.
        let mut app = journey();
        app.at(100_000, [0., 0.001]);
        let there = (json!("restart"), json!([0., 0.001]));
        assert_eq!(onward(&app.tick(250_000)), there);
        assert_eq!(onward(&app.with(250_000 + by, json!({ "offset": offset }))), there, "{offset} {by}");
    }
}

/// The moments move with the clock that was put back, however little the offset is another one.
#[test]
fn a_clock_put_back_is_noticed_whatever_the_offset_does() {
    for offset in [0., 0.3, -2.4] {
        let mut app = journey();
        app.q["rings"] = json!(true);
        app.at(500_000, [0., 0.014]);
        let out = app.with(470_000, json!({ "offset": offset }));
        assert_eq!(out["alarms"][0]["kind"], "book", "booked anew by the new clock, {offset}: {out}");
    }
}

#[test]
fn getting_off_is_booked_said_and_taken_back() {
    let mut app = journey();
    app.q["rings"] = json!(true);
    let first = app.at(500_000, [0., 0.014]);
    let book = &first["alarms"][0];
    assert_eq!((&book["kind"], &book["key"], &book["step"]), (&json!("book"), &json!("r|d|3"), &json!(1)));
    let at = book["at"].as_f64().unwrap();
    assert!((580_000.0..600_000.0).contains(&at), "{at}");
    assert_eq!(app.at(502_000, [0., 0.0142])["alarms"], json!([]));
    // Ended and started again, the device still has it.
    let mut again = journey();
    (again.q["rings"], again.q["kept"]) = (json!(true), app.kept.clone());
    assert_eq!(again.at(503_000, [0., 0.0143])["alarms"], json!([]));
    assert_eq!(again.did(503_500, json!({"rebook":true}))["alarms"][0]["kind"], "book");
    // It is said once, while they are not there yet.
    let mut here = journey();
    here.at(560_000, [0., 0.02]);
    let said: Vec<_> = (0..20).map(|k| here.at(580_000 + k * 1000, [0., 0.0205 + 0.0001 * k as f64])).collect();
    let now = |out: &&Value| out["alarms"].as_array().unwrap().iter().any(|a| a["kind"] == "now");
    assert_eq!(said.iter().filter(now).count(), 1);
    assert_eq!(said.last().unwrap()["show"]["getOff"], 1);
    // Switched off and on again, it does not come back.
    let mut again = journey();
    again.q["kept"] = here.kept.clone();
    assert_eq!(again.tick(599_100)["show"]["getOff"], 1);
    for alight in [false, true] {
        again.q["alight"] = json!(alight);
        assert!(again.tick(599_200)["show"]["getOff"].is_null());
    }
    // Where they are is not known any more: nothing is shown of it, nor said again.
    let blind = here.did(600_000, json!({"forget":{}}));
    assert_eq!((&blind["show"]["getOff"], &blind["alarms"]), (&Value::Null, &json!([])));
    // Not wanted any more, or not followed.
    app.q["alight"] = json!(false);
    assert_eq!(app.tick(504_000)["alarms"][0]["kind"], "off");
    let stop = |app: &App, id: Value| ask("stop", &json!({"id":id,"kept":app.kept}))["is"].clone();
    assert_eq!(stop(&again, again.q["id"].clone())[0]["kind"], "off");
    let ended = json!(new_id());
    assert_eq!(stop(&again, ended)[0]["key"], "r|d|3", "after the app was ended too");
}

#[test]
fn a_clock_put_right_says_at_once_what_is_due_and_books_the_rest_anew() {
    let mut app = journey();
    let booked = |out: &Value| out["alarms"].as_array().unwrap().clone();
    assert_eq!(booked(&app.tick(400_000))[0]["kind"], "book");
    assert!(booked(&app.tick(401_000)).is_empty());
    app.offset = 100_000;
    let anew = booked(&app.tick(501_000));
    assert_eq!((&anew[0]["kind"], &anew[0]["at"]), (&json!("book"), &json!(592_000.)));
    app.offset = 194_000;
    assert_eq!(booked(&app.tick(595_100))[0]["kind"], "now");
    app.offset = 220_000;
    assert!(booked(&app.tick(621_200)).is_empty());
}

// A northbound vehicle at 10 m/s, which is none of the journey: that one is of the next valley.
fn north(m: f64) -> [f64; 2] {
    [47. + (m / 6_371_000.).to_degrees(), 7.4]
}
fn trip(key: &str) -> Value {
    json!({"key":key,"live":true,"line":"12","calls":[{"seq":3,"station":"x","at":north(0.),"dep":0},
        {"seq":5,"station":"y","at":north(600.),"arr":60,"dep":60},{"seq":9,"station":"z","at":north(2000.),"arr":200}]})
}
struct Other(App);
impl Other {
    fn new() -> Self {
        let steps = json!([{"t0":0,"t1":900000,"key":"R|2","from":[47,7.5],"to":[47.02,7.5],"line":"R",
            "legs":[{"key":"p|d","to":2,"stops":[{"seq":1,"call":0},{"seq":2,"call":1}]}],
            "calls":[{"at":0,"dep":0,"station":"a"},{"at":900000,"station":"b"}]}]);
        let layout = json!([{"mode":"local","points":[[47,7.5],[47.02,7.5]],"km":[0,2.224],"stops":[0,2.224]}]);
        let mut app = App::on(steps, layout);
        app.q["end"] = json!(900_000);
        Self(app)
    }
    fn go(&mut self, s: i64) -> Value {
        self.0.at(s * 1000, north(s as f64 * 10.))
    }
    fn did(&mut self, s: i64, did: Value) -> Value {
        self.0.did(s * 1000, did)
    }
    /// They have gone with it for a while, and the engine has said what is around.
    fn looked(&mut self) {
        let look = (0..=60).step_by(5).find_map(|s| Some(self.go(s)["look"].clone()).filter(|l| !l.is_null())).unwrap();
        assert!(look["half"].as_f64().unwrap() >= 900.);
        self.did(61, json!({"trips":{"id":look["id"],"trips":[trip("a|d")]}}));
    }
    fn plan_from(&mut self, from: i64) -> Option<(i64, Value)> {
        (from..=195).step_by(5).find_map(|s| Some((s, self.go(s)["plan"].clone())).filter(|p| !p.1.is_null()))
    }
    fn way() -> Value {
        json!({"arrival":800_000,"exit":9})
    }
    fn offered() -> (Self, i64, Value) {
        let mut it = Self::new();
        it.looked();
        let (s, plan) = it.plan_from(65).unwrap();
        assert_eq!((&plan["key"], &plan["taking"]), (&json!("a|d"), &json!(false)));
        let out = it.did(s, json!({"way":{"id":plan["id"],"way":Self::way()}}));
        let offer = out["show"]["offer"].clone();
        assert_eq!(offer["key"], "a|d", "{out}");
        (it, s, offer)
    }
    fn accepted() -> (Self, i64, Value) {
        let (mut it, s, offer) = Self::offered();
        let id = json!({"id":offer["id"]});
        assert_eq!(it.did(s, json!({ "accept": id }))["accepted"], true);
        let plan = it.did(s, json!({ "refresh": id }))["plan"].clone();
        assert_eq!(plan["taking"], true);
        (it, s, plan)
    }
}

#[test]
fn an_offer_is_taken_with_the_plan_made_last() {
    let (mut it, s, plan) = Other::accepted();
    assert_eq!(it.did(s, json!({"way":{"id":plan["id"],"way":Other::way()}}))["install"], true);
    // An older one cannot take its place.
    assert_eq!(it.did(s, json!({"way":{"id":plan["id"],"way":Other::way()}}))["install"], false);
    let (mut it, s, offer) = Other::offered();
    it.did(s, json!({"dismiss":true}));
    assert!(it.did(s, json!({"accept":{"id":offer["id"]}}))["show"]["offer"].is_null());
    assert!(it.plan_from(s + 5).is_none());
}

#[test]
fn a_question_before_the_switch_outlives_a_tunnel() {
    let (mut it, s, offer) = Other::offered();
    let id = json!({"id":offer["id"]});
    it.did(s, json!({ "accept": id }));
    // No fix for so long that they are not followed by one any more.
    let blind = it.0.tick(s * 1000 + 120_000);
    assert_eq!(blind["show"]["usable"], false);
    let plan = it.did(s + 121, json!({ "refresh": id }))["plan"].clone();
    assert_eq!(it.did(s + 122, json!({"way":{"id":plan["id"],"way":Other::way()}}))["install"], true);
}

/// Whatever comes between, it is told once what came of it, in the reply to that or in the next one.
#[test]
fn what_they_accept_ends_in_exactly_one_of_install_rejected_and_lost() {
    type End = fn(&mut Other, i64, &Value) -> Value;
    let way = |id: &Value, way: Value| json!({"way":{"id":id,"way":way}});
    let (install, late) = (Other::way(), json!({"arrival":9_000_000,"exit":9}));
    // `id`: of the offer while they are still asked something, of its plan after that.
    let anytime: [(&str, End); 5] = [
        ("lost", |it, s, _| {
            it.0.q["options"] = json!("no trams");
            it.0.tick(s * 1000)
        }),
        ("lost", |it, s, _| {
            it.0.offset = 5000;
            it.0.tick(s * 1000 + 5000)
        }),
        ("lost", |it, s, _| {
            it.0.q["journey"] = json!(2);
            it.0.tick(s * 1000)
        }),
        // Refused, as it cannot be read or does not fit: nobody says it again.
        ("lost", |it, s, id| {
            let mut q = it.0.q.clone();
            (q["now"], q["did"]) = (Value::Null, json!({"refresh":{"id":id},"way":{"id":id}}));
            assert!(ask("step", &q)["wrong"].is_string());
            it.0.tick(s * 1000)
        }),
        ("", |it, s, _| it.did(s, json!({"cancel":true}))),
    ];
    let ended = |mut it: Other, s: i64, id: Value, how: &str, end: End| {
        let mut outs = vec![end(&mut it, s, &id)];
        // Its answer comes late, and they ride on.
        outs.push(it.did(s + 1, way(&id, Other::way())));
        outs.push(it.did(s + 1, json!({"refresh":{"id":id}})));
        outs.extend((2..30).map(|k| it.go(s + k)));
        let said = |what: &str| outs.iter().filter(|o| o[what] == true).count();
        for what in ["install", "rejected", "lost"] {
            assert_eq!(said(what), usize::from(what == how), "{what} for {how}: {}", outs[0]);
        }
        assert!(how.is_empty() || outs[0][how] == true, "{how} at once");
    };
    for (how, end) in anytime {
        let (it, s, plan) = Other::accepted();
        ended(it, s, plan["id"].clone(), how, end);
        let (mut it, s, offer) = Other::offered();
        it.did(s, json!({"accept":{"id":offer["id"]}}));
        ended(it, s, offer["id"].clone(), how, end);
    }
    for (how, did) in [("install", &install), ("rejected", &late), ("rejected", &Value::Null), ("lost", &Value::Null)] {
        let (mut it, s, plan) = Other::accepted();
        let mut did = way(&plan["id"], did.clone());
        did["way"]["missing"] = json!(how == "lost");
        let out = it.did(s, did);
        let told = ["install", "rejected", "lost"].map(|what| out[what] == true);
        assert_eq!(told, ["install", "rejected", "lost"].map(|what| what == how), "{out}");
        assert!((1..30).all(|k| ["install", "rejected", "lost"].iter().all(|what| it.go(s + k)[what] == false)));
    }
}

#[test]
fn an_offer_nobody_took_ends_without_a_word() {
    let (mut it, s, _) = Other::offered();
    it.0.q["options"] = json!("no trams");
    let out = it.0.tick(s * 1000);
    assert_eq!((&out["lost"], &out["show"]["offer"]), (&json!(false), &Value::Null));
    assert!(it.plan_from(s + 5).is_some(), "and it is planned again with those");
    // Nor does a message that was refused end anything which it did not speak of.
    let (mut it, s, plan) = Other::accepted();
    let mut q = it.0.q.clone();
    q["now"] = Value::Null;
    assert!(ask("step", &q)["wrong"].is_string());
    assert_eq!(it.did(s, json!({"way":{"id":plan["id"],"way":Other::way()}}))["install"], true);
}

/// An app may follow the next journey under the same number: what comes late of the one before is none of its answers.
#[test]
fn no_question_has_the_number_of_another_one() {
    let mut it = Other::new();
    it.looked();
    let (s, plan) = it.plan_from(65).unwrap();
    let id = it.0.q["id"].clone();
    ask("stop", &json!({ "id": id }));
    let mut next = Other::new();
    next.0.q["id"] = id.clone();
    next.looked();
    let (at, asked) = next.plan_from(65).unwrap();
    let late = next.did(at, json!({"way":{"id":plan["id"],"way":Other::way()}}));
    assert!(late["show"]["offer"].is_null() && asked["id"] != plan["id"], "{late}");
    assert!(!next.did(at, json!({"way":{"id":asked["id"],"way":Other::way()}}))["show"]["offer"].is_null());
    assert!(it.did(s, json!({}))["lost"] == false, "the one before is over");

    let (app, was) = asking();
    ask("stop", &json!({"id":app.q["id"]}));
    let (mut next, mut now) = (journey(), 100_000);
    next.q["id"] = app.q["id"].clone();
    next.at(now, [0., 0.001]);
    let mut is = Value::Null;
    while is.is_null() {
        now += 3000;
        is = next.at(now, AWAY)["walk"].clone();
    }
    let way = json!([AWAY, [0., 0.002]]);
    assert!(next.did(now + 500, json!({"walk":{"id":was["id"],"line":way}}))["take"].is_null());
    assert_eq!(next.tick(now + 600)["show"]["asking"], true);
    assert!(!next.did(now + 700, json!({"walk":{"id":is["id"],"line":way}}))["take"].is_null());
}

/// With the walk's own request it ends, not with the app's.
#[test]
fn a_walk_is_asked_for_as_long_as_its_answer_would_count() {
    let (mut app, ask) = asking();
    assert_eq!(app.tick(107_100)["show"]["asking"], true);
    app.q["options"] = json!("slower");
    assert_eq!(app.tick(107_200)["show"]["asking"], false);
    let (mut app, _) = asking();
    assert_eq!(app.at(108_000, [0., 0.0011])["show"]["asking"], false, "they are on the way again");
    assert!(ask["id"].is_number());
}

/// Another one of the line they were to take, by when it leaves the stop where they get on.
#[test]
fn another_vehicle_is_a_later_or_an_earlier_one() {
    for (planned, which) in [(-600_000, "later"), (600_000, "earlier"), (20_000, "another")] {
        let mut it = Other::new();
        let ride = &mut it.0.q["steps"][0];
        (ride["t0"], ride["t1"], ride["line"]) = (json!(planned), json!(planned + 900_000), json!("12"));
        ride["calls"] = json!([{"at":planned,"dep":planned,"station":"x"},{"at":planned + 200_000,"station":"z"}]);
        it.looked();
        let said = (65..=195).step_by(5).find_map(|s| {
            let out = it.go(s);
            ["replace", "plan"].map(|what| out[what].clone()).into_iter().find(|p| !p.is_null())
        });
        assert_eq!(said.as_ref().map(|p| &p["which"]), Some(&json!(which)), "{said:?}");
    }
}

/// While they are asked whether notices may be shown nobody knows whether they want it. That is not "no".
#[test]
fn what_was_said_stays_until_it_is_known_whether_they_want_it() {
    let mut app = journey();
    app.at(560_000, [0., 0.02]);
    for k in 0..20 {
        app.at(580_000 + k * 1000, [0., 0.0205 + 0.0001 * k as f64]);
    }
    let mut again = journey();
    (again.q["kept"], again.q["alight"]) = (app.kept.clone(), Value::Null);
    for now in [599_100, 599_200] {
        let out = again.tick(now);
        assert_eq!((&out["show"]["getOff"], &out["alarms"]), (&json!(1), &json!([])));
    }
    again.q["alight"] = json!(true);
    assert_eq!(again.tick(599_300)["show"]["getOff"], 1);
    // Nothing is booked before that, and all of it then.
    let mut app = journey();
    (app.q["rings"], app.q["alight"]) = (json!(true), Value::Null);
    assert_eq!(app.at(500_000, [0., 0.014])["alarms"], json!([]));
    app.q["alight"] = json!(true);
    assert_eq!(app.tick(500_500)["alarms"][0]["kind"], "book");
    app.q["alight"] = Value::Null;
    assert_eq!(app.tick(501_000)["alarms"], json!([]));
}

#[test]
fn a_plan_that_failed_is_tried_again_with_other_settings() {
    let mut it = Other::new();
    it.looked();
    let (s, plan) = it.plan_from(65).unwrap();
    it.did(s, json!({"way":{"id":plan["id"]}}));
    assert!((1..5).all(|k| it.go(s + 5 * k)["plan"].is_null()));
    it.0.q["options"] = json!("faster");
    assert!(it.plan_from(s + 25).is_some());
}

#[test]
fn a_slow_plan_does_not_stop_the_next_one_after_the_signal_was_gone() {
    let mut it = Other::new();
    it.looked();
    let (s, slow) = it.plan_from(65).unwrap();
    it.0.q["offers"] = json!(false);
    it.go(s + 5);
    it.0.q["offers"] = json!(true);
    let (s, next) = it.plan_from(s + 10).unwrap();
    assert_ne!(next["id"], slow["id"]);
    assert!(it.did(s, json!({"way":{"id":slow["id"],"way":Other::way()}}))["show"]["offer"].is_null());
    assert!(!it.did(s, json!({"way":{"id":next["id"],"way":Other::way()}}))["show"]["offer"].is_null());
}

#[test]
fn a_trip_gone_since_the_lookup_is_looked_for_again_at_once() {
    let mut it = Other::new();
    it.looked();
    let (s, plan) = it.plan_from(65).unwrap();
    let out = it.did(s, json!({"way":{"id":plan["id"],"missing":true}}));
    assert!(out["show"]["offer"].is_null());
    let look = it.go(s + 5)["look"].clone();
    assert!(look["id"].is_number());
    it.did(s + 5, json!({"trips":{"id":look["id"],"trips":[trip("a|d")]}}));
    assert!(it.plan_from(s + 10).is_some());
}

#[test]
fn nothing_is_asked_for_out_of_sight() {
    let mut it = Other::new();
    it.0.q["seen"] = json!(false);
    assert!((0..=60).step_by(5).all(|s| it.go(s)["look"].is_null()));
    it.0.q["seen"] = json!(true);
    assert!(!it.go(65)["look"].is_null());
}
