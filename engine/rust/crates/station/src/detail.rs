//! How finely each piece of a station is drawn.

/// Metres from which on a piece is drawn at the middle level, at the far one, and not at all, on a phone held upright.
pub const REACH: [f64; 3] = [340., 1200., 4500.];
/// Points something of one metre is wide one metre away, on that phone.
pub const FOCAL: f64 = 1311.;
/// Triangles of all stations in view.
pub const MOST: usize = 120_000;

/// How much further all of it goes in a longer lens.
pub fn lens(focal: f64) -> f64 {
    (focal / FOCAL).min(1.5)
}

/// - `tight`: 1, or less where there are too many triangles. `now`: what it has: another one only when it is clearly due
pub fn level(away: f64, lens: f64, tight: f64, now: Option<usize>) -> Option<usize> {
    // (`was`: whether it is past that border now)
    let is_past = |border: f64, was: Option<bool>| {
        away > border * lens * was.map_or(1., |was| if was { 0.93 } else { 1.07 })
    };
    if is_past(REACH[2], now.map(|_| false)) {
        None
    } else if is_past(REACH[1] * tight, now.map(|l| l == 2)) {
        Some(2)
    } else {
        Some(usize::from(is_past(REACH[0] * tight, now.map(|l| l != 0))))
    }
}

/// How much nearer the finer levels have to end for all of it to be drawn in time.
/// - `pieces`: how far each in sight is, and its triangles at each level
pub fn tight(pieces: &[(f64, [usize; 3])], lens: f64, most: usize, now: f64) -> f64 {
    let sum = |t: f64| -> usize { pieces.iter().filter_map(|(away, n)| Some(n[level(*away, lens, t, None)?])).sum() };
    let mut t = now;
    while t > 0.05 && sum(t) > most {
        t *= 0.85;
    }
    while t < 1. && sum((t / 0.85).min(1.)) < most * 4 / 5 {
        t = (t / 0.85).min(1.);
    }
    t
}

/// A piece on its way from one level to another: the new one comes in as the old one goes, in patterns that fit together.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Fade {
    pub level: Option<usize>,
    pub before: Option<usize>,
    began: f64,
}
/// Seconds it takes.
pub const FADE: f64 = 0.25;
impl Fade {
    /// There from now on, without a change to be seen.
    pub fn at(level: Option<usize>) -> Self {
        Self { level, before: None, began: f64::NEG_INFINITY }
    }
    /// (A change under way is finished first.)
    pub fn go(&mut self, to: Option<usize>, now: f64) {
        if to != self.level && !self.is_moving(now) {
            *self = Self { level: to, before: self.level, began: now };
        }
    }
    pub fn is_moving(&self, now: f64) -> bool {
        now - self.began < FADE
    }
    pub fn share(&self, now: f64) -> f64 {
        ((now - self.began) / FADE).clamp(0., 1.)
    }
}
