//! Build tracker input from the last engine answer, and patch only the displayed copy.
use super::hop::{Hop, HopWay, Path, Plan};
use super::motion::Mode;
use super::times::Time;
use crate::geo::Place;
use serde::{Deserialize, Serialize};

/// So many stops before the one where they get on and after the one where they get off are known too.
const STOPS_BEFORE: usize = 3;
const STOPS_AFTER: usize = 1;

/// A stop of a trip. Times are Unix seconds on the engine's clock.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Call {
    seq: i64,
    pos: Option<Place>,
    arr: Option<f64>,
    dep: Option<f64>,
    skipped: bool,
    live: bool,
    on_request: bool,
    aimed_arr: Option<u32>,
    aimed_dep: Option<u32>,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Service {
    pub id: String,
    calls: Vec<Call>,
    path: Vec<Place>,
    path_at: Vec<usize>,
    state: i32,
    age: Option<i32>,
    observed: Option<i64>,
    inaccurate: bool,
    congestion: bool,
}
impl Service {
    /// Seen at one of its stops within the last minutes: it is not a quarter of an hour elsewhere.
    fn sure(&self) -> bool {
        !self.inaccurate
            && !self.congestion
            && self.age.is_some_and(|age| age <= 300)
            && (self.state == 1 || self.state == 2 && self.observed.is_some())
    }
    fn hops(&self, mode: Mode, span: std::ops::Range<usize>) -> Vec<Hop> {
        let at = &self.path_at;
        let has_way = self.path.len() > 1
            && at.len() == self.calls.len()
            && at[span.clone()].iter().all(|k| *k < self.path.len())
            && at[span.clone()].windows(2).all(|w| w[0] <= w[1]);
        let stops: Vec<_> = span.filter(|&k| !self.calls[k].skipped && self.calls[k].pos.is_some()).collect();
        let mut last = f64::NEG_INFINITY;
        stops
            .windows(2)
            .filter_map(|w| {
                let (a, b) = (w[0], w[1]);
                let (from, to) = (&self.calls[a], &self.calls[b]);
                let dep = from.dep.or(from.arr)?.max(last);
                let arr = to.arr.or(to.dep)?.max(dep);
                last = arr;
                let path = (has_way && at[a] < at[b]).then(|| Path::laid(self.path[at[a]..=at[b]].to_vec()).into());
                Some(Hop {
                    from: from.pos?,
                    to: to.pos?,
                    dep,
                    arr,
                    seq: to.seq,
                    mode,
                    on_request: to.on_request,
                    way: HopWay { path, ..Default::default() },
                    behind: None,
                    onward: None,
                    name: None,
                    marks: Default::default(),
                })
            })
            .collect()
    }
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
pub struct Prepare {
    leg: Service,
    trip: Option<Service>,
    mode: Mode,
    length: f64,
    follows: Option<String>,
    from: i64,
    to: i64,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize)]
pub struct Prepared {
    plan: Option<Plan>,
    sure: bool,
}
impl Prepare {
    pub fn build(self) -> Prepared {
        let trip = self.trip.filter(|t| t.id == self.leg.id);
        let sure = trip.as_ref().is_some_and(Service::sure);
        let mut hops = vec![];
        if let Some(t) = &trip {
            let a = t.calls.iter().position(|c| c.seq == self.from);
            let b = t.calls.iter().rposition(|c| c.seq == self.to);
            if let (Some(a), Some(b)) = (a, b) {
                if a < b && t.path_at.len() == t.calls.len() {
                    let span = a.saturating_sub(STOPS_BEFORE)..(b + 1 + STOPS_AFTER).min(t.calls.len());
                    hops = t.hops(self.mode, span);
                }
            }
        }
        let from_trip = !hops.is_empty();
        if !from_trip {
            hops = self.leg.hops(self.mode, 0..self.leg.calls.len());
        }
        let is_live = if from_trip {
            trip.is_some_and(|t| matches!(t.state, 1 | 2))
        } else {
            self.leg.calls.iter().any(|c| c.live)
        };
        let plan = (!hops.is_empty()).then_some(Plan {
            id: self.leg.id,
            hops,
            length: self.length,
            is_live,
            follows: self.follows,
            is_sure: from_trip && sure,
            from: Some(self.from),
            to: Some(self.to),
        });
        Prepared { plan, sure }
    }
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Correct {
    calls: Vec<Call>,
    times: Vec<Time>,
    is_seen: bool,
    state: i32,
}
/// A time is another one by more than what is worth drawing all anew for (s).
const NEWS_S: f64 = 15.0;

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Patch {
    index: usize,
    arr: Option<u32>,
    dep: Option<u32>,
    aimed_arr: Option<u32>,
    aimed_dep: Option<u32>,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize)]
pub struct Correction {
    pub news: bool,
    pub patches: Vec<Patch>,
    pub state: i32,
}
impl Correct {
    pub fn apply(self) -> Correction {
        let mut news = false;
        let patches = self
            .calls
            .iter()
            .enumerate()
            .filter(|(_, c)| !c.skipped)
            .filter_map(|(index, c)| {
                let t = self.times.iter().find(|t| t.seq == c.seq)?;
                news |= c.arr.is_some_and(|a| (a - t.arr).abs() >= NEWS_S);
                let arr = c.arr.map(|_| t.arr as u32);
                let dep = c.dep.and(t.dep).map(|d| d as u32);
                Some(Patch {
                    index,
                    arr,
                    dep,
                    aimed_arr: c.aimed_arr.or(c.arr.map(|a| a as u32)),
                    aimed_dep: c.aimed_dep.or(dep.and(c.dep).map(|d| d as u32)),
                })
            })
            .collect();
        let state = if self.is_seen || self.state == 1 { 1 } else { 2 };
        Correction { news, patches, state }
    }
}

/// Each through service has the same group index. A rider may be in a
/// different group than the one inferred by the journey clock.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
pub struct Leg {
    id: String,
    group: usize,
    step: usize,
    end: Option<f64>,
    /// It does not run: nobody sits in it, and no other one is taken for it.
    cancelled: bool,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
pub struct Select {
    legs: Vec<Leg>,
    off: i32,
    from: usize,
    id: Option<String>,
    now: f64,
}
impl Select {
    /// The ride they sit in, else the next one. None where that one is cancelled: whatever comes in its place has to show itself, and a later ride is not looked for in it.
    pub fn index(&self) -> Option<usize> {
        let mut ahead = self.legs.iter().filter(|l| l.step as i64 > self.off as i64);
        let group = ahead
            .clone()
            .find(|l| Some(&l.id) == self.id.as_ref())
            .or_else(|| ahead.find(|l| l.step >= self.from))?
            .group;
        let same: Vec<_> = self.legs.iter().enumerate().filter(|(_, l)| l.group == group).collect();
        // (known to go on under the next number, they are not in the one before any more, whatever its times say)
        let on = same.iter().position(|(_, l)| Some(&l.id) == self.id.as_ref()).unwrap_or(0);
        let now = same[on..].iter().find(|(_, l)| l.end.is_none_or(|e| e > self.now)).or(same.last());
        now.filter(|(_, l)| !l.cancelled).map(|(i, _)| *i)
    }
}

#[cfg(test)]
mod tests {
    use super::super::answer;
    use serde_json::{json, Value};

    fn call(seq: i64, t: u32) -> Value {
        json!({"seq": seq, "pos": [46.95, 7.44 + 0.01 * seq as f64], "arr": t - 20, "dep": t, "skipped": false,
            "live": false, "onRequest": seq == 6})
    }
    /// A trip with nine stops; they ride from the fourth to the sixth.
    fn trip(id: &str, more: Value) -> Value {
        let calls: Vec<_> = (0..9).map(|k| call(k, 1000 + 100 * k as u32)).collect();
        let path: Vec<_> = calls.iter().map(|c| c["pos"].clone()).collect();
        let mut t = json!({"id": id, "calls": calls, "path": path, "pathAt": (0..9).collect::<Vec<_>>(), "state": 2,
            "age": 40, "observed": 2, "inaccurate": false, "congestion": false});
        t.as_object_mut().unwrap().extend(more.as_object().unwrap().clone());
        t
    }
    fn prepare(trip: Value) -> Value {
        let leg = json!({"id": "a", "calls": [call(4, 1400), call(5, 1500), call(6, 1600)], "path": [], "pathAt": [],
            "state": 0, "inaccurate": false, "congestion": false});
        let q = json!({"leg": leg, "trip": trip, "mode": "tram", "length": 40, "from": 4, "to": 6});
        answer(&json!({ "prepare": q }).to_string()).unwrap()
    }
    fn seqs(p: &Value) -> Vec<i64> {
        p["plan"]["hops"].as_array().unwrap().iter().map(|h| h["seq"].as_i64().unwrap()).collect()
    }

    #[test]
    fn a_plan_goes_by_the_trip_else_by_the_journey() {
        let p = prepare(trip("a", json!({})));
        assert_eq!(seqs(&p), [2, 3, 4, 5, 6, 7], "three stops before theirs, one after");
        assert!(p["sure"] == true && p["plan"]["isSure"] == true && p["plan"]["isLive"] == true);
        assert!(p["plan"]["hops"][0]["way"]["path"].is_string() && p["plan"]["hops"][4]["onRequest"] == true);
        for t in [Value::Null, trip("b", json!({}))] {
            let p = prepare(t);
            assert_eq!(seqs(&p), [5, 6]);
            assert!(p["plan"]["isSure"] == false && p["plan"]["isLive"] == false);
        }
    }

    #[test]
    fn only_who_was_seen_just_now_is_sure() {
        for more in [
            json!({"age": 301}),
            json!({ "age": null }),
            json!({ "observed": null }),
            json!({"inaccurate": true}),
            json!({"congestion": true}),
            json!({"state": 3}),
        ] {
            assert_eq!(prepare(trip("a", more.clone()))["sure"], false, "{more}");
        }
        assert_eq!(prepare(trip("a", json!({"state": 1, "observed": null})))["sure"], true);
    }

    #[test]
    fn a_stop_left_out_is_gone_past_and_no_vehicle_goes_back_in_time() {
        let mut t = trip("a", json!({}));
        t["calls"][5]["skipped"] = true.into();
        t["calls"][4]["dep"] = 1700.into();
        let p = prepare(t);
        assert_eq!(seqs(&p), [2, 3, 4, 6, 7]);
        assert_eq!((&p["plan"]["hops"][3]["dep"], &p["plan"]["hops"][3]["arr"]), (&json!(1700.0), &json!(1700.0)));
    }

    #[test]
    fn its_place_makes_other_times_and_keeps_those_aimed_at() {
        let correct = |times: Value, seen: bool| {
            let q = json!({"calls": [call(4, 1400), call(5, 1500)], "times": times, "isSeen": seen, "state": 2});
            answer(&json!({ "correct": q }).to_string()).unwrap()
        };
        let c = correct(json!([{"seq": 5, "arr": 1520.7, "dep": 1540.0}]), true);
        let patch = json!({"index": 1, "arr": 1520, "dep": 1540, "aimedArr": 1480, "aimedDep": 1500});
        assert_eq!(c, json!({"news": true, "patches": [patch], "state": 1}));
        let c = correct(json!([{"seq": 5, "arr": 1490.0, "dep": null}]), false);
        assert!(c["news"] == false && c["state"] == 2 && c["patches"][0]["dep"].is_null(), "{c}");
    }

    #[test]
    fn the_ride_is_the_one_they_sit_in_else_the_next() {
        let leg = |id: &str, step: usize, group: usize, end: f64| json!({"id": id, "step": step, "group": group, "end": end, "cancelled": false});
        // (b goes on as c, and nobody changes there)
        let legs = json!([leg("a", 1, 1, 100.0), leg("b", 3, 4, 200.0), leg("c", 4, 4, 300.0)]);
        let select = |id: Option<&str>, from: usize, off: i32, now: f64| {
            let q = json!({"legs": legs, "id": id, "from": from, "off": off, "now": now});
            answer(&json!({ "select": q }).to_string()).unwrap()
        };
        assert_eq!(select(None, 0, -1, 50.0), 0);
        assert_eq!(select(Some("b"), 0, -1, 50.0), 1, "in another one than the clock says");
        assert_eq!(select(Some("b"), 0, -1, 250.0), 2, "which goes on as the next");
        assert_eq!(select(Some("a"), 0, 1, 150.0), 1, "off the first");
        assert_eq!(select(None, 3, -1, 400.0), 2, "late: the last of them");
        assert!(select(None, 5, -1, 0.0).is_null());
        // (the time by its place has expired, and the engine has the first of the two arrive later)
        assert_eq!(select(Some("c"), 0, -1, 150.0), 2, "it goes under the next number already");
    }

    #[test]
    fn a_cancelled_ride_is_never_the_one() {
        let legs = |off: [bool; 3]| {
            let leg = |k: usize, id: &str, group: usize| json!({"id": id, "step": k, "group": group, "end": 100.0 * (k + 1) as f64, "cancelled": off[k]});
            json!([leg(0, "a", 0), leg(1, "b", 2), leg(2, "c", 2)])
        };
        let select = |off: [bool; 3], id: Option<&str>, from: usize, now: f64| {
            let q = json!({"legs": legs(off), "id": id, "from": from, "off": -1, "now": now});
            answer(&json!({ "select": q }).to_string()).unwrap()
        };
        assert!(select([true, false, false], None, 0, 50.0).is_null(), "nor the one after it, before its time");
        assert!(select([true, false, false], Some("a"), 0, 50.0).is_null());
        assert!(select([true, false, false], Some("another"), 0, 50.0).is_null());
        assert_eq!(select([true, false, false], Some("b"), 0, 50.0), 1, "they sit in that one");
        assert_eq!(select([true, false, false], None, 1, 150.0), 1, "further on their way");
        assert_eq!(select([false, false, true], None, 1, 150.0), 1, "it runs, only not under the next number");
        assert!(select([false, false, true], None, 1, 250.0).is_null());
        assert_eq!(select([false, true, false], Some("c"), 0, 150.0), 2);
    }
}
