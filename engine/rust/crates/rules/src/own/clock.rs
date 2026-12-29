//! The engine's clock without its jumps: with each answer that is another one by up to two seconds (its time comes in whole ones, and some answers are longer on their way), and at 40 m/s that is 80 m.
//! A fix, and what is drawn, go by this one: it goes over into what the answers say within a minute, and never back.

/// Seconds in which it goes over, and from how many on it is another time altogether.
const OVER: f64 = 40.0;
const OTHER: f64 = 12.0;

#[derive(Clone, Default)]
pub struct Clock(Option<Known>);

#[derive(Clone, Copy)]
struct Known {
    ahead: f64,
    at: f64,
    last: f64,
}

impl Clock {
    /// `engine`: the engine's clock as the last answer has it; `device`: the device's (s).
    pub fn now(&mut self, engine: f64, device: f64) -> f64 {
        let to = engine - device;
        let (ahead, last) = match self.0 {
            Some(was) if (to - was.ahead).abs() < OTHER => {
                (was.ahead + (to - was.ahead) * ((device - was.at).max(0.0) / OVER).min(1.0), was.last)
            }
            _ => (to, f64::NEG_INFINITY),
        };
        let last = last.max(device + ahead);
        self.0 = Some(Known { ahead, at: device, last });
        last
    }
}

#[test]
fn it_does_not_jump() {
    let (mut clock, mut ahead, mut last) = (Clock::default(), 0.0, 0.0);
    for k in 0..6000 {
        let t = 1000.0 + 0.1 * f64::from(k);
        if k % 150 == 0 {
            ahead = 50.0 + 2.0 * (f64::from(k) * 0.37).sin().abs();
        }
        let now = clock.now(t + ahead, t);
        assert!(k == 0 || now >= last && (now - last - 0.1).abs() < 0.01);
        last = now;
    }
    assert!((last - 1599.9 - 51.0).abs() < 1.1);
    // The app has gone on at another time of day.
    assert_eq!(clock.now(90_000.0, 1601.0), 90_000.0);
}
