//! A station's levels on the graphics chip, and how one of them comes in for the other.
use super::Open;
use crate::cut::{metres_round, Cut, Masks};
use crate::land::{Eye, ROUND};
use crate::world::{Kind, Pass, Program, Solid, Stage, When, World};
use crate::TileId;
use glam::{DVec2, DVec3};
use kante_station::architecture::levels::{self, place::Sea, rim, sight, How, Levels};
use kante_station::library::{Load, Record};
use rustc_hash::FxHashMap;
use std::ops::Range;
use std::sync::Arc;

/// Metres of the map for one of the models', to the east and to the north: 111,320 and 110,540 to a degree
/// (data/stations3d/SCHEMA.md).
pub const SCALE: [f64; 2] = [ROUND / 360. / 111_320., ROUND / 360. / 110_540.];
/// Seconds one level takes to go over into another, and how far all round steps back.
const TAKES: f64 = 0.45;
const DIM: f64 = 0.5;
/// How far what lies under a level steps back: under one over the street, and under the street and lower.
const UNDER: [f32; 2] = [0.25, 0.45];
/// Metres to either side that a piece of the ground's picture is drawn for, that a slanting look needs.
const ASIDE: f64 = 40.;

/// A corner of a plane: metres, and over the station's level 0; how far it steps back; the masks of its outline and of where it
/// is not, its tone, and whether it is darker towards its edge.
#[repr(C)]
#[derive(Clone, Copy, bytemuck::Pod, bytemuck::Zeroable)]
struct Corner {
    at: [f32; 4],
    kind: [u8; 4],
}
/// Tones of `levels::mesh`.
const SOIL: u8 = 18;
const EARTH: u8 = 19;

/// From a station's files, and its key after them, to its levels. It runs where the tiles are built.
pub fn read(files: &[Option<Vec<u8>>]) -> Option<Vec<u8>> {
    let mut texts = files.iter().map(|f| f.as_ref().and_then(|f| String::from_utf8(f.clone()).ok()));
    let load = match files.len() {
        2 => Load::Layout { layout: texts.next()??, key: texts.next()?? },
        _ => Load::Station { model: Record::Text(texts.next()??), solid: Some(Record::Text(texts.next()??)) },
    };
    let how = How { scale: SCALE, cell: 1., flat: false, surveyed: false };
    let levels = Levels::read(load, &how).inspect_err(|e| log::error!("a station's levels: {e}")).ok()??;
    bincode::serialize(&levels).ok()
}

/// The land a station stands on: the tiles it is from, and whether there is any.
type Under = (bool, [Option<TileId>; 5]);

pub struct Standing {
    /// Its number among the places.
    pub n: usize,
    /// Without what is on the chip.
    pub scene: Arc<Levels>,
    pub place: DVec2,
    /// Metres of the world 0…1 there.
    round: f64,
    body: Solid,
    /// The ground between its corridors; of each floor from where to where its triangles are there.
    planes: Solid,
    lies: Vec<Range<u32>>,
    masks: Arc<Masks>,
    sight: Option<Arc<sight::Station>>,
    /// The cuts through the land round its floors, and what they were made on.
    rims: FxHashMap<usize, (Under, f64, Solid)>,
    /// Metres above the sea of its level 0, and on which land that is.
    sea: Option<(Under, f64)>,
    /// How high and how low all of it is.
    span: [f64; 2],
}

impl Standing {
    pub fn new(n: usize, file: &[u8], stage: &Stage) -> Option<Self> {
        let mut scene: Levels = bincode::deserialize(file).ok()?;
        let place = crate::mercator(scene.origin[0], scene.origin[1]);
        let g = scene.grid;
        let [low, size] = [g.corner(), [g.width as f64 * g.cell, g.height as f64 * g.cell]].map(DVec2::from);
        let (vertices, indices) = (std::mem::take(&mut scene.vertices), std::mem::take(&mut scene.indices));
        let heights = vertices.chunks_exact(16).map(|c| f64::from(i16::from_le_bytes([c[4], c[5]])) / 32.);
        let span = heights.fold([-2., 2.], |[a, b]: [f64; 2], z| [a.min(z), b.max(z)]);
        let (corners, triangles, lies) = planes(&scene, low, size);
        let outlines: Vec<u8> = scene.floors.iter().flat_map(|f| &scene.masks[f.field - 1]).copied().collect();
        let masks = Masks::new(stage, place, [low, size], [g.width, g.height], std::mem::take(&mut scene.masks));
        Some(Self {
            n,
            place,
            round: metres_round(place),
            body: stage.large_solid(&vertices, &indices, &[]),
            planes: stage.large_solid(bytemuck::cast_slice(&corners), &triangles, &[]),
            lies,
            masks: Arc::new(masks),
            sight: sight::Station::new(scene.sight.clone(), &outlines).map(Arc::new),
            rims: FxHashMap::default(),
            sea: None,
            span: [span[0] - 6., span[1] + 6.],
            scene: Arc::new(scene),
        })
    }
    /// Metres round its middle.
    pub fn metres(&self, p: DVec2) -> [f64; 2] {
        ((p - self.place) * DVec2::new(1., -1.) * self.round).into()
    }
    pub fn there(&self, [x, y]: [f64; 2]) -> DVec2 {
        self.place + DVec2::new(x, -y) / self.round
    }
    /// On or beside one of its levels.
    pub fn holds(&self, p: DVec2) -> bool {
        self.scene.floors.iter().any(|f| self.masks.holds(f.field, p))
    }
    /// Metres from the box round its floors.
    pub fn away(&self, p: DVec2) -> f64 {
        let (p, low) = (DVec2::from(self.metres(p)), self.masks.corner);
        (p - p.clamp(low, low + self.masks.size)).length()
    }

    fn under(&self, eye: &Eye) -> Under {
        let (low, size) = (self.masks.corner, self.masks.size);
        let at = [[0.5, 0.5], [0., 0.], [1., 0.], [0., 1.], [1., 1.]];
        (eye.has_land(), at.map(|k| eye.under(self.there((low + size * DVec2::from(k)).into()))))
    }
    /// How high it stands on the land there is. `None`: that has not come yet.
    fn settle(&mut self, eye: &Eye) -> Option<f64> {
        let under = self.under(eye);
        if let Some((_, sea)) = self.sea.filter(|s| s.0 == under) {
            return Some(sea);
        }
        let known =
            |all: &[levels::V3]| all.iter().map(|&[x, y, z]| (z, eye.ground(self.there([x, y])))).collect::<Vec<_>>();
        let sea = if under.0 {
            let (tracks, doors) = (known(&self.scene.tracks), known(&self.scene.doors));
            Sea { street: self.scene.street, tracks, doors, heads: false }.height()?
        } else {
            0.
        };
        // (a hand's breadth of finer land moves no station)
        let was = self.sea.filter(|s| s.0 .0 == under.0 && (s.1 - sea).abs() <= 0.15);
        let sea = was.map_or(sea, |s| s.1);
        self.sea = Some((under, sea));
        Some(sea)
    }
    /// How high it stands now, known or not.
    pub fn sea(&self, eye: &Eye) -> f64 {
        self.sea.filter(|s| s.0 .0 == eye.has_land()).map_or(eye.plane(), |s| s.1)
    }
    /// The cut round a floor, on the land there is.
    fn cut(&mut self, floor: usize, eye: &Eye, stage: &Stage) {
        let Some((under, sea)) = self.sea else { return };
        if self.rims.get(&floor).is_some_and(|r| r.0 == under && r.1 == sea) {
            return;
        }
        let land = |p| eye.ground(self.there(p)).map(|h| h - sea);
        let (corners, triangles) = rim::of(&self.scene.floors[floor], land);
        let solid = stage.large_solid(&corners, &triangles, &[]);
        self.rims.insert(floor, (under, sea, solid));
    }
}

/// The ground of each floor: a plane under the lowest floor one may look down to, and one beside its own, open where stairs
/// lead down.
fn planes(scene: &Levels, low: DVec2, size: DVec2) -> (Vec<Corner>, Vec<u32>, Vec<Range<u32>>) {
    let (mut corners, mut triangles, mut out) = (vec![], vec![], vec![]);
    let floors = &scene.floors;
    for (n, f) in floors.iter().enumerate() {
        let from = triangles.len() as u32;
        // (over the street it is the street's: it lies under all of them)
        let street = if f.id <= 0. { Some(n) } else { floors.iter().position(|x| x.id == 0.) };
        let own = street.map_or(f, |s| &floors[s]);
        let under = f.under.iter().filter(|_| street == Some(n)).map(|k| floors[*k].soil - 0.05);
        let deep = under.fold(own.soil - 1.5, f64::min);
        let mut lay = |z: f64, back: f32, kind: [u8; 4]| {
            let first = corners.len() as u32;
            corners.extend([[0., 0.], [1., 0.], [1., 1.], [0., 1.]].map(|k| {
                let p = low + size * DVec2::from(k);
                Corner { at: [p.x as f32, p.y as f32, z as f32, back], kind }
            }));
            triangles.extend([0, 1, 2, 0, 2, 3].map(|i| first + i));
        };
        lay(deep, UNDER[1], [f.field as u8, 0, SOIL, 0]);
        if street.is_some() {
            let back = if street == Some(n) { 0. } else { UNDER[0] };
            lay(own.top, back, [f.field as u8, own.room as u8, EARTH, u8::from(f.id < 0.)]);
        }
        out.push(from..triangles.len() as u32);
    }
    (corners, triangles, out)
}

fn kind(name: &'static str, entries: [&'static str; 3], when: When) -> Kind<'static> {
    const CORNER: [wgpu::VertexAttribute; 3] = wgpu::vertex_attr_array![0 => Sint16x4, 1 => Snorm8x4, 2 => Sint16x2];
    const PLANE: [wgpu::VertexAttribute; 2] = wgpu::vertex_attr_array![0 => Float32x4, 1 => Uint8x4];
    let is_plane = entries[0] == "planeVertex";
    Kind {
        name,
        shader: wgpu::include_wgsl!("../levels.wgsl"),
        entries,
        corner: wgpu::VertexBufferLayout {
            array_stride: if is_plane { size_of::<Corner>() as u64 } else { 16 },
            step_mode: wgpu::VertexStepMode::Vertex,
            attributes: if is_plane { &PLANE } else { &CORNER },
        },
        when,
        has_image: entries[1] == "frontFragment",
    }
}
pub struct Programs {
    level: Program,
    rim: Program,
    plane: Program,
    front: Program,
    glass: Program,
}
impl Programs {
    pub fn new(stage: &Stage) -> Self {
        let solid = |name, entries| stage.program(kind(name, entries, When::Solid));
        let over = |name, vertex, fragment| stage.program(kind(name, [vertex, fragment, fragment], When::Over));
        Self {
            level: solid("levels", ["levelVertex", "levelFragment", "levelDistance"]),
            rim: solid("the cut round a level", ["rimVertex", "rimFragment", "rimDistance"]),
            plane: solid("the ground beside a level", ["planeVertex", "planeFragment", "planeDistance"]),
            front: over("the land before a level", "frontVertex", "frontFragment"),
            glass: over("glass in a level", "levelVertex", "paneFragment"),
        }
    }
}

/// What is looked into, for what moves on it (src/vehicles.rs).
#[derive(Clone)]
pub struct Looked {
    pub station: Arc<sight::Station>,
    /// The one that is looked at first, or the last one that is left; and how far each is open.
    pub floors: Vec<(usize, f64)>,
    /// None is looked at any more.
    pub is_left: bool,
    pub place: DVec2,
    pub sea: f64,
}

impl Looked {
    /// The same for things that are told in metres round the middle of the map and over its plane.
    pub fn levels(&self, eye: &Eye) -> Vec<sight::Level> {
        let (round, middle) = (metres_round(self.place), eye.camera.middle);
        let k = round / metres_round(middle);
        let seen_from = eye.metres(self.place).inverse().transform_point3(eye.camera.eye()) - DVec3::Z * self.sea;
        let level = |(floor, open): &(usize, f64)| sight::Level {
            station: self.station.clone(),
            floor: *floor,
            scale: [k, k],
            zero: [(middle.x - self.place.x) * round, (self.place.y - middle.y) * round],
            sea: self.sea - eye.plane(),
            open: *open,
            eye: eye.has_land().then(|| seen_from.into()),
        };
        self.floors.iter().map(level).collect()
    }
}

/// Something of a floor at a place.
struct Draw {
    floor: usize,
    at: u32,
}
/// The place one looks into, as it is in the picture.
#[derive(Default)]
pub struct Pit {
    /// The number of its station, and the floor that is wanted there.
    station: Option<usize>,
    pub wanted: Option<usize>,
    was: Option<usize>,
    now: Option<usize>,
    /// How far one has gone over into the other, and how far one has gone into the station: all round it steps back by that.
    share: f64,
    depth: f64,
    /// How much of its depth it has.
    pub lift: f64,
    last: f64,
    levels: Vec<Draw>,
    rims: Vec<Draw>,
    planes: Vec<Draw>,
    fronts: Vec<Draw>,
    glass: Vec<Draw>,
}
fn ease(s: f64) -> f64 {
    s * s * (3. - 2. * s)
}
impl Pit {
    pub fn station(&self) -> Option<usize> {
        self.station
    }
    /// The station and the floor in the picture, or on its way into it.
    pub fn shown(&self) -> Option<(usize, usize)> {
        self.station.zip(self.now)
    }
    /// What a journey at the station lies on now.
    pub fn open(&self, s: &Standing, eye: &Eye) -> Option<Open> {
        let floor = if self.share() > 0.4 { self.now } else { self.was }?;
        let (scene, masks) = (s.scene.clone(), s.masks.clone());
        Some(Open { scene, masks, floor, metres: [s.round, -s.round], sea: s.sea(eye), lift: self.lift })
    }
    /// How far that is there.
    pub fn share(&self) -> f64 {
        ease(self.share)
    }
    pub fn is_open(&self) -> bool {
        !self.levels.is_empty()
    }

    /// Takes what is wanted in hand once what goes on is done.
    fn change(&mut self, all: &mut [Standing], near: Option<usize>, world: &World) {
        if self.share < 1. && self.was != self.now {
            return;
        }
        if self.station != near {
            if self.now.is_some() {
                return self.go(None);
            }
            *self = Self { station: near, wanted: self.wanted, last: self.last, share: 1., ..Self::default() };
        }
        let Some(s) = all.iter_mut().find(|s| Some(s.n) == near) else { return };
        let is_known = s.settle(&world.eye).is_some();
        if self.wanted != self.now && (self.wanted.is_none() || is_known) {
            self.go(self.wanted);
        }
    }
    fn go(&mut self, floor: Option<usize>) {
        (self.was, self.now, self.share) = (self.now, floor, 0.);
    }

    /// Returns: whether it goes on.
    pub fn stand(&mut self, all: &mut [Standing], near: Option<usize>, lift: f64, world: &mut World) -> bool {
        self.change(all, near, world);
        self.lift = lift;
        let step = (world.now - self.last).clamp(0., 0.05) / TAKES;
        self.last = world.now;
        let by = |step| if world.calm { 1. } else { step };
        self.share = (self.share + by(step)).min(1.);
        // (gone over: nothing is drawn of it any more)
        if self.share >= 1. {
            self.was = None;
        }
        let goal = f64::from(u8::from(self.now.is_some()));
        self.depth += (goal - self.depth).clamp(-by(step), by(step));
        for d in [&mut self.levels, &mut self.rims, &mut self.planes, &mut self.fronts, &mut self.glass] {
            d.clear();
        }
        let moves = self.share < 1. || self.depth != goal;
        let Some(s) = all.iter_mut().find(|s| Some(s.n) == self.station) else { return moves };
        let both = [self.was, self.now];
        if both == [None; 2] {
            return moves;
        }
        // (on finer land it stands anew, but not while one goes)
        s.settle(&world.eye);
        both.iter().flatten().for_each(|f| s.cut(*f, &world.eye, world.stage));
        let sea = s.sea(&world.eye);
        let floors = &s.scene.floors;
        let share = ease(self.share);
        let field = |f: Option<usize>| f.map_or(0, |f| floors[f].field);
        let top = |f: Option<usize>| f.map(|f| sea + floors[f].top * lift);
        let tops = [self.was, self.now].map(|f| top(f).or(top(self.now)).or(top(self.was)).unwrap_or(sea));
        let open = [self.now.map(|f| (f, share)), self.was.map(|f| (f, 1. - share))];
        world.open(Cut {
            masks: s.masks.clone(),
            was: field(self.was),
            now: field(self.now),
            share,
            tops,
            dim: DIM * ease(self.depth),
            looked: s.sight.clone().map(|station| Looked {
                station,
                floors: open.into_iter().flatten().collect(),
                is_left: self.now.is_none(),
                place: s.place,
                sea,
            }),
        });

        let (low, high) = (s.masks.corner, s.masks.corner + s.masks.size);
        let ends = [low.extend(sea + s.span[0]), high.extend(sea + s.span[1] + 30.)];
        for (floor, is_now) in both.iter().zip([false, true]).filter_map(|(f, is)| Some(((*f)?, is))) {
            let f = &floors[floor];
            let now = |mask: usize| f32::from(u8::from(is_now)) + 2. * mask as f32;
            let mut put = |to: &mut Vec<Draw>, floor, own: [f32; 3]| {
                if let Some(at) = world.stand(s.place, ends, lift, f64::MAX) {
                    world.own(at, [own[0], own[1], own[2], sea as f32]);
                    to.push(Draw { floor, at });
                }
            };
            for k in &f.under {
                let back = UNDER[usize::from(f.id <= 0.)];
                put(&mut self.levels, *k, [now(0), back, floors[*k].z as f32]);
            }
            put(&mut self.levels, floor, [now(f.near), 0., f.z as f32]);
            put(&mut self.rims, floor, [now(f.field), 0., f.top as f32]);
            put(&mut self.planes, floor, [now(0), 0., 0.]);
            if f.glass[1] > 0 {
                put(&mut self.glass, floor, [now(0), 0., f.z as f32]);
            }
            if f.id < 0. && world.eye.has_land() {
                let aside = DVec3::new(ASIDE, ASIDE, 0.);
                for at in world.lie(s.place, [ends[0] - aside, ends[1] + aside], lift, f64::MAX) {
                    world.own(at, [now(f.field), 0., f.top as f32, sea as f32]);
                    self.fronts.push(Draw { floor, at });
                }
            }
        }
        moves
    }

    pub fn solid(&self, p: &Programs, s: &Standing, pass: &mut Pass) {
        if self.levels.is_empty() {
            return;
        }
        let part = |[from, count]: [usize; 2]| from as u32..(from + count) as u32;
        pass.with(&p.level);
        for d in &self.levels {
            pass.at(d.at);
            pass.part(&s.body, part(s.scene.floors[d.floor].solid), 1);
        }
        self.rims(&p.rim, &self.rims, s, pass);
        pass.with(&p.plane);
        for d in &self.planes {
            pass.at(d.at);
            pass.part(&s.planes, s.lies[d.floor].clone(), 1);
        }
        // (before the vehicles, which stay clear)
        if pass.is_seen() {
            self.rims(&p.front, &self.fronts, s, pass);
        }
    }
    fn rims(&self, program: &Program, draws: &[Draw], s: &Standing, pass: &mut Pass) {
        pass.with(program);
        for d in draws {
            if let Some((.., solid)) = s.rims.get(&d.floor).filter(|r| r.2.count() > 0) {
                pass.at(d.at);
                pass.draw(solid);
            }
        }
    }
    pub fn over(&self, p: &Programs, s: &Standing, pass: &mut Pass) {
        pass.with(&p.glass);
        for d in &self.glass {
            let [from, count] = s.scene.floors[d.floor].glass;
            pass.at(d.at);
            pass.part(&s.body, from as u32..(from + count) as u32, 1);
        }
    }
}
