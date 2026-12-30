//! Whether a host may keep what it has drawn of the ground, by the very pixels. Without a graphics chip there is nothing
//! to look at, and the test says so.
#![cfg(not(target_arch = "wasm32"))]
use kante_map::{mercator, wanted, Camera, Gpu, Map};

const SIZE: [u32; 2] = [256, 256];

struct Screen {
    device: wgpu::Device,
    queue: wgpu::Queue,
    ground: wgpu::Texture,
    signs: wgpu::Texture,
    map: Map,
    now: f64,
}
impl Screen {
    fn new() -> Option<Self> {
        let instance = wgpu::Instance::new(wgpu::InstanceDescriptor::new_without_display_handle_from_env());
        let adapter = pollster::block_on(instance.request_adapter(&Default::default())).ok()?;
        let (device, queue) = pollster::block_on(adapter.request_device(&wanted(&adapter))).ok()?;
        let format = wgpu::TextureFormat::Rgba8Unorm;
        let texture = || {
            device.create_texture(&wgpu::TextureDescriptor {
                label: None,
                size: wgpu::Extent3d { width: SIZE[0], height: SIZE[1], depth_or_array_layers: 1 },
                mip_level_count: 1,
                sample_count: 1,
                dimension: wgpu::TextureDimension::D2,
                format,
                usage: wgpu::TextureUsages::RENDER_ATTACHMENT | wgpu::TextureUsages::COPY_SRC,
                view_formats: &[],
                texture_binding_view_dimension: None,
            })
        };
        let style = r##"{"version":8,"sources":{},"layers":[
            {"id":"ground","type":"background","paint":{"background-color":"#e0e8d0"}}]}"##;
        let camera = Camera {
            middle: mercator(7.44, 46.948),
            zoom: 15.,
            bearing: 0.,
            pitch: 0.,
            size: glam::DVec2::new(256., 256.),
            covered: [0.; 4],
        };
        let mut map = Map::new(style, camera, 1., Gpu::new(device.clone(), queue.clone(), format)).ok()?;
        map.set_upper(Some(Gpu::for_signs(device.clone(), queue.clone(), format)));
        let (ground, signs) = (texture(), texture());
        Some(Self { device, queue, ground, signs, map, now: 0. })
    }

    /// The pixels of the ground and of the signs after one more frame, and whether it says the ground is another.
    fn frame(&mut self) -> (Vec<u8>, Vec<u8>, bool) {
        self.now += 0.1;
        self.map.step(self.now);
        self.map.asks();
        self.map.draw(&self.ground.create_view(&Default::default()), SIZE);
        self.map.draw_upper(&self.signs.create_view(&Default::default()), SIZE);
        (self.read(&self.ground), self.read(&self.signs), self.map.ground_changed())
    }

    fn read(&self, from: &wgpu::Texture) -> Vec<u8> {
        let [w, h] = SIZE;
        // (a row of 256 pixels is as long as rows have to be)
        let to = self.device.create_buffer(&wgpu::BufferDescriptor {
            label: None,
            size: u64::from(w * h * 4),
            usage: wgpu::BufferUsages::COPY_DST | wgpu::BufferUsages::MAP_READ,
            mapped_at_creation: false,
        });
        let mut work = self.device.create_command_encoder(&Default::default());
        work.copy_texture_to_buffer(
            from.as_image_copy(),
            wgpu::TexelCopyBufferInfo {
                buffer: &to,
                layout: wgpu::TexelCopyBufferLayout { offset: 0, bytes_per_row: Some(w * 4), rows_per_image: None },
            },
            wgpu::Extent3d { width: w, height: h, depth_or_array_layers: 1 },
        );
        self.queue.submit([work.finish()]);
        to.slice(..).map_async(wgpu::MapMode::Read, |r| r.unwrap());
        self.device.poll(wgpu::PollType::Wait { submission_index: None, timeout: None }).unwrap();
        let pixels = to.slice(..).get_mapped_range().unwrap().to_vec();
        pixels
    }

    /// Frames until nothing moves any more. - Returns: the ground
    fn rest(&mut self) -> Vec<u8> {
        let mut last = self.frame();
        for _ in 0..100 {
            let next = self.frame();
            assert!(next.2 || next.0 == last.0, "the ground is another, and nobody was told");
            if !next.2 && next.0 == last.0 && next.1 == last.1 {
                return next.0;
            }
            last = next;
        }
        panic!("it never rests");
    }
}

#[test]
fn a_host_keeps_the_ground_while_only_signs_move() {
    let Some(mut s) = Screen::new() else { return eprintln!("no graphics chip: nothing was looked at") };
    let still = s.rest();

    // A pin comes: other signs over the same ground.
    let (_, bare, _) = s.frame();
    assert!(s.map.update("transit.search", r#"{"search":[{"id":"a","at":[7.44,46.948],"name":"Bern"}]}"#));
    let mut seen = false;
    for _ in 0..20 {
        let (ground, signs, changed) = s.frame();
        assert!(!changed && ground == still);
        seen |= signs != bare;
    }
    assert!(seen, "the pin is there");

    // The journey's line lies on the ground.
    let route = r#"{"route":[{"step":0,"kind":"ride","path":[[7.43,46.948],[7.45,46.948]]}]}"#;
    assert!(s.map.update("transit.route", route));
    let (_, _, changed) = s.frame();
    assert!(changed);
    let lined = s.rest();
    assert!(lined != still);

    // The camera moves, by less than anybody sees.
    s.map.camera.zoom += 1e-6;
    assert!(s.frame().2);
    s.rest();
    s.map.camera.bearing = 30.;
    let (turned, _, changed) = s.frame();
    assert!(changed && turned != lined);
}
