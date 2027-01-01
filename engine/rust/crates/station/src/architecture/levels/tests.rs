use super::*;
use serde_json::json;
use std::path::Path;

fn open(key: &str) -> u64 {
    let data = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../../../data/stations3d");
    let read = |f: String| std::fs::read_to_string(data.join(f)).unwrap();
    let load = match key.strip_prefix("rail-") {
        Some(own) => json!({"layout": read(format!("layouts/{}.json", &own[..5])), "key": own}),
        None => json!({"model": read(format!("{key}.js")), "solid": read(format!("{key}.solid.js"))}),
    };
    serde_json::from_value::<crate::library::Load>(load).unwrap().open().unwrap()
}
fn levels(key: &str, cell: f64) -> Result<Option<Levels>, String> {
    Levels::of(&Plan::open(open(key))?, &How { scale: [0.9988, 1.0059], cell })
}
pub(super) struct Made {
    pub levels: Levels,
    /// Its floors and signs as text.
    head: Value,
}
impl Made {
    pub fn new(key: &str) -> Self {
        let levels = levels(key, 2.).unwrap().unwrap();
        let head = json!({"floors": levels.floors, "signs": levels.signs});
        Self { levels, head }
    }
    fn floors(&self) -> &Vec<Value> {
        self.head["floors"].as_array().unwrap()
    }
    fn names(&self) -> Vec<String> {
        let name = |f: &Value| ["tag", "name"].map(|k| f[k]["text"].as_str().or(f[k].as_str()).unwrap().to_owned());
        self.floors().iter().map(|f| name(f).join(" ")).collect()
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
        let corners = &s.levels.vertices;
        assert!(corners.as_chunks::<16>().0.iter().all(|c| c[6] <= mesh::Tone::Lip as u8), "{key}");
        assert!(s.levels.indices.iter().all(|&i| (i as usize) < corners.len() / 16), "{key}");
        for f in s.floors() {
            let solid = f["solid"][1].as_u64().unwrap();
            assert!(solid > 0 && solid % 3 == 0 && f["glass"][1].as_u64().unwrap() % 3 == 0, "{key}");
            assert!(f["soil"].as_f64() < f["z"].as_f64() && !f["rings"].as_array().unwrap().is_empty(), "{key}");
            assert!(!f["cover"].as_array().unwrap().is_empty(), "{key}");
        }
        assert!(s.head["signs"].as_array().unwrap().iter().any(|s| s["kind"] == "platform"), "{key}");
        // (not too much for a phone)
        assert!(corners.len() + 4 * s.levels.indices.len() < 16 << 20, "{key}");
    }
}

#[test]
fn the_edge_of_a_pit_goes_up_to_the_land() {
    let s = Made::new("baden");
    let n = s.floors().iter().position(|f| f["id"].as_f64() < Some(0.)).unwrap();
    let high = |land: Option<f64>| {
        let (corners, _) = rim::of(&s.levels.floors[n], |_| land);
        let corners = corners.as_chunks::<16>().0;
        let z = corners.iter().map(|c| f64::from(i16::from_le_bytes([c[4], c[5]])) * mesh::STEP);
        z.fold((f64::INFINITY, f64::NEG_INFINITY), |(a, b), z| (a.min(z), b.max(z)))
    };
    let (low, top) = high(Some(3.));
    assert!((top - 3.18).abs() < 0.1 && low < s.floors()[n]["top"].as_f64().unwrap(), "{low}…{top}");
    // (nobody knows the land: it is the street's)
    assert_eq!(high(None), high(Some(0.)));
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
        let asked: Vec<_> = s.floors().iter().map(|f| f["id"].as_f64().unwrap()).collect();
        let said: Vec<_> = asked.into_iter().map(|l| kante_ways::floor_number(&levels, l)).collect();
        assert_eq!(json!(said), json!(of("number")), "{key}");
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
        let standing = json!(s.levels.standing);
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
        for f in s.levels.floors.iter().filter(|f| f.id < 0.) {
            // (as rough as the survey has it: a wall of a metre here and there)
            let land = |[x, y]: Point| {
                0.4 * (x / 3.).sin() * (y / 4.).cos() + if (x / 11.) as i64 % 5 == 0 { 0.8 } else { 0. }
            };
            let (corners, _) = rim::of(f, |p| Some(land(p)));
            let corners = corners.as_chunks::<16>().0;
            let top: Vec<_> =
                corners.iter().filter(|c| c[6] == mesh::Tone::Lip as u8 && short(&c[..], 12) == 1570.).collect();
            let sizes: Vec<usize> = f.rings.iter().map(Vec::len).collect();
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
    assert!(Plan::open(1 << 40).is_err() && levels("baden", 0.).is_err());
}

#[test]
fn a_station_stands_where_its_tracks_or_its_doors_do() {
    let sea = |tracks: Value, doors: Value, street: Value| {
        let sea = json!({"street": street, "tracks": tracks, "doors": doors});
        json!(serde_json::from_value::<place::Sea>(sea).unwrap().height())
    };
    let tracks = json!([[-1, 399], [-1, 399.1], [-1, 399], [-1, 420], [-1, 398.9], [-1, null]]);
    assert_eq!(sea(tracks.clone(), json!([[0, 500]]), Value::Null), 400.);
    assert_eq!(sea(json!([[-1, 399]]), json!([[0, 401], [0, null]]), Value::Null), 401.);
    assert_eq!(sea(json!([]), json!([[0, null]]), Value::Null), Value::Null);
    assert_eq!(sea(tracks, json!([]), json!(430.5)), 430.5);
    let heads = place::Sea { street: None, tracks: vec![(0., Some(5.2)); 5], doors: vec![], heads: true };
    assert_eq!(heads.height(), Some(5.));
}

#[test]
fn a_map_comes_to_a_station_and_stays_with_it() {
    let near = |zoom: f64, standing: Option<f64>, other: Option<f64>| {
        let n = place::Near { zoom, standing, other }.shown();
        [n.asks, n.stays, n.comes]
    };
    assert_eq!(near(15.4, None, Some(0.)), [false; 3]);
    assert_eq!(near(15.8, None, Some(0.)), [true, false, false]);
    assert_eq!(near(16., None, Some(30.)), [true, false, true]);
    assert_eq!(near(16., None, Some(31.)), [true, false, false]);
    assert_eq!(near(15.8, Some(120.), None), [true, true, false]);
    assert_eq!(near(15.6, Some(0.), None), [true, false, false]);
    assert_eq!(near(17., Some(121.), None), [true, false, false]);
    // the nearer of two
    assert_eq!(near(17., Some(5.), Some(5.)), [true, true, false]);
    assert_eq!(near(17., Some(20.), Some(5.)), [true, false, true]);
}

#[test]
fn one_boards_where_the_platform_is() {
    let s = Made::new("zurich");
    let level = |mode: &str, platform: &str, at: Point, walk: Option<f64>| {
        s.levels.standing.board(Some(mode), platform, at, walk)
    };
    let of = |tag: &str| s.floors().iter().find(|f| f["tag"] == tag).unwrap()["id"].as_f64();
    assert_eq!(level("train", "33", [0., 0.], None), of("−4"));
    assert_eq!(level("train", "41/42", [0., 0.], None), of("−3"));
    assert_eq!(level("train", "33 AB", [0., 0.], Some(0.)), of("−4"));
    // one nobody knows: where its walk ends
    assert_eq!(level("train", "99", [9000., 0.], Some(-2.)), Some(-2.));
    assert_eq!(level("train", "99", [9000., 0.], None), None);
    assert_eq!(level("tram", "1", [9000., 0.], None), Some(0.));
}

// Which level is shown

/// A guide with the station's levels.
#[derive(Default)]
struct Guide {
    state: guide::State,
    said: guide::Shown,
}
const FLOORS: [f64; 6] = [-4., -3., -2., -1., 0., 1.];
impl Guide {
    /// Returns whether another level is shown.
    fn go(&mut self, play: Value) -> bool {
        self.hear(play, None, 0.)
    }
    fn hear(&mut self, play: Value, indoor: Option<(f64, bool)>, now: f64) -> bool {
        let play: Option<guide::Play> = serde_json::from_value(play).unwrap();
        let said = self.state.follow(&FLOORS, play.as_ref(), indoor, now);
        std::mem::replace(&mut self.said, said).level != said.level
    }
    fn choose(&mut self, level: Option<f64>) {
        self.said = self.state.choose(level);
    }
    fn level(&self) -> Option<f64> {
        self.said.level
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
        let part: guide::Part = serde_json::from_value(json!({"line": line, "levels": levels})).unwrap();
        json!(guide::Here::new(&[part.clone()], &vec![true; part.line.len()], "x", None))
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
    let away = guide::Part { line: vec![[0., 0.], [1., 1.]], levels: None, levels_of: None };
    assert!(guide::Here::new(&[away], &[false, false], "x", None).is_none());
}

#[test]
fn the_levels_of_a_walk_are_the_models_or_those_of_the_signs() {
    let zurich = crate::library::get(open("zurich")).unwrap();
    let signs = zurich.graph.signs();
    let end = |levels: Value, of: Value, key: &str| {
        let part = json!({"line": [[0, 0], [9, 0]], "levels": levels, "levelsOf": of});
        let part = serde_json::from_value(part).unwrap();
        json!(guide::Here::new(&[part], &[true, true], key, signs.as_ref().map(|s| (s, [1., 1.]))).unwrap().end)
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
    let mut g = Guide::default();
    let mut shown = vec![];
    for m in (0..=200).step_by(2) {
        if g.go(down(f64::from(m))) {
            shown.extend(g.level());
        }
    }
    assert_eq!(shown, [0., -2., -4.]);
    // the place of somebody underground jumps about: not the map
    g = Guide::default();
    g.go(down(50.));
    assert!(g.level() == Some(0.) && !g.go(down(64.)));
    assert!(g.go(down(67.)) && g.level() == Some(-2.), "on the stairs");
    for m in [62., 70., 58., 66., 55.] {
        assert!(!g.go(down(m)), "still, at {m} m");
    }
    assert!(g.go(down(50.)) && g.level() == Some(0.), "turned round");
}

#[test]
fn a_walk_is_the_stations_from_a_little_before_it_until_a_little_after_it() {
    let mut g = Guide::default();
    let at = |m: f64| {
        let mut p = down(m);
        p["walk"]["span"] = json!([40, 180]);
        p
    };
    let mut shown = |m: f64| {
        g.go(at(m));
        (g.level(), g.said.here)
    };
    assert_eq!(shown(14.), (None, None));
    assert_eq!(shown(16.), (Some(0.), Some(0.)));
    assert_eq!(shown(191.), (Some(-4.), Some(-4.)));
    assert_eq!(shown(193.), (None, None));
}

#[test]
fn the_sensors_know_better_once_they_are_sure() {
    let mut g = Guide::default();
    let mut go = |now: f64, m: f64, indoor: Option<f64>| {
        let is_new = g.hear(down(m), indoor.map(|l| (l, false)), now);
        (is_new, g.level().unwrap())
    };
    assert_eq!(go(0., 100., None).1, -2.);
    assert!(!go(1., 100., Some(-4.)).0 && !go(2.5, 100., Some(-4.)).0);
    assert_eq!(go(3., 100., Some(-4.)), (true, -4.));
    assert!(!go(4., 100., Some(-4.)).0, "and stays");
    // on the stairs they are sure of nothing: what they said last holds, for a while
    assert!(!go(5., 100., None).0 && !go(20., 102., None).0);
    assert_eq!(go(25., 104., None), (true, -2.));
    // now one level, now the other: neither
    for n in 0..20 {
        assert!(!go(30. + f64::from(n), 100., Some(if n % 2 == 0 { -4. } else { 0. })).0);
    }
    // their place on the station's own ways has waited long enough itself
    g.hear(down(100.), Some((-4., true)), 60.);
    assert_eq!(g.level(), Some(-4.));
}

/// Between two levels the sensors are silent, and just there the walk comes to its next one: that is news, and no going
/// back.
#[test]
fn the_walk_goes_on_where_the_sensors_are_silent() {
    let (mut g, mut shown) = (Guide::default(), vec![]);
    let mut go = |m: f64, indoor: Option<f64>, now: f64| {
        if g.hear(down(m), indoor.map(|l| (l, false)), now) {
            shown.extend(g.level());
        }
    };
    for n in (0..8).map(f64::from) {
        go(20. + n, Some(0.), n);
    }
    for n in (0..8).map(f64::from) {
        go(56. + n * 2., None, 8. + n);
    }
    for n in (0..8).map(f64::from) {
        go(90. + n, Some(-2.), 20. + n);
    }
    // (they are down already, and the place of the phone lags behind)
    for n in (0..8).map(f64::from) {
        go(120., Some(-4.), 30. + n);
    }
    for n in (0..8).map(f64::from) {
        go(125., None, 38. + n);
    }
    go(160., None, 47.);
    assert_eq!(shown, [0., -2., -4.]);
}

/// A new walk in the same step begins where they are: what was behind them on the old one is not on this one.
#[test]
fn another_walk_in_the_same_step_begins_anew() {
    let mut g = Guide::default();
    g.go(down(100.));
    let new = |m: f64| {
        let way = json!({"start": -2, "changes": [{"from": 90, "to": 110, "start": -2, "end": -4}]});
        json!({"step": "3", "followed": true, "metres": m, "walk": {"way": way, "span": [0, 200]}})
    };
    assert!(!g.go(new(5.)) && g.level() == Some(-2.), "it would be −4 with one change behind them");
    assert!(g.go(new(105.)) && g.level() == Some(-4.));
}

#[test]
fn what_is_chosen_by_hand_holds_until_the_next_step() {
    let mut g = Guide::default();
    g.go(down(10.));
    g.choose(Some(-4.));
    assert!(g.said.by_hand && !g.go(down(70.)) && g.level() == Some(-4.) && g.said.own == Some(-2.));
    // for a moment nothing is known of the step: what was chosen stays chosen
    g.go(Value::Null);
    assert!(g.level() == Some(-4.) && g.said.by_hand && g.said.here.is_none());
    g.go(down(70.));
    // the one they are on: by itself again
    g.choose(Some(-2.));
    assert!(!g.said.by_hand && g.level() == Some(-2.));
    assert!(g.go(down(160.)) && g.level() == Some(-4.));
    // from outside is a choice, too
    g.choose(None);
    assert!(g.level().is_none() && g.said.by_hand);
    let next = json!({"step": "4", "followed": true, "level": -4});
    assert!(g.go(next) && g.level() == Some(-4.) && !g.said.by_hand, "the next step");
}

#[test]
fn a_step_that_is_looked_at_shows_where_it_leads() {
    let mut g = Guide::default();
    let mut looked = down(0.);
    looked["followed"] = json!(false);
    g.go(looked);
    assert!(g.level() == Some(-4.) && g.said.here.is_none());
    g.go(Value::Null);
    assert!(g.level().is_none());
    // chosen with nothing going on: as long as the map is there
    g.choose(Some(-1.));
    assert!(!g.go(Value::Null) && g.level() == Some(-1.));
}

/// A journey's levels may be others than those one can choose.
#[test]
fn a_level_between_two_is_the_nearer_one() {
    let mut g = Guide::default();
    g.go(json!({"step": "1", "followed": true, "level": -1.4}));
    assert_eq!(g.level(), Some(-1.));
}
