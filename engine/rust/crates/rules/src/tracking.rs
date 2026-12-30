//! Local trip following. Times are milliseconds, along-track positions km and distances metres.
pub(crate) const FRESH_FIX_MS: u32 = 90_000;
pub(crate) const USABLE_FIX_M: u32 = 400;

mod follow;
mod indoor;
mod projection;
mod station;
mod stops;
mod travel;

use serde::{Deserialize, Serialize};
use serde_json::{json, Value};

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub(super) enum Question {
    Locate(Box<indoor::Query>),
    Stops(stops::Query),
    Follow(Box<follow::Input>),
    Snap(projection::Request),
    Height(Box<station::Height>),
    Along(station::Along),
    Clock(travel::Clock),
    Riding(travel::Riding),
    Route(Route),
    Missed(Departure),
    Rolling(Rolling),
    Walk(Walk),
    Progress(Progress),
    Reached(Reached),
}

impl Question {
    pub(super) fn answer(self) -> Value {
        match self {
            Self::Locate(q) => q.answer(),
            Self::Stops(q) => q.sync(),
            Self::Follow(q) => q.advance(),
            Self::Snap(q) => q.answer(),
            Self::Height(q) => q.update(),
            Self::Along(q) => q.advance(),
            Self::Clock(q) => q.place(),
            Self::Riding(q) => q.place(),
            Self::Route(r) => r.follow(),
            Self::Missed(d) => json!(d.missed()),
            Self::Rolling(r) => json!(r.rolling()),
            Self::Walk(w) => w.times(),
            Self::Progress(p) => p.follow(),
            Self::Reached(r) => json!(r.reached()),
        }
    }
}

#[derive(Default, Deserialize, Serialize, Clone, Copy)]
#[serde(default, rename_all = "camelCase")]
struct Counts {
    on_route: bool,
    off: bool,
    off_count: u32,
    off_at: Option<f64>,
    back_count: u32,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct Route {
    previous: Option<Counts>,
    fresh: bool,
    at: f64,
    raw_acc: f64,
    tol: f64,
    near: f64,
    starts_elsewhere: bool,
    #[serde(default)]
    left_early: bool,
    finish: Finish,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Finish {
    left_km: f64,
    final_walk: bool,
    past_rides: bool,
    last_ride_left_km: Option<f64>,
    until_arrival: Option<f64>,
    destination_m: Option<f64>,
    end_m: Option<f64>,
    ride_speed: Option<f64>,
}

impl Route {
    fn follow(self) -> Value {
        let (counts, track, arrived, permanent) = self.decide();
        let mut out = json!(counts);
        out["track"] = json!(track);
        out["arrived"] = json!(arrived);
        out["permanent"] = json!(permanent);
        out
    }
    fn decide(self) -> (Counts, bool, bool, bool) {
        let was = self.previous.unwrap_or_default();
        let near = self.near <= self.tol;
        let on_route = was.on_route || near;
        let poor = self.raw_acc > 50.;
        let inc = u32::from(self.fresh);
        let back = if was.off && near { was.back_count.saturating_add(inc) } else { 0 };
        let count = if !near {
            was.off_count.saturating_add(inc)
        } else if was.off && back < if poor { 2 } else { 1 } {
            was.off_count
        } else {
            0
        };
        let since = if near {
            was.off_at.filter(|_| was.off)
        } else {
            Some(was.off_at.filter(|_| was.off_count > 0).unwrap_or(self.at))
        };
        let confirmed = if poor { count >= 3 && self.at - since.unwrap_or(self.at) >= 8000. } else { count >= 2 };
        // A pending reroute can suppress this warning without losing the counters.
        let off = self.left_early || confirmed || (was.off && count > 0);
        let (arrived, permanent) = self.finish.arrival(self.raw_acc);
        (
            Counts { on_route, off, off_count: count, off_at: since, back_count: back },
            on_route || !self.starts_elsewhere,
            arrived,
            permanent,
        )
    }
}

impl Finish {
    fn arrival(self, acc: f64) -> (bool, bool) {
        if self.ride_speed.is_some_and(|v| v > 1.5) {
            return (false, false);
        }
        let radius = acc.clamp(20., 40.);
        let there = self.destination_m.is_some_and(|m| m < radius) || self.end_m.is_some_and(|m| m < radius.max(25.));
        let pulling_in = self.last_ride_left_km.is_some_and(|km| km < 0.025);
        let ridden = self.past_rides || self.until_arrival.is_some_and(|ms| ms <= 0. || ms <= 60_000. && !pulling_in);
        let arrived = (self.past_rides || !self.final_walk) && self.left_km < 0.025 || there && ridden;
        (arrived, arrived && there)
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct Departure {
    age: f64,
    late: f64,
    aboard: bool,
    measured: bool,
    forecast: bool,
    vehicle_km: Option<f64>,
    // No distance means this is not the step ending at the boarding stop.
    stop_km: Option<f64>,
    #[serde(default)]
    reported: bool,
    #[serde(default)]
    watched: bool,
    #[serde(default)]
    walking_to_local: bool,
    speed: Option<f64>,
}

impl Departure {
    fn missed(self) -> bool {
        if self.age > 20_000. || self.late < 90_000. || self.aboard {
            return false;
        }
        if self.measured || self.reported && self.forecast && self.late >= 120_000. && self.speed.unwrap_or(0.) < 3.5 {
            return true;
        }
        if self.vehicle_km.is_some_and(|km| km <= 0.4) {
            return false;
        }
        let at_stop = self.stop_km.is_some_and(|km| km <= 0.05);
        // Only a positive observation that the traveller stayed behind overrides waiting at the stop.
        let away = self.walking_to_local && self.stop_km.is_some_and(|km| km > 0.05);
        if self.watched && self.forecast && self.late >= if away { 120_000. } else { 240_000. } {
            return true;
        }
        !at_stop && self.late >= if self.forecast { 180_000. } else { 480_000. }
    }
}

const ROLL_WINDOW: f64 = 20_000.;

#[derive(Deserialize)]
struct Sample {
    at: f64,
    acc: f64,
    d: f64,
    km: f64,
}

#[derive(Deserialize)]
pub(super) struct Rolling {
    departure: Option<f64>,
    last: f64,
    speed: Option<f64>,
    samples: Vec<Sample>,
}

impl Rolling {
    // Close to a long platform the line alone cannot establish boarding. Require
    // sustained motion with the vehicle, not one jump or a drifting stationary phone.
    fn rolling(self) -> bool {
        if self.speed.is_some_and(|v| v < 3.) {
            return false;
        }
        let max_acc = if self.speed.is_some_and(|v| v >= 6.) { 60. } else { 30. };
        let mut on = self.samples.into_iter().rev().filter(|f| {
            f.at > self.last - ROLL_WINDOW
                && f.at >= self.departure.unwrap_or(0.) - 60_000.
                && f.acc <= max_acc
                && f.d <= f.acc.max(30.) + 10.
        });
        let Some(last) = on.next().filter(|f| f.at == self.last) else { return false };
        let mut previous = last.km;
        let mut hop: f64 = 0.;
        for first in on {
            hop = hop.max((previous - first.km) * 1000.);
            previous = first.km;
            let ms = last.at - first.at;
            if ms >= 8000. {
                let gone = (last.km - first.km) * 1000.;
                return gone >= 6. * ms / 1000. && gone >= first.acc.max(last.acc) + 20. && hop <= 0.7 * gone;
            }
        }
        false
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Piece {
    km: f64,
    metres: Option<f64>,
    seconds: Option<f64>,
    #[serde(default)]
    straight: bool,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct Walk {
    pieces: Vec<Piece>,
    pace: f64,
    done_km: f64,
    on_km: f64,
    now: f64,
    fix_at: Option<f64>,
    past_eta: Option<f64>,
}

impl Walk {
    fn times(self) -> Value {
        let pace = self.pace.max(0.1);
        let done = self.done_km * 1000.;
        let (mut line, mut metres, mut seconds) = (0., done, 0.);
        for p in self.pieces {
            let m = p.km * 1000.;
            line += m;
            metres += p.metres.unwrap_or(m);
            seconds += p.seconds.unwrap_or_else(|| m * if p.straight { 1.35 } else { 1. } / pace);
        }
        let walk = (done / pace + seconds).round();
        let shown = if metres >= 10. { walk.max(30.) } else { walk };
        let rate = seconds / line.max(1.);
        let left = (line - self.on_km * 1000.).max(0.);
        let at = self.fix_at.filter(|t| self.now - t < 20_000.).unwrap_or(self.now);
        let eta = self.past_eta.unwrap_or(at + left * rate * 1000.);
        json!({"sPerM":rate, "eta":eta, "leftM":left, "at":at, "walkS":walk, "minutes": (shown / 60.).round() as u64})
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct Progress {
    at: f64,
    left_m: f64,
    s_per_m: Option<f64>,
    previous_eta: Option<f64>,
    end_m: Option<f64>,
    scheduled: Option<f64>,
    seen: Option<f64>,
}

fn reached_at(at: f64, scheduled: Option<f64>, seen: Option<f64>) -> f64 {
    at.min(scheduled.unwrap_or(at).max(seen.unwrap_or(f64::NEG_INFINITY)))
}

impl Progress {
    fn follow(self) -> Value {
        let eta = self.s_per_m.map(|rate| self.at + self.left_m.max(0.) * rate * 1000.);
        let changed = eta.zip(self.previous_eta).is_some_and(|(a, b)| (a - b).abs() > 20_000.);
        let got = (self.left_m < 90. && self.end_m.is_some_and(|m| m < 30.))
            .then(|| reached_at(self.at, self.scheduled, self.seen));
        json!({"eta":eta, "changed":changed, "got":got})
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct Reached {
    at: f64,
    scheduled: Option<f64>,
    seen: Option<f64>,
    along_km: f64,
    end_km: f64,
    train: bool,
    #[serde(default)]
    walked: bool,
}

impl Reached {
    fn reached(self) -> Option<f64> {
        let radius = if self.scheduled.is_none_or(|t| self.at < t - 60_000.) {
            0.03
        } else if self.train {
            0.2
        } else {
            0.05
        };
        (self.walked || self.along_km < radius && self.end_km < radius)
            .then(|| reached_at(self.at, self.scheduled, self.seen))
    }
}

#[cfg(test)]
mod tests;
