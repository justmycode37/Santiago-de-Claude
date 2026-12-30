use super::*;

fn station() -> Station {
    Station::new(&json!({
        "graph":{"nodes":[[0,0,0],[10,0,1],[0,10,0],[0,10,1],[0,10,2],[10,0,2]],
            "edges":[{"a":0,"b":1,"kind":"stairs","closed":{"from":"2026-01-01","until":"2026-02-01","note":"Works"}},
            {"a":0,"b":2},{"a":2,"b":3,"kind":"elevator"},{"a":3,"b":4,"kind":"elevator"},{"a":3,"b":1},
            {"a":4,"b":5},{"a":1,"b":5,"kind":"escalator","oneway":true}]},
        "stops":[{"ref":"7","node":0,"nodes":[0,2]},{"ref":"8","node":1}],
        "sectors":[{"ref":"7","name":"A","node":0},{"ref":"7","name":"B","node":2}],
        "entrances":[{"name":"North hall","node":0}]
    }))
    .unwrap()
}
fn node(n: usize) -> Value {
    json!({"node":n})
}

#[test]
fn lifts_charge_one_wait_and_preferences_are_query_local() {
    let g = station();
    let p = Prefs { step_free: true, ..Default::default() };
    let walk = g.route(&node(0), &node(1), &p).unwrap();
    assert_eq!(walk.used, 0);
    assert_eq!(walk.nodes, [0, 2, 3, 1]);
    assert_eq!(g.route(&node(2), &node(4), &p).unwrap().seconds, 43);
    let stairs = g.route(&node(0), &node(1), &Prefs::default()).unwrap();
    assert_eq!(stairs.nodes, [0, 1]);
    assert_eq!(stairs.seconds, 15);
}
#[test]
fn one_way_and_partial_edges() {
    let g = station();
    let p = Prefs::default();
    assert_eq!(g.route(&node(1), &node(5), &p).unwrap().nodes, [1, 5]);
    assert_eq!(g.route(&node(5), &node(1), &p).unwrap().nodes, [5, 4, 3, 1]);
    let walk = g.route(&json!({"edge":1,"s":0.2}), &json!({"edge":1,"s":0.8}), &p).unwrap();
    assert_eq!((walk.length, walk.seconds), (6, 5));
}
#[test]
fn avoid_escalators_or_report_the_exception() {
    let prefs = Prefs { no_escalators: true, ..Default::default() };
    let alternate = station().route(&node(1), &node(5), &prefs).unwrap();
    assert_eq!(alternate.nodes, [1, 3, 4, 5]);
    assert!(alternate.relaxed.is_empty());
    let only = Station::new(&json!({"graph":{"nodes":[[0,0,0],[10,0,1]],
        "edges":[{"a":0,"b":1,"kind":"escalator"}]}}))
    .unwrap();
    let walk = only.route(&node(0), &node(1), &prefs).unwrap();
    assert_eq!(walk.relaxed, ["noEscalators"]);
    assert_ne!(walk.used, 0);
}

#[test]
fn date_bounds_and_sector_choice() {
    let g = station();
    let mut p = Prefs { day: "2026-01-01".into(), ..Default::default() };
    let from = json!({"stop":{"ref":"Gleis 7A"}});
    let r = g.route(&from, &node(1), &p).unwrap();
    assert_eq!(r.nodes, [0, 2, 3, 1]);
    assert_eq!(r.closures[0]["note"], "Works");
    assert!(!r.blocked, "an open detour is usable");
    assert_eq!(g.sector_times(&from, &node(1), &p).unwrap()["best"], "B");
    p.day = "2026-02-01".into();
    assert_eq!(g.sector_times(&from, &node(1), &p).unwrap()["best"], "A");
    assert_eq!(g.route(&json!({"entrance":"north"}), &node(1), &p).unwrap().nodes, [0, 1]);
}
#[test]
fn walking_up_to_a_closure_is_not_a_transfer() {
    let g = Station::new(&json!({
        "graph":{"nodes":[[0,0,0],[10,0,0],[20,0,0]],
            "edges":[{"a":0,"b":1},{"a":1,"b":2,"closed":{"note":"Works"}}]},
        "stops":[{"ref":"7","node":2}]
    }))
    .unwrap();
    let p = Prefs::default();
    let short = g.route(&node(0), &node(2), &p).unwrap();
    assert!(short.incomplete && short.blocked);
    let through = g.route(&node(2), &node(0), &p).unwrap();
    assert!(through.through && through.blocked);
}

#[test]
fn closed_lift_with_no_level_list_applies_to_all_floors() {
    let mut model = json!({
        "graph":{"nodes":[[0,0,0],[0,0,1],[0,0,2]],"edges":[
            {"a":0,"b":1,"kind":"elevator"},{"a":1,"b":2,"kind":"elevator"}]},
        "connectors":[{"kind":"elevator","xy":[0,0],"closed":true}]
    });
    let mask = |m: &Value| Station::new(m).unwrap().closed("2026-12-08");
    assert_eq!(mask(&model), [true, true]);
    model["connectors"][0]["levels"] = json!([]);
    assert_eq!(mask(&model), [true, true]);
    model["connectors"][0]["levels"] = json!([0, 1]);
    assert_eq!(mask(&model), [true, false]);
}

#[test]
fn graph_snap_respects_the_day_without_resolving_a_stop() {
    let g = Station::new(&json!({
        "graph":{"nodes":[[0,0,0],[10,0,0]],"edges":[
            {"a":0,"b":1,"closed":{"until":"2026-12-09"}}]},
        "stops":[{"node":0,"at":[0,0],"ref":""}]
    }))
    .unwrap();
    let position = json!({"xy":[2,1]});
    assert_eq!(g.resolve(&position, "2026-12-09")[0].stop, Some(0));
    assert!(g.snap_to_graph(&position, "2026-12-08").is_none());
    let hit = g.snap_to_graph(&position, "2026-12-09").unwrap();
    assert_eq!(hit.edge, Some(0));
    assert_eq!(hit.point, [2., 0., 0.]);
    assert_eq!(hit.dist, 1.);
}

#[test]
fn equal_cost_bays_preserve_the_station_walk() {
    // At Dachsen the same UIC covers three unnumbered bays with different directions.
    let file = include_str!("../../../../../data/stations3d/dachsen.js");
    let model: Value = serde_json::from_str(file.split_once("] = ").unwrap().1.trim().trim_end_matches(';')).unwrap();
    let g = Station::new(&model).unwrap();
    let bay = json!({"stop":{"uic":"8573455","ref":""}});
    let walk = g.route(&bay, &bay, &Prefs::default()).unwrap();
    assert_eq!(walk.nodes, [8]);
    assert_eq!(walk.src_cand.stop, walk.dst_cand.stop);
}

#[test]
fn a_platform_and_its_approach_can_share_a_closure_notice() {
    let g = Station::new(&json!({
        "graph":{"nodes":[[0,0,0],[4,0,1],[8,0,2]],"edges":[
            {"a":0,"b":1,"kind":"stairs","closed":{"note":"Works"}},
            {"a":1,"b":2,"kind":"stairs","closed":{"note":"Works"}}]},
        "stops":[{"ref":"3","node":2,"closed":{"note":"Works"}}]
    }))
    .unwrap();
    let walk = g.route(&node(0), &json!({"stop":{"ref":"3"}}), &Prefs::default()).unwrap();
    assert_eq!(walk.closures.iter().map(|c| &c["what"]).collect::<Vec<_>>(), ["stop", "edge"]);
}

#[test]
fn bad_edges_leave_the_good_edges_and_their_closures_in_place() {
    let station = Station::new(&json!({
        "graph":{"nodes":[[4,4,0],[20,4,0],[36,4,0],[36,16,0]],
        "edges":[{"a":0,"b":1},{"a":-1,"b":1},{"a":1,"b":2,"closed":{"until":"2026-12-08"}},
                 {"a":0,"b":99},{"a":2,"b":3}]}
    }))
    .unwrap();
    assert_eq!(station.closed("2026-12-07"), [false, false, true, false, false]);
    let prefs = Prefs { day: "2026-12-08".into(), ..Default::default() };
    let walk = station.route(&node(0), &node(3), &prefs).unwrap();
    assert!(!walk.blocked);
    assert_eq!(walk.nodes, [0, 1, 2, 3]);
    let edges: Vec<_> = walk.segs.iter().map(|s| json!(s)["edge"].as_u64().unwrap()).collect();
    assert_eq!(edges, [0, 2, 4]);
    for edge in [1, 3] {
        assert!(station.resolve(&json!({"edge":edge,"s":0.5}), &prefs.day).is_empty());
    }
}

fn zurich() -> Station {
    let file = include_str!("../../../../../data/stations3d/zurich.js");
    let model: Value = serde_json::from_str(file.split_once("] = ").unwrap().1.trim().trim_end_matches(';')).unwrap();
    Station::new(&model).unwrap()
}

#[test]
fn zurich_three_to_eleven_across_the_sihl_stairs_reopening() {
    let g = zurich();
    let stop = |name: &str| {
        let s = g.stops.iter().find(|s| s["ref"] == name).unwrap();
        json!({"stop":{"ref":name, "uic":s["uic"], "at":s["xy"]}})
    };
    let stairs = g.closures.iter().find(|(c, _)| c["name"] == "Aufgang Sihl").unwrap().1[0];
    for (day, closed) in [("2026-12-22", true), ("2026-12-23", false), ("2026-12-28", false)] {
        assert_eq!(g.closed(day)[stairs], closed);
        let prefs = Prefs { day: day.into(), ..Default::default() };
        let walk = g.route(&stop("3"), &stop("11"), &prefs).unwrap();
        assert!(walk.src_cand.at && walk.dst_cand.at && !walk.blocked);
        assert_eq!((walk.seconds, walk.length), (128, 149));
    }
}

#[test]
fn zurich_whole_platform_and_quay_are_different() {
    let g = zurich();
    let p = Prefs { day: "2026-12-28".into(), ..Default::default() };
    let a = json!({"stop":{"ref":"41/42"}});
    let b = json!({"stop":{"ref":"14"}});
    let r = g.route(&a, &b, &p).unwrap();
    assert_eq!(r.seconds, 78);
    let quay = |name: &str| json!({"stop":{"ref":name,"at":g.stops.iter().find(|s|s["ref"]==name).unwrap()["xy"]}});
    let mut from = quay("41");
    from["stop"]["ref"] = json!("41/42");
    let q = g.route(&from, &quay("14"), &p).unwrap();
    assert!(q.src_cand.at && q.dst_cand.at);
    assert_eq!(q.seconds, 191);
    let measured = Change {
        room_s: 180.,
        walk_s: q.seconds.into(),
        said: Some(Limits { spare_s: Some(0.), tight_over_s: Some(60.), missed_over_s: None }),
        ..Default::default()
    };
    assert_eq!(measured.timing(), Timing { spare: -11., level: "tight", stands: true });
    let accessible = g.route(&from, &quay("14"), &Prefs { step_free: true, ..p }).unwrap();
    assert_eq!(accessible.seconds, 252);
    assert!(accessible.relaxed.is_empty());
}

// ----- The line somebody walks (shape.rs) -----

fn drawn(key: &str) -> (Value, Station) {
    let read = |name: String| -> Value {
        let path = format!("{}/../../../../data/stations3d/{name}.js", env!("CARGO_MANIFEST_DIR"));
        let text = std::fs::read_to_string(path).unwrap();
        serde_json::from_str(text.split_once("] = ").unwrap().1.trim().trim_end_matches(';')).unwrap()
    };
    let (mut model, solid) = (read(key.into()), read(format!("{key}.solid")));
    model["solid"] = solid;
    let station = Station::new(&model).unwrap();
    (model, station)
}
/// Metres to the nearest edge of the floors at `p`; negative outside of them.
fn room(model: &Value, p: Point) -> f64 {
    let mut edge = f64::INFINITY;
    let mut inside = false;
    for s in list(&model["solid"]["slabs"]).iter().filter(|s| number(&s["level"]) == p[2]) {
        let rings = list(&s["rings"]);
        let area = Area::new(&json!({"level":p[2],"ring":rings[0],"holes":rings[1..]}));
        inside |= area.contains(p);
        for r in &area.rings {
            for w in r.windows(2) {
                edge = edge.min(distance(p, along(w[0], w[1], project(w[0], w[1], p))));
            }
        }
    }
    if inside {
        edge
    } else {
        -edge
    }
}
fn metres(pts: &[Point]) -> f64 {
    pts.windows(2).map(|w| distance(w[0], w[1])).sum()
}

#[test]
fn a_walk_keeps_clear_of_an_opening_and_goes_straight_into_the_stairs() {
    // A hall of 40 by 20 m with an opening in it: the graph goes along its corners.
    let model = json!({
        "levels":[{"id":0,"z":0},{"id":1,"z":4}],
        "graph":{"nodes":[[2,10,0],[14.5,13.5,0],[25.5,13.5,0],[36,10,0],[44,10,1]],"edges":[
            {"a":0,"b":1},{"a":1,"b":2},{"a":2,"b":3},{"a":3,"b":4,"kind":"stairs"}]},
        "solid":{"slabs":[{"level":0,"rings":[[[0,0],[40,0],[40,20],[0,20],[0,0]],
            [[15,7],[25,7],[25,13],[15,13],[15,7]]]}]}
    });
    let walk = Station::new(&model).unwrap().walk(&node(0), &node(4), &Prefs::default()).unwrap();
    let shape = walk.shape.as_ref().unwrap();
    assert_eq!(shape.pts.len(), shape.segs.len() + 1);
    assert_eq!(shape.starts.len(), walk.pts.len());
    assert_eq!(shape.dists.len(), shape.pts.len());
    assert!(shape.dists.windows(2).all(|w| w[0] <= w[1]));
    let mut metres_along = 0.;
    for (i, seg) in walk.segs.iter().enumerate() {
        let pieces = &shape.segs[shape.starts[i]..shape.starts[i + 1]];
        assert!(!pieces.is_empty() && pieces.iter().all(|&s| s == i));
        metres_along += seg.len;
        assert_eq!(shape.dists[shape.starts[i + 1]], (metres_along * 100.).round() / 100.);
    }
    let past: Vec<_> = shape.pts.iter().filter(|p| p[0] > 14. && p[0] < 26.).collect();
    assert!(past.iter().all(|p| room(&model, **p) > 1.1), "{past:?}");
    // Past it in one wide bend, not from corner to corner.
    let side = |w: &[Point]| (w[1][0] - w[0][0]) * (w[2][1] - w[1][1]) - (w[1][1] - w[0][1]) * (w[2][0] - w[1][0]);
    let at: Vec<_> = shape.pts.iter().filter(|p| p[0] > 15. && p[0] < 25.).copied().collect();
    assert!(at.windows(3).all(|w| side(w) <= 0.05), "{at:?}");
    // In line with the flight, which begins in the middle of its mouth.
    let k = shape.pts.iter().position(|p| *p == [36., 10., 0.]).unwrap();
    assert!((shape.pts[k - 1][1] - 10.).abs() < 0.3, "{:?}", shape.pts);
    assert!(metres(&shape.pts) < 1.12 * metres(&walk.pts));
    // No sharp corner.
    let turn = |w: &[Point]| {
        let h = |a: Point, b: Point| (b[1] - a[1]).atan2(b[0] - a[0]).to_degrees();
        let d = (h(w[1], w[2]) - h(w[0], w[1])).rem_euclid(360.);
        d.min(360. - d)
    };
    assert!(shape.pts[..=k].windows(3).all(|w| turn(w) < 35.), "{:?}", shape.pts);
    // Routing without the companion model keeps the same graph and distances.
    let mut bare = model.clone();
    bare.as_object_mut().unwrap().remove("solid");
    let plain = Station::new(&bare).unwrap().walk(&node(0), &node(4), &Prefs::default()).unwrap();
    assert!(plain.shape.is_none());
    assert_eq!(plain.dists, walk.dists);
    assert_eq!(walk.dists, shape.starts.iter().map(|&i| shape.dists[i]).collect::<Vec<_>>());
    assert_eq!((plain.pts, plain.seconds, plain.length), (walk.pts, walk.seconds, walk.length));
}

#[test]
fn a_thin_wall_is_gone_round_and_a_door_is_gone_through() {
    let model = |wall: Value| {
        json!({
            "levels":[{"id":0,"z":0}],
            "graph":{"nodes":[[3,3,0],[10,9,0],[17,3,0]],"edges":[{"a":0,"b":1},{"a":1,"b":2}]},
            "solid":{"slabs":[{"level":0,"rings":[[[0,0],[20,0],[20,12],[0,12],[0,0]]]}],"walls":[{"kind":"wall","level":0,"line":wall}]}
        })
    };
    let crossing = |wall: Value| {
        let shape = Station::new(&model(wall)).unwrap().walk(&node(0), &node(2), &Prefs::default()).unwrap().shape;
        let pts = shape.unwrap().pts;
        let w = pts.windows(2).find(|w| w[0][0] <= 10. && w[1][0] > 10.).unwrap();
        w[0][1] + (10. - w[0][0]) / (w[1][0] - w[0][0]) * (w[1][1] - w[0][1])
    };
    assert!(crossing(json!([[10, 0], [10, 7]])) > 7.4);
    // Drawn from edge to edge: the graph, which goes through it, knows where its door is. Nowhere else.
    let y = crossing(json!([[10, 0], [10, 12]]));
    assert!((y - 9.).abs() < 0.8, "{y}");
}

/// Where a line goes through a wall, touching it not counted.
fn passes(a: Point, b: Point, c: [f64; 2], d: [f64; 2]) -> Option<Point> {
    let cross = |p: [f64; 2], q: [f64; 2], r: [f64; 2]| (q[0] - p[0]) * (r[1] - p[1]) - (q[1] - p[1]) * (r[0] - p[0]);
    let (p, q) = ([a[0], a[1]], [b[0], b[1]]);
    let (s, t) = (cross(c, d, p), cross(c, d, q));
    (s * t < 0. && cross(p, q, c) * cross(p, q, d) < 0.).then(|| along(a, b, s / (s - t)))
}

#[test]
fn a_railing_before_the_stairs_is_not_gone_through() {
    let rail = [[8., 5.], [11.5, 5.]];
    let model = json!({
        "levels":[{"id":0,"z":0},{"id":1,"z":4}],
        "graph":{"nodes":[[10,0,1],[10,4,0],[12.5,4.3,0],[12.5,13,0]],
            "edges":[{"a":0,"b":1,"kind":"stairs"},{"a":1,"b":2},{"a":2,"b":3}]},
        "solid":{"slabs":[{"level":0,"rings":[[[0,0],[20,0],[20,14],[0,14],[0,0]]]}],"walls":[{"kind":"rail","level":0,"line":rail}]}
    });
    let shape = Station::new(&model).unwrap().walk(&node(0), &node(3), &Prefs::default()).unwrap().shape.unwrap();
    assert!(shape.pts.windows(2).all(|w| passes(w[0], w[1], rail[0], rail[1]).is_none()), "{:?}", shape.pts);
}

/// The way in the graph leads through a shop: in and out by the doors it knows.
#[test]
fn a_shop_is_gone_through_by_its_doors() {
    let model = json!({
        "levels":[{"id":0,"z":0}],
        "graph":{"nodes":[[2,7,0],[6,2.5,0],[14,2.5,0],[18,7,0]],"edges":[{"a":0,"b":1},{"a":1,"b":2},{"a":2,"b":3}]},
        "solid":{"slabs":[{"level":0,"rings":[[[0,0],[20,0],[20,9],[0,9],[0,0]]]}],
            "rooms":[{"level":0,"ring":[[6,0],[14,0],[14,9],[6,9]]}]}
    });
    let shape = Station::new(&model).unwrap().walk(&node(0), &node(3), &Prefs::default()).unwrap().shape.unwrap();
    for x in [6., 14.] {
        let w = shape.pts.windows(2).find(|w| w[0][0] <= x && w[1][0] > x).unwrap();
        let y = along(w[0], w[1], (x - w[0][0]) / (w[1][0] - w[0][0]))[1];
        assert!((y - 2.5).abs() < 1., "{x}: {y}");
    }
}

#[test]
fn a_round_that_ends_where_it_began_keeps_its_line() {
    for (end, far) in [([5., 5.], 9.), ([5.1, 5.1], 9.), ([5., 5.], 6.1), ([5.3, 5.], 6.2)] {
        let model = json!({
            "levels":[{"id":0,"z":0}],
            "graph":{"nodes":[[5,5,0],[far,5,0],[end[0],end[1],0]],"edges":[{"a":0,"b":1},{"a":1,"b":2}]},
            "solid":{"slabs":[{"level":0,"rings":[[[0,0],[20,0],[20,12],[0,12],[0,0]]]}]}
        });
        let r = Station::new(&model).unwrap().walk(&node(0), &node(2), &Prefs::default()).unwrap();
        let shape = r.shape.unwrap();
        assert!(shape.pts.iter().flatten().all(|v| v.is_finite()));
        assert_eq!((shape.pts, shape.segs), (r.pts, vec![0, 1]), "{end:?} {far}");
    }
}

#[test]
fn graph_metres_are_the_drawing_boundaries_for_every_edge_kind() {
    let model = json!({
        "graph":{"nodes":[[0,0,0],[1,0,0],[4,0,1],[7,0,0],[10,0,1],[10,0,0]],"edges":[
            {"a":0,"b":1,"kind":"walk","len":1.004},
            {"a":1,"b":2,"kind":"stairs"},
            {"a":2,"b":3,"kind":"escalator"},
            {"a":3,"b":4,"kind":"ramp"},
            {"a":4,"b":5,"kind":"elevator"}]},
        "levels":[{"id":0,"z":0},{"id":1,"z":4}],
        "solid":{"slabs":[{"level":0,"rings":[[[-1,-1],[11,-1],[11,1],[-1,1]]]}]}
    });
    let station = Station::new(&model).unwrap();
    let prefs = Prefs::default();
    let graph = station.route(&node(0), &node(5), &prefs).unwrap();
    let walk = station.walk(&node(0), &node(5), &prefs).unwrap();
    let shape = walk.shape.unwrap();
    assert_eq!(graph.dists, [0., 1., 6., 11., 16., 16.]);
    assert_eq!(shape.starts, [0, 1, 2, 3, 4, 5]);
    assert_eq!(shape.dists, graph.dists);
    assert_eq!(walk.seconds, graph.seconds);
    let same = station.walk(&node(0), &node(0), &prefs).unwrap();
    assert!(same.shape.is_none());
    assert_eq!(same.dists, [0.]);
}

#[test]
fn invalid_graphs_are_rejected_without_guessing_node_levels() {
    for graph in [
        json!(null),
        json!({"nodes": [],"edges": {}}),
        json!({"nodes": [[1,2]],"edges": []}),
        json!({"nodes": [[1,2,"platform"]],"edges": []}),
    ] {
        assert!(Station::new(&json!({"graph":graph})).is_err());
    }
}

#[test]
fn unusable_drawing_data_keeps_the_graph_intact() {
    let mut m = json!({"graph":{"nodes":[[1,1,0],[5,5,0]], "edges":[{"a":0,"b":1}]}});
    let walk = |m: &Value| Station::new(m).unwrap().walk(&node(0), &node(1), &Prefs::default()).unwrap();
    let graph = json!(walk(&m));
    let slabs = json!([{"level":0,"rings":[[[0,0],[0,6],[6,6],[6,0]]]}]);
    m["floor"] = json!({"slabs":slabs});
    assert_eq!(json!(walk(&m)), graph);
    for solid in [
        json!(false),
        json!({"slabs":[{"level":0,"rings":[]}]}),
        json!({"slabs":[{"level":0,"rings":[[[0,0],[0,6],[6,null],[6,0]]]}]}),
        json!({"slabs":slabs,"walls":[{"kind":"wall","level":0,"line":[[1,1]]}]}),
        json!({"slabs":slabs,"rooms":[{"level":0,"ring":[[0,0],[1,1]]}]}),
    ] {
        m["solid"] = solid;
        assert_eq!(json!(walk(&m)), graph);
    }
    m["floor"] = json!({});
    m["solid"] = json!({"slabs":slabs});
    assert!(walk(&m).shape.is_some());
}

#[test]
fn walked_ways_stay_on_the_floors_of_the_main_stations() {
    let (mut near, mut was, mut all, mut old) = (0, 0, 0, 0);
    for (key, pairs) in [
        ("zurich", vec![("41/42", "14"), ("43/44", "3"), ("31", "7"), ("21", "41/42")]),
        ("bern", vec![("3", "8"), ("1", "12")]),
        ("lausanne", vec![("1", "7")]),
        ("olten", vec![("2", "8")]),
        ("winterthur", vec![("1", "8")]),
        ("basel", vec![("4", "12")]),
    ] {
        let (model, g) = drawn(key);
        for (a, b) in pairs {
            let stop = |r: &str| json!({"stop":{"ref":r}});
            let p = Prefs { day: "2026-12-28".into(), ..Default::default() };
            let r = g.walk(&stop(a), &stop(b), &p).unwrap();
            let shape = r.shape.as_ref().unwrap();
            assert_eq!(r.dists, shape.starts.iter().map(|&i| shape.dists[i]).collect::<Vec<_>>());
            assert_eq!(shape.starts.len(), r.pts.len());
            assert_eq!(shape.dists.len(), shape.pts.len());
            assert!(shape.dists.windows(2).all(|w| w[0] <= w[1]));
            assert_eq!(shape.dists.last().unwrap().round() as u32, r.length);
            assert_eq!((shape.pts[0], *shape.pts.last().unwrap()), (r.pts[0], *r.pts.last().unwrap()));
            // Every edge of the way keeps a piece, in its order: steps and levels hang on them.
            assert!(shape.segs.windows(2).all(|w| w[1] == w[0] || w[1] == w[0] + 1));
            assert_eq!((shape.segs[0], *shape.segs.last().unwrap()), (0, r.segs.len() - 1));
            let beside = |p: Point| {
                r.pts
                    .windows(2)
                    .map(|w| distance(p, along(w[0], w[1], project(w[0], w[1], p))))
                    .fold(f64::MAX, f64::min)
            };
            for (pts, isnew) in [(&r.pts, false), (&shape.pts, true)] {
                for w in pts.windows(2).filter(|w| w[0][2] == w[1][2] && w[0][2] == w[0][2].round()) {
                    let n = (distance(w[0], w[1]) / 0.5).ceil().max(1.) as usize;
                    for k in 0..n {
                        let p = along(w[0], w[1], k as f64 / n as f64);
                        let free = room(&model, p);
                        if isnew {
                            assert!(free > -0.02 || beside(p) < 0.7, "{key} {a} {b}: {p:?} is {free} off the floor");
                            (near, all) = (near + usize::from(free < 1.), all + 1);
                        } else {
                            (was, old) = (was + usize::from(free < 1.), old + 1);
                        }
                    }
                }
            }
            // Through a wall or a railing only where the graph goes through one, or stands at it.
            let solid = &model["solid"];
            let walls = list(&solid["walls"]).iter().filter(|w| w["kind"] == "wall" || w["kind"] == "rail");
            for wall in walls.chain(list(&solid["av"]["walls"])) {
                let line: Vec<[f64; 2]> =
                    list(&wall["line"]).iter().map(|p| [p[0].as_f64().unwrap(), p[1].as_f64().unwrap()]).collect();
                let on = |w: &[Point]| w[0][2] == w[1][2] && w[0][2] == number(&wall["level"]);
                for s in line.windows(2) {
                    for q in shape.pts.windows(2).filter(|w| on(w)).filter_map(|w| passes(w[0], w[1], s[0], s[1])) {
                        assert!(beside(q) < 1.3, "{key} {a} {b}: through a wall at {q:?}");
                    }
                }
            }
            assert!(metres(&shape.pts) < 1.08 * metres(&r.pts) + 4., "{key} {a} {b}");
        }
    }
    // Half of what was right beside an edge is not any more; the rest are doors and the mouths of stairs.
    let (now, before) = (near as f64 / all as f64, was as f64 / old as f64);
    assert!(now < before / 2., "{before:.2} -> {now:.2}");
}
