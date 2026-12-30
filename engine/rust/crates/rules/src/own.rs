//! Which vehicle someone is in, seconds after it leaves, and where it is by the phone's own movement: which it is, where in it they sit, when it is at its next stops, and when they have got off.
//! `{"own":{"tracker":1,"ask":"fix","with":{"engine":…,"device":…,"fix":{…}}}}`: README.md lists what can be asked. Each tracker is kept here until `forget` is asked: its ways and fixes are too much to be handed to and fro with each fix.
//! All of it stays on the device. An error says what was wrong with a question, never what stood in it.
mod clock;
mod detect;
mod filter;
#[cfg(test)]
mod golden;
mod hop;
pub(super) mod motion;
mod ride;
mod sense;
mod start;
mod times;
mod tracker;
mod way;

use crate::geo::{bearing, Place};
use clock::Clock;
use hop::{Near, Plan};
use sense::Sense;
use serde::de::DeserializeOwned;
use serde::Deserialize;
use serde_json::{json, value::RawValue, Value};
use std::collections::{BTreeMap, HashMap};
use std::sync::{Arc, Mutex, PoisonError};
use times::Times;
use tracker::{Drawn, Tracker};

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

#[derive(Deserialize)]
pub struct Question {
    tracker: u32,
    ask: String,
    with: Option<Box<RawValue>>,
}

/// The engine's clock as the last answer has it, and the device's (s).
#[derive(Clone, Copy, Deserialize)]
struct At {
    engine: f64,
    device: f64,
}

#[derive(Deserialize)]
struct Know {
    near: Vec<Near>,
}

#[derive(Deserialize)]
struct Planned {
    plan: Option<Plan>,
}

/// Nothing is said of what is not known; times are the device's (s).
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Seen {
    at: Place,
    accuracy: f64,
    t: f64,
    speed: Option<f64>,
    course: Option<f64>,
    speed_accuracy: Option<f64>,
}

#[derive(Deserialize)]
struct TakeFix {
    fix: Seen,
    #[serde(default)]
    shown: BTreeMap<String, (i64, f64)>,
    dot: Option<Place>,
}

#[derive(Deserialize)]
struct Step {
    n: u32,
    up: Option<f64>,
    /// When they were counted (s of the device).
    t: Option<f64>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Walks {
    /// What the phone has counted there, where it does.
    steps: Option<u32>,
    #[serde(default)]
    is_proven: bool,
}

#[derive(Default)]
struct Session {
    tracker: Tracker,
    clock: Clock,
    sense: Sense,
    said: Times,
}

type Sessions = HashMap<u32, Arc<Mutex<Session>>>;
static SESSIONS: Mutex<Option<Sessions>> = Mutex::new(None);

pub fn answer(q: Question) -> Result<Value, String> {
    let mut all = SESSIONS.lock().unwrap_or_else(PoisonError::into_inner);
    let sessions = all.get_or_insert_default();
    if q.ask == "forget" {
        sessions.remove(&q.tracker);
        return Ok(Value::Null);
    }
    let session = sessions.entry(q.tracker).or_default().clone();
    drop(all);
    let with = q.with.as_deref().map_or("{}", RawValue::get);
    let mut session = session.lock().unwrap_or_else(PoisonError::into_inner);
    session.ask(&q.ask, with)
}

/// (serde's own words may quote what they could not read: a place, a time)
fn read<T: DeserializeOwned>(with: &str) -> Result<T, String> {
    serde_json::from_str(with).map_err(|e| format!("cannot be read, column {}", e.column()))
}

impl Session {
    fn ask(&mut self, ask: &str, with: &str) -> Result<Value, String> {
        let at: At = read(with)?;
        if !(at.engine.is_finite() && at.device.is_finite()) {
            return Err("no time".into());
        }
        // (all of a question is read before any of it counts)
        match ask {
            "know" => {
                let q: Know = read(with)?;
                let now = self.now(at);
                self.tracker.know(q.near, now);
            }
            "plan" => self.tracker.plan(read::<Planned>(with)?.plan),
            "fix" => {
                let q: TakeFix = read(with)?;
                let f = q.fix;
                // (its time as the engine's clock has it)
                let time = (f.t + self.now(at) - at.device) * 1000.0;
                let (speed, course) = (f.speed.filter(|v| *v >= 0.0), f.course.filter(|c| *c >= 0.0));
                let speed_accuracy = f.speed_accuracy.filter(|a| *a > 0.0);
                let fix = Fix { at: f.at, accuracy: f.accuracy, time, speed, course, speed_accuracy };
                if f.accuracy >= 0.0 {
                    self.sense.take(&fix);
                    self.tracker.take(&fix, &Drawn { shown: q.shown, dot: q.dot });
                }
            }
            "step" => {
                let q: Step = read(with)?;
                let ago = q.t.map_or(0.0, |t| (t - at.device).min(0.0));
                let t = self.now(at) + ago;
                self.tracker.step(q.n, q.up, t);
            }
            "walks" => {
                let q: Walks = read(with)?;
                let now = self.now(at);
                let left = self.tracker.walks(now, q.steps, q.is_proven);
                return Ok(json!({ "left": left, "status": self.status(now) }));
            }
            "show" => {
                let now = self.now(at);
                return Ok(self.show(now));
            }
            "times" => {
                let now = self.now(at);
                let times = self.tracker.times(now);
                let Some(ride) = &self.tracker.ride else { return Ok(Value::Null) };
                return Ok(
                    json!({ "id": ride.id, "isSeen": ride.is_seen(now), "times": self.said.take(&times, &ride.id) }),
                );
            }
            // The time was set to another one, or the app may not know where they are any more: only the plan stays.
            "reset" => {
                let plan = self.tracker.plan.take();
                *self = Self::default();
                self.tracker.plan(plan);
            }
            "status" => {}
            _ => return Err("no such question".into()),
        }
        let now = self.now(at);
        Ok(self.status(now))
    }

    fn now(&mut self, at: At) -> f64 {
        self.clock.now(at.engine, at.device)
    }

    fn status(&mut self, now: f64) -> Value {
        self.tracker.forget_old(now);
        let t = &self.tracker;
        let ride = t.ride.as_ref();
        let is_going = t.is_going(now);
        json!({
            "id": ride.map(|r| &r.id),
            "isTrial": t.trial.is_some(),
            "isSure": t.is_sure(now),
            "isLooking": t.is_looking(),
            "isGoing": is_going,
            "isSeen": ride.is_some_and(|r| r.is_seen(now)),
            "isUnderWay": t.is_under_way(now),
            "isNearExit": t.is_near_exit(now),
            "wantsGps": self.sense.wants(is_going, now),
            "waits": ride.and_then(|r| r.waits()),
            "stands": t.stands(now).map(|seq| json!({ "seq": seq })),
            "isAboard": t.is_aboard(now),
            "out": t.out,
            "gotOff": t.got_off,
            "gotOffEarly": t.got_off_early,
        })
    }

    /// Where it is drawn now: how far along which hop, the place of its middle and its course; and where the traveller is in it.
    fn show(&mut self, now: f64) -> Value {
        let Some(on) = self.tracker.show(now) else { return Value::Null };
        let Some(r) = &self.tracker.ride else { return Value::Null };
        let (Some(mark), Some(at)) = (r.way.mark(on.s), r.way.point(on.s)) else { return Value::Null };
        let ends = r.way.point(on.s - 5.0).zip(r.way.point(on.s + 5.0));
        json!({
            "id": r.id,
            "seq": mark.seq,
            "share": mark.share.clamp(0.0, 1.0),
            "at": at,
            "course": ends.map(|(a, b)| bearing(a, b)),
            "speed": on.v,
            "seat": on.seat,
            "dot": self.tracker.place(0.0),
            "jumped": on.jumped,
            "isEntering": r.is_entering(),
            "isSeen": r.is_seen(now),
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::geo::{encode, offset};

    const ZERO: Place = Place { lat: 46.95, lon: 7.44 };

    fn ask(tracker: u32, what: &str, with: Value) -> Result<Value, String> {
        answer(serde_json::from_value(json!({"tracker": tracker, "ask": what, "with": with})).unwrap())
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
            assert_eq!(show.is_null(), known.is_none());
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

    #[test]
    fn without_a_map_it_ends_too() {
        for what in ["status", "times"] {
            let id = 9004;
            drive(id, 1050, |_, _| ());
            assert_eq!(ask(id, "status", at(1100.0, json!({}))).unwrap()["id"], "a|2026-12-29");
            let late = at(1050.0 + 3700.0, json!({}));
            let said = ask(id, what, late).unwrap();
            assert!(if what == "times" { said.is_null() } else { said["id"].is_null() }, "{said}");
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
