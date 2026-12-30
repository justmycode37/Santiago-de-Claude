use serde::{Deserialize, Serialize};
use serde_json::{json, Value};

#[derive(Deserialize)]
pub(crate) struct Clock {
    pub(super) now: f64,
    pub(super) steps: Vec<Step>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct Step {
    pub(super) t0: Option<f64>,
    pub(super) t1: Option<f64>,
    pub(super) length: f64,
    pub(super) walk_ms: Option<f64>,
    pub(super) vehicle_km: Option<f64>,
}

impl Clock {
    pub(super) fn place(self) -> Value {
        json!(self.timed())
    }
    pub(super) fn timed(self) -> Option<Timed> {
        let mut last = None;
        for (i, s) in self.steps.iter().enumerate() {
            let (Some(start), Some(end)) = (s.t0, s.t1) else { continue };
            if self.now < start {
                return last;
            }
            if self.now < end {
                let duration = s.walk_ms.filter(|&d| d > 0.).unwrap_or((end - start).max(1.));
                let km = s.vehicle_km.unwrap_or(((self.now - start) / duration).min(1.) * s.length);
                return Some(Timed { i, km_in: km, ended: false });
            }
            last = Some(Timed { i, km_in: s.length, ended: false });
        }
        last.map(|mut place| {
            place.ended = true;
            place
        })
    }
}

#[derive(Clone, Copy, Serialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct Timed {
    pub(super) i: usize,
    pub(super) km_in: f64,
    pub(super) ended: bool,
}

#[derive(Deserialize, Serialize, Clone, Copy)]
#[serde(rename_all = "camelCase")]
pub(super) struct Shown {
    pub(super) i: usize,
    pub(super) at: f64,
    pub(super) km_in: f64,
    pub(super) boarded: bool,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct Riding {
    pub(super) i: usize,
    pub(super) at: f64,
    pub(super) age: f64,
    pub(super) now: f64,
    pub(super) km_in: f64,
    pub(super) off: bool,
    pub(super) missed: bool,
    pub(super) arrived: bool,
    pub(super) t0: Option<f64>,
    pub(super) t1: Option<f64>,
    pub(super) length: f64,
    pub(super) vehicle_km: Option<f64>,
    pub(super) previous: Option<Shown>,
}

impl Riding {
    // The displayed position may follow the vehicle through a tunnel. It is
    // never a GPS observation, and a new fix supersedes the extrapolation.
    pub(super) fn place(self) -> Value {
        json!(self.shown())
    }
    pub(super) fn shown(self) -> Shown {
        let boarded =
            !self.off && !self.missed && !self.arrived && self.km_in >= 0.3 && self.t0.is_some_and(|t| self.now >= t);
        let mut km_in = self.km_in;
        if boarded && self.age > 15_000. {
            if let Some(p) = self.previous.filter(|p| p.i == self.i && p.at == self.at) {
                km_in = km_in.max(p.km_in);
            }
            let past = self.t1.is_some_and(|t| self.now >= t);
            km_in = km_in.max(if past { self.length } else { self.vehicle_km.unwrap_or(0.) }).min(self.length);
        }
        Shown { i: self.i, at: self.at, km_in, boarded }
    }
}
