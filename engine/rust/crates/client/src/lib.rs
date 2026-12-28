//! The engine in a browser or in the iPhone app: the server's own answering code (`kante-answer`) over the timetable of the whole country
//! and those parts of the map that a question needs.
use anyhow::{bail, ensure, Context, Result};
use kante_answer::{answers, file, overlay::Overlay, pb, state::Moved, App, Finite, Status};
use kante_core::{ground::Cell, Ground};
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
pub const FORMAT: u32 = 2;
/// Ways kept from one question to the next: in the network, a town, as all of it is put together anew when a square
/// comes in; and unpacked.
const WAYS_JOINED: usize = 15_000;
const WAYS_KEPT: usize = 40_000;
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
    cells: BTreeMap<String, Cell>,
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
    cell: Cell,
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
        let cells = map.cells.iter().map(|&c| (kante_core::ground::file_of(c), c)).collect();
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
            let mut ways = 0;
            self.tiles
                .iter()
                .take_while(|t| {
                    ways += t.tile.ways();
                    t.asked == self.question || ways <= most
                })
                .count()
        };
        let (joined, kept) = (upto(WAYS_JOINED), upto(WAYS_KEPT));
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
    fn recall(&mut self, cell: Cell) -> bool {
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
            // (what a large question needed does not stay)
            self.stale |= self.ways > WAYS_KEPT;
            self.app.router.remember(true);
        }
        let answer = loop {
            // (also what was there already)
            self.note_used();
            if self.is_too_much() {
                self.tiles.retain(|t| t.asked != self.question);
                self.stale = true;
                self.join()?;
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
        if self.ways > WAYS_KEPT || self.tiles.iter().map(|t| t.tile.ways()).sum::<usize>() > WAYS_KEPT {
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
