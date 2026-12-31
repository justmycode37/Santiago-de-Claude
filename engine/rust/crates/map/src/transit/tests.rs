use super::*;
use crate::{
    camera::lon_lat,
    layers::{Frame, Layer},
    letters::Letters,
};
use base64::{engine::general_purpose::STANDARD, Engine};
use serde_json::{json, Value};

fn camera() -> Camera {
    Camera {
        middle: world([7.44, 46.948]),
        zoom: 16.,
        bearing: 15.,
        pitch: 25.,
        size: DVec2::new(390., 800.),
        covered: [0., 0., 0., 200.],
    }
}
fn frame(layer: &mut Transit, z: f64, now: f64) -> (usize, bool) {
    let (scene, animate) = picture(layer, &Camera { zoom: z, ..camera() }, now);
    (scene.below.len() + scene.quads.len() + scene.top.len(), animate)
}
fn picture(layer: &mut Transit, camera: &Camera, now: f64) -> (crate::layers::Scene, bool) {
    touched(layer, camera, now, None)
}
fn touched(layer: &mut Transit, camera: &Camera, now: f64, finger: Option<DVec2>) -> (crate::layers::Scene, bool) {
    drawn(crate::layers::Scene::default(), layer, camera, now, finger)
}
fn drawn(
    mut scene: crate::layers::Scene,
    layer: &mut Transit,
    camera: &Camera,
    now: f64,
    finger: Option<DVec2>,
) -> (crate::layers::Scene, bool) {
    let animate = layer.draw(&mut Frame {
        camera,
        eye: Eye::new(camera, None),
        below: false,
        now,
        calm: false,
        finger,
        dark: false,
        ratio: 2.,
        letters: &mut Letters::new(),
        scene: &mut scene,
        tiles: &Default::default(),
    });
    assert!(scene.taken.iter().flatten().all(|p| p.is_finite()));
    (scene, animate)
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
    update(&mut t, json!({"words":{"platform":"Gleis"}}));
    frame(&mut t, 17., 2.);
    let platform = t.hits.iter().find(|h| h.name == "Bern" && !h.platform.is_empty()).unwrap();
    assert_eq!(platform.spoken, format!("Bern, Gleis {}", platform.platform));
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
    let hit = serde_json::from_str::<Value>(&t.hit(p).unwrap()).unwrap();
    assert_eq!((&hit["id"], &hit["selected"]), (&json!("b"), &json!(true)));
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
        {"at":[7.438,46.948],"id":"a","name":"Bern, A","platform":"6"},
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
fn bored(path: &[Point], tunnels: &[(f64, f64)]) -> Vec<f64> {
    let leg = Leg { kind: "ride".into(), path: path.to_vec(), tunnels: tunnels.to_vec(), ..Leg::default() };
    Route::build(vec![leg]).deep(0)
}
#[test]
fn a_tunnel_fades_from_its_mouths_and_keeps_its_length() {
    let path = [[7.43, 46.948], [7.44, 46.948], [7.45, 46.948]];
    assert_eq!(bored(&path, &[]), [0., 0.]);
    // From end to end no mouth is seen.
    assert_eq!(bored(&path, &[(0., 1.)]), [1., 1.]);
    // The way in has eight short steps.
    let deep = bored(&path, &[(0.5, 1.)]);
    assert!(deep.len() >= 10 && deep.windows(2).all(|d| d[0] <= d[1]));
    assert!(deep[2] < 0.1 && deep.last() == Some(&1.));
    let deep = bored(&path, &[(0.25, 0.75)]);
    assert_eq!((deep[0], *deep.last().unwrap()), (0., 0.));
    assert!(deep.contains(&1.) && deep.iter().any(|&d| d > 0. && d < 0.05));
}
/// So many metres to the east and the north of Bern.
fn off(east: f64, north: f64) -> Point {
    [7.44 + east / (111_195. * 46.948f64.to_radians().cos()), 46.948 + north / 111_195.]
}
#[test]
fn a_ride_knows_its_tunnels() {
    use kante_line::LineMode::{Bus, Train, Tram};
    use kante_tunnel::Rails;
    use rails::tunnels;
    let at = |m: f64| off(m, 0.);
    // Under two hills with a gap of a few metres between, and once under a road, which does not count.
    let rails =
        Rails::new(&[vec![at(500.), at(1000.)], vec![at(1020.), at(1500.)], vec![at(3000.), at(3020.)]], &[], &[]);
    let way = [at(0.), at(1700.), at(4000.)];
    let found = tunnels(&rails, &way, &[], Train);
    assert!(found.len() == 1 && (found[0].0 * 4000. - 500.).abs() < 31. && (found[0].1 * 4000. - 1500.).abs() < 31.);
    assert!(tunnels(&rails, &way, &[], Bus).is_empty() && tunnels(&rails, &way, &[], Tram).is_empty());
    assert!(
        tunnels(&rails, &way[..1], &[], Train).is_empty() && tunnels(&rails, &[at(5.), at(5.)], &[], Train).is_empty()
    );
}
/// Followed, a journey learns of another platform on the day, and its train goes another way: each client tells the whole
/// route anew, and the tunnels are those of the new way.
#[test]
fn a_ride_led_over_another_way_has_the_tunnels_of_that_way() {
    let mut t = Transit::default();
    let mut told = |path: &[Point], mode: u8, late: i32| -> (Vec<(f64, f64)>, bool) {
        update(
            &mut t,
            json!({"route":[{"ride":{"legs":[{"line":{"name":"IC5","category":"IC","mode":mode}}],
                "stops":[{"name":"Aarau","delayS":late}]},"path":path}]}),
        );
        let laid: Value = serde_json::from_str(&t.tell("laid").unwrap()).unwrap();
        let line = &laid["lines"][0];
        assert_eq!(line["to"], json!(path.len() - 1));
        // (the flat map cuts its line at the same mouths)
        let is_deep = t.route.deep(0).iter().any(|&d| d > 0.);
        (serde_json::from_value(line["tunnels"].clone()).unwrap(), is_deep)
    };
    let way = trip::decode("m}d`Hccas@j@oCjHaa@", 1e5);
    let first = told(&way, 1, 0);
    assert!(!first.0.is_empty() && first.1);
    // Only its times are new.
    assert_eq!(told(&way, 1, 120), first);
    // Beside the tunnel there is none, and back in it there is.
    let beside: Vec<Point> = way.iter().map(|p| [p[0], p[1] + 300. / 111_195.]).collect();
    assert_eq!(told(&beside, 1, 120), (vec![], false));
    assert_eq!(told(&way, 1, 120), first);
    // From farther away the same tunnel is another share of the way: it stays where it is.
    let long = |way: &[Point]| way.windows(2).map(|p| (world(p[1]) - world(p[0])).length()).sum::<f64>();
    let last = way[way.len() - 1];
    let on: Vec<Point> = way.iter().copied().chain([[last[0], last[1] - 2000. / 111_195.]]).collect();
    let farther = told(&on, 1, 120);
    let metre = 1. / (40_075_016.7 * way[0][1].to_radians().cos());
    let mouth = |found: &[(f64, f64)], way: &[Point]| found[0].0 * long(way) / metre;
    assert!((mouth(&farther.0, &on) - mouth(&first.0, &way)).abs() < 1.);
    assert!(farther.1 && farther.0 != first.0);
    // The same way on the street is a bus's.
    assert_eq!(told(&way, 3, 120), (vec![], false));
}
#[test]
fn trains_in_the_open_over_a_tunnel_are_not_in_it() {
    let found = |way: &str| {
        rails::tunnels(kante_tunnel::Rails::all(), &trip::decode(way, 1e5), &[], kante_line::LineMode::Train)
    };
    // The S18 at Stadelhofen, trains into the hall of Zürich HB, the IC5 and the IR35 at Aarau.
    for way in [
        "sua`Hshfs@q@fAe@dAWx@a@zBSv@mC`J",
        "osd`Hogbs@oBvKa@xAeArC[lAa@zB",
        "osd`Hogbs@oBvKYfAq@lBq@nC_@rB",
        "ate`H_d~o@zA`Fn@fBz@|B~AvDpBzD",
        "ete`Hed~o@~AfFjBdFl@zAp@zA|BlE",
    ] {
        assert!(found(way).is_empty(), "{way}");
    }
    // The S6 at Stadelhofen, the IC5 at Zürich HB, the IC6 at Frutigen.
    for way in [
        "}ra`Heffs@_@R_Av@}@fA}@|Ao@~AaB`G]vAaArFgAnHUnA]pA_@hAc@bAc@z@",
        "m}d`Hccas@j@oCjHaa@",
        "yvh{G_bum@k@Msp@{M_GyA}FeBcC{@",
    ] {
        assert!(!found(way).is_empty(), "{way}");
    }
}
#[test]
fn boards_and_stairs_are_read_aloud_but_only_boards_are_tapped() {
    let mut t = Transit::default();
    let at = [7.44, 46.948];
    update(
        &mut t,
        json!({"route":[
        {"kind":"walk","path":[[7.4395, 46.948], at],"changes":[{"at":[7.4398, 46.948],"from":0,"to":-1,"way":"stairs"}]},
        {"kind":"ride","step":1,"path":[at, [7.45, 46.948]],"calls":[
            {"at":at,"id":"a","name":"A","platform":"7","noun":"bay"},{"at":[7.45, 46.948],"id":"b","name":"B"}]}]}),
    );
    frame(&mut t, 17., 0.);
    assert!(t.hits.iter().any(|h| h.kind == "call" && h.spoken == "7") && t.hits.iter().all(|h| h.kind != "change"));
    update(&mut t, json!({"words":{"bay":"Bay","stairs":"Stairs","down":"{way} down to level {level}"}}));
    frame(&mut t, 17., 0.);
    assert!(t.hits.iter().any(|h| h.kind == "call" && h.spoken == "Bay 7"));
    let stairs = t.hits.iter().find(|h| h.spoken == "Stairs down to level −1").unwrap();
    assert!(t.hit(stairs.rect.center()).is_none_or(|h| !h.contains("change")));
}
#[test]
fn a_walk_on_the_floors_of_a_station_model_is_left_to_it() {
    let quads = |raised: Value| {
        let mut t = Transit::default();
        let path = json!([[7.439, 46.948], [7.44, 46.948], [7.441, 46.948]]);
        update(&mut t, json!({"route":[{"kind":"walk","path":path,"raised":raised}]}));
        // (else a pin marks where the trip begins)
        update(&mut t, json!({"location":path[0]}));
        frame(&mut t, 17., 0.).0
    };
    assert_eq!(quads(json!([[0, 2]])), 0);
    assert!(quads(json!([[0, 1]])) > 0 && quads(json!([[0, 1]])) < quads(json!([])));
}
#[test]
fn a_trip_pin_stands_for_the_ring_of_its_stop() {
    let ride = |step: usize| {
        json!({"kind":"ride","step":step,"calls":[
            {"at":[7.438,46.948],"id":"a","name":"A"},{"at":[7.442,46.948],"id":"b","name":"B"}]})
    };
    let quads = |route: Value, pins: Value| {
        let mut t = Transit::default();
        update(&mut t, json!({"route":route}));
        update(&mut t, json!({"endpoints":pins}));
        // The stop keeps its name.
        let (quads, _) = frame(&mut t, 16., 0.);
        assert!(["a", "b"].iter().all(|id| t.hits.iter().any(|h| h.id == *id && h.label.is_some())));
        quads
    };
    // Out of sight, but as far as a station reaches.
    let far = |id: &str| json!([{"id":id,"at":[7.442,46.953]}]);
    let all = quads(json!([ride(0)]), json!([]));
    assert!(quads(json!([ride(0)]), far("end")) < all);
    assert_eq!(quads(json!([ride(0), ride(1)]), far("end")), quads(json!([ride(0), ride(1)]), far("start")));
    assert_eq!(quads(json!([ride(0)]), json!([{"id":"other","at":[7.442,46.953]}])), all);
}
#[test]
fn a_sign_is_a_name_or_a_drawing() {
    assert!(!paint::art("train").is_empty());
    assert_eq!(paint::art("tram"), paint::art("train"));
    assert_eq!(paint::art(r#"<path d="M4 4h4"/>"#), [(DVec2::splat(-8.), DVec2::new(-4., -8.))]);
    assert!(paint::art(r#"<path d="M4 4h4"/><circle cx="12" cy="10" r="2.3"/>"#).len() > 6);
    assert!(paint::art("nobody knows").is_empty());
}
#[test]
fn a_stair_is_as_steep_as_a_real_one_and_flat_from_above() {
    let mut t = Transit::default();
    let path = json!([[7.439, 46.948], [7.44, 46.948], [7.441, 46.948]]);
    update(&mut t, json!({"route":[{"kind":"walk","path":path,"levels":[0, -1, -1],"storeys":[]}]}));
    let line = t.route.line(0);
    assert_eq!(line.len(), 5);
    let metre = 1. / (40_075_016.7 * 46.948f64.to_radians().cos());
    let along = (line[2].0 - line[1].0) / metre;
    assert!((along - 4.5 * 1.65).abs() < 0.01 && line[1].1 == 0. && (line[2].1 / metre + 4.5).abs() < 1e-6);
    let camera = |pitch| Camera {
        middle: world([7.44, 46.948]),
        zoom: 18.,
        bearing: 0.,
        pitch,
        size: DVec2::new(390., 800.),
        covered: [0.; 4],
    };
    for (pitch, sinks) in [(0., false), (50., true)] {
        let c = camera(pitch);
        let v =
            View { eye: Eye::new(&c, None), camera: &c, zoom: 18., dark: false, low: DVec2::ZERO, high: DVec2::ONE };
        let (flat, deep) = (v.look(c.middle).unwrap().0, v.look_up(c.middle, -4.5 * metre).unwrap().0);
        assert_eq!(deep.y > flat.y + 1., sinks);
    }
}
#[test]
fn lines_lie_on_the_ground_and_marks_stand_over_it() {
    let mut t = Transit::default();
    update(
        &mut t,
        json!({"route":[{"step":0,"kind":"ride","path":[[7.438,46.948],[7.442,46.948]],
            "calls":[{"at":[7.439,46.948],"name":"Bern","id":"1"},{"at":[7.441,46.948],"name":"Thun","id":"2"}]}]}),
    );
    update(&mut t, json!({"cover":{"at":[[7.44,46.948]],"side":24}}));
    let c = Camera {
        middle: world([7.44, 46.948]),
        zoom: 16.,
        bearing: 0.,
        pitch: 0.,
        size: DVec2::new(390., 800.),
        covered: [0.; 4],
    };
    let (scene, _) = picture(&mut t, &c, 0.);
    assert!(!scene.below.is_empty() && !scene.quads.is_empty() && scene.quiet);
    // (24 m are 29.4 points here)
    let [l, u, r, d] = scene.taken[0];
    assert!((r - l - 29.4).abs() < 0.2 && (l + r - 390.).abs() < 0.1 && (u + d - 800.).abs() < 0.1);
    // On a ground of the host's it lays the line itself, and the marks stay.
    update(&mut t, json!({"laid":true}));
    let (scene, _) = picture(&mut t, &c, 1.);
    assert!(scene.below.is_empty() && !scene.quads.is_empty());
}
/// A host that lays the lines itself still shows which way a walk goes, from near.
#[test]
fn a_walk_keeps_its_arrows_on_the_ground_of_a_host() {
    let mut t = Transit::default();
    let ride = json!({"kind":"ride","step":0,"path":[[7.436, 46.947], [7.44, 46.947]],"color":0x344d77});
    let walk = json!({"kind":"walk","step":1,"path":[[7.44, 46.948], [7.444, 46.948]]});
    let mut lines = |zoom: f64, message: Value| {
        update(&mut t, message);
        let size = DVec2::new(390., 800.);
        let c = Camera { middle: world([7.44, 46.948]), zoom, bearing: 0., pitch: 40., size, covered: [0.; 4] };
        picture(&mut t, &c, 1.).0.below.len()
    };
    let whole = lines(16., json!({ "route": [ride, walk] }));
    let arrows = lines(16., json!({ "laid": true }));
    assert!(arrows > 0 && arrows < whole);
    assert_eq!(lines(15., json!({ "laid": true })), 0);
    assert_eq!(lines(16., json!({ "route": [ride] })), 0);
}
fn labelled(t: &Transit) -> Vec<&str> {
    t.hits.iter().filter(|h| h.label.is_some()).map(|h| h.id.as_str()).collect()
}
#[test]
fn a_caption_says_whose_it_is_and_never_cuts_a_name() {
    let kinds = ["Toilets", "Toilettes", "Toiletten"].map(String::from);
    let of = |name: &str| caption::of(name, &kinds);
    assert_eq!(of("Toilets (Stadt Bern)"), ("Stadt Bern".into(), Tier::Operator));
    assert_eq!(of("toilettes (Ville (Nord))"), ("Ville (Nord)".into(), Tier::Operator));
    assert_eq!(of("TOILETS"), ("TOILETS".into(), Tier::Kind));
    assert_eq!(of(" "), ("Toiletten".into(), Tier::Kind));
    for name in ["Toilets (A) (B)", "Toilets ()", "Toilets Bern", "Park (Zürich)", "Tö (x)"] {
        assert_eq!(of(name), (name.into(), Tier::Real));
    }
    assert_eq!(caption::of("Rose (Bar)", &[]), ("Rose (Bar)".into(), Tier::Real));
    assert_eq!(caption::of("A \n B", &[]).0, "A B");
}
#[test]
fn a_word_for_a_kind_gives_way_to_names_and_goes_where_many_are_alike() {
    let mut t = Transit::default();
    let pin = |id: &str, lon: f64, name: &str| json!({"id":id,"at":[lon,46.948],"name":name,"glyph":"wc","kinds":["Toilets"]});
    // Alone or as a pair they may say what they are.
    update(&mut t, json!({"search":[pin("a", 7.438, "Toilets"), pin("b", 7.442, "")]}));
    frame(&mut t, 16., 0.);
    assert_eq!(labelled(&t), ["a", "b"]);
    let mut many = vec![pin("a", 7.438, "Toilets"), pin("b", 7.442, ""), pin("c", 7.44, "Toilets")];
    many.push(pin("d", 7.441, "Toilets (Stadt Bern)"));
    update(&mut t, json!({"search":many}));
    frame(&mut t, 16., 0.);
    assert_eq!(t.hits.len(), 4);
    assert_eq!(labelled(&t), ["d"]);
    // The chosen one says it all the same.
    many[0]["selected"] = true.into();
    update(&mut t, json!({"search":many}));
    frame(&mut t, 16., 5.);
    assert_eq!(labelled(&t), ["a", "d"]);
    // Between the two there is room for one word: a name comes first, though its pin is the later one.
    let pair = |first: &str| {
        let mut t = Transit::default();
        let at = |id: &str, lat: f64, name: &str| json!({"id":id,"at":[7.44,lat],"name":name,"glyph":"wc","kinds":["Toilets"]});
        update(&mut t, json!({"search":[at("first", 46.948, first), at("second", 46.9474, "Rosengarten")]}));
        frame(&mut t, 16., 0.);
        let [upper, lower] = [0, 1].map(|i| t.hits[i].rect.center().y);
        update(&mut t, json!({"avoid":{"boxes":[[0,0,390,upper + 18.],[0,lower - 18.,390,800]]}}));
        frame(&mut t, 16., 0.);
        labelled(&t).join(" ")
    };
    assert_eq!(pair("Marzili"), "first");
    assert_eq!(pair("Toilets"), "second");
}
#[test]
fn names_keep_clear_of_what_lies_over_the_map_while_pins_stay() {
    let mut t = Transit::default();
    update(&mut t, json!({"search":[{"id":"a","at":[7.44,46.948],"name":"Rosengarten"}]}));
    let label = |t: &mut Transit| {
        frame(t, 16., 0.);
        assert_eq!(t.hits.len(), 1);
        serde_json::to_value(t.hits[0].label).ok().and_then(|v| serde_json::from_value::<[f64; 4]>(v).ok())
    };
    let below = label(&mut t).unwrap();
    // The sheet moves up while the camera stands: the name goes to the other side, then away.
    update(&mut t, json!({"avoid":{"edges":[0, 0, 0, 800. - below[1] - 1.]}}));
    let other = label(&mut t).unwrap();
    assert!(other[3] <= below[1] + 1.);
    update(&mut t, json!({"avoid":{"edges":[0, 0, 0, 560]}}));
    assert_eq!(label(&mut t), None);
    assert!(t.hit(t.hits[0].rect.center()).is_some());
    // A box in a corner, as the credits.
    update(&mut t, json!({"avoid":{"boxes":[below]}}));
    let beside = label(&mut t).unwrap();
    assert!(beside[0] >= below[2] - 2. || beside[2] <= below[0] + 2. || beside[3] <= below[1] + 2.);
    update(&mut t, json!({"avoid":{}}));
    // (it stays on the side it had)
    assert_eq!(label(&mut t).unwrap(), beside);
}
#[test]
fn a_station_that_opens_nothing_leaves_the_tap_to_what_lies_there() {
    let mut t = Transit::default();
    let data = include_bytes!("../../../../../../apps/ios/Santiago/Resources/Data/Stops/platforms.bin");
    update(&mut t, json!({"pack":STANDARD.encode(data)}));
    let tap =
        |t: &Transit, i: usize| t.hit(t.hits[i].rect.center()).map(|h| serde_json::from_str::<Value>(&h).unwrap());
    frame(&mut t, 13., 0.);
    let i = t.hits.iter().position(Hit::is_station).unwrap();
    assert_eq!(tap(&t, i).unwrap()["station"], true);
    update(&mut t, json!({"stops":{"still":true}}));
    frame(&mut t, 13., 1.);
    // It is still there to be seen and read out.
    assert!(t.hits.iter().any(Hit::is_station) && tap(&t, i).is_none());
    // Its platforms open as before.
    frame(&mut t, 17., 2.);
    let i = t.hits.iter().position(|h| h.edge.is_some()).unwrap();
    assert_eq!(tap(&t, i).unwrap()["station"], false);
}

/// The fields of a record on the wire that are records or texts themselves.
fn fields(mut b: &[u8]) -> Vec<(u64, &[u8])> {
    let mut out = vec![];
    while !b.is_empty() {
        let mut varint = || {
            let n = b.iter().position(|b| b & 128 == 0).unwrap();
            let v = b[..=n].iter().rev().fold(0u64, |v, b| v << 7 | u64::from(b & 127));
            b = &b[n + 1..];
            v
        };
        let tag = varint();
        let long = match tag & 7 {
            0 => (varint(), 0).1,
            1 => 8,
            5 => 4,
            _ => varint() as usize,
        };
        if tag & 7 == 2 {
            out.push((tag >> 3, &b[..long]));
        }
        b = &b[long..];
    }
    out
}
fn legs(route: Value) -> Vec<Leg> {
    let Update::Route(told) = serde_json::from_value(json!({ "route": route })).unwrap() else { panic!() };
    let mut legs = told.legs();
    Known::default().of(&mut legs);
    legs
}
/// What of a journey is seen: a line each, whether the vehicle goes on as another trip or not, the metres of its
/// tunnels and its stops.
fn seen(route: Value) -> Vec<(String, Vec<(f64, f64)>, Vec<Point>)> {
    let mut out = vec![];
    let mut rides = vec![];
    let legs = legs(route);
    for l in &legs {
        if l.kind == "walk" {
            let last = l.path.len() - 1;
            let changes: Vec<_> = l.changes.iter().map(|c| (c.at, c.from, c.to, &c.way)).collect();
            let levels: Vec<_> = l.levels.iter().map(|l| (l.unwrap_or(0.) * 1000.).round()).collect();
            let ends = (l.approx_start.unwrap_or(0), l.approx_end.unwrap_or(last));
            let said = format!("{last} {} {ends:?} {levels:?} {:?} {changes:?} {:?}", l.approx, l.covered, l.door);
            out.push((said, vec![], vec![]));
            continue;
        }
        rides.push(l);
        if l.goes_on {
            continue;
        }
        let color = rides[0].color.unwrap();
        assert!(rides.iter().all(|r| r.color == Some(color)));
        let mut calls: Vec<String> = vec![];
        let mut at = vec![];
        let mut tunnels: Vec<(f64, f64)> = vec![];
        let mut start = 0.;
        for r in &rides {
            for c in &r.calls {
                let call = format!("{} {} {:?}", c.id, c.name, c.noun);
                if calls.last() != Some(&call) {
                    calls.push(call);
                    at.push(c.at);
                }
            }
            let long = route::distances(&r.path, 0.).last().unwrap() * 1000.;
            tunnels.extend(r.tunnels.iter().map(|t| (start + t.0 * long, start + t.1 * long)));
            start += long;
        }
        // (one that goes from trip to trip is one)
        let mut joined: Vec<(f64, f64)> = vec![];
        for t in tunnels {
            match joined.last_mut() {
                Some(l) if t.0 - l.1 < 1. => l.1 = t.1,
                _ => joined.push(t),
            }
        }
        let on = &rides[0].calls[0].platform;
        out.push((format!("{color:06x} {on} {calls:?}"), joined, at));
        rides.clear();
    }
    out
}
#[test]
fn every_app_tells_the_same_journey() {
    let mut bored = 0;
    let shared = concat!(env!("CARGO_MANIFEST_DIR"), "/../../../../shared");
    for name in ["stay-on-board", "walk-then-three-changes", "long-walk-at-end"] {
        let answer = std::fs::read(format!("{shared}/example-trips/{name}/answer-1.bin")).unwrap();
        let journey = fields(&answer).into_iter().find(|f| f.0 == 3).unwrap().1;
        // Android hands on the whole (TransitLayer.kt, `routeShapes`).
        let android = seen(json!({"journey": STANDARD.encode(journey)}));
        // The iPhone its parts, where a vehicle that goes on as another trip is one ride (TransitLeg.swift).
        let mut ios: Vec<Value> = vec![];
        for (step, (_, part)) in fields(journey).into_iter().filter(|f| f.0 == 8).enumerate() {
            let (kind, record) = fields(part)[0];
            let base = STANDARD.encode(record);
            if kind == 2 {
                ios.push(json!({"step": step, "kind": "walk", "walk": base, "raised": [], "waiting": false}));
                continue;
            }
            let inside = fields(record);
            let of = |n| inside.iter().filter(move |f| f.0 == n).map(|f| json!(STANDARD.encode(f.1)));
            let calls: Vec<_> = of(6).chain(of(8)).chain(of(7)).collect();
            match ios.last_mut() {
                Some(l) if l["kind"] == "ride" => {
                    l["ride"]["legs"].as_array_mut().unwrap().push(json!(base));
                    l["ride"]["stops"].as_array_mut().unwrap().extend(calls.into_iter().skip(1));
                }
                _ => ios.push(json!({"step": step, "kind": "ride", "ride": {"legs": [base], "stops": calls}})),
            }
        }
        let web = std::fs::read_to_string(format!("{shared}/fixtures/map-routes/{name}.json")).unwrap();
        let web: Value = serde_json::from_str(&web).unwrap();
        assert!(android.len() > 2 && !android[1].0.contains("[]"), "{name}: {android:#?}");
        bored += android.iter().map(|a| a.1.len()).sum::<usize>();
        for (app, told) in [("ios", json!(ios)), ("web", web["route"].clone())] {
            let told = seen(told);
            assert_eq!(told.len(), android.len());
            for (a, b) in told.iter().zip(&android) {
                assert_eq!(a.0, b.0, "{name}, {app}");
                // (looked for every 30 m, from where the line begins: the website's at the platform)
                let near = |(s, t): (&(f64, f64), &(f64, f64))| (s.0 - t.0).abs() < 45. && (s.1 - t.1).abs() < 45.;
                assert!(a.2.iter().zip(&b.2).all(|(a, b)| metres(*a, *b) < 1.), "{name}, {app}: {a:?} {b:?}");
                assert!(a.1.len() == b.1.len() && a.1.iter().zip(&b.1).all(near), "{name}, {app}: {a:?} {b:?}");
            }
        }
    }
    assert!(bored > 6);
}

#[test]
fn a_ride_is_read_from_its_record() {
    let stop = |id: &str, lon: f64, label: &str| {
        let pos = json!({"lonE7": (lon * 1e7) as i64, "latE7": 469_480_000});
        json!({"quay":{"stationId":id,"stationName":id,"label":label,"pos":pos}})
    };
    let boat = json!({"name":"1","category":"BAT","mode":5});
    let mut skipped = stop("b", 7.442, "");
    skipped["skipped"] = true.into();
    let first = json!({"line":boat,"from":stop("a", 7.44, "7AB"),"intermediate":[skipped, stop("c", 7.443, "")],
        "to":stop("d", 7.444, ""),"path":"!","geometry":"_e_o"});
    let next = json!({"line":{"name":"2","category":"T","mode":2},"from":stop("d", 7.444, ""),
        "to":stop("e", 7.446, "H2"),"stayOnBoard":true});
    // A way that breaks off is none: it goes through the stops, of which one is left out.
    let [ride] = &legs(json!([{"ride":{"legs":[first],"stops":[]}}]))[..] else { panic!() };
    assert_eq!((ride.kind.as_str(), ride.path.len(), ride.calls.len()), ("ride", 3, 3));
    assert_eq!((ride.calls[0].platform.as_str(), ride.calls[0].noun, ride.mode), ("7", route::Noun::Pier, None));
    // One stays on board, in one ride or in two.
    let one = legs(json!([{"ride":{"legs":[first, next],"stops":[]}}]));
    assert_eq!((one[0].path.len(), one[0].calls.len(), one[0].calls[3].platform.as_str()), (4, 4, "H2"));
    let two = legs(json!({"journey":{"legs":[{"ride":first},{"ride":next}]}}));
    assert_eq!([two[0].goes_on, two[0].through, two[1].goes_on, two[1].through], [true, false, false, true]);
    assert!(two[0].color == two[1].color && two[0].color == one[0].color);
    let boards = |route: Value| {
        let mut t = Transit::default();
        update(&mut t, json!({"route":route}));
        frame(&mut t, 17., 0.);
        let mut at: Vec<_> = t.hits.iter().map(|h| (h.id.clone(), h.spoken == h.platform)).collect();
        at.sort();
        at
    };
    let through = boards(json!({"journey":{"legs":[{"ride":first},{"ride":next}]}}));
    assert_eq!(through, boards(json!([{"ride":{"legs":[first, next],"stops":[]}}])));
    // What the host has of its own comes first: another platform, other tracks, its colour.
    let own = json!([{"ride":{"legs":[first],"stops":[stop("a", 7.44, "8"), stop("d", 7.444, "")]},"color":1,
        "path":[[7.44, 46.9481],[7.444, 46.9481]]}]);
    let own = &legs(own)[0];
    assert_eq!((own.calls.len(), own.calls[0].platform.as_str(), own.color), (2, "8", Some(1)));
    assert!(own.path[0] == [7.44, 46.9481] && own.mode.is_some());
    // A whole trip, and nothing at all.
    let trip = legs(json!({"trip":{"line":boat,"calls":[stop("a", 7.44, ""), stop("d", 7.444, "")]}}));
    assert_eq!((trip.len(), trip[0].path.len(), trip[0].calls.len()), (1, 2, 2));
    assert!(legs(json!({"journey":null})).is_empty() && legs(json!([])).is_empty());
    assert!(!Transit::default().update(r#"{"route":{"journey":"no record"}}"#));
}
#[test]
fn a_walk_is_read_from_its_record() {
    let at = |lon: f64| json!({"pos":{"lonE7": (lon * 1e7) as i64, "latE7": 469_480_000}});
    let mut walk = json!({"kind":2,"from":at(7.44),"to":at(7.441),"door":at(7.441)});
    let read = |walk: &Value| legs(json!({"journey":{"legs":[{"walk":walk}]},"raised":[[0,[[0,1]]]]})).remove(0);
    let l = read(&walk);
    assert!(l.approx && l.path.len() == 2 && l.door.is_none() && l.raised == [(0, 1)]);
    // Its door is where it ends, not where one changes.
    for kind in [3, 4] {
        walk["kind"] = kind.into();
        assert_eq!(read(&walk).door, Some([7.441, 46.948]));
    }
    // A stair goes down over its whole length.
    walk["steps"] = json!([{"kind":5,"level":0,"toLevel":-1,"from":0,"to":2}, {"kind":1,"level":-1,"toLevel":-1}]);
    let told = json!([{"walk":walk,"path":[[7.44, 46.948],[7.4401, 46.948],[7.4404, 46.948],[7.441, 46.948]],
        "storeys":[[-1, -5.0],[0, 0.0]]}]);
    let l = &legs(told)[0];
    assert!(!l.approx && l.changes.len() == 1 && l.changes[0].way == "stairs");
    assert!((l.levels[1].unwrap() + 0.25).abs() < 1e-3 && l.levels[2] == Some(-1.) && l.levels[3].is_none());
    assert!((l.heights[1] + 1.25).abs() < 1e-2 && l.heights[2] == -5. && l.heights[3] == 0.);
}
#[test]
fn a_host_is_told_which_lines_lie_open() {
    let mut t = Transit::default();
    let way = "m}d`Hccas@j@oCjHaa@";
    let path = trip::decode(way, 1e5);
    let ride = json!({"ride":{"legs":[{"line":{"name":"IC5","category":"IC","mode":1}}],"stops":[]},"path":path});
    let walk = json!({"kind":"walk","step":1,"path":[[8.5, 47.3],[8.51, 47.3],[8.52, 47.3]],"covered":[[1,2,true]]});
    update(&mut t, json!({"route":[ride, walk]}));
    let told: Value = serde_json::from_str(&t.tell("lines").unwrap()).unwrap();
    let all = told["lines"].as_array().unwrap();
    // The train is in its tunnel, and the walk in an underpass from the middle on.
    let last: Vec<f64> = serde_json::from_value(all.last().unwrap().clone()).unwrap();
    assert!(last.len() == 4 && (last[0] - 8.5).abs() < 1e-9 && (last[2] - 8.51).abs() < 1e-9);
    let km = |l: &Value| {
        let l: Vec<f64> = serde_json::from_value(l.clone()).unwrap();
        *route::distances(&l.chunks(2).map(|p| [p[0], p[1]]).collect::<Vec<_>>(), 0.).last().unwrap()
    };
    let rides = &all[..all.len() - 1];
    assert!(rides.iter().map(km).sum::<f64>() < route::distances(&path, 0.).last().unwrap() * 0.7);
    assert!(t.tell("nothing").is_none());
}
#[test]
fn a_journey_seen_as_a_whole_is_quiet() {
    let ride = json!({"step":0,"kind":"ride","path":[[7.438,46.948],[7.442,46.948]],
        "calls":[{"at":[7.439,46.948],"name":"Bern","id":"1"},{"at":[7.441,46.948],"name":"Thun","id":"2"}]});
    let walk = json!({"step":1,"kind":"walk","path":[[7.442,46.948],[7.443,46.948]]});
    let mut t = Transit::default();
    let mut quiet = |route: Value, progress: Value, z: f64| {
        update(&mut t, json!({ "route": route }));
        update(&mut t, json!({ "progress": progress }));
        frame(&mut t, z, 0.);
        t.is_quiet()
    };
    let both = json!([ride, walk]);
    assert!(quiet(both.clone(), json!({}), 16.4));
    assert!(!quiet(both.clone(), json!({}), 16.6));
    assert!(quiet(both.clone(), json!({"focus":0}), 16.4));
    assert!(!quiet(both.clone(), json!({"focus":1}), 12.1));
    assert!(quiet(both.clone(), json!({"focus":1}), 11.9));
    // (on the way it is the step one is on)
    assert!(!quiet(both.clone(), json!({"step":1}), 14.));
    assert!(quiet(both.clone(), json!({"step":1,"focus":0}), 14.));
    assert!(!quiet(json!([walk]), json!({}), 10.));
    // Only the hint of a way.
    let mut bare = ride.clone();
    bare["calls"] = json!([]);
    assert!(!quiet(json!([bare]), json!({}), 10.));
    assert!(!quiet(json!([]), json!({}), 10.));
}
#[test]
fn a_pin_of_a_search_answers_a_finger_on_it() {
    let mut t = Transit::default();
    update(&mut t, json!({"search":[{"id":"cafe","at":[7.44,46.948],"glyph":"cafe"}]}));
    let c = Camera {
        middle: world([7.44, 46.948]),
        zoom: 15.,
        bearing: 0.,
        pitch: 0.,
        size: DVec2::new(390., 800.),
        covered: [0.; 4],
    };
    picture(&mut t, &c, 0.);
    let at = t.hits[0].rect.center();
    touched(&mut t, &c, 1., Some(at));
    assert_eq!(t.held.as_deref(), Some("cafe"));
    touched(&mut t, &c, 2., Some(at));
    assert_eq!(t.held.as_deref(), Some("cafe"));
    touched(&mut t, &c, 3., None);
    assert_eq!(t.held, None);
    touched(&mut t, &c, 4., Some(DVec2::new(10., 10.)));
    assert_eq!(t.held, None);
}
#[test]
fn a_host_with_a_ground_of_its_own_lays_the_same_lines() {
    let at = |m: f64| off(m, 0.);
    let mut t = Transit::default();
    let laid = |t: &Transit| serde_json::from_str::<Value>(&t.tell("laid").unwrap()).unwrap();
    assert_eq!(laid(&t)["lines"], json!([]));
    // A friend, then a train that is lit up too little by its yellow, 5 m from the platform; the walk has a guess at
    // its start, a roof and an underpass, and ends 20 m from the next train.
    let way: Vec<_> = (0..7).map(|i| at(1005. + 10. * f64::from(i))).collect();
    let route = json!([
        {"kind":"friend","path":[at(0.), at(500.)]},
        {"kind":"ride","step":0,"path":[at(0.), at(400.), at(1000.)],"color":0xfdc300},
        {"kind":"walk","step":1,"path":way,"approx_start":null,"approxStart":1,"covered":[[2, 3, false], [4, 5, true]],
            "raised":[[1, 4]]},
        {"kind":"ride","step":2,"path":[at(1085.), at(2000.)],"color":0x344d77},
    ]);
    update(&mut t, json!({ "route": route }));
    let told = laid(&t);
    let lines = told["lines"].as_array().unwrap();
    let said: Vec<_> = lines
        .iter()
        .map(|l| {
            let looks = l["looks"].as_array().unwrap().iter();
            let looks: Vec<_> = looks.map(|k| (k["part"].as_str().unwrap(), k["strength"].as_f64().unwrap())).collect();
            (l["leg"].as_u64().unwrap(), l["from"].as_u64().unwrap(), l["to"].as_u64().unwrap(), looks)
        })
        .collect();
    // (what a station model of the flat map would have is here, too: the host has the levels)
    let expected = [
        (0, 0, 1, vec![("line", 1.)]),
        (1, 0, 2, vec![("edge", 1.), ("line", 1.)]),
        (2, 0, 0, vec![("line", 0.6)]),
        (2, 0, 1, vec![("line", 0.6)]),
        (2, 1, 2, vec![("line", 1.)]),
        (2, 2, 3, vec![("roof", 0.6), ("line", 1.)]),
        (2, 3, 4, vec![("line", 1.)]),
        (2, 4, 5, vec![("line", 0.5)]),
        (2, 5, 6, vec![("line", 1.)]),
        (3, 0, 1, vec![("line", 1.)]),
    ];
    assert_eq!(said, expected);
    let join: Vec<Point> = serde_json::from_value(lines[2]["join"].clone()).unwrap();
    assert!(metres(join[0], at(1000.)) < 1e-3 && metres(join[1], at(1005.)) < 1e-3);
    assert!(lines.iter().filter(|l| !l["join"].is_null()).count() == 1);
    // Yellow has an edge on the light map only.
    let edge = &lines[1]["looks"][0];
    assert!(edge["colors"][0].is_u64() && edge["colors"][1].is_null() && edge["width"][0] == json!([10., 9.]));
    assert!(lines[4]["looks"][0]["dash"].is_array() && lines[1]["looks"][1]["dash"].is_null());
    // The step that is looked at is stronger, and the friend's way stays.
    update(&mut t, json!({"progress":{"focus":2}}));
    let told = laid(&t);
    let strong: Vec<_> = [0, 1, 4, 9].map(|i| told["lines"][i]["looks"][0]["strength"].as_f64().unwrap()).into();
    assert_eq!(strong, [1., 0.4, 0.4, 1.]);
    // What waits for its tracks is not there yet, and a tunnel is where the flat map has it.
    let path = trip::decode("m}d`Hccas@j@oCjHaa@", 1e5);
    let ride = |waiting: bool| {
        json!([{"ride":{"legs":[{"line":{"name":"IC5","category":"IC","mode":1}}],"stops":[]},"path":path,
            "waiting":waiting}])
    };
    update(&mut t, json!({"route":ride(true)}));
    assert_eq!(laid(&t)["lines"], json!([]));
    update(&mut t, json!({"route":ride(false)}));
    let l = &laid(&t)["lines"][0];
    assert!(!l["tunnels"].as_array().unwrap().is_empty() && l["to"] == json!(path.len() - 1), "{l}");
    // On surveyed tracks beside the map's tunnel only whoever laid it there knows where that is.
    let mut beside = ride(false);
    beside[0]["path"] = path.iter().map(|p| json!([p[0], p[1] + 0.0004])).collect();
    update(&mut t, json!({ "route": beside }));
    assert_eq!(laid(&t)["lines"][0]["tunnels"], json!([]));
    beside[0]["bores"] = (0..path.len()).map(|i| json!(u8::from(i + 1 == path.len()))).collect();
    update(&mut t, json!({ "route": beside }));
    let l = &laid(&t)["lines"][0];
    assert!(l["tunnels"].as_array().unwrap().len() == 1 && l["tunnels"][0][1].as_f64().unwrap() > 0.999, "{l}");
}
/// Over a bridge in Zug and on the street under it, and on the rope to the Säntis, as the vehicles there.
#[test]
fn a_ride_goes_over_the_deck_or_on_the_rope_that_carries_it() {
    use crate::houses::tests::{Town, STYLE};
    let middle = world([8.51651, 47.17995]);
    let Some(mut town) = Town::over(middle, 418, STYLE, |_| None) else { return };
    town.rest();
    let eye = Eye::new(&town.map.camera, Some(&town.map.land));
    let lift = |toward: DVec2, mode| {
        let end = |far: f64| lon_lat(middle + toward * DVec2::new(1., -1.) * far / 27_240_000.);
        let leg = Leg { kind: "ride".into(), path: vec![end(-10.), end(10.)], mode: Some(mode), ..Leg::default() };
        Route::build(vec![leg]).lift(0, &eye)
    };
    let east = DVec2::new(0.97, -0.24);
    assert!((lift(east.perp(), kante_line::LineMode::Train) - 6.5).abs() < 0.5);
    assert_eq!(lift(east, kante_line::LineMode::Bus), 0.);

    let (cable, toward) = crate::cableways::tests::santis();
    town.map.camera.middle = cable;
    town.rest();
    let eye = Eye::new(&town.map.camera, Some(&town.map.land));
    let end = |far: f64| lon_lat(cable + toward * DVec2::new(1., -1.) * far / 27_200_000.);
    let leg = Leg { kind: "ride".into(), path: vec![end(-10.), end(10.)], roped: true, ..Leg::default() };
    let hung = eye.rope(cable, toward).unwrap();
    assert!((Route::build(vec![leg]).lift(0, &eye) - (hung.sea - 418.)).abs() < 1. && hung.sea > 1500., "{hung:?}");
}
#[test]
fn signs_of_the_host_come_with_the_zoom_and_give_way() {
    let mut t = Transit::default();
    let hut = json!({"id":"a/1","at":[7.44,46.948],"glyph":"fork","name":"Hut","zooms":[13.2,99],"named":14,"order":1});
    let kiosk = json!({"id":"a/2","at":[7.44,46.948],"glyph":"bag","name":"Kiosk","zooms":[13.2,99],"named":14});
    let trail = json!({"name":"Trail","along":[[7.43,46.948],[7.45,46.948]],"named":14});
    update(&mut t, json!({"signs":["ski",[hut, kiosk, trail]]}));
    assert_eq!(frame(&mut t, 13., 0.).0, 0);
    frame(&mut t, 16., 1.);
    // (of two in one place there is the one that comes first)
    assert_eq!(
        t.hits.iter().map(|h| (h.kind, &h.id[..], h.label.is_some())).collect::<Vec<_>>(),
        [("sign", "ski/a/2", true)]
    );
    frame(&mut t, 13.6, 2.);
    assert!(t.hits.iter().all(|h| h.label.is_none()));
    // A village's name stays where it is.
    let camera = Camera { zoom: 16., ..camera() };
    let (free, _) = picture(&mut t, &camera, 3.);
    assert!(free.taken.is_empty() && !free.giving.is_empty() && !t.hits.is_empty());
    let mut village = crate::layers::Scene::default();
    village.places = vec![[0., 0., 390., 800.]];
    let (named, _) = drawn(village, &mut t, &camera, 4., None);
    assert!(named.giving.is_empty() && t.hits.is_empty());
    // What the traveller asked for is there before it.
    update(&mut t, json!({"search":[{"id":"x","at":[7.44,46.948],"selected":true}]}));
    frame(&mut t, 16., 9.);
    assert_eq!(t.hits.iter().map(|h| h.kind).collect::<Vec<_>>(), ["search"]);
    update(&mut t, json!({"search":[]}));
    update(&mut t, json!({"signs":["ski",[]]}));
    assert_eq!(frame(&mut t, 16., 20.).0, 0);
}
