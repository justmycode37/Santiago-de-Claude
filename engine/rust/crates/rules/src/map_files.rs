//! Which of the map's files stay on the device, for tunnels, mountains and abroad, and which go when the app may not know
//! any more where somebody is. The host has the disk, the network and the permission; it asks here for each file.
//!
//! A file lies on a shelf, a folder of the host's. What was loaded while the app may know the place says where somebody
//! was, so it has a shelf of its own (`Located`), as has the map round them (`Place`): both go as a whole.
//! docs/map-engine.md, "Offline".
use crate::geo::{dist_m, offset, Place as At};
use serde::{Deserialize, Serialize};
#[cfg(any(test, feature = "bindings"))]
use serde_json::json;
use serde_json::Value;
use std::collections::BTreeSet;

// In this order they are searched for a file.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Copy, Debug, PartialEq, Eq, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum Shelf {
    // Fonts and signs: the same for everybody, everywhere.
    Common,
    // Seen while the app did not know where they are.
    Seen,
    // The journey that is followed.
    Journey,
    // Round where they are.
    Place,
    // Seen while the app may know where they are.
    Located,
}
const SHELVES: [Shelf; 5] = [Shelf::Common, Shelf::Seen, Shelf::Journey, Shelf::Place, Shelf::Located];

/// All together at most; what is trimmed goes down to `ROOM`, so that it is not done for each file.
const LIMIT: u64 = 300_000_000;
const ROOM: u64 = 260_000_000;
const DAY: u32 = 86_400;

/// Services whose files are the map's. All else that passes through the same door is not kept.
const TILES: [&str; 3] =
    ["https://vectortiles.geo.admin.ch/tiles/", "https://wmts.geo.admin.ch/1.0.0/", "https://tiles.mapterhorn.com/"];
const COMMON: [&str; 2] = ["https://vectortiles.geo.admin.ch/fonts/", "https://vectortiles.geo.admin.ch/styles/"];
/// A tile of the drawn map is built from both (crates/map/tests/offline.rs compares them with the styles).
const BASE: &str = "base";
const GROUND: [&str; 2] = [BASE, "relief"];
/// The deepest zoom they have tiles for, and where they have any: west, south, east, north.
const DEEPEST: u8 = 14;
pub(crate) const BOUNDS: [f64; 4] = [3.57, 44.18, 13.66, 48.88];

/// Metres round a place, and round a stop of a journey.
const ROUND: f64 = 2500.0;
const STOP: f64 = 700.0;
/// Metres a second: faster is a ride.
const FAST: f64 = 5.0;
/// What is seen goes first, and what is changed at once in many small steps comes once.
const AFTER_PLACE_S: f64 = 8.0;
const AFTER_WAYS_S: f64 = 2.0;
/// After a failure, twice as long each time.
const AGAIN_S: f64 = 30.0;
const AGAIN_MOST_S: f64 = 3600.0;
/// Without a network one looks again now and then, should nobody say that there is one.
const LOOK_S: f64 = 300.0;
/// A ride is over after so many seconds within so many metres.
const REST_S: f64 = 120.0;
const REST_M: f64 = 500.0;

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Question {
    /// What the host does by itself.
    Policy(Access),
    /// Where a file belongs; null: it is not kept.
    File(File),
    /// They are here. Asked with every fix that is on the map.
    Place(Place),
    /// The ways of the journey they follow, whenever they are others; without any: they follow none.
    Journey(Journey),
    /// How a load ended that was not cancelled.
    Ended(Ended),
    /// There is a network again that may be used, or a setting allows it again.
    Online(Before),
    /// The app may not know the place any more.
    Forget(Before),
    /// Of all that is there, what has to go.
    Trim(Vec<Held>),
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct Access {
    /// The app may know where they are.
    located: bool,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct Policy {
    shelves: Vec<Shelf>,
    /// They go at once, as a whole.
    forget: Vec<Shelf>,
    /// Where files go that a journey or a place needs no more; null: nowhere, they are deleted.
    leftovers: Option<Shelf>,
    /// Answers that say "there is no such tile". It is kept too, as an empty file: without it the tiles beside it would wait.
    nothing: Vec<u32>,
    /// Answers that say "not now". The next file is asked for all the same, but after `failures` of them, no answer
    /// counted too, it is enough: the load ends as `Failed`.
    again: Vec<u32>,
    failures: u32,
    /// `trim` is asked after so many new bytes.
    trim_after_bytes: u64,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct File {
    address: String,
    located: bool,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct Kept {
    name: String,
    shelf: Shelf,
    /// Older: it is still the answer, at once, and is asked for again behind it.
    old_after_s: u32,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Copy, Deserialize, Serialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct Point {
    lat: f64,
    lon: f64,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Copy, Deserialize, Serialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct Spot {
    at: Point,
    time: f64,
}

/// Whether they are on a ride. The host keeps it in memory, from one fix to the next.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Copy, Default, Deserialize, Serialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct Stay {
    last: Option<Spot>,
    /// Where and since when they have been slow; null: there was no ride yet.
    since: Option<Spot>,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Copy, Debug, PartialEq, Eq, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum Phase {
    // The host has it to do.
    Loading,
    // It failed, and is tried again.
    Waiting,
    // All of it is there.
    Done,
}

/// What is wanted on one shelf.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Deserialize, Serialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct Work {
    key: String,
    turn: u32,
    tries: u32,
    phase: Phase,
}

/// What is loaded ahead of the map: one place and one journey, the next takes the place of the last. The host keeps it
/// in memory as it is, from one question to the next, and does what `Step` says. Nothing else about when, what and
/// whether again is its own.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Default, Deserialize, Serialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct Ahead {
    stay: Option<Stay>,
    place: Option<Work>,
    journey: Option<Work>,
    /// Of the last load that was begun.
    turn: u32,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct Before {
    /// null: the app has just begun.
    ahead: Option<Ahead>,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct Place {
    ahead: Option<Ahead>,
    at: Point,
    /// Metres a second; null: the phone does not say, the way from the last place does.
    speed: Option<f64>,
    /// Seconds of a clock that only goes forward.
    now: f64,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct Journey {
    ahead: Option<Ahead>,
    rides: Vec<Vec<Point>>,
    walks: Vec<Vec<Point>>,
    /// Where they board and get off.
    stops: Vec<Point>,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Copy, Debug, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Outcome {
    // Every file is there, or there is none.
    Done,
    // Data is saved, or there is no network: nothing was asked for any more.
    Dear,
    Failed,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct Ended {
    ahead: Option<Ahead>,
    shelf: Shelf,
    turn: u32,
    outcome: Outcome,
}

/// First what is cancelled, then what is begun.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct Step {
    ahead: Ahead,
    cancel: Vec<Shelf>,
    start: Vec<Start>,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct Start {
    shelf: Shelf,
    turn: u32,
    after_s: f64,
    /// All that is to be on the shelf then, and nothing else; null: the same as the last time.
    files: Option<Vec<Wanted>>,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct Wanted {
    address: String,
    name: String,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct Held {
    shelf: Shelf,
    name: String,
    bytes: u64,
    /// When it was loaded, in seconds.
    time: f64,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct Gone {
    shelf: Shelf,
    name: String,
}

#[cfg(feature = "bindings")]
pub fn schema() -> Value {
    use schemars::schema_for;
    json!({"intent": schema_for!(Question), "actions": {
        "policy": schema_for!(Policy),
        "file": schema_for!(Option<Kept>),
        "place": schema_for!(Step),
        "journey": schema_for!(Step),
        "ended": schema_for!(Step),
        "online": schema_for!(Step),
        "forget": schema_for!(Step),
        "trim": schema_for!(Vec<Gone>),
    }})
}

impl Question {
    pub fn answer(self) -> Value {
        match self {
            Self::Policy(Access { located }) => crate::json(policy(located)),
            Self::File(File { address, located }) => crate::json(file(&address, located)),
            Self::Place(p) => crate::json(place(p)),
            Self::Journey(j) => crate::json(ways(j)),
            Self::Ended(e) => crate::json(ended(e)),
            Self::Online(b) => crate::json(online(b.ahead)),
            Self::Forget(b) => crate::json(forget(b.ahead)),
            Self::Trim(held) => crate::json(trim(held)),
        }
    }
}

fn policy(located: bool) -> Policy {
    Policy {
        shelves: SHELVES.to_vec(),
        forget: if located { vec![] } else { vec![Shelf::Place, Shelf::Located] },
        leftovers: located.then_some(Shelf::Located),
        nothing: vec![204, 400, 404],
        again: [408, 425, 429].into_iter().chain(500..600).collect(),
        failures: 3,
        trim_after_bytes: LIMIT - ROOM,
    }
}

/// The address as the name of one file, each address another one; none for what no service of the map is asked for.
fn name(address: &str) -> Option<String> {
    let path = address.strip_prefix("https://")?;
    let is_known = |c: char| c.is_ascii_alphanumeric() || "/%.,_-@".contains(c);
    (path.len() <= 200 && path.chars().all(is_known)).then(|| path.replace('/', "+").replace('%', "="))
}

fn file(address: &str, located: bool) -> Option<Kept> {
    let is_of = |services: &[&str]| services.iter().any(|s| address.starts_with(s));
    let (shelf, days) = if is_of(&COMMON) {
        (Shelf::Common, 30)
    } else if is_of(&TILES) {
        (if located { Shelf::Located } else { Shelf::Seen }, 7)
    } else {
        return None;
    };
    Some(Kept { name: name(address)?, shelf, old_after_s: days * DAY })
}

impl From<Point> for At {
    fn from(p: Point) -> Self {
        Self { lat: p.lat, lon: p.lon }
    }
}

impl Stay {
    /// Not on a ride, which would load one place after the other all along the line (the journey's own part covers its
    /// way), nor at each stop of it.
    fn is_worth_it(&mut self, at: Point, speed: Option<f64>, now: f64) -> bool {
        let here = Spot { at, time: now };
        let last = self.last.replace(here);
        let gone = || {
            let l = last.filter(|l| now > l.time)?;
            Some(dist_m(l.at.into(), at.into()) / (now - l.time))
        };
        if speed.or_else(gone).unwrap_or(0.0) > FAST {
            self.since = Some(here);
            return false;
        }
        let Some(since) = self.since else { return true };
        if dist_m(since.at.into(), at.into()) > REST_M {
            self.since = Some(here);
            return false;
        }
        if now - since.time < REST_S {
            return false;
        }
        self.since = None;
        true
    }
}

impl Step {
    fn new(ahead: Option<Ahead>) -> Self {
        Self { ahead: ahead.unwrap_or_default(), cancel: vec![], start: vec![] }
    }

    fn work(&mut self, shelf: Shelf) -> Option<&mut Option<Work>> {
        match shelf {
            Shelf::Place => Some(&mut self.ahead.place),
            Shelf::Journey => Some(&mut self.ahead.journey),
            _ => None,
        }
    }

    /// Not wanted any more. What is on the shelf stays there.
    fn drop(&mut self, shelf: Shelf) {
        let last = self.work(shelf).and_then(Option::take);
        if last.is_some_and(|w| w.phase != Phase::Done) {
            self.cancel.push(shelf);
        }
    }

    fn begin(&mut self, shelf: Shelf, key: String, tiles: Tiles) {
        self.drop(shelf);
        self.ahead.turn += 1;
        let turn = self.ahead.turn;
        if let Some(work) = self.work(shelf) {
            *work = Some(Work { key, turn, tries: 0, phase: Phase::Loading });
            self.start.push(Start { shelf, turn, after_s: after(shelf), files: Some(wanted(tiles)) });
        }
    }
}

fn after(shelf: Shelf) -> f64 {
    if shelf == Shelf::Place {
        AFTER_PLACE_S
    } else {
        AFTER_WAYS_S
    }
}

fn place(p: Place) -> Step {
    let mut step = Step::new(p.ahead);
    if !(p.at.lat.is_finite() && p.at.lon.is_finite()) {
        return step;
    }
    let mut stay = step.ahead.stay.unwrap_or_default();
    let is_worth_it = stay.is_worth_it(p.at, p.speed, p.now);
    step.ahead.stay = Some(stay);
    if !is_worth_it {
        // (they ride away from it: what is not there yet is of no use)
        if step.ahead.place.as_ref().is_some_and(|w| w.phase != Phase::Done) {
            step.drop(Shelf::Place);
        }
        return step;
    }
    // (another one a few kilometres on)
    let key = format!("{}|{}", (p.at.lat * 40.0).round(), (p.at.lon * 30.0).round());
    if step.ahead.place.as_ref().is_none_or(|w| w.key != key) {
        let mut tiles = Tiles::new();
        (5..=DEEPEST).for_each(|z| square(&mut tiles, z, p.at, ROUND));
        step.begin(Shelf::Place, key, tiles);
    }
    step
}

fn ways(mut j: Journey) -> Step {
    let mut step = Step::new(j.ahead.take());
    let tiles = journey(&j);
    if tiles.is_empty() {
        step.drop(Shelf::Journey);
        return step;
    }
    // (FNV-1a: the same way has the same key on every platform)
    let hash = tiles
        .iter()
        .flat_map(|(z, x, y)| [u32::from(*z), *x, *y])
        .fold(0xcbf2_9ce4_8422_2325_u64, |h, n| (h ^ u64::from(n)).wrapping_mul(0x0100_0000_01b3));
    let key = format!("{}|{hash:x}", tiles.len());
    if step.ahead.journey.as_ref().is_none_or(|w| w.key != key) {
        step.begin(Shelf::Journey, key, tiles);
    }
    step
}

/// It is tried again by itself, the longer it fails the more seldom. What is there already is not loaded again.
fn ended(e: Ended) -> Step {
    let mut step = Step::new(e.ahead);
    let turn = step.ahead.turn + 1;
    // (one that was cancelled meanwhile has another turn, and says nothing)
    let Some(work) = step.work(e.shelf).and_then(Option::as_mut).filter(|w| w.turn == e.turn) else { return step };
    if e.outcome == Outcome::Done {
        work.phase = Phase::Done;
        return step;
    }
    let after_s = if e.outcome == Outcome::Dear {
        LOOK_S
    } else {
        work.tries = work.tries.saturating_add(1);
        (AGAIN_S * f64::from(work.tries.min(20) - 1).exp2()).min(AGAIN_MOST_S)
    };
    (work.phase, work.turn) = (Phase::Waiting, turn);
    step.ahead.turn = turn;
    step.start.push(Start { shelf: e.shelf, turn, after_s, files: None });
    step
}

fn online(ahead: Option<Ahead>) -> Step {
    let mut step = Step::new(ahead);
    for shelf in [Shelf::Place, Shelf::Journey] {
        let turn = step.ahead.turn + 1;
        let Some(work) = step.work(shelf).and_then(Option::as_mut).filter(|w| w.phase == Phase::Waiting) else {
            continue;
        };
        *work = Work { key: std::mem::take(&mut work.key), turn, tries: 0, phase: Phase::Loading };
        step.ahead.turn = turn;
        step.cancel.push(shelf);
        step.start.push(Start { shelf, turn, after_s: after(shelf), files: None });
    }
    step
}

fn forget(ahead: Option<Ahead>) -> Step {
    let mut step = Step::new(ahead);
    step.ahead.stay = None;
    step.drop(Shelf::Place);
    step
}

/// Zoom, column, row: the coarse ones first, which show all of it.
type Tiles = BTreeSet<(u8, u32, u32)>;

/// Where one walks, boards and gets off from near, and the way between from further out.
fn journey(j: &Journey) -> Tiles {
    let mut tiles = Tiles::new();
    for z in 6..=12 {
        j.rides.iter().chain(&j.walks).for_each(|l| line(&mut tiles, z, l));
    }
    for z in 13..=DEEPEST {
        j.walks.iter().for_each(|l| line(&mut tiles, z, l));
        j.stops.iter().for_each(|s| square(&mut tiles, z, *s, STOP));
    }
    tiles
}

fn address(ground: &str, z: u8, x: u32, y: u32) -> String {
    format!("https://vectortiles.geo.admin.ch/tiles/ch.swisstopo.{ground}.vt/v1.0.0/{z}/{x}/{y}.pbf")
}
/// Where a tile with the roads and rails of the map is.
pub fn base_tile(z: u8, x: u32, y: u32) -> String {
    address(BASE, z, x, y)
}

fn wanted(tiles: Tiles) -> Vec<Wanted> {
    let addresses = tiles.into_iter().flat_map(|(z, x, y)| GROUND.map(|g| address(g, z, x, y)));
    addresses.filter_map(|address| Some(Wanted { name: name(&address)?, address })).collect()
}

/// In tiles of this zoom, from the north-west.
fn on(z: u8, p: Point) -> (f64, f64) {
    let side = f64::from(z).exp2();
    let lat = p.lat.clamp(-85.0, 85.0).to_radians();
    let y = 0.5 - lat.tan().asinh() / std::f64::consts::TAU;
    ((p.lon + 180.0) / 360.0 * side, y * side)
}

fn add(tiles: &mut Tiles, z: u8, x: f64, y: f64) {
    let [west, south, east, north] = BOUNDS;
    let ((left, top), (right, bottom)) =
        (on(z, Point { lat: north, lon: west }), on(z, Point { lat: south, lon: east }));
    let (x, y) = (x.floor(), y.floor());
    if x >= left.floor() && x <= right.floor() && y >= top.floor() && y <= bottom.floor() {
        tiles.insert((z, x as u32, y as u32));
    }
}

fn square(tiles: &mut Tiles, z: u8, p: Point, reach: f64) {
    let corner = |east, north| {
        let c = offset(p.into(), east, north);
        on(z, Point { lat: c.lat, lon: c.lon })
    };
    let ((left, top), (right, bottom)) = (corner(-reach, reach), corner(reach, -reach));
    if ![left, top, right, bottom].iter().all(|v| v.is_finite()) {
        return;
    }
    for x in left.floor() as i64..=right.floor() as i64 {
        for y in top.floor() as i64..=bottom.floor() as i64 {
            add(tiles, z, x as f64, y as f64);
        }
    }
}

/// Every tile the line goes through.
fn line(tiles: &mut Tiles, z: u8, l: &[Point]) {
    for pair in l.windows(2) {
        let (a, b) = (on(z, pair[0]), on(z, pair[1]));
        // (from one end of the country to the other are some 700 of the finest: more is no place on this map)
        let is_line = [a.0, a.1, b.0, b.1].iter().all(|v| v.is_finite());
        if !is_line || (b.0 - a.0).abs() + (b.1 - a.1).abs() > 2000.0 {
            continue;
        }
        // (where it crosses from one tile into the next: between two crossings it is in one)
        let mut cuts = vec![0.0, 1.0];
        for (from, to) in [(a.0, b.0), (a.1, b.1)] {
            let (low, high) = (from.min(to).ceil() as i64, from.max(to).floor() as i64);
            cuts.extend((low..=high).filter(|_| from != to).map(|edge| (edge as f64 - from) / (to - from)));
        }
        cuts.sort_by(f64::total_cmp);
        for c in cuts.windows(2) {
            let t = (c[0] + c[1]) / 2.0;
            add(tiles, z, a.0 + (b.0 - a.0) * t, a.1 + (b.1 - a.1) * t);
        }
    }
}

/// The oldest first. (One that is used is loaded again every week, and is as new then.) What a journey or a place needs stays.
fn trim(mut held: Vec<Held>) -> Vec<Gone> {
    let mut bytes: u64 = held.iter().map(|h| h.bytes).sum();
    if bytes <= LIMIT {
        return vec![];
    }
    held.retain(|h| matches!(h.shelf, Shelf::Seen | Shelf::Located));
    held.sort_by(|a, b| a.time.total_cmp(&b.time));
    let mut gone = vec![];
    for h in held {
        if bytes <= ROOM {
            break;
        }
        bytes -= h.bytes;
        gone.push(Gone { shelf: h.shelf, name: h.name });
    }
    gone
}

#[cfg(test)]
mod tests {
    use super::*;

    fn ask(question: Value) -> Value {
        let said: Value = serde_json::from_str(&crate::answer(&json!({ "map-files": question }).to_string())).unwrap();
        assert!(said.get("wrong").is_none(), "{said}");
        said["is"].clone()
    }
    const BERN: Point = Point { lat: 46.9488, lon: 7.4391 };
    const ZURICH: Point = Point { lat: 47.3779, lon: 8.5403 };
    fn moved(p: Point, east: f64, north: f64) -> Point {
        let p = offset(p.into(), east, north);
        Point { lat: p.lat, lon: p.lon }
    }
    fn of(tiles: &Tiles, z: u8) -> Vec<(u32, u32)> {
        tiles.iter().filter(|t| t.0 == z).map(|t| (t.1, t.2)).collect()
    }

    #[test]
    fn what_tells_a_place_is_forgotten_and_nothing_else() {
        let tile = "https://vectortiles.geo.admin.ch/tiles/ch.swisstopo.base.vt/v1.0.0/14/8530/5765.pbf";
        let shelf = |address: &str, located: bool| {
            ask(json!({ "file": { "address": address, "located": located } }))["shelf"].clone()
        };
        assert_eq!([shelf(tile, true), shelf(tile, false)], ["located", "seen"]);
        for located in [true, false] {
            let font = "https://vectortiles.geo.admin.ch/fonts/Frutiger%20Neue%20Bold/0-255.pbf";
            assert_eq!(shelf(font, located), "common");
            for other in ["file:///a.svm", "http://tiles.mapterhorn.com/1/1/1.webp", "https://example.com/14/1/1.pbf"] {
                assert!(ask(json!({ "file": { "address": other, "located": located } })).is_null(), "{other}");
            }
        }
        let may = ask(json!({ "policy": { "located": true } }));
        assert_eq!((&may["forget"], &may["leftovers"]), (&json!([]), &json!("located")));
        let may_not = ask(json!({ "policy": { "located": false } }));
        assert_eq!((&may_not["forget"], &may_not["leftovers"]), (&json!(["place", "located"]), &Value::Null));
    }

    #[test]
    fn a_name_is_one_file_and_no_way_out_of_the_shelf() {
        let service = "https://vectortiles.geo.admin.ch/tiles/";
        assert_eq!(name(&format!("{service}a/1%20.pbf")).unwrap(), "vectortiles.geo.admin.ch+tiles+a+1=20.pbf");
        for wrong in ["a?b=1", "a\\b", "a b", "a+b", "a=b", "ä", &"a".repeat(200)] {
            assert_eq!(name(&format!("{service}{wrong}")), None, "{wrong}");
        }
        assert!(!name(&format!("{service}../../x")).unwrap().contains('/'));
    }

    #[test]
    fn round_a_place_is_a_few_dozen_tiles_without_holes() {
        let mut tiles = Tiles::new();
        (5..=DEEPEST).for_each(|z| square(&mut tiles, z, BERN, ROUND));
        assert!((9..=30).contains(&of(&tiles, 14).len()) && tiles.len() < 70, "{}", tiles.len());
        for (east, north) in [(0.0, 0.0), (2400.0, 2400.0), (-2400.0, 2400.0), (700.0, -2400.0)] {
            for z in 5..=DEEPEST {
                let (x, y) = on(z, moved(BERN, east, north));
                assert!(tiles.contains(&(z, x as u32, y as u32)), "{z} {east} {north}");
            }
        }
    }

    #[test]
    fn a_journey_is_near_only_where_one_walks() {
        let trip = |rides, walks, stops| journey(&Journey { ahead: None, rides, walks, stops });
        let tiles =
            trip(vec![vec![ZURICH, BERN]], vec![vec![BERN, moved(BERN, 300.0, 0.0)], vec![BERN]], vec![ZURICH, BERN]);
        let zooms: BTreeSet<u8> = tiles.iter().map(|t| t.0).collect();
        assert_eq!(zooms, (6..=14).collect());
        assert!(of(&tiles, 14).len() < 14);
        // (side by side or corner to corner, all the way)
        let far = of(&tiles, 12);
        for (x, y) in &far {
            assert!(far.iter().any(|(a, b)| (a, b) != (x, y) && x.abs_diff(*a) + y.abs_diff(*b) == 1), "{x} {y}");
        }
        assert!(trip(vec![], vec![], vec![]).is_empty());
        let on_foot = trip(vec![], vec![vec![BERN, ZURICH]], vec![]);
        assert!(!of(&on_foot, 6).is_empty() && !of(&on_foot, 14).is_empty(), "a way on foot is there from far too");
        let odd = Point { lat: f64::NAN, lon: 7.0 };
        let abroad = Point { lat: 40.4, lon: -3.7 };
        assert!(trip(vec![vec![odd, BERN]], vec![], vec![odd, abroad]).is_empty());
    }

    #[test]
    fn both_files_of_a_tile_are_wanted() {
        let said = ask(json!({ "journey": { "rides": [], "walks": [], "stops": [BERN] } }));
        let files = said["start"][0]["files"].as_array().unwrap();
        let of = |g: &str| files.iter().filter(|f| f["address"].as_str().unwrap().contains(g)).count();
        assert!(of(".base.vt/") > 0 && of(".base.vt/") == of(".relief.vt/"));
        for f in files {
            let kept = ask(json!({ "file": { "address": f["address"], "located": true } }));
            assert_eq!(kept["name"], f["name"], "the map finds it under the name it was kept");
        }
    }

    #[test]
    fn on_a_ride_the_places_along_it_are_not_kept() {
        let mut stay = Stay::default();
        assert!(stay.is_worth_it(BERN, Some(1.2), 0.0));
        // ten minutes on a train that stops for a minute every three, from the second one on, then on foot
        let (mut east, mut kept) = (0.0, vec![]);
        for t in 1..=900 {
            let speed = match t {
                601.. => 1.2,
                _ if t % 180 < 60 => 0.0,
                _ => 30.0,
            };
            east += speed;
            let told = (t % 2 == 0).then_some(speed);
            if stay.is_worth_it(moved(BERN, east, 0.0), told, f64::from(t)) && t > 60 {
                kept.push(t);
            }
        }
        assert_eq!(kept, (720..=900).collect::<Vec<_>>());
    }

    fn here(at: Point, speed: f64, now: f64, before: &Value) -> Value {
        ask(json!({ "place": { "at": at, "speed": speed, "now": now, "ahead": before["ahead"] } }))
    }
    fn on_the_way(line: &[Point], before: &Value) -> Value {
        ask(json!({ "journey": { "rides": [], "walks": [line], "stops": [], "ahead": before["ahead"] } }))
    }
    fn end(shelf: &str, outcome: &str, before: &Value) -> Value {
        let turn = &before["ahead"][shelf]["turn"];
        ask(json!({ "ended": { "ahead": before["ahead"], "shelf": shelf, "turn": turn, "outcome": outcome } }))
    }
    fn is_idle(said: &Value) -> bool {
        said["start"] == json!([]) && said["cancel"] == json!([])
    }

    #[test]
    fn the_same_place_is_loaded_once_and_at_once_after_a_fresh_start() {
        let first = here(BERN, 1.0, 0.0, &Value::Null);
        assert!(first["start"][0]["files"].as_array().unwrap().len() > 50 && first["start"][0]["afterS"] == 8.0);
        let there = end("place", "done", &first);
        let near = here(moved(BERN, 100.0, 100.0), 1.0, 60.0, &there);
        assert!(is_idle(&there) && is_idle(&near));
        let on = here(moved(BERN, 9000.0, 0.0), 1.0, 9000.0, &near);
        assert!(on["start"][0]["files"].is_array() && on["cancel"] == json!([]));
        let far = here(moved(BERN, 19000.0, 0.0), 1.0, 19000.0, &on);
        assert_eq!(far["cancel"], json!(["place"]), "the last one was still on its way");
        let there = end("place", "done", &far);
        let ride = here(ZURICH, 30.0, 19001.0, &there);
        let stop = here(ZURICH, 0.0, 19010.0, &ride);
        assert!(is_idle(&ride) && is_idle(&stop));
        assert!(here(ZURICH, 0.0, 0.0, &Value::Null)["start"][0]["files"].is_array(), "location was off for a while");
        assert_eq!(here(ZURICH, 30.0, 19001.0, &far)["cancel"], json!(["place"]), "they ride away from it");
    }

    #[test]
    fn a_failure_is_tried_again_by_itself_the_longer_the_more_seldom() {
        let mut said = on_the_way(&[BERN, moved(BERN, 300.0, 0.0)], &Value::Null);
        let mut waits = vec![];
        for _ in 0..9 {
            said = end("journey", "failed", &said);
            let start = &said["start"][0];
            assert!(start["files"].is_null() && start["turn"] == said["ahead"]["journey"]["turn"]);
            waits.push(start["afterS"].as_f64().unwrap());
        }
        assert_eq!(waits, [30.0, 60.0, 120.0, 240.0, 480.0, 960.0, 1920.0, 3600.0, 3600.0]);
        said = end("journey", "dear", &said);
        assert_eq!(said["start"][0]["afterS"], 300.0);
        let on = ask(json!({ "online": { "ahead": said["ahead"] } }));
        assert_eq!((&on["cancel"], &on["start"][0]["afterS"]), (&json!(["journey"]), &json!(2.0)));
        assert!(is_idle(&ask(json!({ "online": { "ahead": on["ahead"] } }))), "it is on its way already");
        assert_eq!(end("journey", "failed", &on)["start"][0]["afterS"], 30.0, "from the beginning");
        assert!(is_idle(&end("journey", "done", &on)));
    }

    #[test]
    fn another_way_of_the_same_journey_takes_the_place_of_the_last() {
        let line = [BERN, moved(BERN, 300.0, 0.0)];
        let first = on_the_way(&line, &Value::Null);
        assert!(is_idle(&on_the_way(&line, &first)), "the same one");
        let other = on_the_way(&[BERN, moved(BERN, 0.0, 5000.0)], &first);
        assert_eq!((&other["cancel"], other["start"][0]["files"].is_array()), (&json!(["journey"]), true));
        let late = json!({ "ahead": other["ahead"], "shelf": "journey", "turn": first["ahead"]["journey"]["turn"],
            "outcome": "failed" });
        assert!(is_idle(&ask(json!({ "ended": late }))), "one that was cancelled says nothing");
        let none = on_the_way(&[], &end("journey", "failed", &other));
        assert_eq!((&none["cancel"], &none["ahead"]["journey"]), (&json!(["journey"]), &Value::Null));
        assert!(is_idle(&on_the_way(&[], &none)));
    }

    #[test]
    fn a_forgotten_place_is_not_loaded_and_the_journey_goes_on() {
        let both = on_the_way(&[BERN, ZURICH], &here(BERN, 1.0, 0.0, &Value::Null));
        let gone = ask(json!({ "forget": { "ahead": both["ahead"] } }));
        assert_eq!((&gone["cancel"], &gone["start"]), (&json!(["place"]), &json!([])));
        assert!(gone["ahead"]["place"].is_null() && gone["ahead"]["stay"].is_null());
        assert_eq!(gone["ahead"]["journey"], both["ahead"]["journey"]);
        assert!(here(BERN, 1.0, 1.0, &gone)["start"][0]["files"].is_array());
    }

    #[test]
    fn the_oldest_goes_first_and_what_is_needed_stays() {
        let held = |shelf: &str, name: &str, bytes: u64, time: f64| json!({ "shelf": shelf, "name": name, "bytes": bytes, "time": time });
        let mb = 1_000_000;
        let there = |more: u64| {
            json!({ "trim": [
                held("journey", "j", 90 * mb, 1.0), held("place", "p", 10 * mb, 1.0), held("common", "f", 10 * mb, 1.0),
                held("located", "new", 50 * mb, 9.0), held("seen", "old", 60 * mb, 2.0),
                held("located", "older", more * mb, 1.5), held("seen", "newest", 60 * mb, 10.0),
            ] })
        };
        assert_eq!(ask(there(20)), json!([]));
        assert_eq!(
            ask(there(25)),
            json!([{ "shelf": "located", "name": "older" }, { "shelf": "seen", "name": "old" }])
        );
    }
}
