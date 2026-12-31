use super::*;
use std::path::Path;

fn open(key: &str) -> u64 {
    let data = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../../../data/stations3d");
    let read = |f: String| std::fs::read_to_string(data.join(f)).unwrap();
    let load = match key.strip_prefix("rail-") {
        Some(own) => json!({"layout": read(format!("layouts/{}.json", &own[..5])), "key": own}),
        None => json!({"model": read(format!("{key}.js")), "solid": read(format!("{key}.solid.js"))}),
    };
    let said: Value = serde_json::from_str(&crate::answer(&json!({"ways": {"load": load}}).to_string())).unwrap();
    said["is"]["id"].as_u64().unwrap()
}
fn split(packet: &[u8]) -> (Value, &[u8]) {
    let n = u32::from_le_bytes(packet[..4].try_into().unwrap()) as usize;
    (serde_json::from_slice(&packet[4..4 + n]).unwrap(), &packet[4 + n.next_multiple_of(4)..])
}
fn ask(command: Value) -> Value {
    split(&prepare(command.to_string().as_bytes())).0
}
pub(super) struct Made {
    pub head: Value,
    pub data: Vec<u8>,
}
impl Made {
    pub fn new(key: &str) -> Self {
        let made = prepare(json!({"scene": {"station": open(key), "cell": 2, "flat": true}}).to_string().as_bytes());
        let (head, data) = split(&made);
        Self { head, data: data.to_vec() }
    }
    pub fn count(&self, what: &str) -> usize {
        self.head[what].as_u64().unwrap() as usize
    }
    pub fn floors(&self) -> &Vec<Value> {
        self.head["floors"].as_array().unwrap()
    }
    fn names(&self) -> Vec<String> {
        let name = |f: &Value| ["tag", "name"].map(|k| f[k]["text"].as_str().or(f[k].as_str()).unwrap().to_owned());
        self.floors().iter().map(|f| name(f).join(" ")).collect()
    }
    fn indices(&self) -> Vec<u32> {
        let from = self.count("vertices");
        let data = &self.data[from..from + 4 * self.count("indices")];
        data.as_chunks::<4>().0.iter().map(|&b| u32::from_le_bytes(b)).collect()
    }
    /// The rings of a floor and as many places where the land is asked for, as SC1/132 takes them.
    fn rim(&self, n: usize, land: f32) -> Option<Vec<u8>> {
        self.rim_on(n, |_| land)
    }
    fn rim_on(&self, n: usize, land: impl Fn(Point) -> f32) -> Option<Vec<u8>> {
        let sizes = |f: &Value| -> Vec<u32> {
            f["rings"].as_array().unwrap().iter().map(|n| n.as_u64().unwrap() as u32).collect()
        };
        let floors = self.floors();
        let points = |f: &Value| sizes(f).iter().sum::<u32>() as usize;
        let from = self.count("vertices") + 4 * self.count("indices");
        let from = from + 16 * floors[..n].iter().map(points).sum::<usize>();
        let (f, count) = (&floors[n], points(&floors[n]));
        let mut out = vec![];
        for v in [&f["id"], &f["top"]] {
            out.extend((v.as_f64().unwrap() as f32).to_le_bytes());
        }
        out.extend((sizes(f).len() as u32).to_le_bytes());
        out.extend(sizes(f).into_iter().flat_map(u32::to_le_bytes));
        out.extend(&self.data[from..from + 16 * count]);
        // (the places asked for come after the rings of all floors)
        let ringed = 16 * self.count("ringed");
        let start = self.count("vertices") + 4 * self.count("indices");
        let asked = &self.data[start + ringed + (from - start) / 16 * 24..][..24 * count];
        let number = |b: &[u8]| f64::from(f32::from_le_bytes(b.try_into().unwrap()));
        out.extend(asked.chunks(8).flat_map(|p| land([number(&p[..4]), number(&p[4..])]).to_le_bytes()));
        rim::prepare(&out)
    }
}

#[test]
fn levels_have_the_numbers_of_the_signs_and_the_names_one_looks_for() {
    let z = Made::new("zurich").names();
    assert!(z.contains(&"−4 31–34".into()) && z.contains(&"−3 41–44".into()), "{z:?}");
    assert!(z.iter().any(|n| n.starts_with("0 3–18")), "{z:?}");
    assert!(Made::new("rail-8503016").names()[0].starts_with('−'));
}

#[test]
fn every_corner_has_a_tone_and_every_level_its_place() {
    for key in ["zurich", "bern", "baden", "rail-8503016"] {
        let s = Made::new(key);
        let corners = &s.data[..s.count("vertices")];
        assert!(corners.as_chunks::<16>().0.iter().all(|c| c[6] <= mesh::Tone::Lip as u8), "{key}");
        assert!(s.indices().iter().all(|&i| (i as usize) < corners.len() / 16), "{key}");
        for f in s.floors() {
            let solid = f["solid"][1].as_u64().unwrap();
            assert!(solid > 0 && solid % 3 == 0 && f["glass"][1].as_u64().unwrap() % 3 == 0, "{key}");
            assert!(f["soil"].as_f64() < f["z"].as_f64() && !f["rings"].as_array().unwrap().is_empty(), "{key}");
            let plan = &f["plan"];
            assert!(!plan["ground"].as_array().unwrap().is_empty() && !plan["floors"].as_array().unwrap().is_empty());
            assert!(!f["cover"].as_array().unwrap().is_empty(), "{key}");
        }
        assert!(s.head["signs"].as_array().unwrap().iter().any(|s| s["kind"] == "platform"), "{key}");
        // (not too much for a phone)
        assert!(s.data.len() < 24 << 20, "{key}");
    }
}

/// Everything a host reads lies where the header says, to the last byte.
#[test]
fn the_packet_is_as_long_as_its_header_says() {
    let s = Made::new("baden");
    let fours = s.count("indices") + 10 * s.count("ringed") + 3 * (s.count("tracks") + s.count("doors"));
    assert_eq!(s.data.len(), s.count("vertices") + 4 * fours + s.count("masks"));
    let grid = &s.head["grid"];
    let cells = grid["width"].as_u64().unwrap() * grid["height"].as_u64().unwrap();
    assert_eq!(s.count("masks") as u64 % cells, 0);
}

#[test]
fn the_edge_of_a_pit_goes_up_to_the_land() {
    let s = Made::new("baden");
    let n = s.floors().iter().position(|f| f["id"].as_f64() < Some(0.)).unwrap();
    let high = |land: f32| {
        let made = s.rim(n, land).unwrap();
        let (head, data) = split(&made);
        let corners = data[..head["vertices"].as_u64().unwrap() as usize].as_chunks::<16>().0;
        assert!(!head["watched"].as_array().unwrap().is_empty() && head["off"] == 0.12);
        let z = corners.iter().map(|c| f64::from(i16::from_le_bytes([c[4], c[5]])) * mesh::STEP);
        z.fold((f64::INFINITY, f64::NEG_INFINITY), |(a, b), z| (a.min(z), b.max(z)))
    };
    let (low, top) = high(3.);
    assert!((top - 3.18).abs() < 0.1 && low < s.floors()[n]["top"].as_f64().unwrap(), "{low}…{top}");
    // (nobody knows the land: it is the street's)
    assert_eq!(high(f32::NAN), high(0.));
}

/// One rule numbers a floor everywhere: here, in the 3D view and in the steps of a way.
#[test]
fn the_floors_have_the_numbers_that_the_apps_ask_for() {
    for (key, differ) in
        [("zurich", 3), ("burgdorf", 1), ("interlaken-west", 1), ("langenthal", 2), ("lugano", 2), ("bern", 0)]
    {
        let s = Made::new(key);
        let of = |what: &str| -> Vec<Value> { s.floors().iter().map(|f| f[what].clone()).collect() };
        let plan = plan::Plan::open(open(key)).unwrap();
        let mut levels: Vec<_> = plan.solid.levels.iter().map(|l| (l.id, l.number())).collect();
        levels.sort_by(|a, b| a.0.total_cmp(&b.0));
        let floors: Vec<_> = levels.iter().map(|l| json!({"id": l.0, "number": l.1})).collect();
        let question = json!({"identity": {"floorNumbers": {"floors": floors, "at": of("id")}}});
        let said: Value = serde_json::from_str(&crate::answer(&question.to_string())).unwrap();
        assert_eq!(said["is"], json!(of("number")), "{key}: {said}");
        assert_eq!(s.floors().iter().filter(|f| f["id"] != f["number"]).count(), differ, "{key}");
    }
}

/// The map writes no names on any part of a level that is open, not in a corner that no middle of a square lies in either.
#[test]
fn the_squares_lie_over_all_of_the_outline() {
    let grid = field::Grid { low: [-3., 7.], cell: 2., width: 40, height: 31 };
    let mut bytes = vec![0; grid.width * grid.height];
    // (a corridor of two cells along the lower side, and one cell far from it)
    let held: Vec<usize> = (45..75).chain(85..115).chain([28 * 40 + 37]).collect();
    held.iter().for_each(|&k| bytes[k] = 200);
    let middle = |k: usize| [grid.low[0] + (k % 40) as f64 * 2., grid.low[1] + (k / 40) as f64 * 2.];
    let places: Vec<Point> = held.iter().map(|&k| middle(k)).collect();
    let squares = field::Field { grid, bytes }.squares(24.);
    let is_under = |p: &Point, s: &Point| (0..2).all(|n| (p[n] - s[n]).abs() <= 12.);
    assert!(places.iter().all(|p| squares.iter().any(|s| is_under(p, s))), "{squares:?}");
    assert!(squares.iter().all(|s| places.iter().any(|p| is_under(p, s))), "{squares:?}");
}

/// Whoever changes trains looks for a number: each platform has one, and those of islands side by side do not cover each
/// other. Nothing is said twice in one place.
#[test]
fn every_platform_has_its_sign_to_itself() {
    let far = |a: &Value, b: &Value| {
        let of = |s: &Value| [0, 1].map(|k| s["xy"][k].as_f64().unwrap());
        len(sub(of(a), of(b)))
    };
    for key in ["zurich", "bern", "basel", "winterthur"] {
        let s = Made::new(key);
        let signs = s.head["signs"].as_array().unwrap();
        let of = |kinds: &[&str]| -> Vec<&Value> {
            signs.iter().filter(|s| kinds.contains(&s["kind"].as_str().unwrap())).collect()
        };
        let standing: Value = serde_json::from_str(s.head["standing"].as_str().unwrap()).unwrap();
        for p in standing["platforms"].as_array().unwrap() {
            let floor = s.floors().iter().position(|f| f["id"] == p[1]);
            let has = |s: &&Value| s["text"] == p[0] && s["floor"].as_u64().map(|n| n as usize) == floor;
            assert!(floor.is_none() || of(&["platform"]).iter().any(has), "{key}: {p}");
        }
        for (kinds, apart) in [(&["island"][..], 30.), (&["exit", "up", "passage"], 60.)] {
            let all = of(kinds);
            for (n, a) in all.iter().enumerate() {
                for b in &all[n + 1..] {
                    let is_same = a["floor"] == b["floor"] && (kinds.len() == 1 || a["text"] == b["text"]);
                    assert!(!is_same || far(a, b) > apart, "{key}: {a} {b}");
                }
            }
        }
    }
}

/// One closed line round each place, and an edge that lies over rough land all along it, without steps.
#[test]
fn the_edge_is_one_smooth_line() {
    let short = |c: &[u8], at: usize| f64::from(i16::from_le_bytes([c[at], c[at + 1]]));
    for key in ["stadelhofen", "lausanne", "zurich", "bern"] {
        let s = Made::new(key);
        for (n, f) in s.floors().iter().enumerate().filter(|(_, f)| f["id"].as_f64() < Some(0.)) {
            // (as rough as the survey has it: a wall of a metre here and there)
            let land = |[x, y]: Point| {
                0.4 * (x / 3.).sin() * (y / 4.).cos() + if (x / 11.) as i64 % 5 == 0 { 0.8 } else { 0. }
            };
            let made = s.rim_on(n, |p| land(p) as f32).unwrap();
            let (head, data) = split(&made);
            let corners = data[..head["vertices"].as_u64().unwrap() as usize].as_chunks::<16>().0;
            let top: Vec<_> =
                corners.iter().filter(|c| c[6] == mesh::Tone::Lip as u8 && short(&c[..], 12) == 1570.).collect();
            let sizes: Vec<usize> =
                f["rings"].as_array().unwrap().iter().map(|n| n.as_u64().unwrap() as usize).collect();
            assert_eq!(top.len(), 2 * sizes.iter().sum::<usize>(), "{key}");
            let mut own = top.iter().step_by(2).map(|c| [0, 2, 4].map(|at| short(&c[..], at) * mesh::STEP));
            for n in sizes {
                let ring: Vec<_> = own.by_ref().take(n).collect();
                for (i, &[x, y, z]) in ring.iter().enumerate() {
                    let [a, b, h] = ring[(i + 1) % n];
                    assert!(z > land([x, y]), "{key}: the land pokes through");
                    assert!(len([a - x, b - y]) < 6.5, "{key}: it is open");
                    assert!(len([a - x, b - y]) >= 3. || (h - z).abs() < 0.35, "{key}: a step");
                }
            }
        }
    }
}

#[test]
fn what_is_wrong_is_said() {
    assert!(ask(json!({"scene": {"station": 1u64 << 40}}))["wrong"].is_string());
    assert!(ask(json!({"scene": {"station": open("baden"), "cell": 0}}))["wrong"].is_string());
    assert!(ask(json!({"else": 1}))["wrong"].is_string());
    for broken in [&[][..], &[0; 8], &[0, 0, 0, 0, 0, 0, 0, 0, 9, 0, 0, 0], &[255; 40]] {
        assert_eq!(rim::prepare(broken), None);
    }
}

#[test]
fn a_station_stands_where_its_tracks_or_its_doors_do() {
    let sea = |tracks: Value, doors: Value, street: Value| {
        ask(json!({"sea": {"street": street, "tracks": tracks, "doors": doors}}))
    };
    let tracks = json!([[-1, 399], [-1, 399.1], [-1, 399], [-1, 420], [-1, 398.9], [-1, null]]);
    assert_eq!(sea(tracks.clone(), json!([[0, 500]]), Value::Null), 400.);
    assert_eq!(sea(json!([[-1, 399]]), json!([[0, 401], [0, null]]), Value::Null), 401.);
    assert_eq!(sea(json!([]), json!([[0, null]]), Value::Null), Value::Null);
    assert_eq!(sea(tracks, json!([]), json!(430.5)), 430.5);
    let heads = ask(json!({"sea": {"street": null, "tracks": [[0, 5.2], [0, 5.2], [0, 5.2], [0, 5.2], [0, 5.2]],
        "doors": [], "heads": true}}));
    assert_eq!(heads, 5.);
}

#[test]
fn a_map_comes_to_a_station_and_stays_with_it() {
    let near = |zoom: f64, standing: Value, other: Value| {
        let n = ask(json!({"near": {"zoom": zoom, "standing": standing, "other": other}}));
        ["asks", "stays", "comes"].map(|k| n[k].as_bool().unwrap())
    };
    assert_eq!(near(15.4, Value::Null, json!(0)), [false; 3]);
    assert_eq!(near(15.8, Value::Null, json!(0)), [true, false, false]);
    assert_eq!(near(16., Value::Null, json!(30)), [true, false, true]);
    assert_eq!(near(16., Value::Null, json!(31)), [true, false, false]);
    assert_eq!(near(15.8, json!(120), Value::Null), [true, true, false]);
    assert_eq!(near(15.6, json!(0), Value::Null), [true, false, false]);
    assert_eq!(near(17., json!(121), Value::Null), [true, false, false]);
    // the nearer of two
    assert_eq!(near(17., json!(5), json!(5)), [true, true, false]);
    assert_eq!(near(17., json!(20), json!(5)), [true, false, true]);
}

#[test]
fn one_boards_where_the_platform_is() {
    let s = Made::new("zurich");
    let level = |mode: &str, platform: &str, at: Point, walk: Value| {
        ask(
            json!({"board": {"standing": s.head["standing"], "mode": mode, "platform": platform, "at": at, "walk": walk}}),
        )
    };
    let of = |tag: &str| s.floors().iter().find(|f| f["tag"] == tag).unwrap()["id"].clone();
    assert_eq!(level("train", "33", [0., 0.], Value::Null), of("−4"));
    assert_eq!(level("train", "41/42", [0., 0.], Value::Null), of("−3"));
    assert_eq!(level("train", "33 AB", [0., 0.], json!(0)), of("−4"));
    // one nobody knows: where its walk ends
    assert_eq!(level("train", "99", [9000., 0.], json!(-2)), -2.);
    assert_eq!(level("train", "99", [9000., 0.], Value::Null), Value::Null);
    assert_eq!(level("tram", "1", [9000., 0.], Value::Null), 0.);
}

// Which level is shown

/// A guide with the station's levels, asked as a host does: it keeps the state as it is.
struct Guide {
    said: Value,
    now: f64,
}
const FLOORS: [f64; 6] = [-4., -3., -2., -1., 0., 1.];
impl Guide {
    fn new() -> Self {
        Self { said: json!({"state": "", "level": null}), now: 0. }
    }
    /// Returns whether another level is shown.
    fn go(&mut self, play: Value, more: Value) -> bool {
        let mut go = json!({"state": self.said["state"], "floors": FLOORS, "play": play, "now": self.now});
        go.as_object_mut().unwrap().extend(more.as_object().cloned().unwrap_or_default());
        self.say(json!({ "go": go }))
    }
    fn choose(&mut self, level: Value) -> bool {
        self.say(json!({"choose": {"state": self.said["state"], "level": level}}))
    }
    fn say(&mut self, command: Value) -> bool {
        let was = std::mem::replace(&mut self.said, ask(command));
        assert!(self.said["wrong"].is_null(), "{}", self.said);
        was["level"] != self.said["level"]
    }
    fn level(&self) -> &Value {
        &self.said["level"]
    }
}
/// From platform 11 down to the passage, along it, and down to platform 41.
fn down(m: f64) -> Value {
    let way = json!({"start": 0, "changes": [{"from": 60, "to": 80, "start": 0, "end": -2},
        {"from": 150, "to": 170, "start": -2, "end": -4}]});
    json!({"step": "3", "followed": true, "metres": m, "walk": {"way": way, "span": [0, 230]}})
}

#[test]
fn a_walk_is_read_by_its_levels() {
    let walk = |line: Value, levels: Value| {
        let inside = vec![true; line.as_array().unwrap().len()];
        ask(json!({"walk": {"key": "x", "parts": [{"line": line, "levels": levels}], "inside": inside}}))
    };
    let straight = |n: usize| json!((0..n).map(|k| [0., k as f64 * 10.]).collect::<Vec<_>>());
    let w = walk(straight(8), json!([0, 0, -0.5, -1, -1, -2.4, -4, -4]));
    assert_eq!(
        w["way"]["changes"],
        json!([{"from": 10., "to": 30., "start": 0., "end": -1.},
        {"from": 40., "to": 60., "start": -1., "end": -4.}])
    );
    assert_eq!((&w["span"], &w["end"]), (&json!([0., 70.]), &json!(-4.)));
    // a lift is one place
    let lift = walk(json!([[0, 0], [0, 10], [0, 10], [0, 20]]), json!([0, 0, -4, -4]));
    assert_eq!(lift["way"]["changes"], json!([{"from": 10., "to": 10., "start": 0., "end": -4.}]));
    // flights one after the other
    let flights = walk(straight(3), json!([0, -2, -4]));
    assert_eq!(flights["way"]["changes"].as_array().unwrap().len(), 2);
    let unknown = walk(straight(3), json!([null, null, null]));
    assert_eq!((&unknown["way"], &unknown["end"]), (&json!({"start": 0., "changes": []}), &Value::Null));
    // none of it is here
    let away = json!({"walk": {"key": "x", "parts": [{"line": [[0, 0], [1, 1]]}], "inside": [false, false]}});
    assert_eq!(ask(away), Value::Null);
}

#[test]
fn the_levels_of_a_walk_are_the_models_or_those_of_the_signs() {
    let id = open("zurich");
    let end = |levels: Value, of: Value, key: &str| {
        let part = json!({"line": [[0, 0], [9, 0]], "levels": levels, "levelsOf": of});
        ask(json!({"walk": {"key": key, "station": id, "parts": [part], "inside": [true, true]}}))["end"].clone()
    };
    let s = Made::new("zurich");
    let own = s.floors().iter().find(|f| f["tag"] == "−3").unwrap()["id"].clone();
    assert_ne!(own, -3.);
    assert_eq!(end(json!([0, -3]), Value::Null, "zurich"), own);
    assert_eq!(end(json!([0, own]), json!("zurich"), "zurich"), own);
    assert_eq!(end(json!([0, own]), json!("bern"), "zurich"), Value::Null);
}

#[test]
fn it_goes_down_on_the_stairs_and_not_back_and_forth() {
    let mut g = Guide::new();
    let mut shown = vec![];
    for m in (0..=200).step_by(2) {
        if g.go(down(f64::from(m)), json!({})) {
            shown.push(g.level().clone());
        }
    }
    assert_eq!(shown, [0., -2., -4.]);
    // the place of somebody underground jumps about: not the map
    g = Guide::new();
    g.go(down(50.), json!({}));
    assert!(g.level() == 0. && !g.go(down(64.), json!({})));
    assert!(g.go(down(67.), json!({})) && g.level() == -2., "on the stairs");
    for m in [62., 70., 58., 66., 55.] {
        assert!(!g.go(down(m), json!({})), "still, at {m} m");
    }
    assert!(g.go(down(50.), json!({})) && g.level() == 0., "turned round");
}

#[test]
fn a_walk_is_the_stations_from_a_little_before_it_until_a_little_after_it() {
    let mut g = Guide::new();
    let at = |m: f64| {
        let mut p = down(m);
        p["walk"]["span"] = json!([40, 180]);
        p
    };
    let mut shown = |m: f64| {
        g.go(at(m), json!({}));
        (g.level().clone(), g.said["here"].clone())
    };
    assert_eq!(shown(14.), (Value::Null, Value::Null));
    assert_eq!(shown(16.), (json!(0.), json!(0.)));
    assert_eq!(shown(191.), (json!(-4.), json!(-4.)));
    assert_eq!(shown(193.), (Value::Null, Value::Null));
}

#[test]
fn the_sensors_know_better_once_they_are_sure() {
    let mut g = Guide::new();
    let mut go = |now: f64, m: f64, indoor: Value| {
        let is_new = g.go(down(m), json!({"now": now, "indoor": indoor}));
        (is_new, g.level().as_f64().unwrap())
    };
    assert_eq!(go(0., 100., Value::Null).1, -2.);
    assert!(!go(1., 100., json!(-4)).0 && !go(2.5, 100., json!(-4)).0);
    assert_eq!(go(3., 100., json!(-4)), (true, -4.));
    assert!(!go(4., 100., json!(-4)).0, "and stays");
    // on the stairs they are sure of nothing: what they said last holds, for a while
    assert!(!go(5., 100., Value::Null).0 && !go(20., 102., Value::Null).0);
    assert_eq!(go(25., 104., Value::Null), (true, -2.));
    // now one level, now the other: neither
    for n in 0..20 {
        assert!(!go(30. + f64::from(n), 100., json!(if n % 2 == 0 { -4 } else { 0 })).0);
    }
    // their place on the station's own ways has waited long enough itself
    g.go(down(100.), json!({"now": 60, "indoor": -4, "matched": true}));
    assert_eq!(g.level(), -4.);
}

/// Between two levels the sensors are silent, and just there the walk comes to its next one: that is news, and no going
/// back.
#[test]
fn the_walk_goes_on_where_the_sensors_are_silent() {
    let (mut g, mut shown) = (Guide::new(), vec![]);
    let mut go = |m: f64, indoor: Value, now: f64| {
        if g.go(down(m), json!({"now": now, "indoor": indoor})) {
            shown.push(g.level().clone());
        }
    };
    for n in (0..8).map(f64::from) {
        go(20. + n, json!(0), n);
    }
    for n in (0..8).map(f64::from) {
        go(56. + n * 2., Value::Null, 8. + n);
    }
    for n in (0..8).map(f64::from) {
        go(90. + n, json!(-2), 20. + n);
    }
    // (they are down already, and the place of the phone lags behind)
    for n in (0..8).map(f64::from) {
        go(120., json!(-4), 30. + n);
    }
    for n in (0..8).map(f64::from) {
        go(125., Value::Null, 38. + n);
    }
    go(160., Value::Null, 47.);
    assert_eq!(shown, [0., -2., -4.]);
}

/// A new walk in the same step begins where they are: what was behind them on the old one is not on this one.
#[test]
fn another_walk_in_the_same_step_begins_anew() {
    let mut g = Guide::new();
    g.go(down(100.), json!({}));
    let new = |m: f64| {
        let way = json!({"start": -2, "changes": [{"from": 90, "to": 110, "start": -2, "end": -4}]});
        json!({"step": "3", "followed": true, "metres": m, "walk": {"way": way, "span": [0, 200]}})
    };
    assert!(!g.go(new(5.), json!({})) && g.level() == -2., "it would be −4 with one change behind them");
    assert!(g.go(new(105.), json!({})) && g.level() == -4.);
}

#[test]
fn what_is_chosen_by_hand_holds_until_the_next_step() {
    let mut g = Guide::new();
    g.go(down(10.), json!({}));
    g.choose(json!(-4));
    assert!(g.said["byHand"] == true && !g.go(down(70.), json!({})) && g.level() == -4. && g.said["own"] == -2.);
    // for a moment nothing is known of the step: what was chosen stays chosen
    g.go(Value::Null, json!({}));
    assert!(g.level() == -4. && g.said["byHand"] == true && g.said["here"].is_null());
    g.go(down(70.), json!({}));
    // the one they are on: by itself again
    g.choose(json!(-2));
    assert!(g.said["byHand"] == false && g.level() == -2.);
    assert!(g.go(down(160.), json!({})) && g.level() == -4.);
    // from outside is a choice, too
    g.choose(Value::Null);
    assert!(g.level().is_null() && g.said["byHand"] == true);
    let next = json!({"step": "4", "followed": true, "level": -4});
    assert!(g.go(next, json!({})) && g.level() == -4. && g.said["byHand"] == false, "the next step");
}

#[test]
fn a_step_that_is_looked_at_shows_where_it_leads() {
    let mut g = Guide::new();
    let mut looked = down(0.);
    looked["followed"] = json!(false);
    g.go(looked, json!({}));
    assert!(g.level() == -4. && g.said["here"].is_null());
    g.go(Value::Null, json!({}));
    assert!(g.level().is_null());
    // chosen with nothing going on: as long as the map is there
    g.choose(json!(-1));
    assert!(!g.go(Value::Null, json!({})) && g.level() == -1.);
}

/// A journey's levels may be others than those one can choose.
#[test]
fn a_level_between_two_is_the_nearer_one() {
    let mut g = Guide::new();
    g.go(json!({"step": "1", "followed": true, "level": -1.4}), json!({}));
    assert_eq!(g.level(), -1.);
    let level = |m: f64| ask(json!({"level": {"way": down(0.)["walk"]["way"], "metres": m}}));
    assert_eq!([level(69.), level(70.), level(300.)], [0., -2., -4.]);
}
