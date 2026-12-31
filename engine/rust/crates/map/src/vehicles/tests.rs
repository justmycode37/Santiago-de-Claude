use super::*;
use serde_json::{json, Value};

mod golden;

pub(super) struct Picture {
    camera: Camera,
    pub now: f64,
    triangles: Vec<Ink>,
    areas: Vec<[Vec2; 3]>,
    words: Vec<String>,
    taken: Vec<Rect>,
    pub asked: Vec<String>,
    pub here: Vec<String>,
    drawn: Vec<(String, [Vec2; 3])>,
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
            asked: vec![],
            here: vec![],
            drawn: vec![],
            land: None,
            hill: false,
            names: vec![],
        }
    }
}
impl Canvas for Picture {
    fn camera(&self) -> Camera {
        self.camera
    }
    fn time(&self) -> f64 {
        self.now
    }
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
    fn art(&self, name: &str) -> (bool, u32) {
        (self.here.iter().any(|n| n == name), 0)
    }
    fn height(&self, _: Place) -> Option<f64> {
        self.land
    }
    fn is_hidden(&self, _: Place) -> bool {
        self.hill
    }
    fn names(&self) -> Vec<Rect> {
        self.names.clone()
    }
    fn ask(&mut self, address: String) {
        self.asked.push(address)
    }
    fn picture(&mut self, name: &str, corners: [Vec2; 3], _: f32) {
        self.drawn.push((name.into(), corners))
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
    assert!(!layer.paint(&mut pic));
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
    layer.paint(&mut pic);
    assert!(layer.hit(p).is_none());
    pic.camera.middle = mercator(7.45, 46.95);
    pic.camera.bearing = 33.;
    pic.camera.pitch = 56.;
    layer.paint(&mut pic);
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
    layer.paint(&mut pic);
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
    assert!(layer.paint(&mut pic));
    pic.now += 0.11;
    assert!(!layer.paint(&mut pic));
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
    layer.paint(&mut pic);
    assert!(layer.hit(DVec2::new(150., 240.)).is_none());
    assert!(layer.hit(DVec2::new(490., 240.)).is_none());
    t["tunnel"] = json!([false, true, false]);
    assert!(layer.update(&json!({"rows":[t]}).to_string()));
    pic.now += 0.1;
    assert!(layer.paint(&mut pic));
    for _ in 0..4 {
        pic.now += 0.1;
        layer.paint(&mut pic);
    }
    assert!(!layer.paint(&mut pic));
    assert_eq!(layer.history["a"].tunnel[1], 1.);
    t["hidden"] = json!([true, true, true]);
    assert!(layer.update(&json!({"rows":[t]}).to_string()));
    pic.now += 0.1;
    assert!(layer.paint(&mut pic));
    assert_eq!(layer.targets.len(), 1);
    for _ in 0..4 {
        pic.now += 0.1;
        layer.paint(&mut pic);
    }
    assert!(layer.targets.is_empty() && !layer.paint(&mut pic));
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
    layer.paint(&mut pic);
    assert_eq!(layer.targets.len(), 2);
    assert!(pic.words.is_empty());
    pic.camera.zoom = 12.;
    assert!(layer.update(&json!({"rows":[a],"focus":"a","carried":"a"}).to_string()));
    layer.paint(&mut pic);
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
        layer.paint(&mut pic);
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
    layer.paint(&mut pic);
    assert!(!overlap(layer.targets[0].badge.unwrap(), name));
}

#[test]
fn a_train_is_its_own_only_once_all_of_it_is_there() {
    let mut layer = Vehicles::default();
    let mut pic = Picture::new(18.);
    let mut t = train("a");
    let look = |name: &str, turned: bool| json!({"width":2.9,"height":4.,"joined":true,"model":name,"turned":turned});
    t["make"]["looks"] = json!([look("x/end", true), look("x/middle", false), look("y/end", false)]);
    assert!(layer.update(&json!({"rows":[t],"art":"app:/"}).to_string()));
    pic.here = vec!["x/end".into(), "x/middle".into()];
    layer.paint(&mut pic);
    assert_eq!(pic.asked, ["app:/y.svm"]);
    assert!(pic.drawn.is_empty() && pic.triangles.len() > 50);
    pic.here.push("y/end".into());
    layer.paint(&mut pic);
    assert_eq!(pic.asked.len(), 1);
    let names: Vec<_> = pic.drawn.iter().map(|d| d.0.as_str()).collect();
    assert_eq!(names, ["x/end", "x/middle", "y/end"]);
    // It goes east: its front is to the right, its left side at the top, and the first one runs backwards.
    let [a, b, c] = pic.drawn[1].1;
    assert!(b.x > a.x + 100. && c.y > a.y && (a.y - b.y).abs() < 0.01);
    let [a, b, c] = pic.drawn[0].1;
    assert!(b.x < a.x - 100. && c.y < a.y);
    assert!(layer.hit(pic.camera.centre()).is_some());
}

#[test]
fn land_before_one_takes_it_away_softly_but_not_the_one_that_is_open() {
    let mut layer = Vehicles::default();
    let mut pic = Picture::new(18.);
    let mut t = train("a");
    assert!(layer.update(&json!({"rows":[t]}).to_string()));
    layer.paint(&mut pic);
    t["behind"] = json!(true);
    assert!(layer.update(&json!({"rows":[t]}).to_string()));
    pic.now = 0.1;
    assert!(layer.paint(&mut pic));
    assert_eq!(layer.targets.len(), 1);
    for _ in 0..3 {
        pic.now += 0.1;
        layer.paint(&mut pic);
    }
    assert!(!layer.paint(&mut pic));
    assert!(layer.targets.is_empty());
    assert!(layer.update(&json!({"rows":[t],"open":"a"}).to_string()));
    pic.now += 0.1;
    layer.paint(&mut pic);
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
            layer.paint(pic);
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
fn what_is_in_a_tunnel_lies_under_the_others_also_where_it_is_nearer() {
    let mut layer = Vehicles::default();
    let mut pic = Picture::new(18.);
    pic.camera.pitch = 50.;
    let (mut deep, mut above) = (train("deep"), train("above"));
    deep["tunnel"] = json!([true, true, true]);
    for car in deep["cars"].as_array_mut().unwrap() {
        car[0][0] = json!(46.9499);
        car[1][0] = json!(46.9499);
    }
    (deep["colors"], above["colors"]) = (json!([0xff0000, 0, 0, 0]), json!([0x0000ff, 0, 0, 0]));
    assert!(layer.update(&json!({"rows":[above, deep]}).to_string()));
    layer.paint(&mut pic);
    let first = |ink: [u8; 3]| pic.triangles.iter().position(|i| i[..3] == ink).unwrap();
    assert!(first([255, 0, 0]) < first([0, 0, 255]));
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
        layer.paint(&mut pic);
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
