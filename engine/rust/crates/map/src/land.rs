//! The shape of the land under the tilted map: heights from open elevation tiles, the meshes the ground is laid over, and
//! how high a place is for whatever stands on it (`Eye`). Flat, the map has none of it.
use crate::camera::{lon_lat, Camera, TileId};
use crate::ways::Ways;
use glam::{DMat4, DVec2, DVec3, DVec4};
use rustc_hash::FxHashMap;

/// Mapterhorn's tiles: in Switzerland swisstopo's swissALTI3D. Terrarium: metres in red, green and blue.
const ADDRESS: &str = "https://tiles.mapterhorn.com/{z}/{x}/{y}.webp";
pub(crate) const DEEPEST: u8 = 13;
pub const SIDE: usize = 512;
/// Metres round the earth.
pub(crate) const ROUND: f64 = 40_075_016.686;
/// Squares of a mesh on each side; and of one that has holes in it, whose land has to meet the finer one that lies in them
/// (src/dug.rs).
const GRIDS: [usize; 2] = [32, 64];
/// How far a mesh hangs down at its edges, as a share of its side: it closes the gaps to a coarser neighbour.
const SKIRT: f64 = 0.03;
/// Metres the land may stand over the way to the eye before it hides something.
const OVER: f64 = 6.;

/// The heights of a tile, metres, and between which they lie.
pub struct Heights {
    metres: Vec<f32>,
    pub span: [f32; 2],
    /// The frame it was last wanted in.
    pub used: u64,
    pub slopes: wgpu::BindGroup,
}

pub fn address(t: TileId) -> String {
    ADDRESS.replace("{z}", &t.z.to_string()).replace("{x}", &t.x.to_string()).replace("{y}", &t.y.to_string())
}

/// The elevation tile a piece of the ground has its heights from: one level coarser than the ground's own is as fine as
/// its mesh.
pub fn of(cell: TileId) -> TileId {
    cell.up_to(DEEPEST.min(cell.z.saturating_sub(1)))
}

/// A file as metres; it runs where the tiles are built.
pub fn metres(file: &[u8]) -> Option<Vec<f32>> {
    let mut d = image_webp::WebPDecoder::new(std::io::Cursor::new(file)).ok()?;
    if d.dimensions() != (SIDE as u32, SIDE as u32) {
        return None;
    }
    let wide = if d.has_alpha() { 4 } else { 3 };
    let mut pixels = vec![0; d.output_buffer_size()?];
    d.read_image(&mut pixels).ok()?;
    let metres = |p: &[u8]| f32::from(p[0]) * 256. + f32::from(p[1]) + f32::from(p[2]) / 256. - 32768.;
    Some(pixels.chunks_exact(wide).map(metres).collect())
}
/// The same with four bytes each, and after them its `slopes`.
pub fn decode(file: &[u8], id: TileId) -> Option<Vec<u8>> {
    let all = metres(file)?;
    let mut out: Vec<u8> = all.iter().flat_map(|m| m.to_le_bytes()).collect();
    out.extend(slopes(&all, id));
    Some(out)
}

/// What `decode` made, as heights and as a picture.
pub fn parts(bytes: &[u8]) -> Option<(Vec<f32>, &[u8])> {
    let (metres, slopes) = bytes.split_at_checked(SIDE * SIDE * 4)?;
    let metres = metres.as_chunks::<4>().0.iter().map(|b| f32::from_le_bytes(*b)).collect();
    (slopes.len() == SIDE * SIDE * 4).then_some((metres, slopes))
}

/// How steep it is at each pixel, east and south, in a picture: -4…4 metres a metre in the first two colours. Coarse
/// heights are smoother than the land, so from further out it counts as steeper (as in MapLibre).
fn slopes(metres: &[f32], id: TileId) -> Vec<u8> {
    let (low, side) = id.square();
    let lat = lon_lat(low + side / 2.)[1].to_radians();
    let smooth = (0.3 * (15. - f64::from(id.z)).max(0.)).exp2();
    let pixel = (side * ROUND * lat.cos() / SIDE as f64 / smooth) as f32;
    let at = |x: usize, y: usize| metres[y.min(SIDE - 1) * SIDE + x.min(SIDE - 1)];
    let mut out = Vec::with_capacity(SIDE * SIDE * 4);
    for y in 0..SIDE {
        for x in 0..SIDE {
            let (l, t) = (x.saturating_sub(1), y.saturating_sub(1));
            let wide = |a: usize, b: usize| ((b + 1).min(SIDE - 1) - a) as f32 * pixel;
            let east = (at(x + 1, y) - at(l, y)) / wide(l, x);
            let south = (at(x, y + 1) - at(x, t)) / wide(t, y);
            let byte = |v: f32| ((v / 8. + 0.5) * 255.).round().clamp(0., 255.) as u8;
            out.extend([byte(east), byte(south), 0, 255]);
        }
    }
    out
}

impl Heights {
    pub fn new(metres: Vec<f32>, slopes: wgpu::BindGroup, used: u64) -> Self {
        let span = metres.iter().fold([f32::MAX, f32::MIN], |[a, b], v| [a.min(*v), b.max(*v)]);
        Self { metres, span, slopes, used }
    }
    fn at(&self, at: DVec2) -> f64 {
        height(&self.metres, at)
    }
}
/// - `metres`: of a tile. `at`: 0…1 from its corner in the north-west
pub fn height(metres: &[f32], at: DVec2) -> f64 {
    let most = SIDE as f64 - 1.;
    // (a pixel's height is that of its middle)
    let p = (at * SIDE as f64 - 0.5).clamp(DVec2::ZERO, DVec2::splat(most));
    let (x, y) = (p.x as usize, p.y as usize);
    let (x1, y1) = ((x + 1).min(SIDE - 1), (y + 1).min(SIDE - 1));
    let (fx, fy) = (p.x.fract(), p.y.fract());
    let h = |x: usize, y: usize| f64::from(metres[y * SIDE + x]);
    (h(x, y) * (1. - fx) + h(x1, y) * fx) * (1. - fy) + (h(x, y1) * (1. - fx) + h(x1, y1) * fx) * fy
}

/// The elevation tile a place is in.
pub fn deepest(p: DVec2) -> TileId {
    TileId::at(p, DEEPEST)
}

#[derive(Default)]
pub struct Land {
    /// `None`: there is none, and there will be none.
    pub tiles: FxHashMap<TileId, Option<Heights>>,
    /// Metres above the sea of the plane the camera turns about.
    pub elevation: f64,
    /// How much more one sees than the camera's lens takes in; 0: no more.
    pub wider: f64,
    /// Between which heights the ground in sight lay in the last frame, metres above the sea.
    pub span: Option<[f64; 2]>,
    /// When the elevation last followed the ground.
    pub since: Option<f64>,
    /// What carries a way over the land, and through it.
    pub(crate) ways: Ways,
}

impl Land {
    fn tile(&self, t: TileId) -> Option<(TileId, &Heights)> {
        let mut at = Some(t);
        while let Some(t) = at {
            if let Some(Some(h)) = self.tiles.get(&t) {
                return Some((t, h));
            }
            at = t.parent();
        }
        None
    }
    /// Metres above the sea; `None`: not known yet.
    pub fn height(&self, p: DVec2) -> Option<f64> {
        let (t, h) = self.tile(deepest(p))?;
        let (low, side) = t.square();
        Some(h.at((p - low) / side))
    }
    /// The tile a cell's heights are from now, and its slopes.
    pub fn under(&self, cell: TileId) -> Option<(TileId, &Heights)> {
        self.tile(of(cell))
    }
    /// The corners of a cell's mesh: 0…1 across and down it, and metres above the sea; with a skirt round it.
    pub fn mesh(&self, cell: TileId, is_fine: bool) -> Vec<[f32; 3]> {
        let grid = GRIDS[usize::from(is_fine)];
        let under = self.under(cell);
        let (corner, side) = cell.square();
        let down = side * ROUND * SKIRT;
        let last = grid + 2;
        let mut out = Vec::with_capacity((last + 1) * (last + 1));
        for j in 0..=last {
            for i in 0..=last {
                let share = |i: usize| (i.clamp(1, grid + 1) - 1) as f64 / grid as f64;
                let at = DVec2::new(share(i), share(j));
                let height = under.map_or(self.elevation, |(t, h)| {
                    let (low, wide) = t.square();
                    h.at((corner + at * side - low) / wide)
                });
                let hangs = i == 0 || j == 0 || i == last || j == last;
                out.push([at.x as f32, at.y as f32, (height - if hangs { down } else { 0. }) as f32]);
            }
        }
        out
    }
    /// The triangles of every mesh.
    pub fn triangles(is_fine: bool) -> Vec<u16> {
        let wide = GRIDS[usize::from(is_fine)] + 3;
        let mut out = Vec::with_capacity((wide - 1) * (wide - 1) * 6);
        for j in 0..wide - 1 {
            for i in 0..wide - 1 {
                let [a, b, c, d] = [(i, j), (i + 1, j), (i, j + 1), (i + 1, j + 1)].map(|(i, j)| (j * wide + i) as u16);
                out.extend([a, b, c, b, d, c]);
            }
        }
        out
    }
}

/// What the map is looked at with in a frame: where a place is on the screen, on the land as it is drawn.
#[derive(Clone, Copy)]
pub struct Eye<'a> {
    pub camera: &'a Camera,
    clip: DMat4,
    land: Option<&'a Land>,
    /// Points of the world a metre is.
    metre: f64,
}

impl<'a> Eye<'a> {
    pub fn new(camera: &'a Camera, land: Option<&'a Land>) -> Self {
        let metre = camera.world() / (ROUND * lon_lat(camera.middle)[1].to_radians().cos());
        let wider = land.map_or(0., |l| l.wider);
        let lens = if wider > 0. { DMat4::from_scale(DVec3::new(1. / wider, 1. / wider, 1.)) } else { DMat4::IDENTITY };
        Self { camera, clip: lens * camera.clip(), land, metre }
    }
    /// Whether the ground has heights: what is long has to follow them.
    pub fn has_land(&self) -> bool {
        self.land.is_some()
    }
    /// Metres above the plane of the map's middle; 0 on the flat map.
    pub fn height(&self, p: DVec2) -> f64 {
        self.land.map_or(0., |l| l.height(p).map_or(0., |h| h - l.elevation))
    }
    /// The same; `None`: not known yet, or the map is flat.
    pub fn known(&self, p: DVec2) -> Option<f64> {
        self.land.and_then(|l| l.height(p).map(|h| h - l.elevation))
    }
    /// Metres the camera has to go up to stand over the ground it is above, where its plane lies at a height.
    pub fn lift(&self, plane: f64) -> f64 {
        let eye = self.camera.eye();
        let below = self.land.and_then(|l| l.height(self.camera.middle + eye.truncate() / self.camera.world()));
        // (a tenth of its own height over the ground)
        below.map_or(0., |g| (g - plane - 0.9 * eye.z / self.metre).max(0.))
    }
    /// Points of the world round the middle.
    pub fn round(&self, p: DVec2) -> DVec3 {
        ((p - self.camera.middle) * self.camera.world()).extend(self.height(p) * self.metre)
    }
    /// Points of the screen, and how far away it is (1: as the middle). `None`: behind the eye.
    pub fn spot(&self, p: DVec2) -> Option<(DVec2, f64)> {
        self.over(p, 0.)
    }
    /// The same, so many points of the world over the ground.
    pub fn over(&self, p: DVec2, up: f64) -> Option<(DVec2, f64)> {
        self.camera.on_screen(&self.clip, self.round(p) + DVec3::Z * up)
    }
    /// The same of what is so many metres above the sea there.
    pub fn at(&self, p: DVec2, sea: f64) -> Option<(DVec2, f64)> {
        let at = (p - self.camera.middle) * self.camera.world();
        self.camera.on_screen(&self.clip, at.extend((sea - self.plane()) * self.metre))
    }
    /// The same of what is seen: `None` behind a hill too.
    pub fn see(&self, p: DVec2) -> Option<(DVec2, f64)> {
        let spot = self.spot(p)?;
        (!self.is_hidden(p)).then_some(spot)
    }
    /// The place under a point of the screen, on the land as it is drawn; over the horizon `None`.
    pub fn place(&self, at: DVec2) -> Option<DVec2> {
        let c = self.camera;
        let there = |p: DVec2| c.middle + p / c.world();
        let back = c.clip().inverse();
        let Some(land) = self.land else { return c.ground(&back, at, 0.).map(there) };
        let [low, high] = land.span.unwrap_or([land.elevation; 2]).map(|h| (h - land.elevation) * self.metre);
        // Down the line of sight, from where the highest hill could be to the lowest valley: the first ground is what is seen.
        let (from, to) = (c.ground(&back, at, high + 1.), c.ground(&back, at, low - 1.));
        let (Some(from), Some(to)) = (from, to) else { return c.ground(&back, at, 0.).map(there) };
        let on = |t: f64| (from.lerp(to, t), high + 1. + (low - high - 2.) * t);
        let is_under = |t: f64| {
            let (p, up) = on(t);
            self.height(there(p)) * self.metre >= up
        };
        const STEPS: u32 = 48;
        let first = (1..=STEPS).map(|i| f64::from(i) / f64::from(STEPS)).find(|t| is_under(*t)).unwrap_or(1.);
        let (mut over, mut under) = (first - 1. / f64::from(STEPS), first);
        for _ in 0..12 {
            let t = (over + under) / 2.;
            if is_under(t) {
                under = t
            } else {
                over = t
            }
        }
        Some(there(on(under).0))
    }
    /// Whether a hill lies before it.
    pub fn is_hidden(&self, p: DVec2) -> bool {
        let Some(land) = self.land.filter(|l| !l.tiles.is_empty()) else { return false };
        let (from, eye) = (self.round(p), self.camera.eye());
        let world = self.camera.world();
        let highest = land.span.map_or(f64::MAX, |s| (s[1] - land.elevation) * self.metre);
        // (short steps near by, where a small hill hides much)
        let mut t = 0.004;
        while t < 0.9 {
            let at = from.lerp(eye, t);
            if at.z > highest {
                return false;
            }
            if self.height(self.camera.middle + at.truncate() / world) * self.metre > at.z + OVER * self.metre {
                return true;
            }
            t *= 1.35;
        }
        false
    }

    /// From metres east and north of a place, and above the sea, to points of the world round the middle (`Camera::clip`).
    pub fn metres(&self, place: DVec2) -> DMat4 {
        let c = self.camera;
        let flat = c.world() / (ROUND * lon_lat(place)[1].to_radians().cos());
        let down = self.land.map_or(0., |l| l.elevation) * self.metre;
        DMat4::from_translation(((place - c.middle) * c.world()).extend(-down))
            * DMat4::from_scale(DVec3::new(flat, -flat, self.metre))
    }
    /// The same to the clip space.
    pub fn clip(&self, place: DVec2) -> DMat4 {
        self.clip * self.metres(place)
    }
    /// Points a metre of a place is on the screen, times how far away that is (the fourth number in the clip space).
    pub fn pixels(&self, place: DVec2) -> f64 {
        self.camera.world() / (ROUND * lon_lat(place)[1].to_radians().cos()) * self.camera.far()
    }
    /// Metres above the sea of what heights are told from (`height`).
    pub fn plane(&self) -> f64 {
        self.land.map_or(0., |l| l.elevation)
    }
    /// Whether any of a box can be seen, a hill or not: from `low` to `high`, metres round `place` and above the sea.
    pub fn sees(&self, place: DVec2, ends: [DVec3; 2]) -> bool {
        let to = self.clip(place);
        let corners: [DVec4; 8] =
            std::array::from_fn(|i| to * DVec4::new(ends[i & 1].x, ends[i >> 1 & 1].y, ends[i >> 2].z, 1.));
        // (all of it on the far side of one edge of the picture)
        !(corners.iter().all(|c| c.x < -c.w)
            || corners.iter().all(|c| c.x > c.w)
            || corners.iter().all(|c| c.y < -c.w)
            || corners.iter().all(|c| c.y > c.w)
            || corners.iter().all(|c| c.z < 0.))
    }
    /// The line of sight through a point of the screen, points of the world round the middle: from the nearest there can be
    /// to beyond all that stands on the map.
    pub fn ray(&self, at: DVec2) -> [DVec3; 2] {
        let c = self.camera;
        let at = DVec2::new(at.x / c.size.x * 2. - 1., 1. - at.y / c.size.y * 2.);
        let back = self.clip.inverse();
        [0., 0.9999].map(|depth| back.project_point3(at.extend(depth)))
    }
    /// Metres above the sea; `None`: not known yet.
    pub fn ground(&self, p: DVec2) -> Option<f64> {
        self.land.and_then(|l| l.height(p))
    }
    pub(crate) fn ways(&self) -> Option<&'a Ways> {
        self.land.map(|l| &l.ways)
    }
    /// The tile that is from: another one, and what stands there has to stand anew.
    pub fn under(&self, p: DVec2) -> Option<TileId> {
        self.land.and_then(|l| Some(l.tile(deepest(p))?.0))
    }

    /// The cells of the ground in sight.
    pub fn cells(&self, deepest: u8) -> Vec<TileId> {
        let span = self.land.and_then(|l| l.span.map(|s| s.map(|h| (h - l.elevation) * self.metre)));
        self.camera.tiles_between(deepest, span.unwrap_or_default())
    }
}

/// How the relief is shaded (MapLibre's hillshade): how much at a zoom, and shadow, light and steep ground.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Shade {
    much: f64,
    pub colours: [[f32; 4]; 3],
}
impl Shade {
    pub fn of(dark: bool) -> Self {
        let grey = |v: [u8; 3]| [f32::from(v[0]) / 255., f32::from(v[1]) / 255., f32::from(v[2]) / 255., 1.];
        let (much, colours) = match dark {
            false => (0.3, [[0x5b, 0x5f, 0x61], [0xff; 3], [0x6e, 0x72, 0x74]]),
            true => (0.42, [[0; 3], [0x77, 0x79, 0x7b], [0x0a; 3]]),
        };
        Self { much, colours: colours.map(grey) }
    }
    /// Near by it steps back: there a cutting or an underpass is a pit, which a strong relief makes a black smudge.
    pub fn at(&self, zoom: f64) -> f32 {
        let by = match zoom {
            z if z < 15. => 1. - 0.45 * ((z - 13.) / 2.).max(0.),
            z => 0.55 - 0.33 * ((z - 15.) / 1.5).min(1.),
        };
        (self.much * by) as f32
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::camera::mercator;

    #[test]
    fn heights_come_from_one_level_further_out_down_to_the_deepest_there_is() {
        let t = TileId { z: 17, x: 68_245, y: 46_100 };
        assert_eq!(of(t), TileId { z: 13, x: t.x >> 4, y: t.y >> 4 });
        assert_eq!(of(TileId { z: 12, x: 5, y: 7 }), TileId { z: 11, x: 2, y: 3 });
        assert_eq!(of(TileId { z: 0, x: 0, y: 0 }).z, 0);
    }

    #[test]
    fn a_mesh_hangs_down_at_its_edges_and_its_triangles_are_all_there() {
        let mesh = Land { elevation: 500., ..Default::default() }.mesh(TileId { z: 14, x: 8530, y: 5762 }, false);
        assert_eq!(mesh.len(), (GRIDS[0] + 3) * (GRIDS[0] + 3));
        assert!(mesh[0][2] < 440. && mesh[GRIDS[0] + 4] == [0., 0., 500.]);
        let all = Land::triangles(false);
        assert_eq!(all.len(), (GRIDS[0] + 2) * (GRIDS[0] + 2) * 6);
        assert_eq!(usize::from(*all.iter().max().unwrap()), mesh.len() - 1);
    }

    #[test]
    fn a_slope_is_as_steep_as_the_land() {
        // 1 m up for each pixel to the east.
        let id = TileId { z: 13, x: 4265, y: 2881 };
        let metres: Vec<f32> = (0..SIDE * SIDE).map(|i| (i % SIDE) as f32).collect();
        let pixels = slopes(&metres, id);
        let (low, side) = id.square();
        let pixel = side * ROUND * lon_lat(low + side / 2.)[1].to_radians().cos() / SIDE as f64;
        let read = |i: usize| (f64::from(pixels[i]) / 255. - 0.5) * 8.;
        let middle = (200 * SIDE + 300) * 4;
        assert!((read(middle) - 0.6f64.exp2() / pixel).abs() < 0.02 && read(middle + 1).abs() < 0.02);
    }

    #[test]
    fn a_flat_map_is_seen_as_the_camera_has_it() {
        let camera = Camera {
            middle: mercator(7.4474, 46.948),
            zoom: 14.,
            bearing: 20.,
            pitch: 50.,
            size: DVec2::new(390., 844.),
            covered: [0.; 4],
        };
        let eye = Eye::new(&camera, None);
        let p = mercator(7.45, 46.95);
        assert_eq!(eye.see(p), camera.see(&camera.clip(), p));
        assert!(!eye.has_land() && eye.height(p) == 0.);
    }

    #[test]
    fn a_place_on_a_slope_is_found_where_it_is_seen() {
        let camera = Camera {
            middle: mercator(7.4474, 46.948),
            zoom: 14.,
            bearing: 20.,
            pitch: 50.,
            size: DVec2::new(390., 844.),
            covered: [0.; 4],
        };
        let mut land = Land { elevation: 600., span: Some([0., 1300.]), ..Default::default() };
        let eye = Eye::new(&camera, Some(&land));
        // (no heights yet: as on the flat map)
        let at = DVec2::new(100., 300.);
        let flat = camera.place(at).unwrap();
        assert!(eye.spot(eye.place(at).unwrap()).unwrap().0.distance(at) < 0.5);
        assert!(eye.place(at).unwrap().distance(flat) * camera.world() < 1.);
        let _alone = crate::gpu::tests::alone();
        let Some(slopes) = crate::gpu::tests::gpu().map(|g| g.slopes(&vec![0; SIDE * SIDE * 4])) else { return };
        let side = f64::from(DEEPEST).exp2();
        let t = (camera.middle * side).as_uvec2();
        for (x, y) in [(-1, -1), (0, -1), (1, -1), (-1, 0), (0, 0), (1, 0), (-1, 1), (0, 1), (1, 1)] {
            let id = TileId { z: DEEPEST, x: t.x.wrapping_add_signed(x), y: t.y.wrapping_add_signed(y) };
            // (it goes up to the north, half a metre a metre)
            let metres = (0..SIDE * SIDE)
                .map(|i| 600. + ((0.5 - f64::from(y)) - ((i / SIDE) as f64 + 0.5) / SIDE as f64) as f32 * 1300.)
                .collect();
            land.tiles.insert(id, Some(Heights::new(metres, slopes.clone(), 0)));
        }
        land.span = Some([-1400., 2600.]);
        let eye = Eye::new(&camera, Some(&land));
        for at in [at, DVec2::new(300., 700.), DVec2::new(195., 422.)] {
            let p = eye.place(at).unwrap();
            assert!(eye.spot(p).unwrap().0.distance(at) < 0.5, "{at}");
        }
        assert!(eye.place(at).unwrap().distance(flat) * camera.world() > 5.);
    }

    #[test]
    fn the_relief_steps_back_near_by() {
        let s = Shade::of(false);
        assert!((s.at(12.) - 0.3).abs() < 1e-6 && (s.at(15.) - 0.165).abs() < 1e-6);
        assert!((s.at(19.) - 0.066).abs() < 1e-6);
    }
}
