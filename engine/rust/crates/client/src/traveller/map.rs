//! The map in their hand: the real camera goes along by what the rules say of the journey.
use super::phone::Phone;
use super::town::{self, apart, Spot};
use super::world::World;
use glam::DVec2;
use kante_map::{lon_lat, mercator, Camera, Tilt, Touch};
use serde_json::json;

const FRAMES: i64 = 4;
/// Once positions have come for so long (s) without a gap it is where they are.
const STEADY: i64 = 30;
/// Further in a quarter of a second than the fastest train goes is a leap (m).
const LEAP: f64 = 40.;
/// The screen, and what lies over it above and below (points).
const SIZE: DVec2 = DVec2::new(390., 844.);
const OVER: [f64; 2] = [100., 330.];
/// So far a fast train is ahead of its last position (points).
const LATE: f64 = 40.;

pub struct Map {
    touch: Touch,
    camera: Camera,
    was: Option<Spot>,
    /// How long there has been a position each time, with the same journey (s).
    steady: i64,
    /// The journey, and how far its clock is ahead: for a second after that was put elsewhere the last position is an old one.
    is: Option<(u32, i64)>,
}
impl Map {
    pub fn new() -> Self {
        let home = town::place(town::HOME);
        let mut camera = Camera {
            middle: mercator(home[1], home[0]),
            zoom: 15.,
            bearing: 0.,
            pitch: 0.,
            size: SIZE,
            covered: [0.; 4],
        };
        let mut touch = Touch::default();
        touch.cover(&mut camera, [0., OVER[0], 0., OVER[1]]);
        touch.set_tilt(Some(Tilt::default()));
        Self { touch, camera, was: None, steady: 0, is: None }
    }
    /// A second goes by.
    pub fn goes_on(&mut self, w: &mut World, phone: &Phone) {
        let told = phone.show["lead"].as_str().map_or_else(|| json!({"trip":null}).to_string(), str::to_string);
        assert!(self.touch.hear(&self.camera, &told), "{told}");
        let is = phone.trip.as_ref().map(|_| (phone.questions, w.clock() - w.now));
        let is_same = is.is_some() && std::mem::replace(&mut self.is, is) == is;
        let has = is_same && w.fixes.last().is_some_and(|f| w.now - f.0 < 3000);
        self.steady = if has { self.steady + 1 } else { 0 };
        for n in 0..FRAMES {
            self.touch.step(&mut self.camera, (w.now as f64 + 1000. * n as f64 / FRAMES as f64) / 1000.);
            let [lon, lat] = lon_lat(self.camera.middle);
            let at = town::spot([lat, lon]);
            let was = self.was.replace(at);
            let leap = was.map_or(0., |p| apart(p, at));
            if self.steady > STEADY && leap > LEAP {
                w.breaks(format!("the map leaps by {leap:.0} m"));
            }
        }
        if self.steady > STEADY && self.touch.is_following() {
            let me = town::place(w.me.at);
            let seen = self.camera.see(&self.camera.clip(), mercator(me[1], me[0])).map(|p| p.0);
            let free =
                |p: DVec2| (0. ..SIZE.x).contains(&p.x) && (OVER[0] - LATE..SIZE.y - OVER[1] + LATE).contains(&p.y);
            if !seen.is_some_and(free) {
                w.breaks(format!("the map goes along and they are not on it: {seen:.0?}"));
            }
        }
    }
}
