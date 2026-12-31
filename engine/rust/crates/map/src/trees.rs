//! swisstopo's trees on the land: which squares of them are wanted, how finely each is drawn, and where every tree stands. The
//! files are read, and the trees shaped, in crates/scenery. Near and middle distance only: further out the woods are in the
//! ground's picture. A tree grows out of the ground as one comes nearer, each at a distance of its own, so none ever appears.
use crate::build::What;
use crate::camera::{lon_lat, TileId};
use crate::layers::Layer;
use crate::photo::filled;
use crate::scenery::{holds, Told};
use crate::world::{Kind, Many, Pass, Program, Solid, Stage, When, World};
use glam::DVec2;
use kante_scenery::metre;
use kante_scenery::tree::{self, Square, Stand, Tree};
use kante_scenery::tree_shape::{Point, FINENESSES};
use kante_works::Rect;
use rustc_hash::FxHashMap;

/// The day the scan's tiles were made.
const DAY: u32 = 20250728;
/// The map whose houses and roads they keep clear of, and the zoom of its tiles.
const MAP: &str = "https://vectortiles.geo.admin.ch/tiles/ch.swisstopo.base.vt/v1.0.0/{z}/{x}/{y}.pbf";
const MAP_ZOOM: u8 = 14;
/// Of the pictures from the air that say what colour each has.
const PHOTO_ZOOM: u8 = 16;
/// Metres from the eye within which there are trees.
const REACH: f64 = 2400.;
/// Metres from the eye up to which a square's trees have each fineness; beyond, each is a lid.
const FINE: [f64; 3] = [150., 320., 1000.];
const LID: u16 = 12;
/// Sides of the shade at a foot.
const SHADE: u16 = 8;
/// The least and the most of these distances, as a share, by how many trees there are in sight.
const SHARES: [f64; 2] = [0.35, 2.];
/// Triangles where the device can draw all that there is.
const TRIANGLES: f64 = 150_000.;
/// Squares on their way at a time, and how many are kept.
const FETCHED: usize = 6;
const KEPT: usize = 260;
/// Seconds they take to grow.
const GROWS: f64 = 0.5;
/// Metres the land under a square may be below or above what its trees say, and the highest tree.
const ROUND: [f64; 2] = [40., 100.];

const CORNER: [wgpu::VertexAttribute; 1] = wgpu::vertex_attr_array![0 => Uint16x2];
const EACH: [wgpu::VertexAttribute; 5] =
    wgpu::vertex_attr_array![1 => Sint16x2, 2 => Uint16x2, 3 => Uint8x4, 4 => Unorm8x4, 5 => Snorm8x4];

struct Grove {
    trees: Vec<Tree>,
    /// The middle of its square, metres from there to its edges, and between which heights its trees are.
    place: DVec2,
    half: DVec2,
    span: [f64; 2],
    /// On which pieces of the land, clear of which openings, and whether of the cabins that go over it.
    stands: Option<([Option<TileId>; 4], u32, bool)>,
    /// As the chip has them, once they stand.
    many: Option<Many>,
    since: f64,
    used: u64,
}
struct Seen {
    square: Square,
    away: f64,
    at: u32,
}
struct Shown {
    square: Square,
    at: u32,
    count: u32,
    /// Of `FINE`, or the lid.
    fine: usize,
}
/// A fineness on the chip: its triangles, and those of the shade.
struct Forms {
    near: Program,
    far: Program,
    shade: Program,
    solids: Vec<Solid>,
    shades: Solid,
}

#[derive(Default)]
pub struct Trees {
    told: Told,
    version: u32,
    open: Vec<Vec<DVec2>>,
    /// Those of the map with pictures from the air have colours of their own. `None`: no tree is there.
    groves: FxHashMap<(bool, Square), Option<Grove>>,
    has_photos: bool,
    shown: Vec<Shown>,
    forms: Option<Forms>,
    /// Less while there are many in sight: first they are coarser from nearer on, then they are seen from less far.
    sharp: Option<[f64; 2]>,
    triangles: usize,
    waits: usize,
    frame: u64,
}

fn tile(zoom: u8, [x, y]: [u32; 2]) -> TileId {
    TileId { z: zoom, x, y }
}
/// What a square is made of: the scan's file, then the map's tiles, then the pictures from the air.
fn files(square: Square, photos: Option<&str>) -> Vec<String> {
    let map = square.tiles(MAP_ZOOM).into_iter().map(|t| filled(MAP, tile(MAP_ZOOM, t)));
    let photos = photos
        .into_iter()
        .flat_map(|address| square.tiles(PHOTO_ZOOM).into_iter().map(move |t| filled(address, tile(PHOTO_ZOOM, t))));
    [square.address(DAY)].into_iter().chain(map).chain(photos).collect()
}
fn id(square: Square, has_photos: bool) -> TileId {
    TileId { z: has_photos.into(), x: square.x, y: square.y }
}

/// The trees of a square, beside its houses; it runs where the tiles are built.
pub fn read(id: TileId, files: &[Option<Vec<u8>>]) -> Option<Vec<u8>> {
    let square = Square { x: id.x, y: id.y };
    let (file, rest) = files.split_first()?;
    let map = square.tiles(MAP_ZOOM);
    let (tiles, photos) = rest.split_at_checked(map.len())?;
    let tiles: Vec<_> = map.into_iter().zip(tiles).filter_map(|(t, f)| Some((t, f.as_deref()?))).collect();
    let photos: Vec<_> = (square.tiles(PHOTO_ZOOM).into_iter().zip(photos))
        .filter_map(|(t, f)| Some((t, crate::photo::decode(f.as_deref()?)?)))
        .collect();
    Some(bytemuck::cast_slice(&tree::grove(file.as_deref()?, square, &tiles, (PHOTO_ZOOM, &photos))).to_vec())
}

impl Grove {
    fn new(square: Square, bytes: &[u8]) -> Option<Self> {
        // (bytes of the browser's worker need not lie on a whole number)
        let trees: Vec<Tree> =
            bytes.as_chunks::<{ size_of::<Tree>() }>().0.iter().map(|b| bytemuck::pod_read_unaligned(b)).collect();
        let heights = || trees.iter().map(|t| f64::from(t.ground));
        let span = [heights().min_by(f64::total_cmp)?, heights().max_by(f64::total_cmp)?];
        let ([low, high], place) = (square.ends(), (square.ends()[0] + square.ends()[1]) / 2.);
        let half = (high - low) / 2. / metre(place.y);
        Some(Self { trees, place, half, span, stands: None, many: None, since: 0., used: 0 })
    }
    /// All of its square on Mercator's.
    fn part(&self) -> Rect {
        let half = self.half * metre(self.place.y);
        Rect { low: self.place - half, high: self.place + half }
    }
    /// Puts every tree on the ground as it is known now; where it is not, on the scan's.
    fn stand(&self, world: &World, open: &[Vec<DVec2>]) -> Vec<Stand> {
        const STEP: f64 = 6.;
        let metre = metre(self.place.y);
        let lanes = world.eye.lanes(&self.part());
        let mut out = Vec::with_capacity(self.trees.len());
        for t in &self.trees {
            let p = self.place + DVec2::new(t.at[0].into(), -f64::from(t.at[1])) * metre;
            let ground = world.eye.ground(p).unwrap_or(t.ground.into());
            let beside = [DVec2::X, DVec2::NEG_Y].map(|way| world.eye.ground(p + way * STEP * metre));
            let up = beside.map(|g| g.map_or(0., |g| (g - ground) / STEP));
            if !holds(open.iter().map(Vec::as_slice), p) {
                let most = lanes.as_ref().and_then(|l| l.highest(p, t.broad.into()));
                out.extend(tree::stand(t, ground, up, most));
            }
        }
        out
    }
}

fn fineness(away: f64, sharp: f64) -> usize {
    FINE.iter().position(|f| away < f * sharp).unwrap_or(FINE.len())
}
/// How many of a square's trees there can be at a distance: they are sorted by how far each is seen.
fn count(all: u32, away: f64, reach: f64) -> u32 {
    if away >= reach {
        return 0;
    }
    ((f64::from(all) * ((1. - away / reach) / 0.7 + 0.02).min(1.)) as u32 + 1).min(all)
}

/// How finely and how far trees can be seen where there is room for so many triangles, of squares with so many trees so far away.
/// - `costs`: triangles of a tree of each fineness
fn fit(seen: &[(u32, f64)], costs: [usize; 4], most: f64) -> [f64; 2] {
    let cost = |[sharp, reach]: [f64; 2]| {
        let of = |&(all, away): &(u32, f64)| count(all, away, REACH * reach) as usize * costs[fineness(away, sharp)];
        seen.iter().map(of).sum::<usize>() as f64
    };
    let best = |[low, high]: [f64; 2], with: &dyn Fn(f64) -> [f64; 2]| {
        if cost(with(high)) <= most {
            return high;
        }
        (0..7).fold([low, high], |[low, high], _| {
            let m = (low + high) / 2.;
            if cost(with(m)) > most {
                [low, m]
            } else {
                [m, high]
            }
        })[0]
    };
    let sharp = best(SHARES, &|v| [v, 1.]);
    let reach = if sharp > SHARES[0] * 1.02 { 1. } else { best([0.2, 1.], &|v| [sharp, v]) };
    [sharp, reach]
}

impl Forms {
    fn new(stage: &Stage) -> Self {
        let corner = || wgpu::VertexBufferLayout {
            array_stride: 4,
            step_mode: wgpu::VertexStepMode::Vertex,
            attributes: &CORNER,
        };
        let program = |vertex, colour, distance, when| {
            let kind = Kind {
                name: "trees",
                shader: wgpu::include_wgsl!("trees.wgsl"),
                entries: [vertex, colour, distance],
                corner: corner(),
                when,
                has_image: false,
            };
            let each = wgpu::VertexBufferLayout {
                array_stride: size_of::<Stand>() as u64,
                step_mode: wgpu::VertexStepMode::Instance,
                attributes: &EACH,
            };
            stage.program_of_many(kind, each)
        };
        let solid = |points: u16, mut triangles: Vec<u16>, values: &[u32]| {
            let corners: Vec<[u16; 2]> = (0..points).map(|i| [i, 0]).collect();
            let count = triangles.len() as u32;
            triangles.resize(triangles.len().next_multiple_of(2), 0);
            stage.solid(
                bytemuck::cast_slice(&corners),
                bytemuck::cast_slice(&triangles),
                count,
                bytemuck::cast_slice(values),
            )
        };
        // (the shader has room for as many as a block of values may have)
        let block = |points: &[Point]| {
            let two = |a: f32, b: f32| {
                let [a, b] = [a, b].map(|v| u32::from((v.clamp(-1., 1.) * 32767.).round() as i16 as u16));
                a | b << 16
            };
            let mut out = Vec::with_capacity(4096);
            for Point { at, up, is_trunk } in points {
                let trunk = f32::from(u8::from(*is_trunk));
                out.extend([two(at.x / 2., at.y / 2.), two(at.z / 2., trunk), two(up.x, up.y), two(up.z, 0.)]);
            }
            out.resize(4096, 0);
            out
        };
        let fan = |sides: u16| {
            solid(sides + 1, (0..sides).flat_map(|s| [0, s + 1, (s + 1) % sides + 1]).collect(), &[0; 4096])
        };
        let mut solids: Vec<_> = (FINENESSES.iter().map(|f| f.mesh()))
            .map(|m| solid(m.each as u16, m.triangles, &block(&m.points)))
            .collect();
        solids.push(fan(LID));
        Self {
            near: program("treeVertex", "treeFragment", "treeDistance", When::Solid),
            far: program("treeFarVertex", "treeFragment", "treeDistance", When::Solid),
            shade: program("treeShadeVertex", "treeShadeFragment", "treeShadeFragment", When::Over),
            solids,
            shades: fan(SHADE),
        }
    }
}

impl Trees {
    /// The squares in sight, the nearest first, and which of them are missing.
    fn look(&mut self, world: &mut World) -> (Vec<Seen>, Vec<Square>) {
        let mut seen = vec![];
        let mut missing: Vec<(f64, Square)> = vec![];
        let camera = world.eye.camera;
        let plane = world.eye.ground(camera.middle).unwrap_or_default();
        let eye = camera.middle + camera.eye().truncate() / camera.world();
        let Some(here) = Square::of(lon_lat(eye)) else { return (seen, vec![]) };
        let [low, high] = here.ends();
        let size = (high - low) / metre(low.y);
        let [across, down] = [size.x, size.y].map(|s| (REACH / s).ceil() as i64);
        for (dy, dx) in (-down..=down).flat_map(|y| (-across..=across).map(move |x| (y, x))) {
            let Some(square) = Square::at([i64::from(here.x) + dx, i64::from(here.y) + dy]) else { continue };
            let known = match self.groves.get_mut(&(self.has_photos, square)) {
                Some(None) => continue,
                Some(Some(g)) => Some(g),
                None => None,
            };
            let (place, half) = known
                .as_ref()
                .map_or_else(|| ((square.ends()[0] + square.ends()[1]) / 2., size / 2.), |g| (g.place, g.half));
            // (where its trees do not stand yet it is as high as the land in its middle)
            let ground = world.eye.ground(place).unwrap_or(plane);
            let [bottom, top] = known.as_ref().map_or([ground; 2], |g| [g.span[0].min(ground), g.span[1].max(ground)]);
            let ends = [(-half).extend(bottom - ROUND[0]), half.extend(top + ROUND[1])];
            let from = world.eye.metres(place).inverse().transform_point3(camera.eye());
            let away = (from - from.clamp(ends[0], ends[1])).length();
            if away >= REACH || !world.eye.sees(place, ends) {
                continue;
            }
            let Some(g) = known else {
                missing.push((away, square));
                continue;
            };
            g.used = self.frame;
            if let Some(at) = world.stand(place, ends, world.rise, REACH) {
                seen.push(Seen { square, away, at });
            }
        }
        seen.sort_by(|a, b| a.away.total_cmp(&b.away));
        missing.sort_by(|a, b| a.0.total_cmp(&b.0));
        (seen, missing.into_iter().map(|(_, s)| s).collect())
    }

    /// Those not seen for the longest time go.
    fn forget(&mut self, most: usize) {
        if self.groves.len() <= most {
            return;
        }
        let used = |g: &Option<Grove>| g.as_ref().map_or(0, |g| g.used);
        let mut old: Vec<_> = self.groves.iter().map(|(k, g)| (used(g), *k)).filter(|(u, _)| *u < self.frame).collect();
        old.sort_by_key(|(used, _)| *used);
        old.truncate(self.groves.len() - most);
        old.iter().for_each(|(_, k)| drop(self.groves.remove(k)));
    }
}

impl Layer for Trees {
    fn update(&mut self, json: &str) -> bool {
        let Some(told) = Told::read(json) else { return false };
        if told.open != self.told.open {
            (self.open, self.version) = (told.rings(), self.version + 1);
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

    fn made(&mut self, what: What, id: TileId, file: Option<&[u8]>, _: &Stage, _: f64) {
        if what == What::Trees {
            let square = Square { x: id.x, y: id.y };
            self.groves.insert((id.z > 0, square), file.and_then(|f| Grove::new(square, f)));
        }
    }

    fn stand(&mut self, world: &mut World<'_>) -> bool {
        self.frame += 1;
        self.shown.clear();
        (self.triangles, self.waits) = (0, 0);
        if !self.told.wants(world) || self.told.lean {
            return false;
        }
        self.has_photos = world.photos.is_some();
        let (seen, missing) = self.look(world);
        let mut moves = false;
        // (one in a frame, that none waits for all of them)
        let mut has_stood = false;
        let mut there = vec![];
        for s in &seen {
            let Some(Some(g)) = self.groves.get_mut(&(self.has_photos, s.square)) else { continue };
            let metre = metre(g.place.y);
            let corners = [(-1., -1.), (1., -1.), (-1., 1.), (1., 1.)];
            let corners = corners.map(|(x, y)| world.eye.under(g.place + DVec2::new(x, y) * g.half * metre));
            let stands = Some((corners, self.version, world.eye.lanes(&g.part()).is_some()));
            let is_known = corners.iter().any(Option::is_some);
            moves |= is_known && has_stood && g.stands != stands;
            if is_known && !has_stood && g.stands != stands {
                let all = g.stand(world, &self.open);
                if g.many.is_none() {
                    g.since = world.now;
                }
                g.many = Some(world.stage.many(&all, g.many.take()));
                (g.stands, has_stood) = (stands, true);
            }
            there.push((g.many.as_ref().map_or(0, |m| m.count), s.away));
        }
        if !there.is_empty() && self.forms.is_none() {
            self.forms = Some(Forms::new(world.stage));
        }
        if let Some(forms) = &self.forms {
            let costs = std::array::from_fn(|i| {
                (forms.solids[i].count() + if i < FINE.len() { forms.shades.count() } else { 0 }) as usize / 3
            });
            let goal = fit(&there, costs, TRIANGLES * self.told.much.powi(2));
            // (over what there is room for at once; back only when it is worth it)
            let ease = |now: f64, goal: f64| match goal {
                g if g < now => g.max(now * 0.9),
                g if g > now * 1.05 || g == 1. || g == SHARES[1] => g.min(now * 1.02),
                _ => now,
            };
            let [sharp, reach] = self.sharp.map_or(goal, |[a, b]| [ease(a, goal[0]), ease(b, goal[1])]);
            moves |= self.sharp.replace([sharp, reach]) != Some([sharp, reach]);
            for (s, (all, _)) in seen.iter().zip(there) {
                let Some(Some(g)) = self.groves.get(&(self.has_photos, s.square)) else { continue };
                let count = count(all, s.away, REACH * reach);
                if count == 0 {
                    continue;
                }
                let t = if world.calm { 1. } else { ((world.now - g.since) / GROWS).clamp(0., 1.) };
                moves |= t < 1.;
                let fine = fineness(s.away, sharp);
                let each = FINENESSES.get(fine).map_or(0, |f| f.points());
                let own = [each as f64, t * t * (3. - 2. * t), 1. / (FINE[2] * sharp), REACH * reach];
                world.own(s.at, own.map(|v| v as f32));
                self.triangles += count as usize * costs[fine];
                self.shown.push(Shown { square: s.square, at: s.at, count, fine });
            }
        }
        self.waits = missing.len();
        let address = world.photos.map(|p| p.address.clone());
        for square in missing.into_iter().take(FETCHED) {
            world.make_of(What::Trees, id(square, self.has_photos), files(square, address.as_deref()));
        }
        self.forget(KEPT);
        moves
    }

    fn solid(&self, pass: &mut Pass<'_, '_>) {
        let Some(forms) = &self.forms else { return };
        for (is_far, program) in [(false, &forms.near), (true, &forms.far)] {
            pass.with(program);
            for s in self.shown.iter().filter(|s| (s.fine == FINE.len()) == is_far) {
                if let Some(Some(Grove { many: Some(many), .. })) = self.groves.get(&(self.has_photos, s.square)) {
                    pass.at(s.at);
                    pass.many(&forms.solids[s.fine], many, 0..s.count);
                }
            }
        }
    }
    fn over(&self, pass: &mut Pass<'_, '_>) {
        let Some(forms) = &self.forms else { return };
        pass.with(&forms.shade);
        for s in self.shown.iter().filter(|s| s.fine < FINE.len()) {
            if let Some(Some(Grove { many: Some(many), .. })) = self.groves.get(&(self.has_photos, s.square)) {
                pass.at(s.at);
                pass.many(&forms.shades, many, 0..s.count);
            }
        }
    }

    /// For measuring, `trees`: squares and trees drawn, squares in sight without their files yet, and triangles.
    fn tell(&self, part: &str) -> Option<String> {
        let trees: u32 = self.shown.iter().map(|s| s.count).sum();
        let state = serde_json::json!({
            "squares": self.shown.len(), "waits": self.waits, "trees": trees, "triangles": self.triangles,
            "sharp": self.sharp,
        });
        (part == "trees").then(|| state.to_string())
    }

    fn trim(&mut self) {
        self.forget(0);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::houses::tests::{others, Town, ON, STYLE};

    fn files(address: &str) -> Option<Vec<u8>> {
        match address {
            a if a.ends_with("/440/399.i3dm") => {
                Some(include_bytes!("../../../../../shared/fixtures/swisstopo-trees-10-440-399.i3dm").into())
            }
            a if a.ends_with("/14/8551/5789.pbf") => {
                Some(include_bytes!("../../../../../shared/fixtures/swisstopo-vt-14-8551-5789.pbf").into())
            }
            _ => None,
        }
    }
    #[test]
    fn trees_stand_on_the_tilted_map_near_and_far() {
        let square = Square { x: 440, y: 399 }.ends();
        let Some(mut town) = Town::over((square[0] + square[1]) / 2., 500, STYLE, files) else { return };
        let state = |town: &mut Town| {
            town.rest();
            serde_json::from_str::<serde_json::Value>(&town.map.hit("scenery.trees", DVec2::ZERO).unwrap()).unwrap()
        };
        town.map.camera.zoom = 16.8;
        let bare = town.rest();
        assert!(town.asked.iter().all(|a| !a.contains("vegetation")), "nobody wanted trees");
        let with = town.told(ON);
        let s = state(&mut town);
        assert!(s["squares"] == 1 && s["waits"] == 0 && s["trees"] == 181, "{s}");
        assert!(others(&bare, &with) > 1000, "{} pixels", others(&bare, &with));

        // Another style needs none of the files again; a dark one has other trees, and an opening none.
        town.asked.clear();
        town.map.set_style(&STYLE.replace("f8f8f8", "101010")).unwrap();
        assert!(others(&town.rest(), &with) > 60_000);
        assert!(town.asked.iter().all(|a| !a.contains("vegetation")), "{:?}", town.asked);
        town.map.set_style(STYLE).unwrap();
        let [w, n, e, s] = [square[0].x - 1e-5, square[0].y - 1e-5, square[1].x + 1e-5, square[1].y + 1e-5];
        let ring = [(w, n), (e, n), (e, s), (w, s)].map(|(x, y)| lon_lat(DVec2::new(x, y)));
        let open = town.told(&serde_json::json!({ "houses": true, "open": [ring] }).to_string());
        assert_eq!(others(&open, &bare), 0);

        // From far away each is a lid, and nothing of it is left once the last is out of reach.
        town.told(ON);
        let near = state(&mut town)["triangles"].as_u64();
        town.map.camera.zoom = 14.8;
        let far = state(&mut town)["triangles"].as_u64();
        assert!(far < near && far > Some(0), "{far:?} {near:?}");
    }

    #[test]
    fn many_trees_are_coarser_and_then_seen_from_less_far() {
        let costs = [212, 114, 74, 12];
        let few = vec![(500, 100.); 4];
        assert_eq!(fit(&few, costs, 1e6), [2., 1.]);
        let near = vec![(800, 200.); 6];
        let [sharp, reach] = fit(&near, costs, 4e5);
        assert!((0.36..2.).contains(&sharp) && reach == 1., "{sharp} {reach}");
        let wood: Vec<_> = (0..200).map(|i| (1500, f64::from(i) * 12.)).collect();
        let [sharp, reach] = fit(&wood, costs, 150_000.);
        assert!(sharp < 0.36 && (0.2..1.).contains(&reach), "{sharp} {reach}");
        let left: usize =
            wood.iter().map(|w| count(w.0, w.1, REACH * reach) as usize * costs[fineness(w.1, sharp)]).sum();
        assert!(left <= 150_000 || reach < 0.21, "{left}");
    }
}
