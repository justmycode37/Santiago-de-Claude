//! Following boxes between consecutive detections. Seconds on one camera's clock.
use crate::display::{observe, Board, Vehicle};
use crate::{Area, Seen};
use serde::Serialize;
use std::collections::VecDeque;

mod evidence;
pub(super) use evidence::consensus;
use evidence::Evidence;

const MATCH: f64 = 0.2;
const LOST: f64 = 1.2;
const HISTORY: f64 = 6.0;

#[derive(Default, Serialize)]
pub(super) struct Gyro {
    on: bool,
    better: u64,
    worse: u64,
}

#[derive(Default)]
pub(super) struct Tracker {
    pub gyro: Gyro,
    pub tracks: Vec<Track>,
    gone: Vec<Path>,
    next_id: usize,
    last: Option<f64>,
    turn: u32,
}

pub(super) struct Track {
    pub id: usize,
    pub index: usize,
    path: Path,
    contested: Option<f64>,
    pub evidence: Evidence,
    pub contains: bool,
    read: Option<f64>,
}

#[derive(Default)]
struct Path(VecDeque<(f64, Vehicle)>);

impl Path {
    fn latest(&self) -> (f64, Vehicle) {
        *self.0.back().unwrap()
    }
    fn previous(&self) -> Option<Area> {
        self.0.iter().rev().nth(1).map(|(_, v)| v.at)
    }

    // A late read belongs where it was photographed, even if another vehicle is there now.
    fn at(&self, when: f64) -> Option<Vehicle> {
        let i = self.0.partition_point(|(at, _)| *at <= when);
        let &(t, mut v) = self.0.get(i.checked_sub(1)?)?;
        if when - t < 1e-6 {
            return Some(v);
        }
        let Some(&(end, next)) = self.0.get(i) else {
            return (when - t <= 0.4).then_some(v);
        };
        if end - t > 0.8 {
            return None;
        }
        let (a, b) = (v.at, next.at);
        let between = |x: f64, y: f64| x + (y - x) * ((when - t) / (end - t));
        v.at = Area::new(between(a.x, b.x), between(a.y, b.y), between(a.w, b.w), between(a.h, b.h));
        Some(v)
    }
}

fn size(a: Area) -> f64 {
    a.w * a.h
}

fn jumped(a: Area, b: Area, dt: f64) -> bool {
    // Largest change measured for a vehicle approaching the camera, at 200 ms intervals.
    let limit = |values: [f64; 5]| {
        let x = (dt * 5.0 - 1.0).clamp(0.0, 4.0);
        let i = (x as usize).min(3);
        values[i] + (values[i + 1] - values[i]) * (x - i as f64)
    };
    a.w.max(b.w) > a.w.min(b.w) * limit([1.66, 1.76, 1.99, 2.37, 2.78])
        || a.h.max(b.h) > a.h.min(b.h) * limit([1.31, 1.42, 1.61, 1.77, 2.0])
}

impl Track {
    fn area(&self) -> Area {
        self.path.latest().1.at
    }
    fn contest(&mut self, at: f64) {
        self.contested = Some(at);
        self.evidence = Evidence::default();
    }
    fn contested_at(&self, captured: f64) -> bool {
        self.contested.is_some_and(|at| captured <= at)
    }
    // One small box on part of a known vehicle may be detector flicker.
    fn flicker(&self, other: &Track) -> bool {
        other.path.0.len() == 1
            && self.evidence.known()
            && size(other.area()) < 0.5 * size(self.area()).min(size(self.path.previous().unwrap_or(self.area())))
    }
    fn add(&mut self, index: usize, at: f64, v: Vehicle) {
        self.index = index;
        self.contains = false;
        self.path.0.push_back((at, v));
        while self.path.latest().0 - self.path.0[0].0 > HISTORY {
            self.path.0.pop_front();
        }
    }
}

impl Tracker {
    pub fn visible_until(&self) -> Option<f64> {
        self.last.map(|at| at + 0.6)
    }

    pub fn frame(&mut self, at: f64, vehicles: &[Vehicle], shift: [f64; 2], pan: Option<f64>) {
        if self.last.is_some_and(|t| at <= t) {
            return;
        }
        let live = self.last.is_some_and(|t| at - t <= LOST);
        self.last = Some(at);
        let [dx, dy] = shift;
        let moved = |b: Area| Area { x: b.x + dx, y: b.y + dy, ..b };
        let motion = dx.hypot(dy);
        let use_shift = self.gyro.on;
        let old = std::mem::take(&mut self.tracks);
        // Match the largest overlaps first. Keep row and column rivals until every dispute is known.
        let mut pairs = Vec::new();
        if live {
            for (i, t) in old.iter().enumerate() {
                let b = t.area();
                let prediction = if use_shift { moved(b) } else { b };
                for (j, d) in vehicles.iter().enumerate() {
                    let score = prediction.alike(&d.at);
                    if score >= MATCH {
                        pairs.push((i, j, score));
                    }
                }
            }
            // Learn whether gyro compensation helps only with one unambiguous vehicle.
            if motion > 0.03 && old.len() == 1 && vehicles.len() == 1 {
                let b = old[0].area();
                let raw = b.alike(&vehicles[0].at);
                let shifted = moved(b).alike(&vehicles[0].at);
                let g = &mut self.gyro;
                if raw.max(shifted) >= MATCH {
                    if shifted >= raw {
                        g.better += 1;
                    } else {
                        g.worse += 1;
                    }
                    g.on = if g.on { g.worse * 2 <= g.better } else { g.better >= 8 && g.better >= 4 * g.worse };
                }
            }
        }
        pairs.sort_by(|a, b| b.2.total_cmp(&a.2));
        let mut matched = vec![None; old.len()];
        let mut used = vec![false; vehicles.len()];
        let mut disputed = vec![pan.unwrap_or(motion) > 0.25; old.len()];
        for &(i, j, score) in &pairs {
            if matched[i].is_some() || used[j] {
                continue;
            }
            matched[i] = Some(j);
            used[j] = true;
            for &(k, l, s) in &pairs {
                if s < score * 0.7 {
                    break;
                }
                if (k == i) != (l == j) {
                    disputed[i] = true;
                    disputed[k] = true;
                }
            }
            if motion > 0.03 {
                let b = old[i].area();
                let alternative = if use_shift { b } else { moved(b) };
                let best = vehicles
                    .iter()
                    .enumerate()
                    .map(|(k, d)| (k, alternative.alike(&d.at)))
                    .filter(|p| p.1 >= MATCH)
                    .max_by(|a, b| a.1.total_cmp(&b.1));
                disputed[i] |= best.is_some_and(|(k, _)| k != j);
            }
        }
        // A vanished neighbour may have merged with the surviving box. Its old position also
        // excludes text when OCR from the previous picture arrives late.
        let mut lost = Vec::new();
        for (i, mut t) in old.into_iter().enumerate() {
            let Some(j) = matched[i] else {
                lost.push(t);
                continue;
            };
            let v = vehicles[j];
            t.evidence.expire(at);
            if disputed[i] || (jumped(t.area(), v.at, at - t.path.latest().0) && t.evidence.doubt(at)) {
                t.contest(at);
            }
            t.add(j, at, v);
            self.tracks.push(t);
        }
        for t in lost {
            if live {
                let b = if use_shift { moved(t.area()) } else { t.area() };
                for kept in &mut self.tracks {
                    let a = kept.area();
                    if (b.alike(&a) > 0.05 || b.overlap(&a) > size(b) * 0.3) && !kept.flicker(&t) {
                        kept.contest(at);
                    }
                }
            }
            self.gone.push(t.path);
        }
        self.gone.retain(|p| at - p.latest().0 <= HISTORY);
        for (j, &v) in vehicles.iter().enumerate() {
            if !used[j] {
                self.next_id += 1;
                let mut t = Track {
                    id: self.next_id,
                    index: j,
                    path: Path::default(),
                    contested: None,
                    evidence: Evidence::default(),
                    contains: false,
                    read: None,
                };
                t.add(j, at, v);
                self.tracks.push(t);
            }
        }
        for i in 0..self.tracks.len() {
            let (left, right) = self.tracks.split_at_mut(i);
            let b = &mut right[0];
            for a in left {
                let (x, y) = (a.area(), b.area());
                let inside = |p, q| size(p) >= 0.05 * size(q) && x.overlap(&y) >= 0.8 * size(p);
                a.contains |= inside(y, x);
                b.contains |= inside(x, y);
                let flipped = a
                    .path
                    .previous()
                    .zip(b.path.previous())
                    .is_some_and(|(p, q)| p.mid().0.partial_cmp(&q.mid().0) != x.mid().0.partial_cmp(&y.mid().0));
                if x.alike(&y) >= 0.3 || (flipped && x.overlap(&y) > 0.0) {
                    let keep_a = a.flicker(b);
                    let keep_b = b.flicker(a);
                    if !keep_a {
                        a.contest(at);
                    }
                    if !keep_b {
                        b.contest(at);
                    }
                }
            }
        }
    }

    pub fn words(
        &mut self,
        board: &Board,
        texts: &[Seen],
        captured: f64,
        now: f64,
        remember: bool,
        region: Option<Area>,
    ) {
        if now - captured > 4.0 || captured > now + 0.05 {
            return;
        }
        let placed: Vec<_> =
            self.tracks.iter().map(|t| t.path.at(captured)).chain(self.gone.iter().map(|p| p.at(captured))).collect();
        let mut others = Vec::new();
        for (i, t) in self.tracks.iter_mut().enumerate() {
            let Some(v) = placed[i] else {
                continue;
            };
            if t.contested_at(captured) {
                continue;
            }
            if let Some(r) = region {
                let b = v.at;
                if !r.contains(&Area::new(b.x + b.w * 0.1, b.y + b.h * 0.05, b.w * 0.8, b.h * 0.45)) {
                    continue;
                }
                t.read = Some(captured);
            }
            others.clear();
            others.extend(placed.iter().enumerate().filter(|(j, _)| *j != i).filter_map(|(_, o)| o.map(|x| x.at)));
            let seen = observe(texts, v, &others);
            if !seen.texts.is_empty() && t.evidence.record(board, seen, v.at, captured, now, remember && !t.contains) {
                t.contest(now);
            }
        }
    }

    pub fn board(&mut self, board: &Board, old: &[Option<String>], new: &[Option<String>], at: f64) {
        for t in &mut self.tracks {
            if !t.evidence.refresh(board, old, new, at) {
                t.contest(at);
            }
        }
    }

    pub fn target(&mut self, now: f64, road: bool) -> Option<usize> {
        if self.tracks.is_empty() || now - self.last? > 0.5 {
            return None;
        }
        if road {
            self.turn = (self.turn + 1) % 4;
            if self.turn == 0 {
                return None;
            }
        }
        let mut due = None;
        let mut best = (true, f64::INFINITY, 0.0);
        for (i, t) in self.tracks.iter().enumerate() {
            // Android crops this picture. Road mode can capture a later one.
            if !road && t.contested_at(now) {
                continue;
            }
            let known = t.evidence.known();
            let last = t.read.unwrap_or(f64::NEG_INFINITY);
            if now - last
                < if known {
                    1.5
                } else if road {
                    0.0
                } else {
                    0.26
                }
            {
                continue;
            }
            let key = (known, last, if road { 0.0 } else { -size(t.area()) });
            if key < best {
                best = key;
                due = Some(i);
            }
        }
        let t = &mut self.tracks[due?];
        if road {
            t.read = Some(now);
        }
        Some(t.index)
    }
}
