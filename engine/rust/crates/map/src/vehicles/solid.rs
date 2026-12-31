//! The bodies of vehicles in 3D: which of their files are wanted, which of a car's shapes each has, and how they are drawn. It
//! knows no map: whoever has a `World` and `Train`s can draw them, a station's own view too.
use super::model::{self, Car, Model, CORNER, LEVELS, PAGE};
use crate::build::What;
use crate::camera::TileId;
use crate::gpu::{uniform, DEPTH, SAMPLES};
use crate::world::{How, Pass, Stage, World};
use glam::{DVec2, DVec3};
use kante_coach::{Bar, Coach, Look, DISC};
use rustc_hash::{FxHashMap, FxHashSet};
use std::ops::Range;

/// Pixels a metre from which on a car has a shape of its own, and all of it; between two shapes there is some of both, over so
/// much of its size.
const SHAPED: f32 = 4.5;
const WHOLE: f32 = 17.;
const BLEND: f32 = 0.15;
/// What there may be of it in a frame: triangles, and draws of cars with their own look. With more, finer shapes begin nearer.
const TRIANGLES: usize = 100_000;
const DRAWS: usize = 120;
/// Triangles of a box (`ROUND` in shaders/vehicles.slang), and what each part has besides: its shade and its mark.
const ROUND: usize = 12;
const BOX: usize = 5 * ROUND - 2;
const BESIDE: usize = 2 + 12;
/// Seconds in which its own shape takes the plain one's place.
const COMES: f64 = 0.25;
/// Files on their way at a time.
const FETCHED: usize = 6;
/// Bytes on the chip up to which pages come in their full size, and what is not seen is kept.
const KEPT: usize = 48 << 20;
/// How much of a pixel what is hidden gets; where more contrast was asked for.
const HIDDEN: [f32; 2] = [0.5, 0.75];

const JOINT: u32 = 64;
const DARK: u32 = 256;

/// One vehicle where it is now: its parts stand in metres round a place, x to the east, y to the north, z up.
pub struct Train<'a> {
    pub coaches: &'a [Coach],
    /// How much of each is there, 0…1.
    pub there: &'a [f32],
    /// From the roof of a cabin to its rope.
    pub bar: Option<&'a Bar>,
    /// What its parts are, by their numbers (`Coach::part`).
    pub looks: &'a [Look],
    /// Its line's, 0xRRGGBB: for one without a model.
    pub colour: u32,
}

#[repr(C)]
#[derive(Clone, Copy, Debug, PartialEq, bytemuck::Pod, bytemuck::Zeroable)]
struct Part {
    rear: [f32; 3],
    width: f32,
    front: [f32; 3],
    height: f32,
    colour: [u8; 4],
    flags: u32,
    link: f32,
    share: f32,
    doors: [f32; 4],
}
/// What the shaders know of a car (`Car` there).
#[repr(C)]
#[derive(Clone, Copy, Default, bytemuck::Pod, bytemuck::Zeroable)]
struct Values {
    side: [f32; 4],
    left: [f32; 4],
    front: [f32; 4],
    rear: [f32; 4],
    roof: [f32; 4],
    size: [f32; 4],
    turns: [f32; 4],
    more: [f32; 4],
}
impl Values {
    fn of(c: &Car) -> Self {
        let f = &c.faces;
        let turns = c.turns.as_ref();
        let axle = |i| turns.and_then(|t: &model::Turns| t.x.get(i).copied()).unwrap_or_default();
        Self {
            side: f.side,
            left: f.left.unwrap_or(f.side),
            front: f.front.unwrap_or_default(),
            rear: f.rear.unwrap_or_default(),
            roof: f.roof,
            size: [c.length, c.width, c.height, c.floor],
            turns: std::array::from_fn(axle),
            more: [c.lean, turns.map_or(0., |t| t.z), 0., 0.],
        }
    }
}

struct Shapes {
    cars: Vec<Car>,
    corners: wgpu::Buffer,
    numbers: wgpu::Buffer,
}
struct Page {
    picture: wgpu::TextureView,
    side: u32,
    bytes: usize,
}
/// What comes in one file.
enum Came<T> {
    Not,
    /// There is none, or it cannot be read.
    None,
    Here(T),
}
/// A kind of vehicle: all cars of a file.
struct Kind {
    file: String,
    shapes: Came<Shapes>,
    pages: Vec<Came<Page>>,
    /// Of each car what the shaders ask for, once its page is there.
    bound: Vec<Option<wgpu::BindGroup>>,
    /// Since when all of it is there.
    since: Option<f64>,
    /// When it was seen last, and how large a metre of the nearest was then, in pixels.
    used: u64,
    near: f32,
    bytes: usize,
}
impl Kind {
    fn new(file: &str) -> Self {
        let (shapes, pages, bound) = (Came::Not, vec![], vec![]);
        Self { file: file.into(), shapes, pages, bound, since: None, used: 0, near: 0., bytes: 0 }
    }
}

struct Gear {
    layout: wgpu::BindGroupLayout,
    paints: wgpu::Sampler,
    /// For what has no page.
    plain: wgpu::BindGroup,
    /// Each with its colours, and how far away it is.
    model: [wgpu::RenderPipeline; 2],
    boxes: [wgpu::RenderPipeline; 2],
    shade: wgpu::RenderPipeline,
    mark: wgpu::RenderPipeline,
    parts: wgpu::Buffer,
}

/// What some parts are drawn as.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Hash)]
enum As {
    /// Everything that is in sight: its shade, and what lets it through.
    Seen,
    Plain,
    /// A car of a kind: 0 all of its shape, 1 a simpler one, 2 its pictures on a box.
    Own(u32, u16, u8),
}

#[derive(Default)]
pub struct Bodies {
    kinds: FxHashMap<u32, Kind>,
    gear: Option<Gear>,
    place: Option<u32>,
    parts: Vec<(As, Part)>,
    written: Vec<Part>,
    draws: Vec<(As, Range<u32>)>,
    /// From how many times as large on there are finer shapes: more while there would be too many.
    reach: f32,
    triangles: usize,
    frame: u64,
}

/// How much of the finer shape there is.
fn share(size: f32, from: f32) -> f32 {
    ((size / from - 1.) / BLEND).clamp(0., 1.)
}

/// A part in sight.
struct Seen {
    train: usize,
    part: usize,
    /// Pixels a metre there, and at the nearest part of the train.
    near: f32,
    nearest: f32,
    /// Its car, if it has one that is here, with all others of its train, and the triangles of its shapes.
    car: Option<(u32, u16)>,
    sizes: [usize; 2],
    comes: f32,
}
impl Seen {
    /// Its shapes and how much of each there is: 1 together, two of them at most.
    fn shapes(&self, reach: f32) -> [(As, f32); 2] {
        let Some((kind, car)) = self.car else { return [(As::Plain, 1.), (As::Plain, 0.)] };
        let own = |level| As::Own(kind, car, level);
        let (shaped, whole) = (share(self.nearest, SHAPED * reach), share(self.near, WHOLE * reach));
        let (fine, rough, much) = if shaped < 1. { (1, 2, shaped) } else { (0, 1, whole) };
        if self.comes < 1. {
            // (all of a train goes over from the plain shape to what most of it is by then)
            return [(own(if much >= 0.5 { fine } else { rough }), self.comes), (As::Plain, 1. - self.comes)];
        }
        [(own(fine), much), (own(rough), 1. - much)]
    }
    fn triangles(&self, a: As) -> usize {
        match a {
            As::Own(_, _, level @ 0..2) => self.sizes[usize::from(level)],
            _ => BOX,
        }
    }
}
/// How much further in finer shapes have to begin for all of it to have room.
fn reach(seen: &[Seen]) -> f32 {
    let mut by = 1.;
    while by < 8. {
        let mut looks = FxHashSet::default();
        let mut sum = seen.len() * BESIDE;
        for s in seen {
            for (a, much) in s.shapes(by) {
                if much > 0. {
                    sum += s.triangles(a);
                    looks.insert(a);
                }
            }
        }
        if sum <= TRIANGLES && looks.len() <= DRAWS {
            break;
        }
        by *= 1.2;
    }
    by
}

impl Bodies {
    /// Which kind a car is of, and which one of that; nothing before all of it is here.
    fn car(&self, look: &Look) -> Option<(u32, u16, f64)> {
        let (file, name) = look.model.split_once('/')?;
        let key = model::key(file);
        let kind = self.kinds.get(&key)?;
        let Came::Here(shapes) = &kind.shapes else { return None };
        let car = shapes.cars.iter().position(|c| c.name == name)?;
        Some((key, car as u16, kind.since?))
    }

    /// Finds out what of the trains is seen, and as what.
    /// - `middle`: the place they stand round, and `up`: metres above the sea of what they are measured from
    /// - `strong`: more contrast was asked for
    /// - Returns: whether another frame is needed.
    pub fn stand(
        &mut self,
        world: &mut World<'_>,
        middle: DVec2,
        up: f64,
        trains: &[Train<'_>],
        strong: bool,
    ) -> bool {
        self.frame += 1;
        (self.place, self.triangles) = (None, 0);
        self.parts.clear();
        self.draws.clear();
        let to = world.eye.clip(middle);
        let metre = world.eye.pixels(middle) * world.ratio;
        let sides = [to.row(3) + to.row(0), to.row(3) - to.row(0), to.row(3) + to.row(1), to.row(3) - to.row(1)]
            .map(|s| s / s.truncate().length());
        let (mut low, mut high) = (DVec3::MAX, DVec3::MIN);
        let mut seen: Vec<Seen> = vec![];
        for (n, t) in trains.iter().enumerate() {
            let first = seen.len();
            let mut nearest = 0f32;
            for (i, c) in t.coaches.iter().enumerate() {
                let ends = [c.rear, c.front].map(|p| DVec3::from(p) + DVec3::Z * up);
                let (mid, r) = ((ends[0] + ends[1]) / 2., ends[0].distance(ends[1]) / 2. + c.width + c.height);
                let far = to.row(3).dot(mid.extend(1.));
                let near = (metre / far.max(1.)) as f32;
                if far > 0. {
                    // (also of one beside the picture: else all of a train would change as its first car leaves it)
                    nearest = nearest.max(near);
                }
                if t.there[i] > 0. && far > 0. && sides.iter().all(|s| s.dot(mid.extend(1.)) > -r) {
                    (low, high) = (low.min(mid - r), high.max(mid + r));
                    let (car, sizes) = (None, [0; 2]);
                    seen.push(Seen { train: n, part: i, near, nearest: 0., car, sizes, comes: 1. });
                }
            }
            if seen.len() == first {
                continue;
            }
            // A train is one thing: all of it is its own, or none.
            let mut since = Some(f64::MIN);
            for c in t.coaches.iter().filter(|c| c.flags & DISC == 0) {
                let Some(look) = t.looks.get(c.part).filter(|l| !l.model.is_empty()) else {
                    since = None;
                    break;
                };
                let file = look.model.split('/').next().unwrap_or_default();
                let kind = self.kinds.entry(model::key(file)).or_insert_with(|| Kind::new(file));
                kind.near = if kind.used == self.frame { kind.near.max(nearest) } else { nearest };
                kind.used = self.frame;
                since = since.and_then(|s| Some(s.max(self.car(look)?.2)));
            }
            let is_disc = t.coaches.iter().any(|c| c.flags & DISC != 0);
            for s in &mut seen[first..] {
                s.nearest = nearest;
                let Some(since) = since.filter(|_| !is_disc) else { continue };
                s.comes = if world.calm { 1. } else { ((world.now - since) / COMES).clamp(0., 1.) as f32 };
                let Some((kind, car, _)) = self.car(&t.looks[t.coaches[s.part].part]) else { continue };
                s.car = Some((kind, car)).filter(|_| s.comes > 0.);
                if let Came::Here(shapes) = &self.kinds[&kind].shapes {
                    s.sizes = shapes.cars[usize::from(car)].levels.map(|l| l.numbers / 3);
                }
            }
        }
        self.ask(world);
        self.forget(KEPT);
        if seen.is_empty() {
            return false;
        }
        self.place = world.stand(middle, [low, high], 1., f64::from(f32::MAX));

        let goal = reach(&seen);
        // (a little in each frame, so that nothing changes its shape at once)
        let was = if self.reach == 0. { goal } else { self.reach };
        self.reach = if world.calm { goal } else { goal.clamp(was / 1.03, was * 1.03) };
        let dark = if world.dark { DARK } else { 0 };
        for s in &seen {
            let t = &trains[s.train];
            let c = &t.coaches[s.part];
            let look = t.looks.get(c.part);
            let place = |p: [f64; 3]| (DVec3::from(p) + DVec3::Z * up).as_vec3().to_array();
            let [_, r, g, b] = look.and_then(|l| l.colour).unwrap_or(t.colour).to_be_bytes();
            let part = Part {
                rear: place(c.rear),
                width: c.width as f32,
                front: place(c.front),
                height: c.height as f32,
                colour: [r, g, b, (t.there[s.part].min(1.) * 255.).round() as u8],
                flags: c.flags & !(JOINT | DARK) | dark,
                link: c.link as f32,
                share: HIDDEN[usize::from(strong)],
                doors: std::array::from_fn(|i| c.doors.get(i).map_or(-1., |d| *d as f32)),
            };
            self.parts.push((As::Seen, part));
            self.triangles += BESIDE;
            let shapes = s.shapes(self.reach);
            for (i, (a, much)) in shapes.into_iter().enumerate().filter(|(_, (_, much))| *much > 0.) {
                // (the second has what the first leaves)
                let share = if much >= 1. { 1. } else { [much, much - 1.][i] };
                self.parts.push((a, Part { share, ..part }));
                self.triangles += s.triangles(a);
            }
            // (a box goes on into the next by itself, and a model has a bar of its own)
            let is_shaped = shapes.iter().any(|(a, much)| *much > 0. && matches!(a, As::Own(_, _, 0..2)));
            let mut joint = |rear: DVec3, front: DVec3, width: f64, height: f64| {
                let bar = Part {
                    rear: place(rear.into()),
                    front: place(front.into()),
                    width: width as f32,
                    height: height as f32,
                    flags: JOINT | dark,
                    link: 0.,
                    share: 1.,
                    ..part
                };
                self.parts.push((As::Plain, bar));
                self.triangles += BOX;
            };
            let next = t.coaches.get(s.part + 1).filter(|_| is_shaped && t.there.get(s.part + 1) > Some(&0.));
            if let Some((j, next)) = c.joint.as_ref().zip(next) {
                let ends = [(c.front, j.rear), (next.rear, j.front)].map(|(a, b)| DVec3::from(a) + DVec3::from(b));
                joint(ends[0], ends[1], j.width, j.height);
            }
            if let Some(b) = t.bar.filter(|_| s.car.is_none() && s.part == 0) {
                joint(b.rear.into(), b.front.into(), b.width, b.height);
            }
        }
        self.parts.sort_by_key(|p| p.0);
        for (i, (a, _)) in (0u32..).zip(&self.parts) {
            match self.draws.last_mut() {
                Some((was, run)) if was == a => run.end = i + 1,
                _ => self.draws.push((*a, i..i + 1)),
            }
        }
        let gear = self.gear.get_or_insert_with(|| Gear::new(world.stage));
        let parts: Vec<Part> = self.parts.iter().map(|p| p.1).collect();
        if self.written != parts {
            let bytes: &[u8] = bytemuck::cast_slice(&parts);
            if let Some(larger) = crate::gpu::room(&world.stage.device, &gear.parts, bytes.len() as u64) {
                gear.parts = larger;
            }
            world.stage.write(&gear.parts, bytes);
            self.written = parts;
        }
        self.reach != goal || seen.iter().any(|s| s.comes < 1.)
    }

    /// Has the files brought that are wanted now, those of the nearest first.
    fn ask(&mut self, world: &mut World) {
        let bytes: usize = self.kinds.values().map(|k| k.bytes).sum();
        let mut wanted: Vec<_> = self.kinds.iter().filter(|(_, k)| k.used == self.frame).collect();
        wanted.sort_by(|a, b| b.1.near.total_cmp(&a.1.near).then(a.0.cmp(b.0)));
        let mut left = FETCHED;
        for (key, k) in wanted {
            let mut ask = |z: u8, y: u32, end: String| {
                if left > 0 {
                    world.make(What::Vehicle, TileId { z, x: *key, y }, format!("app:vehicles3d/{}{end}", k.file));
                    left -= 1;
                }
            };
            if let Came::Not = k.shapes {
                ask(SHAPES, 0, ".bin".into());
            }
            for (n, page) in (0u32..).zip(&k.pages) {
                // (sharp only where one sees that, and as long as there is room)
                let sharp = k.near >= WHOLE && bytes < KEPT;
                let size = if sharp { FULL } else { HALF };
                match page {
                    Came::Here(p) if p.side < PAGE as u32 && sharp => ask(size, n, format!("-{n}.webp")),
                    Came::Not => ask(size, n, format!("-{n}.webp")),
                    _ => {}
                }
            }
        }
    }

    /// What was asked for has come; nothing: there is none.
    pub fn made(&mut self, id: TileId, made: Option<&[u8]>, stage: &Stage, now: f64) {
        let Some(kind) = self.kinds.get_mut(&id.x) else { return };
        let gear = self.gear.get_or_insert_with(|| Gear::new(stage));
        if id.z == SHAPES {
            let shapes = made.and_then(|m| Shapes::new(m, stage));
            if let Some((s, bytes)) = &shapes {
                let pages = s.cars.iter().map(|c| c.page + 1).max().unwrap_or_default();
                kind.pages = (0..pages.min(16)).map(|_| Came::Not).collect();
                kind.bytes += bytes;
            }
            kind.shapes = shapes.map_or(Came::None, |s| Came::Here(s.0));
        } else if let Some(page) = kind.pages.get_mut(id.y as usize) {
            match made.and_then(|m| Page::new(m, stage)) {
                Some(p) => {
                    kind.bytes += p.bytes;
                    if let Came::Here(was) = std::mem::replace(page, Came::Here(p)) {
                        kind.bytes -= was.bytes;
                    }
                }
                // (it keeps the one it has)
                None if matches!(page, Came::Here(_)) => {}
                None => *page = Came::None,
            }
        }
        let Came::Here(shapes) = &kind.shapes else { return };
        kind.bound = shapes
            .cars
            .iter()
            .map(|c| match kind.pages.get(c.page as usize) {
                Some(Came::Here(p)) => Some(gear.bind(stage, &Values::of(c), &p.picture)),
                _ => None,
            })
            .collect();
        if kind.since.is_none() && kind.bound.iter().all(Option::is_some) {
            kind.since = Some(now);
        }
    }

    /// What was not seen for the longest time goes, until no more than so many bytes are left.
    pub fn forget(&mut self, most: usize) {
        let mut sum: usize = self.kinds.values().map(|k| k.bytes).sum();
        while sum > most {
            let old = self.kinds.iter().filter(|(_, k)| k.used < self.frame && k.bytes > 0).min_by_key(|(_, k)| k.used);
            let Some(key) = old.map(|(key, _)| *key) else { return };
            sum -= self.kinds.remove(&key).map_or(0, |k| k.bytes);
        }
    }

    /// Draws them, after everything else that stands on the map.
    pub fn draw(&self, pass: &mut Pass<'_, '_>) {
        let (Some(gear), Some(place)) = (&self.gear, self.place) else { return };
        let is_colour = pass.how == How::Moving;
        let which = usize::from(!is_colour);
        pass.at(place);
        let p = &mut *pass.pass;
        let run = |range: &Range<u32>| {
            let size = size_of::<Part>() as u64;
            gear.parts.slice(u64::from(range.start) * size..u64::from(range.end) * size)
        };
        p.set_bind_group(1, &gear.plain, &[]);
        for (a, range) in &self.draws {
            p.set_vertex_buffer(0, run(range));
            let count = 0..range.len() as u32;
            match a {
                // (each on what is there without any of them, and before any has its own depth: else one train would shine
                // through another)
                As::Seen if is_colour => {
                    p.set_pipeline(&gear.shade);
                    p.draw(0..4, count.clone());
                    p.set_pipeline(&gear.mark);
                    p.draw(0..14, count);
                }
                As::Seen => {}
                As::Plain => {
                    p.set_pipeline(&gear.boxes[which]);
                    p.draw(0..3 * BOX as u32, count);
                }
                As::Own(key, car, level) => {
                    let Some(kind) = self.kinds.get(key) else { continue };
                    let (Came::Here(s), Some(Some(bound))) = (&kind.shapes, kind.bound.get(usize::from(*car))) else {
                        continue;
                    };
                    p.set_bind_group(1, bound, &[]);
                    if *level == 2 {
                        p.set_pipeline(&gear.boxes[which]);
                        p.draw(0..3 * BOX as u32, count);
                        continue;
                    }
                    let l = &s.cars[usize::from(*car)].levels[usize::from(*level)];
                    p.set_pipeline(&gear.model[which]);
                    p.set_vertex_buffer(1, s.corners.slice(l.at as u64..l.numbers_at() as u64));
                    p.set_index_buffer(s.numbers.slice(l.numbers_at() as u64..), wgpu::IndexFormat::Uint16);
                    p.draw_indexed(0..l.numbers as u32, 0, count);
                }
            }
        }
    }

    /// For measuring: parts in sight and draws, triangles, files here and on their way, and bytes of all that are kept.
    pub fn state(&self) -> serde_json::Value {
        let seen = self.parts.iter().filter(|p| p.0 == As::Seen).count();
        let whole = self.parts.iter().filter(|p| matches!(p.0, As::Own(_, _, 0))).count();
        let is_here = |k: &&Kind| k.since.is_some();
        let waits = |k: &&Kind| k.used == self.frame && k.since.is_none();
        serde_json::json!({
            "parts": seen, "whole": whole, "draws": self.draws.len(), "triangles": self.triangles, "reach": self.reach,
            "kinds": self.kinds.values().filter(is_here).count(), "waits": self.kinds.values().filter(waits).count(),
            "bytes": self.kinds.values().map(|k| k.bytes).sum::<usize>(),
        })
    }
}

/// What of a kind a job is for (`TileId::z`); `x` is the kind, `y` the page.
const SHAPES: u8 = 0;
const HALF: u8 = 1;
const FULL: u8 = 2;
/// Makes a file ready for `Bodies::made`; it runs where the tiles are built.
pub fn read(file: &[u8], id: TileId) -> Option<Vec<u8>> {
    match id.z {
        SHAPES => model::read(file),
        z => model::page(file, z == HALF),
    }
}

impl Shapes {
    fn new(made: &[u8], stage: &Stage) -> Option<(Self, usize)> {
        let (Model { cars }, body) = model::open(made)?;
        // (a browser has no buffer for both)
        let buffer = |usage| {
            let size = body.len() as u64;
            let usage = usage | wgpu::BufferUsages::COPY_DST;
            let descriptor = wgpu::BufferDescriptor { label: Some("vehicle"), size, usage, mapped_at_creation: false };
            let out = stage.device.create_buffer(&descriptor);
            stage.write(&out, body);
            out
        };
        let (corners, numbers) = (buffer(wgpu::BufferUsages::VERTEX), buffer(wgpu::BufferUsages::INDEX));
        Some((Self { cars, corners, numbers }, 2 * body.len()))
    }
}

fn texture(stage: &Stage, side: u32, levels: u32, pixels: &[u8]) -> wgpu::TextureView {
    let picture = stage.device.create_texture(&wgpu::TextureDescriptor {
        label: Some("vehicle"),
        size: wgpu::Extent3d { width: side, height: side, depth_or_array_layers: 1 },
        mip_level_count: levels,
        sample_count: 1,
        dimension: wgpu::TextureDimension::D2,
        format: wgpu::TextureFormat::Rgba8Unorm,
        usage: wgpu::TextureUsages::TEXTURE_BINDING | wgpu::TextureUsages::COPY_DST,
        view_formats: &[],
        texture_binding_view_dimension: None,
    });
    let mut at = 0;
    for mip_level in 0..levels {
        let side = side >> mip_level;
        let size = (side * side * 4) as usize;
        stage.queue.write_texture(
            wgpu::TexelCopyTextureInfo { mip_level, ..picture.as_image_copy() },
            &pixels[at..at + size],
            wgpu::TexelCopyBufferLayout { offset: 0, bytes_per_row: Some(side * 4), rows_per_image: Some(side) },
            wgpu::Extent3d { width: side, height: side, depth_or_array_layers: 1 },
        );
        at += size;
    }
    picture.create_view(&Default::default())
}
impl Page {
    fn new(made: &[u8], stage: &Stage) -> Option<Self> {
        let side = model::side(made)?;
        let levels = LEVELS - (PAGE as u32 / side).ilog2();
        Some(Self { picture: texture(stage, side, levels, made), side, bytes: made.len() })
    }
}

impl Gear {
    fn new(stage: &Stage) -> Self {
        let device = &stage.device;
        let fragment = wgpu::ShaderStages::FRAGMENT;
        let layout = device.create_bind_group_layout(&wgpu::BindGroupLayoutDescriptor {
            label: Some("car"),
            entries: &[
                uniform(0, false, size_of::<Values>() as u64),
                wgpu::BindGroupLayoutEntry {
                    binding: 1,
                    visibility: fragment,
                    ty: wgpu::BindingType::Texture {
                        sample_type: wgpu::TextureSampleType::Float { filterable: true },
                        view_dimension: wgpu::TextureViewDimension::D2,
                        multisampled: false,
                    },
                    count: None,
                },
                wgpu::BindGroupLayoutEntry {
                    binding: 2,
                    visibility: fragment,
                    ty: wgpu::BindingType::Sampler(wgpu::SamplerBindingType::Filtering),
                    count: None,
                },
            ],
        });
        let shader = device.create_shader_module(wgpu::include_wgsl!("../vehicles.wgsl"));
        let part = wgpu::vertex_attr_array![
            0 => Float32x4, 1 => Float32x4, 2 => Unorm8x4, 3 => Uint32, 4 => Float32x2, 5 => Float32x4
        ];
        let corner = wgpu::vertex_attr_array![6 => Sint16x4, 7 => Sint8x4, 8 => Uint16x2];
        let buffer = |stride, step_mode, attributes| {
            Some(wgpu::VertexBufferLayout { array_stride: stride as u64, step_mode, attributes })
        };
        let parts = buffer(size_of::<Part>(), wgpu::VertexStepMode::Instance, &part[..]);
        let corners = buffer(CORNER, wgpu::VertexStepMode::Vertex, &corner[..]);
        let (one, both) = (&[parts.clone()][..], &[parts.clone(), corners][..]);
        let pipes = device.create_pipeline_layout(&wgpu::PipelineLayoutDescriptor {
            label: Some("vehicles"),
            bind_group_layouts: &[Some(&stage.shared), Some(&layout)],
            immediate_size: 0,
        });
        let pipeline = |name: &str, end: &str, buffers: &[_], cull, writes, compare| {
            let is_colour = end == "Fragment";
            device.create_render_pipeline(&wgpu::RenderPipelineDescriptor {
                label: Some(name),
                layout: Some(&pipes),
                vertex: wgpu::VertexState {
                    module: &shader,
                    entry_point: Some(&format!("{name}Vertex")),
                    compilation_options: Default::default(),
                    buffers,
                },
                primitive: wgpu::PrimitiveState {
                    topology: match name {
                        "shade" | "mark" => wgpu::PrimitiveTopology::TriangleStrip,
                        _ => wgpu::PrimitiveTopology::TriangleList,
                    },
                    cull_mode: cull,
                    ..Default::default()
                },
                depth_stencil: Some(wgpu::DepthStencilState {
                    format: DEPTH,
                    depth_write_enabled: Some(writes),
                    depth_compare: Some(compare),
                    stencil: Default::default(),
                    bias: Default::default(),
                }),
                multisample: wgpu::MultisampleState {
                    count: if is_colour { SAMPLES } else { 1 },
                    alpha_to_coverage_enabled: is_colour && name != "shade",
                    ..Default::default()
                },
                fragment: Some(wgpu::FragmentState {
                    module: &shader,
                    entry_point: Some(&format!("{name}{end}")),
                    compilation_options: Default::default(),
                    targets: &[Some(wgpu::ColorTargetState {
                        format: stage.format,
                        blend: (name == "shade").then_some(wgpu::BlendState::PREMULTIPLIED_ALPHA_BLENDING),
                        write_mask: match (name, is_colour) {
                            ("mark", _) => wgpu::ColorWrites::empty(),
                            // (its alpha says which samples it covers: the picture's own stays)
                            (_, true) => wgpu::ColorWrites::COLOR,
                            _ => wgpu::ColorWrites::ALL,
                        },
                    })],
                }),
                multiview_mask: None,
                cache: None,
            })
        };
        use wgpu::{CompareFunction::*, Face::*};
        let ends = ["Fragment", "Distance"];
        let model = ends.map(|end| pipeline("model", end, both, Some(Back), true, LessEqual));
        let boxes = ends.map(|end| pipeline("box", end, one, Some(Back), true, LessEqual));
        let shade = pipeline("shade", "Fragment", one, None, false, LessEqual);
        // (of its room the far side)
        let mark = pipeline("mark", "Fragment", one, Some(Front), true, Greater);
        let paints = device.create_sampler(&wgpu::SamplerDescriptor {
            mag_filter: wgpu::FilterMode::Linear,
            min_filter: wgpu::FilterMode::Linear,
            mipmap_filter: wgpu::MipmapFilterMode::Linear,
            anisotropy_clamp: 4,
            ..Default::default()
        });
        let parts = device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("vehicles"),
            size: 256 * size_of::<Part>() as u64,
            usage: wgpu::BufferUsages::VERTEX | wgpu::BufferUsages::COPY_DST,
            mapped_at_creation: false,
        });
        let blank = texture(stage, 1, 1, &[204, 207, 209, 255]);
        let plain = Self::bound(stage, &layout, &paints, &Values::default(), &blank);
        Self { layout, paints, plain, model, boxes, shade, mark, parts }
    }

    fn bind(&self, stage: &Stage, values: &Values, page: &wgpu::TextureView) -> wgpu::BindGroup {
        Self::bound(stage, &self.layout, &self.paints, values, page)
    }
    fn bound(
        stage: &Stage,
        layout: &wgpu::BindGroupLayout,
        paints: &wgpu::Sampler,
        values: &Values,
        page: &wgpu::TextureView,
    ) -> wgpu::BindGroup {
        let buffer = stage.device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("car"),
            size: size_of::<Values>() as u64,
            usage: wgpu::BufferUsages::UNIFORM | wgpu::BufferUsages::COPY_DST,
            mapped_at_creation: false,
        });
        stage.write(&buffer, bytemuck::bytes_of(values));
        stage.device.create_bind_group(&wgpu::BindGroupDescriptor {
            label: Some("car"),
            layout,
            entries: &[
                wgpu::BindGroupEntry { binding: 0, resource: buffer.as_entire_binding() },
                wgpu::BindGroupEntry { binding: 1, resource: wgpu::BindingResource::TextureView(page) },
                wgpu::BindGroupEntry { binding: 2, resource: wgpu::BindingResource::Sampler(paints) },
            ],
        })
    }
}
