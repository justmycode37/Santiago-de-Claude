use super::chip::{plan, NEVER};
use super::signs;
use crate::houses::tests::{dots, others, Town, SIZE};
use glam::DVec2;
use kante_station::architecture::viewer::camera::CutPiece;
use kante_station::library::{Load, Record};
use serde_json::{json, Value};

const LIGHT: &str = r##"{"version":8,"sources":{},"layers":[
    {"id":"ground","type":"background","paint":{"background-color":"#f8f8f8"}}]}"##;
const DARK: &str = r##"{"version":8,"sources":{},"layers":[
    {"id":"ground","type":"background","paint":{"background-color":"#151515"}}]}"##;

/// What the rules answer, as a host asks them (`kante_rules::answer`).
fn rules(question: Value) -> Value {
    let mut answer: Value = serde_json::from_str(&kante_rules::answer(&question.to_string())).unwrap();
    assert!(answer.get("is").is_some(), "{question}: {answer}");
    answer["is"].take()
}
fn number(key: &str) -> u64 {
    let read = |end: &str| {
        let folder = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../../../../data/stations3d");
        Record::Text(std::fs::read_to_string(folder.join(format!("{key}{end}"))).unwrap())
    };
    Load::Station { model: read(".js"), solid: Some(read(".solid.js")) }.open().unwrap()
}
/// A way from one platform to another one.
fn way(key: &str, from: &str, to: &str, prefs: Value) -> Value {
    let end = |platform| json!({"stop": {"ref": platform}});
    let ask = json!({"id": number(key), "what": "steps", "from": end(from), "to": end(to), "prefs": prefs});
    let mut answer = rules(json!({"station-steps": {"ask": ask}}));
    assert!(answer["directions"].is_object(), "{answer}");
    answer["directions"].take()
}
/// A train of a few coaches where a way ends.
fn train(key: &str, platform: &str) -> Value {
    let coaches = json!([{"kind": "loco", "sectors": ["A"]}, {"kind": "coach", "cls": 1, "sectors": ["A"]},
        {"kind": "coach", "cls": 2, "recommended": true, "sectors": ["B"]}, {"kind": "restaurant", "sectors": ["B"]},
        {"kind": "coach", "cls": 2, "closed": true, "sectors": ["C"]}]);
    let from = json!({"ref": platform, "coaches": coaches});
    let ask = json!({"id": number(key), "what": "train", "from": from});
    let mut layout = rules(json!({"ways": {"ask": ask}}))["layout"].take();
    for car in layout["cars"].as_array_mut().unwrap() {
        car["coach"] = coaches[car["idx"].as_u64().unwrap() as usize].clone();
    }
    let doors = |c: &Value| c["doors"].as_array().unwrap().first().cloned();
    let door = layout["cars"].as_array().unwrap().iter().find_map(doors).expect("a door");
    let door = json!({"xy": door["xy"], "inside": door["inside"]});
    json!({"role": "board", "targets": [2], "door": door, "layout": layout, "title": "IC 5"})
}

/// What was seen, for whoever wants to look at it (`SEE=<folder>`).
fn keep(name: &str, picture: &[u8]) {
    let Ok(folder) = std::env::var("SEE") else { return };
    let file = std::fs::File::create(format!("{folder}/{name}.png")).unwrap();
    let mut image = png::Encoder::new(file, SIZE[0], SIZE[1]);
    image.set_color(png::ColorType::Rgba);
    image.write_header().unwrap().write_image_data(picture).unwrap();
}

fn what_name() -> String {
    std::thread::current().name().unwrap_or_default().rsplit("::").next().unwrap_or_default().chars().take(14).collect()
}

struct View(Town, u64);
impl View {
    fn of(key: &str, style: &str) -> Option<Self> {
        let mut view = Self(Town::over(DVec2::splat(0.5), 0, style, |_| None)?, 0);
        view.say("station", json!({"open": {"key": key}}));
        Some(view)
    }
    fn say(&mut self, channel: &str, what: Value) {
        if let Err(e) = serde_json::from_value::<super::Update>(what.clone()) {
            panic!("{channel}: {e}");
        }
        assert!(self.0.map.update(channel, &what.to_string()), "{what}");
    }
    fn way(&mut self, route: &Value) -> Vec<u8> {
        self.1 += 1;
        self.say("station.way", json!({"way": {"n": self.1, "route": route}}));
        self.0.rest()
    }
    fn act(&mut self, what: Value) {
        self.1 += 1;
        self.say("station.do", json!({"do": {"n": self.1, "what": what}}));
    }
    /// The same, and the picture once it is done.
    fn see(&mut self, what: Value) -> Vec<u8> {
        self.act(what);
        let picture = self.0.rest();
        keep(&format!("{}-{}", what_name(), self.1), &picture);
        picture
    }
    fn state(&mut self) -> Value {
        self.0.state_of("station")
    }
    fn hand(&mut self, from: [f64; 2], by: [f64; 2]) {
        let at = |k: f64| DVec2::from(from) + DVec2::from(by) * k;
        let (map, now) = (&mut self.0.map, self.0.now);
        map.touch.down(&map.camera, 1, at(0.), now, false);
        for k in 1..=5 {
            map.touch.moved(&mut map.camera, 1, at(f64::from(k) / 5.), now + f64::from(k) * 0.01);
        }
        map.touch.up(&mut map.camera, 1, now + 0.5);
    }
}
const ALL: usize = (SIZE[0] * SIZE[1]) as usize;

#[test]
fn a_station_is_shown_whole_by_floors_and_in_both_lights() {
    let Some(mut light) = View::of("olten", LIGHT) else { return };
    let whole = light.0.rest();
    keep("whole", &whole);
    let state = light.state();
    assert_eq!((&state["ready"], &state["step"], &state["floor"]), (&json!(true), &Value::Null, &Value::Null));
    assert_eq!((&state["hasBuildings"], &state["failed"]), (&json!(true), &Value::Null));
    let floors = state["levels"].as_array().unwrap();
    assert!(floors.len() > 1 && floors.iter().any(|f| f["tag"] == "−1"), "{floors:?}");
    // (more than the sky behind it)
    let sky = whole[..4].to_vec();
    assert!(whole.as_chunks::<4>().0.iter().filter(|p| **p != *sky).count() > ALL / 6);
    let below = light.see(json!({"floor": -1}));
    assert_eq!(light.state()["floor"], json!(-1.));
    assert!(others(&whole, &below) > ALL / 8);
    assert!(others(&whole, &light.see(json!("whole"))) < ALL / 50);
    light.say("station.how", json!({"how": {"buildings": true}}));
    assert!(others(&whole, &light.0.rest()) > ALL / 40);
    drop(light);
    let mut dark = View::of("olten", DARK).unwrap();
    assert!(others(&whole, &dark.0.rest()) > ALL * 9 / 10);
}

/// A station of a kilometre with nothing but tracks and houses' outlines, which go every way.
fn lines_alone(address: &str) -> Option<Vec<u8>> {
    let track = |i: i32| {
        let y = f64::from(i) * 90.;
        json!({"level": 0, "z": 0, "line": [[-600, y * 1.5 - 60.], [600, y - 20. * f64::from(i)]]})
    };
    let house = |i: i32| {
        let [x, y] = [f64::from(i) * 200., 480. + 30. * f64::from(i)];
        json!({"kind": "building", "name": "", "base": 0, "top": 9,
            "ring": [[x, y], [x + 120., y + 35.], [x + 90., y + 160.], [x - 30., y + 120.]]})
    };
    let (tracks, shell): (Vec<_>, Vec<_>) = ((-4..5).map(track).collect(), (-3..3).map(house).collect());
    // And another with a kerb, between two bits of track.
    let kerb = json!({"level": 0, "z": 0, "kind": "edge", "line": [[-60, -400], [60, 500]]});
    let bit = |x: i32| json!({"level": 0, "z": 0, "line": [[x, 0], [x + 9, 0]]});
    let levels = json!([{"id": 0, "z": 0, "name": ""}]);
    let name = address.strip_prefix("app:stations3d/")?;
    let (key, end) = name.split_at(name.find('.')?);
    let (tracks, shell, walls) = match key {
        "lines" => (tracks, shell, vec![]),
        "kerb" => (vec![bit(-600), bit(590)], vec![], vec![kerb]),
        _ => return None,
    };
    let file = match end {
        ".js" => json!({"key": key, "origin": [8, 47], "bbox": [-600, -600, 600, 700], "levels": levels,
            "heights": [[0, 0]], "graph": {"nodes": [], "edges": []}}),
        _ => json!({"key": key, "levels": levels, "slabs": [], "walls": walls, "rooms": [], "connectors": [],
            "labels": [], "tracks": tracks, "shell": shell}),
    };
    Some(file.to_string().into_bytes())
}
/// How much the only line in the middle of a picture, which goes across, changes on its way: 0 is evenly dark.
fn unevenness(picture: &[u8]) -> f64 {
    let [w, h] = SIZE.map(|n| n as usize);
    let sky = f64::from(picture[1]);
    let of_column = |x: usize| (0..h).map(|y| (f64::from(picture[(y * w + x) * 4 + 1]) - sky).abs()).sum::<f64>();
    let all: Vec<f64> = (w * 2 / 5..w * 3 / 5).map(of_column).collect();
    let mean = all.iter().sum::<f64>() / all.len() as f64;
    assert!(mean > 5., "no line: {mean}");
    (all.iter().map(|c| (c - mean).powi(2)).sum::<f64>() / all.len() as f64).sqrt() / mean
}
#[test]
fn from_far_away_its_tracks_and_outlines_are_whole_lines() {
    for style in [LIGHT, DARK] {
        let Some(town) = Town::over(DVec2::splat(0.5), 0, style, lines_alone) else { return };
        let mut view = View(town, 0);
        for ratio in [1., 3.] {
            let [w, h] = SIZE.map(|n| f64::from(n) / ratio);
            view.0.map.resize(w, h, ratio);
            view.say("station", json!({"open": {"key": "lines"}}));
            let broken = dots(&view.see(json!("whole")));
            assert!(broken < 0.09, "{ratio}: {broken}");
            view.say("station", json!({"open": {"key": "kerb"}}));
            let picture = view.see(json!("whole"));
            keep(&format!("kerb-{}-{ratio}", style == DARK), &picture);
            let uneven = unevenness(&picture);
            assert!(uneven < 0.08, "{ratio}: {uneven}");
        }
    }
}

#[test]
fn a_small_one_is_drawn_from_its_plan_and_one_without_files_says_so() {
    let Some(mut small) = View::of("rail-8503016", LIGHT) else { return };
    let picture = small.0.rest();
    keep("small", &picture);
    assert_eq!((&small.state()["failed"], &small.state()["ready"]), (&Value::Null, &json!(true)));
    let sky = picture[..4].to_vec();
    assert!(picture.as_chunks::<4>().0.iter().filter(|p| **p != *sky).count() > ALL / 50);
    drop(small);
    let mut none = View::of("nowhere", LIGHT).unwrap();
    none.0.rest();
    assert_eq!(none.state()["ready"], json!(false));
    assert!(none.state()["failed"].is_string());
}

#[test]
fn one_goes_through_the_way_step_by_step_and_it_plays() {
    let Some(mut view) = View::of("olten", LIGHT) else { return };
    let route = way("olten", "2", "7", json!({}));
    let last = route["steps"].as_array().unwrap().len() - 1;
    assert!(last > 1);
    let whole = view.way(&route);
    assert_eq!((view.state()["way"].clone(), view.state()["focused"].clone()), (json!(1), json!(true)));
    let first = view.see(json!("next"));
    assert_eq!(view.state()["step"], json!(0));
    assert!(others(&whole, &first) > ALL / 4);
    view.see(json!("next"));
    assert!(others(&first, &view.see(json!("previous"))) < ALL / 50);
    assert!(others(&whole, &view.see(json!("previous"))) < ALL / 50);

    view.act(json!("play"));
    let mut seen = vec![];
    for _ in 0..600 {
        view.0.frame();
        let state = view.state();
        if seen.last() != Some(&state["step"]) {
            seen.push(state["step"].clone());
        }
        if seen.len() > 1 && state["playing"] == json!(false) {
            break;
        }
    }
    seen.retain(|s| !s.is_null());
    assert_eq!(seen, (0..=last).map(|i| json!(i)).collect::<Vec<_>>());
    // A hand that comes down stops it, and what was moved can be put back.
    let end = view.0.rest();
    view.hand([128., 128.], [40., 0.]);
    let moved = view.0.rest();
    assert_eq!(view.state()["moved"], json!(true));
    assert!(others(&end, &moved) > ALL / 8);
    assert!(others(&end, &view.see(json!("recentre"))) < ALL / 100);
}

#[test]
fn one_stands_in_the_station_and_turns_ones_head() {
    let Some(mut view) = View::of("olten", LIGHT) else { return };
    let route = way("olten", "2", "7", json!({"stepFree": true}));
    let lift = route["steps"].as_array().unwrap().iter().position(|s| s["kind"] == "elevator").expect("a lift");
    let above = view.way(&route);
    let stands = view.see(json!({"eye": true}));
    assert_eq!((view.state()["eye"].clone(), view.state()["step"].clone()), (json!(true), json!(0)));
    assert!(others(&above, &stands) > ALL * 3 / 4);
    view.hand([128., 128.], [60., 0.]);
    assert!(others(&stands, &view.0.rest()) > ALL / 3);
    // It plays, and in the lift one sees at which floor it is.
    view.act(json!({"step": lift - 1}));
    view.act(json!("play"));
    let mut floors = vec![];
    for _ in 0..600 {
        view.0.frame();
        let state = view.state();
        if let Some(now) = state["lift"]["now"].as_str() {
            floors.push(now.to_owned());
        }
        if state["step"].as_u64() > Some(lift as u64) {
            break;
        }
    }
    floors.dedup();
    assert!(floors.len() > 1, "{floors:?}");
    view.see(json!("whole"));
    assert_eq!((view.state()["eye"].clone(), view.state()["step"].clone()), (json!(false), Value::Null));
}

#[test]
fn trains_stand_at_their_platforms() {
    let Some(mut view) = View::of("olten", LIGHT) else { return };
    let route = way("olten", "2", "7", json!({}));
    view.way(&route);
    let empty = view.see(json!("whole"));
    // (the picture makes room for it by itself, but not for whoever goes on at that moment)
    view.act(json!({"step": 1}));
    view.say("station.trains", json!({"trains": [train("olten", "7")]}));
    view.0.frame();
    assert_eq!(view.state()["step"], json!(1));
    view.act(json!("whole"));
    // (it shimmers, so it is never at rest)
    for _ in 0..20 {
        view.0.frame();
    }
    assert!(others(&empty, &view.0.read()) > ALL / 50);
    view.say("station.trains", json!({"trains": []}));
    assert!(others(&empty, &view.see(json!("whole"))) < ALL / 50);
}

#[test]
fn a_finger_finds_platforms_and_the_coaches_one_looks_at() {
    let Some(mut view) = View::of("olten", LIGHT) else { return };
    view.0.rest();
    let under = |view: &mut View| -> Vec<Value> {
        let spots = (0..256).map(|i| DVec2::new(f64::from(i % 16) + 0.5, f64::from(i / 16) + 0.5) * 16.);
        spots.filter_map(|at| serde_json::from_str(&view.0.map.hit("station", at)?).ok()).collect()
    };
    let is_at = |hits: &[Value], platform: &str| {
        hits.iter().any(|h| h["platforms"].as_array().is_some_and(|all| all.contains(&json!(platform))))
    };
    let whole = under(&mut view);
    assert!(is_at(&whole, "7") && whole.iter().all(|h| h["at"].is_array()), "{whole:?}");
    // What is over a floor is not there.
    view.see(json!({"floor": -1}));
    let below = under(&mut view);
    assert!(!below.is_empty() && below.iter().all(|h| h["level"].as_f64().unwrap() <= -0.9), "{below:?}");

    view.way(&way("olten", "2", "7", json!({})));
    view.say("station.trains", json!({"trains": [train("olten", "7")]}));
    view.act(json!({"step": 1}));
    view.act(json!({"train": [2]}));
    for _ in 0..60 {
        view.0.frame();
    }
    let state = view.state();
    assert_eq!((&state["train"], &state["step"]), (&json!([2]), &json!(1)));
    let middle: Value = serde_json::from_str(&view.0.map.hit("station", DVec2::splat(128.)).unwrap()).unwrap();
    assert_eq!(middle, json!({"coach": 2}));
    view.see(json!("station"));
    let state = view.state();
    assert_eq!((&state["train"], &state["step"], &state["all"]), (&Value::Null, &Value::Null, &json!(true)));
}

#[test]
fn one_strides_along_the_way_and_the_floors_can_be_as_high_as_they_are() {
    let Some(mut view) = View::of("olten", LIGHT) else { return };
    let tall = view.way(&way("olten", "2", "7", json!({})));
    assert_eq!(view.state()["cue"], Value::Null);
    view.say("station.how", json!({"how": {"flat": true}}));
    assert!(others(&tall, &view.0.rest()) > ALL / 8);
    let start = view.see(json!({"eye": true}));
    assert_eq!(view.state()["cue"], json!([0, 0.]));
    assert!(others(&start, &view.see(json!({"stride": 4}))) > ALL / 20);
    let first = view.state()["cue"].clone();
    view.see(json!({"stride": 3}));
    let second = view.state()["cue"].clone();
    assert_eq!(first[0], second[0]);
    assert!((first[1].as_f64().unwrap() - second[1].as_f64().unwrap() - 3.).abs() <= 1., "{first} {second}");
    view.see(json!({"stride": -400}));
    assert_eq!(view.state()["cue"], json!([0, 0.]));
}

#[test]
fn the_step_goes_with_the_one_who_walks_it() {
    let Some(mut view) = View::of("olten", LIGHT) else { return };
    let route = way("olten", "2", "7", json!({}));
    view.way(&route);
    let before = view.see(json!("next"));
    let step = &route["steps"][1];
    let [x, y, level] =
        [0, 1, 2].map(|i| route["points"][step["to"].as_u64().unwrap() as usize - 1][i].as_f64().unwrap());
    for _ in 0..300 {
        // (whoever has just chosen a step goes on seeing it)
        view.0.frame();
    }
    for _ in 0..3 {
        view.say(
            "station.you",
            json!({"you": {"xy": [x, y], "level": level, "sure": true, "accuracy": 5, "heading": 90}}),
        );
        view.0.rest();
    }
    let state = view.state();
    assert_eq!((&state["step"], &state["you"]["onWay"]), (&json!(1), &json!(true)), "{state}");
    assert_eq!(state["you"]["accuracy"], json!(5.));
    assert!(others(&before, &view.see(json!({"follow": true}))) > ALL / 10);
    assert_eq!(view.state()["following"], json!(true));
    view.say("station.you", json!({"you": {"xy": [9000, 0]}}));
    view.0.rest();
    assert!(view.state()["you"]["away"].as_f64().unwrap() > 8000.);
}

#[test]
fn every_word_can_be_said_in_another_language() {
    let Some(mut view) = View::of("olten", LIGHT) else { return };
    let before = view.0.rest();
    let words: Vec<String> = serde_json::from_str(&view.0.map.hit("station.words", DVec2::ZERO).unwrap()).unwrap();
    assert!(signs::WORDS.iter().all(|w| words.iter().any(|v| v == w)));
    let other: std::collections::HashMap<_, _> = words.iter().map(|w| (w, "Ä")).collect();
    view.say("station.words", json!({"words": other}));
    assert!(others(&before, &view.0.rest()) > 100);
}

#[test]
fn what_is_over_the_way_is_known_for_each_place() {
    let piece = CutPiece { a: [0., 0., 0.], b: [20., 0., 0.], y: 3., r: 5. };
    let cut = plan(&[piece]);
    let at = |x: f64, z: f64| {
        let [i, j] = [(x - cut.low[0]) / cut.metres, (z - cut.low[1]) / cut.metres].map(|v| v as usize);
        cut.texels[j * cut.size[0] + i]
    };
    assert_eq!(at(10., 0.)[0], 3.);
    assert!(at(10., 0.)[1] < -4.);
    assert!(at(10., 4.6)[0] > 3.5 && at(10., 7.)[0] > 6.);
    assert!((at(10., 7.)[1] - 2.).abs() < 0.7);
    assert_eq!(plan(&[]).texels, [[NEVER, 60.]]);
}
