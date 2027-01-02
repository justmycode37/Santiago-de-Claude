//! Buses on the roads the base map draws. An answer's way for a bus runs along the middle of a street, a few metres off
//! the one on the map; here it is laid on that, on the right-hand lane, before the bus is first drawn, and never while it
//! is seen (`fleet.rs`): nobody sees one change its track.
//!
//! The tiles are the map's own. Where the map on screen loads them, they are only looked for on the device; where it does
//! not, a few are loaded for the buses in view, unless that is not to cost anything.
//!
//! `Shelf` is the part with the map's tiles: which are held, and what road lies where. `Book` is the part with the ways
//! of the buses, which the fleets look in. A host that has both in one place asks `Tiles`, brings the files (`File`,
//! `Failed`), and then `Lay` away from its frames, whenever a picture of the fleet says `lay`. One that reads the files in another process (the web's worker) has a
//! shelf there too: it is told `Want`, and answers `Match` for what the page has `Open`; the page is told `There` and
//! `Take`. Without any tiles a bus goes along its way as it was sent.
use super::body::{Geometry, Way};
use super::fleet::SWITCH as ASIDE;
use crate::geo::{between, dist_m, kx, Line, Place, M_PER_DEG};
use base64::Engine;
use kante_tile::{Kind, Layer, Value as Tag, EXTENT};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::collections::{BTreeMap, HashMap, HashSet};
use std::f64::consts::PI;
use std::sync::{Arc, Mutex, MutexGuard};

/// The deepest tiles there are.
const Z: u8 = 14;
/// From this zoom on roads are looked for: a little before buses are drawn true to size.
const NEAR: f64 = 14.2;
const NEAR_TILTED: f64 = 14.;
/// So many tiles are held at most.
const MOST: usize = 24;
/// So many a view has at most that are loaded for the buses alone.
const EXTRA: usize = 6;
/// A held one counts as so many tiles nearer: a small pan does not swap two that are about as far.
const LEAD: f64 = 0.5;
/// Seconds until one that could not be loaded is asked for again: twice as long each time, so many times.
const RETRY: f64 = 20.;
const DOUBLED: u8 = 5;
/// One that the map itself is loading is looked for so many times soon after each other. Then it is not waited for.
const LOOKS: u8 = 4;
const LOOK: f64 = 0.5;
/// Seconds until it is looked for again after that.
const LOOK_LATER: f64 = 5.;
/// Seconds a bus is not drawn at most while its road is looked for.
pub const PATIENCE: f64 = 2.5;
/// Ways laid in one go, and kept.
const BATCH: usize = 32;
const KEPT: usize = 3000;

/// Degrees.
const CELL: f64 = 0.0005;
/// Metres between two places that are looked at, and how far off its road a way may be.
const STEP: f64 = 5.;
const SNAP: f64 = 6.;
/// A road goes a way's way within this angle.
const ALONG: f64 = 35. * PI / 180.;
/// What it costs to be on no road, and to change it.
const NONE: f64 = 10.;
const SWITCH: f64 = 2.5;
/// Metres to the side in a metre of way at most.
const SLOPE: f64 = 0.25;
/// Between two ways that end and begin so many metres apart, or less, there is no step.
const LEVEL: f64 = 0.05;
/// Metres from a road's middle to the middle of a bus at its edge.
const EDGE: f64 = 1.525;

pub type Tile = [u32; 2];

/// Metres from the middle of a road to its edge; none for what no bus drives on.
fn half(class: &str) -> Option<f64> {
    Some(match class {
        "motorway" => 3.6,
        "trunk" => 3.5,
        "primary" => 3.2,
        "secondary" => 3.,
        "tertiary" => 2.8,
        "minor" | "service" | "busway" => 2.55,
        "track" | "path" | "footway" => 1.2,
        _ => return None,
    })
}

/// In tiles, from the north-west.
fn on(p: Place) -> [f64; 2] {
    let n = f64::from(1u32 << Z);
    let y = (PI / 4. + p.lat.to_radians() / 2.).tan().ln();
    [(p.lon + 180.) / 360. * n, (1. - y / PI) / 2. * n]
}
fn off([x, y]: [f64; 2]) -> Place {
    let n = f64::from(1u32 << Z);
    Place { lat: (PI * (1. - 2. * y / n)).sinh().atan().to_degrees(), lon: x / n * 360. - 180. }
}
fn tile(p: Place) -> Tile {
    on(p).map(|v| v.max(0.) as u32)
}
fn cell(p: Place) -> (i32, i32) {
    ((p.lon / CELL).floor() as i32, (p.lat / CELL).floor() as i32)
}

/// A straight piece of a road.
#[derive(Clone, Copy)]
struct Piece {
    a: Place,
    b: Place,
    half: f64,
    oneway: bool,
    level: u8,
}
/// The roads of a tile.
#[derive(Default)]
struct Roads {
    pieces: Vec<Piece>,
    cells: HashMap<(i32, i32), Vec<u32>>,
}
impl Roads {
    fn read(file: &[u8], [x, y]: Tile) -> Option<Self> {
        let mut out = Self::default();
        for layer in kante_tile::read(file, |name| name == "transportation").ok()? {
            for f in layer.features.iter().filter(|f| f.kind == Kind::Line) {
                let text = |key| layer.value(f, key).and_then(Tag::as_text);
                let Some(half) = text("class").and_then(half) else { continue };
                let level = match text("brunnel") {
                    Some("tunnel") => 1,
                    Some("bridge") => 2,
                    _ => 0,
                };
                let oneway = layer.value(f, "oneway").and_then(Tag::as_number) == Some(1.);
                out.add(&layer, f, |[a, b]| Piece {
                    a: off([f64::from(x) + a[0], f64::from(y) + a[1]]),
                    b: off([f64::from(x) + b[0], f64::from(y) + b[1]]),
                    half,
                    oneway,
                    level,
                });
            }
        }
        Some(out)
    }
    /// (a tile draws a little of its neighbours, which have it too)
    fn add(&mut self, layer: &Layer, f: &kante_tile::Feature, piece: impl Fn([[f64; 2]; 2]) -> Piece) {
        for line in layer.shape(f) {
            for pair in line.windows(2) {
                let ends = [pair[0], pair[1]].map(|p| p.map(|v| f64::from(v) / f64::from(EXTENT)));
                if let Some(ends) = cut(ends) {
                    self.push(piece(ends))
                }
            }
        }
    }
    fn push(&mut self, p: Piece) {
        if p.a == p.b {
            return;
        }
        let i = self.pieces.len() as u32;
        self.pieces.push(p);
        let far = (p.b.lon - p.a.lon).abs().max((p.b.lat - p.a.lat).abs());
        let steps = (far / CELL * 2.).ceil().max(1.) as u32;
        let mut last = None;
        for s in 0..=steps {
            let at = cell(between(p.a, p.b, f64::from(s) / f64::from(steps)));
            if last != Some(at) {
                self.cells.entry(at).or_default().push(i);
                last = Some(at)
            }
        }
    }
}
/// The part of a straight piece in a tile's own square, 0…1.
fn cut([a, b]: [[f64; 2]; 2]) -> Option<[[f64; 2]; 2]> {
    let d = [b[0] - a[0], b[1] - a[1]];
    let (mut from, mut to) = (0_f64, 1_f64);
    for i in 0..2 {
        for (p, q) in [(-d[i], a[i]), (d[i], 1. - a[i])] {
            if p == 0. {
                if q < 0. {
                    return None;
                }
            } else if p < 0. {
                from = from.max(q / p)
            } else {
                to = to.min(q / p)
            }
        }
    }
    let at = |t: f64| [a[0] + d[0] * t, a[1] + d[1] * t];
    (to > from).then(|| [at(from), at(to)])
}

/// Where a road lies beside a place of a way: metres to the right, and how much further its lane is.
#[derive(Clone, Copy)]
struct Beside {
    right: f64,
    lane: f64,
    level: u8,
    d: f64,
}

/// A line that was laid: `levels` has a number for each place where some of it is in a tunnel (1) or on a bridge (2).
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
struct Laid {
    points: Vec<Place>,
    cum: Vec<f64>,
    levels: Option<Vec<u8>>,
}

/// The roads round a way.
struct Drawn(HashMap<Tile, Arc<Roads>>);
impl Drawn {
    fn near(&self, p: Place, mut see: impl FnMut(&Piece)) {
        let (x, y) = cell(p);
        // (what is in a cell beside this one may be another tile's)
        let corner = |i: i32, j: i32| {
            tile(Place { lat: f64::from(y + j) * CELL + CELL / 2., lon: f64::from(x + i) * CELL + CELL / 2. })
        };
        let mut tiles = [corner(-1, -1), corner(1, -1), corner(-1, 1), corner(1, 1)];
        tiles.sort_unstable();
        let mut last = None;
        for t in tiles {
            if last.replace(t) == Some(t) {
                continue;
            }
            let Some(roads) = self.0.get(&t) else { continue };
            for c in (x - 1..=x + 1).flat_map(|x| (y - 1..=y + 1).map(move |y| (x, y))) {
                roads.cells.get(&c).into_iter().flatten().for_each(|&i| see(&roads.pieces[i as usize]))
            }
        }
    }

    /// The way on its roads, at the right-hand side; none where it follows no road that is known. Its length stays that
    /// of the way that was sent, as the times are for that.
    fn lay(&self, line: &Line) -> Option<Laid> {
        let first = line.points.first()?;
        let kx = kx(first.lat);
        let (mut points, mut cum) = (vec![*first], vec![line.cum[0]]);
        for k in 1..line.points.len() {
            let (from, len) = (line.cum[k - 1], line.cum[k] - line.cum[k - 1]);
            let n = (len * 1000. / STEP).ceil().clamp(1., 100_000.) as usize;
            for s in 1..=n {
                let t = s as f64 / n as f64;
                points.push(if s == n { line.points[k] } else { between(line.points[k - 1], line.points[k], t) });
                cum.push(from + len * t)
            }
        }
        let n = points.len();
        let mut right = vec![[0., 0.]; n];
        let mut beside: Vec<Vec<Beside>> = Vec::with_capacity(n);
        for k in 0..n {
            let (p, q) = (points[k.saturating_sub(1)], points[(k + 1).min(n - 1)]);
            let way = [(q.lon - p.lon) * kx, (q.lat - p.lat) * M_PER_DEG];
            let long = way[0].hypot(way[1]);
            let mut found = vec![];
            if long > 0. {
                right[k] = [way[1] / long, -way[0] / long];
                self.near(points[k], |r| found.extend(Self::beside(points[k], r, kx, way, long, right[k])));
                found = Self::apart(found)
            } else if k > 0 {
                right[k] = right[k - 1]
            }
            beside.push(found)
        }
        let picked = Self::pick(&beside);
        if picked.iter().all(Option::is_none) {
            return None;
        }
        // From one road to the next it goes over little by little, half of it before and half after.
        let to: Vec<f64> = picked.iter().map(|b| b.map_or(0., |b| b.right + b.lane)).collect();
        let (mut before, mut after) = (to.clone(), to);
        for k in 1..n {
            let most = (cum[k] - cum[k - 1]) * 1000. * SLOPE;
            before[k] = before[k].clamp(before[k - 1] - most, before[k - 1] + most);
            let j = n - 1 - k;
            let most = (cum[j + 1] - cum[j]) * 1000. * SLOPE;
            after[j] = after[j].clamp(after[j + 1] - most, after[j + 1] + most)
        }
        let mut out: Vec<Place> = (0..n)
            .map(|k| {
                let by = (before[k] + after[k]) / 2.;
                let p = points[k];
                Place { lat: p.lat + right[k][1] * by / M_PER_DEG, lon: p.lon + right[k][0] * by / kx }
            })
            .collect();
        for _ in 0..2 {
            let mut last = out[0];
            for k in 1..n.saturating_sub(1) {
                let (p, next) = (out[k], out[k + 1]);
                out[k] = Place {
                    lat: (last.lat + 2. * p.lat + next.lat) / 4.,
                    lon: (last.lon + 2. * p.lon + next.lon) / 4.,
                };
                last = p
            }
        }
        let levels: Vec<u8> = picked.iter().map(|b| b.map_or(0, |b| b.level)).collect();
        Some(Laid { points: out, cum, levels: levels.iter().any(|&l| l > 0).then_some(levels) })
    }
    fn beside(p: Place, r: &Piece, kx: f64, way: [f64; 2], long: f64, right: [f64; 2]) -> Option<Beside> {
        let (x, y) = ((r.b.lon - r.a.lon) * kx, (r.b.lat - r.a.lat) * M_PER_DEG);
        let l2 = x * x + y * y;
        if l2 <= 0. || (x * way[0] + y * way[1]).abs() < ALONG.cos() * l2.sqrt() * long {
            return None;
        }
        let (ax, ay) = ((r.a.lon - p.lon) * kx, (r.a.lat - p.lat) * M_PER_DEG);
        let t = (-(ax * x + ay * y) / l2).clamp(0., 1.);
        let (x, y) = (ax + t * x, ay + t * y);
        let d = x.hypot(y);
        let lane = if r.oneway { 0. } else { (r.half - EDGE).clamp(0., 1.) };
        (d <= SNAP).then_some(Beside { right: x * right[0] + y * right[1], lane, level: r.level, d })
    }
    /// The nearest few, and of those in one place the nearest.
    fn apart(found: Vec<Beside>) -> Vec<Beside> {
        let mut out: Vec<Beside> = vec![];
        for b in found {
            match out.iter_mut().find(|o| (o.right - b.right).abs() < 0.5 && o.level == b.level) {
                Some(o) if b.d < o.d => *o = b,
                Some(_) => {}
                None => out.push(b),
            }
        }
        out.sort_by(|a, b| a.d.total_cmp(&b.d));
        out.truncate(4);
        out
    }
    /// For each place the road it is on, so that all of the way changes little: the cheapest of all the ways to choose.
    fn pick(beside: &[Vec<Beside>]) -> Vec<Option<Beside>> {
        let cost = |b: Option<&Beside>| b.map_or(NONE, |b| 0.5 * b.right.abs());
        let of = |k: usize| beside[k].iter().map(Some).chain([None]);
        let mut sums: Vec<f64> = of(0).map(cost).collect();
        let mut from: Vec<Vec<usize>> = vec![vec![]];
        for k in 1..beside.len() {
            let (mut next, mut came) = (vec![], vec![]);
            for b in of(k) {
                let mut best = (f64::INFINITY, 0);
                for (i, (was, sum)) in of(k - 1).zip(&sums).enumerate() {
                    let jump = (b.map_or(0., |b| b.right) - was.map_or(0., |b| b.right)).abs();
                    let other = jump > 0.75 || b.is_some() != was.is_some();
                    let sum = sum + jump + if other { SWITCH } else { 0. };
                    if sum < best.0 {
                        best = (sum, i)
                    }
                }
                next.push(best.0 + cost(b));
                came.push(best.1)
            }
            sums = next;
            from.push(came)
        }
        let mut at = 0;
        for i in 1..sums.len() {
            if sums[i] < sums[at] {
                at = i
            }
        }
        let mut out = vec![None; beside.len()];
        for k in (0..beside.len()).rev() {
            out[k] = beside[k].get(at).copied();
            at = from[k].get(at).copied().unwrap_or(0)
        }
        out
    }
}

enum Held {
    Asked(Try),
    /// None: another process has it.
    Here(Option<Arc<Roads>>),
    /// `at`: not before then again. `soon`: that is worth waiting for.
    Failed {
        of: Try,
        at: f64,
        soon: bool,
    },
}
impl Held {
    fn is_held(&self) -> bool {
        !matches!(self, Self::Failed { .. })
    }
}
/// How one is asked for.
#[derive(Clone, Copy, Default)]
struct Try {
    /// So many did not bring it.
    failed: u8,
    /// On the device only.
    local: bool,
    /// The map is loading it.
    loads: bool,
}
impl Try {
    /// Seconds until the next one, and whether that is worth waiting for.
    fn next(self) -> (f64, bool) {
        let times = |n: u8| f64::from(1u32 << n.min(DOUBLED));
        match self {
            Self { local: false, failed, .. } => (RETRY * times(failed), false),
            Self { loads: true, failed, .. } if failed + 1 < LOOKS => (LOOK, true),
            Self { loads, failed, .. } => {
                (LOOK_LATER * times(failed.saturating_sub(if loads { LOOKS - 1 } else { 0 })), false)
            }
        }
    }
}

#[derive(Default)]
struct Shelf {
    tiles: BTreeMap<Tile, Held>,
    /// One more with every tile that came.
    version: u64,
}

/// What the map shows.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
pub struct View {
    pub zoom: f64,
    #[serde(default)]
    pub tilted: bool,
    /// South, west, north, east.
    #[cfg_attr(feature = "bindings", schemars(with = "Vec<f64>"))]
    pub view: [f64; 4],
    pub at: Place,
    pub clock: f64,
    /// Offline, or data is to be saved: nothing is loaded for the buses.
    #[serde(default)]
    pub dear: bool,
    /// The map on screen loads these tiles itself: they are only looked for on the device.
    #[serde(default)]
    pub loads: bool,
    /// The host reads more in them than the roads of buses: it has all in view.
    #[serde(default)]
    pub all: bool,
}
impl View {
    fn is_local(&self) -> bool {
        self.dear || self.loads && !self.all
    }
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize)]
pub struct Wanted {
    #[cfg_attr(feature = "bindings", schemars(with = "Vec<u32>"))]
    pub tile: Tile,
    pub address: String,
    /// Not from the network.
    local: bool,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Default, Serialize)]
pub struct Change {
    pub ask: Vec<Wanted>,
    /// These are held no more.
    #[cfg_attr(feature = "bindings", schemars(with = "Vec<Vec<u32>>"))]
    pub drop: Vec<Tile>,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
pub struct Want {
    #[cfg_attr(feature = "bindings", schemars(with = "Vec<Vec<u32>>"))]
    ask: Vec<Tile>,
    #[cfg_attr(feature = "bindings", schemars(with = "Vec<Vec<u32>>"))]
    drop: Vec<Tile>,
}

impl Shelf {
    /// `wanted`: only these.
    fn tiles(&mut self, q: &View, wanted: Option<&HashSet<Tile>>) -> Change {
        let near = q.zoom >= if q.tilted { NEAR_TILTED } else { NEAR };
        let [s, w, n, e] = q.view;
        if !near || ![s, w, n, e, q.at.lat, q.at.lon, q.clock].iter().all(|v| v.is_finite()) || s > n || w > e {
            return Change::default();
        }
        let local = q.is_local();
        // (a little round the view, but what the device has is only what was in it)
        let round = if local { 0. } else { 0.1 };
        let (dx, dy) = ((e - w) * round, (n - s) * round);
        // (there is no map beyond)
        let [west, south, east, north] = crate::map_files::BOUNDS;
        let from = on(Place { lat: (n + dy).min(north), lon: (w - dx).max(west) });
        let to = on(Place { lat: (s - dy).max(south), lon: (e + dx).min(east) });
        if from[0] > to[0] || from[1] > to[1] {
            return Change::default();
        }
        let at = on(q.at);
        // (a tilted view goes on to the horizon)
        let range = |i: usize| {
            let most = MOST as f64;
            from[i].max(at[i] - most).max(0.) as u32..=to[i].min(at[i] + most).max(0.) as u32
        };
        let far = |t: &Tile| {
            let lead = if self.tiles.get(t).is_some_and(Held::is_held) { LEAD } else { 0. };
            (f64::from(t[0]) + 0.5 - at[0]).hypot(f64::from(t[1]) + 0.5 - at[1]) - lead
        };
        let in_view = range(0).flat_map(|x| range(1).map(move |y| [x, y]));
        let mut need: Vec<(f64, Tile)> =
            in_view.filter(|t| wanted.is_none_or(|w| w.contains(t))).map(|t| (far(&t), t)).collect();
        need.sort_by(|a, b| a.0.total_cmp(&b.0));
        need.truncate(if local || q.loads { MOST } else { EXTRA });
        let is_needed = |t: &Tile| need.iter().any(|n| n.1 == *t);
        self.tiles.retain(|t, h| is_needed(t) || !matches!(h, Held::Failed { at, .. } if q.clock >= *at));
        let due = |t: &Tile| match self.tiles.get(t) {
            None => true,
            // (what the device did not have may be loaded now)
            Some(Held::Failed { of, at, .. }) => q.clock >= *at || of.local && !local,
            Some(_) => false,
        };
        let ask: Vec<Tile> = need.iter().map(|n| n.1).filter(due).collect();
        if ask.is_empty() {
            return Change::default();
        }
        let held = self.tiles.values().filter(|h| h.is_held()).count();
        let mut drop = vec![];
        if held + ask.len() > MOST {
            drop.extend(self.tiles.keys().filter(|t| !is_needed(t)).copied())
        }
        self.want(&ask, &drop, Try { local, loads: q.loads, failed: 0 });
        let wanted = |tile: Tile| Wanted { tile, address: crate::map_files::base_tile(Z, tile[0], tile[1]), local };
        Change { ask: ask.into_iter().map(wanted).collect(), drop }
    }
    fn want(&mut self, ask: &[Tile], drop: &[Tile], how: Try) {
        self.tiles.retain(|t, _| !drop.contains(t));
        for t in ask {
            let failed = match self.tiles.get(t) {
                // (a host with one shelf only says it twice)
                Some(Held::Asked(_)) => continue,
                Some(Held::Failed { of, .. }) if of.local == how.local => of.failed.saturating_add(1),
                _ => 0,
            };
            self.tiles.insert(*t, Held::Asked(Try { failed, ..how }));
        }
    }
    fn is_asked(&self, t: &Tile) -> bool {
        matches!(self.tiles.get(t), Some(Held::Asked(_)))
    }
    fn is_here(&self, t: &Tile) -> bool {
        matches!(self.tiles.get(t), Some(Held::Here(_)))
    }
    fn is_coming(&self, t: &Tile) -> bool {
        self.is_asked(t) || matches!(self.tiles.get(t), Some(Held::Failed { soon: true, .. }))
    }
    /// One that nobody waits for any more is not taken.
    fn came(&mut self, t: Tile, roads: Option<Arc<Roads>>) -> bool {
        let is_wanted = self.is_asked(&t);
        if is_wanted {
            self.tiles.insert(t, Held::Here(roads));
            self.version += 1
        }
        is_wanted
    }
    /// Seconds until it is asked for again.
    fn failed(&mut self, t: Tile, clock: f64) -> Option<f64> {
        let Some(Held::Asked(of)) = self.tiles.get(&t) else { return None };
        let (of, (wait, soon)) = (*of, of.next());
        self.tiles.insert(t, Held::Failed { of, at: clock + wait, soon });
        Some(wait)
    }
    fn drawn(&self) -> Drawn {
        let here = |(t, h): (&Tile, &Held)| match h {
            Held::Here(Some(r)) => Some((*t, r.clone())),
            _ => None,
        };
        Drawn(self.tiles.iter().filter_map(here).collect())
    }
}

/// A bus's way, by the host's number for it.
struct Road {
    raw: Geometry,
    /// The tiles it goes through.
    tiles: Vec<Tile>,
    laid: Option<(usize, Geometry)>,
    /// By how many tiles it was looked at; none: not yet, or another one of its tiles is on its way.
    seen: Option<u64>,
    /// All of its tiles were there then: it stays as it is.
    whole: bool,
    /// The host was asked for its tiles, as far as they are in view.
    looked: bool,
    /// The last picture that a bus in view needed it for.
    wanted: Option<u64>,
    used: u64,
}

#[derive(Default)]
struct Book {
    roads: HashMap<u64, Road>,
    /// Ways that begin where the one before ends, by the numbers of the two lines.
    joined: HashMap<[usize; 2], (usize, Geometry)>,
    /// One more when some were laid.
    version: u64,
    turn: u64,
    /// One more with every picture of a fleet.
    picture: u64,
    /// Some may be ready to be laid.
    due: bool,
}

/// A way to be laid by whoever has the tiles.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize, Deserialize)]
pub struct Open {
    key: u64,
    points: Vec<Place>,
    cum: Vec<f64>,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize, Deserialize)]
pub struct Match {
    key: u64,
    laid: Option<Laid>,
}
#[cfg(test)]
impl Match {
    pub fn has_road(&self) -> bool {
        self.laid.is_some()
    }
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize)]
pub struct Opened {
    version: u64,
    rows: Vec<Open>,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
pub struct Take {
    /// What `Open` said.
    version: u64,
    rows: Vec<Match>,
}

impl Book {
    fn note(&mut self, way: &Way) {
        let (Some(key), turn) = (way.key, self.turn) else { return };
        if let Some(r) = self.roads.get_mut(&key) {
            r.used = turn;
            return;
        }
        let Some(raw) = way.geometry() else { return };
        let mut tiles: Vec<Tile> = vec![];
        for (p, km) in raw.line.points.windows(2).zip(raw.line.cum.windows(2)) {
            let n = ((km[1] - km[0]) * 10.).ceil().clamp(1., 10_000.) as usize;
            for s in 0..=n {
                let t = tile(between(p[0], p[1], s as f64 / n as f64));
                if !tiles.contains(&t) {
                    tiles.push(t)
                }
            }
        }
        if self.roads.len() >= KEPT {
            let mut used: Vec<u64> = self.roads.values().map(|r| r.used).collect();
            used.sort_unstable();
            let from = used[used.len() / 2].saturating_add(1).min(turn);
            self.roads.retain(|_, r| r.used >= from)
        }
        let road = Road { raw, tiles, laid: None, seen: None, whole: false, looked: false, wanted: None, used: turn };
        self.roads.insert(key, road);
        self.due = true
    }
    /// A bus in view is to go there.
    fn want(&mut self, way: &Way) {
        let now = self.picture;
        let Some(r) = way.key.and_then(|key| self.roads.get_mut(&key)).filter(|r| !r.whole) else { return };
        let is_new = r.wanted.is_none_or(|w| w + 1 < now);
        r.wanted = Some(now);
        self.due |= is_new
    }
    /// The tiles that the buses in view need.
    fn wanted(&self) -> HashSet<Tile> {
        let is_wanted = |r: &&Road| r.wanted == Some(self.picture) && !r.whole;
        self.roads.values().filter(is_wanted).flat_map(|r| r.tiles.iter().copied()).collect()
    }
    /// These are on their way: who drives there waits for them. `all`: also ways that no bus in view needs.
    fn asked(&mut self, tiles: &[Tile], all: bool) {
        for r in self.roads.values_mut().filter(|r| !r.whole) {
            r.looked |= all || r.wanted == Some(self.picture);
            if r.tiles.iter().any(|t| tiles.contains(t)) {
                r.seen = None
            }
        }
    }
    /// Those to be laid now, the last ones told of first.
    fn open(&mut self, shelf: &Shelf, most: usize) -> Vec<Open> {
        let is_due = |r: &Road| {
            !r.whole && r.seen != Some(shelf.version) && (r.looked || r.tiles.iter().all(|t| shelf.is_here(t)))
        };
        let is_ready = |r: &Road| !r.tiles.iter().any(|t| shelf.is_coming(t));
        let mut open: Vec<(&u64, &Road)> = self.roads.iter().filter(|(_, r)| is_due(r) && is_ready(r)).collect();
        self.due = open.len() > most;
        open.sort_by_key(|(key, r)| (std::cmp::Reverse(r.used), **key));
        let line = |(key, r): (&u64, &Road)| Open {
            key: *key,
            points: r.raw.line.points.clone(),
            cum: r.raw.line.cum.clone(),
        };
        open.into_iter().take(most).map(line).collect()
    }
    fn take(&mut self, shelf: &Shelf, version: u64, rows: Vec<Match>) {
        for m in rows {
            let Some(r) = self.roads.get_mut(&m.key).filter(|r| !r.whole) else { continue };
            // (another tile was asked for since)
            if r.tiles.iter().any(|t| shelf.is_coming(t)) {
                continue;
            }
            r.seen = Some(version);
            r.whole = r.tiles.iter().all(|t| shelf.is_here(t)) && version == shelf.version;
            if let Some(l) = m.laid.filter(|l| l.points.len() == l.cum.len() && l.points.len() > 1) {
                let line = Geometry::new(Arc::new(Line { points: l.points, cum: l.cum }), None, l.levels, None);
                r.laid = Some((line.clone().keep().0, line));
                self.version += 1
            }
        }
    }
    /// The same way on its road, as far as that is known.
    fn dress(&self, way: &mut Way) {
        let laid = way.key.and_then(|key| self.roads.get(&key)?.laid.as_ref());
        if let Some((id, line)) = laid {
            way.put_on(*id, line.clone())
        }
    }
    /// One of the two was moved, so `to` begins some metres beside the end of `from`: it goes over to its own line little by
    /// little. Its places keep their metres.
    fn join(&mut self, from: &Way, to: &mut Way) {
        if !(from.moved || to.moved) || from.end < 1. || to.start > 0. {
            return;
        }
        let key = [from.number(), to.number()];
        if let Some((id, line)) = self.joined.get(&key) {
            return to.move_to(*id, line.clone());
        }
        let Some((a, b)) = from.geometry().zip(to.geometry()) else { return };
        let (Some(end), Some(first)) = (a.line.points.last(), b.line.points.first()) else { return };
        let gap = dist_m(*end, *first);
        // (further apart they are not two ways through one stop)
        if !(LEVEL..=SNAP + 1.).contains(&gap) {
            return;
        }
        let (north, east) = (end.lat - first.lat, end.lon - first.lon);
        let start = b.line.cum[0];
        let far = start + gap / ASIDE / 1000.;
        let mut out = (vec![], vec![], b.levels.as_ref().map(|_| vec![]));
        let mut put = |p: Place, km: f64, k: usize| {
            let left = ((far - km) / (far - start)).max(0.);
            out.0.push(Place { lat: p.lat + north * left, lon: p.lon + east * left });
            out.1.push(km);
            if let Some((to, from)) = out.2.as_mut().zip(b.levels.as_ref()) {
                to.push(from[k])
            }
        };
        for (k, (p, km)) in b.line.points.iter().zip(&b.line.cum).enumerate() {
            if let Some((q, was)) = k.checked_sub(1).map(|k| (b.line.points[k], b.line.cum[k])) {
                if was < far && far < *km {
                    put(between(q, *p, (far - was) / (km - was)), far, k)
                }
            }
            put(*p, *km, k)
        }
        let line = Geometry::new(Arc::new(Line { points: out.0, cum: out.1 }), None, out.2, None);
        let id = line.clone().keep().0;
        if self.joined.len() >= KEPT {
            self.joined.clear()
        }
        self.joined.insert(key, (id, line.clone()));
        to.move_to(id, line)
    }
    fn road(&self, way: &Way) -> Option<&Road> {
        self.roads.get(&way.key?)
    }
}

#[derive(Default)]
pub struct State {
    shelf: Shelf,
    book: Book,
}
static STATE: Mutex<Option<State>> = Mutex::new(None);

/// Whose roads a fleet has. A map has its own: what it looks at, asks for and lets go of is nothing to another one. The fleets that hosts
/// open by a number have some together, as what these ask of them names no fleet.
pub enum Whose {
    Own(Box<State>),
    Shared,
}
impl Default for Whose {
    fn default() -> Self {
        Self::Own(Box::default())
    }
}
impl Whose {
    pub fn open(&mut self) -> Opening<'_> {
        match self {
            Self::Own(state) => Opening::Own(state),
            Self::Shared => shared(),
        }
    }
}
pub enum Opening<'a> {
    Own(&'a mut State),
    Shared(MutexGuard<'static, Option<State>>),
}
pub fn shared() -> Opening<'static> {
    let mut state = STATE.lock().unwrap_or_else(|e| e.into_inner());
    state.get_or_insert_default();
    Opening::Shared(state)
}
impl std::ops::Deref for Opening<'_> {
    type Target = State;
    fn deref(&self) -> &State {
        match self {
            Self::Own(state) => state,
            Self::Shared(state) => state.as_ref().unwrap(),
        }
    }
}
impl std::ops::DerefMut for Opening<'_> {
    fn deref_mut(&mut self) -> &mut State {
        match self {
            Self::Own(state) => state,
            Self::Shared(state) => state.as_mut().unwrap(),
        }
    }
}
impl State {
    pub fn version(&self) -> u64 {
        self.book.version
    }
    /// The host is to have some laid.
    pub fn is_due(&self) -> bool {
        self.book.due
    }
    /// Others are told of from here on.
    pub fn begin(&mut self) {
        self.book.turn += 1
    }
    /// It is to be laid if it is not yet.
    pub fn note(&mut self, way: &Way) {
        self.book.note(way)
    }
    pub fn dress(&self, way: &mut Way) {
        self.book.dress(way)
    }
    pub fn join(&mut self, from: &Way, to: &mut Way) {
        self.book.join(from, to)
    }
    /// What buses in view need is told of from here on (`want`).
    pub fn picture(&mut self) {
        self.book.picture += 1
    }
    pub fn want(&mut self, way: &Way) {
        self.book.want(way)
    }
    /// It is not known yet whether there is a road for it.
    pub fn waits(&self, way: &Way) -> bool {
        self.book.road(way).is_some_and(|r| r.seen.is_none())
    }
    /// There is none on the map.
    pub fn is_off(&self, way: &Way) -> bool {
        self.book.road(way).is_some_and(|r| r.whole && r.laid.is_none())
    }
    /// Which tiles to bring for a view; they are waited for until then.
    pub fn tiles(&mut self, q: &View) -> Change {
        let wanted = (!q.all).then(|| self.book.wanted());
        let change = self.shelf.tiles(q, wanted.as_ref());
        let ask: Vec<Tile> = change.ask.iter().map(|w| w.tile).collect();
        self.book.asked(&ask, q.all);
        change
    }
    /// Another process has read one.
    pub fn there(&mut self, t: Tile) {
        self.came(t, None);
    }
    /// The ways to be laid now, and by which tiles.
    pub fn batch(&mut self) -> (u64, Vec<Open>) {
        (self.shelf.version, self.open())
    }
    fn came(&mut self, t: Tile, roads: Option<Arc<Roads>>) -> bool {
        self.book.due = true;
        self.shelf.came(t, roads)
    }
    pub fn failed(&mut self, t: Tile, clock: f64) -> Option<f64> {
        self.book.due = true;
        self.shelf.failed(t, clock)
    }
    fn open(&mut self) -> Vec<Open> {
        self.book.open(&self.shelf, BATCH)
    }
    pub fn take(&mut self, version: u64, rows: Vec<Match>) {
        self.book.take(&self.shelf, version, rows)
    }
}
/// The line of a number, however long ago that was given.
pub fn line(id: usize) -> Option<Geometry> {
    let roads = shared();
    let mut lines = roads.book.roads.values().filter_map(|r| r.laid.as_ref()).chain(roads.book.joined.values());
    lines.find(|l| l.0 == id).map(|l| l.1.clone())
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
pub struct File {
    #[cfg_attr(feature = "bindings", schemars(with = "Vec<u32>"))]
    tile: Tile,
    /// In base64; nothing in it: there is no such tile.
    file: String,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
pub struct Failed {
    #[cfg_attr(feature = "bindings", schemars(with = "Vec<u32>"))]
    tile: Tile,
    clock: f64,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Question {
    /// Which tiles to bring for a view; they are waited for until then.
    Tiles(View),
    /// The same for a shelf elsewhere.
    Want(Want),
    /// That one is gone, with all it held. Ways that were laid stay so: buses drive on them.
    Forget,
    /// One of them. Whether it can be read and was still wanted; else it is `Failed`.
    File(File),
    /// Another process has it.
    There(#[cfg_attr(feature = "bindings", schemars(with = "Vec<u32>"))] Tile),
    /// How many seconds from now to ask for `Tiles` again.
    Failed(Failed),
    /// Some of the ways that wait for it are laid. Whether there are more.
    Lay,
    /// The same in three steps, for a host with the tiles elsewhere.
    Open,
    Match(Vec<Open>),
    Take(Take),
    /// The line of a number that a row of the fleet has in its `ride`, for a host that draws heights itself.
    Line(usize),
}

#[cfg(feature = "bindings")]
pub fn schema() -> Value {
    use schemars::schema_for;
    json!({"intent": schema_for!(Question), "actions": {
        "tiles": schema_for!(Change),
        "want": schema_for!(bool),
        "forget": schema_for!(bool),
        "file": schema_for!(bool),
        "there": schema_for!(bool),
        "failed": schema_for!(Option<f64>),
        "lay": schema_for!(bool),
        "open": schema_for!(Opened),
        "match": schema_for!(Vec<Match>),
        "take": schema_for!(bool),
        "line": schema_for!(Option<Laid>),
    }})
}

impl Question {
    pub fn answer(self) -> Value {
        match self {
            Self::Tiles(q) => json!(shared().tiles(&q)),
            Self::Want(q) => {
                shared().shelf.want(&q.ask, &q.drop, Try::default());
                json!(true)
            }
            Self::Forget => {
                shared().shelf.tiles.clear();
                json!(true)
            }
            Self::File(File { tile, file }) => {
                let file = base64::engine::general_purpose::STANDARD.decode(file);
                json!(file.is_ok_and(|f| take_file(tile, &f)))
            }
            Self::There(tile) => json!(shared().came(tile, None)),
            Self::Failed(Failed { tile, clock }) => json!(shared().failed(tile, clock)),
            Self::Lay => {
                // (a frame may be drawn meanwhile)
                let (open, version, drawn, more) = {
                    let mut s = shared();
                    (s.open(), s.shelf.version, s.shelf.drawn(), s.is_due())
                };
                let rows = lay(open, &drawn);
                shared().take(version, rows);
                json!(more)
            }
            Self::Open => {
                let mut s = shared();
                let rows = s.open();
                json!(Opened { version: s.shelf.version, rows })
            }
            Self::Match(open) => {
                let drawn = shared().shelf.drawn();
                json!(lay(open, &drawn))
            }
            Self::Take(q) => {
                shared().take(q.version, q.rows);
                json!(true)
            }
            Self::Line(id) => {
                let levels = |g: &Geometry| g.levels.as_deref().map(<[u8]>::to_vec);
                json!(super::body::told(id).map(|g| Laid {
                    levels: levels(&g),
                    points: g.line.points.clone(),
                    cum: g.line.cum.clone()
                }))
            }
        }
    }
}
/// The tiles of a map where they are read, away from it: in a worker of the browser, on a thread of the phone.
#[derive(Default)]
pub struct Read(HashMap<Tile, Arc<Roads>>);
impl Read {
    /// What is in a file, if it can be read.
    pub fn of(tile: Tile, file: &[u8]) -> Option<Self> {
        Some(Self(HashMap::from([(tile, Arc::new(Roads::read(file, tile)?))])))
    }
    /// That is held from now on.
    pub fn add(&mut self, tiles: Self) {
        self.0.extend(tiles.0)
    }
    /// …these are not any more.
    pub fn drop(&mut self, tiles: &[Tile]) {
        self.0.retain(|t, _| !tiles.contains(t))
    }
    /// …and lays ways on what is held. (Others may read theirs meanwhile.)
    pub fn layer(&self) -> impl FnOnce(Vec<Open>) -> Vec<Match> {
        let drawn = Drawn(self.0.clone());
        move |open| lay(open, &drawn)
    }
}
fn lay(open: Vec<Open>, drawn: &Drawn) -> Vec<Match> {
    let of = |o: Open| Match { key: o.key, laid: drawn.lay(&Line { points: o.points, cum: o.cum }) };
    open.into_iter().map(of).collect()
}
fn take_file(tile: Tile, file: &[u8]) -> bool {
    if !shared().shelf.is_asked(&tile) {
        return false;
    }
    let roads = Roads::read(file, tile);
    roads.is_some_and(|r| shared().came(tile, Some(Arc::new(r))))
}
/// A file as it came, for a host that need not write it as text: x and y before it.
pub fn packed(body: &[u8]) -> Option<bool> {
    let (x, rest) = body.split_first_chunk::<4>()?;
    let (y, file) = rest.split_first_chunk::<4>()?;
    Some(take_file([u32::from_le_bytes(*x), u32::from_le_bytes(*y)], file))
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A tile with all kinds of roads, and ways as the website laid them before it was done here.
    #[derive(Deserialize)]
    struct Told {
        tile: Tile,
        file: String,
        ways: Vec<ToldWay>,
    }
    #[derive(Deserialize)]
    struct ToldWay {
        name: String,
        way: Vec<Place>,
        /// Every fourth place and the last one; none: it lies as it was sent.
        laid: Option<Vec<Place>>,
        places: usize,
        km: f64,
        levels: Option<String>,
    }
    fn told() -> Told {
        serde_json::from_str(include_str!("../../tests/roads/laid.json")).unwrap()
    }
    impl Told {
        fn bytes(&self) -> Vec<u8> {
            base64::engine::general_purpose::STANDARD.decode(&self.file).unwrap()
        }
        fn roads(&self) -> Arc<Roads> {
            Arc::new(Roads::read(&self.bytes(), self.tile).unwrap())
        }
    }
    fn way(points: &[Place], key: u64) -> Way {
        let id = &crate::answer(&json!({"vehicle-map":{"register":{"points":points}}}).to_string());
        let id: Value = serde_json::from_str(id).unwrap();
        serde_json::from_value(json!({"id":id["is"][0],"start":0,"end":1,"key":key})).unwrap()
    }
    fn view(at: [f64; 2], wide: f64, high: f64, clock: f64) -> View {
        let [n, w] = <[f64; 2]>::from(off([at[0] - wide / 2., at[1] - high / 2.]));
        let [s, e] = <[f64; 2]>::from(off([at[0] + wide / 2., at[1] + high / 2.]));
        View { zoom: 17., tilted: false, view: [s, w, n, e], at: off(at), clock, dear: false, loads: true, all: true }
    }
    fn asked(c: &Change) -> Vec<Tile> {
        c.ask.iter().map(|w| w.tile).collect()
    }

    #[test]
    fn ways_are_laid_as_the_website_laid_them() {
        let told = told();
        let drawn = Drawn(HashMap::from([(told.tile, told.roads())]));
        for w in &told.ways {
            let line = Line::new(w.way.clone());
            let laid = drawn.lay(&line);
            assert_eq!(laid.is_some(), w.laid.is_some(), "{}", w.name);
            let Some((laid, wanted)) = laid.zip(w.laid.as_ref()) else { continue };
            assert_eq!(laid.points.len(), w.places, "{}", w.name);
            assert!((laid.cum[w.places - 1] - w.km).abs() < 1e-5, "{}", w.name);
            let last = laid.points.last().into_iter();
            for (k, (p, q)) in laid.points[..w.places - 1].iter().step_by(4).chain(last).zip(wanted).enumerate() {
                assert!(dist_m(*p, *q) < 0.02, "{} at {k}: {p:?}, {q:?}", w.name)
            }
            let levels = laid.levels.map(|l| l.iter().map(u8::to_string).collect::<String>());
            assert_eq!(levels, w.levels, "{}", w.name)
        }
    }

    #[test]
    fn a_file_that_is_damaged_or_empty() {
        let told = told();
        assert!(Roads::read(&told.bytes()[..200], told.tile).is_none());
        assert!(Roads::read(&[], told.tile).is_some_and(|r| r.pieces.is_empty()), "nothing is there");
    }

    #[test]
    fn what_is_in_view_is_held_and_no_more_than_so_many() {
        let mut shelf = Shelf::default();
        let mut see = |at: [f64; 2], wide, high| {
            let c = shelf.tiles(&view(at, wide, high, 0.), None);
            for t in asked(&c) {
                assert!(shelf.came(t, None))
            }
            (c, shelf.tiles.keys().copied().collect::<Vec<_>>())
        };
        for n in 0..60 {
            let at = [8530.5 + f64::from(n) * 0.7, 5766.5 + f64::from(n) * 0.3];
            let (_, held) = see(at, 2.4, 3.2);
            assert!(held.len() <= MOST);
            for d in [[0., 0.], [1.19, 1.59], [-1.19, -1.59], [1.19, -1.59]] {
                assert!(held.contains(&[at[0] + d[0], at[1] + d[1]].map(|v| v as u32)), "{n}: {d:?}")
            }
        }
        // Too many: the nearest first.
        let mut shelf = Shelf::default();
        let mut see = |at: [f64; 2]| {
            let c = shelf.tiles(&view(at, 4.5, 5.5, 0.), None);
            for t in asked(&c) {
                shelf.came(t, None);
            }
            (c, shelf.tiles.len())
        };
        let (first, _) = see([8530.5, 5766.5]);
        assert_eq!((first.ask.len(), first.ask[0].tile, first.drop.len()), (MOST, [8530, 5766], 0));
        assert_eq!(
            first.ask[0].address,
            "https://vectortiles.geo.admin.ch/tiles/ch.swisstopo.base.vt/v1.0.0/14/8530/5766.pbf"
        );
        for d in [[0., 0.], [1., 0.], [-1., 0.], [0., 1.], [0., -1.]] {
            let (c, _) = see([8530.5 + d[0] / 1700., 5766.5 + d[1] / 1700.]);
            assert!(c.ask.is_empty() && c.drop.is_empty(), "a metre asks for nothing")
        }
        let (moved, held) = see([8531.5, 5766.5]);
        assert!(moved.ask.len() < 9 && moved.ask.len() == moved.drop.len() && held == MOST);
        let none = |v: View| Shelf::default().tiles(&v, None).ask.is_empty();
        assert!(none(View { zoom: 14.1, ..view([8530.5, 5766.5], 1., 1., 0.) }));
        assert!(none(view([9000.5, 5766.5], 1., 1., 0.)), "the map ends before")
    }

    #[test]
    fn one_that_failed_is_asked_for_ever_more_rarely() {
        let (at, t) = ([8530.5, 5766.5], [8530, 5766]);
        let ask = |shelf: &mut Shelf, clock, all| shelf.tiles(&View { all, ..view(at, 0.5, 0.5, clock) }, None).ask;
        let mut shelf = Shelf::default();
        let mut clock = 0.;
        for wait in [20., 40., 80., 160., 320., 640., 640.] {
            assert!(!ask(&mut shelf, clock, true)[0].local);
            assert!(ask(&mut shelf, clock + 1., true).is_empty(), "it is on its way");
            assert_eq!(shelf.failed(t, clock), Some(wait));
            assert!(!shelf.is_coming(&t) && ask(&mut shelf, clock + wait - 0.1, true).is_empty());
            clock += wait
        }
        // The map itself is loading it: for a moment it is looked for on the device.
        let mut shelf = Shelf::default();
        let mut clock = 0.;
        for wait in [0.5, 0.5, 0.5, 5., 10.] {
            assert!(ask(&mut shelf, clock, false)[0].local);
            assert_eq!(shelf.failed(t, clock), Some(wait));
            assert_eq!(shelf.is_coming(&t), wait < 1., "{wait}");
            clock += wait
        }
        assert!(clock - 15. < PATIENCE);
        assert!(!ask(&mut shelf, clock - 1., true)[0].local, "now it may be loaded");
        // What is only looked for is in the view, and nothing round it.
        let near_edge =
            |all| Shelf::default().tiles(&View { all, ..view([8530.45, 5766.5], 0.88, 0.5, 0.) }, None).ask.len();
        assert_eq!((near_edge(true), near_edge(false)), (2, 1));
    }

    /// A bus in view goes through a tile.
    fn wanted(s: &mut State, t: Tile) {
        let place = |d: f64| off([f64::from(t[0]) + d, f64::from(t[1]) + d]);
        let w = way(&[place(0.4), place(0.6)], u64::from(t[0]) << 32 | u64::from(t[1]));
        s.note(&w);
        s.want(&w)
    }
    fn alone(q: View) -> View {
        View { loads: false, all: false, tilted: true, ..q }
    }

    #[test]
    fn only_a_few_are_loaded_and_only_for_buses_in_view() {
        let middle = [8530.5, 5766.5];
        let mut s = State::default();
        let look = |s: &mut State, at, clock| s.tiles(&alone(view(at, 6., 6., clock)));
        assert!(look(&mut s, middle, 0.).ask.is_empty(), "no bus, no tile");
        s.picture();
        wanted(&mut s, [8532, 5767]);
        wanted(&mut s, [8540, 5767]);
        let c = look(&mut s, middle, 0.);
        assert_eq!(asked(&c), [[8532, 5767]], "not for one that is out of view");
        assert!(!c.ask[0].local && look(&mut s, middle, 0.1).ask.is_empty(), "once");
        s.came([8532, 5767], Some(Arc::default()));
        assert!(look(&mut s, middle, 100.).ask.is_empty(), "it is there");
        s.picture();
        assert!(look(&mut s, middle, 200.).ask.is_empty(), "nobody needs one any more");

        // Buses everywhere: the nearest few of a view, and no more of them held than ever.
        let mut s = State::default();
        for n in 0..40 {
            let at = [middle[0] + f64::from(n) * 0.5, middle[1]];
            s.picture();
            for [x, y] in (0..7).flat_map(|x| (0..7).map(move |y| [x, y])) {
                wanted(&mut s, [at[0] as u32 + x - 3, at[1] as u32 + y - 3])
            }
            let c = look(&mut s, at, f64::from(n));
            assert!(c.ask.len() <= EXTRA && (n > 0 || c.ask.len() == EXTRA), "{n}: {}", c.ask.len());
            let far = |t: &Tile| (f64::from(t[0]) + 0.5 - at[0]).hypot(f64::from(t[1]) + 0.5 - at[1]);
            assert!(asked(&c).iter().all(|t| far(t) < 2.3));
            asked(&c).into_iter().for_each(|t| assert!(s.came(t, Some(Arc::default()))));
            assert!(s.shelf.tiles.len() <= MOST)
        }
    }

    #[test]
    fn nothing_is_loaded_where_the_map_does_that_or_where_it_may_not_be() {
        let t = [8530, 5766];
        let ask = |q: View| {
            let mut s = State::default();
            s.picture();
            wanted(&mut s, t);
            s.tiles(&q).ask.iter().map(|w| w.local).collect::<Vec<_>>()
        };
        let seen = || view([8530.5, 5766.5], 0.5, 0.5, 0.);
        assert_eq!(ask(alone(seen())), [false]);
        assert_eq!(ask(View { dear: true, ..alone(seen()) }), [true], "offline, or to save data");
        assert_eq!(ask(View { all: false, ..seen() }), [true], "the map loads it");
        assert_eq!(ask(View { dear: true, ..seen() }), [true], "the website, to save data");
    }

    #[test]
    fn a_way_is_laid_again_until_all_its_tiles_are_there() {
        let told = told();
        let [x, y] = told.tile;
        let long = &told.ways.iter().find(|w| w.name == "out of the tile").unwrap().way;
        let mut s = State::default();
        let mut w = way(long, 1);
        let raw = w.number();
        s.note(&w);
        assert!(s.is_due() && s.waits(&w));
        let at = [f64::from(x) + 1., f64::from(y) + 0.75];
        assert_eq!(s.tiles(&view(at, 0.4, 0.1, 0.)).ask.len(), 2);
        assert!(s.open().is_empty() && s.waits(&w), "its tiles are on their way");
        let lay = |s: &mut State| {
            let (open, version, drawn) = (s.open(), s.shelf.version, s.shelf.drawn());
            let n = open.len();
            s.take(version, lay(open, &drawn));
            n
        };
        assert!(s.came(told.tile, Some(told.roads())));
        assert_eq!(lay(&mut s), 0, "one is still missing");
        assert_eq!(s.failed([x + 1, y], 0.), Some(20.));
        assert_eq!((lay(&mut s), lay(&mut s)), (1, 0));
        assert!(!s.waits(&w));
        s.dress(&mut w);
        let first = w.number();
        assert_ne!(first, raw);
        assert_eq!(w.geometry().unwrap().levels.as_ref().map(|l| l[0]), Some(1), "in a tunnel");
        // The other tile comes after all.
        s.tiles(&view(at, 0.4, 0.1, 20.));
        assert!(s.came([x + 1, y], Some(Arc::default())));
        assert_eq!(lay(&mut s), 1);
        s.dress(&mut w);
        assert_ne!(w.number(), first);
        assert_eq!(lay(&mut s), 0, "now it is all there");
        // Where the map has no road.
        let mut off_road = way(&told.ways.iter().find(|w| w.name == "where there is nothing").unwrap().way, 2);
        s.note(&off_road);
        lay(&mut s);
        s.dress(&mut off_road);
        assert!(s.is_off(&off_road) && !s.is_off(&w) && !off_road.on_road);
    }

    #[test]
    fn a_page_and_its_worker_do_it_in_steps() {
        let told = told();
        let (mut page, mut worker) = (State::default(), State::default());
        let mut w = way(&told.ways[0].way, 1);
        page.note(&w);
        let [x, y] = told.tile.map(f64::from);
        let c = page.tiles(&view([x + 0.5, y + 0.5], 0.5, 0.5, 0.));
        worker.shelf.want(&asked(&c), &c.drop, Try::default());
        assert!(worker.came(told.tile, Some(told.roads())) && page.came(told.tile, None));
        // (as text, as it goes from the one to the other)
        let open: Vec<Open> = serde_json::from_value(json!(page.open())).unwrap();
        let rows: Vec<Match> = serde_json::from_value(json!(lay(open, &worker.shelf.drawn()))).unwrap();
        page.take(page.shelf.version, rows);
        page.dress(&mut w);
        let on = w.geometry().unwrap();
        assert!(dist_m(on.line.points[4], told.ways[0].laid.as_ref().unwrap()[1]) < 0.02);
        assert!(page.open().is_empty());
    }
}
