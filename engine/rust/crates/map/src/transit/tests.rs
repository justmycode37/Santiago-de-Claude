use super::*;
use crate::{
    layers::{Frame, Layer},
    letters::Letters,
};
use base64::{engine::general_purpose::STANDARD, Engine};
use serde_json::{json, Value};

fn frame(layer: &mut Transit, z: f64, now: f64) -> (usize, bool) {
    let camera = Camera {
        middle: world([7.44, 46.948]),
        zoom: z,
        bearing: 15.,
        pitch: 25.,
        size: DVec2::new(390., 800.),
        covered: [0., 0., 0., 200.],
    };
    let mut letters = Letters::new();
    let mut scene = crate::layers::Scene::default();
    let animate = layer.draw(&mut Frame {
        camera: &camera,
        now,
        dark: false,
        ratio: 2.,
        letters: &mut letters,
        scene: &mut scene,
    });
    assert!(scene.taken.iter().flatten().all(|p| p.is_finite()));
    (scene.quads.len(), animate)
}
fn update(t: &mut Transit, v: Value) {
    assert!(t.update(&v.to_string()));
}
#[test]
fn platform_file_uses_original_edge_indices_and_holds_detail() {
    let mut t = Transit::default();
    let data = include_bytes!("../../../../../../apps/ios/Santiago/Resources/Data/Stops/platforms.bin");
    update(&mut t, json!({"pack":STANDARD.encode(data)}));
    assert!(t.stops.len() > 20000);
    assert!(!t.update(r#"{"pack":"bogus"}"#));
    assert_eq!(frame(&mut t, 8., 0.), (0, false));
    frame(&mut t, 12., 1.);
    assert!(t.hits.iter().any(|h| h.name == "Bern" && h.edge.is_none()));
    frame(&mut t, 17., 2.);
    let station = t.stops.iter().find(|s| s.name == "Bern").unwrap();
    assert!(t.hits.iter().any(|h| h.id == station.id && h.edge.is_some_and(|i| station.edges[i].0 == h.at)));
    frame(&mut t, 16.95, 3.);
    assert!(t.hits.iter().any(|h| h.edge.is_some()));
    frame(&mut t, 16.8, 4.);
    assert!(t.hits.iter().all(|h| h.edge.is_none()));
    update(&mut t, json!({"stops":{"mode":"none"}}));
    assert_eq!(frame(&mut t, 18., 5.).0, 0);
}
#[test]
fn labels_are_tappable_and_selection_wins_a_collision() {
    let mut t = Transit::default();
    update(
        &mut t,
        json!({"search":[{"id":"a","at":[7.44,46.948]},{"id":"b","at":[7.44,46.948],"name":"Bern station","glyph":"train","selected":true}]}),
    );
    assert!(frame(&mut t, 15., 0.).1);
    assert!(!frame(&mut t, 15., 1.).1);
    assert_eq!(t.hits.len(), 1);
    let p = t.hits[0].label.unwrap().center();
    assert_eq!(serde_json::from_str::<Value>(&t.hit(p).unwrap()).unwrap()["id"], "b");
    update(&mut t, json!({"search":[]}));
    frame(&mut t, 15., 2.);
    assert!(t.hit(p).is_none());
}
#[test]
fn progress_changes_names_and_platform_without_replacing_the_line() {
    let mut t = Transit::default();
    update(
        &mut t,
        json!({"route":[{"kind":"ride","step":0,"calls":[
        {"at":[7.438,46.948],"id":"a","name":"Bern, A","platform":"6","noun":"Gleis"},
        {"at":[7.44,46.948],"id":"b","name":"Bern, B"},
        {"at":[7.442,46.948],"id":"c","name":"Bern, C"}]}]}),
    );
    assert!(frame(&mut t, 15., 0.).0 > 0);
    assert_eq!(t.hits.iter().filter(|h| h.id == "a").count(), 2);
    update(&mut t, json!({"progress":{"step":0,"km":0.08}}));
    frame(&mut t, 15., 1.);
    assert_eq!(t.hits.iter().filter(|h| h.id == "a").count(), 1);
    assert!(t.hits.iter().any(|h| h.id == "b" && h.label.is_some()));
}
#[test]
fn trip_pin_hides_at_start_and_drag_is_reversible() {
    let mut t = Transit::default();
    update(&mut t, json!({"endpoints":[{"id":"start","at":[7.44,46.948],"movable":true}]}));
    frame(&mut t, 17., 0.);
    assert!(t.hits[0].movable);
    update(&mut t, json!({"location":[7.44,46.948]}));
    assert_eq!(frame(&mut t, 17., 1.).0, 0);
    update(&mut t, json!({"drag":{"id":"start","at":[7.4401,46.948]}}));
    frame(&mut t, 17., 2.);
    assert_eq!(t.hits[0].at, [7.4401, 46.948]);
    update(&mut t, json!({"drag":null}));
    assert_eq!(frame(&mut t, 17., 3.).0, 0);
}
#[test]
fn visible_walk_work_is_bounded_at_street_level() {
    let mut t = Transit::default();
    update(&mut t, json!({"route":[{"kind":"walk","path":[[1.0,46.948],[14.0,46.948]],"covered":[[0,1,false]]}]}));
    let (quads, again) = frame(&mut t, 19., 0.);
    assert!((2..10000).contains(&quads));
    assert!(!again);
}
