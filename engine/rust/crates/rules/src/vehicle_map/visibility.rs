//! Selection and persistence of visible vehicles. Results are source indices
//! so the host retains the original protobuf, timestamp and renderer handles.
use crate::geo::{xy, Place, M_PER_DEG};
use serde::Deserialize;
use std::collections::HashSet;

#[derive(Deserialize)]
pub struct Missed {
    present: HashSet<String>,
    previous: Vec<Previous>,
    limit: i32,
}
#[derive(Deserialize)]
struct Previous {
    id: Option<String>,
    missed: i32,
    remaining: Option<f64>,
}
impl Missed {
    pub fn kept(&self) -> Vec<[usize; 2]> {
        self.previous
            .iter()
            .enumerate()
            .filter_map(|(i, old)| {
                let id = old.id.as_ref()?;
                (!self.present.contains(id) && old.missed < self.limit && old.remaining.is_none_or(|r| r > 0.))
                    .then_some([i, (old.missed + 1) as usize])
            })
            .collect()
    }
}

#[derive(Deserialize)]
pub struct Rank {
    at: Place,
    limit: i32,
    selected: Option<String>,
    exclude: Option<String>,
    #[serde(default)]
    journey: HashSet<String>,
    rows: Vec<Candidate>,
}
#[derive(Deserialize)]
struct Candidate {
    id: Option<String>,
    at: Place,
    #[serde(default)]
    retained: bool,
    #[serde(default)]
    priority: bool,
}
impl Rank {
    pub fn order(&self) -> Vec<usize> {
        let mut seen = HashSet::new();
        let mut indexes: Vec<_> = self
            .rows
            .iter()
            .enumerate()
            .filter_map(|(i, v)| {
                if let Some(key) = &v.id {
                    if self.exclude.as_ref() == Some(key) || !seen.insert(key) {
                        return None;
                    }
                }
                Some(i)
            })
            .collect();
        let cap = self.limit.max(0) as usize;
        if indexes.len() > cap {
            let tier = |v: &Candidate| match &v.id {
                _ if v.priority => 0,
                Some(k) if self.selected.as_ref() == Some(k) => 0,
                Some(k) if self.journey.contains(k) => 1,
                _ => 2,
            };
            let distance = |v: &Candidate| {
                if v.priority {
                    return 0.;
                }
                let (x, y) = xy(v.at, self.at);
                x * x + y * y
            };
            indexes.sort_by(|&i, &j| {
                let a = &self.rows[i];
                let b = &self.rows[j];
                tier(a)
                    .cmp(&tier(b))
                    .then_with(|| distance(a).total_cmp(&distance(b)))
                    .then_with(|| b.retained.cmp(&a.retained))
                    .then_with(|| a.id.is_none().cmp(&b.id.is_none()))
                    .then_with(|| a.id.cmp(&b.id))
            });
            indexes.truncate(cap)
        }
        indexes
    }
}

#[derive(Deserialize)]
pub struct Viewport {
    bounds: [f64; 4],
    rows: Vec<(Place, f64, bool)>,
}
impl Viewport {
    /// 0 outside, 1 in the queue or pan margin, 2 visible.
    pub fn sight(&self) -> Vec<u8> {
        let [south, west, north, east] = self.bounds;
        let kx = M_PER_DEG * ((south + north) / 2.).to_radians().cos().max(0.1);
        let lat = (north - south).max(0.004).max(260. / M_PER_DEG);
        let lon = (east - west).max(0.006).max(260. / kx);
        self.rows
            .iter()
            .map(|&(at, held, selected)| {
                let y = (south - at.lat).max(at.lat - north) - held / M_PER_DEG;
                let x = (west - at.lon).max(at.lon - east) - held / kx;
                if selected || (y <= 160. / M_PER_DEG && x <= 160. / kx) {
                    2
                } else if y <= lat && x <= lon {
                    1
                } else {
                    0
                }
            })
            .collect()
    }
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
#[derive(Deserialize)]
pub struct Delay {
    running: bool,
    reduced: bool,
    active: bool,
    visible: bool,
    moving: bool,
    speed: f64,
    scale: f64,
    event: i64,
    follow: bool,
    arrival: i64,
}
impl Delay {
    pub fn ms(&self) -> i64 {
        if !self.running {
            return -1;
        }
        if self.follow && !self.reduced {
            return 33;
        }
        if !self.active || !self.visible {
            return -1;
        }
        if self.reduced {
            return 1000;
        }
        let arrival = if self.arrival < 0 { i64::MAX } else { self.arrival.clamp(33, 1000) };
        let next = if self.moving {
            (1500. / (self.speed.max(0.5) * self.scale.max(0.01))).round().clamp(33., 500.) as i64
        } else if self.event > 0 {
            self.event.max(1000)
        } else {
            i64::MAX
        };
        match next.min(arrival) {
            i64::MAX => -1,
            x => x,
        }
    }
}
