use crate::houses::tests::{Town, STYLE};
use crate::mercator;
use glam::DVec2;

fn state(town: &mut Town) -> serde_json::Value {
    serde_json::from_str(&town.map.hit("scenery.dug", DVec2::ZERO).unwrap()).unwrap()
}
/// Pixels darker than the land, and of these the darkest.
fn dark(picture: &[u8]) -> (usize, u8) {
    let all = picture.chunks(4).map(|p| p[1]).filter(|g| *g < 235);
    all.fold((0, 255), |(n, least), g| (n + 1, least.min(g)))
}

/// A railway goes into a hill; the land there is a plane, eight metres over its rails.
#[test]
fn a_mouth_is_cut_into_the_land_of_the_tilted_map() {
    let Some(mut town) = Town::over(mercator(9.21785, 47.37479), 797, STYLE, |_| None) else { return };
    town.map.camera.bearing = -93.;
    town.map.camera.zoom = 18.5;
    let before = dark(&town.rest());
    let parts = town.asked.iter().filter(|a| a.starts_with("app:map/works.bin#")).count();
    assert_eq!(parts, 2, "the file's head, and the part of the region");
    let told = state(&mut town);
    assert!(told["squares"] == 1 && told["waits"] == 0 && told["triangles"].as_u64() > Some(1000), "{told}");
    assert!((2500..12_000).contains(&before.0) && before.1 < 160, "{before:?}");

    // From behind there is whole land up to the wall's top: nothing of the hole is seen through it.
    town.map.camera.bearing = 87.;
    let behind = dark(&town.rest());
    assert!(behind.0 < before.0 / 4 && behind.1 > before.1, "{behind:?}");

    // The flat map has its lines alone.
    town.map.touch.set_tilt(None);
    town.map.camera.pitch = 0.;
    assert_eq!(dark(&town.rest()).0, 0);
    assert_eq!(state(&mut town)["squares"], 0);
}
