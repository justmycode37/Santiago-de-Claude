//! Where the vehicle of a ride is along the ride's line: by the engine's position moved on to now, else by its stop
//! times. Every app follows, draws and times a ride by this one place. All times are Unix seconds.
use crate::own::motion::{way_share, HopMotion};
use serde::{Deserialize, Serialize};

/// An older answer says nothing about where the vehicle is now.
pub(crate) const FRESH_S: f64 = 100.;
/// kante.v1.PositionState
const AT: i32 = 2;
const BETWEEN: i32 = 3;

/// A stop of the ride as it is drawn, `km` along its line.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize, Default)]
#[serde(rename_all = "camelCase", default)]
pub(crate) struct Halt {
    pub(crate) km: f64,
    pub(crate) arr: Option<f64>,
    pub(crate) dep: Option<f64>,
    pub(crate) skipped: bool,
}

/// A call of the engine's trip, `stop`: which of the ride's stops it is, where it is one.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize, Default)]
#[serde(rename_all = "camelCase", default)]
pub(crate) struct Passing {
    pub(crate) seq: i32,
    pub(crate) arr: Option<f64>,
    pub(crate) dep: Option<f64>,
    pub(crate) skipped: bool,
    pub(crate) stop: Option<usize>,
}

/// The engine's position of a trip at `t`.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize, Default)]
#[serde(rename_all = "camelCase", default)]
pub(crate) struct Position {
    pub(crate) state: i32,
    pub(crate) seq: i32,
    pub(crate) next_seq: Option<i32>,
    pub(crate) frac: f64,
    pub(crate) dep: Option<f64>,
    pub(crate) arr: Option<f64>,
    pub(crate) t: Option<f64>,
    pub(crate) motion: Option<HopMotion>,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Advance {
    now: f64,
    position: Position,
    #[serde(default)]
    calls: Vec<Passing>,
}

/// A position moved on to now. `stepped`: its departure was not measured, only its time has passed.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Moved {
    state: i32,
    seq: i32,
    next_seq: Option<i32>,
    frac: f64,
    dep: Option<f64>,
    arr: Option<f64>,
    stepped: bool,
}

impl Position {
    /// None: it has not set out, or has ended.
    fn advance(&self, calls: &[Passing], now: f64) -> Option<Moved> {
        let here = calls.iter().find(|c| c.seq == self.seq);
        let next = self.next_seq.filter(|_| self.state == BETWEEN);
        let to =
            calls.iter().filter(|c| next.map_or(c.seq > self.seq && !c.skipped, |n| c.seq == n)).min_by_key(|c| c.seq);
        let next = next.or(to.map(|c| c.seq));
        let due = here.and_then(|c| c.dep);
        let reached = to.and_then(|c| c.arr);
        let moved = |state, next_seq, frac, dep, arr, stepped| {
            Some(Moved { state, seq: self.seq, next_seq, frac, dep, arr, stepped })
        };
        match self.state {
            BETWEEN => {
                let (dep, arr) = match (self.dep, self.arr) {
                    (Some(d), Some(a)) => (Some(d), Some(a)),
                    _ => (due, reached),
                };
                let passed = dep.zip(arr).filter(|(d, a)| a > d).map_or(0., |(d, a)| {
                    let since = self.t.filter(|t| *t > 0.).unwrap_or(now);
                    (now - since) / (a - d)
                });
                moved(BETWEEN, next, (self.frac + passed).clamp(0., 1.), dep, arr, false)
            }
            AT => {
                let dep = self.dep.or(due);
                match dep.zip(reached).filter(|(d, a)| a > d && now > *d) {
                    Some((d, a)) => moved(BETWEEN, next, ((now - d) / (a - d)).min(1.), dep, reached, true),
                    None => moved(AT, None, 0., dep, self.arr, false),
                }
            }
            _ => None,
        }
    }
}

impl Advance {
    pub(super) fn answer(self) -> Option<Moved> {
        self.position.advance(&self.calls, self.now)
    }
}

/// The boarding times of the legs of a through ride.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
pub struct Riding {
    now: f64,
    starts: Vec<Option<f64>>,
}
impl Riding {
    /// The leg its vehicle runs as now: the last that has begun.
    pub(super) fn leg(&self) -> usize {
        self.starts.iter().skip(1).rposition(|at| at.is_some_and(|at| at <= self.now)).map_or(0, |n| n + 1)
    }
}

/// What is known of a leg's trip, answered `age` seconds ago.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize, Default)]
#[serde(rename_all = "camelCase", default)]
pub(crate) struct Run {
    /// The ride's stop where this leg starts.
    pub(crate) first: Option<usize>,
    pub(crate) age: f64,
    /// It is seen or predicted, not only timetabled.
    pub(crate) live: bool,
    pub(crate) position: Option<Position>,
    pub(crate) calls: Vec<Passing>,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Vehicle {
    pub(crate) now: f64,
    /// The clock of positions, where it is not that of the stop times.
    pub(crate) engine_now: Option<f64>,
    pub(crate) stops: Vec<Halt>,
    #[serde(default)]
    pub(crate) legs: Vec<Run>,
}

/// `at` a stop, or between `from` and `to`. `engine`: it is by the position of leg `leg`, not by the stop times.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Whereabouts {
    pub(crate) km: f64,
    at: Option<usize>,
    from: Option<usize>,
    to: Option<usize>,
    leg: usize,
    engine: Option<Moved>,
}

/// When a vehicle is due at a place on its line.
pub(crate) struct Due {
    pub km: f64,
    pub arr: f64,
    pub dep: f64,
}
/// Where it is by those times: standing at the first row or between it and the second one. None: past the last.
pub(crate) fn timed(rows: &[Due], t: f64) -> Option<(usize, Option<usize>, f64)> {
    rows.windows(2).enumerate().find_map(|(n, pair)| {
        let (a, b) = (&pair[0], &pair[1]);
        if t <= a.dep {
            Some((n, None, a.km))
        } else {
            let share = (t - a.dep) / (b.arr - a.dep).max(1.);
            (t < b.arr).then(|| (n, Some(n + 1), a.km + (b.km - a.km) * share))
        }
    })
}

impl Vehicle {
    fn measured(&self, leg: usize) -> Option<Whereabouts> {
        let run = self.legs.get(leg).filter(|r| r.live && r.age <= FRESH_S)?;
        let position = run.position.as_ref()?;
        let p = position.advance(&run.calls, self.engine_now.unwrap_or(self.now))?;
        let stop = |seq| {
            let k = run.calls.iter().find(|c| c.seq == seq)?.stop?;
            Some((k, self.stops.get(k)?.km))
        };
        let (from, a) = stop(p.seq)?;
        if p.state == AT {
            return Some(Whereabouts { km: a, at: Some(from), from: None, to: None, leg, engine: Some(p) });
        }
        let (to, b) = stop(p.next_seq?).filter(|(k, _)| *k > from)?;
        // Speeding up away from the stop and braking into the next, as the engine has it.
        let motion = position.motion.filter(|m| m.cruise > 0.);
        let time = p.dep.zip(p.arr).map_or(0., |(d, a)| a - d);
        let km = a + (b - a) * way_share(motion, time, p.frac);
        Some(Whereabouts { km, at: None, from: Some(from), to: Some(to), leg, engine: Some(p) })
    }

    fn timed(&self, leg: usize) -> Option<Whereabouts> {
        let (index, rows): (Vec<_>, Vec<_>) = self
            .stops
            .iter()
            .enumerate()
            .filter(|(_, s)| !s.skipped)
            .filter_map(|(k, s)| Some((k, Due { km: s.km, arr: s.arr.or(s.dep)?, dep: s.dep.or(s.arr)? })))
            .unzip();
        let last = rows.last().filter(|z| rows.len() > 1 && self.now >= rows[0].dep && self.now <= z.arr)?;
        let (from, to, km) = timed(&rows, self.now).unwrap_or((rows.len() - 1, None, last.km));
        let (from, to) = (Some(index[from]), to.map(|n| index[n]));
        let (at, from) = if to.is_some() { (None, from) } else { (from, None) };
        Some(Whereabouts { km, at, from, to, leg, engine: None })
    }

    /// None: it is not on this part of its trip.
    pub(crate) fn place(self) -> Option<Whereabouts> {
        let starts = self.legs.iter().map(|r| self.stops.get(r.first?)?.dep).collect();
        let leg = Riding { now: self.now, starts }.leg();
        self.measured(leg).or_else(|| self.timed(leg))
    }
}

#[cfg(test)]
mod tests {
    use crate::live::{answer, Question};
    use serde_json::{json, Value};
    fn ask(q: Value) -> Value {
        answer(serde_json::from_value::<Question>(q).unwrap())
    }
    /// Three stops a kilometre apart, five minutes each, a minute at the middle one.
    fn ride(now: f64, more: Value) -> Value {
        let mut run = json!({"live":true,"calls":[{"seq":1,"dep":1000,"stop":0},{"seq":2,"arr":1300,"dep":1360,"stop":1},
            {"seq":3,"arr":1660,"stop":2},{"seq":4,"arr":1900}]});
        run.as_object_mut().unwrap().extend(more.as_object().unwrap().clone());
        let stops = json!([{"km":0,"dep":1000},{"km":1,"arr":1300,"dep":1360},{"km":2,"arr":1660}]);
        ask(json!({"vehicle":{"now":now,"stops":stops,"legs":[run]}}))
    }

    #[test]
    fn stop_times_place_it_between_boarding_and_getting_off_only() {
        for (now, km, at) in
            [(1000., 0., json!(0)), (1150., 0.5, json!(null)), (1330., 1., json!(1)), (1660., 2., json!(2))]
        {
            let out = ride(now, json!({}));
            assert_eq!((&out["km"], &out["at"], out["engine"].is_null()), (&json!(km), &at, true), "{now}");
        }
        assert_eq!(ride(1150., json!({}))["to"], 1);
        assert!(ride(999., json!({})).is_null());
        assert!(ride(1661., json!({})).is_null());
        let stops = json!([{"km":0,"dep":1000},{"km":1,"arr":1300,"skipped":true},{"km":2,"arr":1400}]);
        let out = ask(json!({"vehicle":{"now":1200,"stops":stops}}));
        assert_eq!((&out["km"], &out["from"], &out["to"]), (&json!(1.), &json!(0), &json!(2)));
    }

    #[test]
    fn a_fresh_live_position_wins_and_goes_on_at_the_pace_of_its_hop() {
        let p = json!({"state":3,"seq":1,"nextSeq":2,"frac":0.25,"dep":1000,"arr":1400,"t":1100});
        let out = ride(1200., json!({"position":p,"age":100}));
        assert_eq!((&out["km"], &out["engine"]["stepped"]), (&json!(0.5), &json!(false)));
        assert_eq!(ride(2000., json!({"position":p}))["km"], 1., "never past the next stop");
        for off in [json!({"position":p,"age":101}), json!({"position":p,"live":false})] {
            assert!(ride(1200., off)["engine"].is_null());
        }
        // Beyond the stop where you get off it is on no part of the ride.
        let gone = json!({"state":3,"seq":3,"nextSeq":4,"dep":1500,"arr":1900,"t":1500});
        assert!(ride(1700., json!({"position":gone})).is_null());
        let braking = json!({"state":3,"seq":1,"nextSeq":2,"frac":0.1,"dep":1000,"arr":1100,"t":1010,
            "motion":{"accel":1.,"brake":1.,"cruise":12.5,"lenM":1000.}});
        assert!(ride(1010., json!({"position":braking}))["km"].as_f64().unwrap() < 0.1);
    }

    #[test]
    fn one_at_its_stop_past_its_departure_is_stepped_on() {
        let p = json!({"state":2,"seq":1,"dep":1000});
        assert_eq!(ride(1000., json!({"position":p}))["at"], 0);
        let out = ride(1150., json!({"position":p}));
        assert_eq!((&out["km"], &out["engine"]["stepped"]), (&json!(0.5), &json!(true)));
        let calls = json!([{"seq":1},{"seq":2,"skipped":true,"arr":1100},{"seq":5,"arr":1200}]);
        let alone = |state| {
            let p = json!({"state":state,"seq":1,"dep":1000,"t":1000});
            ask(json!({"advance":{"now":1100,"position":p,"calls":calls}}))
        };
        assert_eq!((&alone(2)["nextSeq"], &alone(2)["frac"]), (&json!(5), &json!(0.5)));
        assert_eq!(alone(3)["nextSeq"], 5);
        assert!(alone(1).is_null() && alone(4).is_null());
    }

    #[test]
    fn a_through_ride_goes_by_the_leg_under_way() {
        let leg = |now: i32, starts: Value| ask(json!({"riding":{"now":now,"starts":starts}}));
        assert_eq!(leg(5, json!([0, 10, 20])), 0);
        assert_eq!(leg(10, json!([0, 10, 20])), 1);
        assert_eq!(leg(30, json!([0, 10, null])), 1);
        assert_eq!(leg(30, json!([])), 0);
        let stops = json!([{"km":0,"dep":0},{"km":1,"arr":90,"dep":100},{"km":2,"arr":200}]);
        let at = |first, seq| json!({"first":first,"live":true,"calls":[{"seq":seq,"stop":first}],"position":{"state":2,"seq":seq}});
        let out = ask(json!({"vehicle":{"now":150,"stops":stops,"legs":[at(0, 1), at(1, 8)]}}));
        assert_eq!((&out["leg"], &out["at"]), (&json!(1), &json!(1)));
    }
}
