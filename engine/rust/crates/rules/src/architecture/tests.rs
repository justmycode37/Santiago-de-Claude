use super::*;
use serde_json::json;

fn area(face: &Face) -> f64 {
    face.triangles
        .chunks_exact(6)
        .map(|t| {
            let a = ((t[2] - t[0]) * (t[5] - t[1]) - (t[3] - t[1]) * (t[4] - t[0])) * 0.5;
            assert!(a >= 0.);
            a
        })
        .sum()
}

#[test]
fn conjunctive_openings_preserve_wells_and_split_side_walls() {
    let outline = vec![[0., 0.], [20., 0.], [20., 20.], [0., 20.], [0., 0.]];
    let well = vec![[2., 2.], [2., 8.], [8., 8.], [8., 2.]];
    let rings = vec![outline, well];
    let uncut = Face::new(&rings, &[], true);
    assert_eq!(area(&uncut), 364.);
    let cut = [10., -1., 10., 2., 1.];
    // The second connector overlaps the first. An even-odd mask would fill the overlap.
    let floor = Face::new(&rings, &[cut, cut], true);
    assert!((area(&floor) - 359.).abs() < 0.001);
    let base: Vec<_> = floor.sides.chunks_exact(4).filter(|s| s[1] == 0. && s[3] == 0.).collect();
    assert_eq!(base, vec![&[0., 0., 9., 0.], &[11., 0., 20., 0.]]);
}

#[test]
fn select_overlapping_floor_and_keep_fractional_storeys() {
    let floor = |id: f64, z: f64, x: f64, track: bool| Level {
        id,
        z,
        track,
        slabs: vec![Slab { z, hidden: false, rings: vec![vec![[x, 0.], [x + 20., 0.], [x + 20., 20.], [x, 20.]]] }],
        ..Default::default()
    };
    let plan = Plan {
        levels: vec![floor(-0.5, -3.5, 0., false), floor(-0.4, -2., 50., false), floor(0., 0., 0., true)],
        ..Default::default()
    };
    let room = |i: usize| plan.room(&plan.levels[i]);
    assert_eq!(room(0).0.unwrap().id, 0.);
    assert!((room(0).1 - 2.25).abs() < 1e-8);
    assert!(room(1).0.is_none());
    assert_eq!(plan.storey(&plan.levels[2]).thickness, 1.2);
}

#[test]
fn connected_stairs_and_lifts_cut_different_surfaces() {
    let mut plan = Plan::default();
    plan.connectors.push(Connector {
        width: 3.,
        pts: vec![[36., 9., 0.], [18., 3., -2.5], [10., 0., -3.6]],
        hidden: false,
        ramp: true,
    });
    plan.lifts.push([5., 5., -5., 0.]);
    let floor = openings(&plan, -2.7, -0.05, true);
    assert_eq!(floor.len(), 1); // The short second span is inside the landing trim.
    assert!(floor.iter().all(|c| (c[4] - 1.62).abs() < 1e-8));
    assert!(floor[0][2] < 35.);
    let ceiling = openings(&plan, -4., -1., false);
    assert_eq!(ceiling[0], [5., 5., 5., 5., 1.6]);
    assert!(ceiling[1..].iter().all(|c| c[4] == 2.1));
}

#[test]
fn route_and_measured_doors_open_halls_without_displacing_stacked_shops() {
    let walls = vec![vec![[0., 0.], [20., 0.]]];
    let pin = |i, x, y| Pin { i, at: [x, y] };
    let plan = Plan {
        detail: true,
        levels: vec![
            Level {
                walls: walls.clone(),
                rooms: vec![Room { i: 1, ring: vec![[13., -2.], [15., -2.], [15., 2.], [13., 2.]] }],
                pins: vec![pin(2, 2., 1.), pin(3, 2., 2.)],
                ..Default::default()
            },
            Level { id: 1., z: 5., walls, pins: vec![pin(4, 2., -1.)], ..Default::default() },
        ],
        nodes: vec![[10., -3., 0., 0.], [10., 3., 0., 0.]],
        links: vec![[0, 1]],
        route: vec![[5., -3., 0., 0.], [5., 3., 0., 0.], [14., 3., 0., 0.], [14., -3., 0., 0.]],
        ..Default::default()
    };
    let [ground, upper] = [0, 1].map(|i| plan.storey(&plan.levels[i]));
    assert_eq!(ground.walls.len(), 4);
    assert!((ground.walls[0][1][0] - 3.9).abs() < 1e-8);
    assert!(ground.shops.is_empty());
    assert_eq!(ground.fronts.len(), 1);
    assert_eq!(upper.fronts[0].i, 4);
    assert_eq!(upper.fronts[0].line[0][1], -0.04);
    assert_eq!(plan.walls()[0], (0., ground.walls));
}

#[test]
fn a_level_map_asks_for_walls_with_their_doorways() {
    let head = json!({"key": "t", "origin": [8, 47], "levels": [{"id": 0, "z": 0}, {"id": -1, "z": -5}]});
    let (mut model, mut solid) = (head.clone(), head);
    model["graph"] = json!({"nodes": [[10, -3, 0], [10, 3, 0]], "edges": [{"a": 0, "b": 1}]});
    solid["walls"] = json!([{"level": 0, "z": 0, "kind": "wall", "line": [[0, 0], [20, 0]]},
        {"level": 0, "z": 0, "kind": "rail", "line": [[0, 5], [20, 5]]}]);
    let ask = |q: Value| -> Value { serde_json::from_str(&crate::answer(&q.to_string())).unwrap() };
    let id = &ask(json!({"ways": {"load": {"model": model.to_string(), "solid": solid.to_string()}}}))["is"]["id"];
    let reply = ask(json!({"architecture": {"walls": id}}));
    assert_eq!(reply["is"][0], json!([-1., []]));
    assert_eq!(reply["is"][1][0], 0.);
    assert_eq!(reply["is"][1][1].as_array().unwrap().len(), 2);
}

#[test]
fn standalone_polygon_preserves_survey_precision_and_accepts_many_openings() {
    let ring = vec![[0., 0.], [201.123456789, 0.], [201.123456789, 20.], [0., 20.]];
    let face = Question::Polygon(vec![ring.clone()]).answer();
    assert!(face["triangles"].as_array().unwrap().contains(&json!(201.123456789)));
    let openings: Vec<_> = (0..80)
        .map(|i| {
            let x = 1. + 2.5 * i as f64;
            [x, -1., x, 10., 0.5]
        })
        .collect();
    let cut = Face::new(&[ring], &openings, true);
    assert!((area(&cut) - (201.123456789 * 20. - 80. * 10.25)).abs() < 1e-5);
}
