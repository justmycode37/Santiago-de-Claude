//! Display interpolation for distance indicators, trip previews and the follow camera.
use super::Schedule;
use crate::geo::{between, Line, Place};
use serde::Deserialize;

#[derive(Deserialize)]
pub struct Glide {
    shown: Option<f64>,
    target: f64,
    rate: f64,
    dt: f64,
    jump: Option<f64>,
}
impl Glide {
    pub fn next(&self) -> f64 {
        let Some(shown) = self.shown else { return self.target };
        let error = self.target - shown;
        let rate = self.rate.max(0.);
        if error > self.jump.unwrap_or(60. * rate) {
            return self.target;
        }
        let limit = if rate > 0. { 2. * rate } else { error.abs() / 3. };
        shown + (rate + error / 3.).clamp(0., limit) * self.dt.clamp(0., 1.)
    }
}

#[derive(Deserialize)]
pub struct TripPoint {
    state: i32,
    path: Vec<Place>,
    from: Option<Place>,
    to: Option<Place>,
    f: f64,
}
impl TripPoint {
    pub fn at(self) -> Option<Place> {
        match self.state {
            2 => self.path.first().copied().or(self.from),
            3 => {
                let f = self.f.clamp(0., 1.);
                if self.path.len() > 1 {
                    let l = Line::new(self.path);
                    l.at_km(f * l.km())
                } else {
                    Some(between(self.from?, self.to.unwrap_or(self.from?), f))
                }
            }
            _ => None,
        }
    }
}

pub struct Forecast {
    pub shown: Option<(f64, f64)>,
    pub ahead: f64,
    pub len: f64,
    pub time: Schedule,
    pub standing: bool,
    pub onward: Option<Schedule>,
}
impl Forecast {
    pub fn at(&self) -> (bool, f64) {
        let now = self.time.now;
        let Some((f, speed)) = self.shown else {
            return (false, if self.standing { 0. } else { self.time.share(now + self.ahead) });
        };
        if self.ahead <= 0. {
            return (false, f);
        }
        if self.standing {
            if let Some(next) = &self.onward {
                return (true, next.share(now + self.ahead));
            }
        } else if self.len > 0. {
            let rate = if speed > 0. { speed / self.len } else { self.time.rate() };
            return (false, (f + rate * self.ahead).clamp(0., 1.));
        }
        (false, f)
    }
}
