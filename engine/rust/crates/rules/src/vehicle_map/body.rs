//! Geometry shared by point markers, camera following, traffic probes and coaches.
//! Hosts register each measured way once. A handle never refers to a different line.
use crate::geo::{between, dist_km, dist_m, off_segment, offset, seg_at, xy, Line, Place};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::{
    collections::VecDeque,
    f64::consts::PI,
    sync::{Arc, Mutex},
};

#[derive(Deserialize)]
pub struct Register {
    points: Vec<Place>,
    cum: Option<Vec<f64>>,
    #[serde(rename = "loop")]
    loop_m: Option<[f64; 4]>,
}
#[derive(Clone)]
struct Geometry {
    line: Arc<Line>,
    loop_m: Option<[f64; 4]>,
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
            _ => Line::new(self.points),
        };
        let length = line.km() * 1000.;
        let mut cache = LINES.lock().unwrap();
        if cache.1.len() >= 8192 {
            cache.1.pop_front();
            cache.0 += 1
        }
        cache.1.push_back(Geometry { line: Arc::new(line), loop_m: self.loop_m });
        json!([cache.0 + cache.1.len() - 1, cache.0, length])
    }
}
fn lookup(id: usize) -> Option<Geometry> {
    let cache = LINES.lock().unwrap();
    cache.1.get(id.checked_sub(cache.0)?).filter(|g| g.line.points.len() >= 2).cloned()
}

#[derive(Clone, Deserialize)]
pub struct Way {
    id: usize,
    start: f64,
    end: f64,
    before: Option<f64>,
    after: Option<f64>,
    tail: Option<usize>,
    lead: Option<usize>,
}
impl Way {
    fn span(&self, f: f64, g: &Geometry) -> f64 {
        if self.end <= self.start {
            return 0.;
        }
        (rope(f.clamp(0., 1.), self.start, self.end, g.loop_m) - self.start) / (self.end - self.start)
    }
    fn line(&self, a: Option<Place>, b: Option<Place>) -> Option<Path> {
        let mut path = Path::get(self.id)?;
        if let Some(a) = a.filter(|_| self.start <= 0.) {
            path.mark(a, true)
        }
        if let Some(b) = b.filter(|_| self.end >= 1.) {
            path.mark(b, false)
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
    fn get(id: usize) -> Option<Self> {
        Some(Self { id, geo: lookup(id)? })
    }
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
    fn mark(&mut self, mark: Place, start: bool) {
        if dist_km(mark, self.end(start)) > 0.005 {
            return;
        }
        let line = Arc::make_mut(&mut self.geo.line);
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
        let t = if end { km - self.km() } else { km };
        between(a, b, t / dist_km(a, b).max(1e-9) + f64::from(end))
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
    way: Option<Way>,
    behind: Option<Way>,
    ahead: Option<Way>,
    goes_on: bool,
    start_mark: Option<Place>,
    end_mark: Option<Place>,
    pub f: f64,
    pub len: f64,
    pub way_len: f64,
    pub parts: Vec<f64>,
    gap: f64,
    bearing: Option<f64>,
}
impl Default for Plan {
    fn default() -> Self {
        Self {
            mode: 0,
            from: [0., 0.].into(),
            to: [0., 0.].into(),
            point: None,
            way: None,
            behind: None,
            ahead: None,
            goes_on: false,
            start_mark: None,
            end_mark: None,
            f: 0.,
            len: 0.,
            way_len: 0.,
            parts: vec![],
            gap: 0.,
            bearing: None,
        }
    }
}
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
    behind: Option<usize>,
    now: usize,
    next: Option<usize>,
    length: f64,
    back: f64,
}
#[derive(Serialize)]
pub struct Body {
    pub points: Vec<Place>,
    pub ride: Option<Ride>,
    pub rear: f64,
    middle: Place,
    toward: Place,
    cars: Vec<[Place; 2]>,
    along: Vec<[f64; 2]>,
    seen: [usize; 2],
    joints: Vec<Place>,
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
        matches!(self.mode, 1 | 2 | 4 | 6 | 8)
    }
    pub fn standing(&self) -> bool {
        self.from == self.to
    }
    pub fn point(&self) -> Place {
        if let Some(w) = &self.way {
            if let Some(g) = lookup(w.id) {
                return g.line.at_km(w.span(self.f, &g) * g.line.km()).unwrap();
            }
        }
        if self.standing() {
            self.point.unwrap_or(self.from)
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
        let mut behind = came.and_then(|w| w.line(None, start));
        let mut next = ahead.and_then(|w| w.line(end, None));
        let current = now.and_then(|w| w.line(start, end));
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
        let arrived = stand && next.is_none();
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
        if self.mode == 1 {
            behind = behind.and_then(|l| l.seam(h.end(true), false));
            next = next.and_then(|l| l.seam(h.end(false), true));
        }
        let total = h.km() * 1000.;
        let mut c = if arrived {
            total
        } else if stand {
            0.
        } else {
            on.span(self.f, &h.geo) * total
        };
        c -= self.inset() + back;
        if !self.rail() {
            if behind.is_none() && on.tail.is_none() && !arrived {
                c = half + ease(c.max(0.) - half, half) + c.min(0.)
            }
            if next.is_none() && on.lead.is_none() && !self.goes_on {
                let last = half.max(total - half);
                c = last - ease(last - c, half)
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
            c = within(c, total, missing(on.before, came, &behind, true), missing(on.after, ahead, &next, false))
        }
        Some(Placement {
            h,
            behind: behind.or_else(|| on.tail.and_then(Path::get)),
            next: next.or_else(|| on.lead.and_then(Path::get)),
            middle: c,
            rail: self.rail(),
        })
    }
    pub fn body(&self, back: f64, ahead: f64, aside_m: f64, cut: Option<[f64; 2]>, parts: bool) -> Option<Body> {
        let half = self.len / 2.;
        let (points, ride, rear, middle, toward) = if let Some(p) = self.place(back) {
            let rear = p.middle - half;
            let axis = p.stretch(p.middle, p.middle + 5.);
            (p.stretch(rear, p.middle + half + ahead), Some(p.ride()), rear, axis[0], *axis.last()?)
        } else {
            let t = self.bearing?;
            let at = self.point.unwrap_or(self.from);
            let by = |d: f64| offset(at, t.sin() * d, t.cos() * d);
            (vec![by(-half), by(half + ahead)], None, -half, at, by(5.))
        };
        let mut b =
            Body { points, ride, rear, middle, toward, cars: vec![], along: vec![], seen: [0, 0], joints: vec![] };
        if !parts || self.len <= 0. || self.parts.is_empty() {
            return Some(b);
        }
        let line = Line::new(std::mem::take(&mut b.points));
        let sample = |m: f64| line.at_km(m / self.len * line.km()).unwrap_or(middle);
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
        Some(b)
    }
}
impl Request {
    pub fn body(&self) -> Option<Body> {
        let ahead = self.look.map_or(self.ahead, look);
        self.plan.body(self.back, ahead, self.aside, self.cut, ahead == 0.)
    }
}
pub fn look(speed: f64) -> f64 {
    (speed * speed / 1.92 + 25.).min(400.)
}

/// Radius for host viewport projection, including buffer stops and suspended cabins.
#[derive(Deserialize)]
pub struct Reach{
    len:f64,mode:i32,limits:Vec<Option<f64>>,#[serde(default)] raised:bool
}
impl Reach{
    pub fn metres(&self)->f64{
        let short=self.mode==1 && self.limits.iter().flatten().any(|&d|d<self.len/2.);
        (if short{self.len}else{self.len/2.})+if self.raised{150.}else{10.}
    }
}

#[derive(Deserialize)]
pub struct Seat{
    along:Vec<[f64;2]>,cars:Vec<[Place;2]>,ahead:f64,
}
impl Seat{
    pub fn at(&self)->Option<[f64;3]>{
        let rear=self.along.first()?[0];
        let front=self.along.last()?[1];
        let m=((rear+front)/2.+self.ahead).max(rear+0.5).min(front-0.5);
        let off=|[a,b]:[f64;2]|(a-m).max(m-b);
        let (k,&[a,b])=self.along.iter().enumerate().min_by(|x,y|off(*x.1).total_cmp(&off(*y.1)))?;
        let &[p,q]=self.cars.get(k)?;
        let at=between(p,q,((m-a)/(b-a).max(0.1)).clamp(0.,1.));
        Some([at.lat,at.lon,m])
    }
}
