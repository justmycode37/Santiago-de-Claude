//! Display interpolation for distance indicators and trip previews.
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
