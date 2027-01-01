//! Match one fix to the journey.
use crate::geo::{between, dist_km, off_segment, Place};
use serde::Deserialize;
#[cfg(test)]
use serde::Serialize;

#[cfg_attr(test, derive(Deserialize))]
pub(crate) struct Request {
    pub(super) departures: Vec<Option<f64>>,
    pub(super) now: f64,
    pub(super) point: Place,
    pub(super) reference: f64,
    #[cfg_attr(test, serde(default))]
    pub(super) first: usize,
    pub(super) fix: Option<Fix>,
    pub(super) reach: Option<Reach>,
}

#[derive(Clone, PartialEq)]
#[cfg_attr(test, derive(Deserialize))]
pub(crate) struct Step {
    pub(crate) start: f64,
    // Cumulative kilometres must agree exactly with the displayed route at joins.
    pub(crate) points: Vec<[f64; 3]>,
    #[cfg_attr(test, serde(default))]
    pub(crate) walked: usize,
    #[cfg_attr(test, serde(default))]
    pub(crate) guesses: Vec<[f64; 2]>,
    pub(crate) mode: Mode,
    #[cfg_attr(test, serde(default))]
    pub(crate) levels: Vec<Option<f64>>,
    #[cfg_attr(test, serde(default))]
    pub(crate) stops: Vec<f64>,
}

#[derive(Clone, Copy, Debug, PartialEq, Deserialize)]
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[serde(rename_all = "lowercase")]
pub(crate) enum Mode {
    Foot,
    Train,
    Local,
    Other,
}

impl Step {
    fn speed(&self) -> f64 {
        match self.mode {
            Mode::Foot => 7.,
            Mode::Train => 70.,
            Mode::Local => 28.,
            Mode::Other => 40.,
        }
    }
}

#[cfg_attr(test, derive(Deserialize))]
pub(super) struct Reach {
    pub(super) lo: Option<f64>,
    pub(super) hi: f64,
}

#[cfg_attr(test, derive(Deserialize), serde(rename_all = "camelCase"))]
pub(super) struct Fix {
    pub(super) at: f64,
    pub(super) before: f64,
    pub(super) previous: Option<Previous>,
    pub(super) acc: f64,
    pub(super) raw_acc: f64,
    pub(super) jump: Option<Jump>,
    pub(super) vehicle: Option<Vehicle>,
}

/// Independent evidence from the on-device vehicle tracker.
#[cfg_attr(test, derive(Deserialize), serde(rename_all = "camelCase"))]
pub(super) struct Vehicle {
    pub(super) under_way: Option<usize>,
    pub(super) carried_on: Option<usize>,
    pub(super) got_off: Option<usize>,
    pub(super) off_at: Option<f64>,
    pub(super) speed: Option<f64>,
}

impl Vehicle {
    fn carrier(&self, f: &Fix, steps: &[Step], departures: &[Option<f64>], now: f64) -> Option<usize> {
        let prev = f.previous.as_ref()?.i;
        // The train was held outside the stop and GPS put us on the walk after it.
        if let Some(on) = self.carried_on.filter(|&i| i < prev && self.got_off.is_none_or(|k| k < i)) {
            return Some(on);
        }
        let r = prev + usize::from(matches!(steps.get(prev)?.mode, Mode::Foot));
        if matches!(steps.get(r)?.mode, Mode::Foot) || self.got_off.is_some_and(|i| i >= r) {
            return None;
        }
        let moving = self.speed.is_some_and(|v| v >= 6.)
            && f.raw_acc <= 60.
            && now - f.at <= 15_000.
            && departures.get(r).copied().flatten().is_some_and(|t| now >= t - 60_000.);
        (self.under_way == Some(r) || self.carried_on == Some(r) || moving).then_some(r)
    }

    fn after_alighting(&self, f: &Fix, steps: &[Step], snap: Snap) -> Snap {
        let Some(i) = self.got_off.filter(|&i| i >= snap.i && i < steps.len()) else { return snap };
        let Some(next) = steps.get(i + 1).filter(|s| matches!(s.mode, Mode::Foot)) else { return snap };
        if f.raw_acc <= 50. && self.speed.is_some_and(|v| v >= 6.) && self.off_at.is_some_and(|t| f.at >= t) {
            return snap;
        }
        Snap { i: i + 1, km_in: 0., km: next.start, d: 0., cost: 0., walked_km_in: None, guess: false }
    }
}

#[cfg_attr(test, derive(Deserialize))]
pub(super) struct Previous {
    pub(super) i: usize,
    pub(super) km: f64,
}

#[derive(Clone, Copy)]
#[cfg_attr(test, derive(Deserialize, Serialize))]
pub(super) struct Jump {
    pub(super) km: f64,
    pub(super) at: f64,
    pub(super) n: u32,
}

#[derive(Clone, Copy, Default)]
#[cfg_attr(test, derive(Deserialize, Serialize), serde(rename_all = "camelCase"))]
pub(crate) struct Snap {
    pub(crate) i: usize,
    pub(crate) km_in: f64,
    pub(crate) km: f64,
    pub(crate) d: f64,
    pub(crate) cost: f64,
    #[cfg_attr(test, serde(skip_serializing_if = "Option::is_none"))]
    pub(crate) walked_km_in: Option<f64>,
    pub(crate) guess: bool,
}

fn span(acc: f64, speed: f64, dt: f64) -> f64 {
    (speed * dt.max(0.) / 1000. + 2. * acc.clamp(10., 150.) + 100.) / 1000.
}

impl Fix {
    fn reach(&self, steps: &[Step]) -> Option<Reach> {
        let prev = self.previous.as_ref()?;
        let speed = steps.get(prev.i..)?.iter().take(3).map(Step::speed).reduce(f64::max)?;
        let extra = if self.at > self.before { span(self.acc, speed, self.at - self.before) } else { 0. };
        Some(Reach { lo: None, hi: prev.km + extra })
    }

    // A large jump must be a better fit on three distinct, consistent readings.
    fn choose(&self, best: Snap, free: Snap, speed: f64) -> (Snap, Option<Jump>) {
        let km = free.km;
        if (km - best.km).abs() <= 0.2 || free.d + (self.acc.min(150.) / 2.).max(25.) >= best.d {
            return (best, None);
        }
        let n = match self.jump {
            Some(j) if self.at <= j.at => return (best, Some(j)),
            Some(j) if (km - j.km).abs() <= span(self.acc, speed, self.at - j.at) => j.n.saturating_add(1),
            _ => 1,
        };
        if n >= 3 {
            (free, None)
        } else {
            (best, Some(Jump { km, at: self.at, n }))
        }
    }
}

impl Request {
    pub(super) fn project(self, steps: &[Step]) -> Projection {
        let fix = self.fix.as_ref();
        let fresh = fix.is_some_and(|f| f.at > f.before);
        let reach = fix.and_then(|f| f.reach(steps)).or(self.reach);
        let reference = fix.and_then(|f| f.previous.as_ref()).map_or(self.reference, |p| p.km);
        let weight = fix.filter(|_| reach.is_some()).map_or(1., |f| (30. / f.acc.max(1.)).clamp(0.3, 1.));
        // A filtered coarse sample still cannot establish leaving the route.
        let tol = fix.map_or(0., |f| f.acc.max(f.raw_acc).min(150.));
        let vehicle = fix.and_then(|f| f.vehicle.as_ref().map(|v| (f, v)));
        let carrier = vehicle.and_then(|(f, v)| v.carrier(f, steps, &self.departures, self.now));
        let mut pair =
            Pair { best: None, free: None, reference, reach, weight, point: self.point, carrier, aboard: None };
        for (i, step) in steps.iter().enumerate().skip(self.first) {
            let early = !matches!(step.mode, Mode::Foot)
                && self.departures.get(i).copied().flatten().is_some_and(|t| self.now < t - 60_000.);
            pair.project(i, step, if early { 150. } else { 0. });
        }
        let (best, jump) = match (pair.best, pair.free, fix) {
            (Some(best), Some(free), Some(f)) if pair.reach.is_some() => {
                let (snap, jump) = f.choose(best, free, steps[free.i].speed());
                (Some(snap), jump)
            }
            _ => (pair.best, None),
        };
        let best = best.map(|s| {
            let Some((f, v)) = vehicle else { return s };
            let s = v.after_alighting(f, steps, s);
            let Some(mut on) = pair.aboard else { return s };
            let r = on.i;
            if s.i >= r && !(s.i > r && v.carried_on == Some(r)) {
                return s;
            }
            if v.under_way == Some(r) {
                on.d = 0.;
            } else if on.d > f.raw_acc.max(50.) + 30. {
                return s;
            }
            let start = self.departures.get(r).copied().flatten().unwrap_or(self.now);
            let most = steps[r].speed() * (self.now - start + 60_000.).max(0.) / 1_000_000.;
            on.km_in = on.km_in.min(most);
            on.km = steps[r].start + on.km_in;
            on.cost = on.d;
            on
        });
        let carried = carrier.zip(best).is_some_and(|(r, s)| s.i >= r);
        Projection {
            best,
            carried,
            free_d: pair.free.map(|s| s.d),
            jump,
            fresh,
            at: fix.map(|f| f.at.max(f.before)),
            walk_tol: tol.max(25.) + 20.,
            tol: tol.max(35.) + 30.,
        }
    }
}

pub(super) struct Projection {
    pub(super) best: Option<Snap>,
    pub(super) carried: bool,
    pub(super) free_d: Option<f64>,
    pub(super) jump: Option<Jump>,
    pub(super) fresh: bool,
    pub(super) at: Option<f64>,
    pub(super) walk_tol: f64,
    pub(super) tol: f64,
}

struct Pair {
    carrier: Option<usize>,
    aboard: Option<Snap>,
    best: Option<Snap>,
    free: Option<Snap>,
    reference: f64,
    reach: Option<Reach>,
    weight: f64,
    point: Place,
}

impl Pair {
    // The nearest point anywhere is evidence for returning to the route, even
    // when moving the traveller there would require an implausible speed.
    fn project(&mut self, i: usize, step: &Step, early: f64) {
        let Some(&[lat, lon, _]) = step.points.last() else { return };
        let end = dist_km(self.point, Place { lat, lon }) * 1000.;
        let first = step.points.get(step.walked).map_or(0., |p| p[2]);
        let mut consider = |d: f64, km_in: f64, clipped: bool| {
            let km = step.start + km_in;
            let delta = km - self.reference;
            let out = self.reach.as_ref().map_or(0., |r| (r.lo.unwrap_or(km) - km).max(km - r.hi));
            let cost = d * self.weight
                + early
                + if delta < 0. { -delta * 500. } else { delta * 20. }
                + if out > 0. { 1000. + out * 2000. } else { 0. };
            let near = d + early + delta.abs() * 2.;
            let better = self.best.is_none_or(|s| cost < s.cost);
            let nearer = !clipped && self.free.is_none_or(|s| near < s.cost);
            let aboard = !clipped && self.carrier == Some(i) && self.aboard.is_none_or(|s| d < s.d - 1e-9);
            if !better && !nearer && !aboard {
                return;
            }
            let walked_km_in = step
                .guesses
                .iter()
                .find(|&&[a, b]| km_in >= a && km_in <= b && (km_in > a || a == first))
                .map(|g| if end < 25. { km_in } else { g[0] });
            let snap = Snap { i, km_in, km, d, cost, walked_km_in, guess: walked_km_in.is_some() };
            if aboard {
                self.aboard = Some(snap);
            }
            if better {
                self.best = Some(snap);
            }
            if nearer {
                self.free = Some(Snap { cost: near, ..snap });
            }
        };
        if step.points.len() == 1 {
            consider(end, 0., false);
        }
        for w in step.points.windows(2).skip(step.walked) {
            let [lat, lon, k0] = w[0];
            let a = Place { lat, lon };
            let [lat, lon, k1] = w[1];
            let b = Place { lat, lon };
            let (d, t) =
                off_segment(self.point, a, b).map_or_else(|| (dist_km(self.point, a) * 1000., 0.), |q| (q.d, q.t));
            let k = k0 + t * (k1 - k0);
            consider(d, k, false);
            // A long segment can cross the limit even when its nearest point lies beyond it.
            let Some(r) = &self.reach else { continue };
            let (s0, s1, km) = (step.start + k0, step.start + k1, step.start + k);
            let (lo, hi) = (s0.max(r.lo.unwrap_or(s0)), s1.min(r.hi));
            if lo > hi || s1 <= s0 || (lo..=hi).contains(&km) {
                continue;
            }
            let kc = km.clamp(lo, hi);
            let p = between(a, b, (kc - s0) / (s1 - s0));
            consider(dist_km(self.point, p) * 1000., if kc == s0 { k0 } else { kc - step.start }, true);
        }
    }
}
