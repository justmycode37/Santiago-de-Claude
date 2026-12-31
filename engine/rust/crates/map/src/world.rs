//! What stands on the tilted map: one light, one depth with the land, and for each thing a place of its own to be measured
//! from. A layer says in `Layer::stand` what of it is seen, and draws it in `Layer::solid`. What is left out of it: src/cut.rs.
use crate::build::What;
use crate::camera::TileId;
use crate::cut::{metres_round, Cut, Holes};
use crate::gpu::{picture, room, sampler, texture, uniform, write, DEPTH, SAMPLES, STRIDE};
#[cfg(any(test, target_arch = "wasm32"))]
use crate::gpu::{samples, start};
use crate::land::Eye;
use crate::photo::Photos;
use glam::{DVec2, DVec3, Vec3, Vec3Swizzles};
use kante_scenery::landmark::Footprint;
use rustc_hash::{FxHashMap, FxHashSet, FxHasher};
use std::cell::{Cell, OnceCell};
use std::hash::{Hash, Hasher};
use std::ops::Range;
use std::sync::Arc;

/// From which pitch and zoom on things grow out of the flat map, and where they have all of their height.
pub(crate) const PITCHES: [f64; 2] = [3., 16.];
const ZOOMS: [f64; 2] = [14.5, 15.5];
/// How much of what lies on the ground is seen through what stands before it.
const THROUGH: f32 = 0.36;

pub fn ramp(v: f64, [from, to]: [f64; 2]) -> f64 {
    ((v - from) / (to - from)).clamp(0., 1.)
}

/// The light, and what it falls on (shaders/world.slang).
#[repr(C)]
#[derive(Clone, Copy, bytemuck::Pod, bytemuck::Zeroable)]
struct Light {
    sun: [f32; 4],
    wall: [f32; 4],
    roof: [f32; 4],
    ground: [f32; 4],
    /// Whether the map is dark, and whether it has pictures from the air: 0 or 1; and how much of the picture's half a point
    /// is, across and down.
    kind: [f32; 4],
    open: [f32; 4],
    tops: [f32; 4],
}
impl Light {
    /// - `photo`: over pictures from the air it is plaster and tiles, by day and by night
    fn of(dark: bool, photo: bool, size: DVec2, cut: Option<&Cut>) -> Self {
        let (wall, roof, ground) = match (photo, dark) {
            (true, _) => ([0.71, 0.7, 0.67], [0.63, 0.6, 0.57], [0.45, 0.46, 0.41]),
            (_, false) => ([0.898; 3], [1.; 3], [0.973; 3]),
            (_, true) => ([0.196, 0.204, 0.212], [0.29, 0.298, 0.306], [0.082; 3]),
        };
        let (shade, foot) = if dark && !photo { (0.4, 0.34) } else { (0.21, 0.15) };
        let is = |is: bool| f32::from(u8::from(is));
        let tops = cut.map_or([0.; 2], |c| c.tops.map(|t| t as f32));
        let with = |[r, g, b]: [f32; 3], a| [r, g, b, a];
        Self {
            sun: [-0.3807, 0.4568, 0.8037, shade],
            wall: with(wall, foot),
            roof: with(roof, 1.),
            ground: with(ground, 0.65),
            kind: [is(dark), is(photo), 2. / size.x as f32, 2. / size.y as f32],
            open: cut.map_or([0.; 4], |c| [c.share as f32, c.was as f32, c.now as f32, c.dim as f32]),
            tops: [tops[0], tops[1], 0., 0.],
        }
    }
}

/// Where a thing stands: metres east and north of a place, and above the sea.
#[repr(C)]
#[derive(Clone, Copy, bytemuck::Pod, bytemuck::Zeroable)]
struct Place {
    clip: [[f32; 4]; 4],
    eye: [f32; 3],
    lift: f32,
    middle: [f32; 2],
    reach: f32,
    nearest: f32,
    own: [f32; 4],
    cut: [f32; 4],
    cell: [f32; 4],
}
/// The same as it was said: what is measured from there, from where to where the thing goes, metres, and of a thing that has
/// the picture of the ground, of which cell in sight.
struct Stood {
    place: DVec2,
    ends: [DVec3; 2],
    cell: Option<u16>,
}

/// What a layer has to say what of it stands on the map in a frame, before anything of the frame is drawn.
pub struct World<'a> {
    pub eye: Eye<'a>,
    pub now: f64,
    /// Less motion was asked for.
    pub calm: bool,
    /// Pixels a point.
    pub ratio: f64,
    /// A journey is looked at as a whole: what is no help on the way is left out.
    pub quiet: bool,
    /// How much of their height things have at this zoom and pitch, 0…1; on the map without heights they have none.
    pub rise: f64,
    pub(crate) style: &'a crate::style::Style,
    /// The map is dark; it has pictures from the air, and these are they.
    pub dark: bool,
    pub photos: Option<&'a Photos>,
    pub stage: &'a mut Stage,
    pub(crate) replaced: &'a Replaced,
    pub(crate) replaces: &'a mut Replaced,
    /// The layer that stands now, as a bit of `Replaced`.
    pub(crate) layer: u32,
    /// The pieces of the ground in sight.
    pub(crate) cells: &'a [TileId],
    pub(crate) files: &'a mut Vec<String>,
    pub(crate) makes: &'a mut Vec<Make>,
}
/// In whose place something else stands.
#[derive(Clone, Default)]
pub(crate) struct Replaced {
    /// swisstopo's buildings (`kante_house::tile::key`), and which layers have that: a bit for each.
    keys: FxHashMap<u64, u32>,
    places: Vec<Arc<Covered>>,
}
/// All that stands at a place, whatever number it has.
pub struct Covered {
    pub place: DVec2,
    /// Metres east and north of there.
    pub footprint: Footprint,
}
impl PartialEq for Replaced {
    fn eq(&self, other: &Self) -> bool {
        let same = || self.places.iter().zip(&other.places).all(|(a, b)| Arc::ptr_eq(a, b));
        self.keys == other.keys && self.places.len() == other.places.len() && same()
    }
}
impl Replaced {
    pub fn clear(&mut self) {
        self.keys.clear();
        self.places.clear();
    }
    /// - `middle`: the building's
    pub fn has(&self, key: u64, middle: DVec2) -> bool {
        let holds = |c: &Arc<Covered>| {
            let p = (middle - c.place) * DVec2::new(1., -1.) * metres_round(c.place);
            c.footprint.holds(p)
        };
        self.keys.contains_key(&key) || self.places.iter().any(holds)
    }
}
/// What is to be made, for which place, of which files, and what is needed for it besides.
pub(crate) type Make = (What, TileId, Vec<String>, Option<Vec<u8>>);

impl<'a> World<'a> {
    /// Has the host fetch a file: it comes to `Layer::file`. To be asked for in every frame until then.
    pub fn ask(&mut self, address: String) {
        self.files.push(address);
    }
    /// The same of one that is made ready where the tiles are built: it comes to `Layer::made`. What is not asked for in a
    /// frame any more is not fetched any more.
    pub fn make(&mut self, what: What, id: TileId, address: String) {
        self.make_of(what, id, vec![address]);
    }
    /// The same of several files. Without the first there is none; any other may be missing.
    pub fn make_of(&mut self, what: What, id: TileId, addresses: Vec<String>) {
        self.makes.push((what, id, addresses, None));
    }
    /// The same with something it takes besides the file, which only the map knows: the second of the job's files.
    pub fn make_with(&mut self, what: What, id: TileId, address: String, besides: Vec<u8>) {
        self.makes.push((what, id, vec![address], Some(besides)));
    }
    /// The same of nothing but what the map knows.
    pub fn make_from(&mut self, what: What, id: TileId, all: Vec<u8>) {
        self.makes.push((what, id, vec![], Some(all)));
    }
    /// Something of the layer stands in the place of these buildings in this frame.
    pub fn replace(&mut self, keys: impl IntoIterator<Item = u64>) {
        for key in keys {
            *self.replaces.keys.entry(key).or_default() |= self.layer;
        }
    }
    /// The same of all buildings there.
    pub fn cover(&mut self, there: &Arc<Covered>) {
        self.replaces.places.push(there.clone());
    }
    /// Whether another layer had something in the place of a building in the last frame.
    pub fn is_replaced(&self, key: u64) -> bool {
        self.replaced.keys.get(&key).is_some_and(|layers| layers & !self.layer != 0)
    }
    /// Four numbers of the layer's own for what is drawn at a place, `place.own` in its shader.
    pub fn own(&mut self, at: u32, numbers: [f32; 4]) {
        self.stage.places[at as usize].own = numbers;
    }

    /// A place to draw a thing at (`Pass::at`), if its box is seen: from `low` to `high`, metres round `place` and above the sea.
    /// - `lift`: how much of its height it has. `reach`: metres from the middle of the map to where things end.
    pub fn stand(&mut self, place: DVec2, [low, high]: [DVec3; 2], lift: f64, reach: f64) -> Option<u32> {
        if !self.eye.sees(place, [low, high]) {
            return None;
        }
        Some(self.stage.put(&self.eye, place, [low, high], lift, reach))
    }
    /// The same for what has the picture of the ground on it (`groundAt` in shaders/world.slang), as a floor that a road goes
    /// on over: a place for each piece of the ground it lies in, all to be drawn, each with what is within its piece.
    pub fn lie(&mut self, place: DVec2, [low, high]: [DVec3; 2], lift: f64, reach: f64) -> Vec<u32> {
        let mut out = vec![];
        let metre = 1. / metres_round(place);
        let to = |p: DVec3| place + DVec2::new(p.x, -p.y) * metre;
        let (west, east) = (to(low), to(high));
        for (i, c) in self.cells.iter().enumerate() {
            let (corner, side) = c.square();
            if corner.x < east.x && corner.x + side > west.x && corner.y < west.y && corner.y + side > east.y {
                let (a, b) = (DVec3::new(-1., -1., 0.), DVec3::new(1., 1., 0.));
                let at = (corner - place) / metre;
                let within = [
                    low.max(DVec3::new(at.x, -at.y - side / metre, f64::MIN)) + a,
                    high.min(DVec3::new(at.x + side / metre, -at.y, f64::MAX)) + b,
                ];
                if self.eye.sees(place, within) {
                    let n = self.stage.put(&self.eye, place, within, lift, reach);
                    self.stage.on(n, i as u16, corner, side);
                    out.push(n);
                }
            }
        }
        out
    }

    /// Leaves holes in the land in this frame.
    pub fn leave(&mut self, holes: &Arc<Holes>) {
        self.stage.holes.push(holes.clone());
    }
    /// One looks into a place in this frame: what lies over it is left out, of all layers.
    pub fn open(&mut self, cut: Cut) {
        self.stage.cut = Some(cut).filter(Cut::is_open);
    }
    /// What is open in this frame, for the layers after the one that opens it.
    pub fn open_now(&self) -> Option<&Cut> {
        self.stage.cut.as_ref()
    }
    /// What was open in the frame before, for a layer that stands before the one that opens it.
    pub fn opened(&self) -> Option<&Cut> {
        self.stage.cut_before.as_ref()
    }
}

/// The part of the graphics chip that solid things share.
pub struct Stage {
    pub device: wgpu::Device,
    pub queue: wgpu::Queue,
    pub(crate) format: wgpu::TextureFormat,
    /// Group 0 of all that stands: the light and its place.
    pub(crate) shared: wgpu::BindGroupLayout,
    own: wgpu::BindGroupLayout,
    pub(crate) pictures: wgpu::BindGroupLayout,
    smooth: wgpu::Sampler,
    /// The sheet of the map's letters (src/letters.rs), for what is written on things.
    letters: Image,
    lights: wgpu::Buffer,
    at: wgpu::Buffer,
    bound: wgpu::BindGroup,
    /// Values for what has none of its own.
    bare: wgpu::BindGroup,
    places: Vec<Place>,
    stood: Vec<Stood>,
    /// How many of them layers said; those after them are the land's.
    of_layers: usize,
    pub(crate) holes: Vec<Arc<Holes>>,
    cut: Option<Cut>,
    cut_before: Option<Cut>,
    /// The masks of the last one, and none.
    masks: wgpu::TextureView,
    none: wgpu::TextureView,
    /// Cableways hang in the air in this frame, and are no lines on the ground.
    pub(crate) has_ropes: bool,
    /// The pieces of the ground in sight over which all bridges stand in this frame: there they are no lines on the ground.
    pub(crate) bridged: FxHashSet<TileId>,
    /// Counts what was given to the chip: with the places it tells whether a picture would be another.
    writes: Cell<u64>,
    /// Of the picture of distances, and what that was drawn from last.
    depth: Option<([u32; 2], wgpu::TextureView)>,
    #[cfg(any(test, target_arch = "wasm32"))]
    told: Option<u64>,
}

/// How a kind of thing is drawn: its colours, and how far away it is; and each of them where something may be left out.
/// They are made when they are first needed.
pub struct Program {
    device: wgpu::Device,
    format: wgpu::TextureFormat,
    shader: wgpu::ShaderModule,
    layout: wgpu::PipelineLayout,
    kind: Kind<'static>,
    each: Option<wgpu::VertexBufferLayout<'static>>,
    /// Its corners are the ends of lines, not of triangles.
    is_lines: bool,
    /// Its shader has `isOut`. What has not is never left out, as what lies in the opening itself.
    asks: bool,
    made: [OnceCell<wgpu::RenderPipeline>; 4],
}
/// The shaders of a kind of thing, and what a corner of it is.
pub struct Kind<'a> {
    pub name: &'a str,
    pub shader: wgpu::ShaderModuleDescriptor<'a>,
    /// Of the corners, the colours and the distances.
    pub entries: [&'a str; 3],
    pub corner: wgpu::VertexBufferLayout<'a>,
    pub when: When,
    /// It reads an `Image` (group 2: the picture, and how to read it), given with `Pass::image`; or the picture of the ground
    /// at its place (`World::lie`).
    pub has_image: bool,
}
/// When a kind of thing is drawn: with all that is solid (`Layer::solid`), or after it, mixed with what is there and hiding
/// nothing (`Layer::over`).
#[derive(Clone, Copy, PartialEq, Eq)]
pub enum When {
    Solid,
    Over,
}
impl Program {
    /// - `far`: how far away it is. `asks`: something may be left out there
    fn pipeline(&self, far: bool, asks: bool) -> &wgpu::RenderPipeline {
        self.made[usize::from(far) * 2 + usize::from(asks)].get_or_init(|| {
            let constants: &[(&str, f64)] = if asks { &[("0", 1.)] } else { &[] };
            let options = || wgpu::PipelineCompilationOptions { constants, ..Default::default() };
            let corner = Some(self.kind.corner.clone());
            let buffers: Vec<_> = [corner].into_iter().chain(self.each.clone().map(Some)).collect();
            let count = if far { 1 } else { SAMPLES };
            let blend = (!far).then_some(wgpu::BlendState::PREMULTIPLIED_ALPHA_BLENDING);
            self.device.create_render_pipeline(&wgpu::RenderPipelineDescriptor {
                label: Some(self.kind.name),
                layout: Some(&self.layout),
                vertex: wgpu::VertexState {
                    module: &self.shader,
                    entry_point: Some(self.kind.entries[0]),
                    compilation_options: options(),
                    buffers: &buffers,
                },
                primitive: wgpu::PrimitiveState {
                    topology: match self.is_lines {
                        true => wgpu::PrimitiveTopology::LineList,
                        false => wgpu::PrimitiveTopology::TriangleList,
                    },
                    ..Default::default()
                },
                depth_stencil: Some(wgpu::DepthStencilState {
                    format: DEPTH,
                    depth_write_enabled: Some(self.kind.when == When::Solid),
                    depth_compare: Some(wgpu::CompareFunction::LessEqual),
                    stencil: Default::default(),
                    bias: Default::default(),
                }),
                multisample: wgpu::MultisampleState { count, ..Default::default() },
                fragment: Some(wgpu::FragmentState {
                    module: &self.shader,
                    entry_point: Some(self.kind.entries[1 + usize::from(far)]),
                    compilation_options: options(),
                    targets: &[Some(wgpu::ColorTargetState {
                        format: self.format,
                        blend,
                        write_mask: wgpu::ColorWrites::ALL,
                    })],
                }),
                multiview_mask: None,
                cache: None,
            })
        })
    }
}

/// A picture for the shader of a kind of thing.
pub struct Image(wgpu::BindGroup);

/// Triangles on the chip, and a block of values of their own that the shader reads (group 1).
pub struct Solid {
    vertices: wgpu::Buffer,
    indices: wgpu::Buffer,
    count: u32,
    format: wgpu::IndexFormat,
    values: wgpu::Buffer,
    bound: wgpu::BindGroup,
}

/// What there is one of for each of many things that share their triangles (`Pass::many`).
pub struct Many {
    buffer: wgpu::Buffer,
    /// Bytes for one.
    each: usize,
    pub count: u32,
}

impl Solid {
    /// Corners of all its triangles.
    pub fn count(&self) -> u32 {
        self.count
    }
}

impl Stage {
    /// Whether one looked into the ground at a place in the last frame.
    pub(crate) fn is_open(&self, place: DVec2) -> bool {
        self.cut.as_ref().is_some_and(|c| c.holds(place))
    }
    pub fn new(device: wgpu::Device, queue: wgpu::Queue, format: wgpu::TextureFormat, letters: &wgpu::Texture) -> Self {
        let layout = |label, entries: &[wgpu::BindGroupLayoutEntry]| {
            device.create_bind_group_layout(&wgpu::BindGroupLayoutDescriptor { label: Some(label), entries })
        };
        let (light, place) = (size_of::<Light>() as u64, size_of::<Place>() as u64);
        let all = wgpu::ShaderStages::VERTEX_FRAGMENT;
        let masks = wgpu::BindGroupLayoutEntry { visibility: all, ..picture(2, true) };
        let ty = wgpu::BindingType::Texture {
            sample_type: wgpu::TextureSampleType::Float { filterable: true },
            view_dimension: wgpu::TextureViewDimension::D2Array,
            multisampled: false,
        };
        let shared = layout(
            "world",
            &[
                uniform(0, true, light),
                uniform(1, true, place),
                wgpu::BindGroupLayoutEntry { ty, ..masks },
                wgpu::BindGroupLayoutEntry { visibility: all, ..sampler(3) },
            ],
        );
        // (each kind of thing has as many values as it needs)
        let own = layout("own", &[uniform(0, false, 0)]);
        let pictures = layout("pictures", &[picture(0, true), sampler(1)]);
        let smooth = device.create_sampler(&wgpu::SamplerDescriptor {
            mag_filter: wgpu::FilterMode::Linear,
            min_filter: wgpu::FilterMode::Linear,
            mipmap_filter: wgpu::MipmapFilterMode::Linear,
            ..Default::default()
        });
        let letters = Image(show(&device, &pictures, letters, &smooth));
        let buffer = |label, count| {
            device.create_buffer(&wgpu::BufferDescriptor {
                label: Some(label),
                size: STRIDE * count,
                usage: wgpu::BufferUsages::UNIFORM | wgpu::BufferUsages::COPY_DST,
                mapped_at_creation: false,
            })
        };
        let (lights, at) = (buffer("light", 2), buffer("places", 64));
        let none = layers(&device, &queue, "no masks", [1; 2], &[]);
        let bound = bind(&device, &shared, [&lights, &at], &none, &smooth);
        let (_, bare) = values(&device, &queue, &own, &[0; 16]);
        Self {
            device,
            queue,
            format,
            shared,
            own,
            pictures,
            smooth,
            letters,
            lights,
            at,
            bound,
            bare,
            places: vec![],
            stood: vec![],
            of_layers: 0,
            holes: vec![],
            cut: None,
            cut_before: None,
            masks: none.clone(),
            none,
            has_ropes: false,
            bridged: Default::default(),
            writes: Cell::new(0),
            depth: None,
            #[cfg(any(test, target_arch = "wasm32"))]
            told: None,
        }
    }

    pub fn program(&self, kind: Kind<'static>) -> Program {
        self.program_of(kind, None, false)
    }
    /// The same of lines, a pixel wide.
    pub fn program_of_lines(&self, kind: Kind<'static>) -> Program {
        self.program_of(kind, None, true)
    }
    /// - `each`: what there is one of for each of many (`Pass::many`)
    pub fn program_of_many(&self, kind: Kind<'static>, each: wgpu::VertexBufferLayout<'static>) -> Program {
        self.program_of(kind, Some(each), false)
    }
    fn program_of(
        &self,
        kind: Kind<'static>,
        each: Option<wgpu::VertexBufferLayout<'static>>,
        is_lines: bool,
    ) -> Program {
        let mut groups = vec![Some(&self.shared), Some(&self.own)];
        groups.extend(kind.has_image.then_some(Some(&self.pictures)));
        let layout = self.device.create_pipeline_layout(&wgpu::PipelineLayoutDescriptor {
            label: Some(kind.name),
            bind_group_layouts: &groups,
            immediate_size: 0,
        });
        Program {
            // (`ASKS` in shaders/world.slang)
            asks: matches!(&kind.shader.source, wgpu::ShaderSource::Wgsl(text) if text.contains("@id(0) override")),
            shader: self.device.create_shader_module(kind.shader.clone()),
            device: self.device.clone(),
            format: self.format,
            layout,
            kind,
            each,
            is_lines,
            made: Default::default(),
        }
    }

    /// - `indices`: whole fours of bytes, of which `count` numbers of two bytes are meant. `values`: what the shader reads, if anything
    pub fn solid(&self, vertices: &[u8], indices: &[u8], count: u32, values: &[u8]) -> Solid {
        self.any_solid(vertices, indices, wgpu::IndexFormat::Uint16, count, values)
    }
    /// The same of more corners than two bytes can count.
    pub fn large_solid(&self, vertices: &[u8], indices: &[u32], values: &[u8]) -> Solid {
        let count = indices.len() as u32;
        self.any_solid(vertices, bytemuck::cast_slice(indices), wgpu::IndexFormat::Uint32, count, values)
    }
    /// - `pixel`: bytes of one
    pub fn image(&self, size: [u32; 2], format: wgpu::TextureFormat, pixel: u32, pixels: &[u8]) -> Image {
        let image = texture(&self.device, "image", size, format);
        write(&self.queue, &image, [0; 2], size, pixels, pixel);
        self.writes.update(|n| n + 1);
        Image(show(&self.device, &self.pictures, &image, &self.smooth))
    }

    fn any_solid(
        &self,
        vertices: &[u8],
        indices: &[u8],
        format: wgpu::IndexFormat,
        count: u32,
        values: &[u8],
    ) -> Solid {
        let buffer = |label, contents: &[u8], usage| {
            let size = contents.len() as u64;
            let usage = usage | wgpu::BufferUsages::COPY_DST;
            let descriptor = wgpu::BufferDescriptor { label: Some(label), size, usage, mapped_at_creation: false };
            let out = self.device.create_buffer(&descriptor);
            self.queue.write_buffer(&out, 0, contents);
            out
        };
        let none = [0; 16];
        let (values, bound) =
            self::values(&self.device, &self.queue, &self.own, if values.is_empty() { &none } else { values });
        self.writes.update(|n| n + 1);
        Solid {
            vertices: buffer("corners", vertices, wgpu::BufferUsages::VERTEX),
            indices: buffer("triangles", indices, wgpu::BufferUsages::INDEX),
            count,
            format,
            values,
            bound,
        }
    }
    /// - `now`: what there was, whose room is used again
    pub fn many<T: bytemuck::Pod>(&self, all: &[T], now: Option<Many>) -> Many {
        let bytes: &[u8] = bytemuck::cast_slice(all);
        let buffer = now.map(|m| m.buffer).filter(|b| b.size() >= bytes.len() as u64).unwrap_or_else(|| {
            self.device.create_buffer(&wgpu::BufferDescriptor {
                label: Some("many"),
                size: bytes.len().max(4) as u64,
                usage: wgpu::BufferUsages::VERTEX | wgpu::BufferUsages::COPY_DST,
                mapped_at_creation: false,
            })
        });
        self.queue.write_buffer(&buffer, 0, bytes);
        self.writes.update(|n| n + 1);
        Many { buffer, each: size_of::<T>(), count: all.len() as u32 }
    }
    pub fn values(&self, of: &Solid, values: &[u8]) {
        self.queue.write_buffer(&of.values, 0, values);
        self.writes.update(|n| n + 1);
    }

    /// Into a buffer that a layer has made itself.
    pub fn write(&self, to: &wgpu::Buffer, bytes: &[u8]) {
        self.queue.write_buffer(to, 0, bytes);
        self.writes.update(|n| n + 1);
    }

    /// Pictures of one byte a pixel in one, which a shader takes by their number; before them, as 0, an empty one.
    pub fn layers(&self, label: &str, size: [usize; 2], all: &[Vec<u8>]) -> wgpu::TextureView {
        layers(&self.device, &self.queue, label, size, all)
    }

    /// Nothing stands on the map in this frame.
    pub fn is_empty(&self) -> bool {
        self.of_layers == 0
    }
    pub(crate) fn begin(&mut self) {
        self.places.clear();
        self.stood.clear();
        self.holes.clear();
        self.cut_before = self.cut.take();
        self.of_layers = 0;
        self.has_ropes = false;
        self.bridged.clear();
    }
    /// It has the picture of a piece of the ground.
    fn on(&mut self, n: u32, cell: u16, corner: DVec2, side: f64) {
        let (at, stood) = (&mut self.places[n as usize], &mut self.stood[n as usize]);
        let round = metres_round(stood.place);
        let low = (corner - stood.place) * DVec2::new(1., -1.) * round;
        let share = 1. / (side * round);
        at.cell = [low.x, low.y, share, -share].map(|v| v as f32);
        stood.cell = Some(cell);
    }
    /// The matrices and places for the land's own meshes, and then all of the frame has its place.
    /// - `spans`: how low and how high each piece of the ground in sight reaches, metres above the sea
    pub(crate) fn light(&mut self, eye: &Eye, cells: &[TileId], spans: &[[f64; 2]], dark: bool, photo: bool) {
        self.of_layers = self.places.len();
        for (i, (cell, [low, high])) in cells.iter().zip(spans).enumerate() {
            let (corner, side) = cell.square();
            let metres = side * metres_round(corner);
            let ends = [DVec3::new(0., -metres, *low), DVec3::new(metres, 0., *high)];
            let n = self.put(eye, corner, ends, 1., f64::MAX);
            self.on(n, i as u16, corner, side);
        }
        if self.places.is_empty() {
            return;
        }
        if let Some(cut) = &self.cut {
            for (at, stood) in self.places.iter_mut().zip(&self.stood) {
                let ends = cut.ends(stood.place);
                if cut.meets(ends, stood.ends, Vec3::from(at.eye).into()) {
                    let ([low, high], one) = (ends, DVec2::ONE);
                    let share = one / (high - low);
                    at.cut = [low.x, low.y, share.x, share.y].map(|v| v as f32);
                }
            }
        }
        let masks = self.cut.as_ref().map_or(&self.none, |c| &c.masks.view);
        let larger = room(&self.device, &self.at, STRIDE * self.places.len() as u64);
        if larger.is_some() || *masks != self.masks {
            self.writes.update(|n| n + 1);
            self.masks = masks.clone();
            self.at = larger.unwrap_or(self.at.clone());
            self.bound = bind(&self.device, &self.shared, [&self.lights, &self.at], &self.masks, &self.smooth);
        }
        let light = Light::of(dark, photo, eye.camera.size, self.cut.as_ref());
        let mut through = light;
        through.roof[3] = 1. - THROUGH;
        self.queue.write_buffer(&self.lights, 0, &strided(&[light, through]));
        self.queue.write_buffer(&self.at, 0, &strided(&self.places));
    }
    fn put(&mut self, eye: &Eye, place: DVec2, ends: [DVec3; 2], lift: f64, reach: f64) -> u32 {
        let (camera, metres) = (eye.camera, eye.metres(place));
        let back = metres.inverse();
        self.stood.push(Stood { place, ends, cell: None });
        self.places.push(Place {
            clip: eye.clip(place).as_mat4().to_cols_array_2d(),
            eye: back.transform_point3(camera.eye()).as_vec3().into(),
            lift: lift as f32,
            middle: back.transform_point3(DVec3::ZERO).xy().as_vec2().into(),
            reach: reach.min(f32::MAX.into()) as f32,
            nearest: camera.nearest() as f32,
            own: [0.; 4],
            cut: [0.; 4],
            cell: [0.; 4],
        });
        self.places.len() as u32 - 1
    }

    /// - `ground`: the pictures of the pieces of the ground in sight
    pub(crate) fn pass<'a, 'p>(
        &'a self,
        pass: &'a mut wgpu::RenderPass<'p>,
        ground: &'a [&'a wgpu::BindGroup],
        how: How,
    ) -> Pass<'a, 'p> {
        Pass { pass, stage: self, ground, how, with: None, set: None, place: 0 }
    }

    /// Another one whenever a picture of it would be another.
    pub(crate) fn state(&self) -> u64 {
        let mut h = FxHasher::default();
        h.write(bytemuck::cast_slice(&self.places[..self.of_layers]));
        self.cut
            .as_ref()
            .map(|c| ([c.share, c.tops[0], c.tops[1], c.dim].map(f64::to_bits), c.was, c.now))
            .hash(&mut h);
        self.writes.get().hash(&mut h);
        h.finish()
    }

    /// Whether the distances of this frame are others than those drawn last, and then whether there are any at all.
    #[cfg(any(test, target_arch = "wasm32"))]
    pub(crate) fn news(&mut self, size: [u32; 2]) -> Option<bool> {
        let mut h = FxHasher::default();
        // (without anything there is one empty picture, whatever the size)
        if self.of_layers > 0 {
            (size, self.state()).hash(&mut h);
        }
        let now = Some(h.finish());
        (std::mem::replace(&mut self.told, now) != now).then_some(self.of_layers > 0)
    }
    /// Draws how far away what stands on the map is, one sample a pixel. Only a page needs it, for what it still draws of its
    /// own (docs/map-engine.md, "Two surfaces").
    #[cfg(any(test, target_arch = "wasm32"))]
    pub(crate) fn distances(&mut self, to: &wgpu::TextureView, size: [u32; 2], draw: impl Fn(&mut Pass)) {
        if self.depth.as_ref().is_none_or(|d| d.0 != size) {
            self.depth = Some((size, samples(&self.device, "distances", size, DEPTH, 1)));
        }
        let mut commands = self.device.create_command_encoder(&Default::default());
        {
            let depth = self.depth.as_ref().map(|d| &d.1);
            let mut pass = start(&mut commands, to, None, depth, [0., 0., 0., 1.]);
            draw(&mut self.pass(&mut pass, &[], How::Distance));
        }
        self.queue.submit([commands.finish()]);
    }

    pub(crate) fn trim(&mut self) {
        self.depth = None;
    }
}

/// What of the things is drawn: their colours, the same once more over what lies on the ground, or how far away they are.
#[derive(Clone, Copy, PartialEq, Eq)]
pub(crate) enum How {
    Colour,
    Through,
    #[cfg(any(test, target_arch = "wasm32"))]
    Distance,
}

pub struct Pass<'a, 'p> {
    pub(crate) pass: &'a mut wgpu::RenderPass<'p>,
    stage: &'a Stage,
    ground: &'a [&'a wgpu::BindGroup],
    pub(crate) how: How,
    /// The kind of what is drawn, as it is and where something may be left out; and which of them is set.
    with: Option<[wgpu::RenderPipeline; 2]>,
    set: Option<bool>,
    place: u32,
}
impl Pass<'_, '_> {
    /// It is drawn for the eye, not once more over what lies on the ground or for how far away it is.
    pub fn is_seen(&self) -> bool {
        self.how == How::Colour
    }
    /// What is drawn from here on is of this kind.
    pub fn with(&mut self, program: &Program) {
        #[cfg(any(test, target_arch = "wasm32"))]
        let far = self.how == How::Distance;
        #[cfg(not(any(test, target_arch = "wasm32")))]
        let far = false;
        let all = program.pipeline(far, false);
        let may = program.asks && (self.stage.cut.is_some() || !self.stage.holes.is_empty());
        let some = if may { program.pipeline(far, true) } else { all };
        self.with = Some([all.clone(), some.clone()]);
        self.set = None;
    }
    /// And stands at this place (`World::stand`, `World::lie`).
    pub fn at(&mut self, place: u32) {
        self.place = place;
        let light = u32::from(self.how == How::Through);
        self.pass.set_bind_group(0, &self.stage.bound, &[light * STRIDE as u32, place * STRIDE as u32]);
        // (only a colour has the ground on it)
        let cell = self.stage.stood[place as usize].cell;
        if let Some(ground) = cell.and_then(|c| self.ground.get(usize::from(c))) {
            self.pass.set_bind_group(2, *ground, &[]);
        }
    }
    pub fn draw(&mut self, solid: &Solid) {
        self.part(solid, 0..solid.count, 1);
    }
    /// With this picture (`Kind::has_image`).
    pub fn image(&mut self, image: &Image) {
        self.pass.set_bind_group(2, &image.0, &[]);
    }
    /// The same with the sheet of the map's letters.
    pub fn letters(&mut self) {
        self.pass.set_bind_group(2, &self.stage.letters.0, &[]);
    }
    /// All of its triangles for each of some of many (`Stage::program_of_many`).
    pub fn many(&mut self, solid: &Solid, many: &Many, which: Range<u32>) {
        // (not by the number of the first, which WebGL does not know)
        self.pass.set_vertex_buffer(1, many.buffer.slice(u64::from(which.start) * many.each as u64..));
        self.part(solid, 0..solid.count, which.end - which.start);
    }
    /// Some of its triangles, by the numbers of their corners, so many times over.
    pub fn part(&mut self, solid: &Solid, which: Range<u32>, times: u32) {
        self.ask(false);
        self.pass.set_bind_group(1, &solid.bound, &[]);
        self.pass.set_vertex_buffer(0, solid.vertices.slice(..));
        self.pass.set_index_buffer(solid.indices.slice(..), solid.format);
        self.pass.draw_indexed(which, 0, 0..times);
    }
    /// - `holed`: something is left out there though no place is open
    fn ask(&mut self, holed: bool) {
        let asks = holed || self.stage.places[self.place as usize].cut[2] > 0.;
        if let Some(with) = self.with.as_ref().filter(|_| self.set != Some(asks)) {
            self.pass.set_pipeline(&with[usize::from(asks)]);
            self.set = Some(asks);
        }
    }
    /// The land itself: the meshes of the pieces of the ground in sight, which of them have holes, and which are finer.
    pub(crate) fn land<'m>(
        &mut self,
        cells: impl Iterator<Item = (&'m wgpu::Buffer, bool, bool)>,
        triangles: &[(wgpu::Buffer, u32); 2],
    ) {
        self.pass.set_bind_group(1, &self.stage.bare, &[]);
        let mut is_fine = None;
        for (i, (mesh, holed, fine)) in cells.enumerate() {
            let (triangles, count) = &triangles[usize::from(fine)];
            if is_fine.replace(fine) != Some(fine) {
                self.pass.set_index_buffer(triangles.slice(..), wgpu::IndexFormat::Uint16);
            }
            self.at((self.stage.of_layers + i) as u32);
            self.ask(holed);
            self.pass.set_vertex_buffer(0, mesh.slice(..));
            self.pass.draw_indexed(0..*count, 0, 0..1);
        }
    }
}

fn show(
    device: &wgpu::Device,
    layout: &wgpu::BindGroupLayout,
    image: &wgpu::Texture,
    smooth: &wgpu::Sampler,
) -> wgpu::BindGroup {
    let view = image.create_view(&Default::default());
    device.create_bind_group(&wgpu::BindGroupDescriptor {
        label: Some("image"),
        layout,
        entries: &[
            wgpu::BindGroupEntry { binding: 0, resource: wgpu::BindingResource::TextureView(&view) },
            wgpu::BindGroupEntry { binding: 1, resource: wgpu::BindingResource::Sampler(smooth) },
        ],
    })
}

fn strided<T: bytemuck::Pod>(all: &[T]) -> Vec<u8> {
    let mut out = vec![0; STRIDE as usize * all.len()];
    for (t, to) in all.iter().zip(out.as_chunks_mut::<{ STRIDE as usize }>().0) {
        to[..size_of::<T>()].copy_from_slice(bytemuck::bytes_of(t));
    }
    out
}

fn values(
    device: &wgpu::Device,
    queue: &wgpu::Queue,
    layout: &wgpu::BindGroupLayout,
    values: &[u8],
) -> (wgpu::Buffer, wgpu::BindGroup) {
    let buffer = device.create_buffer(&wgpu::BufferDescriptor {
        label: Some("values"),
        size: values.len() as u64,
        usage: wgpu::BufferUsages::UNIFORM | wgpu::BufferUsages::COPY_DST,
        mapped_at_creation: false,
    });
    queue.write_buffer(&buffer, 0, values);
    let bound = device.create_bind_group(&wgpu::BindGroupDescriptor {
        label: Some("own"),
        layout,
        entries: &[wgpu::BindGroupEntry { binding: 0, resource: buffer.as_entire_binding() }],
    });
    (buffer, bound)
}

fn layers(
    device: &wgpu::Device,
    queue: &wgpu::Queue,
    label: &str,
    [wide, high]: [usize; 2],
    all: &[Vec<u8>],
) -> wgpu::TextureView {
    let size = [wide as u32, high as u32];
    let texture = device.create_texture(&wgpu::TextureDescriptor {
        label: Some(label),
        // (WebGL takes one that has a single picture for no array: there are always two)
        size: wgpu::Extent3d { width: size[0], height: size[1], depth_or_array_layers: all.len().max(1) as u32 + 1 },
        mip_level_count: 1,
        sample_count: 1,
        dimension: wgpu::TextureDimension::D2,
        format: wgpu::TextureFormat::R8Unorm,
        usage: wgpu::TextureUsages::TEXTURE_BINDING | wgpu::TextureUsages::COPY_DST,
        view_formats: &[],
        texture_binding_view_dimension: Some(wgpu::TextureViewDimension::D2Array),
    });
    if !all.is_empty() {
        let mut to = texture.as_image_copy();
        to.origin.z = 1;
        let rows =
            wgpu::TexelCopyBufferLayout { offset: 0, bytes_per_row: Some(size[0]), rows_per_image: Some(size[1]) };
        let size = wgpu::Extent3d { width: size[0], height: size[1], depth_or_array_layers: all.len() as u32 };
        queue.write_texture(to, &all.concat(), rows, size);
    }
    texture.create_view(&wgpu::TextureViewDescriptor {
        dimension: Some(wgpu::TextureViewDimension::D2Array),
        ..Default::default()
    })
}

fn bind(
    device: &wgpu::Device,
    layout: &wgpu::BindGroupLayout,
    [lights, places]: [&wgpu::Buffer; 2],
    masks: &wgpu::TextureView,
    soft: &wgpu::Sampler,
) -> wgpu::BindGroup {
    let entry = |binding, buffer, size: usize| wgpu::BindGroupEntry {
        binding,
        resource: wgpu::BindingResource::Buffer(wgpu::BufferBinding {
            buffer,
            offset: 0,
            size: wgpu::BufferSize::new(size as u64),
        }),
    };
    device.create_bind_group(&wgpu::BindGroupDescriptor {
        label: Some("world"),
        layout,
        entries: &[
            entry(0, lights, size_of::<Light>()),
            entry(1, places, size_of::<Place>()),
            wgpu::BindGroupEntry { binding: 2, resource: wgpu::BindingResource::TextureView(masks) },
            wgpu::BindGroupEntry { binding: 3, resource: wgpu::BindingResource::Sampler(soft) },
        ],
    })
}

/// How far the map has gone over from a flat one to a tilted one with heights.
pub(crate) fn tilted(eye: &Eye) -> f64 {
    if eye.has_land() {
        ramp(eye.camera.pitch, PITCHES)
    } else {
        0.
    }
}
/// How much things have grown at a zoom and a pitch.
pub(crate) fn rise(eye: &Eye) -> f64 {
    tilted(eye) * ramp(eye.camera.zoom, ZOOMS)
}
