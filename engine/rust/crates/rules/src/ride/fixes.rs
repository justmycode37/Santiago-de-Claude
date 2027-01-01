use super::line::{distance, place, Point};
use crate::motion::{course, Fix as SensorFix, Need};
use serde::{Deserialize, Serialize};

#[derive(Clone, Copy, Deserialize)]
pub(crate) struct Fix {
    #[serde(skip)]
    pub index: usize,
    pub ll: Point,
    pub t: f64,
    pub acc: f64,
    pub speed: Option<f64>,
    pub course: Option<f64>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct Motion {
    disp_m: f64,
    pub speed: f64,
    span_ms: f64,
}

// Already sorted. Keep one fix per instant, starting after the last gap or wait.
pub(super) fn recent(all: &mut Vec<Fix>, now: f64) -> &[Fix] {
    all.retain(|f| f.t > now - 120_000. && f.acc <= 60.);
    all.dedup_by(|a, b| a.t == b.t);
    let start = all.windows(2).rposition(|w| w[1].t - w[0].t > 30_000.).map_or(0, |i| i + 1);
    let win = &all[start..];
    for (i, z) in win.iter().enumerate().rev() {
        if z.t - win[0].t < 45_000. {
            break;
        }
        for a in win[..i].iter().rev() {
            if distance(a.ll, z.ll) > 40. {
                break;
            }
            if z.t - a.t >= 45_000. {
                return &win[i..];
            }
        }
    }
    win
}

pub(super) fn motion(win: &[Fix], now: f64) -> Option<Motion> {
    let (a, z) = (win.first()?, win.last()?);
    let span_ms = z.t - a.t;
    if win.len() < 4 || span_ms < 40_000. || now - z.t > 20_000. {
        return None;
    }
    let disp_m = distance(a.ll, z.ll);
    let speed = disp_m / (span_ms / 1000.);
    if disp_m < 300. || speed < 3.5 {
        return None;
    }
    // A runner can cover that distance too. Require a fast stretch lasting at least 15 s.
    let mut j = 0;
    for f in win {
        while win.get(j)?.t - f.t < 15_000. {
            j += 1;
        }
        let g = &win[j];
        if distance(f.ll, g.ll) / ((g.t - f.t) / 1000.) >= 6.5 {
            return Some(Motion { disp_m, speed, span_ms });
        }
    }
    None
}

pub(super) fn heading(fixes: &[Fix]) -> Option<f64> {
    let samples =
        fixes.iter().map(|f| SensorFix { ll: place(f.ll), t: f.t, acc: f.acc, speed: f.speed, course: f.course });
    let need = Need { within_ms: 20_000., max_acc: 50., min_m: 30., course_min_v: 1. };
    course(samples, need).map(|c| c.deg)
}

pub(super) fn pace(win: &[Fix], now: f64, moving: bool) -> &'static str {
    if moving {
        return "vehicle";
    }
    let Some(z) = win.last().filter(|z| z.acc <= 50. && now - z.t <= 30_000.) else { return "still" };
    let Some(a) = win.iter().find(|a| a.acc <= 50. && a.t >= z.t - 60_000.) else { return "still" };
    let d = distance(a.ll, z.ll);
    if z.t - a.t < 10_000. || d <= a.acc + z.acc {
        return "still";
    }
    let speed = d / ((z.t - a.t) / 1000.);
    if speed > 2.6 {
        "vehicle"
    } else if speed >= 0.4 {
        "walk"
    } else {
        "still"
    }
}
