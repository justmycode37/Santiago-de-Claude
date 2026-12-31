//! The buildings and bridges people know, modelled by hand: `landmarks.json`, the list of them, and `<id>.slm`, one model with
//! its levels of detail (apps/ios/docs/landmarks.md, "The file").
use crate::xz;
use bytemuck::{Pod, Zeroable};
use glam::DVec2;
use serde::{Deserialize, Serialize};

/// The materials of what runs over a bridge, in the order of `wayTone` in the shader: drawn, they have its colours.
const WAYS: [&str; 7] = ["ballast", "rail", "road", "road-edge", "motorway", "motorway-edge", "rail-in-road"];
/// The most materials there may be (`Model` in the shader).
pub const MATERIALS: usize = 128;
/// Levels of detail that are drawn.
pub const LEVELS: usize = 3;
/// The most a file may unpack to, bytes: some four times the largest.
const LIMIT: usize = 1 << 22;

/// `landmarks.json`: where each stands and what it takes the place of, without opening its file.
#[derive(Deserialize)]
pub struct List {
    pub materials: Vec<Material>,
    pub landmarks: Vec<Entry>,
}
#[derive(Deserialize)]
pub struct Entry {
    pub id: String,
    pub lat: f64,
    pub lon: f64,
    /// Metres above the sea: the ground at its origin, and its highest point.
    pub foot: f64,
    pub top: f64,
    /// Metres it reaches from its origin.
    pub reach: f64,
    /// swisstopo's buildings and pieces of bridges that are not drawn where it stands.
    pub replaces: Vec<String>,
    /// It stands for bridges: the houses under it are there as well.
    #[serde(default)]
    pub bridge: bool,
    /// It has rails of its own: metres round its origin where they run.
    pub rails: Option<f32>,
    /// Where the map's land is too high for it.
    #[serde(default)]
    pub ground: Vec<Lowered>,
}
/// Inside of the polygon, longitude and latitude, the land is never higher than so many metres above the sea.
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Lowered {
    pub max: f64,
    pub polygon: Vec<DVec2>,
}
/// A material's tones as `#RRGGBB`, how much of the sky it mirrors, and every how many metres of height a joint runs through
/// it (0: none).
#[derive(Deserialize)]
pub struct Material {
    pub name: String,
    light: String,
    dark: String,
    satellite: String,
    gloss: f32,
    course: f32,
}
/// A material as the shader has it.
#[repr(C)]
#[derive(Clone, Copy, Debug, PartialEq, Pod, Zeroable)]
pub struct Tone {
    pub colour: [f32; 3],
    pub gloss: f32,
    pub course: f32,
    /// 1: wall and roof as the houses have them, and the colour is only how much lighter or darker than those.
    pub plain: f32,
    /// What runs over a bridge: its number in `WAYS`, from 1.
    pub way: f32,
    none: f32,
}

fn rgb(tone: &str) -> Option<[f32; 3]> {
    let v = u32::from_str_radix(tone.strip_prefix('#').filter(|t| t.len() == 6)?, 16).ok()?;
    Some([v >> 16, v >> 8, v].map(|v| (v & 255) as f32 / 255.))
}
fn grey([r, g, b]: [f32; 3]) -> f32 {
    r * 0.3 + g * 0.59 + b * 0.11
}
impl Material {
    /// Over pictures from the air it has its true colour. Drawn, a landmark is built of what its neighbours are built of: stone
    /// and roofs have the houses' two tones, a joint or a frame a little lighter or darker.
    fn tone(&self, dark: bool, photo: bool) -> Tone {
        let of = |tone: &str| rgb(tone).unwrap_or([0.8; 3]);
        let light = grey(of(&self.light));
        let plain = !photo && light > 0.86;
        let colour = match (photo, plain) {
            (true, _) => of(&self.satellite),
            (_, true) => [(1. + (light - 0.935) * 0.6).min(1.03); 3],
            _ => [grey(of(if dark { &self.dark } else { &self.light })); 3],
        };
        let way = WAYS.iter().position(|w| *w == self.name).filter(|_| !photo).map_or(0, |w| w + 1);
        let (gloss, course) = (self.gloss, self.course);
        Tone { colour, gloss, course, plain: f32::from(u8::from(plain)), way: way as f32, none: 0. }
    }
}
impl List {
    pub fn read(file: &[u8]) -> Option<Self> {
        serde_json::from_slice(file).ok()
    }
    pub fn tones(&self, dark: bool, photo: bool) -> Vec<Tone> {
        self.materials.iter().take(MATERIALS).map(|m| m.tone(dark, photo)).collect()
    }
}
/// The model is in true metres; those of Mercator's map take the earth for a ball: 2 ‰ less to the east here and 1 ‰ more to
/// the north. Models and the surveyed buildings round them only fit when both are stretched the same way.
pub fn stretch(lat: f64) -> DVec2 {
    let e2 = 0.006_694_379_990_141_316_5;
    let w = 1. - e2 * lat.to_radians().sin().powi(2);
    DVec2::new(w.sqrt(), w * w.sqrt() / (1. - e2))
}

/// A corner as it lies on the graphics chip.
#[repr(C)]
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Pod, Zeroable)]
pub struct Corner {
    /// Of `Model::step` metres, from `Model::middle`: x to the east, y to the north, z up.
    pub at: [i16; 3],
    pub material: u8,
    /// How open to the sky it is, 255: fully.
    pub open: u8,
    /// Where the face looks, 127: 1.
    pub normal: [i8; 3],
    /// 128: the material as it is; a step up or down is 1/250 of its brightness.
    pub tone: u8,
}

/// One level of a landmark.
#[derive(Debug, PartialEq)]
pub struct Model {
    /// Metres from the origin, z above the sea: `middle + step · at`.
    pub middle: [f32; 3],
    pub step: f32,
    /// Where on the earth its origin is, degrees north.
    pub lat: f64,
    /// Metres above the sea: the ground at the origin, and how deep it goes.
    pub foot: f32,
    pub low: f32,
    /// How far each level strays from the building, metres: from near to far.
    pub errors: Vec<f32>,
    pub corners: Vec<Corner>,
    pub triangles: Vec<u32>,
}

/// The file's table: 84 bytes, then 24 for each level, then 16 for each name.
const HEAD: usize = 84;
const ROW: usize = 24;

fn le<const N: usize>(b: &[u8], at: usize) -> Option<[u8; N]> {
    b.get(at..at + N)?.try_into().ok()
}
fn u32_at(b: &[u8], at: usize) -> Option<usize> {
    Some(u32::from_le_bytes(le(b, at)?) as usize)
}
fn u16_at(b: &[u8], at: usize) -> Option<usize> {
    Some(u16::from_le_bytes(le(b, at)?).into())
}
fn f32_at(b: &[u8], at: usize) -> Option<f32> {
    Some(f32::from_le_bytes(le(b, at)?)).filter(|v| v.is_finite())
}

/// What the file says of a level, and where its columns lie once all is unpacked.
struct Level {
    corners: usize,
    triangles: usize,
    error: f32,
    /// How many places its corners stand at, how often the look (material, tone, normal) changes from one to the next, and how
    /// many looks there are.
    places: usize,
    changes: usize,
    looks: usize,
    from: usize,
    to: usize,
}

impl Model {
    /// - `level`: 0 is for near; one that is coarser than the coarsest is that. Those that are finer are not even unpacked
    pub fn read(file: &[u8], level: usize) -> Option<Self> {
        if le(file, 0)? != *b"SLM1" || u16_at(file, 4)? != 2 {
            return None;
        }
        let (count, ids) = (u16_at(file, 6)?, u16_at(file, 76)?);
        let packed = HEAD + count * ROW + ids * 16;
        let packed = file.get(packed..packed + u32_at(file, 80)?)?;
        let mut end = 0;
        // (the coarsest comes first in the file)
        let mut levels = vec![];
        for row in (0..count).rev().map(|k| HEAD + k * ROW) {
            let [corners, triangles, _, places, changes, looks] = [0, 4, 8, 12, 16, 20].map(|i| u32_at(file, row + i));
            let (corners, triangles, places, changes, looks) = (corners?, triangles?, places?, changes?, looks?);
            if triangles % 3 != 0 || places > corners || changes > corners || looks > changes {
                return None;
            }
            let from = end;
            end += 5 * corners + 6 * places + 3 * changes + 5 * looks + 3 * triangles;
            if end > LIMIT {
                return None;
            }
            levels.push(Level {
                corners,
                triangles,
                error: f32_at(file, row + 8)?,
                places,
                changes,
                looks,
                from,
                to: end,
            });
        }
        levels.reverse();
        let l = levels.get(level.min(levels.len().min(LEVELS).checked_sub(1)?))?;
        let all = xz(packed, l.to)?;
        let mut columns = Columns { all: &all[l.from..l.to] };
        let corners = columns.corners(l)?;
        Some(Self {
            middle: [f32_at(file, 36)?, f32_at(file, 40)?, f32_at(file, 44)?],
            step: f32_at(file, 48).filter(|s| *s > 0.)?,
            lat: f64::from_le_bytes(le(file, 16)?),
            foot: f32_at(file, 24)?,
            low: f32_at(file, 60)?,
            errors: levels.iter().take(LEVELS).map(|l| l.error).collect(),
            corners,
            triangles: columns.numbers(l.triangles, l.corners)?,
        })
    }
}

/// A level as it lies in the file: column by column, each place and each look once, both in the order in which the corners use
/// them.
struct Columns<'a> {
    all: &'a [u8],
}
impl<'a> Columns<'a> {
    fn next(&mut self, n: usize) -> &'a [u8] {
        let (out, rest) = self.all.split_at(n);
        self.all = rest;
        out
    }
    /// Three bytes each, the low ones of all first: 0 for a new number, one more than the highest so far, else how far below
    /// that it is.
    fn numbers(&mut self, n: usize, under: usize) -> Option<Vec<u32>> {
        let bytes = [self.next(n), self.next(n), self.next(n)];
        let mut new = 0_usize;
        (0..n)
            .map(|k| {
                let below = u32::from_le_bytes([bytes[0][k], bytes[1][k], bytes[2][k], 0]);
                let v = new.checked_sub(below as usize).filter(|v| *v < under)?;
                new += usize::from(below == 0);
                Some(v as u32)
            })
            .collect()
    }
    /// Differences to the one before, as is what follows here.
    fn corners(&mut self, l: &Level) -> Option<Vec<Corner>> {
        let place = self.numbers(l.corners, l.places)?;
        let bytes: [&[u8]; 6] = std::array::from_fn(|_| self.next(l.places));
        let mut at = [0_i16; 3];
        let mut places = Vec::with_capacity(l.places);
        #[expect(clippy::needless_range_loop, reason = "k goes through six columns at once")]
        for k in 0..l.places {
            for (i, v) in at.iter_mut().enumerate() {
                *v = v.wrapping_add(i16::from_le_bytes([bytes[2 * i][k], bytes[2 * i + 1][k]]));
            }
            places.push(at);
        }
        let changes = self.next(l.corners);
        let look = self.numbers(l.changes, l.looks)?;
        let bytes: [&[u8]; 5] = std::array::from_fn(|_| self.next(l.looks));
        let mut now = [0_u8; 5];
        let mut looks = Vec::with_capacity(l.looks);
        for k in 0..l.looks {
            now.iter_mut().zip(bytes).for_each(|(v, b)| *v = v.wrapping_add(b[k]));
            looks.push(now);
        }
        let light = self.next(l.corners);
        let (mut turn, mut open) = (0, 0_u8);
        (0..l.corners)
            .map(|k| {
                turn += usize::from(changes[k] != 0);
                open = open.wrapping_add(light[k]);
                let [material, tone, x, y, z] = looks[*look.get(turn.checked_sub(1)?)? as usize];
                Some(Corner {
                    at: places[place[k] as usize],
                    material,
                    open: (u32::from(open & 63) * 255 / 63) as u8,
                    normal: [x, y, z].map(|v| v as i8),
                    tone,
                })
            })
            .collect()
    }
}

/// What a landmark covers, seen from above, in squares of a metre round its origin: a plain building whose middle is in there
/// is the one it stands for, whatever number swisstopo gives it today.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Footprint {
    low: [i32; 2],
    wide: usize,
    squares: Vec<u8>,
}
impl Footprint {
    /// - `triangles`: metres east and north of the origin
    fn new(triangles: impl Iterator<Item = [DVec2; 3]>) -> Option<Self> {
        let all: Vec<_> = triangles.filter(|t| t.iter().all(|p| p.abs().max_element() < 2000.)).collect();
        let ends = |t: &[DVec2; 3]| (t[0].min(t[1]).min(t[2]).floor(), t[0].max(t[1]).max(t[2]).floor());
        let (low, high) = all.iter().map(ends).reduce(|a, b| (a.0.min(b.0), a.1.max(b.1)))?;
        let (wide, deep) = ((high.x - low.x) as usize + 1, (high.y - low.y) as usize + 1);
        let mut squares = vec![0; wide * deep];
        for t in &all {
            let (from, to) = ends(t);
            let [b, c] = [t[1] - t[0], t[2] - t[0]];
            let area = b.perp_dot(c);
            if area.abs() <= 1e-6 {
                continue;
            }
            for y in from.y as i32..=to.y as i32 {
                for x in from.x as i32..=to.x as i32 {
                    let p = DVec2::new(x.into(), y.into()) + 0.5 - t[0];
                    let (u, v) = (p.perp_dot(c) / area, b.perp_dot(p) / area);
                    if u >= 0. && v >= 0. && u + v <= 1. {
                        squares[(y - low.y as i32) as usize * wide + (x - low.x as i32) as usize] = 1;
                    }
                }
            }
        }
        Some(Self { low: [low.x as i32, low.y as i32], wide, squares })
    }
    /// - `p`: metres east and north of the origin
    pub fn holds(&self, p: DVec2) -> bool {
        let [x, y] = [p.x.floor() - f64::from(self.low[0]), p.y.floor() - f64::from(self.low[1])];
        let is_in = x >= 0. && y >= 0. && x < self.wide as f64;
        is_in && self.squares.get(y as usize * self.wide + x as usize) == Some(&1)
    }
}

impl Model {
    pub fn footprint(&self) -> Option<Footprint> {
        let stretch = stretch(self.lat);
        let middle = DVec2::new(self.middle[0].into(), self.middle[1].into());
        let at = |i: u32| {
            let [x, y, _] = self.corners[i as usize].at;
            (middle + DVec2::new(x.into(), y.into()) * f64::from(self.step)) * stretch
        };
        Footprint::new(self.triangles.as_chunks::<3>().0.iter().map(|t| t.map(at)))
    }

    /// For the way from one thread to another, with what it covers; it goes to the chip as it is.
    pub fn pack(&self, footprint: Option<&Footprint>) -> Option<Vec<u8>> {
        let mut errors = [0.; LEVELS];
        errors.iter_mut().zip(&self.errors).for_each(|(to, e)| *to = *e);
        let (low, wide) = footprint.map_or(([0; 2], 0), |f| (f.low, f.wide));
        let head = Head {
            middle: self.middle,
            step: self.step,
            foot: self.foot,
            low: self.low,
            errors,
            levels: self.errors.len() as u32,
            corners: self.corners.len() as u32,
            triangles: self.triangles.len() as u32,
            from: low,
            wide: wide as u32,
        };
        let mut numbers: Vec<u16> = self.triangles.iter().map(|i| u16::try_from(*i).ok()).collect::<Option<_>>()?;
        numbers.resize(numbers.len().next_multiple_of(2), 0);
        let mut out = bytemuck::bytes_of(&head).to_vec();
        out.extend_from_slice(bytemuck::cast_slice(&self.corners));
        out.extend_from_slice(bytemuck::cast_slice(&numbers));
        out.extend(footprint.into_iter().flat_map(|f| &f.squares));
        Some(out)
    }
}
#[repr(C)]
#[derive(Clone, Copy, Pod, Zeroable)]
pub struct Head {
    pub middle: [f32; 3],
    pub step: f32,
    pub foot: f32,
    pub low: f32,
    errors: [f32; LEVELS],
    /// How many of these there are.
    levels: u32,
    pub corners: u32,
    /// Corners of all its triangles.
    pub triangles: u32,
    from: [i32; 2],
    wide: u32,
}
impl Head {
    /// `Model::errors`.
    pub fn errors(&self) -> &[f32] {
        &self.errors[..(self.levels as usize).min(LEVELS)]
    }
}
/// `Model::pack`, unpacked: corners, and corners of its triangles, two bytes each.
pub struct Packed<'a> {
    pub head: Head,
    pub corners: &'a [u8],
    pub triangles: &'a [u8],
    pub footprint: Option<Footprint>,
}
impl<'a> Packed<'a> {
    pub fn read(bytes: &'a [u8]) -> Option<Self> {
        let (head, rest) = bytes.split_at_checked(size_of::<Head>())?;
        let head: Head = bytemuck::pod_read_unaligned(head);
        let (corners, rest) = rest.split_at_checked(head.corners as usize * size_of::<Corner>())?;
        let (triangles, squares) = rest.split_at_checked((head.triangles as usize).next_multiple_of(2) * 2)?;
        let footprint = Footprint { low: head.from, wide: head.wide as usize, squares: squares.to_vec() };
        Some(Self { head, corners, triangles, footprint: (head.wide > 0).then_some(footprint) })
    }
}

#[cfg(test)]
#[path = "landmark_tests.rs"]
mod tests;
