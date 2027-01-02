//! How the vehicles of one map keep out of each other's way. Where two meet, one may be in a tunnel under the other. A
//! host that also has their heights answers for those in a second, sparse pass.
use super::body::{look, Bed, Body, Plan, Ride};
use super::contact::{separation, Contact, Meeting, Path, Track};
use crate::geo::{dist_m, xy, Place};
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;

pub struct Arrangement {
    pub clock: f64,
    pub items: Vec<Item>,
    pub levels: Option<Vec<[Level; 2]>>,
    /// The host can tell how high two that cross are.
    pub check: bool,
    /// Nothing glides: each is where it would come to rest.
    pub snap: bool,
}
pub struct Item {
    pub id: String,
    pub plan: Plan,
    pub at: Place,
    pub speed: f64,
    pub width: f64,
    pub dep: f64,
    pub onward: Option<f64>,
    pub change: Option<f64>,
    /// Metres to the right of its track it goes for now.
    pub beside: f64,
    pub own: bool,
    pub draw: bool,
    // A bridge deck can move a lane sideways.
    pub deck: Option<Vec<Place>>,
}
impl Item {
    fn kind(&self) -> i32 {
        match self.plan.mode {
            3 | 10 => 1,
            1 => 2,
            2 => 3,
            4 | 8 => 4 + self.plan.mode,
            _ => 0,
        }
    }
    fn leaves(&self) -> Option<f64> {
        if self.plan.standing() {
            Some(self.onward.unwrap_or(self.dep))
        } else if self.plan.f < 0.5 {
            Some(self.dep)
        } else {
            self.onward
        }
    }
}
#[derive(Clone, Deserialize)]
pub struct Level {
    sea: Option<f64>,
}
#[derive(Serialize)]
pub struct Probe {
    id: String,
    ride: Option<Ride>,
    at: Place,
    toward: Place,
    metres: f64,
    s: f64,
}
/// Without a surveyed alignment, crossing centrelines are insufficient
/// evidence that vehicles use the same lane. Use the complete body axis
/// and only report longitudinal contact, with the same queue solver.
struct Lane {
    at: Place,
    direction: (f64, f64),
}
impl Lane {
    fn of(plan: &Plan) -> Option<Self> {
        let [rear, at, front] = plan.axis()?;
        let (x, y) = xy(front, rear);
        let len = x.hypot(y);
        (len > 0.01).then(|| Self { at, direction: (x / len, y / len) })
    }
    fn meeting(&self, other: &Self, a: &Plan, b: &Plan, back: [f64; 2], kx: f64) -> Option<Meeting> {
        let road = |p: &Plan| matches!(p.mode, 2 | 3 | 10);
        if !(a.rail() && b.rail() || road(a) && road(b)) {
            return None;
        }
        let (u, v) = self.direction;
        let (p, q) = other.direction;
        let dot = u * p + v * q;
        if dot <= 0. {
            return None;
        }
        let half = (a.len + b.len) / 2.;
        let along = |plan: &Plan, stop: Place| {
            let at = if plan.to == stop {
                -(1. - plan.f) * plan.way_len
            } else if plan.from == stop {
                plan.f * plan.way_len
            } else {
                return None;
            };
            Some(if plan.standing() { 0. } else { at } - plan.inset())
        };
        let gap = [a.to, b.to, a.from, b.from].into_iter().find_map(|stop| Some(along(b, stop)? - along(a, stop)?));
        let distance = if let Some(g) = gap {
            g
        } else {
            let x = (other.at.lon - self.at.lon) * kx;
            let y = (other.at.lat - self.at.lat) * 111_195.;
            if dot < 0.9 || (y * u - x * v).abs() > 1.5 {
                return None;
            }
            x * u + y * v
        };
        if distance.abs() > half + 62. + back[0] + back[1] {
            return None;
        }
        let gap = distance + back[0] - back[1];
        let contact = |from| Some(Contact { from, to: from, there: 0., turn: dot, deep: true, right: [0., 0.] });
        Some(Meeting { a: contact(a.len + gap - half), b: contact(b.len - gap - half), ahead: false })
    }
}

struct Course {
    lane: Option<Lane>,
    track: Path,
    ride: Option<Ride>,
    rear: f64,
    bed: Bed,
}
impl Course {
    fn is_under(&self, s: f64, zero: Place) -> bool {
        self.bed.is_under(self.rear + s, [self.track.place(s, zero), self.track.place(s + 10., zero)])
    }
    fn is_on_bridge(&self, from: f64, to: f64) -> bool {
        self.bed.is_on_bridge(self.rear + from, self.rear + to)
    }
    fn probe(&self, id: &str, s: f64, zero: Place) -> Probe {
        Probe {
            id: id.to_owned(),
            ride: self.ride,
            at: self.track.place(s, zero),
            toward: self.track.place(s + 10., zero),
            metres: self.rear + s,
            s,
        }
    }
}
#[derive(Default)]
pub struct State {
    clock: Option<f64>,
    met: Option<f64>,
    pub held: BTreeMap<String, Held>,
    order: BTreeMap<String, String>,
}
#[derive(Default, Clone)]
pub struct Held {
    pub back: f64,
    pub speed: f64,
    pub inset: f64,
    pub aside: f64,
    want: f64,
    passing: Option<f64>,
    wait: Option<Wait>,
    pub cut: Option<Cut>,
}
#[derive(Clone)]
struct Wait {
    room: f64,
    speed: f64,
    front: String,
}
/// Metres of a long train that would lie in another one, left out at either end.
#[derive(Clone)]
pub struct Cut {
    pub rear: f64,
    pub front: f64,
    at: f64,
}
pub struct Position {
    pub change: Option<f64>,
    pub moving: bool,
    pub body: Option<Body>,
}
struct Fleet<'a> {
    items: &'a [Item],
    was: &'a State,
    clock: f64,
    held: Vec<Held>,
    clearance: f64,
    order: BTreeMap<String, String>,
    pairs: Vec<(usize, usize, f64)>,
}
impl Fleet<'_> {
    fn old(&self, i: usize) -> Option<&Held> {
        self.was.held.get(&self.items[i].id)
    }
    fn wait(&mut self, i: usize, j: usize, gap: f64, turn: f64) {
        if self.items[i].own {
            return;
        }
        self.pairs.push((i, j, gap));
        let room = gap - self.clearance;
        if self.held[i].wait.as_ref().is_none_or(|w| room < w.room) {
            let speed = if turn > 0.5 { self.held[j].speed } else { 0. };
            self.held[i].wait = Some(Wait { room, speed, front: self.items[j].id.clone() })
        }
    }
    fn shorten(&mut self, candidates: &[(usize, Option<Contact>)]) {
        if candidates.iter().any(|(i, _)| self.items[*i].plan.raw) {
            return;
        }
        let mut best = None;
        let mut share = f64::INFINITY;
        for &(i, c) in candidates {
            let item = &self.items[i];
            let Some(c) = c else { continue };
            let len = item.plan.len;
            if item.own || item.plan.mode != 1 || self.old(i).is_none() || c.from >= len - 1. {
                continue;
            }
            let (front, rear) = (len - c.from, c.to.min(len));
            if front.min(rear) / len < share {
                share = front.min(rear) / len;
                best = Some((i, front, rear))
            }
        }
        if let Some((i, front, rear)) = best {
            let c = self.held[i].cut.get_or_insert(Cut { front: 0., rear: 0., at: self.clock });
            if front <= rear {
                c.front = c.front.max(front)
            } else {
                c.rear = c.rear.max(rear)
            }
            c.at = self.clock;
        }
    }
    fn pass(&mut self, i: usize, j: usize) {
        let (a, b) = (&self.items[i], &self.items[j]);
        let reach = 4_f64.max(a.speed.max(b.speed) * 1.5);
        let wide = (a.width + b.width) / 2. + 0.05;
        if dist_m(a.at, b.at) >= (a.plan.len + b.plan.len) / 2. + 2. * reach + 2. {
            return;
        }
        for k in -4..=4 {
            let x = k as f64 / 4.;
            let ends = |n: usize| -> Option<[[f64; 2]; 2]> {
                let mut p = self.items[n].plan.clone();
                if !p.standing() && p.way_len > 0. {
                    p.f = (p.f + x * reach / p.way_len).clamp(0., 1.)
                }
                let l = p.body(self.held[n].back, 0., 0., None, false)?.points;
                Some([xy(*l.first()?, a.at).into(), xy(*l.last()?, a.at).into()])
            };
            let (Some(p), Some(q)) = (ends(i), ends(j)) else { continue };
            let missing = wide - separation(p, q);
            if missing > 0. && missing < 1.5 {
                let by = (missing / 2.).min(0.3) * (1. + (std::f64::consts::PI * x).cos()) / 2.;
                for n in [i, j] {
                    self.held[n].want = self.held[n].want.max(by)
                }
            }
        }
    }
    fn decide(&mut self, i: usize, j: usize, m: Meeting, first: &Path, second: &Path) {
        let (a, b) = (&self.items[i], &self.items[j]);
        let Some(c) = m.a.or(m.b) else { return };
        let (lo, hi) = if m.a.is_some() || c.turn < 0. { (c.right[0], c.right[1]) } else { (-c.right[1], -c.right[0]) };
        let apart = (a.width + b.width) / 2. + 0.2;
        let (right, left) = (apart + hi, apart - lo);
        let to_right = if (right - left).abs() < 0.8 { a.kind() == 1 } else { right < left };
        let by = if to_right { right / 2. } else { -left / 2. };
        let key = if a.id < b.id { format!("{}\n{}", a.id, b.id) } else { format!("{}\n{}", b.id, a.id) };
        let old = self.was.order.get(&key).map(|s| if s == &a.id { i } else { j });
        let x = m.a.map(|t| t.from - a.plan.len);
        let y = m.b.map(|t| t.from - b.plan.len);
        let earlier = |x: f64, y: f64| if x / a.speed.max(1.) <= y / b.speed.max(1.) { i } else { j };
        let own = if a.own {
            Some(i)
        } else if b.own {
            Some(j)
        } else {
            None
        };
        let crosses = |t: Contact| t.to - t.from < 120. && t.right[1] - t.right[0] > 2.;
        if c.deep && c.turn < -0.85 && a.kind() == 2 && m.a.is_none_or(crosses) && m.b.is_none_or(crosses) {
            let front = match (x, y) {
                (Some(p), Some(q))
                    if m.ahead && m.a.unwrap().to < first.reach - 1. && m.b.unwrap().to < second.reach - 1. =>
                {
                    Some(old.unwrap_or_else(|| earlier(p, q)))
                }
                (Some(p), None) if p > 0. => Some(j),
                (None, Some(q)) if q > 0. => Some(i),
                _ => None,
            };
            if let Some(front) = front {
                let front = own.unwrap_or(front);
                self.order.insert(key, self.items[front].id.clone());
                if front == j {
                    if let Some(x) = x {
                        self.wait(i, j, x, c.turn)
                    }
                } else if let Some(y) = y {
                    self.wait(j, i, y, c.turn)
                }
                return;
            }
        }
        if !c.deep || c.turn < -0.85 {
            if by.abs() <= 1.8 {
                for (n, t) in [(i, by), (j, if c.turn < 0. { by } else { -by })] {
                    let change = if self.items[n].own {
                        0.
                    } else if own.is_some() {
                        2. * t
                    } else {
                        t
                    };
                    if change.abs() > self.held[n].want.abs() {
                        self.held[n].want = change
                    }
                }
            } else if !m.ahead {
                self.shorten(&[(i, m.a), (j, m.b)])
            }
            return;
        }
        let front = match (x, y) {
            (Some(_), None) => j,
            (None, Some(_)) => i,
            (Some(x), Some(y)) => {
                let nearest = if x >= y { j } else { i };
                let mut front = old.unwrap_or_else(|| if m.ahead { earlier(x, y) } else { nearest });
                if a.plan.raw && b.plan.raw {
                    if (x - y).abs() > 4. || old.is_none() && (x - y).abs() > 1. {
                        front = nearest
                    } else if old.is_none() {
                        front = if (a.dep, &a.id) < (b.dep, &b.id) { i } else { j }
                    }
                } else if !m.ahead && (x - y).abs() > (a.plan.len + b.plan.len) / 4. {
                    front = nearest
                } else if !m.ahead && c.turn > 0.5 && a.plan.rail() {
                    if let (Some(p), Some(q)) = (a.leaves(), b.leaves()) {
                        if (p - q).abs() > 5. {
                            front = if p < q { i } else { j }
                        }
                    }
                }
                front
            }
            _ => return,
        };
        if own.is_some_and(|n| n != front) {
            self.shorten(&[(front, if front == i { m.a } else { m.b })])
        }
        let front = own.unwrap_or(front);
        self.order.insert(key, self.items[front].id.clone());
        let (rear, gap, contact) = if front == j { (i, x, m.a) } else { (j, y, m.b) };
        if let Some(gap) = gap {
            self.wait(rear, front, gap, c.turn);
            self.shorten(&[(rear, contact)])
        }
    }

    fn meet(&mut self, q: &Arrangement) -> Vec<[Probe; 2]> {
        let mut checks = vec![];
        let Some(zero) = self.items.first().map(|p| p.at) else { return checks };
        for h in &mut self.held {
            h.wait = None;
            h.want = 0.;
            if h.cut.as_ref().is_some_and(|c| self.clock - c.at >= 3.) {
                h.cut = None
            }
        }
        let paths: Vec<_> = self
            .items
            .iter()
            .enumerate()
            .map(|(i, p)| {
                if p.kind() == 0 {
                    return None;
                }
                let h = &self.held[i];
                let lie = p.plan.body(h.back, look(h.speed), 0., None, false)?;
                lie.ride?;
                let line = p.deck.as_ref().unwrap_or(&lie.points);
                let track = Track::geographic(line, zero, p.plan.len, p.width, p.kind())?;
                let lane = if p.plan.raw { Lane::of(&p.plan) } else { None };
                Some(Course { lane, track, ride: lie.ride, rear: lie.rear, bed: lie.bed })
            })
            .collect();
        let kx = 111_195.
            * paths
                .iter()
                .rev()
                .flatten()
                .find_map(|c| c.lane.as_ref())
                .map_or(zero.lat, |c| c.at.lat)
                .to_radians()
                .cos();
        let mut index = 0;
        for i in 0..self.items.len() {
            for j in i + 1..self.items.len() {
                if self.items[i].plan.mode == 6 && self.items[j].plan.mode == 6 {
                    self.pass(i, j);
                    continue;
                }
                let (Some(a), Some(b)) = (&paths[i], &paths[j]) else { continue };
                let meeting = match (&a.lane, &b.lane) {
                    (Some(u), Some(v)) => u.meeting(
                        v,
                        &self.items[i].plan,
                        &self.items[j].plan,
                        [self.held[i].back, self.held[j].back],
                        kx,
                    ),
                    _ if a.track.close(&b.track) => a.track.meeting(&b.track),
                    _ => None,
                };
                let Some(m) = meeting else { continue };
                let (s, t) = m.a.map(|c| (c.from, c.there)).or(m.b.map(|c| (c.there, c.from))).unwrap_or_default();
                let mut heights = None;
                if q.check {
                    let Some(levels) = &q.levels else {
                        checks.push([a.probe(&self.items[i].id, s, zero), b.probe(&self.items[j].id, t, zero)]);
                        continue;
                    };
                    heights = levels.get(index).and_then(|[u, v]| u.sea.zip(v.sea));
                    index += 1;
                }
                // (heights tell more: at a mouth one may be in the tunnel already and the other not)
                let apart = match heights {
                    Some((x, y)) => (x - y).abs() > 3.5,
                    None => {
                        let crossing = m.a.or(m.b).is_some_and(|c| c.turn.abs() < 0.7);
                        let (a_lo, a_hi) = match m.a {
                            Some(c) if crossing => (c.from, c.to),
                            _ => (s, s),
                        };
                        let (b_lo, b_hi) = match m.b {
                            Some(c) if crossing => (c.from, c.to),
                            _ => (t, t),
                        };
                        a.is_under(s, zero) != b.is_under(t, zero)
                            || a.is_on_bridge(a_lo, a_hi) != b.is_on_bridge(b_lo, b_hi)
                    }
                };
                if apart {
                    continue;
                }
                self.decide(i, j, m, &a.track, &b.track)
            }
        }
        if !checks.is_empty() {
            return checks;
        }
        // Break short wait cycles in stable trip order.
        let indexes: BTreeMap<_, _> = self.items.iter().enumerate().map(|(i, p)| (&p.id, i)).collect();
        for &i in indexes.values() {
            let mut at = i;
            for _ in 0..6 {
                let Some(next) = self.held[at].wait.as_ref().and_then(|w| indexes.get(&w.front)) else { break };
                if *next == i {
                    self.held[i].wait = None;
                    break;
                }
                at = *next
            }
        }
        for _ in 0..4 {
            for &(i, j, gap) in &self.pairs {
                if self.old(i).is_none() {
                    let ahead = if self.old(j).is_none() { self.held[j].back } else { 0. };
                    self.held[i].back = self.held[i].back.max(self.clearance - gap + ahead)
                }
            }
        }
        checks
    }
}
impl Arrangement {
    /// How each lies, and what the next picture goes on from; or the crossings whose levels the host is to tell first.
    pub fn solve(self, was: &State) -> Result<(Vec<Position>, State), Vec<[Probe; 2]>> {
        let none = State::default();
        let was = if self.snap { &none } else { was };
        let dt = (self.clock - was.clock.unwrap_or(self.clock)).clamp(0., 1.);
        let meet = was.met.is_none_or(|t| self.clock < t || self.clock - t >= 0.1)
            || self.items.iter().any(|p| !was.held.contains_key(&p.id));
        let mut fleet = Fleet {
            items: &self.items,
            // (a surveyed track tells better than a raw one where the other's end is)
            clearance: if self.items.iter().all(|p| p.plan.raw) { 2. } else { 3. },
            clock: self.clock,
            was,
            order: BTreeMap::new(),
            pairs: vec![],
            held: self
                .items
                .iter()
                .map(|p| was.held.get(&p.id).cloned().unwrap_or(Held { speed: p.speed, ..Held::default() }))
                .collect(),
        };
        if meet {
            let probes = fleet.meet(&self);
            if !probes.is_empty() {
                return Err(probes);
            }
        }
        let mut next = State {
            clock: Some(self.clock),
            met: if meet { Some(self.clock) } else { was.met },
            order: if meet { fleet.order } else { was.order.clone() },
            ..State::default()
        };
        let mut rows = Vec::with_capacity(self.items.len());
        for (p, mut h) in self.items.iter().zip(fleet.held) {
            let inset = p.plan.inset();
            let mut moving = false;
            if p.own {
                h.back = 0.;
                h.speed = p.speed;
                h.passing = None
            } else if was.held.contains_key(&p.id) {
                let gone = (p.speed * dt + h.inset - inset).max(0.);
                let speed = if dt > 0. { gone / dt } else { p.speed };
                let accel = if h.wait.is_none() && h.back < 1. { 2. } else { 1.2 };
                let free = h.wait.as_ref().map_or(f64::INFINITY, |w| {
                    if w.room < 0. {
                        0.
                    } else {
                        w.speed + (1.92 * (w.room - 0.5).max(0.)).sqrt()
                    }
                });
                let want = (speed + (h.back / 3.).min(6.)).min(free);
                h.speed = (h.speed + (want - h.speed).clamp(-2.4 * dt, accel * dt)).max(0.);
                h.back = (h.back + gone - h.speed * dt).max(0.);
                if h.back <= 0. {
                    h.speed = speed
                }
                if let Some(w) = &mut h.wait {
                    w.room += (w.speed - h.speed) * dt
                }
                moving = h.back > 0.05 && (h.speed > 0.01 || want > 0.01);
            } else {
                h.aside = h.want
            }
            h.inset = inset;
            h.aside += (h.want - h.aside).clamp(-0.8 * dt, 0.8 * dt);
            if h.back > 500. && p.change.is_none() {
                h.passing.get_or_insert(self.clock);
            }
            let since = h.passing.map(|t| (self.clock - t).max(0.));
            if since.is_some_and(|s| s >= 0.3) {
                h.back = 0.;
                h.speed = p.speed
            }
            let change = p.change.or(since.filter(|&s| s < 0.6));
            if change.is_none() {
                h.passing = None
            }
            let back = if h.back > 0.01 { h.back } else { 0. };
            let body = if p.draw {
                p.plan.body(back, 0., h.aside + p.beside, h.cut.as_ref().map(|c| [c.rear, c.front]), true)
            } else {
                None
            };
            rows.push(Position { change, moving, body });
            next.held.insert(p.id.clone(), h);
        }
        Ok((rows, next))
    }
}
