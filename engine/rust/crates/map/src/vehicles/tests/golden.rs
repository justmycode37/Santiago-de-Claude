//! A whole fleet in one picture: what is drawn where, and that a finger means the vehicle that is seen under it.
use super::*;
use std::fmt::Write;

/// Forty vehicles of all kinds round the middle, each in a colour of its own, going all ways.
fn fleet() -> Vec<Value> {
    (0..40)
        .map(|i| {
            let (n, way) = (i as f64, i as f64 * 2.4);
            let (mode, cars, long) = [(1, 8, 25.), (2, 5, 8.), (3, 1, 12.), (5, 1, 40.), (7, 1, 4.)][i % 5];
            let out = 18. + 26. * n;
            let metres = |east: f64, north: f64| {
                [46.95 + north / 111_195., 7.45 + east / (111_195. * 46.95_f64.to_radians().cos())]
            };
            let middle = DVec2::from_angle(way) * out;
            let toward = DVec2::from_angle(way * 1.7);
            let half = cars as f64 * long / 2.;
            let end = |k: usize| {
                let p = middle + toward * (k as f64 * long - half);
                metres(p.x, p.y)
            };
            let headsign = ["Bern", "Zürich Flughafen", "Wabern Tram-Endstation"][i % 3];
            let bg = 0x200000 + i as u32 * 0x040506;
            json!({"id":format!("v{i:02}"),"at":metres(middle.x, middle.y),"colors":[bg, 0xffffff, bg, bg],"mode":mode,
                "live":i % 7 != 0,"extra":i % 11 == 0,"stale":i == 9,"strength":if i == 12 { 0.5 } else { 1. },
                "label":format!("{}", 100 + i),"headsign":headsign,
                "tunnel":vec![i % 8 == 5; cars],
                "make":{"parts":vec![long - 0.5; cars],"gap":0.5,"width":2.8,"cabs":2,"road":mode == 3},
                "cars":if mode == 5 { vec![] } else { (0..cars).map(|k| [end(k), end(k + 1)]).collect() }})
        })
        .collect()
}

fn painted(zoom: f64, pitch: f64, more: Value) -> (Vehicles, Picture) {
    let mut layer = Vehicles::default();
    let mut pic = Picture::new(zoom);
    (pic.camera.pitch, pic.camera.bearing) = (pitch, pitch / 2.);
    let mut scene = json!({"rows":fleet()});
    scene.as_object_mut().unwrap().extend(more.as_object().unwrap().clone());
    assert!(layer.update(&scene.to_string()));
    layer.frame(&mut pic);
    (layer, pic)
}

/// Each vehicle's badge, sign and all of it in whole points, and how much of the screen each colour covers.
fn account(layer: &Vehicles, pic: &Picture) -> String {
    let mut out = String::new();
    let whole = |r: Rect| r.map(|v| v.round() as i32);
    for t in &layer.targets {
        write!(out, "{} z{} all {:?}", t.id, t.z, whole(t.bounds)).unwrap();
        if let Some(r) = t.badge {
            write!(out, " badge {:?}", whole(r)).unwrap()
        }
        if let Some(r) = t.sign {
            write!(out, " sign {:?}", whole(r)).unwrap()
        }
        out.push('\n')
    }
    let mut inks = std::collections::BTreeMap::<_, f32>::new();
    for (ink, [a, b, c]) in pic.triangles.iter().zip(&pic.areas) {
        *inks.entry(ink.map(|v| format!("{v:02x}")).concat()).or_default() += (b - a).perp_dot(c - a).abs() / 2.
    }
    for (ink, area) in inks {
        writeln!(out, "{ink} {}", (area / 5.).round() * 5.).unwrap()
    }
    writeln!(out, "{}", pic.words.join(" | ")).unwrap();
    out
}

/// `GOLDEN=1 cargo test -p kante-map golden` writes it anew: look at what is other than before.
#[test]
fn a_fleet_is_drawn_as_it_was() {
    let mut out = String::new();
    for (name, zoom, pitch, more) in [
        ("from far", 14., 0., json!({})),
        ("bodies", 16., 0., json!({})),
        ("near", 17.5, 0., json!({})),
        ("tilted", 17.5, 55., json!({})),
        ("one is followed", 16., 0., json!({"focus":"v07","aside":true})),
        ("one is open", 14., 0., json!({"open":"v07"})),
        ("under the terrain's own bodies", 17.5, 55., json!({"terrain":1})),
        ("strong", 16., 0., json!({"strong":true})),
    ] {
        let (layer, pic) = painted(zoom, pitch, more);
        writeln!(out, "# {name}\n{}", account(&layer, &pic)).unwrap();
    }
    let path = concat!(env!("CARGO_MANIFEST_DIR"), "/src/vehicles/tests/golden.txt");
    if std::env::var_os("GOLDEN").is_some() {
        std::fs::write(path, &out).unwrap()
    }
    let was = std::fs::read_to_string(path).unwrap();
    for (n, (is, was)) in out.lines().zip(was.lines()).enumerate() {
        assert_eq!(is, was, "line {}", n + 1);
    }
    assert_eq!(out.lines().count(), was.lines().count());
}

/// Asked everywhere on the screen, by what was painted last there.
#[test]
fn a_finger_means_the_vehicle_that_is_seen_under_it() {
    for (zoom, pitch) in [(14., 0.), (16., 0.), (17.5, 0.), (17.5, 55.)] {
        let (layer, pic) = painted(zoom, pitch, json!({}));
        let rows = fleet();
        let whose = |ink: &Ink| {
            let hex = u32::from_be_bytes([0, ink[0], ink[1], ink[2]]);
            rows.iter().find(|r| r["colors"][0] == hex).map(|r| r["id"].as_str().unwrap())
        };
        let mut seen = 0;
        for x in (4..640).step_by(8) {
            for y in (4..480).step_by(8) {
                let p = Vec2::new(x as f32, y as f32);
                let holds = |[a, b, c]: &[Vec2; 3]| {
                    let side = |a: Vec2, b: Vec2| (b - a).perp_dot(p - a);
                    let s = [side(*a, *b), side(*b, *c), side(*c, *a)];
                    s.iter().all(|v| *v > 0.) || s.iter().all(|v| *v < 0.)
                };
                let Some(top) = pic.areas.iter().rposition(holds) else { continue };
                let Some(id) = whose(&pic.triangles[top]) else { continue };
                let hits: Value = serde_json::from_str(&layer.hit(p.as_dvec2()).unwrap()).unwrap();
                assert_eq!(hits[0]["id"], id, "zoom {zoom}, pitch {pitch}, at {p}: {hits}");
                // (a badge has a rim round it)
                assert!(hits[0]["distance"].as_f64().unwrap() < 2.);
                seen += 1;
            }
        }
        assert!(seen > 30, "{seen}");
    }
}

#[test]
fn a_position_has_its_doubt_and_its_heading_round_it() {
    let mut layer = follow::Traveller::default();
    let mut paint = |fix: Value| {
        let mut pic = Picture::new(17.);
        assert!(layer.update(&fix.to_string()));
        layer.paint(&Here(pic.camera, pic.land, pic.hill), &mut pic);
        pic
    };
    let at = json!([46.95, 7.45]);
    let wide = |pic: &Picture, ink: Ink| {
        let of = pic.triangles.iter().zip(&pic.areas).filter(|t| *t.0 == ink).flat_map(|t| t.1);
        let r = bounds(&of.copied().collect::<Vec<_>>());
        [r[2] - r[0], r[3] - r[1], center(r).x, center(r).y]
    };
    let all = paint(json!({"gps":{"at":at,"alpha":1,"accuracy":30,"heading":90}}));
    let [w, h, x, y] = wide(&all, color(0x0a84ff, 0.16));
    let metres = 60. * View::new(all.camera).scale as f32;
    assert!((w - metres).abs() < 1. && (h - metres).abs() < 1. && (x - 320.).abs() < 1. && (y - 240.).abs() < 1.);
    // (it looks east)
    let [_, _, x, y] = wide(&all, color(0x0a84ff, 0.36));
    assert!(x > 330. && (y - 240.).abs() < 1.);
    let [w, ..] = wide(&all, color(0x0a84ff, 1.));
    assert!((w - 15.).abs() < 0.5);
    let plain = paint(json!({"estimated":{"at":at,"alpha":1,"accuracy":30,"heading":90}}));
    assert_eq!(plain.triangles.len(), 44, "a guess is a dot and no more");
    assert!(paint(json!({"gps":{"at":at,"alpha":0}})).triangles.is_empty());
}
