//! The decks of all bridges of Switzerland (`apps/ios/scripts/make-bridges.py` makes the file from swisstopo's swissTLM3D and
//! tells what is in it): for the bridges that are drawn, and for the height of what runs on them.
use crate::columns::{unpack, Columns};
use glam::{DVec2, IVec2, IVec3};
use rustc_hash::FxHashMap;
use serde::{Deserialize, Serialize};
use std::ops::Range;

/// What runs on it.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[repr(u8)]
pub enum Way {
    Rail,
    Narrow,
    Motorway,
    Road,
    Lane,
    Path,
    Stairs,
    Tram,
}
/// Several of them, a bit each.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Ways(u8);
impl Ways {
    pub const RAILS: Self = Self(1 << 0 | 1 << 1 | 1 << 7);
    pub const ROADS: Self = Self(1 << 2 | 1 << 3 | 1 << 4);
    pub const PATHS: Self = Self(1 << 5 | 1 << 6 | 1 << 4 | 1 << 3);
    pub fn has(self, w: Way) -> bool {
        self.0 >> w as u8 & 1 == 1
    }
}
impl Way {
    pub const ALL: [Self; 8] =
        [Self::Rail, Self::Narrow, Self::Motorway, Self::Road, Self::Lane, Self::Path, Self::Stairs, Self::Tram];
    /// On foot only.
    pub fn is_walked(self) -> bool {
        matches!(self, Self::Path | Self::Stairs)
    }
    /// A carriageway: those open into each other where they meet.
    pub fn is_road(self) -> bool {
        Ways::ROADS.has(self)
    }
}

/// (a dam is no bridge: the track between two of them, where the land's model has it too low. Nor is a ramp: the way behind an
/// abutment, up on a bank which that model lacks or has too low, from the bridge's end to where the land has come up to it.
/// Both are closed down to the land, a ramp with sloping sides.)
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[repr(u8)]
pub enum Structure {
    Plain,
    Beam,
    Arch,
    Truss,
    Suspension,
    Cable,
    Dam,
    Ramp,
}
impl Structure {
    const ALL: [Self; 8] =
        [Self::Plain, Self::Beam, Self::Arch, Self::Truss, Self::Suspension, Self::Cable, Self::Dam, Self::Ramp];
    pub fn is_bank(self) -> bool {
        matches!(self, Self::Dam | Self::Ramp)
    }
}

/// One line of the survey: a track, a carriageway, a footpath.
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Piece {
    /// Its number in the country's file.
    pub number: u32,
    pub way: Way,
    pub structure: Structure,
    /// Another piece goes on at its first and at its last end; where none does, the land begins.
    pub goes_on: [bool; 2],
    /// Metres.
    pub width: f64,
    /// The first eight digits of swisstopo's UUID.
    pub id: u32,
    /// What it lies on with others beside it; none: on its own.
    pub body: Option<usize>,
    pub points: Range<usize>,
    /// No map calls it a bridge: a part of a way that hangs over the land, since the survey has the road below as an
    /// underpass (Feldstrasse in Zug).
    pub is_cut: bool,
    /// A funicular's: its ends stay as high as they are measured, for its cars keep to the track and not to the land.
    pub is_funicular: bool,
    /// Metres its slab reaches beyond `width` to the left and to the right: to the survey's outline of the bridge where that
    /// is known, with its footways and parapets; else the usual ones of its kind.
    pub margins: DVec2,
    /// Metres the road is wide as the ground's picture has it where it goes on on the land; 0: as wide as the deck.
    pub painted: f64,
    /// What holds it, for one on its own. None: not known, it gets the usual spans; one that needs no pier has a `Build`
    /// without supports.
    pub build: Option<usize>,
}
/// What several pieces side by side lie on.
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Body {
    pub structure: Structure,
    pub goes_on: [bool; 2],
    pub points: Range<usize>,
    pub is_funicular: bool,
    pub build: Option<usize>,
}
/// How a bridge stands: of a body, or of a piece on its own.
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Build {
    /// Its arch or its truss stands over the deck, and the deck runs through it; else it is under the deck.
    pub is_above: bool,
    /// Metres from the top to the bottom of its truss or its beams; 0: not known.
    pub depth: f64,
    /// In the order in which they come along the line. None: it spans from one end to the other. Several may be side by side.
    pub supports: Range<usize>,
}
/// `Pier`: from the land to the deck; of a bridge of arches there is an arch between each and the next one. `Foot`: where a
/// single great arch begins or ends: two that follow each other are the two feet of one arch, and piers between them stand on
/// that. `Pylon`: a pier that goes on over the deck and holds its ropes.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Default, Serialize, Deserialize)]
pub enum Hold {
    #[default]
    Pier,
    Foot,
    Pylon,
}
#[derive(Clone, Copy, Debug, Default, Serialize, Deserialize)]
pub struct Support {
    pub kind: Hold,
    pub is_round: bool,
    /// Metres along the line from its first point, and to the right of it (to the left: below 0).
    pub at: f64,
    pub beside: f64,
    /// Metres it is thick along the line and wide across it; 0: not known, the usual ones. Without a width and beside the
    /// middle by nothing it stands for as many side by side as such a deck needs.
    pub long: f64,
    pub wide: f64,
    /// It stands turned by so much against the line: radians, seen from above against the clock.
    pub turn: f64,
    /// A pylon: metres above the deck. A foot: metres under the deck where the arch begins; 0: at the land.
    pub high: f64,
}

/// Quarters of a millionth of a degree to the east and to the north, and centimetres above the sea.
pub type Point = IVec3;
pub const UNITS: f64 = 4e6;
/// Longitude and latitude, degrees.
pub fn place(p: Point) -> DVec2 {
    p.truncate().as_dvec2() / UNITS
}

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
pub struct File {
    pub pieces: Vec<Piece>,
    pub bodies: Vec<Body>,
    pub points: Vec<Point>,
    pub spines: Vec<Point>,
    /// Centimetres a body reaches to the left and to the right of its line.
    pub sides: Vec<IVec2>,
    pub builds: Vec<Build>,
    pub supports: Vec<Support>,
}

const VERSION: u32 = 3;
/// What there can be: round Switzerland and the heights of its land, as `Point` counts.
const THERE: [std::ops::RangeInclusive<i64>; 3] =
    [5 * 4_000_000..=12 * 4_000_000, 45 * 4_000_000..=48 * 4_000_000, 0..=500_000];
/// Centimetres of a width; decimetres along a bridge, and of a pylon or down to an arch's foot.
const WIDEST: i64 = 10_000;
const LONGEST: i64 = 100_000;
const TALLEST: i64 = 3_000;

fn lines(n: usize, c: &mut Columns<'_>, right: &mut bool) -> Vec<Point> {
    let mut out = vec![IVec3::ZERO; n];
    for (axis, there) in THERE.iter().enumerate() {
        c.next();
        let mut v = 0;
        for p in &mut out {
            v += c.signed();
            *right &= there.contains(&v);
            p[axis] = v as i32;
        }
    }
    out
}
/// Ranges one after the other, from how long each is.
fn ranges(n: usize, c: &mut Columns<'_>) -> Option<Vec<Range<usize>>> {
    let mut at = 0;
    c.next();
    let one = |_| {
        let k = c.number() as usize;
        at += k;
        (k > 1).then(|| at - k..at)
    };
    let out = (0..n).map(one).collect::<Option<Vec<_>>>()?;
    (at < 1 << 23 && !c.broken).then_some(out)
}
fn ends(b: u8) -> [bool; 2] {
    [b & 16 != 0, b & 32 != 0]
}

impl File {
    /// None: not such a file, or a damaged one.
    pub fn read(file: &[u8]) -> Option<Self> {
        let raw = unpack(file, b"SNBR", VERSION, 64 << 20)?;
        let (head, mut c) = Columns::new(&raw, 2);
        let (n, m) = (head[0], head[1]);
        if c.broken || n == 0 || n >= 1 << 20 || m >= n {
            return None;
        }
        let mut out = Self::default();
        // (a damaged file may well unpack: what no bridge can have is not calculated with)
        let mut right = true;
        let of_pieces = ranges(n, &mut c)?;
        c.next();
        let ways: Vec<_> = (0..n).map(|_| c.byte()).collect();
        c.next();
        let structures: Vec<_> = (0..n).map(|_| c.byte()).collect();
        c.next();
        let widths: Vec<_> = (0..n).map(|_| c.number()).collect();
        c.next();
        let ids: Vec<_> = (0..n).map(|_| c.word()).collect();
        c.next();
        let on: Vec<_> = (0..n).map(|_| c.number() as usize).collect();
        if c.broken || on.iter().any(|b| *b > m) || widths.iter().any(|w| *w > WIDEST) {
            return None;
        }
        let long = of_pieces[n - 1].end;
        for (i, points) in of_pieces.into_iter().enumerate() {
            out.pieces.push(Piece {
                number: i as u32,
                way: *Way::ALL.get(usize::from(ways[i] & 15))?,
                structure: *Structure::ALL.get(usize::from(structures[i] & 127))?,
                goes_on: ends(ways[i]),
                width: widths[i] as f64 / 100.,
                id: ids[i],
                body: on[i].checked_sub(1),
                points,
                is_cut: ways[i] & 64 != 0,
                is_funicular: structures[i] & 128 != 0,
                margins: DVec2::ZERO,
                painted: 0.,
                build: None,
            });
        }
        out.points = lines(long, &mut c, &mut right);
        let of_bodies = ranges(m, &mut c)?;
        let k = of_bodies.last().map_or(0, |r| r.end);
        c.next();
        for points in of_bodies {
            let b = c.byte();
            let structure = *Structure::ALL.get(usize::from(b & 15)).filter(|_| b & 64 == 0)?;
            out.bodies.push(Body { structure, goes_on: ends(b), points, is_funicular: b & 128 != 0, build: None });
        }
        out.spines = lines(k, &mut c, &mut right);
        out.sides = vec![IVec2::ZERO; k];
        for side in 0..2 {
            c.next();
            let mut v = 0;
            for s in &mut out.sides {
                v += c.signed();
                right &= (0..=2 * WIDEST).contains(&v);
                s[side] = v as i32;
            }
        }
        for side in 0..2 {
            c.next();
            out.pieces.iter_mut().for_each(|p| p.margins[side] = f64::from(c.byte()) / 10.);
        }
        c.next();
        out.pieces.iter_mut().for_each(|p| p.painted = f64::from(c.byte()) / 10.);
        (right && out.stands(&mut c)? && c.is_done()).then_some(out)
    }
    /// Reads what holds them: the last columns.
    fn stands(&mut self, c: &mut Columns<'_>) -> Option<bool> {
        c.next();
        let count = c.number() as usize;
        if count > self.pieces.len() + self.bodies.len() {
            return None;
        }
        // (twice the number of a body, or of a piece and one more; each comes once)
        let mut owner = -1;
        let mut one = |_| {
            let by = c.number();
            owner += by;
            (by > 0).then_some(owner as usize)
        };
        let owners = (0..count).map(&mut one).collect::<Option<Vec<_>>>()?;
        c.next();
        let kinds: Vec<_> = (0..count).map(|_| c.byte()).collect();
        c.next();
        let depths: Vec<_> = (0..count).map(|_| c.number()).collect();
        c.next();
        let mut at = 0;
        for (k, o) in owners.into_iter().enumerate() {
            let n = c.number() as usize;
            if c.broken || n >= 1 << 12 || kinds[k] > 3 || depths[k] > TALLEST {
                return None;
            }
            if o & 1 == 1 {
                self.pieces.get_mut(o >> 1)?.build = Some(k);
            } else {
                self.bodies.get_mut(o >> 1)?.build = Some(k);
            }
            let (is_above, depth) = (kinds[k] & 2 != 0, depths[k] as f64 / 10.);
            self.builds.push(Build { is_above, depth, supports: at..at + n });
            at += n;
        }
        if at >= 1 << 20 {
            return None;
        }
        c.next();
        for _ in 0..at {
            let b = c.byte();
            let kind =
                *[Hold::Pier, Hold::Foot, Hold::Pylon].get(usize::from(b & 3)).filter(|_| b & 0b1110_1100 == 0)?;
            self.supports.push(Support { kind, is_round: b & 16 != 0, ..Default::default() });
        }
        let mut right = true;
        let mut metres = |v: i64, most: i64| {
            right &= v.abs() <= most;
            v as f64 / 10.
        };
        c.next();
        for b in &self.builds {
            let mut s = 0;
            for h in &mut self.supports[b.supports.clone()] {
                s = (s + c.number()).min(1 << 20);
                h.at = metres(s, LONGEST);
            }
        }
        c.next();
        self.supports.iter_mut().for_each(|h| h.beside = metres(c.signed(), WIDEST / 10));
        c.next();
        self.supports.iter_mut().for_each(|h| h.long = metres(c.number(), WIDEST / 10));
        c.next();
        self.supports.iter_mut().for_each(|h| h.wide = metres(c.number(), WIDEST / 10));
        c.next();
        // (in steps of two degrees, at most a right angle to either side)
        self.supports.iter_mut().for_each(|h| h.turn = metres(c.signed(), 45) * 10. * std::f64::consts::PI / 90.);
        c.next();
        self.supports.iter_mut().for_each(|h| h.high = metres(c.number(), TALLEST));
        Some(right)
    }

    /// Whether a piece's ends stay as high as they are measured: a funicular's, and what lies on one body with it, or it would
    /// come down through that.
    pub fn stays(&self, i: usize) -> bool {
        let p = &self.pieces[i];
        p.is_funicular || p.body.is_some_and(|b| self.bodies[b].is_funicular)
    }
    /// The first point of a piece, or its last one.
    pub fn tip(&self, i: usize, end: usize) -> Point {
        let r = &self.pieces[i].points;
        self.points[if end == 0 { r.start } else { r.end - 1 }]
    }

    /// Only these pieces, given in their order, with all that belongs to them: another file.
    pub fn part(&self, pieces: &[usize]) -> Self {
        let mut out = Self::default();
        let mut bodies: FxHashMap<usize, usize> = FxHashMap::default();
        let build = |out: &mut Self, b: usize| {
            let b = &self.builds[b];
            let from = out.supports.len();
            out.supports.extend_from_slice(&self.supports[b.supports.clone()]);
            out.builds.push(Build { supports: from..out.supports.len(), ..b.clone() });
            out.builds.len() - 1
        };
        for &i in pieces {
            let mut p = self.pieces[i].clone();
            let from = out.points.len();
            out.points.extend_from_slice(&self.points[p.points.clone()]);
            p.points = from..out.points.len();
            p.build = p.build.map(|b| build(&mut out, b));
            p.body = p.body.map(|b| {
                *bodies.entry(b).or_insert_with(|| {
                    let mut body = self.bodies[b].clone();
                    let from = out.spines.len();
                    out.spines.extend_from_slice(&self.spines[body.points.clone()]);
                    out.sides.extend_from_slice(&self.sides[body.points.clone()]);
                    body.points = from..out.spines.len();
                    body.build = body.build.map(|b| build(&mut out, b));
                    out.bodies.push(body);
                    out.bodies.len() - 1
                })
            });
            out.pieces.push(p);
        }
        out
    }
}
