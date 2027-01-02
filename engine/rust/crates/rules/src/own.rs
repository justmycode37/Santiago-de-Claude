//! Which vehicle someone is in, seconds after it leaves, and where it is by the phone's own movement: which it is, where in it they sit, when it is at its next stops, and when they have got off.
//! `{"own":{"track":{"tracker":1,"op":"fix","engine":…,"device":…,"fix":{…}}}}`: `wire.rs` has all that can be asked, and docs/own-vehicle.md what it is for. Each tracker is kept here until `forget` is asked: its ways and fixes are too much to be handed to and fro with each fix.
//! All of it stays on the device. An error says what was wrong with a question, never what stood in it.
mod clock;
mod detect;
mod filter;
#[cfg(test)]
mod golden;
pub(super) mod hop;
pub(super) mod motion;
mod plan;
mod ride;
mod sense;
mod start;
pub(super) mod times;
mod tracker;
mod way;
pub(super) mod wire;

use crate::geo::{bearing, Place};
use crate::indoor::steps::{Steps, PAUSE_S};
use crate::sessions::{lock, Sessions};
use clock::Clock;
use hop::{Near, Plan};
use sense::Sense;
use serde::Deserialize;
use serde_json::{json, Value};
use times::Times;
use tracker::{Drawn, GotOff, GotOffEarly, Tracker};

/// Where the phone is.
#[derive(Clone, Copy)]
struct Fix {
    at: Place,
    /// How accurate it is (m).
    accuracy: f64,
    /// When it was taken (ms).
    time: f64,
    /// What the phone says of its speed (m/s) and course (degrees clockwise from north), and how accurate that speed is.
    speed: Option<f64>,
    course: Option<f64>,
    speed_accuracy: Option<f64>,
}

impl Fix {
    /// When it was taken (s).
    fn t(&self) -> f64 {
        self.time / 1000.0
    }
    #[cfg(test)]
    fn rough(at: Place, accuracy: f64, t: f64) -> Self {
        Self { at, accuracy, time: t * 1000.0, speed: None, course: None, speed_accuracy: None }
    }
}

/// Nothing is said of what is not known; times are the device's (s).
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Seen {
    at: Place,
    accuracy: f64,
    t: f64,
    speed: Option<f64>,
    course: Option<f64>,
    speed_accuracy: Option<f64>,
}

/// What the phone feels at a moment of its clock (s), gravity included (m/s², along its own axes).
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Copy, Deserialize)]
pub struct Felt {
    t: f64,
    x: f64,
    y: f64,
    z: f64,
}

/// The steps of a phone whose system counts none.
#[derive(Default)]
struct Walk {
    steps: Steps,
    /// How many there have been in all, and up to when it was listened to.
    n: u32,
    at: Option<f64>,
}

impl Walk {
    /// The moments at which the tracker is told of so many steps: where the counting begins, also after a pause of the motion, and at each step.
    fn take(&mut self, felt: &[Felt], mut tell: impl FnMut(u32, f64)) {
        for f in felt {
            if ![f.t, f.x, f.y, f.z].iter().all(|v| v.is_finite()) {
                continue;
            }
            let gone = self.at.map(|at| f.t - at);
            // (the same once more, or the clock put back a little)
            if gone.is_some_and(|gone| (-PAUSE_S..=0.0).contains(&gone)) {
                continue;
            }
            self.at = Some(f.t);
            if gone.is_none_or(|gone| gone.abs() > PAUSE_S) {
                self.steps = Steps::default();
                tell(self.n, f.t);
            }
            if self.steps.take(f.t, [f.x, f.y, f.z]).is_some() {
                self.n += 1;
                tell(self.n, f.t);
            }
        }
    }
}

#[derive(Default)]
struct Session {
    tracker: Tracker,
    walk: Walk,
    clock: Clock,
    sense: Sense,
    said: Times,
    way: Option<way::Way>,
    pending: Option<tracker::Pending>,
    /// The tracker's clock and the device's as it was asked last.
    heard: Option<(f64, f64)>,
    /// Which piece of which way a map was told of last.
    drew: Option<(u32, i64)>,
}

static SESSIONS: Sessions<Session> = Sessions::new();

/// What the followed journey is to know of the vehicle they are in. Times are the tracker's own (s).
pub(super) struct Aboard {
    pub now: f64,
    pub id: Option<String>,
    pub has_plan: bool,
    pub is_under_way: bool,
    pub is_aboard: bool,
    pub stands: Option<i64>,
    pub got_off: Option<GotOff>,
    pub got_off_early: Option<GotOffEarly>,
}
/// None: there is no such tracker. `engine` and `device`: the clocks now (s).
pub(super) fn aboard(id: u32, engine: f64, device: f64) -> Option<Aboard> {
    let session = SESSIONS.peek(id)?;
    let s = lock(&session);
    let now = s.heard.map_or(engine, |(now, at)| now + device - at);
    let t = &s.tracker;
    Some(Aboard {
        now,
        id: t.ride.as_ref().map(|r| r.id.clone()),
        has_plan: t.plan.is_some(),
        is_under_way: t.is_under_way(now),
        is_aboard: t.is_aboard(now),
        stands: t.stands(now),
        got_off: t.got_off.clone(),
        got_off_early: t.got_off_early.clone(),
    })
}

/// The vehicle they are in, whether the phone has it now, and when it is at its stops by its place.
pub(super) fn times(id: u32, engine: f64, device: f64) -> Option<(String, bool, Vec<times::Time>)> {
    let session = SESSIONS.peek(id)?;
    let mut s = lock(&session);
    let now = s.heard.map_or(engine, |(now, at)| now + device - at);
    let times = s.tracker.times(now);
    let (id, is_seen) = s.tracker.ride.as_ref().map(|r| (r.id.clone(), r.is_seen(now)))?;
    let times = s.said.take(&times, &id);
    Some((id, is_seen, times))
}

/// Read by itself, as serde's own words may quote what they could not read (`answer`).
pub type Question = Box<serde_json::value::RawValue>;

/// Deserialization errors must never quote a fix, route or trip ID.
pub fn answer(input: &str) -> Result<Value, String> {
    let action: wire::Action =
        serde_json::from_str(input).map_err(|e| format!("cannot be read, column {}", e.column()))?;
    action.answer()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::geo::{encode, offset};

    const ZERO: Place = Place { lat: 46.95, lon: 7.44 };

    fn ask(tracker: u32, what: &str, with: Value) -> Result<Value, String> {
        let mut q = with;
        q["tracker"] = tracker.into();
        q["op"] = what.into();
        if what == "forget" {
            q["engine"] = 0.into();
            q["device"] = 0.into();
        }
        answer(&json!({"track":q}).to_string())
    }
    fn at(t: f64, more: Value) -> Value {
        let mut all = json!({"engine": t + 3600.0, "device": t});
        all.as_object_mut().unwrap().extend(more.as_object().unwrap().clone());
        all
    }
    /// A tram that leaves the first of three stops at 4600 on the engine's clock, an hour ahead of the device's.
    fn plan() -> Value {
        let east = |m: f64| offset(ZERO, m, 0.0);
        let hop = |k: i64| {
            let (a, b) = (900.0 * (k - 1) as f64, 900.0 * k as f64);
            let dep = 4600.0 + 120.0 * (k - 1) as f64;
            json!({"from": east(a), "to": east(b), "dep": dep, "arr": dep + 100.0, "seq": k, "mode": "tram",
                "way": {"path": encode(&[east(a), east(b)])}})
        };
        json!({"id": "a|2026-12-29", "hops": [hop(1), hop(2)], "length": 40, "isSure": true, "from": 0, "to": 2})
    }
    fn fix(t: f64, metres: f64, speed: f64) -> Value {
        let place = offset(ZERO, metres, 1.0);
        at(t, json!({"dot": place, "fix": {"at": place, "accuracy": 6, "t": t, "speed": speed, "course": 90}}))
    }

    /// While no map asks, an app passes the answer on as it came.
    #[test]
    fn of_an_answer_those_near_them_are_left_as_they_were_sent() {
        use crate::vehicle_map::answer::samples::{self, line, vehicle};
        use base64::{engine::general_purpose::STANDARD, Engine};
        let tram = |id: &str, lat: f64| vehicle(id, line(2, "T", "9"), [[lat, 7.44], [lat, 7.45]], [1000, 1100], 0.5);
        let all = STANDARD.encode(samples::answer(1000, &[tram("near", 46.95), tram("far", 47.95)]));
        let tell = |q: Value| answer(&q.to_string());
        let own = 7_301;
        let fix = json!({"at":[46.95,7.445],"accuracy":8,"t":1000,"speed":9});
        tell(json!({"track":{"tracker":own,"op":"fix","engine":1000,"fix":fix}})).unwrap();
        let ids = |record: bool| {
            let near = tell(json!({"around":{"tracker":own,"answer":all,"record":record}})).unwrap();
            let near = near.as_array().unwrap().clone();
            assert!(near.iter().all(|v| v["hop"]["name"] == "9" && v["length"].as_f64().unwrap() > 10.));
            near.iter().map(|v| v["id"].as_str().unwrap().to_owned()).collect::<Vec<_>>()
        };
        assert_eq!(ids(false), ["near|20270102"]);
        assert!(tell(json!({"around":{"tracker":own,"answer":"AAAA"}})).is_err());
        tell(json!({"track":{"tracker":own,"op":"forget","engine":1000}})).unwrap();
    }

    #[test]
    fn a_ride_through_the_door() {
        let id = 9001;
        let status = ask(id, "plan", at(900.0, json!({ "plan": plan() }))).unwrap();
        assert!(status["id"].is_null() && status["isLooking"] == true && status["wantsGps"] == false);
        for t in 960..1000 {
            ask(id, "fix", fix(f64::from(t), 0.0, 0.0)).unwrap();
        }
        let (mut metres, mut known) = (0.0, None);
        for t in 1000..1060 {
            let speed = f64::from(t - 1000).min(10.0);
            metres += speed;
            let status = ask(id, "fix", fix(f64::from(t), metres, speed)).unwrap();
            if known.is_none() && status["id"] == "a|2026-12-29" {
                known = Some(t);
            }
            let show = ask(id, "show", at(f64::from(t), json!({}))).unwrap();
            assert_eq!(show["id"].is_null(), known.is_none());
        }
        assert!(known.unwrap() < 1010, "{known:?}");
        let show = ask(id, "show", at(1059.0, json!({}))).unwrap();
        let east = crate::geo::xy(serde_json::from_value(show["dot"].clone()).unwrap(), ZERO).0;
        assert!((east - metres).abs() < 15.0 && show["seq"] == 1 && show["isSeen"] == true, "{show}");
        assert!((show["course"].as_f64().unwrap() - 90.0).abs() < 1.0);
        let times = ask(id, "times", at(1059.0, json!({}))).unwrap();
        assert_eq!(times["times"].as_array().unwrap().len(), 2, "{times}");
        assert_eq!(ask(id, "walks", at(1059.0, json!({}))).unwrap()["left"], false);
        // (another tracker knows nothing of it, and a new time only of the plan)
        assert!(ask(9002, "status", at(1059.0, json!({}))).unwrap()["id"].is_null());
        let status = ask(id, "reset", at(1060.0, json!({}))).unwrap();
        assert!(status["id"].is_null() && status["isGoing"] == false);
        for id in [id, 9002] {
            assert!(ask(id, "forget", json!({})).unwrap().is_null());
        }
    }

    /// Goes off with the first tram of `plan`, second by second up to `end`, and says what is thought of each.
    fn drive(id: u32, end: i32, mut each: impl FnMut(i32, &Value)) {
        ask(id, "plan", at(900.0, json!({ "plan": plan() }))).unwrap();
        for t in 960..=end {
            let metres: f64 = (1000..=t).map(|t| f64::from(t - 1000).min(10.0)).sum();
            let status = ask(id, "fix", fix(f64::from(t), metres, f64::from(t - 1000).clamp(0.0, 10.0))).unwrap();
            each(t, &status);
        }
    }

    /// A map is told of the way once, and again for each other piece, or where it has lost it.
    #[test]
    fn a_map_is_told_of_it_as_it_is_drawn() {
        let id = 9061;
        let draw = |t: i32, more: Value| -> Value {
            let said = ask(id, "draw", at(f64::from(t), more)).unwrap();
            serde_json::from_str(said["drawn"].as_str().unwrap()).unwrap()
        };
        assert_eq!(draw(899, json!({})), json!({"own": null}));
        let mut told = vec![];
        drive(id, 1130, |t, _| {
            let own = draw(t, json!({"anew": t == 1040}))["own"].take();
            assert!(t < 1020 || own["id"] == "a|2026-12-29" && own["dot"].is_array(), "{t}: {own}");
            if let Some(seq) = own["hop"]["seq"].as_i64() {
                told.push((t, seq))
            }
        });
        assert!(told.len() == 3 && told[0].0 < 1020 && told[1] == (1040, 1) && told[2].1 == 2, "{told:?}");
        assert_eq!(draw(9000, json!({})), json!({"own": null}));
        ask(id, "forget", json!({})).unwrap();
    }

    #[test]
    fn without_a_map_it_ends_too() {
        for what in ["status", "times"] {
            let id = 9004;
            drive(id, 1050, |_, _| ());
            assert_eq!(ask(id, "status", at(1100.0, json!({}))).unwrap()["id"], "a|2026-12-29");
            let late = at(1050.0 + 3700.0, json!({}));
            let said = ask(id, what, late).unwrap();
            assert!(said["id"].is_null(), "{said}");
            ask(id, "forget", json!({})).unwrap();
        }
    }

    #[test]
    fn a_fix_after_ages_ends_it_at_once() {
        let id = 9006;
        drive(id, 1050, |_, _| ());
        let began = std::time::Instant::now();
        let status = ask(id, "fix", fix(1.0e9, 460.0, 5.0)).unwrap();
        assert!(status["id"].is_null() && began.elapsed().as_secs() < 5, "{status}");
        ask(id, "forget", json!({})).unwrap();
    }

    /// Goes off as `drive` does, with each fix told of `late` seconds after it was measured, when a map has long drawn what comes after it.
    fn late(id: u32, late: i32, end: i32) -> Value {
        ask(id, "plan", at(900.0, json!({ "plan": plan() }))).unwrap();
        for now in 960..=end {
            let t = now - late;
            let metres: f64 = (1000..=t).map(|t| f64::from(t - 1000).min(10.0)).sum();
            let mut q = fix(f64::from(t), metres, f64::from(t - 1000).clamp(0.0, 10.0));
            (q["engine"], q["device"]) = (json!(f64::from(now) + 3600.0), json!(now));
            ask(id, "show", at(f64::from(now), json!({}))).unwrap();
            ask(id, "fix", q).unwrap();
        }
        ask(id, "show", at(f64::from(end), json!({}))).unwrap()
    }

    /// Fixes keep the time at which they were measured: none is lost though the map has drawn what comes after it, and the vehicle is where it has gone since.
    #[test]
    fn a_fix_that_comes_late_is_of_when_it_was_measured() {
        let [now, later] = [(9041, 0), (9042, 3)].map(|(id, delay)| late(id, delay, 1060));
        for (show, name) in [(&now, "at once"), (&later, "late")] {
            assert_eq!((&show["id"], &show["isSeen"]), (&json!("a|2026-12-29"), &json!(true)), "{name}: {show}");
        }
        let [a, b] = [&now, &later].map(|show| show["middle"].as_f64().unwrap());
        assert!((a - b).abs() < 25.0, "{a} m, {b} m: ten metres a second");
        assert_eq!(later["fixedAt"], json!(4657.0), "measured three seconds ago");
        for id in [9041, 9042] {
            ask(id, "forget", json!({})).unwrap();
        }
    }

    /// The device may set its clock by the network while they ride.
    #[test]
    fn it_goes_on_with_the_devices_clock_put_back() {
        let id = 9043;
        drive(id, 1040, |_, _| ());
        for t in 1041..=1070 {
            let metres = 45.0 + 10.0 * f64::from(t - 1009);
            let mut q = fix(f64::from(t), metres, 10.0);
            (q["device"], q["fix"]["t"]) = (json!(t - 5), json!(t - 5));
            ask(id, "fix", q).unwrap();
        }
        let show = ask(id, "show", json!({"engine": 4670.0, "device": 1065.0})).unwrap();
        assert!(show["isSeen"] == true && (show["middle"].as_f64().unwrap() - 655.0).abs() < 25.0, "{show}");
        ask(id, "forget", json!({})).unwrap();
    }

    /// The tram of the journey is cancelled, and they take the one that comes in its place at the time of the first: by `select` the first is no plan, and they are never told to be in it.
    #[test]
    fn a_cancelled_tram_is_not_taken_for_the_one_that_runs() {
        let runs = |id: u32, is_cancelled: bool| {
            let leg = json!({"id": "a|2026-12-29", "step": 0, "group": 0, "end": 4840.0, "cancelled": is_cancelled});
            let q = json!({"select": {"legs": [leg], "id": null, "from": 0, "off": -1, "now": 4500.0}});
            let planned = if answer(&q.to_string()).unwrap().is_null() { json!(null) } else { plan() };
            ask(id, "plan", at(900.0, json!({ "plan": planned }))).unwrap();
            let mut hop = plan()["hops"][0].clone();
            hop["onward"] = json!(null);
            let near = json!({"near": [{"id": "b|2026-12-29", "hop": hop, "length": 40, "isLive": true}]});
            let mut ids = std::collections::BTreeSet::new();
            // (they walk to the stop and wait: whoever only stands in the street and goes off may sit in a car at a light)
            for t in 930..=1060 {
                if t % 15 == 0 {
                    ask(id, "know", at(f64::from(t), near.clone())).unwrap();
                }
                let (metres, speed) = if t < 970 {
                    (1.3 * f64::from(t - 970), 1.3)
                } else {
                    ((1000..=t).map(|t| f64::from(t - 1000).min(10.0)).sum(), f64::from(t - 1000).clamp(0.0, 10.0))
                };
                let status = ask(id, "fix", fix(f64::from(t), metres, speed)).unwrap();
                ids.extend(status["id"].as_str().map(String::from));
            }
            ask(id, "forget", json!({})).unwrap();
            ids.into_iter().collect::<Vec<_>>()
        };
        assert_eq!(runs(9046, false), ["a|2026-12-29"], "of two alike the planned one is theirs");
        assert_eq!(runs(9047, true), ["b|2026-12-29"]);
    }

    /// A recording has the times of the tracker's own clock, and an app that asked for that (`clock`) too: it comes to the same.
    #[test]
    fn a_ride_by_the_trackers_own_clock_is_the_same() {
        let (told, own) = (9044, 9045);
        // (each way has a number of its own)
        let ask = |id, what, q| {
            let mut said = ask(id, what, q).unwrap();
            said.as_object_mut().map(|all| all.remove("revision"));
            said
        };
        let mine = |mut q: Value| {
            q.as_object_mut().unwrap().remove("device");
            if let Some(t) = q["fix"]["t"].as_f64() {
                q["fix"]["t"] = json!(t + 3600.0);
            }
            q
        };
        for id in [told, own] {
            ask(id, "plan", at(900.0, json!({ "plan": plan() })));
        }
        for t in 960..=1060 {
            let metres: f64 = (1000..=t).map(|t| f64::from(t - 1000).min(10.0)).sum();
            let q = fix(f64::from(t), metres, f64::from(t - 1000).clamp(0.0, 10.0));
            let a = ask(told, "fix", q.clone());
            let clock = ask(own, "clock", at(f64::from(t), json!({})));
            assert_eq!(clock["now"], json!(f64::from(t) + 3600.0));
            assert_eq!(ask(own, "fix", mine(q)), a, "{t}");
            let show = at(f64::from(t), json!({}));
            assert_eq!(ask(told, "show", show.clone()), ask(own, "show", mine(show)), "{t}");
        }
        for id in [told, own] {
            ask(id, "forget", json!({}));
        }
    }

    /// Out of sight at the stop where they get off only steps tell that they have left it: whether the phone's system counts them or the rules do, from what it feels.
    #[test]
    fn who_walks_away_out_of_sight_has_got_off() {
        let off = |id: u32, walks: bool, how: &str| {
            let mut plan = plan();
            plan["to"] = json!(1);
            ask(id, "plan", at(900.0, json!({ "plan": plan }))).unwrap();
            for t in 960..=1100 {
                let metres = (1000..=t).map(|t| f64::from(t - 1000).min(10.0)).sum::<f64>().min(900.0);
                let speed = if metres < 900.0 { f64::from(t - 1000).clamp(0.0, 10.0) } else { 0.0 };
                ask(id, "fix", fix(f64::from(t), metres, speed)).unwrap();
            }
            assert_eq!(ask(id, "status", at(1100.0, json!({}))).unwrap()["isNearExit"], true);
            let mut out = None::<i32>;
            for t in 1101..=1130 {
                let end = f64::from(t);
                let q = if how == "motion" {
                    let felt = (0..50).map(|k| {
                        let t = end - 1.0 + f64::from(k) / 50.0;
                        let up = 9.81 + if walks { 3.0 * (std::f64::consts::TAU * 2.0 * t).sin() } else { 0.0 };
                        json!({"t": t, "x": 0.6 * up, "y": 0.0, "z": 0.8 * up})
                    });
                    json!({"felt": felt.collect::<Vec<_>>()})
                } else {
                    json!({"steps": if walks { 2 * (t - 1100) } else { 0 }, "t": end})
                };
                let said = ask(id, how, at(end, q)).unwrap();
                out = out.or((!said["gotOff"].is_null()).then_some(t));
            }
            ask(id, "forget", json!({})).unwrap();
            out
        };
        let [counted, felt] = [("step", 9048), ("motion", 9049)].map(|(how, id)| {
            assert_eq!(off(id + 2, false, how), None, "{how}: they sit on");
            off(id, true, how).unwrap()
        });
        assert!(i32::abs(counted - felt) <= 2 && felt < 1115, "{counted} {felt}");
    }

    /// Motion comes in pieces, some twice, and stops while a page is hidden: every step counts once, and a pause is none.
    #[test]
    fn steps_go_on_from_piece_to_piece() {
        let felt = |from: f64, to: f64| -> Vec<Felt> {
            (0..((to - from) * 50.0) as i32)
                .map(|k| {
                    let t = from + f64::from(k) / 50.0;
                    Felt { t, x: 0.0, y: 0.0, z: 9.81 + 3.0 * (std::f64::consts::TAU * 2.0 * t).sin() }
                })
                .collect()
        };
        let told = |pieces: &[Vec<Felt>]| {
            let (mut walk, mut told) = (Walk::default(), vec![]);
            pieces.iter().for_each(|p| walk.take(p, |n, t| told.push((n, t))));
            told
        };
        let whole = told(&[felt(100.0, 110.0)]);
        assert_eq!(whole[0], (0, 100.0), "from here on they are counted");
        assert!((18..=20).contains(&whole.last().unwrap().0), "{whole:?}");
        let parts = told(&[felt(100.0, 104.0), felt(103.0, 107.0), vec![], felt(107.0, 110.0)]);
        assert_eq!(parts.iter().map(|p| p.0).collect::<Vec<_>>(), whole.iter().map(|p| p.0).collect::<Vec<_>>());
        let paused = told(&[felt(100.0, 104.0), felt(164.0, 168.0)]);
        let again = paused.iter().position(|p| p.1 >= 164.0).unwrap();
        assert_eq!(paused[again], (paused[again - 1].0, 164.0), "as many as before it");
        let broken = Felt { t: 101.0, x: f64::NAN, y: 0.0, z: 0.0 };
        assert!(told(&[vec![broken]]).is_empty());
    }

    /// Where they are goes before where the vehicle has them.
    #[test]
    fn a_fresh_fix_far_off_goes_before_the_dot_in_the_vehicle() {
        for (id, metres, far) in [(9030, 140.0, false), (9031, 170.0, true)] {
            let show = |t: f64| ask(id, "show", at(t, json!({}))).unwrap();
            drive(id, 1050, |t, _| drop(show(f64::from(t))));
            let dot: Place = serde_json::from_value(show(1050.0)["dot"].clone()).unwrap();
            let off = json!({"at": offset(dot, 0.0, metres), "accuracy": 6, "t": 1050.5});
            ask(id, "fix", at(1050.5, json!({ "fix": off }))).unwrap();
            assert_eq!(show(1050.5)["elsewhere"], far, "{metres} m");
            assert_eq!(show(1066.0)["elsewhere"], false, "an old one says nothing");
            ask(id, "forget", json!({})).unwrap();
        }
    }

    /// What an app draws of the way holds until `revision` is another one, whatever it asks in between.
    #[test]
    fn a_piece_of_the_way_holds_as_long_as_its_revision() {
        let id = 9007;
        let status = ask(id, "status", at(900.0, json!({}))).unwrap();
        assert_eq!(status["revision"], 0);
        drive(id, 1050, |_, _| ());
        let piece = |metres: &Value| {
            let q = json!({"tracker": id, "metres": metres, "piece": true});
            answer(&json!({ "geometry": q }).to_string()).unwrap()
        };
        let show = |t: f64| ask(id, "show", at(t, json!({}))).unwrap();
        let (was, on) = (show(1050.0), show(1051.0));
        assert!(was["revision"].as_u64().unwrap() > 0 && was["revision"] == on["revision"]);
        let p = piece(&on["middle"]);
        assert_eq!((&p["seq"], &p["hop"]["seq"], &p["hop"]["onward"]["seq"]), (&json!(1), &json!(1), &json!(2)));
        let share = (on["middle"].as_f64().unwrap() - p["start"].as_f64().unwrap()) / p["length"].as_f64().unwrap();
        assert!((share - on["share"].as_f64().unwrap()).abs() < 1e-9);
        let mut late = plan();
        late["hops"][1]["arr"] = 4900.into();
        let new = ask(id, "plan", at(1051.0, json!({ "plan": late }))).unwrap();
        assert_ne!(new["revision"], on["revision"]);
        assert_eq!(piece(&on["middle"])["hop"]["onward"]["arr"], 4900.0);
        assert_ne!(ask(9008, "plan", at(1051.0, json!({ "plan": plan() }))).unwrap()["revision"], new["revision"]);
        for id in [id, 9008] {
            ask(id, "forget", json!({})).unwrap();
        }
    }

    /// Only an app with a survey of the tracks tells of them: it is driven on those, also beyond the last stop, and gets back what it told of.
    #[test]
    fn it_goes_on_the_tracks_that_were_measured() {
        let id = 9020;
        let at = |e: f64, n: f64| offset(ZERO, e, n);
        let fine = |points: &[Place]| crate::geo::encode_at(points, crate::geo::FINE);
        // (the tracks lie 4 m beside the line, and turn to the north beyond the stop)
        let survey = json!({"points": fine(&[at(0.0, 4.0), at(900.0, 4.0)]), "cum": null, "rope": null,
            "tail": fine(&[at(-60.0, 4.0), at(0.0, 4.0)]), "lead": fine(&[at(900.0, 4.0), at(900.0, 64.0)]),
            "before": null, "after": 60.0, "side": [0.0, 0.0, 0.0], "passes": false,
            "levels": [0, 1], "tailLevels": [0, 0], "leadLevels": null, "limits": null});
        // (half of its time gone it is a quarter on)
        let run = json!([[0.0, 0.5, 1.0], [0.0, 0.25, 1.0], [0.5, 0.5, 1.5]]);
        let way = json!({"path": encode(&[at(0.0, 0.0), at(900.0, 0.0)]), "survey": survey, "run": run});
        let hop = json!({"from": at(0.0, 0.0), "to": at(900.0, 0.0), "dep": 1000, "arr": 1100, "seq": 1,
            "mode": "tram", "way": way});
        let ask = |more: Value| {
            let mut q = json!({ "tracker": id });
            q.as_object_mut().unwrap().extend(more.as_object().unwrap().clone());
            answer(&json!({ "geometry": q }).to_string()).unwrap()
        };
        let place = |v: &Value| crate::geo::xy(serde_json::from_value(v["point"].clone()).unwrap(), ZERO);
        let p = ask(json!({"hops": [hop], "metres": 450.0, "piece": true}));
        let (e, n) = place(&p);
        assert!((e - 450.0).abs() < 0.5 && (n - 4.0).abs() < 0.05, "{e} {n}");
        assert_eq!(p["hop"]["way"]["survey"], survey);
        let (e, n) = place(&ask(json!({"metres": 930.0})));
        assert!((e - 900.0).abs() < 0.5 && (n - 34.0).abs() < 0.5, "{e} {n}");
        let (e, n) = place(&ask(json!({"metres": -30.0})));
        assert!((e + 30.0).abs() < 0.5 && (n - 4.0).abs() < 0.05, "{e} {n}");
        let s = ask(json!({"timed": 1050.0}))["s"].as_f64().unwrap();
        assert!(s > 100.0 && s < 400.0, "by the table of the train and not in the middle: {s}");
        SESSIONS.end(id);
    }

    /// The app says how it draws the vehicle once it is clear which one it is: that comes to the same as if it had said so before.
    #[test]
    fn a_map_that_is_asked_afterwards_makes_no_other_ride() {
        let ends = [false, true].map(|probe| {
            let (id, mut asked) = (9010 + u32::from(probe), 0);
            ask(id, "plan", at(900.0, json!({ "plan": plan() }))).unwrap();
            for t in 960..1050 {
                let metres: f64 = (1000..=t).map(|t| f64::from(t - 1000).min(10.0)).sum();
                let mut q = fix(f64::from(t), metres, f64::from(t - 1000).clamp(0.0, 10.0));
                let shown = json!([{"id": "a|2026-12-29", "seq": 1, "share": 0.0}]);
                q["probe"] = probe.into();
                if !probe {
                    q["shown"] = shown.clone();
                }
                if ask(id, "fix", q).unwrap()["needsMap"] == true {
                    asked += 1;
                    ask(id, "attach", at(f64::from(t), json!({ "shown": shown }))).unwrap();
                }
                ask(id, "show", at(f64::from(t), json!({}))).unwrap();
            }
            assert_eq!(asked, i32::from(probe), "once, and only who offers to say it");
            let on = ask(id, "show", at(1050.0, json!({}))).unwrap();
            ask(id, "forget", json!({})).unwrap();
            ["middle", "speed", "seat", "late"].map(|k| on[k].as_f64().unwrap())
        });
        assert_eq!(ends[0], ends[1]);
    }

    /// The train that goes on under another number is told of long before it does.
    #[test]
    fn it_goes_on_as_the_next_one_where_that_begins() {
        let mut next = plan();
        let east = |m: f64| offset(ZERO, m, 0.0);
        next["id"] = "b|2026-12-29".into();
        next["follows"] = "a|2026-12-29".into();
        next["hops"] = json!([{"from": east(1800.0), "to": east(2700.0), "dep": 4840, "arr": 4940, "seq": 3, "mode": "tram",
            "way": {"path": encode(&[east(1800.0), east(2700.0)])}}]);
        (next["from"], next["to"]) = (2.into(), 3.into());
        let (id, mut since) = (9005, None);
        drive(id, 1220, |t, status| {
            if t == 1050 {
                let status = ask(id, "plan", at(1050.0, json!({ "plan": next }))).unwrap();
                assert_eq!(status["id"], "a|2026-12-29", "it is not there yet");
            }
            assert!(status["gotOff"].is_null());
            if status["id"] == "b|2026-12-29" {
                since = since.or(Some(t));
            }
        });
        // (1800 m on at 1185)
        assert!(since.is_some_and(|t| (1175..1195).contains(&t)), "{since:?}");
        ask(id, "forget", json!({})).unwrap();
    }

    /// Nothing of a question gets into an error: it may stand in a log.
    #[test]
    fn an_error_says_nothing_of_where_they_are() {
        let wrong = [
            ("fix", at(1.0, json!({"fix": {"at": [46.123456, 7.654321], "accuracy": "46.123456", "t": 1}}))),
            ("fix", at(1.0, json!({"fix": {"at": 46.123456}}))),
            ("know", at(1.0, json!({"near": [{"id": "46.123456"}]}))),
            ("46.123456", at(1.0, json!({}))),
            ("fix", json!({"engine": "46.123456"})),
        ];
        for (what, with) in wrong {
            let why = ask(9003, what, with).unwrap_err();
            assert!(!why.contains("46") && !why.contains("654"), "{why}");
        }
        ask(9003, "forget", json!({})).unwrap();
    }
}
