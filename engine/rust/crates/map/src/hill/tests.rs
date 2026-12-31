use super::*;
use crate::gpu::tests::{alone, gpu};
use crate::map::{Answer, Ask, Map};
use crate::Camera;

const TILE: TileId = TileId { z: 14, x: 8551, y: 5789 };
const STREET_TILE: &[u8] = include_bytes!("../../../../../../shared/fixtures/swisstopo-vt-14-8551-5789.pbf");

/// Land that rises by `STEP` metres with each of its pixels to the east.
const STEP: f64 = 2.;
fn land_file() -> Vec<u8> {
    let height = |x: usize| 32768. + 500. + STEP * x as f64;
    let pixels: Vec<u8> = (0..land::SIDE * land::SIDE)
        .flat_map(|i| {
            let h = height(i % land::SIDE);
            [(h / 256.) as u8, (h % 256.) as u8, 0]
        })
        .collect();
    let mut out = vec![];
    let side = land::SIDE as u32;
    image_webp::WebPEncoder::new(&mut out).encode(&pixels, side, side, image_webp::ColorType::Rgb8).unwrap();
    out
}
/// Three places in the middle of the tile, a street's width apart, and 80 metres round them.
fn question() -> Json {
    let (low, side) = TILE.square();
    let [lon, lat] = lon_lat(low + side * DVec2::new(0.4, 0.5));
    let bounds = [[lon - 0.002, lat - 0.002], [lon + 0.002, lat + 0.002]];
    json!({"points": [[lon, lat], [lon + 0.0001, lat], [lon + 0.0002, lat]], "bounds": bounds})
}

#[test]
fn it_tells_heights_and_the_streets_near_by_once_all_is_there() {
    let _alone = alone();
    let Some(gpu) = gpu() else { return };
    let size = DVec2::splat(256.);
    let camera = Camera { middle: mercator(8.5, 47.4), zoom: 16., bearing: 0., pitch: 0., size, covered: [0.; 4] };
    let mut map = Map::new("light", camera, 1., gpu).unwrap();
    let rest = |map: &mut Map, streets: bool| {
        let mut asked = vec![];
        for i in 0..4 {
            map.step(f64::from(i) * 0.1);
            for ask in map.asks() {
                let Ask::Fetch { id, address } = ask else { continue };
                // (the map itself looks at another town, and has nothing there)
                let answer = if address.contains("mapterhorn") {
                    Answer::File(land_file())
                } else if address.contains("14/8551/5789") && streets {
                    Answer::File(STREET_TILE.to_vec())
                } else {
                    Answer::Nothing
                };
                asked.push(address);
                map.answer(id, answer);
            }
            while let Some(job) = map.job() {
                map.built(job.stamp, job.id, job.run());
            }
        }
        asked
    };
    assert!(map.update("hill", &question().to_string()));
    assert_eq!(map.hit("hill", DVec2::ZERO), None);
    let asked = rest(&mut map, true);
    assert_eq!(asked.iter().filter(|a| a.contains("mapterhorn")).count(), 1, "the flat map has none of its own");
    let told: Json = serde_json::from_str(&map.hit("hill", DVec2::ZERO).unwrap()).unwrap();
    let h: Vec<f64> = told["heights"].as_array().unwrap().iter().map(|h| h.as_f64().unwrap()).collect();
    let pixel = 360. / f64::from(land::DEEPEST).exp2() / land::SIDE as f64;
    assert_eq!(h.len(), 3);
    assert!(h.windows(2).all(|p| (p[1] - p[0] - 0.0001 / pixel * STEP).abs() < 0.01), "{h:?}");
    let streets = told["streets"].as_array().unwrap();
    assert!(!streets.is_empty() && streets.iter().any(|s| s["separated"] == false), "{streets:?}");
    let [[west, _], [east, _]]: [[f64; 2]; 2] = serde_json::from_value(question()["bounds"].clone()).unwrap();
    for s in streets {
        let (a, b) = (s["a"][0].as_f64().unwrap(), s["b"][0].as_f64().unwrap());
        assert!(a.min(b) <= east && a.max(b) >= west);
    }
    // Asked once: the same question has its answer still, another one not yet, and none without the streets.
    assert!(map.update("hill", &question().to_string()) && map.hit("hill", DVec2::ZERO).is_some());
    assert!(!rest(&mut map, true).iter().any(|a| a.contains("mapterhorn")));
    let mut other = question();
    other["points"].as_array_mut().unwrap().pop();
    assert!(map.update("hill", &other.to_string()));
    assert_eq!(map.hit("hill", DVec2::ZERO), None);
    rest(&mut map, false);
    assert_eq!(map.hit("hill", DVec2::ZERO), None);
    assert!(map.update("hill", "null") && !map.update("hill", r#"{"points": [], "bounds": [[7, 46], [8, 47]]}"#));
}

#[test]
fn a_walk_near_an_edge_has_the_tiles_of_both_sides() {
    let (low, _) = TILE.square();
    let [lon, lat] = lon_lat(low);
    let near = [[lon - 0.001, lat - 0.001], [lon + 0.001, lat + 0.001]];
    let asked = Question { points: near.to_vec(), bounds: near };
    let [land, streets] = asked.tiles(14);
    assert_eq!(streets.len(), 4);
    assert!(streets.contains(&TILE) && land.iter().all(|t| t.z == land::DEEPEST));
    // A file that cannot be read says nothing, and neither does one that is not there.
    let style = Style::read("light").unwrap();
    let mut files = vec![Some(vec![1, 2, 3]); land.len() + streets.len()];
    files.push(serde_json::to_vec(&asked).ok());
    assert_eq!(read(&style, &files), None);
}
