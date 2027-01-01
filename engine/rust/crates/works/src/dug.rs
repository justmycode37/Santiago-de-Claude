//! What is dug into the ground of one square: tunnels' mouths, galleries, quays and retaining walls, with the land round them as
//! they need it (`ground`). All of it as triangles; each corner knows how high the map's own land is there, so that the whole can
//! rise out of that.
use crate::ground::{self, Ground};
use crate::shore::Shores;
use crate::tunnel::{self, mesh::Tunnels};
use crate::{packed, Frame, UP};
use glam::{DVec2, DVec3, IVec2, Vec3, Vec3Swizzles as _};
use rustc_hash::FxHashSet;
use serde::{Deserialize, Serialize};
use std::ops::Range;

/// The level of the squares.
pub const LEVEL: u32 = 16;
/// Metres round a square of what may change something in it, or stand in it.
pub const ROOM: f64 = 110.;

/// 24 bytes; shaders/dug.slang has the same.
#[repr(C)]
#[derive(Clone, Copy, Debug, Default, PartialEq, bytemuck::Pod, bytemuck::Zeroable)]
pub struct Vertex {
    /// In `step` metres, round the square's middle; and how high the map's land is there.
    pub at: [i16; 3],
    pub land: i16,
    /// Which way it looks.
    pub normal: [i8; 3],
    /// A `tunnel::Way`, or one of those below, and `INNER`.
    pub tone: u8,
    /// Of a tube's lining: which way its flat face looks. Whoever is behind that sees nothing of it: from above its crown would come
    /// through the land that lies thinly over it.
    pub face: [i8; 4],
    /// Centimetres to the right of the middle of the track or the road, and from there to the edge of what is painted.
    pub beside: i16,
    pub edge: u16,
    /// Decimetres above the floor; inside, how far in.
    pub high: i16,
    pub spare: i16,
}
pub const STONE: u8 = 8;
/// The slope round a tube that goes into it.
pub const EARTH: u8 = 9;
/// A tube's inside.
pub const LINING: u8 = 10;
/// A gallery's.
pub const ROOF: u8 = 11;
/// The land itself.
pub const LAND: u8 = 12;
/// Added to a tone: it is inside, and darker the further in.
pub const INNER: u8 = 16;

/// What needs nothing; what may have the ground's picture; and the first of both again for underpasses, which are small and only
/// drawn from near.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Layer {
    Solid,
    Laid,
    Small,
}
pub const LAYERS: usize = 3;

#[derive(Default, Serialize, Deserialize)]
pub struct Dug {
    /// Metres above the sea of the square's middle, and of a vertex's unit.
    pub base: f64,
    pub step: f64,
    #[serde(skip)]
    pub vertices: Vec<Vertex>,
    #[serde(skip)]
    pub indices: Vec<u32>,
    /// Where each layer is in the indices.
    pub runs: [Range<u32>; LAYERS],
    /// Metres round the square's middle, and above the sea: what it fills.
    pub low: Vec3,
    pub high: Vec3,
    /// Where the map's own land goes: triangles, metres round the square's middle.
    pub holes: Vec<Vec<[f32; 2]>>,
}

/// The heights of the map's land in a square and round it: so many to the east, from a corner in the north-west. Between them all is
/// even, as the map has it.
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Heights {
    /// On Mercator's square: the first, and from one to the next.
    pub at: DVec2,
    pub step: f64,
    pub across: usize,
    pub metres: Vec<f32>,
}
impl Heights {
    /// Those of a map whose land has so many in the whole world's width, each the height in its middle.
    pub fn new(square: [u32; 3], all: f64, land: impl Fn(DVec2) -> f64) -> Self {
        let mut out = Self::empty(crate::Rect::of(square).wider(4. / all), all);
        for (i, z) in out.metres.iter_mut().enumerate() {
            *z = land(out.at + DVec2::new((i % out.across) as f64, (i / out.across) as f64) * out.step) as f32;
        }
        out
    }
    /// The same of a part of Mercator's square, and only `near` something: in squares of so many heights to each side.
    pub fn near(
        rect: crate::Rect,
        all: f64,
        near: (i32, &FxHashSet<IVec2>),
        land: impl Fn(DVec2) -> Option<f64>,
    ) -> Self {
        let mut out = Self::empty(rect, all);
        let first = (out.at * all).floor().as_ivec2();
        let size = IVec2::new(out.across as i32, (out.metres.len() / out.across) as i32);
        for part in near.1 {
            let low = (*part * near.0 - first).max(IVec2::ZERO);
            let high = ((*part + 1) * near.0 - first).min(size);
            for (y, x) in (low.y..high.y).flat_map(|y| (low.x..high.x).map(move |x| (y, x))) {
                let p = out.at + DVec2::new(x.into(), y.into()) * out.step;
                out.metres[(y * size.x + x) as usize] = land(p).map_or(f32::NAN, |z| z as f32);
            }
        }
        out
    }
    fn empty(rect: crate::Rect, all: f64) -> Self {
        let (first, last) = ((rect.low * all).floor(), (rect.high * all).ceil());
        // (no bridge is that long, however damaged the file)
        let size = (last - first).max(DVec2::splat(2.)).min(DVec2::splat(4096.));
        let [across, down] = size.to_array().map(|n| n as usize);
        Self { at: (first + 0.5) / all, step: 1. / all, across, metres: vec![f32::NAN; across * down] }
    }
    /// The height at a place, if it is known.
    pub fn known(&self, m: DVec2) -> Option<f64> {
        Some(self.height(m)).filter(|z| z.is_finite())
    }
    pub fn height(&self, m: DVec2) -> f64 {
        let size = [self.across, self.metres.len() / self.across].map(|n| n - 1);
        let p = ((m - self.at) / self.step).clamp(DVec2::ZERO, DVec2::from(size.map(|n| n as f64)));
        let (x, y) = ((p.x as usize).min(size[0] - 1), (p.y as usize).min(size[1] - 1));
        let (fx, fy) = (p.x - x as f64, p.y - y as f64);
        let h = |x: usize, y: usize| f64::from(self.metres[y * self.across + x]);
        (h(x, y) * (1. - fx) + h(x + 1, y) * fx) * (1. - fy) + (h(x, y + 1) * (1. - fx) + h(x + 1, y + 1) * fx) * fy
    }
}

/// What is asked for: everything round a square (`ROOM`), and the land there.
#[derive(Serialize, Deserialize)]
pub struct Ask {
    pub square: [u32; 3],
    pub tunnels: tunnel::Index,
    pub shores: Shores,
    /// Where the land is no higher than so many metres above the sea: in a ring of longitudes and latitudes.
    pub lowered: Vec<(f64, Vec<DVec2>)>,
    pub land: Heights,
}

/// A corner before it is packed.
#[derive(Clone, Copy)]
pub struct Corner {
    pub p: DVec3,
    pub n: DVec3,
    pub tone: u8,
    pub high: f64,
    pub beside: f64,
    pub edge: f64,
    pub face: Option<DVec3>,
}
impl Corner {
    pub fn new(p: DVec3, n: DVec3, tone: u8, high: f64) -> Self {
        Self { p, n, tone, high, beside: 0., edge: 0., face: None }
    }
}
/// Puts triangles together.
pub struct Maker {
    pub frame: Frame,
    /// Of what is being built: from its own metres to the square's.
    origin: DVec3,
    scale: f64,
    corners: Vec<Corner>,
    pub layer: Layer,
    made: [Vec<u32>; LAYERS],
}
impl Maker {
    pub fn new(square: [u32; 3]) -> Self {
        let frame = Frame::of(square);
        Self { frame, origin: DVec3::ZERO, scale: 1., corners: vec![], layer: Layer::Solid, made: Default::default() }
    }
    /// What comes now is in metres round a place (longitude and latitude), and above that.
    pub fn stand(&mut self, place: DVec2, sea: f64) {
        self.origin = self.frame.metres(place).extend(sea);
        self.scale = Frame::new(place).metre / self.frame.metre;
    }
    pub fn stand_in_the_square(&mut self) {
        (self.origin, self.scale) = (DVec3::ZERO, 1.);
    }
    /// In the square's metres, and above the sea.
    pub fn placed(&self, p: DVec3) -> DVec3 {
        self.origin + (p.xy() * self.scale).extend(p.z)
    }
    pub fn put(&mut self, c: Corner) -> u32 {
        self.corners.push(Corner { p: self.placed(c.p), ..c });
        self.corners.len() as u32 - 1
    }
    pub fn triangle(&mut self, three: [Corner; 3]) {
        let three = three.map(|c| self.put(c));
        self.joined(&three);
    }
    /// Corners that are there: a triangle, or more round a face without a dent.
    pub fn joined(&mut self, all: &[u32]) {
        let to = &mut self.made[self.layer as usize];
        for w in all[1..].windows(2) {
            to.extend([all[0], w[0], w[1]]);
        }
    }
    pub fn add(&mut self, four: [Corner; 4]) {
        // (these are drawn with the ground's picture)
        let was = self.layer;
        if [EARTH, ROOF].contains(&four[0].tone) {
            self.layer = Layer::Laid;
        }
        let four = four.map(|c| self.put(c));
        self.joined(&four);
        self.layer = was;
    }
    /// A flat piece of wall, its corners round, as high over the floor as they are.
    pub fn quad(&mut self, p: [DVec3; 4], n: DVec3) {
        self.wall(p, n, p[0].z);
    }
    /// - `foot`: how high over the floor the first is
    pub fn wall(&mut self, p: [DVec3; 4], n: DVec3, foot: f64) {
        let low = p[0].z - foot;
        self.add(p.map(|p| Corner::new(p, n, STONE, p.z - low)));
    }

    fn pack(self, land: &Heights) -> Dug {
        let corners = self.corners;
        let all = || corners.iter().map(|c| c.p);
        let (Some(low), Some(high)) = (all().reduce(DVec3::min), all().reduce(DVec3::max)) else {
            return Dug::default();
        };
        let base = ((low.z + high.z) / 2.).round();
        let far = low.xy().abs().max(high.xy().abs()).max_element().max((high.z - low.z) / 2. + 30.);
        let step = (far / 32_000.).max(0.01);
        let small = |v: f64, by: f64| (v / by).round().clamp(-32_767., 32_767.) as i16;
        let byte = |v: f64| (v * 127.).round().clamp(-127., 127.) as i8;
        let vertices = corners.iter().map(|c| Vertex {
            at: [c.p.x, c.p.y, c.p.z - base].map(|v| small(v, step)),
            land: small(land.height(self.frame.mercator(c.p.xy())) - base, step),
            normal: c.n.to_array().map(byte),
            tone: c.tone,
            face: c.face.unwrap_or_default().extend(0.).to_array().map(byte),
            beside: small(c.beside, 0.01),
            edge: (c.edge * 100.).round().clamp(0., 65_535.) as u16,
            high: small(c.high, 0.1),
            spare: 0,
        });
        let (mut indices, mut runs) = (vec![], [const { 0..0 }; LAYERS]);
        for (run, some) in runs.iter_mut().zip(self.made) {
            let from = indices.len() as u32;
            indices.extend(some);
            *run = from..indices.len() as u32;
        }
        Dug {
            base,
            step,
            vertices: vertices.collect(),
            indices,
            runs,
            low: low.as_vec3(),
            high: high.as_vec3(),
            holes: vec![],
        }
    }
}

impl Dug {
    pub fn new(ask: &Ask) -> Self {
        let file = &ask.tunnels.file;
        let mut maker = Maker::new(ask.square);
        let ground = Ground::new(&maker.frame, ask);
        let half = 0.5 / maker.frame.metre * 0.5_f64.powi(ask.square[0] as i32);
        // (what stands in two squares is built in the one its middle is in; the land of both goes by it)
        let is_here = |frame: &Frame, p: DVec2| {
            let p = frame.metres(p);
            (-half..half).contains(&p.x) && (-half..half).contains(&p.y)
        };
        let frame = maker.frame;
        let mut t = Tunnels::new(file, &mut maker);
        for (i, f) in file.fronts.iter().enumerate().filter(|(_, f)| is_here(&frame, f.place())) {
            t.layer(if file.is_underpass(f) { Layer::Small } else { Layer::Solid });
            t.front(i);
        }
        t.layer(Layer::Solid);
        file.roofs.iter().filter(|r| is_here(&frame, r.place())).for_each(|r| t.roof(r));
        maker.stand_in_the_square();
        ground.quays(&mut maker, half);
        let holes = ground::lay(&ground, &mut maker, half);
        Self { holes, ..maker.pack(&ask.land) }
    }
    pub fn is_empty(&self) -> bool {
        self.indices.is_empty()
    }

    pub fn pack(&self) -> Vec<u8> {
        packed::pack(self, &self.vertices, &self.indices)
    }
    pub fn unpack(file: &[u8]) -> Option<Self> {
        let (it, vertices, indices) = packed::unpack::<Self, _>(file)?;
        Some(Self { vertices, indices, ..it })
    }
}
/// The land looks up.
pub(crate) fn on_the_land(p: DVec3) -> Corner {
    Corner::new(p, UP, LAND, 0.)
}

#[cfg(test)]
mod tests;
