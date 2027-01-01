//! Pipelines are made on a thread of their own. The system's compiler takes as long as it likes for a shader it has not
//! seen before, over a minute on a computer with much else to do, and no frame waits for it: the iPhone draws on the
//! thread that answers to fingers. What has no pipeline yet is left out until it has one. A page has no such thread: there
//! whoever asks waits for it.
use std::cell::Cell;
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::sync::atomic::{AtomicU64, Ordering::SeqCst};
use std::sync::mpsc::{channel, Sender};
use std::sync::{Arc, OnceLock};
use wgpu::RenderPipeline;

type Job = Box<dyn FnOnce() + Send>;

/// The one place that has a pipeline compiled. It may take a minute.
pub fn pipeline(device: &wgpu::Device, how: &wgpu::RenderPipelineDescriptor) -> RenderPipeline {
    #[cfg(test)]
    assert!(tests::HOW.get() == tests::How::AtOnce, "{:?} is made on the thread that draws", how.label);
    device.create_render_pipeline(how)
}

/// A pipeline that is made when it is first asked for.
#[derive(Default)]
pub struct Later {
    made: Arc<OnceLock<RenderPipeline>>,
    asked: Cell<bool>,
}

pub struct Maker {
    /// `None`: whoever asks makes it, and waits.
    jobs: Option<Sender<Job>>,
    /// So many were asked for, and so many of them made.
    asked: Cell<u64>,
    made: Arc<AtomicU64>,
    /// Why one could not be made.
    failed: Arc<OnceLock<String>>,
}

impl Later {
    /// - Returns: `None` while it is being made
    pub fn get(
        &self,
        maker: &Maker,
        make: impl FnOnce() -> RenderPipeline + wgpu::WasmNotSend + 'static,
    ) -> Option<&RenderPipeline> {
        maker.check();
        if self.made.get().is_none() {
            #[cfg(not(target_arch = "wasm32"))]
            if let Some(jobs) = &maker.jobs {
                if !self.asked.replace(true) {
                    maker.send(jobs, self.made.clone(), make);
                }
                return None;
            }
            return Some(self.now(make));
        }
        self.made.get()
    }
    pub fn is_made(&self) -> bool {
        self.made.get().is_some()
    }
    pub fn made(&self) -> Option<&RenderPipeline> {
        self.made.get()
    }
    /// The same for what a frame cannot be drawn without: it waits.
    pub fn now(&self, make: impl FnOnce() -> RenderPipeline) -> &RenderPipeline {
        self.made.get_or_init(make)
    }
}

impl Maker {
    pub fn new() -> Self {
        // (the pictures of tests are whole from the first frame on, unless they ask for it)
        #[cfg(test)]
        let has_thread = tests::HOW.get() != tests::How::AtOnce;
        #[cfg(not(test))]
        let has_thread = cfg!(not(target_arch = "wasm32"));
        let jobs = if has_thread { thread() } else { None };
        Self { jobs, asked: Cell::new(0), made: Arc::default(), failed: Arc::default() }
    }
    /// Another number whenever more could be drawn than before.
    pub fn made(&self) -> u64 {
        self.made.load(SeqCst)
    }
    /// Whether anything is being made now.
    #[cfg(test)]
    pub fn is_busy(&self) -> bool {
        self.is_more_than(self.made())
    }
    /// Whether a frame was drawn without something, or may have been: another one has to follow.
    /// - `before`: how many were made when it began. One that came since may have come too late for it.
    pub fn is_more_than(&self, before: u64) -> bool {
        self.check();
        self.asked.get() > before
    }
    fn check(&self) {
        if let Some(why) = self.failed.get() {
            // (the host makes the map anew, as after a panic of a frame)
            panic!("{why}");
        }
    }

    #[cfg(not(target_arch = "wasm32"))]
    fn send(
        &self,
        jobs: &Sender<Job>,
        to: Arc<OnceLock<RenderPipeline>>,
        make: impl FnOnce() -> RenderPipeline + Send + 'static,
    ) {
        self.asked.update(|n| n + 1);
        #[cfg(test)]
        let make = tests::or_fail(make);
        let (made, failed) = (self.made.clone(), self.failed.clone());
        let job = move || {
            // (whoever asked is gone)
            if Arc::strong_count(&to) == 1 {
                made.fetch_add(1, SeqCst);
                return;
            }
            match catch_unwind(AssertUnwindSafe(make)) {
                Ok(pipeline) => {
                    let _ = to.set(pipeline);
                    made.fetch_add(1, SeqCst);
                }
                Err(why) => {
                    let _ = failed.set(crate::host::said(&*why));
                }
            }
        };
        if jobs.send(Box::new(job)).is_err() {
            let _ = self.failed.set("the thread that makes pipelines has ended".into());
        }
    }
}

/// The system's compiler works for one after the other, and the app's own views need it too: what they wait for must not
/// be done with less haste than they have. (Elsewhere a thread has that of the one which began it.)
fn as_urgent_as_a_frame() {
    #[cfg(target_vendor = "apple")]
    {
        extern "C" {
            fn pthread_set_qos_class_self_np(class: u32, relative: i32) -> i32;
        }
        const USER_INTERACTIVE: u32 = 0x21;
        // SAFETY: it only says how urgent the thread is that calls it.
        if unsafe { pthread_set_qos_class_self_np(USER_INTERACTIVE, 0) } != 0 {
            log::warn!("pipelines are made with less haste than frames");
        }
    }
}

/// It ends when the map goes.
fn thread() -> Option<Sender<Job>> {
    let (jobs, open) = channel::<Job>();
    let work = move || {
        as_urgent_as_a_frame();
        for job in open {
            #[cfg(test)]
            drop(tests::hold());
            job();
        }
    };
    match std::thread::Builder::new().name("map-pipelines".into()).stack_size(4 << 20).spawn(work) {
        Ok(_) => Some(jobs),
        Err(e) => {
            log::error!("the thread that makes pipelines did not start: {e}");
            None
        }
    }
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;
    use crate::houses::tests::{others, Town, ON};
    use std::sync::{Mutex, MutexGuard, PoisonError};
    use std::time::Duration;

    /// The system's compiler, which the test holds up as long as it has this.
    static COMPILER: Mutex<()> = Mutex::new(());
    pub(super) fn hold() -> MutexGuard<'static, ()> {
        COMPILER.lock().unwrap_or_else(PoisonError::into_inner)
    }
    #[derive(Clone, Copy, PartialEq, Eq)]
    pub enum How {
        AtOnce,
        /// As in an app.
        Apart,
        /// The same, and no shader can be compiled.
        Fails,
    }
    thread_local!(pub static HOW: Cell<How> = const { Cell::new(How::AtOnce) });
    pub(super) fn or_fail(make: impl FnOnce() -> RenderPipeline) -> impl FnOnce() -> RenderPipeline {
        let fails = HOW.get() == How::Fails;
        move || if fails { panic!("no such shader") } else { make() }
    }
    /// What is seen when the map has said that no other frame has to follow: nobody touches it, and there is none.
    fn left_alone(town: &mut Town) -> Vec<u8> {
        for _ in 0..100_000 {
            if !town.frame() {
                return town.read();
            }
        }
        panic!("it never rests");
    }

    #[test]
    fn what_a_frame_had_to_do_without_appears_though_nobody_touches_the_map() {
        let Some(mut town) = Town::new() else { return };
        let (bare, with) = (town.rest(), town.told(ON));
        assert!(others(&bare, &with) > 2000);
        drop(town);

        // (more than once: it comes at whatever moment of a frame)
        for _ in 0..8 {
            let Some(mut town) = Town::new() else { return };
            assert_eq!(others(&town.rest(), &bare), 0);
            // The first house there ever was comes into sight.
            let held = hold();
            assert!(town.map.update("scenery", ON));
            for _ in 0..40 {
                assert!(town.map.can_draw(), "there is all the land needs");
                town.frame();
            }
            assert!(!town.map.step(town.now), "the map is at rest");
            assert!(town.frame(), "another frame has to follow");
            assert_eq!(town.state()["waits"], 0, "all but the pipeline is there");
            assert_eq!(others(&town.read(), &bare), 0, "the land is drawn all the while");
            drop(held);
            assert_eq!(others(&left_alone(&mut town), &with), 0);
        }
    }

    #[test]
    fn a_frame_that_cannot_be_drawn_yet_is_put_off() {
        let Some(mut town) = Town::new() else { return };
        let with = town.told(ON);
        drop(town);

        let Some(mut town) = Town::new() else { return };
        let held = hold();
        assert!(town.map.update("scenery", ON));
        town.map.step(0.);
        assert!(!town.map.can_draw() && !town.map.can_draw(), "there is no land to draw it with");
        drop(held);
        let mut seen = left_alone(&mut town);
        // (the houses' files are only asked for once there is land)
        for _ in 0..50 {
            seen = left_alone(&mut town);
        }
        assert_eq!(others(&seen, &with), 0);
    }

    /// Everything that the ground can have, in every order (`pipeline` and `Town` see to it that the thread that draws
    /// makes nothing).
    #[test]
    fn the_thread_that_draws_makes_no_pipeline() {
        const BARE: &str = crate::houses::tests::STYLE;
        // (the land's shade lies under the layer of that name)
        const SHADED: &str = r##"{"version":8,"sources":{},"layers":[
            {"id":"ground","type":"background","paint":{"background-color":"#f8f8f8"}},
            {"id":"landuse_outline","type":"background","paint":{"background-color":"#f8f8f8"}}]}"##;
        const PHOTOS: &str = r##"{"version":8,
            "sources":{"air":{"type":"raster","tiles":["air/{z}/{x}/{y}.jpg"],"tileSize":256,"maxzoom":18}},"layers":[
            {"id":"ground","type":"background","paint":{"background-color":"#f8f8f8"}},
            {"id":"air","type":"raster","source":"air"}]}"##;
        fn files(address: &str) -> Option<Vec<u8>> {
            if address.starts_with("way/") {
                let mut file = vec![];
                let mut png = png::Encoder::new(&mut file, 256, 256);
                png.set_color(png::ColorType::Rgba);
                png.write_header().unwrap().write_image_data(&[0, 0, 255, 128].repeat(256 * 256)).unwrap();
                return Some(file);
            }
            let photo = || include_bytes!("../tests/photo.jpg").to_vec();
            if address.starts_with("air/") {
                Some(photo())
            } else {
                crate::houses::tests::files(address)
            }
        }
        #[derive(Clone, Copy, Debug)]
        enum Scene {
            Bare,
            Vehicles,
            Photos,
            Relief,
            Houses,
            Overlay,
            All,
        }
        use Scene::*;
        let show = |town: &mut Town, scene: Scene, on_land: bool| {
            let m = &mut town.map;
            m.set_style(match scene {
                Photos | All => PHOTOS,
                Relief => SHADED,
                _ => BARE,
            })
            .unwrap();
            m.touch.set_tilt(on_land.then_some(crate::Tilt { chosen: 50., from: 14. }));
            m.camera.pitch = if on_land { 50. } else { 0. };
            let [lon, lat] = crate::lon_lat(m.camera.middle);
            let train = format!(
                r#"{{"rows":[{{"id":"a","at":[{lat},{lon}],"colors":[16711680,16777215,16711680,16711680],"mode":1,
                "label":"S 1","strength":1,"make":{{"parts":[24.0],"gap":0.7,"width":2.8,"cabs":2}},
                "cars":[[[{lat},{}],[{lat},{}]]]}}]}}"#,
                lon - 0.0002,
                lon + 0.0002
            );
            let overlay = format!(
                r#"{{"address":"way/{{z}}/{{x}}/{{y}}.png","deepest":18,"box":[{},{},{},{}]}}"#,
                lon - 1.,
                lat - 1.,
                lon + 1.,
                lat + 1.
            );
            assert!(m.update("vehicles", if matches!(scene, Vehicles | All) { &train } else { r#"{"rows":[]}"# }));
            assert!(m.update("overlay", if matches!(scene, Overlay | All) { &overlay } else { "null" }));
            assert!(m.update("scenery", if matches!(scene, Houses | All) { ON } else { "{}" }));
            town.rest()
        };
        let all = [Bare, Vehicles, Photos, Relief, Houses, Overlay, All];
        let place = crate::houses::tests::middle();
        let fresh = || {
            let mut town = Town::over(place, 500, BARE, files)?;
            town.map.camera.zoom = 19.;
            Some(town)
        };
        let scenes: Vec<_> = [false, true].into_iter().flat_map(|l| all.map(|s| (s, l))).collect();
        // Each as the first that a map ever shows.
        let mut first = vec![];
        for (scene, on_land) in &scenes {
            let Some(mut town) = fresh() else { return };
            first.push(show(&mut town, *scene, *on_land));
            let idle = crate::gpu::tests::idle(&town.map.gpu);
            // (a map without a word or a street on it is rare, and the next thing that stands on the land leaves a hole)
            let may = |k: &String| k.contains("Sign") || k.contains("Ground") || *on_land && k.contains("Hole");
            assert!(idle.iter().all(may), "{scene:?}, on land: {on_land}: {idle:?}");
        }
        for (i, a) in first.iter().enumerate() {
            // (of those on the same ground; there are no houses on the flat map, nor a shade)
            let from = i - i % all.len();
            let same = (from..i).find(|b| others(a, &first[*b]) < 20);
            let may = matches!(scenes[i], (Houses | Relief, false));
            assert!(same.is_none() || may, "{:?} looks like {:?}", scenes[i], same.map(|s| scenes[s]));
        }
        // And from there to the others, which a pipeline that is there already would hide: so each time with a new map.
        for i in 0..scenes.len() {
            let Some(mut town) = fresh() else { return };
            let step = [1, 3, 5, 9, 11, 13][i % 6];
            for k in (0..4).map(|n| (i + n * step) % scenes.len()) {
                let again = show(&mut town, scenes[k].0, scenes[k].1);
                assert!(others(&again, &first[k]) < 20, "{:?}: {} pixels", scenes[k], others(&again, &first[k]));
            }
        }
    }

    /// Nobody makes one beside `pipeline`.
    #[test]
    fn there_is_one_place_that_makes_pipelines() {
        fn all(folder: &std::path::Path, out: &mut Vec<String>) {
            for f in std::fs::read_dir(folder).unwrap().map(|f| f.unwrap().path()) {
                if f.is_dir() {
                    all(&f, out);
                } else if f.extension().is_some_and(|e| e == "rs") {
                    let text = std::fs::read_to_string(&f).unwrap();
                    let made = concat!(".create_render", "_pipeline(");
                    out.extend(text.matches(made).map(|_| f.file_name().unwrap().to_string_lossy().into()));
                }
            }
        }
        let mut out = vec![];
        all(&std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("src"), &mut out);
        assert_eq!(out, ["later.rs"]);
    }

    /// Asks until it is there, or cannot be.
    fn asked(maker: &Maker, make: impl FnOnce() -> RenderPipeline + Send + Clone + 'static) -> Result<(), String> {
        let later = Later::default();
        for _ in 0..3000 {
            match catch_unwind(AssertUnwindSafe(|| later.get(maker, make.clone()).is_some())) {
                Ok(true) => return Ok(()),
                Ok(false) => std::thread::sleep(Duration::from_millis(1)),
                Err(why) => return Err(crate::host::said(&*why)),
            }
        }
        panic!("nobody was told");
    }

    #[test]
    fn what_the_chip_does_not_take_is_told_to_the_one_who_asks_for_it() {
        let _alone = crate::gpu::tests::alone();
        let Some(gpu) = crate::gpu::tests::gpu() else { return };
        HOW.set(How::Apart);
        let maker = Maker::new();
        let before = maker.made();
        let make = |entry: &'static str| {
            let device = gpu.device.clone();
            move || {
                let text = "@vertex fn there() -> @builtin(position) vec4f { return vec4f(); }";
                let source = wgpu::ShaderSource::Wgsl(text.into());
                let module = device.create_shader_module(wgpu::ShaderModuleDescriptor { label: None, source });
                pipeline(
                    &device,
                    &wgpu::RenderPipelineDescriptor {
                        label: Some("test"),
                        layout: None,
                        vertex: wgpu::VertexState {
                            module: &module,
                            entry_point: Some(entry),
                            compilation_options: Default::default(),
                            buffers: &[],
                        },
                        primitive: Default::default(),
                        depth_stencil: Some(wgpu::DepthStencilState {
                            format: crate::gpu::DEPTH,
                            depth_write_enabled: Some(true),
                            depth_compare: Some(wgpu::CompareFunction::Always),
                            stencil: Default::default(),
                            bias: Default::default(),
                        }),
                        multisample: Default::default(),
                        fragment: None,
                        multiview_mask: None,
                        cache: None,
                    },
                )
            }
        };
        assert_eq!(asked(&maker, make("there")), Ok(()));
        // One that came while a frame was drawn may have come too late for it.
        assert!(maker.is_more_than(before));
        while maker.made() == before {
            std::thread::yield_now();
        }
        assert!(!maker.is_more_than(maker.made()));
        let why = asked(&maker, make("missing")).unwrap_err();
        assert!(why.contains("missing"), "{why}");
        // A map at rest asks for nothing any more, and is told all the same.
        assert!(catch_unwind(AssertUnwindSafe(|| maker.is_more_than(0))).is_err());
    }
}
