use crate::houses::tests::{dots, others, Town, SIZE};
use crate::mercator;
use glam::DVec2;
use serde_json::{json, Value};

const STYLE: &str = r##"{"version":8,"sources":{},"layers":[
    {"id":"ground","type":"background","paint":{"background-color":"#f8f8f8"}}]}"##;

/// A map with nothing but its land, over a place of a station whose levels can be looked at.
fn over(at: [f64; 2], metres: u32) -> Option<Town> {
    let mut town = Town::over(mercator(at[0], at[1]), metres, STYLE, |_| None)?;
    assert!(town.map.update("levels", &json!({"on": true}).to_string()));
    Some(town)
}
fn say(town: &mut Town, channel: &str, what: Value) -> Vec<u8> {
    assert!(town.map.update(channel, &what.to_string()), "{what}");
    town.rest()
}
fn choose(town: &mut Town, station: &str, level: impl Into<Value>) -> Vec<u8> {
    let level: Value = level.into();
    say(town, "levels.choice", json!({"choice": {"station": station, "level": level}}))
}
const OLTEN: [f64; 2] = [7.9078, 47.352];

#[test]
fn a_level_opens_when_it_is_chosen_and_closes_without_a_trace() {
    let Some(mut town) = over(OLTEN, 400) else { return };
    let before = town.rest();
    let state = town.state_of("levels");
    assert_eq!((&state["station"]["key"], &state["level"]), (&json!("olten"), &Value::Null));
    let is_hidden = |town: &Town| town.map.spot(mercator(OLTEN[0], OLTEN[1])).unwrap().1;
    assert!(!is_hidden(&town));
    let sources = state["station"]["sources"].as_array().unwrap();
    assert_eq!(sources.iter().filter(|s| **s == json!("© OpenStreetMap contributors")).count(), 1);
    let ids: Vec<_> =
        state["station"]["floors"].as_array().unwrap().iter().map(|f| f["id"].as_f64().unwrap()).collect();
    assert!(ids.len() > 1 && ids.is_sorted_by(|a, b| a > b), "{ids:?}");
    let all = (SIZE[0] * SIZE[1]) as usize;
    let mut last = before.clone();
    for level in [0, -1] {
        let open = choose(&mut town, "olten", level);
        assert_eq!(town.state_of("levels")["level"], json!(f64::from(level)));
        // (it fills most of the picture)
        assert!(others(&last, &open) > all / 2, "{level}: {} of {all}", others(&last, &open));
        last = open;
        // (what a host has on the ground there is out of sight)
        assert!(is_hidden(&town));
    }
    let closed = choose(&mut town, "olten", Value::Null);
    assert_eq!(others(&before, &closed), 0);
}

#[test]
fn a_level_is_seen_on_the_flat_map_too_and_goes_with_its_station() {
    let Some(mut town) = over(OLTEN, 400) else { return };
    town.map.camera.pitch = 0.;
    town.map.update("land", "false");
    let before = town.rest();
    let open = choose(&mut town, "olten", -1);
    assert!(others(&before, &open) > before.len() / 8);
    town.map.camera.middle = mercator(7.95, 47.40);
    assert_eq!(others(&before, &town.rest()), 0);
    assert_eq!(town.state_of("levels")["station"], Value::Null);
}

/// What can be read or tapped on the map.
fn marks(town: &mut Town) -> Vec<Value> {
    serde_json::from_str(&town.map.hit("transit", DVec2::splat(-1.)).unwrap()).unwrap()
}

#[test]
fn a_platforms_sign_is_tapped_and_the_journeys_board_takes_its_place() {
    let Some(mut town) = over(OLTEN, 400) else { return };
    say(&mut town, "transit.words", json!({"words": {"platform": "Gleis"}}));
    choose(&mut town, "olten", 0);
    let of = |marks: &[Value], platform: &str| -> Vec<Value> {
        marks.iter().filter(|m| m["platform"] == json!(platform)).cloned().collect()
    };
    let all = marks(&mut town);
    let sign = all.iter().find(|m| m["kind"] == json!("call") && m["platform"] != json!("")).expect("there is one");
    let platform = sign["platform"].as_str().unwrap().to_owned();
    assert_eq!((&sign["id"], &sign["spoken"]), (&json!("8500218"), &json!(format!("Gleis {platform}"))));
    let r: Vec<_> = sign["rect"].as_array().unwrap().iter().map(|v| v.as_f64().unwrap()).collect();
    let hit = town.map.hit("transit", DVec2::new((r[0] + r[2]) / 2., (r[1] + r[3]) / 2.)).unwrap();
    assert_eq!(serde_json::from_str::<Value>(&hit).unwrap()["platform"], json!(platform));

    let call = |at: &Value, platform: &str| json!({"at": at, "id": "a", "name": "", "platform": platform});
    let ride =
        json!({"step": 0, "kind": "ride", "calls": [call(&sign["at"], &platform), call(&json!([7.95, 47.4]), "")]});
    say(&mut town, "transit.route", json!({"route": [ride]}));
    let boards = of(&marks(&mut town), &platform);
    assert!(!boards.is_empty() && boards.iter().all(|m| m["id"] == json!("a")), "{boards:?}");
    say(&mut town, "transit.route", json!({"route": []}));
    choose(&mut town, "olten", Value::Null);
    assert!(of(&marks(&mut town), &platform).is_empty());
}

#[test]
fn a_walk_is_seen_on_the_level_it_is_on() {
    let Some(mut town) = over(OLTEN, 400) else { return };
    let line: Vec<_> = (0..11).map(|i| json!([7.9078, 47.352 + f64::from(i) * 2e-5])).collect();
    let walk = |level: f64| json!({"route": [{"step": 0, "kind": "walk", "path": line, "levels": vec![level; 11]}]});
    // (one is at its start, so there is no pin)
    say(&mut town, "transit.location", json!({"location": OLTEN}));
    let bare = choose(&mut town, "olten", -1);
    let below = say(&mut town, "transit.route", walk(-1.));
    assert!(others(&bare, &below) > 100);
    assert_eq!(others(&bare, &say(&mut town, "transit.route", walk(0.))), 0);
    let above = choose(&mut town, "olten", 0);
    assert!(others(&above, &say(&mut town, "transit.route", json!({"route": []}))) > 100);
}

#[test]
fn it_goes_where_the_traveller_does_and_stays_where_somebody_looks() {
    let Some(mut town) = over(OLTEN, 400) else { return };
    town.rest();
    // From the platforms down into the underpass, the stairs in the middle of 100 metres.
    let line: Vec<_> = (0..11).map(|i| json!([7.9078, 47.352 + f64::from(i) * 9e-5])).collect();
    let levels = [0., 0., 0., 0., -0.3, -0.6, -1., -1., -1., -1., -1.];
    let walk = |town: &mut Town, step: &str, metres: f64| {
        let play =
            json!({"step": step, "followed": true, "metres": metres, "walk": [{"line": line, "levels": levels}]});
        say(town, "levels.play", json!({"play": play}));
        let state = town.state_of("levels");
        [&state["level"], &state["here"]].map(Value::as_f64)
    };
    assert_eq!(walk(&mut town, "0", 5.), [Some(0.); 2]);
    assert_eq!(walk(&mut town, "0", 70.), [Some(-1.); 2]);
    choose(&mut town, "olten", 0);
    assert_eq!(walk(&mut town, "0", 80.), [Some(0.), Some(-1.)]);
    assert_eq!(walk(&mut town, "1", 80.), [Some(-1.); 2]);
    say(&mut town, "levels.play", json!({"play": null}));
    assert_eq!(town.state_of("levels")["level"], Value::Null);
}

#[test]
fn a_train_is_seen_whole_on_its_own_level_alone() {
    let Some(mut town) = over([8.538723, 47.378091], 250) else { return };
    // On the tracks of Löwenstrasse, in a tunnel, and nobody has said how deep that is.
    let row = json!({"id": "a", "mode": 1, "at": [47.378142, 8.538578], "colors": [0xff0000, 0xffffff, 0xff0000, 0xff0000], "strength": 1,
        "make": {"parts": [24], "gap": 1, "width": 2.9, "cabs": 0}, "cars": [[[47.378142, 8.538578], [47.378039, 8.538867]]], "tunnel": [true]});
    say(&mut town, "vehicles", json!({"rows": [row]}));
    // How red the picture is: its body on its own level, and hardly there under another one.
    let mut red = |level: i32| {
        let picture = choose(&mut town, "zurich", level);
        picture.chunks(4).map(|c| u64::from(c[0].saturating_sub(c[1]))).filter(|by| *by > 100).count()
    };
    let (own, above) = (red(-5), red(-1));
    assert!(own > above + 300, "{own} {above}");
}

#[test]
fn from_far_away_platforms_have_whole_edges() {
    let dark = STYLE.replace("#f8f8f8", "#151515");
    let Some(mut town) = Town::over(mercator(8.5380, 47.3782), 400, &dark, |_| None) else { return };
    assert!(town.map.update("levels", &json!({"on": true}).to_string()));
    town.map.camera.zoom = 16.5;
    let broken = dots(&choose(&mut town, "zurich", 0));
    assert!(broken < 0.1, "{broken}");
}

#[test]
fn from_far_away_floors_have_whole_edges() {
    let Some(mut town) = Town::over(mercator(8.5345, 47.3776), 413, STYLE, |_| None) else { return };
    assert!(town.map.update("levels", &json!({"on": true}).to_string()));
    (town.map.camera.zoom, town.map.camera.pitch, town.map.camera.bearing) = (16., 50., 20.);
    let picture = choose(&mut town, "zurich", 0);
    // One floor lies by itself. Its right side is a line on each row: all of what a line is, not the part of it that happens
    // to lie on a pixel.
    let line = |y: usize| {
        (112..160).map(|x| (240. - f64::from(picture[(y * SIZE[0] as usize + x) * 4 + 1])).max(0.)).sum::<f64>()
    };
    let rows: Vec<f64> = (104..130).map(line).collect();
    assert!(rows.iter().all(|r| *r > 80.), "{rows:?}");
}
