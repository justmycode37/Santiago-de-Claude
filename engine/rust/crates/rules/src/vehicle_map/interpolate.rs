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

#[derive(Deserialize)]
pub struct Advance {
    state: i32,
    now: f64,
    t: Option<f64>,
    f: f64,
    dep: Option<f64>,
    arr: Option<f64>,
    next: Option<i64>,
}
impl Advance {
    pub fn update(&self) -> serde_json::Value {
        let span = self.dep.zip(self.arr).filter(|(d, a)| a > d);
        if self.state == 3 {
            let passed = span.map_or(0., |(d, a)| (self.now - self.t.unwrap_or(self.now)) / (a - d));
            serde_json::json!({"nextSeq":self.next,"dep":self.dep,"arr":self.arr,"frac":(self.f+passed).clamp(0.,1.)})
        } else if let Some((d, a)) = span.filter(|(d, _)| self.state == 2 && self.next.is_some() && self.now > *d) {
            serde_json::json!({"nextSeq":self.next,"state":3,"dep":d,"arr":a,"frac":((self.now-d)/(a-d)).min(1.),"stepped":true})
        } else {
            serde_json::json!({})
        }
    }
}

#[derive(Deserialize)]
pub struct Progress {
    state: i32,
    from: Option<(usize, f64)>,
    to: Option<(usize, f64)>,
    time: Schedule,
}
impl Progress {
    pub fn at(&self) -> Option<serde_json::Value> {
        let (start, a) = self.from?;
        if self.state == 2 {
            return Some(serde_json::json!({"km":a,"at":start}));
        }
        let (end, b) = self.to.filter(|(end, _)| self.state == 3 && *end > start)?;
        let km = a + (b - a) * self.time.share(self.time.now);
        Some(serde_json::json!({"km":km,"from":start,"to":end}))
    }
}
