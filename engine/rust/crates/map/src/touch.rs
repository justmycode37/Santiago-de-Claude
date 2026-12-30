//! What fingers, a mouse and the app itself do to the camera: one way of moving for every platform. The host passes on
//! where fingers are and calls `step` before each frame.
use crate::camera::{mercator, Camera};
use glam::DVec2;
use std::f64::consts::TAU;

/// Points a finger may shake before it moves the map.
const SHAKE: f64 = 8.;
/// Seconds in which a tap is over, and in which a second one has to follow.
const TAP: f64 = 0.3;
/// Points the second tap may be away.
const TAP_NEAR: f64 = 40.;
/// Two fingers turn the map from so many degrees on, or so many points on the circle where they are close together. If
/// they have zoomed by `ZOOM_LOCK` before they turned by `LOCK_DEG`, they do not turn it at all.
const TWIST_DEG: f64 = 20.;
const TWIST_ARC: f64 = 25.;
const LOCK_DEG: f64 = 10.;
const ZOOM_LOCK: f64 = 0.35;
/// Points two fingers go up or down together before that tilts the map, and degrees a point.
const TILT_FROM: f64 = 10.;
const TILT: f64 = 0.4;
/// Nearer to the north than this it lies to the north.
const NORTH: f64 = 7.;
/// How fast a push dies away, a second; the slowest one there is, points a second.
const DRAG: f64 = 3.5;
const PUSH: f64 = 60.;
/// Seconds of a finger's way that its pace is taken from.
const PACE_OF: f64 = 0.08;
/// Steps of zoom a notch of a mouse wheel (100 points of the browser's).
const NOTCH: f64 = 0.45;
/// Two fingers sideways on a trackpad turn the map: degrees a point, so that half a turn is about one long swipe.
const SWIPE: f64 = 0.25;
/// Seconds after which a swipe is another one, the points it takes to tell what it is for, and how much clearer
/// than that another direction has to be before what is still running out counts as a new swipe.
const SWIPE_REST: f64 = 0.18;
const SWIPE_CLEAR: f64 = 4.;
const SWIPE_OTHER: f64 = 3.;

pub const LEAST_ZOOM: f64 = 6.;
pub const MOST_ZOOM: f64 = 20.;
pub const MOST_PITCH: f64 = 60.;

/// How the map lies: tilted from near, flat where it shows the country and there is nothing to look across.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Tilt {
    pub chosen: f64,
    /// The zoom from which on it is tilted as far as was chosen.
    pub from: f64,
}
impl Tilt {
    const FLAT: f64 = 11.5;
    const FULL: f64 = 14.;
    pub const USUAL: f64 = 45.;

    pub fn at(self, zoom: f64) -> f64 {
        let t = (1. + (zoom - self.from) / (Self::FULL - Self::FLAT)).clamp(0., 1.);
        self.chosen * t * t * (3. - 2. * t)
    }
    /// What fingers chose that left the map at `pitch`. `None`: they put it flat.
    fn left(pitch: f64, zoom: f64) -> Option<Self> {
        let usual = Self::default();
        let share = usual.at(zoom) / usual.chosen;
        (pitch > 5.).then(|| match share < 0.2 {
            true => usual,
            false => Self { chosen: (pitch / share).min(MOST_PITCH), ..usual },
        })
    }
}
impl Default for Tilt {
    fn default() -> Self {
        Self { chosen: Self::USUAL, from: Self::FULL }
    }
}

/// What is left to where something is meant to be, going away as on a spring that does not swing: whatever becomes of
/// the goal, it goes on from the place and at the pace it has.
#[derive(Clone, Copy, Debug, Default)]
struct Spring {
    left: f64,
    pace: f64,
}
impl Spring {
    /// - `takes`: seconds until nothing is seen of it any more, about
    fn step(&mut self, seconds: f64, takes: f64) {
        let stiff = TAU / takes.max(0.05);
        let a = self.pace + self.left * stiff;
        let e = (-stiff * seconds).exp();
        self.left = (self.left + a * seconds) * e;
        self.pace = (self.pace - a * stiff * seconds) * e;
    }
}

/// The camera on its way by itself.
#[derive(Clone, Debug)]
struct Glide {
    /// x, y, zoom, bearing of where it ends.
    to: [f64; 4],
    springs: [Spring; 4],
    takes: f64,
    /// A place that stays where it is on the screen: then x and y come from it.
    about: Option<(DVec2, DVec2)>,
}

struct Finger {
    id: i64,
    at: DVec2,
    /// The way of the last moments.
    way: Vec<(f64, DVec2)>,
}

#[derive(Clone, Copy, Debug)]
enum Doing {
    Nothing,
    /// One finger is down and has not moved. `again`: it is the second tap.
    Tap {
        at: DVec2,
        since: f64,
        again: bool,
    },
    Drag {
        place: DVec2,
    },
    /// One finger goes up and down after a tap: nearer and further.
    Slide {
        from: DVec2,
        place: DVec2,
        zoom: f64,
    },
    /// A mouse turns and tilts it.
    Turn {
        from: DVec2,
        bearing: f64,
        pitch: f64,
    },
    /// Two fingers, not yet known what for.
    Two {
        from: [DVec2; 2],
        since: f64,
    },
    Pinch {
        from: DVec2,
        place: DVec2,
        zoom: f64,
        twist: Twist,
    },
    Tilting {
        from: f64,
        pitch: f64,
    },
}

#[derive(Clone, Copy, Debug)]
enum Twist {
    /// `turned`: they have begun to, so zooming does not end it any more.
    Not {
        turned: bool,
    },
    Never,
    /// The bearing the map had, and the way between the fingers then.
    Turns {
        bearing: f64,
        from: DVec2,
    },
}

/// A wheel's or a trackpad's movement. One of them turns the map or zooms: a hand never moves quite straight.
#[derive(Clone, Copy, Debug, Default)]
struct Swipe {
    last: f64,
    way: DVec2,
    turns: Option<bool>,
}
impl Swipe {
    fn turns(&mut self, by: DVec2, now: f64) -> bool {
        let by = by.abs();
        if now - self.last > SWIPE_REST || now < self.last {
            (self.way, self.turns) = (DVec2::ZERO, None);
        }
        self.last = now;
        let other = match self.turns {
            Some(true) => by.y > SWIPE_OTHER * by.x && by.y > 2. * SWIPE_CLEAR,
            Some(false) => by.x > SWIPE_OTHER * by.y && by.x > 2. * SWIPE_CLEAR,
            None => false,
        };
        if other {
            (self.way, self.turns) = (DVec2::ZERO, None);
        }
        self.way += by;
        if self.turns.is_none() && self.way.x + self.way.y >= SWIPE_CLEAR {
            self.turns = Some(self.way.x > self.way.y);
        }
        self.turns.unwrap_or(by.x > by.y)
    }
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Event {
    Tap(DVec2),
    /// A finger, the mouse or the wheel moved the map: whoever leads the camera has to let go.
    Taken,
    /// It was put flat, or tilted.
    Tilted(bool),
}

pub struct Touch {
    fingers: Vec<Finger>,
    doing: Doing,
    glide: Option<Glide>,
    /// Points a second the ground goes on by itself.
    push: DVec2,
    /// How it lies now, and how it was chosen to: the app may lay it otherwise for a while. `None`: flat.
    tilt: Option<Tilt>,
    chosen: Option<Tilt>,
    pitch: Spring,
    swipe: Swipe,
    last_tap: Option<(DVec2, f64)>,
    last: Option<f64>,
    events: Vec<Event>,
    /// Reduce Motion: nothing glides.
    pub calm: bool,
    pub rotate: bool,
    /// The middle stays in here.
    bounds: [DVec2; 2],
}

impl Default for Touch {
    fn default() -> Self {
        Self {
            fingers: vec![],
            doing: Doing::Nothing,
            glide: None,
            push: DVec2::ZERO,
            tilt: None,
            chosen: None,
            pitch: Spring::default(),
            swipe: Swipe::default(),
            last_tap: None,
            last: None,
            events: vec![],
            calm: false,
            rotate: true,
            bounds: [mercator(4.5, 48.6), mercator(12.2, 44.9)],
        }
    }
}

/// Degrees from one direction to the other, -180…180.
fn between(a: DVec2, b: DVec2) -> f64 {
    a.perp_dot(b).atan2(a.dot(b)).to_degrees()
}
fn short(degrees: f64) -> f64 {
    (degrees + 180.).rem_euclid(360.) - 180.
}

impl Touch {
    /// Host commands, including an explicit pitch. A frame after a jump must
    /// not start undoing the command when the spring next runs.
    pub fn pose(&mut self, camera: &mut Camera, to: Camera, seconds: f64) {
        if !to.is_valid() || !seconds.is_finite() {
            return;
        }
        let pitch = to.pitch.clamp(0., MOST_PITCH);
        self.tilt = match self.chosen {
            Some(t) if (t.at(to.zoom) - pitch).abs() < 0.5 => Some(t),
            _ => (pitch > 0.).then_some(Tilt { chosen: pitch, from: to.zoom.min(Tilt::FULL) }),
        };
        if seconds <= 0. || self.calm {
            self.halt();
            self.pitch = Spring::default();
            *camera = Camera { pitch, zoom: to.zoom.clamp(self.least(camera), MOST_ZOOM), ..to };
            self.keep(camera);
        } else {
            self.go(camera, to.middle, to.zoom, to.bearing, seconds);
        }
    }

    pub fn events(&mut self) -> Vec<Event> {
        std::mem::take(&mut self.events)
    }
    pub fn is_tilted(&self) -> bool {
        self.tilt.is_some()
    }
    pub fn set_tilt(&mut self, tilt: Option<Tilt>) {
        if tilt.is_some() != self.chosen.is_some() {
            self.events.push(Event::Tilted(tilt.is_some()));
        }
        (self.tilt, self.chosen) = (tilt, tilt);
    }
    /// The pitch the map was chosen to have at a zoom.
    pub fn lies(&self, zoom: f64) -> f64 {
        self.chosen.map_or(0., |t| t.at(zoom))
    }

    fn finger(&mut self, id: i64) -> Option<&mut Finger> {
        self.fingers.iter_mut().find(|f| f.id == id)
    }
    fn two(&self) -> Option<[DVec2; 2]> {
        match &self.fingers[..] {
            [a, b, ..] => Some([a.at, b.at]),
            _ => None,
        }
    }

    /// Where the only finger lies that has not moved the map.
    pub fn resting(&self) -> Option<DVec2> {
        match self.doing {
            Doing::Tap { at, .. } if !self.fingers.is_empty() => Some(at),
            _ => None,
        }
    }

    /// A finger or a button goes down. - `turns`: with the button that turns the map
    pub fn down(&mut self, camera: &Camera, id: i64, at: DVec2, now: f64, turns: bool) {
        self.fingers.retain(|f| f.id != id);
        self.fingers.push(Finger { id, at, way: vec![(now, at)] });
        self.halt();
        if turns {
            self.doing = Doing::Turn { from: at, bearing: camera.bearing, pitch: camera.pitch };
            return;
        }
        self.begin(now);
        if let Doing::Tap { again, .. } = &mut self.doing {
            *again = self.last_tap.is_some_and(|(p, t)| now - t < TAP && p.distance(at) < TAP_NEAR);
        }
    }

    /// What the fingers that are down can do from here on.
    fn begin(&mut self, now: f64) {
        self.doing = match (self.two(), self.fingers.first()) {
            (Some(from), _) => Doing::Two { from, since: now },
            (None, Some(f)) => Doing::Tap { at: f.at, since: now, again: false },
            (None, None) => Doing::Nothing,
        };
    }

    pub fn moved(&mut self, camera: &mut Camera, id: i64, at: DVec2, now: f64) {
        let Some(f) = self.finger(id) else { return };
        f.at = at;
        f.way.push((now, at));
        f.way.retain(|(t, _)| now - t <= PACE_OF);
        let two = self.two();
        match self.doing {
            Doing::Tap { at: from, again, .. } if at.distance(from) > SHAKE => {
                self.events.push(Event::Taken);
                self.doing = match (again, camera.place(from), camera.place(at)) {
                    (true, Some(place), _) => Doing::Slide { from: at, place, zoom: camera.zoom },
                    // (from where it is now: the map does not leap by the points it did not follow)
                    (false, _, Some(place)) => Doing::Drag { place },
                    _ => Doing::Nothing,
                };
            }
            Doing::Two { from, .. } => {
                let Some(is) = two else { return };
                let went = [is[0] - from[0], is[1] - from[1]];
                let (was, now) = (from[1] - from[0], is[1] - is[0]);
                let is_tilt = went.iter().all(|w| w.y.abs() > TILT_FROM && w.y.abs() > 2. * w.x.abs())
                    && went[0].y.signum() == went[1].y.signum()
                    && was.y.abs() < was.x.abs() * 1.7;
                // One finger may move first: until the other has said something too, only a clear pinch counts.
                let is_pinch = (now.length() - was.length()).abs() > TILT_FROM * 1.2
                    || between(was, now).abs() > LOCK_DEG
                    || went.iter().all(|w| w.length() > TILT_FROM) && !is_tilt
                    || went.iter().any(|w| w.x.abs() > TILT_FROM * 1.5);
                if is_tilt {
                    self.doing = Doing::Tilting { from: (is[0].y + is[1].y) / 2., pitch: camera.pitch };
                    self.events.push(Event::Taken);
                } else if is_pinch {
                    if let Some(place) = camera.place((is[0] + is[1]) / 2.) {
                        let twist = if self.rotate { Twist::Not { turned: false } } else { Twist::Never };
                        self.doing = Doing::Pinch { from: now, place, zoom: camera.zoom, twist };
                        self.events.push(Event::Taken);
                    }
                }
            }
            _ => {}
        }
        self.follow(camera);
    }

    /// Lays the map as the fingers have it.
    fn follow(&mut self, camera: &mut Camera) {
        let Some(at) = self.fingers.first().map(|f| f.at) else { return };
        let (two, least) = (self.two(), self.least(camera));
        match &mut self.doing {
            Doing::Drag { place } => camera.hold(*place, at),
            Doing::Slide { from, place, zoom } => {
                camera.zoom = (*zoom + (at.y - from.y) / 100.).clamp(least, MOST_ZOOM);
                camera.hold(*place, *from);
            }
            Doing::Turn { from, bearing, pitch } => {
                camera.bearing = short(*bearing + (at.x - from.x) * 0.5);
                camera.pitch = (*pitch - (at.y - from.y) * TILT).clamp(0., MOST_PITCH);
            }
            Doing::Tilting { from, pitch } => {
                let Some([a, b]) = two else { return };
                camera.pitch = (*pitch - ((a.y + b.y) / 2. - *from) * TILT).clamp(0., MOST_PITCH);
            }
            Doing::Pinch { from, place, zoom, twist } => {
                let Some([a, b]) = two else { return };
                let is = b - a;
                if is.length() < 1. || from.length() < 1. {
                    return;
                }
                let step = (is.length() / from.length()).log2();
                camera.zoom = (*zoom + step).clamp(least, MOST_ZOOM);
                if let Twist::Not { turned } = twist {
                    let angle = between(*from, is).abs();
                    let need = (TWIST_ARC / (TAU / 2. * is.length()) * 360.).clamp(TWIST_DEG, 90.);
                    if angle >= need {
                        *twist = Twist::Turns { bearing: camera.bearing, from: is };
                    } else if angle >= LOCK_DEG {
                        *turned = true;
                    } else if !*turned && step.abs() >= ZOOM_LOCK {
                        *twist = Twist::Never;
                    }
                }
                if let Twist::Turns { bearing, from } = twist {
                    camera.bearing = short(*bearing - between(*from, is));
                }
                camera.hold(*place, (a + b) / 2.);
            }
            Doing::Nothing | Doing::Tap { .. } | Doing::Two { .. } => {}
        }
        self.keep(camera);
    }

    /// Further away than where the whole country is seen there is nothing: on a wide screen that is nearer.
    fn least(&self, camera: &Camera) -> f64 {
        let whole = camera.size / ((self.bounds[1] - self.bounds[0]) * crate::camera::WORLD);
        whole.min_element().log2().clamp(LEAST_ZOOM, 9.)
    }
    fn keep(&self, camera: &mut Camera) {
        camera.middle = camera.middle.clamp(self.bounds[0], self.bounds[1]);
    }

    pub fn up(&mut self, camera: &mut Camera, id: i64, now: f64) {
        let pace = self.finger(id).map_or(DVec2::ZERO, |f| match (f.way.first(), f.way.last()) {
            (Some((t0, a)), Some((t1, b))) if t1 > t0 && now - t1 < PACE_OF => (*b - *a) / (t1 - t0),
            _ => DVec2::ZERO,
        });
        let at = self.finger(id).map(|f| f.at);
        self.fingers.retain(|f| f.id != id);
        let was = std::mem::replace(&mut self.doing, Doing::Nothing);
        match was {
            Doing::Tap { at, since, again } if now - since < TAP => {
                if again {
                    self.last_tap = None;
                    self.tapped_twice(camera, at);
                } else {
                    self.last_tap = Some((at, now));
                    self.events.push(Event::Tap(at));
                }
            }
            Doing::Drag { .. } if pace.length() > PUSH && !self.calm => self.push = pace,
            Doing::Two { from, since, .. } if now - since < TAP => {
                // Two fingers tap: further away.
                self.zoom_about(camera, -1., (from[0] + from[1]) / 2., 0.4);
                self.fingers.clear();
            }
            Doing::Turn { from, .. } if at.is_none_or(|a| a.distance(from) < 2.) => {}
            Doing::Tilting { .. } | Doing::Turn { .. } => {
                self.set_tilt(Tilt::left(camera.pitch, camera.zoom));
                self.find_north(camera);
            }
            Doing::Pinch { .. } => self.find_north(camera),
            _ => {}
        }
        if !self.fingers.is_empty() {
            // The finger that is left goes on; it is no tap any more.
            self.doing = match camera.place(self.fingers[0].at) {
                Some(place) => Doing::Drag { place },
                None => Doing::Nothing,
            };
        }
    }

    /// The system took the fingers away.
    pub fn cancel(&mut self) {
        self.fingers.clear();
        self.doing = Doing::Nothing;
    }

    fn find_north(&mut self, camera: &Camera) {
        if camera.bearing != 0. && camera.bearing.abs() < NORTH {
            self.go(camera, camera.middle, camera.zoom, 0., 0.4);
        }
    }

    /// Twice: into 3D and out of it; from far away, where the map lies flat in 3D too, nearer.
    fn tapped_twice(&mut self, camera: &Camera, at: DVec2) {
        self.events.push(Event::Taken);
        if Tilt::default().at(camera.zoom) <= 1. {
            return self.zoom_about(camera, 1., at, 0.4);
        }
        let usual = Tilt::default();
        let is_flat = camera.pitch <= usual.chosen / 2.;
        self.set_tilt(is_flat.then(|| Tilt { from: camera.zoom.min(usual.from), ..usual }));
    }

    /// A wheel, or two fingers on a trackpad. - `by`: points as the browser has them, down is further away.
    /// `turns`: it is a trackpad's swipe, which sideways turns the map
    pub fn wheel(&mut self, camera: &Camera, at: DVec2, by: DVec2, turns: bool, now: f64) {
        if turns && self.swipe.turns(by, now) {
            if by.x != 0. {
                self.events.push(Event::Taken);
                let to = self.glide.as_ref().map_or(camera.bearing, |g| g.to[3]);
                self.go(camera, camera.middle, camera.zoom, short(to - by.x * SWIPE), 0.25);
            }
            return;
        }
        self.events.push(Event::Taken);
        self.zoom_about(camera, -(by.y / 100.).clamp(-3., 3.) * NOTCH, at, 0.25);
    }

    /// So many steps nearer, and what is at `at` stays there.
    pub fn zoom_about(&mut self, camera: &Camera, steps: f64, at: DVec2, takes: f64) {
        // (what is still on its way counts, or a fast wheel would lose steps)
        let on_the_way = self.glide.as_ref().filter(|g| g.about.is_some()).map(|g| g.to[2]);
        let zoom = (on_the_way.unwrap_or(camera.zoom) + steps).clamp(self.least(camera), MOST_ZOOM);
        let Some(place) = camera.place(at) else { return };
        self.go(camera, camera.middle, zoom, camera.bearing, takes);
        if let Some(g) = &mut self.glide {
            g.about = Some((place, at));
        }
    }

    /// Glides there, from where it is and at the pace it has.
    pub fn go(&mut self, camera: &Camera, middle: DVec2, zoom: f64, bearing: f64, takes: f64) {
        let zoom = zoom.clamp(self.least(camera), MOST_ZOOM);
        let middle = middle.clamp(self.bounds[0], self.bounds[1]);
        let is = [camera.middle.x, camera.middle.y, camera.zoom, camera.bearing];
        let to = [middle.x, middle.y, zoom, bearing];
        let paces = self.glide.as_ref().map_or([0.; 4], |g| g.springs.map(|s| s.pace));
        let mut springs = [Spring::default(); 4];
        for i in 0..4 {
            springs[i] = Spring { left: is[i] - to[i], pace: paces[i] };
        }
        springs[3].left = short(springs[3].left);
        self.push = DVec2::ZERO;
        self.glide = Some(Glide { to, springs, takes: if self.calm { 0. } else { takes }, about: None });
    }

    pub fn halt(&mut self) {
        (self.glide, self.push) = (None, DVec2::ZERO);
    }

    /// On to the next frame. - Returns: whether it moves by itself.
    pub fn step(&mut self, camera: &mut Camera, now: f64) -> bool {
        // (after a rest, and after a frame that took long, it goes on from where it was seen)
        let seconds = self.last.map_or(1. / 60., |t| (now - t).clamp(0., 1. / 30.));
        let mut moves = false;
        if self.push != DVec2::ZERO {
            // The ground under the middle of the picture goes with the push.
            let at = camera.centre();
            let share = (1. - (-DRAG * seconds).exp()) / DRAG;
            if let Some(place) = camera.place(at) {
                camera.hold(place, at + self.push * share);
            }
            self.push *= (-DRAG * seconds).exp();
            if self.push.length() < 8. {
                self.push = DVec2::ZERO;
            }
            self.keep(camera);
            moves = true;
        }
        if let Some(mut g) = self.glide.take() {
            g.springs.iter_mut().for_each(|s| match g.takes > 0. {
                true => s.step(seconds, g.takes),
                false => *s = Spring::default(),
            });
            let [x, y, zoom, bearing] = [0, 1, 2, 3].map(|i| g.to[i] + g.springs[i].left);
            (camera.zoom, camera.bearing) = (zoom, short(bearing));
            match g.about {
                Some((place, at)) => camera.hold(place, at),
                None => camera.middle = DVec2::new(x, y),
            }
            self.keep(camera);
            let left = DVec2::new(g.springs[0].left, g.springs[1].left).length() * camera.world();
            let is_there = (g.about.is_some() || left < 0.05)
                && g.springs[2].left.abs() < 0.0004
                && g.springs[3].left.abs() < 0.02;
            if is_there {
                (camera.zoom, camera.bearing) = (g.to[2], short(g.to[3]));
                if g.about.is_none() {
                    camera.middle = DVec2::new(g.to[0], g.to[1]);
                }
            } else {
                self.glide = Some(g);
                moves = true;
            }
        }
        if !matches!(self.doing, Doing::Tilting { .. } | Doing::Turn { .. }) {
            let lies = self.tilt.map_or(0., |t| t.at(camera.zoom));
            self.pitch.left = camera.pitch - lies;
            if self.pitch.left.abs() < 0.02 && self.pitch.pace.abs() < 0.1 || self.calm {
                (self.pitch, camera.pitch) = (Spring::default(), lies);
            } else {
                self.pitch.step(seconds, 0.45);
                camera.pitch = (lies + self.pitch.left).clamp(0., MOST_PITCH);
                moves = true;
            }
        } else {
            self.pitch = Spring::default();
        }
        // (the tilt has moved what the fingers hold)
        self.follow(camera);
        self.last = moves.then_some(now);
        moves
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn camera() -> Camera {
        Camera {
            middle: mercator(7.4474, 46.948),
            zoom: 15.,
            bearing: 0.,
            pitch: 0.,
            size: DVec2::new(390., 844.),
            covered: [0.; 4],
        }
    }
    fn at(x: f64, y: f64) -> DVec2 {
        DVec2::new(x, y)
    }
    fn rest(t: &mut Touch, c: &mut Camera, mut now: f64) -> f64 {
        while t.step(c, now) {
            now += 1. / 60.;
            assert!(now < 100., "it never comes to rest");
        }
        now
    }

    #[test]
    fn explicit_tilt_survives_the_next_frame_and_calm_jumps() {
        let (mut t, mut c) = (Touch::default(), camera());
        let to = Camera { pitch: 54., zoom: 13., ..c };
        t.pose(&mut c, to, 0.);
        assert!(!t.step(&mut c, 0.));
        assert_eq!(c, to);
        t.calm = true;
        let flat = Camera { pitch: 0., ..to };
        t.pose(&mut c, flat, 1.);
        assert_eq!(c, flat);
        assert!(!t.step(&mut c, 1.));
    }

    #[test]
    fn the_map_goes_with_the_finger_and_on_after_a_push() {
        let (mut t, mut c) = (Touch::default(), camera());
        t.down(&c, 1, at(200., 400.), 0., false);
        t.moved(&mut c, 1, at(210., 400.), 0.02);
        let place = c.place(at(210., 400.)).unwrap();
        t.moved(&mut c, 1, at(260., 430.), 0.04);
        assert!(c.place(at(260., 430.)).unwrap().distance(place) < 1e-9);
        t.moved(&mut c, 1, at(280., 430.), 0.05);
        let before = c.middle;
        t.up(&mut c, 1, 0.055);
        rest(&mut t, &mut c, 0.06);
        assert!(c.middle.x < before.x);
        // …but not if the finger rested before it went.
        t.down(&c, 1, at(200., 400.), 50., false);
        t.moved(&mut c, 1, at(260., 400.), 50.02);
        let before = c.middle;
        t.up(&mut c, 1, 50.3);
        rest(&mut t, &mut c, 50.3);
        assert_eq!(c.middle, before);
    }

    #[test]
    fn two_fingers_zoom_and_turn_only_when_meant() {
        let (mut t, mut c) = (Touch::default(), camera());
        let two = |t: &mut Touch, c: &mut Camera, half: f64, degrees: f64, now: f64| {
            let d = DVec2::from_angle(f64::to_radians(degrees)) * half;
            t.moved(c, 1, at(200., 400.) - d, now);
            t.moved(c, 2, at(200., 400.) + d, now);
        };
        t.down(&c, 1, at(140., 400.), 0., false);
        t.down(&c, 2, at(260., 400.), 0., false);
        let place = c.place(at(200., 400.)).unwrap();
        (0..=20).for_each(|i| two(&mut t, &mut c, 60. + f64::from(i) * 5., 0., 0.02 * f64::from(i)));
        assert!(c.zoom > 15.5 && c.zoom < 16.5, "{}", c.zoom);
        assert!(c.place(at(200., 400.)).unwrap().distance(place) * c.world() < 30.);
        // Zoomed first: a turn that comes after it is a shake of the hand.
        (0..=40).for_each(|i| two(&mut t, &mut c, 160., f64::from(i), 1. + 0.02 * f64::from(i)));
        assert_eq!(c.bearing, 0.);
        t.cancel();
        t.down(&c, 1, at(100., 400.), 5., false);
        t.down(&c, 2, at(300., 400.), 5., false);
        (0..=60).for_each(|i| two(&mut t, &mut c, 100., f64::from(i), 5. + 0.02 * f64::from(i)));
        assert!(c.bearing < -30. && c.bearing > -50., "{}", c.bearing);
    }

    #[test]
    fn two_fingers_up_tilt_it_and_it_stays_so() {
        let (mut t, mut c) = (Touch::default(), camera());
        t.down(&c, 1, at(140., 500.), 0., false);
        t.down(&c, 2, at(260., 500.), 0., false);
        for i in 0..=20 {
            let y = 500. - f64::from(i) * 5.;
            t.moved(&mut c, 1, at(140., y), 0.02 * f64::from(i));
            t.moved(&mut c, 2, at(260., y), 0.02 * f64::from(i));
        }
        let pitch = c.pitch;
        assert!(pitch > 25. && c.zoom == 15., "{c:?}");
        t.up(&mut c, 1, 0.5);
        t.up(&mut c, 2, 0.5);
        rest(&mut t, &mut c, 0.5);
        assert!((c.pitch - pitch).abs() < 0.1 && t.is_tilted());
    }

    #[test]
    fn two_taps_tilt_it_near_and_go_nearer_from_far() {
        let (mut t, mut c) = (Touch::default(), camera());
        let twice = |t: &mut Touch, c: &mut Camera, now: f64| {
            for d in [0., 0.15] {
                t.down(c, 1, at(100., 300.), now + d, false);
                t.up(c, 1, now + d + 0.05);
            }
            rest(t, c, now + 0.2)
        };
        let now = twice(&mut t, &mut c, 0.);
        assert_eq!((c.pitch, c.zoom), (45., 15.));
        assert!(t.events().contains(&Event::Tilted(true)));
        let now = twice(&mut t, &mut c, now + 1.);
        assert_eq!(c.pitch, 0.);
        c.zoom = 9.;
        let place = c.place(at(100., 300.)).unwrap();
        twice(&mut t, &mut c, now + 1.);
        assert_eq!((c.pitch, c.zoom), (0., 10.));
        assert!(c.place(at(100., 300.)).unwrap().distance(place) * c.world() < 0.1);
    }

    #[test]
    fn a_wheel_loses_no_step_and_holds_the_place() {
        let (mut t, mut c) = (Touch::default(), camera());
        let place = c.place(at(300., 200.)).unwrap();
        for i in 0..4 {
            t.wheel(&c, at(300., 200.), at(0., -100.), true, f64::from(i) / 60.);
            t.step(&mut c, f64::from(i) / 60.);
        }
        rest(&mut t, &mut c, 0.1);
        assert!((c.zoom - 15. - 4. * NOTCH).abs() < 1e-9);
        assert!(c.place(at(300., 200.)).unwrap().distance(place) * c.world() < 0.1);
    }

    #[test]
    fn it_turns_the_short_way_and_stays_in_the_country() {
        let (mut t, mut c) = (Touch::default(), camera());
        c.bearing = 170.;
        t.go(&c, mercator(80., 10.), 30., -170., 0.5);
        t.step(&mut c, 0.);
        assert!(c.bearing > 170. || c.bearing < -170.);
        rest(&mut t, &mut c, 1. / 60.);
        assert_eq!((c.bearing, c.zoom), (-170., MOST_ZOOM));
        assert!(c.middle.x < 0.54);
    }

    #[test]
    fn a_trackpad_turns_sideways_and_zooms_up_and_down_but_never_both() {
        let (mut t, mut c) = (Touch::default(), camera());
        let mut now = 1.;
        for _ in 0..20 {
            t.wheel(&c, at(200., 400.), at(10., 2.), true, now);
            now += 0.016;
            t.step(&mut c, now);
        }
        now = rest(&mut t, &mut c, now);
        assert!((c.bearing + 50.).abs() < 0.1 && c.zoom == 15., "{c:?}");
        now += 1.;
        for _ in 0..10 {
            t.wheel(&c, at(200., 400.), at(3., -20.), true, now);
            now += 0.016;
            t.step(&mut c, now);
        }
        rest(&mut t, &mut c, now);
        assert!((c.bearing + 50.).abs() < 0.1 && c.zoom > 15.5, "{c:?}");
        // A mouse's wheel only zooms, whatever its axis says.
        let bearing = c.bearing;
        t.wheel(&c, at(200., 400.), at(100., 0.), false, now + 5.);
        rest(&mut t, &mut c, now + 5.);
        assert_eq!(c.bearing, bearing);
    }

    #[test]
    fn it_lies_flat_over_the_country_and_keeps_the_tilt_that_was_chosen_near_by() {
        let usual = Tilt::default();
        assert_eq!([8., 11.5, 14., 18.].map(|z| usual.at(z)), [0., 0., 45., 45.]);
        let chosen = Tilt { chosen: 55., ..usual };
        assert!((Tilt::left(chosen.at(13.), 13.).unwrap().chosen - 55.).abs() < 1e-9);
        assert_eq!((Tilt::left(3., 16.), Tilt::left(30., 11.6)), (None, Some(usual)));
    }

    #[test]
    fn a_wide_screen_ends_nearer_and_every_move_keeps_to_the_country() {
        let (mut t, mut c) = (Touch::default(), camera());
        let to = Camera { zoom: 2., ..c };
        t.pose(&mut c, to, 0.);
        assert_eq!(c.zoom, LEAST_ZOOM);
        c.size = at(2560., 1440.);
        let to = Camera { zoom: 2., middle: mercator(30., 60.), ..c };
        t.pose(&mut c, to, 0.);
        assert!(c.zoom > 7. && c.middle.x == t.bounds[1].x && c.middle.y == t.bounds[0].y, "{c:?}");
    }

    #[test]
    fn what_was_chosen_outlives_how_the_app_lays_the_map() {
        let (mut t, mut c) = (Touch::default(), camera());
        t.set_tilt(Some(Tilt::default()));
        rest(&mut t, &mut c, 0.);
        let to = Camera { pitch: 60., ..c };
        t.pose(&mut c, to, 0.);
        assert_eq!((c.pitch, t.lies(15.)), (60., 45.));
        // A flight that ends as the map lies there does not make that its tilt from near.
        let far = Camera { zoom: 12.5, pitch: t.lies(12.5), ..c };
        t.pose(&mut c, far, 0.);
        c.zoom = 15.;
        rest(&mut t, &mut c, 1.);
        assert_eq!(c.pitch, 45.);
    }
}
