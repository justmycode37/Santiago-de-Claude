//! How the camera gets from one place to another: at once, straight, or in a flight that rises to see where it goes
//! (van Wijk and Nuij, "Smooth and efficient zooming and panning", 2003), and which of them suits the way.
use crate::camera::Camera;

/// How fast a flight is, screens a second along its path, and how high it rises.
const PACE: f64 = 1.4;
const CURVE: f64 = 1.42;
/// Seconds. Longer flights show towns nobody asked for: those jump.
const LONGEST: f64 = 2.5;
const SHORT: f64 = 0.34;
const REVEAL: f64 = 0.6;

/// What a host asks for.
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum How {
    AtOnce,
    /// Straight there, in so many seconds.
    Glide(f64),
    /// In a flight of so many seconds at most; 0: `LONGEST`. A longer one is flown faster.
    Fly(f64),
    /// As suits the way: straight if it is near, in a flight if it is further, at once if it is far.
    Suits,
    /// As `Suits`, but only if the middle of where it goes is not in the free part already.
    Reveals,
}

/// The path of a flight, s from 0 to `long`.
#[derive(Clone, Copy, Debug)]
pub struct Path {
    rho: f64,
    r0: f64,
    /// Points on the ground, at the first zoom; almost none: it only rises or sinks.
    way: f64,
    wide: f64,
    sinks: f64,
    long: f64,
}

impl Path {
    /// - `least`: the zoom it may not rise above
    pub fn new(from: &Camera, to: &Camera, least: f64) -> Self {
        let wide = from.size.max_element().max(1.);
        let end = wide / (to.zoom - from.zoom).exp2();
        let way = (to.middle - from.middle).length() * from.world();
        let highest = wide / (least.min(from.zoom).min(to.zoom) - from.zoom).exp2();
        let rho = if way > 1e-6 { CURVE.min((highest / way * 2.).sqrt()) } else { CURVE };
        if way <= 1e-6 {
            let long = (end / wide).ln().abs() / rho;
            return Self { rho, r0: 0., way: 0., wide, sinks: if end < wide { -1. } else { 1. }, long };
        }
        let r = |last: bool| {
            let (span, sign) = if last { (end, -1.) } else { (wide, 1.) };
            let b = (end * end - wide * wide + sign * rho.powi(4) * way * way) / (2. * span * rho * rho * way);
            -b.asinh()
        };
        let r0 = r(false);
        Self { rho, r0, way, wide, sinks: 0., long: (r(true) - r0) / rho }
    }

    /// Seconds it is flown in at the usual pace.
    pub fn seconds(&self) -> f64 {
        self.long / PACE
    }

    /// At a share of the path: the share of the way over the ground, and the steps of zoom from the first one.
    pub fn at(&self, share: f64) -> (f64, f64) {
        let s = share * self.long;
        if self.way <= 1e-6 {
            return (0., -(self.sinks * self.rho * s) / std::f64::consts::LN_2);
        }
        let r = self.r0 + self.rho * s;
        let over = self.wide * (self.r0.cosh() * r.tanh() - self.r0.sinh()) / (self.rho * self.rho) / self.way;
        (over, (r.cosh() / self.r0.cosh()).log2())
    }
}

/// What becomes of a request. Seconds; `None`: it stays as it is.
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Way {
    Stays,
    AtOnce,
    Glides(f64),
    Flies(f64),
}

/// - `least`: the furthest zoom there is. `is_moving`: it is on its way somewhere, so where things are seen now says nothing.
pub fn way(from: &Camera, to: &Camera, how: How, least: f64, is_moving: bool) -> Way {
    let reveals = how == How::Reveals;
    if reveals && !is_moving {
        let [low, high] = to.free(to.covered);
        let seen = from.see(&from.clip(), to.middle);
        if seen.is_some_and(|(p, _)| p.cmpge(low).all() && p.cmple(high).all()) {
            return Way::Stays;
        }
    }
    if is_same(from, to) {
        return Way::Stays;
    }
    let path = || Path::new(from, to, least).seconds();
    let (near, near_there, soonest) = match how {
        How::AtOnce => return Way::AtOnce,
        How::Glide(s) if s <= 0. => return Way::AtOnce,
        How::Glide(s) => return Way::Glides(s),
        How::Fly(most) => return Way::Flies(path().clamp(SHORT, if most > 0. { most.max(SHORT) } else { LONGEST })),
        How::Suits => (1., 1., SHORT),
        How::Reveals => (2., 3., REVEAL),
    };
    // How far it is, in the longer side of the free part.
    let [low, high] = to.free(to.covered);
    let screen = (high - low).max_element().max(to.size.min_element() * 0.22).max(1.);
    let far = (to.middle - from.middle).length() * from.world() / screen;
    let far_there = far * (to.zoom - from.zoom).exp2();
    if far <= near && far_there <= near_there {
        return Way::Glides(soonest);
    }
    let seconds = path();
    if seconds > LONGEST && (far > near || far_there > 6.) {
        return Way::AtOnce;
    }
    Way::Flies(seconds.clamp(soonest, LONGEST))
}

pub fn is_same(a: &Camera, b: &Camera) -> bool {
    let turn = (a.bearing - b.bearing + 180.).rem_euclid(360.) - 180.;
    (a.zoom - b.zoom).abs() < 1e-4
        && turn.abs() < 1e-3
        && (a.pitch - b.pitch).abs() < 1e-3
        && a.covered.iter().zip(b.covered).all(|(a, b)| (a - b).abs() < 0.2)
        && (a.middle - b.middle).length() * a.world().max(b.world()) < 1e-2
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::camera::mercator;
    use glam::DVec2;

    fn at(lon: f64, lat: f64, zoom: f64) -> Camera {
        let size = DVec2::new(400., 800.);
        Camera { middle: mercator(lon, lat), zoom, bearing: 0., pitch: 0., size, covered: [0.; 4] }
    }

    #[test]
    fn a_flight_begins_and_ends_where_it_should_and_rises_between() {
        for (from, to) in [
            (at(7.44, 46.95, 15.), at(8.54, 47.38, 14.)),
            (at(7.44, 46.95, 15.), at(7.45, 46.95, 17.)),
            (at(7.44, 46.95, 15.), at(7.44, 46.95, 12.)),
            (at(7.44, 46.95, 12.), at(7.44, 46.95, 15.)),
        ] {
            let p = Path::new(&from, &to, 6.);
            let ((a, za), (b, zb)) = (p.at(0.), p.at(1.));
            assert!(a.abs() < 1e-9 && za.abs() < 1e-9, "{a} {za}");
            assert!((zb - (to.zoom - from.zoom)).abs() < 1e-6, "{zb}");
            assert!(p.way == 0. || (b - 1.).abs() < 1e-6, "{b}");
            let highest = (0..=50).map(|i| from.zoom + p.at(f64::from(i) / 50.).1).fold(f64::MAX, f64::min);
            assert!(highest >= 6. - 0.1);
        }
        let far = Path::new(&at(7.44, 46.95, 15.), &at(8.54, 47.38, 15.), 6.);
        assert!(far.at(0.5).1 < -4., "over the country it is seen from above");
    }

    #[test]
    fn near_it_glides_further_it_flies_and_far_away_it_jumps() {
        let from = at(7.44, 46.95, 15.);
        let to = |lon, zoom| way(&from, &at(lon, 46.95, zoom), How::Suits, 6., false);
        assert_eq!(to(7.44, 15.), Way::Stays);
        assert_eq!(to(7.442, 15.), Way::Glides(SHORT));
        assert!(matches!(to(7.47, 15.), Way::Flies(s) if s > SHORT && s < LONGEST));
        assert_eq!(to(9.4, 16.), Way::AtOnce);
        // …unless a flight was asked for.
        assert_eq!(way(&from, &at(9.4, 46.95, 16.), How::Fly(3.), 6., false), Way::Flies(3.));
        assert_eq!(way(&from, &at(9.4, 46.95, 16.), How::Glide(0.), 6., false), Way::AtOnce);
    }

    #[test]
    fn what_is_seen_already_is_not_revealed_but_what_is_covered_is() {
        let from = at(7.44, 46.95, 15.);
        let mut to = at(7.443, 46.948, 15.);
        assert_eq!(way(&from, &to, How::Reveals, 6., false), Way::Stays);
        assert_eq!(way(&from, &to, How::Reveals, 6., true), Way::Glides(REVEAL));
        to.covered = [0., 0., 0., 420.];
        assert_eq!(way(&from, &to, How::Reveals, 6., false), Way::Glides(REVEAL));
    }
}
