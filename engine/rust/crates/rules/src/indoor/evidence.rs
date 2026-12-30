use super::motion::gaussian;
use super::{Event, Filter, Particle};
use serde_json::json;

const METRES_PER_HPA: f64 = 8.43 * 1013.25 / 960.;

impl Filter {
    /// A sudden change in pressure (doors, trains) should not change floors.
    /// After the disturbance hold expires, reset only the per-particle baseline.
    pub(super) fn pressure(&mut self, t: f64, event: &Event) {
        let Some(z) = event.z.or_else(|| event.hpa.map(|h| -(h - 1013.25) * METRES_PER_HPA)).filter(|h| h.is_finite())
        else {
            return;
        };
        let b = &mut self.baro;
        b.history.retain(|&(stamp, _)| t - stamp <= 4.);
        if b.history.len() >= 512 {
            b.history.remove(0);
        }
        b.history.push((t, z));
        let (start, old) = b.history[0];
        let disturbed = t - start >= 1.5 && (z - old).abs() / (t - start) > self.options.baro_jump * 0.6;
        if disturbed || b.hold_until.is_some_and(|until| t < until) {
            b.hold_until = Some(match b.hold_until {
                Some(until) if t < until => {
                    if disturbed {
                        until.max(t + 10.)
                    } else {
                        until
                    }
                }
                _ => t + 20.,
            });
            self.evidence["baro"] = json!("disturbed");
            return;
        }
        if b.hold_until.is_some() || b.z.is_none() {
            if b.hold_until.take().is_some() {
                self.evidence["baro"] = json!("re-anchored");
            }
            b.z = Some(z);
            for p in &mut self.particles {
                p.offset = z - self.model.at(p).z;
            }
            return;
        }
        let dt = b.last_t.map_or(1., |last| (t - last).clamp(0.2, 5.));
        let temper = (0.3 * dt).min(1.);
        b.last_t = Some(t);
        b.z = Some(z);
        self.evidence["baro"] = json!("ok");
        for p in &mut self.particles {
            let at = self.model.at(p);
            let residual = z - (at.z + p.offset);
            let sigma = self.options.baro_sigma.hypot(self.model.levels[at.li][2].min(3.) * 0.5);
            p.weight *= (self.options.baro_outlier + gaussian(residual, sigma)).powf(temper);
            p.offset += 0.01 * dt * residual;
        }
        self.normalise("pressure");
    }

    pub(super) fn gps(&mut self, t: f64, event: &Event) {
        let (Some(x), Some(y)) = (event.x, event.y) else {
            return;
        };
        let acc = event.acc.filter(|a| *a > 0.).unwrap_or(30.);
        let open = self.options.gps_min_sigma.max(acc * 1.2);
        if !self.active {
            let near = self.model.near(x, y, None, (open * 2.).min(80.));
            if near.is_empty() {
                return;
            }
            self.start(&near);
            self.last_gps = Some(t);
            for p in &mut self.particles {
                p.weight *= floor_weight(self.model.edges[p.e].indoor, self.model.at(p).z, acc);
            }
            self.normalise("gps");
            return;
        }
        // A fix through the roof may be tens of metres off. Once the barometer
        // places us underground, weak fixes provide no evidence of a level.
        let below = acc >= 12.
            && self.baro.last_t.is_some()
            && self.particles.iter().filter(|p| self.model.at(p).z < -2.5).map(|p| p.weight).sum::<f64>() > 0.7;
        let sigma = if below { (2. * acc).max(40.) } else { open };
        let temper =
            self.last_gps.map_or(1., |last| ((t - last) / 8.).clamp(0.1, 1.)).min(if below { 0.15 } else { 1. });
        let outlier = if acc < 15. {
            0.01
        } else if acc < 50. {
            0.05
        } else {
            self.options.gps_outlier
        };
        self.last_gps = Some(t);
        let mut best = 0_f64;
        for p in &mut self.particles {
            let at = self.model.at(p);
            let g = gaussian((at.x - x).hypot(at.y - y), sigma);
            best = best.max(g);
            let floor = if below { 1. } else { floor_weight(self.model.edges[p.e].indoor, at.z, acc) };
            p.weight *= ((outlier + g) * floor).powf(temper);
        }
        self.gps_miss = if best < 0.01 && acc < 20. && !below { self.gps_miss + 1 } else { 0 };
        if self.gps_miss >= 3 {
            let near = self.model.near(x, y, None, (sigma * 2.).min(60.));
            if !near.is_empty() {
                let n = self.particles.len();
                let weight = self.particles.iter().map(|p| p.weight).sum::<f64>() / n as f64;
                for _ in 0..(n as f64 * 0.3).ceil() as usize {
                    let i = self.random.index(n);
                    self.spawn(i, &near);
                    let p = &mut self.particles[i];
                    p.weight = weight * floor_weight(self.model.edges[p.e].indoor, self.model.at(p).z, acc);
                }
                self.evidence["relocalised"] = json!("gps");
            }
            self.gps_miss = 0;
        }
        self.normalise("gps");
    }

    pub(super) fn landmark(&mut self, event: Event) {
        let candidates = event.candidates.unwrap_or_default();
        if candidates.is_empty() {
            return;
        }
        let k = event.strength.unwrap_or(0.8).clamp(0., 1.);
        let base = (1. - k) * (1. - k);
        let mut best = 0_f64;
        for p in &mut self.particles {
            let at = self.model.at(p);
            let mut likely = 0_f64;
            for c in &candidates {
                let level = if c.li.is_none_or(|li| li == at.li) { 1. } else { 0.02 };
                let f = gaussian((at.x - c.x).hypot(at.y - c.y), c.sigma.unwrap_or(10.));
                likely = likely.max(c.w.unwrap_or(1.) * level * f);
            }
            best = best.max(likely);
            p.weight *= base + k * likely;
        }
        if k >= 0.5 && (k >= 0.7 || best < 0.05) {
            let n = self.particles.len();
            let (fraction, weight) = if best < 0.05 { (0.3, 0.5) } else { (0.15, 0.2) };
            let count = fraction * n as f64;
            let each = weight / count * (base + k);
            let near: Vec<_> =
                candidates.iter().map(|c| self.model.near(c.x, c.y, c.li, c.sigma.unwrap_or(10.) * 1.5)).collect();
            for _ in 0..count as usize {
                let i = self.random.index(n);
                let places = &near[self.random.index(near.len())];
                if !places.is_empty() {
                    self.spawn(i, places);
                    self.particles[i].weight = each;
                }
            }
        }
        self.evidence["sign"] = json!({"strength":(k*100.).round()/100.,"candidates":candidates.len()});
        self.normalise("landmark");
    }

    /// A short-term drop in step likelihood re-seeds a fraction of guesses.
    pub(super) fn recover(&mut self, lik: f64) {
        let (slow, fast) = self.likelihood.unwrap_or((lik, lik));
        let slow = slow + 0.02 * (lik - slow);
        let fast = fast + 0.25 * (lik - fast);
        self.likelihood = Some((slow, fast));
        let fraction = (1. - fast / (slow * 0.9)).clamp(0., 0.3);
        let Some(last) = self.last.filter(|_| fraction > 0.05) else {
            return;
        };
        let same = self.model.near(last.x, last.y, Some(last.li), 35.);
        let any = self.model.near(last.x, last.y, None, 35.);
        let n = self.particles.len();
        let count = (fraction * n as f64) as usize;
        for _ in 0..count {
            let i = self.random.index(n);
            let r = self.random.next();
            self.spawn(
                i,
                if r < 0.6 && !same.is_empty() {
                    &same
                } else if r < 0.85 {
                    &any
                } else {
                    &[]
                },
            );
            self.particles[i].weight = lik / n as f64;
        }
        self.evidence["recovered"] = json!(count);
        self.likelihood = Some((slow, slow));
    }

    pub(super) fn normalise(&mut self, why: &str) {
        let mut sum = 0.;
        for p in &mut self.particles {
            p.weight = p.weight.max(0.);
            sum += p.weight;
        }
        if sum <= 1e-300 || !sum.is_finite() {
            let places = self.last.map(|at| self.model.near(at.x, at.y, None, 60.)).unwrap_or_default();
            self.start(&places);
            self.evidence["reset"] = json!(why);
            return;
        }
        let mut squares = 0.;
        for p in &mut self.particles {
            p.weight /= sum;
            squares += p.weight * p.weight;
        }
        self.ess = 1. / squares;
        if self.ess < self.particles.len() as f64 * self.options.resample_ess {
            self.resample();
        }
    }

    fn resample(&mut self) {
        let n = self.particles.len();
        let base = self.random.next() / n as f64;
        let mut j = 0;
        let mut cumulative = self.particles[0].weight;
        let mut next = Vec::<Particle>::with_capacity(n);
        for i in 0..n {
            let threshold = base + i as f64 / n as f64;
            while threshold > cumulative && j < n - 1 {
                j += 1;
                cumulative += self.particles[j].weight;
            }
            let mut p = self.particles[j];
            p.weight = 1. / n as f64;
            p.s = (p.s + (self.random.next() - 0.5) * 0.6).clamp(0., self.model.edges[p.e].len);
            next.push(p);
        }
        self.particles = next;
    }
}

fn floor_weight(indoor: bool, z: f64, acc: f64) -> f64 {
    if !indoor || acc >= 50. {
        1.
    } else if z.abs() < 2.5 {
        if acc < 15. {
            0.45
        } else {
            0.7
        }
    } else if acc < 15. {
        0.12
    } else {
        0.4
    }
}
