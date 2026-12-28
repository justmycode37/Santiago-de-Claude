//! The engine in a browser or in the iPhone app: the server's own answering code (`kante-answer`) over the timetable of the whole country
//! and those parts of the map that a question needs.
use anyhow::{bail, ensure, Context, Result};
use kante_answer::{answers, file, overlay::Overlay, pb, state::Moved, App, Finite, Status};
use kante_core::{ground::Piece, Ground};
use kante_raptor::Router;
use prost::Message;
use std::collections::{BTreeMap, BTreeSet};
use std::sync::Arc;

pub mod base;
#[cfg(not(target_arch = "wasm32"))]
pub mod ffi;
pub mod ground;
#[cfg(not(target_arch = "wasm32"))]
pub mod pack;
mod places;
use ground::{Square, Tile};
use places::Local;

/// Of the files: a program reads only those of its own format. One more with every change to what is in them.
pub const FORMAT: u32 = 3;
/// Limits on older pieces when rebuilding the network or going idle.
/// Count edges and access features here. The per-question limit still counts edges only.
const JOINED_WEIGHT: usize = 15_000;
const KEPT_WEIGHT: usize = 40_000;
/// A question that needs more of the map than this is for the server, before this device has no memory left. Every hundredth trip does,
/// between two cities mostly.
const WAYS_AT_MOST: usize = 300_000;
/// Lines of rides, in blocks.
const SHAPES_KEPT: usize = 12;
const SHAPES_AT_REST: usize = 4;

pub enum Answer {
    /// The response message.
    Done(Vec<u8>),
    /// These files are missing: `add` them and ask again.
    Wants(Vec<String>),
    Refused(Status),
}

pub struct Engine {
    pub app: App,
    ground: Arc<Ground>,
    release: u64,
    trips: u64,
    lifts: (f32, Vec<f32>),
    cells: BTreeMap<String, Piece>,
    /// `stale`: not all of the squares that the question needs are in the network yet; `ways`: how many it has.
    tiles: Vec<Loaded>,
    stale: bool,
    ways: usize,
    question: u64,
    /// `WAYS_AT_MOST`, or fewer where there is less memory.
    pub ways_at_most: usize,
    ids: ground::Ids,
    places: Local,
    /// The blocks of `shapes` that are loaded, the oldest first.
    shapes: Vec<usize>,
    /// Which forecast the days are of, whether there are learned times, and which.
    occupancy: Option<u64>,
    profiles: (Option<u64>, Option<u64>),
    was: Option<BTreeSet<String>>,
    /// Where it may keep what it has unpacked.
    #[cfg(not(target_arch = "wasm32"))]
    folder: Option<std::path::PathBuf>,
}

/// `asked`: the last question that needed it.
struct Loaded {
    cell: Piece,
    tile: Square,
    asked: u64,
}

impl Engine {
    /// `data`: the file `base`.
    pub fn new(data: &[u8]) -> Result<Engine> {
        let (release, base) = base::read(data)?;
        Self::of(release, base)
    }
    /// With the large arrays in files in `folder`, for the system to read as they are needed: they do not count as this app's memory.
    /// `None`: they are not there yet, `data` is needed.
    #[cfg(not(target_arch = "wasm32"))]
    pub fn in_folder(folder: &std::path::Path, release: u64, data: Option<&[u8]>) -> Result<Option<Engine>> {
        let file = folder.join("base.kept");
        let base = match (base::kept::read(&file, release), data) {
            (Ok(b), _) => b,
            (Err(_), None) => return Ok(None),
            (Err(_), Some(data)) => {
                let (own, b) = base::read(data)?;
                ensure!(own == release, "a file of another release");
                // (a full disk only means that all of it is in memory)
                match base::kept::write(&file, release, &b) {
                    Ok(()) => {
                        drop(b);
                        base::kept::read(&file, release)?
                    }
                    Err(_) => b,
                }
            }
        };
        let mut e = Self::of(release, base)?;
        e.folder = Some(folder.to_owned());
        kante_core::pool::released();
        Ok(Some(e))
    }
    fn of(release: u64, base: base::Base) -> Result<Engine> {
        let base::Base { map, tt, links, paths, shapes } = base;
        ensure!(
            links.links.len() == tt.stops.len() && paths.off.len() == tt.stops.len() + 1,
            "links or footpaths of another timetable"
        );
        let (tt, ground) = (Arc::new(tt), Arc::new(Ground::new(map.cells.iter().copied())));
        let mut app = App::new(tt.clone(), Router::new(tt), true);
        (app.links, app.fp_normal, app.walk_bbox, app.walks_abroad) =
            (Some(links), paths, map.walk_bbox, map.walks_abroad);
        if !shapes.is_empty() {
            let blocks = (0..shapes.hop_kind.len().div_ceil(kante_shapes::BLOCK)).map(|_| None).collect();
            app.shapes = Some(kante_shapes::Shapes {
                lazy: Some(kante_shapes::Lazy { ground: ground.clone(), blocks }),
                ..shapes
            });
        }
        let places = Local::new(map.near, map.text, ground.clone(), release);
        app.search = Some(Box::new(places.clone()));
        app.ground = Some(ground.clone());
        let cells = map.cells.iter().map(|&c| (c.file(), c)).collect();
        let mut e = Engine {
            app,
            ground,
            release,
            trips: map.trips,
            lifts: map.lifts,
            cells,
            tiles: Vec::new(),
            stale: true,
            ways: 0,
            question: 0,
            ways_at_most: WAYS_AT_MOST,
            ids: Default::default(),
            places,
            shapes: Vec::new(),
            occupancy: None,
            profiles: (None, None),
            was: None,
            #[cfg(not(target_arch = "wasm32"))]
            folder: None,
        };
        e.join()?;
        Ok(e)
    }

    /// Of the squares that the answers looked at: this question's.
    fn note_used(&mut self) {
        let used = self.ground.take_used();
        for t in self.tiles.iter_mut().filter(|t| used.contains(&t.cell)) {
            t.asked = self.question;
        }
    }

    fn join(&mut self) -> Result<()> {
        if !self.stale {
            return Ok(());
        }
        self.note_used();
        self.tiles.sort_by_key(|t| std::cmp::Reverse(t.asked));
        let upto = |most: usize| {
            let mut weight = 0;
            self.tiles
                .iter()
                .take_while(|t| {
                    weight += t.tile.weight();
                    t.asked == self.question || weight <= most
                })
                .count()
        };
        let (joined, kept) = (upto(JOINED_WEIGHT), upto(KEPT_WEIGHT));
        self.tiles.truncate(kept);
        self.ways = self.tiles[..joined].iter().map(|t| t.tile.ways()).sum();
        self.ground.set(self.tiles[..joined].iter().map(|t| t.cell));
        // (the old network makes room for the new one)
        let hours = self.app.walk.take().map_or_else(Vec::new, |w| w.graph().attrs.edge_hours.to_vec());
        self.app.doors = None;
        note("tiles");
        let tiles: Vec<&Square> = self.tiles[..joined].iter().map(|t| &t.tile).collect();
        let part = ground::join(&tiles, &self.ground, &self.lifts)?;
        let links = &mut self.app.links.as_mut().context("no links")?.links;
        for l in links.iter_mut() {
            l.snap_edge = u32::MAX;
        }
        // What was found of the places asked about before still holds.
        let (old, new) = (std::mem::replace(&mut self.ids, part.ids), &self.ids);
        let hours_now = &part.walk.graph().attrs.edge_hours;
        let edge = |e: u32| new.edge_at(old.edge(e)?);
        self.app.reaches.get_mut().move_to(&Moved {
            edge: &edge,
            door: &|d| new.door_at(old.door(d)?),
            hours: &|h| {
                let e = edge(hours.get(h as usize)?[0])?;
                hours_now.binary_search_by_key(&e, |x| x[0]).ok().map(|i| hours_now[i][1])
            },
        });
        for (s, e) in part.stops {
            links[s as usize].snap_edge = e;
        }
        (self.app.walk, self.app.doors) = (Some(part.walk), Some(part.doors));
        self.stale = false;
        note("joined");
        Ok(())
    }

    /// How much of the map this question needs, so far.
    fn asks_for(&self) -> usize {
        self.tiles.iter().filter(|t| t.asked == self.question).map(|t| t.tile.ways()).sum()
    }
    fn is_too_much(&self) -> bool {
        self.asks_for() > self.ways_at_most
    }

    /// Whether this square is here: then it will be in the network.
    fn recall(&mut self, cell: Piece) -> bool {
        let Some(t) = self.tiles.iter_mut().find(|t| t.cell == cell) else { return false };
        (t.asked, self.stale) = (self.question, true);
        true
    }

    /// A file that was wanted. `None`: there is no such file, or it cannot be had.
    pub fn add(&mut self, name: &str, data: Option<&[u8]>) -> Result<()> {
        match name.split_once('/').context("no such file")? {
            ("occupancy", day) => {
                let (day, mut f) = (day.parse()?, self.app.occupancy.write());
                let f = Arc::get_mut(&mut f).context("in use")?;
                if let Some(d) = data {
                    f.add(file::read_one(d, 0)?);
                }
                f.have.get_or_insert_default().insert(day);
            }
            ("live", "profiles") => {
                if let Some(d) = data {
                    *self.app.profiles.write() = file::read_one(d, 0)?;
                }
                self.profiles.1 = self.profiles.0;
            }
            (kind, rest) => {
                let data = data.with_context(|| format!("{name} is missing"))?;
                match kind {
                    "ground" => {
                        let cell = *self.cells.get(name).context("no such square")?;
                        // (of what is too much no more is unpacked: `ask` says so)
                        if !self.is_too_much() && !self.recall(cell) {
                            self.tiles.push(Loaded {
                                cell,
                                tile: file::read_one::<Tile>(data, self.release)?.unpack()?,
                                asked: self.question,
                            });
                            self.stale = true;
                        }
                    }
                    "shapes" => {
                        let lazy = self.app.shapes.as_mut().and_then(|s| s.lazy.as_mut()).context("no shapes")?;
                        let n = rest.parse()?;
                        *lazy.blocks.get_mut(n).context("no such block")? = Some(file::read_one(data, self.release)?);
                        self.shapes.push(n);
                    }
                    "footpaths" => {
                        let paths = file::read(data, self.release, base::get_footpaths)?.1;
                        #[cfg(not(target_arch = "wasm32"))]
                        let paths = match &self.folder {
                            Some(f) => base::kept::footpaths(
                                &f.join(format!("{}.kept", if rest == "few" { "few" } else { "step-free" })),
                                self.release,
                                paths,
                            ),
                            None => paths,
                        };
                        *(if rest == "few" { &mut self.app.fp_few } else { &mut self.app.fp_step_free }) = paths;
                    }
                    "near" | "search" => self.places.add(name, data, self.release)?,
                    _ => bail!("no such file"),
                }
            }
        }
        Ok(())
    }

    /// What live data has to be of to go with this timetable.
    pub fn trips(&self) -> u64 {
        self.trips
    }

    /// The server's live data, and what its clock says (this device's own may be wrong). Nothing: the timetable alone.
    pub fn live(&mut self, data: Option<&[u8]>, now: Option<i64>) -> Result<()> {
        let o: Overlay = data.map(|d| file::read_one(d, 0)).transpose()?.unwrap_or_default();
        ensure!(data.is_none() || o.trips == self.trips, "live data of another timetable");
        if let Some(now) = now {
            kante_answer::moment::set_clock(now);
        }
        if self.occupancy != o.occupancy.map(|o| o.2) {
            self.occupancy = o.occupancy.map(|o| o.2);
            *self.app.occupancy.write() = Arc::new(kante_answer::occupancy::Forecast {
                days: o.occupancy.map(|o| (o.0, o.1)),
                have: o.occupancy.map(|_| Default::default()),
                ..Default::default()
            });
        }
        if data.is_some() && o.profiles.is_none() {
            (*self.app.profiles.write(), self.profiles.1) = (Default::default(), None);
        }
        self.profiles.0 = o.profiles;
        o.apply(&self.app);
        Ok(())
    }

    /// `method`: a call of the API that needs nothing but the timetable, the map and the live data.
    pub fn ask(&mut self, method: &str, request: &[u8]) -> Result<Answer> {
        let answer = self.go_on(method, request);
        if answer.is_err() {
            self.give_up();
        }
        answer
    }
    fn go_on(&mut self, method: &str, request: &[u8]) -> Result<Answer> {
        if self.was.is_none() {
            self.places.trim();
            self.trim_shapes(SHAPES_KEPT);
            self.note_used();
            self.question += 1;
            // Reuse even a large joined graph until another piece is needed
            // or rest() trims it. A cache hit should not rebuild the graph.
            self.app.router.remember(true);
        }
        let answer = loop {
            // (also what was there already)
            self.note_used();
            if self.is_too_much() {
                self.tiles.retain(|t| t.asked != self.question);
                self.stale = true;
                self.join()?;
                self.drop_question();
                return Ok(Answer::Wants(vec![kante_search::near::ELSEWHERE.into()]));
            }
            self.join()?;
            self.ground.take();
            if self.profiles.0.is_some() && self.profiles.0 != self.profiles.1 {
                self.ground.want("live/profiles".into());
            }
            note("ask");
            let answer = answer(&self.app, method, request)?;
            note("answered");
            let mut wants = self.ground.take();
            if wants.is_empty() {
                break answer;
            }
            // Some may only not be in the network.
            wants.retain(|w| self.cells.get(w).copied().is_none_or(|c| !self.recall(c)));
            if wants.is_empty() {
                continue;
            }
            // Every round has to bring something new.
            let had = self.was.get_or_insert_default();
            let more = wants.iter().filter(|w| had.insert(w.to_string())).count();
            if more == 0 {
                bail!("{} did not help", wants.join(", "));
            }
            return Ok(Answer::Wants(wants));
        };
        self.drop_question();
        Ok(match answer {
            Ok(m) => Answer::Done(m),
            Err(s) => Answer::Refused(s),
        })
    }
    fn drop_question(&mut self) {
        self.was = None;
        self.app.router.remember(false);
    }
    /// A question is given up before its answer.
    pub fn give_up(&mut self) {
        self.drop_question();
    }

    /// Nobody has asked for a while: what only makes a next question quicker goes, but for what is round the last places.
    pub fn rest(&mut self) {
        if self.was.is_some() {
            return;
        }
        kante_core::pool::trim(std::time::Duration::ZERO);
        self.places.rest();
        self.trim_shapes(SHAPES_AT_REST);
        if self.tiles.iter().map(|t| t.tile.weight()).sum::<usize>() > KEPT_WEIGHT {
            self.note_used();
            self.question += 1;
            self.stale = true;
            // (if it fails, it is done with the next question, which then says so)
            let _ = self.join();
        }
        kante_core::pool::released();
    }
    fn trim_shapes(&mut self, kept: usize) {
        if let Some(lazy) = self.app.shapes.as_mut().and_then(|s| s.lazy.as_mut()) {
            for b in self.shapes.drain(..self.shapes.len().saturating_sub(kept)) {
                lazy.blocks[b] = None;
            }
        }
    }
    /// How many ways the network has.
    #[cfg(feature = "mem")]
    pub fn ways(&self) -> usize {
        self.ways
    }
    /// What of the memory is for what, each of it let go of in turn (examples/memory.rs).
    #[cfg(all(feature = "mem", not(target_arch = "wasm32")))]
    pub fn parts(self) -> Vec<(&'static str, usize)> {
        use kante_core::mem::heap;
        let (mut out, mut left) = (Vec::new(), heap());
        let mut was = |what: &'static str, out: &mut Vec<_>| {
            let now = heap();
            out.push((what, left.saturating_sub(now)));
            left = now;
        };
        let Engine { app, ground, tiles, ids, places, cells, lifts, .. } = self;
        kante_core::pool::trim(std::time::Duration::ZERO);
        was("scratch between searches", &mut out);
        drop(tiles);
        was("squares of the map, unpacked", &mut out);
        let App {
            tt,
            router,
            walk,
            links,
            fp_normal,
            fp_step_free,
            fp_few,
            search,
            live,
            profiles,
            occupancy,
            doors,
            shapes,
            reaches,
            ground: g,
            ..
        } = app;
        drop((walk, ids));
        was("network of ways", &mut out);
        drop(doors);
        was("doors", &mut out);
        drop(reaches);
        was("walks round places", &mut out);
        drop((search, places));
        was("places", &mut out);
        drop(shapes);
        was("lines of rides", &mut out);
        drop((fp_step_free, fp_few));
        was("footpaths, step-free and few", &mut out);
        drop(fp_normal);
        was("footpaths", &mut out);
        drop(links);
        was("links", &mut out);
        drop(live);
        was("live data", &mut out);
        drop((profiles, occupancy));
        was("learned times and forecast", &mut out);
        drop(router);
        was("router: days and bounds", &mut out);
        drop(tt);
        was("timetable", &mut out);
        drop((ground, g, cells, lifts));
        was("the rest", &mut out);
        out
    }
}

#[cfg(all(target_arch = "wasm32", feature = "mem"))]
fn note(what: &str) {
    web_log(&format!("{what}: {:.0} MB, {}", mem::used() / 1e6, kante_core::mem::scratch_line()));
}
#[cfg(all(target_arch = "wasm32", feature = "mem"))]
#[wasm_bindgen::prelude::wasm_bindgen]
extern "C" {
    #[wasm_bindgen(js_namespace = console, js_name = log)]
    fn web_log(s: &str);
}
#[cfg(not(all(target_arch = "wasm32", feature = "mem")))]
fn note(_: &str) {}

fn answer(app: &App, method: &str, request: &[u8]) -> Result<Result<Vec<u8>, Status>> {
    fn to<M: Message + Default + Finite>(request: &[u8]) -> Result<M> {
        let mut m = M::decode(request)?;
        m.finite();
        Ok(m)
    }
    fn bytes<M: Message>(r: Result<M, Status>) -> Result<Result<Vec<u8>, Status>> {
        Ok(r.map(|m| m.encode_to_vec()))
    }
    match method {
        "Plan" => bytes(answers::Plan::asked(app, to(request)?).and_then(|p| {
            let trips = p.trips(app)?;
            let second = if app.short() { Vec::new() } else { p.second(app) };
            Ok(p.answer(trips, second))
        })),
        "Prepare" => answers::Plan::prepare(app, &to(request)?).map_or_else(|e| Ok(Err(e)), |()| Ok(Ok(Vec::new()))),
        "PlanWalk" => bytes(answers::plan_walk(app, to(request)?).and_then(|f| f(app))),
        "Reach" => bytes(answers::reach(app, to(request)?).and_then(|f| f(app))),
        "Departures" => bytes(answers::departures(app, to(request)?).map(|f| f(app))),
        "GetTrip" => bytes(answers::get_trip(app, to(request)?)),
        "Reverse" => bytes(answers::reverse(app, to::<pb::ReverseRequest>(request)?)),
        "Search" => {
            let asked: pb::SearchRequest = to(request)?;
            // Places of a kind are only in the server's index.
            if let (false, Some(ground)) = (asked.tags.is_empty(), &app.ground) {
                ground.want(kante_search::near::ELSEWHERE.into());
            }
            bytes(answers::search(app, asked))
        }
        _ => bail!("{method} is not answered here"),
    }
}

#[cfg(all(target_arch = "wasm32", feature = "mem"))]
mod mem {
    use std::alloc::{GlobalAlloc, Layout, System};
    pub static mut LIVE: usize = 0;
    pub static mut PEAK: usize = 0;
    struct Count;
    unsafe impl GlobalAlloc for Count {
        unsafe fn alloc(&self, l: Layout) -> *mut u8 {
            unsafe {
                LIVE += l.size();
                if LIVE > PEAK {
                    PEAK = LIVE;
                }
                System.alloc(l)
            }
        }
        unsafe fn dealloc(&self, p: *mut u8, l: Layout) {
            unsafe {
                LIVE -= l.size();
                System.dealloc(p, l)
            }
        }
    }
    #[global_allocator]
    static A: Count = Count;
    #[wasm_bindgen::prelude::wasm_bindgen]
    pub fn used() -> f64 {
        unsafe { LIVE as f64 }
    }
    #[wasm_bindgen::prelude::wasm_bindgen]
    pub fn peak() -> f64 {
        unsafe {
            let p = PEAK;
            PEAK = LIVE;
            p as f64
        }
    }
}

#[cfg(target_arch = "wasm32")]
mod web {
    use super::*;
    use wasm_bindgen::prelude::*;

    fn js(e: anyhow::Error) -> JsError {
        JsError::new(&format!("{e:#}"))
    }

    #[wasm_bindgen]
    pub struct Kante(Engine);

    /// One of `done`, `wants` or `code` with `message`.
    #[wasm_bindgen(getter_with_clone)]
    pub struct Reply {
        pub done: Option<Vec<u8>>,
        pub wants: Option<Vec<String>>,
        pub code: Option<String>,
        pub message: Option<String>,
    }

    #[wasm_bindgen]
    impl Kante {
        #[wasm_bindgen(constructor)]
        pub fn new(base: &[u8]) -> Result<Kante, JsError> {
            Engine::new(base).map(Kante).map_err(js)
        }
        pub fn add(&mut self, name: &str, data: Option<Vec<u8>>) -> Result<(), JsError> {
            self.0.add(name, data.as_deref()).map_err(js)
        }
        pub fn format() -> u32 {
            FORMAT
        }
        pub fn trips(&self) -> String {
            format!("{:016x}", self.0.trips())
        }
        pub fn feed(&self) -> String {
            self.0.app.tt.feed_version.clone()
        }
        pub fn live(&mut self, data: Option<Vec<u8>>, now: Option<f64>) -> Result<(), JsError> {
            self.0.live(data.as_deref(), now.map(|t| t as i64)).map_err(js)
        }
        #[wasm_bindgen(js_name = giveUp)]
        pub fn give_up(&mut self) {
            self.0.give_up();
        }
        pub fn rest(&mut self) {
            self.0.rest();
        }
        pub fn ask(&mut self, method: &str, request: &[u8]) -> Result<Reply, JsError> {
            let none = Reply { done: None, wants: None, code: None, message: None };
            Ok(match self.0.ask(method, request).map_err(js)? {
                Answer::Done(m) => Reply { done: Some(m), ..none },
                Answer::Wants(w) => Reply { wants: Some(w), ..none },
                Answer::Refused(s) => Reply { code: Some(format!("{:?}", s.code)), message: Some(s.message), ..none },
            })
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use ground::{Edge, House, HouseDoor, Node};
    use kante_core::{slope::EdgeSlope, BBox, DoorAttach, EdgeKind, Footpaths, LatLon, WalkEdge};

    /// Ways from 0 to 1 and 1 to 2 … of the whole map's nodes `from..=to`, each with a point between its ends and a house beside it.
    fn square(from: u32, to: u32) -> Square {
        with_stops(from, to, vec![(from, from)])
    }
    fn with_stops(from: u32, to: u32, stops: Vec<(u32, u32)>) -> Square {
        test_tile(from, to, stops).delta_positions().unpack().unwrap()
    }
    fn test_tile(from: u32, to: u32, stops: Vec<(u32, u32)>) -> Tile {
        let at = |n: u32| LatLon { lat: 470_000_000 + n as i32 * 1000, lon: 75_000_000 };
        let (n, step) = (to - from + 1, |i: u32| if i == 0 { from } else { 1 });
        let edge = |a: u32| Edge {
            id: step(a),
            edge: WalkEdge {
                a,
                b: a + 1,
                geom_off: 0,
                name: a,
                flags: 0,
                len_dm: 111,
                kind: EdgeKind::Footway,
                level_a: Default::default(),
                level_b: Default::default(),
                steps: 0,
            },
            way: 1000 + from + a,
            attr: 0,
            kerb: 0,
            mark: 0,
            hours: ((from + a) % 2 == 1).then(|| format!("Mo {}", from + a)),
            slope: ((from + a) % 2 == 0).then(|| EdgeSlope { up_dm: (from + a) as u16 + 1, ..Default::default() }),
            long_dm: None,
            ends: true,
            steps: vec![LatLon { lat: 500, lon: (from + a) as i32 }],
        };
        let house = |i: u32| House {
            id: step(i),
            origin: at(from + i),
            ring: vec![[0, 0], [1, 0], [(from + i) as i16, 1]],
            doors: (0..=(from + i) % 2)
                .map(|d| HouseDoor {
                    at: LatLon { lat: 1, lon: d as i32 },
                    flags: 0,
                    addr: format!("Weg {}", from + i),
                    attach: vec![DoorAttach::new(from + i, 0.5, 2., false, None)],
                })
                .collect(),
        };
        Tile {
            nodes: (0..n).map(|i| Node { id: step(i), pos: at(from + i), flags: 0, attr: 0, turns: 0 }).collect(),
            edges: (0..n - 1).map(edge).collect(),
            names: (0..n - 1).map(|a| format!("Weg {}", from + a)).collect(),
            stops,
            houses: (0..n - 1).map(house).collect(),
            ..Default::default()
        }
    }

    /// What is there in ids of the whole map, for networks that are put together differently to be compared.
    fn all_of(j: &ground::Joined) -> Vec<String> {
        let (g, d) = (j.walk.graph(), &j.doors.doors);
        let ways = g.edges.iter().enumerate().map(|(i, e)| {
            let i = i as u32;
            let id = j.ids.edge(i).unwrap();
            let hours = g.attrs.edge_hours.iter().find(|h| h[0] == i).map(|h| &g.attrs.hours[h[1] as usize]);
            let ends = (g.nodes[e.a as usize], g.nodes[e.b as usize]);
            format!("{id} {} {ends:?} {:?} {hours:?} {:?}", g.edge_name(i), g.edge_geom(i), g.slopes.get(i as usize))
        });
        let doors = (0..d.doors.len() as u32).map(|n| {
            let at: Vec<_> = d.attach_of(n).iter().map(|a| j.ids.edge(a.edge)).collect();
            format!("{:?} {} {:?} {at:?}", j.ids.door(n), d.addr_of(n), d.doors[n as usize].pos)
        });
        let rings = (0..d.buildings.len() as u32).map(|b| format!("{:?}", d.ring_slice(b)));
        let stops = j.stops.iter().map(|&(s, e)| format!("{s} at {:?}", j.ids.edge(e)));
        ways.chain(doors).chain(rings).chain(stops).collect()
    }

    fn engine() -> Engine {
        let map = base::Map {
            cells: Vec::new(),
            lifts: Default::default(),
            walk_bbox: BBox::empty(),
            walks_abroad: false,
            trips: 1,
            near: None,
            text: None,
        };
        let links = kante_answer::state::StopLinks { links: Default::default(), side_strings: Default::default() };
        let paths = Footpaths { off: vec![0].into(), ..Default::default() };
        Engine::of(1, base::Base { map, tt: Default::default(), links, paths, shapes: Default::default() }).unwrap()
    }

    #[test]
    fn access_pieces_join_the_same_way_in_either_order() {
        let ground = Arc::new(Ground::new([]));
        let join = |tiles: &[&Square]| ground::join(tiles, &ground, &Default::default()).unwrap();
        let mut t = test_tile(13, 20, vec![(13, 13)]);
        let first = t.nodes[0].pos;
        let last = t.nodes.last().unwrap().pos;
        let access = Tile { houses: std::mem::take(&mut t.houses), ..Tile::default() };
        let round_trip = |tile: Tile| {
            let bytes = file::write_one(1, &tile.delta_positions()).unwrap();
            file::read_one::<Tile>(&bytes, 1).unwrap().unpack().unwrap()
        };
        let (ways, access) = (round_trip(t), round_trip(access));
        assert!(access.weight() > 0 && access.ways() == 0);
        let whole = all_of(&join(&[&square(13, 20)]));
        for pieces in [[&ways, &access], [&access, &ways]] {
            let joined = join(&pieces);
            let nodes = &joined.walk.graph().nodes;
            assert_eq!((nodes[0], nodes[nodes.len() - 1]), (first, last));
            assert_eq!(all_of(&joined), whole);
        }
    }

    #[test]
    fn squares_that_overlap_are_one_map() {
        let (ground, lifts) = (Arc::new(Ground::new([])), Default::default());
        let of = |squares: &[&Square]| all_of(&ground::join(squares, &ground, &lifts).unwrap());
        let whole = of(&[&square(0, 9)]);
        assert_eq!(whole.iter().filter(|l| l.contains("Mo ")).count(), 4);
        let (a, b, c) = (square(0, 5), square(3, 7), square(6, 9));
        for squares in [[&a, &b, &c], [&c, &a, &b]] {
            let these = of(&squares);
            assert_eq!(these[..these.len() - 3], whole[..whole.len() - 1]);
            assert_eq!(these[these.len() - 3..], ["0 at Some(0)", "3 at Some(3)", "6 at Some(6)"]);
        }
    }

    #[test]
    fn too_much_of_the_map_is_for_the_server_and_does_not_stay() {
        let mut e = engine();
        e.ways_at_most = 12;
        let bare = |from, to| with_stops(from, to, Vec::new());
        let loaded = |x: i32, tile: Square, asked| Loaded { cell: Piece::Ways((x, 0, 1)), tile, asked };
        // In the middle of a question, with one square of the question before.
        (e.question, e.was) = (5, Some(Default::default()));
        e.tiles = vec![loaded(1, bare(0, 9), 5), loaded(2, bare(20, 25), 5), loaded(3, bare(30, 32), 4)];
        let Answer::Wants(w) = e.ask("Prepare", &[]).unwrap() else { panic!("not for the server") };
        assert_eq!((w, e.ways, e.tiles.len()), (vec!["server".to_owned()], 2, 1));
        // The next one is asked as ever, and a pause lets go of what is large.
        assert!(e.was.is_none() && !e.is_too_much());
        e.ways_at_most = WAYS_AT_MOST;
        e.tiles = vec![loaded(1, bare(0, KEPT_WEIGHT as u32 + 1), e.question)];
        e.stale = true;
        e.join().unwrap();
        // Starting the next question used to discard even an immediately reusable graph.
        e.ask("Prepare", &[]).unwrap();
        assert_eq!((e.ways, e.tiles.len()), (KEPT_WEIGHT + 1, 1));
        e.rest();
        assert_eq!((e.ways, e.tiles.len()), (0, 0));
    }
}
