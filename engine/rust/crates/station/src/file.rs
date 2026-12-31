//! All stations of the country in one file: a head, a table of where each stands and where its data is, the buildings they
//! have themselves, and then each packed by itself. So one is read without the others.
use glam::{Vec3, Vec4};
use std::io::Read;
use std::ops::Range;

/// Bytes of the head, and of a line of each table.
pub const HEAD: usize = 32;
const ROW: usize = 64;
const ID: usize = 10;

/// What the first bytes of a file say of the rest.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Head {
    count: usize,
    ids: usize,
    /// Metres of one step.
    pub step: f32,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Row {
    /// Longitude and latitude.
    pub place: [f64; 2],
    /// Metres above the sea its heights are counted from.
    pub level: f32,
    /// How far it reaches from its middle, and its lowest and highest point over `level`, metres.
    pub reach: f32,
    pub low: f32,
    pub high: f32,
    /// Of the stop: the UIC number.
    pub number: u32,
    /// Where in the file it is.
    pub at: Range<u64>,
}

pub struct Index {
    pub rows: Vec<Row>,
    /// swisstopo's buildings that stations have themselves (the first 48 bits of their number), and which station has each.
    pub own: Vec<(u64, u32)>,
}

fn bytes<const N: usize>(from: &[u8], at: usize) -> Option<[u8; N]> {
    from.get(at..at + N)?.try_into().ok()
}
fn u32_at(from: &[u8], at: usize) -> Option<u32> {
    bytes(from, at).map(u32::from_le_bytes)
}
fn f32_at(from: &[u8], at: usize) -> Option<f32> {
    bytes(from, at).map(f32::from_le_bytes).filter(|v| v.is_finite())
}

impl Head {
    pub fn read(file: &[u8]) -> Option<Self> {
        let n = |at| u32_at(file, at);
        let (count, ids, step) = (n(8)? as usize, n(12)? as usize, f32_at(file, 20)?);
        let is_ours = n(0)? == 0x3154_5353 && n(4)? == 2;
        (is_ours && count < 100_000 && ids < 1_000_000 && step > 0.).then_some(Self { count, ids, step })
    }
    /// Where the tables are.
    pub fn tables(&self) -> Range<u64> {
        HEAD as u64..(HEAD + self.count * ROW + self.ids * ID) as u64
    }
    pub fn index(&self, tables: &[u8]) -> Option<Index> {
        let row = |t: &[u8]| {
            let at = u64::from(u32_at(t, 32)?);
            let place = [bytes(t, 0).map(f64::from_le_bytes)?, bytes(t, 8).map(f64::from_le_bytes)?];
            (place[0].abs() <= 180. && place[1].abs() <= 85.).then_some(())?;
            Some(Row {
                place,
                level: f32_at(t, 16)?,
                reach: f32_at(t, 20)?,
                low: f32_at(t, 24)?,
                high: f32_at(t, 28)?,
                number: u32_at(t, 44)?,
                at: at..at + u64::from(u32_at(t, 36)?),
            })
        };
        let id = |t: &[u8]| {
            let of = u32_at(t, 6).filter(|r| (*r as usize) < self.count)?;
            Some((u64::from(u32_at(t, 0)?) | u64::from(u16::from_le_bytes(bytes(t, 4)?)) << 32, of))
        };
        let (rows, ids) = tables.split_at_checked(self.count * ROW)?;
        let ids = ids.get(..self.ids * ID)?;
        Some(Index {
            rows: rows.chunks_exact(ROW).map(row).collect::<Option<_>>()?,
            own: ids.chunks_exact(ID).map(id).collect::<Option<_>>()?,
        })
    }
}

/// What a station is made of. Metres round its middle (x to the east, y to the north), heights over its `level`.
#[derive(Clone, Debug, Default)]
pub struct Plan {
    pub name: String,
    pub tracks: Vec<Track>,
    pub platforms: Vec<Platform>,
    pub bodies: Vec<Body>,
    pub flights: Vec<Flight>,
    pub lifts: Vec<Lift>,
    pub decks: Vec<Deck>,
    pub masts: Vec<Mast>,
    pub things: Vec<Thing>,
    /// Ballast between the tracks of one group and up to the platforms: points, and triangles over them.
    pub beds: Vec<(Vec<Vec3>, Vec<u32>)>,
    pub piers: Vec<Pier>,
}
#[derive(Clone, Debug)]
pub struct Track {
    /// The middle between the rails, at the height of their heads.
    pub line: Vec<Vec3>,
    pub gauge: f32,
    pub on_bridge: bool,
    pub rack: bool,
    pub in_street: bool,
    /// Where its wire hangs, metres along it: not where a roof is.
    pub wires: Vec<[f32; 2]>,
    /// Its beginning or its end is only where the station's piece of it ends.
    pub fades: [bool; 2],
}
#[derive(Clone, Debug)]
pub struct Platform {
    /// The outline, then the holes; heights are the surface's.
    pub rings: Vec<Vec<Vec3>>,
    pub corners: Vec<u32>,
    /// For each edge, ring after ring: whether a track lies along it.
    pub kerbs: Vec<bool>,
    /// How far it is over the rail, and how far down its outer walls go: to the land where that is lower.
    pub over: f32,
    pub deep: f32,
}
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum BodyKind {
    Roof,
    Hall,
    House,
    Glass,
    Skylight,
}
#[derive(Clone, Debug)]
pub struct Body {
    pub kind: BodyKind,
    /// The number of swisstopo's building it is, or 0.
    pub key: u64,
    pub points: Vec<Vec3>,
    pub corners: Vec<u32>,
    /// Where each stands, and how long it is.
    pub columns: Vec<Vec4>,
}
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum FlightKind {
    Stairs,
    Escalator,
    Ramp,
}
#[derive(Clone, Debug)]
pub struct Flight {
    pub kind: FlightKind,
    /// From the top down.
    pub line: Vec<Vec3>,
    pub width: f32,
    pub steps: u32,
    /// It goes under the ground: one looks into it from above.
    pub is_well: bool,
}
#[derive(Clone, Copy, Debug)]
pub struct Lift {
    pub at: Vec3,
    /// How far it goes over where it stands, 0: only down.
    pub up: f32,
    pub turn: f32,
}
#[derive(Clone, Debug)]
pub struct Deck {
    pub line: Vec<Vec3>,
    pub width: f32,
}
#[derive(Clone, Copy, Debug)]
pub struct Mast {
    pub at: Vec3,
    pub turn: f32,
    /// How far its arm goes over the tracks, 0: none (the far foot of a portal).
    pub reach: f32,
    pub height: f32,
}
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ThingKind {
    Number,
    Sector,
    Name,
    Clock,
    Machine,
    Bench,
    Shelter,
    Buffer,
    Stop,
}
#[derive(Clone, Debug)]
pub struct Thing {
    pub kind: ThingKind,
    pub at: Vec3,
    pub turn: f32,
    pub text: String,
    pub size: f32,
}
/// What a bridge, or a platform on one, stands on. `turn`: along the track; `wide`: across it.
#[derive(Clone, Copy, Debug)]
pub struct Pier {
    pub at: Vec3,
    pub height: f32,
    pub turn: f32,
    pub wide: f32,
}

/// Whole numbers one after the other.
struct Reader<'a> {
    bytes: &'a [u8],
    step: f32,
}
impl Reader<'_> {
    fn n(&mut self) -> Option<u64> {
        let mut v = 0;
        for shift in (0..56).step_by(7) {
            let (b, rest) = self.bytes.split_first()?;
            self.bytes = rest;
            v |= u64::from(b & 127) << shift;
            if *b < 128 {
                return Some(v);
            }
        }
        None
    }
    fn z(&mut self) -> Option<i64> {
        let v = self.n()? as i64;
        Some(if v & 1 == 0 { v / 2 } else { -(v / 2) - 1 })
    }
    /// How many things follow, each of at least one byte.
    fn count(&mut self) -> Option<usize> {
        let n = self.n()? as usize;
        (n <= self.bytes.len()).then_some(n)
    }
    fn metres(&mut self) -> Option<f32> {
        Some(self.n()? as f32 / 100.)
    }
    /// Radians from the east, against the clock.
    fn turn(&mut self) -> Option<f32> {
        Some(self.n()? as f32 / 1024. * std::f32::consts::TAU)
    }
    fn text(&mut self) -> Option<String> {
        let n = self.count()?;
        let (text, rest) = self.bytes.split_at(n);
        self.bytes = rest;
        Some(String::from_utf8_lossy(text).into_owned())
    }
    fn some_points(&mut self, n: usize) -> Option<Vec<Vec3>> {
        let mut p = [0i64; 3];
        let point = |_| {
            for v in &mut p {
                *v = v.checked_add(self.z()?)?;
            }
            Some(Vec3::from(p.map(|v| v as f32)) * self.step)
        };
        (0..n).map(point).collect()
    }
    fn points(&mut self) -> Option<Vec<Vec3>> {
        let n = self.count()?;
        self.some_points(n)
    }
    /// Triangles over `limit` corners.
    fn corners(&mut self, limit: usize) -> Option<Vec<u32>> {
        let n = self.count()? * 3;
        let mut v = 0i64;
        let corner = |_| {
            v = v.checked_add(self.z()?)?;
            (v >= 0 && v < limit as i64).then_some(v as u32)
        };
        (0..n).map(corner).collect()
    }
    fn all<T>(&mut self, one: impl Fn(&mut Self) -> Option<T>) -> Option<Vec<T>> {
        (0..self.count()?).map(|_| one(self)).collect()
    }
    /// The same of things whose places come first, all together.
    fn placed<T>(&mut self, one: impl Fn(&mut Self, Vec3) -> Option<T>) -> Option<Vec<T>> {
        if self.count()? == 0 {
            return Some(vec![]);
        }
        self.points()?.into_iter().map(|p| one(self, p)).collect()
    }
}

/// So many bytes a station is at most.
const MOST: u64 = 1 << 24;

impl Plan {
    /// - `packed`: what lies at `Row::at`. `None`: it is damaged.
    pub fn read(packed: &[u8], step: f32) -> Option<Self> {
        let mut raw = vec![];
        flate2::read::DeflateDecoder::new(packed).take(MOST).read_to_end(&mut raw).ok()?;
        let mut r = Reader { bytes: &raw, step };
        let plan = Self {
            name: r.text()?,
            tracks: r.all(track)?,
            platforms: r.all(platform)?,
            bodies: r.all(body)?,
            flights: r.all(flight)?,
            lifts: r.all(|r| Some(Lift { at: *r.points()?.first()?, up: r.metres()?, turn: r.turn()? }))?,
            decks: r.all(|r| {
                let width = r.metres()?;
                r.n()?; // (whether it has a roof, which is a body of its own)
                Some(Deck { line: r.points()?, width })
            })?,
            masts: r
                .placed(|r, at| Some(Mast { at, turn: r.turn()?, reach: r.metres()?, height: r.metres()? }))?,
            things: things(&mut r)?,
            beds: r.all(|r| {
                let points = r.points()?;
                let corners = r.corners(points.len())?;
                Some((points, corners))
            })?,
            piers: r
                .placed(|r, at| Some(Pier { at, height: r.metres()?, turn: r.turn()?, wide: r.metres()? }))?,
        };
        r.bytes.is_empty().then_some(plan)
    }
}

fn track(r: &mut Reader) -> Option<Track> {
    let (gauge, f, line) = (r.metres()?, r.n()?, r.points()?);
    let wire = |r: &mut Reader| {
        let from = r.n()? as f32 / 10.;
        Some([from, from + r.n()? as f32 / 10.])
    };
    Some(Track {
        line,
        gauge,
        on_bridge: f & 3 == 1,
        rack: f & 8 != 0,
        in_street: f & 32 != 0,
        wires: if f & 256 == 0 { vec![] } else { r.all(wire)? },
        fades: [f & 64 != 0, f & 128 != 0],
    })
}
fn platform(r: &mut Reader) -> Option<Platform> {
    let (over, deep, rings) = (r.metres()?, r.metres()?, r.all(Reader::points)?);
    let n = rings.iter().map(Vec::len).sum();
    // (how many edges in a row have none, then how many have one, and so on)
    let mut kerbs = Vec::with_capacity(n);
    for (i, long) in r.all(Reader::n)?.into_iter().enumerate() {
        let to = kerbs.len().checked_add(long as usize).filter(|to| *to <= n)?;
        kerbs.resize(to, i % 2 == 1);
    }
    kerbs.resize(n, false);
    Some(Platform { rings, corners: r.corners(n)?, kerbs, over, deep })
}
fn body(r: &mut Reader) -> Option<Body> {
    use BodyKind::*;
    let kind = *[Roof, Hall, House, Glass, Skylight].get(r.n()? as usize)?;
    let (key, points) = (r.n()?, r.points()?);
    let corners = r.corners(points.len())?;
    let n = r.count()?;
    let feet = r.some_points(n)?;
    let columns = feet.into_iter().map(|p| Some(p.extend(r.n()? as f32 * r.step))).collect::<Option<_>>()?;
    Some(Body { kind, key, points, corners, columns })
}
fn flight(r: &mut Reader) -> Option<Flight> {
    use FlightKind::*;
    let (f, width, steps) = (r.n()?, r.metres()?, r.n()? as u32);
    let kind = *[Stairs, Escalator, Ramp].get((f & 3) as usize)?;
    Some(Flight { kind, line: r.points()?, width, steps, is_well: f & 4 != 0 })
}
fn things(r: &mut Reader) -> Option<Vec<Thing>> {
    use ThingKind::*;
    let words = r.all(Reader::text)?;
    r.placed(|r, at| {
        let kind =
            *[Number, Sector, Name, Clock, Machine, Bench, Shelter, Buffer, Stop].get(r.n()? as usize)?;
        let turn = r.turn()?;
        Some(Thing { kind, at, turn, text: words.get(r.n()? as usize)?.clone(), size: r.metres()? })
    })
}
