//! A host as any platform would write one, against the C interface alone: it has no projection, no fit, no flight and no
//! rule for following of its own.
#![cfg(not(target_arch = "wasm32"))]
use kante_map::ffi::*;
use kante_map::Now;
use std::ffi::{CStr, CString};
use std::ptr::{null, null_mut};

fn view(numbers: [f64; 5]) -> View {
    // (a C struct of five numbers)
    unsafe { std::mem::transmute(numbers) }
}
fn there(now: &Now) -> [f64; 5] {
    [now.lon, now.lat, now.zoom, now.bearing, now.pitch]
}

struct Host {
    map: *mut Handle,
    now: f64,
    /// Moves begun and ended, and how often what it follows was another.
    seen: [u32; 3],
}
impl Host {
    fn new() -> Self {
        let style = CString::new(r#"{"version": 8, "sources": {}, "layers": []}"#).unwrap();
        let at = view([7.44, 46.95, 15., 0., 0.]);
        Self { map: unsafe { kante_map_new(null_mut(), 390., 844., 3., style.as_ptr(), at) }, now: 0., seen: [0; 3] }
    }
    fn frame(&mut self) -> bool {
        self.now += 1. / 60.;
        let goes_on = unsafe { kante_map_frame(self.map, self.now) };
        let (mut x, mut y) = (0., 0.);
        loop {
            match unsafe { kante_map_event(self.map, &mut x, &mut y) } {
                0 => return goes_on,
                5 => self.seen[0] += 1,
                6 => self.seen[1] += 1,
                7 => self.seen[2] += 1,
                _ => {}
            }
        }
    }
    /// Frames as they are needed. - Returns: how it lies then
    fn rest(&mut self) -> Now {
        loop {
            while self.frame() {
                assert!(self.now < 100., "frames without end");
            }
            let now = self.at();
            if now.due == 0. {
                return now;
            }
            self.now = now.due;
        }
    }
    fn along(&self, told: &CStr) {
        assert!(unsafe { kante_map_update(self.map, c"along".as_ptr(), told.as_ptr()) });
    }
    fn at(&self) -> Now {
        unsafe { kante_map_now(self.map) }
    }
}
impl Drop for Host {
    fn drop(&mut self) {
        unsafe { kante_map_free(self.map) };
    }
}

#[test]
fn it_fits_flies_and_asks_where_things_are() {
    let mut h = Host::new();
    unsafe { kante_map_tilt(h.map, true) };
    let near = h.rest();
    assert_eq!((near.state, near.pitch), (0., 45.));
    let places = [[7.44, 46.95], [8.54, 47.38]];
    let (free, covered) = ([24., 100., 24., 330.], [0., 0., 0., 300.]);
    let apart = [24., 100., 24., 30.];
    unsafe {
        assert!(!kante_now_shows(&near, places.as_ptr(), 2, &free));
        assert!(!kante_now_holds(&near, places.as_ptr(), 2, &covered, &apart, 16.));
        let takes = kante_map_fit(h.map, places.as_ptr(), 2, &apart, 16., 0., &covered, 3, 0.);
        assert_eq!(takes, -1., "so far it does not fly");
    }
    let far = h.rest();
    assert!(far.pitch < 1. && far.zoom < 10., "{far:?}");
    assert!(unsafe { kante_now_shows(&far, places.as_ptr(), 2, &free.map(|e| e - 1.)) });
    let back = [7.44, 46.95, 15., 30., 45.];
    assert!(unsafe { kante_map_travel(h.map, view(back), &covered, 2, 3.) } > 1.);
    let now = h.rest();
    assert!(there(&now).iter().zip(back).all(|(a, b)| (a - b).abs() < 1e-6), "{now:?}");
    let (mut x, mut y, mut lon, mut lat) = (0., 0., 0., 0.);
    unsafe {
        assert_eq!(kante_map_spot(h.map, 7.44, 46.95, &mut x, &mut y), 1);
        assert!((x - 195.).abs() < 1e-6 && (y - 272.).abs() < 1e-6, "in the middle of what is free: {x} {y}");
        assert!(kante_now_place(&now, x, y, &mut lon, &mut lat));
        assert!((lon - 7.44).abs() < 1e-6 && kante_map_place(h.map, x, y, &mut lon, &mut lat));
        let mut all = [0.; 4];
        kante_now_bounds(&now, &mut all);
        assert!(all[0] < 7.44 && all[2] > 7.44 && all[1] < 46.95 && all[3] > 46.95);
        assert_eq!((kante_now_lies(&now, 8.), kante_now_lies(&now, 16.)), (0., 45.));
    }
    assert_eq!(h.seen, [3, 3, 0], "tilted, there, back");
}

#[test]
fn it_goes_along_until_a_hand_takes_the_map() {
    let mut h = Host::new();
    let covered = [0., 60., 0., 200.];
    unsafe { kante_map_cover(h.map, &covered) };
    h.along(cr#"{"here": {"at": [46.95, 7.45]}}"#);
    h.along(cr#""press""#);
    let now = h.rest();
    assert!((now.lon - 7.45).abs() < 1e-6 && now.flags == 4. && now.bottom == 200.);
    // A notch of the wheel is nearer, and it goes on.
    unsafe { kante_map_wheel(h.map, 50., 50., 0., -100., false, h.now) };
    h.frame();
    assert!(h.at().due > h.now, "it says when it goes back");
    let now = h.rest();
    assert!((now.lon - 7.45).abs() < 1e-6 && now.zoom > 16.2 && now.flags == 4., "{now:?}");
    for (what, x) in [(0, 100.), (1, 120.), (1, 160.), (2, 160.)] {
        unsafe { kante_map_finger(h.map, what, 1, x, 400., h.now) };
        h.now += 0.1;
    }
    let now = h.rest();
    assert!(now.flags == 0. && now.lon < 7.45 && h.seen[2] == 2, "it follows them, and no more");
    // Turned to the north, whatever else it does.
    let nan = f64::NAN;
    unsafe { kante_map_travel(h.map, view([nan, nan, nan, 90., nan]), null(), 1, 0.2) };
    let now = Now { bearing: 90., ..now };
    assert!(there(&h.rest()).iter().zip(there(&now)).all(|(a, b)| (a - b).abs() < 1e-6));
    // The sheet is gone, and nothing moves.
    unsafe { kante_map_cover(h.map, &[0.; 4]) };
    let free = h.rest();
    let (mut a, mut b) = ([0.; 2], [0.; 2]);
    unsafe {
        kante_now_spot(&now, 7.45, 46.95, &mut a[0], &mut a[1]);
        kante_now_spot(&free, 7.45, 46.95, &mut b[0], &mut b[1]);
    }
    assert!(free.bottom == 0. && (a[0] - b[0]).abs() + (a[1] - b[1]).abs() < 1e-6);
    // Less motion, from now on.
    unsafe {
        kante_map_calm(h.map, true);
        kante_map_pan(h.map, 100., 0., 1.);
    }
    assert!(!h.frame() && h.at().lat != free.lat);
}

#[test]
fn a_text_that_is_no_style_is_said_and_the_map_lives() {
    let mut h = Host::new();
    let style = CString::new("{").unwrap();
    assert!(!unsafe { kante_map_style(h.map, style.as_ptr()) });
    let why = unsafe { std::ffi::CStr::from_ptr(kante_map_error(h.map)) };
    assert!(why.to_str().unwrap().starts_with("the style cannot be read"));
    assert_eq!(h.rest().state, 0.);
    // Without a map nothing happens.
    assert_eq!(unsafe { kante_map_now(null_mut()) }, Now::default());
}

/// What a host does before there is anything to draw on: it says what covers the map before the map has a size, and asks
/// where its own signs have room.
#[test]
fn before_it_is_shown_the_middle_is_known_and_where_signs_go() {
    let h = Host::new();
    let (mut x, mut y) = (0., 0.);
    let (channel, signs) = (
        CString::new("signs").unwrap(),
        CString::new(
            r#"{"signs": [
            {"id": "a", "at": [7.44, 46.95], "icon": [-9, -9, 9, 9], "names": [[11, -8, 60, 8]], "order": 1, "gives": true},
            {"id": "b", "at": [7.44, 46.95], "icon": [-9, -9, 9, 9], "names": [], "order": 2, "gives": true}], "boxes": []}"#,
        )
        .unwrap(),
    );
    unsafe {
        kante_map_resize(h.map, 1., 1., 3.);
        kante_map_cover(h.map, &[0., 60., 0., 300.]);
        kante_map_resize(h.map, 400., 800., 3.);
        assert_eq!(kante_map_spot(h.map, 7.44, 46.95, &mut x, &mut y), 1);
        assert!((x - 200.).abs() < 1e-6 && (y - 280.).abs() < 1e-6, "{x} {y}");
        assert!(kante_map_hit(h.map, channel.as_ptr(), 0., 0.).is_null(), "it knows of none");
        assert!(kante_map_update(h.map, channel.as_ptr(), signs.as_ptr()));
        let said = CStr::from_ptr(kante_map_hit(h.map, channel.as_ptr(), 0., 0.));
        assert_eq!(said.to_str(), Ok("[0,-2]"));
    }
}
