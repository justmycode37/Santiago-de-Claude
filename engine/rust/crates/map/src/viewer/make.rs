//! From a station's files and what is asked for to its floors, ready for the graphics chip. It runs where the tiles are built.
use super::look::Look;
use super::trip::{Point, Stop, Trip};
use kante_station::architecture::viewer::{
    mesh::Mesh,
    way::Way,
    world::{Label, World},
    Handle, Sight, STRETCH,
};
use kante_station::library::{self, Load, Record};
use kante_ways::Level;
use rustc_hash::FxHashMap;
use serde::{Deserialize, Serialize};
use serde_json::Value;

/// What a station is made for: the last of the job's files.
#[derive(Serialize, Deserialize)]
pub struct Wish {
    pub key: String,
    pub trip: Option<Trip>,
    /// All of it, not only what is round the way.
    pub all: bool,
    /// The buildings round it too, as clear blocks.
    pub buildings: bool,
    /// Its heights as they are.
    pub flat: bool,
    /// One stands in it.
    pub eye: bool,
    pub dark: bool,
}
impl Wish {
    /// How much taller than wide it is drawn.
    pub const fn stretch(&self) -> f64 {
        if self.eye || self.flat {
            1.
        } else {
            STRETCH
        }
    }
}
/// What of a floor one can stand on.
#[derive(Serialize, Deserialize)]
pub struct Area {
    pub level: f64,
    pub kind: String,
    /// The platforms it is, by their names.
    #[serde(default)]
    pub refs: Vec<String>,
    pub ring: Vec<Point>,
    #[serde(default)]
    pub holes: Vec<Vec<Point>>,
}

#[derive(Default, Serialize, Deserialize)]
pub struct Made {
    /// Why there is none.
    pub wrong: Option<String>,
    /// `Head` as JSON.
    head: String,
    /// What hides something from somebody who stands on a floor.
    pub sight: Option<Sight>,
    pub parts: Vec<Part>,
}
#[derive(Clone, Serialize, Deserialize)]
pub struct Floor {
    #[serde(flatten)]
    pub level: Level,
    pub z: f64,
    /// How deep its tracks lie, where that is known.
    #[serde(default)]
    pub bed: Option<f64>,
}
#[derive(Default, Serialize, Deserialize)]
pub struct Head {
    /// Longitude and latitude of its zero, what it takes up round that, and the middle of it.
    pub origin: Point,
    pub bbox: [f64; 4],
    pub centre: Point,
    /// The lowest first.
    pub floors: Vec<Floor>,
    /// Metres over the street by level.
    pub heights: Vec<Point>,
    /// The outlines of its slabs by level, with their height.
    pub slabs: Vec<(f64, f64, Vec<Point>)>,
    pub areas: Vec<Area>,
    /// What there is to be seen of a plan without slabs.
    pub loose: Vec<[f64; 3]>,
    pub labels: Vec<Label>,
    pub way: Option<Way>,
    /// The platform or stop where the way ends.
    pub end: Option<Stop>,
    pub has_buildings: bool,
}
impl Made {
    pub fn head(&self) -> Option<Head> {
        serde_json::from_str(&self.head).ok()
    }
}

/// A corner as the shader takes it (shaders/viewer.slang).
#[repr(C)]
#[derive(Clone, Copy, bytemuck::Pod, bytemuck::Zeroable)]
pub struct Corner {
    pub at: [f32; 3],
    pub normal: [i8; 4],
    pub colour: [u8; 4],
    pub uv: [f32; 2],
    pub height: f32,
}
/// With which program something is drawn.
#[derive(Clone, Copy, PartialEq, Eq, Debug, Serialize, Deserialize)]
pub enum With {
    Solid,
    Pane,
    Line,
    Train,
}
/// The kinds of the shader.
pub mod kind {
    pub const BODY: u8 = 0;
    pub const FLOOR: u8 = 1;
    pub const WALL: u8 = 2;
    pub const BED: u8 = 3;
    pub const CEILING: u8 = 4;
    pub const FRONT: u8 = 5;
    pub const ROOM: u8 = 6;
    pub const PLAIN: u8 = 7;
    pub const CASE: u8 = 8;
    pub const WAY: u8 = 9;
    pub const GLASS: u8 = 10;
    pub const OWN_GLASS: u8 = 11;
    pub const FLAT: u8 = 12;
    /// Lit, and nothing is cut out of it.
    pub const WHOLE: u8 = 13;
}
#[derive(Clone, Copy, PartialEq, Debug, Serialize, Deserialize)]
pub struct Paint {
    /// What is mixed with what is behind it comes in this order.
    pub order: u8,
    pub with: With,
    pub kind: u8,
    pub glow: f32,
    pub alpha: f32,
    /// It is seen through everything.
    pub through: bool,
}
impl Paint {
    pub const fn new(with: With, kind: u8, order: u8) -> Self {
        Self { order, with, kind, glow: 0., alpha: 1., through: false }
    }
    pub const fn glowing(self, glow: f32) -> Self {
        Self { glow, ..self }
    }
    pub const fn clear(self, alpha: f32) -> Self {
        Self { alpha, ..self }
    }
    pub const fn through(self) -> Self {
        Self { through: true, ..self }
    }
}
#[derive(Clone, Serialize, Deserialize)]
pub struct Part {
    pub paint: Paint,
    /// Of lines both ends of one after the other, and no numbers of corners.
    pub corners: Vec<u8>,
    pub indices: Vec<u32>,
}

/// Bytes of a corner of `Mesh::parts`: 18 numbers.
const WIDE: usize = 72;
fn corner(from: &[u8]) -> Corner {
    let v: [f32; 18] = std::array::from_fn(|i| f32::from_le_bytes(std::array::from_fn(|k| from[i * 4 + k])));
    let small = |n: f32| (n.clamp(-1., 1.) * 127.).round() as i8;
    let byte = |c: f32| (c.clamp(0., 1.) * 255.).round() as u8;
    Corner {
        at: [v[0], v[1], v[2]],
        normal: [small(v[3]), small(v[4]), small(v[5]), small(v[17])],
        colour: [byte(v[6]), byte(v[7]), byte(v[8]), byte(v[9])],
        uv: [v[14], v[15]],
        height: v[16],
    }
}
/// The parts of a mesh, painted by their names; what looks alike becomes one, and each corner is there once.
pub fn parts(mesh: Mesh, paint: impl Fn(&str) -> Vec<Paint>) -> Vec<Part> {
    let mut all: Vec<Part> = vec![];
    let mut known: Vec<FxHashMap<[u8; 32], u32>> = vec![];
    for (name, bytes) in mesh.parts() {
        for paint in paint(&name) {
            let i = all.iter().position(|p| p.paint == paint).unwrap_or(all.len());
            if i == all.len() {
                all.push(Part { paint, corners: vec![], indices: vec![] });
                known.push(FxHashMap::default());
            }
            let (part, known) = (&mut all[i], &mut known[i]);
            for from in bytes.as_chunks::<WIDE>().0 {
                let c: [u8; 32] = bytemuck::cast(corner(from));
                if paint.with == With::Line {
                    part.corners.extend(c);
                    continue;
                }
                let next = known.len() as u32;
                let n = *known.entry(c).or_insert_with(|| {
                    part.corners.extend(c);
                    next
                });
                part.indices.push(n);
            }
        }
    }
    all.retain(|p| !p.corners.is_empty());
    all
}
/// As the station's own parts are painted.
fn paint_of(name: &str) -> Paint {
    use With::*;
    match name {
        "floors" => Paint::new(Solid, kind::FLOOR, 0),
        "walls" => Paint::new(Solid, kind::WALL, 0),
        "beds" => Paint::new(Solid, kind::BED, 0),
        "ceilings" => Paint::new(Solid, kind::CEILING, 0),
        "front:room" => Paint::new(Solid, kind::ROOM, 0),
        _ if name.starts_with("front:") => Paint::new(Solid, kind::FRONT, 0),
        // (the lifts of the way and their landings stay where the rest is cut away)
        "wayMarks" => Paint::new(Solid, kind::PLAIN, 0),
        "lines" | "rails" => Paint::new(Line, kind::GLASS, 1),
        "shell" => Paint::new(Pane, kind::GLASS, 3),
        "glass" => Paint::new(Pane, kind::GLASS, 4),
        "wayGlass" => Paint::new(Pane, kind::OWN_GLASS, 5),
        "wayLines" => Paint::new(Line, kind::FLAT, 5),
        _ => Paint::new(Solid, kind::BODY, 0),
    }
}

/// - `files`: the station's, and what it is made for
pub fn read(files: &[Option<Vec<u8>>]) -> Option<Vec<u8>> {
    let made = make(files).unwrap_or_else(|wrong| {
        log::error!("a station by itself: {wrong}");
        Made { wrong: Some(wrong), ..Default::default() }
    });
    bincode::serialize(&made).ok()
}
fn make(files: &[Option<Vec<u8>>]) -> Result<Made, String> {
    let (wish, files) = files.split_last().ok_or("no files")?;
    let wish: Wish = serde_json::from_slice(wish.as_deref().unwrap_or_default()).map_err(|e| e.to_string())?;
    let mut texts = files.iter().map(|f| String::from_utf8(f.clone().unwrap_or_default()).map_err(|e| e.to_string()));
    let mut text = || texts.next().unwrap_or_else(|| Err("a file is missing".into()));
    let load = match files.len() {
        1 => Load::Layout { layout: text()?, key: wish.key.trim_start_matches("rail-").into() },
        _ => Load::Station { model: Record::Text(text()?), solid: Some(Record::Text(text()?)) },
    };
    let id = load.open()?;
    let (model, solid) = library::get(id).ok_or("it cannot be opened")?.records();
    let solid = solid.ok_or("a station without its floors")?;
    let mut head = head(&model, &solid)?;
    head.end = wish.trip.as_ref().and_then(|t| {
        let at = t.to_stop.as_u64().map_or(&t.to_stop, |i| &model["stops"][i as usize]);
        Option::<Stop>::deserialize(at).ok()?
    });
    let height = |level| kante_station::architecture::viewer::height(&head.heights, level);
    let route = wish.trip.as_ref().map(|t| t.route(height)).unwrap_or_default();
    let station = Handle::try_from(id)?;
    let look = Look { dark: wish.dark };
    let sight = wish.eye.then(|| World::of(station.clone()).sight(route.clone()));
    let mut world = World::of(station);
    world.focused = !wish.all && !route.points.is_empty();
    world.centre = head.centre;
    world.pov = wish.eye;
    world.strokes = true;
    world.stretch = Some(wish.stretch());
    world.buildings = wish.buildings && !wish.eye;
    world.colors = look.station();
    world.route = route;
    let (scene, mesh) = world.scene()?;
    (head.labels, head.way) = (scene.labels, scene.way);
    Ok(Made {
        wrong: None,
        head: serde_json::to_string(&head).map_err(|e| e.to_string())?,
        sight,
        parts: parts(mesh, |name| vec![paint_of(name)]),
    })
}
fn head(model: &Value, solid: &Value) -> Result<Head, String> {
    #[derive(Deserialize)]
    struct Model {
        origin: Point,
        bbox: [f64; 4],
        #[serde(default)]
        heights: Vec<Point>,
        #[serde(default)]
        areas: Vec<Area>,
    }
    #[derive(Deserialize)]
    struct Slab {
        level: f64,
        z: f64,
        rings: Vec<Vec<Point>>,
    }
    #[derive(Deserialize)]
    struct Track {
        z: f64,
        line: Vec<Point>,
    }
    #[derive(Deserialize)]
    struct Name {
        x: f64,
        y: f64,
        z: f64,
    }
    #[derive(Deserialize)]
    struct Shell {
        kind: String,
    }
    #[derive(Deserialize)]
    #[serde(rename_all = "camelCase")]
    struct Solid {
        levels: Vec<Floor>,
        #[serde(default)]
        slabs: Vec<Slab>,
        #[serde(default)]
        tracks: Vec<Track>,
        #[serde(default)]
        labels: Vec<Name>,
        #[serde(default)]
        shell: Vec<Shell>,
        track_bed_depths: Option<std::collections::HashMap<String, f64>>,
    }
    let has_plan = !model["layout"].is_null();
    let model = Model::deserialize(model).map_err(|e| format!("station model: {e}"))?;
    let mut solid = Solid::deserialize(solid).map_err(|e| format!("solid: {e}"))?;
    solid.levels.sort_by(|a, b| a.level.id.total_cmp(&b.level.id));
    for (id, depth) in solid.track_bed_depths.iter().flatten() {
        let id = id.parse::<f64>().ok();
        solid.levels.iter_mut().filter(|l| Some(l.level.id) == id).for_each(|l| l.bed = Some(*depth));
    }
    let [west, south, east, north] = model.bbox;
    let tracks = solid.tracks.iter().flat_map(|t| t.line.iter().map(|p| [p[0], p[1], t.z]));
    let outline = |s: Slab| (s.level, s.z, s.rings.into_iter().next().unwrap_or_default());
    Ok(Head {
        origin: model.origin,
        bbox: model.bbox,
        centre: [(west + east) / 2., (south + north) / 2.],
        floors: solid.levels,
        heights: model.heights,
        areas: model.areas,
        loose: tracks.chain(solid.labels.iter().map(|l| [l.x, l.y, l.z])).collect(),
        slabs: solid.slabs.into_iter().map(outline).collect(),
        labels: vec![],
        way: None,
        end: None,
        has_buildings: !has_plan && solid.shell.iter().any(|s| s.kind == "building"),
    })
}
