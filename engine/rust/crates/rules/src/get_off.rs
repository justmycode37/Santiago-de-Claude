//! The second notice of each ride: that they have to get off now, as the vehicle comes into their stop. The first one ("Next stop") is each app's own.
//! By the true place of the vehicle where the phone has that, else by the time it is expected there: that one is booked ahead, and so it comes although the app sleeps or was ended.
//! `follow` keeps the book, and the app what is in it over its own end. The words are the app's.
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;

/// So long before the arrival (s): it is about to halt.
const LEAD_S: f64 = 8.0;
/// One moved by less than this (s) stays as it is booked, or by less than this share of the time until it comes: the further ahead it is, the less a few seconds matter.
const MOVE_S: f64 = 4.0;
const MOVE_SHARE: f64 = 0.05;
/// A train that stands for so long (s), so near (m), is there.
const STANDS_S: f64 = 8.0;
const STANDS_M: f64 = 200.0;
/// So fast it gets up to its usual speed (m/s²).
const PULL: f64 = 0.6;
/// One that was too early does not come again sooner than so (s).
const AGAIN_S: f64 = 60.0;
/// So long after the arrival who has got off unheard is still told (s).
const LATE_S: f64 = 90.0;

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub(super) struct State(BTreeMap<String, Ride>);

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct Ride {
    /// When it is booked for; taken back; and when it came.
    fire: f64,
    #[serde(default)]
    is_off: bool,
    came: Option<f64>,
    /// It came with the vehicle seen at the stop: that was it.
    #[serde(default)]
    is_right: bool,
}

/// What is known of a ride that they are to get off.
#[derive(Clone)]
#[cfg_attr(test, derive(Deserialize, Serialize), serde(rename_all(deserialize = "camelCase")))]
pub(super) struct Look {
    pub(super) key: String,
    /// When the vehicle is expected at the stop.
    pub(super) arrives: f64,
    /// It is wanted, and still ahead of them; they were on it, and have got off at its stop.
    pub(super) is_ahead: bool,
    #[cfg_attr(test, serde(default))]
    pub(super) was_on: bool,
    /// The vehicle is known to stand at their stop.
    #[cfg_attr(test, serde(default))]
    pub(super) is_there: bool,
    /// By its place it is far from there still.
    #[cfg_attr(test, serde(default))]
    pub(super) is_far: bool,
    /// By a fix of this moment.
    pub(super) seen: Option<Seen>,
}

#[derive(Clone, Copy)]
#[cfg_attr(test, derive(Deserialize, Serialize))]
pub(super) struct Seen {
    /// Metres left to their stop, and how fast it goes (m/s).
    pub(super) left: f64,
    #[cfg_attr(test, serde(default))]
    pub(super) speed: f64,
    /// How fast it goes from the stop before theirs to theirs, all in all.
    pub(super) usual: Option<f64>,
    /// For how long (s) a train has stood of which its own tracker knows nothing.
    pub(super) stood: Option<f64>,
    /// Its time at their stop, where `arrives` is a later guess by its place: that one stays ahead of a train that stands short of the stop's point.
    pub(super) due: Option<f64>,
}

#[derive(Debug, PartialEq)]
#[cfg_attr(test, derive(Serialize), serde(rename_all = "camelCase"))]
pub(super) enum Order {
    /// `at`: null: at once.
    Book {
        key: String,
        at: Option<f64>,
    },
    Cancel {
        key: String,
    },
}

impl Look {
    /// One that waits at the lights before it is not there, whatever its times say; one that brakes some ten seconds from there is.
    pub(super) fn measured(mut self, now: f64) -> Self {
        if let Some(Seen { left, speed, usual, stood, due }) = self.seen {
            // (within its own length of their stop, from its time on: in its last coach they are far behind the stop's point)
            let stands = stood.is_some_and(|s| s >= STANDS_S) && left < STANDS_M && now >= due.unwrap_or(self.arrives);
            self.is_there |= !self.is_far && stands;
            // (it goes on as fast as it does by its times, and has to get up to that first)
            let usual = usual.unwrap_or(0.0).min(60.0).max(speed).max(4.0);
            let speeds_up = left / usual + (usual - speed).powi(2) / (2.0 * PULL * usual);
            self.arrives = self.arrives.max(now + (left / speed.max(4.0)).min(speeds_up));
            self.is_there |= !self.is_far && left < (6.0 * speed).clamp(30.0, 150.0);
        }
        self.is_far &= !self.is_there;
        self
    }
}

impl State {
    /// The keys of those that are to be said now, by a device that says them itself. When it was asleep, obsolete alarms go before the book is looked at.
    /// A late one remains valid while the vehicle is still close.
    pub(super) fn due(&mut self, looks: &[Look], now: f64) -> Vec<String> {
        let mut due = vec![];
        for l in looks {
            let Some(r) = self.0.get(&l.key) else { continue };
            if !l.is_ahead || r.is_off || r.came.is_some() || r.fire > now {
                continue;
            }
            if now - r.fire <= 3. || !l.is_far && l.arrives - now < 10. && now - l.arrives <= LATE_S {
                due.push(l.key.clone())
            } else {
                self.0.remove(&l.key);
            }
        }
        due
    }

    /// It has been said that they are to get off this ride now, and nothing has taken that back.
    pub(super) fn is_said(&self, key: &str) -> bool {
        self.0.get(key).is_some_and(|r| !r.is_off && r.came.is_some())
    }

    pub(super) fn said(&self) -> impl Iterator<Item = &String> {
        self.0.keys().filter(|key| self.is_said(key))
    }

    /// Nothing is followed any more.
    pub(super) fn stop(&mut self) -> Vec<Order> {
        let open = std::mem::take(&mut self.0).into_iter().filter(|(_, r)| !r.is_off);
        open.map(|(key, _)| Order::Cancel { key }).collect()
    }

    /// The clock was put right by so much. What is booked stays for its moment, and has to be booked anew on the device.
    pub(super) fn moved(&mut self, by: f64) {
        for r in self.0.values_mut() {
            r.came = r.came.map(|t| t + by);
        }
    }

    /// What is to be booked, said or taken back. `is_anew`: all of it is booked again, the device has forgotten what was.
    pub(super) fn sync(&mut self, looks: Vec<Look>, is_anew: bool, now: f64) -> Vec<Order> {
        let mut out = Vec::new();
        let looks: Vec<_> = looks.into_iter().map(|l| l.measured(now)).collect();
        for l in &looks {
            self.look(l, is_anew, now, &mut out);
        }
        self.0.retain(|key, r| {
            let is_kept = looks.iter().any(|l| l.key == *key);
            if !is_kept && !r.is_off && r.came.is_none() {
                out.push(Order::Cancel { key: key.clone() });
            }
            is_kept
        });
        out
    }

    fn look(&mut self, l: &Look, is_anew: bool, now: f64, out: &mut Vec<Order>) {
        let had = self.0.get(&l.key).cloned();
        // (one booked has come by now, without a word to the app)
        if let Some(r) = self.0.get_mut(&l.key).filter(|r| r.came.is_none() && !r.is_off && r.fire <= now) {
            r.came = Some(r.fire);
        }
        let came = self.0.get(&l.key).and_then(|r| r.came);
        let said = Ride { fire: now, is_off: false, came: Some(now), is_right: l.is_there };
        if !l.is_ahead {
            let Some(had) = had.filter(|r| !r.is_off && came.is_none()) else { return };
            // (they are off it before anybody has said so: rather late than never)
            if l.was_on && now - l.arrives < LATE_S {
                return self.book(l, said, None, out);
            }
            self.0.insert(l.key.clone(), Ride { is_off: true, ..had });
            out.push(Order::Cancel { key: l.key.clone() });
            return;
        }
        if l.is_there {
            match self.0.get_mut(&l.key).filter(|_| came.is_some()) {
                Some(r) => r.is_right = true,
                None => self.book(l, said, None, out),
            }
            return;
        }
        // (by the times alone, and the stop is far off still: it comes again)
        if came.is_some_and(|came| !l.is_far || had.as_ref().is_some_and(|r| r.is_right) || now - came >= 1800.0) {
            return;
        }
        let soonest = now + if l.is_far { 20.0 } else { 1.0 };
        let fire = (l.arrives - LEAD_S).max(soonest).max(came.map_or(0.0, |came| came + AGAIN_S));
        let stays = match &had {
            // (what should have come long ago and never did is of no use to somebody who starts to follow now)
            None => now - l.arrives > LATE_S && !l.is_far,
            Some(r) => {
                r.came.is_none()
                    && !r.is_off
                    && !is_anew
                    && (r.fire - fire).abs() < MOVE_S.max(MOVE_SHARE * (r.fire - now))
            }
        };
        if !stays {
            self.book(l, Ride { fire, is_off: false, came: None, is_right: false }, Some(fire), out);
        }
    }

    fn book(&mut self, l: &Look, ride: Ride, at: Option<f64>, out: &mut Vec<Order>) {
        self.0.insert(l.key.clone(), ride);
        out.push(Order::Book { key: l.key.clone(), at });
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::{json, Value};

    /// A ride to a stop 4 km on, due there at minute 20, as an app looks at it once a second.
    #[derive(Default)]
    struct App {
        state: Value,
    }

    impl App {
        fn look(&mut self, now: f64, more: Value) -> Vec<String> {
            let mut look = json!({"key": "a", "arrives": 1200, "isAhead": true});
            look.as_object_mut().unwrap().extend(more.as_object().unwrap().clone());
            self.sync(json!({"looks": [look], "now": now}))
        }
        fn sync(&mut self, mut q: Value) -> Vec<String> {
            let mut state = self.read();
            let looks = serde_json::from_value(q["looks"].take()).unwrap();
            let orders = state.sync(looks, q["isAnew"] == true, q["now"].as_f64().unwrap());
            self.said(&state, orders)
        }
        fn read(&self) -> State {
            serde_json::from_value(self.state.clone()).unwrap_or_default()
        }
        fn said(&mut self, state: &State, orders: Vec<Order>) -> Vec<String> {
            self.state = json!(state);
            let say = |o: &Value| match o["book"].as_object() {
                Some(b) => b["at"].as_f64().map_or("now".into(), |t| t.to_string()),
                None => format!("-{}", o["cancel"]["key"].as_str().unwrap()),
            };
            orders.iter().map(|o| say(&json!(o))).collect()
        }
        /// Along the way to a metre of it, a fix a second.
        fn ride(&mut self, mut now: f64, from: f64, to: f64, speed: f64) -> Vec<String> {
            let (mut at, mut out) = (from, vec![]);
            while at < to {
                (at, now) = ((at + speed).min(to), now + 1.0);
                let left = 4000.0 - at;
                out.extend(self.look(now, json!({"isFar": left > 400.0, "seen": {"left": left, "speed": speed}})));
            }
            out
        }
        fn came(&self) -> bool {
            self.state["a"]["came"].is_number()
        }
        /// It came as the vehicle was about to halt, said at once or booked for then.
        fn came_at(&self, halts: f64) {
            let came = self.state["a"]["came"].as_f64().unwrap();
            assert!((3.0..12.0).contains(&(halts - came)) && self.state["a"]["isRight"] == true, "{:?}", self.state);
        }
    }

    #[test]
    fn it_comes_once_on_a_ride() {
        let mut app = App::default();
        assert_eq!(app.look(0.0, json!({})), ["1192"]);
        assert!(app.look(1.0, json!({})).is_empty(), "booked");
        let said = app.ride(1130.0, 3500.0, 3990.0, 12.0);
        assert_eq!(said.iter().filter(|s| *s == "now").count(), 1, "{said:?}");
        assert!(app.look(1180.0, json!({"isThere": true})).is_empty(), "once");
    }

    /// Five minutes late, and nobody says so: not by the clock, but where it halts.
    #[test]
    fn a_late_one_is_not_said_by_the_clock() {
        let mut app = App::default();
        app.look(0.0, json!({}));
        app.ride(1100.0, 1500.0, 1900.0, 5.0);
        let on = app.ride(1195.0, 1900.0, 2600.0, 8.0);
        assert!(!on.contains(&"now".into()) && !app.came(), "{on:?}");
        app.ride(1290.0, 2600.0, 3990.0, 12.0);
        app.came_at(1290.0 + 1400.0 / 12.0);
    }

    /// No fix since the stop before: it comes by its time although the app sleeps; and where the stop is far off still, again.
    #[test]
    fn in_a_tunnel_it_comes_by_its_time() {
        let mut app = App::default();
        app.look(1100.0, json!({}));
        assert_eq!(app.state["a"]["fire"], 1192.0);
        assert!(app.look(1230.0, json!({})).is_empty(), "it has come");
        assert!(app.came());
        assert!(!app.ride(1240.0, 2600.0, 2700.0, 10.0).contains(&"now".into()));
        app.ride(1250.0, 2700.0, 3990.0, 12.0);
        app.came_at(1250.0 + 1300.0 / 12.0);
    }

    /// Underground no fix says where it is, but the vehicle is known to stand there.
    #[test]
    fn it_comes_where_the_vehicle_stands() {
        let mut app = App::default();
        app.look(1100.0, json!({}));
        assert_eq!(app.look(1101.0, json!({"isThere": true})), ["now"]);
        assert_eq!(app.state["a"]["isRight"], true);
        assert!(app.look(1200.0, json!({"isFar": true})).is_empty(), "that was it");
    }

    #[test]
    fn who_is_off_unheard_is_told() {
        let mut app = App::default();
        app.look(1100.0, json!({}));
        assert_eq!(app.look(1161.0, json!({"isAhead": false, "wasOn": true})), ["now"]);
        assert!(app.look(1162.0, json!({"isAhead": false, "wasOn": true})).is_empty());
        // (nor who has got off before it, or long after)
        let mut app = App::default();
        app.look(400.0, json!({}));
        assert_eq!(app.look(500.0, json!({"isAhead": false})), ["-a"]);
    }

    /// It waits at the lights 1200 m before the stop: from there it needs a minute and a half, and not the five of its pace now.
    #[test]
    fn one_that_stands_gets_up_to_its_usual_speed() {
        let mut app = App::default();
        let on = |speed: i32| json!({"isFar": true, "seen": {"left": 1200, "speed": speed, "usual": 15}});
        app.look(1190.0, on(0));
        let fire = app.state["a"]["fire"].as_f64().unwrap();
        assert!((fire - (1190.0 + 1200.0 / 15.0 + 12.5 - LEAD_S)).abs() < 0.01, "{fire}");
    }

    /// In the last coach they are 150 m behind the stop's point.
    #[test]
    fn a_train_that_stands_from_its_time_on_is_there() {
        let on = |stood: i32| json!({"seen": {"left": 150, "speed": 0, "stood": stood}});
        for (now, stood, comes) in [(1150.0, 20, false), (1201.0, 4, false), (1201.0, 9, true)] {
            let said = App::default().look(now, on(stood));
            assert_eq!(said == ["now"], comes, "{now} {stood}: {said:?}");
        }
    }

    #[test]
    fn it_is_taken_back_and_kept() {
        let mut app = App::default();
        app.look(0.0, json!({}));
        assert_eq!(app.look(1.0, json!({"isAhead": false})), ["-a"]);
        assert!(app.look(2.0, json!({"isAhead": false})).is_empty());
        assert_eq!(app.look(3.0, json!({})), ["1192"]);
        assert_eq!(app.look(4.0, json!({"arrives": 1203})), [] as [&str; 0], "too little to move it");
        assert_eq!(app.look(5.0, json!({"arrives": 1260})), ["1252"]);
        let anew = json!({"looks": [{"key": "a", "arrives": 1260, "isAhead": true}], "isAnew": true, "now": 6});
        assert_eq!(app.sync(anew), ["1252"]);
        // (kept while the app was closed: read again it is the same)
        let kept: State = serde_json::from_str(&app.state.to_string()).unwrap();
        assert_eq!(serde_json::to_value(kept).unwrap(), app.state);
        let mut gone = App { state: app.state.clone() };
        assert_eq!(gone.sync(json!({"looks": [], "now": 7})), ["-a"]);
        let mut state = app.read();
        let orders = state.stop();
        assert_eq!(app.said(&state, orders), ["-a"]);
        assert_eq!(app.state, json!({}));
    }

    #[test]
    fn what_is_long_over_is_not_said_to_who_begins_now() {
        assert!(App::default().look(1300.0, json!({})).is_empty());
    }
}
