//! The map for the apps of the phones, as a C library: `apps/ios/KanteEngine/include/kante_map.h` says how it is used.
//! A map is used by one thread at a time. Its tiles are built on threads of its own.
use crate::build::Built;
use crate::camera::{lon_lat, mercator, Camera, TileId};
use crate::map::{Answer, Ask, Job, Map};
use crate::screen::Screen;
use crate::touch::{Event, Tilt};
use glam::DVec2;
use std::collections::VecDeque;
use std::ffi::{c_char, c_void, CStr, CString};
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::sync::mpsc::{channel, Receiver, Sender};
use std::sync::{Arc, Mutex};

pub struct Handle {
    map: Map,
    screen: Screen,
    /// The signs, over what the app draws on the ground.
    upper: Option<Screen>,
    instance: wgpu::Instance,
    jobs: Sender<Job>,
    built: Receiver<Done>,
    /// So many tiles are with the threads.
    away: usize,
    asks: VecDeque<Ask>,
    events: VecDeque<Event>,
    /// The address that was given out last: the caller reads it until it asks again.
    address: CString,
    /// It has panicked, and is not to be used any more.
    broken: bool,
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct View {
    lon: f64,
    lat: f64,
    zoom: f64,
    bearing: f64,
    pitch: f64,
}

const THREADS: usize = 2;
/// The stamp and the place of a job, and the tile; `None`: it could not be built.
type Done = (u32, TileId, Option<Built>);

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
            let built = catch_unwind(AssertUnwindSafe(|| job.run())).ok();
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

fn lay(c: &Camera, v: View) -> Camera {
    let to = Camera { middle: mercator(v.lon, v.lat), zoom: v.zoom, bearing: v.bearing, pitch: v.pitch, ..*c };
    if to.is_valid() {
        to
    } else {
        *c
    }
}

unsafe fn text<'a>(s: *const c_char) -> &'a str {
    if s.is_null() {
        return "";
    }
    unsafe { CStr::from_ptr(s) }.to_str().unwrap_or("")
}

impl Handle {
    unsafe fn new(on: *mut c_void, points: DVec2, ratio: f64, style: &str, view: View) -> Result<Self, String> {
        let mut how = wgpu::InstanceDescriptor::new_without_display_handle();
        how.backends = wgpu::Backends::VULKAN | wgpu::Backends::METAL | wgpu::Backends::GL;
        let instance = wgpu::Instance::new(how);
        let surface = unsafe { surface(&instance, on) }?;
        let size = (points * ratio).round().as_uvec2().into();
        let (screen, gpu) = pollster::block_on(Screen::new(&instance, surface, size, false))?;
        let at = Camera {
            middle: mercator(8.2, 46.8),
            zoom: 8.,
            bearing: 0.,
            pitch: 0.,
            size: points.max(DVec2::ONE),
            covered: [0.; 4],
        };
        let map = Map::new(style, lay(&at, view), ratio, gpu).map_err(|e| format!("{e:?}"))?;
        let (jobs, built) = builders();
        let (asks, events) = Default::default();
        Ok(Self {
            map,
            screen,
            upper: None,
            instance,
            jobs,
            built,
            away: 0,
            asks,
            events,
            address: CString::default(),
            broken: false,
        })
    }

    fn frame(&mut self, now: f64) -> bool {
        while let Ok((stamp, id, built)) = self.built.try_recv() {
            self.away -= 1;
            match built {
                Some(b) => self.map.built(stamp, id, b),
                None => log::error!("tile {id:?} could not be built"),
            }
        }
        let moves = self.map.step(now);
        while self.away < THREADS {
            let Some(job) = self.map.job() else { break };
            if self.jobs.send(job).is_err() {
                break;
            }
            self.away += 1;
        }
        self.asks.extend(self.map.asks());
        self.events.extend(self.map.touch.events());
        let moves = self.screen.draw(|to, size| self.map.draw(to, size)) || moves || self.away > 0;
        if let Some(upper) = &mut self.upper {
            upper.draw(|to, size| {
                self.map.draw_upper(to, size);
                false
            });
        }
        moves
    }

    unsafe fn show_above(&mut self, on: *mut c_void) -> Result<(), String> {
        self.map.set_upper(None);
        self.upper = None;
        if !on.is_null() {
            let surface = unsafe { surface(&self.instance, on) }?;
            let size = (self.map.camera.size * self.map.ratio).round().as_uvec2().into();
            let (screen, gpu) = pollster::block_on(Screen::new(&self.instance, surface, size, true))?;
            self.map.set_upper(Some(gpu));
            self.upper = Some(screen);
        }
        Ok(())
    }
}

/// Does `f` with a map that is sound; else, and where it panics, `or`.
unsafe fn with<T>(map: *mut Handle, or: T, f: impl FnOnce(&mut Handle) -> T) -> T {
    let Some(h) = (unsafe { map.as_mut() }).filter(|h| !h.broken) else { return or };
    match catch_unwind(AssertUnwindSafe(|| f(h))) {
        Ok(v) => v,
        Err(_) => {
            h.broken = true;
            log::error!("the map has panicked");
            or
        }
    }
}

/// # Safety
/// `on` is an `ANativeWindow` or a `CAMetalLayer` that lives as long as the map shows itself on it.
#[no_mangle]
pub unsafe extern "C" fn kante_map_new(
    on: *mut c_void,
    width: f64,
    height: f64,
    ratio: f64,
    style: *const c_char,
    view: View,
) -> *mut Handle {
    speak();
    let new = || unsafe { Handle::new(on, DVec2::new(width, height), ratio, text(style), view) };
    match catch_unwind(AssertUnwindSafe(new)) {
        Ok(Ok(h)) => Box::into_raw(Box::new(h)),
        Ok(Err(e)) => {
            log::error!("no map: {e}");
            std::ptr::null_mut()
        }
        Err(_) => std::ptr::null_mut(),
    }
}
/// # Safety
/// `map` came from `kante_map_new` and is used nowhere any more.
#[no_mangle]
pub unsafe extern "C" fn kante_map_free(map: *mut Handle) {
    if !map.is_null() {
        let map = unsafe { Box::from_raw(map) };
        let _ = catch_unwind(AssertUnwindSafe(|| drop(map)));
    }
}
/// # Safety
/// As `kante_map_new`; `on` may be null: then nothing is drawn.
#[no_mangle]
pub unsafe extern "C" fn kante_map_show_on(map: *mut Handle, on: *mut c_void) -> bool {
    unsafe {
        with(map, false, |h| {
            h.screen.show_on(None);
            if on.is_null() {
                return true;
            }
            match surface(&h.instance, on) {
                Ok(s) => {
                    h.screen.show_on(Some(s));
                    true
                }
                Err(e) => {
                    log::error!("the map cannot be shown: {e}");
                    false
                }
            }
        })
    }
}
/// # Safety
/// As `kante_map_show_on`; `on` is another one, or null: then the signs are drawn with the ground.
#[no_mangle]
pub unsafe extern "C" fn kante_map_show_above(map: *mut Handle, on: *mut c_void) -> bool {
    unsafe {
        with(map, false, |h| match h.show_above(on) {
            Ok(()) => true,
            Err(e) => {
                log::error!("the map's signs cannot be shown on their own: {e}");
                false
            }
        })
    }
}
/// # Safety
/// `map` came from `kante_map_new`.
#[no_mangle]
pub unsafe extern "C" fn kante_map_resize(map: *mut Handle, width: f64, height: f64, ratio: f64) {
    unsafe {
        with(map, (), |h| {
            h.map.resize(width, height, ratio);
            let size = [width, height].map(|v| (v * ratio).round() as u32);
            h.screen.resize(size);
            if let Some(upper) = &mut h.upper {
                upper.resize(size);
            }
        })
    }
}
/// # Safety
/// `map` came from `kante_map_new`, `style` ends with a zero.
#[no_mangle]
pub unsafe extern "C" fn kante_map_style(map: *mut Handle, style: *const c_char) -> bool {
    unsafe {
        with(map, false, |h| match h.map.set_style(text(style)) {
            Ok(()) => true,
            Err(e) => {
                log::error!("the style cannot be read: {e:?}");
                false
            }
        })
    }
}
/// # Safety
/// `map` came from `kante_map_new`.
#[no_mangle]
pub unsafe extern "C" fn kante_map_frame(map: *mut Handle, now: f64) -> bool {
    unsafe { with(map, false, |h| h.frame(now)) }
}
/// # Safety
/// `map` came from `kante_map_new`.
#[no_mangle]
pub unsafe extern "C" fn kante_map_ground_changed(map: *mut Handle) -> bool {
    unsafe { with(map, true, |h| h.map.ground_changed()) }
}
/// # Safety
/// `map` came from `kante_map_new`; `id` can be written.
#[no_mangle]
pub unsafe extern "C" fn kante_map_ask(map: *mut Handle, id: *mut u32, address: *mut *const c_char) -> i32 {
    unsafe {
        with(map, 0, |h| match h.asks.pop_front() {
            None => 0,
            Some(Ask::Fetch { id: n, address: a }) => {
                h.address = CString::new(a).unwrap_or_default();
                (*id, *address) = (n, h.address.as_ptr());
                1
            }
            Some(Ask::Drop { id: n }) => {
                (*id, *address) = (n, std::ptr::null());
                2
            }
        })
    }
}
/// # Safety
/// `map` came from `kante_map_new`; `file` has `size` bytes, or is null.
#[no_mangle]
pub unsafe extern "C" fn kante_map_answer(map: *mut Handle, id: u32, file: *const u8, size: usize, failed: bool) {
    let answer = match file.is_null() {
        _ if failed => Answer::Failed,
        true => Answer::Nothing,
        false => Answer::File(unsafe { std::slice::from_raw_parts(file, size) }.to_vec()),
    };
    unsafe { with(map, (), |h| h.map.answer(id, answer)) }
}
/// # Safety
/// `map` came from `kante_map_new`.
#[no_mangle]
pub unsafe extern "C" fn kante_map_finger(map: *mut Handle, what: i32, id: i64, x: f64, y: f64, now: f64) {
    unsafe {
        with(map, (), |h| {
            let (at, m) = (DVec2::new(x, y), &mut h.map);
            match what {
                0 => m.touch.down(&m.camera, id, at, now, false),
                1 => m.touch.moved(&mut m.camera, id, at, now),
                2 => m.touch.up(&mut m.camera, id, now),
                _ => m.touch.cancel(),
            }
        })
    }
}
/// # Safety
/// `map` came from `kante_map_new`.
#[no_mangle]
pub unsafe extern "C" fn kante_map_go(map: *mut Handle, view: View, takes: f64) {
    unsafe {
        with(map, (), |h| {
            let m = &mut h.map;
            let to = lay(&m.camera, view);
            m.touch.pose(&mut m.camera, to, takes);
        })
    }
}
/// # Safety
/// `map` came from `kante_map_new`.
#[no_mangle]
pub unsafe extern "C" fn kante_map_view(map: *mut Handle) -> View {
    let none = View { lon: 0., lat: 0., zoom: 0., bearing: 0., pitch: 0. };
    unsafe {
        with(map, none, |h| {
            let c = &h.map.camera;
            let [lon, lat] = lon_lat(c.middle);
            View { lon, lat, zoom: c.zoom, bearing: c.bearing, pitch: c.pitch }
        })
    }
}
/// # Safety
/// `map` came from `kante_map_new`.
#[no_mangle]
pub unsafe extern "C" fn kante_map_tilt(map: *mut Handle, on: bool) {
    unsafe { with(map, (), |h| h.map.touch.set_tilt(on.then(Tilt::default))) }
}
/// # Safety
/// `map` came from `kante_map_new`.
#[no_mangle]
pub unsafe extern "C" fn kante_map_calm(map: *mut Handle, on: bool) {
    unsafe { with(map, (), |h| h.map.touch.calm = on) }
}
/// # Safety
/// `map` came from `kante_map_new`; `x` and `y` can be written.
#[no_mangle]
pub unsafe extern "C" fn kante_map_event(map: *mut Handle, x: *mut f64, y: *mut f64) -> i32 {
    unsafe {
        with(map, 0, |h| match h.events.pop_front() {
            None => 0,
            Some(Event::Tap(at)) => {
                (*x, *y) = (at.x, at.y);
                1
            }
            Some(Event::Taken) => 2,
            Some(Event::Tilted(false)) => 3,
            Some(Event::Tilted(true)) => 4,
        })
    }
}

/// # Safety
/// `map` came from `kante_map_new`. Both strings are NUL-terminated UTF-8.
#[no_mangle]
pub unsafe extern "C" fn kante_map_update(map: *mut Handle, channel: *const c_char, json: *const c_char) -> bool {
    unsafe { with(map, false, |h| h.map.update(text(channel), text(json))) }
}

/// # Safety
/// As for update. Copy the returned string before the next call on this handle.
#[no_mangle]
pub unsafe extern "C" fn kante_map_hit(map: *mut Handle, channel: *const c_char, x: f64, y: f64) -> *const c_char {
    unsafe {
        with(map, std::ptr::null(), |h| {
            let Some(json) = h.map.hit(text(channel), DVec2::new(x, y)) else { return std::ptr::null() };
            h.address = CString::new(json).unwrap_or_default();
            h.address.as_ptr()
        })
    }
}

/// What goes wrong is said where the system keeps what its apps say.
fn speak() {
    struct System;
    impl log::Log for System {
        fn enabled(&self, m: &log::Metadata) -> bool {
            m.level() <= log::Level::Warn || m.target().starts_with("kante")
        }
        fn log(&self, r: &log::Record) {
            if !self.enabled(r.metadata()) {
                return;
            }
            let line = CString::new(r.args().to_string()).unwrap_or_default();
            #[cfg(target_os = "android")]
            {
                #[link(name = "log")]
                extern "C" {
                    fn __android_log_write(level: i32, tag: *const c_char, text: *const c_char) -> i32;
                }
                let level = if r.level() == log::Level::Error { 6 } else { 4 };
                unsafe { __android_log_write(level, c"kante-map".as_ptr(), line.as_ptr()) };
            }
            #[cfg(not(target_os = "android"))]
            eprintln!("kante-map: {}", line.to_string_lossy());
        }
        fn flush(&self) {}
    }
    if log::set_logger(&System).is_ok() {
        log::set_max_level(log::LevelFilter::Info);
        let before = std::panic::take_hook();
        std::panic::set_hook(Box::new(move |p| {
            log::error!("{p}");
            before(p);
        }));
    }
}
