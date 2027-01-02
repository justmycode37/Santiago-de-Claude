use super::*;
use std::sync::atomic::{AtomicU32, Ordering};

/// An app that does as it is told, on a device whose clock is that of the journey unless `offset` says otherwise.
pub(crate) struct App {
    pub(crate) q: Value,
    /// The lines by themselves, or the whole trip.
    pub(crate) layout: Value,
    pub(crate) offset: i64,
    pub(crate) kept: Value,
}
pub(crate) fn ask(what: &str, q: &Value) -> Value {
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
    pub(crate) fn on(steps: Value, layout: Value) -> Self {
        let q = json!({"id":new_id(),"now":0,"seen":true,"online":true,"journey":1,"version":1,"steps":steps,"pace":1.3,
            "offers":true,"alight":true});
        Self { q, layout, offset: 0, kept: Value::Null }
    }
    pub(crate) fn with(&mut self, now: i64, more: Value) -> Value {
        self.q["now"] = json!(now);
        self.q["offset"] = json!(self.offset);
        let mut q = self.q.clone();
        q.as_object_mut().unwrap().extend(more.as_object().unwrap().clone());
        let mut out = send(&q);
        if out["needsTrip"] == true {
            q[if self.layout.is_array() { "layout" } else { "trip" }] = self.layout.clone();
            out = send(&q);
        }
        if out["keep"].is_string() {
            self.kept = out["keep"].clone();
        }
        out
    }
    pub(crate) fn did(&mut self, now: i64, did: Value) -> Value {
        self.with(now, json!({ "did": did }))
    }
    pub(crate) fn tick(&mut self, now: i64) -> Value {
        self.with(now, json!({}))
    }
    /// A fix of this moment.
    pub(crate) fn at(&mut self, now: i64, p: [f64; 2]) -> Value {
        let fix = json!({"ll":p,"t":now - self.offset,"acc":6});
        self.with(now, json!({ "fixes": [fix] }))
    }
}

/// A walk of 222 m to the east, a train of two hops, and a walk to the north.
pub(super) fn journey() -> App {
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
    assert_eq!((&out["needsTrip"], &out["show"]), (&json!(true), &Value::Null));
    assert_eq!(app.at(100_000, [0., 0.001])["show"]["track"]["i"], 0);
    assert_eq!(send(&app.q)["needsTrip"], false);
    app.q["version"] = json!(2);
    assert_eq!(send(&app.q)["needsTrip"], true);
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
    let at = |m| json!([north(m)[1], north(m)[0]]);
    json!({"key":key,"live":true,"line":"12","calls":[{"seq":3,"station":"x","ll":at(0.),"dep":0},
        {"seq":5,"station":"y","ll":at(600.),"arr":60,"dep":60},{"seq":9,"station":"z","ll":at(2000.),"arr":200}]})
}
/// What the engine says to `look`.
fn around(look: &Value, trip: &Value) -> Value {
    json!({"trips":{"id":look["id"],"answer":crate::timeline::known(&json!({"trips":[trip]}).to_string(), vec![])}})
}
struct Other(App);
impl Other {
    fn new() -> Self {
        let steps = json!([{"t0":0,"t1":900000,"key":"R|2","from":[47,7.5],"to":[47.02,7.5],"line":"R",
            "legs":[{"key":"p|d","to":2,"stops":[{"seq":1,"call":0},{"seq":2,"call":1}]}],
            "calls":[{"at":0,"dep":0,"station":"st:a"},{"at":900000,"station":"b"}]}]);
        let layout = json!([{"mode":"local","points":[[47,7.5],[47.02,7.5]],"km":[0,2.224],"stops":[0,2.224]}]);
        let mut app = App::on(steps, layout);
        app.q["end"] = json!(900_000);
        Self(app)
    }
    fn go(&mut self, s: i64) -> Value {
        self.0.at(s * 1000, north(s as f64 * 10.))
    }
    pub(super) fn did(&mut self, s: i64, did: Value) -> Value {
        self.0.did(s * 1000, did)
    }
    /// They have gone with it for a while, and the engine has said what is around.
    fn looked(&mut self) {
        self.looked_until(60);
    }
    fn looked_until(&mut self, last: i64) {
        let mut look = |s| Some((s, self.go(s)["look"].clone())).filter(|l| !l.1.is_null());
        let (s, look) = (0..=last).step_by(5).find_map(&mut look).unwrap();
        assert!(look["half"].as_f64().unwrap() >= 900.);
        self.did(s.max(60) + 1, around(&look, &trip("a|d")));
    }
    fn plan_from(&mut self, from: i64) -> Option<(i64, Value)> {
        (from..=195).step_by(5).find_map(|s| Some((s, self.go(s)["plan"].clone())).filter(|p| !p.1.is_null()))
    }
    fn way() -> Value {
        json!({"arrival":800_000,"exit":9}).to_string().into()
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
        let out = it.did(s, json!({"accept":{"id":offer["id"]}}));
        assert_eq!((&out["accepted"], &out["plan"]["taking"]), (&json!(true), &json!(true)));
        (it, s, out["plan"].clone())
    }
    /// They got on where they wanted to stop. It is theirs to say that they did: so they are asked first.
    fn asked() -> (Self, i64, Value) {
        let (mut it, s, offer) = Self::offered();
        it.0.q["vias"] = json!([{"station":"st:a"}]);
        let out = it.did(s, json!({"accept":{"id":offer["id"]}}));
        assert_eq!((&out["accepted"], &out["plan"]), (&json!(true), &Value::Null));
        (it, s, out["show"]["question"]["id"].clone())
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

/// A phone reads two clocks one after the other to say how far they are apart: that is never quite the same twice.
#[test]
fn a_fix_is_looked_at_once_however_the_clocks_are_read() {
    let mut it = Other::new();
    it.looked();
    let (s, plan) = it.plan_from(65).unwrap();
    let (s, look) = (s + 5..s + 90)
        .step_by(5)
        .find_map(|s| Some((s, it.go(s)["look"].clone())).filter(|l| !l.1.is_null()))
        .unwrap();
    // No vehicle is around any more: the next fix will say so, not the one that was with it.
    let none = json!({"trips":{"id":look["id"],"answer":crate::timeline::known(r#"{"trips":[]}"#, vec![])}});
    it.0.with(s * 1000, json!({"offset":0.4,"did":none}));
    let out = it.did(s, json!({"way":{"id":plan["id"],"way":Other::way()}}));
    assert_eq!(out["show"]["offer"]["key"], "a|d", "{out}");
}

#[test]
fn a_question_before_the_switch_outlives_a_tunnel() {
    for (yes, vias) in [(true, json!([])), (false, json!([{"n":0,"stayS":0.}]))] {
        let (mut it, s, id) = Other::asked();
        // No fix for so long that they are not followed by one any more.
        let blind = it.0.tick(s * 1000 + 120_000);
        assert_eq!((&blind["show"]["usable"], &blind["show"]["question"]["id"]), (&json!(false), &id));
        let plan = it.did(s + 121, json!({"been":{"id":id,"yes":yes}}))["plan"].clone();
        assert_eq!((&plan["taking"], &plan["vias"]), (&json!(true), &vias));
        assert_eq!(it.did(s + 122, json!({"way":{"id":plan["id"],"way":Other::way()}}))["install"], true);
    }
}

/// Whatever comes between, it is told once what came of it, in the reply to that or in the next one.
#[test]
fn what_they_accept_ends_in_exactly_one_of_install_rejected_and_lost() {
    type End = fn(&mut Other, i64, &Value) -> Value;
    let way = |id: &Value, way: Value| json!({"way":{"id":id,"way":way}});
    let (install, late) = (Other::way(), json!(json!({"arrival":9_000_000,"exit":9}).to_string()));
    // `id`: of the question while they are still asked something, of the plan after that.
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
            (q["now"], q["did"]) = (Value::Null, json!({"been":{"id":id,"yes":true},"way":{"id":id}}));
            assert!(ask("step", &q)["wrong"].is_string());
            it.0.tick(s * 1000)
        }),
        ("", |it, s, _| it.did(s, json!({"cancel":true}))),
    ];
    let ended = |mut it: Other, s: i64, id: Value, how: &str, end: End| {
        let mut outs = vec![end(&mut it, s, &id)];
        // Its answer comes late, and they ride on.
        outs.push(it.did(s + 1, way(&id, Other::way())));
        outs.push(it.did(s + 1, json!({"been":{"id":id,"yes":true}})));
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
        let (it, s, id) = Other::asked();
        ended(it, s, id, how, end);
    }
    for (how, did) in [("install", &install), ("rejected", &late), ("rejected", &Value::Null)] {
        let (mut it, s, plan) = Other::accepted();
        let out = it.did(s, way(&plan["id"], did.clone()));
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
        let (s, plan) = it.plan_from(65).unwrap();
        let out = it.did(s, json!({"way":{"id":plan["id"],"way":Other::way()}}));
        assert_eq!(out["show"]["offer"]["which"], which, "{out}");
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
fn nothing_is_asked_for_out_of_sight() {
    let mut it = Other::new();
    it.0.q["seen"] = json!(false);
    assert!((0..=60).step_by(5).all(|s| it.go(s)["look"].is_null()));
    it.0.q["seen"] = json!(true);
    assert!(!it.go(65)["look"].is_null());
}

/// A ride of the 12 by these stops (`north`), which the vehicle planned for it leaves at this second.
fn ride_of_12(key: &str, stops: &[(&str, i64)], dep: i64) -> Value {
    let (n, seq) = (stops.len(), [3, 5, 9]);
    let calls: Vec<_> =
        stops.iter().map(|(s, t)| json!({"at":(dep + t) * 1000,"dep":(dep + t) * 1000,"station":s})).collect();
    json!({"t0":dep * 1000,"t1":(dep + stops[n - 1].1) * 1000,"key":key,"line":"12","calls":calls,
        "legs":[{"key":key,"to":seq[n - 1],"stops":(0..n).map(|k| json!({"seq":seq[k],"call":k})).collect::<Vec<_>>()}]})
}

/// An offer says what it is, how the vehicle goes to the one planned, and how much later they arrive.
#[test]
fn an_offer_says_what_it_is() {
    let stops = [("x", 0), ("y", 60), ("z", 200)];
    let line =
        |to: f64| json!({"mode":"local","points":[north(0.),north(to)],"km":[0,to / 1000.],"stops":[0,to / 1000.]});
    let offer = |steps: Value, layout: Value, way: Value| {
        let mut it = Other::new();
        let (mut steps, mut layout) = (steps.as_array().unwrap().clone(), layout.as_array().unwrap().clone());
        // (and a bus from there, far from where they are)
        steps.push(it.0.q["steps"][0].clone());
        layout.push(it.0.layout[0].clone());
        (it.0.q["steps"], it.0.layout) = (json!(steps), json!(layout));
        it.looked_until(120);
        let (s, plan) = it.plan_from(65).unwrap();
        let out = it.did(s, json!({"way":{"id":plan["id"],"way":way.to_string()}}));
        let o = out["show"]["offer"].clone();
        json!([o["kind"], o["which"], o["later"]])
    };
    let way = |rides: Value| json!({"arrival":800_000,"exit":9,"rides":rides});
    assert_eq!(offer(json!([]), json!([]), way(json!([["12", "z"]]))), json!(["vehicle", "another", -2]));
    assert_eq!(offer(json!([]), json!([]), way(json!([["R", "b"]]))), json!(["times", "another", -2]));
    // The one they are in leaves the same stop ten minutes before theirs, but goes to another one with them.
    let other = json!([ride_of_12("p|d", &[("x", 0), ("w", 200)], 600)]);
    assert_eq!(offer(other, json!([line(1900.)]), way(json!([["12", "z"]]))), json!(["vehicle", "earlier", -2]));
    // It goes as theirs does, and is theirs by now. The way on from it is another one.
    let same = json!([ride_of_12("p|d", &stops, 600)]);
    let mut lay = line(2000.);
    (lay["points"], lay["km"], lay["stops"]) =
        (json!([north(0.), north(600.), north(2000.)]), json!([0, 0.6, 2]), json!([0, 0.6, 2]));
    assert_eq!(offer(same, json!([lay]), way(json!([["12", "z"]]))), json!(["taken", "earlier", -2]));
    // They should have got off it at the stop before.
    let past = json!([ride_of_12("a|d", &stops[..2], 0)]);
    assert_eq!(offer(past, json!([line(600.)]), way(json!([["12", "z"]]))), json!(["still", "another", -2]));
}

/// What the engine said is handed on as it is. What nobody can read is refused, and nothing of it is quoted.
#[test]
fn only_the_words_of_the_engine_are_read() {
    let mut it = Other::new();
    for did in [
        json!({"trips":{"id":1,"answer":crate::timeline::known("at 47.1234", vec![])}}),
        json!({"way":{"id":1,"way":"at 47.1234"}}),
    ] {
        let mut q = it.0.q.clone();
        (q["now"], q["did"], q["layout"]) = (json!(1000), did, it.0.layout.clone());
        let wrong = ask("step", &q)["wrong"].clone();
        assert!(wrong.is_string() && !wrong.to_string().contains("47"), "{wrong}");
    }
    assert!(it.go(5)["show"].is_object());
}

// MARK: Another way

/// So many seconds after they want another way it is planned.
fn waits(app: &mut App, from: i64, mut fix: impl FnMut(i64) -> Option<[f64; 2]>) -> Option<i64> {
    let mut out = app.did(from, json!({"another":{}}));
    for s in 0..60 {
        if out["another"].is_object() {
            assert_eq!(app.tick(from + s * 1000)["another"], Value::Null, "once");
            return Some(s);
        }
        let now = from + (s + 1) * 1000;
        out = match fix(s + 1) {
            Some(p) => app.at(now, p),
            None => app.tick(now),
        };
    }
    None
}
fn locatable() -> App {
    let mut app = journey();
    app.q["located"] = json!(true);
    app
}

#[test]
fn another_way_begins_where_they_are_by_now() {
    let none = |_| None;
    let mut app = locatable();
    app.at(100_000, [0., 0.001]);
    assert_eq!(waits(&mut app, 101_000, none), Some(0), "they are known");
    // The phone was locked on the way: a moment for where they are after that, and not longer, as in a tunnel.
    let unlocked = || {
        let mut app = locatable();
        app.at(100_000, [0., 0.001]);
        app.q["seen"] = json!(false);
        app.tick(250_000);
        app.q["seen"] = json!(true);
        app.tick(400_000);
        app
    };
    assert_eq!(waits(&mut unlocked(), 400_000, |s| (s == 2).then_some([0., 0.0015])), Some(2));
    assert_eq!(waits(&mut unlocked(), 400_000, none), Some(5));
    assert_eq!(waits(&mut unlocked(), 403_000, none), Some(2), "by when the app came to the front");
    assert_eq!(waits(&mut unlocked(), 420_000, none), Some(0), "none has come all the while");
    let mut app = unlocked();
    app.q["located"] = json!(false);
    assert_eq!(waits(&mut app, 400_000, none), Some(0), "none will come");
    // From a notification, with the app still out of sight.
    let mut app = unlocked();
    app.q["seen"] = json!(false);
    assert_eq!(waits(&mut app, 420_000, none), Some(5));
}

/// The app was started for it: nobody has seen them yet, and the first position takes longer.
#[test]
fn the_first_position_is_waited_for_longer() {
    let app = || {
        let mut app = locatable();
        app.q["planned"] = json!(1_000_000);
        for (i, t) in [(0, 1_000_000), (1, 1_240_000), (2, 1_450_000)] {
            let by = t - app.q["steps"][i]["t0"].as_i64().unwrap();
            for k in ["t0", "t1"] {
                app.q["steps"][i][k] = json!(app.q["steps"][i][k].as_i64().unwrap() + by);
            }
        }
        app
    };
    assert_eq!(waits(&mut app(), 400_000, |_| None), Some(10));
    assert_eq!(waits(&mut app(), 400_000, |s| (s == 7).then_some([0., 0.001])), Some(7));
}

/// Whatever they choose meanwhile ends the wait.
#[test]
fn another_choice_ends_the_wait_for_another_way() {
    let after = |did: Value, journey: i64| {
        let mut app = locatable();
        app.q["seen"] = json!(false);
        app.did(400_000, json!({"another":{}}));
        app.q["journey"] = json!(journey);
        app.did(401_000, did);
        (2..20).any(|s| app.tick(400_000 + s * 1000)["another"].is_object())
    };
    assert!(after(json!({}), 1));
    assert!(!after(json!({"cancel":true}), 1));
    assert!(!after(json!({}), 2), "they go on by another plan");
}
