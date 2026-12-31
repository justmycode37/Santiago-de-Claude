use super::model::{Model, Place, Turn, ELEVATOR, ESCALATOR, STAIRS};
use super::{Barometer, Direction, Event, Filter, Kind, Particle};

/// Xorshift32. Consume a pair of draws for every normal variate, including
/// cases where the caller's standard deviation happens to be zero.
pub(super) struct Random(u32);

impl Random {
    pub fn new(seed: u32) -> Self {
        Self(if seed == 0 { 0x9e37_79b9 } else { seed })
    }

    pub fn next(&mut self) -> f64 {
        self.0 ^= self.0 << 13;
        self.0 ^= self.0 >> 17;
        self.0 ^= self.0 << 5;
        f64::from(self.0) / 4_294_967_296.
    }

    pub fn index(&mut self, n: usize) -> usize {
        (self.next() * n as f64) as usize
    }

    fn normal(&mut self) -> f64 {
        (-2. * self.next().ln()).sqrt() * (std::f64::consts::TAU * self.next()).cos()
    }
}

pub(super) fn gaussian(delta: f64, sigma: f64) -> f64 {
    if sigma <= 0. {
        return if delta == 0. { 1. } else { 0. };
    }
    (-delta * delta / (2. * sigma * sigma)).exp()
}

fn angle(a: f64, b: f64) -> f64 {
    (a - b + 540.) % 360. - 180.
}

impl Particle {
    fn node(&self, m: &Model, tolerance: f64) -> Option<usize> {
        let edge = &m.edges[self.e];
        if self.s < tolerance {
            Some(edge.a)
        } else if edge.len - self.s < tolerance {
            Some(edge.b)
        } else {
            None
        }
    }

    fn take_lift(&mut self, m: &Model, lifts: &[Turn], rng: &mut Random) {
        (self.e, self.d) = lifts[rng.index(lifts.len())];
        self.s = if self.d > 0 { 0. } else { m.edges[self.e].len };
        self.riding = true;
    }

    /// Walk through junctions, sampling continuations according to the compass
    /// bearing (or current course). A dead end forces an unlikely reversal.
    pub(super) fn walk(
        &mut self,
        m: &Model,
        mut distance: f64,
        heading: Option<f64>,
        sigma: f64,
        rng: &mut Random,
    ) -> f64 {
        let mut fit = 1.;
        let edge = &m.edges[self.e];
        let course = heading.map(|h| h + self.bias);
        if edge.kind == ELEVATOR {
            self.d = if self.s > edge.len / 2. { 1 } else { -1 };
            self.riding = false;
        } else if !edge.oneway && course.is_some_and(|h| angle(h, edge.heading(self.d)).abs() > 100.) {
            self.d = -self.d;
        }
        for _ in 0..50 {
            if distance <= 1e-6 {
                break;
            }
            let edge = &m.edges[self.e];
            let left = if self.d > 0 { edge.len - self.s } else { self.s };
            if distance <= left {
                self.s += f64::from(self.d) * distance;
                break;
            }
            distance -= left;
            let turns = &m.out[edge.end(self.d)];
            let reference = course.unwrap_or_else(|| edge.heading(self.d));
            let spread = if course.is_some() { sigma } else { 50. };
            let weight = |&(e, d): &Turn| {
                let next = &m.edges[e];
                let p = if next.kind == ELEVATOR { 0.02 } else { gaussian(angle(reference, next.heading(d)), spread) };
                p + 1e-4
            };
            let mut choices = turns.iter().filter(|turn| turn.0 != self.e);
            let total = choices.clone().map(weight).sum::<f64>();
            let Some(mut turn) = choices.next() else {
                self.s = if self.d < 0 { 0. } else { edge.len };
                self.d = -self.d;
                fit *= 0.1;
                continue;
            };
            let mut pick = rng.next() * total;
            for next in choices {
                let w = weight(turn);
                if pick <= w {
                    break;
                }
                pick -= w;
                turn = next;
            }
            if heading.is_some() {
                fit *= (weight(turn) * 1.2).min(1.);
            }
            (self.e, self.d) = *turn;
            self.s = if self.d > 0 { 0. } else { m.edges[self.e].len };
        }
        fit
    }
}

impl Filter {
    pub(super) fn initialise(&mut self, ev: Event) {
        let prior = ev.kind == Kind::Prior;
        let mut levels = ev.levels.unwrap_or_default();
        if let Some(li) = ev.li.or_else(|| Some(self.model.floor(ev.level?))) {
            levels = vec![li];
        }
        let mut places = ev.places.unwrap_or_default();
        if let (true, Some(x), Some(y), [li]) = (ev.along, ev.x, ev.y, &levels[..]) {
            places = self.model.platform(x, y, *li);
        }
        places.retain(|&(e, _)| e < self.model.edges.len());
        if let (Some(x), Some(y)) = (ev.x, ev.y) {
            let r = ev.r.unwrap_or(if prior { 40. } else { 20. });
            let close = if levels.is_empty() {
                self.model.near(x, y, None, r)
            } else {
                levels.iter().flat_map(|&li| self.model.near(x, y, Some(li), r)).collect()
            };
            if places.is_empty() {
                places = close;
            } else if prior && !close.is_empty() {
                // Equal prior mass on the entire platform and the specified arrival point.
                let n = places.len();
                places.extend((0..n).map(|i| close[i * close.len() / n]));
            }
        } else if places.is_empty() && !levels.is_empty() {
            for (i, e) in self.model.edges.iter().enumerate() {
                if levels.contains(&self.model.nodes[e.a].li) {
                    let count = (e.len / 5.).ceil().clamp(1., 100_000.) as usize;
                    places.extend((0..count).map(|_| (i, e.len * self.random.next())));
                }
            }
        }
        self.start(&places);
    }

    pub(super) fn start(&mut self, places: &[Place]) {
        if self.model.edges.is_empty() {
            return;
        }
        self.baro = Barometer::default();
        self.gps_miss = 0;
        self.still = 0.;
        self.last_gps = None;
        self.likelihood = None;
        self.active = true;
        self.ess = self.particles.len() as f64;
        self.evidence = serde_json::json!({});
        for i in 0..self.particles.len() {
            self.spawn(i, places);
            self.particles[i].weight = 1. / self.ess;
        }
    }

    pub(super) fn spawn(&mut self, i: usize, places: &[Place]) {
        let rng = &mut self.random;
        let m = &self.model;
        let (e, s) = if places.is_empty() {
            let r = rng.next() * m.cumulative[m.cumulative.len() - 1];
            let e = m.cumulative.partition_point(|&x| x < r);
            (e, rng.next() * m.edges[e].len)
        } else {
            let (e, s) = places[rng.index(places.len())];
            (e, (s + (rng.next() - 0.5) * 4.).clamp(0., m.edges[e].len))
        };
        let d = if rng.next() < 0.5 || m.edges[e].oneway { 1 } else { -1 };
        self.particles[i] = Particle {
            e,
            s,
            d,
            stride: 1. + 0.12 * rng.normal(),
            bias: 8. * rng.normal(),
            offset: self.baro.z.map_or(0., |z| z - m.position(e, s).z),
            riding: false,
            weight: 0.,
        };
    }

    pub(super) fn pass(&mut self, dt: f64) {
        self.still += dt;
        let m = &self.model;
        let o = &self.options;
        let rng = &mut self.random;
        for p in &mut self.particles {
            let e = &m.edges[p.e];
            match e.kind {
                ESCALATOR => {
                    if e.oneway {
                        p.d = 1;
                    }
                    p.walk(m, o.escalator_speed * dt, None, 50., rng);
                }
                ELEVATOR => {
                    if !p.riding {
                        if self.still > 4. && rng.next() < o.lift_rate * dt {
                            p.riding = true;
                            p.d = if rng.next() < 0.5 { 1 } else { -1 };
                        }
                        continue;
                    }
                    let rise = (m.nodes[e.a].z - m.nodes[e.b].z).abs();
                    p.s += f64::from(p.d) * e.len * (o.lift_speed * dt / if rise == 0. { 4. } else { rise });
                    if p.s <= 0. || p.s >= e.len {
                        let node = if p.s <= 0. { e.a } else { e.b };
                        let continuation: Vec<_> = m.out[node]
                            .iter()
                            .copied()
                            .filter(|&(j, _)| j != p.e && m.edges[j].kind == ELEVATOR)
                            .collect();
                        if !continuation.is_empty() && rng.next() < 0.5 {
                            p.take_lift(m, &continuation, rng);
                        } else {
                            p.s = p.s.clamp(0., e.len);
                            p.riding = false;
                        }
                    }
                }
                _ if self.still > 4. => {
                    if let Some(node) = p.node(m, 3.).filter(|_| rng.next() < o.lift_rate * dt) {
                        let lifts: Vec<_> =
                            m.out[node].iter().copied().filter(|&(j, _)| m.edges[j].kind == ELEVATOR).collect();
                        if !lifts.is_empty() {
                            p.take_lift(m, &lifts, rng);
                        }
                    }
                }
                _ => (),
            }
            p.offset += 0.04 * dt.sqrt() * rng.normal();
        }
    }

    pub(super) fn step(&mut self, ev: &Event) {
        self.still = 0.;
        let o = &self.options;
        let m = &self.model;
        let rng = &mut self.random;
        let length = ev.length.unwrap_or(o.step_length);
        let sigma = ev.heading_sigma.unwrap_or(o.heading_sigma);
        let mut likelihood = 0.;
        for p in &mut self.particles {
            let stride = if m.edges[p.e].kind == STAIRS {
                o.stairs_step.filter(|&cap| cap > 0.).map_or(length, |cap| length.min(cap))
            } else {
                length
            };
            let fit = p.walk(m, (stride * p.stride + o.step_sigma * rng.normal()).max(0.2), ev.heading, sigma, rng);
            let edge = &m.edges[p.e];
            let mut factor = if let Some(heading) = ev.heading {
                let off = if edge.kind == ELEVATOR { 0. } else { angle(heading + p.bias, edge.heading(p.d)) };
                0.1 + gaussian(off, sigma) * (0.2 + 0.8 * fit)
            } else {
                0.3 + 0.7 * fit
            };
            let stairs = matches!(edge.kind, STAIRS | ESCALATOR) && m.nodes[edge.a].li != m.nodes[edge.b].li;
            if ev.stairs.is_some_and(|v| v != stairs) {
                factor *= 0.35;
            }
            p.weight *= factor;
            likelihood += p.weight;
            p.bias += 1.5 * rng.normal();
            p.stride = (p.stride + 0.01 * rng.normal()).clamp(0.6, 1.5);
        }
        self.recover(likelihood);
        self.normalise("step");
    }

    pub(super) fn motion(&mut self, dir: Option<Direction>) {
        let m = &self.model;
        for p in &mut self.particles {
            if m.edges[p.e].kind == ELEVATOR {
                p.riding = true;
                continue;
            }
            let Some(node) = p.node(m, 4.) else {
                p.weight *= 0.05;
                continue;
            };
            let lifts: Vec<_> = m.out[node]
                .iter()
                .copied()
                .filter(|&(j, d)| {
                    let edge = &m.edges[j];
                    edge.kind == ELEVATOR
                        && dir.is_none_or(|way| (way == Direction::Up) == (m.nodes[edge.end(d)].z > m.nodes[node].z))
                })
                .collect();
            if lifts.is_empty() {
                p.weight *= 0.05;
            } else {
                p.take_lift(m, &lifts, &mut self.random);
            }
        }
        self.normalise("motion");
    }
}
