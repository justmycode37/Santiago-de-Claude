//! Measure height and segment IDs together. At a crossing, prefer a continuous grade
//! over the closest segment in the two-dimensional map.
use super::{geometry::*, survey::*};
use kante_tunnel::{Rails, Track};
use serde::Serialize;

#[derive(Serialize)]
pub(super) struct Profile {
    places: Vec<Point>,
    toward: Vec<Point>,
    sea: Vec<Option<f64>>,
    kinds: Vec<u8>,
    points: Vec<i32>,
}
impl Profile {
    pub fn sample(line: Line, step: f64) -> Option<Self> {
        let length = line.len() * 1000.;
        if length <= 0. || length >= 400000. || step < 0.5 {
            return None;
        }
        let n = (length / step).ceil() as usize;
        let places: Vec<_> = (0..=n).map(|i| line.at((step * i as f64).min(length) / 1000.)).collect();
        let toward = (0..=n).map(|i| places[i.saturating_sub(1)].local(places[(i + 1).min(n)])).collect();
        Some(Self { places, toward, sea: vec![None; n + 1], kinds: vec![0; n + 1], points: vec![-1; n + 1] })
    }
    pub fn match_heights(&mut self, g: &Graph, mode: i32, step: f64, track: Option<Track>) {
        struct State {
            spot: Option<Place>,
            cost: f64,
            prev: usize,
            last: Option<(f64, usize)>,
        }
        // (OpenStreetMap's tunnels are up to 45 m beside the survey's under a mountain, but tell which of two is meant)
        let along = |from: usize, to: usize| {
            let [a, b] = [from, to.min(self.places.len() - 1)].map(|i| [self.places[i].0, self.places[i].1]);
            track.map(|t| Rails::all().is_along(a, b, t))
        };
        let gaps: Vec<_> = (0..self.places.len()).map(|i| along(i, i + 1) == Some(true)).collect();
        let mut states = Vec::<State>::new();
        let mut previous = 0..0;
        for (i, &q) in self.places.iter().enumerate() {
            let deep = along(i.saturating_sub(1), i + 1);
            let first = states.len();
            let mut add = |spot: Option<Place>, own: f64| {
                let mut cost = if previous.is_empty() { own } else { f64::INFINITY };
                let mut prev = 0;
                for j in previous.clone() {
                    let s = &states[j];
                    let mut sum = s.cost + own;
                    if let (Some(p), Some((height, k))) = (spot, s.last) {
                        let grade = if p.kind & ROPE != 0 {
                            1.2
                        } else if p.kind & RACK != 0 {
                            0.6
                        } else {
                            0.15
                        };
                        sum += 30. * ((p.sea - height).abs() - grade * step * (i - k) as f64).max(0.);
                    }
                    sum += match (s.spot, spot) {
                        (Some(a), Some(b)) if a.line != b.line => 1.,
                        (None, Some(_)) | (Some(_), None) => 2.,
                        _ => 0.,
                    };
                    if sum < cost {
                        cost = sum;
                        prev = j;
                    }
                }
                let last = spot.map(|p| (p.sea, i)).or_else(|| states.get(prev).and_then(|s| s.last));
                states.push(State { spot, cost, prev, last });
            };
            let dir = self.toward[i];
            for p in g.near(q, if deep == Some(true) { 45. } else { 9. }) {
                let along = if dir.norm() > 0. { dir.unit().dot(p.toward).abs() } else { 1. };
                if along <= 0.88 {
                    continue;
                }
                let under = p.kind & UNDER != 0;
                let d = p.away / if deep == Some(true) && under { 6. } else { 1.5 };
                let tram = if (p.kind & TRAM != 0) == (mode == 2) { 0. } else { 1. };
                let tunnel = if deep.is_some_and(|v| v != under) { 1. } else { 0. };
                add(Some(p), (d * d).min(12.) + (1. - along) * 20. + tram + tunnel);
            }
            add(None, 14.);
            previous = first..states.len();
        }
        let Some(mut at) = previous.min_by(|&a, &b| states[a].cost.total_cmp(&states[b].cost)) else { return };
        for i in (0..self.places.len()).rev() {
            let s = &states[at];
            if let Some(p) = s.spot {
                self.sea[i] = Some(p.sea);
                self.kinds[i] = p.kind;
                self.points[i] = p.index as i32;
            }
            at = s.prev;
        }
        self.fill(mode, &gaps);
    }
    fn fill(&mut self, mode: i32, gaps: &[bool]) {
        let n = self.sea.len();
        if mode == 6 {
            let slope = |p: &[Option<f64>]| p[0].zip(p[1]).is_some_and(|(a, b)| (a - b).abs() >= 0.05);
            if let Some(i) = self.sea.windows(2).position(slope).filter(|&i| i < 8) {
                self.sea[..=i].fill(None);
            }
            if let Some(j) = self.sea.windows(2).rposition(slope).map(|i| i + 1).filter(|&j| n - j < 8) {
                self.sea[j..].fill(None);
            }
        }
        let mut i = 0;
        while i < n {
            if self.sea[i].is_some() {
                i += 1;
                continue;
            }
            let mut j = i + 1;
            while j < n && self.sea[j].is_none() {
                j += 1
            }
            let a = i.checked_sub(1).and_then(|k| self.sea[k]);
            let b = self.sea.get(j).copied().flatten();
            let tunnel = gaps.get((i + j) / 2).copied().unwrap_or(false);
            let extension = if mode == 6 && j - i <= 8 && (a.is_none() || b.is_none()) {
                a.zip(i.checked_sub(5).and_then(|k| self.sea[k]))
                    .map(|(h, x)| (h, (h - x) / 4., i as f64 - 1.))
                    .or_else(|| b.zip(self.sea.get(j + 4).copied().flatten()).map(|(h, x)| (h, (x - h) / 4., j as f64)))
            } else {
                None
            };
            for k in i..j {
                if let Some((h, rise, base)) = extension {
                    self.sea[k] = Some(h + rise * (k as f64 - base));
                    self.kinds[k] = 4;
                } else if let (Some(l), Some(r)) = (a.or(b), b.or(a)) {
                    if tunnel || j - i <= 30 {
                        self.sea[k] = Some(l + (r - l) * (k - i + 1) as f64 / (j - i + 1) as f64);
                        self.kinds[k] = if tunnel { UNDER } else { 0 };
                    }
                }
            }
            i = j;
        }
    }
}

impl Profile {
    /// How high it is, and how fast trains may go there (in steps of 5 km/h; 0: not known).
    pub fn survey(line: Line, g: &Graph, speeds: &[u8], step: f64) -> Option<(Vec<Option<f64>>, Vec<u8>)> {
        let mut profile = Self::sample(line.checked()?, step)?;
        profile.match_heights(g, 1, step, Some(Track::Train));
        let limits = profile.points.iter().map(|&p| speeds.get(p as usize).copied().unwrap_or(0)).collect();
        Some((profile.sea, limits))
    }
}
