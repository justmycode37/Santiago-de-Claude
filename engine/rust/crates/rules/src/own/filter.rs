//! Where the phone is along the way of the vehicle it is in, how fast that goes and how it changes: a Kalman filter along one line. A fix tells of the moment it was taken, which is up to some seconds ago when it comes; what is
//! asked for is now. A vehicle keeps on speeding up or braking for some seconds, and then rather goes on evenly.

/// For how long a vehicle speeds up or brakes at a time (s).
const LASTS: f64 = 6.0;
/// So long at most fixes that are elsewhere, and agree with each other, are not believed (s).
const DOUBTS: f64 = 70.0;

#[derive(Clone)]
pub struct Filter {
    /// Metres along the way, m/s and m/s², at `t` (s).
    pub s: f64,
    pub v: f64,
    pub a: f64,
    pub t: f64,
    /// The upper half of how they vary together: ss, sv, sa, vv, va, aa.
    p: [f64; 6],
    /// How much a vehicle speeds up or brakes as a rule (m/s²).
    pull: f64,
    /// The fixes left out that follow each other: far off, but agreeing (when, where).
    out: Vec<(f64, f64)>,
    /// Since when the fixes agree with it.
    since: f64,
}

/// What one begins with.
pub struct Start {
    pub s: f64,
    pub v: f64,
    pub t: f64,
    pub sigma: f64,
    pub speed_sigma: f64,
    pub pull: f64,
}

pub struct At {
    pub s: f64,
    pub v: f64,
}

#[derive(Clone, Copy, PartialEq)]
pub enum Taken {
    Yes,
    Late,
    Off,
    Anew,
}

/// How wrong a speed may be. (standing is known for sure)
fn speed_sigma(speed: f64, accuracy: Option<f64>) -> f64 {
    if speed < 0.4 {
        0.3
    } else {
        accuracy.unwrap_or(0.8).clamp(0.5, 3.0)
    }
}

impl Filter {
    pub fn new(b: Start) -> Self {
        let p = [b.sigma * b.sigma, 0.0, 0.0, b.speed_sigma * b.speed_sigma, 0.0, b.pull * b.pull / 4.0];
        Self { s: b.s, v: b.v, a: 0.0, t: b.t, p, pull: b.pull, out: vec![], since: b.t }
    }

    /// How sure the place is (m).
    pub fn sigma(&self) -> f64 {
        self.p[0].max(0.0).sqrt()
    }

    /// Where it is some time after the last fix: as it went on then.
    pub fn ahead(&self, now: f64) -> At {
        let (dt, a, v) = ((now - self.t).max(0.0), self.a, self.v);
        let e = (-dt / LASTS).exp();
        let v1 = v + a * LASTS * (1.0 - e);
        if v1 >= 0.0 || a >= 0.0 || v < 0.0 {
            return At { s: self.s + v * dt + a * LASTS * (dt - LASTS * (1.0 - e)), v: v1 };
        }
        // (one that brakes comes to a stand, and does not go back)
        let x = (v / (-a * LASTS)).min(0.999);
        let stop = -LASTS * (1.0 - x).ln();
        At { s: self.s + v * stop + a * LASTS * (stop - LASTS * (1.0 - (-stop / LASTS).exp())), v: 0.0 }
    }

    fn predict(&mut self, now: f64) {
        while self.t < now - 1e-6 {
            let dt = (now - self.t).min(0.5);
            let e = (-dt / LASTS).exp();
            let g = LASTS * (1.0 - e);
            let h = LASTS * (dt - g);
            let q = 2.0 * self.pull * self.pull / LASTS;
            let (v, a) = (self.v, self.a);
            (self.s, self.v, self.a) = (self.s + v * dt + a * h, v + a * g, a * e);
            let [ss, sv, sa, vv, va, aa] = self.p;
            // F = [1 dt h; 0 1 g; 0 0 e]
            let r0 = [ss + dt * sv + h * sa, sv + dt * vv + h * va, sa + dt * va + h * aa];
            let (r11, r12) = (vv + g * va, va + g * aa);
            self.p = [
                r0[0] + dt * r0[1] + h * r0[2] + q * dt.powi(5) / 20.0,
                r0[1] + g * r0[2] + q * dt.powi(4) / 8.0,
                e * r0[2] + q * dt.powi(3) / 6.0,
                r11 + g * r12 + q * dt.powi(3) / 3.0,
                e * r12 + q * dt * dt / 2.0,
                e * e * aa + q * dt,
            ];
            self.t += dt;
        }
    }

    fn measure_place(&mut self, z: f64, sigma: f64) {
        self.measure([self.p[0], self.p[1], self.p[2]], self.p[0], z - self.s, sigma);
    }

    fn measure_speed(&mut self, z: f64, accuracy: Option<f64>) {
        self.measure([self.p[1], self.p[3], self.p[4]], self.p[3], z - self.v, speed_sigma(z, accuracy));
    }

    /// One number that was measured: how it varies with all three and by itself, and by how much it is another one.
    fn measure(&mut self, row: [f64; 3], own: f64, d: f64, sigma: f64) {
        let w = own + sigma * sigma;
        let g = row.map(|x| x / w);
        self.s += g[0] * d;
        self.v += g[1] * d;
        self.a += g[2] * d;
        let p = self.p;
        self.p = [
            p[0] - g[0] * row[0],
            p[1] - g[0] * row[1],
            p[2] - g[0] * row[2],
            p[3] - g[1] * row[1],
            p[4] - g[1] * row[2],
            p[5] - g[2] * row[2],
        ];
    }

    fn not_back(&mut self) {
        if self.v < 0.0 {
            (self.v, self.a) = (0.0, self.a.max(0.0));
        }
    }

    /// A fix: its place along the way, and its speed where the phone gives one.
    pub fn take(&mut self, z: f64, accuracy: f64, speed: Option<f64>, speed_accuracy: Option<f64>, at: f64) -> Taken {
        if at <= self.t + 0.05 {
            return Taken::Late;
        }
        let sigma = (0.75 * accuracy).max(3.5);
        let mut next = self.clone();
        next.predict(at);
        // (the first ones after a tunnel are often far off: one alone moves nothing. Between houses they may be off for a minute and all agree: whoever was sure of the place for long goes on by the speed, which is right then)
        if (z - next.s).abs() > 3.0 * next.sigma().hypot(sigma) + 14.0 {
            self.out.retain(|&(t, s)| {
                at - t < 75.0 && (z - s - next.v * (at - t)).abs() < 3.0 * sigma + 20.0 + 6.0 * (at - t).min(12.0)
            });
            self.out.push((at, z));
            let least = if speed.is_none() { 8.0 } else { ((self.t - self.since) / 3.0).max(6.0).min(DOUBTS) };
            let first = self.out[0];
            if self.out.len() < 3 || at - first.0 < least - 4.0 {
                if let Some(v) = speed {
                    self.go(v, speed_accuracy, at);
                }
                return Taken::Off;
            }
            let v = speed.unwrap_or_else(|| ((z - first.1) / (at - first.0).max(1.0)).max(0.0));
            *self = Self::new(Start { s: z, v, t: at, sigma, speed_sigma: 2.0, pull: self.pull });
            return Taken::Anew;
        }
        next.out.clear();
        next.measure_place(z, sigma);
        if let Some(v) = speed.filter(|v| *v >= 0.0) {
            next.measure_speed(v, speed_accuracy);
        }
        next.not_back();
        *self = next;
        Taken::Yes
    }

    /// A fix whose place is of no use: how fast they go it still says.
    pub fn go(&mut self, speed: f64, accuracy: Option<f64>, at: f64) {
        if at <= self.t + 0.05 || speed < 0.0 {
            return;
        }
        self.predict(at);
        self.measure_speed(speed, accuracy);
        self.not_back();
    }

    /// The way before it has become so much longer.
    pub fn shift(&mut self, d: f64) {
        self.out.iter_mut().for_each(|o| o.1 += d);
        self.s += d;
    }
}
