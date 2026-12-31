//! Buses on the roads the base map draws. An answer's way for a bus runs along the middle of a street, a few metres off
//! the one on the map; here it is laid on that, on the right-hand lane, before the bus is first drawn, and never after:
//! nobody sees one change its track.
//!
//! `Shelf` is the part with the map's tiles: which are held, and what road lies where. `Book` is the part with the ways
//! of the buses, which the fleets look in. A host that has both in one place asks `Tiles`, brings the files (`File`,
//! `Failed`), and then `Lay` away from its frames, whenever a picture of the fleet says `lay`. One that reads the files in another process (the web's worker) has a
//! shelf there too: it is told `Want`, and answers `Match` for what the page has `Open`; the page is told `There` and
//! `Take`. Without any tiles a bus goes along its way as it was sent.
use super::body::{Geometry, Way};
use crate::geo::{between, kx, Line, Place, M_PER_DEG};
use base64::Engine;
use kante_tile::{Kind, Layer, Value as Tag, EXTENT};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::collections::{BTreeMap, HashMap};
use std::f64::consts::PI;
use std::sync::{Arc, Mutex, MutexGuard};

/// The deepest tiles there are.
const Z: u8 = 14;
/// From this zoom on roads are looked for: a little before buses are drawn true to size.
const NEAR: f64 = 14.2;
const NEAR_TILTED: f64 = 14.;
/// So many tiles are held at most.
const MOST: usize = 24;
/// A held one counts as so many tiles nearer: a small pan does not swap two that are about as far.
const LEAD: f64 = 0.5;
/// Seconds until one that could not be had is asked for again; and one that was only looked for on the device, which the
/// map itself may be loading.
const RETRY: f64 = 20.;
const RETRY_LOCAL: f64 = 1.;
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
/// Metres from a road's middle to the middle of a bus at its edge.
const EDGE: f64 = 1.525;

type Tile = [u32; 2];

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
    /// `again`: it was looked for before.
    Asked { again: bool },
    /// None: another process has it.
    Here(Option<Arc<Roads>>),
    /// `at`: not before then again. `soon`: that is worth waiting for.
    Failed { at: f64, soon: bool },
}
impl Held {
    fn is_held(&self) -> bool {
        !matches!(self, Self::Failed { .. })
    }
}

#[derive(Default)]
struct Shelf {
    tiles: BTreeMap<Tile, Held>,
    /// One more with every tile that came.
    version: u64,
    /// The last were looked for on the device only.
    local: bool,
}

/// What the map shows.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
pub struct View {
    zoom: f64,
    #[serde(default)]
    tilted: bool,
    /// South, west, north, east.
    #[cfg_attr(feature = "bindings", schemars(with = "Vec<f64>"))]
    view: [f64; 4],
    at: Place,
    clock: f64,
    /// The view tells nothing of whoever looks at it. Else only what the device has is looked at.
    public: bool,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize)]
struct Wanted {
    #[cfg_attr(feature = "bindings", schemars(with = "Vec<u32>"))]
    tile: Tile,
    address: String,
    /// Not from the network.
    local: bool,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Default, Serialize)]
pub struct Change {
    ask: Vec<Wanted>,
    /// These are held no more.
    #[cfg_attr(feature = "bindings", schemars(with = "Vec<Vec<u32>>"))]
    drop: Vec<Tile>,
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
    fn tiles(&mut self, q: &View) -> Change {
        let near = q.zoom >= if q.tilted { NEAR_TILTED } else { NEAR };
        let [s, w, n, e] = q.view;
        if !near || ![s, w, n, e, q.at.lat, q.at.lon, q.clock].iter().all(|v| v.is_finite()) || s > n || w > e {
            return Change::default();
        }
        // (a little round the view, but what the device has is only what was in it)
        let round = if q.public { 0.1 } else { 0. };
        let (dx, dy) = ((e - w) * round, (n - s) * round);
        let from = on(Place { lat: n + dy, lon: w - dx });
        let to = on(Place { lat: s - dy, lon: e + dx });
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
        let mut need: Vec<(f64, Tile)> =
            range(0).flat_map(|x| range(1).map(move |y| [x, y])).map(|t| (far(&t), t)).collect();
        need.sort_by(|a, b| a.0.total_cmp(&b.0));
        need.truncate(MOST);
        let local = !q.public;
        // (what the device did not have may be loaded by now)
        let again = self.local && !local;
        let due = |t: &Tile| match self.tiles.get(t) {
            None => true,
            Some(Held::Failed { at, .. }) => again || q.clock >= *at,
            Some(_) => false,
        };
        let ask: Vec<Tile> = need.iter().map(|n| n.1).filter(due).collect();
        self.local = local;
        if ask.is_empty() {
            return Change::default();
        }
        let held = self.tiles.values().filter(|h| h.is_held()).count();
        let mut drop = vec![];
        if held + ask.len() > MOST {
            drop.extend(self.tiles.keys().filter(|t| !need.iter().any(|n| n.1 == **t)).copied())
        }
        self.want(&ask, &drop);
        let wanted = |tile: Tile| Wanted { tile, address: crate::map_files::base_tile(Z, tile[0], tile[1]), local };
        Change { ask: ask.into_iter().map(wanted).collect(), drop }
    }
    fn want(&mut self, ask: &[Tile], drop: &[Tile]) {
        self.tiles.retain(|t, _| !drop.contains(t));
        for t in ask {
            // (a host with one shelf only says it twice)
            if self.is_asked(t) {
                continue;
            }
            let again = matches!(self.tiles.get(t), Some(Held::Failed { .. }));
            self.tiles.insert(*t, Held::Asked { again });
        }
    }
    fn is_asked(&self, t: &Tile) -> bool {
        matches!(self.tiles.get(t), Some(Held::Asked { .. }))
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
        let Some(Held::Asked { again }) = self.tiles.get(&t) else { return None };
        let (wait, soon) = if self.local { (RETRY_LOCAL, !again) } else { (RETRY, false) };
        self.tiles.insert(t, Held::Failed { at: clock + wait, soon });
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
    /// All of its tiles were there then.
    whole: bool,
    /// It stays as it is.
    drawn: bool,
    used: u64,
}

#[derive(Default)]
struct Book {
    roads: HashMap<u64, Road>,
    /// One more when some were laid.
    version: u64,
    turn: u64,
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
        self.roads.insert(key, Road { raw, tiles, laid: None, seen: None, whole: false, drawn: false, used: turn });
        self.due = true
    }
    /// These are on their way: who drives there waits for them.
    fn asked(&mut self, tiles: &[Tile]) {
        for r in self.roads.values_mut().filter(|r| !r.drawn && !r.whole) {
            if r.tiles.iter().any(|t| tiles.contains(t)) {
                r.seen = None
            }
        }
    }
    /// Those to be laid now, the last ones told of first.
    fn open(&mut self, shelf: &Shelf, most: usize) -> Vec<Open> {
        let is_due = |r: &Road| !r.drawn && !r.whole && r.seen != Some(shelf.version);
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
            let Some(r) = self.roads.get_mut(&m.key).filter(|r| !r.drawn && !r.whole) else { continue };
            // (another tile was asked for since)
            if r.tiles.iter().any(|t| shelf.is_coming(t)) {
                continue;
            }
            r.seen = Some(version);
            r.whole =
                r.tiles.iter().all(|t| matches!(shelf.tiles.get(t), Some(Held::Here(_)))) && version == shelf.version;
            if let Some(l) = m.laid.filter(|l| l.points.len() == l.cum.len() && l.points.len() > 1) {
                let line = Geometry::laid(l.points, l.cum, l.levels);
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
    fn waits(&self, way: &Way) -> bool {
        way.key.and_then(|key| self.roads.get(&key)).is_some_and(|r| !r.drawn && r.seen.is_none())
    }
    fn draw(&mut self, way: &Way) {
        if let Some(r) = way.key.and_then(|key| self.roads.get_mut(&key)) {
            r.drawn = true;
            // (it was laid while this was drawn: too late)
            r.laid.take_if(|(id, _)| *id != way.number());
        }
    }
}

#[derive(Default)]
pub struct State {
    shelf: Shelf,
    book: Book,
}
static STATE: Mutex<Option<State>> = Mutex::new(None);

/// All the maps of an app have the same roads.
pub struct Shared(MutexGuard<'static, Option<State>>);
pub fn shared() -> Shared {
    let mut state = STATE.lock().unwrap_or_else(|e| e.into_inner());
    state.get_or_insert_default();
    Shared(state)
}
impl std::ops::Deref for Shared {
    type Target = State;
    fn deref(&self) -> &State {
        self.0.as_ref().unwrap()
    }
}
impl std::ops::DerefMut for Shared {
    fn deref_mut(&mut self) -> &mut State {
        self.0.as_mut().unwrap()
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
    /// `note`: it is to be laid if it is not yet.
    pub fn dress(&mut self, way: &mut Way, note: bool) {
        if note {
            self.book.note(way)
        }
        self.book.dress(way)
    }
    pub fn waits(&self, way: &Way) -> bool {
        self.book.waits(way)
    }
    pub fn draw(&mut self, way: &Way) {
        self.book.draw(way)
    }
    fn tiles(&mut self, q: &View) -> Change {
        let change = self.shelf.tiles(q);
        let ask: Vec<Tile> = change.ask.iter().map(|w| w.tile).collect();
        self.book.asked(&ask);
        change
    }
    fn came(&mut self, t: Tile, roads: Option<Arc<Roads>>) -> bool {
        self.book.due = true;
        self.shelf.came(t, roads)
    }
    fn failed(&mut self, t: Tile, clock: f64) -> Option<f64> {
        self.book.due = true;
        self.shelf.failed(t, clock)
    }
    fn open(&mut self) -> Vec<Open> {
        self.book.open(&self.shelf, BATCH)
    }
    fn take(&mut self, version: u64, rows: Vec<Match>) {
        self.book.take(&self.shelf, version, rows)
    }
}
/// The line of a number, however long ago that was given.
pub fn line(id: usize) -> Option<Geometry> {
    shared().book.roads.values().filter_map(|r| r.laid.as_ref()).find(|l| l.0 == id).map(|l| l.1.clone())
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
    /// That one is gone, with all it held.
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
                shared().shelf.want(&q.ask, &q.drop);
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
    use crate::geo::dist_m;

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
    fn view(at: [f64; 2], wide: f64, high: f64, clock: f64, public: bool) -> View {
        let [n, w] = <[f64; 2]>::from(off([at[0] - wide / 2., at[1] - high / 2.]));
        let [s, e] = <[f64; 2]>::from(off([at[0] + wide / 2., at[1] + high / 2.]));
        View { zoom: 17., tilted: false, view: [s, w, n, e], at: off(at), clock, public }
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
            let c = shelf.tiles(&view(at, wide, high, 0., true));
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
            let c = shelf.tiles(&view(at, 4.5, 5.5, 0., true));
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
        assert!(Shelf::default().tiles(&View { zoom: 14.1, ..view([8530.5, 5766.5], 1., 1., 0., true) }).ask.is_empty())
    }

    #[test]
    fn one_that_failed_is_asked_for_again_and_one_that_may_not_be_loaded_only_looked_for() {
        let at = [8530.5, 5766.5];
        let mut shelf = Shelf::default();
        let ask = |shelf: &mut Shelf, clock, public| shelf.tiles(&view(at, 0.5, 0.5, clock, public)).ask;
        assert!(!ask(&mut shelf, 0., true)[0].local);
        assert_eq!(shelf.failed([8530, 5766], 0.), Some(20.));
        assert!(ask(&mut shelf, 19.9, true).is_empty());
        assert_eq!(ask(&mut shelf, 20., true).len(), 1);
        let mut shelf = Shelf::default();
        assert!(ask(&mut shelf, 0., false)[0].local);
        assert_eq!(shelf.failed([8530, 5766], 0.), Some(1.));
        assert!(shelf.is_coming(&[8530, 5766]), "the map itself may be loading it");
        assert!(ask(&mut shelf, 0.5, false).is_empty());
        assert!(!ask(&mut shelf, 0.6, true)[0].local, "now it may be loaded");
        assert_eq!(ask(&mut Shelf::default(), 0., false).len(), 1);
        shelf.failed([8530, 5766], 0.6);
        assert!(!shelf.is_coming(&[8530, 5766]));
        // Nothing round the view is looked for when that says where somebody is.
        let near_edge = |public| Shelf::default().tiles(&view([8530.45, 5766.5], 0.88, 0.5, 0., public)).ask.len();
        assert_eq!((near_edge(true), near_edge(false)), (2, 1));
    }

    #[test]
    fn a_way_is_laid_again_until_it_is_drawn() {
        let told = told();
        let [x, y] = told.tile;
        let long = &told.ways.iter().find(|w| w.name == "out of the tile").unwrap().way;
        let mut s = State::default();
        let mut w = way(long, 1);
        let raw = w.number();
        s.dress(&mut w, true);
        assert!(s.is_due() && s.waits(&w));
        let at = [f64::from(x) + 1., f64::from(y) + 0.75];
        assert_eq!(s.tiles(&view(at, 0.4, 0.1, 0., true)).ask.len(), 2);
        assert!(s.open().is_empty() && s.waits(&w), "its tiles are on their way");
        let lay = |s: &mut State| {
            let (open, version, drawn) = (s.open(), s.shelf.version, s.shelf.drawn());
            let n = open.len();
            s.take(version, lay(open, &drawn));
            n
        };
        assert!(s.came(told.tile, Some(told.roads())));
        assert_eq!(lay(&mut s), 0, "one is still missing");
        s.failed([x + 1, y], 0.);
        assert_eq!((lay(&mut s), lay(&mut s)), (1, 0));
        assert!(!s.waits(&w));
        s.dress(&mut w, false);
        let first = w.number();
        assert_ne!(first, raw);
        assert_eq!(w.geometry().unwrap().levels.as_ref().map(|l| l[0]), Some(1), "in a tunnel");
        // The other tile comes after all, before it was drawn.
        s.tiles(&view(at, 0.4, 0.1, 20., true));
        assert!(s.came([x + 1, y], Some(Arc::default())));
        assert_eq!(lay(&mut s), 1);
        s.dress(&mut w, false);
        assert_ne!(w.number(), first);
        assert_eq!(lay(&mut s), 0, "now it is all there");
        // One that was drawn as it was sent stays so.
        let mut late = way(long, 2);
        s.dress(&mut late, true);
        s.draw(&late);
        assert_eq!(lay(&mut s), 0);
        s.dress(&mut late, false);
        assert!(!s.waits(&late) && late.geometry().unwrap().levels.is_none());
    }

    #[test]
    fn a_page_and_its_worker_do_it_in_steps() {
        let told = told();
        let (mut page, mut worker) = (State::default(), State::default());
        let mut w = way(&told.ways[0].way, 1);
        page.dress(&mut w, true);
        let [x, y] = told.tile.map(f64::from);
        let c = page.tiles(&view([x + 0.5, y + 0.5], 0.5, 0.5, 0., true));
        worker.shelf.want(&asked(&c), &c.drop);
        assert!(worker.came(told.tile, Some(told.roads())) && page.came(told.tile, None));
        // (as text, as it goes from the one to the other)
        let open: Vec<Open> = serde_json::from_value(json!(page.open())).unwrap();
        let rows: Vec<Match> = serde_json::from_value(json!(lay(open, &worker.shelf.drawn()))).unwrap();
        page.take(page.shelf.version, rows);
        page.dress(&mut w, false);
        let on = w.geometry().unwrap();
        assert!(dist_m(on.line.points[4], told.ways[0].laid.as_ref().unwrap()[1]) < 0.02);
        assert!(page.open().is_empty());
    }
}
