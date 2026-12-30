use super::*;
use crate::{
    art::Art,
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
    let (scene, animate) = picture(layer, &camera, now);
    (scene.below.len() + scene.quads.len() + scene.top.len(), animate)
}
fn picture(layer: &mut Transit, camera: &Camera, now: f64) -> (crate::layers::Scene, bool) {
    let mut scene = crate::layers::Scene::default();
    let animate = layer.draw(&mut Frame {
        camera,
        eye: Eye::new(camera, None),
        below: false,
        now,
        dark: false,
        ratio: 2.,
        letters: &mut Letters::new(),
        scene: &mut scene,
        art: &Art::default(),
        files: &mut vec![],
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
#[test]
fn a_tunnel_fades_from_its_portal_and_keeps_its_length() {
    let a = [7.43, 46.948];
    let b = [7.44, 46.948];
    let c = [7.45, 46.948];
    let route = |portal: bool| {
        let mut t = Transit::default();
        update(
            &mut t,
            json!({"route":[{"kind":"ride","path":[a,b,c],"color":0xaa0000,"rail":[
                {"path":[a,b],"portal":portal},{"path":[b,c],"under":true}]}]}),
        );
        t.route.deep(0)
    };
    // The way in has eight short steps; without a known portal it is one pale stretch.
    assert_eq!(route(false), [0., 1.]);
    let deep = route(true);
    assert_eq!(deep.len(), 10);
    assert!(deep.windows(2).all(|d| d[0] <= d[1]) && deep[1] < 0.05 && deep[9] == 1.);
}
#[test]
fn tunnels_in_shares_of_the_way_are_cut_at_their_mouths() {
    let route = |tunnels: Value| {
        let mut t = Transit::default();
        let path = json!([[7.43, 46.948], [7.44, 46.948], [7.45, 46.948]]);
        update(&mut t, json!({"route":[{"kind":"ride","path":path,"tunnels":tunnels}]}));
        t.route.deep(0)
    };
    assert_eq!(route(json!([])), [0., 0.]);
    // From end to end no mouth is seen.
    assert_eq!(route(json!([[0, 1]])), [1., 1.]);
    let deep = route(json!([[0.25, 0.75]]));
    assert_eq!((deep[0], *deep.last().unwrap()), (0., 0.));
    assert!(deep.contains(&1.) && deep.iter().any(|&d| d > 0. && d < 0.05));
    assert_eq!(route(json!([[0.5, 1]])).last(), Some(&1.));
}
#[test]
fn boards_and_stairs_are_read_aloud_but_only_boards_are_tapped() {
    let mut t = Transit::default();
    let at = [7.44, 46.948];
    update(
        &mut t,
        json!({"route":[
        {"kind":"walk","path":[[7.4395, 46.948], at],"changes":[{"at":[7.4398, 46.948],"from":0,"to":-1,"way":"stairs","spoken":"Stairs down"}]},
        {"kind":"ride","step":1,"path":[at, [7.45, 46.948]],"calls":[
            {"at":at,"id":"a","name":"A","platform":"7","noun":"Platform"},{"at":[7.45, 46.948],"id":"b","name":"B"}]}]}),
    );
    frame(&mut t, 17., 0.);
    assert!(t.hits.iter().any(|h| h.kind == "call" && h.spoken == "Platform 7"));
    let stairs = t.hits.iter().find(|h| h.spoken == "Stairs down").unwrap();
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
    update(&mut t, json!({"route":[{"kind":"walk","path":path,"levels":[0, -1, -1],"heights":[0, -4.5, -4.5]}]}));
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
    update(&mut t, json!({"quiet":true}));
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
#[test]
fn a_host_learns_which_lines_lie_open_on_the_ground() {
    let mut t = Transit::default();
    let lines = |t: &Transit| serde_json::from_str::<Value>(&t.tell("lines").unwrap()).unwrap()["lines"].clone();
    assert_eq!((lines(&t), t.tell("else")), (json!([]), None));
    update(
        &mut t,
        json!({"route":[
            {"step":0,"kind":"friend","path":[[7.3,46.9],[7.31,46.9]]},
            {"step":0,"kind":"ride","path":[[7.4,46.9],[7.44,46.9]],"rail":[
                {"path":[[7.4,46.9],[7.41,46.9]],"portal":true},
                {"path":[[7.41,46.9],[7.43,46.9]],"under":true,"portal":true},
                {"path":[[7.43,46.9],[7.44,46.9]]}]},
            {"step":1,"kind":"walk","path":[[7.45,46.9],[7.451,46.9],[7.452,46.9],[7.453,46.9],[7.454,46.9]],
                "covered":[[1,2,false],[2,3,true]]},
            {"step":2,"kind":"walk","approx":true,"path":[[7.46,46.9],[7.461,46.9]]}]}),
    );
    let found = lines(&t);
    let ends: Vec<_> = (found.as_array().unwrap().iter())
        .map(|l| l.as_array().unwrap().iter().step_by(2).map(|x| x.as_f64().unwrap()).collect::<Vec<_>>())
        .map(|l| [l[0], l[l.len() - 1]].map(|x| (x * 1000.).round() / 1000.))
        .collect();
    // Not the friend's way, the tunnel, nor what is covered; a little way into the tunnel the line is still strong.
    assert_eq!(ends, [[7.4, 7.41], [7.43, 7.44], [7.45, 7.451], [7.453, 7.454], [7.46, 7.461]]);
    assert!(found[0].as_array().unwrap().iter().skip(1).step_by(2).all(|y| (y.as_f64().unwrap() - 46.9).abs() < 1e-9));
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
