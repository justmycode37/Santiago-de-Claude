//! The times of a ride by the place of its vehicle, with those of the stops it has left: "Get off" goes by how long it takes from the last one, and one it left five
//! minutes late, of which the engine knows nothing, would make that five minutes longer than it is. What is on the screen is steady: another minute is said only once it is clearly another one.
use serde::Serialize;
use std::collections::BTreeMap;

/// When it is at a stop, by its number (s).
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Copy, Debug, PartialEq, Serialize, serde::Deserialize)]
pub struct Time {
    pub seq: i64,
    pub arr: f64,
    pub dep: Option<f64>,
}

/// Seconds beyond the edge of a minute from which on it is another one.
const CLEARLY: f64 = 20.0;

#[derive(Clone, Default)]
pub struct Times {
    id: String,
    all: BTreeMap<i64, Time>,
}

impl Times {
    /// `ahead`: what is said now, of the stops to come.
    pub fn take(&mut self, ahead: &[Time], id: &str) -> Vec<Time> {
        if self.id != id {
            *self = Self { id: id.into(), all: BTreeMap::new() };
        }
        let Some(next) = ahead.first() else { return vec![] };
        let before = self.all.split_off(&next.seq);
        for t in ahead {
            let mut t = *t;
            if let Some(was) = before.get(&t.seq) {
                t.arr = steady(t.arr, was.arr);
                t.dep = t.dep.map(|dep| t.arr.max(was.dep.map_or(dep, |was| steady(dep, was))));
            }
            self.all.insert(t.seq, t);
        }
        self.all.values().copied().collect()
    }
}

/// A time in the minute that was said, unless it is clearly in another one.
pub fn steady(t: f64, was: f64) -> f64 {
    let from = (was / 60.0).floor() * 60.0;
    if (from + 60.0..from + 60.0 + CLEARLY).contains(&t) {
        from + 59.0
    } else if (from - CLEARLY..from).contains(&t) {
        from
    } else {
        t
    }
}

#[test]
fn another_minute_is_said_once_it_clearly_is_one() {
    let mut times = Times::default();
    let time = |seq, arr, dep| Time { seq, arr, dep };
    assert_eq!(times.take(&[time(1, 100.0, Some(130.0)), time(2, 290.0, None)], "a")[1].arr, 290.0);
    let said = times.take(&[time(1, 125.0, Some(130.0)), time(2, 310.0, None)], "a");
    assert_eq!(said, [time(1, 119.0, Some(130.0)), time(2, 299.0, None)]);
    // (the one it has left stays as it was)
    let said = times.take(&[time(2, 325.0, None)], "a");
    assert_eq!(said, [time(1, 119.0, Some(130.0)), time(2, 325.0, None)]);
    assert_eq!(times.take(&[time(2, 235.0, None)], "b"), [time(2, 235.0, None)]);
    assert!(times.take(&[], "b").is_empty());
}
