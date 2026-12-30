//! The moving map layer. Input is geographic, rear first, in the same [latitude,
//! longitude] convention as vehicle_map::Body. Camera changes never require a
//! new timetable sample. Only the last completed picture can answer a tap.
mod body;
mod fleet;
mod follow;
mod signs;

use crate::{
    art::Art,
    layers::{Frame, Layer},
    lon_lat, mercator, Camera,
};
use glam::{DMat4, DVec2, DVec3, Vec2};
use rustc_hash::FxHashMap;
use serde::{Deserialize, Serialize};
use signs::Room;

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
    aside: bool,
    stale: bool,
    any_zoom: bool,
    reduced: bool,
    /// More contrast was asked for.
    strong: bool,
    // Portion already painted by the terrain model pass, during its transition.
    terrain: f32,
    taken: Vec<Rect>,
    /// Where the operators' own vehicles are, `<art><file>.svm`; without it they are plain shapes.
    art: Option<String>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Row {
    #[serde(default)]
    marker: bool,
    id: String,
    mode: i32,
    at: Place,
    /// Background, foreground, daylight and night line colours, 0xRRGGBB.
    colors: [u32; 4],
    #[serde(default)]
    label: String,
    #[serde(default)]
    headsign: String,
    #[serde(default)]
    live: bool,
    #[serde(default)]
    extra: bool,
    #[serde(default)]
    stale: bool,
    #[serde(default)]
    strength: Option<f32>,
    #[serde(default)]
    make: Make,
    #[serde(default)]
    cars: Vec<[Place; 2]>,
    #[serde(default)]
    seen: Option<[usize; 2]>,
    #[serde(default)]
    tunnel: Vec<bool>,
    /// Metres over the plane of the map's middle, of each car's two ends and of all of it: where a host knows bridges and
    /// tunnels. Without them it stands on the land as the map has it, and goes behind hills.
    #[serde(default)]
    heights: Vec<[f64; 2]>,
    #[serde(default)]
    z: Option<f64>,
    #[serde(default)]
    behind: bool,
    #[serde(default)]
    hidden: Vec<bool>,
    #[serde(default)]
    platform: Option<Platform>,
}

#[derive(Default, Deserialize)]
#[serde(default)]
struct Platform {
    to: Place,
    sectors: Vec<(String, Place)>,
    lines: Vec<Vec<Place>>,
}

#[derive(Default, Deserialize)]
#[serde(default)]
struct Make {
    width: f64,
    cabs: u8,
    gap: f64,
    road: bool,
    hangs: bool,
    #[serde(rename = "facesUp")]
    faces_up: bool,
    looks: Vec<Look>,
    parts: Vec<f64>,
    doors: Vec<f64>,
}

#[derive(Deserialize)]
struct Look {
    width: f64,
    height: f64,
    colour: Option<u32>,
    joined: bool,
    /// "sbb-rabe511/end": the file and its name in there.
    #[serde(default)]
    model: String,
    #[serde(default)]
    turned: bool,
}

#[derive(Default)]
struct History {
    room: Option<Room>,
    tunnel: Vec<f32>,
    /// How much of each part has gone, as from the plan of another level.
    gone: Vec<f32>,
    /// How much of it is before the land; nothing: it has just come.
    clear: Option<f32>,
}

/// A badge and the actual projected hulls of the visible parts, including
/// the sides on a tilted map. Holes between cars are not tappable.
#[derive(Serialize, Default)]
struct Target {
    id: String,
    z: usize,
    badge: Option<Rect>,
    sign: Option<Rect>,
    bounds: Rect,
    #[serde(skip)]
    hulls: Vec<Vec<Vec2>>,
}

impl Target {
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
    targets: Vec<Target>,
    last: Option<f64>,
    fleet: fleet::Fleet,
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
        self.scene = scene;
        if self.scene.rows.is_empty() {
            self.targets.clear();
            self.history.clear();
            self.last = None;
        }
        true
    }
    fn hit(&self, point: DVec2) -> Option<String> {
        // An accessibility snapshot in logical points, in draw order.
        if point.x < 0. && point.y < 0. {
            return serde_json::to_string(&self.targets).ok();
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
        self.paint(frame)
    }
    fn file(&mut self, address: &str, file: Option<&[u8]>, art: &mut Art, now: f64) {
        self.fleet.came(address, file, art, now)
    }
}

// Separating the drawing primitives also lets the tests exercise the real
// layout without creating a GPU, surface or font server.
trait Canvas {
    fn camera(&self) -> Camera;
    fn time(&self) -> f64;
    fn dark(&self) -> bool;
    fn measure(&mut self, text: &str, size: f32) -> [f32; 2];
    fn text(&mut self, at: Vec2, text: &str, size: f32, ink: Ink, halo: Ink, width: f32);
    fn reserve(&mut self, rect: Rect);
    /// Metres of the land over the plane of the map's middle, if it has any, and whether a hill hides a place.
    fn height(&self, _: Place) -> Option<f64> {
        None
    }
    fn is_hidden(&self, _: Place) -> bool {
        false
    }
    /// The names that layers before this one have written.
    fn names(&self) -> Vec<Rect> {
        vec![]
    }
    fn tri(&mut self, pts: [Vec2; 3], ink: Ink);
    /// Whether a picture is there, and which generation of them this is.
    fn art(&self, name: &str) -> (bool, u32);
    fn ask(&mut self, address: String);
    fn picture(&mut self, name: &str, corners: [Vec2; 3], alpha: f32);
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
    fn camera(&self) -> Camera {
        *self.camera
    }
    fn time(&self) -> f64 {
        self.now
    }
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
    fn height(&self, [lat, lon]: Place) -> Option<f64> {
        self.eye.has_land().then(|| Frame::height(self, mercator(lon, lat)))
    }
    fn is_hidden(&self, [lat, lon]: Place) -> bool {
        let p = mercator(lon, lat);
        self.eye.has_land() && self.eye.spot(p).is_some() && self.see(p).is_none()
    }
    fn names(&self) -> Vec<Rect> {
        Frame::names(self).iter().map(|r| r.map(|v| v as f32)).collect()
    }
    fn tri(&mut self, pts: [Vec2; 3], ink: Ink) {
        self.triangle(pts.map(|p| p.to_array()), ink)
    }
    fn art(&self, name: &str) -> (bool, u32) {
        (self.art.has(name), self.art.age)
    }
    fn ask(&mut self, address: String) {
        Frame::ask(self, address)
    }
    fn picture(&mut self, name: &str, corners: [Vec2; 3], alpha: f32) {
        Frame::picture(self, name, corners.map(|p| p.to_array()), (alpha * 255.).round() as u8)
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

impl Vehicles {
    fn paint(&mut self, canvas: &mut impl Canvas) -> bool {
        let view = View::new(canvas.camera());
        let d = &self.scene;
        let dt = if d.reduced { 1. } else { self.last.map_or(1., |last| (canvas.time() - last).clamp(0., 0.1) as f32) };
        self.last = Some(canvas.time());
        self.targets.clear();
        let fade =
            if d.any_zoom || d.focus.is_some() { 1. } else { ((view.camera.zoom - 13.75) * 4.).clamp(0., 1.) as f32 };
        let mut history = FxHashMap::default();
        let mut pending = false;
        let mut bodies = vec![];
        let mut signs = vec![];
        let mut taken = canvas.names();
        taken.extend(&d.taken);
        for row in &d.rows {
            let marked = d.focus.as_ref() == Some(&row.id) || d.open.as_ref() == Some(&row.id);
            let aside = d.aside && !marked;
            let stale = d.stale || row.stale;
            let mut h = self.history.remove(&row.id).unwrap_or_default();
            // (what the land hides goes and comes softly; what is under it is seen through it)
            let lies = row.z.is_none() && row.heights.is_empty();
            let under = row.tunnel.contains(&true);
            let behind = row.behind || lies && !marked && !under && canvas.is_hidden(row.at);
            let goal = f32::from(!behind || marked || under);
            let clear = h.clear.map_or(goal, |was| was + (goal - was).clamp(-dt / 0.25, dt / 0.25));
            h.clear = Some(clear);
            pending |= clear != goal;
            let strength = fade * clear * row.strength.unwrap_or(1.).clamp(0., 1.);
            if strength <= 0. {
                history.insert(row.id.clone(), h);
                continue;
            }
            let z = row.z.or_else(|| canvas.height(row.at)).unwrap_or_default();
            let mut target = Target { id: row.id.clone(), ..Default::default() };
            let mut spots = vec![];
            let alpha = strength
                * if aside {
                    0.3
                } else if stale {
                    0.55
                } else {
                    1.
                };
            let mut lift = 0.;
            let close = !row.marker && view.camera.zoom >= 15.;
            if close {
                let alpha = alpha * (1. - d.terrain.clamp(0., 1.));
                let art = alpha > 0. && self.fleet.has(d.art.as_deref(), &row.make, canvas);
                let on_land: Vec<_> = if lies {
                    row.cars.iter().map_while(|car| Some([canvas.height(car[0])?, canvas.height(car[1])?])).collect()
                } else {
                    vec![]
                };
                let mut builder = body::Builder {
                    view: &view,
                    row,
                    z,
                    heights: if lies { &on_land } else { &row.heights },
                    alpha,
                    under: false,
                    art,
                    dark: canvas.dark(),
                    target: &mut target,
                    spots: &mut spots,
                    shapes: &mut bodies,
                };
                lift = builder.build(&mut h, dt, &mut pending);
            }
            if !close || row.cars.is_empty() {
                let Some((at, depth)) = view.project(view.local(row.at, z)) else { continue };
                if !overlap(grow(view.screen, 100.), rect(at, 1., 1.)) {
                    continue;
                }
                spots.push(at);
                if close {
                    let r = (row.make.width * view.scale * 0.8 / depth).clamp(3., 60.) as f32;
                    lift = r;
                    let poly = (0..20)
                        .map(|i| at + Vec2::from_angle(i as f32 * std::f32::consts::PI / 10.) * r)
                        .collect::<Vec<_>>();
                    target.hull(poly.clone());
                    bodies.push(body::Shape {
                        depth,
                        points: poly,
                        art: None,
                        ink: color(row.colors[if canvas.dark() { 3 } else { 0 }], alpha * (1. - d.terrain)),
                        under: false,
                    });
                }
            }
            if spots.is_empty() {
                continue;
            }
            let n = self.targets.len();
            if let Some(platform) = &row.platform {
                platform.draw(&view, row, z, canvas)
            }
            if !(close && aside) {
                let opacity = strength
                    * if aside {
                        0.3
                    } else if stale {
                        0.45
                    } else {
                        1.
                    };
                signs.push(signs::Sign::new(
                    canvas,
                    row,
                    n,
                    marked,
                    spots,
                    lift,
                    opacity,
                    d.carried.as_ref() == Some(&row.id),
                    h.room.take(),
                ));
            }
            self.targets.push(target);
            history.insert(row.id.clone(), h);
        }
        // (what is in a tunnel lies under all the others, also where it is nearer)
        bodies.sort_by(|a, b| b.under.cmp(&a.under).then(b.depth.total_cmp(&a.depth)));
        for shape in bodies {
            match shape.art {
                Some(name) => canvas.picture(name, [0, 1, 2].map(|i| shape.points[i]), shape.ink[3] as f32 / 255.),
                None => canvas.polygon(&shape.points, shape.ink),
            }
        }
        signs::place(canvas, signs, &mut history, &mut self.targets, &mut taken, d.strong, dt, &mut pending);
        self.targets.retain(|t| t.badge.is_some() || !t.hulls.is_empty());
        if let Some(fix) = &d.estimated {
            fix.draw(canvas, &view, false)
        }
        if let Some(fix) = &d.gps {
            fix.draw(canvas, &view, true)
        }
        self.history = history;
        pending
    }
}

impl Platform {
    fn draw(&self, view: &View, row: &Row, z: f64, canvas: &mut impl Canvas) {
        if view.camera.zoom < 17. || view.local(self.to, 0.).distance(view.local(row.at, 0.)) > 90. {
            return;
        }
        let (ink, halo) = if canvas.dark() { (0xd4dce0, 0x16191e) } else { (0x3b4c53, 0xffffff) };
        let point = |p| view.project(view.local(p, z)).map(|(a, _)| a);
        for line in &self.lines {
            for pair in line.windows(2) {
                if let (Some(a), Some(b)) = (point(pair[0]), point(pair[1])) {
                    canvas.line(a, b, 1., color(ink, 0.7))
                }
            }
        }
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
