use super::*;
use crate::houses::tests::{Town, STYLE};
use serde_json::{json, Value};

mod golden;
mod solid;

pub(super) struct Picture {
    camera: Camera,
    pub now: f64,
    triangles: Vec<Ink>,
    areas: Vec<[Vec2; 3]>,
    words: Vec<String>,
    taken: Vec<Rect>,
    /// Metres of the land, everywhere; and whether a hill stands before it.
    land: Option<f64>,
    hill: bool,
    names: Vec<Rect>,
}
impl Picture {
    pub fn new(zoom: f64) -> Self {
        let camera = Camera {
            middle: mercator(7.45, 46.95),
            zoom,
            bearing: 0.,
            pitch: 0.,
            size: DVec2::new(640., 480.),
            covered: [0.; 4],
        };
        Self {
            camera,
            now: 0.,
            triangles: vec![],
            areas: vec![],
            words: vec![],
            taken: vec![],
            land: None,
            hill: false,
            names: vec![],
        }
    }
}
impl Canvas for Picture {
    fn dark(&self) -> bool {
        false
    }
    fn measure(&mut self, text: &str, size: f32) -> [f32; 2] {
        [text.chars().count() as f32 * size * 0.6, size]
    }
    fn text(&mut self, _: Vec2, text: &str, _: f32, _: Ink, _: Ink, _: f32) {
        self.words.push(text.into())
    }
    fn reserve(&mut self, r: Rect) {
        self.taken.push(r)
    }
    fn tri(&mut self, p: [Vec2; 3], ink: Ink) {
        assert!(p.iter().all(|v| v.is_finite()));
        self.triangles.push(ink);
        self.areas.push(p)
    }
    fn names(&self) -> Vec<Rect> {
        self.names.clone()
    }
}
/// Where that is: the same everywhere.
struct Here(Camera, Option<f64>, bool);
impl Sight for Here {
    fn camera(&self) -> Camera {
        self.0
    }
    fn height(&self, _: Place) -> Option<f64> {
        self.1
    }
    fn is_hidden(&self, _: Place) -> bool {
        self.2
    }
}
impl Vehicles {
    /// A frame without the bodies. - Returns: whether another is needed.
    fn frame(&mut self, pic: &mut Picture) -> bool {
        let here = Here(pic.camera, pic.land, pic.hill);
        self.settle(&here, pic.now) | self.paint(&here, pic)
    }
}

fn train(id: &str) -> Value {
    json!({"id":id,"at":[46.95,7.45],"colors":[123,456,789,111],"mode":1,"live":true,"label":"IC 1","headsign":"Zürich Flughafen",
        "make":{"parts":[21.,21.,21.],"gap":0.5,"width":2.9,"cabs":2,"doors":[3.,16.]},
        "cars":[[[46.95,7.44958],[46.95,7.44986]],[[46.95,7.44986],[46.95,7.45014]],[[46.95,7.45014],[46.95,7.45042]]]})
}

#[test]
fn camera_and_selection_use_the_current_picture() {
    let mut layer = Vehicles::default();
    let mut pic = Picture::new(18.);
    assert!(layer.update(&json!({"rows":[train("a")]}).to_string()));
    assert!(!layer.frame(&mut pic));
    assert!(pic.triangles.len() > 50);
    assert_eq!(pic.words, ["IC 1", "→ Zürich Flughafen"]);
    let p = pic.camera.centre();
    assert!(layer.hit(p).is_some());
    assert!(layer.hit(center(pic.taken[0]).as_dvec2()).is_some());
    assert!(layer.hit(center(pic.taken[1]).as_dvec2()).is_some());
    let t: Value = serde_json::from_str(&layer.hit(DVec2::NEG_ONE).unwrap()).unwrap();
    assert_eq!(t[0]["id"], "a");
    assert!(!layer.update("invalid"));
    pic.camera.middle = mercator(7.55, 46.95);
    layer.frame(&mut pic);
    assert!(layer.hit(p).is_none());
    pic.camera.middle = mercator(7.45, 46.95);
    pic.camera.bearing = 33.;
    pic.camera.pitch = 56.;
    layer.frame(&mut pic);
    assert!(layer.hit(p).is_some());
    assert!(layer.update("{}"));
    assert!(layer.hit(p).is_none());
    assert!(layer.history.is_empty());
}

#[test]
fn open_badge_wins_and_a_long_train_has_other_places() {
    let mut layer = Vehicles::default();
    let mut pic = Picture::new(18.6);
    assert!(layer.update(&json!({"rows":[train("b"),train("a")],"open":"b"}).to_string()));
    layer.frame(&mut pic);
    let a = layer.targets[0].badge.unwrap();
    let b = layer.targets[1].badge.unwrap();
    assert!(!overlap(a, b));
    assert_eq!(center(a).x, 320.);
    assert!(layer.targets[0].sign.is_some());
    assert!(layer.targets[1].sign.is_none());
    let hits: Value = serde_json::from_str(&layer.hit(pic.camera.centre()).unwrap()).unwrap();
    assert_eq!(hits[0]["id"], "b");
    // Shorter than its badge neither has another place: the one that is open stays, the other goes softly.
    let short = |id: &str| {
        let mut t = train(id);
        t["cars"] = json!([]);
        t
    };
    assert!(layer.update(&json!({"rows":[short("b"),short("a")],"open":"b"}).to_string()));
    pic.now += 0.1;
    assert!(layer.frame(&mut pic));
    pic.now += 0.11;
    assert!(!layer.frame(&mut pic));
    assert!(layer.targets[0].badge.is_some());
    assert!(layer.targets[1].badge.is_none());
}

#[test]
fn hidden_and_cut_coaches_have_no_hits_and_tunnel_fades_settle() {
    let mut layer = Vehicles::default();
    let mut pic = Picture::new(19.);
    let mut t = train("a");
    t["seen"] = json!([1, 3]);
    t["hidden"] = json!([false, false, true]);
    assert!(layer.update(&json!({"rows":[t]}).to_string()));
    layer.frame(&mut pic);
    assert!(layer.hit(DVec2::new(150., 240.)).is_none());
    assert!(layer.hit(DVec2::new(490., 240.)).is_none());
    t["tunnel"] = json!([false, true, false]);
    assert!(layer.update(&json!({"rows":[t]}).to_string()));
    pic.now += 0.1;
    assert!(layer.frame(&mut pic));
    for _ in 0..4 {
        pic.now += 0.1;
        layer.frame(&mut pic);
    }
    assert!(!layer.frame(&mut pic));
    assert_eq!(layer.history["a"].tunnel[1], 1.);
    t["hidden"] = json!([true, true, true]);
    assert!(layer.update(&json!({"rows":[t]}).to_string()));
    pic.now += 0.1;
    assert!(layer.frame(&mut pic));
    assert_eq!(layer.targets.len(), 1);
    for _ in 0..4 {
        pic.now += 0.1;
        layer.frame(&mut pic);
    }
    assert!(layer.targets.is_empty() && !layer.frame(&mut pic));
}

#[test]
fn from_far_all_are_seen_and_the_followed_one_says_which_it_is() {
    let mut layer = Vehicles::default();
    let mut pic = Picture::new(14.);
    let (mut a, mut b) = (train("a"), train("b"));
    a["cars"] = json!([]);
    b["cars"] = json!([]);
    pic.names.push([250., 200., 390., 280.]);
    assert!(layer.update(&json!({"rows":[a, b]}).to_string()));
    layer.frame(&mut pic);
    assert_eq!(layer.targets.len(), 2);
    assert!(pic.words.is_empty());
    pic.camera.zoom = 12.;
    assert!(layer.update(&json!({"rows":[a],"focus":"a","carried":"a"}).to_string()));
    layer.frame(&mut pic);
    assert!(layer.targets[0].badge.unwrap()[3] < 240.);
    assert_eq!(pic.words, ["IC 1"]);
}

/// The traveller's dot sits further ahead or behind in it: the badge stands over the dot, and never on it.
#[test]
fn the_badge_of_your_own_goes_with_your_seat() {
    let mut layer = Vehicles::default();
    let mut pic = Picture::new(18.);
    for (lon, x) in [(7.4497, 320. - 111.8), (7.45, 320.), (7.4503, 320. + 111.8)] {
        assert!(layer.update(&json!({"rows":[train("a")],"focus":"a","carried":"a","seat":[46.95, lon]}).to_string()));
        layer.frame(&mut pic);
        let badge = layer.targets[0].badge.unwrap();
        assert!((center(badge).x - x).abs() < 1., "{badge:?}");
        assert!(badge[3] < 240. - 11. && badge[3] > 240. - 20., "{badge:?}");
    }
}

#[test]
fn badges_leave_station_names_free() {
    let mut layer = Vehicles::default();
    let mut pic = Picture::new(18.);
    let name = [300., 200., 340., 240.];
    pic.names.push(name);
    assert!(layer.update(&json!({"rows":[train("a")]}).to_string()));
    layer.frame(&mut pic);
    assert!(!overlap(layer.targets[0].badge.unwrap(), name));
}

#[test]
fn land_before_one_takes_it_away_softly_but_not_the_one_that_is_open() {
    let mut layer = Vehicles::default();
    let mut pic = Picture::new(18.);
    let mut t = train("a");
    assert!(layer.update(&json!({"rows":[t]}).to_string()));
    layer.frame(&mut pic);
    t["behind"] = json!(true);
    assert!(layer.update(&json!({"rows":[t]}).to_string()));
    pic.now = 0.1;
    assert!(layer.frame(&mut pic));
    assert_eq!(layer.targets.len(), 1);
    for _ in 0..3 {
        pic.now += 0.1;
        layer.frame(&mut pic);
    }
    assert!(!layer.frame(&mut pic));
    assert!(layer.targets.is_empty());
    assert!(layer.update(&json!({"rows":[t],"open":"a"}).to_string()));
    pic.now += 0.1;
    layer.frame(&mut pic);
    assert_eq!(layer.targets.len(), 1);
}

#[test]
fn it_stands_on_the_land_unless_its_height_is_known_and_a_hill_hides_it() {
    let mut layer = Vehicles::default();
    let mut pic = Picture::new(18.);
    (pic.camera.pitch, pic.land) = (60., Some(20.));
    let mut t = train("a");
    let mut top = |t: &Value, pic: &mut Picture| {
        assert!(layer.update(&json!({"rows":[t]}).to_string()));
        pic.now += 1.;
        for _ in 0..20 {
            pic.now += 0.1;
            layer.frame(pic);
        }
        layer.targets.first().map(|t| t.bounds[3])
    };
    let on_land = top(&t, &mut pic).unwrap();
    t["z"] = json!(0);
    assert!(top(&t, &mut pic).unwrap() > on_land + 10.);
    t["heights"] = json!([[20, 20], [20, 20], [20, 20]]);
    assert!((top(&t, &mut pic).unwrap() - on_land).abs() < 0.01);
    pic.hill = true;
    assert!(top(&t, &mut pic).is_some());
    t = train("a");
    assert!(top(&t, &mut pic).is_none());
}

#[test]
fn a_badge_stands_out_from_the_map() {
    let rim = |bg: u32, fg: u32, live: bool, strong: bool| {
        let mut layer = Vehicles::default();
        let mut pic = Picture::new(14.);
        let mut t = train("a");
        t["cars"] = json!([]);
        t["live"] = json!(live);
        t["colors"] = json!([bg, fg, bg, bg]);
        assert!(layer.update(&json!({"rows":[t],"strong":strong}).to_string()));
        layer.frame(&mut pic);
        let [r, g, b, _] = pic.triangles[0];
        u32::from_be_bytes([0, r, g, b])
    };
    // Paper round a red one, and round a white one the colour of its text.
    assert_eq!(rim(0xeb0000, 0xffffff, true, false), 0xffffff);
    assert_eq!(rim(0xffffff, 0x14161a, true, false), 0x14161a);
    // Without live data it is an outline, which more contrast makes darker.
    assert_eq!(rim(0xffcc00, 0x14161a, false, false), 0xffcc00);
    for live in [true, false] {
        assert!(kante_line::contrast(rim(0xffcc00, 0x14161a, live, true), 0xffffff) >= 3.);
    }
}

/// Over a bridge in Zug and on the street under it, in the tunnel between two stations of Zürich, and on the rope to the Säntis.
#[test]
fn it_is_on_the_deck_the_street_the_floor_of_the_tunnel_or_the_rope() {
    let bridge = mercator(8.51651, 47.17995);
    let Some(mut town) = Town::over(bridge, 418, STYLE, |_| None) else { return };
    let mut stands = |middle: DVec2, toward: DVec2, mode: i32| {
        town.map.camera.middle = middle;
        town.rest();
        let to = toward.normalize() * DVec2::new(1., -1.) * 10. / (40_075_017. * lon_lat(middle)[1].to_radians().cos());
        let place = |p: DVec2| [lon_lat(p)[1], lon_lat(p)[0]];
        let row = json!({"id":"a","at":place(middle),"colors":[1,2,3,4],"mode":mode,"live":true,"label":"1","headsign":"",
            "make":{"parts":[20.],"gap":0.5,"width":2.9,"cabs":2,"doors":[],"arm":6.4,"hangs":mode == 7},"cars":[[place(middle - to), place(middle + to)]]});
        let mut all = Vehicles::default();
        all.update(&json!({"rows":[row]}).to_string());
        let eye = Eye::new(&town.map.camera, Some(&town.map.land));
        all.settle(&eye, 0.);
        let l = &all.laid[0];
        assert_eq!(l.bar.is_some(), mode == 7);
        let apart = mercator(l.at[1], l.at[0]).distance(middle) * 40_075_017. * lon_lat(middle)[1].to_radians().cos();
        [l.coaches[0].rear[2] + eye.plane(), apart]
    };
    let east = DVec2::new(0.97, -0.24);
    assert!((stands(bridge, east.perp(), 1)[0] - 424.5).abs() < 0.5);
    assert!((stands(bridge, east, 3)[0] - 418.).abs() < 0.5);
    let deep = stands(mercator(8.54709, 47.30319), DVec2::new(-0.8, 0.6), 1)[0];
    assert!((400. ..413.).contains(&deep), "{deep}");

    let file = include_bytes!("../../../../../../apps/ios/Santiago/Resources/Data/Map/cableways.bin");
    let mut all = kante_scenery::cable::Index::new(&kante_scenery::cable::File::read(file).unwrap()).0;
    let santis = mercator(9.3343, 47.2526);
    all.retain(|c| {
        c.kind == kante_scenery::cable::Kind::Tram && santis.distance(santis.clamp(c.rect.low, c.rect.high)) < 1e-6
    });
    let rope = &all[0].rope;
    // (its way on the map is 20 metres beside the line, and it hangs on the rope to its right)
    let (there, along) = (rope.length() / 3., rope.toward(rope.length() / 3.));
    let line = rope.at(there, 0.);
    let [floor, apart] = stands(rope.frame.mercator(line.truncate() + along.perp() * 20.), along, 7);
    assert!((floor - (line.z - 6.4)).abs() < 0.3 && (apart - 20. - rope.half).abs() < 0.3, "{floor} {apart} {line}");
}
