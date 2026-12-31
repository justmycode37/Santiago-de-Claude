//! Match successive fixes to a walk, including overlapping floors and lifts.
//! The caller keeps the last accepted snap and candidate between fixes.
use crate::{distance, Point};
use serde::{Deserialize, Serialize};

/// Where the last fix was found on the way.
#[derive(Clone, Default, Deserialize)]
pub struct Hint {
    pub along: Option<f64>,
    pub progress: Option<f64>,
    pub index: Option<usize>,
    pub t: Option<f64>,
}

#[derive(Clone, Deserialize)]
pub struct Step {
    pub kind: String,
    pub from: usize,
    pub to: usize,
}

#[derive(Default, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Fix {
    #[serde(default)]
    pub points: Vec<Point>,
    #[serde(default)]
    pub dists: Vec<f64>,
    #[serde(default)]
    pub steps: Vec<Step>,
    pub xy: [f64; 2],
    pub bbox: Option<[f64; 4]>,
    pub level: Option<f64>,
    pub accuracy: Option<f64>,
    pub hint: Option<Hint>,
    pub current: Option<i64>,
    pub manual_ago: Option<f64>,
    pub playing: Option<bool>,
    pub candidate: Option<i64>,
    pub seen: Option<u32>,
}

#[derive(Clone, Serialize)]
pub struct Snap {
    pub index: usize,
    pub t: f64,
    pub point: Point,
    pub dist: f64,
    pub along: f64,
    pub remaining: f64,
    pub step: usize,
    pub progress: f64,
}

/// What a fix says.
#[derive(Serialize)]
#[serde(untagged)]
pub enum Follow {
    /// So many metres from the station.
    Away {
        away: f64,
    },
    Here(Here),
}
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Here {
    pub snap: Option<Snap>,
    pub accuracy: f64,
    pub on_way: bool,
    pub same_floor: bool,
    /// The step one may have come to, and how many fixes have said so: to be given back with the next one.
    pub candidate: i64,
    pub seen: u32,
    /// The step to turn to.
    pub turn: Option<i64>,
}

impl Fix {
    fn snap(&self) -> Option<Snap> {
        let p = &self.points;
        let d = &self.dists;
        let [x, y] = self.xy;
        let at = [x, y, 0.];
        let first = *p.first()?;
        let step = |i| {
            self.steps
                .iter()
                .position(|s| s.kind != "arrive" && i >= s.from && i < s.to)
                .unwrap_or(self.steps.len().saturating_sub(1))
        };
        if p.len() == 1 {
            return Some(Snap {
                index: 0,
                t: 0.,
                point: first,
                dist: distance(first, at),
                along: 0.,
                remaining: 0.,
                step: step(0),
                progress: 0.,
            });
        }
        if d.len() != p.len() {
            return None;
        }
        let mut climb = vec![0.];
        let mut lifts = Vec::new();
        for (i, w) in p.windows(2).enumerate() {
            let flat = distance(w[0], w[1]);
            let dl = (w[0][2] - w[1][2]).abs();
            climb.push(climb[i] + if flat < 0.05 { 0. } else { dl });
            if flat < 0.05 && dl > 0.3 {
                lifts.push(i)
            }
        }
        let climb_at = |i: usize, t: f64| climb[i] + t * (climb[i + 1] - climb[i]);
        let prev = self.hint.as_ref().and_then(|h| {
            let along = h.along?;
            let (i, t) = if let Some(i) = h.index.filter(|&i| i < p.len() - 1) {
                (i, h.t.unwrap_or_default())
            } else {
                let i = d.partition_point(|&c| c < along).clamp(1, d.len() - 1) - 1;
                let span = d[i + 1] - d[i];
                (i, if span > 0. { ((along - d[i]) / span).clamp(0., 1.) } else { 0. })
            };
            Some((i, along, h.progress.unwrap_or(along), climb_at(i, t)))
        });
        let mut best = None;
        let mut min = f64::INFINITY;
        for (i, w) in p.windows(2).enumerate() {
            let (a, b) = (w[0], w[1]);
            let (dx, dy) = (b[0] - a[0], b[1] - a[1]);
            let l2 = dx * dx + dy * dy;
            let raw = if l2 > 1e-6 {
                ((x - a[0]) * dx + (y - a[1]) * dy) / l2
            } else if let Some(level) = self.level.filter(|_| b[2] != a[2]) {
                (level - a[2]) / (b[2] - a[2])
            } else if prev.is_some_and(|(pi, ..)| pi >= i) {
                1.
            } else {
                0.
            };
            let t = raw.clamp(0., 1.);
            let point = std::array::from_fn(|j| a[j] + t * (b[j] - a[j]));
            let dist = distance(point, at);
            let along = d[i] + t * (d[i + 1] - d[i]);
            let mut score = dist + self.level.map_or(0., |l| 10. * ((point[2] - l).abs() - 0.3).max(0.));
            if let Some((pi, was, progress, height)) = prev {
                let jump = along - was;
                let back = (-jump).max(progress - along);
                let dc = (climb_at(i, t) - height).abs();
                if back > 3. {
                    score += 0.5 * (back - 3.)
                } else if jump > 30. {
                    score += 0.2 * (jump - 30.)
                }
                if dc > 0.3 {
                    score += 15. * (dc - 0.3)
                }
                for &li in &lifts {
                    if pi < li && i > li {
                        score += (d[li] - was - 5.).max(0.)
                    } else if pi > li && i < li {
                        score += (was - d[li] - 5.).max(0.)
                    }
                }
            }
            if score < min - 1e-9 {
                min = score;
                best = Some(Snap {
                    index: i,
                    t,
                    point,
                    dist,
                    along,
                    remaining: (d[d.len() - 1] - along).max(0.),
                    step: step(i),
                    progress: along.max(prev.map_or(0., |p| p.2)),
                });
            }
        }
        best
    }

    pub fn answer(&self) -> Follow {
        let [x, y] = self.xy;
        if let Some([l, b, r, t]) = self.bbox {
            if (l - x).max(0.).max(x - r).hypot((b - y).max(0.).max(y - t)) > 150. {
                return Follow::Away { away: (x - (l + r) / 2.).hypot(y - (b + t) / 2.) };
            }
        }
        let accuracy = self.accuracy.unwrap_or(25.).max(1.);
        let snap = self.snap();
        let same_floor = snap.as_ref().is_some_and(|s| self.level.is_none_or(|l| (s.point[2] - l).abs() < 0.6));
        let on = snap.as_ref().is_some_and(|s| {
            let connector = self.steps.get(s.step).is_some_and(|step| !matches!(step.kind.as_str(), "walk" | "arrive"));
            (connector || same_floor) && accuracy <= 40. && s.dist <= accuracy.clamp(10., 25.)
        });
        let mut candidate = self.candidate.unwrap_or(-1);
        let mut seen = self.seen.unwrap_or_default();
        let mut turn = None;
        if let Some(s) =
            snap.as_ref().filter(|_| on && self.playing != Some(true) && self.manual_ago.is_none_or(|age| age > 20.))
        {
            if let Some(step) = self.steps.get(s.step) {
                let current = self.current.unwrap_or(-1);
                let index = s.step as i64;
                if index == current {
                    seen = 0
                } else {
                    seen = if candidate == index { seen.saturating_add(1) } else { 1 };
                    candidate = index;
                    if seen >= 2 || (index > current && self.dists.get(step.from).is_some_and(|d| s.along - d > 3.)) {
                        turn = Some(index);
                        candidate = -1;
                        seen = 0;
                    }
                }
            }
        }
        Follow::Here(Here { snap, accuracy, on_way: on, same_floor, candidate, seen, turn })
    }
}
