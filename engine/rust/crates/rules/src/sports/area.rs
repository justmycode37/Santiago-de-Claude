//! The ski and bike areas: their files, what of them is near a place, and in which of them to look for a way.
use super::wire::{Bounds, Ll, Sport};
use serde::{Deserialize, Serialize};

pub(super) const M_PER_DEG: f64 = 111_195.;
/// The longest walk at the start and the end of a way (m).
pub(super) const REACH_M: f64 = 300.;
/// Larger than any file (the largest is 262 kB).
const MAX_BYTES: usize = 8_000_000;

pub(crate) fn distance(a: Ll, b: Ll) -> f64 {
    let dx = (b[0] - a[0]) * ((a[1] + b[1]) / 2.).to_radians().cos();
    dx.hypot(b[1] - a[1]) * M_PER_DEG
}
pub(super) fn is_place(p: Ll) -> bool {
    p[0].abs() <= 180. && p[1].abs() <= 90.
}

impl Bounds {
    /// Whether p is in it, or within so many metres.
    pub(super) fn holds(&self, p: Ll, metres: f64) -> bool {
        let [w, s, e, n] = self.0;
        let my = metres / M_PER_DEG;
        let mx = my / p[1].to_radians().cos();
        p[0] >= w - mx && p[0] <= e + mx && p[1] >= s - my && p[1] <= n + my
    }
    pub(super) fn meets(&self, o: &Self) -> bool {
        self.0[0] < o.0[2] && self.0[2] > o.0[0] && self.0[1] < o.0[3] && self.0[3] > o.0[1]
    }
    fn size(&self) -> f64 {
        (self.0[2] - self.0[0]) * (self.0[3] - self.0[1])
    }
    fn is_sound(&self) -> bool {
        let [w, s, e, n] = self.0;
        is_place(Ll([w, s])) && is_place(Ll([e, n])) && w <= e && s <= n
    }
}

/// Where a place lies beside a line: metres off it and along it, and the segment (from point i − 1 to i) with the share of it.
#[derive(Clone, Copy, Debug)]
pub(super) struct Beside {
    pub d: f64,
    pub along: f64,
    pub i: usize,
    pub t: f64,
}
pub(super) fn beside(line: &[Ll], p: Ll) -> Beside {
    let kx = p[1].to_radians().cos() * M_PER_DEG;
    let mut best = Beside { d: f64::INFINITY, along: 0., i: 1, t: 0. };
    let mut run = 0.;
    for (i, pair) in line.windows(2).enumerate() {
        let (ax, ay) = ((pair[0][0] - p[0]) * kx, (pair[0][1] - p[1]) * M_PER_DEG);
        let (dx, dy) = ((pair[1][0] - p[0]) * kx - ax, (pair[1][1] - p[1]) * M_PER_DEG - ay);
        let len = dx.hypot(dy);
        let t = if len > 0. { (-(ax * dx + ay * dy) / (len * len)).clamp(0., 1.) } else { 0. };
        let d = (ax + t * dx).hypot(ay + t * dy);
        if d < best.d {
            best = Beside { d, along: run + t * len, i: i + 1, t };
        }
        run += len;
    }
    best
}

/// A line of `areas.json`.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, Serialize)]
pub struct Info {
    pub id: String,
    /// "4 Vallées – Verbier", without what follows a slash.
    pub name: String,
    pub bounds: Bounds,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, Serialize)]
pub struct Lift {
    /// Empty without one.
    pub name: String,
    /// OpenStreetMap's `aerialway`.
    pub kind: String,
    /// From its valley station to its top.
    pub line: Vec<Ll>,
    /// It goes on from another piece of the same lift.
    pub joined: bool,
    #[serde(skip)]
    #[cfg_attr(feature = "bindings", schemars(skip))]
    pub seconds: Option<f64>,
    /// Bikes: taken to carry them, not confirmed by OpenStreetMap.
    pub unconfirmed: bool,
}
impl Lift {
    pub(super) fn bottom(&self) -> Ll {
        self.line[0]
    }
    pub(super) fn top(&self) -> Ll {
        self.line[self.line.len() - 1]
    }
    /// It is ridden down too.
    pub(super) fn down(&self) -> bool {
        matches!(self.kind.as_str(), "gondola" | "cable_car" | "mixed_lift" | "funicular")
    }
    pub(super) fn retired(&self) -> bool {
        let name = self.name.to_lowercase().replace('-', " ");
        let words = ["hors service", "ausser betrieb", "außer betrieb", "stillgelegt", "ehemalig", "fuori servizio"];
        words.iter().chain(&["dismessa", "dismesso"]).any(|s| name.contains(s))
    }
}

/// A run, drawn downhill, or a trail.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, Serialize)]
pub struct Way {
    /// Its name, else its number.
    pub name: String,
    /// 0 to 5, the easiest first: novice to freeride, or S0 to S5. None: it is not rated.
    pub grade: Option<i32>,
    pub two: bool,
    /// Trails: OpenStreetMap's `highway`.
    pub kind: String,
    /// It has a number, or is a route with one.
    pub numbered: bool,
    pub line: Vec<Ll>,
    /// Trails: how high the land is at each point (m).
    #[serde(skip)]
    #[cfg_attr(feature = "bindings", schemars(skip))]
    pub heights: Vec<f64>,
}
impl Way {
    /// How hard it counts where nobody rated it.
    pub(super) fn counted(&self, sport: Sport) -> i32 {
        self.grade.unwrap_or(match sport {
            Sport::Mtb => i32::from(self.kind == "path"),
            Sport::Ski if self.two => 1,
            Sport::Ski => 2,
        })
    }
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, Serialize)]
pub struct Spot {
    pub name: String,
    pub kind: String,
    pub at: Ll,
}

/// One area, as it is drawn and listed.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, Serialize)]
pub struct Area {
    pub id: String,
    pub name: String,
    pub bounds: Bounds,
    pub lifts: Vec<Lift>,
    pub ways: Vec<Way>,
    pub places: Vec<Spot>,
}

/// What of an area is near a place.
#[derive(Clone, Copy, Debug)]
pub(super) struct Sight {
    /// Metres to the nearest lift, run or trail.
    pub nearest: f64,
    /// The run or trail on which a speed is measured there.
    pub way: Option<(usize, Beside)>,
    /// Metres to the nearest lift that one may sit in instead.
    pub lift: f64,
}

impl Area {
    pub(super) fn sight(&self, p: Ll, sport: Sport) -> Sight {
        let mut s = Sight { nearest: f64::INFINITY, way: None, lift: f64::INFINITY };
        for (i, w) in self.ways.iter().enumerate() {
            let at = beside(&w.line, p);
            s.nearest = s.nearest.min(at.d);
            // (on a run that is skied both ways, going up is not told from skiing it)
            let counts = sport == Sport::Mtb || (w.grade.is_some() && !w.two);
            if counts && at.d < s.way.map_or(sport.snap_m(), |w| w.1.d) {
                s.way = Some((i, at));
            }
        }
        for l in &self.lifts {
            let d = beside(&l.line, p).d;
            s.nearest = s.nearest.min(d);
            if sport == Sport::Mtb || l.down() {
                s.lift = s.lift.min(d);
            }
        }
        s
    }
    /// Metres to the nearest named or rated trail or lift station within reach.
    fn trail_near(&self, p: Ll) -> Option<f64> {
        let trails = self.ways.iter().filter(|w| w.grade.is_some() || w.numbered).map(|w| beside(&w.line, p).d);
        let stations = self.lifts.iter().flat_map(|l| [distance(l.bottom(), p), distance(l.top(), p)]);
        trails.chain(stations).filter(|d| *d <= REACH_M).min_by(f64::total_cmp)
    }
    /// How far a place is from the slopes or trails that a way can start or end on.
    pub(super) fn on_ways(&self, p: Ll, sport: Sport) -> Option<f64> {
        if sport == Sport::Mtb {
            return self.trail_near(p);
        }
        let near = |q: &Ll| distance(*q, p) <= REACH_M;
        let lifts = self.lifts.iter().any(|l| near(&l.bottom()) || near(&l.top()));
        (lifts || self.ways.iter().any(|w| w.line.iter().any(near))).then_some(0.)
    }
}

/// Those that hold p or are within `metres` of it: the one with the nearest lift or way first, as far as they are loaded, then those that hold it,
/// then the smallest.
pub(super) fn ranked<'a>(
    list: &'a [Info],
    p: Ll,
    metres: f64,
    nearest: impl Fn(&str) -> Option<f64>,
) -> Vec<&'a Info> {
    let mut near: Vec<_> = list
        .iter()
        .filter(|a| a.bounds.holds(p, metres))
        .map(|a| ((nearest(&a.id).unwrap_or(f64::INFINITY), !a.bounds.holds(p, 0.), a.bounds.size()), a))
        .collect();
    near.sort_by(|a, b| a.0.partial_cmp(&b.0).unwrap_or(std::cmp::Ordering::Equal));
    near.into_iter().map(|x| x.1).collect()
}

// MARK: The files

fn short(name: &str) -> String {
    name.split('/').next().unwrap_or_default().trim().replace(" - ", " – ")
}

#[derive(Deserialize)]
#[serde(untagged)]
enum Grade {
    Number(i32),
    Word(String),
}
#[derive(Deserialize)]
struct FileLift {
    #[serde(default)]
    n: Option<String>,
    k: String,
    c: Vec<Vec<f64>>,
    s: Option<f64>,
    #[serde(default)]
    j: i32,
    #[serde(default)]
    u: i32,
}
#[derive(Deserialize)]
struct FileWay {
    n: Option<String>,
    r: Option<String>,
    d: Option<Grade>,
    k: Option<String>,
    #[serde(default)]
    w: i32,
    #[serde(default)]
    o: i32,
    c: Vec<Vec<f64>>,
}
#[derive(Deserialize)]
struct FilePlace {
    n: String,
    k: String,
    c: Vec<f64>,
}
#[derive(Deserialize)]
struct File {
    n: String,
    b: Bounds,
    lifts: Vec<FileLift>,
    #[serde(alias = "trails")]
    pistes: Vec<FileWay>,
    #[serde(default)]
    places: Vec<FilePlace>,
}

fn place(c: &[f64]) -> Option<Ll> {
    let p = Ll([*c.first()?, *c.get(1)?]);
    is_place(p).then_some(p)
}
fn line(c: &[Vec<f64>]) -> Option<Vec<Ll>> {
    let line: Option<Vec<_>> = c.iter().map(|p| place(p)).collect();
    line.filter(|l| l.len() > 1)
}

/// An area's id is a file name: small letters, digits and hyphens.
fn is_id(s: &str) -> bool {
    !s.is_empty() && s.len() <= 200 && s.bytes().all(|b| matches!(b, b'a'..=b'z' | b'0'..=b'9' | b'-'))
}

pub(super) fn index(text: &str) -> Option<Vec<Info>> {
    #[derive(Deserialize)]
    struct Row {
        id: String,
        n: String,
        b: Bounds,
    }
    let rows: Vec<Row> = (text.len() <= MAX_BYTES).then(|| serde_json::from_str(text).ok())??;
    let sound = rows.into_iter().filter(|a| is_id(&a.id) && a.b.is_sound());
    Some(sound.map(|a| Info { id: a.id, name: short(&a.n), bounds: a.b }).collect())
}

/// They come from outside: a line without points, one off the Earth or a trail without its heights is left out.
pub(super) fn read(text: &str, id: &str, sport: Sport) -> Option<Area> {
    let f: File = (text.len() <= MAX_BYTES).then(|| serde_json::from_str(text).ok())??;
    let lifts = f.lifts.into_iter().filter_map(|l| {
        Some(Lift {
            line: line(&l.c)?,
            name: l.n.unwrap_or_default(),
            kind: l.k,
            joined: l.j == 1,
            seconds: l.s,
            unconfirmed: l.u == 1,
        })
    });
    let ways = f.pistes.into_iter().filter_map(|w| {
        let grade = match (w.d, sport) {
            // (a word not known here is no reason to call a run red: it counts as the hardest)
            (Some(Grade::Word(d)), Sport::Ski) if !d.is_empty() => Some(super::speed::word_grade(&d).unwrap_or(5)),
            (Some(Grade::Number(d @ 0..=5)), Sport::Mtb) => Some(d),
            _ => None,
        };
        let heights: Vec<f64> = match sport {
            Sport::Ski => vec![],
            Sport::Mtb => w.c.iter().filter_map(|p| p.get(2).copied().filter(|z| (-500.0..=10_000.).contains(z))).collect(),
        };
        if sport == Sport::Mtb && heights.len() != w.c.len() {
            return None;
        }
        let number = w.r.filter(|r| !r.is_empty());
        Some(Way {
            line: line(&w.c)?,
            numbered: number.is_some(),
            name: w.n.filter(|n| !n.is_empty()).or(number).unwrap_or_default(),
            grade,
            two: if sport == Sport::Ski { w.w == 1 } else { w.o != 1 },
            kind: w.k.unwrap_or_default(),
            heights,
        })
    });
    let (lifts, ways) = (lifts.collect(), ways.collect());
    let places = f.places.into_iter().filter_map(|p| Some(Spot { at: place(&p.c)?, name: p.n, kind: p.k })).collect();
    f.b.is_sound().then(|| Area { id: id.into(), name: short(&f.n), bounds: f.b, lifts, ways, places })
}
