//! The country's cableways: masts, ropes and the wheels these go round. All round the eye is one mesh, made in crates/scenery
//! (`cable`) and made anew when the eye has gone on; which masts and which pieces of rope are drawn is chosen in each frame.
//! None of it needs the land: a rope's height is above the sea, and every foot goes some metres into the ground.
use crate::build::What;
use crate::camera::TileId;
use crate::layers::Layer;
use crate::scenery::Told;
use crate::world::{ramp, tilted, Kind, Many, Pass, Program, Solid, Stage, When, World};
use glam::{DVec2, DVec3, DVec4, Vec3};
use kante_scenery::cable::{Beam, Feet, File, Hall, Index, Mast, Mesh, Piece, Set, FAR, HOP, MARKED, SLIM};
use rustc_hash::FxHashMap;
use std::ops::Range;

/// What comes with the app: the cableways; under masts that stand on a slope, how high each foot is; and the halls of large ones.
const FILES: [&str; 3] = ["app:map/cableways.bin", "app:map/cableway-feet.txt", "app:map/cableway-halls.txt"];
/// A mesh is for the middle of a tile of this zoom, some 840 m wide.
const ZOOM: u8 = 15;
/// Metres from the eye all of it is seen to where data or the battery have to last, and the smallest parts of a mast.
const FAR_LEAN: f64 = 4000.;
const NEAR: [f64; 2] = [900., 500.];
/// Metres from which on a cableway is also the line a map has for it, more and more; and how high the eye may be over that.
const LINE: f64 = 1500.;
const HIGHEST: f64 = 3500.;
/// The share of the way to where a mast ends on which nothing of it fades.
const SOLIDLY: f64 = 0.7;
/// Triangles where the device can draw all that there is: with more, the smallest parts are seen from nearer only.
const TRIANGLES: f64 = 36_000.;
/// Seconds they take to come.
const COMES: f64 = 0.3;
/// Sides of a round beam, and corners of each thing.
const SIDES: u16 = 8;
const BOX: u16 = 36;
const TUBE: u16 = SIDES * 9;
const ROPE: u16 = 6;
/// Pieces of a rope that are out of the picture are drawn all the same rather than those on both sides of them in two goes.
const SPARE: u32 = 64;

const CORNER: [wgpu::VertexAttribute; 1] = wgpu::vertex_attr_array![0 => Uint16x2];
const BEAM: [wgpu::VertexAttribute; 4] =
    wgpu::vertex_attr_array![1 => Float32x3, 2 => Float32x3, 3 => Uint8x4, 4 => Uint8x4];
const PIECE: [wgpu::VertexAttribute; 3] = wgpu::vertex_attr_array![1 => Float32x3, 2 => Float32x3, 3 => Uint32];

/// Beams that are drawn alike: which of the mesh's, and as the chip has them.
#[derive(Default)]
struct List {
    which: Vec<Range<usize>>,
    written: Vec<Range<usize>>,
    many: Option<Many>,
}
struct Standing {
    mesh: Mesh,
    pieces: Many,
    /// Square ones, round ones, and square ones that fade as they are far away.
    beams: [List; 3],
    ropes: Vec<Range<u32>>,
    /// For which the host has a line of its own, and whether that lift is closed: as the beams and pieces have it.
    lifts: FxHashMap<u32, bool>,
}
struct Gear {
    /// A square beam and a round one; the same of what comes and goes.
    solid: [Program; 2],
    fading: [Program; 2],
    rope: Program,
    corners: [Solid; 3],
    /// How much there is of what gives its place to a line of the host's: of all, and of what is seen from nearer.
    hangs: [f32; 2],
}
/// Where beams and ropes have their numbers, and that some are not all there.
#[derive(Clone, Copy)]
struct Seen {
    at: [u32; 2],
    fades: bool,
}

pub struct Cableways {
    told: Told,
    standing: Option<Standing>,
    /// The next one, on its way; and none will ever come.
    asked: Option<TileId>,
    is_missing: bool,
    since: Option<f64>,
    /// From how near the smallest parts are seen, as a share of `NEAR`.
    detail: f64,
    gear: Option<Gear>,
    seen: Option<Seen>,
    triangles: usize,
}
impl Default for Cableways {
    fn default() -> Self {
        let (told, detail) = (Told::default(), 1.);
        Self {
            told,
            standing: None,
            asked: None,
            is_missing: false,
            since: None,
            detail,
            gear: None,
            seen: None,
            triangles: 0,
        }
    }
}

/// Those round the middle of a tile; it runs where the tiles are built.
pub fn read(id: TileId, files: &[Option<Vec<u8>>]) -> Option<Vec<u8>> {
    let [Some(cables), rest @ ..] = files else { return None };
    let text = |n: usize| std::str::from_utf8(rest.get(n)?.as_deref()?).ok();
    let (feet, halls) = (text(0).unwrap_or_default(), text(1).unwrap_or_default());
    let index = Index::new(&File::read(cables)?);
    Mesh::round(&index, &Hall::read(halls), &Feet::read(feet), middle(id)).pack()
}
fn middle(id: TileId) -> DVec2 {
    let (corner, side) = id.square();
    corner + side / 2.
}

/// What of a mesh is in the picture: its four edges and the plane of the eye, metres; and where the eye is.
struct Sight {
    planes: [DVec4; 5],
    eye: DVec3,
}
impl Sight {
    fn new(world: &World, place: DVec2) -> Self {
        let m = world.eye.clip(place);
        let [x, y, z, w] = [m.row(0), m.row(1), m.row(2), m.row(3)];
        Self {
            planes: [w + x, w - x, w + y, w - y, z].map(|p| p / p.truncate().length()),
            eye: world.eye.metres(place).inverse().transform_point3(world.eye.camera.eye()),
        }
    }
    fn sees(&self, middle: DVec3, half: DVec3) -> bool {
        self.planes.iter().all(|p| p.dot(middle.extend(1.)) + p.truncate().abs().dot(half) >= 0.)
    }
    /// How far away the nearest of a box is, if any of it is seen from nearer than that.
    fn box_from(&self, low: Vec3, high: Vec3, most: f64) -> Option<f64> {
        let (low, high) = (low.as_dvec3(), high.as_dvec3());
        let away = (self.eye - self.eye.clamp(low, high)).length();
        (away < most && self.sees((low + high) / 2., (high - low) / 2.)).then_some(away)
    }
    fn sees_ball(&self, at: Vec3, reach: f32, [from, to]: [f64; 2]) -> bool {
        let (at, reach) = (at.as_dvec3(), f64::from(reach));
        let away = at.distance(self.eye);
        away + reach > from && away - reach < to && self.planes.iter().all(|p| p.dot(at.extend(1.)) >= -reach)
    }
}
/// Metres to which there is anything of it, the smallest parts, and its line.
struct Reach {
    far: f64,
    near: f64,
}

impl Standing {
    fn new(mesh: Mesh, stage: &Stage) -> Self {
        Self {
            pieces: stage.many(&mesh.pieces, None),
            mesh,
            beams: Default::default(),
            ropes: vec![],
            lifts: FxHashMap::default(),
        }
    }
    fn know(&mut self, lifts: &FxHashMap<u32, bool>, stage: &Stage) {
        if self.lifts == *lifts {
            return;
        }
        self.lifts.clone_from(lifts);
        let mesh = &mut self.mesh;
        for s in &mesh.sets {
            let lift = lifts.get(&s.id);
            for m in &mesh.masts[s.masts.clone()] {
                for b in &mut mesh.beams[m.boxes.start..m.plain.end] {
                    b.look = b.look & !Beam::OWN | if lift.is_some() { Beam::OWN } else { 0 };
                }
            }
            let look = lift.map_or(0, |closed| Piece::OWN | if *closed { Piece::SHUT } else { 0 });
            for g in &mesh.groups[s.ropes.start..s.mark.end] {
                for p in &mut mesh.pieces[g.pieces.clone()] {
                    p.look = p.look & !(Piece::OWN | Piece::SHUT) | look;
                }
            }
        }
        self.pieces = stage.many(&mesh.pieces, None);
        self.beams.iter_mut().for_each(|l| l.written.clear());
    }
    /// - `fades`: all of it does. `hangs`: `Gear::hangs`
    fn choose(&mut self, sight: &Sight, reach: &Reach, fades: bool, hangs: [f32; 2]) {
        let mesh = &self.mesh;
        self.beams.iter_mut().for_each(|l| l.which.clear());
        self.ropes.clear();
        for s in &mesh.sets {
            // (one that is out of the picture is one question, however long it is)
            let far = if s.is_slim { reach.far * SLIM } else { reach.far };
            let most = if s.mark.is_empty() { far } else { MARKED };
            let there = if self.lifts.contains_key(&s.id) { hangs[usize::from(s.is_slim)] } else { 1. };
            let Some(away) = sight.box_from(s.low, s.high, most).filter(|_| there > 0.) else { continue };
            if away < far {
                for m in &mesh.masts[s.masts.clone()] {
                    mast(&mut self.beams, m, sight, &Reach { far, ..*reach }, [fades, there < 1.]);
                }
                rope(&mut self.ropes, mesh, &s.ropes, sight, [0., far]);
            }
            rope(&mut self.ropes, mesh, &s.mark, sight, [LINE, MARKED]);
        }
    }
    /// Gives the chip what is drawn now, and says how many triangles that are.
    fn write(&mut self, stage: &Stage) -> usize {
        let mut triangles = self.ropes.iter().map(|r| r.len() * 2).sum();
        for (list, corners) in self.beams.iter_mut().zip([BOX, TUBE, BOX]) {
            if list.which != list.written {
                let all: Vec<Beam> = list.which.iter().flat_map(|r| &self.mesh.beams[r.clone()]).copied().collect();
                list.many = Some(stage.many(&all, list.many.take()));
                list.written.clone_from(&list.which);
            }
            triangles += list.which.iter().map(|r| r.len()).sum::<usize>() * usize::from(corners / 3);
        }
        triangles
    }
}
fn add<T: PartialOrd + Copy>(to: &mut Vec<Range<T>>, r: Range<T>, joins: impl Fn(T, T) -> bool) {
    match to.last_mut() {
        _ if r.is_empty() => {}
        Some(last) if last.end <= r.start && joins(last.end, r.start) => last.end = r.end,
        _ => to.push(r),
    }
}
fn mast(to: &mut [List; 3], m: &Mast, sight: &Sight, reach: &Reach, [fades, is_partly]: [bool; 2]) {
    let end = reach.far.min(m.reach);
    let Some(away) = sight.box_from(m.low, m.high, end) else { return };
    let mut put = |list: usize, r: &Range<usize>| add(&mut to[list].which, r.clone(), |a, b| a == b);
    if is_partly {
        put(2, &m.plain);
    } else if away < (reach.near * m.near).min(end * SOLIDLY) {
        put(0, &m.boxes);
        put(1, &m.rounds);
    } else {
        put(if !fades && away < end * SOLIDLY { 0 } else { 2 }, &m.plain);
    }
}
fn rope(to: &mut Vec<Range<u32>>, mesh: &Mesh, groups: &Range<usize>, sight: &Sight, room: [f64; 2]) {
    for g in mesh.groups[groups.clone()].iter().filter(|g| sight.sees_ball(g.at, g.reach, room)) {
        add(to, g.pieces.start as u32..g.pieces.end as u32, |a, b| b - a <= SPARE);
    }
}

impl Gear {
    fn new(stage: &Stage) -> Self {
        let layout =
            |array_stride, step_mode, attributes| wgpu::VertexBufferLayout { array_stride, step_mode, attributes };
        let program = |entries, when, each| {
            let kind = Kind {
                name: "cableways",
                shader: wgpu::include_wgsl!("cableways.wgsl"),
                entries,
                corner: layout(4, wgpu::VertexStepMode::Vertex, &CORNER),
                when,
                has_image: false,
            };
            stage.program_of_many(kind, each)
        };
        let beams = |colour, distance| {
            ["boxVertex", "tubeVertex"].map(|vertex| {
                let each = layout(size_of::<Beam>() as u64, wgpu::VertexStepMode::Instance, &BEAM);
                program([vertex, colour, distance], When::Solid, each)
            })
        };
        let each = layout(size_of::<Piece>() as u64, wgpu::VertexStepMode::Instance, &PIECE);
        // (the shader makes them by their numbers alone)
        let corners = |count: u16| {
            let (corners, numbers): (Vec<_>, Vec<_>) = (0..count).map(|n| ([n, 0], n)).unzip();
            stage.solid(
                bytemuck::cast_slice(&corners),
                bytemuck::cast_slice(&numbers),
                count.into(),
                bytemuck::cast_slice(&[1f32, 1., 0., 0.]),
            )
        };
        Self {
            solid: beams("beamFragment", "beamDistance"),
            fading: beams("fadingFragment", "fadingDistance"),
            rope: program(["ropeVertex", "ropeFragment", "ropeFragment"], When::Over, each),
            corners: [BOX, TUBE, ROPE].map(corners),
            hangs: [1.; 2],
        }
    }
}

impl Cableways {
    /// The mesh round the eye, or for now the one that was.
    /// - `eye`: on Mercator's square
    fn wait(&mut self, world: &mut World, eye: DVec2) {
        let away = |p: DVec2| p.distance(eye) / kante_scenery::metre(eye.y);
        let is_near = |p: DVec2| away(p) < HOP;
        if self.is_missing || self.standing.as_ref().is_some_and(|s| is_near(s.mesh.frame.at)) {
            self.asked = None;
            return;
        }
        // (the one on its way is good enough as long as the eye is near it: a moving eye would never have any)
        let id = self.asked.filter(|id| is_near(middle(*id))).unwrap_or_else(|| TileId::at(eye, ZOOM));
        self.asked = Some(id);
        world.make_of(What::Cableways, id, FILES.map(String::from).to_vec());
    }
}

impl Layer for Cableways {
    fn update(&mut self, json: &str) -> bool {
        let Some(told) = Told::read(json) else { return false };
        self.told = told;
        true
    }
    fn draw(&mut self, _: &mut crate::layers::Frame<'_>) -> bool {
        false
    }
    fn hit(&self, _: DVec2) -> Option<String> {
        None
    }

    fn made(&mut self, what: What, _: TileId, file: Option<&[u8]>, stage: &Stage, _: f64) {
        if what != What::Cableways {
            return;
        }
        let Some(mesh) = file.and_then(Mesh::unpack) else {
            self.is_missing = true;
            return;
        };
        let place = mesh.frame.at;
        // (what comes instead of something else is not there at once)
        let was = self.standing.as_ref().map(|s| s.mesh.frame.at.distance(place) / mesh.frame.metre);
        if was.is_none_or(|away| away > MARKED) {
            self.since = None;
        }
        self.standing = Some(Standing::new(mesh, stage));
    }

    fn stand(&mut self, world: &mut World<'_>) -> bool {
        (self.seen, self.triangles) = (None, 0);
        let there = tilted(&world.eye);
        let camera = world.eye.camera;
        let up = camera.eye().z / world.eye.pixels(camera.middle) * camera.far();
        if !self.told.houses || world.quiet || there <= 0. || up > MARKED + HIGHEST {
            self.since = None;
            return false;
        }
        let eye = camera.middle + camera.eye().truncate() / camera.world();
        self.wait(world, eye);
        let Some(s) = &mut self.standing else { return false };
        let since = *self.since.get_or_insert(world.now);
        let come = if world.calm { 1. } else { ramp(world.now, [since, since + COMES]) };
        let shown = come * there;
        let lean = usize::from(self.told.lean);
        let reach = Reach { far: [FAR, FAR_LEAN][lean], near: NEAR[lean] * self.detail };
        let place = s.mesh.frame.at;
        if let Some(ways) = world.eye.ways() {
            s.know(&ways.lifts, world.stage);
        }
        let hangs = [false, true].map(|is_slim| crate::ways::hangs(camera.zoom, is_slim) as f32);
        s.choose(&Sight::new(world, place), &reach, shown < 1., hangs);
        self.triangles = s.write(world.stage);
        world.stage.has_ropes = shown > 0.5;
        let ends = s
            .mesh
            .sets
            .iter()
            .fold([Vec3::INFINITY, Vec3::NEG_INFINITY], |[low, high], s: &Set| [low.min(s.low), high.max(s.high)]);
        // (a place for the beams and one for the ropes: `place.own` in the shader)
        let pixel = [camera.far(), world.eye.pixels(place)].map(|p| 1. / (p * world.ratio));
        let own = [[reach.near, reach.far, pixel[0], shown], [MARKED, reach.far, pixel[1], shown]];
        let at = own.map(|own| {
            let at = world.stand(place, ends.map(|p| p.as_dvec3()), 1., MARKED)?;
            world.own(at, own.map(|v| v as f32));
            Some(at)
        });
        if let [Some(beams), Some(ropes)] = at {
            self.seen = Some(Seen { at: [beams, ropes], fades: shown < 1. });
        }
        let gear = self.gear.get_or_insert_with(|| Gear::new(world.stage));
        if !s.lifts.is_empty() && gear.hangs != hangs {
            gear.hangs = hangs;
            let values = [hangs[0], hangs[1], 0., 0.];
            gear.corners.iter().for_each(|c| world.stage.values(c, bytemuck::cast_slice(&values)));
        }

        // As fine as there is room for, a little more or less in each frame.
        let most = TRIANGLES * self.told.much;
        let detail = match self.triangles as f64 {
            n if n > most => (self.detail * 0.94).max(0.25),
            n if n < most * 0.75 => (self.detail * 1.02).min(1.),
            _ => self.detail,
        };
        come < 1. || std::mem::replace(&mut self.detail, detail) != detail
    }

    fn solid(&self, pass: &mut Pass<'_, '_>) {
        let (Some(seen), Some(s), Some(gear)) = (self.seen, &self.standing, &self.gear) else { return };
        for (n, list) in s.beams.iter().enumerate() {
            let Some(many) = list.many.as_ref().filter(|_| !list.which.is_empty()) else { continue };
            let programs = if seen.fades || n == 2 { &gear.fading } else { &gear.solid };
            let form = n % 2;
            pass.with(&programs[form]);
            pass.at(seen.at[0]);
            pass.many(&gear.corners[form], many, 0..many.count);
        }
    }
    fn over(&self, pass: &mut Pass<'_, '_>) {
        let (Some(seen), Some(s), Some(gear)) = (self.seen, &self.standing, &self.gear) else { return };
        if s.ropes.is_empty() {
            return;
        }
        pass.with(&gear.rope);
        pass.at(seen.at[1]);
        s.ropes.iter().for_each(|r| pass.many(&gear.corners[2], &s.pieces, r.clone()));
    }

    /// For measuring, `cableways`: masts all round, beams drawn, draws of ropes, triangles, and whether another mesh is on its way.
    fn tell(&self, part: &str) -> Option<String> {
        let s = self.standing.as_ref();
        let beams = |s: &Standing| s.beams.iter().flat_map(|l| &l.which).map(|r| r.len()).sum::<usize>();
        let state = serde_json::json!({
            "masts": s.map_or(0, |s| s.mesh.masts.len()), "beams": s.map_or(0, beams),
            "ropes": s.map_or(0, |s| s.ropes.len()), "triangles": self.triangles,
            "detail": self.detail, "waits": self.asked.is_some(),
        });
        (part == "cableways").then(|| state.to_string())
    }

    fn trim(&mut self) {
        if self.seen.is_none() {
            self.standing = None;
        }
    }
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;
    use crate::houses::tests::{others, Town, ON, STYLE};
    use kante_scenery::cable;
    use serde_json::Value;

    fn all() -> Vec<cable::Cable> {
        let file = include_bytes!("../../../../../apps/ios/Santiago/Resources/Data/Map/cableways.bin");
        Index::new(&File::read(file).unwrap()).0
    }
    /// The middle of the cable car to the Säntis, a third of the way up, and which way that is, one metre east and north.
    pub(crate) fn santis() -> (DVec2, DVec2) {
        let top = crate::mercator(9.3429, 47.2494);
        let away = |c: &cable::Cable| top.distance(c.rope.frame.mercator(c.rope.stays.last().unwrap().p));
        let all = all();
        let rope = &all.iter().min_by(|a, b| away(a).total_cmp(&away(b))).unwrap().rope;
        let at = rope.length() / 3.;
        (rope.frame.mercator(rope.at(at, 0.).truncate()), rope.toward(at))
    }

    /// Over the third mast of a line of cabins, on land that is as high everywhere as at its foot.
    #[test]
    fn a_cableway_hangs_over_the_tilted_map() {
        let all = all();
        let rope = &all.iter().find(|c| c.kind == cable::Kind::Gondola && c.rope.stays.len() > 8).unwrap().rope;
        let mast = &rope.stays[2];
        let Some(mut town) = Town::over(rope.frame.mercator(mast.p), mast.foot as u32, STYLE, |_| None) else { return };
        let state = |town: &mut Town| {
            town.rest();
            serde_json::from_str::<Value>(&town.map.hit("scenery.cableways", DVec2::ZERO).unwrap()).unwrap()
        };
        let bare = town.rest();
        assert!(town.asked.iter().all(|a| !a.contains("cableway-halls")), "nobody wanted cableways");
        let with = town.told(ON);
        let near = state(&mut town);
        assert!(near["masts"].as_u64() > Some(8) && near["waits"] == false && near["detail"] == 1., "{near}");
        assert!(others(&bare, &with) > 800, "{} pixels", others(&bare, &with));

        // From far away a cableway is only its line.
        town.map.camera.zoom = 11.;
        let line = state(&mut town);
        assert!(line["beams"] == 0 && line["ropes"].as_u64() > Some(0), "{line}");
        // None is on the flat map.
        town.map.touch.set_tilt(None);
        town.map.camera.pitch = 0.;
        assert_eq!(state(&mut town)["triangles"], 0);
    }

    /// Of the host's line for a lift and the ropes in the air one is seen: from afar the line, from near the ropes.
    #[test]
    fn the_ropes_take_the_place_of_the_line_of_a_lift() {
        let all = all();
        let rope = &all.iter().find(|c| c.kind == cable::Kind::Chair && c.rope.stays.len() > 8).unwrap().rope;
        let mast = &rope.stays[2];
        let Some(mut town) = Town::over(rope.frame.mercator(mast.p), mast.foot as u32, STYLE, |_| None) else { return };
        let ends =
            |up: f64| rope.stays.iter().map(|s| rope.frame.degrees(s.p + DVec2::Y * up).to_array()).collect::<Vec<_>>();
        let lifts = |town: &mut Town, line: Vec<[f64; 2]>, lift: Option<&str>| {
            let mut shape = serde_json::json!({ "lines": [line], "stroke": [1, 0, 0, 1], "width": 6 });
            lift.map(|l| shape["lift"] = l.into());
            assert!(town.map.update("shapes.ski", &serde_json::json!([shape]).to_string()));
            town.rest()
        };
        town.map.camera.zoom = 16.;
        let red = |p: &[u8]| p.chunks(4).filter(|c| c[0] > 200 && c[1] < 120).count();
        let with = town.told(ON);
        assert!(red(&lifts(&mut town, ends(0.), None)) > 300, "a line that nobody called a lift");
        assert_eq!(others(&lifts(&mut town, ends(0.), Some("open")), &with), 0);
        // (a closed one is paler, and only its ropes)
        let closed = lifts(&mut town, ends(0.), Some("closed"));
        let dark = |p: &[u8]| p.chunks(4).filter(|c| c[0] < 150).count();
        assert!((1..4000).contains(&others(&closed, &with)) && dark(&closed) < dark(&with), "{}", dark(&closed));
        // Where no ropes are known the line stays.
        assert!(red(&lifts(&mut town, ends(60.), Some("open"))) > 100);

        // From afar, and on the flat map, it is the line.
        town.map.camera.zoom = 13.4;
        let far = lifts(&mut town, ends(0.), Some("open"));
        let state: Value = serde_json::from_str(&town.map.hit("scenery.cableways", DVec2::ZERO).unwrap()).unwrap();
        assert!(red(&far) > 100, "{}", red(&far));
        assert!(state["masts"].as_u64() > Some(8), "{state}");
        town.map.camera.zoom = 17.;
        town.map.touch.set_tilt(None);
        town.map.camera.pitch = 0.;
        assert!(red(&town.rest()) > 300);
    }

    #[test]
    fn ranges_side_by_side_are_one() {
        let mut all = vec![];
        for r in [0..3, 3..5, 5..5, 7..9, 100..101] {
            add(&mut all, r, |a, b| b - a <= 2);
        }
        assert_eq!(all, [0..9, 100..101]);
    }
}
