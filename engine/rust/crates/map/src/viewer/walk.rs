//! What of a station by itself is looked at, and how one goes through it: all of it, a floor or a step of the way; the walk that
//! plays by itself, seen from above or at the height of one's eyes; and where the phone says one is.
use super::eye::{ease, wrap, Aim, View};
use super::trip::{Fix, Point, Role, Vehicle};
use super::{Act, Scene, AHEAD, EYES, LIFT, NEVER};
use crate::Camera;
use glam::{DVec2, DVec3};
use kante_station::architecture::viewer::camera::{Cut as Above, CutPiece};
use kante_station::architecture::viewer::walk::{seek, Look, Path, Piece, FRAME};
use kante_ways::follow::{self, Follow, Hint, Snap};
use serde_json::{json, Value};

/// Seconds that the camera flies.
const FLIGHT: f64 = 0.65;
/// And that a step is shown where nothing is to move by itself.
const STILL: f64 = 3.5;
/// The camera behind the one who walks: metres, and radians down.
const CHASE: f64 = 80.;
const CHASE_DOWN: f64 = 56. * std::f64::consts::PI / 180.;
/// Metres round the way in which what is over it is taken away, and while it plays.
const RADIUS: f64 = 14.;
const RADIUS_PLAY: f64 = 30.;

/// What is shown, and what stands there.
#[derive(Clone, Copy)]
pub struct Here<'a> {
    pub scene: &'a Scene,
    pub trains: &'a [Vehicle],
}
/// What to look at once another station, way or height is there.
#[derive(Clone, PartialEq, Debug)]
pub enum Goal {
    Whole,
    Station,
    Floor(f64),
    Train(Vec<i32>),
    /// Where the traveller is, from so many metres.
    You(Option<f64>),
}
/// Where the traveller was, and what they looked at.
#[derive(Clone, Copy, Default)]
pub struct Spot {
    step: Option<usize>,
    floor: Option<f64>,
    at: Option<[f64; 3]>,
    /// Metres along the way, while it plays.
    along: Option<f64>,
    at_end: bool,
    playing: bool,
    following: bool,
    moved: bool,
    view: View,
}
struct Flight {
    from: View,
    to: View,
    start: f64,
}
/// What is over the way is not drawn.
#[derive(Default)]
pub struct Cut {
    points: Vec<DVec3>,
    radius: f64,
    /// The height over which nothing at all is drawn.
    pub top: f64,
    pub is_stale: bool,
}
impl Cut {
    pub fn pieces(&self, scene: &Scene) -> Vec<CutPiece> {
        Above {
            points: self.points.iter().map(|p| p.to_array()).collect(),
            ceilings: scene.head.floors.iter().map(|f| f.z * scene.stretch - 0.4).collect(),
            way: LIFT,
            radius: self.radius,
            limit: None,
        }
        .pieces()
    }
}
/// Where the phone says one is, held against the way.
#[derive(Default)]
pub struct You {
    /// In the scene; none where one is not in the station.
    pub at: Option<DVec3>,
    pub heading: Option<f64>,
    pub accuracy: f64,
    /// Metres to the station.
    away: Option<f64>,
    level: Option<f64>,
    on_way: bool,
    step: Option<usize>,
    along: Option<f64>,
    last: Option<Snap>,
    candidate: i64,
    seen: u32,
}
impl You {
    pub fn tell(&self) -> Value {
        json!({
            "visible": self.at.is_some(),
            "away": self.away,
            "accuracy": self.accuracy,
            "onWay": self.on_way,
            "step": self.step,
            "level": self.level,
            "along": self.along,
        })
    }
}
/// The way as it plays: a few moments a second.
#[derive(Default)]
struct Play {
    pieces: Vec<Piece>,
    frames: Vec<[f64; FRAME]>,
}
struct Pose {
    at: Point,
    height: f64,
    step: usize,
    along: f64,
    /// The way one goes, in the scene; none in a lift.
    ahead: Option<DVec3>,
    look: DVec3,
}
impl Play {
    fn length(&self) -> f64 {
        self.pieces.last().map_or(0., |p| p.end)
    }
    fn piece(&self, step: usize) -> Option<&Piece> {
        self.pieces.iter().find(|p| p.step == step)
    }
    fn pose(&self, t: f64) -> Option<Pose> {
        let piece = self.pieces.iter().find(|p| t < p.end).or(self.pieces.last()).filter(|p| p.count > 1)?;
        let at = ((t - piece.start) / (piece.end - piece.start)).clamp(0., 1.) * (piece.count - 1) as f64;
        let j = (at as usize).min(piece.count - 2);
        let (a, b, k) = (self.frames[piece.first + j], self.frames[piece.first + j + 1], at - j as f64);
        let v: [f64; FRAME] = std::array::from_fn(|i| a[i] + (b[i] - a[i]) * k);
        Some(Pose {
            at: [v[0], v[1]],
            height: v[3],
            step: piece.step,
            along: v[4],
            ahead: (!piece.ride && v[5].hypot(v[6]) >= 0.01).then(|| DVec3::new(v[5], 0., -v[6])),
            look: DVec3::new(v[7], v[8], v[9]),
        })
    }
}

#[derive(Default)]
pub struct Walk {
    /// One stands in the station, and whether that is asked for.
    eye: bool,
    pub wants_eye: bool,
    pub step: Option<usize>,
    floor: Option<f64>,
    /// The coaches of the train that are looked at, or none of them: all of it.
    coaches: Option<Vec<i32>>,
    /// All of the station is looked at, not only the way.
    pub all: bool,
    pub goal: Option<Goal>,
    /// It is to be framed anew once it is there.
    pub reframes: bool,
    /// The traveller moved the camera away from what was shown.
    pub moved: bool,

    pub view: View,
    flight: Option<Flight>,
    /// The camera goes where this says, whatever a hand did to it.
    pub leads: bool,
    /// As the last frame had it, with what covers it.
    camera: Option<Camera>,
    /// The hands that have touched it.
    hands: u32,
    pub cut: Cut,

    play: Play,
    pub playing: bool,
    t: f64,
    /// The step is to be shown though it is not another one.
    cues: bool,
    /// When the next step comes, where nothing is to move by itself.
    next: Option<f64>,
    pub walker: Option<DVec3>,
    pub heading: DVec3,
    along: Option<f64>,
    /// The step one rides in a lift, and the level it is at.
    pub lift: Option<(usize, f64)>,
    /// How the lift is turned.
    pub car: f64,

    pub fix: Option<Fix>,
    pub you: You,
    pub following: bool,

    now: f64,
    calm: bool,
    /// When it was shown first, when it was touched last, and when one last said oneself what is to be seen.
    shown: Option<f64>,
    touched: Option<f64>,
    chosen: Option<f64>,
    /// What is written there is to change.
    pub says_more: bool,
}

/// The side a way is best seen from: across it.
fn across(points: &[DVec3]) -> Option<f64> {
    let d = *points.last()? - *points.first()?;
    (d.x.hypot(d.z) > 2.).then(|| d.x.atan2(d.z).to_degrees() + 90.)
}
fn off(p: DVec2, [a, b]: [Point; 2]) -> f64 {
    let (a, b) = (DVec2::from(a), DVec2::from(b));
    let k = ((p - a).dot(b - a) / (b - a).length_squared().max(1e-9)).clamp(0., 1.);
    p.distance(a.lerp(b, k))
}

/// The view turns to something without delay.
fn at_once(to: DVec3) -> Look {
    Look { from: None, dt: None, to: Some(to.to_array()), axis: None }
}

impl Walk {
    pub fn begin(&mut self, now: f64, calm: bool, camera: &Camera) {
        (self.now, self.calm, self.camera) = (now, calm, Some(*camera));
    }
    pub fn is_playing(&self) -> bool {
        self.playing || self.next.is_some()
    }
    /// It goes on moving by itself.
    pub fn moves(&self) -> bool {
        self.flight.is_some() || self.playing
    }
    pub fn flies(&self) -> bool {
        self.flight.is_some()
    }
    pub fn due(&self) -> Option<f64> {
        self.next
    }
    /// The floor that is shown.
    pub fn floor(&self) -> Option<f64> {
        self.floor.filter(|_| self.step.is_none())
    }
    pub fn coaches(&self) -> Option<&[i32]> {
        self.coaches.as_deref()
    }
    /// The same while one goes or stands on it.
    pub fn metres(&self) -> Option<f64> {
        (self.playing || self.eye).then(|| self.play.pose(self.t)).flatten().map(|p| p.along)
    }
    /// Metres one has come on the way.
    pub fn along(&self) -> Option<f64> {
        self.along
    }
    /// Nothing is to stand between the eye and what is shown.
    pub fn is_close(&self) -> bool {
        !self.eye && (self.step.is_some() || self.playing || self.following)
    }
    /// And over that height nothing does.
    pub fn clear(&self, scene: &Scene) -> f64 {
        let step =
            self.step.filter(|_| !self.following).and_then(|i| Some((scene.trip()?, scene.trip()?.steps.get(i)?)));
        let highest =
            step.map(|(t, s)| t.points[s.from..=s.to].iter().map(|p| scene.on(*p, LIFT).y).fold(f64::MIN, f64::max));
        highest.unwrap_or(f64::MIN).max(self.view.target.y) + 1.5
    }
    /// Somebody on the step that is shown.
    pub fn rider(&self) -> Option<DVec3> {
        if self.playing {
            return self.walker;
        }
        self.you.at.filter(|_| self.you.on_way && self.you.step == self.step)
    }

    // ---------- What is looked at ----------

    /// Only that is looked at from here on.
    fn look(&mut self, step: Option<usize>, floor: Option<f64>) {
        (self.step, self.floor, self.coaches, self.all, self.says_more) = (step, floor, None, false, true);
    }
    fn fly(&mut self, to: View) {
        self.moved = false;
        if self.calm || self.shown.is_none() {
            (self.view, self.flight, self.leads) = (to, None, true);
        } else {
            self.flight = Some(Flight { from: self.view, to, start: self.now });
        }
    }
    fn frame(&mut self, points: &[DVec3], aim: Aim) {
        if let Some(camera) = &self.camera {
            self.fly(View::frame(points, aim, camera));
        }
    }
    fn cut_over(&mut self, points: Vec<DVec3>, radius: f64, top: f64) {
        self.cut = Cut { points, radius, top, is_stale: true };
    }
    fn cut_step(&mut self, scene: &Scene, i: usize) {
        let near = scene.trip().filter(|_| !self.eye).and_then(|t| {
            let s = t.steps.get(i)?;
            Some(
                t.points[s.from.saturating_sub(3)..(s.to + 4).min(t.points.len())]
                    .iter()
                    .map(|p| scene.on(*p, LIFT))
                    .collect(),
            )
        });
        self.cut_over(near.unwrap_or_default(), if self.playing { RADIUS_PLAY } else { RADIUS }, NEVER * 10.);
    }

    fn whole(&mut self, here: Here) {
        let scene = here.scene;
        self.look(None, None);
        if let Some(trip) = scene.trip().filter(|t| t.points.len() > 1) {
            let way: Vec<_> = trip.points.iter().map(|p| scene.on(*p, LIFT)).collect();
            let around = across(&way);
            let mut points = here.vehicles();
            points.extend(&way);
            self.cut_over(way, RADIUS, NEVER * 10.);
            return self.frame(&points, Aim { elev: 34., around, most: 60., pad: 1.1 });
        }
        self.station(scene);
    }
    fn station(&mut self, scene: &Scene) {
        self.look(None, None);
        self.all = true;
        self.cut_over(vec![], RADIUS, NEVER * 10.);
        let slabs = scene.head.slabs.iter().flat_map(|(_, z, ring)| ring.iter().map(|p| scene.at(*p, *z, 0.)));
        let mut points: Vec<_> = slabs.collect();
        if points.is_empty() {
            points = scene.head.loose.iter().map(|&[x, y, z]| scene.at([x, y], z, 0.)).collect();
        }
        self.frame(&points, Aim { elev: 32., around: Some(0.), most: 75., pad: 1. });
    }
    fn show_step(&mut self, scene: &Scene, i: usize) {
        let Some(trip) = scene.trip().filter(|t| !t.steps.is_empty()) else { return };
        let i = i.min(trip.steps.len() - 1);
        let s = &trip.steps[i];
        let climbs = !s.walks() && s.kind != "elevator";
        self.look(Some(i), None);
        self.cut_step(scene, i);
        let near = match climbs {
            true => &trip.points[s.from..=s.to],
            false => &trip.points[s.from.saturating_sub(1)..(s.to + 2).min(trip.points.len())],
        };
        let near = if near.len() > 1 { near } else { &trip.points };
        let points: Vec<_> = near.iter().map(|p| scene.on(*p, LIFT)).collect();
        let elev = if s.kind == "walk" {
            45.
        } else if climbs {
            40.
        } else {
            30.
        };
        self.frame(&points, Aim { elev, around: None, most: 75., pad: if climbs { 0.9 } else { 1.3 } });
    }
    fn show_floor(&mut self, scene: &Scene, id: f64) {
        let Some(floor) = scene.head.floors.iter().find(|f| f.level.id == id) else { return };
        self.look(None, Some(id));
        // (just over its walls)
        self.cut_over(vec![], RADIUS, floor.z * scene.stretch + 2.7);
        let slabs = scene.head.slabs.iter().filter(|(level, ..)| *level == id);
        let mut points: Vec<_> = slabs.flat_map(|(_, z, ring)| ring.iter().map(|p| scene.at(*p, *z, 0.))).collect();
        if points.is_empty() {
            points = vec![scene.at(scene.head.centre, floor.z, 0.)];
        }
        self.frame(&points, Aim { elev: 55., around: Some(0.), most: 75., pad: 1. });
    }
    /// A train has come: who still looks at the whole way sees where one gets on it, too.
    pub fn trains_came(&mut self, here: Here) {
        let is_whole = self.step.is_none()
            && self.floor.is_none()
            && !self.all
            && self.coaches.is_none()
            && here.scene.trip().is_some();
        let is_left = !self.moved && !self.eye && !self.is_playing() && !self.following;
        if is_whole && is_left && here.trains.iter().any(|v| !v.usual) {
            self.whole(here);
        }
    }
    /// The train from its platform, without what is over it. The step one is at stays.
    fn show_train(&mut self, here: Here, coaches: Vec<i32>) {
        let scene = here.scene;
        let all = here.trains.iter().filter(|v| !v.usual && !v.layout.cars.is_empty());
        let Some(v) = all.min_by_key(|v| v.role != Role::Board) else { return };
        self.look(self.step, None);
        let of = |wanted: &[i32]| v.layout.cars.iter().filter(|c| wanted.contains(&c.idx)).collect::<Vec<_>>();
        let mut cars = of(&coaches);
        if cars.is_empty() {
            cars = v.layout.cars.iter().collect();
        }
        let (z, [x, y]) = (scene.height(v.layout.level), v.layout.side);
        let points: Vec<_> = (cars.iter().flat_map(|c| [c.a, c.b]))
            .flat_map(|p| [scene.at(p, z, 4.6), scene.at([p[0] + x * 6., p[1] + y * 6.], z, 0.)])
            .collect();
        self.coaches = Some(coaches);
        self.cut_over(vec![], RADIUS, z * scene.stretch + 6.5);
        // (one looks from the platform, and slanted along it)
        let around = (x.hypot(y) > 0.1).then(|| x.atan2(-y).to_degrees());
        self.frame(&points, Aim { elev: 30., around, most: 45., pad: 1.1 });
    }
    fn reframe(&mut self, here: Here) {
        if let Some(coaches) = self.coaches.clone() {
            return self.show_train(here, coaches);
        }
        match (self.step, self.floor) {
            _ if self.all => self.station(here.scene),
            (Some(i), _) => self.show_step(here.scene, i),
            (_, Some(id)) => self.show_floor(here.scene, id),
            _ => self.whole(here),
        }
    }
    /// The picture has another size, or something else covers it while the view opens: what is shown is framed anew, at once.
    /// - `was`: the camera before that
    pub fn fitted(&mut self, here: Here, was: Option<Camera>) {
        let opens = self.shown.is_some_and(|at| self.now - at < 1.5) && self.touched.is_none();
        let is_other = was.zip(self.camera).is_none_or(|(a, b)| a.size.x != b.size.x);
        if !(is_other || opens) || self.is_playing() || self.eye || self.following {
            return;
        }
        self.reframe(here);
        if let Some(f) = self.flight.take() {
            (self.view, self.leads) = (f.to, true);
        }
    }

    // ---------- Another station, way or height ----------

    pub fn spot(&self, scene: &Scene) -> Spot {
        let trip = scene.trip();
        let along = self.along.filter(|_| self.playing);
        let at = trip.zip(self.step).and_then(|(t, i)| match along {
            Some(m) => Some(t.at(m)),
            None => Some(t.points[t.steps.get(i)?.from]),
        });
        Spot {
            step: self.step,
            floor: self.floor(),
            at,
            along,
            at_end: trip.is_some_and(|t| self.step.is_some_and(|i| i + 1 == t.steps.len())),
            playing: self.is_playing(),
            following: self.following,
            moved: self.moved,
            view: self.view,
        }
    }
    /// It is in its place: goes to what was asked for, else on from where the traveller was.
    pub fn settle(&mut self, was: Spot, here: Here, is_new_way: bool) {
        let scene = here.scene;
        let is_new_eye = scene.eye != self.eye;
        self.eye = scene.eye;
        if self.heading == DVec3::ZERO {
            self.heading = DVec3::X;
        }
        self.cut.is_stale = true;
        let goal = self.goal.take();
        let reframes = std::mem::take(&mut self.reframes);
        if !is_new_way && !is_new_eye && goal.is_none() {
            if reframes && !self.moved && !self.eye && !self.is_playing() && !self.following {
                self.reframe(here);
            }
            return;
        }
        self.halt();
        if is_new_way {
            self.you = You::default();
            self.along = None;
            self.look(None, None);
        }
        self.take_fix(scene);
        if is_new_eye && !self.eye {
            let eye = self.view.eye;
            (self.view, self.leads) = (View { eye: eye + DVec3::new(-18., 32., 16.), target: eye }, true);
        }
        match goal {
            Some(Goal::Whole) => self.whole(here),
            Some(Goal::Station) => self.station(scene),
            Some(Goal::Train(coaches)) => {
                self.stay(was, here, is_new_way);
                self.show_train(here, coaches);
            }
            Some(Goal::Floor(id)) => self.show_floor(scene, id),
            Some(Goal::You(metres)) => {
                self.stay(was, here, is_new_way);
                self.following = was.following;
                self.aim_at_you(metres);
                return;
            }
            None => {
                self.stay(was, here, is_new_way);
                if was.playing {
                    self.start(here);
                } else if was.following {
                    self.follow(true);
                }
            }
        }
        if was.moved && !is_new_eye && !self.eye && !self.is_playing() && !self.following {
            // (moved by hand: it stays there)
            (self.view, self.flight, self.leads, self.moved) = (was.view, None, true, true);
        }
        self.shown = self.shown.or(Some(self.now));
    }
    /// The same place on what is shown now: on another way the point of it that is nearest.
    fn stay(&mut self, was: Spot, here: Here, is_new_way: bool) {
        let scene = here.scene;
        let Some(trip) = scene.trip() else { return self.whole(here) };
        if let Some(id) = was.floor.filter(|_| !self.eye) {
            return self.show_floor(scene, id);
        }
        let (mut to, mut along) = (was.step, was.along);
        if is_new_way {
            (to, along) = (None, None);
            if let Some([x, y, level]) = was.at {
                let (mut best, mut piece) = (f64::INFINITY, 0);
                for (k, ab) in trip.points.windows(2).enumerate() {
                    let [a, b] = [0, 1].map(|i| DVec2::new(ab[i][0], ab[i][1]));
                    let p = DVec2::new(x, y);
                    let t = ((p - a).dot(b - a) / (b - a).length_squared().max(1e-9)).clamp(0., 1.);
                    let d = a.lerp(b, t).distance(p) + 30. * (ab[0][2] + (ab[1][2] - ab[0][2]) * t - level).abs();
                    // (where two pieces meet it is the later one: a step starts there)
                    if d <= best + 1e-6 {
                        (best, piece) = (d, k);
                        along = Some(trip.dists[k] + (trip.dists[k + 1] - trip.dists[k]) * t);
                    }
                }
                let on = trip.steps.iter().position(|s| s.from <= piece && piece < s.to);
                to = Some(if was.at_end { trip.steps.len().saturating_sub(1) } else { on.unwrap_or(0) });
            }
        }
        self.make_play(scene);
        let Some(i) = to.map(|i| i.min(trip.steps.len().saturating_sub(1))) else {
            return if self.eye { self.jump(here, 0) } else { self.whole(here) };
        };
        if self.eye {
            self.jump(here, i);
        } else {
            self.show_step(scene, i);
        }
        let piece = self.play.piece(i).map(|p| (p.start, p.end));
        if let (Some(along), Some((start, end)), false) = (along, piece, was.at_end) {
            self.t = seek(&self.play.pieces, along).max(start).min(end - 1e-3);
            if let Some(pose) = self.play.pose(self.t).filter(|_| self.eye) {
                self.turn(at_once(pose.look));
                self.view.eye = scene.at(pose.at, pose.height, EYES);
            }
        }
    }

    // ---------- What the traveller does ----------

    pub fn act(&mut self, what: Act, here: Here) {
        match what {
            Act::Whole => self.leave(Goal::Whole, here),
            Act::Station => self.leave(Goal::Station, here),
            Act::Train(coaches) => self.leave(Goal::Train(coaches), here),
            Act::Stride(metres) => self.stride(metres, here),
            Act::Floor(id) => self.leave(Goal::Floor(id), here),
            Act::Next => self.go(self.step.map_or(0, |i| i + 1), here),
            Act::Step(i) => self.go(i, here),
            Act::Previous => match self.step {
                None => {}
                Some(0) if self.eye => {
                    self.halt();
                    (self.goal, self.wants_eye) = (None, false);
                }
                Some(0) => self.leave(Goal::Whole, here),
                Some(i) => self.go(i - 1, here),
            },
            Act::Play => self.start(here),
            Act::Pause => self.pause(),
            Act::Follow(on) => self.follow(on),
            Act::Locate if self.you.at.is_some() => self.look_at_you(Some(80.)),
            Act::Locate => {}
            // (back to what is shown, when the camera was moved away from it; else all of it)
            Act::Recentre if !self.moved => self.leave(Goal::Whole, here),
            Act::Recentre | Act::Reset => {
                self.halt();
                match self.eye {
                    true => self.jump(here, self.step.unwrap_or(0)),
                    false => self.reframe(here),
                }
            }
            // (one cannot stand in a station without a way through it)
            Act::Eye(on) if on == self.eye || on && here.scene.trip().is_none() => {}
            Act::Eye(on) => {
                self.halt();
                (self.goal, self.wants_eye) = (None, on);
            }
        }
    }
    fn go(&mut self, to: usize, here: Here) {
        self.halt();
        self.goal = None;
        if self.eye {
            let last = here.scene.trip().map_or(0, |t| t.steps.len().saturating_sub(1));
            self.jump(here, to.min(last));
        } else {
            self.show_step(here.scene, to);
        }
    }
    /// To something that is seen from above.
    fn leave(&mut self, goal: Goal, here: Here) {
        self.halt();
        if self.eye {
            (self.goal, self.wants_eye) = (Some(goal), false);
            return;
        }
        match goal {
            Goal::Floor(id) => self.show_floor(here.scene, id),
            Goal::Station => self.station(here.scene),
            Goal::Train(coaches) => self.show_train(here, coaches),
            _ => self.whole(here),
        }
    }
    /// Everything that moves by itself stops.
    pub fn halt(&mut self) {
        self.chosen = Some(self.now);
        (self.playing, self.t, self.next, self.following) = (false, 0., None, false);
        self.lift = None;
        if self.walker.take().is_some() {
            self.along = self.you.along;
        }
    }
    /// A hand takes over.
    /// - `hands`: how often one has come down
    pub fn touch(&mut self, hands: u32) {
        if std::mem::replace(&mut self.hands, hands) == hands {
            return;
        }
        (self.chosen, self.touched) = (Some(self.now), Some(self.now));
        (self.moved, self.flight, self.leads, self.following) = (true, None, false, false);
        if self.is_playing() {
            self.pause();
        }
    }
    /// Turns one's head: the picture goes with the finger.
    /// - `by`: points. `k`: radians of one
    pub fn turned(&mut self, by: DVec2, k: f64) {
        let h = self.heading;
        let yaw = h.z.atan2(h.x) - by.x * k;
        let up = (h.y.clamp(-1., 1.).asin() + by.y * k).clamp(-1.2, 1.2);
        self.heading = DVec3::new(up.cos() * yaw.cos(), up.sin(), up.cos() * yaw.sin());
    }

    // ---------- The way plays ----------

    fn make_play(&mut self, scene: &Scene) {
        let path = Path { route: scene.route.clone(), way: scene.head.way.clone(), pov: self.eye };
        let (pieces, frames) = path.frames().unwrap_or_default();
        self.play = Play { pieces, frames };
    }
    fn start(&mut self, here: Here) {
        let Some(trip) = here.scene.trip().filter(|_| !self.is_playing()) else { return };
        (self.goal, self.chosen, self.following) = (None, Some(self.now), false);
        if self.calm {
            if self.step.is_none_or(|i| i + 1 >= trip.steps.len()) {
                self.show(here, 0);
            }
            self.next = Some(self.now + STILL);
            return;
        }
        self.make_play(here.scene);
        if self.play.pieces.is_empty() {
            return;
        }
        let piece = self.step.and_then(|i| self.play.piece(i)).map(|p| (p.start, p.end));
        let resumes =
            self.t > 0. && self.t < self.play.length() && piece.is_some_and(|(a, b)| self.t >= a && self.t < b);
        if !resumes {
            self.t = piece.map_or(0., |p| p.0);
        }
        let Some(pose) = self.play.pose(self.t) else { return };
        (self.playing, self.cues, self.flight) = (true, true, None);
        if self.eye {
            if !resumes {
                self.turn(at_once(pose.look));
            }
            return;
        }
        self.heading = pose.ahead.unwrap_or(self.heading);
        let at = here.scene.at(pose.at, pose.height, LIFT);
        self.walker = Some(at - DVec3::Y * (LIFT - 0.3));
        self.flight = Some(Flight { from: self.view, to: self.behind(at), start: self.now });
    }
    pub fn pause(&mut self) {
        (self.next, self.lift, self.playing) = (None, None, false);
    }
    fn show(&mut self, here: Here, step: usize) {
        if self.eye {
            self.jump(here, step);
        } else {
            self.show_step(here.scene, step);
        }
    }
    fn behind(&self, at: DVec3) -> View {
        let level = DVec3::new(self.heading.x, 0., self.heading.z).normalize_or(DVec3::X);
        View { eye: at - level * (CHASE * CHASE_DOWN.cos()) + DVec3::Y * (CHASE * CHASE_DOWN.sin()), target: at }
    }
    /// Another step is at hand while the camera goes on by itself.
    fn cue(&mut self, scene: &Scene, i: usize) {
        self.look(Some(i), None);
        self.cut_step(scene, i);
    }

    /// What has moved by itself since the last frame.
    pub fn go_on(&mut self, here: Here, dt: f64) {
        if let Some(f) = &self.flight {
            let k = ((self.now - f.start) / FLIGHT).clamp(0., 1.);
            (self.view, self.leads) = (f.from.towards(&f.to, ease(k)), true);
            if k >= 1. {
                self.flight = None;
            }
        }
        if self.next.is_some_and(|at| self.now >= at) {
            let i = self.step.map_or(0, |i| i + 1);
            let is_there = here.scene.trip().is_some_and(|t| i < t.steps.len());
            self.next = is_there.then_some(self.now + STILL);
            if is_there {
                self.show(here, i);
            }
        }
        if self.playing {
            self.play_on(here, dt);
        }
    }
    fn play_on(&mut self, here: Here, dt: f64) {
        let scene = here.scene;
        self.t = (self.t + dt).min(self.play.length());
        let at = self.play.pose(self.t).zip(scene.trip()).filter(|(p, t)| p.step < t.steps.len());
        let Some((pose, trip)) = at else {
            self.playing = false;
            return;
        };
        self.along = Some(pose.along);
        if std::mem::take(&mut self.cues) || self.step != Some(pose.step) {
            self.cue(scene, pose.step);
        }
        // (how far it is to the next change of floor)
        self.says_more |= (self.now * 2.5).floor() != ((self.now - dt) * 2.5).floor();
        if self.eye {
            let rides = trip.steps[pose.step].kind == "elevator";
            if !rides {
                self.turn(Look { from: None, dt: Some(dt), to: Some(pose.look.to_array()), axis: None });
            }
            self.view.eye = scene.at(pose.at, pose.height, EYES);
            self.ride(rides.then(|| (pose.step, scene.level_of(pose.height))));
        } else {
            if let Some(d) = pose.ahead {
                let (want, is) = (d.z.atan2(d.x), self.heading.z.atan2(self.heading.x));
                let a = is + wrap(want - is) * (dt * 3.5).min(1.);
                self.heading = DVec3::new(a.cos(), 0., a.sin());
            }
            let p = scene.at(pose.at, pose.height, LIFT);
            self.walker = Some(p - DVec3::Y * (LIFT - 0.3));
            if self.flight.is_none() {
                let (k, to) = (1. - (-dt * 2.5).exp(), self.behind(p));
                self.view = View { eye: self.view.eye.lerp(to.eye, k), target: self.view.target.lerp(to.target, k) };
                self.leads = true;
            }
        }
        if self.t < self.play.length() {
            return;
        }
        (self.playing, self.t, self.along, self.walker) = (false, 0., None, None);
        let last = trip.steps.len() - 1;
        if self.eye {
            self.ride(None);
            self.face_platform(here);
            self.cue(scene, last);
        } else {
            self.show_step(scene, last);
        }
    }

    // ---------- In the station ----------

    /// Puts one at the start of a step, looking the way it goes.
    fn jump(&mut self, here: Here, i: usize) {
        let scene = here.scene;
        let Some((trip, s)) = scene.trip().and_then(|t| Some((t, t.steps.get(i)?))) else { return };
        let piece = self.play.piece(i).map(|p| p.jump);
        self.t = piece.unwrap_or(0.);
        // (the last step has no way of its own: one stands at the end)
        let pose = self.play.pose(piece.unwrap_or(f64::INFINITY));
        match &pose {
            Some(p) if piece.is_some() => self.turn(at_once(p.look)),
            _ => self.face_platform(here),
        }
        self.view.eye = pose.map_or_else(|| scene.on(trip.points[s.from], EYES), |p| scene.at(p.at, p.height, EYES));
        self.flight = None;
        self.ride((s.kind == "elevator" && self.next.is_some()).then_some((i, s.level)));
        self.cue(scene, i);
    }
    /// So many metres on along the way, looking where it goes.
    fn stride(&mut self, metres: f64, here: Here) {
        let from = self.play.pose(self.t).filter(|_| self.eye).map(|p| p.along);
        let (Some(from), Some(trip)) = (from, here.scene.trip()) else { return };
        let t = seek(&self.play.pieces, (from + metres).clamp(0., trip.dists.last().copied().unwrap_or(0.)));
        self.halt();
        self.t = t.min(self.play.length());
        let Some(pose) = self.play.pose(self.t).filter(|p| p.step < trip.steps.len()) else { return };
        self.turn(at_once(pose.look));
        self.view.eye = here.scene.at(pose.at, pose.height, EYES);
        self.cue(here.scene, pose.step);
    }
    /// Turns the view to something, or along a line, whichever way is nearer; softly where a time has passed.
    fn turn(&mut self, look: Look) {
        if let Some(to) = (Look { from: Some(self.heading.to_array()), ..look }).direction() {
            self.heading = DVec3::from_array(to);
        }
    }
    /// At the end: towards the door of one's coach, else along the platform.
    fn face_platform(&mut self, here: Here) {
        let Some(end) = here.scene.trip().and_then(|t| t.points.last()) else { return };
        let door = here.trains.iter().filter(|v| v.role == Role::Board).find_map(|v| v.door.as_ref());
        let to = door.map(|d| [d.inside[0] - end[0], 0., end[1] - d.inside[1]]).filter(|d| d[0].hypot(d[2]) < 40.);
        let axis = here.scene.head.way.as_ref().and_then(|w| w.axis).filter(|_| to.is_none());
        self.turn(Look { from: None, dt: None, to, axis });
    }
    fn ride(&mut self, lift: Option<(usize, f64)>) {
        if self.lift.is_none() && lift.is_some() {
            self.heading = DVec3::new(self.heading.x, 0., self.heading.z).normalize_or(DVec3::X);
            self.car = (-self.heading.z).atan2(self.heading.x);
        }
        self.says_more |= self.lift.is_some() != lift.is_some();
        self.lift = lift;
    }

    // ---------- Where one is ----------

    /// Holds the last position from the phone against the way: the step one is at.
    pub fn take_fix(&mut self, scene: &Scene) {
        self.says_more = true;
        let head = &scene.head;
        let place = |f: &Fix| {
            f.xy.or_else(|| {
                let ([lon, lat], [lon0, lat0]) = (f.at?, head.origin);
                Some([(lon - lon0) * 111_320. * lat0.to_radians().cos(), (lat - lat0) * 110_540.])
            })
        };
        let known = self.fix.clone().and_then(|f| Some((place(&f)?, f)));
        let Some((xy, fix)) = known else {
            self.you = You::default();
            self.along = self.along.filter(|_| self.playing);
            return;
        };
        let trip = scene.trip();
        let you = &mut self.you;
        let step = |s: &super::trip::Step| follow::Step { kind: s.kind.clone(), from: s.from, to: s.to };
        let answer = follow::Fix {
            points: trip.map_or(vec![], |t| t.points.clone()),
            dists: trip.map_or(vec![], |t| t.dists.clone()),
            steps: trip.iter().flat_map(|t| &t.steps).map(step).collect(),
            xy,
            bbox: Some(head.bbox),
            level: fix.level.filter(|_| fix.sure),
            accuracy: fix.accuracy.filter(|a| a.is_finite()),
            hint: you.last.as_ref().map(|s| Hint {
                along: Some(s.along),
                progress: Some(s.progress),
                index: Some(s.index),
                t: Some(s.t),
            }),
            current: Some(self.step.map_or(-1, |i| i as i64)),
            manual_ago: self.chosen.map(|at| self.now - at),
            playing: Some(self.playing || self.next.is_some()),
            candidate: you.at.is_some().then_some(you.candidate),
            seen: Some(you.seen),
        }
        .answer();
        let mut turn = None;
        match answer {
            Follow::Away { away } => self.you = You { away: Some(away), ..You::default() },
            Follow::Here(here) => {
                let on = here.on_way.then_some(here.snap).flatten();
                let of_step = self.step.and_then(|i| Some(trip?.steps.get(i)?.level));
                let level = fix.level.or(on.as_ref().map(|s| s.point[2])).or(you.level).or(of_step).unwrap_or(0.);
                turn = here.turn;
                *you = You {
                    at: Some(scene.at(xy, scene.height(level), 0.3)),
                    heading: fix.heading,
                    accuracy: here.accuracy,
                    away: None,
                    level: Some(level),
                    on_way: here.on_way,
                    step: on.as_ref().map(|s| s.step),
                    along: on.as_ref().map(|s| s.along),
                    last: on.or(you.last.take()),
                    candidate: here.candidate,
                    seen: here.seen,
                };
            }
        }
        if !self.playing {
            self.along = self.you.along;
        }
        if let Some(i) = turn.and_then(|i| usize::try_from(i).ok()) {
            self.cue(scene, i);
        }
        if self.following && !self.eye {
            self.aim_at_you(None);
        }
    }
    fn aim_at_you(&mut self, metres: Option<f64>) {
        let Some(at) = self.you.at else { return };
        let mut back = self.view.eye - self.view.target;
        if back.length() < 1. || back.y < 5. {
            back = DVec3::new(-0.45, 0.8, 0.4);
        }
        let metres = metres.unwrap_or(back.length().clamp(40., 110.));
        self.fly(View { eye: at + back.normalize() * metres, target: at });
    }
    fn follow(&mut self, on: bool) {
        self.following = on;
        if on {
            self.look_at_you(None);
        }
    }
    fn look_at_you(&mut self, metres: Option<f64>) {
        if self.is_playing() {
            self.pause();
        }
        if self.eye {
            (self.goal, self.wants_eye) = (Some(Goal::You(metres)), false);
        } else {
            self.aim_at_you(metres);
        }
    }

    /// Where the camera is to be put now, if it is led.
    pub fn led(&mut self) -> Option<View> {
        if self.eye {
            self.view.target = self.view.eye + self.heading * AHEAD;
        }
        (std::mem::take(&mut self.leads) || self.eye).then_some(self.view)
    }
}

impl Here<'_> {
    /// What is to be seen of the vehicles at the ends of the way.
    fn vehicles(&self) -> Vec<DVec3> {
        let points = self.scene.trip().map(|t| &t.points);
        let mut out = vec![];
        for v in self.trains.iter().filter(|v| !v.usual) {
            let cars = &v.layout.cars;
            let end = points.and_then(|p| if v.role == Role::Board { p.last() } else { p.first() });
            let mut on: Vec<_> = cars.iter().filter(|c| v.targets.contains(&c.idx)).collect();
            if on.is_empty() {
                // (which coach is not known: the part of it next to the way, not all of a train of 400 m)
                on =
                    cars.iter().filter(|c| end.is_none_or(|e| off(DVec2::new(e[0], e[1]), [c.a, c.b]) < 60.)).collect();
            }
            let z = self.scene.height(v.layout.level);
            out.extend(on.iter().flat_map(|c| [self.scene.at(c.a, z, 4.6), self.scene.at(c.b, z, 0.)]));
        }
        out
    }
}
