//! The buildings and bridges people know, modelled by hand: which of them are worth it, how finely each is drawn, and the plain
//! ones they stand for. The files are read in crates/scenery.
use crate::build::What;
use crate::camera::{mercator, TileId};
use crate::layers::Layer;
use crate::scenery::{holds, Told};
use crate::world::{Covered, Kind, Pass, Program, Solid, Stage, When, World};
use glam::{DVec2, DVec3};
use kante_house::tile;
use kante_scenery::landmark::{self, Corner, Entry, Head, List, Model, Packed, Tone, LEVELS, MATERIALS};
use kante_scenery::metre;
use kante_station::detail::Fade;
use std::sync::Arc;

/// What comes with the app: the list, and a file for each.
const FOLDER: &str = "app:landmarks/";
/// Points a landmark has to be high on the screen, and a level of detail may be off.
const SMALLEST: f64 = 12.;
const OFF: f64 = 0.6;
/// How much longer what is there stays than it takes to come.
const STAYS: f64 = 0.85;
/// Levels on their way at a time.
const COMING: usize = 4;

struct Mesh {
    solid: Solid,
    /// The colours it has.
    look: (bool, bool),
}
struct Standing {
    entry: Entry,
    place: DVec2,
    stretch: DVec2,
    /// The numbers of what it stands for.
    keys: Vec<u64>,
    /// Once its file has come.
    head: Option<Head>,
    covered: Option<Arc<Covered>>,
    levels: [Option<Mesh>; LEVELS],
    fade: Fade,
    is_broken: bool,
}
struct Shown {
    number: usize,
    level: usize,
    at: u32,
}

#[derive(Default)]
enum Table {
    #[default]
    None,
    Here(List),
    Gone,
}

#[derive(Default)]
pub struct Landmarks {
    told: Told,
    open: Vec<Vec<DVec2>>,
    table: Table,
    standing: Vec<Standing>,
    program: Option<Program>,
    shown: Vec<Shown>,
    waits: usize,
}

/// A level of one, and with the coarsest, which comes first, what it covers; it runs where the tiles are built.
pub fn read(file: &[u8], id: TileId) -> Option<Vec<u8>> {
    let level = usize::from(id.z);
    let model = Model::read(file, level)?;
    let footprint = if level + 1 == LEVELS { model.footprint() } else { None };
    model.pack(footprint.as_ref())
}

/// How finely it is drawn so far away: the coarsest level that is not seen to be off.
/// - `errors`: metres each is off. `scale`: points a metre there is. `now`: the one it has, which stays a little longer
fn best(errors: &[f32], scale: f64, now: Option<usize>) -> usize {
    let is_good = |l: &usize| {
        let most = OFF * now.map_or(1., |n| if n >= *l { 1.1 } else { 0.9 });
        f64::from(errors[*l]) * scale <= most
    };
    (1..errors.len()).rev().find(is_good).unwrap_or(0)
}

impl Standing {
    fn new(entry: Entry) -> Self {
        Self {
            place: mercator(entry.lon, entry.lat),
            stretch: landmark::stretch(entry.lat),
            keys: entry.replaces.iter().map(|id| tile::key(id)).filter(|k| *k != 0).collect(),
            head: None,
            covered: None,
            levels: Default::default(),
            fade: Fade::at(None),
            is_broken: false,
            entry,
        }
    }
    /// The box all of it stands in, metres round its origin and above the sea. How deep it goes its file says: a castle's walls
    /// reach far below the ground at its origin, a bridge's piers too.
    fn ends(&self) -> [DVec3; 2] {
        let (e, r) = (&self.entry, self.entry.reach * 1.002);
        let low = self.head.as_ref().map_or(e.foot - 15., |h| h.low.into());
        [DVec3::new(-r, -r, low), DVec3::new(r, r, e.top)]
    }
    /// What the shader reads (`Model` there).
    fn values(&self, head: &Head, tones: &[Tone]) -> Vec<u8> {
        let [x, y, z] = head.middle;
        let bridge = f32::from(u8::from(self.entry.bridge));
        let model =
            [[x, y, z - head.foot, head.step], [self.stretch.x as f32, self.stretch.y as f32, head.foot, bridge]];
        let mut all: Vec<u8> = bytemuck::cast_slice(&model).to_vec();
        all.extend_from_slice(bytemuck::cast_slice(tones));
        all.resize(size_of_val(&model) + MATERIALS * size_of::<Tone>(), 0);
        all
    }
    fn goes(&mut self) {
        self.fade = Fade::at(None);
        self.levels = Default::default();
    }
}

fn kind() -> Kind<'static> {
    const CORNER: [wgpu::VertexAttribute; 2] = wgpu::vertex_attr_array![0 => Sint16x4, 1 => Sint8x4];
    Kind {
        name: "landmarks",
        shader: wgpu::include_wgsl!("landmarks.wgsl"),
        entries: ["landmarkVertex", "landmarkFragment", "landmarkDistance"],
        corner: wgpu::VertexBufferLayout {
            array_stride: size_of::<Corner>() as u64,
            step_mode: wgpu::VertexStepMode::Vertex,
            attributes: &CORNER,
        },
        when: When::Solid,
        has_image: false,
    }
}

impl Layer for Landmarks {
    fn update(&mut self, json: &str) -> bool {
        let Some(told) = Told::read(json) else { return false };
        if told.open != self.told.open {
            self.open = told.rings();
        }
        self.told = told;
        true
    }
    fn draw(&mut self, _: &mut crate::layers::Frame<'_>) -> bool {
        false
    }
    fn hit(&self, _: DVec2) -> Option<String> {
        None
    }

    fn file(&mut self, address: &str, file: Option<&[u8]>, _: f64) {
        if address.strip_prefix(FOLDER) == Some("landmarks.json") {
            self.table = file.and_then(List::read).map_or(Table::Gone, |mut list| {
                self.standing = std::mem::take(&mut list.landmarks).into_iter().map(Standing::new).collect();
                Table::Here(list)
            });
        }
    }

    fn made(&mut self, what: What, id: TileId, file: Option<&[u8]>, stage: &Stage, _: f64) {
        let Table::Here(list) = &self.table else { return };
        let (Some(s), What::Landmark) = (self.standing.get_mut(id.x as usize), what) else { return };
        let Some(model) = file.and_then(Packed::read) else {
            s.is_broken = true;
            return s.goes();
        };
        if let Some(footprint) = model.footprint.filter(|_| !s.entry.bridge) {
            s.covered = Some(Arc::new(Covered { place: s.place, footprint }));
        }
        let look = (false, false);
        let values = s.values(&model.head, &list.tones(false, false));
        let solid = stage.solid(model.corners, model.triangles, model.head.triangles, &values);
        s.levels[usize::from(id.z).min(LEVELS - 1)] = Some(Mesh { solid, look });
        s.head = Some(model.head);
    }

    fn stand(&mut self, world: &mut World<'_>) -> bool {
        self.shown.clear();
        self.waits = 0;
        if !self.told.wants(world) {
            self.standing.iter_mut().filter(|s| s.fade.level.is_some()).for_each(Standing::goes);
            return false;
        }
        let Table::Here(list) = &self.table else {
            if matches!(self.table, Table::None) {
                world.ask(format!("{FOLDER}landmarks.json"));
            }
            return false;
        };
        let (camera, focal, now) = (world.eye.camera, world.eye.camera.far(), world.now);
        let eye = camera.middle + camera.eye().truncate() / camera.world();
        let look = (world.dark, world.photos.is_some());
        let mut moves = false;
        let mut missing = vec![];
        for (number, s) in self.standing.iter_mut().enumerate() {
            let tall = s.entry.top - s.entry.foot;
            let stands = s.fade.level.is_some();
            let least = SMALLEST * if stands { STAYS } else { 1. };
            // (most of them are in another town)
            let flat = (s.place - eye).length() / metre(s.place.y) - s.entry.reach * 1.5;
            let ends = s.ends();
            let from = || world.eye.metres(s.place).inverse().transform_point3(camera.eye());
            let away =
                if tall * focal < least * flat { f64::MAX } else { (from() - from().clamp(ends[0], ends[1])).length() };
            let scale = focal / away.max(1.);
            if s.is_broken || tall * scale < least {
                // (too small to be missed: the plain one is back)
                if stands {
                    s.goes();
                }
                continue;
            }
            let is_seen = world.eye.sees(s.place, ends);
            let want = s.head.as_ref().map_or(LEVELS - 1, |h| best(h.errors(), scale, s.fade.level));
            if s.levels[want].is_none() {
                missing.push((!is_seen, away, TileId { z: want as u8, x: number as u32, y: 0 }));
            }
            // The wanted level, or for now the nearest to it that is there.
            let here = (0..LEVELS).filter(|l| s.levels[*l].is_some()).min_by_key(|l| l.abs_diff(want));
            let Some(level) = here else { continue };
            if stands && !world.calm {
                s.fade.go(Some(level), now);
            } else {
                // (at once: it takes the plain one's place)
                s.fade = Fade::at(Some(level));
            }
            world.replace(s.keys.iter().copied());
            if let Some(covered) = &s.covered {
                world.cover(covered);
            }
            let fades = s.fade.is_moving(now);
            moves |= fades;
            if !fades && level == want {
                // (the others go, but the coarsest: it is small, and there at once)
                (0..LEVELS - 1).filter(|l| *l != want).for_each(|l| s.levels[l] = None);
            }
            if !is_seen || (!s.entry.bridge && holds(self.open.iter().map(Vec::as_slice), s.place)) {
                continue;
            }
            let t = s.fade.share(now);
            let parts = [(s.fade.level, if fades { t } else { 1. }), (s.fade.before.filter(|_| fades), t - 1.)];
            for (level, shown) in parts {
                let Some(level) = level.filter(|l| s.levels[*l].is_some()) else { continue };
                let values = s.head.as_ref().map(|h| s.values(h, &list.tones(look.0, look.1)));
                if let (Some(mesh), Some(values)) = (s.levels[level].as_mut().filter(|m| m.look != look), values) {
                    world.stage.values(&mesh.solid, &values);
                    mesh.look = look;
                }
                // (at the end of what is worth drawing it has gone over into the ground)
                if let Some(at) = world.stand(s.place, ends, world.rise, tall * focal / (SMALLEST * STAYS)) {
                    world.own(at, [shown as f32, 0., 0., 0.]);
                    self.shown.push(Shown { number, level, at });
                }
            }
        }
        if !self.shown.is_empty() && self.program.is_none() {
            self.program = Some(world.stage.program(kind()));
        }
        self.waits = missing.len();
        missing.sort_by(|a, b| (a.0, a.1).partial_cmp(&(b.0, b.1)).unwrap_or(std::cmp::Ordering::Equal));
        for (.., id) in missing.into_iter().take(COMING) {
            let address = format!("{FOLDER}{}.slm", self.standing[id.x as usize].entry.id);
            world.make(What::Landmark, id, address);
        }
        moves
    }

    fn solid(&self, pass: &mut Pass<'_, '_>) {
        let Some(program) = self.program.as_ref().filter(|_| !self.shown.is_empty()) else { return };
        pass.with(program);
        for s in &self.shown {
            if let Some(mesh) = &self.standing[s.number].levels[s.level] {
                pass.at(s.at);
                pass.draw(&mesh.solid);
            }
        }
    }

    /// For measuring, `landmarks`: the names of those drawn and how finely, how many are on their way, and triangles.
    fn tell(&self, part: &str) -> Option<String> {
        let shown = || self.shown.iter().map(|s| (&self.standing[s.number], s.level));
        let triangles: u32 = shown().filter_map(|(s, l)| Some(s.levels[l].as_ref()?.solid.count() / 3)).sum();
        let names: Vec<_> = shown().map(|(s, l)| (&s.entry.id, l)).collect();
        let state = serde_json::json!({ "shown": names, "waits": self.waits, "triangles": triangles });
        (part == "landmarks").then(|| state.to_string())
    }

    fn trim(&mut self) {
        for (number, s) in self.standing.iter_mut().enumerate() {
            for (level, mesh) in s.levels.iter_mut().enumerate() {
                if !self.shown.iter().any(|d| (d.number, d.level) == (number, level)) {
                    *mesh = None;
                }
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::houses::tests::{files as houses, others, Town, FILE, ON, STYLE};
    use kante_house::{mesh, tile::File};
    use serde_json::{json, Value};

    /// The middle of the house of the file that is before the others.
    fn house() -> [f64; 2] {
        let file = File::read(FILE).unwrap();
        let place = file.middle();
        let parts = mesh::parts(&file.at(place).unwrap());
        let front = parts[0].houses.iter().min_by(|a, b| a.ends[1].total_cmp(&b.ends[1])).unwrap();
        let [w, s, e, n] = front.ends.map(f64::from);
        let p = mercator(place[0], place[1]);
        crate::camera::lon_lat(p + DVec2::new(w + e, -(s + n)) / 2. * metre(p.y))
    }
    /// Bern's clock tower there, though nothing says which house it stands for.
    fn files(address: &str) -> Option<Vec<u8>> {
        if address != "app:landmarks/landmarks.json" {
            return houses(address);
        }
        let folder = concat!(env!("CARGO_MANIFEST_DIR"), "/../../../../apps/ios/Santiago/Resources/Landmarks/");
        let mut list: Value = serde_json::from_slice(&std::fs::read(format!("{folder}landmarks.json")).ok()?).ok()?;
        let all = list["landmarks"].as_array_mut()?;
        all.retain(|l| l["id"] == "zytglogge");
        let [lon, lat] = house();
        (all[0]["lon"], all[0]["lat"], all[0]["replaces"]) = (json!(lon), json!(lat), json!([]));
        serde_json::to_vec(&list).ok()
    }
    fn state(town: &mut Town) -> Value {
        serde_json::from_str(&town.map.hit("scenery.landmarks", DVec2::ZERO).unwrap()).unwrap()
    }

    #[test]
    fn a_landmark_stands_in_the_place_of_a_house() {
        let [lon, lat] = house();
        let Some(mut town) = Town::over(mercator(lon, lat), 540, STYLE, files) else { return };
        let bare = town.rest();
        // (which bridges they stand for is asked, too)
        let is_model = |a: &String| a.contains("landmarks") && !a.ends_with(".json");
        assert!(!town.asked.iter().any(is_model), "nobody wanted landmarks");
        let with = town.told(ON);
        assert!(others(&bare, &with) > 4000);
        assert_eq!(state(&mut town)["shown"], json!([["zytglogge", 0]]));
        // (a tap goes through to the houses behind it)
        let tapped = town.map.hit("scenery", DVec2::splat(128.)).unwrap_or("{}".into());
        let at = serde_json::from_str::<Value>(&tapped).unwrap()["at"][0].as_f64();
        assert!(at.is_none_or(|at| (at - lon).abs() > 1e-6), "the house is still there");

        // Over the pictures it has the colours of its stones; from afar it is coarser, and then the house is back.
        town.map.camera.zoom = 15.6;
        town.rest();
        assert!(state(&mut town)["shown"][0][1].as_u64() > Some(0), "{}", state(&mut town));
        town.told(r#"{"houses":false}"#);
        assert_eq!(state(&mut town)["shown"], json!([]));
        assert_eq!(others(&town.rest(), &town.read()), 0);
    }

    #[test]
    fn the_coarsest_that_is_good_enough_is_drawn() {
        let errors = [0.03, 0.35, 1.5];
        assert_eq!([4., 1., 0.3].map(|scale| best(&errors, scale, None)), [0, 1, 2]);
        // (what it has stays a little longer)
        assert_eq!([Some(0), Some(1)].map(|now| best(&errors, 1.8, now)), [0, 1]);
    }
}
