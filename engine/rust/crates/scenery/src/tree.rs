//! swisstopo's trees: every one its laser scan has found. They come in tiles of Cesium's "i3dm", and are put beside the houses
//! and roads of its map, for a crown is as wide as one takes it to be.
use crate::tree_shape::{BULGE, BUSHES, FIRS, LEAFY};
use crate::{mercator, metre, nearest};
use glam::DVec2;
use kante_house::geo::{angles, A, E2};
use kante_tile::{self as tile, Kind, EXTENT};
use std::ops::Range;

/// The tiles lie in a box round Switzerland, 1024 by 1024, some 340 by 220 metres each, rows counted from the south.
const SIDE: u32 = 1024;
/// Its west, south, east and north end, radians.
const BOX: [f64; 4] = [0.10395173048091878, 0.799669540091651, 0.18307746929678748, 0.83441919811829];
/// Pixels on each side of a picture from the air.
const PHOTO: usize = 256;

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub struct Square {
    pub x: u32,
    pub y: u32,
}
impl Square {
    pub fn of([lon, lat]: [f64; 2]) -> Option<Self> {
        let [w, s, e, n] = BOX;
        let at = |v: f64, from: f64, to: f64| (v.to_radians() - from) / (to - from) * f64::from(SIDE);
        Self::at([at(lon, w, e).floor() as i64, at(lat, s, n).floor() as i64])
    }
    pub fn at([x, y]: [i64; 2]) -> Option<Self> {
        let is_there = |v: i64| (0..i64::from(SIDE)).contains(&v);
        (is_there(x) && is_there(y)).then_some(Self { x: x as u32, y: y as u32 })
    }
    /// Its corners in the north-west and in the south-east, web mercator.
    pub fn ends(self) -> [DVec2; 2] {
        let [w, s, e, n] = BOX;
        let at = |v: u32, from: f64, to: f64| (from + (to - from) * f64::from(v) / f64::from(SIDE)).to_degrees();
        let place = |x, y| mercator([at(x, w, e), at(y, s, n)]);
        [place(self.x, self.y + 1), place(self.x + 1, self.y)]
    }
    pub fn address(self, day: u32) -> String {
        format!("https://3d.geo.admin.ch/ch.swisstopo.vegetation.3d/v1/{day}/10/{}/{}.i3dm", self.x, self.y)
    }
    /// The map's tiles of a zoom that it touches, 20 metres round it with them: column and row.
    pub fn tiles(self, zoom: u8) -> Vec<[u32; 2]> {
        let [low, high] = self.ends();
        let (n, m) = (f64::from(zoom).exp2(), 20. * metre(low.y));
        let at = |v: f64| (v * n) as u32;
        let columns = at(low.x - m)..=at(high.x + m);
        (at(low.y - m)..=at(high.y + m)).flat_map(|y| columns.clone().map(move |x| [x, y])).collect()
    }
}

/// A tree as the scan has it.
#[derive(Clone, Copy, Debug)]
struct Found {
    /// From the north-west corner of its square, 0…1 to the east and to the south.
    at: DVec2,
    /// Metres above the sea of the ground there.
    ground: f64,
    tall: f64,
    seed: u8,
}

/// A tree as it stands beside houses and roads.
#[repr(C)]
#[derive(Clone, Copy, Debug, PartialEq, bytemuck::Pod, bytemuck::Zeroable)]
pub struct Tree {
    /// Metres east and north of the middle of its square.
    pub at: [f32; 2],
    /// Metres above the sea of the ground there, as the scan has it.
    pub ground: f32,
    /// Metres it is high, and half of its crown wide.
    pub tall: f32,
    pub broad: f32,
    /// Which shape (`tree_shape`), and how that is turned.
    pub form: u8,
    pub turn: u8,
    /// By chance: from how near it is seen.
    pub seed: u8,
    /// 1: a house or a road is so near that the crown may not be drawn any wider.
    pub hemmed: u8,
    /// The ground round it in a picture from the air; the fourth is 1 where there is one.
    pub colour: [u8; 4],
}

/// Reads and places the trees of a square; those seen from furthest away come first.
/// - `map`: swisstopo's map tiles it touches, by column and row of zoom 14.
/// - `photos`: the pictures from the air it touches, by column and row, of `zoom`, as RGBA.
pub fn grove(
    file: &[u8],
    square: Square,
    map: &[([u32; 2], &[u8])],
    photos: (u8, &[([u32; 2], Vec<u8>)]),
) -> Vec<Tree> {
    let Some(found) = read(file, square) else { return vec![] };
    let [low, high] = square.ends();
    let metre = metre((low.y + high.y) / 2.);
    let near = Near::of(map, low, (high - low) / metre, metre);
    let mut out = place(&found, (high - low) / metre, &near);
    for t in &mut out {
        let p = (low + high) / 2. + DVec2::new(t.at[0].into(), -f64::from(t.at[1])) * metre;
        if let Some([r, g, b]) = colour(p, photos) {
            t.colour = [r, g, b, 1];
        }
    }
    out
}

/// The mean of the few metres round a place.
fn colour(p: DVec2, (zoom, photos): (u8, &[([u32; 2], Vec<u8>)])) -> Option<[u8; 3]> {
    let at = p * f64::from(zoom).exp2();
    let tile = [at.x as u32, at.y as u32];
    let (_, pixels) = photos.iter().find(|(t, p)| *t == tile && p.len() == PHOTO * PHOTO * 4)?;
    let [x, y] = [at.x, at.y].map(|v| (v.fract() * PHOTO as f64) as usize);
    let round = |v: usize| v.saturating_sub(1)..(v + 2).min(PHOTO);
    let (mut sum, mut count) = ([0u32; 3], 0);
    for i in round(y).flat_map(|y| round(x).map(move |x| (y * PHOTO + x) * 4)) {
        sum.iter_mut().zip(&pixels[i..]).for_each(|(s, v)| *s += u32::from(*v));
        count += 1;
    }
    Some(sum.map(|s| (s / count) as u8))
}

fn word(b: &[u8], at: usize) -> Option<usize> {
    Some(u32::from_le_bytes(b.get(at..at.checked_add(4)?)?.try_into().ok()?) as usize)
}

/// Each "i3dm" in a file.
fn parts<'a>(b: &'a [u8], depth: u8, out: &mut Vec<&'a [u8]>) -> Option<()> {
    match b.get(..4)? {
        b"i3dm" => out.push(b),
        b"cmpt" if depth < 3 => {
            let mut at = 16;
            for _ in 0..word(b, 12)?.min(1000) {
                let n = word(b, at + 8)?;
                parts(b.get(at..at.checked_add(n.max(16))?)?, depth + 1, out)?;
                at += n;
            }
        }
        _ => return None,
    }
    Some(())
}

/// `None`: the file is damaged.
fn read(file: &[u8], square: Square) -> Option<Vec<Found>> {
    let [low, high] = square.ends();
    let mut out = vec![];
    let mut all = vec![];
    parts(file, 0, &mut all)?;
    for p in all {
        let [table, body, names] = [word(p, 12)?, word(p, 16)?, word(p, 20)?];
        let from = 32usize.checked_add(table)?;
        let json = |b: &[u8]| serde_json::from_slice::<serde_json::Value>(b).ok();
        let table = json(p.get(32..from)?)?;
        let numbers = p.get(from..from.checked_add(body)?)?;
        let names = p.get(from + body..(from + body).checked_add(names)?)?;
        let n = table["INSTANCES_LENGTH"].as_u64().filter(|n| *n < 200_000)? as usize;
        if n == 0 {
            continue;
        }
        let floats = |key: &str, count: usize| {
            let at = usize::try_from(table[key]["byteOffset"].as_u64()?).ok()?;
            let bytes = numbers.get(at..at.checked_add(count * 4)?)?;
            Some(bytes.as_chunks::<4>().0.iter().map(|b| f64::from(f32::from_le_bytes(*b))).collect::<Vec<_>>())
        };
        let places = floats("POSITION", n * 3)?;
        let talls = if table["SCALE"].is_null() { vec![12.; n] } else { floats("SCALE", n)? };
        let middle = &table["RTC_CENTER"];
        let middle = [0, 1, 2].map(|i| middle[i].as_f64().unwrap_or(0.));
        let heights = json(names).map(|n| n["Height"].clone()).unwrap_or_default();
        for (i, (p, tall)) in places.as_chunks::<3>().0.iter().zip(talls).enumerate() {
            let p: [f64; 3] = std::array::from_fn(|k| p[k] + middle[k]);
            let [lon, lat] = angles(p);
            let height = p[0].hypot(p[1]) / lat.cos() - A / (1. - E2 * lat.sin().powi(2)).sqrt();
            // (above the sea; the file's own measure is above the ellipsoid, some 50 m more here)
            let ground = heights[i].as_f64().unwrap_or(height - 50.);
            let at = (mercator([lon.to_degrees(), lat.to_degrees()]) - low) / (high - low);
            let is_there = at.cmpgt(DVec2::splat(-0.2)).all() && at.cmplt(DVec2::splat(1.2)).all();
            if height.is_finite() && tall.is_finite() && tall > 1. && ground > 100. && ground < 4800. && is_there {
                out.push(Found { at: at.clamp(DVec2::ZERO, DVec2::ONE), ground, tall: tall.min(60.), seed: 0 });
            }
        }
    }
    let mut chance = 2_166_136_261 ^ (square.x.wrapping_mul(73_856_093) ^ square.y.wrapping_mul(19_349_663));
    for t in &mut out {
        chance = chance.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
        t.seed = (chance >> 24) as u8;
    }
    out.sort_by_key(|t| std::cmp::Reverse(t.seed));
    Some(out)
}

/// Ways in woods and what hangs in the air or runs on water: trees may stand over these.
const FREE: [&str; 16] = [
    "path",
    "footway",
    "trail",
    "track",
    "via_ferrata",
    "ferry",
    "car_ferry",
    "cable_car",
    "chair_lift",
    "gondola",
    "drag_lift",
    "aerialway_transportation",
    "aerialway_closed",
    "aerialway_goods",
    "goods_conveyor",
    "mask_terrain",
];
/// Metres round a square that count too.
const MARGIN: f64 = 20.;

struct Plan {
    low: DVec2,
    high: DVec2,
    edges: Range<usize>,
}
struct Wall {
    at: DVec2,
    away: f64,
    is_inside: bool,
}

/// The outlines of houses and the middles of roads near a square, metres east and south of its corner in the north-west: no
/// crown grows into a house or over the middle of a road.
#[derive(Default)]
struct Near {
    roads: Vec<[DVec2; 2]>,
    edges: Vec<[DVec2; 2]>,
    houses: Vec<Plan>,
}
impl Near {
    fn of(map: &[([u32; 2], &[u8])], corner: DVec2, size: DVec2, metre: f64) -> Self {
        let mut out = Self::default();
        let side = 14f64.exp2();
        let (least, most) = (DVec2::splat(-MARGIN), size + MARGIN);
        for ([x, y], file) in map {
            let there = |[a, b]: tile::Spot| {
                let p = DVec2::new(f64::from(*x), f64::from(*y)) + DVec2::new(a.into(), b.into()) / f64::from(EXTENT);
                (p / side - corner) / metre
            };
            let wanted = |name: &str| name == "building" || name == "transportation";
            for l in tile::read(file, wanted).unwrap_or_default() {
                for f in &l.features {
                    let shape = || l.shape(f).into_iter().map(|r| r.into_iter().map(there).collect::<Vec<_>>());
                    if l.name == "building" && f.kind == Kind::Area {
                        let from = out.edges.len();
                        let (mut low, mut high) = (DVec2::MAX, DVec2::MIN);
                        for ring in shape() {
                            out.edges.extend((0..ring.len()).map(|i| [ring[i], ring[(i + 1) % ring.len()]]));
                            (low, high) = ring.iter().fold((low, high), |(l, h), p| (l.min(*p), h.max(*p)));
                        }
                        if low.cmplt(most).all() && high.cmpgt(least).all() {
                            out.houses.push(Plan { low, high, edges: from..out.edges.len() });
                        } else {
                            out.edges.truncate(from);
                        }
                    } else if l.name == "transportation" && f.kind == Kind::Line {
                        let says = |key| l.value(f, key).and_then(|v| v.as_text());
                        if says("class").is_some_and(|c| !FREE.contains(&c)) && says("brunnel") != Some("tunnel") {
                            // (only the pieces of a road that come near: it may go through the whole tile)
                            let pieces = shape().flat_map(|l| l.windows(2).map(|w| [w[0], w[1]]).collect::<Vec<_>>());
                            let is_near =
                                |[a, b]: &[DVec2; 2]| a.max(*b).cmpgt(least).all() && a.min(*b).cmplt(most).all();
                            out.roads.extend(pieces.filter(is_near));
                        }
                    }
                }
            }
        }
        out
    }

    /// The nearest middle of a road or track, and how far it is.
    fn road(&self, p: DVec2, mut reach: f64) -> Option<(DVec2, f64)> {
        let mut best = None;
        for line in &self.roads {
            let [low, high] = [line[0].min(line[1]) - reach, line[0].max(line[1]) + reach];
            if p.cmpgt(low).all() && p.cmplt(high).all() {
                let at = nearest(p, *line);
                let away = p.distance(at);
                if away < reach {
                    (best, reach) = (Some((at, away)), away);
                }
            }
        }
        best
    }
    /// The nearest wall: where, how far, and whether the place is inside that house.
    fn wall(&self, p: DVec2, reach: f64) -> Option<Wall> {
        let mut best = None::<Wall>;
        for h in self.houses.iter().filter(|h| p.cmpgt(h.low - reach).all() && p.cmplt(h.high + reach).all()) {
            let mut w = Wall { at: DVec2::ZERO, away: f64::MAX, is_inside: false };
            for &[a, b] in &self.edges[h.edges.clone()] {
                let at = nearest(p, [a, b]);
                let away = p.distance(at);
                if away < w.away {
                    (w.at, w.away) = (at, away);
                }
                w.is_inside ^= (a.y > p.y) != (b.y > p.y) && p.x < a.x + (b.x - a.x) * (p.y - a.y) / (b.y - a.y);
            }
            // (inside one of them counts before all others)
            let is_better = best
                .as_ref()
                .is_none_or(|b| w.is_inside > b.is_inside || w.is_inside == b.is_inside && w.away < b.away);
            if (w.is_inside || w.away < reach) && is_better {
                best = Some(w);
            }
        }
        best
    }
}

/// - `size`: metres of the square to the east and to the south
fn place(found: &[Found], size: DVec2, near: &Near) -> Vec<Tree> {
    let mut out = Vec::with_capacity(found.len());
    for (i, t) in found.iter().enumerate() {
        let [x, y] = [t.at.x, t.at.y].map(|v| (v * 65535.) as u32);
        // (by chance, the same each time)
        let mut h = (i as u32).wrapping_mul(2_654_435_761) ^ x.wrapping_mul(40_503) ^ y.wrapping_mul(30_011);
        h = (h ^ h >> 15).wrapping_mul(2_246_822_519);
        h ^= h >> 13;
        let chance = |k: u32| f64::from(h >> (k * 8) & 0xff) / 255.;
        let (mut p, mut tall) = (t.at * size, (t.tall * 4.).floor() / 4.);
        let high = ((t.ground - 600.) / 900.).clamp(0., 1.);
        let is_bush = tall < 3.;
        let is_fir = !is_bush && (chance(0) < 0.12 + 0.78 * high * high * (3. - 2. * high) || tall > 32.);
        // (the scan does not say how wide a crown is; swisstopo's own model of a tree is 0.4 times as wide as it is high)
        let (forms, broad) = if is_bush {
            (BUSHES, (tall * 0.75).min(2.2))
        } else if is_fir {
            (FIRS, (0.2 + tall * 0.165).min(4.4))
        } else {
            (LEAFY, (0.4 + tall * 0.215).min(6.))
        };
        let mut broad = broad * (0.86 + 0.28 * chance(1));
        // Off the middle of a road.
        if let Some((at, away)) = near.road(p, 2.5) {
            p += if away < 0.01 { DVec2::X } else { (p - at) / away } * (2.5 - away);
        }
        // Out of the houses: a step away from the wall, and what is still too wide becomes smaller.
        let mut is_gone = false;
        for _ in 0..3 {
            let Some(w) = near.wall(p, broad) else { break };
            if w.is_inside && w.away > 4. {
                is_gone = true;
                break;
            }
            let way = if w.is_inside { w.at - p } else { p - w.at };
            let step = if w.is_inside { w.away + 0.8 } else { (broad - w.away + 0.05).min(1.) };
            p += if w.away < 0.01 { DVec2::X } else { way / w.away } * step;
        }
        is_gone |= near.wall(p, broad).is_some_and(|w| w.is_inside);
        let room = near.road(p, 12.).map_or(f64::MAX, |r| r.1).min(near.wall(p, 12.).map_or(f64::MAX, |w| w.away));
        let is_hemmed = room < broad * 1.5 * f64::from(BULGE);
        if is_hemmed {
            broad = broad.min(room / f64::from(BULGE));
        }
        if is_gone || broad <= 0.45 {
            continue;
        }
        tall = tall.min(broad * if is_bush { 1.5 } else { 5.5 });
        p = p.clamp(DVec2::ZERO, size);
        let forms_there = forms.len();
        out.push(Tree {
            at: [(p.x - size.x / 2.) as f32, (size.y / 2. - p.y) as f32],
            ground: t.ground as f32,
            tall: tall as f32,
            broad: broad as f32,
            form: (forms.start + ((chance(2) * forms_there as f64) as usize).min(forms_there - 1)) as u8,
            turn: (h >> 24) as u8,
            seed: t.seed,
            hemmed: is_hemmed.into(),
            colour: [0; 4],
        });
    }
    out
}

/// A tree on the land as it is known now, as the chip has it (crates/map/shaders/trees.slang).
#[repr(C)]
#[derive(Clone, Copy, Debug, PartialEq, bytemuck::Pod, bytemuck::Zeroable)]
pub struct Stand {
    /// Hundredths of a metre east and north of the middle of its square.
    pub at: [i16; 2],
    /// Its foot, fiftieths of a metre over what the square is measured from; and its height, hundredths of a metre.
    pub foot: i16,
    pub tall: i16,
    /// Half the crown, sixteenths of a metre; the shape, and how it is turned; from how near it is seen.
    pub broad: u8,
    pub form: u8,
    pub turn: u8,
    pub seed: u8,
    pub colour: [u8; 3],
    pub hemmed: u8,
    /// The way up of the land under it, to the east and to the north, −127…127; and how much deeper than the land its foot
    /// is, sixteenths of a metre.
    pub lean: [i8; 2],
    pub deep: u8,
    pub none: u8,
}
/// Of the half crown: how far down a slope the foot is taken from. A cone reaches the ground on its lower side too.
const DOWN: [f64; 2] = [0.15, 0.55];

/// Puts a tree on the land.
/// - `up`: how steep the land is there: metres up for each metre to the east and to the north.
/// - `most`: metres above the sea that it may reach under the cabins of a cableway.
/// - `base`: metres above the sea its foot is measured from.
/// - Returns: nothing where it would stand in a wall of rock, or in the cabins' way.
pub fn stand(t: &Tree, ground: f64, up: [f64; 2], most: Option<f64>, base: f64) -> Option<Stand> {
    let up = DVec2::from(up);
    let lean = -up / (1. + up.length_squared()).sqrt();
    let (mut tall, mut broad) = (f64::from(t.tall), f64::from(t.broad));
    if let Some(room) = most.map(|m| m - ground).filter(|room| *room < tall) {
        if room <= 1.5 {
            return None;
        }
        (tall, broad) = (room, broad.min(room * 0.6));
    }
    // (in a wall of rock, from 60 degrees, it would hang before it, and on the way there they are smaller)
    let l = lean.length();
    if l >= 0.87 {
        return None;
    }
    let small = 1. - 0.45 * (l - 0.7).max(0.) / 0.17;
    (tall, broad) = (tall * small, broad * small);
    // On a slope the lower side counts, so that nothing hovers.
    let deep = up.length() * broad * DOWN[usize::from(!LEAFY.contains(&usize::from(t.form)))];
    let [r, g, b, _] = t.colour;
    Some(Stand {
        at: t.at.map(|v| (v * 100.).round() as i16),
        foot: ((ground - deep - base) * 50.).round() as i16,
        tall: (tall * 100.).round() as i16,
        broad: (broad * 16.).min(255.) as u8,
        form: t.form,
        turn: t.turn,
        seed: t.seed,
        colour: [r, g, b],
        hemmed: t.hemmed,
        lean: [lean.x, lean.y].map(|v| (v * 127.) as i8),
        deep: (deep * 16.).min(255.) as u8,
        none: 0,
    })
}

#[cfg(test)]
#[path = "tree_tests.rs"]
mod tests;
