//! The engine in a browser or on a phone: the shared query implementation (`kante-answer`) over the timetable of the whole country
//! and those parts of the map that a question needs.
use anyhow::{bail, ensure, Context, Result};
use kante_answer::{answers, file, overlay::Overlay, pb, App, Finite, Status};
use kante_core::Ground;
use kante_raptor::Router;
use kante_walk::tiled::{DetailTile, TiledStore, WalkTile};
use prost::Message;
use std::collections::BTreeSet;
use std::sync::{atomic::Ordering::Relaxed, Arc};

pub mod base;
#[cfg(not(target_arch = "wasm32"))]
pub mod ffi;
#[cfg(any(target_os = "android", target_vendor = "apple"))]
pub use kante_map::ffi as map;
#[cfg(not(target_arch = "wasm32"))]
pub mod pack;
mod places;
pub mod session;
mod suggest;
use places::Local;

/// Of the files: a program reads only those of its own format. One more with every change to what is in them.
pub const FORMAT: u32 = 4;
/// Tile-native walk (`w/`) edge budgets and detail (`d/`) tile budgets between queries and at rest.
const MAX_WALK_EDGES: usize = 120_000;
const MAX_DETAIL_TILES: usize = 48;
const REST_WALK_EDGES: usize = 40_000;
const REST_DETAIL_TILES: usize = 16;
/// Bound the working set of a single query, including long intercity walks.
const WAYS_AT_MOST: usize = 300_000;
/// Lines of rides, in blocks of 256 hops (fewer total hops in RAM than before).
const SHAPES_KEPT: usize = 64;
const SHAPES_AT_REST: usize = 16;
/// Without the map a walk is guessed from its length as the crow flies, which was up to 17 % too short: so much is added.
const GUESSED: f32 = 1.25;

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
    store: Arc<TiledStore>,
    release: u64,
    trips: u64,
    /// `WAYS_AT_MOST`, or fewer where there is less memory.
    pub ways_at_most: usize,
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
        let base::Base { map, tt, bounds, links, paths, shapes } = base;
        ensure!(
            links.links.len() == tt.stops.len() && paths.off.len() == tt.stops.len() + 1,
            "links or footpaths of another timetable"
        );
        let (tt, ground) = (Arc::new(tt), Arc::new(Ground::new(map.cells.iter().copied())));
        let mut app = App::new(tt.clone(), Router::with_bounds(tt, bounds), true);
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
        let store = Arc::new(TiledStore::new(ground.clone(), map.lifts, map.hours_str));
        app.walk = Some(kante_walk::WalkRouter::tiled(store.clone()));
        app.doors = Some(kante_link::doors::DoorIndex::tiled(store.clone()));
        Ok(Engine {
            app,
            ground,
            store,
            release,
            trips: map.trips,
            ways_at_most: WAYS_AT_MOST,
            places,
            shapes: Vec::new(),
            occupancy: None,
            profiles: (None, None),
            was: None,
            #[cfg(not(target_arch = "wasm32"))]
            folder: None,
        })
    }

    fn is_too_much(&self) -> bool {
        self.store.walk_edges_current() > self.ways_at_most
    }

    /// A file that was wanted. `None`: there is no such file, or it cannot be had.
    pub fn add(&mut self, name: &str, data: Option<&[u8]>) -> Result<()> {
        match name.split_once('/').context("no such file")? {
            ("occupancy", day) => {
                let (day, mut f) = (day.parse()?, self.app.occupancy.write());
                let f = Arc::get_mut(&mut f).context("in use")?;
                if let Some(d) = data {
                    let compact = file::read_v4(d, 0, kante_answer::occupancy::Forecast::read_day_v4)?.1;
                    f.add_compact(compact);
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
                    "w" => {
                        let tid: u16 = rest.parse().context("bad walk tile id")?;
                        ensure!((tid as usize) < self.ground.index().len(), "no such walk tile");
                        if !self.is_too_much() && self.store.get_walk(tid).is_none() {
                            let raw = file::read_v4(data, self.release, |r| {
                                let n = r.get_u32()? as usize;
                                let mut b = vec![0u8; n];
                                r.get_bytes(&mut b)?;
                                Ok(b)
                            })?
                            .1;
                            let tile = WalkTile::decode(&raw)?;
                            ensure!(tile.id == tid, "walk tile id mismatch");
                            self.store.insert_walk(tile);
                        }
                    }
                    "d" => {
                        let tid: u16 = rest.parse().context("bad detail tile id")?;
                        ensure!((tid as usize) < self.ground.index().len(), "no such detail tile");
                        if !self.is_too_much() && self.store.get_detail(tid).is_none() {
                            let raw = file::read_v4(data, self.release, |r| {
                                let n = r.get_u32()? as usize;
                                let mut b = vec![0u8; n];
                                r.get_bytes(&mut b)?;
                                Ok(b)
                            })?
                            .1;
                            let tile = DetailTile::decode(&raw)?;
                            ensure!(tile.id == tid, "detail tile id mismatch");
                            self.store.insert_detail(tile);
                        }
                    }
                    "shapes" => {
                        let lazy = self.app.shapes.as_mut().and_then(|s| s.lazy.as_mut()).context("no shapes")?;
                        let n = rest.parse()?;
                        *lazy.blocks.get_mut(n).context("no such block")? =
                            Some(file::read_v4(data, self.release, base::get_shape_block)?.1);
                        self.shapes.push(n);
                    }
                    "footpaths" => {
                        let paths = file::read_v4(data, self.release, base::get_footpaths)?.1;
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
                    "near" | "search" | "kinds" | "suggest" => self.places.add(name, data, self.release)?,
                    _ => bail!("no such file"),
                }
            }
        }
        Ok(())
    }

    /// The server's live data, and what its clock says (this device's own may be wrong). Nothing: the timetable alone.
    pub fn live(&mut self, data: Option<&[u8]>, now: Option<i64>) -> Result<()> {
        let o: Overlay =
            data.map(|d| file::read_v4(d, 0, Overlay::read_v4).map(|x| x.1)).transpose()?.unwrap_or_default();
        ensure!(data.is_none() || o.trips == self.trips, "live data of another timetable");
        if let Some(now) = now {
            kante_answer::moment::set_clock(now);
        }
        if self.occupancy != o.occupancy.map(|o| o.2) {
            self.occupancy = o.occupancy.map(|o| o.2);
            *self.app.occupancy.write() = Arc::new(kante_answer::occupancy::Forecast {
                days: o.occupancy.map(|o| (o.0, o.1)),
                have: o.occupancy.map(|_| Default::default()),
                secs_range: o.occupancy_secs,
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
        self.ask_with(method, request, true)
    }
    /// `lines`: it may want those the vehicles run on. Without them a ride goes straight from stop to stop.
    pub fn ask_with(&mut self, method: &str, request: &[u8], lines: bool) -> Result<Answer> {
        if method == suggest::METHOD {
            return self.places.suggest(to(request)?);
        }
        // Offline sessions may skip the first, exact attempt. Reuse its page
        // when resident, without waiting for an optional download or
        // interrupting a resumable search on the ordinary text shards.
        if method == "Search" && self.was.is_none() {
            if let answer @ Answer::Done(_) = self.places.suggest(to(request)?)? {
                return Ok(answer);
            }
        }
        let answer = self.go_on(method, request, lines);
        if answer.is_err() {
            self.give_up();
        }
        answer
    }
    fn go_on(&mut self, method: &str, request: &[u8], lines: bool) -> Result<Answer> {
        if self.was.is_none() {
            self.places.trim();
            self.trim_shapes(SHAPES_KEPT);
            self.ground.next_question();
            self.store.evict_lru_edges(MAX_WALK_EDGES, MAX_DETAIL_TILES);
            self.app.router.remember(true);
        }
        let answer = loop {
            if self.is_too_much() {
                self.store.evict_current_question();
                self.drop_question();
                return Ok(Answer::Wants(vec![kante_search::near::OUTSIDE_COVERAGE.into()]));
            }
            self.ground.take();
            if matches!(method, "Vehicles" | "Due" | "GetTrip")
                && self.profiles.0.is_some()
                && self.profiles.0 != self.profiles.1
            {
                self.ground.want("live/profiles".into());
            }
            note("ask");
            let answer = answer(&self.app, method, request)?;
            note("answered");
            let mut wants = self.ground.take();
            wants.retain(|w| lines || !w.starts_with("shapes/"));
            if wants.is_empty() {
                break answer;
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
    /// A `Plan` without the map: by the timetable, with every walk guessed from the distance and marked so (`Walk.approximate`). It wants no piece of the
    /// map, but still the footpaths between the stops for who cannot take stairs, and with `lines` those the vehicles run on.
    pub fn estimate(&mut self, request: &[u8], lines: bool) -> Result<Answer> {
        let asked: pb::PlanRequest = to(request)?;
        self.ground.take();
        let has_wanted = |r: &pb::PlanResponse| r.choice.as_ref().is_some_and(|c| c.wanted.is_some());
        let answer = self.without_map(|app| {
            app.guess = GUESSED;
            let whole = answers::Plan::asked(app, asked.clone()).and_then(|p| p.whole(app));
            app.guess = 1.0;
            // The trip somebody has already is not lost because a walk is guessed longer.
            let is_lost = asked.choose.as_ref().is_some_and(|c| c.wanted.is_some())
                && !app.short()
                && !whole.as_ref().is_ok_and(has_wanted);
            let known = if is_lost { answers::Plan::asked(app, asked).ok().and_then(|p| p.known(app)) } else { None };
            known.map_or(whole, Ok)
        });
        let mut wants = self.ground.take();
        wants.retain(|w| !w.starts_with("occupancy/") && (lines || !w.starts_with("shapes/")));
        if !wants.is_empty() {
            return Ok(Answer::Wants(wants));
        }
        Ok(match answer {
            Ok(m) => Answer::Done(m.encode_to_vec()),
            Err(s) => Answer::Refused(s),
        })
    }
    fn without_map<T>(&mut self, ask: impl FnOnce(&mut App) -> T) -> T {
        self.give_up();
        // (what is guessed is not kept with what was found)
        let reaches = std::mem::take(self.app.reaches.get_mut());
        let map = (self.app.walk.take(), self.app.doors.take());
        self.ground.is_all.store(true, Relaxed);
        let answer = ask(&mut self.app);
        self.ground.is_all.store(false, Relaxed);
        (self.app.walk, self.app.doors) = map;
        *self.app.reaches.get_mut() = reaches;
        answer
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
        self.ground.next_question();
        self.store.evict_lru_edges(REST_WALK_EDGES, REST_DETAIL_TILES);
        kante_core::pool::released();
    }
    /// Its last day is over, by the clock of the device.
    pub fn is_over(&self) -> bool {
        Self::ended(&self.app.tt, kante_answer::moment::now_unix())
    }
    fn ended(tt: &kante_core::Timetable, now_s: i64) -> bool {
        now_s >= kante_core::util::time::service_day_start_unix(tt.end_date() + 1)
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
        self.store.walk_edges_loaded()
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
        let Engine { app, ground, store, places, .. } = self;
        kante_core::pool::trim(std::time::Duration::ZERO);
        was("scratch between searches", &mut out);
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
        drop((walk, doors, store));
        was("walk & detail tiles", &mut out);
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
        drop((ground, g));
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

fn to<M: Message + Default + Finite>(request: &[u8]) -> Result<M> {
    let mut m = M::decode(request)?;
    m.finite();
    Ok(m)
}
fn answer(app: &App, method: &str, request: &[u8]) -> Result<Result<Vec<u8>, Status>> {
    fn bytes<M: Message>(r: Result<M, Status>) -> Result<Result<Vec<u8>, Status>> {
        Ok(r.map(|m| m.encode_to_vec()))
    }
    match method {
        "Plan" => bytes(answers::Plan::asked(app, to(request)?).and_then(|p| p.whole(app))),
        "Prepare" => answers::Plan::prepare(app, &to(request)?).map_or_else(|e| Ok(Err(e)), |()| Ok(Ok(Vec::new()))),
        "PlanWalk" => bytes(answers::plan_walk(app, to(request)?).and_then(|f| f(app))),
        "Reach" => bytes(answers::reach(app, to(request)?).and_then(|f| f(app))),
        "Departures" => bytes(answers::departures(app, to(request)?).map(|f| f(app))),
        "GetTrip" => bytes(answers::get_trip(app, to(request)?)),
        "Vehicles" => bytes(answers::vehicles(app, to(request)?).map(|f| f(app))),
        "Match" => bytes(answers::match_trip(app, to(request)?).map(|f| f(app))),
        "Due" => bytes(answers::due(app, to(request)?).map(|f| f(app))),
        "Identify" => bytes(answers::identify(app, to(request)?).map(|f| f(app))),
        "Refresh" => bytes(answers::refresh(app, to(request)?).and_then(|f| f(app))),
        "Reverse" => bytes(answers::reverse(app, to::<pb::ReverseRequest>(request)?)),
        "Search" => bytes(answers::search(app, to(request)?)),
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
    use super::session::{Core, Do, Fault, Rules, Said, Session, Source, State};
    use super::*;
    use wasm_bindgen::prelude::*;

    // (what panics here ends the whole worker)
    fn failed(e: anyhow::Error) -> Fault {
        Fault::Failed(format!("{e:#}"))
    }
    impl Core for Engine {
        fn ask(&mut self, method: &str, request: &[u8], lines: bool) -> Result<Answer, Fault> {
            Engine::ask_with(self, method, request, lines).map_err(failed)
        }
        fn estimate(&mut self, request: &[u8], lines: bool) -> Result<Answer, Fault> {
            Engine::estimate(self, request, lines).map_err(failed)
        }
        fn add(&mut self, name: &str, data: Option<&[u8]>) -> Result<(), Fault> {
            Engine::add(self, name, data).map_err(failed)
        }
        fn live(&mut self, data: Option<&[u8]>, now_s: Option<i64>) -> Result<(), Fault> {
            Engine::live(self, data, now_s).map_err(failed)
        }
        fn give_up(&mut self) {
            Engine::give_up(self);
        }
        fn rest(&mut self) -> Result<(), Fault> {
            Engine::rest(self);
            Ok(())
        }
        fn is_over(&self) -> bool {
            Engine::is_over(self)
        }
    }
    pub struct Files;
    impl Source for Files {
        type Core = Engine;
        fn open(&mut self, release: &str, base: Option<&[u8]>) -> Result<Option<Engine>, Fault> {
            let Some(base) = base else { return Ok(None) };
            let e = Engine::new(base).map_err(failed)?;
            if format!("{:016x}", e.release) != release {
                return Err(Fault::Failed("a file of another release".into()));
            }
            Ok(Some(e))
        }
        fn forget(&mut self, _: &str) {}
    }

    /// Times are in ms, as of `Date.now()`.
    #[wasm_bindgen(js_name = Session)]
    pub struct JsSession(Session<Files>);

    /// What the page's worker is to do: `kind` says what the others are.
    #[wasm_bindgen(getter_with_clone)]
    #[derive(Default)]
    pub struct Task {
        pub kind: String,
        pub id: f64,
        pub ms: Option<f64>,
        pub text: String,
        pub etag: String,
        pub code: String,
        pub live: bool,
        pub soon: bool,
        pub data: Option<Vec<u8>>,
    }
    fn task(d: Do) -> Task {
        let of = |kind: &str| Task { kind: kind.into(), ..Default::default() };
        match d {
            Do::Wait(till) => Task { ms: till.map(|t| t as f64), ..of("wait") },
            Do::More => of("more"),
            Do::Get { id, path, etag, pause, kept_only } => Task {
                id: id as f64,
                text: path,
                etag,
                ms: Some(pause as f64),
                ..of(if kept_only { "kept" } else { "get" })
            },
            Do::Drop(text) => Task { text, ..of("drop") },
            Do::Note(text) => Task { text, ..of("note") },
            Do::Room => of("room"),
            Do::Answer(id, said) => {
                let id = id as f64;
                match said {
                    Said::Done { data, live, late } => {
                        let code = if late { "Late" } else { "" }.into();
                        Task { id, live, code, data: Some(data), ..of("done") }
                    }
                    Said::Refused { code, message } => {
                        Task { id, code: format!("{code:?}"), text: message, ..of("refused") }
                    }
                    Said::None => Task { id, ..of("none") },
                    Said::Later => Task { id, code: "Later".into(), ..of("none") },
                }
            }
            Do::State(s) => of(match s {
                State::Closed => "closed",
                State::Open => "open",
                State::Asleep => "asleep",
            }),
            Do::Tidy(text) => Task { text, ..of("tidy") },
            Do::Quiet => of("quiet"),
            Do::Log(text) => Task { text, ..of("log") },
        }
    }

    #[wasm_bindgen(js_class = Session)]
    impl JsSession {
        #[wasm_bindgen(constructor)]
        pub fn new(noted: Option<String>, again: bool, now: f64) -> JsSession {
            // (memory that a program had once stays the browser's)
            let rules = Rules { format: FORMAT, sleeps: false };
            JsSession(Session::new(Files, rules, noted.as_deref().map(str::as_bytes), again, now as i64))
        }
        pub fn front(&mut self, on: bool, now: f64) {
            self.0.front(on, now as i64);
        }
        pub fn ask(&mut self, id: f64, method: &str, request: Vec<u8>, alone: bool, now: f64) {
            self.0.ask(id as u64, method, request, alone, now as i64);
        }
        pub fn prepare(&mut self, request: Vec<u8>, wakes: bool, now: f64) {
            self.0.prepare(request, wakes, now as i64);
        }
        pub fn cancel(&mut self, id: f64, now: f64) {
            self.0.cancel(id as u64, now as i64);
        }
        pub fn room(&mut self, memory: bool, storage: bool) {
            self.0.room(memory, storage);
        }
        #[allow(clippy::too_many_arguments)]
        pub fn got(&mut self, id: f64, status: u32, data: Vec<u8>, etag: &str, date: f64, came: f64, now: f64) {
            self.0.got(id as u64, status, data, etag, date as i64, came as i64, now as i64);
        }
        pub fn next(&mut self, now: f64) -> Task {
            let task = task(self.0.next(now as i64));
            Task { soon: self.0.may_open(), ..task }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use kante_core::{BBox, Footpaths, LatLon};
    use std::collections::BTreeMap;

    /// 30 December 2026 and the days round it, with a stop at either end, where nothing runs.
    fn two_stops() -> kante_core::Timetable {
        let mut tt = kante_core::Timetable { start_date: 20_816, n_days: 3, ..Default::default() };
        for (i, lat) in [469_500_000, 469_550_000].into_iter().enumerate() {
            let pos = LatLon { lat, lon: 74_400_000 };
            tt.stations.push(kante_core::Station {
                gtfs_id: format!("{i}"),
                name: format!("Stop {i}"),
                pos,
                didok: 0,
                stops: vec![i as u32],
                weight: 1,
                modes: 1,
            });
            tt.stops.push(kante_core::Stop {
                gtfs_id: format!("{i}"),
                sloid: String::new(),
                station: i as u32,
                pos,
                label: String::new(),
                sectors: String::new(),
                precision: kante_core::Precision::Edge,
                compass: -1,
                access: kante_core::QuayAccess::Unknown,
                modes: 1,
            });
        }
        tt.stop_pattern_off = vec![0; 3].into();
        tt
    }
    fn from_stop_to_stop() -> pb::PlanRequest {
        let at =
            |lat: i32| pb::PlaceRef { pos: Some(pb::Coord { lat_e7: lat, lon_e7: 74_400_000 }), ..Default::default() };
        pb::PlanRequest {
            start: Some(pb::plan_request::Start::From(at(469_500_000))),
            to: Some(at(469_550_000)),
            time: Some(1_798_614_000),
            ..Default::default()
        }
    }
    fn engine() -> Engine {
        engine_with(Default::default())
    }
    #[test]
    fn exact_typeahead_uses_only_public_unbiased_inputs_and_matches_full_search() {
        let mut tt = two_stops();
        tt.stations[0].name = "Bern".into();
        tt.stations[1].name = "Zürich HB".into();
        let mut e = engine_with(tt);
        let mut raw = kante_search::RawData::default();
        for n in 0..35 {
            raw.add_poi(
                &format!("Bern Cafe {n}"),
                "",
                "Cafe",
                20,
                kante_search::CLASS_POI,
                "3011",
                "Bern",
                LatLon::from_deg(46.949, 7.44),
                10 + n,
            );
        }
        let index = kante_search::build_from_raw(&e.app.tt, &raw);
        let mut catalog = index.shards(&e.app.tt, |_, _| Ok(())).unwrap();
        let query = |q: &str, limit| pb::SearchRequest { q: q.into(), limit, ..Default::default() };
        let ask = |e: &mut Engine, r: &pb::SearchRequest| e.ask(suggest::METHOD, &r.encode_to_vec()).unwrap();
        let bern = query("Bern", None);
        e.places = Local::new(None, Some(index.shards(&e.app.tt, |_, _| Ok(())).unwrap()), e.ground.clone(), 1);
        let miss = |a| matches!(a,Answer::Wants(names) if names==[kante_search::near::OUTSIDE_COVERAGE]);
        assert!(miss(ask(&mut e, &bern)), "no page is available for this prefix");

        let pages = std::sync::Mutex::new(BTreeMap::new());
        suggest::build(&e.app, &index, &mut catalog, |name, page| {
            pages.lock().unwrap().insert(name.to_owned(), file::write_one(1, page)?);
            Ok(())
        })
        .unwrap();
        e.app.search = Some(Box::new(index));
        e.places = Local::new(None, Some(catalog), e.ground.clone(), 1);
        let pages = pages.into_inner().unwrap();
        for q in ["be", "BeRn", "Zürich HB", "Züri", "zurich"] {
            for n in [None, Some(10), Some(18)] {
                let req = query(q, n);
                if let Answer::Wants(paths) = ask(&mut e, &req) {
                    assert_eq!(paths.len(), 1);
                    let name = &paths[0];
                    assert!(name.starts_with("suggest/") && !name.contains(q));
                    assert!(e.add("suggest/99", Some(&pages[name])).is_err());
                    assert!(e.add(name, Some(&pages[name][..10])).is_err());
                    e.add(name, Some(&pages[name])).unwrap();
                }
                let Answer::Done(bytes) = ask(&mut e, &req) else { panic!("no local answer for {q}") };
                let Answer::Done(offline) = e.ask("Search", &req.encode_to_vec()).unwrap() else {
                    panic!("resident page should work without a shard for {q}")
                };
                assert_eq!(offline, bytes);
                let full = answers::search(&e.app, req).unwrap();
                assert!(!full.results.is_empty());
                assert_eq!(bytes, full.encode_to_vec());
            }
        }
        for req in [
            query("Bern", Some(24)),
            query("unknown", None),
            pb::SearchRequest { near: Some(Default::default()), ..bern.clone() },
            pb::SearchRequest { within: Some(Default::default()), ..bern.clone() },
            pb::SearchRequest { tags: vec!["amenity:cafe".into()], ..bern.clone() },
        ] {
            assert!(miss(ask(&mut e, &req)));
        }
        e.rest();
        assert!(matches!(ask(&mut e, &bern),Answer::Wants(names) if names==["suggest/0"]));
    }

    #[test]
    fn category_queries_use_complete_release_tiles_or_decline() {
        let mut e = engine_with(two_stops());
        let mut raw = kante_search::RawData::default();
        for (n, lat) in [46.949, 46.951].into_iter().enumerate() {
            raw.add_poi(
                &format!("Cafe {n}"),
                "",
                "Cafe",
                20,
                kante_search::CLASS_POI,
                "3011",
                "Bern",
                LatLon::from_deg(lat, 7.44),
                100 + n as u64,
            );
            raw.add_poi_tags("amenity:cafe cuisine:coffee", 2);
        }
        let index = kante_search::build_from_raw(&e.app.tt, &raw);
        let catalog = index.near(|_, _| Ok(())).unwrap();
        let mut files = BTreeMap::new();
        index
            .kinds(&catalog, |name, tile| {
                files.insert(name.to_owned(), file::write_one(1, &tile)?);
                Ok(())
            })
            .unwrap();
        let query = pb::SearchRequest {
            tags: vec!["cuisine:coffee".into()],
            near: Some(pb::Coord { lat_e7: 469_500_000, lon_e7: 74_400_000 }),
            ..Default::default()
        };
        let send = |e: &mut Engine| e.ask("Search", &query.encode_to_vec()).unwrap();
        assert!(matches!(send(&mut e),Answer::Wants(names) if names==[kante_search::near::OUTSIDE_COVERAGE]));
        e.give_up();
        e.places = Local::new(Some(catalog), None, e.ground.clone(), 1);
        e.app.search = Some(Box::new(e.places.clone()));
        let Answer::Wants(mut names) = send(&mut e) else { panic!("no tiles requested") };
        assert_eq!(names.len(), 2);
        let a = names.pop().unwrap();
        let b = names.pop().unwrap();
        assert!(e.add(&a, Some(&files[&b])).is_err());
        assert!(e.add(&a, Some(&files[&a][..10])).is_err());
        e.add(&a, Some(&files[&a])).unwrap();
        // Simulate a cancelled request. One cached square cannot answer a two-square search.
        e.give_up();
        assert!(matches!(send(&mut e),Answer::Wants(names) if names==[b.clone()]));
        e.add(&b, Some(&files[&b])).unwrap();
        let Answer::Done(bytes) = send(&mut e) else { panic!("no answer") };
        e.app.search = Some(Box::new(index));
        let full = answers::search(&e.app, query).unwrap();
        assert_eq!(full.results.len(), 2);
        assert_eq!(bytes, full.encode_to_vec());
    }

    fn engine_with(tt: kante_core::Timetable) -> Engine {
        let map = base::Map {
            cells: Vec::new(),
            lifts: Default::default(),
            hours_str: Default::default(),
            walk_bbox: BBox::empty(),
            walks_abroad: false,
            trips: 1,
            near: None,
            text: None,
        };
        let link = kante_core::walk::FlatStopLink {
            osm_id: 0,
            snap_edge: u32::MAX,
            snap_frac: 0.0,
            snap_pos: LatLon { lat: 0, lon: 0 },
            snap_dist_m: 0.0,
            side_street: 0,
            side_place: 0,
            side_dist_m: 0.0,
            side_line_bearing: 0,
            matched: kante_core::walk::LinkMatch::None,
            level: Default::default(),
            osm_type: 0,
            side_side: 0,
            side_ref_kind: 0,
            pad: 0,
        };
        let links = kante_answer::state::StopLinks {
            links: vec![link; tt.stops.len()].into(),
            side_strings: Default::default(),
        };
        let paths = Footpaths { off: vec![0; tt.stops.len() + 1].into(), ..Default::default() };
        let bounds = Router::new(Arc::new(tt.clone())).export_bounds();
        Engine::of(1, base::Base { map, tt, bounds, links, paths, shapes: Default::default() }).unwrap()
    }

    #[test]
    fn packed_release_serves_local_search_with_its_own_files() -> Result<()> {
        use std::fs;
        let root = std::env::temp_dir().join(format!("kante-packed-{}", std::process::id()));
        let dir = root.join("client");
        let mut tt = two_stops();
        tt.stations[0].name = "Bern".into();
        tt.stations[1].name = "Zürich HB".into();
        let mut app = engine_with(tt).app;
        let index = kante_search::build_from_raw(&app.tt, &Default::default());
        let stops = app.links.take().unwrap();
        let links = kante_core::LinkData { links: stops.links, side_strings: stops.side_strings, ..Default::default() };
        app.walk = Some(kante_walk::WalkRouter::new(Default::default()));
        app.shapes = Some(Default::default());
        app.fp_few = app.fp_normal.clone();
        app.fp_step_free = app.fp_normal.clone();
        let meta = pb::Meta {
            feed_version: app.tt.feed_version.clone(),
            counts: Some(Default::default()),
            ..Default::default()
        };
        pack::pack(&app, &links, &index, &meta, 1, &dir)?;
        let header: serde_json::Value = serde_json::from_slice(&fs::read(dir.join("release.json"))?)?;
        assert_eq!(header["format"], FORMAT);
        let files = dir.join(header["release"].as_str().unwrap());
        assert_eq!(pb::Meta::decode(fs::read(files.join("meta.pb"))?.as_slice())?, meta);
        let mut local = Engine::new(&fs::read(files.join("base.bin"))?)?;
        let request = pb::SearchRequest { q: "Bern".into(), ..Default::default() }.encode_to_vec();
        for _ in 0..5 {
            match local.ask("Search", &request)? {
                Answer::Done(bytes) => {
                    let result = pb::SearchResponse::decode(bytes.as_slice())?;
                    assert_eq!(result.results[0].name, "Bern");
                    fs::remove_dir_all(root)?;
                    return Ok(());
                }
                Answer::Wants(wants) => {
                    for name in wants {
                        let file = fs::read(files.join(format!("{name}.bin")))?;
                        local.add(&name, Some(&file))?;
                    }
                }
                Answer::Refused(error) => panic!("{error:?}"),
            }
        }
        panic!("did not answer search")
    }

    #[test]
    fn tiled_walk_and_detail_roundtrip_matches_full_router() -> Result<()> {
        use kante_core::{walk::*, LatLon, WalkEdge, WalkGraph};
        use kante_walk::{SnapOptions, WalkRouter};
        let mut g = WalkGraph::default();
        let n = 12u32;
        for i in 0..n {
            g.nodes.push(LatLon { lat: 469_500_000 + i as i32 * 800, lon: 74_400_000 + (i as i32 % 2) * 100 });
            g.node_flags.push(0);
        }
        g.names.push("");
        g.names.push("Bahnhofstrasse");
        for i in 0..n - 1 {
            let geom_off = g.geom.len() as u32;
            g.geom.push(g.nodes[i as usize]);
            g.geom.push(g.nodes[i as usize + 1]);
            let d = g.nodes[i as usize].dist_m(&g.nodes[i as usize + 1]);
            g.edges.push(WalkEdge {
                a: i,
                b: i + 1,
                geom_off,
                name: 1,
                flags: 0,
                len_dm: (d * 10.0).round() as u16,
                kind: EdgeKind::Footway,
                level_a: LEVEL_NONE,
                level_b: LEVEL_NONE,
                steps: 0,
            });
            g.edge_way.push(1);
        }
        let full = WalkRouter::new(Arc::new(g));
        let links = LinkData::default();
        let w_files = std::sync::Mutex::new(BTreeMap::new());
        let d_files = std::sync::Mutex::new(BTreeMap::new());
        let (cells, _stop_edges, hours_str) = kante_walk::tiled::build_tiles(
            &full,
            None,
            &links,
            |tid, wt| {
                w_files.lock().unwrap().insert(tid, wt.encode());
                Ok(())
            },
            |tid, dt| {
                d_files.lock().unwrap().insert(tid, dt.encode());
                Ok(())
            },
        )?;
        let (w_files, d_files) = (w_files.into_inner().unwrap(), d_files.into_inner().unwrap());
        let ground = Arc::new(Ground::new(cells));
        let store = Arc::new(TiledStore::new(ground.clone(), full.lifts(), hours_str));
        for (&tid, raw) in &w_files {
            let wt = WalkTile::decode(raw)?;
            assert_eq!(wt.id, tid);
            store.insert_walk(wt);
        }
        for (&tid, raw) in &d_files {
            let dt = DetailTile::decode(raw)?;
            assert_eq!(dt.id, tid);
            store.insert_detail(dt);
        }
        let tiled = WalkRouter::tiled(store);
        let prof = WalkProfile::normal(DEFAULT_SPEED_MPS);
        let opts = SnapOptions { max_dist_m: 50.0, profile: Some(prof), ..Default::default() };
        let p0 = full.graph().nodes[0];
        let p1 = full.graph().nodes[(n - 1) as usize];
        let s0_full = full.snap(p0, &opts).unwrap();
        let s1_full = full.snap(p1, &opts).unwrap();
        let s0_tiled = tiled.snap(p0, &opts).unwrap();
        let s1_tiled = tiled.snap(p1, &opts).unwrap();
        let r_full = full.route(&s0_full, &s1_full, &prof).unwrap();
        let r_tiled = tiled.route(&s0_tiled, &s1_tiled, &prof).unwrap();
        assert!((r_full.dist_m - r_tiled.dist_m).abs() < 0.2, "dist {} vs {}", r_full.dist_m, r_tiled.dist_m);
        assert!((r_full.cost.var_m - r_tiled.cost.var_m).abs() < 0.2);
        assert_eq!(r_full.steps.len(), r_tiled.steps.len());
        assert_eq!(r_full.steps[1].name, r_tiled.steps[1].name);
        let m_full = full.one_to_many(&s0_full, &[s1_full], &prof, 600.0);
        let m_tiled = tiled.one_to_many(&s0_tiled, &[s1_tiled], &prof, 600.0);
        assert!((m_full[0].unwrap().var_m - m_tiled[0].unwrap().var_m).abs() < 0.2);
        assert!(!ground.short());
        Ok(())
    }

    #[test]
    fn too_much_of_the_map_is_rejected_and_does_not_stay() {
        let mut e = engine();
        e.ways_at_most = 0;
        let ground = Arc::new(Ground::new(vec![(0, 0, 1000)]));
        let store = Arc::new(TiledStore::new(ground.clone(), Default::default(), Default::default()));
        store.insert_walk(WalkTile {
            id: 0,
            n0: 2,
            lift_from: 2,
            n: 2,
            ns: 2,
            pos: vec![LatLon::from_deg(47.0, 7.5), LatLon::from_deg(47.001, 7.5)],
            orig: Vec::new(),
            arc_off: vec![0, 0, 0],
            arcs: Vec::new(),
            slopes: Vec::new(),
            arc_hours: Vec::new(),
            jun_of: vec![u16::MAX; 2],
            jun_base: Vec::new(),
            jun_off: Vec::new(),
            jun_deg: Vec::new(),
            jun_max: Vec::new(),
            jun_cost: Vec::new(),
            edge_ia: vec![0],
            edge_ib: vec![1],
            edge_fwd: vec![u32::MAX],
            edge_back: vec![u32::MAX],
        });
        e.ground = ground;
        e.store = store;
        e.was = Some(Default::default());
        let Answer::Wants(w) = e.ask("Prepare", &[]).unwrap() else { panic!("expected a coverage limit") };
        assert_eq!(w, vec![kante_search::near::OUTSIDE_COVERAGE.to_owned()]);
        assert_eq!(e.store.walk_edges_loaded(), 0);
        assert!(e.was.is_none() && !e.is_too_much());
    }

    #[test]
    fn an_estimate_wants_no_map_and_takes_a_quarter_longer_on_foot() {
        let mut e = engine_with(two_stops());
        let mut asked = from_stop_to_stop();
        let of = |a: Answer| match a {
            Answer::Done(m) => pb::PlanResponse::decode(&m[..]).unwrap(),
            Answer::Wants(w) => panic!("it wants {w:?}"),
            Answer::Refused(s) => panic!("{s}"),
        };
        let direct = |a: &pb::PlanResponse| match &a.walk_only.as_ref().unwrap().legs[0].kind {
            Some(pb::leg::Kind::Walk(w)) => w.clone(),
            _ => panic!("no walk"),
        };
        let walk = direct(&of(e.estimate(&asked.encode_to_vec(), true).unwrap()));
        assert!(walk.approximate && !walk.step_free && walk.steps.len() == 1);
        // With the map as it was, and nobody else's walk guessed longer.
        assert!(e.app.walk.is_some() && e.app.doors.is_some() && e.app.guess == 1.0 && !e.ground.is_all.load(Relaxed));
        let plain = e.without_map(|app| answers::Plan::asked(app, asked.clone()).and_then(|p| p.whole(app))).unwrap();
        let ratio = walk.duration_s as f32 / direct(&plain).duration_s as f32;
        assert!((ratio - GUESSED).abs() < 0.01, "{ratio}");
        // What the traveller prefers, the time range and the longest walk hold here, too.
        let mut ranged = asked.clone();
        ranged.choose = Some(pb::Choose {
            window_s: 1800,
            less_walking: true,
            flatter: true,
            strict_walk: true,
            ..Default::default()
        });
        for (longest, is_there) in [(20.0, true), (2.0, false)] {
            ranged.options = Some(pb::PlanOptions { max_walk_min: Some(longest), ..Default::default() });
            let a = of(e.estimate(&ranged.encode_to_vec(), true).unwrap());
            assert!(a.choice.as_ref().unwrap().ranked && a.earlier.is_none() && a.later.is_none());
            assert_eq!(a.walk_only.is_some(), is_there, "at most {longest} min");
        }
        // Stairs are not guessed: without the footpaths there is no answer, only what it wants.
        e.ground.take();
        asked.options = Some(pb::PlanOptions { stairs: pb::Stairs::Never as i32, ..Default::default() });
        let Answer::Wants(w) = e.estimate(&asked.encode_to_vec(), true).unwrap() else { panic!("guessed stairs") };
        assert_eq!(w, ["footpaths/step-free"]);
    }

    #[test]
    fn a_timetable_is_over_after_its_last_day() {
        // (29 to 31 December 2026, by the clock of Switzerland)
        let new_year = 1_798_758_000;
        assert!(!Engine::ended(&two_stops(), new_year - 1) && Engine::ended(&two_stops(), new_year));
    }

    #[test]
    fn what_was_asked_without_the_map_leaves_the_map_as_it_was() {
        let mut e = engine();
        e.ground.want("ground/1".into());
        assert!(e.app.walk.is_some() && e.app.doors.is_some() && e.ground.short());
        assert!(e.estimate(&[1], true).is_err() && e.app.walk.is_some() && !e.ground.is_all.load(Relaxed));
    }
}
