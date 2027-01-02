//! Geometry shared by point markers, camera following, traffic probes and coaches.
//! Hosts register each measured way once. A handle never refers to a different line.
use crate::geo::{between, dist_km, dist_m, off_segment, offset, seg_at, xy, Line, Place};
use crate::tunnels;
use kante_tunnel::Track;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::{
    collections::VecDeque,
    f64::consts::PI,
    sync::{Arc, Mutex, OnceLock},
};

#[derive(Deserialize)]
pub struct Register {
    #[serde(default)]
    raw: bool,
    points: Vec<Place>,
    cum: Option<Vec<f64>>,
    #[serde(rename = "loop")]
    loop_m: Option<[f64; 4]>,
    /// How fast trains may go along it (`run::Known`).
    limits: Option<Arc<Vec<u8>>>,
    /// Of one laid on a survey that knows it, for each of its places: in a tunnel (1), on a bridge (2) or neither (0) from
    /// the place before on. Inside a mountain a survey is tens of metres off the map's tunnels.
    levels: Option<Vec<u8>>,
}
#[derive(Clone)]
pub struct Geometry {
    pub line: Arc<Line>,
    loop_m: Option<[f64; 4]>,
    /// Where whoever laid it knows, for each of its places: in a tunnel (1) or on a bridge (2).
    pub levels: Option<Arc<[u8]>>,
    limits: Option<Arc<Vec<u8>>>,
    /// From where to where it is in a tunnel, metres, where whoever laid it knows.
    bored: Option<Arc<[[f64; 2]]>>,
    /// From where to where it is on a bridge, metres, where whoever laid it knows.
    bridges: Option<Arc<[[f64; 2]]>>,
    /// Else by the map's tunnels, once somebody has asked: as a train's way, and as a tram's.
    tunnels: Arc<[OnceLock<Vec<[f64; 2]>>; 2]>,
}
/// Spans on a bridge (`level == 2`), merging short single-sample abutment dips without dropping short overpasses.
fn bridge_spans(levels: &[u8], along: &[f64]) -> Vec<[f64; 2]> {
    const GAP: f64 = 15.;
    let mut out: Vec<[f64; 2]> = vec![];
    for (pair, _) in along.windows(2).zip(levels.iter().skip(1)).filter(|(_, &level)| level == 2) {
        match out.last_mut() {
            Some(o) if pair[0] - o[1] < GAP => o[1] = pair[1],
            _ => out.push([pair[0], pair[1]]),
        }
    }
    out
}
impl Geometry {
    /// `levels`: a number for each place, where whoever laid it knows: in a tunnel (1), on a bridge (2) or neither (0).
    /// `limits`: how fast trains may go along it (`run::Known`). None: neither is known, as off the tracks.
    pub fn new(
        line: Arc<Line>,
        loop_m: Option<[f64; 4]>,
        levels: Option<Vec<u8>>,
        limits: Option<Arc<Vec<u8>>>,
    ) -> Self {
        let levels: Option<Arc<[u8]>> = levels.filter(|l| l.len() == line.cum.len()).map(Into::into);
        let along: Option<Vec<f64>> = levels.as_ref().map(|_| line.cum.iter().map(|km| km * 1000.).collect());
        let bored =
            levels.as_ref().zip(along.as_ref()).map(|(levels, along)| kante_tunnel::known(levels, along).into());
        let bridges = levels
            .as_ref()
            .zip(along.as_ref())
            .map(|(levels, along)| bridge_spans(levels, along))
            .filter(|b| !b.is_empty())
            .map(Into::into);
        Self { line, loop_m, levels, limits, bored, bridges, tunnels: Arc::default() }
    }
    pub fn tunnels(&self, track: Option<Track>) -> &[[f64; 2]] {
        match (&self.bored, track) {
            (Some(known), _) => known,
            (_, None) => &[],
            (_, Some(track)) => {
                self.tunnels[usize::from(track == Track::Tram)].get_or_init(|| tunnels::along(&self.line, track))
            }
        }
    }
    pub fn bridges(&self) -> &[[f64; 2]] {
        self.bridges.as_deref().unwrap_or(&[])
    }
}

static LINES: Mutex<(usize, VecDeque<Geometry>)> = Mutex::new((1, VecDeque::new()));
impl Register {
    pub fn open(self) -> Value {
        let line = match self.cum {
            Some(cum)
                if cum.len() == self.points.len()
                    && cum.first() == Some(&0.)
                    && cum.windows(2).all(|x| x[0] <= x[1]) =>
            {
                Line { points: self.points, cum }
            }
            // Unsurveyed paths are measured on the local tangent plane at
            // each vertex, matching the map projection used for flat meshes.
            _ if self.raw => {
                let mut metres = 0.;
                let mut cum = vec![0.];
                for pair in self.points.windows(2) {
                    let (a, b) = (pair[0], pair[1]);
                    let x = (b.lon - a.lon) * a.lat.to_radians().cos();
                    metres += 111_195. * x.hypot(b.lat - a.lat);
                    cum.push(metres / 1000.)
                }
                Line { points: self.points, cum }
            }
            _ => Line::new(self.points),
        };
        let length = line.km() * 1000.;
        if self.raw && length <= 0.05 {
            return Value::Null;
        }
        let (id, oldest) = Geometry::new(Arc::new(line), self.loop_m, self.levels, self.limits).keep();
        json!([id, oldest, length])
    }
}
impl Geometry {
    /// Its number, and the oldest one that still holds.
    pub fn keep(self) -> (usize, usize) {
        let mut cache = LINES.lock().unwrap();
        if cache.1.len() >= 8192 {
            cache.1.pop_front();
            cache.0 += 1
        }
        cache.1.push_back(self);
        (cache.0 + cache.1.len() - 1, cache.0)
    }
}
/// A line that was measured on this side of the boundary.
pub fn register(line: Arc<Line>, levels: Option<Vec<u8>>, limits: Option<Arc<Vec<u8>>>) -> usize {
    Geometry::new(line, None, levels, limits).keep().0
}
pub fn oldest() -> usize {
    LINES.lock().unwrap().0
}
/// The line of a number, for a host that has not registered it itself: a road's.
pub fn told(id: usize) -> Option<Geometry> {
    lookup(id).or_else(|| super::roads::line(id))
}
fn lookup(id: usize) -> Option<Geometry> {
    let cache = LINES.lock().unwrap();
    cache.1.get(id.checked_sub(cache.0)?).filter(|g| g.line.points.len() >= 2).cloned()
}

#[derive(Clone, Deserialize)]
pub struct Way {
    id: usize,
    pub start: f64,
    pub end: f64,
    pub before: Option<f64>,
    pub after: Option<f64>,
    tail: Option<usize>,
    lead: Option<usize>,
    /// The host's number for the path the engine sent, however well that is laid by now.
    pub key: Option<u64>,
    /// Which survey it is laid on, and a number for its places. Without one it lies as it was sent.
    laid: Option<[f64; 2]>,
    /// What beside the line it is driven on, at its two ends.
    sides: Option<[Option<Place>; 2]>,
    /// It lies on a road of the map.
    #[serde(skip)]
    pub on_road: bool,
    /// It lies elsewhere than it was sent.
    #[serde(skip)]
    pub moved: bool,
    #[serde(skip)]
    pins: [Option<Geometry>; 3],
}
impl PartialEq for Way {
    fn eq(&self, o: &Self) -> bool {
        self.is(o)
            && (self.start, self.end, self.key, self.laid, self.sides) == (o.start, o.end, o.key, o.laid, o.sides)
    }
}
impl Way {
    /// Hold the measured lines themselves: the host's cache may let go of their handles while this is shown.
    pub fn pin(mut self) -> Self {
        self.pins = [Some(self.id), self.tail, self.lead].map(|id| id.and_then(lookup));
        self
    }
    pub fn number(&self) -> usize {
        self.id
    }
    /// The same way on a road, by the number of that line.
    pub fn put_on(&mut self, id: usize, line: Geometry) {
        self.on_road = true;
        self.move_to(id, line)
    }
    pub fn move_to(&mut self, id: usize, line: Geometry) {
        (self.id, self.moved) = (id, true);
        self.pins[0] = Some(line)
    }
    /// As the same way lies there.
    pub fn lie_as(&mut self, o: &Self) {
        (self.id, self.on_road, self.moved) = (o.id, o.on_road, o.moved);
        self.pins[0] = o.geometry()
    }
    /// One of lines that no host has a handle for: itself, and the tracks before and beyond it.
    pub fn measured(
        lines: [Option<Arc<Line>>; 3],
        [start, end]: [f64; 2],
        [before, after]: [Option<f64>; 2],
        loop_m: Option<[f64; 4]>,
    ) -> Self {
        let pins = lines.map(|l| Some(Geometry::new(l.filter(|l| l.points.len() >= 2)?, loop_m, None, None)));
        let [tail, lead] = [1, 2].map(|k| pins[k].as_ref().map(|_| 0));
        let (key, laid, sides, on_road, moved) = (None, None, None, false, false);
        Self { id: 0, start, end, before, after, tail, lead, key, laid, sides, on_road, moved, pins }
    }
    pub fn limits(&self) -> Option<Arc<Vec<u8>>> {
        self.geometry()?.limits
    }
    pub fn geometry(&self) -> Option<Geometry> {
        self.pins[0].clone().or_else(|| lookup(self.id))
    }
    fn path(&self) -> Option<Path> {
        Some(Path { id: self.id, geo: self.geometry()? })
    }
    fn beyond(&self, start: bool) -> Option<Path> {
        let id = if start { self.tail } else { self.lead }?;
        Some(Path { id, geo: self.pins[if start { 1 } else { 2 }].clone().or_else(|| lookup(id))? })
    }
    pub fn is_laid(&self) -> bool {
        self.laid.is_some()
    }
    /// Metres of the part of the way that was sent, as it is drawn.
    pub fn metres(&self) -> f64 {
        self.geometry().map_or(0., |g| g.line.km() * 1000.)
    }
    /// It is the very same line, wherever its handle came from.
    pub fn is(&self, o: &Self) -> bool {
        self.id == o.id
            && self.tail == o.tail
            && self.lead == o.lead
            && self.before == o.before
            && self.after == o.after
    }
    fn is_path(&self, o: &Self) -> bool {
        match (self.key, o.key) {
            (Some(a), Some(b)) => a == b,
            _ => self.id == o.id,
        }
    }
    /// Another track in place of this one: whether it is known better by now, and whether either end is another platform.
    pub fn replaced(was: Option<&Self>, new: Option<&Self>) -> Option<(bool, [bool; 2])> {
        let shape = |w: &Self| w.laid.map(|l| l[1]);
        if match (was, new) {
            (Some(a), Some(b)) => a.is_path(b) && shape(a) == shape(b),
            (None, None) => true,
            _ => false,
        } {
            return None;
        }
        let same = was.zip(new).is_some_and(|(a, b)| a.is_path(b) && a.start == b.start && a.end == b.end);
        let laid = |w: Option<&Self>| w.and_then(|w| w.laid);
        let force = match (laid(was), laid(new)) {
            (None, b) => b.is_some(),
            (Some(_), None) => same,
            (Some([v, s]), Some([w, t])) => same && w > v && s != t,
        };
        let end = |w: Option<&Self>, k: usize| w.and_then(|w| w.sides).and_then(|s| s[k]);
        let other = |k| match (end(was, k), end(new, k)) {
            (Some(a), Some(b)) => (a.lat - b.lat).abs() >= 1e-7 || (a.lon - b.lon).abs() >= 1e-7,
            (a, b) => a.is_some() != b.is_some(),
        };
        Some((force, [other(0), other(1)]))
    }
    fn span(&self, f: f64, g: &Geometry) -> f64 {
        if self.end <= self.start {
            return 0.;
        }
        (rope(f.clamp(0., 1.), self.start, self.end, g.loop_m) - self.start) / (self.end - self.start)
    }
    fn line(&self, a: Option<Place>, b: Option<Place>, raw: bool) -> Option<Path> {
        let mut path = self.path()?;
        if let Some(a) = a.filter(|_| self.start <= 0.) {
            path.mark(a, true, raw)
        }
        if let Some(b) = b.filter(|_| self.end >= 1.) {
            path.mark(b, false, raw)
        }
        Some(path)
    }
}

pub fn rope(f: f64, a: f64, b: f64, loop_m: Option<[f64; 4]>) -> f64 {
    let Some([from, to, mid, length]) = loop_m else { return f };
    if b <= a || to <= from {
        return f;
    }
    let whole = (to - from) / (b - a);
    let start = from - a * whole;
    let left = length - start - whole;
    let off = (mid - start) / whole - 0.5;
    if start.abs().max(left.abs()) < 150. && (start - left).abs() < 45. && off.abs() < 0.2 {
        f + 4. * off * f * (1. - f)
    } else {
        f
    }
}

#[derive(Clone)]
struct Path {
    id: usize,
    geo: Geometry,
}
impl std::ops::Deref for Path {
    type Target = Line;
    fn deref(&self) -> &Line {
        &self.geo.line
    }
}
impl Path {
    fn end(&self, start: bool) -> Place {
        self.points[if start { 0 } else { self.points.len() - 1 }]
    }
    fn at(&self, km: f64) -> Place {
        self.at_km(km).unwrap()
    }
    fn flipped(l: &mut Line) {
        let total = l.km();
        l.points.reverse();
        l.cum.reverse();
        for d in &mut l.cum {
            *d = total - *d
        }
    }
    // Project the cab mark along the rail, preserving its surveyed distance scale.
    fn mark(&mut self, mark: Place, start: bool, raw: bool) {
        if dist_km(mark, self.end(start)) > 0.005 {
            return;
        }
        let line = Arc::make_mut(&mut self.geo.line);
        if raw {
            let index = if start { 0 } else { line.points.len() - 1 };
            line.points[index] = mark;
            *line = Line::new(std::mem::take(&mut line.points));
            return;
        }
        if start {
            Self::flipped(line)
        }
        for k in (1..line.points.len()).rev() {
            let a = line.points[k - 1];
            let (x, y) = xy(mark, a);
            let (u, v) = xy(line.points[k], a);
            let t = (x * u + y * v) / (u * u + v * v);
            if t > 0. && (t < 1. || k + 1 == line.points.len()) {
                line.points[k] = offset(a, t * u, t * v);
                line.cum[k] = line.cum[k - 1] + (line.cum[k] - line.cum[k - 1]) * t;
                line.cum.truncate(k + 1);
                line.points.truncate(k + 1);
                break;
            }
        }
        if start {
            Self::flipped(line)
        }
    }
    fn seam(mut self, end: Place, next: bool) -> Option<Self> {
        let off = dist_m(self.end(next), end);
        if off <= 0.5 {
            return Some(self);
        }
        let near = self
            .points
            .windows(2)
            .enumerate()
            .filter_map(|(i, p)| {
                let hit = off_segment(end, p[0], p[1])?;
                Some((hit.d, self.cum[i] + (self.cum[i + 1] - self.cum[i]) * hit.t))
            })
            .min_by(|a, b| a.0.total_cmp(&b.0));
        if let Some((d, km)) = near {
            let reach = if next { km } else { self.km() - km };
            if d < 3. && km > 0.0005 && km < self.km() - 0.0005 && (reach * 1000. - off).abs() < 5. {
                let k = seg_at(&self.cum, km);
                let p = self.at(km);
                let line = Arc::make_mut(&mut self.geo.line);
                if next {
                    line.points.drain(..k - 1);
                    line.cum.drain(..k - 1);
                    for s in &mut line.cum {
                        *s -= km
                    }
                    line.points[0] = p;
                    line.cum[0] = 0.;
                } else {
                    line.points.truncate(k + 1);
                    line.cum.truncate(k + 1);
                    line.points[k] = p;
                    line.cum[k] = km;
                }
                return Some(self);
            }
        }
        (off < 5.).then_some(self)
    }
    fn turns(&self, b: &Path) -> bool {
        let (x, y) = xy(self.end(false), self.at(self.km() - 0.03));
        let (u, v) = xy(b.at(0.03), b.end(true));
        x * u + y * v < -0.5 * x.hypot(y) * u.hypot(v)
    }
    fn point(&self, km: f64) -> Place {
        if km > 0. && km < self.km() {
            return self.at(km);
        }
        let end = km >= self.km() && self.km() > 0.;
        let k = if end { self.points.len() - 2 } else { 0 };
        let (a, b) = (self.points[k], self.points[k + 1]);
        // Continue in the measured distance scale of the terminal segment.
        // Its length can differ from the geodesic distance between vertices.
        let span = self.cum[k + 1] - self.cum[k];
        if span <= 0. {
            return if end { b } else { a };
        }
        between(a, b, (km - self.cum[k]) / span)
    }
    fn beyond(&self, start: bool, km: f64, rail: bool) -> Vec<Place> {
        let zero = self.end(start);
        let back = |d| xy(self.at(if start { d } else { self.km() - d }), zero);
        let chord = 0.08_f64.min(self.km() / 2.);
        let ((x, y), (u, v)) = (back(chord), back(2. * chord));
        let l = x.hypot(y).max(0.01);
        let first = (-y).atan2(-x);
        let before = (y - v).atan2(x - u);
        let bend = if rail && chord > 0.04 {
            (((first - before + PI).rem_euclid(2. * PI) - PI) / l).clamp(-0.004, 0.004)
        } else {
            0.
        };
        let n = if bend == 0. { 1 } else { (km * 40.).ceil().clamp(1., 4096.) as usize };
        (1..=n)
            .map(|k| {
                let d = km * 1000. * k as f64 / n as f64;
                let t = first + bend * (l + d) / 2.;
                offset(zero, t.cos() * d, t.sin() * d)
            })
            .collect()
    }
    fn inside(&self, a: f64, b: f64, out: &mut Vec<Place>) {
        for k in seg_at(&self.cum, a)..self.cum.len() - 1 {
            if self.cum[k] >= b {
                break;
            }
            if self.cum[k] > a {
                out.push(self.points[k])
            }
        }
    }
    fn stretch(&self, a: f64, b: f64, next: Option<&Self>, behind: Option<&Self>, rail: bool) -> Vec<Place> {
        let total = self.km();
        if let Some(l) = behind.filter(|_| b < 0.) {
            return l.stretch(l.km() + a, l.km() + b, Some(self), None, rail);
        }
        if let Some(l) = next.filter(|_| a > total) {
            return l.stretch(a - total, b - total, None, Some(self), rail);
        }
        let mut out = Vec::new();
        if let Some(l) = behind.filter(|_| a < 0.) {
            out.push(l.point(l.km() + a));
            l.inside(l.km() + a, l.km(), &mut out);
            out.push(self.end(true))
        } else if a < 0. && b > 0. {
            out = self.beyond(true, -a, rail);
            out.reverse();
            out.push(self.end(true))
        } else {
            out.push(self.point(a))
        }
        self.inside(a, b, &mut out);
        if let Some(l) = next.filter(|_| b > total) {
            out.push(self.end(false));
            l.inside(0., b - total, &mut out);
            out.push(l.point(b - total))
        } else if b > total && a < total {
            out.push(self.end(false));
            out.extend(self.beyond(false, b - total, rail))
        } else {
            out.push(self.point(b))
        }
        out
    }
}

#[derive(Clone, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Plan {
    pub mode: i32,
    pub from: Place,
    pub to: Place,
    pub point: Option<Place>,
    pub reported: bool,
    // Raw stop paths have no survey. A surveyed cab mark fixes their endpoint.
    pub raw: bool,
    pub way: Option<Way>,
    pub behind: Option<Way>,
    pub ahead: Option<Way>,
    pub goes_on: bool,
    pub start_mark: Option<Place>,
    pub end_mark: Option<Place>,
    pub f: f64,
    /// `f` was measured: its middle is there, also near a stop.
    pub measured: bool,
    pub len: f64,
    pub way_len: f64,
    pub parts: Vec<f64>,
    pub gap: f64,
    pub bearing: Option<f64>,
}
impl Default for Plan {
    fn default() -> Self {
        Self {
            mode: 0,
            from: [0., 0.].into(),
            to: [0., 0.].into(),
            point: None,
            reported: false,
            raw: false,
            way: None,
            behind: None,
            ahead: None,
            goes_on: false,
            start_mark: None,
            end_mark: None,
            f: 0.,
            measured: false,
            len: 0.,
            way_len: 0.,
            parts: vec![],
            gap: 0.,
            bearing: None,
        }
    }
}
#[cfg(test)]
#[derive(Deserialize, Default)]
#[serde(default, rename_all = "camelCase")]
pub struct Request {
    pub plan: Plan,
    pub back: f64,
    pub ahead: f64,
    pub aside: f64,
    pub cut: Option<[f64; 2]>,
    pub look: Option<f64>,
}
#[derive(Serialize, Clone, Copy)]
pub struct Ride {
    pub behind: Option<usize>,
    pub now: usize,
    pub next: Option<usize>,
    pub length: f64,
    back: f64,
}
#[derive(Clone, Serialize)]
pub struct Body {
    pub points: Vec<Place>,
    pub ride: Option<Ride>,
    pub rear: f64,
    pub middle: Place,
    anchor: Place,
    pub centre: Place,
    pub toward: Place,
    pub cars: Vec<[Place; 2]>,
    pub along: Vec<[f64; 2]>,
    pub seen: [usize; 2],
    joints: Vec<Place>,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    trim: Vec<[f64; 2]>,
    #[serde(skip)]
    pub bed: Bed,
}
/// The lines one lies on, behind, now and next, for what is known of them at a metre of its ride.
#[derive(Clone, Default)]
pub struct Bed {
    ways: [Option<Geometry>; 3],
    ends: [f64; 2],
    track: Option<Track>,
}
impl Bed {
    /// Whether it is in a tunnel there. `at`: a piece of it, for one whose way nobody knows.
    pub fn is_under(&self, metres: f64, at: [Place; 2]) -> bool {
        let [behind, now, next] = &self.ways;
        let Some(now) = now else { return self.track.is_some_and(|t| tunnels::is_along(at, t)) };
        let (way, m) = match (behind, next) {
            (Some(b), _) if metres < 0. => (b, self.ends[0] + metres),
            (_, Some(n)) if metres > self.ends[1] => (n, metres - self.ends[1]),
            _ => (now, metres),
        };
        // (what sticks out over the end of a way that nothing leads on from is where that end is)
        let m = m.clamp(0., way.line.km() * 1000.);
        way.tunnels(self.track).iter().any(|&[from, to]| from <= m && m <= to)
    }
    /// Whether any part of `[from, to]` (metres along `now`) lies on a bridge.
    pub fn is_on_bridge(&self, from: f64, to: f64) -> bool {
        let [behind, now, next] = &self.ways;
        let Some(now) = now else { return false };
        let hits = |way: &Geometry, a: f64, b: f64| {
            let end = way.line.km() * 1000.;
            let (a, b) = (a.clamp(0., end), b.clamp(0., end));
            way.bridges().iter().any(|&[lo, hi]| lo <= b && a <= hi)
        };
        let (lo, hi) = (from.min(to), from.max(to));
        behind.as_ref().is_some_and(|b| lo < 0. && hits(b, self.ends[0] + lo, self.ends[0] + hi.min(0.)))
            || (lo <= self.ends[1] && hi >= 0. && hits(now, lo, hi))
            || next
                .as_ref()
                .is_some_and(|n| hi > self.ends[1] && hits(n, lo.max(self.ends[1]) - self.ends[1], hi - self.ends[1]))
    }
}
impl Body {
    /// Which of its cars are in a tunnel; nothing if none is.
    pub fn tunnel(&self) -> Vec<bool> {
        let under = |(car, m): (&[Place; 2], &[f64; 2])| self.bed.is_under((m[0] + m[1]) / 2., *car);
        let all: Vec<_> = self.cars.iter().zip(&self.along).map(under).collect();
        if all.contains(&true) {
            all
        } else {
            vec![]
        }
    }
}
struct Placement {
    h: Path,
    behind: Option<Path>,
    next: Option<Path>,
    middle: f64,
    rail: bool,
}
impl Placement {
    fn stretch(&self, a: f64, b: f64) -> Vec<Place> {
        self.h.stretch(a / 1000., b / 1000., self.next.as_ref(), self.behind.as_ref(), self.rail)
    }
    fn at(&self, metres: f64) -> Place {
        // A joint exactly at the stop belongs to this hop. Rounding while
        // summing carriage lengths must not move it onto the adjoining path,
        // whose first vertex can be several metres away.
        if (metres - self.h.km() * 1000.).abs() < 1e-8 {
            return self.h.end(false);
        }
        if metres.abs() < 1e-8 {
            return self.h.end(true);
        }
        let km = metres / 1000.;
        if let Some(l) = self.behind.as_ref().filter(|_| km < 0.) {
            return l.point(l.km() + km);
        }
        if let Some(l) = self.next.as_ref().filter(|_| km > self.h.km()) {
            return l.point(km - self.h.km());
        }
        self.h.point(km)
    }
    fn bed(&self, track: Option<Track>) -> Bed {
        let ride = self.ride();
        let ways = [self.behind.as_ref(), Some(&self.h), self.next.as_ref()].map(|l| l.map(|l| l.geo.clone()));
        Bed { ways, ends: [ride.back, ride.length], track }
    }
    fn ride(&self) -> Ride {
        Ride {
            behind: self.behind.as_ref().map(|l| l.id),
            now: self.h.id,
            next: self.next.as_ref().map(|l| l.id),
            length: self.h.km() * 1000.,
            back: self.behind.as_ref().map_or(0., |l| l.km() * 1000.),
        }
    }
}
fn ease(x: f64, half: f64) -> f64 {
    if half <= 0. {
        return x.max(0.);
    }
    let u = 3. * x / half;
    if u > 30. {
        x
    } else {
        half / 3. * u.exp().ln_1p()
    }
}
fn within(c: f64, total: f64, before: f64, after: f64) -> f64 {
    let short = before + after;
    if short <= 0. {
        return c;
    }
    if short >= total {
        return if before > 0. && after > 0. {
            (before + total - after) / 2.
        } else if before > 0. {
            before
        } else {
            total - after
        };
    }
    let far = 3_f64.min(total / short);
    let mean = 1. - 1. / far;
    let least = 0.75 * mean;
    let n = 4. / mean - 4.;
    let led = |x: f64, s: f64| {
        let x = x.max(0.);
        let l = far * s;
        if x >= l {
            x
        } else {
            s + x * (least + (1. - least) * (x / l).powf(n) / (n + 1.))
        }
    };
    if before > 0. && c < far * before {
        led(c, before)
    } else if after > 0. && total - c < far * after {
        total - led(total - c, after)
    } else {
        c
    }
}
pub fn aside(p: Place, q: Place, right: f64) -> Place {
    let (x, y) = xy(q, p);
    let k = right / x.hypot(y).max(0.01);
    offset(p, y * k, -x * k)
}

impl Plan {
    pub fn rail(&self) -> bool {
        super::rails(self.mode)
    }
    pub fn standing(&self) -> bool {
        self.from == self.to
    }
    pub fn point(&self) -> Place {
        if let Some(w) = &self.way {
            if let Some(g) = w.geometry() {
                return g.line.at_km(w.span(self.f, &g) * g.line.km()).unwrap();
            }
        }
        if self.standing() {
            let ahead = || self.ahead.as_ref().filter(|w| w.start <= 0.).and_then(Way::path).map(|l| l.end(true));
            let behind = || self.behind.as_ref().filter(|w| w.end >= 1.).and_then(Way::path).map(|l| l.end(false));
            if matches!(self.mode, 3 | 10) {
                ahead().or_else(behind)
            } else if self.raw && self.reported {
                self.point
            } else {
                behind().or_else(ahead)
            }
            .or(self.point)
            .unwrap_or(self.from)
        } else {
            between(self.from, self.to, self.f.clamp(0., 1.))
        }
    }
    fn marks(&self) -> (Option<Place>, Option<Place>) {
        if self.mode != 2 {
            return (None, None);
        }
        (
            self.start_mark.filter(|&p| dist_km(p, self.from) <= 0.005),
            self.end_mark.filter(|&p| dist_km(p, self.to) <= 0.005),
        )
    }
    pub fn inset(&self) -> f64 {
        let (start, end) = self.marks();
        let half = self.len / 2.;
        if self.standing() {
            return if end.is_some() { half } else { 0. };
        }
        if self.measured {
            return 0.;
        }
        let weight = |d: f64, hit: bool| if hit && d < 100. { (1. + (PI * d / 100.).cos()) / 2. } else { 0. };
        half * (weight(self.f * self.way_len, start.is_some()) + weight((1. - self.f) * self.way_len, end.is_some()))
            .min(1.)
    }
    fn place(&self, back: f64) -> Option<Placement> {
        let (start, end) = self.marks();
        let stand = self.standing();
        let half = self.len / 2.;
        let came = self.behind.as_ref().filter(|w| w.end >= 1.);
        let ahead = self.ahead.as_ref().filter(|w| w.start <= 0.);
        let now = self.way.as_ref().filter(|_| !stand);
        let mut behind = came.and_then(|w| w.line(None, start, self.raw));
        let mut next = ahead.and_then(|w| w.line(end, None, self.raw));
        let current = now.and_then(|w| w.line(start, end, self.raw));
        if let (Some(a), Some(b)) = (if stand { &behind } else { &current }, &next) {
            if a.turns(b) {
                next = None
            }
        }
        if let (Some(a), Some(b)) = (&behind, &current) {
            if now?.start > 0. || a.turns(b) {
                behind = None
            }
        }
        let arrived = stand && (next.is_none() || self.raw && behind.is_some());
        let (h, on) = if arrived {
            (behind.take()?, came?)
        } else if stand {
            (next.take()?, ahead?)
        } else {
            (current?, now?)
        };
        if !stand && on.end < 1. {
            next = None
        }
        if self.mode == 1 && !self.raw {
            behind = behind.and_then(|l| l.seam(h.end(true), false));
            next = next.and_then(|l| l.seam(h.end(false), true));
        }
        let total = h.km() * 1000.;
        let mut c = if arrived {
            total
        } else if stand {
            0.
        } else {
            on.span(self.f, &h.geo).clamp(0., 1.) * total
        };
        c -= self.inset() + back;
        if !self.rail() {
            if behind.is_none() && on.tail.is_none() && !arrived {
                c = if self.measured { c.max(half) } else { half + ease(c.max(0.) - half, half) + c.min(0.) }
            }
            if next.is_none() && on.lead.is_none() && !self.goes_on {
                let last = half.max(total - half);
                c = if self.measured { c.min(last) } else { last - ease(last - c, half) }
            }
        }
        if self.mode == 1 {
            let missing = |own: Option<f64>, other: Option<&Way>, path: &Option<Path>, before: bool| {
                let track = if let (Some(w), Some(p)) = (other, path) {
                    if w.start > 0. || w.end < 1. {
                        return 0.;
                    }
                    (if before { w.before } else { w.after }).map(|x| x + p.km() * 1000.)
                } else {
                    own
                };
                track.map(|m| half - m).filter(|&d| d > 0.1).unwrap_or(0.)
            };
            let (before, after) = (missing(on.before, came, &behind, true), missing(on.after, ahead, &next, false));
            c = if self.measured && before + after < total {
                c.clamp(before, total - after)
            } else {
                within(c, total, before, after)
            }
        }
        Some(Placement {
            h,
            behind: behind.or_else(|| on.beyond(true)),
            next: next.or_else(|| on.beyond(false)),
            middle: c,
            rail: self.rail(),
        })
    }
    /// Metres along the way it is on to its middle, as it is drawn: near its stops that is a little off the place its times
    /// say. A tram's front halts at its mark, a train's end stands before the buffer.
    pub fn middle(&self) -> Option<f64> {
        Some(self.place(0.)?.middle)
    }
    pub fn axis(&self) -> Option<[Place; 3]> {
        let p = self.place(0.)?;
        Some([p.at(p.middle - self.len / 2.), p.at(p.middle), p.at(p.middle + self.len / 2.)])
    }

    pub fn body(&self, back: f64, ahead: f64, aside_m: f64, cut: Option<[f64; 2]>, parts: bool) -> Option<Body> {
        let half = self.len / 2.;
        let placed = self.place(back);
        let track = Track::of(self.mode);
        let (points, ride, rear, middle, toward) = if let Some(p) = &placed {
            let rear = p.middle - half;
            let axis = p.stretch(p.middle, p.middle + 5.);
            (p.stretch(rear, p.middle + half + ahead), Some(p.ride()), rear, axis[0], *axis.last()?)
        } else {
            let t = self.bearing?;
            let at = self.point.unwrap_or(self.from);
            let by = |d: f64| offset(at, t.sin() * d, t.cos() * d);
            (vec![by(-half), by(half + ahead)], None, -half, at, by(5.))
        };
        let middle =
            if self.reported && self.standing() && back <= 0.01 && self.inset() == 0. && !matches!(self.mode, 3 | 10) {
                self.point.unwrap_or(middle)
            } else {
                middle
            };
        let mut b = Body {
            points,
            ride,
            rear,
            middle,
            anchor: middle,
            centre: middle,
            toward,
            cars: vec![],
            along: vec![],
            seen: [0, 0],
            joints: vec![],
            trim: vec![],
            bed: placed.as_ref().map_or(Bed { track, ..Bed::default() }, |p| p.bed(track)),
        };
        if !parts || self.len <= 0. || self.parts.is_empty() {
            return Some(b);
        }
        let line = Line::new(std::mem::take(&mut b.points));
        // Flat symbolic meshes hinge at the centres of the joints. Resolve
        // those stations on the original way before projecting the outline.
        let sample = |m: f64| match &placed {
            Some(p) if self.raw => p.at(rear + m),
            _ => line.at_km(m / self.len * line.km()).unwrap_or(middle),
        };
        let mut at = 0.;
        b.joints.push(sample(0.));
        for (i, &len) in self.parts.iter().enumerate() {
            let end = at + len;
            b.along.push([rear + at, rear + end]);
            let (p, q) = (sample(at), sample(end));
            b.cars.push(if aside_m.abs() > 0.01 { [aside(p, q, aside_m), aside(q, p, -aside_m)] } else { [p, q] });
            b.joints.push(sample(if i + 1 == self.parts.len() { end } else { end + self.gap / 2. }));
            at = end + self.gap;
        }
        b.points = line.points;
        b.joints.reverse();
        if aside_m.abs() > 0.01 {
            b.middle = aside(middle, toward, aside_m);
            for i in 0..b.joints.len() {
                let j = i.min(b.cars.len() - 1);
                let [p, q] = b.cars[b.cars.len() - 1 - j];
                b.joints[i] = aside(b.joints[i], offset(b.joints[i], xy(q, p).0, xy(q, p).1), aside_m)
            }
        }
        let n = self.parts.len();
        let [rear, front] = cut.unwrap_or_default();
        let count = |m: f64| (m * n as f64 / self.len).ceil() as usize;
        let first = count(rear).min(n.saturating_sub(2));
        b.seen = [first, n.saturating_sub(count(front)).max((first + 2).min(n))];
        b.centre = centre(&b.cars).unwrap_or(middle);
        let [i, j] = b.seen;
        let mid = i + (j - i) / 2;
        b.anchor = if self.raw {
            for (k, pair) in b.joints.windows(2).enumerate() {
                let (a, b2) = (pair[0], pair[1]);
                let dx = (b2.lon - a.lon) * (111_195. * ((a.lat + b2.lat) / 2.).to_radians().cos());
                let dy = (b2.lat - a.lat) * 111_195.;
                let gap = (self.gap / 2.).min(0.2 * dx.hypot(dy));
                b.trim.push([if k == 0 { 0. } else { gap }, if k + 1 == n { 0. } else { gap }])
            }
            let k = n - j + (j - i) / 2;
            if (j - i) % 2 == 1 {
                between(b.joints[k], b.joints[k + 1], 0.5)
            } else {
                b.joints[k]
            }
        } else if (j - i) % 2 == 1 {
            between(b.cars[mid][0], b.cars[mid][1], 0.5)
        } else {
            between(b.cars[mid - 1][1], b.cars[mid][0], 0.5)
        };
        Some(b)
    }
}
#[cfg(test)]
impl Request {
    pub fn body(&self) -> Option<Body> {
        let ahead = self.look.map_or(self.ahead, look);
        self.plan.body(self.back, ahead, self.aside, self.cut, ahead == 0.)
    }
}
pub fn look(speed: f64) -> f64 {
    (speed * speed / 1.92 + 25.).min(400.)
}

/// How far one may be drawn from the place its times give, including buffer stops and suspended cabins.
pub struct Reach {
    pub len: f64,
    pub mode: i32,
    pub limits: Vec<Option<f64>>,
    pub raised: bool,
}
impl Reach {
    pub fn metres(&self) -> f64 {
        let short = self.mode == 1 && self.limits.iter().flatten().any(|&d| d < self.len / 2.);
        (if short { self.len } else { self.len / 2. }) + if self.raised { 150. } else { 10. }
    }
}

#[derive(Deserialize)]
pub struct Seat {
    along: Vec<[f64; 2]>,
    cars: Vec<[Place; 2]>,
    ahead: f64,
}
impl Seat {
    pub fn at(&self) -> Option<[f64; 3]> {
        let rear = self.along.first()?[0];
        let front = self.along.last()?[1];
        let m = ((rear + front) / 2. + self.ahead).max(rear + 0.5).min(front - 0.5);
        let off = |[a, b]: [f64; 2]| (a - m).max(m - b);
        let (k, &[a, b]) = self.along.iter().enumerate().min_by(|x, y| off(*x.1).total_cmp(&off(*y.1)))?;
        let &[p, q] = self.cars.get(k)?;
        let at = between(p, q, ((m - a) / (b - a).max(0.1)).clamp(0., 1.));
        Some([at.lat, at.lon, m])
    }
}

/// The renderer supplies offsets sampled from its bridge and cable geometry.
/// Applying them here keeps traffic probes, camera and carriage transforms aligned.
#[derive(Deserialize)]
pub struct Adjust {
    cars: Vec<[Place; 2]>,
    pull: Option<Vec<[f64; 2]>>,
    rope: Option<Vec<Option<Cable>>>,
}
#[derive(Deserialize)]
struct Cable {
    at: Place,
    direction: [f64; 2],
    len: f64,
    share: f64,
}
impl Adjust {
    pub fn answer(mut self) -> Value {
        for (i, pair) in self.cars.iter_mut().enumerate() {
            if let Some(&[a, b]) = self.pull.as_ref().and_then(|p| p.get(i)) {
                let [p, q] = *pair;
                *pair = [aside(p, q, a), aside(q, p, -b)]
            }
            if let Some(Some(c)) = self.rope.as_ref().and_then(|r| r.get(i)) {
                let [p, q] = *pair;
                let (x, y) = xy(c.at, p);
                let [u, v] = c.direction.map(|d| d * c.len / 2.);
                *pair = [between(p, offset(p, x - u, y - v), c.share), between(q, offset(p, x + u, y + v), c.share)]
            }
        }
        json!({"cars":self.cars,"centre":centre(&self.cars)})
    }
}
fn centre(cars: &[[Place; 2]]) -> Option<Place> {
    let n = cars.len();
    if n == 0 {
        return None;
    }
    Some(between(cars[(n - 1) / 2][0], cars[n / 2][1], 0.5))
}

#[derive(Deserialize)]
pub struct Deck {
    points: Vec<Place>,
    pull: Option<Vec<f64>>,
}
impl Deck {
    pub fn answer(self) -> Value {
        let line = Line::new(self.points);
        let metres = 1000. * line.km();
        let n = (metres / 5.).ceil().clamp(1., 100_000.) as usize;
        let distances = (0..=n).map(|k| metres * k as f64 / n as f64);
        let Some(pull) = self.pull else { return json!(distances.collect::<Vec<_>>()) };
        let points: Vec<_> = distances.filter_map(|m| line.at_km(m / 1000.)).collect();
        if points.len() != n + 1 || pull.len() != n + 1 {
            return json!(line.points);
        }
        json!((0..=n)
            .map(|k| if k < n {
                aside(points[k], points[k + 1], pull[k])
            } else {
                aside(points[n], points[n - 1], -pull[n])
            })
            .collect::<Vec<_>>())
    }
}

#[derive(Deserialize)]
pub struct Camera {
    pub at: Place,
    pub toward: Place,
    pub right: f64,
    pub rope: Option<Place>,
    pub share: f64,
    pub pan: Option<[Place; 2]>,
}
impl Camera {
    pub fn at(&self) -> Place {
        let mut p = aside(self.at, self.toward, self.right);
        if let Some(rope) = self.rope {
            p = between(p, rope, self.share)
        }
        if let Some([from, to]) = self.pan {
            let (x, y) = xy(to, from);
            p = offset(p, x, y)
        }
        p
    }
}
