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
    let storeys = Plan {
        levels: vec![floor(-0.5, -3.5, 0., false), floor(-0.4, -2., 50., false), floor(0., 0., 0., true)],
        ..Default::default()
    }
    .build();
    assert_eq!(storeys[0].over, Some(0.));
    assert!((storeys[0].height - 2.25).abs() < 1e-8);
    assert_eq!(storeys[1].over, None);
    assert_eq!(storeys[2].thickness, 1.2);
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
    let lv = json!({"id":0,"z":0,"walls":[[[0,0],[20,0]]],
        "rooms":[{"i":1,"ring":[[13,-2],[15,-2],[15,2],[13,2]]}],
        "pins":[{"i":2,"at":[2,1]},{"i":3,"at":[2,2]}]});
    let upper = json!({"id":1,"z":5,"walls":[[[0,0],[20,0]]],"pins":[{"i":4,"at":[2,-1]}]});
    let request = json!({"architecture":{"plan":{
        "detail":true,"levels":[lv,upper],
        "nodes":[[10,-3,0,0],[10,3,0,0]],"links":[[0,1]],
        "route":[[5,-3,0,0],[5,3,0,0],[14,3,0,0],[14,-3,0,0]]
    }}});
    let reply: Value = serde_json::from_str(&crate::answer(&request.to_string())).unwrap();
    let rows = reply["is"].as_array().unwrap();
    let walls = rows[0]["walls"].as_array().unwrap();
    assert_eq!(walls.len(), 4);
    assert!((walls[0][1][0].as_f64().unwrap() - 3.9).abs() < 1e-8);
    assert_eq!(rows[0]["shops"], json!([]));
    assert_eq!(rows[0]["fronts"].as_array().unwrap().len(), 1);
    assert_eq!(rows[1]["fronts"][0]["i"], 4);
    assert_eq!(rows[1]["fronts"][0]["line"][0][1], -0.04);
    let mut map = request;
    map["architecture"]["plan"]["wallsOnly"] = json!(true);
    let reply: Value = serde_json::from_str(&crate::answer(&map.to_string())).unwrap();
    assert_eq!(reply["is"][0]["walls"], rows[0]["walls"]);
    assert_eq!(reply["is"][0]["fronts"], json!([]));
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
