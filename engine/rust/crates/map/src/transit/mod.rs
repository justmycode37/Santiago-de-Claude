//! The traveller's map. Each message replaces one independently changing input.
//! Coordinates in files and messages are longitude, latitude. Layout, picking and
//! the pen all use logical screen points, including on high density surfaces.
use crate::land::Eye;
use crate::{mercator, Camera};
use glam::DVec2;
use rustc_hash::FxHashMap;
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;

mod caption;
pub(crate) mod paint;
mod rails;
mod route;
mod signs;
mod stops;
mod trip;
use caption::Tier;
use paint::{art, Art, Icon, Mark, Rect, Scene};
use rails::Known;
use route::{Ground, Leg, Noun, Progress, Route};
use trip::{Told, Words};

type Point = [f64; 2];
fn valid([x, y]: Point) -> bool {
    x.abs() <= 180. && y.abs() <= 85.05113 && (x != 0. || y != 0.)
}
fn world([x, y]: Point) -> DVec2 {
    mercator(x, y)
}
fn metres(a: Point, b: Point) -> f64 {
    ((a[0] - b[0]) * ((a[1] + b[1]) * 0.5).to_radians().cos()).hypot(a[1] - b[1]) * 111_195.
}

#[derive(Default, Deserialize)]
#[serde(default)]
struct Pin {
    id: String,
    at: Point,
    name: String,
    /// What a screen reader says of it, if more than its name.
    spoken: String,
    glyph: String,
    selected: bool,
    movable: bool,
    count: usize,
    /// Words for what it is, in the languages its name may be in; the last one stands in for a name it lacks.
    kinds: Vec<String>,
    #[serde(skip)]
    caption: String,
    #[serde(skip)]
    tier: Tier,
    #[serde(skip)]
    art: Art,
    #[serde(skip)]
    place: DVec2,
}
/// Reads once what each frame needs of them.
fn ready(mut pins: Vec<Pin>) -> Vec<Pin> {
    pins.retain(|p| valid(p.at));
    for p in &mut pins {
        p.art = art(&p.glyph);
        (p.caption, p.tier) = caption::of(&p.name, &p.kinds);
        p.place = world(p.at);
    }
    pins
}

#[derive(Default, Deserialize)]
#[serde(default)]
struct Stops {
    mode: String,
    open: String,
    platform: String,
    hidden: Vec<String>,
    /// A station's own mark opens nothing now: a tap goes through to what lies there.
    still: bool,
}

/// Where controls of the host lie over the map: no name is written there.
#[derive(Default, Deserialize)]
#[serde(default)]
struct Avoid {
    /// From the left, the top, the right and the bottom, however the camera is set.
    edges: [f64; 4],
    /// Left, top, right, bottom.
    boxes: Vec<Rect>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
enum Update {
    Pack(String),
    Stops(Stops),
    Search(Vec<Pin>),
    Places(Vec<Pin>),
    Events(Vec<Pin>),
    /// Of one of the host's own sets, by its name.
    Signs(String, Vec<signs::Sign>),
    Endpoints(Vec<Pin>),
    Route(Told),
    Words(Words),
    Progress(Progress),
    Location(Option<Point>),
    Drag(Option<Pin>),
    Press(Option<String>),
    /// The app itself was asked for less motion, not the device.
    Reduced(bool),
    Cover(Cover),
    Avoid(Avoid),
}

/// Squares of the ground where something of the host's lies: the map writes no names there.
#[derive(Default, Deserialize)]
struct Cover {
    at: Vec<Point>,
    /// Metres.
    side: f64,
}

#[derive(Default)]
pub struct Transit {
    stops: Vec<stops::Station>,
    filter: Stops,
    search: Vec<Pin>,
    places: Vec<Pin>,
    events: Vec<Pin>,
    signs: BTreeMap<String, Vec<signs::Sign>>,
    endpoints: Vec<Pin>,
    route: Route,
    known: Known,
    words: Words,
    progress: Progress,
    location: Option<Point>,
    drag: Option<Pin>,
    press: Option<String>,
    /// Where a finger lies, and on which pin of a search.
    finger: Option<DVec2>,
    held: Option<String>,
    reduced: bool,
    /// The route is one vehicle's.
    is_trip: bool,
    cover: Cover,
    avoid: Avoid,
    hits: Vec<Hit>,
    sides: FxHashMap<String, usize>,
    last: Option<(f64, DVec2)>,
    selected: Option<(String, f64)>,
    zoom: f64,
}

/// Payload of taps and screen reader actions. The identifier refers to the
/// original record, never the current position in a re-sorted list.
#[derive(Serialize, Default, Debug)]
pub(crate) struct Hit {
    kind: &'static str,
    id: String,
    at: Point,
    name: String,
    spoken: String,
    edge: Option<usize>,
    platform: String,
    movable: bool,
    /// It is the one whose card is open.
    selected: bool,
    rect: Rect,
    label: Option<Rect>,
}
impl Hit {
    fn new(kind: &'static str, id: &str, at: Point, name: &str) -> Self {
        Self { kind, id: id.into(), at, name: name.into(), spoken: name.into(), ..Self::default() }
    }
    /// A sign on the level of a station. A platform's opens the board of its `stop`; the others are there to be read.
    /// - `platform`: what it says is the number of one
    pub(crate) fn sign(stop: Option<&str>, platform: bool, at: Point, text: &str, [a, b]: [DVec2; 2]) -> Self {
        let mut hit = Self::new(if stop.is_some() { "call" } else { "change" }, stop.unwrap_or(""), at, text);
        hit.platform = if platform { text.into() } else { String::new() };
        hit.rect = Rect::new((a + b) / 2., (b - a) / 2.);
        hit
    }
    /// The mark of a whole station, not of a platform.
    fn is_station(&self) -> bool {
        self.kind == "stop" && self.edge.is_none()
    }
    fn distance(&self, p: DVec2) -> f64 {
        self.label.map_or(f64::INFINITY, |r| r.distance(p)).min(self.rect.distance(p))
    }
}

/// On the light map and on the dark one: a ride of no colour, and what is on foot.
const ACCENT: [u32; 2] = [0x176b87, 0x65b5ce];
const INK: [u32; 2] = [0x444444, 0xe5e5e5];

struct View<'a> {
    camera: &'a Camera,
    eye: Eye<'a>,
    zoom: f64,
    dark: bool,
    /// The level of a station one looks into.
    open: Option<crate::levels::Open>,
    /// The box of the ground in sight.
    low: DVec2,
    high: DVec2,
}
impl View<'_> {
    /// On the screen, and how far away it is (1: as the middle).
    fn look(&self, p: DVec2) -> Option<(DVec2, f64)> {
        self.eye.spot(p)
    }
    /// The same, so high over the ground, in the measure of the world. Seen from straight above all is flat.
    fn look_up(&self, p: DVec2, high: f64) -> Option<(DVec2, f64)> {
        let up = high * ((self.camera.pitch - 3.) / 9.).clamp(0., 1.);
        self.eye.over(p, up * self.camera.world())
    }
    /// Where something stands on the ground, unless a hill hides it.
    fn see(&self, p: DVec2) -> Option<DVec2> {
        self.look(p).map(|v| v.0).filter(|&q| self.visible(q) && !self.eye.is_hidden(p))
    }
    fn visible(&self, p: DVec2) -> bool {
        p.cmpge(DVec2::splat(-24.)).all() && p.cmple(self.camera.size + 24.).all()
    }
    fn point(&self, at: Point) -> Option<DVec2> {
        if !valid(at) {
            return None;
        }
        self.see(world(at))
    }
    /// The same at the station one looks into, by the levels it joins there: on the one that is shown, else out of sight.
    fn on_level(&self, at: Point, levels: Option<[f64; 2]>) -> Option<DVec2> {
        let Some((open, levels)) = self.open.as_ref().zip(levels) else { return self.point(at) };
        let level = levels.into_iter().find(|l| open.shows(*l))?;
        self.eye.at(world(at), open.height(level)).map(|p| p.0).filter(|p| self.visible(*p))
    }
    fn accent(&self) -> u32 {
        ACCENT[usize::from(self.dark)]
    }
    fn ink(&self) -> u32 {
        INK[usize::from(self.dark)]
    }
    fn paper(&self) -> u32 {
        if self.dark {
            0x212121
        } else {
            0xffffff
        }
    }
}

impl Transit {
    fn replace(&mut self, json: &str) -> bool {
        let Ok(message) = serde_json::from_str(json) else { return false };
        match message {
            Update::Pack(data) => {
                let Some(index) = stops::read(&data) else { return false };
                self.stops = index;
            }
            Update::Stops(s) => self.filter = s,
            Update::Search(p) => self.search = ready(p),
            Update::Places(p) => self.places = ready(p),
            Update::Events(p) => self.events = ready(p),
            Update::Signs(set, list) => {
                if list.is_empty() {
                    self.signs.remove(&set);
                } else {
                    self.signs.insert(set, signs::ready(list));
                }
            }
            Update::Endpoints(p) => self.endpoints = ready(p),
            Update::Route(told) => {
                self.is_trip = told.is_trip();
                let mut legs = told.legs();
                self.known.of(&mut legs);
                self.route = Route::build(legs);
            }
            Update::Words(w) => self.words = w,
            Update::Progress(p) => self.progress = p,
            Update::Location(p) => self.location = p.filter(|p| valid(*p)),
            Update::Drag(p) => self.drag = p.and_then(|p| ready(vec![p]).pop()),
            Update::Press(p) => self.press = p,
            Update::Reduced(b) => self.reduced = b,
            Update::Cover(c) => self.cover = c,
            Update::Avoid(a) => self.avoid = a,
        }
        true
    }

    /// A journey is looked at as a whole: its lines have no tunnels, and the map leaves out its names.
    fn is_quiet(&self) -> bool {
        self.last.is_some() && !self.is_trip && self.route.is_seen_whole(&self.progress, self.zoom)
    }

    fn render(&mut self, camera: &Camera, now: f64, dark: bool, pen: &mut crate::layers::Frame<'_>) -> bool {
        // Camera settling on inclined ground can back off a few hundredths
        // of a zoom. Only hold detail at the same place and on the way out.
        let z = camera.zoom;
        self.zoom = self
            .last
            .filter(|&(was, at)| {
                z < was && z >= was - 0.1 && (at - camera.middle).length() * camera.world() < camera.size.length()
            })
            .map_or(z, |p| p.0);
        self.last = Some((self.zoom, camera.middle));
        let sight = camera.sight();
        let pad = 30. / camera.world();
        let low = sight.into_iter().fold(DVec2::INFINITY, DVec2::min) - pad;
        let high = sight.into_iter().fold(DVec2::NEG_INFINITY, DVec2::max) + pad;
        let v = View { camera, eye: pen.eye, zoom: self.zoom, dark, open: pen.scene.open.clone(), low, high };
        let quiet = self.is_quiet();
        pen.scene.quiet = quiet;
        let calm = self.reduced || pen.calm;
        // (what the last frame showed is what the finger went for)
        if pen.finger != self.finger {
            self.finger = pen.finger;
            let on = self.finger.and_then(|p| self.nearest(p)).filter(|(h, ..)| h.kind == "search");
            self.held = on.map(|(h, ..)| h.id.clone());
        }
        for &at in &self.cover.at {
            // (a square that is seen from the side is taken as if from above: rather a name too few)
            let half = self.cover.side / 2. * camera.world() / (40_075_016.7 * at[1].to_radians().cos());
            if let Some((p, far)) = v.look(world(at)) {
                let half = half / far;
                pen.reserve([p.x - half, p.y - half, p.x + half, p.y + half].map(|x| x as f32));
            }
        }
        let mut scene = Scene::new(&v);
        // (its lines lie on the ground, under the names and what the host builds there)
        pen.below = true;
        let ground = if quiet { Ground::Whole } else { Ground::Tunnels };
        self.route.enter(pen.scene.open.as_ref());
        let boards = std::mem::take(&mut pen.scene.boards);
        self.route.draw(&v, pen, &mut scene, &self.progress, &self.endpoints, &self.words, ground);
        pen.below = false;
        // (your own dot is mark enough while you stand at the start)
        let own = |at: Point| self.location.is_some_and(|q| metres(q, at) <= 60.);
        if let Some(at) = self.route.start().filter(|&at| !own(at) && self.endpoints.iter().all(|p| p.id != "start")) {
            scene.marks.extend(v.point(at).map(|p| Mark::new(p, Icon::Pin(true), 0)));
        }
        let of_others = std::mem::take(&mut pen.scene.hidden);
        stops::show(&v, &self.stops, (&self.filter, &of_others), &self.words, !self.route.is_empty(), &mut scene);
        pen.scene.hidden = of_others;
        // (the levels, which come before this, have to leave out other signs)
        let mut animating = pen.scene.open.is_some() && pen.scene.boards != boards;
        let mut chosen = None;
        for (kind, pins) in
            [("endpoint", &self.endpoints), ("search", &self.search), ("event", &self.events), ("place", &self.places)]
        {
            for (n, pin) in pins.iter().enumerate() {
                let is_held = kind == "search" && self.held.as_ref() == Some(&pin.id);
                let active = pin.selected || is_held || self.press.as_ref() == Some(&pin.id);
                let drag = self.drag.as_ref().filter(|d| kind == "endpoint" && d.id == pin.id);
                let at = drag.map_or(pin.at, |p| p.at);
                let place = drag.map_or(pin.place, |p| p.place);
                if place.cmplt(v.low).any() || place.cmpgt(v.high).any() {
                    continue;
                }
                // (what a finger holds is there behind a hill too)
                let spot = if drag.is_some() { v.look(place).map(|p| p.0) } else { v.see(place) };
                let Some(p) = spot else { continue };
                let mut hit = Hit::new(kind, &pin.id, at, &pin.name);
                hit.movable = pin.movable;
                if !pin.spoken.is_empty() {
                    hit.spoken = pin.spoken.clone();
                }
                let mut scale = 1.;
                let (priority, icon, named) = match kind {
                    "endpoint" => {
                        if drag.is_none() && pin.id == "start" && own(at) {
                            continue;
                        }
                        if pin.id.starts_with("via")
                            && drag.is_none()
                            && pins.iter().any(|q| matches!(q.id.as_str(), "start" | "end") && metres(q.at, at) < 25.)
                        {
                            continue;
                        }
                        (0, Icon::Pin(pin.id == "start" || pin.id.starts_with("via")), drag.is_none())
                    }
                    "search" => {
                        if active {
                            let start = self.selected.as_ref().filter(|(id, _)| id == &pin.id).map_or(now, |s| s.1);
                            chosen = Some((pin.id.clone(), start));
                            let t = (now - start).max(0.);
                            scale = if calm || t >= 0.4 {
                                1.22
                            } else {
                                animating = true;
                                1.22 - 0.22 * (-12. * t).exp() * (19. * t).cos()
                            };
                        }
                        (if active { 1 } else { 8 }, Icon::Found(&pin.art), true)
                    }
                    _ => {
                        let event = kind == "event";
                        if !event && !active && v.zoom < 12.5 {
                            continue;
                        }
                        scale = if active {
                            1.25
                        } else if event {
                            1.
                        } else {
                            0.78 + 0.22 * ((v.zoom - 12.5) / 4.5).clamp(0., 1.)
                        };
                        (
                            if active {
                                2
                            } else if event {
                                9
                            } else {
                                10
                            },
                            Icon::Glyph(&pin.art, pin.count),
                            active || v.zoom >= if event { 15. } else { 15.5 },
                        )
                    }
                };
                let mut mark = Mark::new(p, icon, priority);
                mark.order = n;
                mark.scale = scale;
                mark.hit = Some(hit);
                mark.selected = active;
                if named {
                    mark.label(&pin.caption, if active || kind == "endpoint" { 14. } else { 12. });
                    (mark.tier, mark.glyph) = (pin.tier, &pin.glyph);
                }
                scene.marks.push(mark);
            }
        }
        self.selected = chosen;
        signs::show(&v, &self.signs, &mut scene);
        self.hits = scene.draw(pen, &mut self.sides, &self.avoid);
        for mut sign in std::mem::take(&mut pen.scene.signs) {
            if sign.kind == "call" {
                sign.spoken = format!("{} {}", self.words.noun(route::Noun::Platform), sign.name).trim().into();
            }
            self.hits.push(sign);
        }
        signs::write(&v, &self.signs, pen);
        animating
    }

    fn pick(&self, p: DVec2) -> Option<String> {
        // The accessibility tree reads exactly what the last frame showed.
        if p == DVec2::splat(-1.) {
            return serde_json::to_string(&self.hits).ok();
        }
        let (h, d, ambiguous) = self.nearest(p)?;
        let mut hit = serde_json::to_value(h).ok()?;
        hit["distance"] = d.into();
        // (what drives by there may come before it)
        hit["station"] = h.is_station().into();
        if ambiguous {
            hit["kind"] = "zoom".into();
        }
        Some(hit.to_string())
    }

    /// What a finger means, how far it is from that, and whether it could as well be something beside it.
    fn nearest(&self, p: DVec2) -> Option<(&Hit, f64, bool)> {
        let mut choices = self
            .hits
            .iter()
            // (it is there to be read, not to be tapped)
            .filter(|h| h.kind != "change" && !(self.filter.still && h.is_station()))
            .filter_map(|h| {
                let d = h.distance(p);
                (d <= if h.movable { 15. } else { 12. }).then_some((h, d, h.rect.center().distance(p)))
            })
            .collect::<Vec<_>>();
        choices.sort_by(|a, b| a.1.total_cmp(&b.1).then_with(|| a.2.total_cmp(&b.2)));
        let &(h, d, center) = choices.first()?;
        let ambiguous = self.zoom < 20.
            && !h.movable
            && d > 0.
            && choices.iter().skip(1).any(|(other, _, distance)| {
                (center - distance).abs() < 8. && h.rect.center().distance(other.rect.center()) > 2.
            });
        Some((h, d, ambiguous))
    }
}

impl crate::layers::Layer for Transit {
    fn update(&mut self, json: &str) -> bool {
        self.replace(json)
    }
    fn draw(&mut self, frame: &mut crate::layers::Frame<'_>) -> bool {
        self.render(frame.camera, frame.now, frame.dark, frame)
    }
    fn hit(&self, p: DVec2) -> Option<String> {
        self.pick(p)
    }
    fn tell(&self, part: &str) -> Option<String> {
        let rides_only = match part {
            "lines" => false,
            "rides" => true,
            "quiet" => return Some(self.is_quiet().to_string()),
            _ => return None,
        };
        let (width, lines) = self.route.open(rides_only);
        Some(serde_json::json!({ "width": width, "lines": lines }).to_string())
    }
}

#[cfg(test)]
mod tests;
