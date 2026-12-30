//! Indoor progress uses the station model's local metres and sensor clock in seconds.
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct Along {
    at: f64,
    dt: f64,
    steps: Option<i64>,
    along: f64,
    joined: Option<f64>,
    furthest: f64,
    steps_then: Option<i64>,
}

impl Along {
    pub(super) fn advance(self) -> Value {
        let joined = self.joined.unwrap_or(self.at);
        let (mut along, furthest) =
            if self.joined.is_some() { (self.along, self.furthest) } else { (self.at, self.at) };
        // Ignore small backwards oscillations. A real turn around is rate limited in either direction.
        let limit = 4. * self.dt.clamp(0., 3.) + 0.5;
        if self.at > along || along - self.at > 3. {
            along += (self.at - along).clamp(-limit, limit);
        }
        let steps_then = if along > furthest + 0.3 || self.steps_then.is_none() { self.steps } else { self.steps_then };
        json!({"along":along, "furthest":furthest.max(along), "joined":joined, "stepsThen":steps_then})
    }
}

#[derive(Deserialize, Serialize, Clone, Copy)]
struct Reading {
    height: f64,
    at: f64,
}

#[derive(Deserialize, Serialize)]
struct Sample {
    height: f64,
    at: f64,
    steps: i64,
}

#[derive(Deserialize, Serialize, Clone, Copy)]
struct Rest {
    height: f64,
    at: f64,
    fast: bool,
    jump: bool,
}

#[derive(Deserialize, Serialize, Default)]
struct State {
    zero: Option<f64>,
    heard: Option<Reading>,
    rest: Option<Rest>,
    #[serde(default)]
    history: Vec<Sample>,
}

#[derive(Deserialize)]
struct Lifts {
    lift: Option<f64>,
    escalator: Option<f64>,
    floors: Vec<f64>,
}

impl Lifts {
    fn away(&self) -> bool {
        self.lift.is_none_or(|m| m > 4.)
    }

    fn floor(&self, rest: Rest, floor: f64, d: f64) -> bool {
        !rest.jump
            && self.floors.iter().any(|&z| {
                let delta = z - floor;
                (delta - d).abs() < (0.3 * delta.abs()).min(1.2)
            })
    }

    fn moving(&self, rest: Rest, floor: f64, d: f64) -> bool {
        !rest.fast
            && d.abs() >= if self.escalator.is_none_or(|m| m > 4.) { 1.5 } else { 0.4 }
            && self.floors.iter().any(|&z| (z - floor) * d > 0. && d.abs() < (z - floor).abs() + 1.2)
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct Height {
    #[serde(default)]
    state: State,
    now: f64,
    at: f64,
    height: f64,
    reference: f64,
    floor: Option<f64>,
    slope: bool,
    steps: i64,
    counts: bool,
    stepped_at: Option<f64>,
    estimate: f64,
    probability: f64,
    lifts: Option<Lifts>,
}

impl Height {
    pub(super) fn update(mut self) -> Value {
        let mut zero = self.state.zero.unwrap_or(self.reference - self.height);
        // Repeated reads of the same pressure sample must not advance its timestamp.
        if self.state.heard.is_none_or(|was| was.height != self.height) {
            if let Some(was) = self.state.heard {
                let delta = self.height - was.height;
                let max = if self.lifts.as_ref().is_some_and(Lifts::away) { 1.4 } else { 2.5 };
                if self.at > was.at && delta.abs() / (self.at - was.at).max(0.3) > max {
                    // A pressure jump at a door or a passing train moves the baseline with it.
                    zero -= delta;
                    if let Some(rest) = &mut self.state.rest {
                        rest.height += delta;
                        rest.fast = true;
                        rest.jump = true;
                    }
                    for sample in &mut self.state.history {
                        sample.height += delta;
                    }
                }
            }
            self.state.heard = Some(Reading { height: self.height, at: self.at });
        }
        self.state.history.retain(|r| self.now - r.at < 8.5);
        self.state.history.push(Sample { height: self.height, at: self.now, steps: self.steps });
        let z = if let Some(held) = self.hold(&mut zero) {
            held
        } else {
            self.level(&mut zero);
            zero + self.height
        };
        self.state.zero = Some(zero);
        json!({"state":self.state, "z":z})
    }

    // A change while standing can be an escalator or lift. Otherwise hold the
    // last step's height until the pressure settles or the traveller moves.
    fn hold(&mut self, zero: &mut f64) -> Option<f64> {
        let previous = self.state.rest.take();
        let lifts = self.lifts.as_ref().filter(|l| self.counts && l.away())?;
        let floor = self.floor?;
        let history = &self.state.history;
        let last = history.iter().rev().nth(1);
        if self.stepped_at == Some(self.now) {
            if let (Some(rest), Some(last)) = (previous, last) {
                let d = last.height - rest.height;
                if self.now - rest.at > 2.
                    && d.abs() >= 0.4
                    && !lifts.floor(rest, floor, d)
                    && !lifts.moving(rest, floor, d)
                {
                    *zero -= d;
                }
            }
            return None;
        }
        let mut rest = previous.unwrap_or(Rest {
            height: last.map_or(self.height, |r| r.height),
            at: self.stepped_at.unwrap_or(self.now),
            fast: false,
            jump: false,
        });
        if let Some(was) = history.iter().rfind(|r| self.now - r.at >= 2. && r.at >= rest.at) {
            rest.fast |= (self.height - was.height).abs() > 0.8 * (self.now - was.at);
        }
        self.state.rest = Some(rest);
        let d = self.height - rest.height;
        if d.abs() < 0.4 {
            return None;
        }
        if self.now - history.first()?.at >= 3.
            && history.iter().filter(|r| self.now - r.at <= 3.).all(|r| (r.height - self.height).abs() < 0.4)
        {
            if !lifts.floor(rest, floor, d) {
                *zero -= d;
            }
            self.state.rest = Some(Rest { height: self.height, at: self.now, fast: false, jump: false });
            return None;
        }
        (!lifts.moving(rest, floor, d)).then_some(*zero + rest.height)
    }

    // Walking level for several seconds corrects slow drift. On ramps, require
    // stronger evidence before snapping to a different floor.
    fn level(&self, zero: &mut f64) {
        let Some(floor) = self.floor else { return };
        for (seconds, slow, tolerance) in [(4., 0.08, if self.slope { 0.7 } else { 1.6 }), (8., 0.04, 3.)] {
            let Some(k) = self.state.history.iter().rposition(|r| self.now - r.at >= seconds) else { continue };
            let samples = &self.state.history[k..];
            if self.counts && self.steps.saturating_sub(samples[0].steps) < (1.25 * seconds) as i64 {
                continue;
            }
            let n = samples.len() as f64;
            let t = samples.iter().map(|s| s.at).sum::<f64>() / n;
            let mean = samples.iter().map(|s| s.height).sum::<f64>() / n;
            let climb = samples.iter().map(|s| (s.at - t) * (s.height - mean)).sum::<f64>()
                / samples.iter().map(|s| (s.at - t).powi(2)).sum::<f64>();
            let mut d = floor - *zero - mean;
            let e = self.estimate - *zero - mean;
            if seconds == 8. && self.counts && self.probability > 0.9 && e.abs() < d.abs() {
                d = e;
            }
            if climb.abs() < slow && d.abs() < tolerance {
                *zero += d;
                break;
            }
        }
    }
}
