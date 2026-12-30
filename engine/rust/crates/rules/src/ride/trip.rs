use super::fixes::{motion, Fix};
use super::line::{distance, Foot, Line, Point};
use serde::{Deserialize, Serialize};

#[derive(Deserialize)]
pub(super) struct Candidate {
    pub key: String,
    #[serde(default)]
    pub planned: bool,
    #[serde(default)]
    live: bool,
    pub path: Vec<Point>,
    stops: Vec<Stop>,
}

#[derive(Deserialize)]
struct Stop {
    seq: i32,
    km: f64,
    arr: Option<f64>,
    dep: Option<f64>,
}

struct Time {
    km: f64,
    arr: f64,
    dep: f64,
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
    times: Vec<Time>,
    median_limit: f64,
    gap_limit: f64,
}

impl<'a> Trip<'a> {
    pub fn new(c: &'a Candidate) -> Option<Self> {
        let times: Vec<_> = c
            .stops
            .iter()
            .filter_map(|s| Some(Time { km: s.km, arr: s.arr.or(s.dep)?, dep: s.dep.or(s.arr)? }))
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
        for pair in self.times.windows(2) {
            let (a, b) = (&pair[0], &pair[1]);
            if t <= a.dep {
                return Some(a.km);
            }
            if t < b.arr {
                return Some(a.km + (b.km - a.km) * (t - a.dep) / (b.arr - a.dep).max(1.));
            }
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
