//! The map for the apps of the phones, and for whatever else can call C: `apps/ios/KanteEngine/include/kante_map.h` says how
//! it is used. A map is used by one thread at a time. Its tiles are built on threads of its own.
use crate::aim::Goal;
use crate::camera::{mercator, Camera};
use crate::flight::How;
use crate::host::Host;
use crate::map::{Answer, Ask};
use crate::now::Now;
use crate::touch::{Event, Grip, Hand, Lead, Tilt};
use glam::DVec2;
use std::ffi::{c_char, c_void, CStr, CString};

pub struct Handle {
    host: Host,
    /// The text that was given out last: the caller reads it until it asks again.
    text: CString,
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
impl View {
    fn numbers(self) -> [f64; 5] {
        [self.lon, self.lat, self.zoom, self.bearing, self.pitch]
    }
}

unsafe fn text<'a>(s: *const c_char) -> &'a str {
    if s.is_null() {
        return "";
    }
    unsafe { CStr::from_ptr(s) }.to_str().unwrap_or("")
}
unsafe fn edges(e: *const [f64; 4]) -> Option<[f64; 4]> {
    unsafe { e.as_ref() }.copied().filter(|e| e.iter().all(|v| v.is_finite()))
}
/// Longitude and latitude, one after the other.
unsafe fn places<'a>(all: *const [f64; 2], count: usize) -> &'a [[f64; 2]] {
    if all.is_null() {
        return &[];
    }
    unsafe { std::slice::from_raw_parts(all, count) }
}

/// Does `f` with a map; where it panics, or there is none, `or`.
unsafe fn with<T: Copy>(map: *mut Handle, or: T, f: impl FnOnce(&mut Host) -> T) -> T {
    unsafe { map.as_mut() }.map_or(or, |h| h.host.safely(or, f))
}

/// # Safety
/// `on` is an `ANativeWindow` or a `CAMetalLayer` that lives as long as the map shows itself on it, or null.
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
    let size = DVec2::new(width, height).max(DVec2::ONE);
    let at = Camera { middle: mercator(8.2, 46.8), zoom: 8., bearing: 0., pitch: 0., size, covered: [0.; 4] };
    let mut host = Host::new(at.with(view.numbers(), |_| 0.), ratio, unsafe { text(style) });
    if !on.is_null() {
        host.safely(false, |h| unsafe { h.show_on(on) });
    }
    Box::into_raw(Box::new(Handle { host, text: CString::default() }))
}
/// # Safety
/// `map` came from `kante_map_new` and is used nowhere any more.
#[no_mangle]
pub unsafe extern "C" fn kante_map_free(map: *mut Handle) {
    if !map.is_null() {
        let map = unsafe { Box::from_raw(map) };
        let _ = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| drop(map)));
    }
}
/// # Safety
/// As `kante_map_new`; `on` may be null: then nothing is drawn.
#[no_mangle]
pub unsafe extern "C" fn kante_map_show_on(map: *mut Handle, on: *mut c_void) -> bool {
    unsafe { with(map, false, |h| h.show_on(on)) }
}
/// # Safety
/// `map` came from `kante_map_new`.
#[no_mangle]
pub unsafe extern "C" fn kante_map_resize(map: *mut Handle, width: f64, height: f64, ratio: f64) {
    unsafe { with(map, (), |h| h.resize(DVec2::new(width, height), ratio)) }
}
/// # Safety
/// `map` came from `kante_map_new`, `style` ends with a zero.
#[no_mangle]
pub unsafe extern "C" fn kante_map_style(map: *mut Handle, style: *const c_char) -> bool {
    unsafe { with(map, false, |h| h.set_style(text(style))) }
}
/// # Safety
/// `map` came from `kante_map_new`.
#[no_mangle]
pub unsafe extern "C" fn kante_map_frame(map: *mut Handle, now: f64) -> bool {
    // (one that was lost in this frame goes on in the next)
    unsafe { with(map, true, |h| h.frame(now)) }
}
/// # Safety
/// `map` came from `kante_map_new`.
#[no_mangle]
pub unsafe extern "C" fn kante_map_now(map: *mut Handle) -> Now {
    unsafe { with(map, Now::default(), |h| h.now()) }
}
/// # Safety
/// `map` came from `kante_map_new`.
#[no_mangle]
pub unsafe extern "C" fn kante_map_goal(map: *mut Handle) -> Now {
    unsafe { with(map, Now::default(), |h| h.goal()) }
}
/// # Safety
/// `map` came from `kante_map_new`. Copy the returned string before the next call on this handle.
#[no_mangle]
pub unsafe extern "C" fn kante_map_error(map: *mut Handle) -> *const c_char {
    let Some(h) = (unsafe { map.as_mut() }) else { return std::ptr::null() };
    h.text = CString::new(h.host.error.replace('\0', " ")).unwrap_or_default();
    h.text.as_ptr()
}
/// # Safety
/// `map` came from `kante_map_new`.
#[no_mangle]
pub unsafe extern "C" fn kante_map_trim(map: *mut Handle) {
    unsafe { with(map, (), |h| h.trim()) }
}
/// # Safety
/// `map` came from `kante_map_new`; `id` can be written.
#[no_mangle]
pub unsafe extern "C" fn kante_map_ask(map: *mut Handle, id: *mut u32, address: *mut *const c_char) -> i32 {
    let Some(h) = (unsafe { map.as_mut() }) else { return 0 };
    let (n, at, what) = match h.host.asks.pop_front() {
        None => return 0,
        Some(Ask::Fetch { id, address }) => {
            h.text = CString::new(address).unwrap_or_default();
            (id, h.text.as_ptr(), 1)
        }
        Some(Ask::Drop { id }) => (id, std::ptr::null(), 2),
    };
    unsafe { (*id, *address) = (n, at) };
    what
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
    unsafe { with(map, (), |h| h.answer(id, answer)) }
}
/// # Safety
/// `map` came from `kante_map_new`.
#[no_mangle]
pub unsafe extern "C" fn kante_map_finger(map: *mut Handle, what: i32, id: i64, x: f64, y: f64, now: f64) {
    unsafe {
        with(map, (), |h| {
            let (at, (camera, touch)) = (DVec2::new(x, y), h.lead());
            match what {
                0 | 4 => touch.down(camera, id, at, now, what == 4),
                1 => touch.moved(camera, id, at, now),
                2 => touch.up(camera, id, now),
                _ => touch.cancel(),
            }
        })
    }
}
/// # Safety
/// `map` came from `kante_map_new`; `covered` is null or has four numbers.
#[no_mangle]
pub unsafe extern "C" fn kante_map_grip(
    map: *mut Handle,
    lon: f64,
    lat: f64,
    how: i32,
    covered: *const [f64; 4],
) -> bool {
    unsafe {
        with(map, false, |h| {
            let Some((foot, _)) = h.spot(mercator(lon, lat)) else { return false };
            let (camera, touch) = h.lead();
            touch.grip(camera, foot, Grip::of(how as u8), edges(covered))
        })
    }
}
/// # Safety
/// `map` came from `kante_map_new`.
#[no_mangle]
pub unsafe extern "C" fn kante_map_wheel(map: *mut Handle, x: f64, y: f64, dx: f64, dy: f64, is_swipe: bool, now: f64) {
    unsafe {
        with(map, (), |h| {
            let (camera, touch) = h.lead();
            touch.wheel(camera, DVec2::new(x, y), DVec2::new(dx, dy), is_swipe, now);
        })
    }
}
/// # Safety
/// `map` came from `kante_map_new`; `x` and `y` can be written.
#[no_mangle]
pub unsafe extern "C" fn kante_map_event(map: *mut Handle, x: *mut f64, y: *mut f64) -> i32 {
    let Some(h) = (unsafe { map.as_mut() }) else { return 0 };
    let event = h.host.events.pop_front();
    let place = |h: &Handle, at| h.host.place(at).map(|p| DVec2::from(crate::camera::lon_lat(p)));
    let (what, at) = match event {
        None => return 0,
        Some(Event::Tap(at)) => (1, at),
        Some(Event::Taken(hand)) => (2, DVec2::new(f64::from(hand_number(hand)), 0.)),
        Some(Event::Tilted(false)) => (3, DVec2::ZERO),
        Some(Event::Tilted(true)) => (4, DVec2::ZERO),
        Some(Event::Starts) => (5, DVec2::ZERO),
        Some(Event::Rests) => (6, DVec2::ZERO),
        Some(Event::Released) => (7, DVec2::ZERO),
        Some(Event::Carried(foot)) => (8, place(h, foot).unwrap_or(DVec2::NAN)),
        Some(Event::Dropped(foot)) => (9, place(h, foot).unwrap_or(DVec2::NAN)),
        Some(Event::PutBack(is_tap)) => (10, DVec2::new(f64::from(u8::from(is_tap)), 0.)),
    };
    unsafe { (*x, *y) = (at.x, at.y) };
    what
}
fn hand_number(hand: Hand) -> u8 {
    match hand {
        Hand::Drags => 0,
        Hand::Zooms => 1,
        Hand::Turns => 2,
        Hand::Tilts => 3,
    }
}

/// # Safety
/// `map` came from `kante_map_new`; `covered` is null or has four numbers.
#[no_mangle]
pub unsafe extern "C" fn kante_map_travel(
    map: *mut Handle,
    view: View,
    covered: *const [f64; 4],
    how: i32,
    seconds: f64,
) -> f64 {
    unsafe {
        with(map, 0., |h| {
            let (camera, touch) = h.lead();
            let how = How::of(how as u8, seconds);
            let mut to = touch.to(camera, view.numbers(), how);
            to.covered = edges(covered).unwrap_or(to.covered);
            touch.travel(camera, to, how).seconds()
        })
    }
}
/// # Safety
/// `map` came from `kante_map_new`; `covered` is null or has four numbers.
#[no_mangle]
pub unsafe extern "C" fn kante_map_follow(
    map: *mut Handle,
    lon: f64,
    lat: f64,
    zoom: f64,
    bearing: f64,
    covered: *const [f64; 4],
    takes: f64,
) {
    unsafe {
        with(map, (), |h| {
            let (camera, touch) = h.lead();
            let is = |v: f64| v.is_finite().then_some(v);
            let covered = edges(covered).unwrap_or(camera.covered);
            let lead = Lead { place: mercator(lon, lat), zoom: is(zoom), bearing: is(bearing), covered };
            touch.follow(camera, lead.place.is_finite().then_some(lead), takes);
        })
    }
}
/// # Safety
/// `map` came from `kante_map_new`; `covered` has four numbers.
#[no_mangle]
pub unsafe extern "C" fn kante_map_cover(map: *mut Handle, covered: *const [f64; 4]) {
    unsafe {
        with(map, (), |h| {
            let (camera, touch) = h.lead();
            if let Some(covered) = edges(covered) {
                touch.cover(camera, covered);
            }
        })
    }
}
/// # Safety
/// `map` came from `kante_map_new`.
#[no_mangle]
pub unsafe extern "C" fn kante_map_choose(map: *mut Handle, lon: f64, lat: f64, is_new: bool) {
    unsafe {
        with(map, (), |h| {
            let (camera, touch) = h.lead();
            touch.choose(camera, Some(mercator(lon, lat)), is_new);
        })
    }
}
/// # Safety
/// `map` came from `kante_map_new`.
#[no_mangle]
pub unsafe extern "C" fn kante_map_see(map: *mut Handle, on: bool) {
    unsafe { with(map, (), |h| h.lead().1.see(on)) }
}
/// # Safety
/// `map` came from `kante_map_new`; `all` has `count` pairs; `apart` and `covered` are null or have four numbers.
#[no_mangle]
pub unsafe extern "C" fn kante_map_fit(
    map: *mut Handle,
    all: *const [f64; 2],
    count: usize,
    apart: *const [f64; 4],
    nearest: f64,
    bearing: f64,
    covered: *const [f64; 4],
    way: i32,
    seconds: f64,
) -> f64 {
    unsafe {
        with(map, 0., |h| {
            let (camera, touch) = h.lead();
            let goal = Goal::Places {
                places: places(all, count).iter().map(|p| mercator(p[0], p[1])).collect(),
                apart: edges(apart).unwrap_or_default(),
                nearest,
                bearing,
            };
            touch.show(camera, goal, edges(covered), How::of(way as u8, seconds)).seconds()
        })
    }
}
/// # Safety
/// `map` came from `kante_map_new`.
#[no_mangle]
pub unsafe extern "C" fn kante_map_pan(map: *mut Handle, dx: f64, dy: f64, takes: f64) {
    unsafe {
        with(map, (), |h| {
            let (camera, touch) = h.lead();
            touch.pan(camera, DVec2::new(dx, dy), takes);
        })
    }
}
/// # Safety
/// `map` came from `kante_map_new`.
#[no_mangle]
pub unsafe extern "C" fn kante_map_zoom(map: *mut Handle, steps: f64, x: f64, y: f64, takes: f64, now: f64) {
    unsafe {
        with(map, (), |h| {
            let (camera, touch) = h.lead();
            let at = Some(DVec2::new(x, y)).filter(|p| p.is_finite()).unwrap_or(camera.centre());
            touch.zoom(camera, steps, at, takes, now);
        })
    }
}
/// # Safety
/// `map` came from `kante_map_new`.
#[no_mangle]
pub unsafe extern "C" fn kante_map_tilt(map: *mut Handle, on: bool) {
    unsafe { with(map, (), |h| h.lead().1.set_tilt(on.then(Tilt::default))) }
}
/// # Safety
/// `map` came from `kante_map_new`.
#[no_mangle]
pub unsafe extern "C" fn kante_map_calm(map: *mut Handle, on: bool) {
    unsafe { with(map, (), |h| h.lead().1.set_calm(on)) }
}

/// # Safety
/// `map` came from `kante_map_new`. Both strings are NUL-terminated UTF-8.
#[no_mangle]
pub unsafe extern "C" fn kante_map_update(map: *mut Handle, channel: *const c_char, json: *const c_char) -> bool {
    unsafe { with(map, false, |h| h.update(text(channel), text(json))) }
}
/// # Safety
/// As for update. Copy the returned string before the next call on this handle.
#[no_mangle]
pub unsafe extern "C" fn kante_map_hit(map: *mut Handle, channel: *const c_char, x: f64, y: f64) -> *const c_char {
    let mut json = None;
    unsafe { with(map, (), |h| json = h.hit(text(channel), DVec2::new(x, y))) };
    let (Some(json), Some(h)) = (json, unsafe { map.as_mut() }) else { return std::ptr::null() };
    h.text = CString::new(json).unwrap_or_default();
    h.text.as_ptr()
}
/// # Safety
/// `map` came from `kante_map_new`; `x` and `y` can be written.
#[no_mangle]
pub unsafe extern "C" fn kante_map_spot(map: *mut Handle, lon: f64, lat: f64, x: *mut f64, y: *mut f64) -> i32 {
    let Some((at, is_hidden)) = (unsafe { with(map, None, |h| h.spot(mercator(lon, lat))) }) else { return 0 };
    unsafe { (*x, *y) = (at.x, at.y) };
    1 + i32::from(is_hidden)
}
/// # Safety
/// `map` came from `kante_map_new`; `lon` and `lat` can be written.
#[no_mangle]
pub unsafe extern "C" fn kante_map_place(map: *mut Handle, x: f64, y: f64, lon: *mut f64, lat: *mut f64) -> bool {
    let Some(p) = (unsafe { with(map, None, |h| h.place(DVec2::new(x, y))) }) else { return false };
    unsafe { [*lon, *lat] = crate::camera::lon_lat(p) };
    true
}

// ---- What a host asks of the camera as it was after a frame, on any thread ----

/// # Safety
/// `now` came from `kante_map_now`; `x` and `y` can be written.
#[no_mangle]
pub unsafe extern "C" fn kante_now_spot(now: *const Now, lon: f64, lat: f64, x: *mut f64, y: *mut f64) -> bool {
    let Some(p) = (unsafe { now.as_ref() }).and_then(|n| n.spot(lon, lat)) else { return false };
    unsafe { (*x, *y) = (p.x, p.y) };
    true
}
/// # Safety
/// `now` came from `kante_map_now`; `lon` and `lat` can be written.
#[no_mangle]
pub unsafe extern "C" fn kante_now_place(now: *const Now, x: f64, y: f64, lon: *mut f64, lat: *mut f64) -> bool {
    let Some(p) = (unsafe { now.as_ref() }).and_then(|n| n.place(DVec2::new(x, y))) else { return false };
    unsafe { [*lon, *lat] = p };
    true
}
/// # Safety
/// As `kante_now_shows`.
#[no_mangle]
pub unsafe extern "C" fn kante_now_misses(
    now: *const Now,
    all: *const [f64; 2],
    count: usize,
    free: *const [f64; 4],
) -> bool {
    unsafe { now.as_ref().is_some_and(|n| n.misses(places(all, count), edges(free).unwrap_or_default())) }
}
/// # Safety
/// `now` came from `kante_map_now`; four numbers can be written to `to`.
#[no_mangle]
pub unsafe extern "C" fn kante_now_bounds(now: *const Now, to: *mut [f64; 4]) {
    unsafe { *to = now.as_ref().map_or([0.; 4], Now::bounds) };
}
/// # Safety
/// `now` came from `kante_map_now`; `all` has `count` pairs, `free` is null or has four numbers.
#[no_mangle]
pub unsafe extern "C" fn kante_now_shows(
    now: *const Now,
    all: *const [f64; 2],
    count: usize,
    free: *const [f64; 4],
) -> bool {
    unsafe { now.as_ref().is_some_and(|n| n.shows(places(all, count), edges(free).unwrap_or_default())) }
}
/// # Safety
/// As `kante_now_shows`; `covered` and `apart` have four numbers.
#[no_mangle]
pub unsafe extern "C" fn kante_now_holds(
    now: *const Now,
    all: *const [f64; 2],
    count: usize,
    covered: *const [f64; 4],
    apart: *const [f64; 4],
    nearest: f64,
) -> bool {
    let holds = |n: &Now| unsafe {
        n.holds(places(all, count), edges(covered).unwrap_or_default(), edges(apart).unwrap_or_default(), nearest)
    };
    unsafe { now.as_ref() }.is_some_and(holds)
}
/// # Safety
/// `now` came from `kante_map_now`.
#[no_mangle]
pub unsafe extern "C" fn kante_now_lies(now: *const Now, zoom: f64) -> f64 {
    unsafe { now.as_ref() }.map_or(0., |n| n.lies(zoom))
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
