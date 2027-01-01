//! Pictures of the bodies, with the operators' own files, on the land and among the houses of `houses::tests`.
use super::*;
use crate::houses::tests::{others, Town, ON};

/// Pixels of a colour that stands out: those with nothing else in them, and those with something else besides.
fn reds(picture: &[u8]) -> [usize; 2] {
    let mut out = [0; 2];
    for p in picture.chunks(4) {
        let red = i32::from(p[0]) - i32::from(p[1].max(p[2]));
        out[0] += usize::from(p[1] < 60 && red > 100);
        out[1] += usize::from(p[1] >= 60 && red > 30);
    }
    out
}

/// Three cars that go to the east past the middle of the town, `north` metres beside it.
fn cars(town: &Town, north: f64) -> Value {
    let [lon, lat] = crate::lon_lat(town.map.camera.middle);
    let place = |east: f64| {
        let round = 111_195.;
        json!([lat + north / round, lon + east / round / lat.to_radians().cos()])
    };
    json!({"id":"a","at":place(0.),"colors":[0xff0000, 0xffffff, 0xff0000, 0xff0000],"mode":1,"label":"S 1","strength":1,
        "make":{"parts":[24.,24.,24.],"gap":0.7,"width":2.8,"cabs":2},
        "cars":[[place(-37.), place(-13.)], [place(-12.), place(12.)], [place(13.), place(37.)]]})
}
fn told(town: &mut Town, rows: &[&Value]) -> Vec<u8> {
    assert!(town.map.update("vehicles", &json!({"rows":rows}).to_string()));
    town.rest()
}
fn state(town: &mut Town) -> Value {
    serde_json::from_str(&town.map.hit("vehicles.state", DVec2::ZERO).unwrap()).unwrap()
}

#[test]
fn a_train_is_plain_until_all_of_it_is_there_and_a_finger_finds_it() {
    let Some(mut town) = Town::new() else { return };
    town.map.camera.zoom = 19.;
    let bare = town.rest();
    let mut t = cars(&town, 0.);
    let plain = told(&mut town, &[&t]);
    assert!(reds(&plain)[0] > 2000, "{:?}", reds(&plain));
    let told_of = state(&mut town);
    assert!(told_of["parts"] == 3 && told_of["draws"] == 2 && told_of["kinds"] == 0, "{told_of}");

    // One of its cars has no file: all of it stays plain. With all of them it has the operator's look.
    let look =
        |model: &str, turned: bool| json!({"width":2.8,"height":4.3,"joined":true,"model":model,"turned":turned});
    let index: Value =
        serde_json::from_str(include_str!("../../../../../../../data/vehicles3d/vehicles.json")).unwrap();
    let of = |file: &str| {
        let is_of = |c: &&Value| c["id"].as_str().unwrap().starts_with(file);
        index["cars"].as_array().unwrap().iter().find(is_of).unwrap()["id"].as_str().unwrap().to_owned()
    };
    let (one, two) = (of("rhb-capricorn/"), of("sbb-ic2000/"));
    t["make"]["looks"] = json!([look(&one, true), look("nobody/car", false), look(&two, false)]);
    let plain = told(&mut town, &[&t]);
    assert!(reds(&plain)[0] > 2000 && state(&mut town)["draws"] == 2, "{:?}", reds(&plain));
    t["make"]["looks"][1] = look(&two, false);
    let own = told(&mut town, &[&t]);
    let told_of = state(&mut town);
    assert!(told_of["kinds"] == 2 && told_of["waits"] == 0 && others(&own, &plain) > 4000, "{told_of}");
    assert!(
        town.asked.contains("app:vehicles3d/sbb-ic2000.bin") && town.asked.contains("app:vehicles3d/sbb-ic2000-0.webp")
    );

    // Wherever something of it is seen a finger finds it, and nowhere far from it.
    for y in (4..256).step_by(8) {
        for x in (4..256).step_by(8) {
            let i = (y * 256 + x) * 4;
            let hit = town.map.hit("vehicles", DVec2::new(x as f64, y as f64));
            if own[i..i + 4] != bare[i..i + 4] {
                assert!(hit.is_some_and(|h| h.contains(r#""id":"a""#)), "at {x}, {y}");
            }
        }
    }
    assert!(town.map.hit("vehicles", DVec2::new(128., 4.)).is_none());

    // It goes away with all it had, and comes back as it was.
    assert_eq!(others(&told(&mut town, &[]), &bare), 0);
    town.map.trim();
    assert_eq!(state(&mut town)["bytes"], 0);
    assert_eq!(others(&told(&mut town, &[&t]), &own), 0);
}

#[test]
fn nothing_jumps_as_the_map_is_tilted() {
    let Some(mut town) = Town::new() else { return };
    let t = cars(&town, 5.);
    town.map.touch.set_tilt(None);
    town.map.camera.pitch = 0.;
    let mut was = told(&mut town, &[&t]);
    assert!(reds(&was)[0] > 500);
    for pitch in [0., 0.5, 1.] {
        town.map.touch.set_tilt(Some(crate::Tilt { chosen: pitch, from: 14. }));
        town.map.camera.pitch = pitch;
        let is = town.rest();
        let far: usize = was.iter().zip(&is).map(|(a, b)| usize::from(a.abs_diff(*b))).sum();
        assert!(far / was.len() < 2, "at {pitch}: {far}");
        was = is;
    }
}

/// Behind a house and under the ground it is seen through what hides it.
#[test]
fn what_is_hidden_is_paler() {
    let Some(mut town) = Town::new() else { return };
    let mut t = cars(&town, 25.);
    let free = reds(&told(&mut town, &[&t]));
    let behind = reds(&town.told(ON));
    assert!(behind[0] + 50 < free[0] && behind[1] > free[1] + 50, "{behind:?} of {free:?}");
    town.told("{}");
    t["tunnel"] = json!([true, true, true]);
    let under = reds(&told(&mut town, &[&t]));
    assert!(under[0] < free[0] / 10 && under[1] > free[0] / 2, "{under:?} of {free:?}");
    // The middle one alone is in there.
    t["tunnel"] = json!([false, true, false]);
    let half = reds(&told(&mut town, &[&t]));
    assert!(half[0] > free[0] / 3 && half[1] > under[1] / 5, "{half:?}");
    // A height that is known counts.
    t = cars(&town, 25.);
    let on_land = told(&mut town, &[&t]);
    t["heights"] = json!([[20., 20.], [20., 20.], [20., 20.]]);
    assert!(others(&told(&mut town, &[&t]), &on_land) > 1000);
}

#[test]
fn it_has_the_colour_and_the_light_of_the_map() {
    let Some(mut town) = Town::new() else { return };
    let mut t = cars(&town, 0.);
    t["colors"][3] = json!(0x00ff00);
    assert!(reds(&told(&mut town, &[&t]))[0] > 500);
    let style =
        |rest: &str| format!(r##"{{"version":8,"sources":{{}},"layers":[{{"id":"g","type":"background",{rest}}}]}}"##);
    town.map.set_style(&style(r##""paint":{"background-color":"#181818"}"##)).unwrap();
    let dark = town.rest();
    let greens = dark.chunks(4).filter(|p| p[1] > 90 && p[0] < 60).count();
    assert!(reds(&dark) == [0; 2] && greens > 500, "{greens}");
}
