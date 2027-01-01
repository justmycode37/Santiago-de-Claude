//! The one place that touches the graphics chip. Every platform gets the limits of WebGL 2 and nothing more, so what
//! works on one works on all of them (docs/map-engine.md, "Limits").
use crate::land::{Land, SIDE};
use crate::later::{self, Later};
use crate::look::{Row, TABLE_WIDTH, TEXELS};
use crate::mesh::Vertex;
use crate::names::Quad;
use crate::sprite::Sprite;
use crate::world::{How, Kind, Pass, Program, Stage, When};
use rustc_hash::FxHashMap;
use std::error::Error;
use std::ops::Range;
use wgpu::util::DeviceExt;

pub struct Gpu {
    /// What stands on the map is drawn with it.
    pub stage: Stage,
    pub device: wgpu::Device,
    pub queue: wgpu::Queue,
    format: wgpu::TextureFormat,
    shader: wgpu::ShaderModule,
    /// Made when they are first needed: a surface with signs alone needs one of them.
    pipelines: FxHashMap<(Pipe, bool), Later>,
    /// Those that something was drawn with.
    #[cfg(test)]
    used: std::cell::RefCell<rustc_hash::FxHashSet<(Pipe, bool)>>,
    photos: wgpu::BindGroupLayout,
    corners: wgpu::Buffer,
    shared: wgpu::BindGroupLayout,
    frame: wgpu::Buffer,
    looks: wgpu::Texture,
    sprite: wgpu::Texture,
    letters: wgpu::Texture,
    smooth: wgpu::Sampler,
    bound: wgpu::BindGroup,
    each: wgpu::BindGroupLayout,
    tiles: wgpu::Buffer,
    tiles_bound: wgpu::BindGroup,
    quads: wgpu::Buffer,
    slanted: wgpu::Sampler,
    /// How the land is drawn, once there is any.
    ground: Option<Program>,
    triangles: Option<[(wgpu::Buffer, u32); 2]>,
    canvas: Option<Canvas>,
    still: Option<Still>,
    /// The samples of a cell's picture while it is drawn.
    cell: Option<wgpu::TextureView>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
enum Pipe {
    Ground,
    Photo,
    Sign,
    Shade,
    Hole,
}

struct Canvas {
    size: [u32; 2],
    colour: wgpu::TextureView,
    depth: Option<wgpu::TextureView>,
}

/// All of a picture but what stands over it, for as long as nothing else changes.
struct Still {
    size: [u32; 2],
    view: wgpu::TextureView,
    bound: wgpu::BindGroup,
    /// It is that of the last frame.
    is_there: bool,
}

pub struct Aerial<'a> {
    pub texture: &'a wgpu::BindGroup,
    pub corners: [[f32; 6]; 4],
}

pub struct TileMesh {
    vertices: wgpu::Buffer,
    indices: wgpu::Buffer,
}

/// The ground of a cell as it lies on the land, and the cell's mesh.
pub struct Cell {
    picture: wgpu::TextureView,
    bound: wgpu::BindGroup,
    mesh: wgpu::Buffer,
}
/// Pixels of a cell's picture on each side.
pub const CELL: u32 = 1024;

#[repr(C)]
#[derive(Clone, Copy, Debug, Default, bytemuck::Pod, bytemuck::Zeroable)]
pub struct Frame {
    pub size: [f32; 2],
    pub relief: f32,
    pub pad: f32,
    pub sprite: [f32; 2],
    pub letters: [f32; 2],
    pub shade: [[f32; 4]; 3],
}

#[repr(C)]
#[derive(Clone, Copy, Debug, Default, bytemuck::Pod, bytemuck::Zeroable)]
pub struct Tile {
    pub clip: [[f32; 4]; 4],
    pub part: [f32; 4],
    pub points: f32,
    pub ratio: f32,
    pub middle: f32,
    /// 1: all bridges stand on the land there.
    pub bridged: f32,
}

/// A tile in a picture, and which of its triangles: those under the relief, and those over it.
pub struct Draw<'a> {
    pub mesh: &'a TileMesh,
    pub tile: Tile,
    pub runs: [Vec<Range<u32>>; 2],
}

/// The flat ground: of the whole picture, or of one cell of the land.
#[derive(Default)]
pub struct Ground<'a> {
    pub photos: Vec<Aerial<'a>>,
    pub draws: Vec<Draw<'a>>,
    /// The slopes of the land, and which part of them.
    pub relief: Option<(&'a wgpu::BindGroup, [f32; 4])>,
    /// The triangles of holes in it, in the clip space.
    pub holes: Vec<[f32; 2]>,
    /// What the host lays over all of it: pictures, then shapes (`runs[1]`).
    pub overlay: Vec<Aerial<'a>>,
    pub shapes: Vec<Draw<'a>>,
}

/// A frame of one surface.
#[derive(Default)]
pub struct Picture<'a> {
    pub colour: [f32; 4],
    pub frame: Frame,
    /// Cells whose pictures are drawn anew first.
    pub anew: Vec<(&'a Cell, Ground<'a>)>,
    pub ground: Ground<'a>,
    /// The land in sight, in place of `ground`, whether each cell has holes, and whether its mesh is the finer one. (Where they lie: `Stage::light`.)
    pub land: Vec<(&'a Cell, bool, bool)>,
    /// What lies on the ground, and what stands over all.
    pub below: &'a [Quad],
    pub quads: Vec<&'a [Quad]>,
    /// Draws what stands on the land (`Layer::solid`).
    pub solids: Option<&'a dyn Fn(&mut Pass)>,
    /// What moves among that (`Layer::moving`).
    pub movers: Option<&'a dyn Fn(&mut Pass)>,
    /// And what is mixed with that (`Layer::over`).
    pub overs: Option<&'a dyn Fn(&mut Pass)>,
    /// All of it but `quads` is as in the frame before.
    pub is_still: bool,
}

/// The limits and features we ask for, wherever we run.
pub fn wanted(adapter: &wgpu::Adapter) -> wgpu::DeviceDescriptor<'static> {
    wgpu::DeviceDescriptor {
        label: Some("map"),
        required_features: wgpu::Features::empty(),
        // (but as large a picture as the screen needs)
        required_limits: wgpu::Limits::downlevel_webgl2_defaults().using_resolution(adapter.limits()),
        memory_hints: wgpu::MemoryHints::MemoryUsage,
        ..Default::default()
    }
}

/// How far apart blocks of values lie in one buffer.
pub const STRIDE: u64 = 256;
pub const SAMPLES: u32 = 4;
pub const DEPTH: wgpu::TextureFormat = wgpu::TextureFormat::Depth24Plus;
const LOOK_LINES: u32 = (65536 * TEXELS / TABLE_WIDTH) as u32;

/// What wgpu could not do and with what. (Of memory that was refused its own words are "Out of Memory" and no more.)
fn told(e: &wgpu::Error) -> String {
    let mut all = format!("wgpu error: {e}");
    let mut why = if matches!(e, wgpu::Error::OutOfMemory { .. }) { e.source() } else { None };
    while let Some(w) = why {
        all += &format!("; {w}");
        why = w.source();
    }
    all
}
fn named(label: &str, [width, height]: [u32; 2]) -> String {
    format!("{label}, {width} x {height}")
}

/// - `moves`: which of many in one buffer is said as it is drawn with. `size`: in bytes; 0: any
pub fn uniform(binding: u32, moves: bool, size: u64) -> wgpu::BindGroupLayoutEntry {
    wgpu::BindGroupLayoutEntry {
        binding,
        visibility: wgpu::ShaderStages::VERTEX_FRAGMENT,
        ty: wgpu::BindingType::Buffer {
            ty: wgpu::BufferBindingType::Uniform,
            has_dynamic_offset: moves,
            min_binding_size: wgpu::BufferSize::new(size),
        },
        count: None,
    }
}

/// - `smooth`: it is read between its pixels
pub fn picture(binding: u32, smooth: bool) -> wgpu::BindGroupLayoutEntry {
    wgpu::BindGroupLayoutEntry {
        binding,
        visibility: wgpu::ShaderStages::FRAGMENT,
        ty: wgpu::BindingType::Texture {
            sample_type: wgpu::TextureSampleType::Float { filterable: smooth },
            view_dimension: wgpu::TextureViewDimension::D2,
            multisampled: false,
        },
        count: None,
    }
}
pub fn sampler(binding: u32) -> wgpu::BindGroupLayoutEntry {
    wgpu::BindGroupLayoutEntry {
        binding,
        visibility: wgpu::ShaderStages::FRAGMENT,
        ty: wgpu::BindingType::Sampler(wgpu::SamplerBindingType::Filtering),
        count: None,
    }
}

/// A buffer that has room for `need` bytes: `None`, the one there is, or a larger one.
pub fn room(device: &wgpu::Device, now: &wgpu::Buffer, need: u64) -> Option<wgpu::Buffer> {
    (now.size() < need).then(|| {
        device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("larger"),
            size: need.next_power_of_two(),
            usage: now.usage(),
            mapped_at_creation: false,
        })
    })
}

pub fn texture(device: &wgpu::Device, label: &str, size: [u32; 2], format: wgpu::TextureFormat) -> wgpu::Texture {
    device.create_texture(&wgpu::TextureDescriptor {
        label: Some(&named(label, size)),
        size: wgpu::Extent3d { width: size[0], height: size[1], depth_or_array_layers: 1 },
        mip_level_count: 1,
        sample_count: 1,
        dimension: wgpu::TextureDimension::D2,
        format,
        usage: wgpu::TextureUsages::TEXTURE_BINDING | wgpu::TextureUsages::COPY_DST,
        view_formats: &[],
        texture_binding_view_dimension: None,
    })
}

/// - `pixel`: bytes of one
pub fn write(queue: &wgpu::Queue, to: &wgpu::Texture, [x, y]: [u32; 2], size: [u32; 2], bytes: &[u8], pixel: u32) {
    queue.write_texture(
        wgpu::TexelCopyTextureInfo {
            texture: to,
            mip_level: 0,
            origin: wgpu::Origin3d { x, y, z: 0 },
            aspect: wgpu::TextureAspect::All,
        },
        bytes,
        wgpu::TexelCopyBufferLayout { offset: 0, bytes_per_row: Some(size[0] * pixel), rows_per_image: Some(size[1]) },
        wgpu::Extent3d { width: size[0], height: size[1], depth_or_array_layers: 1 },
    );
}

/// Something to draw on for the length of a pass, `count` samples a pixel.
pub fn samples(
    device: &wgpu::Device,
    label: &str,
    size: [u32; 2],
    format: wgpu::TextureFormat,
    count: u32,
) -> wgpu::TextureView {
    let all = device.create_texture(&wgpu::TextureDescriptor {
        label: Some(&named(label, size)),
        size: wgpu::Extent3d { width: size[0], height: size[1], depth_or_array_layers: 1 },
        mip_level_count: 1,
        sample_count: count,
        dimension: wgpu::TextureDimension::D2,
        format,
        // (never read again: a phone's chip has them in its own memory alone)
        usage: wgpu::TextureUsages::RENDER_ATTACHMENT | wgpu::TextureUsages::TRANSIENT_ATTACHMENT,
        view_formats: &[],
        texture_binding_view_dimension: None,
    });
    all.create_view(&Default::default())
}

impl Gpu {
    /// - `format`: of the picture it draws into; without sRGB, so that colours mix as they do on a web page.
    pub fn new(device: wgpu::Device, queue: wgpu::Queue, format: wgpu::TextureFormat) -> Self {
        // (it ends in a panic as without this, which the host mends)
        device.on_uncaptured_error(std::sync::Arc::new(|e| panic!("{}", told(&e))));
        let shader = device.create_shader_module(wgpu::include_wgsl!("map.wgsl"));
        let layout = |label, entries: &[wgpu::BindGroupLayoutEntry]| {
            device.create_bind_group_layout(&wgpu::BindGroupLayoutDescriptor { label: Some(label), entries })
        };
        let shared = layout(
            "shared",
            &[
                uniform(0, false, size_of::<Frame>() as u64),
                wgpu::BindGroupLayoutEntry { visibility: wgpu::ShaderStages::VERTEX, ..picture(1, false) },
                picture(2, true),
                picture(3, true),
                sampler(4),
            ],
        );
        let each = layout("tile", &[uniform(0, true, size_of::<Tile>() as u64)]);
        let photos = layout("aerial", &[picture(1, true)]);
        let buffer = |label, size, usage| {
            device.create_buffer(&wgpu::BufferDescriptor {
                label: Some(label),
                size,
                usage: usage | wgpu::BufferUsages::COPY_DST,
                mapped_at_creation: false,
            })
        };
        let corners = buffer("aerial", 4096, wgpu::BufferUsages::VERTEX);
        let frame = buffer("frame", size_of::<Frame>() as u64, wgpu::BufferUsages::UNIFORM);
        let tiles = buffer("tiles", STRIDE * 64, wgpu::BufferUsages::UNIFORM);
        let quads = buffer("signs", 4096 * size_of::<Quad>() as u64, wgpu::BufferUsages::VERTEX);
        let sheet = crate::letters::SHEET;
        let looks = texture(&device, "looks", [TABLE_WIDTH as u32, LOOK_LINES], wgpu::TextureFormat::Rgba32Float);
        let sprite = texture(&device, "sprite", [1, 1], wgpu::TextureFormat::Rgba8Unorm);
        let letters = texture(&device, "letters", [sheet, sheet], wgpu::TextureFormat::R8Unorm);
        let linear = |anisotropy_clamp| {
            device.create_sampler(&wgpu::SamplerDescriptor {
                mag_filter: wgpu::FilterMode::Linear,
                min_filter: wgpu::FilterMode::Linear,
                mipmap_filter: wgpu::MipmapFilterMode::Linear,
                anisotropy_clamp,
                ..Default::default()
            })
        };
        let (smooth, slanted) = (linear(1), linear(4));
        let bound = bind(&device, &shared, &frame, [&looks, &sprite, &letters], &smooth);
        let tiles_bound = bind_tiles(&device, &each, &tiles);
        Self {
            stage: Stage::new(device.clone(), queue.clone(), format, &letters),
            device,
            queue,
            format,
            shader,
            pipelines: FxHashMap::default(),
            #[cfg(test)]
            used: Default::default(),
            photos,
            corners,
            shared,
            frame,
            looks,
            sprite,
            letters,
            smooth,
            bound,
            each,
            tiles,
            tiles_bound,
            quads,
            slanted,
            ground: None,
            triangles: None,
            canvas: None,
            still: None,
            cell: None,
        }
    }

    /// What the land is drawn with, if it is not there yet.
    fn begin_land(&mut self) {
        if self.triangles.is_some() {
            return;
        }
        self.triangles = Some([false, true].map(|is_fine| {
            let all = Land::triangles(is_fine);
            let buffer = self.device.create_buffer_init(&wgpu::util::BufferInitDescriptor {
                label: Some("land"),
                contents: bytemuck::cast_slice(&all),
                usage: wgpu::BufferUsages::INDEX,
            });
            (buffer, all.len() as u32)
        }));
        self.ground = Some(self.stage.program(Kind {
            name: "land",
            shader: wgpu::include_wgsl!("land.wgsl"),
            entries: ["landVertex", "landFragment"],
            corner: wgpu::VertexBufferLayout {
                array_stride: 12,
                step_mode: wgpu::VertexStepMode::Vertex,
                attributes: &wgpu::vertex_attr_array![0 => Float32x3],
            },
            when: When::Solid,
            has_image: true,
        }));
    }

    /// Whether a frame can be drawn: what is missing is being made.
    /// - `ground`: whether it lies on the land, if there is one. `photo`, `relief`: with such on it
    pub fn is_ready(&mut self, ground: Option<bool>, photo: bool, relief: bool) -> bool {
        let on_land = ground == Some(true);
        let deep = on_land || !self.stage.is_empty();
        let has_holes = !self.stage.holes.is_empty();
        let needs = [
            (Pipe::Ground, !on_land && deep, ground.is_some()),
            (Pipe::Photo, !on_land && deep, photo),
            (Pipe::Shade, false, on_land && relief),
            (Pipe::Hole, false, on_land && has_holes),
            (Pipe::Sign, deep, true),
        ];
        // (all of them are asked for at once)
        let mut is_ready = true;
        for (pipe, deep, _) in needs.into_iter().filter(|n| n.2) {
            is_ready &= self.pipeline(pipe, deep);
        }
        if on_land {
            // (the first thing that stands on it comes soon, and leaves a hole)
            self.pipeline(Pipe::Hole, false);
            self.begin_land();
            is_ready &= self.ground.as_ref().is_some_and(|g| g.pipeline(&self.stage.maker, false).is_some());
        }
        is_ready
    }
    /// Whether a picture can be kept and drawn again with only the signs new, if it has any.
    fn can_keep(&mut self, has_signs: bool) -> bool {
        let photo = self.pipeline(Pipe::Photo, false);
        (!has_signs || self.pipeline(Pipe::Sign, false)) && photo
    }

    /// - `deep`: in a picture that has a depth, where the land hides what is behind it
    /// - Returns: whether it is there. If not, it is being made.
    fn pipeline(&mut self, pipe: Pipe, deep: bool) -> bool {
        if self.pipelines.get(&(pipe, deep)).is_some_and(Later::is_made) {
            return true;
        }
        let make = self.recipe(pipe, deep);
        self.pipelines.entry((pipe, deep)).or_default().get(&self.stage.maker, make).is_some()
    }
    fn recipe(&self, pipe: Pipe, deep: bool) -> impl FnOnce() -> wgpu::RenderPipeline + wgpu::WasmNotSend + 'static {
        use wgpu::{vertex_attr_array as of, VertexAttribute};
        const GROUND: &[VertexAttribute] = &of![0 => Sint16x2, 1 => Snorm16x2, 2 => Snorm16x2, 3 => Uint16x2];
        const PHOTO: &[VertexAttribute] = &of![0 => Float32x4, 1 => Float32x2];
        const QUAD: &[VertexAttribute] = &of![
            0 => Float32x2, 1 => Float32x2, 2 => Float32x2, 3 => Uint16x4, 4 => Unorm8x4, 5 => Float32x2
        ];
        const HOLE: &[VertexAttribute] = &of![0 => Float32x2];
        let buffer = |stride: usize, step_mode, attributes| {
            Some(wgpu::VertexBufferLayout { array_stride: stride as u64, step_mode, attributes })
        };
        use wgpu::VertexStepMode::{Instance, Vertex as Corner};
        let [shared, each, photos, laid] =
            [&self.shared, &self.each, &self.photos, &self.stage.pictures].map(Clone::clone);
        let (name, groups, buffers, strip) = match pipe {
            Pipe::Ground => ("ground", vec![shared, each], vec![buffer(size_of::<Vertex>(), Corner, GROUND)], false),
            Pipe::Photo => ("photo", vec![shared, photos], vec![buffer(24, Corner, PHOTO)], true),
            Pipe::Sign => ("sign", vec![shared], vec![buffer(size_of::<Quad>(), Instance, QUAD)], true),
            Pipe::Shade => ("shade", vec![shared, each, laid], vec![], true),
            Pipe::Hole => ("hole", vec![], vec![buffer(8, Corner, HOLE)], false),
        };
        let (device, shader, format) = (self.device.clone(), self.shader.clone(), self.format);
        move || {
            let groups: Vec<_> = groups.iter().map(Some).collect();
            let layout = device.create_pipeline_layout(&wgpu::PipelineLayoutDescriptor {
                label: Some(name),
                bind_group_layouts: &groups,
                immediate_size: 0,
            });
            let is_hole = pipe == Pipe::Hole;
            later::pipeline(
                &device,
                &wgpu::RenderPipelineDescriptor {
                    label: Some(name),
                    layout: Some(&layout),
                    vertex: wgpu::VertexState {
                        module: &shader,
                        entry_point: Some(&format!("{name}Vertex")),
                        compilation_options: Default::default(),
                        buffers: &buffers,
                    },
                    primitive: wgpu::PrimitiveState {
                        topology: if strip {
                            wgpu::PrimitiveTopology::TriangleStrip
                        } else {
                            wgpu::PrimitiveTopology::TriangleList
                        },
                        ..Default::default()
                    },
                    depth_stencil: deep.then(|| wgpu::DepthStencilState {
                        format: DEPTH,
                        depth_write_enabled: Some(false),
                        depth_compare: Some(wgpu::CompareFunction::Always),
                        stencil: Default::default(),
                        bias: Default::default(),
                    }),
                    multisample: wgpu::MultisampleState { count: SAMPLES, ..Default::default() },
                    fragment: Some(wgpu::FragmentState {
                        module: &shader,
                        entry_point: Some(&format!("{name}Fragment")),
                        compilation_options: Default::default(),
                        targets: &[Some(wgpu::ColorTargetState {
                            format,
                            blend: (!is_hole).then_some(wgpu::BlendState::PREMULTIPLIED_ALPHA_BLENDING),
                            write_mask: if is_hole { wgpu::ColorWrites::ALPHA } else { wgpu::ColorWrites::ALL },
                        })],
                    }),
                    multiview_mask: None,
                    cache: None,
                },
            )
        }
    }
    fn made(&self, pipe: Pipe, deep: bool) -> &wgpu::RenderPipeline {
        #[cfg(test)]
        self.used.borrow_mut().insert((pipe, deep));
        self.pipelines[&(pipe, deep)].made().expect("a frame asks for what it needs before it begins")
    }

    pub fn mesh(&self, vertices: &[Vertex], indices: &[u32]) -> TileMesh {
        let buffer = |label, contents, usage| {
            self.device.create_buffer_init(&wgpu::util::BufferInitDescriptor { label: Some(label), contents, usage })
        };
        TileMesh {
            vertices: buffer("corners", bytemuck::cast_slice(vertices), wgpu::BufferUsages::VERTEX),
            indices: buffer("triangles", bytemuck::cast_slice(indices), wgpu::BufferUsages::INDEX),
        }
    }

    fn write(&self, to: &wgpu::Texture, at: [u32; 2], size: [u32; 2], bytes: &[u8], pixel: u32) {
        write(&self.queue, to, at, size, bytes, pixel);
    }

    pub fn looks(&self, rows: &mut Vec<Row>) {
        let to_line = TABLE_WIDTH / TEXELS;
        let lines = rows.len().div_ceil(to_line);
        if lines == 0 {
            return;
        }
        rows.resize(lines * to_line, Row::default());
        self.write(&self.looks, [0; 2], [TABLE_WIDTH as u32, lines as u32], bytemuck::cast_slice(rows), 16);
    }

    pub fn letters(&self, pixels: &[u8], lines: [u32; 2]) {
        let side = crate::letters::SHEET;
        let [from, to] = lines;
        let bytes = &pixels[(from * side) as usize..(to * side) as usize];
        self.write(&self.letters, [0, from], [side, to - from], bytes, 1);
    }

    pub fn sprite(&mut self, sprite: &Sprite) {
        self.sprite = texture(&self.device, "sprite", sprite.size, wgpu::TextureFormat::Rgba8Unorm);
        self.write(&self.sprite, [0; 2], sprite.size, &sprite.pixels, 4);
        self.rebind();
    }

    fn rebind(&mut self) {
        let pictures = [&self.looks, &self.sprite, &self.letters];
        self.bound = bind(&self.device, &self.shared, &self.frame, pictures, &self.smooth);
    }

    pub fn photo(&self, rgba: &[u8]) -> wgpu::BindGroup {
        let image = texture(&self.device, "aerial", [256; 2], wgpu::TextureFormat::Rgba8Unorm);
        self.write(&image, [0; 2], [256; 2], rgba, 4);
        self.bind_photo(&image.create_view(&Default::default()))
    }
    fn bind_photo(&self, view: &wgpu::TextureView) -> wgpu::BindGroup {
        self.device.create_bind_group(&wgpu::BindGroupDescriptor {
            label: Some("aerial"),
            layout: &self.photos,
            entries: &[wgpu::BindGroupEntry { binding: 1, resource: wgpu::BindingResource::TextureView(view) }],
        })
    }

    fn bind_laid(&self, view: &wgpu::TextureView) -> wgpu::BindGroup {
        self.device.create_bind_group(&wgpu::BindGroupDescriptor {
            label: Some("laid"),
            layout: &self.stage.pictures,
            entries: &[
                wgpu::BindGroupEntry { binding: 0, resource: wgpu::BindingResource::TextureView(view) },
                wgpu::BindGroupEntry { binding: 1, resource: wgpu::BindingResource::Sampler(&self.slanted) },
            ],
        })
    }
    /// The slopes of an elevation tile (src/land.rs).
    pub fn slopes(&self, pixels: &[u8]) -> wgpu::BindGroup {
        let size = [SIDE as u32; 2];
        let image = texture(&self.device, "slopes", size, wgpu::TextureFormat::Rgba8Unorm);
        self.write(&image, [0; 2], size, pixels, 4);
        self.bind_laid(&image.create_view(&Default::default()))
    }
    fn vertices(&self, label: &str, contents: &[u8]) -> wgpu::Buffer {
        let usage = wgpu::BufferUsages::VERTEX;
        self.device.create_buffer_init(&wgpu::util::BufferInitDescriptor { label: Some(label), contents, usage })
    }
    /// Something to draw on and to read from later.
    fn sheet(&self, label: &str, size: [u32; 2]) -> wgpu::TextureView {
        let sheet = self.device.create_texture(&wgpu::TextureDescriptor {
            label: Some(&named(label, size)),
            size: wgpu::Extent3d { width: size[0], height: size[1], depth_or_array_layers: 1 },
            mip_level_count: 1,
            sample_count: 1,
            dimension: wgpu::TextureDimension::D2,
            format: self.format,
            usage: wgpu::TextureUsages::TEXTURE_BINDING | wgpu::TextureUsages::RENDER_ATTACHMENT,
            view_formats: &[],
            texture_binding_view_dimension: None,
        });
        sheet.create_view(&Default::default())
    }
    pub fn cell(&self, corners: &[[f32; 3]]) -> Cell {
        let picture = self.sheet("cell", [CELL; 2]);
        let bound = self.bind_laid(&picture);
        Cell { picture, bound, mesh: self.vertices("land", bytemuck::cast_slice(corners)) }
    }
    /// The land under it is known better now.
    pub fn stand(&self, cell: &mut Cell, corners: &[[f32; 3]]) {
        cell.mesh = self.vertices("land", bytemuck::cast_slice(corners));
    }

    /// What only a frame needs goes until the next one, and what was given back before really goes.
    pub fn trim(&mut self) {
        (self.canvas, self.still, self.cell) = (None, None, None);
        let _ = self.device.poll(wgpu::PollType::Poll);
    }

    /// Draws a frame into `to`, `size` pixels large.
    pub fn draw(&mut self, to: &wgpu::TextureView, size: [u32; 2], picture: &Picture) {
        if !picture.is_still || !self.can_keep(picture.quads.iter().any(|q| !q.is_empty())) {
            // (a map that moves draws straight to the screen; one that does not is kept from its second frame on)
            if let Some(s) = &mut self.still {
                s.is_there = false;
            }
            return self.paint(to, size, picture, &picture.quads);
        }
        let mut still = self.still.take().filter(|s| s.size == size).unwrap_or_else(|| {
            let view = self.sheet("still", size);
            let bound = self.bind_photo(&view);
            Still { size, view, bound, is_there: false }
        });
        if !still.is_there {
            self.paint(&still.view, size, picture, &[]);
            still.is_there = true;
        }
        let corners = [[-1., 1., 0., 0.], [1., 1., 1., 0.], [-1., -1., 0., 1.], [1., -1., 1., 1.]];
        let corners = corners.map(|[x, y, u, v]: [f32; 4]| [x, y, 0., 1., u, v]);
        let ground = Ground { photos: vec![Aerial { texture: &still.bound, corners }], ..Default::default() };
        self.paint(to, size, &Picture { frame: picture.frame, ground, ..Default::default() }, &picture.quads);
        self.still = Some(still);
    }

    /// - `over`: in place of the picture's `quads`
    fn paint(&mut self, to: &wgpu::TextureView, size: [u32; 2], picture: &Picture, over: &[&[Quad]]) {
        let deep = !picture.land.is_empty() || picture.solids.is_some();
        if self.canvas.as_ref().is_none_or(|c| c.size != size) {
            let colour = samples(&self.device, "canvas", size, self.format, SAMPLES);
            self.canvas = Some(Canvas { size, colour, depth: None });
        }
        if let Some(c) = self.canvas.as_mut().filter(|c| deep && c.depth.is_none()) {
            c.depth = Some(samples(&self.device, "depth", size, DEPTH, SAMPLES));
        }
        if self.cell.is_none() && !picture.anew.is_empty() {
            self.cell = Some(samples(&self.device, "cell", [CELL; 2], self.format, SAMPLES));
        }
        self.queue.write_buffer(&self.frame, 0, bytemuck::bytes_of(&picture.frame));

        // What each pass takes from the buffers, one after the other.
        let grounds: Vec<&Ground> = picture.anew.iter().map(|(_, g)| g).chain([&picture.ground]).collect();
        let (mut tiles, mut corners): (Vec<Tile>, Vec<[[f32; 6]; 4]>) = (vec![], vec![]);
        for g in &grounds {
            corners.extend(g.photos.iter().chain(&g.overlay).map(|p| p.corners));
            tiles.extend(g.draws.iter().chain(&g.shapes).map(|d| d.tile));
            tiles.extend(g.relief.iter().map(|(_, part)| Tile { part: *part, ..Default::default() }));
        }
        let holes: Vec<[f32; 2]> = grounds.iter().flat_map(|g| g.holes.iter().copied()).collect();
        let holes = (!holes.is_empty()).then(|| self.vertices("holes", bytemuck::cast_slice(&holes)));
        let (is_photo, is_shaded) = (!corners.is_empty(), grounds.iter().any(|g| g.relief.is_some()));
        if is_photo {
            let bytes: &[u8] = bytemuck::cast_slice(&corners);
            self.corners = room(&self.device, &self.corners, bytes.len() as u64).unwrap_or(self.corners.clone());
            self.queue.write_buffer(&self.corners, 0, bytes);
        }
        if !tiles.is_empty() {
            let need = STRIDE * tiles.len() as u64;
            if let Some(larger) = room(&self.device, &self.tiles, need) {
                self.tiles_bound = bind_tiles(&self.device, &self.each, &larger);
                self.tiles = larger;
            }
            let mut bytes = vec![0u8; need as usize];
            for (t, to) in tiles.iter().zip(bytes.as_chunks_mut::<{ STRIDE as usize }>().0) {
                to[..size_of::<Tile>()].copy_from_slice(bytemuck::bytes_of(t));
            }
            self.queue.write_buffer(&self.tiles, 0, &bytes);
        }
        let below = picture.below.len();
        let quads = below + over.iter().map(|q| q.len()).sum::<usize>();
        if quads > 0 {
            self.quads =
                room(&self.device, &self.quads, (quads * size_of::<Quad>()) as u64).unwrap_or(self.quads.clone());
            let mut at = 0;
            for q in [&picture.below].into_iter().chain(over).filter(|q| !q.is_empty()) {
                let bytes: &[u8] = bytemuck::cast_slice(q);
                self.queue.write_buffer(&self.quads, at, bytes);
                at += bytes.len() as u64;
            }
        }
        if deep {
            self.begin_land();
        }
        let has_photos = |g: &Ground| !(g.photos.is_empty() && g.overlay.is_empty());
        let has_flat = !(picture.ground.draws.is_empty() && picture.ground.shapes.is_empty());
        for (pipe, deep, is_needed) in [
            (Pipe::Ground, false, !picture.anew.is_empty()),
            (Pipe::Ground, deep, has_flat),
            (Pipe::Photo, false, picture.anew.iter().any(|(_, g)| has_photos(g))),
            (Pipe::Photo, deep, has_photos(&picture.ground)),
            (Pipe::Shade, false, is_shaded),
            (Pipe::Hole, false, holes.is_some()),
            (Pipe::Sign, deep, quads > 0),
        ] {
            // Nothing is known that `is_ready` has not seen to before. Should it ever forget something, a frame that waits is
            // better than one that cannot be drawn: the pictures of the ground are kept, and would stay without it.
            if is_needed && !self.pipeline(pipe, deep) {
                let make = self.recipe(pipe, deep);
                self.pipelines.entry((pipe, deep)).or_default().now(make);
            }
        }

        let mut commands = self.device.create_command_encoder(&Default::default());
        let (mut tile, mut photo, mut hole) = (0, 0, 0);
        for (cell, ground) in &picture.anew {
            let samples = self.cell.as_ref().unwrap_or(&cell.picture);
            let mut pass = start(&mut commands, samples, Some(&cell.picture), None, picture.colour);
            pass.set_bind_group(0, &self.bound, &[]);
            self.ground(&mut pass, ground, false, &mut tile, &mut photo);
            if let Some(holes) = holes.as_ref().filter(|_| !ground.holes.is_empty()) {
                pass.set_pipeline(self.made(Pipe::Hole, false));
                pass.set_vertex_buffer(0, holes.slice(..));
                let from = hole;
                hole += ground.holes.len() as u32;
                pass.draw(from..hole, 0..1);
            }
        }
        let Some(canvas) = &self.canvas else { return };
        {
            let depth = canvas.depth.as_ref().filter(|_| deep);
            let mut pass = start(&mut commands, &canvas.colour, Some(to), depth, picture.colour);
            pass.set_bind_group(0, &self.bound, &[]);
            self.ground(&mut pass, &picture.ground, deep, &mut tile, &mut photo);
            let laid: Vec<&wgpu::BindGroup> = picture.land.iter().map(|(c, ..)| &c.bound).collect();
            if let (true, Some(triangles), Some(program)) = (deep, &self.triangles, &self.ground) {
                let mut pass = self.stage.pass(&mut pass, &laid, How::Colour);
                pass.with(program);
                pass.land(picture.land.iter().map(|(c, holed, fine)| (&c.mesh, *holed, *fine)), triangles);
            }
            let signs = |pass: &mut wgpu::RenderPass, which: Range<usize>| {
                if !which.is_empty() {
                    pass.set_pipeline(self.made(Pipe::Sign, deep));
                    pass.set_bind_group(0, &self.bound, &[]);
                    pass.set_vertex_buffer(0, self.quads.slice(..));
                    pass.draw(0..4, which.start as u32..which.end as u32);
                }
            };
            let solids = picture.solids;
            if let Some(draw) = solids {
                draw(&mut self.stage.pass(&mut pass, &laid, How::Colour));
            }
            signs(&mut pass, 0..below);
            if let Some(draw) = solids.filter(|_| below > 0) {
                draw(&mut self.stage.pass(&mut pass, &laid, How::Through));
            }
            if let Some(draw) = picture.movers {
                draw(&mut self.stage.pass(&mut pass, &laid, How::Colour));
            }
            if let Some(draw) = picture.overs.filter(|_| deep) {
                draw(&mut self.stage.pass(&mut pass, &laid, How::Colour));
            }
            signs(&mut pass, below..quads);
        }
        self.queue.submit([commands.finish()]);
    }

    /// - `deep`: the picture it is drawn in has a depth
    fn ground(&self, pass: &mut wgpu::RenderPass, g: &Ground, deep: bool, tile: &mut u32, photo: &mut u32) {
        let mut photos = |pass: &mut wgpu::RenderPass, photos: &[Aerial]| {
            if photos.is_empty() {
                return;
            }
            pass.set_pipeline(self.made(Pipe::Photo, deep));
            pass.set_vertex_buffer(0, self.corners.slice(..));
            for p in photos {
                pass.set_bind_group(1, p.texture, &[]);
                pass.draw(*photo..*photo + 4, 0..1);
                *photo += 4;
            }
        };
        let first = *tile;
        let relief = first + (g.draws.len() + g.shapes.len()) as u32;
        *tile = relief + u32::from(g.relief.is_some());
        let draws = |pass: &mut wgpu::RenderPass, all: &[Draw], first: u32, over: usize| {
            if all.iter().any(|d| !d.runs[over].is_empty()) {
                pass.set_pipeline(self.made(Pipe::Ground, deep));
            }
            for (i, d) in all.iter().enumerate().filter(|(_, d)| !d.runs[over].is_empty()) {
                pass.set_bind_group(1, &self.tiles_bound, &[(first + i as u32) * STRIDE as u32]);
                pass.set_vertex_buffer(0, d.mesh.vertices.slice(..));
                pass.set_index_buffer(d.mesh.indices.slice(..), wgpu::IndexFormat::Uint32);
                for run in &d.runs[over] {
                    pass.draw_indexed(run.clone(), 0, 0..1);
                }
            }
        };
        photos(pass, &g.photos);
        draws(pass, &g.draws, first, 0);
        if let Some((slopes, _)) = g.relief {
            pass.set_pipeline(self.made(Pipe::Shade, false));
            pass.set_bind_group(1, &self.tiles_bound, &[relief * STRIDE as u32]);
            pass.set_bind_group(2, slopes, &[]);
            pass.draw(0..4, 0..1);
        }
        draws(pass, &g.draws, first, 1);
        photos(pass, &g.overlay);
        draws(pass, &g.shapes, first + g.draws.len() as u32, 1);
    }
}

/// - `on`: where it is drawn. `to`: what is made of its samples, if there is more than one a pixel
pub fn start<'a>(
    commands: &'a mut wgpu::CommandEncoder,
    on: &wgpu::TextureView,
    to: Option<&wgpu::TextureView>,
    depth: Option<&wgpu::TextureView>,
    colour: [f32; 4],
) -> wgpu::RenderPass<'a> {
    let [r, g, b, a] = colour.map(f64::from);
    commands.begin_render_pass(&wgpu::RenderPassDescriptor {
        label: Some("map"),
        color_attachments: &[Some(wgpu::RenderPassColorAttachment {
            view: on,
            depth_slice: None,
            resolve_target: to,
            ops: wgpu::Operations {
                load: wgpu::LoadOp::Clear(wgpu::Color { r, g, b, a }),
                // (only the picture made of it is kept: a phone's chip need not write the samples to memory)
                store: if to.is_some() { wgpu::StoreOp::Discard } else { wgpu::StoreOp::Store },
            },
        })],
        depth_stencil_attachment: depth.map(|view| wgpu::RenderPassDepthStencilAttachment {
            view,
            depth_ops: Some(wgpu::Operations { load: wgpu::LoadOp::Clear(1.), store: wgpu::StoreOp::Discard }),
            stencil_ops: None,
        }),
        timestamp_writes: None,
        occlusion_query_set: None,
        multiview_mask: None,
    })
}

fn bind(
    device: &wgpu::Device,
    layout: &wgpu::BindGroupLayout,
    frame: &wgpu::Buffer,
    pictures: [&wgpu::Texture; 3],
    smooth: &wgpu::Sampler,
) -> wgpu::BindGroup {
    let views = pictures.map(|t| t.create_view(&Default::default()));
    let mut entries = vec![wgpu::BindGroupEntry { binding: 0, resource: frame.as_entire_binding() }];
    entries.extend(
        views
            .iter()
            .zip([1, 2, 3])
            .map(|(v, binding)| wgpu::BindGroupEntry { binding, resource: wgpu::BindingResource::TextureView(v) }),
    );
    entries.push(wgpu::BindGroupEntry { binding: 4, resource: wgpu::BindingResource::Sampler(smooth) });
    device.create_bind_group(&wgpu::BindGroupDescriptor { label: Some("shared"), layout, entries: &entries })
}

fn bind_tiles(device: &wgpu::Device, layout: &wgpu::BindGroupLayout, tiles: &wgpu::Buffer) -> wgpu::BindGroup {
    device.create_bind_group(&wgpu::BindGroupDescriptor {
        label: Some("tiles"),
        layout,
        entries: &[wgpu::BindGroupEntry {
            binding: 0,
            resource: wgpu::BindingResource::Buffer(wgpu::BufferBinding {
                buffer: tiles,
                offset: 0,
                size: wgpu::BufferSize::new(size_of::<Tile>() as u64),
            }),
        }],
    })
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;

    /// One test at a time has a graphics chip: drivers fall over while several begin and end at once.
    pub fn alone() -> std::sync::MutexGuard<'static, ()> {
        static ONE: std::sync::Mutex<()> = std::sync::Mutex::new(());
        ONE.lock().unwrap_or_else(std::sync::PoisonError::into_inner)
    }

    /// `None`: there is nothing to draw with on this computer, and what needs it is not tested.
    pub fn gpu() -> Option<Gpu> {
        let instance = wgpu::Instance::new(wgpu::InstanceDescriptor::new_without_display_handle_from_env());
        let adapter = pollster::block_on(instance.request_adapter(&Default::default())).ok()?;
        let (device, queue) = pollster::block_on(adapter.request_device(&wanted(&adapter))).ok()?;
        Some(Gpu::new(device, queue, wgpu::TextureFormat::Rgba8Unorm))
    }

    /// The pipelines of the ground that were made, and nothing was ever drawn with them.
    pub fn idle(gpu: &Gpu) -> Vec<String> {
        let used = gpu.used.borrow();
        let mut out: Vec<_> = gpu.pipelines.keys().filter(|k| !used.contains(k)).map(|k| format!("{k:?}")).collect();
        out.sort();
        out
    }

    /// The pixels of a picture whose rows are whole 256 bytes.
    pub fn read(gpu: &Gpu, from: &wgpu::Texture) -> Vec<u8> {
        let (row, size) = (from.width() * 4, from.size());
        let to = gpu.device.create_buffer(&wgpu::BufferDescriptor {
            label: None,
            size: u64::from(row * size.height),
            usage: wgpu::BufferUsages::COPY_DST | wgpu::BufferUsages::MAP_READ,
            mapped_at_creation: false,
        });
        let layout = wgpu::TexelCopyBufferLayout { offset: 0, bytes_per_row: Some(row), rows_per_image: None };
        let mut work = gpu.device.create_command_encoder(&Default::default());
        work.copy_texture_to_buffer(from.as_image_copy(), wgpu::TexelCopyBufferInfo { buffer: &to, layout }, size);
        gpu.queue.submit([work.finish()]);
        to.slice(..).map_async(wgpu::MapMode::Read, |r| r.unwrap());
        gpu.device.poll(wgpu::PollType::Wait { submission_index: None, timeout: None }).unwrap();
        let pixels = to.slice(..).get_mapped_range().unwrap().to_vec();
        pixels
    }

    #[test]
    fn what_was_refused_is_named() {
        #[derive(Debug)]
        struct Step(&'static str, Option<Box<Step>>);
        impl std::fmt::Display for Step {
            fn fmt(&self, f: &mut std::fmt::Formatter) -> std::fmt::Result {
                f.write_str(self.0)
            }
        }
        impl Error for Step {
            fn source(&self) -> Option<&(dyn Error + 'static)> {
                self.1.as_ref().map(|s| &**s as _)
            }
        }
        let source = Box::new(Step("In create_texture", Some(Box::new(Step("Not enough memory left", None)))));
        let all = told(&wgpu::Error::OutOfMemory { source });
        assert_eq!(all, "wgpu error: Out of Memory; In create_texture; Not enough memory left");
        // And of a chip's own error: which picture, and how large.
        let _alone = alone();
        let Some(gpu) = gpu() else { return };
        let make = || texture(&gpu.device, "far too large", [1 << 20, 3], wgpu::TextureFormat::R8Unorm);
        let why = std::panic::catch_unwind(std::panic::AssertUnwindSafe(make)).unwrap_err();
        let why = why.downcast_ref::<String>().unwrap();
        assert!(why.contains("far too large, 1048576 x 3"), "{why}");
    }
}
