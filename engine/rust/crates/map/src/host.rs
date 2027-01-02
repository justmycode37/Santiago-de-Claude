//! The map of a host that is no browser: its surfaces, the threads that build its tiles, and all it was told. That is kept
//! here, so that the map begins again by itself, as it was, where the graphics chip was lost or something went wrong.
use crate::build::{Built, What};
use crate::camera::{Camera, TileId};
use crate::land::Eye;
use crate::map::{of_live, viewport, Answer, Ask, Job, Map, ALONG, LIVE, VIEWPORT};
use crate::now::{Now, State};
use crate::room::HostSigns;
use crate::screen::Screen;
use crate::style::Style;
use crate::touch::{Event, Touch};
use glam::DVec2;
use kante_rules::vehicles::Live;
use std::collections::VecDeque;
use std::ffi::c_void;
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::sync::mpsc::{channel, Receiver, Sender};
use std::sync::{Arc, Mutex};

const THREADS: usize = 2;
/// Lost so often in so many seconds, it is given up.
const DEATHS: usize = 3;
const SHORTLY: f64 = 60.;

/// The stamp and the place of a job, and what it made.
type Done = (u32, TileId, Built);

/// What there is while the map has something to draw with.
struct Shown {
    map: Map,
    screen: Screen,
    instance: wgpu::Instance,
    jobs: Sender<Job>,
    built: Receiver<Done>,
    /// So many tiles are with the threads.
    away: usize,
}

pub struct Host {
    live: Option<Shown>,
    /// The camera while there is no map: the app and fingers move it all the same.
    camera: Camera,
    touch: Touch,
    vehicles: Live,
    ratio: f64,
    style: Option<Arc<Style>>,
    /// The last of each channel.
    streams: Vec<(String, String)>,
    /// The surface, and the one over it. They live as long as the host shows the map on them.
    on: *mut c_void,
    has_failed: bool,
    /// Why there is no map, or was none.
    pub error: String,
    deaths: Vec<f64>,
    now: f64,
    pub asks: VecDeque<Ask>,
    events: VecDeque<Event>,
    #[cfg(test)]
    is_blind: bool,
}

/// The words of a panic.
pub(crate) fn said(why: &(dyn std::any::Any + Send)) -> String {
    let text = why.downcast_ref::<&str>().map(ToString::to_string);
    text.or_else(|| why.downcast_ref::<String>().cloned()).unwrap_or_default()
}

/// The threads that build the tiles; they end when the map goes.
fn builders() -> (Sender<Job>, Receiver<Done>) {
    let (jobs, open) = channel::<Job>();
    let (done, built) = channel();
    let open = Arc::new(Mutex::new(open));
    for i in 0..THREADS {
        let (open, done) = (open.clone(), done.clone());
        let work = move || loop {
            let job = open.lock().ok().and_then(|o| o.recv().ok());
            let Some(job) = job else { return };
            let built = catch_unwind(AssertUnwindSafe(|| job.run())).unwrap_or_else(|_| {
                log::error!("{:?} could not be built of its files", job.id);
                let raw = (job.what != What::Ground).then(|| (job.what, vec![]));
                Built { raw, ..Built::default() }
            });
            if done.send((job.stamp, job.id, built)).is_err() {
                return;
            }
        };
        if let Err(e) = std::thread::Builder::new().name(format!("map-{i}")).stack_size(4 << 20).spawn(work) {
            log::error!("a thread of the map did not start: {e}");
        }
    }
    (jobs, built)
}

fn instance() -> wgpu::Instance {
    let mut how = wgpu::InstanceDescriptor::new_without_display_handle();
    how.backends = wgpu::Backends::VULKAN | wgpu::Backends::METAL | wgpu::Backends::GL;
    // The map draws nothing whose count the chip makes up. To check that, wgpu would compile shaders of its own while the
    // map opens, and the app would wait for them.
    how.flags.remove(wgpu::InstanceFlags::VALIDATION_INDIRECT_CALL);
    wgpu::Instance::new(how)
}

#[cfg(target_os = "android")]
unsafe fn surface(instance: &wgpu::Instance, window: *mut c_void) -> Result<wgpu::Surface<'static>, String> {
    use wgpu::rwh::{AndroidDisplayHandle, AndroidNdkWindowHandle, RawDisplayHandle, RawWindowHandle};
    let window = std::ptr::NonNull::new(window).ok_or("no window")?;
    let target = wgpu::SurfaceTargetUnsafe::RawHandle {
        raw_display_handle: Some(RawDisplayHandle::Android(AndroidDisplayHandle::new())),
        raw_window_handle: RawWindowHandle::AndroidNdk(AndroidNdkWindowHandle::new(window)),
    };
    unsafe { instance.create_surface_unsafe(target) }.map_err(|e| e.to_string())
}
#[cfg(target_vendor = "apple")]
unsafe fn surface(instance: &wgpu::Instance, layer: *mut c_void) -> Result<wgpu::Surface<'static>, String> {
    let target = wgpu::SurfaceTargetUnsafe::CoreAnimationLayer(layer);
    unsafe { instance.create_surface_unsafe(target) }.map_err(|e| e.to_string())
}
/// (Another system adds how its windows are named, and that is all it adds here.)
#[cfg(not(any(target_os = "android", target_vendor = "apple")))]
unsafe fn surface(_: &wgpu::Instance, _: *mut c_void) -> Result<wgpu::Surface<'static>, String> {
    Err("the map knows no surface of this system".into())
}

fn pixels(points: DVec2, ratio: f64) -> [u32; 2] {
    (points * ratio).round().as_uvec2().into()
}

impl Shown {
    /// - Returns: whether another frame has to follow
    fn frame(&mut self, now: f64) -> Result<bool, String> {
        while let Ok((stamp, id, built)) = self.built.try_recv() {
            self.away -= 1;
            self.map.built(stamp, id, built);
        }
        let mut moves = self.map.step(now);
        while self.away < THREADS {
            let Some(job) = self.map.job() else { break };
            if self.jobs.send(job).is_err() {
                break;
            }
            self.away += 1;
        }
        // (what was seen last stays until then)
        if !self.screen.is_lost() && !self.map.can_draw() {
            return Ok(true);
        }
        moves |= self.screen.draw(|to, size| self.map.draw(to, size))?;
        Ok(moves || self.away > 0)
    }
}

impl Host {
    pub fn new(camera: Camera, ratio: f64, style: &str) -> Self {
        let (camera, touch) = Map::begin(camera);
        let mut host = Self {
            live: None,
            camera,
            touch,
            vehicles: Live::default(),
            ratio,
            style: None,
            streams: vec![],
            on: std::ptr::null_mut(),
            has_failed: false,
            error: String::new(),
            deaths: vec![],
            now: 0.,
            asks: VecDeque::new(),
            events: VecDeque::new(),
            #[cfg(test)]
            is_blind: false,
        };
        host.set_style(style);
        host
    }

    /// Does `f`; if it panics, the map is lost, and `or` comes back.
    pub fn safely<T>(&mut self, or: T, f: impl FnOnce(&mut Self) -> T) -> T {
        match catch_unwind(AssertUnwindSafe(|| f(self))) {
            Ok(v) => v,
            Err(why) => {
                self.die(format!("the map has panicked: {}", said(&*why)));
                or
            }
        }
    }

    fn die(&mut self, why: String) {
        log::error!("{why}");
        self.error = why;
        self.let_go();
        let now = self.now;
        self.deaths.retain(|at| now - at < SHORTLY);
        self.deaths.push(now);
        self.has_failed = self.deaths.len() >= DEATHS;
    }
    /// The map goes; its camera, what moves that and all it was told stay for the next one.
    fn let_go(&mut self) {
        if let Some(mut live) = self.live.take() {
            // (a camera that is no camera would be the end of the next map too)
            if live.map.camera.is_valid() {
                self.camera = live.map.camera;
            }
            self.touch = std::mem::take(&mut live.map.touch);
            self.vehicles = std::mem::take(&mut live.map.live);
            // What it asked for the next map asks for again.
            self.asks.clear();
            self.asks.extend(live.map.waited().into_iter().map(|id| Ask::Drop { id }));
            let _ = catch_unwind(AssertUnwindSafe(|| drop(live)));
        }
    }

    /// Begins, or begins again, with all it was told.
    fn open(&mut self) {
        let done = self.safely(Ok(()), |h| unsafe { h.try_open() });
        if let Err(e) = done {
            self.die(format!("no map: {e}"));
        }
    }
    unsafe fn try_open(&mut self) -> Result<(), String> {
        let style = self.style.clone().ok_or("the style cannot be read")?;
        let instance = instance();
        let size = pixels(self.camera.size, self.ratio);
        #[cfg(test)]
        let blind = if self.is_blind { Screen::blind(size) } else { None };
        #[cfg(not(test))]
        let blind = None;
        let (screen, gpu) = match blind {
            Some(b) => b,
            None => {
                let surface = unsafe { surface(&instance, self.on) }?;
                pollster::block_on(Screen::new(&instance, surface, size))?
            }
        };
        let kept = (std::mem::take(&mut self.touch), std::mem::take(&mut self.vehicles));
        let mut map = Map::resume(style, self.camera, kept, self.ratio, gpu);
        for (channel, json) in &self.streams {
            map.update(channel, json);
        }
        let (jobs, built) = builders();
        let live = Shown { map, screen, instance, jobs, built, away: 0 };
        self.live = Some(live);
        Ok(())
    }

    /// Another surface, or null before the one it has goes away. What had failed is tried again.
    /// - Returns: whether it draws there
    /// # Safety
    /// `on` is one of this system, and lives until the next call.
    pub unsafe fn show_on(&mut self, on: *mut c_void) -> bool {
        self.on = on;
        if let Some(live) = &mut self.live {
            live.screen.show_on(None);
        }
        if std::mem::take(&mut self.has_failed) {
            self.deaths.clear();
        }
        if on.is_null() {
            return true;
        }
        if let Some(live) = &mut self.live {
            match unsafe { surface(&live.instance, on) } {
                Ok(s) => live.screen.show_on(Some(s)),
                Err(e) => self.die(format!("the map cannot be shown: {e}")),
            }
        } else {
            self.open();
        }
        self.live.is_some()
    }

    pub fn resize(&mut self, points: DVec2, ratio: f64) {
        self.ratio = ratio;
        if let Some(live) = &mut self.live {
            live.map.resize(points.x, points.y, ratio);
            let size = pixels(live.map.camera.size, ratio);
            live.screen.resize(size);
        } else {
            self.touch.resized(&mut self.camera, points.max(DVec2::ONE));
        }
    }

    pub fn set_style(&mut self, style: &str) -> bool {
        match Style::read(style) {
            Ok(s) => {
                let s = Arc::new(s);
                if let Some(live) = &mut self.live {
                    live.map.dress(s.clone());
                }
                self.style = Some(s);
                true
            }
            Err(e) => {
                self.error = format!("the style cannot be read: {e:?}");
                log::error!("{}", self.error);
                false
            }
        }
    }

    /// - Returns: whether it could be read, as far as that is known without a map
    pub fn update(&mut self, channel: &str, json: &str) -> bool {
        if channel == VIEWPORT {
            // (part of the camera, which there always is and which is kept as it moves)
            let (camera, touch) = self.lead();
            return viewport(camera, touch, json);
        }
        if channel == ALONG {
            let (camera, touch) = self.lead();
            return touch.hear(camera, json);
        }
        if channel == LIVE {
            return self.vehicles().hear(json);
        }
        if self.live.as_mut().is_some_and(|l| !l.map.update(channel, json)) {
            return false;
        }
        match self.streams.iter_mut().find(|(c, _)| c == channel) {
            Some((_, last)) => {
                last.clear();
                last.push_str(json);
            }
            None => self.streams.push((channel.into(), json.into())),
        }
        true
    }
    /// Memory is short: `Map::trim`. A map that is shown nowhere goes altogether, and begins again with the next `show_on`.
    pub fn trim(&mut self) {
        if !self.is_shown() {
            self.let_go();
        } else if let Some(live) = &mut self.live {
            live.map.trim();
        }
    }
    pub fn hit(&mut self, channel: &str, at: DVec2) -> Option<String> {
        if let Some(live) = &mut self.live {
            return live.map.hit(channel, at);
        }
        if let Some(told) = of_live(&self.vehicles, channel, at) {
            return Some(told);
        }
        // (the host draws these, maybe before there is a map to draw on: then the land is flat)
        let (_, json) = self.streams.iter().find(|(c, _)| c == channel && c == "signs")?;
        let mut signs = HostSigns::default();
        signs.update(json).then(|| signs.lay(&Eye::new(&self.camera, None)))
    }

    /// Goes on to `now` and draws. - Returns: whether another frame has to follow
    pub fn frame(&mut self, now: f64) -> bool {
        self.now = now;
        if self.state() == State::Lost {
            self.open();
        }
        let done = match &mut self.live {
            Some(live) => live.frame(now),
            None => Ok(self.touch.step(&mut self.camera, now)),
        };
        let moves = done.unwrap_or_else(|why| {
            self.die(why);
            false
        });
        if let Some(live) = &mut self.live {
            self.asks.extend(live.map.asks());
        }
        moves || self.state() == State::Lost
    }

    /// What has happened, by frames or by what it was told since the last one.
    pub fn event(&mut self) -> Option<Event> {
        if self.events.is_empty() {
            let events = self.lead().1.events();
            self.events.extend(events);
            if self.vehicles().has_changed() {
                self.events.push_back(Event::Vehicles)
            }
        }
        self.events.pop_front()
    }

    pub fn answer(&mut self, id: u32, answer: Answer) {
        if let Some(live) = &mut self.live {
            live.map.answer(id, answer);
        }
    }

    pub fn state(&self) -> State {
        match &self.live {
            _ if self.has_failed => State::Failed,
            _ if !self.is_shown() => State::Waits,
            None => State::Lost,
            Some(l) if l.map.is_held_up() => State::HeldUp,
            Some(l) if l.map.is_whole() => State::Whole,
            Some(_) => State::Draws,
        }
    }
    fn is_shown(&self) -> bool {
        #[cfg(test)]
        if self.is_blind {
            return true;
        }
        !self.on.is_null()
    }

    /// The map where it will be once nothing that it was told moves it any more.
    pub fn goal(&self) -> Now {
        let (camera, touch) = match &self.live {
            Some(l) => (&l.map.camera, &l.map.touch),
            None => (&self.camera, &self.touch),
        };
        Now::of(&touch.goal(camera), touch, self.state())
    }
    pub fn now(&self) -> Now {
        match &self.live {
            Some(l) => Now::of_map(&l.map, self.state()),
            None => Now::of(&self.camera, &self.touch, self.state()),
        }
    }
    /// Where a place is on the screen, on the land as it is drawn, and whether a hill lies before it.
    pub fn spot(&self, place: DVec2) -> Option<(DVec2, bool)> {
        match &self.live {
            Some(l) => l.map.spot(place),
            None => self.camera.see(&self.camera.clip(), place).map(|s| (s.0, false)),
        }
    }
    pub fn place(&self, at: DVec2) -> Option<DVec2> {
        match &self.live {
            Some(l) => l.map.place(at),
            None => self.camera.place(at),
        }
    }

    /// The camera, and what moves it.
    pub fn lead(&mut self) -> (&mut Camera, &mut Touch) {
        match &mut self.live {
            Some(l) => (&mut l.map.camera, &mut l.map.touch),
            None => (&mut self.camera, &mut self.touch),
        }
    }
    fn vehicles(&mut self) -> &mut Live {
        match &mut self.live {
            Some(l) => &mut l.map.live,
            None => &mut self.vehicles,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::camera::mercator;
    use crate::flight::How;

    const STYLE: &str = r##"{"version": 8, "sources": {}, "layers": [
        {"id": "ground", "type": "background", "paint": {"background-color": "#ffffff"}}]}"##;

    fn host() -> Host {
        let size = DVec2::new(390., 844.);
        let c = Camera { middle: mercator(7.44, 46.95), zoom: 15., bearing: 0., pitch: 0., size, covered: [0.; 4] };
        Host::new(c, 1., STYLE)
    }
    /// One that draws, where this computer can.
    fn blind() -> Option<Host> {
        let mut h = host();
        h.is_blind = true;
        Screen::blind([8, 8])?;
        h.open();
        assert!(h.live.is_some(), "{}", h.error);
        Some(h)
    }

    #[test]
    fn without_a_surface_the_camera_moves_and_all_it_is_told_is_kept() {
        let mut h = host();
        assert!(h.update("viewport", "[[0, 90, 0, 300], true]") && h.update("vehicles", "{}"));
        assert!(!h.update("viewport", "nothing"));
        assert_eq!((h.now().state, h.now().bottom), (0., 300.));
        let (camera, touch) = h.lead();
        let to = Camera { zoom: 13., ..*camera };
        touch.travel(camera, to, How::Glide(0.3));
        let mut now = 0.;
        while h.frame(now) {
            now += 1. / 60.;
            assert!(now < 9.);
        }
        assert_eq!(h.now().zoom, 13.);
        assert_eq!([h.event(), h.event(), h.event()], [Some(Event::Starts), Some(Event::Rests), None]);
        assert_eq!(h.streams.len(), 1);
    }

    #[test]
    fn a_surface_that_never_works_is_given_up_and_tried_again_when_it_is_shown_anew() {
        let _alone = crate::gpu::tests::alone();
        let mut h = host();
        let on = std::ptr::dangling_mut::<u8>().cast();
        // (this system has none)
        assert!(!unsafe { h.show_on(on) });
        assert_eq!(h.state(), State::Lost);
        assert!(h.frame(0.) && !h.frame(0.1), "no frames without end");
        assert_eq!(h.state(), State::Failed);
        assert!(!h.error.is_empty());
        assert!(!h.frame(0.2));
        unsafe { h.show_on(on) };
        assert_eq!(h.state(), State::Lost);
        unsafe { h.show_on(std::ptr::null_mut()) };
        assert_eq!(h.state(), State::Waits);
        let mut h = host();
        assert!(!h.set_style("{") && h.style.is_some());
    }

    #[test]
    fn a_lost_chip_and_a_panic_cost_a_frame_and_nothing_that_was_told() {
        let _alone = crate::gpu::tests::alone();
        let Some(mut h) = blind() else { return };
        assert!(h.update("signs", r#"{"signs": [], "boxes": []}"#));
        let (camera, touch) = h.lead();
        let to = Camera { zoom: 13., ..*camera };
        touch.travel(camera, to, How::AtOnce);
        h.frame(0.);
        assert!(matches!(h.state(), State::Draws | State::HeldUp));
        h.live.as_ref().unwrap().screen.lose();
        assert!(h.frame(1.), "it goes on by itself");
        assert_eq!((h.state(), h.now().zoom), (State::Lost, 13.));
        assert!(!h.update("viewport", "[[0, 0"));
        assert!(h.update("viewport", "[[0, 0, 0, 200], true]"));
        assert!(!h.asks.is_empty() && h.asks.iter().all(|a| matches!(a, Ask::Drop { .. })));
        h.frame(1.1);
        assert!(h.live.is_some());
        (70..130).for_each(|i| _ = h.frame(f64::from(i) / 60.));
        assert_eq!((h.now().zoom, h.now().bottom), (13., 200.));
        assert_eq!(h.live.as_ref().unwrap().map.numbers()[3], 0);
        h.trim();
        assert_eq!(h.safely(7, |_| panic!("as in a test")), 7);
        assert!(h.error.ends_with("as in a test"), "{}", h.error);
        assert_eq!(h.state(), State::Lost);
        // (memory may be short at any time)
        h.trim();
        assert_eq!(h.state(), State::Lost);
        h.frame(100.);
        assert!(h.live.is_some() && h.deaths.len() == 2);
    }

    /// Said once, before there is a map: no app says it again, whatever becomes of the map.
    #[test]
    fn vehicles_go_on_where_the_map_was_lost() {
        use kante_rules::vehicles::{samples, CALL};
        const T: u32 = 1_798_900_000;
        let _alone = crate::gpu::tests::alone();
        let mut h = host();
        h.is_blind = true;
        assert!(h.update("live", r#"{"on":true,"seen":"yes"}"#) && h.streams.is_empty());
        if Screen::blind([8, 8]).is_none() {
            return;
        }
        let train = |trip: &str| {
            let ends = [[46.94, 7.44], [46.96, 7.44]];
            samples::vehicle(trip, samples::line(1, "S", "1"), ends, [T - 300, T + 300], 0.5)
        };
        let answer = samples::answer(T, &[train("a")]);
        // (there is no survey: with a job for the tracks it would be lost while that is under way)
        let run = |h: &mut Host, from: u32, engine: bool| {
            let mut calls = 0;
            for i in 0..40 {
                h.frame(f64::from(from) + f64::from(i) / 10.);
                while let Some(ask) = h.asks.pop_front() {
                    let Ask::Fetch { id, address } = ask else { continue };
                    let is_call = address.starts_with(CALL);
                    calls += usize::from(is_call);
                    match is_call {
                        true if !engine => {}
                        true => h.answer(id, Answer::File(answer.clone())),
                        false => h.answer(id, Answer::Nothing),
                    }
                }
            }
            calls
        };
        assert_eq!(run(&mut h, 1, true), 1);
        let is_there = |h: &mut Host| h.hit("vehicles.a|20270102", DVec2::NEG_ONE).is_some();
        assert!(is_there(&mut h) && std::iter::from_fn(|| h.event()).any(|e| e == Event::Vehicles));
        h.safely((), |_| panic!("as in a test"));
        assert!(h.live.is_none() && is_there(&mut h));
        // It is asked as before, not at once; and a question that was under way is asked by the next map.
        assert_eq!(run(&mut h, 5, true), 0);
        assert_eq!(run(&mut h, 20, false), 1);
        h.safely((), |_| panic!("as in a test"));
        assert_eq!(run(&mut h, 24, true), 1);
        assert!(is_there(&mut h));
    }

    #[test]
    fn a_map_that_is_shown_nowhere_goes_when_memory_is_short() {
        let _alone = crate::gpu::tests::alone();
        let Some(mut h) = blind() else { return };
        assert!(h.update("signs", r#"{"signs": [], "boxes": []}"#));
        h.trim();
        assert!(h.live.is_some(), "somebody sees it");
        let (camera, touch) = h.lead();
        let to = Camera { zoom: 13., ..*camera };
        touch.travel(camera, to, How::AtOnce);
        h.is_blind = false;
        assert!(unsafe { h.show_on(std::ptr::null_mut()) });
        assert!(h.live.is_some(), "it may come back in a moment");
        h.trim();
        assert_eq!((h.live.is_none(), h.state(), h.now().zoom), (true, State::Waits, 13.));
        assert!(h.deaths.is_empty() && !h.frame(1.));
        h.is_blind = true;
        h.frame(1.1);
        assert_eq!((h.live.is_some(), h.now().zoom, h.streams.len()), (true, 13., 1));
    }

    #[test]
    fn a_shader_that_cannot_be_compiled_leaves_nobody_waiting() {
        use crate::later::tests::{How, HOW};
        let _alone = crate::gpu::tests::alone();
        HOW.set(How::Fails);
        let Some(mut h) = blind() else { return };
        let mut frames = 0;
        // (as `kante_map_frame` has it)
        while h.safely(true, |h| h.frame(f64::from(frames) / 60.)) {
            frames += 1;
            assert!(frames < 3000, "frames without end");
            std::thread::sleep(std::time::Duration::from_millis(1));
        }
        assert_eq!((h.state(), h.deaths.len()), (State::Failed, DEATHS));
        assert!(h.error.ends_with("no such shader"), "{}", h.error);
        assert!(!h.frame(50.) && h.live.is_none(), "it is given up");
    }

    #[test]
    fn what_goes_wrong_again_and_again_is_given_up() {
        let _alone = crate::gpu::tests::alone();
        let Some(mut h) = blind() else { return };
        for i in 0..3 {
            assert_ne!(h.state(), State::Failed);
            h.frame(f64::from(i));
            h.safely((), |_| panic!("again"));
        }
        assert_eq!(h.state(), State::Failed);
        assert!(!h.frame(4.) && h.live.is_none());
    }
}
