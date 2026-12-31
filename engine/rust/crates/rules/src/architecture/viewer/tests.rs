use super::*;

struct Answer {
    is: Value,
    data: Vec<f32>,
}
fn ask(command: Value) -> Answer {
    let is = answered(command);
    assert!(is.is.get("wrong").is_none(), "{}", is.is);
    is
}
fn answered(command: Value) -> Answer {
    let out = prepare(command.to_string().as_bytes());
    let n = u32::from_le_bytes(out[..4].try_into().unwrap()) as usize;
    let data = out[(4 + n).next_multiple_of(4)..].as_chunks::<4>().0;
    let data: Vec<_> = data.iter().map(|b| f32::from_le_bytes(*b)).collect();
    assert!(data.iter().all(|v| v.is_finite()));
    Answer { is: serde_json::from_slice(&out[4..4 + n]).unwrap(), data }
}
impl Answer {
    /// The vertices of a group.
    fn group(&self, name: &str, stride: usize) -> Vec<&[f32]> {
        let mut at = 0;
        for g in self.is["groups"].as_array().unwrap() {
            let n = g["count"].as_u64().unwrap() as usize * stride;
            if g["name"] == name {
                return self.data[at..at + n].chunks(stride).collect();
            }
            at += n
        }
        vec![]
    }
    fn total(&self, stride: usize) {
        let n: u64 = self.is["groups"].as_array().unwrap().iter().map(|g| g["count"].as_u64().unwrap()).sum();
        assert_eq!(n as usize * stride, self.data.len())
    }
}

/// Which places on the street floor somebody sees from another, by the names that stay.
fn seen_from(station: &Value, [x, y]: [f64; 2], to: &[([f64; 2], Option<usize>)]) -> Vec<bool> {
    let items: Vec<_> = (to.iter())
        .map(|&([x, y], room)| json!({"kind": "stops", "at": [x, 1.6, -y], "floor": 0, "room": room, "size": [1, 1]}))
        .collect();
    let eye = json!({"at": [x, 1.6, -y], "floor": 0, "station": station});
    let shown = labels::tests::place(json!({"eye": eye}), items);
    (0..to.len()).map(|i| shown.iter().any(|l| l.0 == i)).collect()
}

/// A hall 40 by 12 m with a wall across it that has a doorway between y = 5 and 7, over a platform
/// with a track, joined by stairs, a lift that is not on the way, a shop and a sign.
fn station() -> Value {
    let floor = |level: f64, z: f64| json!({"level": level, "z": z, "rings": [[[0, 0], [40, 0], [40, 12], [0, 12]]]});
    json!({
        "levels": [{"id": 0, "z": 0, "name": "Hall"}, {"id": -1, "z": -5, "name": "Platforms"}],
        "slabs": [floor(0., 0.), floor(-1., -5.)],
        "walls": [
            {"level": 0, "z": 0, "kind": "wall", "line": [[20, 0], [20, 5]]},
            {"level": 0, "z": 0, "kind": "wall", "line": [[20, 7], [20, 12]]},
            {"level": 0, "z": 0, "kind": "rail", "line": [[30, 0], [30, 4]]}],
        "rooms": [{"level": 0, "z": 0, "kind": "food", "name": "Café", "height": 3, "ring": [[2, 9], [8, 9], [8, 12], [2, 12]]}],
        "connectors": [
            {"kind": "stairs", "pts": [[36, 6, 0], [28, 6, -5]], "width": 2, "steps": 30},
            {"kind": "elevator", "xy": [10, 2], "zs": [-5, 0]}],
        "tracks": [{"z": -6.1, "line": [[0, 14], [40, 14]]}],
        "labels": [{"kind": "platform", "text": "3", "x": 20, "y": 10, "z": -5}]
    })
}
fn plan() -> Value {
    json!({
        "sectors": [{"ref": "3", "name": "A", "xy": null, "node": 1}],
        "sectorSpans": [{"ref": "3", "name": "B", "a": [8, 6], "b": [12, 6]}],
        "graph": {"nodes": [[1, 5.2, 0], [30, 6, -1]], "edges": []}
    })
}
/// Opens a station as a host does, from the text of its two files. Answers its handle.
fn open(more: Value, solid: Value) -> Value {
    let mut model = json!({"levels": solid["levels"], "graph": {"nodes": [], "edges": []}});
    let mut floors = solid;
    model.as_object_mut().unwrap().extend(more.as_object().unwrap().clone());
    for v in [&mut model, &mut floors] {
        v["key"] = json!("t");
        v["origin"] = json!([8, 47]);
    }
    let load = json!({"ways": {"load": {"model": model.to_string(), "solid": floors.to_string()}}});
    let answer: Value = serde_json::from_str(&crate::answer(&load.to_string())).unwrap();
    assert!(answer["is"]["id"].is_u64(), "{answer}");
    answer["is"]["id"].clone()
}
fn colours() -> Value {
    world::COLOURS.iter().map(|&k| (k.to_owned(), json!(0x808080))).collect::<serde_json::Map<_, _>>().into()
}
fn route() -> Value {
    json!({
        "points": [[1, 5.2, 0, 0, 0], [36, 5.2, 0, 0, 35], [36, 6, 0, 0, 38], [28, 6, -1, -5, 46], [5, 6, -1, -5, 69]],
        "steps": [
            {"kind": "walk", "from": 0, "to": 2, "seconds": 30},
            {"kind": "stairs", "from": 2, "to": 3, "seconds": 12},
            {"kind": "walk", "from": 3, "to": 4, "seconds": 20},
            {"kind": "arrive", "from": 4, "to": 4}]
    })
}
fn world(more: Value) -> Answer {
    at(open(plan(), station()), more)
}
fn at(station: Value, more: Value) -> Answer {
    let mut w = json!({"station": station, "route": route(), "centre": [20, 6], "focused": true, "colors": colours()});
    w.as_object_mut().unwrap().extend(more.as_object().unwrap().clone());
    ask(json!({"world": w}))
}
fn v(row: &Value, i: usize) -> f64 {
    row[i].as_f64().unwrap()
}

#[test]
fn both_views_come_from_one_station() {
    let over = world(json!({}));
    over.total(18);
    // Heights are stretched, the track is under the platform and the centre is the origin.
    let body = over.group("body", 18);
    let low = body.iter().map(|q| q[1]).fold(f32::INFINITY, f32::min);
    assert!((low + 13.42).abs() < 0.3, "{low}");
    assert!(body.iter().all(|q| q[0].abs() < 45.));
    let eye = world(json!({"pov": true}));
    eye.total(18);
    for name in ["floors", "walls", "ceilings", "beds", "front:food", "glass"] {
        assert!(!eye.group(name, 18).is_empty(), "{name}")
    }
    let floor = eye.group("floors", 18);
    assert!(floor.iter().all(|q| q[4].abs() < 0.01 || q[1] <= 0.));
    // One buffer for a renderer that switches the views itself.
    let both = world(json!({"compact": true}));
    both.total(14);
    assert!(!both.group("over", 14).is_empty() && !both.group("pov", 14).is_empty());
}

#[test]
fn labels_say_where_they_belong() {
    let pois = json!({"pois": [
        {"kind": "tickets", "level": 0, "xy": [30, 5]}, {"kind": "info", "level": 0, "xy": [30, 90]}]});
    let is = at(open(pois, station()), json!({})).is;
    let of =
        |kind: &str| -> Vec<&Value> { is["labels"].as_array().unwrap().iter().filter(|l| l["kind"] == kind).collect() };
    assert_eq!(of("facility").len(), 1);
    assert_eq!(of("level").len(), 2);
    assert_eq!(of("platform")[0]["priority"], 70);
    assert_eq!((&of("food")[0]["text"], &of("food")[0]["room"]), (&json!("Café"), &json!(0)));
    // A shop has its name once, in both views, whatever else in the file has it too.
    let mut said = station();
    said["pins"] = json!([{"level": 0, "z": 0, "x": 5, "y": 10, "kind": "food", "name": "Café"}]);
    said["labels"] = json!([{"kind": "room", "text": "Café", "x": 5, "y": 10, "z": 0}]);
    for solid in [station(), said] {
        let id = open(json!({}), solid);
        for pov in [false, true] {
            let is = at(id.clone(), json!({"pov": pov, "focused": false})).is;
            let cafes = is["labels"].as_array().unwrap().iter().filter(|l| l["text"] == "Café");
            assert_eq!(cafes.count(), 1, "pov {pov}");
        }
    }
    // Two platforms of an island share a sign, which the survey has once for each. Another letter there stays.
    let mut shared = station();
    let sign =
        |text: &str, platform: &str| json!({"kind": "sector", "text": text, "ref": platform, "x": 20, "y": 6, "z": 0});
    shared["labels"] = json!([sign("B", "4"), sign("B", "5"), sign("C", "5")]);
    let shared = at(open(json!({}), shared), json!({})).is;
    let letters = shared["labels"].as_array().unwrap().iter().filter(|l| l["kind"] == "sector").map(|l| &l["text"]);
    assert_eq!(letters.collect::<Vec<_>>(), ["B", "C"]);
    assert_eq!(is["focus"]["levels"], json!([-1., 0.]));
    // A view of all floors at once is told what is away from the way instead.
    let route = json!({"points": [[500, 0, 0, 0, 0], [510, 0, 0, 0, 10]], "steps": []});
    assert_eq!(world(json!({"route": route})).is["labels"].as_array().unwrap().len(), 0);
    let all = world(json!({"route": route, "focused": false, "compact": true})).is;
    assert!(all["labels"].as_array().unwrap().iter().all(|l| l["aside"] == true));
}

#[test]
fn the_walk_goes_through_the_doorway_and_keeps_to_the_stairs() {
    // The graph hugs the southern edge, then turns to the doorway.
    let mut way = route();
    way["points"] = json!([
        [1, 1.5, 0, 0, 0],
        [14, 1.5, 0, 0, 13],
        [18, 6, 0, 0, 19],
        [36, 6, 0, 0, 37],
        [28, 6, -1, -5, 45],
        [5, 6, -1, -5, 68]
    ]);
    way["steps"] = json!([
        {"kind": "walk", "from": 0, "to": 3}, {"kind": "stairs", "from": 3, "to": 4}, {"kind": "walk", "from": 4, "to": 5}]);
    let is = world(json!({"pov": true, "route": way})).is;
    let rows = is["way"]["rows"].as_array().unwrap();
    let door = rows.iter().min_by(|a, b| (v(a, 0) - 20.).abs().total_cmp(&(v(b, 0) - 20.).abs())).unwrap();
    assert!((5.0..7.).contains(&v(door, 1)), "{door}");
    // Away from both ends it moves off the edge.
    let hall = rows.iter().find(|r| v(r, 0) > 7.).unwrap();
    assert!(v(hall, 1) > 2., "{hall}");
    for r in rows.iter().filter(|r| v(r, 4) > 37. && v(r, 4) < 45.) {
        assert!((v(r, 1) - 6.).abs() < 1e-9 && (v(r, 3) - (36. - v(r, 0)) * -0.625).abs() < 1e-6, "{r}")
    }
    assert_eq!(is["way"]["axis"], json!([1., 0.]));
    // A way that is laid on the floors already keeps its line.
    way["laid"] = json!(true);
    let is = world(json!({"pov": true, "route": way})).is;
    assert!(is["way"]["rows"]
        .as_array()
        .unwrap()
        .iter()
        .filter(|r| v(r, 4) < 13.)
        .all(|r| (v(r, 1) - 1.5).abs() < 1e-9));
}

#[test]
fn walls_hide_labels_but_railings_and_their_own_shop_do_not() {
    let id = open(plan(), station());
    let seen = |from, to: &[([f64; 2], Option<usize>)]| seen_from(&id, from, to);
    // Through the wall, through the doorway, on the wall.
    assert_eq!(seen([10., 3.], &[([30., 2.], None), ([30., 8.], None), ([20.5, 3.], None)]), [false, true, true]);
    // The café, from outside, by its own name and as something behind it.
    assert_eq!(seen([5., 5.], &[([5., 11.], Some(0))]), [true]);
    assert_eq!(seen([5., 5.], &[([5., 11.], None)]), [false]);
    assert_eq!(seen([25., 2.], &[([35., 2.], None)]), [true]);
}

#[test]
fn playback_is_continuous_and_can_be_sought() {
    let way = world(json!({"pov": true})).is["way"].clone();
    for pov in [false, true] {
        let play = ask(json!({"timeline": {"route": route(), "way": way, "pov": pov}}));
        let pieces = play.is.as_array().unwrap();
        assert_eq!(pieces.iter().map(|p| p["step"].as_u64().unwrap()).collect::<Vec<_>>(), [0, 1, 2]);
        let frames: Vec<_> = play.data.chunks(walk::FRAME).collect();
        assert_eq!(frames.len() as u64, pieces.iter().map(|p| p["count"].as_u64().unwrap()).sum::<u64>());
        for ab in frames.windows(2) {
            let step = (0..4).filter(|i| *i != 2).map(|i| (ab[1][i] - ab[0][i]).powi(2)).sum::<f32>().sqrt();
            assert!(step < 2.5, "{ab:?}");
            assert!(ab[1][4] >= ab[0][4])
        }
        for p in pieces.windows(2) {
            assert_eq!(p[0]["end"], p[1]["start"])
        }
        assert!((frames.last().unwrap()[4] - 69.).abs() < 1e-4);
        let at = |along: f64| {
            ask(json!({"timeline": {"route": route(), "way": way, "pov": pov, "seek": along}})).is.as_f64().unwrap()
        };
        assert_eq!(at(0.), 0.);
        assert_eq!(at(38.), pieces[1]["start"].as_f64().unwrap());
        assert_eq!(at(500.), pieces[2]["end"].as_f64().unwrap());
        assert!(at(20.) < at(30.));
    }
}

#[test]
fn a_lift_ride_looks_where_it_goes_on() {
    let route = json!({
        "points": [[10, 2, 0, 0, 0], [10, 2, -1, -5, 5], [30, 2, -1, -5, 25]],
        "steps": [{"kind": "elevator", "from": 0, "to": 1, "seconds": 30}, {"kind": "walk", "from": 1, "to": 2, "seconds": 20}]
    });
    let play = ask(json!({"timeline": {"route": route, "pov": true}}));
    assert_eq!(play.is[0]["ride"], true);
    let first = &play.data[..walk::FRAME];
    assert_eq!(&first[5..], [0., 0., 20., 0., 0.]);
}

#[test]
fn the_look_turns_smoothly_and_never_far_up_or_down() {
    let look = |q: Value| -> Vec<f64> { serde_json::from_value(ask(json!({"look": q})).is).unwrap() };
    let up = look(json!({"to": [1, 5, 0]}));
    assert!((up[1].asin() - PI / 9.).abs() < 1e-9);
    // Past the back the short way round.
    let from = [170f64.to_radians().cos(), 0., 170f64.to_radians().sin()];
    let to = [(-170f64).to_radians().cos(), 0., (-170f64).to_radians().sin()];
    let half = look(json!({"from": from, "to": to, "dt": 0.1}));
    assert!(half[0] < -0.98);
    // Too close to aim at.
    assert_eq!(look(json!({"from": [1, 0, 0], "to": [0, 2, 0.1], "dt": 1}))[0], 1.);
    assert!(look(json!({"from": [-1, 0, 0.1], "axis": [1, 0]}))[0] < -0.99);
}

#[test]
fn the_way_is_drawn_closed_round_and_on_its_floors() {
    let colors = json!({"line": 1, "case": 2, "mark": 3, "start": 4, "end": 5, "active": 6, "rim": 7});
    let way = world(json!({"pov": true})).is["way"].clone();
    let draw = |more: Value| {
        let mut q = json!({"route": route(), "way": way, "centre": [20, 6], "pov": false, "colors": colors});
        q.as_object_mut().unwrap().extend(more.as_object().unwrap().clone());
        ask(json!({"route": q}))
    };
    let over = draw(json!({"doors": [{"board": true, "spot": [5, 11], "inside": [5, 13], "z": -5}]}));
    over.total(18);
    for name in ["core", "case", "joints", "marks"] {
        assert!(!over.group(name, 18).is_empty(), "{name}")
    }
    // Normals point out of the tube, whichever way it turns.
    let core = over.group("core", 18);
    for t in core.chunks(3) {
        let at = |i: usize| [t[i][0] as f64, t[i][1] as f64, t[i][2] as f64];
        let n = normal(diff(at(1), at(0)), diff(at(2), at(0)));
        let m = [t[0][3] as f64, t[0][4] as f64, t[0][5] as f64];
        assert!((norm(m) - 1.).abs() < 1e-3);
        assert!(norm(n) < 1e-4 || scalar(n, m) > 0.)
    }
    let one = draw(json!({"step": 1, "only": true}));
    assert!(one.group("core", 18).iter().all(|q| q[0] >= 7.9 - 0.4 && q[0] <= 16.4));
    let floor = draw(json!({"pov": true}));
    let line = floor.group("line", 18);
    let walked: Vec<_> = line.iter().filter(|q| q[0] < 5.).collect();
    assert!(!walked.is_empty() && walked.iter().all(|q| (q[1] - 0.04).abs() < 0.01 || q[1] < -4.9));
    draw(json!({"compact": true, "step": 2, "done": 40})).total(14);
}

#[test]
fn measured_props_stand_on_their_floor() {
    let props = json!([
        {"kind": "sector-sign", "xy": [20, 6], "level": -1, "ref": "3", "name": "A|B", "heading": 90},
        {"kind": "clock", "xy": [25, 6], "level": 0}, {"kind": "ticket-machine", "xy": [26, 6], "level": 0},
        {"kind": "meeting-point", "xy": [27, 6], "level": 0}]);
    let mut model = plan();
    model["props"] = props;
    let with = at(open(model, station()), json!({"pov": true}));
    let red = with.group("body", 18).into_iter().filter(|q| q[6] > 0.8 && q[7] < 0.1).count();
    assert!(red > 72, "{red}");
    let none = world(json!({"pov": true}));
    assert!(with.data.len() > none.data.len());
}

#[test]
fn the_lift_cabin_is_whole() {
    let car = ask(json!({"car": {}}));
    car.total(18);
    let solid = car.group("solid", 18);
    assert!(solid.iter().all(|q| q[1] >= -0.05 && q[1] <= 2.35 && q[0] >= -0.33 && q[0] <= 1.33));
    assert!(!car.group("glass", 18).is_empty() && !car.group("light", 18).is_empty());
    // One buffer for GLES, of the same cabin.
    let compact = ask(json!({"car": {"compact": true}}));
    compact.total(14);
    assert_eq!(compact.group("car", 14).len() * 18, car.data.len());
}

#[test]
fn buildings_and_roofs_are_as_tall_as_the_station() {
    let mut model = plan();
    model["shellMesh"] = json!([{"kind": "roof", "positions": [0, 0, 9, 40, 0, 9, 0, 12, 9], "indices": [0, 1, 2]}]);
    let mut house = station();
    house["shell"] =
        json!([{"kind": "building", "name": "Post", "base": 0, "top": 9, "ring": [[0, 0], [40, 0], [40, 12]]}]);
    let id = open(model, house);
    assert!(at(id.clone(), json!({})).group("shell", 18).is_empty());
    let both = at(id, json!({"buildings": true}));
    let shell = both.group("shell", 18);
    let top = shell.iter().map(|q| q[1]).fold(0., f32::max);
    assert!((top - 19.8).abs() < 0.01, "{top}");
    // The roof lies on the house, not in it.
    assert!(shell.iter().filter(|q| (q[1] - top).abs() < 0.01).count() >= 6);
    assert!(shell.iter().all(|q| (q[1] - 9.).abs() > 0.5));
}

#[test]
fn half_floors_are_floors_of_their_own() {
    let floors: Vec<_> = [-1., -0.5, 0., 0.5, 1.].map(|id| json!({"id": id, "z": id * 5.})).into();
    let line = json!({
        "points": [[0, 0, 0, 0, 0], [9, 0, 0.5, 2.5, 9], [14, 0, 0.5, 2.5, 14]],
        "steps": [{"kind": "stairs", "from": 0, "to": 1}, {"kind": "walk", "from": 1, "to": 2}]});
    let id = open(json!({}), json!({"levels": floors}));
    let seen = ask(json!({"world": {"station": id, "route": line, "focused": true, "wayOnly": true}}));
    assert_eq!(seen.is["focus"]["levels"], json!([0., 0.5]));
}

#[test]
fn a_way_alone_is_the_one_in_the_scene_whoever_laid_it() {
    let id = open(plan(), station());
    for laid in [false, true] {
        let mut way = route();
        way["laid"] = json!(laid);
        let alone = ask(json!({"world": {"station": id, "route": way, "wayOnly": true}}));
        let eye = at(id.clone(), json!({"pov": true, "focused": false, "route": way}));
        assert_eq!(alone.is["way"], eye.is["way"], "laid {laid}");
    }
}

#[test]
fn a_laid_way_sees_and_starts_only_as_far_as_walls_let_it() {
    // Round the end of a wall: one step ends in its lee, the next begins there.
    let way = json!({
        "laid": true,
        "points": [[4, 2, 0, 0, 0], [18.5, 2, 0, 0, 14.5], [18.5, 9, 0, 0, 21.5], [36, 9, 0, 0, 39]],
        "steps": [{"kind": "walk", "from": 0, "to": 1}, {"kind": "walk", "from": 1, "to": 3}]
    });
    let is = |wall: f64| {
        let mut hall = station();
        hall["walls"] = json!([{"level": 0, "z": 0, "kind": "wall", "line": [[20, 0], [20, wall]]}]);
        hall["rooms"] = json!([]);
        let id = open(json!({}), hall);
        ask(json!({"world": {"station": id, "route": way, "wayOnly": true}})).is
    };
    let shortest = |is: &Value| {
        let rows = is["way"]["rows"].as_array().unwrap();
        rows.iter().map(|r| v(r, 5)).fold(f64::INFINITY, f64::min)
    };
    let none = is(0.1);
    assert_eq!(shortest(&none), 7.);
    assert!(shortest(&is(8.)) < 7.);
    assert_eq!(v(&none["way"]["jump"], 1), 14.5);
    assert!(v(&is(4.5)["way"]["jump"], 1) > 14.5);
}

#[test]
fn what_is_drawn_comes_from_the_open_station() {
    let mut model = plan();
    model["areas"] = json!([{"kind": "platform", "level": -1, "ring": [[0, 0], [40, 0], [40, 4], [0, 4]]}]);
    model["shellMesh"] = json!([{"kind": "roof", "positions": [0, 0, 9, 40, 0, 9, 0, 12, 9], "indices": [0, 1, 2]}]);
    model["layout"] = json!(["axis"]);
    let model = crate::ways::get(open(model, station()).as_u64().unwrap()).unwrap();
    let drawn = model.drawn().unwrap();
    assert_eq!((drawn.platforms.len(), drawn.roofs.len(), drawn.layout), (1, 1, true));
    // A stretch by its middle, a sign without a place of its own by its node.
    assert_eq!(
        drawn.sectors.iter().map(|s| (&*s.name, s.xy)).collect::<Vec<_>>(),
        [("B", [10., 6.]), ("A", [30., 6.])]
    );
    assert_eq!(drawn.nodes[1], [30., 6., -1., -5.]);
    assert_eq!(drawn.solid.tracks[0].level, -1.);
}

/// A test or an editor makes a station up and sends its records, which nobody has checked.
#[test]
fn an_edge_to_no_node_opens_no_wall() {
    let edges = json!([{"a": 0, "b": 1}, {"a": -1, "b": 1}, {"a": 0, "b": 99}, {"a": 0, "b": 1, "inferred": true}]);
    let mut model = json!({
        "key": "t",
        "levels": [{"id": 0, "z": 0, "name": "Street"}],
        "heights": [[0, 0], [1, 4.5]],
        "graph": {"nodes": [[4, 4, 0], [36, 4, 0]], "edges": edges},
        "sectors": [{"ref": "3", "name": "A", "node": -1}]
    });
    let floor = json!({"level": 0, "z": 0, "rings": [[[0, 0], [40, 0], [40, 20], [0, 20]]]});
    let wall = json!({"level": 0, "z": 0, "kind": "wall", "line": [[20, 0], [20, 20]]});
    let solid = json!({"key": "t", "levels": model["levels"], "slabs": [floor], "walls": [wall]});
    let load = |model: &Value| -> Value {
        let load = json!({"ways": {"load": {"model": model, "solid": solid}}});
        serde_json::from_str::<Value>(&crate::answer(&load.to_string())).unwrap()["is"]["id"].clone()
    };
    assert_eq!(seen_from(&load(&model), [15., 4.], &[([25., 4.], None), ([25., 12.], None)]), [true, false]);
    // Without heights nobody knows where its floors are.
    model.as_object_mut().unwrap().remove("heights");
    let wrong = answered(json!({"world": {"station": load(&model), "wayOnly": true}}));
    assert_eq!(wrong.is["wrong"].as_str().map(|w| w.contains("no heights")), Some(true), "{}", wrong.is);
}

#[test]
fn wrong_input_says_what_is_wrong() {
    let wrong = |q: Value| answered(q).is["wrong"].as_str().unwrap_or_default().to_owned();
    assert!(!wrong(json!({})).is_empty());
    assert!(wrong(json!({"world": {}})).contains("station"));
    assert!(wrong(json!({"world": {"station": 9999999}})).contains("unknown station"));
    let id = open(plan(), station());
    assert!(wrong(json!({"world": {"station": id}})).contains("no colour for top"));
    assert!(wrong(json!({"world": {"station": id, "solid": {}}})).contains("solid"));
    let mut c = colours();
    c["youArea"] = json!(0.13);
    assert!(wrong(json!({"world": {"station": id, "colors": c}})).contains("floating point"));
    let way = json!({"points": [], "steps": [{"kind": "walk", "from": 2, "to": 9}]});
    assert!(wrong(json!({"timeline": {"route": way, "pov": true}})).contains("step"));
}
