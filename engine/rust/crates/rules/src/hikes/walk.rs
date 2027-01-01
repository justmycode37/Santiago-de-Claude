//! On-device trail matching. Carry only the hypotheses of this walk between fixes.
//! Distances along a trail are in km, GPS errors and heights in m, times in ms.
//! At a crossing keep both directions on each pass until one leads by SURE.
use super::wire::Fix;

// longitude, latitude, cumulative km
pub(super) type Point = [f64; 3];
const END: f64 = 0.05;
const SAME: f64 = 0.15;
const SURE: f64 = 3.;
pub(super) const UNSEEN: f64 = 90_000.;

#[derive(Clone, Copy)]
struct Place {
    km: f64,
    dir: i8,
    cost: f64,
}

impl Place {
    fn left(self, total: f64) -> f64 {
        if self.dir > 0 {
            total - self.km
        } else {
            self.km
        }
    }
    fn same(self, other: Self, total: f64) -> bool {
        (self.left(total) - other.left(total)).abs() < SAME
            && (self.dir == other.dir || (self.km - other.km).abs() >= SAME)
    }
}

/// One walk along a trail, as far as the fixes tell.
pub(super) struct Walk {
    places: Vec<Place>,
    dir: i8,
    pub at: Fix,
    /// When it was last heard of.
    pub seen: f64,
    on: f64,
    pub off: Option<f64>,
    pub unseen: f64,
}

fn best(places: &[Place], dir: i8) -> Option<Place> {
    places.iter().filter(|p| dir == 0 || p.dir == dir).min_by(|a, b| a.cost.total_cmp(&b.cost)).copied()
}

fn xy(a: &[f64], b: &[f64]) -> (f64, f64) {
    ((a[0] - b[0]) * 111_195. * b[1].to_radians().cos(), (a[1] - b[1]) * 111_195.)
}
fn distance(a: &[f64], b: &[f64]) -> f64 {
    let (x, y) = xy(a, b);
    x.hypot(y)
}

fn point(line: &[Point], km: f64) -> [f64; 2] {
    let i = line.partition_point(|p| p[2] < km).clamp(1, line.len() - 1);
    let (a, b) = (line[i - 1], line[i]);
    let t = ((km - a[2]) / (b[2] - a[2]).max(f64::EPSILON)).clamp(0., 1.);
    [a[0] + t * (b[0] - a[0]), a[1] + t * (b[1] - a[1])]
}

// Adjacent parts of a GPX file meet at the same walked km, even kilometres apart on the map.
// Either side is a possible place to have left the trail.
fn away(line: &[Point], km: f64, fix: Fix) -> f64 {
    let i = line.partition_point(|p| p[2] < km - 1e-9);
    line[i..]
        .iter()
        .take_while(|p| p[2] <= km + 1e-9)
        .map(|p| distance(p, &*fix.ll))
        .fold(distance(&point(line, km), &*fix.ll), f64::min)
}

// One minimum per pass, including a second pass just across a hairpin.
fn nearby(line: &[Point], fix: Fix, total: f64) -> Vec<(f64, f64)> {
    let tol = (fix.acc + 25.).max(40.);
    let mut found: Vec<(f64, f64)> = vec![];
    let mut peak = f64::INFINITY;
    for pair in line.windows(2) {
        let (a, b) = (pair[0], pair[1]);
        if b[2] - a[2] <= 1e-9 {
            peak = f64::INFINITY;
            continue;
        }
        let (x, y) = xy(&a, &*fix.ll);
        let (u, v) = xy(&b, &*fix.ll);
        let (dx, dy) = (u - x, v - y);
        peak = peak.max(x.hypot(y));
        let t = (-(x * dx + y * dy) / (dx * dx + dy * dy).max(f64::EPSILON)).clamp(0., 1.);
        let d = (x + dx * t).hypot(y + dy * t);
        if d > tol {
            peak = f64::INFINITY;
            continue;
        }
        let km = a[2] + t * (b[2] - a[2]);
        match found.last_mut() {
            Some(last) if peak <= tol && peak - last.1.max(d) <= 1. => {
                if d >= last.1 {
                    continue;
                }
                *last = (km, d);
            }
            _ => found.push((km, d)),
        }
        peak = d;
    }
    if distance(&line[0], &line[line.len() - 1]) < 100. {
        let start = found.iter().position(|p| p.0 < END);
        let end = found.iter().position(|p| total - p.0 < END);
        match (start, end) {
            (Some(i), None) => found.push((total, found[i].1)),
            (None, Some(i)) => found.insert(0, (0., found[i].1)),
            (Some(i), Some(j)) => {
                let d = found[i].1.min(found[j].1);
                found[i].1 = d;
                found[j].1 = d;
            }
            _ => {}
        }
    }
    found
}

pub(super) fn follow(line: &[Point], total: f64, mut old: Option<Walk>, fix: Fix) -> Option<Walk> {
    if !(0.0..=60.0).contains(&fix.acc) || old.as_ref().is_some_and(|w| fix.t <= w.seen) {
        return old;
    }
    let gap = old.as_ref().map_or(0., |w| fix.t - w.seen);
    if let Some(w) = &mut old {
        if w.off.is_none() && gap <= UNSEEN && distance(&*w.at.ll, &*fix.ll) < fix.acc.min(30.) {
            w.seen = fix.t;
            w.on = fix.t;
            return old;
        }
    }
    let found = nearby(line, fix, total);
    if found.is_empty() {
        let w = old.as_mut()?;
        w.off = Some(away(line, best(&w.places, 0)?.km, fix));
        w.seen = fix.t;
        if gap > UNSEEN {
            w.unseen += gap;
        }
        return old;
    }
    let start = found.iter().any(|p| p.0 < END);
    let circuit = start
        && !(0..50).all(|i| {
            let s = total * f64::from(i) / 100.;
            distance(&point(line, s), &point(line, total - s)) < 40.
        });
    let reach = 0.03
        + fix.acc / 1000.
        + old.as_ref().map_or(0., |w| {
            0.0025 * (w.unseen + gap) / 1000. + if w.off.is_some() { distance(&*w.at.ll, &*fix.ll) / 500. } else { 0. }
        });
    let weight = old.as_ref().map_or(1., |w| ((fix.t - w.at.t) / 10_000.).min(1.));
    let mut places = vec![];
    for (km, d) in found {
        for dir in [1, -1] {
            let back = dir < 0 && total - km < 2. * END;
            let mut cost: f64 = if dir > 0 || (back && !start) {
                0.
            } else if km < END {
                4.
            } else {
                2.
            };
            if start && km >= END && !(back && circuit) {
                cost += 5.;
            }
            if let Some(w) = &old {
                cost += 8.;
                for p in &w.places {
                    let moved = km - p.km;
                    cost = cost.min(
                        p.cost
                            + if dir == p.dir || p.left(total) < END { 0. } else { 6. }
                            + (-moved * f64::from(dir)).max(0.) / (fix.acc / 1000.).max(0.02)
                            + (moved.abs() - reach).max(0.) / 0.05,
                    );
                }
            }
            cost += weight * ((d / fix.acc.max(10.)).powi(2) / 2.).min(2.);
            places.push(Place { km, dir, cost });
        }
    }
    let top = best(&places, 0)?;
    for p in &mut places {
        p.cost -= top.cost;
    }
    places.retain(|p| p.cost < 16.);
    let score = |dir| best(&places, dir).map_or(16., |p| p.cost);
    let lead = score(-1) - score(1);
    let was = old.as_ref().filter(|w| w.dir != 0).and_then(|w| best(&w.places, w.dir));
    let pair = was.and_then(|p| Some((p, best(&places, p.dir)?)));
    let turned = pair.is_some_and(|(a, b)| a.left(total) < 2. * END && b.left(total) >= 2. * END);
    let switching = old.as_ref().is_some_and(|w| f64::from(w.dir) * lead < 0.);
    let dir = if lead.abs() >= if switching && !turned { 2. * SURE } else { SURE } {
        if lead > 0. {
            1
        } else {
            -1
        }
    } else if let Some((p, _)) = pair.filter(|(a, b)| !turned && (a.km - b.km).abs() < SAME) {
        p.dir
    } else if places.iter().all(|p| p.cost >= SURE || p.same(top, total)) {
        top.dir
    } else {
        0
    };
    Some(Walk { places, dir, at: fix, seen: fix.t, on: fix.t, off: None, unseen: 0. })
}

/// What a walk says at a moment.
pub(super) enum Says {
    /// Far from it.
    Nothing,
    Waiting,
    /// `true`: off the trail.
    Somewhere(bool),
    /// At this km of the line, `true` for towards its start, with so many km to go on the line.
    At { km: f64, reverse: bool, left: f64, off: bool },
}
impl Walk {
    pub(super) fn says(&self, total: f64, now: f64) -> Says {
        let away = self.off.unwrap_or(0.);
        if away > 1000. {
            return Says::Nothing;
        }
        if now - self.seen > UNSEEN {
            return Says::Waiting;
        }
        let lost = away > 300. || self.unseen > 0.;
        let off = lost || (away > 0. && self.seen - self.on >= 20_000.);
        let Some(p) = best(&self.places, self.dir).filter(|_| self.dir != 0 && !lost) else {
            return Says::Somewhere(off);
        };
        if self.places.iter().any(|q| q.cost < SURE && (q.km - p.km).abs() >= SAME && !q.same(p, total)) {
            return Says::Somewhere(off);
        }
        Says::At { km: p.km, reverse: p.dir < 0, left: p.left(total), off }
    }
}
/// So near its end they have arrived (km).
pub(super) const THERE: f64 = END;
