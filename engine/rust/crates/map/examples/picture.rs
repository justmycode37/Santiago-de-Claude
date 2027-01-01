//! One picture of the map, without a screen: `picture <style.json> <out.png> <lon> <lat> <zoom> [bearing pitch] [w h
//! ratio] [cache folder] [channel=data.json …]`. In place of a file the data itself can stand there, and `wait=2` lets it go on
//! for two seconds. What it fetches it keeps in the folder, so a second run needs no network.
use kante_map::{mercator, wanted, Answer, Ask, Camera, Gpu, Map};
use std::path::{Path, PathBuf};
use std::time::Instant;

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let number = |i: usize, or: f64| args.get(i).map_or(or, |v| v.parse().expect("a number"));
    let style = std::fs::read_to_string(&args[0]).expect("the style");
    let (w, h, ratio) = (number(7, 390.), number(8, 844.), number(9, 2.));
    let camera = Camera {
        middle: mercator(number(2, 7.4474), number(3, 46.948)),
        zoom: number(4, 14.),
        bearing: number(5, 0.),
        pitch: number(6, 0.),
        size: glam::DVec2::new(w, h),
        covered: [0.; 4],
    };
    let cache = PathBuf::from(args.get(10).map_or("target/map-cache", |s| s));
    std::fs::create_dir_all(&cache).unwrap();

    let instance = wgpu::Instance::new(wgpu::InstanceDescriptor::new_without_display_handle_from_env());
    let adapter = pollster::block_on(instance.request_adapter(&Default::default())).expect("a graphics chip");
    eprintln!("{:?}", adapter.get_info());
    let (device, queue) = pollster::block_on(adapter.request_device(&wanted(&adapter))).unwrap();
    let format = wgpu::TextureFormat::Rgba8Unorm;
    let pixels = [(w * ratio) as u32, (h * ratio) as u32];
    let target = device.create_texture(&wgpu::TextureDescriptor {
        label: None,
        size: wgpu::Extent3d { width: pixels[0], height: pixels[1], depth_or_array_layers: 1 },
        mip_level_count: 1,
        sample_count: 1,
        dimension: wgpu::TextureDimension::D2,
        format,
        usage: wgpu::TextureUsages::RENDER_ATTACHMENT | wgpu::TextureUsages::COPY_SRC,
        view_formats: &[],
        texture_binding_view_dimension: None,
    });
    let view = target.create_view(&Default::default());
    let gpu = Gpu::new(device.clone(), queue.clone(), format);
    let mut map = Map::new(&style, camera, ratio, gpu).unwrap_or_else(|e| panic!("{e:?}"));
    if camera.pitch > 0. {
        map.update("land", "true");
        map.touch.set_tilt(Some(kante_map::Tilt { chosen: camera.pitch, from: camera.zoom.min(14.) }));
    }
    let (mut now, mut built, mut tiles) = (0., 0., 0);
    // (until it is done, or for so many seconds: `wait=2.5`)
    let mut run = |map: &mut Map, seconds: Option<f64>| {
        let end = seconds.map(|s| now + s);
        for turn in 0.. {
            now += 0.1;
            map.step(now);
            for ask in map.asks() {
                if let Ask::Fetch { id, address } = ask {
                    map.answer(id, fetch(&cache, &address));
                }
            }
            while let Some(job) = map.job() {
                let t = Instant::now();
                let done = job.run();
                built += t.elapsed().as_secs_f64();
                tiles += 1;
                map.built(job.stamp, job.id, done);
            }
            let moves = map.draw(&view, pixels);
            if end.map_or(!moves && map.is_whole(), |end| now >= end) {
                break;
            }
            assert!(turn < 1000, "it is never done");
        }
        now
    };
    let mut is_done = false;
    for layer in args.iter().skip(11) {
        let (channel, file) = layer.split_once('=').expect("channel=file");
        is_done = channel == "wait";
        if is_done {
            run(&mut map, file.parse().ok());
            continue;
        }
        let data =
            if file.starts_with('{') { file.into() } else { std::fs::read_to_string(file).expect("the layer's data") };
        assert!(map.update(channel, &data), "{channel}");
    }
    let now = if is_done { run(&mut map, Some(0.1)) } else { run(&mut map, None) };
    eprintln!(
        "{tiles} tiles, {:.1} ms each; [tiles, looks, signs, quads] {:?}",
        built / tiles as f64 * 1e3,
        map.numbers()
    );
    for channel in
        ["stations.state", "scenery.state", "scenery.dug", "scenery.bridges", "levels.state", "station.state"]
    {
        eprintln!("{channel} {}", map.hit(channel, glam::DVec2::ZERO).unwrap_or_default());
    }
    let (t, camera) = (Instant::now(), map.camera);
    for i in 0..200 {
        map.camera.zoom += 1e-5;
        map.step(now + 0.01 * f64::from(i));
        map.draw(&view, pixels);
    }
    eprintln!("{:.2} ms of the processor a frame", t.elapsed().as_secs_f64() * 1e3 / 200.);
    // (one after the other: the quickest is what it takes if nobody else wants the chip)
    let mut least = f64::MAX;
    for i in 200..400 {
        let done = wgpu::PollType::Wait { submission_index: None, timeout: None };
        device.poll(done.clone()).unwrap();
        map.camera.zoom += 1e-5;
        map.step(now + 0.01 * f64::from(i));
        let t = Instant::now();
        map.draw(&view, pixels);
        device.poll(done).unwrap();
        least = least.min(t.elapsed().as_secs_f64());
    }
    eprintln!("{:.2} ms a frame with the chip", least * 1e3);
    if let Some(state) = map.hit("vehicles.state", glam::DVec2::ZERO) {
        eprintln!("vehicles: {state}");
    }
    map.camera = camera;
    map.step(now + 3.);
    map.draw(&view, pixels);
    save(&device, &queue, &target, pixels, Path::new(&args[1]));
}

/// What comes with an app: `app:<path>`, or some bytes of it, `app:<path>#<from>-<to>` (docs/map-engine.md).
fn of_the_app(path: &str) -> Option<Vec<u8>> {
    let (path, part) = path.split_once('#').map_or((path, None), |(p, r)| (p, r.split_once('-')));
    let root = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../../../apps/ios/Santiago/Resources");
    let name = Path::new(path).file_name()?;
    let folders = ["Data/Map", "Stations", "Landmarks", "Models", "Data"].map(|f| root.join(f).join(name));
    let data = root.join("../../../../data").join(path);
    let file = std::fs::read([root.join(path), data].iter().chain(&folders).find(|f| f.exists())?).ok()?;
    let Some((from, to)) = part else { return Some(file) };
    file.get(from.parse().ok()?..to.parse().ok()?).map(<[u8]>::to_vec)
}

fn fetch(cache: &Path, address: &str) -> Answer {
    if let Some(path) = address.strip_prefix("app:") {
        return of_the_app(path).map_or_else(
            || {
                eprintln!("nothing at {address}");
                Answer::Nothing
            },
            Answer::File,
        );
    }
    let name: String = address.chars().map(|c| if c.is_ascii_alphanumeric() || c == '.' { c } else { '_' }).collect();
    let file = cache.join(name);
    if !file.exists() {
        let ok = std::process::Command::new("curl").args(["-sf", "-o"]).arg(&file).arg(address).status();
        if !ok.is_ok_and(|s| s.success()) {
            eprintln!("nothing at {address}");
            return Answer::Nothing;
        }
    }
    Answer::File(std::fs::read(file).unwrap())
}

fn save(device: &wgpu::Device, queue: &wgpu::Queue, from: &wgpu::Texture, [w, h]: [u32; 2], to: &Path) {
    let line = (w * 4).next_multiple_of(256);
    let buffer = device.create_buffer(&wgpu::BufferDescriptor {
        label: None,
        size: u64::from(line * h),
        usage: wgpu::BufferUsages::COPY_DST | wgpu::BufferUsages::MAP_READ,
        mapped_at_creation: false,
    });
    let mut commands = device.create_command_encoder(&Default::default());
    commands.copy_texture_to_buffer(
        from.as_image_copy(),
        wgpu::TexelCopyBufferInfo {
            buffer: &buffer,
            layout: wgpu::TexelCopyBufferLayout { offset: 0, bytes_per_row: Some(line), rows_per_image: None },
        },
        wgpu::Extent3d { width: w, height: h, depth_or_array_layers: 1 },
    );
    queue.submit([commands.finish()]);
    buffer.slice(..).map_async(wgpu::MapMode::Read, |r| r.unwrap());
    device.poll(wgpu::PollType::Wait { submission_index: None, timeout: None }).unwrap();
    let bytes = buffer.slice(..).get_mapped_range().unwrap();
    let rows: Vec<u8> = bytes.chunks(line as usize).flat_map(|l| &l[..(w * 4) as usize]).copied().collect();
    let mut image = png::Encoder::new(std::fs::File::create(to).unwrap(), w, h);
    image.set_color(png::ColorType::Rgba);
    image.write_header().unwrap().write_image_data(&rows).unwrap();
}
