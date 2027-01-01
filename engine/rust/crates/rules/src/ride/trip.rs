use super::fixes::{motion, Fix};
use super::line::{distance, km, Foot, Line, Point};
use crate::live::vehicle::{timed, Due};
use serde::{Deserialize, Serialize};

/// A ride of the journey comes with its path and its stops along it, any other `trip` as the engine answers it.
#[derive(Default, Deserialize)]
pub(crate) struct Given {
    pub key: String,
    #[serde(default)]
    pub planned: bool,
    #[serde(default)]
    pub live: bool,
    /// The ride planned does not run. A whole `trip` says so itself.
    #[serde(default)]
    pub cancelled: bool,
    #[serde(default)]
    pub path: Vec<Point>,
    #[serde(default)]
    pub stops: Vec<Stop>,
    pub trip: Option<Whole>,
}

#[derive(Default, Deserialize)]
#[serde(default, rename_all = "camelCase")]
pub(crate) struct Whole {
    pub line: String,
    pub cancelled: bool,
    /// Encoded, with the place in it of each call.
    pub path: String,
    pub path_at: Vec<i64>,
    pub calls: Vec<Call>,
}

#[derive(Deserialize)]
pub(crate) struct Call {
    pub seq: i32,
    pub arr: Option<f64>,
    pub dep: Option<f64>,
    #[serde(default)]
    pub skipped: bool,
    #[serde(default)]
    pub station: String,
    pub ll: Option<Point>,
}

#[derive(Clone, Deserialize)]
#[serde(from = "Given")]
pub(crate) struct Candidate {
    pub key: String,
    pub planned: bool,
    pub live: bool,
    pub path: Vec<Point>,
    pub stops: Vec<Stop>,
    pub line: String,
    /// A trip nobody can be placed on. They may be on it all the same.
    pub unknown: bool,
}

#[derive(Clone, Deserialize)]
pub(crate) struct Stop {
    pub seq: i32,
    pub km: f64,
    pub arr: Option<f64>,
    pub dep: Option<f64>,
    #[serde(default)]
    pub station: String,
}

impl From<Given> for Candidate {
    fn from(g: Given) -> Self {
        let Given { key, planned, live, cancelled, path, stops, trip } = g;
        // Nobody sits in it: what comes in its place at its time is another one.
        if cancelled || trip.as_ref().is_some_and(|t| t.cancelled) {
            return Self { key, planned, live, path: vec![], stops: vec![], line: String::new(), unknown: false };
        }
        let Some(trip) = trip else {
            return Self { key, planned, live, path, stops, line: String::new(), unknown: false };
        };
        let line = trip.line.clone();
        let (path, stops) = trip.along().unwrap_or_default();
        Self { key, planned, live, unknown: stops.is_empty(), path, stops, line }
    }
}

impl Whole {
    /// Its way and the calls it makes today along it. A way that does not say where each call is in it is as good as
    /// none: the trip then goes straight from call to call, and one without a position is where the one before it is.
    fn along(self) -> Option<(Vec<Point>, Vec<Stop>)> {
        let mut path: Vec<Point> =
            crate::geo::decode_at(&self.path, crate::geo::FINE).iter().map(|p| [p.lon, p.lat]).collect();
        let mut at: Vec<_> = self.path_at.iter().map_while(|&i| usize::try_from(i).ok()).collect();
        if path.len() < 2
            || at.len() != self.calls.len()
            || !at.is_sorted()
            || at.last().is_some_and(|&i| i >= path.len())
        {
            path.clear();
            at = self
                .calls
                .iter()
                .map(|c| {
                    path.extend(c.ll);
                    path.len().saturating_sub(1)
                })
                .collect();
        }
        if path.len() < 2 {
            return None;
        }
        let mut cum = vec![0.; path.len()];
        for i in 1..path.len() {
            cum[i] = cum[i - 1] + km(path[i - 1], path[i]);
        }
        let stops: Vec<_> = self
            .calls
            .into_iter()
            .zip(at)
            .filter(|(c, _)| !c.skipped)
            .map(|(c, i)| Stop { seq: c.seq, km: cum[i], arr: c.arr, dep: c.dep, station: c.station })
            .collect();
        (stops.len() > 1).then_some((path, stops))
    }
}

#[derive(Clone, Copy, Serialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct Match<'a> {
    pub key: &'a str,
    pub score: f64,
    board_seq: i32,
    pub last_seq: i32,
    pub next_seq: Option<i32>,
    km: f64,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct Hit<'a> {
    pub r#match: Match<'a>,
    score: f64,
    d: f64,
    gap: f64,
    #[serde(flatten)]
    pub details: Option<Details>,
}

#[derive(Default, Serialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct Details {
    dist_m: Option<f64>,
    turn: Option<f64>,
    toward: Option<bool>,
}

pub(super) struct Trip<'a> {
    c: &'a Candidate,
    line: Line<'a>,
    times: Vec<Due>,
    median_limit: f64,
    gap_limit: f64,
}

impl<'a> Trip<'a> {
    pub fn new(c: &'a Candidate) -> Option<Self> {
        let times: Vec<_> = c
            .stops
            .iter()
            .filter_map(|s| Some(Due { km: s.km, arr: s.arr.or(s.dep)?, dep: s.dep.or(s.arr)? }))
            .collect();
        if c.path.len() < 2 || times.len() < 2 {
            return None;
        }
        let (median_limit, gap_limit) = if c.live { (90., 180.) } else { (150., 240.) };
        Some(Self { c, line: Line::new(&c.path), times, median_limit, gap_limit })
    }

    // Within 30 m of a stop, any time during the dwell fits.
    fn gap(&self, km: f64, t: f64) -> Option<f64> {
        let s = &self.times;
        if km < s[0].km - 0.03 || km > s.last()?.km + 0.03 {
            return None;
        }
        let i = s.partition_point(|x| x.km < km && km - x.km > 0.03);
        let b = s.get(i)?;
        if (km - b.km).abs() <= 0.03 {
            return Some(if t < b.arr { b.arr - t } else { (t - b.dep).max(0.) });
        }
        let a = s.get(i.checked_sub(1)?)?;
        let at = a.dep + (b.arr - a.dep) * ((km - a.km) / (b.km - a.km));
        Some((at - t).abs())
    }

    fn vehicle_km(&self, t: f64) -> Option<f64> {
        if let Some((_, _, km)) = timed(&self.times, t) {
            return Some(km);
        }
        let end = self.times.last()?;
        (t <= end.arr + 120.).then_some(end.km)
    }

    fn match_at(&self, score: f64, km: f64, board: Option<&Stop>) -> Match<'a> {
        let stops = &self.c.stops;
        let i = stops.partition_point(|s| s.km <= km + 0.03);
        let last = stops[..i].last().or(board).unwrap_or(&stops[0]);
        Match {
            key: &self.c.key,
            score,
            board_seq: board.unwrap_or(last).seq,
            last_seq: last.seq,
            next_seq: stops.get(i).map(|s| s.seq),
            km,
        }
    }

    pub fn track(&self, win: &[Fix], now: f64) -> Option<Match<'a>> {
        for (i, f) in win.iter().enumerate() {
            let passes = self.line.passes(f.ll, tolerance(f));
            if passes.is_empty() {
                continue;
            }
            // A walk to the stop may precede a ride. The ride alone must still qualify.
            let ride = &win[i..];
            if i > 0 && motion(ride, now).is_none() {
                return None;
            }
            return passes
                .into_iter()
                .filter_map(|first| self.follow(ride, first))
                .min_by(|a, b| a.score.total_cmp(&b.score));
        }
        None
    }

    fn follow(&self, ride: &[Fix], first: Foot) -> Option<Match<'a>> {
        const BACK_KM: f64 = 0.08;
        let stops = &self.c.stops;
        let board = stops.iter().rfind(|s| s.km <= first.km + 0.05).unwrap_or(&stops[0]);
        if board.dep.or(board.arr).is_some_and(|left| left > ride[0].t / 1000. + 90.) {
            return None;
        }
        let mut foot = first;
        let mut top = first.km;
        let mut gaps = Vec::with_capacity(ride.len());
        for (i, f) in ride.iter().enumerate() {
            let tol = tolerance(f);
            if i > 0 {
                foot = self.line.nearest(f.ll, foot.km - BACK_KM);
                if foot.d > tol {
                    let any = self.line.nearest(f.ll, 0.);
                    if any.d < foot.d {
                        foot = any;
                    }
                }
                if foot.km < top - BACK_KM {
                    return None;
                }
                top = top.max(foot.km);
            }
            if foot.d <= tol {
                let gap = self.gap(foot.km, f.t / 1000.)?;
                if gap > self.gap_limit {
                    return None;
                }
                gaps.push(gap);
            }
        }
        let z = ride.last()?;
        if foot.d > tolerance(z)
            || (gaps.len() as f64) < 0.8 * ride.len() as f64
            || foot.km - first.km < 0.7 * (distance(ride[0].ll, z.ll) / 1000.)
        {
            return None;
        }
        gaps.sort_unstable_by(f64::total_cmp);
        let score = (gaps[(gaps.len() - 1) / 2] + gaps[gaps.len() / 2]) / 2.;
        (score <= self.median_limit).then(|| self.match_at(score, foot.km, Some(board)))
    }

    pub fn scan(&self, z: &Fix, head: Option<f64>, now: f64, dest: Option<Point>, nearby: bool) -> Option<Hit<'a>> {
        let (age, acc, tol, limit) = if nearby {
            (90_000., 400., 800., 420.)
        } else {
            (30_000., 100., (z.acc + 30.).clamp(40., 100.), self.gap_limit)
        };
        if now - z.t > age || z.acc > acc {
            return None;
        }
        let dist_m =
            if nearby { Some(distance(z.ll, self.line.point(self.vehicle_km(now / 1000.)?)).round()) } else { None };
        self.line
            .passes(z.ll, tol)
            .into_iter()
            .filter_map(|q| {
                let gap = self.gap(q.km, z.t / 1000.)?;
                if gap > limit {
                    return None;
                }
                let turn = head.and_then(|h| self.line.turn(q.km, h));
                let mut score = gap + q.d * 0.5;
                let mut toward = None;
                if let Some(d) = dist_m {
                    score += d * 0.05;
                    if let Some(angle) = turn {
                        score += 150. * (1. - angle.to_radians().cos());
                    } else {
                        toward = dest.and_then(|p| self.line.toward(q.km, p));
                        if toward == Some(false) {
                            score += 120.;
                        }
                    }
                } else if turn.is_some_and(|t| t > 70.) {
                    return None;
                }
                let details = nearby.then_some(Details { dist_m, turn, toward });
                Some(Hit { r#match: self.match_at(score, q.km, None), score, d: q.d, gap, details })
            })
            .min_by(|a, b| a.score.total_cmp(&b.score))
    }
}

fn tolerance(f: &Fix) -> f64 {
    (f.acc + 30.).clamp(40., 90.)
}
