//! How deep a way runs in a tunnel. The map's data says where one is, not how deep: it goes evenly from end to end, climbs
//! no steeper than a railway does, and goes down soon after a mouth.

/// Metres up for each metre along.
const GRADE: f64 = 0.04;
/// Metres it lies under its mouths, and under the ground at least; it is there so far behind a mouth.
const DEPTH: f64 = 12.;
const COVER: f64 = 8.;
const RAMP: f64 = 300.;

/// What is known of the two ends of a tunnel, as far as a way has it.
#[derive(Clone, Copy, Debug, Default)]
pub struct Ends {
    /// It comes out there. None: the way only starts or ends in the tunnel.
    pub mouths: [bool; 2],
    /// How high the way is that leads on from a mouth, where that is not the ground: a bridge, or a cut before the rock.
    pub ways: [Option<f64>; 2],
    /// Metres behind a mouth that a host draws open: so far in it lies as it does at the mouth.
    pub open: f64,
}

/// `even`: how high it is if it goes evenly. `most`: how high it can be with that grade. `behind`: a mouth, metres.
/// `slope`: how much higher the ground may be taken to be, near a mouth that lies over it.
fn lie(even: f64, most: f64, behind: f64, ground: Option<f64>, slope: f64) -> f64 {
    let ramp = (behind / RAMP).clamp(0., 1.);
    let z = even - ramp * ((even - most).max(0.) + DEPTH);
    ground.map_or(z, |g| z.min(g - ramp * COVER + slope))
}

/// One whose rails' heights at a place are known from all of its mouths (`Net`).
pub(crate) fn inside(even: f64, behind: f64, ground: Option<f64>) -> f64 {
    // (the ground there may be below its mouths, as at a bridge's end. It goes down to that as anywhere else.)
    let slope = ground.map_or(0., |g| (1. - (behind / RAMP).clamp(0., 1.)) * (even - g).max(0.));
    lie(even, f64::INFINITY, behind, ground, slope)
}

pub struct Tunnel {
    along: Vec<f64>,
    /// How high it can be at most, climbing from its start and from its end.
    up: Vec<f64>,
    down: Vec<f64>,
    ends: [f64; 2],
    /// How far from each end counts as near a mouth: none at an end that is not known to be one.
    mouths: [bool; 2],
    ways: [Option<f64>; 2],
    open: f64,
}
impl Tunnel {
    /// `ground`: at each place, metres; `None`: not known yet. Nothing if it is known nowhere.
    pub fn new(along: Vec<f64>, ground: &[Option<f64>], ends: Ends) -> Option<Self> {
        let last = along.len().checked_sub(1).filter(|_| along.len() == ground.len())?;
        let ways = [0, 1].map(|k| ends.ways[k].filter(|_| ends.mouths[k]));
        let at = |i: usize| {
            let set = if i == 0 { ways[0] } else { None }.or(if i == last { ways[1] } else { None });
            set.or(ground[i])
        };
        let climb = |last: &mut (f64, f64), i: usize| {
            *last = (along[i], at(i).unwrap_or(f64::INFINITY).min(last.1 + GRADE * (along[i] - last.0).abs()));
            Some(last.1)
        };
        let up: Vec<_> = (0..=last).scan((0., f64::INFINITY), climb).collect();
        let mut down: Vec<_> = (0..=last).rev().scan((0., f64::INFINITY), climb).collect();
        down.reverse();
        if !up[last].is_finite() {
            return None;
        }
        let known = [at(0).filter(|_| ends.mouths[0]), at(last).filter(|_| ends.mouths[1])];
        let mouths = known.map(|k| k.is_some());
        let ends_at = [known[0].unwrap_or(down[0]), known[1].unwrap_or(up[last])];
        Some(Self { along, up, down, ends: ends_at, mouths, ways, open: ends.open.max(0.) })
    }
    /// Metres, in the measure of the ground it was made with. `ground`: over that place.
    pub fn at(&self, s: f64, ground: Option<f64>) -> f64 {
        let last = self.along.len() - 1;
        let (from, to) = (self.along[0], self.along[last]);
        let s = s.clamp(from, to);
        let i = self.along.partition_point(|&a| a < s).clamp(1, last.max(1)).min(last);
        let j = i.saturating_sub(1);
        let most = (self.up[j] + GRADE * (s - self.along[j])).min(self.down[i] + GRADE * (self.along[i] - s));
        let even = self.ends[0] + (self.ends[1] - self.ends[0]) * (s - from) / (to - from).max(1e-9);
        let far = |k: usize, d: f64| if self.mouths[k] { (d - self.open).max(0.) } else { f64::INFINITY };
        let behind = [far(0, s - from), far(1, to - s)];
        // Down from a bridge's end that is higher than the ground there it goes no steeper than elsewhere.
        let slope = |k: usize| {
            let over = self.ways[k].zip(ground).map_or(0., |(way, g)| (way - g).max(0.));
            (1. - (behind[k] / RAMP).clamp(0., 1.)) * over
        };
        lie(even, most, behind[0].min(behind[1]), ground, slope(0).max(slope(1)))
    }
}
