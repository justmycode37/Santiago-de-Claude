//! The camera as an app would see it: told what happens, and looked at in every frame.
use super::*;
use crate::camera::lon_lat;
use crate::flight::How;
use crate::touch::{Event, Hand, Tilt, Touch};
use serde_json::{json, Value as Json};

const HOME: Place = [46.95, 7.44];
const FRAME: f64 = 1. / 60.;
const SHEET_LOW: [f64; 4] = [0., 60., 0., 200.];

fn at(east: f64, north: f64) -> Place {
    let zero = mercator(HOME[1], HOME[0]);
    let [lon, lat] = lon_lat(zero + DVec2::new(east, -north) / metres(zero));
    [lat, lon]
}
/// Metres east and north of home.
fn xy(p: DVec2) -> DVec2 {
    let zero = mercator(HOME[1], HOME[0]);
    (p - zero) * metres(zero) * DVec2::new(1., -1.)
}
struct Dice(u64);
impl Dice {
    fn roll(&mut self) -> f64 {
        self.0 = self.0.wrapping_mul(6364136223846793005).wrapping_add(1442695040888963407);
        (self.0 >> 33) as f64 / f64::from(1 << 30) - 1.
    }
}

struct Map {
    t: Touch,
    c: Camera,
    now: f64,
    /// Another frame was asked for by the last one, and how many were.
    moves: bool,
    asked: usize,
}
impl Map {
    fn new() -> Self {
        let size = DVec2::new(400., 800.);
        let middle = mercator(HOME[1], HOME[0]);
        let mut c = Camera { middle, zoom: 15., bearing: 0., pitch: 0., size, covered: SHEET_LOW };
        let mut t = Touch::default();
        t.cover(&mut c, SHEET_LOW);
        t.set_tilt(Some(Tilt::default()));
        let mut map = Self { t, c, now: 0., moves: false, asked: 0 };
        map.frames(2.);
        map.t.events();
        map
    }
    fn tell(&mut self, told: &Json) -> &mut Self {
        assert!(self.t.hear(&self.c, &told.to_string()), "{told}");
        self
    }
    fn frame(&mut self) {
        self.now += FRAME;
        self.moves = self.t.step(&mut self.c, self.now);
        self.asked += usize::from(self.moves);
    }
    fn frames(&mut self, seconds: f64) -> &mut Self {
        (0..(seconds / FRAME).round() as usize).for_each(|_| self.frame());
        self
    }
    /// Points from the top left.
    fn seen(&self, p: Place) -> DVec2 {
        self.c.see(&self.c.clip(), mercator(p[1], p[0])).unwrap().0
    }
    fn follows(&mut self) -> Vec<u8> {
        let of = |e: Event| if let Event::Follows(n) = e { Some(n) } else { None };
        self.t.events().into_iter().filter_map(of).collect()
    }
    /// Two fingers, this much further apart in the end.
    fn pinch(&mut self, by: f64) -> &mut Self {
        self.t.down(&self.c, 1, DVec2::new(150., 400.), self.now, false);
        self.t.down(&self.c, 2, DVec2::new(250., 400.), self.now, false);
        for i in 1..=10 {
            let d = by * f64::from(i) / 20.;
            self.frame();
            self.t.moved(&mut self.c, 1, DVec2::new(150. - d, 400.), self.now);
            self.t.moved(&mut self.c, 2, DVec2::new(250. + d, 400.), self.now);
        }
        self.t.up(&mut self.c, 1, self.now);
        self.t.up(&mut self.c, 2, self.now);
        self
    }
    fn drag(&mut self, turns: bool) -> &mut Self {
        self.t.down(&self.c, 1, DVec2::new(200., 400.), self.now, turns);
        for i in 1..=6 {
            self.frame();
            self.t.moved(&mut self.c, 1, DVec2::new(200. + 15. * f64::from(i), 400.), self.now);
        }
        self.frames(0.2);
        self.t.up(&mut self.c, 1, self.now);
        self
    }
}

fn walks(p: Place, bearing: f64) -> Json {
    json!({"trip": {"here": {"at": p, "bearing": bearing, "fix": 1., "acc": 8., "speed": 1.3}}})
}
fn rides(p: Place, bearing: f64, fix: f64) -> Json {
    json!({"trip": {"here": {"at": p, "ride": true, "bearing": bearing, "fix": fix, "acc": 8., "speed": 25.}}})
}
/// Where a trip's dot belongs on the screen of `Map`.
const DOT: DVec2 = DVec2::new(200., 60. + 540. * DOWN);

// ---- A ride, frame by frame ----

/// 1.2 km straight on, a quarter turn of 350 m radius, and on; 25 m/s, with a stop of 20 s after 1000 m.
fn line(m: f64) -> ([f64; 2], f64) {
    let turn = 350. * PI / 2.;
    match m {
        _ if m < 1200. => ([0., m], 0.),
        _ if m < 1200. + turn => {
            let a = (m - 1200.) / 350.;
            ([350. * (1. - a.cos()), 1200. + 350. * a.sin()], a.to_degrees())
        }
        _ => ([350. + m - 1200. - turn, 1550.], 90.),
    }
}
/// Metres along it, and metres a second, after so many seconds.
fn on(t: f64) -> (f64, f64) {
    let (v, brakes) = (25., 0.8);
    let (slows, way) = (v / brakes, v * v / 2. / brakes);
    let stops = (1000. - way) / v;
    let (stands, goes) = (stops + slows, stops + slows + 20.);
    match t {
        _ if t < stops => (v * t, v),
        _ if t < stands => {
            (1000. - way + v * (t - stops) - brakes * (t - stops).powi(2) / 2., v - brakes * (t - stops))
        }
        _ if t < goes => (1000., 0.),
        _ if t < goes + slows => (1000. + brakes * (t - goes).powi(2) / 2., brakes * (t - goes)),
        _ => (1000. + way + v * (t - goes - slows), v),
    }
}
/// The most a value changes by in a second, and the most that pace does.
fn most(x: impl Iterator<Item = f64>) -> (f64, f64) {
    let x: Vec<_> = x.collect();
    let by = |x: &[f64]| x.windows(2).map(|w| (w[1] - w[0]) / FRAME).collect::<Vec<_>>();
    let top = |x: &[f64]| x.iter().fold(0., |a: f64, b| a.max(b.abs()));
    let v = by(&x);
    (top(&v), top(&by(&v)))
}

/// A fix about once a second, early or late and some metres off, and none for 7 s in a tunnel.
#[test]
fn a_ride_is_one_calm_motion() {
    let (mut m, mut dice, mut off, mut next, mut film) = (Map::new(), Dice(42), [0.; 2], 0., vec![]);
    let start = m.now;
    while m.now - start < 150. {
        let t = m.now - start;
        if t >= next {
            next += 1. + 0.15 * dice.roll();
            off = off.map(|o| o * 0.8 + dice.roll() * 2.);
            let ((way, v), (p, _)) = (on(t), line(on(t).0));
            if !(20. ..27.).contains(&t) {
                let ahead = line(way + (4. * v).clamp(40., 200.)).0;
                let bearing = (ahead[0] - p[0]).atan2(ahead[1] - p[1]).to_degrees();
                let p = at(p[0] + off[0], p[1] + off[1]);
                let spot = json!({"at": p, "ride": true, "bearing": bearing, "fix": t, "acc": 8., "speed": v});
                m.tell(&json!({"trip": {"here": spot}}));
            }
        }
        m.frame();
        let is = line(on(t).0).0;
        film.push((m.c, (xy(m.c.middle) - DVec2::from(is)).length()));
    }
    let calm = |film: &[(Camera, f64)]| {
        let points = film[0].0.world() / metres(film[0].0.middle);
        let (x, y) = (film.iter().map(|f| xy(f.0.middle).x), film.iter().map(|f| xy(f.0.middle).y));
        let (x, y) = (most(x.map(|v| v * points)), most(y.map(|v| v * points)));
        ((x.0.hypot(y.0), x.1.max(y.1)), most(film.iter().map(|f| f.0.bearing)))
    };
    let (place, bearing) = calm(&film[60 * 36..]);
    assert!(place.0 < 14. && place.1 < 20. && bearing.0 < 12. && bearing.1 < 40., "{place:?} {bearing:?}");
    assert!(film[60 * 36..].iter().all(|f| f.1 < 20.), "with them, to a few points of the screen");
    let (place, bearing) = calm(&film[60 * 5..]);
    assert!(place.0 < 30. && place.1 < 70. && bearing.1 < 40., "out of the tunnel softly: {place:?} {bearing:?}");
    assert!(most(film[60 * 5..].iter().map(|f| f.0.zoom)).0 < 1e-3, "nothing asks for another distance");
    assert!((m.c.bearing - 90.).abs() < 3., "through the curve: {}", m.c.bearing);
}

/// Fixes stop coming in a tunnel: it goes on a little, comes to a stand, and goes over when they are back.
#[test]
fn without_fixes_it_comes_to_a_stand() {
    let place = |north| mercator(at(0., north)[1], at(0., north)[0]);
    let (mut g, mut y, mut next) = (Fixes::new(place(0.), 0.), vec![], 0.);
    for k in 1..2400 {
        let t = f64::from(k) * FRAME;
        if t >= next {
            next += 1.;
            if !(12. ..25.).contains(&t) {
                g.note(place(20. * t), t, Some(20.), None);
            }
        }
        y.push(xy(g.place(t)).y);
    }
    let at = |s: f64| y[(s * 60.) as usize];
    assert!((at(11.5) - 230.).abs() < 2. && at(24.) - at(18.) < 1. && at(24.) < 300., "not on and on by itself");
    assert!((at(39.9) - 798.).abs() < 2. && y.windows(2).all(|w| w[1] - w[0] > -0.01), "never back");
}

/// A minute at a stop with a phone in the hand.
#[test]
fn who_stands_is_not_shaken_and_costs_no_frames() {
    let (mut m, mut dice, mut off) = (Map::new(), Dice(42), [0.; 2]);
    let told = |p: Place, t: f64, v: f64| json!({"trip": {"here": {"at": p, "fix": t, "acc": 8., "speed": v}}});
    m.tell(&told(HOME, 0., 0.)).frames(6.);
    let (there, asked) = (m.c.middle, m.asked);
    for t in 1..60 {
        off = off.map(|o| o * 0.8 + dice.roll() * 2.5);
        m.tell(&told(at(off[0], off[1]), f64::from(t), dice.roll().abs() * 0.35)).frames(1.);
        assert!(xy(m.c.middle).distance(xy(there)) < 4.);
    }
    assert!(m.asked - asked < 300, "{} of 3600 frames asked for", m.asked - asked);
    // They are somewhere else after all: it goes there.
    for t in 60..70 {
        m.tell(&told(at(40., 0.), f64::from(t), 0.)).frames(1.);
    }
    assert!(xy(m.c.middle).distance(DVec2::new(40., 0.)) < 8.);
    let none = json!({"trip": {"here": null}});
    m.tell(&none).frames(9.);
    assert!(!m.moves && m.t.is_following(), "where nobody knows it stays as it is");
}

/// The camera looked just before the fix came: that one is not lost, nor that they stand.
#[test]
fn a_fix_right_after_another_is_taken_with_the_next_look() {
    let place = |north| mercator(at(0., north)[1], at(0., north)[0]);
    let mut g = Fixes::new(place(0.), 0.);
    for k in 1..=10 {
        g.note(place(10. * f64::from(k)), f64::from(k), Some(10.), None);
    }
    assert!(!g.note(place(101.), 10.03, Some(0.), None) && g.note(place(101.), 10.25, Some(0.), None));
    for k in 0..600 {
        g.place(10.25 + f64::from(k) / 60.);
    }
    assert!(g.is_still(20.25));
}

// ---- Along with a trip ----

#[test]
fn a_trip_has_them_low_and_the_way_ahead_up() {
    let mut m = Map::new();
    m.tell(&walks(HOME, 90.)).frames(4.);
    assert!(m.seen(HOME).distance(DOT) < 1., "{}", m.seen(HOME));
    assert!((m.c.zoom - WALK).abs() < 0.01 && (m.c.bearing - 90.).abs() < 0.5 && (m.c.pitch - 45.).abs() < 0.1);
    assert_eq!(m.follows(), [4]);
    // The sheet comes up.
    let up = [0., 60., 0., 400.];
    m.t.cover(&mut m.c, up);
    m.frames(2.);
    assert!(m.seen(HOME).distance(DVec2::new(200., 60. + 340. * DOWN)) < 1.);
    // On to a ride: further away, once that is clear.
    m.tell(&rides(HOME, 90., 2.)).frames(1.);
    assert!((m.c.zoom - WALK).abs() < 0.01, "not at once");
    m.frames(5.);
    assert!((m.c.zoom - RIDE).abs() < 0.01);
    // It is over: north is up, and the map is the traveller's.
    m.tell(&json!({"trip": null})).frames(3.);
    assert!(m.c.bearing.abs() < 0.1 && !m.t.is_following() && !m.moves);
    assert_eq!(m.follows(), [0]);
}

/// Who laid the map flat follows a trip on a flat map, and two fingers lay it otherwise on the way.
#[test]
fn a_trip_lies_as_the_map_was_chosen_to() {
    let mut m = Map::new();
    m.t.set_tilt(None);
    m.tell(&walks(HOME, 0.)).frames(4.);
    assert!(m.c.pitch < 0.1);
    m.t.set_tilt(Some(Tilt::default()));
    m.frames(2.);
    assert!((m.c.pitch - 45.).abs() < 0.1 && m.seen(HOME).distance(DOT) < 1. && m.t.is_following());
    // In a station one looks into it is nearer and steeper.
    m.t.along.is_deep = true;
    m.tell(&walks(HOME, 0.)).frames(1.3);
    m.tell(&walks(HOME, 0.)).frames(4.);
    assert!((m.c.zoom - LEVEL).abs() < 0.01 && (m.c.pitch - LEVEL_PITCH).abs() < 0.1, "{:?}", m.c);
}

#[test]
fn a_pinch_stays_and_a_drag_or_a_turn_ends_it() {
    let mut m = Map::new();
    m.tell(&walks(HOME, 0.)).frames(4.).pinch(100.);
    let zoom = m.c.zoom;
    assert!(zoom > WALK + 0.5);
    m.frames(0.1);
    assert!(m.t.due().is_some_and(|d| d > m.now), "it waits a moment");
    m.frames(4.);
    assert!((m.c.zoom - zoom).abs() < 0.02 && m.seen(HOME).distance(DOT) < 1., "{:?}", m.c);
    // …also on the ride, by as much.
    m.tell(&rides(HOME, 0., 2.)).frames(6.);
    assert!((m.c.zoom - (RIDE + zoom - WALK)).abs() < 0.02, "{}", m.c.zoom);
    assert_eq!(m.follows(), [4]);
    for turns in [false, true] {
        m.drag(turns).frames(3.);
        assert_eq!(m.follows(), [6], "it is theirs until they want it back");
        let there = m.c;
        m.tell(&rides(at(30., 0.), 0., 3.)).frames(1.);
        assert!(m.c == there);
        m.tell(&json!("press")).frames(4.);
        assert_eq!(m.follows(), [4]);
        assert!((m.c.zoom - (RIDE + zoom - WALK)).abs() < 0.02 && m.seen(at(30., 0.)).distance(DOT) < 1.);
    }
}

#[test]
fn whatever_else_moves_the_map_ends_it() {
    let mut m = Map::new();
    let to = Camera { middle: mercator(7.5, 46.9), ..m.c };
    for which in 0..3 {
        m.tell(&walks(HOME, 0.)).tell(&json!({"follow": {"who": "trip"}})).frames(4.);
        assert_eq!(m.follows(), [4]);
        match which {
            0 => {
                m.t.travel(&mut m.c, to, How::Suits);
            }
            1 => m.t.pan(&mut m.c, DVec2::new(40., 0.), 0.3),
            _ => {
                m.tell(&json!({"follow": {"who": "nobody"}}));
            }
        }
        assert_eq!(m.follows(), [6]);
        m.frames(6.);
        assert!(!m.moves && !m.t.is_following());
    }
}

/// Before the first position of the trip it shows where that goes on; one of before the start may be of another place.
#[test]
fn it_waits_for_them_where_the_trip_goes_on() {
    let mut m = Map::new();
    let clock = json!({"at": at(50., 0.), "bearing": 90.});
    m.tell(&json!({"trip": {"here": {"at": at(-900., 0.), "old": true}, "clock": clock}})).frames(4.);
    assert!(m.seen(at(50., 0.)).distance(DOT) < 1. && (m.c.bearing - 90.).abs() < 0.5);
    assert_eq!(m.follows(), [5]);
    assert!(m.t.along.traveller().is_none(), "that is not where they are");
    m.tell(&walks(at(-900., 0.), 0.)).frames(5.);
    assert!(m.seen(at(-900., 0.)).distance(DOT) < 2.);
    assert!(xy(m.t.along.traveller().unwrap()).distance(DVec2::new(-900., 0.)) < 1.);
    assert_eq!(m.follows(), [4]);
    // (from here on an old one is as good as it gets)
    m.tell(&json!({"trip": {"here": {"at": at(-900., 0.), "old": true}, "clock": clock}})).frames(5.);
    assert!(m.seen(at(-900., 0.)).distance(DOT) < 2.);
}

/// How near a walk is looked at is chosen once the sheet is at rest, for the next bend to be seen; and again only where clearly more is free.
#[test]
fn the_next_bend_is_seen_from_the_start() {
    let mut m = Map::new();
    let up = [0., 60., 0., 500.];
    m.t.cover(&mut m.c, up);
    let told = json!({"trip": {"here": {"at": HOME, "bearing": 0., "bend": 190., "fix": 1.}}});
    m.tell(&told).frames(0.3);
    m.t.cover(&mut m.c, SHEET_LOW);
    m.tell(&told).frames(5.);
    let near = m.c.zoom;
    let seen = seen_ahead(&m.c, HOME, SHEET_LOW, 540., 45.);
    assert!(seen < 190. && (near - (WALK - (190. / seen).log2())).abs() < 0.02, "{near} {seen}");
    assert!(m.seen(at(0., 190.)).y > 60., "the bend is in sight");
    m.t.cover(&mut m.c, up);
    m.frames(3.);
    m.t.cover(&mut m.c, SHEET_LOW);
    m.frames(3.);
    assert!((m.c.zoom - near).abs() < 1e-3, "up and down again changes nothing");
}

/// A map that is made behind another page begins where they are.
#[test]
fn hidden_from_the_first_it_begins_with_them() {
    let size = DVec2::new(400., 800.);
    let mut c = Camera { middle: mercator(8., 46.), zoom: 10., bearing: 0., pitch: 0., size, covered: SHEET_LOW };
    let mut t = Touch::default();
    t.cover(&mut c, SHEET_LOW);
    t.see(false);
    assert!(t.hear(&c, &json!({"here": {"at": HOME, "acc": 8.}}).to_string()));
    assert!(t.hear(&c, &json!({"follow": {"who": "here"}}).to_string()));
    t.step(&mut c, 1.);
    assert!(xy(c.middle).length() < 0.1 && c.zoom > 15.9, "{} {}", xy(c.middle), c.zoom);
    t.step(&mut c, 1.1);
    let was = c.middle;
    assert!(t.hear(&c, &json!({"here": {"at": at(400., 0.), "acc": 8.}}).to_string()));
    assert!(!t.step(&mut c, 2.) && c.middle == was, "and stays there until it is looked at");
}
#[test]
fn nobody_saw_it_and_it_is_there_at_once() {
    let mut m = Map::new();
    m.tell(&walks(HOME, 0.)).frames(4.);
    m.t.see(false);
    m.now += 60.;
    let was = m.c.middle;
    m.tell(&walks(at(400., 0.), 90.)).frame();
    assert!(!m.moves && m.c.middle == was, "nothing is drawn for who does not look");
    m.t.see(true);
    m.frame();
    m.frame();
    assert!(m.seen(at(400., 0.)).distance(DOT) < 1., "{}", m.seen(at(400., 0.)));
    // Reduce Motion: nothing glides.
    m.t.set_calm(true);
    m.tell(&json!({"trip": {"here": {"at": at(460., 0.), "ride": true, "bearing": 0., "fix": 9., "speed": 0.}}}))
        .frames(1.5);
    assert!(m.seen(at(460., 0.)).distance(DOT) < 1. && (m.c.zoom - RIDE).abs() < 0.01 && m.c.bearing.abs() < 0.1);
}

/// In the vehicle that carries them they are where the map draws that, whatever the fixes say.
#[test]
fn it_goes_with_the_vehicle_they_are_in() {
    let mut m = Map::new();
    m.tell(&walks(HOME, 0.)).frames(4.);
    let mut jolt: f64 = 0.;
    let (mut was, mut pace) = (m.c.middle, DVec2::ZERO);
    for k in 0..360 {
        let p = at(20. + 15. * f64::from(k) * FRAME, 0.);
        m.t.along.drawn = Some(mercator(p[1], p[0]));
        if k % 60 == 0 {
            m.tell(&json!({"trip": {"here": null}}));
        }
        m.frame();
        let now = (m.c.middle - was) * m.c.world();
        jolt = jolt.max((now - pace).length());
        (was, pace) = (m.c.middle, now);
        assert!(k < 240 || m.seen(p).distance(DOT) < 0.5, "{} after {k}", m.seen(p));
    }
    assert!(jolt < 2., "{jolt}");
}

// ---- Along with a vehicle ----

/// 35 m/s: once the camera is with it, it stays with it to a fraction of a point, also as the sheet goes up and where an answer has it 40 m further on.
#[test]
fn a_vehicle_stays_in_the_middle() {
    let mut m = Map::new();
    m.tell(&json!({"follow": {"who": "vehicle", "id": "a", "near": true}}));
    assert_eq!(m.follows(), [3]);
    let mut far = vec![];
    for k in 0..900 {
        let t = f64::from(k) * FRAME;
        let p = at(-150. + 35. * t + if k > 420 { 40. } else { 0. }, 0.);
        m.t.along.drawn = Some(mercator(p[1], p[0]));
        m.frame();
        if k == 660 {
            m.t.cover(&mut m.c, [0., 60., 0., 400.]);
        }
        let middle = m.c.centre();
        far.push(m.seen(p).distance(middle));
    }
    assert!(far[240..420].iter().all(|d| *d < 0.1) && far[422] > 1. && far[600..].iter().all(|d| *d < 0.1));
    assert!((m.c.zoom - NEAR).abs() < 0.01 && (m.c.covered[3] - 400.).abs() < 0.2);
    // A pinch keeps it, and so near it stays.
    m.pinch(-50.).frames(3.);
    assert!(m.c.zoom < NEAR - 0.5 && m.t.is_following() && m.follows().is_empty());
    m.drag(false).frames(2.);
    assert_eq!(m.follows(), [0]);
}

/// As on Android, which moves its vehicles on thirty times a second, and not all that evenly.
#[test]
fn a_vehicle_drawn_in_steps_is_gone_along_with_evenly() {
    let mut m = Map::new();
    m.tell(&json!({"follow":{"who":"vehicle","id":"tram"}}));
    let (mut ways, mut was) = (Vec::new(), m.c.middle);
    for i in 0..600 {
        if i % 5 == 0 || i % 5 == 2 {
            let p = at(15. * f64::from(i) * FRAME, 0.);
            m.t.along.drawn = Some(mercator(p[1], p[0]));
        }
        m.frame();
        ways.push((xy(m.c.middle) - xy(was)).length() / FRAME);
        was = m.c.middle;
    }
    assert!(ways[300..].iter().all(|v| (v - 15.).abs() < 1.), "{:?}", &ways[300..320]);
    // (and comes to rest where it stands)
    m.frames(3.);
    assert!((xy(m.c.middle).x - 15. * 597. * FRAME).abs() < 1., "{}", xy(m.c.middle));
    assert!(!m.moves);
}
#[test]
fn a_vehicle_chosen_on_the_map_is_looked_at_from_as_near_as_the_map_is() {
    let mut m = Map::new();
    let there = mercator(HOME[1] + 0.0005, HOME[0]);
    m.tell(&json!({"follow": {"who": "vehicle", "id": "a"}})).frames(1.);
    assert!(!m.moves && m.c.middle == mercator(HOME[1], HOME[0]), "nobody knows yet where it is");
    // While the map has none such, the app says where it is by its times.
    for k in 0..40 {
        m.tell(&json!({"at": at(5. * f64::from(k) * 0.25, 0.)})).frames(0.25);
    }
    assert!(xy(m.c.middle).distance(DVec2::new(50., 0.)) < 5. && (m.c.zoom - 15.).abs() < 0.01);
    m.t.along.drawn = Some(there);
    m.frames(4.);
    assert!((m.c.middle - there).length() * m.c.world() < 0.5);
    // Gone from the map and from the app's answers, it stays where it is.
    (m.t.along.drawn, m.moves) = (None, false);
    m.tell(&json!({"at": null})).frames(2.);
    assert!((m.c.middle - there).length() * m.c.world() < 0.5 && !m.moves);
    assert_eq!(m.follows(), [3]);
    m.tell(&json!({"follow": {"who": "nobody"}})).frames(2.);
    assert_eq!((m.follows(), m.moves), (vec![0], false));
}

/// Let go of it, the map comes softly to a stand, the way it went.
#[test]
fn it_halts_softly() {
    let mut m = Map::new();
    m.tell(&json!({"follow": {"who": "vehicle", "id": "a"}}));
    let go = |m: &mut Map, k: i32| {
        let p = at(30. * f64::from(k) * FRAME, 0.);
        m.t.along.drawn = Some(mercator(p[1], p[0]));
        m.frame();
    };
    (0..180).for_each(|k| go(&mut m, k));
    m.tell(&json!({"follow": {"who": "nobody"}}));
    let mut x = vec![xy(m.c.middle).x];
    for _ in 0..120 {
        m.frame();
        x.push(xy(m.c.middle).x);
    }
    assert!(x[120] - x[0] > 2. && x[120] - x[0] < 6., "{}", x[120] - x[0]);
    assert!(x.windows(2).all(|w| w[1] >= w[0] - 1e-9) && !m.moves);
}

#[test]
fn from_far_away_it_flies_there() {
    let mut m = Map::new();
    m.tell(&json!({"follow": {"who": "vehicle", "id": "a"}}));
    let p = at(6000., 0.);
    m.t.along.drawn = Some(mercator(p[1], p[0]));
    m.frames(0.6);
    assert!(m.c.zoom < 14.5, "it rises to see where it goes: {}", m.c.zoom);
    m.frames(4.);
    assert!(m.seen(p).distance(m.c.centre()) < 0.5 && (m.c.zoom - 15.).abs() < 0.01);
}

// ---- Along with the traveller ----

#[test]
fn the_button_goes_to_them_and_turns_with_them() {
    let mut m = Map::new();
    m.c.bearing = 30.;
    m.tell(&json!({"here": {"at": at(60., 0.), "acc": 5.}})).tell(&json!({"compass": {"deg": 120., "spread": 10.}}));
    assert!(!m.t.is_following() && m.follows().is_empty());
    m.tell(&json!("press")).frames(3.);
    assert!(m.seen(at(60., 0.)).distance(m.c.centre()) < 0.5 && (m.c.zoom - NEAR).abs() < 0.01);
    assert!((m.c.bearing - 30.).abs() < 0.1, "as it was");
    m.tell(&json!("press")).frames(3.);
    assert!((m.c.bearing - 120.).abs() < 0.5);
    m.tell(&json!({"compass": {"deg": 121.5, "spread": 10.}})).frames(1.);
    assert!((m.c.bearing - 120.).abs() < 0.5, "a hand is never quite still");
    m.tell(&json!("press")).frames(4.);
    assert!(m.c.bearing.abs() < 0.5 && m.t.is_following(), "north is up again: {}", m.c.bearing);
    assert_eq!(m.follows(), [1]);
    m.tell(&json!({"here": {"at": at(64., 0.), "acc": 5.}})).frames(5.);
    assert!(m.seen(at(64., 0.)).distance(m.c.centre()) < 3.);
    // The place is forgotten.
    m.tell(&json!({"here": null})).frames(2.);
    assert_eq!((m.follows(), m.moves), (vec![0], false));
}

#[test]
fn a_wheel_brings_it_nearer_and_a_hand_takes_it() {
    let mut m = Map::new();
    m.tell(&json!({"here": {"at": HOME}})).tell(&json!("press")).frames(2.);
    m.t.wheel(&m.c, DVec2::new(50., 50.), DVec2::new(0., -100.), false, m.now);
    m.frames(3.);
    assert!(m.c.zoom > NEAR + 0.3 && m.seen(HOME).distance(m.c.centre()) < 0.5 && m.t.is_following());
    m.t.zoom(&m.c, 1., m.c.centre(), 0.3, m.now);
    m.frames(3.);
    assert!(m.c.zoom > NEAR + 1.3 && m.t.is_following());
    m.t.events();
    m.drag(false);
    let events = m.t.events();
    assert!(events.contains(&Event::Taken(Hand::Drags)) && events.contains(&Event::Follows(0)));
}

// ---- What it goes by ----

#[test]
fn which_way_is_up() {
    let way = |deg, spread| Some(Facing { deg, spread });
    let k = way(90., 25.);
    assert_eq!((heading(true, k, way(0., 5.)), heading(true, None, way(0., 5.))), (k, None), "a vehicle's way");
    let both = heading(false, k, way(70., 10.)).unwrap();
    assert!(both.deg > 70. && both.deg < 80. && both.spread == 10.);
    assert_eq!(heading(false, k, way(200., 10.)), way(200., 10.), "they look elsewhere");
    assert_eq!((heading(false, k, None), heading(false, None, None)), (k, None));
    assert_eq!(target(false, Some(10.), way(90., 30.)), Some((90., 10.)));
    assert_eq!(target(true, Some(10.), way(90., 30.)), Some((10., 3.)));
    assert_eq!((target(false, Some(10.), None), target(true, None, None)), (Some((10., 5.)), None));
}

#[test]
fn how_near() {
    assert_eq!(
        (ride_zoom(None, 400.), ride_zoom(Some((5000., 3)), 400.), ride_zoom(Some((400., 5)), 400.)),
        (14., 14., 14.)
    );
    assert!(
        (ride_zoom(Some((400., 3)), 400.) - 15.).abs() < 1e-9
            && (ride_zoom(Some((1600., 2)), 400.) - 13.45).abs() < 1e-9
    );
    assert_eq!((walk_zoom(None, 120.), walk_zoom(Some(100.), 120.)), (WALK, WALK), "seen already");
    assert!((walk_zoom(Some(170.), 120.) - (WALK - (170f64 / 120.).log2())).abs() < 1e-9);
    assert_eq!(walk_zoom(Some(390.), 120.), WALK, "too far to be near them as well");
}

/// A compass that is just about sure enough does not turn the map to and fro.
#[test]
fn an_unsure_compass_turns_nothing() {
    let mut m = Map::new();
    m.tell(&json!({"compass": {"deg": 90., "spread": 60.}})).tell(&walks(HOME, 0.)).frames(3.);
    assert!(m.c.bearing.abs() < 0.5);
    for (spread, bearing) in [(45., 0.), (35., 90.), (45., 90.), (55., 0.)] {
        m.tell(&json!({"compass": {"deg": 90., "spread": spread}})).tell(&walks(HOME, 0.)).frames(4.);
        assert!((m.c.bearing - bearing).abs() < 0.5, "{spread}: {}", m.c.bearing);
    }
}
