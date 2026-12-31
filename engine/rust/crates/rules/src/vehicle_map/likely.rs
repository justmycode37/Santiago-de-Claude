//! When a train most likely really leaves and arrives. The railways' forecasts lean one way: measured on 28 December 2026 at
//! 14 stations against the times measured there afterwards (735 departures and 757 arrivals), long-distance trains leave
//! 21 s later than the last forecast says and arrive 24 s earlier, regional ones 14 s later and 8 s earlier (the medians).
//! What has been measured stays. A little less than that is taken off, so that it holds on another day too.
use super::run::fastest;
use crate::formation::fleet::LONG;
use crate::own::motion::HopMotion;
use serde::{Deserialize, Serialize};

const LONG_DISTANCE: [f64; 2] = [18., -22.];
const REGIONAL: [f64; 2] = [12., -6.];
/// How much shorter a hop may get by it.
const SHORTER: f64 = 0.9;
/// `OBSERVED_KIND_DEP` and `…_ARR_AND_DEP`, and `BASIS_OBSERVED_STOP`, of the engine.
const LEFT: [i32; 2] = [2, 3];
const OBSERVED_STOP: i32 = 1;

/// What an answer says of how the times of a train were found, by the names and numbers of the engine's `Vehicle`. A host
/// leaves it out for the trains of the journey under way: "Get off" and the ride's progress go by the times as they were
/// told, and where no position says better (a tunnel) there is one truth for all of them.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, Default, PartialEq, Deserialize, Serialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Forecast {
    /// The line's: "IC", "S".
    pub category: String,
    pub basis: i32,
    pub observed_seq: Option<i64>,
    pub observed_kind: i32,
    /// `forecast_dep` of the vehicle and of its next hop: an engine that lets it leave some time after its timetabled one
    /// tells the forecast. That is what it is reckoned from, and what the engine has moved is not moved again.
    pub dep: Option<f64>,
    pub onward: Option<f64>,
}

/// From one stop to the next.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Times {
    pub dep: f64,
    pub arr: f64,
    pub motion: Option<HopMotion>,
}
impl Times {
    /// No sooner than it can be there, but for a tenth of what it was given.
    fn arrival(&self) -> f64 {
        let Some(m) = self.motion.filter(|m| m.len_m > 0. && m.accel > 0. && m.brake > 0.) else { return self.arr };
        let c = 0.5 / m.accel + 0.5 / m.brake;
        let v = fastest(m).min((m.len_m / (2. * c)).sqrt());
        let least = m.len_m / v + v * c;
        self.arr.max((self.dep + least).min(self.arr + (self.arr - self.dep) * 0.1))
    }
    fn moved(self, by: [f64; 2], forecast: Option<f64>, has_left: bool) -> Self {
        let dep = if has_left { self.dep } else { left(self.dep, forecast, by) };
        // (what a short one leaves later it arrives later, by a little less: before it leaves again)
        let arr = (self.arr + by[1]).max(dep + (self.arr - self.dep) * SHORTER).max(dep + 1.);
        Self { dep, arr, ..self }
    }
}
fn left(dep: f64, forecast: Option<f64>, by: [f64; 2]) -> f64 {
    dep.max(forecast.unwrap_or(dep) + by[0])
}

impl Forecast {
    /// The hop to the stop `seq` and the one after it as they most likely are. The last one: whether how far along it is
    /// follows from the new times, and no longer from what was told.
    pub fn times(&self, stands: bool, seq: i64, now: Times, next: Option<Times>) -> (Times, Option<Times>, bool) {
        let by = if LONG.contains(&self.category.as_str()) { LONG_DISTANCE } else { REGIONAL };
        let seen = self.observed_seq.unwrap_or(-1);
        let is_ahead = !stands && seen < seq;
        let mut on = now;
        if stands {
            on.dep = left(now.dep, self.dep, by)
        } else if is_ahead {
            // (the numbers of the stops may have gaps where one is left out: the engine says whether the one it comes from
            // is measured)
            let has_left = self.basis == OBSERVED_STOP || seen == seq - 1 && LEFT.contains(&self.observed_kind);
            on = now.moved(by, self.dep, has_left)
        }
        let next = next.map(|n| n.moved(by, self.onward, false));
        if stands {
            return (on, next.map(|n| Times { arr: n.arrival().max(n.dep + 1.), ..n }), false);
        }
        let told = on.arr;
        on.arr = on.arrival();
        let next = next.map(|mut n| {
            let later = (on.arr + (n.dep - told).clamp(0., 20.) - n.dep).max(0.);
            (n.dep, n.arr) = (n.dep + later, n.arr + later);
            Times { arr: n.arrival().max(n.dep + 1.), ..n }
        });
        (on, next, is_ahead)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const HOP: Times = Times { dep: 10_000., arr: 11_000., motion: None };
    fn of(category: &str, seen: Option<i64>, kind: i32) -> Forecast {
        Forecast { category: category.into(), observed_seq: seen, observed_kind: kind, ..Forecast::default() }
    }
    fn on(f: &Forecast) -> (f64, f64) {
        let (t, _, _) = f.times(false, 5, HOP, None);
        (t.dep, t.arr)
    }

    #[test]
    fn it_leaves_later_than_forecast_and_arrives_earlier() {
        assert_eq!(on(&of("IC", Some(3), 3)), (10_018., 10_978.));
        assert_eq!(on(&of("S", Some(4), 1)), (10_012., 10_994.));
        assert!(of("IC", None, 0).times(false, 5, HOP, None).2, "how far it was told to be is of the old times");
    }

    #[test]
    fn what_was_measured_stays() {
        assert_eq!(on(&of("IC", Some(4), 2)), (10_000., 10_978.));
        assert_eq!(on(&of("IC", Some(4), 3)), (10_000., 10_978.));
        assert_eq!(on(&of("IC", Some(5), 1)), (10_000., 11_000.));
        // a stop that is left out leaves a gap in the numbers
        let mut gap = of("IC", Some(3), 2);
        assert_eq!(on(&gap).0, 10_018.);
        gap.basis = OBSERVED_STOP;
        assert_eq!(on(&gap).0, 10_000.);
    }

    #[test]
    fn a_time_the_engine_moved_is_not_moved_again() {
        for (category, by, held) in [("IC", 18., 45.), ("S", 12., 30.)] {
            let f = Forecast { dep: Some(10_000.), onward: Some(12_000.), ..of(category, None, 0) };
            let leaves = |late: f64| f.times(false, 5, Times { dep: 10_000. + late, ..HOP }, None).0.dep;
            assert_eq!(leaves(held), 10_000. + held);
            // (one that is late was moved by little, or not at all)
            assert_eq!(leaves(5.), 10_000. + by);
            // one that stands, and the hop after it
            let next = Times { dep: 12_000. + held, arr: 13_000., motion: None };
            let (now, next, _) = f.times(true, 5, Times { dep: 10_000. + held, ..HOP }, Some(next));
            assert_eq!((now.dep, next.unwrap().dep), (10_000. + held, 12_000. + held));
        }
    }

    #[test]
    fn a_chain_of_short_hops_holds_together() {
        for category in ["IC", "S"] {
            for (stand, held) in [(0., None), (10., None), (0., Some(30.)), (10., Some(30.)), (10., Some(5.))] {
                let mut at = 10_000.;
                let told: Vec<_> = [17., 24., 40., 21., 65., 30., 18., 90., 25.]
                    .map(|n| {
                        let hop = Times { dep: at, arr: at + n, motion: None };
                        at += n + stand;
                        hop
                    })
                    .into();
                let likely = |k: usize| {
                    let next = told.get(k + 1).copied();
                    let forecast = |t: Times| held.map(|h: f64| t.dep - h);
                    let f =
                        Forecast { dep: forecast(told[k]), onward: next.and_then(forecast), ..of(category, None, 0) };
                    f.times(false, k as i64 + 1, told[k], next)
                };
                for (k, was) in told.iter().enumerate() {
                    let (now, next, _) = likely(k);
                    assert!(now.arr - now.dep >= SHORTER * (was.arr - was.dep) - 0.001);
                    let Some(next) = next else { continue };
                    assert!(next.dep >= now.arr && next.arr > next.dep);
                    // (the answer after it has it leave when this one said)
                    assert!((likely(k + 1).0.dep - next.dep).abs() < 0.001, "{category}, {stand}, {held:?}, {k}");
                }
            }
        }
    }

    #[test]
    fn it_is_there_no_sooner_than_it_can_be() {
        let motion = Some(HopMotion { accel: 0.5, brake: 0.6, cruise: 40., len_m: 2500. });
        let (now, next, _) = of("IC", None, 0).times(
            false,
            5,
            Times { dep: 0., arr: 90., motion },
            Some(Times { dep: 100., arr: 200., motion }),
        );
        assert!(now.arr > 99. && now.arr <= 99. + 0.2 * 90., "{now:?}");
        assert!(next.unwrap().dep >= now.arr);
    }
}
