//! What stands on the tilted map: one light, one depth with the land, and for each thing a place of its own to be measured
//! from. A layer says in `Layer::stand` what of it is seen, and draws it in `Layer::solid`.
use crate::build::What;
use crate::camera::TileId;
use crate::gpu::{picture, room, sampler, texture, uniform, write, DEPTH, SAMPLES, STRIDE};
#[cfg(any(test, target_arch = "wasm32"))]
use crate::gpu::{samples, start};
use crate::land::Eye;
use crate::photo::Photos;
use glam::{DVec2, DVec3, Vec3Swizzles};
use rustc_hash::{FxHashSet, FxHasher};
use std::cell::Cell;
use std::hash::{Hash, Hasher};
use std::ops::Range;

/// From which pitch and zoom on things grow out of the flat map, and where they have all of their height.
const PITCHES: [f64; 2] = [3., 16.];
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
}
impl Light {
    /// - `photo`: over pictures from the air it is plaster and tiles, by day and by night
    fn of(dark: bool, photo: bool, size: DVec2) -> Self {
        let (wall, roof, ground) = match (photo, dark) {
            (true, _) => ([0.71, 0.7, 0.67], [0.63, 0.6, 0.57], [0.45, 0.46, 0.41]),
            (_, false) => ([0.898; 3], [1.; 3], [0.973; 3]),
            (_, true) => ([0.196, 0.204, 0.212], [0.29, 0.298, 0.306], [0.082; 3]),
        };
        let (shade, foot) = if dark && !photo { (0.4, 0.34) } else { (0.21, 0.15) };
        let with = |[r, g, b]: [f32; 3], a| [r, g, b, a];
        Self {
            sun: [-0.3807, 0.4568, 0.8037, shade],
            wall: with(wall, foot),
            roof: with(roof, 1.),
            ground: with(ground, 0.65),
            kind: [f32::from(u8::from(dark)), f32::from(u8::from(photo)), 2. / size.x as f32, 2. / size.y as f32],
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
}

/// What a layer has to say what of it stands on the map in a frame, before anything of the frame is drawn.
pub struct World<'a> {
    pub eye: Eye<'a>,
    pub now: f64,
    /// Less motion was asked for.
    pub calm: bool,
    /// A journey is looked at as a whole: what is no help on the way is left out.
    pub quiet: bool,
    /// How much of their height things have at this zoom and pitch, 0…1; on the map without heights they have none.
    pub rise: f64,
    /// The map is dark; it has pictures from the air, and these are they.
    pub dark: bool,
    pub photos: Option<&'a Photos>,
    pub stage: &'a mut Stage,
    /// swisstopo's buildings (`kante_house::tile::key`) in whose place something else stood in the last frame.
    pub replaced: &'a FxHashSet<u64>,
    pub(crate) replaces: &'a mut FxHashSet<u64>,
    pub(crate) files: &'a mut Vec<String>,
    pub(crate) makes: &'a mut Vec<Make>,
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
    /// Something of the layer stands in the place of these buildings in this frame.
    pub fn replace(&mut self, keys: impl IntoIterator<Item = u64>) {
        self.replaces.extend(keys);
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
        let (camera, metres) = (self.eye.camera, self.eye.metres(place));
        let back = metres.inverse();
        self.stage.places.push(Place {
            clip: self.eye.clip(place).as_mat4().to_cols_array_2d(),
            eye: back.transform_point3(camera.eye()).as_vec3().into(),
            lift: lift as f32,
            middle: back.transform_point3(DVec3::ZERO).xy().as_vec2().into(),
            reach: reach as f32,
            nearest: camera.nearest() as f32,
            own: [0.; 4],
        });
        Some(self.stage.places.len() as u32 - 1)
    }
}

/// The part of the graphics chip that solid things share.
pub struct Stage {
    pub device: wgpu::Device,
    pub queue: wgpu::Queue,
    format: wgpu::TextureFormat,
    shared: wgpu::BindGroupLayout,
    own: wgpu::BindGroupLayout,
    pictures: wgpu::BindGroupLayout,
    smooth: wgpu::Sampler,
    /// The sheet of the map's letters (src/letters.rs), for what is written on things.
    pub letters: Image,
    lights: wgpu::Buffer,
    at: wgpu::Buffer,
    bound: wgpu::BindGroup,
    places: Vec<Place>,
    /// Counts what was given to the chip: with the places it tells whether a picture would be another.
    writes: Cell<u64>,
    /// Of the picture of distances, and what that was drawn from last.
    depth: Option<([u32; 2], wgpu::TextureView)>,
    #[cfg(any(test, target_arch = "wasm32"))]
    told: Option<u64>,
}

/// How a kind of thing is drawn: its colours, and how far away it is.
pub struct Program {
    colour: wgpu::RenderPipeline,
    /// Only a page needs it (`Stage::distances`).
    #[cfg(any(test, target_arch = "wasm32"))]
    distance: wgpu::RenderPipeline,
}
/// The shaders of a kind of thing, and what a corner of it is.
pub struct Kind<'a> {
    pub name: &'a str,
    pub shader: wgpu::ShaderModuleDescriptor<'a>,
    /// Of the corners, the colours and the distances.
    pub entries: [&'a str; 3],
    pub corner: wgpu::VertexBufferLayout<'a>,
    pub when: When,
    /// It reads an `Image` (group 2: the picture, and how to read it), given with `Pass::image`.
    pub has_image: bool,
}
/// When a kind of thing is drawn: with all that is solid (`Layer::solid`), or after it, mixed with what is there and hiding
/// nothing (`Layer::over`).
#[derive(Clone, Copy, PartialEq, Eq)]
pub enum When {
    Solid,
    Over,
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

impl Stage {
    pub fn new(device: wgpu::Device, queue: wgpu::Queue, format: wgpu::TextureFormat, letters: &wgpu::Texture) -> Self {
        let layout = |label, entries: &[wgpu::BindGroupLayoutEntry]| {
            device.create_bind_group_layout(&wgpu::BindGroupLayoutDescriptor { label: Some(label), entries })
        };
        let (light, place) = (size_of::<Light>() as u64, size_of::<Place>() as u64);
        let shared = layout("world", &[uniform(0, true, light), uniform(1, true, place)]);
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
        let bound = bind(&device, &shared, &lights, &at);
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
            places: vec![],
            writes: Cell::new(0),
            depth: None,
            #[cfg(any(test, target_arch = "wasm32"))]
            told: None,
        }
    }

    pub fn program(&self, kind: Kind) -> Program {
        self.program_of(kind, None)
    }
    /// - `each`: what there is one of for each of many (`Pass::many`)
    pub fn program_of_many(&self, kind: Kind, each: wgpu::VertexBufferLayout) -> Program {
        self.program_of(kind, Some(each))
    }
    fn program_of(&self, kind: Kind, each: Option<wgpu::VertexBufferLayout>) -> Program {
        let shader = self.device.create_shader_module(kind.shader);
        let mut groups = vec![Some(&self.shared), Some(&self.own)];
        groups.extend(kind.has_image.then_some(Some(&self.pictures)));
        let layout = self.device.create_pipeline_layout(&wgpu::PipelineLayoutDescriptor {
            label: Some(kind.name),
            bind_group_layouts: &groups,
            immediate_size: 0,
        });
        let buffers: Vec<_> = [Some(kind.corner)].into_iter().chain(each.map(Some)).collect();
        let pipeline = |entry, count, blend| {
            self.device.create_render_pipeline(&wgpu::RenderPipelineDescriptor {
                label: Some(kind.name),
                layout: Some(&layout),
                vertex: wgpu::VertexState {
                    module: &shader,
                    entry_point: Some(kind.entries[0]),
                    compilation_options: Default::default(),
                    buffers: &buffers,
                },
                primitive: Default::default(),
                depth_stencil: Some(wgpu::DepthStencilState {
                    format: DEPTH,
                    depth_write_enabled: Some(kind.when == When::Solid),
                    depth_compare: Some(wgpu::CompareFunction::LessEqual),
                    stencil: Default::default(),
                    bias: Default::default(),
                }),
                multisample: wgpu::MultisampleState { count, ..Default::default() },
                fragment: Some(wgpu::FragmentState {
                    module: &shader,
                    entry_point: Some(entry),
                    compilation_options: Default::default(),
                    targets: &[Some(wgpu::ColorTargetState {
                        format: self.format,
                        blend,
                        write_mask: wgpu::ColorWrites::ALL,
                    })],
                }),
                multiview_mask: None,
                cache: None,
            })
        };
        Program {
            colour: pipeline(kind.entries[1], SAMPLES, Some(wgpu::BlendState::PREMULTIPLIED_ALPHA_BLENDING)),
            #[cfg(any(test, target_arch = "wasm32"))]
            distance: pipeline(kind.entries[2], 1, None),
        }
    }

    /// - `indices`: whole fours of bytes, of which `count` numbers of two bytes are meant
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
        let values = buffer("values", values, wgpu::BufferUsages::UNIFORM);
        let bound = self.device.create_bind_group(&wgpu::BindGroupDescriptor {
            label: Some("own"),
            layout: &self.own,
            entries: &[wgpu::BindGroupEntry { binding: 0, resource: values.as_entire_binding() }],
        });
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

    /// Nothing stands on the map in this frame.
    pub fn is_empty(&self) -> bool {
        self.places.is_empty()
    }
    pub(crate) fn begin(&mut self) {
        self.places.clear();
    }
    /// All of the frame has its place.
    pub(crate) fn light(&mut self, dark: bool, photo: bool, size: DVec2) {
        if self.places.is_empty() {
            return;
        }
        if let Some(larger) = room(&self.device, &self.at, STRIDE * self.places.len() as u64) {
            self.bound = bind(&self.device, &self.shared, &self.lights, &larger);
            self.at = larger;
        }
        let light = Light::of(dark, photo, size);
        let mut through = light;
        through.roof[3] = 1. - THROUGH;
        self.queue.write_buffer(&self.lights, 0, &strided(&[light, through]));
        self.queue.write_buffer(&self.at, 0, &strided(&self.places));
    }

    pub(crate) fn pass<'a, 'p>(&'a self, pass: &'a mut wgpu::RenderPass<'p>, how: How) -> Pass<'a, 'p> {
        Pass { pass, stage: self, how }
    }

    /// Another number if what stands on the map in this frame looks unlike that of another frame.
    pub(crate) fn looks(&self) -> u64 {
        let mut h = FxHasher::default();
        if !self.places.is_empty() {
            h.write(bytemuck::cast_slice(&self.places));
            self.writes.get().hash(&mut h);
        }
        h.finish()
    }

    /// Whether the distances of this frame are others than those drawn last, and then whether there are any at all.
    #[cfg(any(test, target_arch = "wasm32"))]
    pub(crate) fn news(&mut self, size: [u32; 2]) -> Option<bool> {
        // (without anything there is one empty picture, whatever the size)
        let mut h = FxHasher::default();
        ((!self.places.is_empty()).then_some(size), self.looks()).hash(&mut h);
        let now = Some(h.finish());
        (std::mem::replace(&mut self.told, now) != now).then_some(!self.places.is_empty())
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
            draw(&mut self.pass(&mut pass, How::Distance));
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
    pass: &'a mut wgpu::RenderPass<'p>,
    stage: &'a Stage,
    how: How,
}
impl Pass<'_, '_> {
    /// What is drawn from here on is of this kind.
    pub fn with(&mut self, program: &Program) {
        self.pass.set_pipeline(match self.how {
            How::Colour | How::Through => &program.colour,
            #[cfg(any(test, target_arch = "wasm32"))]
            How::Distance => &program.distance,
        });
    }
    /// And stands at this place (`World::stand`).
    pub fn at(&mut self, place: u32) {
        let light = u32::from(self.how == How::Through);
        self.pass.set_bind_group(0, &self.stage.bound, &[light * STRIDE as u32, place * STRIDE as u32]);
    }
    pub fn draw(&mut self, solid: &Solid) {
        self.part(solid, 0..solid.count, 1);
    }
    /// With this picture (`Kind::has_image`).
    pub fn image(&mut self, image: &Image) {
        self.pass.set_bind_group(2, &image.0, &[]);
    }
    /// All of its triangles for each of some of many (`Stage::program_of_many`).
    pub fn many(&mut self, solid: &Solid, many: &Many, which: Range<u32>) {
        // (not by the number of the first, which WebGL does not know)
        self.pass.set_vertex_buffer(1, many.buffer.slice(u64::from(which.start) * many.each as u64..));
        self.part(solid, 0..solid.count, which.end - which.start);
    }
    /// Some of its triangles, by the numbers of their corners, so many times over.
    pub fn part(&mut self, solid: &Solid, which: Range<u32>, times: u32) {
        self.pass.set_bind_group(1, &solid.bound, &[]);
        self.pass.set_vertex_buffer(0, solid.vertices.slice(..));
        self.pass.set_index_buffer(solid.indices.slice(..), solid.format);
        self.pass.draw_indexed(which, 0, 0..times);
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

fn bind(
    device: &wgpu::Device,
    layout: &wgpu::BindGroupLayout,
    lights: &wgpu::Buffer,
    places: &wgpu::Buffer,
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
        entries: &[entry(0, lights, size_of::<Light>()), entry(1, places, size_of::<Place>())],
    })
}

/// How much things have grown at a zoom and a pitch.
pub(crate) fn rise(eye: &Eye) -> f64 {
    if !eye.has_land() {
        return 0.;
    }
    ramp(eye.camera.pitch, PITCHES) * ramp(eye.camera.zoom, ZOOMS)
}
