//! What the file of the tunnels has.
use crate::columns::{unpack, Columns};
use glam::{DVec2, DVec3, DVec4, IVec2, IVec3, Vec3Swizzles as _, Vec4Swizzles as _};
use serde::{Deserialize, Serialize};
use std::ops::Range;

/// What goes in.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[repr(u8)]
pub enum Way {
    Rail,
    Narrow,
    Motorway,
    Road,
    Lane,
    Path,
}
impl Way {
    pub fn is_rail(self) -> bool {
        matches!(self, Self::Rail | Self::Narrow)
    }
    fn of(v: i64) -> Option<Self> {
        [Self::Rail, Self::Narrow, Self::Motorway, Self::Road, Self::Lane, Self::Path].get(v as usize).copied()
    }
}

/// Longitude and latitude in degrees of a place in quarters of a millionth of one.
pub fn degrees(p: IVec2) -> DVec2 {
    p.as_dvec2() / 4e6
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Front {
    pub at: IVec2,
    /// Metres above the sea of its floor.
    pub sea: f64,
    pub right: DVec2,
    /// Metres above the floor: the wall's top, and the top at its two ends; and how far it reaches there.
    pub top: f64,
    pub ends: [f64; 2],
    pub ends_up: [f64; 2],
    /// Metres behind it up to which the land is lower than the wall's top: that is filled up.
    pub fill: f64,
    pub wings: Range<usize>,
    pub holes: Range<usize>,
}
impl Front {
    /// Into the mountain.
    pub fn inward(&self) -> DVec2 {
        self.right.perp()
    }
    pub fn place(&self) -> DVec2 {
        degrees(self.at)
    }
}
/// A wall that holds the slope beside the way in: from the front outwards, and its top there.
#[derive(Clone, Copy, Debug, Serialize, Deserialize)]
pub struct Wing {
    pub from: DVec3,
    pub to: DVec3,
}
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Hole {
    pub way: Way,
    pub is_arch: bool,
    /// One sees the other end.
    pub is_through: bool,
    /// A bridge ends right at it, or the land falls away there as under one.
    pub meets_bridge: bool,
    /// The maps have its mouth further out, by up to 220 m, where the land is open.
    pub is_further_in: bool,
    /// It only goes below another way.
    pub is_underpass: bool,
    /// Metres; `deep`: how far behind the front the land takes the tube in.
    pub wide: f64,
    pub high: f64,
    pub deep: f64,
    /// Metres behind the front up to which the land dips below the tube's ceiling here or there: over the tube it is raised. 0:
    /// nowhere.
    pub earth: f64,
    /// From here on the land lies over the way in, and goes.
    pub before: DVec3,
    /// The tracks in it, metres to the right of its middle.
    pub tracks: Range<usize>,
    /// The middle of its floor, from the front inwards; where the tube stands free for longer than one looks in, of all of that.
    pub line: Range<usize>,
}

/// What is beyond an end of a gallery's piece.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub enum End {
    Open,
    More,
    Tunnel,
}
/// A piece of a gallery: a roof over the way, one side or both open. Its places are metres round `at`, too.
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Roof {
    pub way: Way,
    pub at: IVec2,
    pub sea: f64,
    /// To the left, to the right.
    pub is_open: [bool; 2],
    pub ends: [End; 2],
    /// Metres from the floor to the ceiling.
    pub high: f64,
    /// The ways in it, metres to the right of the first.
    pub ways: Vec<f64>,
    pub corners: Range<usize>,
}
impl Roof {
    pub fn place(&self) -> DVec2 {
        degrees(self.at)
    }
}
/// A section of a gallery; between two of them all goes straight.
#[derive(Clone, Copy, Debug, Serialize, Deserialize)]
pub struct Corner {
    /// Its left edge and its right one.
    pub edges: [DVec2; 2],
    /// Metres above the roof's `sea`; metres from the left edge to the middle of the first way; and from the floor to the top of the
    /// roof, at both edges.
    pub floor: f64,
    pub way: f64,
    pub up: [f64; 2],
    /// How high the highest way is that runs right beside either edge, from here to the next section: metres over the floor. None:
    /// none does.
    pub beside: [Option<f64>; 2],
}
impl Corner {
    pub fn middle(&self) -> DVec2 {
        (self.edges[0] + self.edges[1]) / 2.
    }
}

/// A long tunnel of a road, from one mouth to the other: for who goes through it. Or a way that goes over a short tunnel's or an
/// underpass's floor nearly along it, as far as it does: who is on it is not on the floor.
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Passage {
    pub way: Way,
    /// Quarters of a millionth of a degree, east and north, and (of a tunnel) centimetres above the sea.
    pub line: Vec<IVec3>,
}

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
pub struct File {
    pub fronts: Vec<Front>,
    pub wings: Vec<Wing>,
    pub holes: Vec<Hole>,
    pub tracks: Vec<f64>,
    pub points: Vec<DVec3>,
    /// Of each point of a floor: how many metres the ceiling is lower over it than at the front, since the land over it is.
    pub lower: Vec<f64>,
    pub roofs: Vec<Roof>,
    pub corners: Vec<Corner>,
    pub passages: Vec<Passage>,
    pub overs: Vec<Passage>,
}

/// Metres anything of a front may be away from its middle.
const REACH: f64 = 280.;

impl File {
    /// Whether nothing but underpasses goes in there.
    pub fn is_underpass(&self, f: &Front) -> bool {
        self.holes[f.holes.clone()].iter().all(|h| h.is_underpass)
    }

    /// Nothing for anything that is not such a file, or is damaged.
    pub fn read(file: &[u8]) -> Option<Self> {
        let raw = unpack(file, b"SNTN", super::VERSION, 32 << 20)?;
        let (n, mut c) = Columns::new(&raw, 12);
        if c.broken || n.iter().any(|n| *n >= 1 << 20) {
            return None;
        }
        let mut column = |n: usize, is_folded: bool| {
            c.next();
            (0..n).map(|_| if is_folded { c.signed() } else { c.number() }).collect::<Vec<_>>()
        };
        let front = [
            column(n[0], true),
            column(n[0], true),
            column(n[0], true),
            column(n[0], false),
            column(n[0], false),
            column(n[0], false),
            column(n[0], false),
            column(n[0], false),
            column(n[0], false),
            column(n[0], false),
            column(n[0], false),
        ];
        let (wing_at, wing_up) = (column(n[1] * 4, true), column(n[1] * 2, true));
        let hole = [(); 6].map(|()| column(n[2], false));
        let (before, before_up) = (column(n[2] * 2, true), column(n[2], true));
        let beside = column(n[3], true);
        let (way, way_up, way_low) = (column(n[4] * 2, true), column(n[4], true), column(n[4], false));
        let roof = Roofs {
            at: [(); 3].map(|()| column(n[5], true)),
            kind: column(n[5], false),
            high: column(n[5], false),
            many: column(n[5], false),
            ways: column(n[7], true),
            corners: column(n[6] * 4, true),
            floor: column(n[6], true),
            way: column(n[6], false),
            up: column(n[6] * 2, false),
            beside: column(n[6] * 2, false),
        };
        let (through, through_at, through_up) = (column(n[8], false), column(n[9] * 2, true), column(n[9], true));
        let (over, over_at) = (column(n[10], false), column(n[11] * 2, true));
        if !c.is_done() {
            return None;
        }

        let mut out = Self { tracks: beside.into_iter().map(metres).collect(), ..Self::default() };
        for i in 0..n[1] {
            let end = |k: usize| at([wing_at[i * 4 + k * 2], wing_at[i * 4 + k * 2 + 1], wing_up[i * 2 + k]]);
            out.wings.push(Wing { from: end(0), to: end(1) });
        }
        let (mut track, mut point) = (0, 0);
        for i in 0..n[2] {
            let [kind, wide, high, deep, earth, many] = [0, 1, 2, 3, 4, 5].map(|k: usize| hole[k][i]);
            let (t, k) = ((many & 7) as usize, (many >> 3) as usize);
            if k < 2 || track + t > n[3] || point + k > n[4] {
                return None;
            }
            let mut p = DVec3::ZERO;
            for j in point..point + k {
                let step = at([way[j * 2], way[j * 2 + 1], way_up[j]]);
                // (what is built along it needs a direction everywhere)
                if j > point && step.xy().length() <= 0.02 {
                    return None;
                }
                p += step;
                out.points.push(p);
                out.lower.push(metres(way_low[j]));
            }
            let is = |bit: i64| kind & bit != 0;
            out.holes.push(Hole {
                way: Way::of(kind & 7)?,
                is_arch: is(8),
                is_through: is(16),
                meets_bridge: is(32),
                is_further_in: is(64),
                is_underpass: is(128),
                wide: metres(wide),
                high: metres(high),
                deep: deep as f64 / 10.,
                earth: earth as f64 / 10.,
                before: at([before[i * 2], before[i * 2 + 1], before_up[i]]),
                tracks: track..track + t,
                line: point..point + k,
            });
            (track, point) = (track + t, point + k);
        }
        let (mut wing, mut hole, mut place) = (0, 0, [0; 3]);
        #[expect(clippy::needless_range_loop, reason = "it goes across the columns")]
        for i in 0..n[0] {
            let [.., turn, top, left, left_up, right, right_up, fill, parts] =
                [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10].map(|k: usize| front[k][i]);
            (0..3).for_each(|k| place[k] += front[k][i]);
            let (w, h) = ((parts & 3) as usize, (parts >> 2) as usize);
            if !is_here(place) || h == 0 || wing + w > n[1] || hole + h > n[2] {
                return None;
            }
            out.fronts.push(Front {
                at: IVec2::new(place[0] as i32, place[1] as i32),
                sea: metres(place[2]),
                right: DVec2::from_angle(metres(turn).to_radians()),
                top: metres(top),
                ends: [metres(left), metres(right)],
                ends_up: [metres(left_up), metres(right_up)],
                fill: fill as f64 / 10.,
                wings: wing..wing + w,
                holes: hole..hole + h,
            });
            (wing, hole) = (wing + w, hole + h);
        }
        out.passages = lines(&through, &through_at, Some(&through_up))?;
        out.overs = lines(&over, &over_at, None)?;
        out.read_roofs(&roof)?;
        let is_near = out
            .points
            .iter()
            .chain(out.wings.iter().flat_map(|w| [&w.from, &w.to]))
            .all(|p| p.abs().max_element() < REACH);
        is_near.then_some(out)
    }

    fn read_roofs(&mut self, c: &Roofs) -> Option<()> {
        let (mut place, mut corner, mut way) = ([0; 3], 0, 0);
        for i in 0..c.kind.len() {
            (0..3).for_each(|k| place[k] += c.at[k][i]);
            let (k, ways, many) = (c.kind[i], (c.many[i] & 7) as usize, (c.many[i] >> 3) as usize);
            let end = |v: i64| [End::Open, End::More, End::Tunnel].get(v as usize).copied();
            if !is_here(place) || many < 2 || corner + many > c.way.len() || way + ways > c.ways.len() {
                return None;
            }
            let (mut p, mut floor) = (DVec4::ZERO, 0.);
            for j in corner..corner + many {
                let was = p;
                p += DVec4::from_array([0, 1, 2, 3].map(|k| metres(c.corners[j * 4 + k])));
                floor += metres(c.floor[j]);
                let high = |v: i64| (v > 0).then(|| 2. - (v - 1) as f64 / 10.);
                self.corners.push(Corner {
                    edges: [p.xy(), p.zw()],
                    floor,
                    way: metres(c.way[j]),
                    up: [0, 1].map(|k| metres(c.up[j * 2 + k])),
                    beside: [0, 1].map(|k| high(c.beside[j * 2 + k])),
                });
                // (each a step further than the one before)
                let is_still = (p - was).xy().length() < 0.005 || (p - was).zw().length() < 0.005;
                if p.abs().max_element() > REACH || j > corner && is_still {
                    return None;
                }
            }
            self.roofs.push(Roof {
                way: Way::of(k & 7)?,
                at: IVec2::new(place[0] as i32, place[1] as i32),
                sea: metres(place[2]),
                is_open: [k & 8 != 0, k & 16 != 0],
                ends: [end(k >> 5 & 3)?, end(k >> 7)?],
                high: metres(c.high[i]),
                ways: std::iter::once(0.).chain(c.ways[way..way + ways].iter().map(|v| metres(*v))).collect(),
                corners: corner..corner + many,
            });
            (corner, way) = (corner + many, way + ways);
        }
        Some(())
    }
}

fn metres(v: i64) -> f64 {
    v as f64 / 100.
}
fn at(p: [i64; 3]) -> DVec3 {
    DVec3::from_array(p.map(metres))
}
/// Switzerland, and a little more.
fn is_here(p: [i64; 3]) -> bool {
    (23_000_000..=43_000_000).contains(&p[0]) && (182_000_000..=192_000_000).contains(&p[1])
}
fn lines(kinds: &[i64], places: &[i64], up: Option<&[i64]>) -> Option<Vec<Passage>> {
    let (mut p, mut i) = ([0; 3], 0);
    let mut out = vec![];
    for k in kinds {
        let n = (k >> 3) as usize;
        if n < 2 || (i + n) * 2 > places.len() {
            return None;
        }
        let mut line = vec![];
        for j in i..i + n {
            let step = [places[j * 2], places[j * 2 + 1], up.map_or(0, |up| up[j])];
            (0..3).for_each(|k| p[k] += step[k]);
            if !is_here(p) {
                return None;
            }
            line.push(IVec3::from_array(p.map(|v| v as i32)));
        }
        out.push(Passage { way: Way::of(k & 7)?, line });
        i += n;
    }
    Some(out)
}

/// The columns of the galleries.
struct Roofs {
    at: [Vec<i64>; 3],
    kind: Vec<i64>,
    high: Vec<i64>,
    many: Vec<i64>,
    ways: Vec<i64>,
    corners: Vec<i64>,
    floor: Vec<i64>,
    way: Vec<i64>,
    up: Vec<i64>,
    beside: Vec<i64>,
}
