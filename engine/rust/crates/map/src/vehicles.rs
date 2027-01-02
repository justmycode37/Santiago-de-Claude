//! The moving map layer. Input is geographic, rear first, in the same [latitude,
//! longitude] convention as vehicle_map::Body. Camera changes never require a
//! new timetable sample. Only the last completed picture can answer a tap.
mod follow;
pub(crate) mod model;
mod signs;
pub mod solid;

use crate::{
    build::What,
    land::Eye,
    layers::{Frame, Layer},
    levels::Looked,
    lon_lat, mercator,
    world::{Pass, Stage, World},
    Camera, TileId,
};
use glam::{DMat4, DVec2, DVec3, Vec2};
use kante_coach::{Bar, Coach, Lie};
use kante_rules::vehicles::{Live, Look};
use kante_station::architecture::levels::sight;
use kante_tunnel::Track;
use kante_works::Goes;
use rustc_hash::FxHashMap;
use serde::{Deserialize, Serialize};
use signs::Room;
pub use solid::read;
use solid::{Bodies, Train};
use std::sync::Arc;

type Place = [f64; 2];
type Rect = [f32; 4];
type Ink = [u8; 4];

#[derive(Default, Deserialize)]
#[serde(default, rename_all = "camelCase")]
struct Scene {
    gps: Option<follow::Fix>,
    estimated: Option<follow::Fix>,
    rows: Vec<Row>,
    focus: Option<String>,
    open: Option<String>,
    carried: Option<String>,
    /// Where in it the traveller's dot is: its badge stands over that. Without it, over its middle.
    seat: Option<Place>,
    aside: bool,
    any_zoom: bool,
    /// More contrast was asked for.
    strong: bool,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Row {
    #[serde(default)]
    marker: bool,
    id: String,
    mode: i32,
    at: Place,
    #[serde(flatten)]
    look: Arc<Look>,
    #[serde(default)]
    stale: bool,
    #[serde(default)]
    strength: Option<f32>,
    #[serde(default)]
    cars: Vec<[Place; 2]>,
    #[serde(default)]
    seen: Option<[usize; 2]>,
    #[serde(default)]
    tunnel: Vec<bool>,
    #[serde(default)]
    platform: Option<Platform>,
}

/// The sectors of the platform one comes to.
#[derive(Deserialize)]
struct Platform {
    to: Place,
    sectors: Vec<(String, Place)>,
}

impl Scene {
    /// As the live ones are in this frame.
    fn of(live: &Live) -> Self {
        // (a train that is looked at shows where its doors will be)
        let looked = live.focus().or(live.open());
        let platform = |id: &str, to| {
            let sectors = live.sectors(to);
            (looked.is_some_and(|l| l == id) && !sectors.is_empty()).then(|| Platform { to, sectors: sectors.to_vec() })
        };
        let rows = live.rows().map(|r| Row {
            marker: false,
            id: r.id.into(),
            mode: r.mode,
            at: r.at,
            look: r.look.clone(),
            stale: r.stale,
            strength: Some(r.strength as f32),
            platform: platform(r.id, r.to).filter(|_| r.mode == RAIL),
            cars: r.cars,
            seen: r.seen,
            tunnel: r.tunnel,
        });
        Self {
            rows: rows.collect(),
            focus: live.focus().cloned(),
            open: live.open().cloned(),
            carried: live.carries().cloned(),
            seat: live.seat(),
            aside: live.is_aside(),
            any_zoom: live.is_any_zoom(),
            strong: live.is_strong(),
            ..Default::default()
        }
    }
}

#[derive(Default)]
struct History {
    room: Option<Room>,
    tunnel: Vec<f32>,
    /// Which way a funicular went up.
    up: Option<bool>,
    /// How much of it is before the land; nothing: it has just come.
    clear: Option<f32>,
    /// How much it is on the level of a station that is looked at; nothing: none is, or it was nowhere near.
    level: Option<f64>,
}

/// One as it is in this frame: `Layer::stand` has found it, and `Layer::draw` writes its badge.
struct Laid {
    /// Its number in the scene, its place, and metres over the plane of the map's middle; and where that is on a rope.
    row: usize,
    at: Place,
    z: f64,
    hung: Option<Hung>,
    /// All of it has faded so far, its badge too.
    strength: f32,
    coaches: Vec<Coach>,
    bar: Option<Bar>,
    /// How much of each of them is there.
    there: Vec<f32>,
}

/// A badge and the actual projected hulls of the visible parts, including
/// the sides on a tilted map. Holes between cars are not tappable.
#[derive(Serialize, Default)]
struct Target {
    id: String,
    #[serde(skip)]
    look: Option<Arc<Look>>,
    z: usize,
    badge: Option<Rect>,
    sign: Option<Rect>,
    bounds: Rect,
    #[serde(skip)]
    hulls: Vec<Vec<Vec2>>,
}

impl Target {
    fn words(&self) -> (&str, &str) {
        self.look.as_ref().map_or(("", ""), |l| (&l.label, &l.headsign))
    }
    fn hull(&mut self, polygon: Vec<Vec2>) {
        let r = bounds(&polygon);
        self.bounds = if self.hulls.is_empty() { r } else { union(self.bounds, r) };
        self.hulls.push(polygon)
    }
    fn distance(&self, p: Vec2) -> f32 {
        let mut d = [self.badge, self.sign].into_iter().flatten().map(|r| distance(p, r)).fold(f32::INFINITY, f32::min);
        for poly in &self.hulls {
            let mut inside = false;
            let mut a = poly[poly.len() - 1];
            for &b in poly {
                if (a.y > p.y) != (b.y > p.y) && p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x {
                    inside = !inside;
                }
                let v = b - a;
                let t = ((p - a).dot(v) / v.length_squared().max(1e-8)).clamp(0., 1.);
                d = d.min(p.distance(a + t * v));
                a = b;
            }
            if inside {
                return 0.;
            }
        }
        d
    }
}

#[derive(Default)]
pub struct Vehicles {
    scene: Scene,
    history: FxHashMap<String, History>,
    laid: Vec<Laid>,
    targets: Vec<Target>,
    last: Option<f64>,
    /// Seconds since the frame before, or more where nothing is to glide.
    step: f32,
    bodies: Bodies,
    /// It has the live ones, not what an app tells of.
    is_live: bool,
}
impl Vehicles {
    pub fn live() -> Self {
        Self { is_live: true, ..Default::default() }
    }
    fn show(&mut self, scene: Scene) {
        self.scene = scene;
        self.laid.clear();
        if self.scene.rows.is_empty() {
            self.targets.clear();
            self.history.clear();
            self.last = None;
        }
    }
}
/// One of them for who cannot see it.
#[derive(Serialize)]
struct Said<'a> {
    #[serde(flatten)]
    target: &'a Target,
    label: &'a str,
    headsign: &'a str,
}

#[derive(Serialize)]
struct Hit<'a> {
    id: &'a str,
    distance: f32,
    centre: f32,
    z: usize,
}

impl Layer for Vehicles {
    fn update(&mut self, json: &str) -> bool {
        let Ok(scene) = serde_json::from_str::<Scene>(json) else { return false };
        self.is_live = false;
        self.show(scene);
        true
    }
    fn hit(&self, point: DVec2) -> Option<String> {
        // An accessibility snapshot in logical points, in draw order.
        if point.x < 0. && point.y < 0. {
            let said = |target| {
                let (label, headsign) = Target::words(target);
                Said { target, label, headsign }
            };
            return serde_json::to_string(&self.targets.iter().map(said).collect::<Vec<_>>()).ok();
        }
        let p = point.as_vec2();
        let mut hits: Vec<_> = self
            .targets
            .iter()
            .filter_map(|t| {
                if distance(p, t.bounds) > 22. {
                    return None;
                }
                let distance = t.distance(p);
                (distance <= 22.).then(|| Hit {
                    id: &t.id,
                    distance,
                    z: t.z,
                    centre: p.distance(center(t.badge.unwrap_or(t.bounds))),
                })
            })
            .collect();
        hits.sort_by(|a, b| a.distance.total_cmp(&b.distance).then(b.z.cmp(&a.z)).then(a.centre.total_cmp(&b.centre)));
        if hits.is_empty() {
            None
        } else {
            serde_json::to_string(&hits).ok()
        }
    }
    fn draw(&mut self, frame: &mut Frame<'_>) -> bool {
        let eye = frame.eye;
        self.paint(&eye, frame)
    }
    fn stand(&mut self, world: &mut World<'_>) -> bool {
        let eye = world.eye;
        // (over pictures from the air it is day)
        let dark = world.dark && world.photos.is_none();
        if self.is_live {
            self.show(Scene::of(world.live))
        }
        let mut moves = self.settle(&eye, world.now, world.calm);
        match world.open_now().and_then(|c| c.looked.as_ref()) {
            Some(looked) => moves |= self.look(looked, &eye),
            None => self.history.values_mut().for_each(|h| h.level = None),
        }
        let trains: Vec<_> = (self.laid.iter().filter(|l| !l.coaches.is_empty()))
            .map(|l| {
                let row = &self.scene.rows[l.row];
                Train {
                    coaches: &l.coaches,
                    there: &l.there,
                    bar: l.bar.as_ref(),
                    looks: &row.look.make.looks,
                    colour: row.look.colors[if dark { 3 } else { 0 }],
                }
            })
            .collect();
        moves | self.bodies.stand(world, eye.camera.middle, eye.plane(), &trains, self.scene.strong)
    }
    fn moving(&self, pass: &mut Pass<'_, '_>) {
        self.bodies.draw(pass);
    }
    fn made(&mut self, what: What, id: TileId, file: Option<&[u8]>, stage: &Stage, now: f64) {
        if what == What::Vehicle {
            self.bodies.made(id, file, stage, now);
        }
    }
    /// For measuring, `state`.
    fn tell(&self, part: &str) -> Option<String> {
        (part == "state").then(|| self.bodies.state().to_string())
    }
    fn trim(&mut self) {
        self.bodies.forget(0);
    }
}

/// Where places are on the land.
trait Sight {
    fn camera(&self) -> Camera;
    /// Metres of the land over the plane of the map's middle, if it has any, and whether a hill hides a place.
    fn height(&self, _: Place) -> Option<f64>;
    /// The same of what carries one of this mode that goes there in this direction, metres east and north: a deck, a tunnel's floor
    /// or the land.
    fn way(&self, p: Place, _toward: DVec2, _mode: i32) -> Option<f64> {
        self.height(p)
    }
    /// Where one of this mode hangs that goes there in this direction.
    fn rope(&self, _: Place, _toward: DVec2, _mode: i32) -> Option<Hung> {
        None
    }
    fn is_hidden(&self, _: Place) -> bool;
}
/// The place of a rope, metres over the plane of the map's middle, and which way it goes there: one metre east and north.
#[derive(Clone, Copy)]
struct Hung {
    at: Place,
    z: f64,
    toward: DVec2,
}
impl Sight for Eye<'_> {
    fn camera(&self) -> Camera {
        *self.camera
    }
    fn height(&self, [lat, lon]: Place) -> Option<f64> {
        self.has_land().then(|| Eye::height(self, mercator(lon, lat)))
    }
    fn way(&self, place: Place, toward: DVec2, mode: i32) -> Option<f64> {
        let [lat, lon] = place;
        let p = mercator(lon, lat);
        let up = match Track::of(mode) {
            Some(track) => self.rail(p, toward, track),
            None if mode == BUS => Eye::way(self, p, toward, Goes::Road),
            None => return Sight::height(self, place),
        };
        up.map(|z| z - self.plane()).or_else(|| Sight::height(self, place))
    }
    fn rope(&self, [lat, lon]: Place, toward: DVec2, mode: i32) -> Option<Hung> {
        let hung = (mode == CABLEWAY).then(|| Eye::rope(self, mercator(lon, lat), toward)).flatten()?;
        let [lon, lat] = lon_lat(hung.place);
        Some(Hung { at: [lat, lon], z: hung.sea - self.plane(), toward: hung.toward })
    }
    fn is_hidden(&self, [lat, lon]: Place) -> bool {
        let p = mercator(lon, lat);
        self.has_land() && self.spot(p).is_some() && Eye::is_hidden(self, p)
    }
}

// Separating the drawing primitives also lets the tests exercise the real
// layout without creating a GPU, surface or font server.
trait Canvas {
    fn dark(&self) -> bool;
    fn measure(&mut self, text: &str, size: f32) -> [f32; 2];
    fn text(&mut self, at: Vec2, text: &str, size: f32, ink: Ink, halo: Ink, width: f32);
    fn reserve(&mut self, rect: Rect);
    /// The names that layers before this one have written.
    fn names(&self) -> Vec<Rect> {
        vec![]
    }
    fn tri(&mut self, pts: [Vec2; 3], ink: Ink);
    fn polygon(&mut self, pts: &[Vec2], ink: Ink) {
        if ink[3] == 0 {
            return;
        }
        for pair in pts[1..].windows(2) {
            self.tri([pts[0], pair[0], pair[1]], ink)
        }
    }
    fn line(&mut self, a: Vec2, b: Vec2, width: f32, ink: Ink) {
        let r = (b - a).normalize_or_zero().perp() * width * 0.5;
        self.polygon(&[a - r, b - r, b + r, a + r], ink)
    }
    fn pill(&mut self, r: Rect, radius: f32, ink: Ink) {
        let [l, t, x, b] = r;
        let corners = [
            Vec2::new(x - radius, b - radius),
            Vec2::new(l + radius, b - radius),
            Vec2::new(l + radius, t + radius),
            Vec2::new(x - radius, t + radius),
        ];
        let pts: [Vec2; 24] = std::array::from_fn(|i| {
            corners[i / 6] + radius * Vec2::from_angle((i - i / 6) as f32 * std::f32::consts::PI / 10.)
        });
        self.polygon(&pts, ink)
    }
}

impl Canvas for Frame<'_> {
    fn dark(&self) -> bool {
        self.dark
    }
    fn measure(&mut self, text: &str, size: f32) -> [f32; 2] {
        Frame::measure(self, text, size)
    }
    fn text(&mut self, at: Vec2, text: &str, size: f32, ink: Ink, halo: Ink, width: f32) {
        Frame::text(self, at.to_array(), text, size, ink, halo, width)
    }
    fn reserve(&mut self, rect: Rect) {
        Frame::reserve(self, rect)
    }
    fn names(&self) -> Vec<Rect> {
        Frame::names(self).iter().map(|r| r.map(|v| v as f32)).collect()
    }
    fn tri(&mut self, pts: [Vec2; 3], ink: Ink) {
        self.triangle(pts.map(|p| p.to_array()), ink)
    }
}

struct View {
    camera: Camera,
    world: f64,
    scale: f64,
    clip: DMat4,
    screen: Rect,
}

impl View {
    fn new(camera: Camera) -> Self {
        let world = camera.world();
        let scale = world / (40_075_016.686 * lon_lat(camera.middle)[1].to_radians().cos());
        let screen = [0., 0., camera.size.x as f32, camera.size.y as f32];
        Self { camera, world, scale, clip: camera.clip(), screen }
    }
    fn local(&self, [lat, lon]: Place, z: f64) -> DVec3 {
        ((mercator(lon, lat) - self.camera.middle) * (self.world / self.scale)).extend(z)
    }
    /// The same as the parts of vehicles are told: x to the east, y to the north.
    fn metres(&self, p: Place) -> [f64; 2] {
        let at = self.local(p, 0.);
        [at.x, -at.y]
    }
    fn along(&self, [rear, front]: &[Place; 2]) -> DVec2 {
        DVec2::from(self.metres(*front)) - DVec2::from(self.metres(*rear))
    }
    /// The outline of a part as it is seen, the middle of its roof, and points a metre there.
    fn hull(&self, c: &Coach) -> Option<(Vec<Vec2>, Vec2, f64)> {
        let [a, b] = [c.rear, c.front].map(|[x, y, z]| DVec3::new(x, -y, z));
        let half = (b - a).truncate().perp().normalize_or(DVec2::X).extend(0.) * (c.width / 2.);
        let up = DVec3::Z * c.height;
        let (top, depth) = self.project((a + b) / 2. + up)?;
        let foot = [a - half, a + half, b + half, b - half];
        let mut all: Vec<Vec2> =
            foot.into_iter().chain(foot.map(|p| p + up)).filter_map(|p| Some(self.project(p)?.0)).collect();
        if all.len() < 8 {
            return None;
        }
        all.sort_by(|a, b| a.x.total_cmp(&b.x).then(a.y.total_cmp(&b.y)));
        // (once along its one side, and back along the other)
        let mut out: Vec<Vec2> = vec![];
        for _ in 0..2 {
            let from = out.len();
            for p in &all {
                while out.len() >= from + 2
                    && (out[out.len() - 1] - out[out.len() - 2]).perp_dot(*p - out[out.len() - 1]) <= 0.
                {
                    out.pop();
                }
                out.push(*p);
            }
            out.pop();
            all.reverse();
        }
        Some((out, top, self.scale / depth))
    }
    fn project(&self, p: DVec3) -> Option<(Vec2, f64)> {
        let q = self.clip * (p * self.scale).extend(1.);
        let depth = q.w / self.camera.far();
        if depth <= 0.02 {
            return None;
        }
        let point = Vec2::new((1. + q.x / q.w) as f32, (1. - q.y / q.w) as f32) * self.camera.size.as_vec2() * 0.5;
        point.is_finite().then_some((point, depth))
    }
}

/// Metres under the ground that one lies in a tunnel of which nobody says how deep it is: the land hides it, and it lies under
/// all others where there is none.
const SUNK: f64 = 8.;
/// Metres from the land from which on a way is taken for one on a bridge or in a tunnel.
const OFF: f64 = 2.;
const RAIL: i32 = 1;
const BUS: i32 = 3;
const CABLEWAY: i32 = 7;
/// How much of it is seen there on a map without land, which hides nothing.
const PALE: f32 = 0.5;

/// Brings what one was nearer to what it is to be, in so many seconds.
fn ease(was: &mut f32, goal: bool, step: f32, moves: &mut bool) -> f32 {
    let goal = f32::from(goal);
    *was += (goal - *was).clamp(-step, step);
    *moves |= *was != goal;
    *was
}

impl Scene {
    fn is_marked(&self, row: &Row) -> bool {
        self.focus.as_ref() == Some(&row.id) || self.open.as_ref() == Some(&row.id)
    }
}
impl Row {
    /// It is drawn true to size, not as a mark.
    fn is_close(&self, camera: &Camera) -> bool {
        !self.marker && camera.zoom >= 15.
    }
    /// Where its middle goes, metres east and north; zero: that is not told.
    fn toward(&self, view: &View) -> DVec2 {
        self.cars.get(self.cars.len() / 2).map_or(DVec2::ZERO, |car| view.along(car))
    }
}

impl Vehicles {
    /// Finds out where all of them are now. - Returns: whether something is still on its way.
    fn settle(&mut self, sight: &impl Sight, now: f64, calm: bool) -> bool {
        let view = View::new(sight.camera());
        let d = &self.scene;
        let dt = if calm { 1. } else { self.last.map_or(1., |last| (now - last).clamp(0., 0.1) as f32) };
        (self.last, self.step) = (Some(now), dt);
        self.laid.clear();
        let fade =
            if d.any_zoom || d.focus.is_some() { 1. } else { ((view.camera.zoom - 13.75) * 4.).clamp(0., 1.) as f32 };
        let mut history = FxHashMap::default();
        let mut moves = false;
        for (n, row) in d.rows.iter().enumerate() {
            let h = history.entry(row.id.clone()).or_insert(self.history.remove(&row.id).unwrap_or_default());
            let marked = d.is_marked(row);
            // (what the land hides goes and comes softly; what is under it is seen through it)
            let under = row.tunnel.contains(&true);
            let land = sight.height(row.at);
            // (its way on the map is only roughly that of its rope)
            let hung = sight.rope(row.at, row.toward(&view), row.mode);
            let at = hung.map_or(row.at, |h| h.at);
            let way = hung.map(|h| h.z - row.look.make.arm);
            let way = way.or_else(|| sight.way(row.at, row.toward(&view), row.mode));
            let is_off = way.zip(land).is_some_and(|(way, land)| (way - land).abs() > OFF);
            let is_seen = marked || under || is_off || !sight.is_hidden(at);
            let clear = ease(h.clear.get_or_insert(f32::from(is_seen)), is_seen, dt / 0.25, &mut moves);
            let strength = fade * clear * row.strength.unwrap_or(1.).clamp(0., 1.);
            if strength <= 0. {
                continue;
            }
            let z = way.unwrap_or_default();
            let mut laid = Laid { row: n, at, z, hung, strength, coaches: vec![], bar: None, there: vec![] };
            if row.is_close(&view.camera) {
                let much = strength
                    * if d.aside && !marked {
                        0.3
                    } else if row.stale {
                        0.55
                    } else {
                        1.
                    };
                let is_under = |i: usize| row.tunnel.get(i) == Some(&true);
                if h.tunnel.len() != row.cars.len() {
                    h.tunnel = (0..row.cars.len()).map(|i| f32::from(is_under(i))).collect()
                }
                for (i, was) in h.tunnel.iter_mut().enumerate() {
                    ease(was, is_under(i), dt / 0.35, &mut moves);
                }
                laid.stand(row, h, sight, &view);
                laid.there = (laid.coaches.iter())
                    .map(|c| {
                        let under = h.tunnel.get(c.part).copied().unwrap_or_default();
                        much * if land.is_none() { 1. - (1. - PALE) * under } else { 1. }
                    })
                    .collect();
            }
            self.laid.push(laid);
        }
        self.history = history;
        moves
    }

    /// Where one looks at a level of a station: what is on it stands on its tracks, and what is of another one or of the land is
    /// not in the way. - Returns: whether something is still on its way.
    fn look(&mut self, looked: &Looked, eye: &Eye) -> bool {
        let levels = looked.levels(eye);
        let mut moves = false;
        for laid in self.laid.iter_mut().filter(|l| !l.coaches.is_empty()) {
            let row = &self.scene.rows[laid.row];
            let Some(h) = self.history.get_mut(&row.id) else { continue };
            let part = |[a, b]: [[f64; 3]; 2], under, bar| sight::Part { a, b, under, bar };
            let is_under = |i: usize| row.tunnel.get(i) == Some(&true);
            let coaches = laid.coaches.iter().map(|c| part([c.rear, c.front], is_under(c.part), false));
            let parts: Vec<_> = coaches.chain(laid.bar.iter().map(|b| part([b.rear, b.front], false, true))).collect();
            let seen = sight::Vehicle {
                marked: self.scene.is_marked(row),
                on: h.level.unwrap_or_default(),
                since: h.level.map_or(-1., |_| self.step.into()),
                parts: &parts,
            };
            let seen = sight::seen(&levels, looked.is_left, &seen);
            h.level = Some(seen.on);
            moves |= seen.on != seen.goal;
            laid.strength *= seen.badge as f32;
            let up = seen.parts.first().map_or(0., |s| s.z[0] - parts[0].a[2]);
            laid.z += up;
            for ((c, there), s) in laid.coaches.iter_mut().zip(&mut laid.there).zip(&seen.parts) {
                (c.rear[2], c.front[2]) = (s.z[0], s.z[1]);
                // (on its level nothing is over it: it is not pale as in a tunnel)
                let pale = if eye.has_land() { 1. } else { h.tunnel.get(c.part).map_or(1., |t| 1. - (1. - PALE) * t) };
                let clear = 1. + (1. / pale - 1.) * s.lifted[0].min(s.lifted[1]) as f32;
                *there *= clear * s.there as f32;
            }
            if let (Some(bar), Some(s)) = (&mut laid.bar, seen.parts.get(laid.coaches.len())) {
                (bar.rear[2], bar.front[2]) = (s.z[0], s.z[1]);
                if s.there <= 0. {
                    laid.bar = None;
                }
            }
        }
        moves
    }

    fn paint(&mut self, sight: &impl Sight, canvas: &mut impl Canvas) -> bool {
        let view = View::new(sight.camera());
        let d = &self.scene;
        self.targets.clear();
        let mut pending = false;
        let mut signs = vec![];
        let mut taken = canvas.names();
        for laid in &self.laid {
            let row = &d.rows[laid.row];
            let (marked, z) = (d.is_marked(row), laid.z);
            let aside = d.aside && !marked;
            let mut target = Target { id: row.id.clone(), look: Some(row.look.clone()), ..Default::default() };
            let (mut spots, mut lift) = (vec![], 0f32);
            let close = row.is_close(&view.camera);
            for (_, c) in laid.coaches.iter().enumerate().filter(|(i, _)| laid.there[*i] > 0.) {
                let Some((hull, top, scale)) = view.hull(c) else { continue };
                if distance(top, view.screen) as f64 > 100. + (c.width + 40.) * scale {
                    continue;
                }
                target.hull(hull);
                spots.push(top);
                lift = lift.max((c.width * scale * 0.5) as f32);
            }
            if spots.iter().any(|&p| distance(p, view.screen) == 0.) {
                spots.retain(|&p| distance(p, view.screen) == 0.);
            }
            if !close {
                let Some((at, _)) = view.project(view.local(laid.at, z)) else { continue };
                if overlap(grow(view.screen, 100.), rect(at, 1., 1.)) {
                    spots.push(at);
                }
            }
            if spots.is_empty() {
                continue;
            }
            let carried = d.carried.as_ref() == Some(&row.id);
            if let Some((at, _)) = d.seat.filter(|_| carried).and_then(|seat| view.project(view.local(seat, z))) {
                spots = vec![at];
            }
            let n = self.targets.len();
            if let Some(platform) = &row.platform {
                platform.draw(&view, row, z, canvas)
            }
            if !(close && aside) {
                let opacity = laid.strength
                    * if aside {
                        0.3
                    } else if row.stale {
                        0.45
                    } else {
                        1.
                    };
                let was = self.history.get_mut(&row.id).and_then(|h| h.room.take());
                let zoom = view.camera.zoom;
                signs.push(signs::Sign::new(canvas, zoom, row, n, marked, spots, lift, opacity, carried, was));
            }
            self.targets.push(target);
        }
        signs::place(
            canvas,
            view.screen,
            signs,
            &mut self.history,
            &mut self.targets,
            &mut taken,
            d.strong,
            self.step,
            &mut pending,
        );
        self.targets.retain(|t| t.badge.is_some() || !t.hulls.is_empty());
        for (fix, gps) in [(&d.estimated, false), (&d.gps, true)] {
            if let Some(fix) = fix {
                fix.draw(sight, canvas, &view, gps)
            }
        }
        pending
    }
}

impl Laid {
    /// Puts its parts where they are.
    fn stand(&mut self, row: &Row, h: &mut History, sight: &impl Sight, view: &View) {
        let make = &row.look.make;
        // (far beside the picture nothing of it is seen; behind the eye it can be long enough to reach into it)
        let near = view.project(view.local(self.at, self.z));
        let scale = near.map_or(view.scale, |(_, depth)| view.scale / depth);
        if near.is_some_and(|(at, _)| distance(at, view.screen) as f64 > 100. + make.length().max(20.) * scale) {
            return;
        }
        let wider = make.wider(view.camera.zoom, scale);
        if row.cars.is_empty() {
            self.coaches = vec![Lie::disc(row.mode, make, view.metres(self.at), self.z, wider)];
            return;
        }
        let mut cars: Vec<_> = row.cars.iter().map(|c| c.map(|p| view.metres(p))).collect();
        let mut seas: Vec<_> = (row.cars.iter().zip(&h.tunnel))
            .map(|(car, under)| {
                let (sunk, toward) = (SUNK * f64::from(*under), view.along(car));
                car.map(|p| {
                    let land = sight.height(p).unwrap_or_default();
                    let way = sight.way(p, toward, row.mode).unwrap_or(land);
                    // (its track may lie beside the one the engine knows the tunnel of)
                    Some(if way < land - OFF { way } else { way - sunk })
                })
            })
            .collect();
        if let Some(hung) = self.hung {
            for (car, (ends, seas)) in row.cars.iter().zip(cars.iter_mut().zip(&mut seas)) {
                let middle = [0, 1].map(|i| (car[0][i] + car[1][i]) / 2.);
                let hung = sight.rope(middle, view.along(car), row.mode).unwrap_or(hung);
                let (at, half) = (DVec2::from(view.metres(hung.at)), hung.toward * view.along(car).length() / 2.);
                (*ends, *seas) = ([at - half, at + half].map(|p| p.to_array()), [Some(hung.z - make.arm); 2]);
            }
        }
        let stood = Lie {
            mode: row.mode,
            make,
            cars: &cars,
            seen: row.seen.unwrap_or([0, row.cars.len()]),
            seas: Some(&seas),
            roped: self.hung.is_some(),
            before: h.up,
            survey: None,
            wider,
            doors: view.camera.zoom >= 17.,
        }
        .stand();
        (h.up, self.coaches, self.bar) = (stood.up, stood.coaches, stood.bar);
    }
}

impl Platform {
    fn draw(&self, view: &View, row: &Row, z: f64, canvas: &mut impl Canvas) {
        if view.camera.zoom < 17. || view.local(self.to, 0.).distance(view.local(row.at, 0.)) > 90. {
            return;
        }
        let (ink, halo) = if canvas.dark() { (0xd4dce0, 0x16191e) } else { (0x3b4c53, 0xffffff) };
        let point = |p| view.project(view.local(p, z)).map(|(a, _)| a);
        for (letter, p) in &self.sectors {
            if let Some(at) = point(*p) {
                canvas.text(at, letter, 12., color(ink, 1.), color(halo, 1.), 1.5)
            }
        }
    }
}
fn color(hex: u32, alpha: f32) -> Ink {
    [(hex >> 16) as u8, (hex >> 8) as u8, hex as u8, (alpha * 255.).round() as u8]
}
fn center([l, t, r, b]: Rect) -> Vec2 {
    Vec2::new((l + r) / 2., (t + b) / 2.)
}
fn rect(p: Vec2, w: f32, h: f32) -> Rect {
    [p.x - w / 2., p.y - h / 2., p.x + w / 2., p.y + h / 2.]
}
fn grow([l, t, r, b]: Rect, d: f32) -> Rect {
    [l - d, t - d, r + d, b + d]
}
fn overlap(a: Rect, b: Rect) -> bool {
    a[0] < b[2] && a[2] > b[0] && a[1] < b[3] && a[3] > b[1]
}
fn union(a: Rect, b: Rect) -> Rect {
    [a[0].min(b[0]), a[1].min(b[1]), a[2].max(b[2]), a[3].max(b[3])]
}
fn bounds(p: &[Vec2]) -> Rect {
    p.iter().fold([f32::MAX, f32::MAX, f32::MIN, f32::MIN], |r, p| union(r, [p.x, p.y, p.x, p.y]))
}
fn distance(p: Vec2, [l, t, r, b]: Rect) -> f32 {
    (l - p.x).max(p.x - r).max(0.).hypot((t - p.y).max(p.y - b).max(0.))
}
#[cfg(test)]
mod tests;
