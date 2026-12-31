use super::*;
use crate::houses::tests::{others, Town, SIZE};

const ON: &str = r#"{"stations":true}"#;

fn style(ground: &str) -> String {
    let paint = format!(r##"{{"background-color":"{ground}"}}"##);
    format!(r#"{{"version":8,"sources":{{}},"layers":[{{"id":"ground","type":"background","paint":{paint}}}]}}"#)
}
/// A map over the station of Uster, on land as high as its rails are.
fn uster(ground: &str) -> Option<Town> {
    let folder = concat!(env!("CARGO_MANIFEST_DIR"), "/../../../../apps/ios/Santiago/Resources/Stations/stations.bin");
    let file = std::fs::read(folder).unwrap();
    let head = Head::read(&file).unwrap();
    let tables = head.tables();
    let there = mercator(8.7177, 47.3510);
    let rows = head.index(&file[tables.start as usize..tables.end as usize]).unwrap().rows;
    let away = |r: &Row| (mercator(r.place[0], r.place[1]) - there).length();
    let row = rows.iter().min_by(|a, b| away(a).total_cmp(&away(b))).unwrap();
    Town::over(mercator(row.place[0], row.place[1]), row.level.round() as u32, &style(ground), |_| None)
}
fn told(town: &mut Town, what: &str) -> Vec<u8> {
    assert!(town.map.update("stations", what), "{what}");
    town.rest()
}
/// The mean of the pixels that another picture has not.
fn tone(picture: &[u8], bare: &[u8]) -> f64 {
    let all: Vec<f64> = (picture.chunks(4).zip(bare.chunks(4)).filter(|(a, b)| a != b))
        .map(|(a, _)| a[..3].iter().map(|v| f64::from(*v)).sum::<f64>() / 3.)
        .collect();
    all.iter().sum::<f64>() / all.len() as f64
}

#[test]
fn a_station_comes_and_goes_as_the_host_says() {
    let Some(mut town) = uster("#f8f8f8") else { return };
    let bare = town.rest();
    let with = told(&mut town, ON);
    assert!(others(&bare, &with) > 20_000, "{} pixels", others(&bare, &with));
    let state = town.state_of("stations");
    assert!(state["up"].as_u64() > Some(0) && state["coming"] == 0, "{state}");
    assert!((2000..60_000).contains(&state["triangles"].as_u64().unwrap()), "{state}");
    assert!((150. ..240.).contains(&tone(&with, &bare)), "{}", tone(&with, &bare));

    // What a page draws of its own finds in it how far away it is.
    assert_eq!(town.map.new_distances(SIZE), Some(true));

    // Little memory, another style and a turned map leave the picture as it was.
    town.map.trim();
    assert_eq!(others(&town.rest(), &with), 0);
    town.map.camera.pitch = 0.;
    town.map.touch.set_tilt(None);
    town.rest();
    assert_eq!(town.state_of("stations")["up"], 0, "the flat map has none");
    town.map.camera.pitch = 50.;
    town.map.touch.set_tilt(Some(crate::Tilt { chosen: 50., from: 14. }));
    assert_eq!(others(&town.rest(), &with), 0);
    assert_eq!(others(&told(&mut town, "{}"), &bare), 0);
}

#[test]
fn it_is_dark_on_the_dark_map() {
    let Some(mut town) = uster("#151515") else { return };
    let bare = town.rest();
    let with = told(&mut town, ON);
    assert!(others(&bare, &with) > 20_000);
    assert!((20. ..110.).contains(&tone(&with, &bare)), "{}", tone(&with, &bare));
}

#[test]
fn what_is_left_of_a_range() {
    let left = |all: Range<u32>, gone: &[Range<u32>]| without(&all, gone.iter());
    assert_eq!(left(0..30, &[6..9, 0..3]), [3..6, 9..30]);
    assert!(left(0..30, &[0..15, 15..30]).is_empty());
    assert_eq!(left(3..9, &[]).first(), Some(&(3..9)));
}

#[test]
fn a_line_goes_over_a_landmark_on_the_rails_that_has() {
    let folder =
        concat!(env!("CARGO_MANIFEST_DIR"), "/../../../../apps/ios/Santiago/Resources/Landmarks/landmarks.json");
    let all = bridges(&std::fs::read(folder).unwrap());
    let polybahn = mercator(8.5448, 47.37653);
    let at = |away: f64| {
        let metre = 1. / (kante_house::geo::CIRCUMFERENCE * 47.37653_f64.to_radians().cos());
        let row = Row { place: [0.; 2], level: 0., reach: 100., low: 0., high: 0., number: 0, at: 0..0 };
        Line { row, place: polybahn - DVec2::new(away, 0.) * metre, metre, own: vec![] }.carriers(&all)
    };
    let near = at(110.);
    assert_eq!((near.len(), near[0].middle.round()), (1, glam::vec2(110., 0.)));
    assert!(near[0].key != 0 && at(140.).is_empty() && bridges(b"").is_empty());
}
