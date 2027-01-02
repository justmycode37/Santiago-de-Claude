//! Which vehicles a map has, how near they are to what is seen of it, and when it is worth drawing them again.
use crate::geo::{xy, Place, M_PER_DEG};
use serde::Deserialize;
use std::collections::HashSet;

/// South, west, north, east.
pub type Bounds = [f64; 4];

pub struct Candidate<'a> {
    pub id: &'a str,
    pub at: Place,
    /// The lower ones come first, whatever they are away; those at 0 are never left out.
    pub tier: u8,
    pub retained: bool,
}
/// Which of them are shown: all, or the nearest ones where there are more than `limit`. Each only once.
pub fn rank(at: Place, limit: usize, rows: &[Candidate]) -> Vec<usize> {
    let mut seen = HashSet::new();
    let mut order: Vec<usize> = (0..rows.len()).filter(|&i| seen.insert(rows[i].id)).collect();
    if order.len() <= limit {
        return order;
    }
    let distance = |v: &Candidate| {
        let (x, y) = xy(v.at, at);
        x * x + y * y
    };
    order.sort_by(|&i, &j| {
        let (a, b) = (&rows[i], &rows[j]);
        (a.tier.cmp(&b.tier))
            .then_with(|| distance(a).total_cmp(&distance(b)))
            .then_with(|| b.retained.cmp(&a.retained))
            .then_with(|| a.id.cmp(b.id))
    });
    order.truncate(limit.max(rows.iter().filter(|r| r.tier == 0).count()));
    order
}

/// 0: far away, 1: as near as one goes in a moment, or as the view moves, 2: seen, `pad` metres round the view included.
pub fn sight(view: &Bounds, at: Place, pad: f64) -> u8 {
    let [south, west, north, east] = *view;
    let kx = M_PER_DEG * ((south + north) / 2.).to_radians().cos().max(0.1);
    let y = (south - at.lat).max(at.lat - north) * M_PER_DEG - pad;
    let x = (west - at.lon).max(at.lon - east) * kx - pad;
    // (however near one looks, a tram's length and the queue before it are near)
    let near = |span: f64, least: f64| (span).max(least).max(260.);
    if y <= 0. && x <= 0. {
        2
    } else if y <= near((north - south) * M_PER_DEG, 445.) && x <= near((east - west) * kx, 445.) {
        1
    } else {
        0
    }
}
pub fn metres_outside(view: &Bounds, at: Place, cars: &[[Place; 2]]) -> f64 {
    let [mut s, mut w, mut n, mut e] = [at.lat, at.lon, at.lat, at.lon];
    for p in cars.iter().flatten() {
        (s, w, n, e) = (s.min(p.lat), w.min(p.lon), n.max(p.lat), e.max(p.lon))
    }
    let kx = ((view[0] + view[2]) / 2.).to_radians().cos().max(0.1);
    let (y, x) = ((view[0] - n).max(s - view[2]), (view[1] - e).max(w - view[3]) * kx);
    (y.max(x) * M_PER_DEG).max(0.)
}

#[derive(Deserialize)]
pub struct Repaint {
    since: f64,
    speed: f64,
    tilted: bool,
    free: bool,
    least: Option<f64>,
}
impl Repaint {
    pub fn due(&self) -> bool {
        let p = if self.tilted && self.least.is_none() { 2. * self.speed } else { self.speed };
        let delay = if p <= 4. {
            0.25
        } else {
            let minimum = if p <= 20. && !self.tilted { 0.05 } else { self.least.unwrap_or_default() };
            if self.least.is_some() {
                minimum.max(0.5 / p)
            } else {
                minimum
            }
        };
        self.free || self.since >= delay - 0.004
    }
}

/// Time to the next scheduled frame (milliseconds), or -1 when idle.
pub struct Delay {
    pub running: bool,
    pub reduced: bool,
    pub active: bool,
    pub visible: bool,
    pub moving: bool,
    pub speed: f64,
    pub scale: f64,
    pub event: i64,
    pub follow: bool,
    pub arrival: i64,
    /// Until one that is not near yet can have come into view.
    pub far: i64,
}
impl Delay {
    pub fn ms(&self) -> i64 {
        if !self.running {
            return -1;
        }
        if self.follow && !self.reduced {
            return 33;
        }
        let far = if self.far < 0 { i64::MAX } else { self.far.max(500) };
        if !self.active || !self.visible && far == i64::MAX {
            return -1;
        }
        if self.reduced {
            return if self.visible { 1000 } else { far.max(1000) };
        }
        let arrival = if self.arrival < 0 { i64::MAX } else { self.arrival.clamp(33, 1000) };
        let next = if self.moving {
            (1500. / (self.speed.max(0.5) * self.scale.max(0.01))).round().clamp(33., 500.) as i64
        } else if self.event > 0 {
            self.event.max(1000)
        } else {
            i64::MAX
        };
        match next.min(arrival).min(far) {
            i64::MAX => -1,
            x => x,
        }
    }
}
