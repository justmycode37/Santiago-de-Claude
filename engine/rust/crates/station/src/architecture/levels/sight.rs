//! What of the vehicles, and of what stands on the land, is seen while one looks at a level of a station. A vehicle is
//! on one level with all of it. One of the level that is looked at stands on its tracks, as clear as above the ground;
//! one of another level, or of the land, is not in the way where the level is open.
//!
//! SC1/133 takes the scene's `sight` and its floors' outlines, and returns a number to ask by. Only the last few are kept: a host
//! whose number is not known any more gets no answer, and sends them again. SC1/134 (vehicles) and SC1/135 (places) are
//! asked in every frame and are only numbers. docs/shared-logic.md has their order.
use super::field::{Field, Grid};
use super::place::Rail;
use super::*;
use std::collections::{BTreeMap, VecDeque};
use std::sync::{
    atomic::{AtomicU32, Ordering},
    Arc, Mutex,
};

/// Metres a vehicle may be beside its track, and over or under it.
const BESIDE: f64 = 4.;
const OVER: f64 = 6.;
/// Metres over which a train comes from its own height to that of the level's track.
const RAMP: f64 = 100.;
/// Metres before a level's rim over which there is less and less of what goes away there. (The shaders have the same.)
const SOFT: f64 = 2.5;
/// …and for a host that fades a coach as a whole, by its middle.
const FADE: f64 = 6.;
/// Seconds in which a vehicle goes over from being on another level to being on this one, as the levels do.
const TAKES: f64 = 0.45;
/// At so many places along a coach it is asked how much of it is seen.
const STEPS: usize = 5;
/// Metres a stop may be away from a vehicle that has no track among the station's, to say on which level it is.
const STOP: f64 = 60.;
/// The open one, the one before, and those of a second map.
const KEPT: usize = 4;

/// What the scene says of itself for all this; a host hands it back as it is.
#[derive(Serialize, Deserialize, Clone, Debug)]
pub struct Told {
    pub grid: Grid,
    pub floors: Vec<Floor>,
    pub rails: Vec<Rail>,
    pub onward: Vec<Rail>,
    /// Where everything but the trains stops.
    pub others: Vec<(String, [f64; 2], f64)>,
}
#[derive(Serialize, Deserialize, Clone, Debug)]
pub struct Floor {
    pub id: f64,
    pub z: f64,
    pub top: f64,
}

struct Track {
    rail: Rail,
    low: Point,
    high: Point,
}
impl Track {
    fn new(rail: Rail) -> Self {
        let end = |of: fn(f64, f64) -> f64, from: f64, more: f64| {
            [0, 1].map(|k| rail.line.iter().map(|p| p[k]).fold(from, of) + more)
        };
        let (low, high) = (end(f64::min, f64::INFINITY, -BESIDE), end(f64::max, f64::NEG_INFINITY, BESIDE));
        Self { rail, low, high }
    }
    fn away(&self, p: Point) -> f64 {
        self.rail.line.windows(2).map(|s| distance(p, [s[0], s[1]])).fold(f64::INFINITY, f64::min)
    }
    fn has(&self, p: Point) -> bool {
        (0..2).all(|k| p[k] > self.low[k] && p[k] < self.high[k])
    }
    /// At least so far away.
    fn least(&self, p: Point) -> f64 {
        len([0, 1].map(|k| (self.low[k] - p[k]).max(p[k] - self.high[k]).max(0.)))
    }
}
struct Near {
    floor: usize,
    up: f64,
    away: f64,
}

pub struct Station {
    floors: Vec<(Floor, Field)>,
    /// The first `own` are the station's, the others lead on from them.
    tracks: Vec<Track>,
    own: usize,
    others: Vec<(Point, f64)>,
}
impl Station {
    /// - `outlines`: the `field` of each floor, one after the other
    pub fn new(told: Told, outlines: &[u8]) -> Option<Self> {
        let Told { grid, floors, rails, onward, others } = told;
        let size = grid.width.checked_mul(grid.height).filter(|_| grid.width > 1 && grid.height > 1)?;
        if size.checked_mul(floors.len()) != Some(outlines.len()) {
            return None;
        }
        let field = |bytes: &[u8]| Field { grid, bytes: bytes.to_vec() };
        let floors: Vec<_> = floors.into_iter().zip(outlines.chunks(size).map(field)).collect();
        let own = rails.len();
        let tracks: Vec<_> = rails.into_iter().chain(onward).map(Track::new).collect();
        let is_whole = tracks.iter().all(|t| t.rail.line.len() > 1 && t.rail.floor < floors.len());
        is_whole.then(|| Self { floors, tracks, own, others: others.into_iter().map(|o| (o.1, o.2)).collect() })
    }
    fn is_under(&self, floor: usize) -> bool {
        self.floors[floor].0.id < 0.
    }
    /// The floor of the track a vehicle is on: the nearest, and of two one above the other the one nearer to its height.
    fn rail(&self, p: Point, up: f64) -> Option<usize> {
        let near = self.tracks[..self.own].iter().filter(|t| t.has(p) && (up - t.rail.up).abs() < OVER);
        near.map(|t| (t.away(p), t))
            .filter(|(away, _)| *away < BESIDE)
            .map(|(away, t)| (away + (up - t.rail.up).abs() / 2., t.rail.floor))
            .min_by(|a, b| a.0.total_cmp(&b.0))
            .map(|r| r.1)
    }
    /// The same where only the place is known, and whether that is in a tunnel.
    fn rail_on_plan(&self, p: Point, under: bool) -> Option<usize> {
        let near = self.tracks[..self.own].iter().filter(|t| self.is_under(t.rail.floor) == under && t.has(p));
        near.map(|t| (t.away(p), t.rail.floor)).filter(|r| r.0 < BESIDE).min_by(|a, b| a.0.total_cmp(&b.0)).map(|r| r.1)
    }
    /// The track nearest to a place in or before the station, of those on some floors.
    fn nearest(&self, p: Point, up: f64, is_one: impl Fn(usize) -> bool) -> Option<Near> {
        let reach = RAMP + BESIDE;
        let mut best: Option<(f64, Near)> = None;
        for t in &self.tracks {
            // (of two stations one below the other it is the one as high)
            let high = (up - t.rail.up).abs() * 2.;
            let most = best.as_ref().map_or(f64::INFINITY, |b| b.0);
            let least = t.least(p);
            if !is_one(t.rail.floor) || high >= OVER * 4. || least >= reach || least + high >= most {
                continue;
            }
            let away = t.away(p);
            if away < reach && away + high < most {
                best = Some((away + high, Near { floor: t.rail.floor, up: t.rail.up, away }));
            }
        }
        best.map(|b| b.1)
    }
    /// The level of what drives there on the flat map without a track of the station: that of the nearest stop, else the
    /// street.
    fn stop_level(&self, p: Point) -> f64 {
        let near = self.others.iter().map(|o| (len(sub(o.0, p)), o.1)).filter(|o| o.0 < STOP);
        near.min_by(|a, b| a.0.total_cmp(&b.0)).map_or(0., |o| o.1)
    }
    /// The floor that a level of the model lies on, or nearest to.
    fn floor_of(&self, level: f64) -> Option<usize> {
        let off = |n: &usize| (self.floors[*n].0.id - level).abs();
        (0..self.floors.len()).min_by(|a, b| off(a).total_cmp(&off(b))).filter(|n| off(n) < 0.6)
    }
}

static OPEN: Mutex<VecDeque<(u32, Arc<Station>)>> = Mutex::new(VecDeque::new());
static LAST: AtomicU32 = AtomicU32::new(0);

/// SC1/133: the length of `sight`, its text, zeros up to the next four bytes, and the outline of each
/// floor (its `field` among the `masks`).
pub fn open(input: &[u8]) -> Option<Vec<u8>> {
    let mut input = Input(input);
    let size = input.u32()? as usize;
    let text = input.take(size)?;
    input.take(size.next_multiple_of(4) - size)?;
    let station = Station::new(serde_json::from_slice(text).ok()?, input.0)?;
    let id = LAST.fetch_add(1, Ordering::Relaxed).wrapping_add(1);
    let mut open = OPEN.lock().ok()?;
    if open.len() >= KEPT {
        open.pop_front();
    }
    open.push_back((id, Arc::new(station)));
    Some(id.to_le_bytes().to_vec())
}
fn get(id: u32) -> Option<Arc<Station>> {
    let mut open = OPEN.lock().ok()?;
    let at = open.iter().position(|s| s.0 == id)?;
    // (the one asked for last is the last to go)
    let own = open.remove(at)?;
    let station = own.1.clone();
    open.push_back(own);
    Some(station)
}

/// A level of a station as it is looked at.
#[derive(Clone)]
pub struct Level {
    pub station: Arc<Station>,
    pub floor: usize,
    /// From the metres that places are given in to those of the station.
    pub scale: [f64; 2],
    pub zero: [f64; 2],
    /// How high above the sea its level 0 is.
    pub sea: f64,
    /// How far the map has opened it, 0…1.
    pub open: f64,
    /// Over its level 0. None: the map lies flat, and no heights are known.
    pub eye: Option<V3>,
}
impl Level {
    fn read(input: &mut Input, tilted: bool) -> Option<Self> {
        let (station, floor) = (get(input.u32()?)?, input.u32()? as usize);
        let [kx, x, ky, y, sea, open, ex, ey, ez] = input.numbers()?;
        let mut level =
            Self { station, floor, scale: [kx, ky], zero: [x, y], sea, open: open.clamp(0., 1.), eye: None };
        level.eye = tilted.then(|| level.place([ex, ey, ez]));
        (level.floor < level.station.floors.len()).then_some(level)
    }
    fn place(&self, [x, y, z]: V3) -> V3 {
        [self.zero[0] + x * self.scale[0], self.zero[1] + y * self.scale[1], z - self.sea]
    }
    fn own(&self) -> &Floor {
        &self.station.floors[self.floor].0
    }
    fn field(&self) -> &Field {
        &self.station.floors[self.floor].1
    }
    /// Where one looks into the level past something that stands so high.
    fn behind(&self, [x, y, up]: V3) -> Option<Point> {
        let ([ex, ey, high], top) = (self.eye?, self.own().top);
        let k = (high - top) / (high - up);
        (up > top && high > up + 0.1).then_some([ex + (x - ex) * k, ey + (y - ey) * k])
    }
    /// Whether something is between the eye and the level: a tram on the street before a pit.
    fn is_before(&self, p: V3) -> bool {
        p[2] > self.own().top + 0.1 && self.behind(p).is_some_and(|q| self.field().holds(q))
    }
    /// How much is seen, 0…1, of what stands there and is on no part of this level: all of it as far as the rim, none
    /// within, and none of what is between the eye and the level.
    fn out(&self, p: V3) -> f64 {
        let rim = |p: Point| 1. - smooth((self.field().at(p) + SOFT) / SOFT);
        let own = rim([p[0], p[1]]);
        let is_over = self.eye.is_some_and(|e| e[2] > self.own().top + 0.5);
        self.behind(p).filter(|_| is_over).map_or(own, |q| own.min(rim(q)))
    }
}
fn smooth(t: f64) -> f64 {
    let t = t.clamp(0., 1.);
    t * t * (3. - 2. * t)
}

pub struct Part {
    pub a: V3,
    pub b: V3,
    /// It is in a tunnel.
    pub under: bool,
    /// The bar a cabin hangs on, no coach.
    pub bar: bool,
}
/// A vehicle in a frame of the map, while a level is open or closing.
pub struct Vehicle<'a> {
    /// It is the one that is followed or chosen.
    pub marked: bool,
    /// How much it was on the level that is looked at, and how many seconds ago that was. (Below 0: nobody has asked yet.)
    pub on: f64,
    pub since: f64,
    pub parts: &'a [Part],
}
pub struct Seen {
    /// How much it is on the level now, and what that goes to.
    pub on: f64,
    pub goal: f64,
    /// How much of its badge there is.
    pub badge: f64,
    pub parts: Vec<SeenPart>,
}
/// Of a part: how high both of its ends stand, how much each of them does so by the level, and how much of it is seen.
pub struct SeenPart {
    pub z: [f64; 2],
    pub lifted: [f64; 2],
    pub there: f64,
}
impl Part {
    fn on(&self, l: &Level) -> [V3; 2] {
        [l.place(self.a), l.place(self.b)]
    }
}
fn between([a, b]: [V3; 2], f: f64) -> V3 {
    std::array::from_fn(|k| a[k] + (b[k] - a[k]) * f)
}
/// Which level a vehicle is on.
struct Stands {
    /// That of the station's tracks it is on or comes to.
    rail: Option<usize>,
    /// It is the one that is looked at.
    here: bool,
    /// Whether the middle of each part is where the level is open.
    inside: Vec<bool>,
}
impl Stands {
    /// Most of its parts say it. One that is under the ground and only comes, or has nearly left, is on the level of the
    /// track it goes to.
    fn new(l: &Level, parts: &[Part]) -> Self {
        let s = &*l.station;
        let flat = l.eye.is_none();
        let under = parts.iter().any(|p| p.under);
        let places: Vec<_> = parts.iter().map(|p| p.on(l)).collect();
        let middles: Vec<_> = places.iter().map(|&p| between(p, 0.5)).collect();
        let inside: Vec<_> = middles.iter().map(|m| l.field().holds([m[0], m[1]])).collect();
        let mut votes = BTreeMap::new();
        for ((m, part), _) in middles.iter().zip(parts).zip(&inside).filter(|(_, is_in)| **is_in) {
            let p = [m[0], m[1]];
            let on = if flat { s.rail_on_plan(p, under) } else { s.rail(p, m[2]) };
            if let Some(n) = on.filter(|_| !part.bar) {
                *votes.entry(n).or_insert(0) += 1;
            }
        }
        // (of two with as many the lower one)
        let mut rail = votes.iter().rev().max_by_key(|v| v.1).map(|v| *v.0);
        if rail.is_none() && if flat { under } else { s.is_under(l.floor) } {
            let coming = places.iter().flatten().filter(|e| flat || e[2] < -3.).filter_map(|e| {
                let p = [e[0], e[1]];
                if flat {
                    let tracks = s.tracks.iter().filter(|t| s.is_under(t.rail.floor));
                    let all = tracks.map(|t| (t.away(p), t.rail.floor));
                    all.min_by(|a, b| a.0.total_cmp(&b.0)).filter(|r| r.0 < RAMP + BESIDE)
                } else {
                    s.nearest(p, e[2], |n| s.is_under(n)).map(|n| (n.away, n.floor))
                }
            });
            rail = coming.min_by(|a, b| a.0.total_cmp(&b.0)).map(|r| r.1);
        }
        // (a tram over the square has no track among the station's)
        let here = match rail {
            Some(n) => n == l.floor,
            None if flat => {
                let near = inside.iter().position(|&i| i).unwrap_or(0);
                let level = middles.get(near).map_or(0., |m| s.stop_level([m[0], m[1]]));
                !under && s.floor_of(level) == Some(l.floor)
            }
            None => inside.iter().position(|&i| i).is_some_and(|n| (middles[n][2] - l.own().z).abs() < 1.5),
        };
        Self { rail, here, inside }
    }
}

/// How much a coach that is drawn or not as a whole is there: `n` of `parts`, not on this level.
fn left(l: &Level, stands: &Stands, part: &Part, n: usize) -> f64 {
    let ends = part.on(l);
    if l.eye.is_none() {
        return share(l, ends);
    }
    let m = between(ends, 0.5);
    if stands.inside[n] || l.is_before(m) {
        return 0.;
    }
    // (softly: at the edge there is none of it. One that only passes by is as it is)
    let touches = stands.rail.is_some() || stands.inside.contains(&true);
    if touches {
        (-l.field().at([m[0], m[1]]) / FADE).clamp(0., 1.)
    } else {
        1.
    }
}
/// How much of its length is seen.
fn share(l: &Level, ends: [V3; 2]) -> f64 {
    (0..STEPS).map(|k| l.out(between(ends, (k as f64 + 0.5) / STEPS as f64))).sum::<f64>() / STEPS as f64
}

/// - `levels`: those that are open or closing, the one that is looked at first; not none. `leaving`: none is looked at any
///   more, the first one is closing
pub fn seen(levels: &[Level], leaving: bool, v: &Vehicle) -> Seen {
    let first = &levels[0];
    let parts = v.parts;
    let stands: Vec<_> = levels.iter().map(|l| Stands::new(l, parts)).collect();
    let goal = f64::from(!leaving && stands[0].here);
    // (nobody asked for a while, it was out of the picture: it is what it is at once)
    let step = if v.since < 0. || v.since > 1. { 1. } else { v.since / TAKES };
    let on = if v.on < goal { goal.min(v.on + step) } else { goal.max(v.on - step) };

    // (each end by itself, and only by where it is: two parts that meet are as high there, and nothing jumps)
    let lifted = |v: V3| {
        let [x, y, z] = first.place(v);
        let Some(rail) = stands[0].rail else { return (v[2], on) };
        if first.eye.is_none() {
            return (v[2], if first.field().holds([x, y]) { on } else { 0. });
        }
        let Some(r) = first.station.nearest([x, y], z, |n| n == rail) else { return (v[2], 0.) };
        let there = (1. - smooth((r.away - BESIDE) / RAMP)) * on;
        (v[2] + (r.up - z) * there, there)
    };
    let mut there = vec![1.; parts.len()];
    for (l, s) in levels.iter().zip(&stands) {
        for (k, p) in parts.iter().enumerate() {
            there[k] *= 1. - l.open * (1. - on) * (1. - left(l, s, p, k));
        }
    }
    let (mut in_sight, mut out) = (vec![0.; levels.len()], vec![]);
    for (k, p) in parts.iter().enumerate() {
        let ((za, a), (zb, b)) = (lifted(p.a), lifted(p.b));
        if p.bar && on >= 1. && stands[0].inside[k] {
            there[k] = 0.;
        }
        let ends = Part { a: [p.a[0], p.a[1], za], b: [p.b[0], p.b[1], zb], ..*p };
        for (seen, l) in in_sight.iter_mut().zip(levels) {
            *seen += 1. - (1. - on) * (1. - share(l, ends.on(l)));
        }
        out.push(SeenPart { z: [za, zb], lifted: [a, b], there: there[k] });
    }
    // (its last quarter takes the badge with it; that of the one that is followed says where it is)
    let mut badge = 1.;
    if !v.marked && !parts.is_empty() {
        for (seen, l) in in_sight.iter().zip(levels) {
            badge -= l.open * (1. - (seen / parts.len() as f64 * 4.).min(1.));
        }
    }
    Seen { on, goal, badge: badge.max(0.), parts: out }
}

/// SC1/134. The vehicles in a frame of the map, while a level is open or closing.
pub fn vehicles(input: &[u8]) -> Option<Vec<u8>> {
    let mut input = Input(input);
    // 1: heights and an eye are known. 2: no level is looked at any more, the first one is closing.
    let flags = input.u32()?;
    let (tilted, leaving) = (flags & 1 > 0, flags & 2 > 0);
    let [levels, count] = [input.u32()? as usize, input.u32()? as usize];
    let levels = (0..levels).map(|_| Level::read(&mut input, tilted)).collect::<Option<Vec<_>>>()?;
    levels.first()?;
    let mut out = vec![];
    for _ in 0..count {
        let (marked, n) = (input.u32()? & 1 > 0, input.u32()? as usize);
        let [on, since] = [input.f32()?, input.f32()?];
        let parts = (0..n).map(|_| Part::read(&mut input)).collect::<Option<Vec<_>>>()?;
        let v = seen(&levels, leaving, &Vehicle { marked, on, since, parts: &parts });
        out.extend([v.on, v.badge, v.goal]);
        out.extend(v.parts.iter().flat_map(|p| [p.z[0], p.z[1], p.lifted[0], p.lifted[1], p.there]));
    }
    input.0.is_empty().then(|| out.into_iter().flat_map(|v| (v as f32).to_le_bytes()).collect())
}
impl Part {
    fn read(input: &mut Input) -> Option<Self> {
        let mut place = || Some([input.f32()?, input.f32()?, input.f32()?]);
        let (a, b) = (place()?, place()?);
        let bits = input.u32()?;
        Some(Self { a, b, under: bits & 1 > 0, bar: bits & 2 > 0 })
    }
}

/// SC1/135. Whether what stands on the land at some places has to go: the land is open there, or it is between the eye
/// and the level. A byte each.
pub fn places(input: &[u8]) -> Option<Vec<u8>> {
    let mut input = Input(input);
    let tilted = input.u32()? & 1 > 0;
    let count = input.u32()?;
    let level = Level::read(&mut input, tilted)?;
    let mut hides = || {
        let p = level.place([input.f32()?, input.f32()?, input.f32()?]);
        Some(u8::from(level.field().holds([p[0], p[1]]) || level.is_before(p)))
    };
    let out = (0..count).map(|_| hides()).collect::<Option<Vec<_>>>()?;
    input.0.is_empty().then_some(out)
}

struct Input<'a>(&'a [u8]);
impl<'a> Input<'a> {
    fn take(&mut self, n: usize) -> Option<&'a [u8]> {
        let (own, rest) = self.0.split_at_checked(n)?;
        self.0 = rest;
        Some(own)
    }
    fn u32(&mut self) -> Option<u32> {
        Some(u32::from_le_bytes(self.take(4)?.try_into().ok()?))
    }
    fn f32(&mut self) -> Option<f64> {
        Some(f64::from(f32::from_le_bytes(self.take(4)?.try_into().ok()?)))
    }
    fn numbers<const N: usize>(&mut self) -> Option<[f64; N]> {
        let mut out = [0.; N];
        for v in &mut out {
            *v = f64::from_le_bytes(self.take(8)?.try_into().ok()?);
        }
        Some(out)
    }
}

#[cfg(test)]
mod tests;
