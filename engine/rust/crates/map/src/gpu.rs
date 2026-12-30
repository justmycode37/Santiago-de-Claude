//! The one place that touches the graphics chip. Every platform gets the limits of WebGL 2 and nothing more, so what
//! works on one works on all of them (docs/map-engine.md, "Limits").
use crate::look::{Row, TABLE_WIDTH, TEXELS};
use crate::mesh::Vertex;
use crate::names::Quad;
use crate::sprite::Sprite;
use wgpu::util::DeviceExt;

pub struct Gpu {
    pub device: wgpu::Device,
    pub queue: wgpu::Queue,
    format: wgpu::TextureFormat,
    samples: u32,
    aerial: wgpu::RenderPipeline,
    photos: wgpu::BindGroupLayout,
    corners: wgpu::Buffer,
    ground: wgpu::RenderPipeline,
    signs: wgpu::RenderPipeline,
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
    canvas: Option<(wgpu::TextureView, [u32; 2])>,
}

pub struct Aerial<'a> {
    pub texture: &'a wgpu::BindGroup,
    pub corners: [[f32; 6]; 4],
}

pub struct TileMesh {
    vertices: wgpu::Buffer,
    indices: wgpu::Buffer,
}

#[repr(C)]
#[derive(Clone, Copy, Debug, Default, bytemuck::Pod, bytemuck::Zeroable)]
pub struct Frame {
    pub size: [f32; 2],
    pub ratio: f32,
    pub middle: f32,
    pub sprite: [f32; 2],
    pub letters: [f32; 2],
}

#[repr(C)]
#[derive(Clone, Copy, Debug, Default, bytemuck::Pod, bytemuck::Zeroable)]
pub struct Tile {
    pub clip: [[f32; 4]; 4],
    pub part: [f32; 4],
    pub points: f32,
    pub pad: [f32; 3],
}

/// A tile in a frame, and which of its triangles.
pub struct Draw<'a> {
    pub mesh: &'a TileMesh,
    pub tile: Tile,
    pub runs: Vec<std::ops::Range<u32>>,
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

const STRIDE: u64 = 256;
const LOOK_LINES: u32 = (65536 * TEXELS / TABLE_WIDTH) as u32;

fn texture(device: &wgpu::Device, label: &str, size: [u32; 2], format: wgpu::TextureFormat) -> wgpu::Texture {
    device.create_texture(&wgpu::TextureDescriptor {
        label: Some(label),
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

impl Gpu {
    /// - `format`: of the picture it draws into; without sRGB, so that colours mix as they do on a web page.
    pub fn new(device: wgpu::Device, queue: wgpu::Queue, format: wgpu::TextureFormat) -> Self {
        let samples = 4;
        let shader = device.create_shader_module(wgpu::include_wgsl!("map.wgsl"));
        let both = wgpu::ShaderStages::VERTEX_FRAGMENT;
        let uniform = |binding, moves, size| wgpu::BindGroupLayoutEntry {
            binding,
            visibility: both,
            ty: wgpu::BindingType::Buffer {
                ty: wgpu::BufferBindingType::Uniform,
                has_dynamic_offset: moves,
                min_binding_size: wgpu::BufferSize::new(size),
            },
            count: None,
        };
        let picture = |binding, visibility, filterable| wgpu::BindGroupLayoutEntry {
            binding,
            visibility,
            ty: wgpu::BindingType::Texture {
                sample_type: wgpu::TextureSampleType::Float { filterable },
                view_dimension: wgpu::TextureViewDimension::D2,
                multisampled: false,
            },
            count: None,
        };
        let shared = device.create_bind_group_layout(&wgpu::BindGroupLayoutDescriptor {
            label: Some("shared"),
            entries: &[
                uniform(0, false, size_of::<Frame>() as u64),
                picture(1, wgpu::ShaderStages::VERTEX, false),
                picture(2, wgpu::ShaderStages::FRAGMENT, true),
                picture(3, wgpu::ShaderStages::FRAGMENT, true),
                wgpu::BindGroupLayoutEntry {
                    binding: 4,
                    visibility: wgpu::ShaderStages::FRAGMENT,
                    ty: wgpu::BindingType::Sampler(wgpu::SamplerBindingType::Filtering),
                    count: None,
                },
            ],
        });
        let each = device.create_bind_group_layout(&wgpu::BindGroupLayoutDescriptor {
            label: Some("tile"),
            entries: &[uniform(0, true, size_of::<Tile>() as u64)],
        });
        let pipeline = |name: &str, groups: &[Option<&wgpu::BindGroupLayout>], buffer, strip| {
            let layout = device.create_pipeline_layout(&wgpu::PipelineLayoutDescriptor {
                label: Some(name),
                bind_group_layouts: groups,
                immediate_size: 0,
            });
            device.create_render_pipeline(&wgpu::RenderPipelineDescriptor {
                label: Some(name),
                layout: Some(&layout),
                vertex: wgpu::VertexState {
                    module: &shader,
                    entry_point: Some(&format!("{name}Vertex")),
                    compilation_options: Default::default(),
                    buffers: &[Some(buffer)],
                },
                primitive: wgpu::PrimitiveState {
                    topology: if strip {
                        wgpu::PrimitiveTopology::TriangleStrip
                    } else {
                        wgpu::PrimitiveTopology::TriangleList
                    },
                    ..Default::default()
                },
                depth_stencil: None,
                multisample: wgpu::MultisampleState { count: samples, ..Default::default() },
                fragment: Some(wgpu::FragmentState {
                    module: &shader,
                    entry_point: Some(&format!("{name}Fragment")),
                    compilation_options: Default::default(),
                    targets: &[Some(wgpu::ColorTargetState {
                        format,
                        blend: Some(wgpu::BlendState::PREMULTIPLIED_ALPHA_BLENDING),
                        write_mask: wgpu::ColorWrites::ALL,
                    })],
                }),
                multiview_mask: None,
                cache: None,
            })
        };
        let corner = wgpu::vertex_attr_array![0 => Sint16x2, 1 => Snorm16x2, 2 => Snorm16x2, 3 => Uint16x2];
        let ground = pipeline(
            "ground",
            &[Some(&shared), Some(&each)],
            wgpu::VertexBufferLayout {
                array_stride: size_of::<Vertex>() as u64,
                step_mode: wgpu::VertexStepMode::Vertex,
                attributes: &corner,
            },
            false,
        );
        let photos = device.create_bind_group_layout(&wgpu::BindGroupLayoutDescriptor {
            label: Some("aerial"),
            entries: &[picture(1, wgpu::ShaderStages::FRAGMENT, true)],
        });
        let photo_corner = wgpu::vertex_attr_array![0 => Float32x4, 1 => Float32x2];
        let aerial = pipeline(
            "photo",
            &[Some(&shared), Some(&photos)],
            wgpu::VertexBufferLayout {
                array_stride: size_of::<[f32; 6]>() as u64,
                step_mode: wgpu::VertexStepMode::Vertex,
                attributes: &photo_corner,
            },
            true,
        );
        let quad = wgpu::vertex_attr_array![
            0 => Float32x2, 1 => Float32x2, 2 => Float32x2, 3 => Uint16x4, 4 => Unorm8x4, 5 => Float32x2
        ];
        let signs = pipeline(
            "sign",
            &[Some(&shared)],
            wgpu::VertexBufferLayout {
                array_stride: size_of::<Quad>() as u64,
                step_mode: wgpu::VertexStepMode::Instance,
                attributes: &quad,
            },
            true,
        );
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
        let smooth = device.create_sampler(&wgpu::SamplerDescriptor {
            mag_filter: wgpu::FilterMode::Linear,
            min_filter: wgpu::FilterMode::Linear,
            ..Default::default()
        });
        let bound = bind(&device, &shared, &frame, [&looks, &sprite, &letters], &smooth);
        let tiles_bound = bind_tiles(&device, &each, &tiles);
        Self {
            device,
            queue,
            format,
            samples,
            aerial,
            photos,
            corners,
            ground,
            signs,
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
            canvas: None,
        }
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

    fn write(&self, to: &wgpu::Texture, line: u32, size: [u32; 2], bytes: &[u8], pixel: u32) {
        self.queue.write_texture(
            wgpu::TexelCopyTextureInfo {
                texture: to,
                mip_level: 0,
                origin: wgpu::Origin3d { x: 0, y: line, z: 0 },
                aspect: wgpu::TextureAspect::All,
            },
            bytes,
            wgpu::TexelCopyBufferLayout {
                offset: 0,
                bytes_per_row: Some(size[0] * pixel),
                rows_per_image: Some(size[1]),
            },
            wgpu::Extent3d { width: size[0], height: size[1], depth_or_array_layers: 1 },
        );
    }

    pub fn looks(&self, rows: &mut Vec<Row>) {
        let to_line = TABLE_WIDTH / TEXELS;
        let lines = rows.len().div_ceil(to_line);
        if lines == 0 {
            return;
        }
        rows.resize(lines * to_line, Row::default());
        self.write(&self.looks, 0, [TABLE_WIDTH as u32, lines as u32], bytemuck::cast_slice(rows), 16);
    }

    pub fn letters(&self, pixels: &[u8], lines: [u32; 2]) {
        let side = crate::letters::SHEET;
        let [from, to] = lines;
        let bytes = &pixels[(from * side) as usize..(to * side) as usize];
        self.write(&self.letters, from, [side, to - from], bytes, 1);
    }

    pub fn sprite(&mut self, sprite: &Sprite) {
        self.sprite = texture(&self.device, "sprite", sprite.size, wgpu::TextureFormat::Rgba8Unorm);
        self.write(&self.sprite, 0, sprite.size, &sprite.pixels, 4);
        let pictures = [&self.looks, &self.sprite, &self.letters];
        self.bound = bind(&self.device, &self.shared, &self.frame, pictures, &self.smooth);
    }

    pub fn photo(&self, rgba: &[u8]) -> wgpu::BindGroup {
        let image = texture(&self.device, "aerial", [256; 2], wgpu::TextureFormat::Rgba8Unorm);
        self.write(&image, 0, [256; 2], rgba, 4);
        self.device.create_bind_group(&wgpu::BindGroupDescriptor {
            label: Some("aerial"),
            layout: &self.photos,
            entries: &[wgpu::BindGroupEntry {
                binding: 1,
                resource: wgpu::BindingResource::TextureView(&image.create_view(&Default::default())),
            }],
        })
    }

    #[allow(clippy::too_many_arguments)]
    /// Draws a frame into `to`, `size` pixels large.
    pub fn draw(
        &mut self,
        to: &wgpu::TextureView,
        size: [u32; 2],
        ground: [f32; 4],
        frame: &Frame,
        photos: &[Aerial],
        tiles: &[Draw],
        quads: &[Quad],
    ) {
        if self.canvas.as_ref().is_none_or(|c| c.1 != size) {
            let canvas = self.device.create_texture(&wgpu::TextureDescriptor {
                label: Some("canvas"),
                size: wgpu::Extent3d { width: size[0], height: size[1], depth_or_array_layers: 1 },
                mip_level_count: 1,
                sample_count: self.samples,
                dimension: wgpu::TextureDimension::D2,
                format: self.format,
                usage: wgpu::TextureUsages::RENDER_ATTACHMENT,
                view_formats: &[],
                texture_binding_view_dimension: None,
            });
            self.canvas = Some((canvas.create_view(&Default::default()), size));
        }
        self.queue.write_buffer(&self.frame, 0, bytemuck::bytes_of(frame));
        if !photos.is_empty() {
            let vertices: Vec<_> = photos.iter().map(|p| p.corners).collect();
            let bytes: &[u8] = bytemuck::cast_slice(&vertices);
            if self.corners.size() < bytes.len() as u64 {
                self.corners = self.device.create_buffer(&wgpu::BufferDescriptor {
                    label: Some("aerial"),
                    size: (bytes.len() as u64).next_power_of_two(),
                    usage: wgpu::BufferUsages::VERTEX | wgpu::BufferUsages::COPY_DST,
                    mapped_at_creation: false,
                });
            }
            self.queue.write_buffer(&self.corners, 0, bytes);
        }
        if !tiles.is_empty() {
            let need = STRIDE * tiles.len() as u64;
            if self.tiles.size() < need {
                self.tiles = self.device.create_buffer(&wgpu::BufferDescriptor {
                    label: Some("tiles"),
                    size: need.next_power_of_two(),
                    usage: wgpu::BufferUsages::UNIFORM | wgpu::BufferUsages::COPY_DST,
                    mapped_at_creation: false,
                });
                self.tiles_bound = bind_tiles(&self.device, &self.each, &self.tiles);
            }
            let mut bytes = vec![0u8; need as usize];
            for (t, to) in tiles.iter().zip(bytes.as_chunks_mut::<{ STRIDE as usize }>().0) {
                to[..size_of::<Tile>()].copy_from_slice(bytemuck::bytes_of(&t.tile));
            }
            self.queue.write_buffer(&self.tiles, 0, &bytes);
        }
        if !quads.is_empty() {
            let bytes: &[u8] = bytemuck::cast_slice(quads);
            if self.quads.size() < bytes.len() as u64 {
                self.quads = self.device.create_buffer(&wgpu::BufferDescriptor {
                    label: Some("signs"),
                    size: (bytes.len() as u64).next_power_of_two(),
                    usage: wgpu::BufferUsages::VERTEX | wgpu::BufferUsages::COPY_DST,
                    mapped_at_creation: false,
                });
            }
            self.queue.write_buffer(&self.quads, 0, bytes);
        }
        let mut commands = self.device.create_command_encoder(&Default::default());
        {
            let [r, g, b, a] = ground.map(f64::from);
            let mut pass = commands.begin_render_pass(&wgpu::RenderPassDescriptor {
                label: Some("map"),
                color_attachments: &[Some(wgpu::RenderPassColorAttachment {
                    view: self.canvas.as_ref().map_or(to, |c| &c.0),
                    depth_slice: None,
                    resolve_target: Some(to),
                    ops: wgpu::Operations {
                        load: wgpu::LoadOp::Clear(wgpu::Color { r, g, b, a }),
                        // (only the picture made of it is kept: a phone's chip need not write the samples to memory)
                        store: wgpu::StoreOp::Discard,
                    },
                })],
                depth_stencil_attachment: None,
                timestamp_writes: None,
                occlusion_query_set: None,
                multiview_mask: None,
            });
            pass.set_bind_group(0, &self.bound, &[]);
            if !photos.is_empty() {
                pass.set_pipeline(&self.aerial);
                pass.set_vertex_buffer(0, self.corners.slice(..));
                for (i, p) in photos.iter().enumerate() {
                    let start = i as u32 * 4;
                    pass.set_bind_group(1, p.texture, &[]);
                    pass.draw(start..start + 4, 0..1);
                }
            }
            pass.set_pipeline(&self.ground);
            for (i, t) in tiles.iter().enumerate() {
                pass.set_bind_group(1, &self.tiles_bound, &[i as u32 * STRIDE as u32]);
                pass.set_vertex_buffer(0, t.mesh.vertices.slice(..));
                pass.set_index_buffer(t.mesh.indices.slice(..), wgpu::IndexFormat::Uint32);
                for run in &t.runs {
                    pass.draw_indexed(run.clone(), 0, 0..1);
                }
            }
            if !quads.is_empty() {
                pass.set_pipeline(&self.signs);
                pass.set_vertex_buffer(0, self.quads.slice(..));
                pass.draw(0..4, 0..quads.len() as u32);
            }
        }
        self.queue.submit([commands.finish()]);
    }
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
            .zip(1..)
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
