//! How deep a ride runs in a tunnel. The map's data says where one is, not how deep: it climbs no steeper than a railway
//! does, evenly from end to end, and goes down soon after a mouth.

/// Metres up for each metre along.
const GRADE: f64 = 0.04;
/// Metres it lies under its mouths, and under the ground at least; it is there so far behind a mouth.
const DEPTH: f64 = 12.;
const COVER: f64 = 8.;
const RAMP: f64 = 300.;

pub(super) struct Tunnel {
    along: Vec<f64>,
    /// How high it can be at most, climbing from its start and from its end.
    up: Vec<f64>,
    down: Vec<f64>,
    ends: [f64; 2],
    /// How far from each end counts as near a mouth: none at an end that is not known to be one.
    mouths: [bool; 2],
}
impl Tunnel {
    /// `ground`: at each place, metres; `None`: not known yet. `mouths`: whether it comes out at its start, and at its end.
    pub(super) fn new(along: Vec<f64>, ground: &[Option<f64>], mouths: [bool; 2]) -> Option<Self> {
        let climb = |last: &mut (f64, f64), at: f64, ground: Option<f64>| {
            *last = (at, ground.unwrap_or(f64::INFINITY).min(last.1 + GRADE * (at - last.0).abs()));
            Some(last.1)
        };
        let all = || along.iter().copied().zip(ground.iter().copied());
        let up: Vec<_> = all().scan((0., f64::INFINITY), |l, (s, g)| climb(l, s, g)).collect();
        let mut down: Vec<_> = all().rev().scan((0., f64::INFINITY), |l, (s, g)| climb(l, s, g)).collect();
        down.reverse();
        if !up.last()?.is_finite() {
            return None;
        }
        let (first, last) = (*ground.first()?, *ground.last()?);
        let mouths = [mouths[0] && first.is_some(), mouths[1] && last.is_some()];
        let end = |is_mouth: bool, ground: Option<f64>, else_: f64| ground.filter(|_| is_mouth).unwrap_or(else_);
        let ends = [end(mouths[0], first, down[0]), end(mouths[1], last, up[up.len() - 1])];
        Some(Self { along, up, down, ends, mouths })
    }
    /// Metres, in the measure of the ground it was made with. `ground`: over that place
    pub(super) fn at(&self, s: f64, ground: Option<f64>) -> f64 {
        let last = self.along.len() - 1;
        let (from, to) = (self.along[0], self.along[last]);
        let s = s.clamp(from, to);
        let i = self.along.partition_point(|&a| a < s).clamp(1, last.max(1)).min(last);
        let j = i.saturating_sub(1);
        let most = (self.up[j] + GRADE * (s - self.along[j])).min(self.down[i] + GRADE * (self.along[i] - s));
        let far = |is_mouth: bool, d: f64| if is_mouth { d } else { f64::INFINITY };
        let ramp = (far(self.mouths[0], s - from).min(far(self.mouths[1], to - s)) / RAMP).min(1.);
        let even = self.ends[0] + (self.ends[1] - self.ends[0]) * (s - from) / (to - from).max(1e-9);
        let z = even - ramp * ((even - most).max(0.) + DEPTH);
        ground.map_or(z, |g| z.min(g - ramp * COVER))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn under_a_mountain_it_goes_straight_through_and_under_a_town_just_below() {
        let along: Vec<f64> = (0..=100).map(|i| f64::from(i) * 100.).collect();
        let hill = |s: f64| 500. + 1500. * (s / 10_000. * std::f64::consts::PI).sin();
        let ground: Vec<_> = along.iter().map(|&s| Some(hill(s))).collect();
        let t = Tunnel::new(along.clone(), &ground, [true, true]).unwrap();
        assert!((t.at(0., Some(500.)) - 500.).abs() < 1e-6 && (t.at(1e4, Some(500.)) - 500.).abs() < 1e-6);
        assert!((t.at(5000., Some(2000.)) - 488.).abs() < 1e-6);

        let flat = vec![Some(400.); along.len()];
        let t = Tunnel::new(along.clone(), &flat, [true, false]).unwrap();
        assert!((t.at(150., Some(400.)) - 394.).abs() < 1e-6 && (t.at(1e4, Some(400.)) - 388.).abs() < 1e-6);
        // Under a valley in its way it stays in the ground.
        assert!(t.at(5000., Some(390.)) <= 382.);

        // Where the land is not known it goes by what is; where none is, nobody knows.
        let mut some = vec![None; along.len()];
        assert!(Tunnel::new(along.clone(), &some, [true, true]).is_none());
        some[0] = Some(400.);
        assert!((Tunnel::new(along, &some, [true, true]).unwrap().at(0., None) - 400.).abs() < 1e-6);
    }
}
