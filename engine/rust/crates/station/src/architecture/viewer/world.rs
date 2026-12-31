//! Build the same world in overview and at eye level. GLES switches the two
//! passes with a uniform. Other renderers keep just the requested pass.
use super::{mesh::*, station::*, way::*, *};
use std::collections::{HashMap, HashSet};
mod connectors;
pub(super) mod props;
mod track;
#[derive(Deserialize, Default)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct World {
    pub station: Handle,
    #[serde(default)]
    pub route: Route,
    /// Draw only what lies round the way.
    #[serde(default)]
    pub focused: bool,
    /// Lay the way and find what hides the view from it, and nothing else.
    #[serde(default)]
    pub way_only: bool,
    #[serde(default)]
    pub centre: Point,
    #[serde(default)]
    pub compact: bool,
    /// Rails are lines that know how wide they are (`rails`), and lines on the edges of upright faces know those (`Mesh::rim`),
    /// which have no alpha then: whoever draws them sees to it that they stay whole far away.
    #[serde(skip)]
    pub strokes: bool,
    #[serde(default)]
    pub pov: bool,
    /// Another height for the overview than the usual one.
    pub stretch: Option<f64>,
    #[serde(default)]
    pub buildings: bool,
    /// Whole sRGB numbers by name. A name of `COLOURS` that is missing is an error.
    #[serde(default)]
    pub colors: HashMap<String, i64>,
    #[serde(skip)]
    focus: Option<Focus>,
}
/// What every host has a colour for. `upper` (decks over the street) and `platform` (their areas) are up to it.
pub const COLOURS: [&str; 27] = [
    "top",
    "deep",
    "wall",
    "kerb",
    "glass",
    "glassEdge",
    "track",
    "rail",
    "step",
    "riser",
    "up",
    "down",
    "both",
    "truss",
    "handrail",
    "room",
    "outline",
    "shop",
    "food",
    "service",
    "toilets",
    "eyeWall",
    "ceil",
    "floor",
    "bed",
    "steel",
    "route",
];
impl std::ops::Deref for World {
    type Target = Station;
    fn deref(&self) -> &Station {
        &self.station
    }
}
/// The floors of the way, and the ground within 40 m of it.
#[derive(Serialize, Deserialize, Clone)]
pub struct Focus {
    pub levels: Vec<f64>,
    #[serde(rename = "box")]
    pub area: [f64; 4],
}
impl Focus {
    fn reaches(&self, [x, y]: Point, r: f64) -> bool {
        let [l, b, u, t] = self.area;
        x >= l - r && x <= u + r && y >= b - r && y <= t + r
    }
}
/// A name in the scene. The host styles and translates it, and may raise its priority.
#[derive(Serialize, Deserialize, Clone)]
pub struct Label {
    pub kind: String,
    pub text: String,
    pub x: f64,
    pub y: f64,
    pub z: f64,
    pub level: f64,
    /// Metres of the anchor over the floor.
    pub up: f64,
    pub priority: u8,
    /// How far away it is still of use, 0 for everywhere.
    pub near: u16,
    /// The closed room that it stands in, whose walls do not hide it.
    pub room: Option<usize>,
    /// Away from the way, which a view of only its surroundings leaves out.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub aside: bool,
}
/// What there is besides the triangles.
#[derive(Serialize)]
pub struct Scene {
    fills: Vec<Value>,
    pub labels: Vec<Label>,
    pub way: Option<Way>,
    pub focus: Option<Focus>,
    /// East, up and south from the model's own middle, and the same of the far corner.
    #[serde(rename = "box")]
    pub area: [f64; 6],
}
#[derive(Deserialize, Default)]
#[serde(default, rename_all = "camelCase")]
pub(super) struct Solid {
    pub levels: Vec<Floor>,
    pub slabs: Vec<FloorSlab>,
    pub walls: Vec<Wall>,
    pub rooms: Vec<RoomData>,
    pub pins: Vec<Marker>,
    pub connectors: Vec<Passage>,
    pub tracks: Vec<Track>,
    pub shell: Vec<Shell>,
    pub labels: Vec<Marker>,
    pub av: Option<Survey>,
}
/// A ticket machine, a toilet and the like, by its kind.
#[derive(Deserialize)]
pub(super) struct Place {
    kind: String,
    level: f64,
    xy: Point,
}
#[derive(Deserialize)]
pub(super) struct Floor {
    pub id: f64,
    z: f64,
    #[serde(default)]
    name: String,
}
#[derive(Deserialize)]
pub(super) struct FloorSlab {
    level: f64,
    z: f64,
    rings: Vec<Line>,
}
#[derive(Deserialize, Default)]
#[serde(default)]
pub(super) struct Wall {
    pub level: f64,
    pub z: f64,
    pub line: Line,
    pub kind: String,
}
#[derive(Deserialize, Default)]
#[serde(default)]
pub(super) struct RoomData {
    pub level: f64,
    pub z: f64,
    pub ring: Line,
    pub kind: String,
    pub name: String,
    pub height: f64,
}
#[derive(Deserialize, Default)]
#[serde(default)]
pub(super) struct Marker {
    level: f64,
    z: f64,
    x: f64,
    y: f64,
    kind: String,
    text: String,
    name: String,
}
#[derive(Deserialize, Default)]
#[serde(default)]
pub(super) struct Passage {
    kind: String,
    pts: Vec<V>,
    width: f64,
    dir: Option<String>,
    steps: Option<usize>,
    xy: Option<Point>,
    pub zs: Vec<f64>,
    steep: bool,
}
#[derive(Deserialize)]
pub(super) struct Track {
    /// The floor of its platforms, or for a tram the one it runs on.
    pub level: f64,
    z: f64,
    line: Line,
    kind: Option<String>,
}
#[derive(Deserialize, Default)]
#[serde(default)]
pub(super) struct Shell {
    kind: String,
    ring: Line,
    holes: Vec<Line>,
    base: f64,
    top: f64,
    name: String,
}
#[derive(Deserialize, Default)]
#[serde(default)]
pub(super) struct Survey {
    pub walls: Vec<Wall>,
    pub fills: Vec<Block>,
    pub pillars: Vec<Block>,
    pub canopies: Vec<Block>,
}
#[derive(Deserialize)]
pub(super) struct Block {
    pub level: f64,
    pub ring: Line,
    pub top: Option<f64>,
}
#[derive(Deserialize)]
pub(super) struct Roof {
    positions: Vec<f64>,
    indices: Vec<usize>,
    kind: String,
}
impl Roof {
    fn triangles(&self) -> impl Iterator<Item = [V; 3]> + '_ {
        self.indices.as_chunks::<3>().0.iter().filter_map(|idx| {
            let at = |i: usize| {
                let a = idx[i].checked_mul(3)?;
                self.positions.get(a..)?.get(..3)?.try_into().ok()
            };
            Some([at(0)?, at(1)?, at(2)?])
        })
    }
}
pub(super) fn covers(rings: &[Line], at: Point) -> bool {
    rings.first().is_some_and(|r| inside(at, r)) && !rings.iter().skip(1).any(|r| inside(at, r))
}
fn centre(r: &Line) -> Point {
    r.iter().fold([0.; 2], |v, &p| add(v, p, 1. / r.len() as f64))
}
fn sides(face: &Face) -> impl Iterator<Item = Segment> + '_ {
    face.sides.as_chunks::<4>().0.iter().map(|&[x, y, u, v]| [[x, y], [u, v]])
}
fn prism(m: &mut Mesh, rings: &[Line], low: f64, high: f64, c: u32) {
    let face = Face::new(rings, &[], true);
    m.surface(&face, high, false, c);
    m.surface(&face, low, true, c);
    for [a, b] in sides(&face) {
        m.quad(p(a, low), p(b, low), p(b, high), p(a, high), tint(c, 0, 0.15))
    }
}
fn wall(m: &mut Mesh, [a, b]: Segment, h: f64, top: f64, c: u32, scale: f64) {
    let w = len(sub(b, a)) / scale;
    m.panel([p(a, h), p(b, h), p(b, top), p(a, top)], c, [[0., 0.], [w, 0.], [w, 1.], [0., 1.]])
}
fn tagged_wall(m: &mut Mesh, ab: Segment, z: f64, h: f64, c: u32, kind: f64) {
    m.mat = kind + h.clamp(0., 9.8) * 0.1;
    m.foot = Some(z);
    wall(m, ab, z, z + h, c, if kind == 2. { 1.2 } else { 2. });
    m.mat = 0.;
    m.foot = None;
}
fn line_group(m: &mut Mesh) {
    m.use_group("lines");
    m.alpha = Some(0.35);
    m.mat = 7.;
    m.aux = 0.42;
}
fn line(m: &mut Mesh, a: V, b: V, c: u32) {
    line_group(m);
    m.line(a, b, c);
}
/// The outline over a wall or the side of a floor.
struct Rim {
    /// How high the face is, and what colour it has.
    high: f64,
    face: u32,
    /// Only from the right of the line is it to be seen.
    is_side: bool,
}
fn glass(m: &mut Mesh, mine: bool) {
    m.use_group(if mine { "wayGlass" } else { "glass" });
    m.alpha = Some(0.32);
    m.aux = -1.;
}
impl World {
    fn c(&self, k: &str) -> u32 {
        self.colors.get(k).copied().unwrap_or(0xaaaaaa) as u32
    }
    /// The floor that a level belongs to: the nearest, halfway the one further from the street.
    fn storey(&self, level: f64) -> f64 {
        let far = |l: &&Floor| ((l.id - level).abs(), -l.id.abs());
        let floors = self.solid.levels.iter().filter(|l| l.id.is_finite());
        floors.min_by(|a, b| far(a).partial_cmp(&far(b)).unwrap_or(std::cmp::Ordering::Equal)).map_or(level, |l| l.id)
    }
    fn shown(&self, id: f64) -> bool {
        self.focus.as_ref().is_none_or(|f| f.levels.contains(&self.storey(id)))
    }
    fn near(&self, at: Point, r: f64) -> bool {
        self.focus.as_ref().is_none_or(|f| f.reaches(at, r))
    }
    fn visible(&self, line: &Line) -> bool {
        self.focus.as_ref().is_none_or(|&Focus { area: [x, y, u, v], .. }| {
            let [l, b, r, t] = bounds(line);
            l <= u && r >= x && b <= v && t >= y
        })
    }
    fn floor(&self, z: f64) -> f64 {
        self.solid.levels.iter().min_by(|a, b| (a.z - z).abs().total_cmp(&(b.z - z).abs())).map_or(0., |l| l.id)
    }
    fn plan(&self) -> Plan {
        let s = &self.solid;
        let mut plan = Plan {
            // What a way needs of the floors does not depend on who laid it.
            detail: self.compact || self.pov || self.way_only || !self.route.laid && !self.route.points.is_empty(),
            overview: !self.way_only && (self.compact || !self.pov),
            ..Default::default()
        };
        for f in &s.levels {
            let id = f.id;
            let mut l = Level { id, z: f.z, hidden: !self.shown(id), ..Default::default() };
            for slab in s.slabs.iter().filter(|a| a.level == id && !a.rings.is_empty()) {
                l.slabs.push(Slab { rings: slab.rings.clone(), z: slab.z, hidden: !self.visible(&slab.rings[0]) })
            }
            for w in &s.walls {
                if w.level == id && (w.kind == "wall" || id >= 0. && w.kind == "edge") && self.visible(&w.line) {
                    l.walls.push(w.line.clone())
                }
            }
            for (i, r) in s.rooms.iter().enumerate() {
                if r.level == id && self.visible(&r.ring) {
                    l.rooms.push(Room { i, ring: r.ring.clone() })
                }
            }
            for (i, pin) in s.pins.iter().enumerate() {
                let at = [pin.x, pin.y];
                if pin.level == id && self.near(at, 0.) {
                    l.pins.push(Pin { i, at })
                }
            }
            for t in &s.tracks {
                if t.level == id {
                    l.track |= t.kind.as_deref() != Some("tram");
                    l.tracks.push(t.line.clone());
                }
            }
            if let Some(av) = &s.av {
                for w in &av.walls {
                    if w.level == id && self.visible(&w.line) {
                        l.measured.push(w.line.clone())
                    }
                }
                for b in &av.fills {
                    if b.level == id && self.visible(&b.ring) {
                        l.fills.push(b.ring.clone())
                    }
                }
            }
            plan.levels.push(l)
        }
        for c in &s.connectors {
            if let Some([x, y]) = c.xy {
                if let (Some(lo), Some(hi)) = (c.zs.first(), c.zs.last()) {
                    plan.lifts.push([x, y, *lo, *hi])
                }
            } else {
                plan.connectors.push(Connector {
                    pts: c.pts.clone(),
                    width: if c.width > 0. { c.width } else { 1.5 },
                    ramp: c.kind == "ramp",
                    hidden: !c.pts.iter().any(|&q| self.near(xy(q), 0.)),
                })
            }
        }
        plan.nodes = self.nodes.clone();
        plan.links = self.links.clone();
        plan.route = self.route.points.iter().map(|&[x, y, level, z, _]| [x, y, level, z]).collect();
        plan
    }

    pub fn of(station: Handle) -> Self {
        Self { station, ..Self::default() }
    }
    pub fn walls(&self) -> Vec<(f64, Vec<Segment>)> {
        self.plan().walls()
    }
    /// The obstacles of every floor by its height, for somebody who stands there.
    pub fn sight(self, route: Route) -> station::Sight {
        let world = Self { pov: true, route, ..self };
        let (plan, lifts) = (world.plan(), world.route.lifts());
        plan.levels.iter().map(|l| (l.z, world.obstacles(l, &plan.storey(l), &lifts))).collect()
    }

    pub fn build(self) -> Result<Vec<u8>, String> {
        let way_only = self.way_only;
        let (scene, mesh) = self.scene()?;
        if way_only {
            return Ok(packet(json!({"way": scene.way, "focus": scene.focus}), &[]));
        }
        Ok(mesh.finish(json!(scene)))
    }
    pub fn scene(mut self) -> Result<(Scene, Mesh), String> {
        let missing: Vec<_> = COLOURS.into_iter().filter(|&k| !self.way_only && !self.colors.contains_key(k)).collect();
        if !missing.is_empty() {
            return Err(format!("no colour for {}", missing.join(", ")));
        }
        let around = self.around();
        self.focus = around.clone().filter(|_| self.focused);
        let plan = self.plan();
        let mut storeys: Vec<_> = plan.levels.iter().filter(|l| !l.hidden).map(|l| (l, plan.storey(l))).collect();
        let lifts = self.route.lifts();
        let way = self.way(&storeys, &lifts);
        if self.way_only {
            return Ok((
                Scene { fills: vec![], labels: vec![], way, focus: self.focus, area: [0.; 6] },
                Mesh::default(),
            ));
        }
        let mut m = Mesh::new(self.compact, self.centre);
        let mut fills = vec![];
        let mut labels = Vec::<Label>::new();
        let mut box3 =
            [f64::INFINITY, f64::INFINITY, f64::INFINITY, f64::NEG_INFINITY, f64::NEG_INFINITY, f64::NEG_INFINITY];
        let mut extend = |[x, y, z]: V| {
            for (i, v) in [x, z, -y].into_iter().enumerate() {
                box3[i] = box3[i].min(v);
                box3[i + 3] = box3[i + 3].max(v)
            }
        };
        let s = &self.solid;
        for slab in &s.slabs {
            for &q in slab.rings.first().into_iter().flatten() {
                extend(p(q, slab.z))
            }
        }
        if self.layout || s.slabs.is_empty() {
            for t in &s.tracks {
                for &q in &t.line {
                    extend(p(q, t.z))
                }
            }
            for a in &s.labels {
                extend([a.x, a.y, a.z])
            }
            if s.tracks.is_empty() && s.labels.is_empty() {
                for &[x, y, _, z] in &plan.nodes {
                    extend([x, y, z])
                }
            }
        }
        if !box3[0].is_finite() {
            box3 = [-100., 0., -100., 100., 0., 100.]
        }
        box3[4] += 3.;
        let stretch = if self.compact || self.pov { 1. } else { self.stretch.unwrap_or(STRETCH) };
        let street = plan.levels.iter().position(|l| l.id == 0.);
        for (l, storey) in std::mem::take(&mut storeys) {
            let i = plan.levels.iter().position(|o| o.id == l.id).unwrap_or(0);
            let k = street.map_or(i as f64 / (plan.levels.len() - 1).max(1) as f64, |n| {
                n.saturating_sub(i) as f64 / n.max(1) as f64
            });
            // Decks over the street are a little lighter where the host has a colour for them.
            let up = street.map_or(0., |n| i.saturating_sub(n) as f64 / (plan.levels.len() - 1 - n).max(1) as f64);
            let upper = self.colors.get("upper").map_or(self.c("top"), |&c| c as u32);
            let top = tint(tint(self.c("top"), self.c("deep"), k), upper, 0.45 * up);
            let id = l.id;
            m.level(id);
            let room_at = |at: Point| storey.shops.iter().map(|r| r.i).find(|&i| inside(at, &s.rooms[i].ring));
            for pov in [false, true] {
                if !self.compact && self.pov != pov {
                    continue;
                }
                m.pass = if pov { "pov" } else { "over" };
                let scale = if self.compact && !pov { 1. / STRETCH } else { 1. };
                let mut fill = |m: &mut Mesh, face: &Face, h: f64, c: u32, mat: u8, down: bool| {
                    m.use_group(if self.compact {
                        "fill"
                    } else {
                        match mat {
                            1 => "floors",
                            3 => "ceilings",
                            _ => "body",
                        }
                    });
                    m.mat = mat as f64;
                    let first = m.count("fill");
                    m.solid = !pov;
                    m.surface(face, h, down, c);
                    let n = m.count("fill") - first;
                    if n > 0 {
                        fills.push(json!([first, n, id, if pov { 2 } else { 1 }, h, mat, down && mat == 6]))
                    }
                };
                let faces = if pov { &storey.floors } else { &storey.overview };
                for (slab, face) in l.shown().zip(faces) {
                    let y = slab.z * stretch;
                    let depth = if pov { storey.thickness } else { SLAB * scale };
                    let col = if pov { self.c("floor") } else { top };
                    fill(&mut m, face, y, col, u8::from(pov), false);
                    if pov && i > 0 {
                        fill(&mut m, face, y - depth, self.c("ceil"), 6, true)
                    }
                    if !pov && !self.compact {
                        fill(&mut m, face, y - depth, tint(top, 0, 0.2), 0, true)
                    }
                    for ab in sides(face) {
                        m.use_group("body");
                        m.solid = !pov;
                        let face = tint(col, 0, 0.22);
                        self.is_rimmed(&mut m, pov);
                        tagged_wall(&mut m, ab, y - depth, depth, face, 0.);
                        if !pov {
                            self.rim(&mut m, p(ab[0], y), p(ab[1], y), Rim { high: depth, face, is_side: true })
                        }
                    }
                }
                if !pov {
                    let tinted = self.colors.contains_key("platform");
                    for (_, rings) in self.platforms.iter().filter(|(level, _)| tinted && *level == id) {
                        fill(
                            &mut m,
                            &Face::new(rings, &[], false),
                            l.z * stretch + 0.012,
                            tint(top, self.c("platform"), 0.56),
                            0,
                            false,
                        )
                    }
                } else {
                    for face in &storey.fills {
                        fill(&mut m, face, l.z, self.c("floor"), 1, false);
                        for ab in sides(face) {
                            m.use_group("body");
                            tagged_wall(&mut m, ab, l.z - SLAB, SLAB, self.c("wall"), 0.)
                        }
                    }
                    for face in &storey.ceilings {
                        fill(&mut m, face, l.z + storey.height, self.c("ceil"), 3, true)
                    }
                    self.enclosure(&mut m, l, &storey, &plan);
                }
                for w in s.walls.iter().filter(|w| w.level == id && self.visible(&w.line)) {
                    let rail = w.kind == "rail";
                    if pov && !rail {
                        continue;
                    }
                    let key = if rail {
                        "glass"
                    } else if w.kind == "edge" {
                        "kerb"
                    } else {
                        "wall"
                    };
                    let h = if rail {
                        1.
                    } else if w.kind == "edge" {
                        0.22
                    } else {
                        2.2
                    } * scale;
                    for q in w.line.windows(2) {
                        let ab = [q[0], q[1]];
                        let z = w.z * stretch;
                        if rail {
                            glass(&mut m, false);
                            wall(&mut m, ab, z, z + h, self.c(key), 1.);
                        } else {
                            m.use_group("body");
                            self.is_rimmed(&mut m, pov);
                            tagged_wall(&mut m, ab, z, h, self.c(key), 0.)
                        }
                        let [a, b] = ab.map(|v| p(v, z + h));
                        if rail && !pov {
                            line(&mut m, a, b, self.c("outline"))
                        } else if !pov {
                            self.rim(&mut m, a, b, Rim { high: h, face: self.c(key), is_side: false })
                        }
                    }
                }
                if !pov {
                    for r in &l.rooms {
                        let item = &s.rooms[r.i];
                        let y = item.z * stretch;
                        let h = item.height.clamp(0.1, 1.6) * scale;
                        m.use_group("body");
                        m.solid = true;
                        let face = Face::new(std::slice::from_ref(&r.ring), &[], true);
                        let col = tint(self.c("room"), self.c(&item.kind), 0.22);
                        m.surface(&face, y + h, false, col);
                        for ab in sides(&face) {
                            m.use_group("body");
                            m.solid = true;
                            let face = tint(col, 0, 0.15);
                            self.is_rimmed(&mut m, false);
                            tagged_wall(&mut m, ab, y, h, face, 0.);
                            self.rim(&mut m, p(ab[0], y + h), p(ab[1], y + h), Rim { high: h, face, is_side: true });
                        }
                    }
                }
                for pin in &l.pins {
                    if pov
                        && (storey.fronts.iter().any(|f| f.i == pin.i)
                            || storey.shops.iter().any(|r| inside(pin.at, &s.rooms[r.i].ring))
                            || !s.slabs.is_empty() && !l.shown().any(|sl| covers(&sl.rings, pin.at)))
                    {
                        continue;
                    }
                    let item = &s.pins[pin.i];
                    m.use_group("body");
                    pin_mesh(&mut m, p(pin.at, item.z * stretch), scale, self.c(&item.kind));
                }
                self.rails(&mut m, l, &storey, pov, stretch);
            }
            // A shop has its name once, on its pin or else in its middle.
            for r in &l.rooms {
                let item = &s.rooms[r.i];
                let said = |p: &Marker| p.level == id && p.name == item.name && inside([p.x, p.y], &r.ring);
                if !item.name.is_empty() && !s.pins.iter().any(said) {
                    let ([x, y], room) = (centre(&r.ring), Some(r.i));
                    let (kind, text) = (item.kind.clone(), item.name.clone());
                    labels.push(Label {
                        kind,
                        text,
                        x,
                        y,
                        z: item.z,
                        level: id,
                        up: 2.9,
                        priority: 15,
                        near: 110,
                        room,
                        aside: false,
                    })
                }
            }
            for pin in &l.pins {
                let item = &s.pins[pin.i];
                if !item.name.is_empty() {
                    let ([x, y], room) = (pin.at, room_at(pin.at));
                    let (kind, text) = (item.kind.clone(), item.name.clone());
                    labels.push(Label {
                        kind,
                        text,
                        x,
                        y,
                        z: item.z,
                        level: id,
                        up: 2.9,
                        priority: 15,
                        near: 110,
                        room,
                        aside: false,
                    })
                }
            }
            // (the survey has a sign once for each platform that shares it)
            let mut signs = HashSet::new();
            for a in s.labels.iter().filter(|a| {
                a.kind != "room" && self.floor(a.z) == id && self.near([a.x, a.y], 0.) && !a.text.is_empty()
            }) {
                if !signs.insert((&a.kind, &a.text, a.x.to_bits(), a.y.to_bits(), a.z.to_bits())) {
                    continue;
                }
                let used = self.route.points.iter().any(|v| self.storey(v[2]) == id);
                let (priority, near) = match a.kind.as_str() {
                    "platform" => (if used { 70 } else { 45 }, 0),
                    "place" => (55, 0),
                    "entrance" => (50, 0),
                    "sector" => (25, 140),
                    _ => (15, 110),
                };
                let (kind, text, room) = (a.kind.clone(), a.text.clone(), room_at([a.x, a.y]));
                labels.push(Label {
                    kind,
                    text,
                    x: a.x,
                    y: a.y,
                    z: a.z,
                    level: id,
                    up: 2.4,
                    priority,
                    near,
                    room,
                    aside: false,
                })
            }
            for a in &self.pois {
                let line = || {
                    self.route.points.windows(2).filter(|v| self.storey(v[0][2]) == id || self.storey(v[1][2]) == id)
                };
                let at @ [x, y] = a.xy;
                if self.storey(a.level) == id && line().any(|v| distance(at, [xy3(v[0]), xy3(v[1])]) <= 35.) {
                    let (kind, text, room) = ("facility".into(), a.kind.clone(), room_at(at));
                    labels.push(Label {
                        kind,
                        text,
                        x,
                        y,
                        z: l.z,
                        level: id,
                        up: 2.2,
                        priority: 40,
                        near: 160,
                        room,
                        aside: false,
                    })
                }
            }
            // From above the floor has its name at the north-west corner of its largest slab.
            let big = l
                .shown()
                .filter(|_| self.compact || !self.pov)
                .filter_map(|s| s.rings.first())
                .max_by(|a, b| area(a).total_cmp(&area(b)));
            if let Some(&[x, y]) = big.and_then(|r| r.iter().min_by(|a, b| (a[0] - a[1]).total_cmp(&(b[0] - b[1])))) {
                let text = s.levels.iter().find(|f| f.id == id).map_or(String::new(), |f| f.name.clone());
                labels.push(Label {
                    kind: "level".into(),
                    text,
                    x,
                    y,
                    z: l.z,
                    level: id,
                    up: 0.6,
                    priority: 60,
                    near: 0,
                    room: None,
                    aside: false,
                })
            }
            self.props(&mut m, l, &storey);
        }
        self.connectors(&mut m, stretch, &lifts);
        let mut names = HashSet::new();
        for sh in &s.shell {
            if !sh.ring.iter().any(|&at| self.near(at, 90.)) {
                continue;
            }
            m.level(self.floor(sh.base));
            if sh.kind == "building" && !sh.name.is_empty() && names.insert(&sh.name) {
                let ([x, y], level) = (centre(&sh.ring), self.floor(sh.base));
                let (kind, text) = ("landmark".into(), sh.name.clone());
                labels.push(Label {
                    kind,
                    text,
                    x,
                    y,
                    z: sh.base,
                    level,
                    up: 1.5,
                    priority: 20,
                    near: 220,
                    room: None,
                    aside: false,
                })
            }
            let rings: Vec<_> = std::iter::once(&sh.ring).chain(&sh.holes).cloned().collect();
            if !self.pov && sh.kind != "deck" {
                for ring in &rings {
                    for [a, b] in edges(ring) {
                        let z = sh.base * stretch + 0.08;
                        line(&mut m, p(a, z), p(b, z), self.c("outline"))
                    }
                }
            }
            if self.layout || self.buildings && sh.kind != "deck" {
                m.pass = "over";
                m.use_group(if self.compact && self.layout { "body" } else { "shell" });
                m.alpha = Some(if self.layout { 0.34 } else { 0.16 });
                prism(&mut m, &rings, sh.base * stretch, sh.top * stretch, self.c("room"))
            }
        }
        for roof in &self.roofs {
            m.level(-1000.);
            if self.buildings {
                m.use_group("shell");
                m.alpha = Some(0.16);
                for t in roof.triangles() {
                    let [a, b, c] = t.map(|[x, y, z]| [x, y, z * stretch]);
                    m.tri(a, b, c, self.c("room"))
                }
            }
            if roof.kind == "roof" && (self.compact || self.pov) {
                m.pass = "pov";
                m.use_group("body");
                for [a, b, c] in roof.triangles() {
                    m.tri(a, b, c, self.c("ceil"))
                }
            }
        }
        for l in &mut labels {
            let far = if l.kind == "landmark" { 90. } else { 0. };
            l.aside = around
                .as_ref()
                .is_some_and(|way| !way.reaches([l.x, l.y], far) || far == 0. && !way.levels.contains(&l.level));
        }
        Ok((Scene { fills, labels, way, focus: self.focus, area: box3 }, m))
    }
}
impl World {
    /// What is made next has a line on its edge that stands for it far away (`rim`): it is told by its alpha.
    fn is_rimmed(&self, m: &mut Mesh, pov: bool) {
        if self.strokes && !pov {
            m.alpha = Some(0.)
        }
    }
    fn rim(&self, m: &mut Mesh, a: V, b: V, of: Rim) {
        if !self.strokes {
            return line(m, a, b, self.c("outline"));
        }
        line_group(m);
        m.rim(a, b, self.c("outline"), if of.is_side { -of.high } else { of.high }, of.face)
    }
    /// The same for a face without an outline.
    fn plain_rim(&self, m: &mut Mesh, a: V, b: V, of: Rim) {
        if self.strokes {
            line_group(m);
            m.alpha = Some(0.);
            m.rim(a, b, of.face, if of.is_side { -of.high } else { of.high }, of.face)
        }
    }
}
fn area(r: &Line) -> f64 {
    edges(r).map(|[a, b]| cross(a, b)).sum::<f64>().abs()
}
fn xy3(r: Row) -> Point {
    [r[0], r[1]]
}
impl World {
    fn around(&self) -> Option<Focus> {
        let r = &self.route.points;
        if r.is_empty() {
            return None;
        }
        let [x, y, u, v] = bounds(&r.iter().map(|&p| xy3(p)).collect::<Line>());
        let mut levels: Vec<f64> = vec![];
        for (i, a) in r.iter().enumerate() {
            let (a, b) = (self.storey(a[2]), self.storey(r.get(i + 1).unwrap_or(a)[2]));
            let on = self.solid.levels.iter().map(|l| l.id).filter(|&l| l >= a.min(b) && l <= a.max(b));
            levels.extend(on)
        }
        levels.sort_by(f64::total_cmp);
        levels.dedup();
        Some(Focus { levels, area: [x - 40., y - 40., u + 40., v + 40.] })
    }

    fn way(&self, storeys: &[(&Level, Storey)], lifts: &[Point]) -> Option<Way> {
        let end = *self.route.points.last()?;
        let used = |id: f64| self.route.points.iter().any(|p| (p[2] - id).abs() < 1.);
        let grounds: Vec<_> =
            storeys.iter().filter(|(l, _)| used(l.id)).map(|(l, s)| Ground::new(self, l, s, lifts)).collect();
        let mut way = Way::new(&self.route, &grounds);
        let tracks = self.solid.tracks.iter().filter(|t| (t.z - end[3]).abs() <= 2.);
        way.axis = tracks
            .flat_map(|t| t.line.windows(2))
            .map(|v| (distance(xy3(end), [v[0], v[1]]), sub(v[1], v[0])))
            .filter(|&(d, v)| d <= 25. && len(v) > 1e-6)
            .min_by(|a, b| a.0.total_cmp(&b.0))
            .map(|(_, v)| unit(v));
        Some(way)
    }

    /// The lift shafts at a height as square rings, without the lifts that the way takes.
    pub(super) fn shafts<'a>(&'a self, z: f64, r: f64, lifts: &'a [Point]) -> impl Iterator<Item = Line> + 'a {
        let here = move |c: &&Passage| c.zs.iter().any(|h| (h - z).abs() < 0.6);
        self.solid.connectors.iter().filter(here).filter_map(|c| c.xy).filter_map(move |q| {
            let mine = lifts.iter().any(|&a| len(sub(a, q)) < 1.5);
            (!mine).then(|| square(q, r))
        })
    }

    /// What stands in the way on a floor: walls -1, railings and lift shafts -2, pillars -3, closed rooms by index.
    pub(super) fn obstacles(&self, l: &Level, s: &Storey, lifts: &[Point]) -> Vec<(Segment, i32)> {
        let mut out: Vec<_> = s.walls.iter().map(|&ab| (ab, -1)).collect();
        let pillars =
            self.solid.av.iter().flat_map(|a| &a.pillars).filter(|b| b.level == l.id && self.visible(&b.ring));
        out.extend(pillars.flat_map(|b| edges(&b.ring)).map(|ab| (ab, -3)));
        let rails = self.solid.walls.iter().filter(|w| w.level == l.id && w.kind == "rail" && self.visible(&w.line));
        out.extend(rails.flat_map(|w| w.line.windows(2)).map(|q| ([q[0], q[1]], -2)));
        for r in self.shafts(l.z, 0.95, lifts) {
            out.extend(edges(&r).map(|ab| (ab, -2)))
        }
        for r in &s.shops {
            out.extend(edges(&self.solid.rooms[r.i].ring).map(|ab| (ab, r.i as i32)))
        }
        out
    }
}
fn square(q: Point, r: f64) -> Line {
    [[-1., -1.], [1., -1.], [1., 1.], [-1., 1.]].map(|d| add(q, d, r)).to_vec()
}
impl World {
    fn pillar_top(&self, at: Point, z: f64, plan: &Plan) -> Option<f64> {
        let mut h = f64::INFINITY;
        for l in &plan.levels {
            if l.z > z + 1.5 && l.slabs.iter().any(|s| covers(&s.rings, at)) {
                h = h.min(l.z - l.thickness())
            }
        }
        for sh in &self.solid.shell {
            if inside(at, &sh.ring) && !sh.holes.iter().any(|r| inside(at, r)) {
                if sh.base > z + 1.5 {
                    h = h.min(sh.base)
                } else if sh.top > z + 1.5 {
                    h = h.min(sh.top)
                }
            }
        }
        for roof in &self.roofs {
            for [a, b, c] in roof.triangles() {
                let d = sub(at, xy(a));
                let u = sub(xy(b), xy(a));
                let v = sub(xy(c), xy(a));
                let det = cross(u, v);
                if det.abs() < 1e-9 {
                    continue;
                }
                let (i, j) = (cross(d, v) / det, cross(u, d) / det);
                if i >= 0. && j >= 0. && i + j <= 1. {
                    let top = a[2] + i * (b[2] - a[2]) + j * (c[2] - a[2]);
                    if top > z + 1.5 {
                        h = h.min(top)
                    }
                }
            }
        }
        h.is_finite().then_some(h)
    }

    fn enclosure(&self, m: &mut Mesh, l: &Level, s: &Storey, plan: &Plan) {
        let id = l.id;
        m.use_group("walls");
        for &ab in &s.walls {
            tagged_wall(m, ab, l.z, s.height, self.c("eyeWall"), 2.)
        }
        let front = |m: &mut Mesh, kind: &str, ab: Segment, z: f64| {
            let key = match kind {
                "room" | "food" | "toilets" | "service" => kind,
                _ => "shop",
            };
            m.use_group(&format!("front:{key}"));
            let col = if m.compact { self.c(key) } else { 0xffffff };
            tagged_wall(m, ab, z + 0.02, s.height - 0.02, col, if key == "room" { 5. } else { 4. })
        };
        for r in &s.shops {
            let room = &self.solid.rooms[r.i];
            for &ab in &r.lines {
                front(m, &room.kind, ab, room.z)
            }
            m.use_group("body");
            m.surface(
                &Face::new(std::slice::from_ref(&room.ring), &[], false),
                room.z + s.height - 0.02,
                true,
                self.c("ceil"),
            )
        }
        for f in &s.fronts {
            front(m, &self.solid.pins[f.i].kind, f.line, l.z)
        }
        if let Some(av) = &self.solid.av {
            m.use_group("body");
            for b in av.pillars.iter().filter(|b| b.level == id && self.visible(&b.ring)) {
                let top = if id < 0. {
                    Some(l.z + s.height)
                } else {
                    b.top.filter(|&h| h > l.z + 0.2).or_else(|| self.pillar_top(centre(&b.ring), l.z, plan))
                };
                if let Some(h) = top {
                    prism(m, std::slice::from_ref(&b.ring), l.z, h, self.c("eyeWall"))
                }
            }
            for b in av.canopies.iter().filter(|b| b.level == id && self.visible(&b.ring)) {
                if let Some(top) = b.top {
                    prism(m, std::slice::from_ref(&b.ring), top, top + 0.3, self.c("ceil"))
                }
            }
        }
    }
}
fn pin_mesh(m: &mut Mesh, at: V, scale: f64, c: u32) {
    m.crate_at(at, [0.14, 0.14, 1.6 * scale], c);
    m.ball(up(at, 1.8 * scale), 0.45, scale, c)
}
/// A flat or upright concrete face. Its texture repeats every 4 m.
fn concrete(m: &mut Mesh, q: [V; 4], c: u32) {
    m.use_group("beds");
    m.mat = 6.;
    let flat = q.iter().all(|v| v[2] == q[0][2]);
    let uv = q.map(|v| if flat { [v[0] / 4., v[1] / 4.] } else { [len(sub(xy(v), xy(q[0]))) / 4., v[2] / 4.] });
    m.panel(q, c, uv)
}
