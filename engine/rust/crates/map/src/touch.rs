//! What fingers, a mouse and the app itself do to the camera: one way of moving for every platform. The host passes on
//! where fingers are and calls `step` before each frame.
use crate::camera::{mercator, Camera};
use crate::flight::{way, How, Path, Way};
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
/// Seconds after the last finger until the camera goes back to what it follows.
const BACK: f64 = 0.35;
/// Points from where it should be seen that are not worth a movement.
const THERE: f64 = 0.75;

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
    /// x, y, zoom and bearing of where it ends, and what is covered there: left, top, right, bottom.
    to: [f64; 8],
    springs: [Spring; 8],
    takes: f64,
    /// A place that stays where it is on the screen: then x and y come from it.
    about: Option<(DVec2, DVec2)>,
}

/// The camera in the air.
#[derive(Clone, Copy, Debug)]
struct Flight {
    from: Camera,
    to: Camera,
    path: Path,
    /// Seconds: how long it takes, and how long it has flown.
    takes: f64,
    gone: f64,
}

/// What the camera goes along with: a vehicle, or the user on the way.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Lead {
    pub place: DVec2,
    /// `None`: as they are. A zoom that fingers chose on the way stays.
    pub zoom: Option<f64>,
    pub bearing: Option<f64>,
    /// It is seen in the middle of what these leave free.
    pub covered: [f64; 4],
}
#[derive(Clone, Copy, Debug)]
struct Following {
    lead: Lead,
    takes: f64,
    /// The camera has not been told of it yet: fingers are on the map.
    is_due: bool,
    /// How much nearer than the lead asks for fingers have made it.
    nearer: f64,
}

/// A scene that is no map: it is looked at from every side and lies as a hand leaves it.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Free {
    pub zooms: [f64; 2],
    pub pitches: [f64; 2],
    /// One stands in it, and a finger turns one's head (`Touch::turned`).
    pub looks: bool,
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
    /// One finger turns the head of somebody who stands in the scene.
    Look {
        last: DVec2,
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

/// What a hand does to the map.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Hand {
    Drags,
    Zooms,
    Turns,
    Tilts,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Event {
    Tap(DVec2),
    /// A finger, the mouse or the wheel begins to move the map.
    Taken(Hand),
    /// It was put flat, or tilted.
    Tilted(bool),
    /// The camera begins to move, whoever moves it, and it has come to rest. Always one after the other.
    Starts,
    Rests,
    /// It followed something (`Touch::follow`), and a hand took it away: only dragging and turning do.
    Released,
}

pub struct Touch {
    fingers: Vec<Finger>,
    doing: Doing,
    /// The mouse turns it, and has said so.
    held: Option<Hand>,
    glide: Option<Glide>,
    flight: Option<Flight>,
    following: Option<Following>,
    /// Not before: when the camera goes back to what it follows.
    back: f64,
    /// The time of the last thing that happened.
    clock: f64,
    /// The events have said that it moves; it has been put elsewhere at once, which they have to say too.
    is_told: bool,
    has_jumped: bool,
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
    calm: bool,
    pub rotate: bool,
    /// The middle stays in here.
    pub(crate) bounds: [DVec2; 2],
    pub(crate) free: Option<Free>,
    /// Points the head was turned by since somebody last took them.
    pub(crate) turned: DVec2,
    /// How often a hand has come.
    pub(crate) hands: u32,
}

impl Default for Touch {
    fn default() -> Self {
        Self {
            fingers: vec![],
            doing: Doing::Nothing,
            held: None,
            glide: None,
            flight: None,
            following: None,
            back: 0.,
            clock: 0.,
            is_told: false,
            has_jumped: false,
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
            free: None,
            turned: DVec2::ZERO,
            hands: 0,
        }
    }
}

/// Where a finger on a free scene is taken to be: not so near the horizon that the ground under it is far away.
fn within(free: Option<Free>, camera: &Camera, at: DVec2) -> DVec2 {
    const LEAST: f64 = 6.;
    if free.is_none() {
        return at;
    }
    let up = (90. - LEAST - camera.pitch).to_radians().tan();
    at.with_y(at.y.max(camera.centre().y - camera.far() * up))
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
        if seconds.is_finite() {
            self.travel(camera, to, How::Glide(seconds));
        }
    }

    /// Where a view is that the app asks for (longitude, latitude, zoom, bearing, pitch). What is no number stays as it is, and on
    /// its way somewhere as it is there: a place that comes in the middle of it must not leave the map half as near.
    pub fn to(&self, camera: &Camera, view: [f64; 5], how: How) -> Camera {
        let ends = if how == How::AtOnce { *camera } else { self.ends(camera) };
        ends.with(view, |z| self.lies(z))
    }
    /// The camera once nothing moves it any more.
    fn ends(&self, camera: &Camera) -> Camera {
        let (size, pitch) = (camera.size, camera.pitch);
        if let Some(f) = &self.flight {
            return Camera { size, pitch, ..f.to };
        }
        let Some(Glide { to: [x, y, zoom, bearing, covered @ ..], about, .. }) = self.glide else { return *camera };
        let mut there = Camera { middle: DVec2::new(x, y), zoom, bearing, covered, size, pitch };
        if let Some((place, at)) = about {
            there.hold(place, at);
        }
        there
    }

    /// The app sends the camera somewhere: it ends whatever it did before. - Returns: how it goes there.
    pub fn travel(&mut self, camera: &mut Camera, to: Camera, how: How) -> Way {
        if !to.is_valid() || !to.covered.iter().all(|c| c.is_finite()) {
            return Way::Stays;
        }
        let least = self.least(camera);
        let to = Camera {
            middle: to.middle.clamp(self.bounds[0], self.bounds[1]),
            zoom: to.zoom.clamp(least, self.most()),
            bearing: short(to.bearing),
            pitch: to.pitch.clamp(0., MOST_PITCH),
            size: camera.size,
            ..to
        };
        self.following = None;
        self.let_loose();
        let mut goes = way(camera, &to, how, least, self.glide.is_some() || self.flight.is_some());
        if goes == Way::Stays {
            // (it may have been on its way to somewhere else)
            self.halt();
            return goes;
        }
        self.tilt = match self.chosen {
            Some(t) if (t.at(to.zoom) - to.pitch).abs() < 0.5 => Some(t),
            _ => (to.pitch > 0.).then_some(Tilt { chosen: to.pitch, from: to.zoom.min(Tilt::FULL) }),
        };
        if self.calm {
            goes = Way::AtOnce;
        }
        match goes {
            Way::Stays => {}
            Way::AtOnce => {
                self.halt();
                self.pitch = Spring::default();
                *camera = to;
                self.has_jumped = true;
            }
            Way::Glides(takes) => self.glide(camera, to, takes),
            Way::Flies(takes) => {
                self.halt();
                let path = Path::new(camera, &to, least);
                self.flight = Some(Flight { from: *camera, to, path, takes, gone: 0. });
            }
        }
        goes
    }

    /// The camera goes along with something: to be called again as it moves on. It waits while fingers are on the map.
    /// - `takes`: seconds until it is where it should be, about
    pub fn follow(&mut self, camera: &mut Camera, lead: Option<Lead>, takes: f64) {
        let is_sound =
            |l: &Lead| l.place.is_finite() && l.zoom.into_iter().chain(l.bearing).chain(l.covered).all(f64::is_finite);
        let Some(lead) = lead.filter(is_sound) else {
            if self.following.take().is_some() {
                self.halt();
            }
            return;
        };
        let is_theirs = matches!(self.doing, Doing::Drag { .. } | Doing::Turn { .. });
        if self.following.is_none() && is_theirs {
            // (a hand took the map just before the app could say what it follows)
            self.events.push(Event::Released);
            return;
        }
        let nearer = self.following.map_or(0., |f| f.nearer);
        self.following = Some(Following { lead, takes, is_due: true, nearer });
        self.go_along(camera);
    }
    pub fn is_following(&self) -> bool {
        self.following.is_some()
    }

    fn go_along(&mut self, camera: &mut Camera) {
        let Some(f) = &mut self.following else { return };
        if !f.is_due || !self.fingers.is_empty() || self.clock < self.back {
            return;
        }
        f.is_due = false;
        let Following { lead, takes, nearer, .. } = *f;
        let on_the_way = self.glide.as_ref().map(|g| (g.to[2], g.to[3]));
        let (zoom, bearing) = on_the_way.unwrap_or((camera.zoom, camera.bearing));
        let to = Camera {
            middle: lead.place,
            zoom: lead.zoom.map_or(zoom, |z| z + nearer),
            bearing: lead.bearing.unwrap_or(bearing),
            covered: lead.covered,
            ..*camera
        };
        let is_as_wanted = (to.zoom - camera.zoom).abs() < 0.02 && short(to.bearing - camera.bearing).abs() < 0.5;
        let seen = camera.see(&camera.clip(), lead.place);
        if is_as_wanted && self.glide.is_none() && seen.is_some_and(|(p, _)| p.distance(to.centre()) < THERE) {
            return;
        }
        if self.calm {
            self.halt();
            *camera = Camera { zoom: to.zoom.clamp(self.least(camera), self.most()), bearing: short(to.bearing), ..to };
            self.keep(camera);
            self.has_jumped = true;
        } else {
            self.flight = None;
            self.glide(camera, to, takes);
        }
    }
    /// The app moves the map now: fingers that did have to come down again.
    fn let_loose(&mut self) {
        if self.is_held() {
            (self.doing, self.held) = (Doing::Nothing, None);
        }
    }
    /// Fingers begin to move the map.
    fn taken(&mut self, hand: Hand) {
        self.events.push(Event::Taken(hand));
        if matches!(hand, Hand::Drags | Hand::Turns) && self.following.take().is_some() {
            self.events.push(Event::Released);
        }
    }
    /// They have let go of it: what it follows is gone back to a little later.
    fn let_go(&mut self, camera: &Camera, now: f64) {
        self.back = now + BACK;
        let zoom = self.glide.as_ref().map_or(camera.zoom, |g| g.to[2]);
        if let Some(f) = &mut self.following {
            f.is_due = true;
            f.nearer = f.lead.zoom.map_or(0., |z| zoom - z);
        }
    }

    /// What lies over the map at its edges has changed; what is on its way goes on.
    pub fn cover(&mut self, camera: &mut Camera, covered: [f64; 4]) {
        // (it is on its way there: the app has said so with where it goes)
        let ends = self.glide.as_ref().map(|g| [g.to[4], g.to[5], g.to[6], g.to[7]]);
        if ends.or(self.flight.map(|f| f.to.covered)) == Some(covered) {
            return;
        }
        camera.covered = covered;
        if let Some(g) = &mut self.glide {
            g.to[4..].copy_from_slice(&covered);
            g.springs[4..].fill(Spring::default());
        }
        if let Some(f) = &mut self.flight {
            (f.from.covered, f.to.covered) = (covered, covered);
        }
    }

    /// Something else covers the edges, and the picture stays where it is: another place is the middle now.
    pub fn recentre(&mut self, camera: &mut Camera, covered: [f64; 4]) {
        if self.glide.is_none() && self.flight.is_none() {
            *camera = camera.recentred(covered);
            self.keep(camera);
        }
    }

    /// Reduce Motion was switched on or off: what is on its way is there with the next frame.
    pub fn set_calm(&mut self, calm: bool) {
        self.calm = calm;
        if calm {
            self.push = DVec2::ZERO;
            if let Some(g) = &mut self.glide {
                g.takes = 0.;
            }
            if let Some(f) = &mut self.flight {
                f.takes = 0.;
            }
        }
    }

    /// Reduced motion is asked for: nothing glides on by itself.
    pub fn is_calm(&self) -> bool {
        self.calm
    }
    /// A hand has the map: it moves even while that hand is still.
    pub fn is_held(&self) -> bool {
        !matches!(self.doing, Doing::Nothing | Doing::Tap { .. } | Doing::Two { .. })
    }
    /// It moves, or a hand has it; also before the first frame of that. What was put elsewhere at once does not, though it glided before.
    pub fn is_moving(&self) -> bool {
        (self.is_told && !self.has_jumped) || self.glide.is_some() || self.flight.is_some()
    }

    pub fn events(&mut self) -> Vec<Event> {
        std::mem::take(&mut self.events)
    }
    pub fn is_tilted(&self) -> bool {
        self.tilt.is_some()
    }
    /// How it was chosen to lie; `None`: flat.
    pub fn chosen(&self) -> Option<Tilt> {
        self.chosen
    }
    /// The time at which it goes back to what it follows, if it waits for that.
    pub fn due(&self) -> Option<f64> {
        self.following.filter(|f| f.is_due && self.fingers.is_empty()).map(|_| self.back)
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
        self.clock = now;
        self.fingers.retain(|f| f.id != id);
        self.fingers.push(Finger { id, at, way: vec![(now, at)] });
        self.halt();
        self.hands += 1;
        if let Some(f) = &mut self.following {
            f.is_due = true;
        }
        if turns && !self.looks() {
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
        if self.looks() {
            match self.doing {
                Doing::Tap { at: from, .. } if at.distance(from) > SHAKE => {
                    self.taken(Hand::Turns);
                    self.doing = Doing::Look { last: at };
                }
                Doing::Look { last } => {
                    self.turned += at - last;
                    self.doing = Doing::Look { last: at };
                }
                _ => {}
            }
            return;
        }
        match self.doing {
            Doing::Tap { at: from, again, .. } if at.distance(from) > SHAKE => {
                self.taken(if again { Hand::Zooms } else { Hand::Drags });
                self.doing = match (again, self.under(camera, from), self.under(camera, at)) {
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
                    self.taken(Hand::Tilts);
                } else if is_pinch {
                    if let Some(place) = self.under(camera, (is[0] + is[1]) / 2.) {
                        let twist = if self.rotate { Twist::Not { turned: false } } else { Twist::Never };
                        self.doing = Doing::Pinch { from: now, place, zoom: camera.zoom, twist };
                        self.taken(Hand::Zooms);
                    }
                }
            }
            // (the button was only pressed until now)
            Doing::Turn { from, .. } if self.held.is_none() && at.distance(from) >= 2. => {
                self.held = Some(Hand::Turns);
                self.taken(Hand::Turns);
            }
            _ => {}
        }
        let did_turn = matches!(self.doing, Doing::Pinch { twist: Twist::Turns { .. }, .. });
        self.lay(camera);
        if !did_turn && matches!(self.doing, Doing::Pinch { twist: Twist::Turns { .. }, .. }) {
            self.taken(Hand::Turns);
        }
    }

    /// Lays the map as the fingers have it.
    fn lay(&mut self, camera: &mut Camera) {
        let Some(at) = self.fingers.first().map(|f| f.at) else { return };
        let (two, least, most) = (self.two(), self.least(camera), self.most());
        let [flat, steep] = self.free.map_or([0., MOST_PITCH], |f| f.pitches);
        let free = self.free;
        let hold = |camera: &mut Camera, place: DVec2, at: DVec2| camera.hold(place, within(free, camera, at));
        match &mut self.doing {
            Doing::Drag { place } => hold(camera, *place, at),
            Doing::Slide { from, place, zoom } => {
                camera.zoom = (*zoom + (at.y - from.y) / 100.).clamp(least, most);
                hold(camera, *place, *from);
            }
            Doing::Turn { from, bearing, pitch } => {
                camera.bearing = short(*bearing + (at.x - from.x) * 0.5);
                camera.pitch = (*pitch - (at.y - from.y) * TILT).clamp(flat, steep);
            }
            Doing::Tilting { from, pitch } => {
                let Some([a, b]) = two else { return };
                camera.pitch = (*pitch - ((a.y + b.y) / 2. - *from) * TILT).clamp(flat, steep);
            }
            Doing::Pinch { from, place, zoom, twist } => {
                let Some([a, b]) = two else { return };
                let is = b - a;
                if is.length() < 1. || from.length() < 1. {
                    return;
                }
                let step = (is.length() / from.length()).log2();
                camera.zoom = (*zoom + step).clamp(least, most);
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
                hold(camera, *place, (a + b) / 2.);
            }
            Doing::Nothing | Doing::Tap { .. } | Doing::Two { .. } | Doing::Look { .. } => {}
        }
        self.keep(camera);
    }

    /// Further away than where the whole country is seen there is nothing: on a wide screen that is nearer.
    fn least(&self, camera: &Camera) -> f64 {
        if let Some(free) = self.free {
            return free.zooms[0];
        }
        let whole = camera.size / ((self.bounds[1] - self.bounds[0]) * crate::camera::WORLD);
        whole.min_element().log2().clamp(LEAST_ZOOM, 9.)
    }
    fn most(&self) -> f64 {
        self.free.map_or(MOST_ZOOM, |f| f.zooms[1])
    }
    fn looks(&self) -> bool {
        self.free.is_some_and(|f| f.looks)
    }
    /// The place under a finger.
    fn under(&self, camera: &Camera, at: DVec2) -> Option<DVec2> {
        camera.place(within(self.free, camera, at))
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
        self.clock = now;
        self.held = None;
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
            Doing::Two { from, since, .. } if now - since < TAP && !self.looks() => {
                // Two fingers tap: further away.
                self.taken(Hand::Zooms);
                self.zoom_about(camera, -1., (from[0] + from[1]) / 2., 0.4);
                self.fingers.clear();
            }
            Doing::Turn { from, .. } if at.is_none_or(|a| a.distance(from) < 2.) => {}
            Doing::Tilting { .. } | Doing::Turn { .. } => {
                if self.free.is_none() {
                    self.set_tilt(Tilt::left(camera.pitch, camera.zoom));
                }
                self.find_north(camera);
            }
            Doing::Pinch { .. } => self.find_north(camera),
            _ => {}
        }
        if !self.fingers.is_empty() {
            // The finger that is left goes on; it is no tap any more.
            let at = self.fingers[0].at;
            self.doing = match self.under(camera, at) {
                _ if self.looks() => Doing::Look { last: at },
                Some(place) => Doing::Drag { place },
                None => Doing::Nothing,
            };
        } else {
            self.let_go(camera, now);
        }
    }

    /// The system took the fingers away.
    pub fn cancel(&mut self) {
        self.fingers.clear();
        self.held = None;
        self.doing = Doing::Nothing;
        self.back = self.clock + BACK;
    }

    fn find_north(&mut self, camera: &Camera) {
        if self.free.is_none() && camera.bearing != 0. && camera.bearing.abs() < NORTH {
            self.glide(camera, Camera { bearing: 0., ..*camera }, 0.4);
        }
    }

    /// Twice: into 3D and out of it; from far away, where the map lies flat in 3D too, nearer.
    fn tapped_twice(&mut self, camera: &Camera, at: DVec2) {
        if self.free.is_some() {
            if !self.looks() {
                self.taken(Hand::Zooms);
                self.zoom_about(camera, 1., at, 0.4);
            }
            return;
        }
        let is_far = Tilt::default().at(camera.zoom) <= 1.;
        self.taken(if is_far { Hand::Zooms } else { Hand::Tilts });
        if is_far {
            return self.zoom_about(camera, 1., at, 0.4);
        }
        let usual = Tilt::default();
        let is_flat = camera.pitch <= usual.chosen / 2.;
        self.set_tilt(is_flat.then(|| Tilt { from: camera.zoom.min(usual.from), ..usual }));
    }

    /// A wheel, or two fingers on a trackpad. - `by`: points as the browser has them, down is further away.
    /// `turns`: it is a trackpad's swipe, which sideways turns the map
    pub fn wheel(&mut self, camera: &Camera, at: DVec2, by: DVec2, turns: bool, now: f64) {
        self.clock = now;
        self.hands += 1;
        if self.looks() {
            return;
        }
        if turns && self.swipe.turns(by, now) {
            if by.x != 0. {
                self.taken(Hand::Turns);
                let to = self.glide.as_ref().map_or(camera.bearing, |g| g.to[3]);
                self.glide(camera, Camera { bearing: short(to - by.x * SWIPE), ..*camera }, 0.25);
            }
            return;
        }
        self.taken(Hand::Zooms);
        self.zoom_about(camera, -(by.y / 100.).clamp(-3., 3.) * NOTCH, at, 0.25);
        self.let_go(camera, now);
    }

    /// So many steps nearer, and what is at `at` stays there.
    pub fn zoom_about(&mut self, camera: &Camera, steps: f64, at: DVec2, takes: f64) {
        // (what is still on its way counts, or a fast wheel would lose steps)
        let on_the_way = self.glide.as_ref().filter(|g| g.about.is_some()).map(|g| g.to[2]);
        let zoom = (on_the_way.unwrap_or(camera.zoom) + steps).clamp(self.least(camera), self.most());
        let at = within(self.free, camera, at);
        let Some(place) = camera.place(at) else { return };
        self.glide(camera, Camera { zoom, ..*camera }, takes);
        if let Some(g) = &mut self.glide {
            g.about = Some((place, at));
        }
    }

    /// The app goes so many steps nearer. What it follows it goes on with, from there.
    pub fn zoom(&mut self, camera: &Camera, steps: f64, at: DVec2, takes: f64, now: f64) {
        self.let_loose();
        self.clock = now;
        self.hands += 1;
        if self.looks() {
            return;
        }
        self.zoom_about(camera, steps, at, takes);
        self.let_go(camera, now);
    }

    /// The app moves the map by points of the screen: what was at the middle is seen that far from it.
    pub fn pan(&mut self, camera: &mut Camera, by: DVec2, takes: f64) {
        self.following = None;
        self.let_loose();
        let mut to = *camera;
        let Some(place) = camera.place(camera.centre()) else { return };
        to.hold(place, camera.centre() + by);
        self.keep(&mut to);
        if takes > 0. && !self.calm {
            self.glide(camera, to, takes);
        } else {
            self.halt();
            *camera = to;
            self.has_jumped = true;
        }
    }

    /// Glides there, from where it is and at the pace it has. (It is tilted as `tilt` says.)
    fn glide(&mut self, camera: &Camera, to: Camera, takes: f64) {
        let zoom = to.zoom.clamp(self.least(camera), self.most());
        let middle = to.middle.clamp(self.bounds[0], self.bounds[1]);
        let numbers = |c: &Camera, m: DVec2, zoom: f64| {
            let [l, t, r, b] = c.covered;
            [m.x, m.y, zoom, c.bearing, l, t, r, b]
        };
        let (is, to) = (numbers(camera, camera.middle, camera.zoom), numbers(&to, middle, zoom));
        let paces = self.glide.as_ref().map_or([0.; 8], |g| g.springs.map(|s| s.pace));
        let mut springs = [Spring::default(); 8];
        for i in 0..8 {
            springs[i] = Spring { left: is[i] - to[i], pace: paces[i] };
        }
        springs[3].left = short(springs[3].left);
        (self.push, self.flight) = (DVec2::ZERO, None);
        self.glide = Some(Glide { to, springs, takes: if self.calm { 0. } else { takes }, about: None });
    }

    pub fn halt(&mut self) {
        (self.glide, self.flight, self.push) = (None, None, DVec2::ZERO);
    }

    /// On to the next frame. - Returns: whether it moves by itself.
    pub fn step(&mut self, camera: &mut Camera, now: f64) -> bool {
        // (after a rest, and after a frame that took long, it goes on from where it was seen)
        let seconds = self.last.map_or(1. / 60., |t| (now - t).clamp(0., 1. / 30.));
        let mut moves = false;
        self.clock = self.clock.max(now);
        self.go_along(camera);
        if let Some(mut f) = self.flight.take() {
            f.gone += seconds;
            if f.gone >= f.takes {
                *camera = Camera { size: camera.size, pitch: camera.pitch, ..f.to };
            } else {
                let t = f.gone / f.takes;
                let share = t * t * (3. - 2. * t);
                let (way, steps) = f.path.at(share);
                camera.middle = f.from.middle.lerp(f.to.middle, way);
                camera.zoom = f.from.zoom + steps;
                camera.bearing = short(f.from.bearing + short(f.to.bearing - f.from.bearing) * share);
                for i in 0..4 {
                    camera.covered[i] = f.from.covered[i] + (f.to.covered[i] - f.from.covered[i]) * share;
                }
                self.flight = Some(f);
                moves = true;
            }
            self.keep(camera);
        }
        if self.push != DVec2::ZERO {
            // The ground under the middle of the picture goes with the push.
            let at = camera.centre();
            let share = (1. - (-DRAG * seconds).exp()) / DRAG;
            if let Some(place) = camera.place(at) {
                camera.hold(place, within(self.free, camera, at + self.push * share));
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
            let is = |i: usize| g.to[i] + g.springs[i].left;
            let (x, y) = (is(0), is(1));
            (camera.zoom, camera.bearing) = (is(2), short(is(3)));
            camera.covered = [4, 5, 6, 7].map(is);
            match g.about {
                Some((place, at)) => camera.hold(place, at),
                None => camera.middle = DVec2::new(x, y),
            }
            self.keep(camera);
            let left = DVec2::new(g.springs[0].left, g.springs[1].left).length() * camera.world();
            let is_there = (g.about.is_some() || left < 0.05)
                && g.springs[2].left.abs() < 0.0004
                && g.springs[3].left.abs() < 0.02
                && g.springs[4..].iter().all(|s| s.left.abs() < 0.1);
            if is_there {
                (camera.zoom, camera.bearing) = (g.to[2], short(g.to[3]));
                camera.covered = [4, 5, 6, 7].map(|i| g.to[i]);
                if g.about.is_none() {
                    camera.middle = DVec2::new(g.to[0], g.to[1]);
                }
            } else {
                self.glide = Some(g);
                moves = true;
            }
        }
        if self.free.is_none() && !matches!(self.doing, Doing::Tilting { .. } | Doing::Turn { .. }) {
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
        self.lay(camera);
        self.last = moves.then_some(now);
        self.tell(moves || self.is_held());
        moves
    }

    fn tell(&mut self, moves: bool) {
        if std::mem::take(&mut self.has_jumped) && !self.is_told {
            self.events.push(Event::Starts);
            self.is_told = true;
        }
        if moves != self.is_told {
            self.events.push(if moves { Event::Starts } else { Event::Rests });
            self.is_told = moves;
        }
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
        t.set_calm(true);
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
        let to = Camera { middle: mercator(80., 10.), zoom: 30., bearing: -170., ..c };
        t.glide(&c, to, 0.5);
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

    fn told(t: &mut Touch) -> Vec<Event> {
        t.events().into_iter().filter(|e| !matches!(e, Event::Tilted(_))).collect()
    }
    fn dragged(t: &mut Touch, c: &mut Camera, now: f64) {
        t.down(c, 1, at(200., 400.), now, false);
        for i in 1..=5 {
            t.moved(c, 1, at(200. + 12. * f64::from(i), 400.), now + 0.02 * f64::from(i));
            t.step(c, now + 0.02 * f64::from(i));
        }
    }

    #[test]
    fn a_flight_arrives_and_says_once_that_it_moves_and_once_that_it_rests() {
        let (mut t, mut c) = (Touch::default(), camera());
        let to = Camera { middle: mercator(7.6, 46.95), zoom: 14., bearing: 20., covered: [0., 90., 0., 300.], ..c };
        assert!(matches!(t.travel(&mut c, to, How::Fly(0.)), Way::Flies(_)));
        // (who asks before the first frame must not take it for one at rest)
        assert!(t.is_moving());
        t.step(&mut c, 0.);
        assert_eq!(told(&mut t), [Event::Starts]);
        rest(&mut t, &mut c, 1. / 60.);
        assert!(!t.is_moving());
        assert_eq!(told(&mut t), [Event::Rests]);
        assert!(crate::flight::is_same(&c, &to), "{c:?}");
        // Put elsewhere on its way.
        assert!(matches!(t.travel(&mut c, Camera { bearing: 90., ..to }, How::Glide(1.)), Way::Glides(_)));
        t.step(&mut c, 9.);
        assert!(t.is_moving());
        t.travel(&mut c, to, How::AtOnce);
        assert!(!t.is_moving());
        rest(&mut t, &mut c, 10.);
        assert_eq!(told(&mut t), [Event::Starts, Event::Rests]);
        // At once: both, though nothing moves.
        let from = Camera { zoom: 16., ..c };
        t.travel(&mut c, from, How::AtOnce);
        assert!(!t.step(&mut c, 9.));
        assert_eq!(told(&mut t), [Event::Starts, Event::Rests]);
        // To where it is: nothing.
        t.travel(&mut c, from, How::Glide(1.));
        assert!(!t.step(&mut c, 10.));
        assert_eq!(told(&mut t), []);
    }

    #[test]
    fn a_place_that_comes_on_the_way_leaves_the_rest_as_it_was_to_be() {
        const AS_IT_IS: f64 = f64::NAN;
        let to = [7.6, 46.95, 16., 20., AS_IT_IS];
        for how in [How::Suits, How::Fly(0.), How::Glide(1.)] {
            let (mut t, mut c) = (Touch::default(), camera());
            let there = t.to(&c, to, how);
            t.travel(&mut c, there, how);
            // The phone finds out where it is again and again, long before the map is there.
            for n in 0..8 {
                for frame in 0..20 {
                    t.step(&mut c, f64::from(n * 20 + frame) / 60.);
                }
                let there = t.to(&c, [7.6 + f64::from(n) * 1e-6, 46.95, AS_IT_IS, AS_IT_IS, AS_IT_IS], how);
                t.travel(&mut c, there, how);
            }
            rest(&mut t, &mut c, 3.);
            assert_eq!((c.zoom, c.bearing), (16., 20.), "{how:?}");
        }
        // Nearer about a finger: the place under it stays there.
        let (mut t, mut c) = (Touch::default(), camera());
        let at = DVec2::new(100., 200.);
        let place = c.place(at).unwrap();
        t.zoom_about(&c, 1., at, 0.4);
        t.step(&mut c, 0.);
        let there = t.to(&c, [AS_IT_IS; 5], How::Suits);
        assert!((there.zoom, there.place(at).unwrap().distance(place) < 1e-9) == (16., true), "{there:?}");
        // At once: as it is now.
        assert_eq!(t.to(&c, [AS_IT_IS; 5], How::AtOnce).zoom, c.zoom);
    }

    #[test]
    fn what_covers_the_map_glides_with_it() {
        let (mut t, mut c) = (Touch::default(), camera());
        let place = c.middle;
        let to = Camera { covered: [0., 0., 0., 400.], ..c };
        t.travel(&mut c, to, How::Glide(0.4));
        let mut y = c.centre().y;
        let mut now = 0.;
        while t.step(&mut c, now) {
            let is = c.see(&c.clip(), place).unwrap().0.y;
            assert!(is <= y + 1e-6 && y - is < 60., "it goes up softly: {y} {is}");
            (y, now) = (is, now + 1. / 60.);
            // (the host says the same again, as its sheet stands)
            t.cover(&mut c, [0., 0., 0., 400.]);
        }
        assert_eq!((c.covered, c.middle), ([0., 0., 0., 400.], place));
    }

    #[test]
    fn less_motion_in_the_middle_of_a_flight_is_there_with_the_next_frame() {
        for how in [How::Fly(0.), How::Glide(2.)] {
            let (mut t, mut c) = (Touch::default(), camera());
            let to = Camera { middle: mercator(7.6, 46.95), zoom: 14., ..c };
            t.travel(&mut c, to, how);
            t.step(&mut c, 0.);
            t.set_calm(true);
            assert!(!t.step(&mut c, 0.02));
            assert!(crate::flight::is_same(&c, &to));
            assert_eq!(told(&mut t), [Event::Starts, Event::Rests]);
            t.travel(&mut c, camera(), How::Suits);
            assert!(crate::flight::is_same(&c, &camera()));
        }
    }

    #[test]
    fn a_finger_stops_a_flight_and_a_flight_takes_the_map_from_a_finger() {
        let (mut t, mut c) = (Touch::default(), camera());
        let to = Camera { middle: mercator(7.6, 46.95), ..c };
        t.travel(&mut c, to, How::Fly(0.));
        t.step(&mut c, 0.);
        t.down(&c, 1, at(200., 400.), 0.01, false);
        let there = c;
        assert!(!t.step(&mut c, 0.02));
        assert_eq!(c, there);
        for i in 1..=5 {
            t.moved(&mut c, 1, at(200. + 12. * f64::from(i), 400.), 0.02 * f64::from(i));
        }
        assert!(t.is_held());
        t.travel(&mut c, to, How::Fly(0.));
        t.moved(&mut c, 1, at(300., 400.), 0.2);
        rest(&mut t, &mut c, 0.2);
        assert!(crate::flight::is_same(&c, &to));
    }

    #[test]
    fn a_hand_that_drags_or_turns_ends_following_and_one_that_zooms_does_not() {
        let lead = |lon: f64| Lead {
            place: mercator(lon, 46.95),
            zoom: Some(16.),
            bearing: None,
            covered: [0., 0., 0., 300.],
        };
        let there = |c: &Camera, lon: f64| c.see(&c.clip(), mercator(lon, 46.95)).unwrap().0.distance(c.centre());
        let (mut t, mut c) = (Touch::default(), camera());
        t.follow(&mut c, Some(lead(7.45)), 0.5);
        let now = rest(&mut t, &mut c, 0.);
        assert!(there(&c, 7.45) < 1. && (c.zoom - 16.).abs() < 0.01 && c.covered[3] == 300.);
        // A pinch: it waits, goes back, and stays as near as the fingers have made it.
        t.down(&c, 1, at(140., 300.), now, false);
        t.down(&c, 2, at(240., 300.), now, false);
        for i in 1..=10 {
            let d = 5. * f64::from(i);
            t.moved(&mut c, 1, at(140. - d, 300.), now + 0.02 * f64::from(i));
            t.moved(&mut c, 2, at(240. + d, 300.), now + 0.02 * f64::from(i));
            t.follow(&mut c, Some(lead(7.451)), 0.5);
        }
        let zoom = c.zoom;
        assert!(zoom > 16.3 && t.is_following());
        t.up(&mut c, 1, now + 0.3);
        t.up(&mut c, 2, now + 0.3);
        t.step(&mut c, now + 0.31);
        assert!(there(&c, 7.451) > 10., "not at once");
        assert_eq!(t.due(), Some(now + 0.3 + BACK));
        let now = rest(&mut t, &mut c, now + 0.7);
        assert!(there(&c, 7.451) < 1. && (c.zoom - zoom).abs() < 0.01, "{c:?}");
        assert!(!t.events().contains(&Event::Released));
        dragged(&mut t, &mut c, now);
        assert!(!t.is_following());
        assert_eq!(t.events().iter().filter(|e| **e == Event::Released).count(), 1);
        t.up(&mut c, 1, now + 1.);
        // The mouse turns it, too.
        t.follow(&mut c, Some(lead(7.45)), 0.5);
        let now = rest(&mut t, &mut c, now + 2.);
        // (while a finger drags it, there is no going along at all)
        dragged(&mut t, &mut c, now);
        t.events();
        t.follow(&mut c, Some(lead(7.45)), 0.5);
        assert!(t.events().contains(&Event::Released) && !t.is_following());
        t.up(&mut c, 1, now + 1.);
        t.follow(&mut c, Some(lead(7.45)), 0.5);
        let now = rest(&mut t, &mut c, now + 2.);
        t.down(&c, 1, at(200., 400.), now, true);
        assert!(t.is_following(), "only pressed");
        t.moved(&mut c, 1, at(240., 400.), now + 0.1);
        assert!(!t.is_following() && t.events().contains(&Event::Released));
    }

    #[test]
    fn a_finger_that_holds_the_map_still_is_a_movement() {
        let (mut t, mut c) = (Touch::default(), camera());
        dragged(&mut t, &mut c, 0.);
        t.step(&mut c, 3.);
        assert_eq!(told(&mut t), [Event::Taken(Hand::Drags), Event::Starts]);
        t.up(&mut c, 1, 4.);
        t.step(&mut c, 4.);
        assert_eq!(told(&mut t), [Event::Rests]);
        // A tap is none.
        t.down(&c, 1, at(9., 9.), 5., false);
        t.step(&mut c, 5.);
        t.up(&mut c, 1, 5.1);
        t.step(&mut c, 5.1);
        assert_eq!(told(&mut t), [Event::Tap(at(9., 9.))]);
    }

    #[test]
    fn the_app_moves_the_map_by_points() {
        let (mut t, mut c) = (Touch::default(), camera());
        (c.bearing, c.pitch) = (40., 0.);
        let place = c.middle;
        t.pan(&mut c, at(50., -80.), 0.);
        let is = c.see(&c.clip(), place).unwrap().0 - c.centre();
        assert!((is - at(50., -80.)).length() < 0.01, "{is}");
    }
}
