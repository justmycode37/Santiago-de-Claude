use super::*;
use crate::gpu::tests::{alone, gpu};
use crate::map::{Answer, Ask, Map};
use crate::Camera;
use std::collections::BTreeSet;
use std::sync::MutexGuard;

pub(crate) const SIZE: [u32; 2] = [256, 256];
pub(crate) const FILE: &[u8] =
    include_bytes!("../../../../../../shared/fixtures/swissbuildings3d-sb3_0-11-1320-1630.b3dm");
const HERE: &str = "sb3_0/11/1320/1630.b3dm";
pub(crate) const STYLE: &str = r##"{"version":8,"sources":{},"layers":[
    {"id":"ground","type":"background","paint":{"background-color":"#f8f8f8"}}]}"##;

/// A map on land that is 500 metres above the sea everywhere; and with what an app brings along (`app:`).
pub(crate) struct Town {
    pub map: Map,
    files: fn(&str) -> Option<Vec<u8>>,
    picture: wgpu::Texture,
    pub now: f64,
    pub asked: BTreeSet<String>,
    land: Vec<u8>,
    _alone: MutexGuard<'static, ()>,
}
impl Town {
    /// Over the three houses of the file.
    pub fn new() -> Option<Self> {
        let [lon, lat] = File::read(FILE).unwrap().middle();
        Self::over(mercator(lon, lat), 500, STYLE, files)
    }
    /// The same over another place, on land so many metres above the sea.
    /// - `files`: what there is of an address besides
    pub fn over(middle: DVec2, metres: u32, style: &str, files: fn(&str) -> Option<Vec<u8>>) -> Option<Self> {
        let _alone = alone();
        let gpu = gpu().or_else(|| {
            eprintln!("no graphics chip: nothing was looked at");
            None
        })?;
        let picture = gpu.device.create_texture(&wgpu::TextureDescriptor {
            label: None,
            size: wgpu::Extent3d { width: SIZE[0], height: SIZE[1], depth_or_array_layers: 1 },
            mip_level_count: 1,
            sample_count: 1,
            dimension: wgpu::TextureDimension::D2,
            format: wgpu::TextureFormat::Rgba8Unorm,
            usage: wgpu::TextureUsages::RENDER_ATTACHMENT | wgpu::TextureUsages::COPY_SRC,
            view_formats: &[],
            texture_binding_view_dimension: None,
        });
        let camera =
            Camera { middle, zoom: 18., bearing: 0., pitch: 50., size: DVec2::new(256., 256.), covered: [0.; 4] };
        let mut map = Map::new(style, camera, 1., gpu).unwrap();
        map.touch.set_tilt(Some(crate::Tilt { chosen: 50., from: 14. }));
        assert!(map.update("land", "true"));
        let mut land = vec![];
        let height = metres + 32768;
        let pixels = [(height >> 8) as u8, height as u8, 0].repeat(512 * 512);
        image_webp::WebPEncoder::new(&mut land).encode(&pixels, 512, 512, image_webp::ColorType::Rgb8).unwrap();
        Some(Self { map, files, picture, now: 0., asked: BTreeSet::new(), land, _alone })
    }
    fn file(&self, address: &str) -> Answer {
        if address.contains("mapterhorn") {
            return Answer::File(self.land.clone());
        }
        (self.files)(address).or_else(|| of_the_app(address)).map_or(Answer::Nothing, Answer::File)
    }
    pub fn frame(&mut self) -> bool {
        self.now += 0.1;
        let moves = self.map.step(self.now);
        for ask in self.map.asks() {
            let Ask::Fetch { id, address } = ask else { continue };
            let file = self.file(&address);
            self.asked.insert(address);
            self.map.answer(id, file);
        }
        while let Some(job) = self.map.job() {
            self.map.built(job.stamp, job.id, job.run());
        }
        self.map.draw(&self.picture.create_view(&Default::default()), SIZE) || moves
    }
    /// The picture once nothing moves any more.
    pub fn rest(&mut self) -> Vec<u8> {
        let mut still = 0;
        for _ in 0..200 {
            let known = self.asked.len();
            still = if self.frame() || self.asked.len() > known { 0 } else { still + 1 };
            if still > 3 {
                return self.read();
            }
        }
        panic!("it never rests");
    }
    pub fn read(&self) -> Vec<u8> {
        crate::gpu::tests::read(&self.map.gpu, &self.picture)
    }
    pub fn state(&mut self) -> serde_json::Value {
        self.state_of("scenery")
    }
    pub fn state_of(&mut self, layer: &str) -> serde_json::Value {
        serde_json::from_str(&self.map.hit(&format!("{layer}.state"), DVec2::ZERO).unwrap()).unwrap()
    }
    pub fn told(&mut self, what: &str) -> Vec<u8> {
        assert!(self.map.update("scenery", what), "{what}");
        self.rest()
    }
}
/// The three houses, and what says where they are.
pub(crate) fn files(address: &str) -> Option<Vec<u8>> {
    match address {
        a if a.ends_with(HERE) => Some(FILE.into()),
        a if a == root() => Some(br#"{"root":{"children":[{"content":{"uri":"1/sb3_0/tileset.json"}}]}}"#.into()),
        a if a.ends_with("sb3_0/tileset.json") => {
            let region = "[0.1124855278350822,0.7996693598163742,0.1688218613180878,0.8342953819889662,186.5,3705]";
            Some(format!(r#"{{"root":{{"boundingVolume":{{"region":{region}}}}}}}"#).into())
        }
        _ => None,
    }
}
/// What comes with the apps: `app:<path>`, or some bytes of it, `app:<path>#<from>-<to>`.
fn of_the_app(address: &str) -> Option<Vec<u8>> {
    let path = address.strip_prefix("app:")?;
    let (path, part) = path.split_once('#').map_or((path, None), |(p, r)| (p, r.split_once('-')));
    let (folder, name) = path.split_once('/')?;
    let root = concat!(env!("CARGO_MANIFEST_DIR"), "/../../../../");
    let mut file = std::fs::File::open(match folder {
        "stations" => format!("{root}apps/ios/Santiago/Resources/Stations/{name}"),
        "landmarks" => format!("{root}apps/ios/Santiago/Resources/Landmarks/{name}"),
        "map" => format!("{root}apps/ios/Santiago/Resources/Data/Map/{name}"),
        _ => format!("{root}data/{path}"),
    })
    .ok()?;
    let mut out = vec![];
    match part {
        None => drop(std::io::Read::read_to_end(&mut file, &mut out).ok()?),
        Some((from, to)) => {
            let from = from.parse().ok()?;
            out.resize((to.parse::<u64>().ok()? - from) as usize, 0);
            std::os::unix::fs::FileExt::read_exact_at(&file, &mut out, from).ok()?;
        }
    }
    Some(out)
}
/// Pixels that are unlike.
pub(crate) fn others(a: &[u8], b: &[u8]) -> usize {
    a.chunks(4).zip(b.chunks(4)).filter(|(a, b)| a != b).count()
}

pub(crate) const ON: &str = r#"{"houses":true}"#;

#[test]
fn houses_stand_on_the_tilted_map_and_go_when_the_host_says_so() {
    let Some(mut town) = Town::new() else { return };
    let bare = town.rest();
    assert!(town.asked.iter().all(|a| !a.contains("geo.admin")), "nobody wanted houses");
    let with = town.told(ON);
    assert!(others(&bare, &with) > 2000, "{} pixels", others(&bare, &with));
    let state = town.state();
    assert!(state["cells"] == 1 && state["waits"] == 0 && state["triangles"].as_u64() > Some(300), "{state}");

    // A house is found under the finger, and none beside it.
    let hits: Vec<serde_json::Value> = (0..256)
        .step_by(8)
        .flat_map(|y| (0..256).step_by(8).map(move |x| DVec2::new(x.into(), y.into())))
        .filter_map(|p| Some(serde_json::from_str(&town.map.hit("scenery", p)?).unwrap()))
        .collect();
    let names: BTreeSet<&str> = hits.iter().map(|h| h["house"].as_str().unwrap()).collect();
    assert!((30..700).contains(&hits.len()) && (1..=3).contains(&names.len()), "{} of {names:?}", hits.len());

    // Something else stands in the place of one, and a hole is open under all.
    let one = town.told(&format!(r#"{{"houses":true,"gone":["{}"]}}"#, names.first().unwrap()));
    assert!(others(&one, &with) > 100);
    let [lon, lat] = File::read(FILE).unwrap().middle();
    let (w, s, e, n) = (lon - 0.01, lat - 0.01, lon + 0.01, lat + 0.01);
    let open = town.told(&format!(r#"{{"houses":true,"open":[[[{w},{s}],[{e},{s}],[{e},{n}],[{w},{n}]]]}}"#));
    assert_eq!(others(&open, &bare), 0);
    assert_eq!(others(&town.told(ON), &with), 0);

    // Another style needs no file of them again; the flat map and a journey seen as a whole have none.
    town.asked.clear();
    town.map.set_style(STYLE).unwrap();
    assert_eq!(others(&town.rest(), &with), 0);
    assert!(town.asked.iter().all(|a| !a.contains("geo.admin")), "{:?}", town.asked);
    town.map.trim();
    assert_eq!(others(&town.rest(), &with), 0);
    town.map.touch.set_tilt(None);
    town.map.camera.pitch = 0.;
    town.rest();
    assert_eq!(town.state()["cells"], 0);
}

#[test]
fn a_way_is_seen_through_the_houses_before_it() {
    let Some(mut town) = Town::new() else { return };
    let [lon, lat] = File::read(FILE).unwrap().middle();
    let (w, e) = (lon - 0.002, lon + 0.002);
    let route = format!(r#"{{"route":[{{"step":0,"kind":"ride","path":[[{w},{lat}],[{e},{lat}]]}}]}}"#);
    let houses = town.told(ON);
    assert!(town.map.update("transit.route", &route));
    let both = town.rest();
    let way = town.told("{}");
    let bare = {
        town.map.update("transit.route", r#"{"route":[]}"#);
        town.rest()
    };
    let far = |a: &[u8], b: &[u8]| a.iter().zip(b).map(|(a, b)| a.abs_diff(*b)).max().unwrap();
    let mut through = 0;
    for i in (0..bare.len()).step_by(4) {
        let [bare, houses, both, way] = [&bare, &houses, &both, &way].map(|p| &p[i..i + 3]);
        // (the way, before a house that hides the bare ground)
        if far(way, bare) > 90 && far(houses, bare) > 2 {
            assert!(far(both, houses) > 10 && far(both, way) > 10, "{both:?} of {houses:?} and {way:?}");
            through += 1;
        }
    }
    assert!(through > 20, "{through}");
}

/// What a page draws of its own finds in it how far away each house is.
#[test]
fn distances_are_told_once() {
    let Some(mut town) = Town::new() else { return };
    assert_eq!(town.map.new_distances(SIZE), Some(false), "a page begins with none");
    town.rest();
    assert_eq!(town.map.new_distances(SIZE), None);
    town.told(ON);
    assert_eq!(town.map.new_distances(SIZE), Some(true));
    town.map.draw_distances(&town.picture.create_view(&Default::default()), SIZE);
    let picture = town.read();
    town.frame();
    assert_eq!(town.map.new_distances(SIZE), None, "nothing has moved");

    let camera = town.map.camera;
    let mut seen = 0;
    for (i, p) in picture.chunks(4).enumerate() {
        let share = p[..3].iter().fold(0., |sum, v| sum * 256. + f64::from(*v)) / 16777215.;
        let at = DVec2::new((i % 256) as f64 + 0.5, (i / 256) as f64 + 0.5);
        if share == 0. {
            continue;
        }
        // A house is nearer than the ground behind it, but for its foot in the ground, and no nearer than its height makes it.
        let far = camera.nearest() / share;
        let behind = camera.see(&camera.clip(), camera.place(at).unwrap()).unwrap().1 * camera.far();
        assert!(far < behind + 120. && far > behind * 0.5, "{far} before {behind} at {at}");
        seen += 1;
    }
    assert!(seen > 2000, "{seen}");
    town.map.camera.bearing += 1.;
    town.frame();
    assert_eq!(town.map.new_distances(SIZE), Some(true));
}

#[test]
fn a_house_over_an_opening_is_found_by_any_part_of_it() {
    let square = |x: f64, y: f64, r: f64| {
        [(-r, -r), (0., -r), (r, -r), (r, 0.), (r, r), (0., r), (-r, r), (-r, 0.)]
            .map(|(a, b)| DVec2::new(x + a, y + b))
    };
    let house = square(0., 0., 10.);
    for (ring, is_over) in [
        (square(0., 0., 50.), true),
        (square(0., 0., 2.), true),
        (square(9., 9., 3.), true),
        (square(14., 0., 5.), true),
        (square(30., 0., 5.), false),
    ] {
        assert_eq!(meets(&[ring.to_vec()], &house), is_over, "{ring:?}");
    }
    assert!(!meets(&[], &house));
    // In a court of the opening it stands; over the edge of the court it does not.
    let court = |r: f64| [square(0., 0., 50.).to_vec(), square(0., 0., r).to_vec()];
    assert!(!meets(&court(20.), &house) && meets(&court(8.), &house));
}

#[test]
fn what_the_host_says_is_read_or_refused() {
    let mut h = Houses::default();
    assert!(h.update(r#"{"houses":true,"much":0.55,"lean":true}"#) && h.told.houses && h.told.lean);
    assert_eq!((h.told.much, h.version), (0.55, 0));
    assert!(h.update(r#"{"gone":["ID_213EE396-847F-4AFA-A409-111BA7555F59","?"]}"#) && !h.told.houses);
    assert_eq!((h.gone.len(), h.version), (1, 1));
    assert!(!h.update(r#"{"house":true}"#) && !h.update("no"));
}
