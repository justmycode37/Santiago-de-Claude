//! Every cableway of Switzerland: its supports, how high the rope is on each and how far it hangs between them
//! (`apps/ios/scripts/make-cableways.py` makes the file, apps/ios/docs/cableways.md tells from what). For the ropes and masts
//! that are drawn, and for the height of what hangs on them.
mod mast;
mod mesh;
mod rope;
#[cfg(test)]
mod tests;

pub use mesh::{Beam, Group, Mast, Mesh, Piece, Set, FAR, HOP, MARKED, SLIM};
pub use rope::{Cable, Hung, Index, Lanes, Rope, ARM};

use glam::{DVec2, DVec3, I64Vec2, I64Vec3};
use kante_works::columns::Columns;
use serde::{Deserialize, Serialize};

/// What runs on it, by the numbers of the file: one or two cabins that go up and down in turn; many cabins that go round; chairs;
/// both on one rope; many cabins, each on two ropes far apart; what pulls one uphill on the snow; what carries hay and milk.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Serialize, Deserialize)]
pub enum Kind {
    Tram,
    Gondola,
    Chair,
    Mixed,
    Funitel,
    Drag,
    Goods,
}
impl Kind {
    const ALL: [Self; 7] =
        [Self::Tram, Self::Gondola, Self::Chair, Self::Mixed, Self::Funitel, Self::Drag, Self::Goods];
    /// Its rope goes round a wheel at both ends, with all that hangs on it.
    pub fn goes_round(self) -> bool {
        matches!(self, Self::Gondola | Self::Chair | Self::Mixed | Self::Drag)
    }
    /// Two in three lines are such, and nobody looks for them from afar.
    pub fn is_slim(self) -> bool {
        self >= Self::Drag
    }
}
/// What the rope lies on: a station; one round mast, one of a lattice, two legs with a beam; the rock, without a mast. `Bend`: it
/// changes its direction or its slope and nothing stands there, as in a station before its building.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub enum On {
    Station,
    Tube,
    Lattice,
    Portal,
    Rock,
    Bend,
}
impl On {
    const ALL: [Self; 6] = [Self::Station, Self::Tube, Self::Lattice, Self::Portal, Self::Rock, Self::Bend];
    pub fn is_mast(self) -> bool {
        matches!(self, Self::Tube | Self::Lattice | Self::Portal)
    }
}

/// - `id`: the same in every edition of the file. `gauge`: metres between the middles of the two directions' ropes, 0: there is
///   one direction only. `ropes`: that carry, for each direction. `spots`: of the file's, from the lower to the upper station
#[derive(Clone, Debug, PartialEq)]
pub struct Line {
    pub kind: Kind,
    pub id: u32,
    pub gauge: f64,
    pub ropes: u8,
    pub spots: std::ops::Range<usize>,
}
/// Both stations, those between them, and each support. Heights are in decimetres.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Spot {
    /// Longitude and latitude in 2 millionths of a degree, and the land there above the sea.
    pub at: I64Vec3,
    /// Above the sea: where the rope lies on the support, and in a station where the cabin hangs from.
    pub rope: i64,
    pub on: On,
    /// How much the rope hangs below the straight line in the middle between this spot and the next one; 0 at the last.
    pub sag: i64,
    /// How far the foot of the mast stands from its head, towards the upper station +: masts stand about square to the rope, not
    /// upright. `at` is straight below the head, `foot` the land where the foot stands.
    pub lean: i64,
    pub foot: i64,
}
#[derive(Clone, Debug, Default, PartialEq)]
pub struct File {
    pub lines: Vec<Line>,
    pub spots: Vec<Spot>,
}

const VERSION: u32 = 2;
/// How the file counts (`scripts/cableway_file.py` writes it with the same, to the last bit): places in 2 millionths of a degree,
/// heights in decimetres, and what can be calculated only by how far it is off. A degree to the east for one to the north; metres
/// of a unit to the north; how much masts lean, of the rope's slope on them.
const UNIT: f64 = 5e5;
const ACROSS: f64 = 0.6845;
const METRES: f64 = 0.22239;
const LEAN: f64 = 0.55;

/// To the next whole number; far out for what is none.
fn whole(v: f64) -> i64 {
    let far = 2_f64.powi(50);
    (v + 0.5).floor().clamp(-far, far) as i64
}
/// Metres from one spot to another.
fn along(a: I64Vec3, b: I64Vec3) -> DVec3 {
    (b - a).as_dvec3() * DVec3::new(ACROSS * METRES, METRES, 0.1)
}
/// What a rope hangs between two places by its weight for each metre over its pull (1e-7/m).
fn sag(a: I64Vec3, b: I64Vec3, pull: i64) -> i64 {
    let d = along(a, b);
    whole(pull as f64 * 1e-7 * (d.x * d.x + d.y * d.y + d.z * d.z) / 8. * 10.)
}
/// How far a mast's foot usually is from its head: a part of the rope's slope in the middle, for its height.
fn lean(a: I64Vec3, s: I64Vec3, b: I64Vec3, foot: i64) -> i64 {
    let slope = |d: DVec3| d.z / (d.x * d.x + d.y * d.y).sqrt().max(1.);
    let (m, n) = (slope(along(a, s)), slope(along(s, b)));
    let (p, q) = ((1. + m * m).sqrt(), (1. + n * n).sqrt());
    whole(LEAN * (m * q + n * p) / (p + q) * (s.z - foot) as f64)
}
/// Round Switzerland and its heights, as the file counts.
fn is_there(p: I64Vec3) -> bool {
    p.cmpge(I64Vec3::new(2_500_000, 22_500_000, 0)).all() && p.cmple(I64Vec3::new(6_000_000, 24_000_000, 50_000)).all()
}

impl File {
    /// `None`: not such a file, or a damaged one.
    pub fn read(file: &[u8]) -> Option<Self> {
        let word = |at: usize| Some(u32::from_le_bytes(file.get(at..at + 4)?.try_into().ok()?));
        let size = word(8)? as usize;
        if file.get(..4)? != b"SNCW" || word(4)? != VERSION || !(9..8 << 20).contains(&size) {
            return None;
        }
        Self::unpacked(&crate::xz(&file[12..], size)?)
    }

    /// The columns: how many spots each line has; kind (+ 128: measured); id; lower and upper stop; gauge; ropes; vehicles;
    /// persons; the pull; the names; the lower station as the step from the one of the line before, and the upper one's as the
    /// step from the lower one's. Of each spot between the stations: how far along the straight line it is, across it, and the
    /// land. Of all: what it is, the rope over the land, and what sag, foot and lean are more than is calculated.
    fn unpacked(raw: &[u8]) -> Option<Self> {
        let (head, mut c) = Columns::new(raw, 2);
        let (n, m) = (head[0], head[1]);
        if c.broken || !(1..1 << 14).contains(&n) || !(2 * n..1 << 18).contains(&m) {
            return None;
        }
        let column = |c: &mut Columns, count, one: fn(&mut Columns) -> i64| -> Vec<i64> {
            c.next();
            (0..count).map(|_| one(c)).collect()
        };
        type One = fn(&mut Columns) -> i64;
        let (byte, word): (One, One) = (|c| c.byte().into(), |c| c.word().into());
        let (number, signed): (One, One) = (|c| c.number(), |c| c.signed());
        let [counts, kinds, ids] = [number, byte, word].map(|f| column(&mut c, n, f));
        let stops = [number; 2].map(|f| column(&mut c, n, f));
        let [gauges, ropes, cabins, seats, pulls] =
            [number, byte, number, number, number].map(|f| column(&mut c, n, f));
        c.next();
        let names = c.rest().split(|b| *b == b'\n').count();
        let ends = [signed; 6].map(|f| column(&mut c, n, f));
        let [ways, beside, land] = [signed; 3].map(|f| column(&mut c, m - 2 * n, f));
        let [what, over, sags, feet, leans] = [byte, signed, signed, signed, signed].map(|f| column(&mut c, m, f));
        // (a damaged file may well unpack: what no cableway can have is not calculated with)
        let all = |of: &[i64], low: i64, high: i64| of.iter().all(|v| (low..=high).contains(v));
        if !c.is_done()
            || names != n
            || !all(&counts, 2, m as i64)
            || counts.iter().sum::<i64>() != m as i64
            || !stops.iter().all(|s| all(s, 0, 1 << 24))
            || !all(&gauges, 0, 5000)
            || !all(&cabins, 0, 2000)
            || !all(&seats, 0, 2000)
            || !all(&pulls, 0, 100_000)
            || !all(&over, -500, 5000)
            || !all(&feet, -1000, 1000)
        {
            return None;
        }
        let mut out = Self { lines: Vec::with_capacity(n), spots: Vec::with_capacity(m) };
        let (mut first, mut mid) = (I64Vec3::ZERO, 0);
        for i in 0..n {
            let step = |k: usize| I64Vec3::new(ends[k][i], ends[k + 1][i], ends[k + 2][i]);
            first += step(0);
            let (last, start, count) = (first + step(3), out.spots.len(), counts[i] as usize);
            let kind = *Kind::ALL.get((kinds[i] & 127) as usize)?;
            if !is_there(first) || !is_there(last) || !(1..5).contains(&ropes[i]) {
                return None;
            }
            // The places: along the straight line from station to station, and beside it.
            let way = DVec2::new((last.x - first.x) as f64 * ACROSS, (last.y - first.y) as f64);
            let long = (way.x * way.x + way.y * way.y).sqrt().max(1.);
            let (e, u) = (way.x / long, way.y / long);
            let mut places = vec![first];
            let mut at = I64Vec2::ZERO;
            for k in mid..mid + count - 2 {
                let before = places[places.len() - 1].z;
                let straight = whole(((last.z - before) as f64 * ways[k] as f64) / (long - at.x as f64).max(1.));
                at += I64Vec2::new(ways[k], beside[k]);
                let (x, y) = (at.x as f64, at.y as f64);
                let p = I64Vec3::new(
                    first.x + whole((e * x - u * y) / ACROSS),
                    first.y + whole(u * x + e * y),
                    land[k] + before + straight,
                );
                if !is_there(p) {
                    return None;
                }
                places.push(p);
            }
            places.push(last);
            mid += count - 2;
            // The rope on them, and the masts.
            let top: Vec<_> =
                places.iter().zip(&over[start..]).map(|(p, over)| I64Vec3::new(p.x, p.y, p.z + over)).collect();
            for (j, p) in places.iter().enumerate() {
                let (k, is_end) = (start + j, j == 0 || j == count - 1);
                let on = *On::ALL.get(what[k] as usize).filter(|on| !is_end || **on == On::Station)?;
                let foot = p.z + feet[k];
                let sag = if j == count - 1 { 0 } else { sags[k] + sag(top[j], top[j + 1], pulls[i]) };
                let usual =
                    if on.is_mast() && !kind.is_slim() { lean(top[j - 1], top[j], top[j + 1], foot) } else { 0 };
                let lean = leans[k] + usual;
                if !(0..=5000).contains(&sag) || !(-1000..=1000).contains(&lean) {
                    return None;
                }
                out.spots.push(Spot { at: *p, rope: top[j].z, on, sag, lean, foot });
            }
            let (id, gauge) = (ids[i] as u32, gauges[i] as f64 / 100.);
            out.lines.push(Line { kind, id, gauge, ropes: ropes[i] as u8, spots: start..start + count });
        }
        Some(out)
    }
}

/// How high the land is under each of the four legs of a tower (`cableway-feet.txt`): `File` has it in the middle between them
/// only. By the tower's place as the file counts; metres above the land in the middle, for the legs back left, back right, front
/// right and front left, looking up the line.
#[derive(Default)]
pub struct Feet(rustc_hash::FxHashMap<[i64; 2], [f64; 4]>);
impl Feet {
    /// What is damaged is left out: none is further above or below than 60 m.
    pub fn read(text: &str) -> Self {
        let one = |line: &str| {
            let [x, y, legs @ ..]: [f64; 6] = numbers(line.split(' '))?;
            let is_good = x.abs() < 180. && y.abs() < 85. && legs.iter().all(|v| v.abs() <= 600.);
            is_good.then(|| (Self::key(DVec2::new(x, y)), legs.map(|v| v / 10.)))
        };
        Self(text.lines().filter_map(one).collect())
    }
    fn key(place: DVec2) -> [i64; 2] {
        [place.x, place.y].map(|v| (v * UNIT).round() as i64)
    }
    pub fn under(&self, place: DVec2) -> Option<[f64; 4]> {
        self.0.get(&Self::key(place)).copied()
    }
}

/// A hall over the end of a cableway that swissBUILDINGS3D does not have yet (`cableway-halls.txt`): walls and a flat roof on its
/// outline, open where the ropes go in, made of the same bars as the masts.
#[derive(Clone, Debug)]
pub struct Hall {
    /// Its middle in degrees; metres above the sea of what `Bar`'s heights are counted from (it lies under the land); metres it
    /// reaches from its middle, and its height.
    pub middle: DVec2,
    pub floor: f64,
    pub wide: f64,
    pub high: f64,
    pub bars: Vec<Bar>,
}
/// From one place to another, metres east, north and up from the hall's middle; half of its width and of its height.
#[derive(Clone, Copy, Debug)]
pub struct Bar {
    pub ends: [DVec3; 2],
    pub half: DVec2,
    pub tone: u8,
}
impl Hall {
    /// The halls of a text; what is damaged is left out, and the bars of a damaged hall go with it.
    pub fn read(text: &str) -> Vec<Self> {
        let mut out: Vec<Self> = vec![];
        let mut is_good = false;
        for line in text.lines().filter(|l| !l.starts_with('#')) {
            if let Some(rest) = line.strip_prefix("hall ") {
                let all: Option<[f64; 5]> = numbers(rest.split(' ').take(5));
                let hall = all.map(|[x, y, floor, wide, high]| Self {
                    middle: DVec2::new(x, y),
                    floor,
                    wide,
                    high,
                    bars: vec![],
                });
                let hall = hall.filter(|h| {
                    h.middle.x.abs() < 180.
                        && h.middle.y.abs() < 85.
                        && (-500. ..10_000.).contains(&h.floor)
                        && (0. ..500.).contains(&h.wide)
                        && (0. ..200.).contains(&h.high)
                });
                is_good = hall.is_some();
                out.extend(hall);
            } else if let Some(hall) = out.last_mut().filter(|_| is_good) {
                let Some([a, b, c, d, e, f, x, y, tone]): Option<[f64; 9]> = numbers(line.split(' ')) else { continue };
                let (ends, half) = ([DVec3::new(a, b, c), DVec3::new(d, e, f)], DVec2::new(x, y));
                let is_near = [a, b, c, d, e, f, x, y].iter().all(|v| v.abs() < 500.) && half.cmpgt(DVec2::ZERO).all();
                // (one without a length has no direction)
                if is_near && [0., 1., 2.].contains(&tone) && ends[0].distance(ends[1]) > 0.01 {
                    hall.bars.push(Bar { ends, half, tone: tone as u8 });
                }
            }
        }
        out
    }
}
/// So many numbers, and nothing else.
fn numbers<'a, const N: usize>(parts: impl Iterator<Item = &'a str>) -> Option<[f64; N]> {
    let all: Vec<f64> = parts.map(|p| p.parse().ok()).collect::<Option<_>>()?;
    all.try_into().ok()
}
