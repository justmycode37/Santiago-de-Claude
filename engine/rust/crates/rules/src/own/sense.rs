//! Whether they go as fast as a vehicle, told from fixes however rough: only then it is worth asking for better ones, and for a while after, as a train stands at a stop for some minutes.
use super::Fix;
use crate::geo::dist_m;

/// So fast nobody walks or runs (m/s), looked at over so many seconds; it is over after so many without that.
const FAST: f64 = 6.0;
const WITHIN: std::ops::RangeInclusive<f64> = 15.0..=180.0;
const REST_S: f64 = 240.0;

#[derive(Clone)]
pub struct Sense {
    fixes: Vec<Fix>,
    went_at: f64,
}

impl Default for Sense {
    fn default() -> Self {
        Self { fixes: vec![], went_at: f64::NEG_INFINITY }
    }
}

impl Sense {
    pub fn take(&mut self, f: &Fix) {
        // (the app has gone on at another time)
        if self.fixes.last().is_some_and(|z| f.time < z.time - 60_000.0) {
            *self = Self::default();
        }
        self.fixes.retain(|a| f.t() - a.t() < *WITHIN.end());
        self.fixes.push(*f);
        // (two rough ones may be far from each other though nobody moved: what counts is what is beyond their errors)
        let goes = |a: &Fix| {
            let s = f.t() - a.t();
            WITHIN.contains(&s) && dist_m(a.at, f.at) - 1.5 * (a.accuracy + f.accuracy) > FAST * s
        };
        if self.fixes.iter().any(goes) {
            self.went_at = f.t();
        }
    }

    /// `is_riding`: the tracker has them in a vehicle, or sees them go.
    pub fn wants(&mut self, is_riding: bool, t: f64) -> bool {
        if is_riding {
            self.went_at = self.went_at.max(t);
        }
        t - self.went_at < REST_S
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::geo::{offset, Place};

    /// Goes at `mps` with a fix each 10 s that is off by up to its error, and says when better ones are wanted.
    fn wanted(mps: f64, seconds: u32, seed: u32) -> Vec<f64> {
        let mut sense = Sense::default();
        let at = |s: u32| {
            let (t, k) = (f64::from(s), f64::from(s / 10 + 97 * seed));
            let p = offset(Place { lat: 47.0, lon: 8.0 }, mps * t + 60.0 * (k * 1.7).sin(), 60.0 * (k * 2.9).cos());
            sense.take(&Fix::rough(p, 80.0, 1000.0 + t));
            sense.wants(false, 1000.0 + t).then_some(t)
        };
        (0..seconds).step_by(10).filter_map(at).collect()
    }

    #[test]
    fn a_train_is_seen_within_a_minute_or_two_and_who_walks_is_not() {
        for seed in 1..=20 {
            assert!(wanted(25.0, 300, seed)[0] <= 60.0);
            assert!(wanted(12.0, 300, seed)[0] <= 120.0);
            for mps in [0.0, 1.5, 3.0] {
                assert!(wanted(mps, 1200, seed).is_empty());
            }
        }
    }

    /// It goes on through a stop, and ends some minutes after they have got off.
    #[test]
    fn it_ends_a_while_after() {
        let mut sense = Sense::default();
        assert!(sense.wants(true, 1000.0) && sense.wants(false, 1200.0) && !sense.wants(false, 1241.0));
    }
}
