//! Short of memory (`Map::trim`): what goes, what stays, and that nothing has to come over the network a second time.
//! Without a graphics chip there is nothing to hold, and the tests say so.
#![cfg(not(target_arch = "wasm32"))]
use kante_map::{make, mercator, wanted, Answer, Ask, Camera, Gpu, Job, Map, TileId, Tilt, What};
use std::collections::HashMap;
use std::sync::{Mutex, MutexGuard, PoisonError};
use std::time::Instant;

const SIZE: [u32; 2] = [512, 1024];
const BERN: (f64, f64) = (7.44, 46.948);
const THUN: (f64, f64) = (7.63, 46.758);

struct Phone {
    device: wgpu::Device,
    queue: wgpu::Queue,
    picture: wgpu::Texture,
    map: Map,
    now: f64,
    /// Its files: what was asked for once is here from then on.
    files: HashMap<String, Option<Vec<u8>>>,
    /// How many came over the network.
    loaded: usize,
    heights: Vec<u8>,
    _alone: MutexGuard<'static, ()>,
}
impl Phone {
    /// Photos, houses and streets on the land in 3D: all there is to be held.
    fn new() -> Option<Self> {
        static ONE: Mutex<()> = Mutex::new(());
        let alone = ONE.lock().unwrap_or_else(PoisonError::into_inner);
        let instance = wgpu::Instance::new(wgpu::InstanceDescriptor::new_without_display_handle_from_env());
        let Ok(adapter) = pollster::block_on(instance.request_adapter(&Default::default())) else {
            eprintln!("no graphics chip: nothing was looked at");
            return None;
        };
        let (device, queue) = pollster::block_on(adapter.request_device(&wanted(&adapter))).ok()?;
        let format = wgpu::TextureFormat::Rgba8Unorm;
        let picture = device.create_texture(&wgpu::TextureDescriptor {
            label: None,
            size: wgpu::Extent3d { width: SIZE[0], height: SIZE[1], depth_or_array_layers: 1 },
            mip_level_count: 1,
            sample_count: 1,
            dimension: wgpu::TextureDimension::D2,
            format,
            usage: wgpu::TextureUsages::RENDER_ATTACHMENT | wgpu::TextureUsages::COPY_SRC,
            view_formats: &[],
            texture_binding_view_dimension: None,
        });
        let camera = Camera {
            middle: mercator(BERN.0, BERN.1),
            zoom: 16.,
            bearing: 20.,
            pitch: 45.,
            size: glam::DVec2::new(256., 512.),
            covered: [0.; 4],
        };
        let mut map = Map::new("satellite", camera, 2., Gpu::new(device.clone(), queue.clone(), format)).ok()?;
        map.set_upper(Some(Gpu::for_signs(device.clone(), queue.clone(), format)));
        assert!(map.update("land", "true"));
        map.touch.set_tilt(Some(Tilt { chosen: 45., from: 14. }));
        // 500 metres above the sea, everywhere.
        let mut heights = vec![];
        let pixels = [129, 244, 0].repeat(512 * 512);
        image_webp::WebPEncoder::new(&mut heights)
            .encode(&pixels, 512, 512, image_webp::ColorType::Rgb8)
            .expect("a picture of heights");
        let files = HashMap::new();
        Some(Self { device, queue, picture, map, now: 0., files, loaded: 0, heights, _alone: alone })
    }

    fn file(&mut self, address: &str) -> Answer {
        let file = self.files.entry(address.into()).or_insert_with(|| {
            self.loaded += 1;
            match address {
                a if a.contains("swissimage") => Some(include_bytes!("photo.jpg").to_vec()),
                a if a.contains("mapterhorn") => Some(self.heights.clone()),
                a if a.contains("/tiles/") => {
                    Some(include_bytes!("../../../../../shared/fixtures/swisstopo-vt-14-8551-5789.pbf").to_vec())
                }
                _ => None,
            }
        });
        file.clone().map_or(Answer::Nothing, Answer::File)
    }
    fn step(&mut self) -> Vec<(u32, String)> {
        self.now += 0.1;
        self.map.step(self.now);
        let one = |a| if let Ask::Fetch { id, address } = a { Some((id, address)) } else { None };
        self.map.asks().into_iter().filter_map(one).collect()
    }
    fn answer(&mut self, asked: Vec<(u32, String)>) {
        for (id, address) in asked {
            let file = self.file(&address);
            self.map.answer(id, file);
        }
    }
    fn jobs(&mut self) -> Vec<Job> {
        std::iter::from_fn(|| self.map.job()).collect()
    }
    fn draw(&mut self) -> bool {
        self.map.draw(&self.picture.create_view(&Default::default()), SIZE)
    }
    /// One frame, with all that was asked for before it.
    fn frame(&mut self) -> bool {
        let asked = self.step();
        self.answer(asked);
        for job in self.jobs() {
            self.map.built(job.stamp, job.id, job.run());
        }
        self.draw()
    }
    /// Until all in sight is drawn as it stays.
    fn rest(&mut self) -> Vec<u8> {
        for _ in 0..400 {
            if !self.frame() && self.map.is_whole() {
                return self.read();
            }
        }
        panic!("never whole");
    }
    fn goes_to(&mut self, (lon, lat): (f64, f64)) -> Vec<u8> {
        self.map.camera.middle = mercator(lon, lat);
        self.rest()
    }
    fn read(&self) -> Vec<u8> {
        let [w, h] = SIZE;
        let to = self.device.create_buffer(&wgpu::BufferDescriptor {
            label: None,
            size: u64::from(w * h * 4),
            usage: wgpu::BufferUsages::COPY_DST | wgpu::BufferUsages::MAP_READ,
            mapped_at_creation: false,
        });
        let mut work = self.device.create_command_encoder(&Default::default());
        work.copy_texture_to_buffer(
            self.picture.as_image_copy(),
            wgpu::TexelCopyBufferInfo {
                buffer: &to,
                layout: wgpu::TexelCopyBufferLayout { offset: 0, bytes_per_row: Some(w * 4), rows_per_image: None },
            },
            wgpu::Extent3d { width: w, height: h, depth_or_array_layers: 1 },
        );
        self.queue.submit([work.finish()]);
        to.slice(..).map_async(wgpu::MapMode::Read, |r| r.unwrap());
        self.wait();
        let pixels = to.slice(..).get_mapped_range().unwrap().to_vec();
        pixels
    }
    fn wait(&self) {
        self.device.poll(wgpu::PollType::Wait { submission_index: None, timeout: None }).unwrap();
    }
    /// How long until a frame is on the screen, in milliseconds.
    fn takes(&mut self) -> f64 {
        self.wait();
        let began = Instant::now();
        self.frame();
        self.wait();
        began.elapsed().as_secs_f64() * 1e3
    }
}

#[test]
fn only_what_the_last_picture_needs_stays_and_the_rest_comes_from_the_phone() {
    let Some(mut p) = Phone::new() else { return };
    let bern = p.rest();
    p.map.trim();
    let needs = p.map.held();
    assert!(needs.iter().all(|n| *n > 0), "{needs:?}");
    let thun = p.goes_to(THUN);
    assert_eq!(p.goes_to(BERN), bern);
    let (before, loaded) = (p.map.held(), p.loaded);
    assert!(before.iter().zip(needs).all(|(b, n)| *b > n), "{before:?}, needed are {needs:?}");

    p.map.trim();
    println!("tiles, photos, heights, pictures of the land: {before:?}, after it {:?}", p.map.held());
    assert_eq!(p.map.held(), needs);
    // The next picture is whole at once, and nothing is asked for.
    assert!(p.map.is_whole() && p.step().is_empty());
    assert!(!p.draw() && p.map.is_whole());
    assert_eq!(p.read(), bern);
    // What is out of sight is read again, from the files the phone has.
    assert_eq!(p.goes_to(THUN), thun);
    assert_eq!(p.loaded, loaded, "nothing over the network");
}

#[test]
fn it_may_come_at_any_moment() {
    let Some(mut whole) = Phone::new() else { return };
    let bern = whole.rest();
    drop(whole);

    let mut p = Phone::new().unwrap();
    p.map.trim();
    // While files are read, before there is a picture.
    let asked = p.step();
    p.map.trim();
    p.answer(asked);
    // While tiles are built, on other threads.
    let jobs = p.jobs();
    assert!(!jobs.is_empty());
    p.map.trim();
    for job in jobs {
        p.map.built(job.stamp, job.id, job.run());
        p.map.trim();
    }
    // In every frame, between the step and the picture, and twice after it.
    let mut frames = 0;
    while !p.map.is_whole() || frames < 3 {
        let asked = p.step();
        p.map.trim();
        p.answer(asked);
        for job in p.jobs() {
            p.map.built(job.stamp, job.id, job.run());
        }
        p.draw();
        p.map.trim();
        let held = p.map.held();
        p.map.trim();
        assert_eq!(p.map.held(), held);
        frames += 1;
        assert!(frames < 400, "never whole");
    }
    assert_eq!(p.rest(), bern);

    // The graphics chip is gone.
    p.device.destroy();
    p.map.trim();
    p.map.trim();
}

/// Each picture of the land takes 4 MB: they were kept as long as nothing was drawn on the land.
#[test]
fn pictures_of_the_land_go_when_the_map_is_flat_or_the_host_has_its_own() {
    let Some(mut p) = Phone::new() else { return };
    p.map.touch.set_tilt(Some(Tilt { chosen: 60., from: 14. }));
    p.map.camera.pitch = 60.;
    // (as large as a tablet, so that more of it is seen than is kept)
    p.map.resize(1024., 2048., 0.5);
    p.rest();
    p.map.trim();
    let in_sight = p.map.held()[3];
    assert!(in_sight > 8, "{in_sight}");
    assert!(p.map.update("hides", "[true, true]"));
    p.frame();
    assert_eq!(p.map.held()[3], 8);
    assert!(p.map.update("hides", "[false, false]"));
    p.rest();
    assert!(p.map.held()[3] >= in_sight);
    p.map.touch.set_tilt(None);
    p.map.camera.pitch = 0.;
    p.rest();
    assert_eq!(p.map.held()[3], 8);
}

/// The figures of docs/map-engine.md: `cargo test -p kante-map --test trim -- --nocapture`.
#[test]
fn the_first_picture_after_it_is_not_noticeably_later() {
    let Some(mut p) = Phone::new() else { return };
    let style = std::sync::Arc::new(kante_map::Style::read("light").unwrap());
    let tile = include_bytes!("../../../../../shared/fixtures/swisstopo-vt-14-8551-5789.pbf").to_vec();
    let files = vec![Some(tile); style.sources.len()];
    let tile = make(What::Ground, &style, TileId { z: 14, x: 8551, y: 5789 }, &files);
    println!("a tile takes {} KB", (size_of_val(&tile.vertices[..]) + size_of_val(&tile.indices[..])) / 1024);
    p.rest();
    let middle = |mut all: Vec<f64>| {
        all.sort_by(f64::total_cmp);
        all[all.len() / 2]
    };
    let usual = middle((0..21).map(|_| p.takes()).collect());
    let after = (0..21).map(|_| {
        p.map.trim();
        p.takes()
    });
    let after = middle(after.collect());
    println!("a frame takes {usual:.2} ms, the first one after giving memory back {after:.2} ms");
    // (one frame of 60 a second, on a computer that is busy with other things)
    assert!(after < usual + 16., "{after:.1} ms after it, {usual:.1} ms else");
}
