use super::*;
use crate::camera::Camera;
use serde_json::{json, Value};

fn camera(zoom: f64, bearing: f64, pitch: f64) -> Camera {
    Camera { middle: mercator(7.908, 46.596), zoom, bearing, pitch, size: DVec2::new(390., 844.), covered: [0.; 4] }
}
/// A round sign so many metres east and south of the village street in Lauterbrunnen.
fn round(id: &str, [east, south]: [f64; 2], order: f64) -> Value {
    let at = [7.908 + east / (111_320. * 46.596_f64.to_radians().cos()), 46.596 - south / 111_200.];
    json!({"id": id, "at": at, "icon": [-11, -11, 11, 11], "names": [], "order": order, "gives": true})
}
fn with(mut sign: Value, more: &Value) -> Value {
    sign.as_object_mut().unwrap().extend(more.as_object().unwrap().clone());
    sign
}
/// One whose name goes beside it or else below it.
fn named(id: &str, x: f64, order: f64) -> Value {
    let c = camera(15., 0., 0.);
    let [lon, lat] = crate::camera::lon_lat(c.place(c.centre() + DVec2::X * x).unwrap());
    json!({"id": id, "at": [lon, lat], "icon": [-5, -5, 5, 5], "names": [[8, -5, 38, 5], [-15, 12, 15, 22]], "order": order})
}
fn lay(s: &mut HostSigns, c: &Camera, signs: &[Value], boxes: &[[f64; 4]]) -> Vec<i32> {
    assert!(s.update(&json!({"signs": signs, "boxes": boxes}).to_string()));
    serde_json::from_str(&s.lay(&Eye::new(c, None))).unwrap()
}
/// Which are there.
fn ids(s: &mut HostSigns, c: &Camera, signs: &[Value], boxes: &[[f64; 4]]) -> String {
    let out = lay(s, c, signs, boxes);
    let there = signs.iter().zip(out).filter(|(_, n)| *n != GONE).map(|(s, _)| s["id"].as_str().unwrap());
    there.collect::<Vec<_>>().join(" ")
}

#[test]
fn the_more_important_stays_and_the_other_comes_nearer() {
    // (50 m: 15 points at zoom 14, 30 at 15)
    let street = [round("bar", [0., 0.], 5.), round("bike", [0., 50.], 0.), round("cafe", [0., 200.], 4.)];
    let at = |zoom| ids(&mut HostSigns::default(), &camera(zoom, 0., 0.), &street, &[]);
    assert_eq!((&*at(14.), &*at(15.)), ("bike cafe", "bar bike cafe"));
}

#[test]
fn touching_is_allowed_lying_on_each_other_is_not() {
    let c = camera(14., 0., 0.);
    let metre = c.see(&c.clip(), mercator(7.908, 46.596 - 1000. / 111_200.)).unwrap().0.y - c.centre().y;
    let two = |points: f64| {
        let south = points / metre * 1000.;
        lay(&mut HostSigns::default(), &c, &[round("a", [0.; 2], 0.), round("b", [0., south], 0.)], &[])
    };
    assert_eq!((two(22.), two(20.5)), (vec![BARE; 2], vec![BARE; 2]));
    assert_eq!((two(20.), two(0.)), (vec![BARE, GONE], vec![BARE, GONE]));
}

#[test]
fn one_that_is_seen_is_not_sent_away() {
    let (bar, bike) = (round("bar", [0.; 2], 5.), round("bike", [0., 50.], 0.));
    let c = camera(14., 0., 0.);
    let mut s = HostSigns::default();
    assert_eq!(ids(&mut s, &c, std::slice::from_ref(&bar), &[]), "bar");
    assert_eq!(ids(&mut s, &c, &[bar.clone(), bike.clone()], &[]), "bar", "something more important comes into view");
    assert_eq!(ids(&mut s, &camera(15., 0., 0.), &[bar.clone(), bike.clone()], &[]), "bar bike");
    assert_eq!(ids(&mut s, &c, &[bar.clone(), bike.clone()], &[]), "bike", "both were there, further in");
    let open = with(bar, &json!({"always": true}));
    assert_eq!(ids(&mut s, &c, &[open, bike], &[]), "bar", "the open one always");
}

/// Who the map is from is not covered, and what would lie there leaves its room to the others.
#[test]
fn what_is_taken_on_the_screen_stays_free() {
    let c = camera(14., 0., 0.);
    let at = |y: f64, always: bool| {
        let words = [180., c.centre().y + y, 210., c.centre().y + y + 14.];
        let bike = with(round("bike", [0.; 2], 0.), &json!({ "always": always }));
        ids(&mut HostSigns::default(), &c, &[bike, round("bar", [0., -50.], 5.)], &[words])
    };
    assert_eq!(at(20., false), "bike", "it stands above the words");
    assert_eq!(at(5., false), "bar", "it would touch them");
    assert_eq!(at(-7., false), "", "both would");
    assert_eq!(at(-7., true), "bike", "the open one always");
}

fn village(n: u32) -> Vec<Value> {
    let place = |i: u32| [f64::from(i * 7919 % 600) - 300., f64::from(i * 104_729 % 900) - 450.];
    (0..n).map(|i| round(&format!("s{i}"), place(i), f64::from(i % 5))).collect()
}

/// It does not matter in which order they are told, and what was chosen once is chosen again.
#[test]
fn the_same_signs_each_time() {
    let (c, many) = (camera(14., 0., 0.), village(120));
    let mut s = HostSigns::default();
    let sorted = |text: String| {
        let mut all: Vec<_> = text.split(' ').map(String::from).collect();
        all.sort();
        all
    };
    let first = sorted(ids(&mut s, &c, &many, &[]));
    assert!(first.len() > 20 && first.len() < 110, "{}", first.len());
    assert_eq!(sorted(ids(&mut s, &c, &many, &[])), first);
    let back: Vec<_> = many.iter().rev().cloned().collect();
    assert_eq!(sorted(ids(&mut HostSigns::default(), &c, &back, &[])), first);
}

#[test]
fn a_tilted_map_has_less_room_behind() {
    let pair = |to: [f64; 2], bearing: f64, pitch: f64| {
        let two = [round("a", [0.; 2], 0.), round("b", to, 1.)];
        ids(&mut HostSigns::default(), &camera(14., bearing, pitch), &two, &[]).split(' ').count()
    };
    let (beside, behind) = ([90., 0.], [0., -90.]);
    assert_eq!((pair(beside, 0., 0.), pair(behind, 0., 0.)), (2, 2));
    assert_eq!((pair(beside, 0., 60.), pair(behind, 0., 60.)), (2, 1));
    assert_eq!((pair(beside, 90., 60.), pair(behind, 90., 60.)), (1, 2), "the map is turned");
}

#[test]
fn the_important_name_first_then_the_other_side_then_none() {
    let c = camera(15., 0., 0.);
    let lay = |signs: &[Value], boxes: &[[f64; 4]]| lay(&mut HostSigns::default(), &c, signs, boxes);
    assert_eq!(lay(&[named("a", 30., 2.), named("b", 0., 1.)], &[]), [0, 1], "beside it stands the other's icon");
    assert_eq!(lay(&[named("a", 0., 1.), named("b", 20., 2.), named("c", 40., 3.)], &[]), [1, BARE, 0]);
    // What is the app's own over the map.
    let at = c.centre();
    assert_eq!(lay(&[named("a", 0., 1.)], &[[at.x + 10., at.y - 6., at.x + 50., at.y + 6.]]), [1]);
    let all = [[at.x - 60., at.y - 60., at.x + 60., at.y + 60.]];
    assert_eq!(lay(&[named("a", 0., 1.)], &all), [BARE]);
    assert_eq!(lay(&[with(named("a", 0., 1.), &json!({"always": true}))], &all), [0], "the open one always");
    // Off the screen nobody reads it.
    assert_eq!(lay(&[named("a", 900., 1.)], &[]), [BARE]);
}

#[test]
fn a_name_does_not_hop() {
    let c = camera(15., 0., 0.);
    let (a, beside) = (named("a", 0., 1.), named("b", 30., 2.));
    let mut s = HostSigns::default();
    assert_eq!(lay(&mut s, &c, &[a.clone(), beside], &[]), [1, 0]);
    assert_eq!(lay(&mut s, &c, std::slice::from_ref(&a), &[]), [1], "both sides are free, and it stays");
    let below = [[c.centre().x - 20., c.centre().y + 10., c.centre().x + 20., c.centre().y + 30.]];
    assert_eq!(lay(&mut s, &c, &[a], &below), [0], "that side is taken");
}

/// The map's own names stay out of the way of what stands still, and move with it until it is laid out anew.
#[test]
fn what_has_a_name_keeps_its_room_on_the_map() {
    let c = camera(15., 0., 0.);
    let mut s = HostSigns::default();
    let train = with(named("train", 100., 2.), &json!({"moves": true}));
    lay(&mut s, &c, &[named("a", 0., 1.), train], &[]);
    let seen = |s: &HostSigns, c: &Camera| s.seen(&Eye::new(c, None)).map(|r| r.0).collect::<Vec<_>>();
    let [is] = seen(&s, &c)[..] else { panic!("one of them") };
    let at = c.centre();
    for (is, is_to) in is.iter().zip([at.x - 5., at.y - 5., at.x + 38., at.y + 5.]) {
        assert!((is - is_to).abs() < 0.01, "{is} {is_to}");
    }
    let east = Camera { middle: c.place(at + DVec2::X * 50.).unwrap(), ..c };
    assert!((seen(&s, &east)[0][0] - (is[0] - 50.)).abs() < 0.01);
    assert!(!s.update("{"), "what cannot be read changes nothing");
    assert_eq!(seen(&s, &c).len(), 1);
    lay(&mut s, &c, &[], &[]);
    assert!(seen(&s, &c).is_empty());
}

#[test]
fn many_names_never_meet() {
    let c = camera(15., 0., 0.);
    let x = |i: u32| f64::from(i * 37 % 390) - 195.;
    let many: Vec<_> = (0..60).map(|i| named(&format!("n{i}"), x(i), f64::from(i))).collect();
    let out = lay(&mut HostSigns::default(), &c, &many, &[]);
    let sides = [[8., -5., 38., 5.], [-15., 12., 15., 22.]];
    let names =
        (0..).zip(&out).filter_map(|(i, n)| Some(Rect(*sides.get(usize::try_from(*n).ok()?)?).at(DVec2::X * x(i))));
    let names: Vec<_> = names.collect();
    assert!(out[0] >= 0 && names.len() > 5, "{names:?}");
    for (i, a) in names.iter().enumerate() {
        assert!(names[..i].iter().all(|b| !a.meets(*b)), "{i}: {names:?}");
    }
}
