//! A station by itself (docs/map-engine.md, "One station by itself"): its floors one over the other, the way through it, the
//! trains at its platforms, and the walk at the height of one's eyes. It is another scene of the same engine: there is no map
//! round it, and the camera is its own. What is shown for a choice is decided here (src/viewer/walk.rs); the shapes, the way as
//! one walks it and the room for the signs are kante_station's (`architecture::viewer`).
mod chip;
mod eye;
mod look;
mod make;
mod signs;
mod tap;
#[cfg(test)]
mod tests;
mod trip;
mod walk;
use crate::build::What;
use crate::camera::TileId;
use crate::land::ROUND;
use crate::layers::{Frame, Layer, Reins};
use crate::touch::Free;
use crate::world::{Pass, Stage, World};
use crate::Camera;
use chip::{Chip, Pose, Round, Set, NEVER};
use eye::{View, MIDDLE};
use glam::{DMat4, DVec2, DVec3, DVec4};
use kante_station::architecture::viewer::{self as rules, labels, route, train, way, Sight, V};
use kante_ways::cues::{Cue, Cues};
use look::Look;
pub(crate) use make::read;
use make::{kind, parts, Head, Made, Paint, Part, Wish, With};
use serde::Deserialize;
use serde_json::{json, Value};
use signs::Signs;
use std::collections::HashMap;
use std::sync::Arc;
use trip::{Fix, Point, Role, Trip, Vehicle, Words};
use walk::{Goal, Here, Spot, Walk};

/// How far the way floats over its floor from above, and one's eyes in the station.
const LIFT: f64 = 0.55;
const EYES: f64 = 1.65;
/// Metres to what one looks at where one stands in the station: the lens cuts off what is nearer than a sixtieth of it.
const AHEAD: f64 = 10.;
/// How much more one sees in a lift.
const WIDER: f64 = 1.8746;
/// Seconds between two pictures of what only shimmers.
const SHIMMER: f64 = 1. / 15.;

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
enum Update {
    /// Which station (`station`).
    Open { key: String },
    /// The way through it (`station.way`).
    Way(Way),
    /// What stands at its platforms (`station.trains`).
    Trains(Vec<Vehicle>),
    /// What of it is shown (`station.how`).
    How(How),
    /// What the traveller does (`station.do`).
    Do(Deed),
    /// Where they are (`station.you`).
    You(Option<Fix>),
    /// What is written in their language (`station.words`).
    Words(HashMap<String, String>),
}
#[derive(Deserialize)]
struct Way {
    /// Another number is another way.
    n: u64,
    route: Option<Box<Trip>>,
    /// One goes on looking at the same place: only how to get there has changed.
    #[serde(default)]
    stays: bool,
    /// The traveller's platform.
    platform: Option<String>,
}
#[derive(Clone, Copy, Deserialize, PartialEq)]
#[serde(default)]
struct How {
    /// All of the station, not only what is round the way.
    all: bool,
    buildings: bool,
    /// Its heights as they are, not drawn taller.
    flat: bool,
    /// How much larger the reader has letters.
    text: f64,
}
impl Default for How {
    fn default() -> Self {
        Self { all: false, buildings: false, flat: false, text: 1. }
    }
}
#[derive(Deserialize)]
struct Deed {
    /// Another number is another deed.
    n: u64,
    what: Act,
}
#[derive(Clone, Debug, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
enum Act {
    /// All of the way, or of the station where there is none.
    Whole,
    /// All of the station.
    Station,
    Next,
    Previous,
    Play,
    Pause,
    /// Where one is, once.
    Locate,
    /// Back to what is shown, or all of it where it is seen already.
    Recentre,
    Reset,
    Step(usize),
    Floor(f64),
    /// The train one gets on, or some of its coaches by their numbers in it.
    Train(Vec<i32>),
    /// So many metres on along the way, or back, where one stands in the station.
    Stride(f64),
    /// In the station, at the height of one's eyes, or over it.
    Eye(bool),
    Follow(bool),
}

/// The station as it is drawn now.
#[derive(Default)]
pub struct Scene {
    head: Head,
    trip: Option<Trip>,
    route: way::Route,
    cues: Vec<Cue>,
    /// One stands in it.
    eye: bool,
    /// How much taller than wide it is drawn.
    stretch: f64,
    look: Look,
    sight: Option<Arc<Sight>>,
    focused: bool,
}
impl Scene {
    fn new(made: &Made, head: Head, wish: Wish) -> Self {
        let height = |level| rules::height(&head.heights, level);
        let stretch = wish.stretch();
        let trip = wish.trip;
        let step = |s: &trip::Step| kante_ways::cues::Step {
            kind: s.kind.clone(),
            at: trip.as_ref().and_then(|t| t.dists.get(s.from)).copied().unwrap_or(0.),
            level: s.level,
            to_level: s.to_level,
            turn: s.turn.clone(),
        };
        let floors = head.floors.iter().map(|f| f.level.clone()).collect();
        let cues = Cues { floors, steps: trip.iter().flat_map(|t| &t.steps).map(step).collect() }.answer();
        Self {
            route: trip.as_ref().map(|t| t.route(height)).unwrap_or_default(),
            cues,
            focused: !wish.all && trip.as_ref().is_some_and(|t| !t.same),
            trip,
            eye: wish.eye,
            stretch,
            look: Look { dark: wish.dark },
            sight: made.sight.clone().map(Arc::new),
            head,
        }
    }
    /// The way, if there is one to go.
    fn trip(&self) -> Option<&Trip> {
        self.trip.as_ref().filter(|t| !t.same)
    }
    fn height(&self, level: f64) -> f64 {
        rules::height(&self.head.heights, level)
    }
    /// A place in the scene: metres of the station, and over the street; `up` is not stretched.
    fn at(&self, [x, y]: Point, z: f64, up: f64) -> DVec3 {
        let [east, north] = self.head.centre;
        DVec3::new(x - east, z * self.stretch + up, north - y)
    }
    fn on(&self, [x, y, level]: [f64; 3], up: f64) -> DVec3 {
        self.at([x, y], self.height(level), up)
    }
    /// A sign that stands on a level, `up` over it.
    fn foot(&self, p: Point, level: f64, up: f64) -> signs::Label {
        let z = self.height(level);
        signs::Label { at: self.at(p, z, up), floor: z * self.stretch, ..Default::default() }
    }
    /// The level of the floor nearest to a height.
    fn level_of(&self, z: f64) -> f64 {
        let near = |a: &&make::Floor, b: &&make::Floor| (a.z - z).abs().total_cmp(&(b.z - z).abs());
        self.head.floors.iter().min_by(near).map_or(0., |f| f.level.id)
    }
}

#[derive(Default)]
pub struct Viewer {
    key: Option<String>,
    /// What was asked for, shown or still being made.
    way: (u64, Option<Box<Trip>>),
    platform: Option<String>,
    how: How,
    trains: Vec<Vehicle>,
    /// Trains came since the last frame.
    have_come: bool,
    /// The phone has said where one is since the last frame.
    has_moved: bool,
    words: Words,
    deed: Option<u64>,
    /// What the traveller did, for the next frame.
    todo: Vec<Act>,
    /// The number of what is made, and of what is shown.
    asked: u32,
    here: u32,
    /// Which way is shown, and why there is nothing.
    way_here: u64,
    wrong: Option<String>,
    dark: Option<bool>,
    scene: Option<Scene>,
    walk: Walk,
    signs: Signs,
    chip: Chip,
    /// What has to go to the chip again, and the step it has.
    stale: Stale,
    step_here: Option<usize>,
    camera: Option<Camera>,
    /// What covers the picture as the host said it, and as the camera has it.
    edges: [[f64; 4]; 2],
    /// From the scene to the picture, as it was drawn last, and how large that is.
    seen: Option<(DMat4, DVec2)>,
    now: f64,
}
#[derive(Default)]
struct Stale {
    way: bool,
    /// The step that is drawn brighter.
    step: bool,
    trains: bool,
    pucks: bool,
}

/// A number of what is made as what the job is for.
fn id(n: u32) -> TileId {
    TileId { z: 0, x: n, y: 0 }
}
fn files(key: &str) -> Vec<String> {
    match key.strip_prefix("rail-") {
        Some(uic) => vec![format!("app:stations3d/layouts/{}.json", uic.get(..5).unwrap_or(uic))],
        None => [".js", ".solid.js"].map(|end| format!("app:stations3d/{key}{end}")).into(),
    }
}

impl Viewer {
    fn is_pending(&self) -> bool {
        self.asked != self.here && self.wrong.is_none()
    }
    /// Has it made anew with all that is asked for; until it is there all goes on as it was.
    fn rebuild(&mut self) {
        self.asked += 1;
        self.wrong = None;
    }
    fn wish(&self) -> Option<Wish> {
        Some(Wish {
            key: self.key.clone()?,
            trip: self.way.1.as_deref().cloned(),
            all: self.how.all,
            buildings: self.how.buildings,
            flat: self.how.flat,
            eye: self.walk.wants_eye,
            dark: self.dark.unwrap_or_default(),
        })
    }

    /// The new station is there: from here on it is what is shown.
    fn install(&mut self, made: &Made, stage: &Stage) {
        let (Some(head), Some(wish)) = (made.head(), self.wish()) else {
            self.wrong = Some("its answer cannot be read".into());
            return;
        };
        let scene = Scene::new(made, head, wish);
        let spot = self.scene.as_ref().map_or_else(Spot::default, |s| self.walk.spot(s));
        let was = self.scene.replace(scene);
        self.here = self.asked;
        self.chip.station = Set::new(stage, &made.parts);
        self.stale = Stale { way: true, step: true, trains: true, pucks: true };
        let is_new = self.way.0 != self.way_here || was.is_none();
        self.way_here = self.way.0;
        self.signs.is_stale = true;
        let scene = self.scene.as_ref().expect("it was just put there");
        self.walk.settle(spot, Here { scene, trains: &self.trains }, is_new);
        self.relabel();
    }

    /// What is written there now.
    fn relabel(&mut self) {
        let Some(scene) = &self.scene else { return };
        let mut all = signs::fixed(scene, scene.trip(), self.platform.as_deref(), &self.words);
        all.extend(self.trains.iter().flat_map(|v| signs::vehicle(scene, v, self.walk.coaches(), &self.words)));
        if let Some(trip) = scene.trip() {
            all.extend(signs::steps(scene, (trip, &scene.cues), self.walk.step, self.walk.along(), &self.words));
        }
        self.signs.all = all;
        self.signs.is_stale = true;
    }

    /// What was changed since the last frame goes to the chip.
    fn load(&mut self, stage: &Stage) {
        let Some(scene) = &self.scene else { return };
        let look = scene.look;
        if std::mem::take(&mut self.stale.way) {
            self.chip.way = Set::new(stage, &way_parts(scene, doors(scene, &self.trains), None));
        }
        if std::mem::take(&mut self.stale.step) || self.step_here != self.walk.step {
            self.step_here = self.walk.step;
            // (at eye height one walks on it)
            let step = self.walk.step.filter(|_| !scene.eye);
            self.chip.step = Set::new(stage, &step.map_or(vec![], |i| way_parts(scene, vec![], Some(i))));
        }
        if std::mem::take(&mut self.stale.trains) {
            let all: Vec<_> = self.trains.iter().flat_map(|v| train_parts(scene, v)).collect();
            let (zones, trains): (Vec<_>, Vec<_>) = all.into_iter().partition(|p| p.paint.order == ZONE);
            (self.chip.trains, self.chip.zones) = (Set::new(stage, &trains), Set::new(stage, &zones));
        }
        if std::mem::take(&mut self.stale.pucks) {
            let accent = look.accent();
            let sure = if look.dark { 0.06 } else { 0.09 };
            self.chip.around = Set::new(stage, &[puck(20, &[Shape::Disc(1., accent, sure)])]);
            self.chip.arrow = Set::new(stage, &[puck(21, &[Shape::Arrow(accent, 0.9)])]);
            self.chip.you =
                Set::new(stage, &[puck(22, &[Shape::Disc(1.45, 0xFFFFFF, 1.), Shape::Disc(1.05, accent, 1.)])]);
            let case = look.case();
            let walker = [Shape::Arrow(case, 1.), Shape::Disc(1.45, case, 1.), Shape::Disc(1.05, 0xFFFFFF, 1.)];
            self.chip.walker = Set::new(stage, &[puck(24, &walker)]);
            self.chip.car = Set::new(stage, &car_parts());
        }
        if std::mem::take(&mut self.walk.cut.is_stale) || !self.chip.is_ready() {
            self.chip.cut(stage, self.walk.cut.pieces(scene));
        }
    }

    /// The light one stands in: it goes as one goes down.
    fn air(&self, scene: &Scene) -> [f64; 3] {
        let [sky, under] = [scene.look.sky(), scene.look.under()].map(look::linear);
        let k = if scene.eye { ((0.8 - (self.walk.view.eye.y - EYES)) / 2.6).clamp(0., 1.) } else { 0. };
        std::array::from_fn(|i| sky[i] + (under[i] - sky[i]) * k)
    }

    fn state(&self) -> Value {
        let walk = &self.walk;
        let scene = self.scene.as_ref();
        let floors = scene.iter().flat_map(|s| s.head.floors.iter().map(move |f| (s, f)));
        let floors: Vec<_> = floors
            .map(|(s, f)| json!({"id": f.level.id, "name": f.level.name, "tag": signs::tag(&s.head, f.level.id), "z": f.z}))
            .collect();
        let lift = scene.zip(walk.lift.as_ref()).map(|(s, (step, now))| {
            let (trip, cue) = (s.trip.as_ref(), s.cues.get(*step));
            let Some(way) = trip.and_then(|t| t.steps.get(*step)) else { return Value::Null };
            let arrow = signs::arrow(way, cue);
            let to = signs::level_name(&s.head, &self.words, way.to_level);
            json!({"arrow": if arrow.is_empty() { "↕" } else { arrow }, "now": signs::tag(&s.head, *now), "to": to})
        });
        json!({
            "key": self.key,
            "ready": scene.is_some() && !self.is_pending(),
            "failed": self.wrong,
            "way": scene.map(|_| self.way_here),
            "step": walk.step,
            "floor": walk.floor(),
            "train": walk.coaches(),
            "all": walk.all,
            "cue": scene.zip(walk.metres()).and_then(|(s, along)| {
                let i = s.cues.iter().position(|c| c.cue_until.is_some_and(|until| along <= until))?;
                Some((i, (s.trip()?.dists[s.trip()?.steps[i].from] - along).round()))
            }),
            "playing": walk.is_playing(),
            "eye": scene.is_some_and(|s| s.eye),
            "moved": walk.moved,
            "lift": lift,
            "following": walk.following,
            "focused": scene.is_some_and(|s| s.focused),
            "hasBuildings": scene.is_some_and(|s| s.head.has_buildings),
            "levels": floors,
            "you": walk.you.tell(),
        })
    }

    /// The names that a host may have in another language.
    fn names(&self) -> Vec<&str> {
        let mut out = signs::WORDS.to_vec();
        if let Some(s) = &self.scene {
            out.extend(s.head.floors.iter().map(|f| &*f.level.name));
            out.extend(
                s.head.labels.iter().filter(|l| matches!(&*l.kind, "level" | "place" | "entrance")).map(|l| &*l.text),
            );
        }
        out.retain(|t| !t.is_empty());
        out.sort_unstable();
        out.dedup();
        out
    }

    /// The camera and the hand, before anything of a frame.
    fn steer(&mut self, r: &mut Reins) {
        let dt = (r.now - self.now).clamp(0., 0.1);
        self.now = r.now;
        let camera = &mut *r.camera;
        if camera.covered != self.edges[1] {
            self.edges[0] = camera.covered;
        }
        let eye = self.scene.as_ref().is_some_and(|s| s.eye);
        // (a card may cover nearly all of it, and in the station the picture stays as it is)
        let [left, top, right, bottom] = self.edges[0];
        let high = camera.size.y;
        let edges = [left, top.min(high * 0.4), right, bottom.min(high * 0.7)];
        self.edges[1] = if eye { [0.; 4] } else { edges };
        camera.covered = self.edges[1];
        let port = Camera { covered: edges, ..*camera };
        let was = self.camera.replace(port);
        let is_other = was.is_none_or(|w| (w.size, w.covered) != (port.size, port.covered));
        self.walk.begin(r.now, r.touch.is_calm(), &port);
        let mut is_asked = false;
        let Some(scene) = &self.scene else {
            r.touch.free = Some(self.free(&port));
            return;
        };
        let walk = &mut self.walk;
        walk.touch(r.touch.hands);
        let is_as_large = was.is_some_and(|w| w.size == port.size);
        // What a hand did to it, unless it is led.
        if !walk.leads && !walk.flies() && !eye && is_as_large {
            walk.view = View::of(camera, *r.height);
        }
        walk.leads |= !is_as_large;
        let turned = std::mem::take(&mut r.touch.turned);
        if eye && turned != DVec2::ZERO {
            let wide = if walk.lift.is_some() { WIDER } else { 1. };
            walk.turned(turned, wide * 2. / 3. / camera.size.y);
        }
        let here = Here { scene, trains: &self.trains };
        if is_other {
            walk.fitted(here, was);
        }
        // (what is asked of another way or height waits for it)
        let is_there = self.wrong.is_some() || self.way.0 == self.way_here && walk.wants_eye == scene.eye;
        if is_there && std::mem::take(&mut self.have_come) {
            walk.trains_came(here);
        }
        if is_there && !self.todo.is_empty() {
            walk.act(self.todo.remove(0), here);
            is_asked = walk.wants_eye != scene.eye;
        }
        if std::mem::take(&mut self.has_moved) {
            walk.take_fix(scene);
        }
        walk.go_on(here, dt);
        *r.wider = if eye && walk.lift.is_some() { WIDER } else { 0. };
        if let Some(view) = walk.led() {
            r.touch.halt();
            view.put(camera, r.height);
        }
        self.camera = Some(Camera { covered: edges, ..*camera });
        let [west, south, east, north] = scene.head.bbox;
        let ends = [scene.at([west, north], 0., 0.) - 60., scene.at([east, south], 0., 0.) + 60.];
        r.touch.bounds = match eye {
            true => [DVec2::ZERO, DVec2::ONE],
            false => ends.map(|p| MIDDLE + DVec2::new(p.x, p.z) / ROUND),
        };
        let camera = *camera;
        r.touch.free = Some(self.free(&camera));
        if is_asked {
            self.rebuild();
        }
    }
    fn free(&self, camera: &Camera) -> Free {
        let [near, far] = eye::DISTANCES;
        let looks = self.scene.as_ref().is_some_and(|s| s.eye);
        Free { zooms: [eye::zoom_at(camera, far), eye::zoom_at(camera, near)], pitches: eye::PITCHES, looks }
    }
}

impl Layer for Viewer {
    fn update(&mut self, json: &str) -> bool {
        let update = match serde_json::from_str(json) {
            Ok(u) => u,
            Err(e) => {
                log::error!("a station by itself: {e}");
                return false;
            }
        };
        match update {
            Update::Open { key } => {
                if self.key.as_deref() != Some(&*key) {
                    self.key = Some(key);
                    self.scene = None;
                    let fix = self.walk.fix.take();
                    self.walk = Walk::default();
                    self.walk.fix = fix;
                    (self.way, self.platform, self.trains) = (Default::default(), None, vec![]);
                    self.todo.clear();
                    self.rebuild();
                }
            }
            Update::Way(w) => {
                let trip = w.route.filter(|t| t.is_sound());
                self.platform = w.platform;
                if self.way.0 == w.n && self.scene.is_some() {
                    self.relabel();
                    return true;
                }
                // (one cannot stand in a station without a way through it)
                if trip.as_ref().is_none_or(|t| t.same) {
                    self.walk.wants_eye = false;
                }
                self.way = (w.n, trip);
                if !w.stays && !self.walk.wants_eye {
                    self.walk.halt();
                    self.walk.goal = self.walk.goal.take().or(Some(Goal::Whole));
                    self.walk.moved = false;
                }
                self.rebuild();
            }
            Update::Trains(mut all) => {
                all.retain(|v| !v.layout.cars.is_empty());
                for v in all.iter_mut().filter(|v| v.layout.approx) {
                    (v.targets, v.sector, v.door) = (vec![], None, None);
                }
                self.trains = all;
                self.have_come = true;
                (self.stale.trains, self.stale.way) = (true, true);
                self.relabel();
            }
            Update::How(how) => {
                let was = std::mem::replace(&mut self.how, how);
                self.signs.is_stale |= was.text != how.text;
                if (was.all, was.flat) != (how.all, how.flat) {
                    (self.walk.reframes, self.walk.moved) = (true, false);
                }
                if (was.all, was.buildings, was.flat) != (how.all, how.buildings, how.flat) {
                    self.rebuild();
                }
            }
            Update::Do(Deed { n, what }) => {
                if self.deed.replace(n) != Some(n) {
                    self.todo.push(what);
                }
            }
            Update::You(fix) => {
                (self.walk.fix, self.has_moved) = (fix, true);
            }
            Update::Words(words) => {
                self.words = Words(words);
                self.relabel();
            }
        }
        true
    }

    fn lead(&mut self, r: &mut Reins<'_>) -> bool {
        if self.dark.replace(r.dark) != Some(r.dark) && self.key.is_some() {
            self.rebuild();
        }
        self.steer(r);
        if std::mem::take(&mut self.walk.says_more) {
            self.relabel();
        }
        let air = match &self.scene {
            Some(s) => self.air(s),
            None => look::linear(Look { dark: r.dark }.sky()),
        };
        let [red, green, blue] = look::shown(air).map(|c| c as f32);
        *r.sky = [red, green, blue, 1.];
        let shimmers = !self.trains.is_empty() && !r.touch.is_calm();
        *r.due = self.walk.due().into_iter().chain(shimmers.then_some(r.now + SHIMMER)).min_by(f64::total_cmp);
        self.walk.moves() || !self.todo.is_empty()
    }

    fn stand(&mut self, world: &mut World<'_>) -> bool {
        if self.is_pending() {
            if let Some(besides) = self.wish().and_then(|w| serde_json::to_vec(&w).ok()) {
                let files = files(self.key.as_deref().unwrap_or_default());
                world.makes.push((What::Viewer, id(self.asked), files, Some(besides)));
            }
        }
        self.load(world.stage);
        let Some(scene) = &self.scene else { return false };
        let far = DVec3::splat(1e4);
        let place = world.stand(MIDDLE, [-far, far], 1., f64::MAX);
        let (walk, eye) = (&self.walk, scene.eye);
        let round = Round {
            top: if eye { NEVER * 10. } else { walk.cut.top },
            clear: walk.clear(scene),
            sight: walk.is_close().then_some((walk.view.target, 9.)),
            eye,
            fog: self.air(scene),
            dark: scene.look.dark,
            clock: if world.calm { 0. } else { world.now.rem_euclid(3600.) },
        };
        let you = walk.you.at.unwrap_or_default();
        let pulse = if world.calm { 0.85 } else { 0.55 + 0.35 * (0.5 + 0.5 * (round.clock / 0.38).sin()) };
        let still = Pose::default();
        let car = Pose { at: walk.view.eye - DVec3::Y * EYES, turn: walk.car, ..still };
        let turn = walk.you.heading.map(|h| std::f64::consts::FRAC_PI_2 - h.to_radians());
        let poses = [
            still,
            still,
            still,
            still,
            Pose { alpha: pulse, ..still },
            Pose { at: you, size: walk.you.accuracy.min(60.), ..still },
            Pose { at: you, turn: turn.unwrap_or(0.), ..still },
            Pose { at: you, ..still },
            Pose { at: walk.walker.unwrap_or_default(), turn: (-walk.heading.z).atan2(walk.heading.x), ..still },
            car,
        ];
        let chip = &mut self.chip;
        chip.around.is_hidden = walk.you.at.is_none();
        chip.you.is_hidden = walk.you.at.is_none();
        chip.arrow.is_hidden = walk.you.at.is_none() || turn.is_none();
        chip.walker.is_hidden = walk.walker.is_none();
        chip.car.is_hidden = !eye || walk.lift.is_none();
        chip.tell(world.stage, place, &round, &poses);
        false
    }

    fn solid(&self, pass: &mut Pass<'_, '_>) {
        self.chip.solid(pass);
    }
    fn over(&self, pass: &mut Pass<'_, '_>) {
        self.chip.over(pass);
    }

    fn made(&mut self, what: What, at: TileId, file: Option<&[u8]>, stage: &Stage, _now: f64) {
        if what != What::Viewer || at != id(self.asked) {
            return;
        }
        let made = file.and_then(|f| bincode::deserialize::<Made>(f).ok());
        match made {
            None => self.wrong = Some("its files are not there".into()),
            Some(Made { wrong: Some(wrong), .. }) => self.wrong = Some(wrong),
            Some(made) => self.install(&made, stage),
        }
    }

    fn draw(&mut self, f: &mut Frame<'_>) -> bool {
        // (from the scene's axes to east, north and up)
        let axes = DMat4::from_cols(DVec4::X, DVec4::Z, -DVec4::Y, DVec4::W);
        let to = f.eye.clip(MIDDLE) * axes;
        self.seen = Some((to, f.camera.size));
        let Some(scene) = &self.scene else { return false };
        let (walk, eye) = (&self.walk, scene.eye);
        if eye && walk.lift.is_some() {
            // (in the lift there is only its own sign)
            self.signs.is_stale = true;
            self.lift_sign(f, to);
            return false;
        }
        let trip = scene.trip();
        let covered = self.camera.map_or([0.; 4], |c| c.covered);
        let at = walk.view.eye.to_array();
        let sight = labels::Eye {
            at,
            floor: walk.view.eye.y - EYES,
            station: None,
            sight: scene.sight.clone(),
            route: way::Route::default(),
            centre: scene.head.centre,
        };
        let is_on = |i: usize| scene.cues.get(i).is_some_and(|c| c.next == Some(i));
        let view = labels::View {
            matrix: [0.; 16],
            size: [1.; 2],
            scale: 1.,
            inset: [covered[1], covered[3]],
            covered: vec![],
            margin: Some(8.),
            distance: walk.view.distance(),
            eye: eye.then_some(sight),
            top: (walk.cut.top < NEVER && !eye).then_some(walk.cut.top),
            floors: None,
            cut: self.chip.cut.pieces.iter().map(|p| [p.a[0], p.a[2], p.b[0], p.b[2], p.r, p.y]).collect(),
            rider: walk.step.filter(|i| !eye && is_on(*i)).and_then(|_| walk.rider()).map(|p| p.to_array()),
            route: trip.is_some(),
            step: walk.step.is_some(),
            playing: walk.playing,
            focused: false,
            train: false,
        };
        self.signs.draw(f, to, view, scene.look, self.how.text.clamp(0.5, 3.))
    }

    fn hit(&self, at: DVec2) -> Option<String> {
        self.tap(at).map(|t| t.to_string())
    }
    fn tell(&self, part: &str) -> Option<String> {
        match part {
            "state" => Some(self.state().to_string()),
            "words" => Some(json!(self.names()).to_string()),
            _ => None,
        }
    }
}

impl Viewer {
    /// What the display over the door of the lift says.
    fn lift_sign(&self, f: &mut Frame, to: DMat4) {
        let (walk, Some(scene)) = (&self.walk, &self.scene) else { return };
        let Some((step, now)) = walk.lift else { return };
        let arrow = scene.trip().and_then(|t| t.steps.get(step)).map_or("", |s| signs::arrow(s, scene.cues.get(step)));
        let text = format!("{} {}", if arrow.is_empty() { "↕" } else { arrow }, signs::tag(&scene.head, now));
        let foot = walk.view.eye - DVec3::Y * EYES;
        let turn = DMat4::from_rotation_y(walk.car);
        let on = |up: f64| {
            let p = to * (foot + turn.transform_vector3(DVec3::new(1.265, up, 0.))).extend(1.);
            (p.w > 0.).then(|| (DVec2::new(p.x, -p.y) / p.w + 1.) / 2. * f.camera.size)
        };
        if let (Some(low), Some(high)) = (on(2.02), on(2.14)) {
            let p = ((low + high) / 2.).as_vec2().to_array();
            f.text(p, &text, (low.y - high.y).max(0.) as f32, [255; 4], [0; 4], 0.);
        }
    }
}

// ---------- What is small enough to be made between two frames ----------

fn doors(scene: &Scene, trains: &[Vehicle]) -> Vec<route::Door> {
    let door = |v: &Vehicle| {
        let d = v.door.as_ref()?;
        Some(route::Door {
            board: v.role == Role::Board,
            spot: d.xy,
            inside: d.inside,
            z: scene.height(v.layout.level),
        })
    };
    trains.iter().filter_map(door).collect()
}
/// - `step`: only that one, brighter over the way
fn way_parts(scene: &Scene, doors: Vec<route::Door>, step: Option<usize>) -> Vec<Part> {
    if scene.trip().is_none() {
        return vec![];
    }
    let line = route::Line {
        route: scene.route.clone(),
        way: scene.head.way.clone(),
        doors,
        step,
        only: step.is_some(),
        done: 0.,
        centre: scene.head.centre,
        pov: scene.eye,
        stretch: Some(scene.stretch),
        colors: scene.look.way(),
    };
    let glow = if step.is_some() { 0.5 } else { 0.35 };
    let through = Paint::new(With::Pane, kind::FLAT, 10).clear(0.4).through();
    line.mesh().map_or(vec![], |mesh| {
        parts(mesh, |name| match name {
            "case" => vec![Paint::new(With::Solid, kind::CASE, 0)],
            // (the way is seen through what covers it)
            "core" if !scene.eye && step.is_none() => {
                vec![Paint::new(With::Solid, kind::WAY, 0).glowing(glow), through]
            }
            "core" | "joints" => vec![Paint::new(With::Solid, kind::WAY, 0).glowing(glow)],
            _ => vec![Paint::new(With::Solid, kind::PLAIN, 0)],
        })
    })
}

const ZONE: u8 = 8;
fn train_parts(scene: &Scene, v: &Vehicle) -> Vec<Part> {
    let l = &v.layout;
    let look = scene.look;
    let car = |c: &trip::Car| train::Car {
        a: c.a,
        b: c.b,
        nose_a: c.nose_a,
        nose_b: c.nose_b,
        idx: c.idx,
        coach: c.coach.as_ref().map(|c| train::Coach {
            kind: c.kind.clone().unwrap_or_default(),
            cls: c.cls,
            closed: c.closed,
            recommended: c.recommended,
            declassed: c.declassed,
        }),
    };
    let floor = scene.head.floors.iter().find(|f| f.level.id == l.level);
    let train = train::Train {
        cars: l.cars.iter().map(car).collect(),
        side: l.side,
        centre: scene.head.centre,
        kind: l.kind.clone(),
        narrow: l.narrow,
        level: l.level,
        floor: scene.height(l.level),
        depth: floor.and_then(|f| f.bed),
        stretch: Some(scene.stretch),
        targets: v.targets.clone(),
        heading: v.heading,
        dark: look.dark,
        drawn: look.vehicle(),
        ..Default::default()
    };
    let light = if look.dark { 0.9 } else { 0.95 } * if v.usual { 0.8 } else { 1. };
    let hull = Paint::new(With::Train, kind::PLAIN, 6).clear(light);
    let flat = |order, alpha| Paint::new(With::Pane, kind::FLAT, order).clear(alpha);
    let paint = |name: &str| match name {
        "hull" => vec![hull],
        // (what is on a skin comes after it)
        "marks" => vec![Paint { order: 7, ..hull }],
        "edges" => vec![Paint::new(With::Line, kind::FLAT, 7).clear(if look.dark { 0.85 } else { 0.9 })],
        "ground" => vec![flat(6, if look.dark { 0.2 } else { 0.16 })],
        "arrows" => vec![flat(6, 0.6)],
        "zone" => vec![flat(ZONE, 1.)],
        _ => vec![],
    };
    let Some(mesh) = train.mesh() else { return vec![] };
    let mut all = parts(mesh, paint);
    for part in all.iter_mut().filter(|p| p.paint.with == With::Pane) {
        let rgb = look.vehicle()[usize::from(part.paint.order == ZONE)];
        for corner in part.corners.as_chunks_mut::<{ size_of::<make::Corner>() }>().0 {
            corner[16..19].copy_from_slice(&rgb.to_be_bytes()[1..]);
        }
    }
    all
}

enum Shape {
    /// A radius, a colour and how much of it is seen.
    Disc(f64, u32, f64),
    Arrow(u32, f64),
}
/// Flat signs over everything, one on the other.
fn puck(order: u8, shapes: &[Shape]) -> Part {
    let paint = Paint::new(With::Pane, kind::FLAT, order).through();
    let (mut corners, mut indices): (Vec<make::Corner>, Vec<u32>) = (vec![], vec![]);
    let mut add = |points: &[[f64; 2]], rgb: u32, alpha: f64| {
        let first = corners.len() as u32;
        let [_, r, g, b] = rgb.to_be_bytes();
        corners.extend(points.iter().map(|[x, z]| make::Corner {
            at: [*x as f32, 0., *z as f32],
            normal: [0, 127, 0, 0],
            colour: [r, g, b, (alpha * 255.).round() as u8],
            uv: [0.; 2],
            height: 0.,
        }));
        indices.extend((1..points.len() as u32 - 1).flat_map(|i| [first, first + i, first + i + 1]));
    };
    for shape in shapes {
        match *shape {
            Shape::Disc(r, rgb, alpha) => {
                let on = |i: u32| DVec2::from_angle(f64::from(i) / 48. * std::f64::consts::TAU) * r;
                add(&(0..48).map(|i| on(i).into()).collect::<Vec<_>>(), rgb, alpha);
            }
            Shape::Arrow(rgb, alpha) => add(&[[3.1, 0.], [1.2, -1.25], [1.2, 1.25]], rgb, alpha),
        }
    }
    Part { paint, corners: bytemuck::cast_slice(&corners).to_vec(), indices }
}

/// The lift one rides in, with the plate of the display over its door.
fn car_parts() -> Vec<Part> {
    let mut mesh = rules::car::cabin();
    mesh.use_group("light");
    let at = |y: f64, z: f64| -> V { [1.27, y, z] };
    mesh.quad(at(-0.25, 1.985), at(0.25, 1.985), at(0.25, 2.175), at(-0.25, 2.175), 0x0D0F12);
    parts(mesh, |name| {
        vec![match name {
            "light" => Paint::new(With::Solid, kind::PLAIN, 0),
            "glass" => Paint::new(With::Pane, kind::OWN_GLASS, 9),
            _ => Paint::new(With::Solid, kind::WHOLE, 0),
        }]
    })
}
