use crate::houses::tests::{others, Town, STYLE};
use crate::mercator;
use glam::DVec2;

fn state(town: &mut Town) -> serde_json::Value {
    serde_json::from_str(&town.map.hit("scenery.bridges", DVec2::ZERO).unwrap()).unwrap()
}

/// Rails over a street in Zug.
#[test]
fn a_bridge_stands_on_the_tilted_map_in_the_place_of_its_line() {
    let zug = mercator(8.51651, 47.17995);
    let Some(mut town) = Town::over(zug, 418, STYLE, |_| None) else { return };
    let with = town.rest();
    let told = state(&mut town);
    assert!(told["squares"] == 1 && told["waits"] == 0 && told["triangles"].as_u64() > Some(2000), "{told}");
    let cells = town.map.camera.tiles(16);
    assert!(cells.iter().all(|c| town
        .map
        .gpu
        .stage
        .bridged
        .iter()
        .any(|b| b.up_to(c.z.min(b.z)) == c.up_to(c.z.min(b.z)))));

    // On the flat map, and while a journey is looked at, there are the lines alone.
    town.map.touch.set_tilt(None);
    town.map.camera.pitch = 0.;
    let flat = town.rest();
    assert_eq!(state(&mut town)["squares"], 0);
    assert!(town.map.gpu.stage.bridged.is_empty());
    let paper = |p: &[u8]| p.chunks(4).filter(|p| p[..3] == flat[..3]).count();
    assert!(paper(&flat) == 256 * 256 && paper(&with) < 256 * 256 - 4000, "{}", paper(&with));
}

/// The Mittlere Brücke in Basel, and the plain one where the models are not wanted.
#[test]
fn a_landmark_takes_the_place_of_the_bridge_it_stands_for() {
    let Some(mut town) = Town::over(mercator(7.5897, 47.56014), 246, STYLE, |_| None) else { return };
    let (plain, before) = (town.rest(), state(&mut town));
    let model = town.told(r#"{"houses":true}"#);
    let after = state(&mut town);
    let count = |s: &serde_json::Value| s["triangles"].as_u64().unwrap();
    assert!(count(&after) + 200 < count(&before), "{before} {after}");
    assert!(others(&plain, &model) > 2000);
    let again = town.told(r#"{"houses":false}"#);
    assert!(state(&mut town) == before && others(&plain, &again) < 50, "{}", others(&plain, &again));
}
