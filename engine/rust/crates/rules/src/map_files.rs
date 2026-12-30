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
const GROUND: [&str; 2] = ["base", "relief"];
/// The deepest zoom they have tiles for, and where they have any: west, south, east, north.
const DEEPEST: u8 = 14;
const BOUNDS: [f64; 4] = [3.57, 44.18, 13.66, 48.88];

/// Metres round a place, and round a stop of a journey.
const ROUND: f64 = 2500.0;
const STOP: f64 = 700.0;
/// Metres a second: faster is a ride.
const FAST: f64 = 5.0;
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
    /// They are here: is the map round it to be kept, and which files are that?
    Place(Place),
    /// The files of a journey.
    Journey(Journey),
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
    /// `trim` is asked after so many new bytes.
    trim_after_bytes: u64,
    /// So long what is seen goes first.
    place_after_s: f64,
    journey_after_s: f64,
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
#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct Place {
    at: Point,
    /// Metres a second; null: the phone does not say, the way from the last place does.
    speed: Option<f64>,
    /// Seconds of a clock that only goes forward.
    now: f64,
    stay: Option<Stay>,
    /// Of the place that is kept already.
    key: Option<String>,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct Round {
    stay: Stay,
    key: Option<String>,
    /// null: nothing is to be done.
    files: Option<Vec<Wanted>>,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct Journey {
    rides: Vec<Vec<Point>>,
    walks: Vec<Vec<Point>>,
    /// Where they board and get off.
    stops: Vec<Point>,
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
        "place": schema_for!(Round),
        "journey": schema_for!(Vec<Wanted>),
        "trim": schema_for!(Vec<Gone>),
    }})
}

impl Question {
    pub fn answer(self) -> Value {
        match self {
            Self::Policy(Access { located }) => crate::json(policy(located)),
            Self::File(File { address, located }) => crate::json(file(&address, located)),
            Self::Place(p) => crate::json(place(p)),
            Self::Journey(j) => crate::json(wanted(journey(&j))),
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
        trim_after_bytes: LIMIT - ROOM,
        place_after_s: 8.0,
        journey_after_s: 2.0,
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

fn place(p: Place) -> Round {
    let mut stay = p.stay.unwrap_or_default();
    if !(p.at.lat.is_finite() && p.at.lon.is_finite()) || !stay.is_worth_it(p.at, p.speed, p.now) {
        return Round { stay, key: p.key, files: None };
    }
    // (another one a few kilometres on)
    let key = format!("{}|{}", (p.at.lat * 40.0).round(), (p.at.lon * 30.0).round());
    let is_new = p.key.as_ref() != Some(&key);
    let files = is_new.then(|| {
        let mut tiles = Tiles::new();
        (5..=DEEPEST).for_each(|z| square(&mut tiles, z, p.at, ROUND));
        wanted(tiles)
    });
    Round { stay, key: Some(key), files }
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

fn wanted(tiles: Tiles) -> Vec<Wanted> {
    let addresses = tiles.into_iter().flat_map(|(z, x, y)| {
        GROUND.map(|g| format!("https://vectortiles.geo.admin.ch/tiles/ch.swisstopo.{g}.vt/v1.0.0/{z}/{x}/{y}.pbf"))
    });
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
        let trip = |rides, walks, stops| journey(&Journey { rides, walks, stops });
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
        let files = ask(json!({ "journey": { "rides": [], "walks": [], "stops": [BERN] } }));
        let files = files.as_array().unwrap();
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

    #[test]
    fn the_same_place_is_loaded_once_and_at_once_after_a_fresh_start() {
        let place = |at: Point, speed: f64, now: f64, before: &Value| {
            ask(
                json!({ "place": { "at": at, "speed": speed, "now": now, "stay": before["stay"], "key": before["key"] } }),
            )
        };
        let first = place(BERN, 1.0, 0.0, &Value::Null);
        assert!(first["files"].as_array().unwrap().len() > 50);
        let near = place(moved(BERN, 100.0, 100.0), 1.0, 60.0, &first);
        assert_eq!((&near["key"], &near["files"]), (&first["key"], &Value::Null));
        let on = place(moved(BERN, 9000.0, 0.0), 1.0, 9000.0, &near);
        assert!(on["key"] != first["key"] && on["files"].is_array());
        let ride = place(ZURICH, 30.0, 9001.0, &on);
        let stop = place(ZURICH, 0.0, 9010.0, &ride);
        assert!(ride["files"].is_null() && stop["files"].is_null() && stop["key"] == on["key"]);
        assert!(place(ZURICH, 0.0, 9011.0, &Value::Null)["files"].is_array(), "location was off for a while");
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
