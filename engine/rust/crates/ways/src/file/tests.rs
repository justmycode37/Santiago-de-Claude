use super::*;
use std::path::PathBuf;

fn data() -> PathBuf {
    PathBuf::from(concat!(env!("CARGO_MANIFEST_DIR"), "/../../../../data/stations3d"))
}
fn files(dir: PathBuf, ending: &str) -> Vec<(String, Value)> {
    let mut out: Vec<_> = std::fs::read_dir(dir)
        .unwrap()
        .map(|f| f.unwrap().path())
        .filter_map(|p| {
            let name = p.file_name()?.to_str()?.to_owned();
            let ours = name.ends_with(ending) && !name.starts_with('_') && !name.contains("index");
            ours.then(|| (name, payload(&std::fs::read_to_string(&p).unwrap()).unwrap()))
        })
        .collect();
    out.sort_by(|a, b| a.0.cmp(&b.0));
    assert!(!out.is_empty());
    out
}
fn num(v: &Value) -> f64 {
    v.as_f64().unwrap()
}
/// What each host reads from every station, without a check of its own.
fn is_complete(name: &str, solid: &Value) {
    let ids: Vec<_> = crate::list(&solid["levels"]).iter().map(|l| num(&l["id"])).collect();
    for t in crate::list(&solid["tracks"]) {
        assert!(ids.contains(&num(&t["level"])), "{name}: a track on no floor");
    }
    for l in crate::list(&solid["offered"]) {
        assert!(ids.contains(&num(l)), "{name}");
    }
    assert_ne!(crate::list(&solid["offered"]).len(), 1, "{name}: nothing to choose");
}
fn has_heights(name: &str, v: &Value) {
    let rows = crate::list(&v["heights"]);
    assert!(rows.len() >= 2 && num(&rows[0][0]) == -100. && num(&rows[rows.len() - 1][0]) == 100., "{name}");
    assert!(rows.windows(2).all(|r| num(&r[0][0]) < num(&r[1][0])), "{name}");
    for l in crate::list(&v["levels"]) {
        assert!(rows.iter().any(|r| r[0].as_f64() == l["id"].as_f64() && r[1].as_f64() == l["z"].as_f64()), "{name}");
    }
}

#[test]
fn all_published_stations() {
    for (name, raw) in files(data(), ".js") {
        let key = name.split('.').next().unwrap();
        let plan = name.ends_with(".solid.js");
        let read = if plan { solid } else { model };
        let v = read(raw, key).unwrap_or_else(|e| panic!("{name}: {e}"));
        has_heights(&name, &v);
        if plan {
            is_complete(&name, &v);
        }
    }
}

#[test]
fn all_published_layouts() {
    let mut stations = 0;
    for (name, pack) in files(data().join("layouts"), ".json") {
        let uics: Vec<_> = pack["stations"].as_object().unwrap().keys().cloned().collect();
        assert!(!uics.is_empty(), "{name}");
        for uic in uics {
            let v = layout(pack.clone(), &uic).unwrap_or_else(|e| panic!("{name} {uic}: {e}"));
            for half in ["model", "solid"] {
                assert_eq!(v[half]["key"], format!("rail-{uic}"));
                has_heights(&uic, &v[half]);
            }
            is_complete(&uic, &v["solid"]);
            // Only a measured plan names its platforms and has a street above the sea.
            let measured = uic == "8503016";
            assert_eq!(crate::list(&v["model"]["stops"]).is_empty(), !measured, "{uic}");
            assert_eq!(v["model"]["street"].is_null(), !measured, "{uic}");
            stations += 1;
        }
    }
    println!("{stations} layouts");
    assert!(stations > 108);
}

#[test]
fn the_airport_has_its_measured_heights() {
    let (_, pack) =
        files(data().join("layouts"), ".json").into_iter().find(|(_, p)| !p["stations"]["8503016"].is_null()).unwrap();
    let raw = pack["stations"]["8503016"].clone();
    let v = layout(pack, "8503016").unwrap();
    let (plan, drawing) = (&v["model"], &v["solid"]);
    assert_eq!((num(&plan["street"]), num(&drawing["street"])), (430.5, 430.5));
    let height = |l: f64| {
        let row = crate::list(&drawing["heights"]).iter().find(|r| num(&r[0]) == l).unwrap();
        num(&row[1])
    };
    assert_eq!([-3., -2., -1., 0., 0.5, 1., 2.].map(height), [-17.6, -17.5, -6., 0., 2.2, 4.5, 9.]);
    let names: Vec<_> =
        crate::list(&plan["stops"]).iter().map(|s| (s["ref"].as_str().unwrap(), num(&s["level"]))).collect();
    for platform in ["1", "2", "3", "4"] {
        assert!(names.contains(&(platform, -2.)), "{names:?}");
    }
    for (t, was) in crate::list(&drawing["tracks"]).iter().zip(crate::list(&raw["tracks"])) {
        let deep = if t["kind"] == "tram" { 0. } else { 1.1 };
        assert!((num(&t["z"]) + deep - height(num(&was[0]))).abs() < 1e-9);
        assert_eq!(num(&t["level"]), num(&was[0]));
    }
    let lift = crate::list(&drawing["connectors"]).iter().find(|c| c["kind"] == "elevator").unwrap();
    assert!(crate::list(&lift["zs"]).iter().all(|z| [-17.6, -17.5, -6., 0., 2.2, 4.5, 9.].contains(&num(z))));
}

#[test]
fn heights_go_on_beyond_the_floors_and_small_floors_are_not_offered() {
    let square = |level: f64, a: f64| json!({"level":level,"z":0,"rings":[[[0,0],[a,0],[a,a],[0,a]]]});
    let v = solid(
        json!({"key":"x","levels":[{"id":0,"z":0},{"id":-1,"z":-6},{"id":1,"z":5}],
            "slabs":[square(0.,10.),square(-1.,5.),square(-1.,6.),square(1.,7.7)],
            "trackBedDepths":{"0":0.4},
            "tracks":[{"z":-0.4,"line":[]},{"z":-7.1,"line":[]},{"z":-6.9,"line":[]},{"z":-0.4,"kind":"tram","line":[]}]}),
        "x",
    )
    .unwrap();
    assert_eq!(v["heights"], json!([[-100., -600.], [-1., -6.], [0., 0.], [1., 5.], [100., 500.]]));
    assert_eq!(v["offered"], json!([-1, 0]), "two small parts are one floor, 59 m² are too few");
    let levels: Vec<_> = crate::list(&v["tracks"]).iter().map(|t| num(&t["level"])).collect();
    assert_eq!(levels, [0., -1., -1., 0.]);
    let v = solid(json!({"key":"x","levels":[{"id":0,"z":2}],"slabs":[square(0.,10.)]}), "x").unwrap();
    assert_eq!((&v["heights"], &v["offered"]), (&json!([[-100., -448.], [0., 2.], [100., 452.]]), &json!([])));
}
