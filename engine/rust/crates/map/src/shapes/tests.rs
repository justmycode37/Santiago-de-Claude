use super::*;
use crate::gpu::tests::{alone, gpu, read};
use crate::later::tests::{How, HOW};
use crate::map::{Answer, Ask, Map};
use crate::Camera;

const HERE: [f64; 2] = [7.44, 46.95];
const SIDE: u32 = 256;
const STYLE: &str = r##"{"version":8,"sources":{},"layers":[
    {"id":"ground","type":"background","paint":{"background-color":"#ffffff"}}]}"##;
const RED: [u8; 3] = [255, 0, 0];
const BLUE: [u8; 3] = [0, 0, 255];
const WHITE: [u8; 3] = [255; 3];

fn camera() -> Camera {
    let size = DVec2::splat(f64::from(SIDE));
    Camera { middle: mercator(HERE[0], HERE[1]), zoom: 15.3, bearing: 0., pitch: 0., size, covered: [0.; 4] }
}
/// The place so many points right of the middle of the picture and below it.
fn off(x: f64, y: f64) -> [f64; 2] {
    let c = camera();
    lon_lat(c.middle + DVec2::new(x, y) / c.world())
}

struct Sheet {
    map: Map,
    picture: wgpu::Texture,
    now: f64,
    _alone: std::sync::MutexGuard<'static, ()>,
}
impl Sheet {
    fn new() -> Option<Self> {
        let _alone = alone();
        HOW.set(How::Apart);
        let Some(gpu) = gpu() else {
            eprintln!("no graphics chip: nothing was looked at");
            return None;
        };
        let picture = gpu.device.create_texture(&wgpu::TextureDescriptor {
            label: None,
            size: wgpu::Extent3d { width: SIDE, height: SIDE, depth_or_array_layers: 1 },
            mip_level_count: 1,
            sample_count: 1,
            dimension: wgpu::TextureDimension::D2,
            format: wgpu::TextureFormat::Rgba8Unorm,
            usage: wgpu::TextureUsages::RENDER_ATTACHMENT | wgpu::TextureUsages::COPY_SRC,
            view_formats: &[],
            texture_binding_view_dimension: None,
        });
        let map = Map::new(STYLE, camera(), 1., gpu).unwrap();
        Some(Self { map, picture, now: 0., _alone })
    }
    /// Goes on until all is drawn; `file` is what every picture of the overlay is. - Returns: the addresses asked for
    fn rest(&mut self, file: Option<&[u8]>) -> Vec<String> {
        let mut asked = vec![];
        for _ in 0..20 {
            self.now += 0.1;
            self.map.step(self.now);
            for ask in self.map.asks() {
                let Ask::Fetch { id, address } = ask else { continue };
                let answer = match file.filter(|_| address.starts_with("way/")) {
                    Some(f) => Answer::File(f.into()),
                    None => Answer::Nothing,
                };
                asked.push(address);
                self.map.answer(id, answer);
            }
            while let Some(job) = self.map.job() {
                self.map.built(job.stamp, job.id, job.run());
            }
            // (as on a screen: nothing is made by the one who draws)
            while !self.map.can_draw() || self.map.gpu.stage.maker.is_busy() {
                std::thread::sleep(std::time::Duration::from_millis(1));
            }
            self.map.draw(&self.picture.create_view(&Default::default()), [SIDE; 2]);
        }
        asked
    }
    /// The colour so many points right of the middle and below it.
    fn at(&self, pixels: &[u8], x: i32, y: i32) -> [u8; 3] {
        let middle = SIDE as i32 / 2;
        let i = ((middle + y) * SIDE as i32 + middle + x) as usize * 4;
        [pixels[i], pixels[i + 1], pixels[i + 2]]
    }
    fn look(&mut self) -> Vec<u8> {
        self.rest(None);
        read(&self.map.gpu, &self.picture)
    }
}

#[test]
fn a_line_leaves_a_square_and_comes_back() {
    let line = [[-5., 5.], [5., 5.], [5., 20.], [8., 20.], [8., 5.]].map(DVec2::from);
    let pieces = cut_line(&line, 0., 10.);
    assert_eq!(
        pieces,
        [vec![[0., 5.], [5., 5.], [5., 10.]], vec![[8., 10.], [8., 5.]]]
            .map(|p| { p.into_iter().map(DVec2::from).collect::<Vec<_>>() })
    );
    assert!(cut_line(&[DVec2::new(-1., 0.), DVec2::new(-1., 9.)], 0., 10.).is_empty());
}

#[test]
fn an_area_larger_than_the_square_fills_it() {
    let ring = [[-9., -9.], [99., -9.], [99., 99.], [-9., 99.]].map(DVec2::from);
    let cut = spots(&cut_ring(ring.into(), 0., 10.));
    assert_eq!(turns(&cut).abs(), 200.);
    assert!(cut_ring(ring.into(), 200., 210.).is_empty());
}

#[test]
fn a_finger_finds_what_may_be_tapped() {
    let mut s = Shapes::default();
    let piste = json!([
        {"lines": [[off(-100., 0.), off(100., 0.)]], "stroke": [1, 0, 0, 1], "width": 10, "tap": {"id": 7}},
        {"lines": [[off(-100., 3.), off(100., 3.)]], "stroke": [1, 0, 0, 1]},
        {"dot": off(0., 60.), "radius": 5, "fill": [0, 0, 1, 1], "tap": "dot", "zooms": [15, 16]},
        {"dot": off(0., -60.), "radius": 5, "fill": [0, 0, 1, 1], "tap": "far", "zooms": [16, 18]}]);
    let room = json!([{"area": [[off(-20., -20.), off(20., -20.), off(20., 20.), off(-20., 20.)]],
        "fill": [0, 1, 0, 1], "tap": "room"}]);
    assert!(s.update("ski", &piste.to_string()) && s.update("plan", &room.to_string()));
    let camera = camera();
    let eye = Eye::new(&camera, None);
    let hit = |x: f64, y: f64| -> Option<Json> {
        s.hit(&eye, camera.centre() + DVec2::new(x, y)).map(|h| serde_json::from_str(&h).unwrap())
    };
    let line = hit(50., 8.).unwrap();
    assert_eq!((&line["set"], &line["tap"]), (&json!("ski"), &json!({"id": 7})));
    assert!((line["distance"].as_f64().unwrap() - 3.).abs() < 0.01);
    let [lon, lat] = off(50., 0.);
    assert!((line["place"][0].as_f64().unwrap() - lon).abs() < 1e-6);
    assert!((line["place"][1].as_f64().unwrap() - lat).abs() < 1e-6);
    // (a line on the area is meant before it, and the area where the line is far)
    assert_eq!(hit(0., 9.).unwrap()["tap"]["id"], 7);
    assert_eq!(hit(0., 19.).unwrap()["tap"], "room");
    assert_eq!(hit(0., 60.).unwrap()["tap"], "dot");
    assert_eq!(hit(0., -110.), None);
    assert!(s.update("ski", "[]") && !s.update("plan", "[{\"colour\": 1}]"));
    let hit = s.hit(&eye, camera.centre()).unwrap();
    assert!(hit.contains("room"), "{hit}");
}

#[test]
fn shapes_lie_on_the_ground_in_their_order() {
    let Some(mut sheet) = Sheet::new() else { return };
    let red = json!([1, 0, 0, 1]);
    let long = json!([[off(-900., 0.), off(900., 0.)]]);
    // Longer than the picture, and across several tiles.
    assert!(sheet.map.update("shapes.b", &json!([{"lines": long, "stroke": red, "width": 10}]).to_string()));
    let ring = |r: f64| [off(-r, 50. - r), off(r, 50. - r), off(r, 50. + r), off(-r, 50. + r)];
    let area = json!([
        {"area": [ring(30.), ring(10.)], "fill": [0, 0, 1, 1]},
        {"dot": off(0., -60.), "radius": [[10, 1], [15, 12]], "fill": [0, 0, 1, 1], "stroke": red, "width": 6},
        {"circle": [off(80., -60.)[0], off(80., -60.)[1], 40], "fill": [0, 0, 1, 0.5]},
        {"lines": [[off(-900., 90.), off(900., 90.)]], "stroke": red, "width": 10, "dash": [2, 2], "zooms": [16, 20]}]);
    assert!(sheet.map.update("shapes.a", &area.to_string()));
    let p = sheet.look();
    for x in [-120, -50, 0, 3, 60, 120] {
        assert_eq!(sheet.at(&p, x, 0), RED, "{x}");
        assert_eq!(sheet.at(&p, x, 9), WHITE, "{x}");
        assert_eq!(sheet.at(&p, x, 90), WHITE, "not at this zoom");
    }
    assert_eq!([sheet.at(&p, 20, 50), sheet.at(&p, 0, 30), sheet.at(&p, 0, 50)], [BLUE, BLUE, WHITE], "a hole");
    assert_eq!([sheet.at(&p, 0, -60), sheet.at(&p, 15, -60), sheet.at(&p, 0, -80)], [BLUE, RED, WHITE], "a dot");
    let half = sheet.at(&p, 80, -60);
    assert!(half[0] == half[1] && (120..136).contains(&half[0]) && half[2] == 255, "{half:?}");

    // A blue line over it and under it, from another set.
    let over = |order: i32| json!([{"lines": long, "stroke": [0, 0, 1, 1], "width": 4, "order": order}]).to_string();
    assert!(sheet.map.update("shapes.a", &over(1)));
    let p = sheet.look();
    assert_eq!([sheet.at(&p, 40, 0), sheet.at(&p, 40, 3)], [BLUE, RED]);
    assert!(sheet.map.update("shapes.a", &over(-1)));
    let p = sheet.look();
    assert_eq!(sheet.at(&p, 40, 0), RED);
    assert!(!sheet.map.ground_changed, "a map at rest is not drawn anew");
    // They outlive a style, and go when they are taken away.
    sheet.map.set_style(&STYLE.replace("#ffffff", "#00ff00")).unwrap();
    let p = sheet.look();
    assert_eq!([sheet.at(&p, 40, 0), sheet.at(&p, 40, 20)], [RED, [0, 255, 0]]);
    assert!(sheet.map.update("shapes.b", "[]") && sheet.map.update("shapes.a", "[]"));
    let p = sheet.look();
    assert_eq!(sheet.at(&p, 40, 0), [0, 255, 0]);
}

#[test]
fn on_the_land_they_lie_as_on_the_flat_ground() {
    let Some(mut sheet) = Sheet::new() else { return };
    sheet.map.touch.set_tilt(Some(crate::Tilt { chosen: 50., from: 14. }));
    sheet.map.camera.pitch = 50.;
    let line = json!([{"lines": [[off(-900., 0.), off(900., 0.)]], "stroke": [1, 0, 0, 1], "width": 12}]).to_string();
    assert!(sheet.map.update("land", "true") && sheet.map.update("shapes.a", &line));
    let p = sheet.look();
    for x in [-120, 0, 120] {
        assert_eq!([sheet.at(&p, x, 0), sheet.at(&p, x, 12)], [RED, WHITE], "{x}");
    }
    assert!(sheet.map.update("shapes.a", "[]"));
    let p = sheet.look();
    assert_eq!(sheet.at(&p, 0, 0), WHITE, "the cells are drawn anew");
}

#[test]
fn an_overlay_lies_between_the_ground_and_the_shapes() {
    let Some(mut sheet) = Sheet::new() else { return };
    let mut file = vec![];
    let mut png = png::Encoder::new(&mut file, 256, 256);
    png.set_color(png::ColorType::Rgba);
    png.write_header().unwrap().write_image_data(&[0, 0, 255, 128].repeat(256 * 256)).unwrap();
    let [lon, lat] = HERE;
    let mut overlay =
        json!({"address": "way/{z}/{x}/{y}.png", "deepest": 16, "box": [lon - 1., lat - 1., lon, lat + 1.]});
    let line = json!([{"lines": [[off(-900., 0.), off(900., 0.)]], "stroke": [1, 0, 0, 1], "width": 10}]).to_string();
    assert!(sheet.map.update("overlay", &overlay.to_string()) && sheet.map.update("shapes.a", &line));
    let asked = sheet.rest(Some(&file));
    // (two levels deeper than the ground's 15 would be 17: there are none)
    assert!(asked.iter().filter(|a| a.starts_with("way/")).all(|a| a.starts_with("way/16/")), "{asked:?}");
    let p = read(&sheet.map.gpu, &sheet.picture);
    let [r, g, b] = sheet.at(&p, -100, 60);
    assert!((126..=128).contains(&r) && r == g && b == 255, "{r} {g} {b}");
    assert_eq!(sheet.at(&p, -100, 0), RED);
    // Another style keeps it; as little of it as is wanted, from the zoom that is wanted.
    sheet.map.set_style(STYLE).unwrap();
    assert!(sheet.rest(Some(&file)).iter().all(|a| !a.starts_with("way/")));
    overlay["alpha"] = json!(0.5);
    assert!(sheet.map.update("overlay", &overlay.to_string()));
    sheet.rest(Some(&file));
    let p = read(&sheet.map.gpu, &sheet.picture);
    assert!((190..=193).contains(&sheet.at(&p, -100, 60)[0]));
    overlay["from"] = json!(16);
    assert!(sheet.map.update("overlay", &overlay.to_string()));
    assert_eq!(sheet.rest(Some(&file)).iter().filter(|a| a.starts_with("way/")).count(), 0);
    assert!(sheet.map.update("overlay", "null") && !sheet.map.update("overlay", "{}"));
    let p = sheet.look();
    assert_eq!(sheet.at(&p, -100, 60), WHITE);
}

#[test]
fn what_moves_over_a_still_map_does_not_draw_it_anew() {
    let Some(mut sheet) = Sheet::new() else { return };
    let line = json!([{"lines": [[off(-900., 0.), off(900., 20.)]], "stroke": [1, 0, 0, 1], "width": 12}]).to_string();
    assert!(sheet.map.update("land", "true") && sheet.map.update("shapes.a", &line));
    for pitch in [0., 50.] {
        sheet.map.touch.set_tilt((pitch > 0.).then_some(crate::Tilt { chosen: pitch, from: 14. }));
        sheet.map.camera.pitch = pitch;
        let mut last = sheet.look();
        for x in [-40., 0., 40.] {
            let [lon, lat] = off(x, 5.);
            let tram = json!({"rows": [{"id": "a", "at": [lat, lon], "colors": [0x2060ff, 0xffffff, 0x2060ff, 0x2060ff],
                "mode": 2, "live": true, "label": "9"}]});
            assert!(sheet.map.update("vehicles", &tram.to_string()));
            let p = sheet.look();
            assert!(p != last, "it moves");
            assert!(!sheet.map.ground_changed, "{pitch}: and nothing else");
            // Drawn all at once it looks the same.
            sheet.map.ground = None;
            let to = sheet.picture.create_view(&Default::default());
            sheet.map.draw(&to, [SIDE; 2]);
            let whole = read(&sheet.map.gpu, &sheet.picture);
            let most = p.iter().zip(&whole).map(|(a, b)| a.abs_diff(*b)).max().unwrap();
            assert!(most <= 1, "{pitch}: {most}");
            last = p;
        }
        // The map itself changes, or moves.
        sheet.map.camera.bearing += 30.;
        let turned = sheet.look();
        assert!(turned != last);
        assert!(sheet.map.update("shapes.a", "[]") && sheet.look() != turned);
        assert!(sheet.map.update("shapes.a", &line) && sheet.look() == turned);
    }
}
