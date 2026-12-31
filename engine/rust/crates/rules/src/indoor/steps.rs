//! Steps from a phone's raw motion, for an app whose system counts none: gravity by a low-pass (time constant 1 s), the vertical acceleration as the projection onto it, a mean of five samples,
//! and a step at each peak above 1.2 m/s² followed by a fall below 0. It is the same whether a system has gravity point up or down.

/// The least time between two steps (s).
const LEAST_S: f64 = 0.3;
/// After a pause this long (s) nobody knows how long the first step took: it says nothing yet, as it may be the phone being taken out.
pub(crate) const PAUSE_S: f64 = 2.5;
const RISE: f64 = 1.2;

#[derive(Clone, Default)]
pub(crate) struct Steps {
    gravity: Option<[f64; 3]>,
    recent: [f64; 5],
    count: usize,
    at: Option<f64>,
    last: Option<f64>,
    high: f64,
    low: f64,
    is_rising: bool,
}

impl Steps {
    /// What the phone feels at `t` (s), gravity included (m/s², along its own axes): the length of the step (m) that ends with it, from its swing (Weinberg).
    pub fn take(&mut self, t: f64, felt: [f64; 3]) -> Option<f64> {
        let dt = self.at.map_or(0.016, |at| (t - at).clamp(0.001, 0.2));
        self.at = Some(t);
        let a = dt / (1.0 + dt);
        let was = self.gravity.unwrap_or(felt);
        let g = [0, 1, 2].map(|k| was[k] + a * (felt[k] - was[k]));
        self.gravity = Some(g);
        let size = g.iter().map(|v| v * v).sum::<f64>().sqrt();
        if size <= 0.0 {
            return None;
        }
        let up = felt.iter().zip(g).map(|(a, g)| a * g).sum::<f64>() / size - size;
        self.recent[self.count % 5] = up;
        self.count += 1;
        let mean = self.recent.iter().sum::<f64>() / self.count.min(5) as f64;
        (self.high, self.low) = (self.high.max(mean), self.low.min(mean));
        self.is_rising |= mean > RISE;
        if !self.is_rising || mean >= 0.0 || self.last.is_some_and(|last| t - last <= LEAST_S) {
            return None;
        }
        let swing = self.high - self.low;
        (self.high, self.low, self.is_rising) = (0.0, 0.0, false);
        let last = self.last.replace(t)?;
        (t - last <= PAUSE_S).then(|| (0.48 * swing.max(0.5).powf(0.25)).clamp(0.45, 0.95))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// So many samples a second for `seconds`, of somebody who makes `pace` steps a second with a phone held askew.
    fn count(hz: f64, seconds: f64, pace: f64, swing: f64, sign: f64) -> Vec<f64> {
        let (mut steps, mut made) = (Steps::default(), vec![]);
        for k in 0..(hz * seconds) as i32 {
            let t = f64::from(k) / hz;
            let up = sign * (9.81 + swing * (std::f64::consts::TAU * pace * t).sin());
            made.extend(steps.take(5000.0 + t, [0.0, 0.6 * up, 0.8 * up]));
        }
        made
    }

    #[test]
    fn who_walks_is_counted_at_any_rate_and_with_gravity_either_way() {
        for (hz, sign) in [(20.0, 1.0), (60.0, 1.0), (60.0, -1.0), (100.0, 1.0)] {
            let made = count(hz, 60.0, 1.9, 3.0, sign);
            assert!((112..=114).contains(&made.len()), "{} of 114 at {hz} Hz, {sign}", made.len());
            assert!(made.iter().all(|m| (0.45..=0.95).contains(m)), "{made:?}");
        }
    }

    #[test]
    fn a_phone_that_lies_still_or_shakes_with_the_train_makes_none() {
        assert!(count(60.0, 60.0, 1.9, 0.0, 1.0).is_empty());
        assert!(count(60.0, 60.0, 1.9, 0.9, 1.0).is_empty(), "too weak");
        assert!(count(60.0, 60.0, 0.2, 3.0, 1.0).is_empty(), "each after a pause");
    }

    #[test]
    fn nothing_felt_is_no_step() {
        let mut steps = Steps::default();
        assert!((0..500).all(|k| steps.take(f64::from(k) / 50.0, [0.0; 3]).is_none()));
    }
}
