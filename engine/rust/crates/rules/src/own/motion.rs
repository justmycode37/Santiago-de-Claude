//! How the vehicles of a kind speed up, brake (m/s²) and run (m/s), and how long they stand at a stop at least (s): what the engine reckons with (docs/live.md).
use serde::{Deserialize, Serialize};

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Copy, Debug, Default, PartialEq, Deserialize, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum Mode {
    Rail,
    Tram,
    Metro,
    Bus,
    OnDemand,
    Boat,
    Funicular,
    Cableway,
    Lift,
    Rack,
    #[default]
    #[serde(other)]
    Other,
}

impl Mode {
    /// Where it goes there are cars and bicycles too.
    pub fn is_in_traffic(self) -> bool {
        self.is_bus() || self == Self::Tram
    }
    pub fn is_bus(self) -> bool {
        matches!(self, Self::Bus | Self::OnDemand)
    }
    /// As the engine and the map count them.
    pub fn number(self) -> i32 {
        match self {
            Self::Other => 0,
            Self::Rail => 1,
            Self::Tram => 2,
            Self::Bus => 3,
            Self::Metro => 4,
            Self::Boat => 5,
            Self::Funicular => 6,
            Self::Cableway => 7,
            Self::Rack => 8,
            Self::Lift => 9,
            Self::OnDemand => 10,
        }
    }
}

/// How one moves on a hop: speeding up at `accel` to `cruise`, running at it, braking at `brake` into the stop; `len_m`: the hop's length on its way.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Copy, Debug, PartialEq, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct HopMotion {
    pub accel: f64,
    pub brake: f64,
    pub cruise: f64,
    pub len_m: f64,
}

pub struct Motion {
    pub accel: f64,
    pub brake: f64,
    pub fastest: f64,
    pub dwell: f64,
}

impl Motion {
    pub fn of(mode: Mode) -> Self {
        let (accel, brake, fastest, dwell) = match mode {
            Mode::Rail => (0.7, 0.7, 56.0, 25.0),
            Mode::Tram | Mode::Metro => (1.2, 1.2, 22.0, 15.0),
            Mode::Bus | Mode::OnDemand => (1.0, 1.1, 28.0, 12.0),
            Mode::Boat => (0.2, 0.3, 12.0, 60.0),
            _ => (0.5, 0.5, 14.0, 30.0),
        };
        Self { accel, brake, fastest, dwell }
    }

    /// Harder than this none of them speeds up or brakes for some seconds (m/s²): cars do at every light.
    pub fn hardest(&self) -> f64 {
        self.accel.max(self.brake) + 0.6
    }

    /// Over so many metres in so many seconds: as fast between the two stops as it takes.
    pub fn hop(&self, metres: f64, t: f64) -> Option<HopMotion> {
        if metres <= 1.0 || t <= 1.0 {
            return None;
        }
        // metres = v·t − v²/2·(1/a + 1/b)
        let k = (1.0 / self.accel + 1.0 / self.brake) / 2.0;
        let root = t * t - 4.0 * k * metres;
        let cruise = (t - root.max(0.0).sqrt()) / (2.0 * k);
        (root > 0.0 && cruise > 0.0).then_some(HopMotion {
            accel: self.accel,
            brake: self.brake,
            cruise,
            len_m: metres,
        })
    }
}

/// How far along its way (a share of its length) one is a share `f` of the time `t` into its hop; at an even pace where its motion is not known.
pub fn way_share(m: Option<HopMotion>, t: f64, f: f64) -> f64 {
    let f = if f > 0.0 { f.min(1.0) } else { 0.0 };
    let Some(m) = m.filter(|m| m.len_m > 0.0 && t > 0.0 && m.accel > 0.0 && m.brake > 0.0) else { return f };
    let (tau, t1, t3) = (f * t, m.cruise / m.accel, m.cruise / m.brake);
    let d = if tau < t1 {
        0.5 * m.accel * tau * tau
    } else if tau < t - t3 {
        0.5 * m.cruise * t1 + m.cruise * (tau - t1)
    } else {
        m.len_m - 0.5 * m.brake * (t - tau).powi(2)
    };
    (d / m.len_m).clamp(0.0, 1.0)
}

/// The share of a bell curve beyond x, twice over: `erfc`, which Rust's own numbers do not have.
pub fn erfc(x: f64) -> f64 {
    const ROOT_PI: f64 = 1.772_453_850_905_516;
    let (z, scale) = (x.abs(), (-x * x).exp());
    let beyond = if z < 2.0 {
        // a series whose parts all have the same sign
        let (mut part, mut sum, mut n) = (z, z, 1.0);
        while part > 1e-17 * sum {
            part *= 2.0 * z * z / (2.0 * n + 1.0);
            sum += part;
            n += 1.0;
        }
        1.0 - 2.0 / ROOT_PI * scale * sum
    } else {
        // a continued fraction, from its far end
        let under = (1..=60).rev().fold(z, |under, n| z + f64::from(n) / 2.0 / under);
        scale / under / ROOT_PI
    };
    if x < 0.0 {
        2.0 - beyond
    } else {
        beyond
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn beyond_a_bell_curve() {
        let known = [
            (0.0, 1.0),
            (0.5, 0.479_500_122_186_953_5),
            (1.0, 0.157_299_207_050_285_13),
            (2.0, 0.004_677_734_981_047_266),
            (3.0, 2.209_049_699_858_544e-5),
            (-1.0, 1.842_700_792_949_714_8),
        ];
        for (x, y) in known {
            assert!((erfc(x) / y - 1.0).abs() < 1e-12, "{x}: {}", erfc(x));
        }
        // (where the two ways of it meet)
        assert!((erfc(2.0 - 1e-9) - erfc(2.0)).abs() < 1e-10);
        assert_eq!((erfc(40.0), erfc(-40.0)), (0.0, 2.0));
    }

    #[test]
    fn it_takes_the_time_it_has() {
        let m = Motion::of(Mode::Tram).hop(500.0, 60.0);
        assert!(way_share(m, 60.0, 0.5) > 0.49 && way_share(m, 60.0, 0.5) < 0.51);
        assert_eq!((way_share(m, 60.0, 0.0), way_share(m, 60.0, 1.0)), (0.0, 1.0));
        assert_eq!(way_share(None, 60.0, 0.3), 0.3);
        assert!(Motion::of(Mode::Tram).hop(500.0, 10.0).is_none(), "faster than any");
    }
}
