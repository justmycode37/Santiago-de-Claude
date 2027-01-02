//! The live ones in a whole map: what it asks for them, what it does with the answers, and that the camera goes with them. When and for which box
//! they are asked for, and which of them stay, is tested where that is decided (`kante_rules`, vehicle_map/live).
use super::*;
use crate::map::Ask;
use crate::{Answer, TileId};
use base64::{engine::general_purpose::STANDARD as BASE64, Engine};
use kante_rules::vehicles::{samples, CALL};
use std::cell::RefCell;

const T: u32 = 1_798_900_000;
/// From Bern to Münsingen, a few metres off all tracks.
const BERN: [[f64; 2]; 4] = [[46.9489, 7.4391], [46.9530, 7.4600], [46.9300, 7.5000], [46.8730, 7.5600]];

thread_local!(static ENGINE: RefCell<Vec<u8>> = const { RefCell::new(vec![]) });
/// What the engine on the device says, and files of the survey.
fn files(address: &str) -> Option<Vec<u8>> {
    if address.starts_with(CALL) {
        return Some(ENGINE.with_borrow(Clone::clone));
    }
    let rails = address.strip_prefix("app:rails/")?;
    let dir = concat!(env!("CARGO_MANIFEST_DIR"), "/../../../../apps/ios/Santiago/Resources/Data/Map/");
    std::fs::read(format!("{dir}{rails}")).ok()
}
/// The place at a share of a way.
fn on(way: &[[f64; 2]], share: f64) -> [f64; 2] {
    let long = |p: &[[f64; 2]]| ((p[1][0] - p[0][0]) / 0.683).hypot(p[1][1] - p[0][1]);
    let mut left = way.windows(2).map(long).sum::<f64>() * share;
    for p in way.windows(2) {
        if left <= long(p) {
            return [0, 1].map(|i| p[0][i] + (p[1][i] - p[0][i]) * left / long(p));
        }
        left -= long(p)
    }
    way[way.len() - 1]
}
/// With a ground that has roads.
const ROADS: &str = r##"{"version":8,"sources":{"base":{"type":"vector","maxzoom":14,"tiles":["tile/{z}/{x}/{y}"]}},"layers":[
    {"id":"ground","type":"background","paint":{"background-color":"#f8f8f8"}},
    {"id":"road","type":"line","source":"base","source-layer":"transportation","paint":{"line-color":"#888888"}}]}"##;
fn town(at: [f64; 2], all: &[samples::Vehicle]) -> Option<Town> {
    ENGINE.set(samples::answer(T, all));
    let mut town = Town::over(mercator(at[1], at[0]), 500, ROADS, files)?;
    assert!(town.map.update("live", r#"{"on":true,"seen":"yes"}"#));
    Some(town)
}
fn run(town: &mut Town, seconds: f64) {
    (0..(seconds * 10.).round() as usize).for_each(|_| _ = town.frame())
}
fn told(town: &mut Town, of: &str) -> Value {
    town.map.hit(of, DVec2::NEG_ONE).map_or(Value::Null, |t| serde_json::from_str(&t).unwrap())
}
fn calls(town: &Town) -> usize {
    town.asked.iter().filter(|a| a.starts_with(CALL)).count()
}
/// It goes to the north through the town for ten minutes, five metres a second.
fn bus() -> samples::Vehicle {
    let [lon, lat] = lon_lat(crate::houses::tests::middle());
    let ends = [[lat - 0.0135, lon], [lat + 0.0135, lon]];
    samples::vehicle("a", samples::line(3, "B", "12"), ends, [T - 300, T + 300], 0.5)
}
fn middle() -> [f64; 2] {
    let [lon, lat] = lon_lat(crate::houses::tests::middle());
    [lat, lon]
}

#[test]
fn a_map_asks_the_engine_and_draws_who_is_there() {
    let Some(mut town) = town(middle(), &[bus()]) else { return };
    run(&mut town, 0.3);
    assert_eq!(calls(&town), 1);
    // (no tile tells where its road is: it goes as it was sent after a moment)
    run(&mut town, 3.);
    let seen = told(&mut town, "vehicles");
    assert_eq!((seen[0]["id"].as_str(), seen[0]["headsign"].as_str()), (Some("a|20270102"), Some("Thun")), "{seen}");
    assert!(seen[0]["label"] == "12" && seen[0]["badge"].is_array());
    assert!(town.map.live.has_changed() && !town.map.live.has_changed());
    let one = told(&mut town, "vehicles.a|20270102");
    assert!(one["vehicle"].is_string() && one["stale"] == false, "{one}");
    assert!(town.map.due().is_some_and(|at| at < town.now + 1.), "it goes on by itself");
    // What they wait for does not keep the map from being whole.
    while let Some(Ask::Drop { .. }) = town.map.asks().pop() {}
    assert!(town.map.is_whole());
    assert!(town.map.update("live", r#"{"seen":"no"}"#));
    run(&mut town, 20.);
    assert_eq!((calls(&town), told(&mut town, "vehicles")), (1, json!([])));
}

/// The camera is where the vehicle is drawn in the same frame: one ahead of the other would be seen as a tremble.
#[test]
fn the_camera_is_with_the_one_it_follows_in_every_frame() {
    let Some(mut town) = town(middle(), &[bus()]) else { return };
    run(&mut town, 3.);
    assert!(town.map.update("along", r#"{"follow":{"who":"vehicle","id":"a|20270102"}}"#));
    run(&mut town, 4.);
    let mut was = town.map.camera.middle;
    for _ in 0..30 {
        town.frame();
        let at = town.map.live.rows().next().map(|r| mercator(r.at[1], r.at[0])).unwrap();
        let off = (town.map.camera.middle - at).length() * town.map.camera.world();
        assert!(off < 0.3, "{off} points beside it");
        assert!(town.map.camera.middle != was, "it goes");
        was = town.map.camera.middle;
    }
    // The card of another one says where it is in the same words, and it does not go out of sight.
    assert_eq!(told(&mut town, "vehicles")[0]["id"], "a|20270102");
}

#[test]
fn a_train_is_on_its_tracks_from_the_first_moment() {
    let mut train = samples::vehicle("a", samples::line(1, "S", "1"), [BERN[0], BERN[3]], [T - 60, T + 540], 0.1);
    samples::along(&mut train, &BERN);
    let Some(mut town) = town(on(&BERN, 0.101), &[train]) else { return };
    town.map.camera.zoom = 15.;
    for _ in 0..25 {
        town.frame();
        let near = town.map.hit("vehicles.near", DVec2::new(BERN[1][1], BERN[1][0])).unwrap();
        if town.map.live.rows().next().is_some() {
            assert!(near.contains(r#""survey":{"#), "{}", &near[..200]);
            assert!(town.asked.contains("app:rails/platform-tracks.bin"));
            return;
        }
    }
    panic!("it never came")
}

/// The map has loaded the tile itself: nobody is asked for it once more.
#[test]
fn a_bus_finds_its_road_in_the_tiles_of_the_map() {
    let told_of: Value = serde_json::from_str(include_str!("../../../../rules/tests/roads/laid.json")).unwrap();
    let way: Vec<[f64; 2]> = serde_json::from_value(told_of["ways"][0]["way"].clone()).unwrap();
    let mut bus =
        samples::vehicle("a", samples::line(3, "B", "12"), [way[0], way[way.len() - 1]], [T - 50, T + 50], 0.5);
    samples::along(&mut bus, &way);
    ENGINE.set(samples::answer(T, &[bus]));
    let here = on(&way, 0.51);
    let tiles = |address: &str| {
        let told_of: Value = serde_json::from_str(include_str!("../../../../rules/tests/roads/laid.json")).unwrap();
        let here = format!("tile/14/{}/{}", told_of["tile"][0], told_of["tile"][1]);
        if address == here {
            BASE64.decode(told_of["file"].as_str()?).ok()
        } else {
            files(address)
        }
    };
    let Some(mut town) = Town::over(mercator(here[1], here[0]), 500, ROADS, tiles) else { return };
    assert!(town.map.update("live", r#"{"on":true,"seen":"yes"}"#));
    let tile = TileId {
        z: 14,
        x: told_of["tile"][0].as_u64().unwrap() as u32,
        y: told_of["tile"][1].as_u64().unwrap() as u32,
    };
    let mut times = 0;
    for _ in 0..20 {
        town.map.step(town.now);
        town.now += 0.1;
        for ask in town.map.asks() {
            let Ask::Fetch { id, address } = ask else { continue };
            times += usize::from(address == format!("tile/14/{}/{}", tile.x, tile.y));
            let file = if address.contains("mapterhorn") { None } else { tiles(&address) };
            town.map.answer(id, file.map_or(Answer::Nothing, Answer::File))
        }
        while let Some(job) = town.map.job() {
            town.map.built(job.stamp, job.id, job.run())
        }
    }
    assert_eq!(times, 1);
    assert!(town.map.live.tiles().is_empty());
    // (long before one without a road would be drawn)
    assert!(town.map.live.rows().next().is_some());
}
