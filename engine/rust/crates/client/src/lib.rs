//! The engine in a browser or on a phone: the shared query implementation (`kante-answer`) over the timetable of the whole country
//! and those parts of the map that a question needs.
use anyhow::{bail, ensure, Context, Result};
use kante_answer::{answers, file, overlay::Overlay, pb, state::Moved, App, Finite, Status};
use kante_core::{ground::Cell, Ground};
use kante_raptor::Router;
use prost::Message;
use std::collections::{BTreeMap, BTreeSet};
use std::sync::{atomic::Ordering::Relaxed, Arc};

pub mod base;
#[cfg(not(target_arch = "wasm32"))]
pub mod ffi;
pub mod ground;
#[cfg(any(target_os = "android", target_vendor = "apple"))]
pub use kante_map::ffi as map;
mod near;
#[cfg(not(target_arch = "wasm32"))]
pub mod pack;
mod places;
pub mod session;
mod suggest;
#[cfg(test)]
mod traveller;
use ground::{Square, Tile};
use places::Local;

/// Latest packed format. The reader also accepts format 3 during rollout.
pub const FORMAT: u32 = 4;
/// Ways kept from one question to the next: in the network, a town, as all of it is put together anew when a square
/// comes in; and unpacked.
const WAYS_JOINED: usize = 15_000;
const WAYS_KEPT: usize = 40_000;
/// Bound the working set of a single query, including long intercity walks.
const WAYS_AT_MOST: usize = 300_000;
/// Lines of rides, in blocks.
const SHAPES_KEPT: usize = 12;
const SHAPES_AT_REST: usize = 4;
/// Without the map a walk is guessed from its length as the crow flies, which was up to 17 % too short: so much is added.
const GUESSED: f32 = 1.25;

/// What the small rules answer (crates/rules), with what the engine alone can say: what a journey says by the place of the vehicle they are in.
#[cfg(any(test, not(target_arch = "wasm32")))]
pub fn rules(question: &[u8]) -> Vec<u8> {
    fn by_own(journey: &[u8], trips: &[u8]) -> Option<Vec<u8>> {
        let trips = pb::RefreshResponse::decode(trips).ok()?.trips;
        Some(kante_answer::said::by_own(pb::HeldJourney::decode(journey).ok()?, trips)?.encode_to_vec())
    }
    let _ = kante_rules::BY_OWN.set(by_own);
    kante_rules::answer_bytes(question)
}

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
    detail: bool,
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
        let base::Base { indexes, mut map, tt, links, paths, shapes } = base;
        ensure!(
            links.links.len() == tt.stops.len() && paths.off.len() == tt.stops.len() + 1,
            "links or footpaths of another timetable"
        );
        let tt = Arc::new(tt);
        let mut ground = Ground::new(map.cells.iter().copied());
        ground.bundled_detail = indexes.is_none();
        let ground = Arc::new(ground);
        let (router, block_size) = if let Some((bounds, split)) = indexes {
            if let Some(near) = &mut map.near {
                near.split = split;
            }
            (Router::with_bounds(tt.clone(), bounds)?, kante_shapes::BLOCK)
        } else {
            (Router::new(tt.clone()), kante_shapes::LEGACY_BLOCK)
        };
        let mut app = App::new(tt, router, true);
        (app.links, app.fp_normal, app.walk_bbox, app.walks_abroad) =
            (Some(links), paths, map.walk_bbox, map.walks_abroad);
        if !shapes.is_empty() {
            let blocks = (0..shapes.hop_kind.len().div_ceil(block_size)).map(|_| None).collect();
            app.shapes = Some(kante_shapes::Shapes {
                lazy: Some(kante_shapes::Lazy { ground: ground.clone(), blocks, block_size }),
                ..shapes
            });
        }
        let places = Local::new(map.near, map.text, ground.clone(), release);
        app.search = Some(Box::new(places.clone()));
        app.ground = Some(ground.clone());
        let cells = map
            .cells
            .iter()
            .flat_map(|&c| [(kante_core::ground::file_of(c), c), (kante_core::ground::detail_file(c), c)])
            .collect();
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
        let streets = self.ground.set(self.tiles[..joined].iter().filter(|t| !t.detail).map(|t| t.cell));
        let detail = self.ground.set_detail(self.tiles[..joined].iter().filter(|t| t.detail).map(|t| t.cell));
        let tiles: Vec<_> = self.tiles[..joined].iter().map(|t| &t.tile).collect();
        // A new entrance can renumber doors, but leaves edges, hours and stop snaps intact.
        if !streets && self.app.walk.is_some() {
            if detail {
                let old = self.ids.take_houses();
                self.app.doors = Some(ground::join_doors(&tiles, &self.ground, &mut self.ids));
                self.app.reaches.get_mut().move_to(&Moved {
                    edge: &Some,
                    hours: &Some,
                    door: &|d| self.ids.door_at(old.door(d)?),
                });
            }
            self.stale = false;
            return Ok(());
        }
        // (the old network makes room for the new one)
        let hours = self.app.walk.take().map_or_else(Vec::new, |w| w.graph().attrs.edge_hours.to_vec());
        self.app.doors = None;
        note("tiles");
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
    fn is_too_much(&self, question: u64) -> bool {
        self.tiles.iter().filter(|t| t.asked == question).map(|t| t.tile.ways()).sum::<usize>() > self.ways_at_most
    }

    /// Whether this square is here: then it will be in the network.
    fn recall(&mut self, cell: Cell, detail: bool, asked: u64) -> bool {
        let Some(t) = self.tiles.iter_mut().find(|t| t.cell == cell && t.detail == detail) else { return false };
        (t.asked, self.stale) = (asked, true);
        true
    }

    /// A file that was wanted. `None`: there is no such file, or it cannot be had.
    pub fn add(&mut self, name: &str, data: Option<&[u8]>) -> Result<()> {
        match name.split_once('/').context("no such file")? {
            ("occupancy", day) => {
                let (day, mut f) = (day.parse()?, self.app.occupancy.write());
                let f = Arc::get_mut(&mut f).context("in use")?;
                if let Some(d) = data {
                    if self.ground.bundled_detail {
                        f.add(file::read_one(d, 0)?);
                    } else {
                        f.add_day(day, file::read_one(d, 0)?)?;
                    }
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
                    "ground" | "detail" => {
                        let detail = kind == "detail";
                        let cell = *self.cells.get(name).context("no such square")?;
                        // Prefetch arrives before go_on starts the question.
                        let asked = self.question + u64::from(self.was.is_none());
                        if !self.is_too_much(asked) && !self.recall(cell, detail, asked) {
                            self.tiles.push(Loaded {
                                detail,
                                cell,
                                tile: file::read_one::<Tile>(data, self.release)?.unpack()?,
                                asked,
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
                    "near" | "search" | "kinds" | "suggest" => self.places.add(name, data, self.release)?,
                    _ => bail!("no such file"),
                }
            }
        }
        Ok(())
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

    fn endpoint_files(&self, request: &[u8]) -> Vec<String> {
        use kante_answer::{plan, wire};
        let Ok(req) = pb::PlanRequest::decode(request) else { return Vec::new() };
        let Some(pb::plan_request::Start::From(from)) = req.start else { return Vec::new() };
        let opt = wire::options(req.options.as_ref());
        let (profile, reach) = (plan::profile_from(&opt), plan::longest_walk(&opt));
        let selective = req.page.is_none()
            && req.via.is_empty()
            && req.choose.as_ref().is_none_or(|c| !c.strict_walk && c.window_s == 0 && c.wanted.is_none())
            && plan::far_reach(req.arrive_by, &profile, reach, reach) > reach;
        let egress = if selective { reach.min(plan::FIRST_EGRESS_S) } else { reach };
        for (place, secs) in [(Some(from), reach), (req.to, egress)] {
            let Some(place) = place else { continue };
            if let Ok(ep) = self.app.resolve(&place.into()) {
                let radius = secs as f32 * profile.speed_mps;
                self.app.ahead(kante_core::BBox::around(ep.pos, radius.min(1500.0)));
                self.ground.detail(&kante_core::BBox::around(ep.pos, 80.0));
            }
        }
        self.ground.take().into_iter().filter(|s| s != kante_search::near::OUTSIDE_COVERAGE).collect()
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
            self.note_used();
            self.question += 1;
            // (what a large question needed does not stay)
            self.stale |= self.ways > WAYS_KEPT;
            self.app.router.remember(true);
        }
        let answer = loop {
            // (also what was there already)
            self.note_used();
            if self.is_too_much(self.question) {
                self.tiles.retain(|t| t.asked != self.question);
                self.stale = true;
                self.join()?;
                self.drop_question();
                return Ok(Answer::Wants(vec![kante_search::near::OUTSIDE_COVERAGE.into()]));
            }
            self.join()?;
            self.ground.take();
            if method != "Search" && self.profiles.0.is_some() && self.profiles.0 != self.profiles.1 {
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
            // Some may only not be in the network.
            wants.retain(|w| {
                self.cells.get(w).copied().is_none_or(|c| !self.recall(c, w.starts_with("detail/"), self.question))
            });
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
        if self.profiles.0.is_some() && self.profiles.0 != self.profiles.1 {
            self.ground.want("live/profiles".into());
        }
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
        if self.ways > WAYS_KEPT || self.tiles.iter().map(|t| t.tile.ways()).sum::<usize>() > WAYS_KEPT {
            self.note_used();
            self.question += 1;
            self.stale = true;
            // (if it fails, it is done with the next question, which then says so)
            let _ = self.join();
        }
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
        "Plan" => {
            let r: pb::PlanRequest = to(request)?;
            bytes(answers::Plan::asked(app, r.clone()).and_then(|p| p.whole(app)).map(|found| {
                let onward = near::onward(app, &r, &found).unwrap_or_default();
                pb::PlanResponse { onward, ..found }
            }))
        }
        "Prepare" => answers::Plan::prepare(app, &to(request)?).map_or_else(|e| Ok(Err(e)), |()| Ok(Ok(Vec::new()))),
        "PlanWalk" => bytes(answers::plan_walk(app, to(request)?).and_then(|f| f(app))),
        "Reach" => bytes(answers::reach(app, to(request)?).and_then(|f| f(app))),
        "Departures" => bytes(answers::departures(app, to(request)?).map(|f| f(app))),
        "GetTrip" => bytes(answers::get_trip(app, to(request)?)),
        "Vehicles" => bytes(answers::vehicles(app, to(request)?).map(|f| f(app))),
        "Around" => bytes(near::around(app, to(request)?)),
        "Aboard" => bytes(near::aboard(app, to(request)?)),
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
    use std::sync::atomic::{AtomicUsize, Ordering::Relaxed};
    static LIVE: AtomicUsize = AtomicUsize::new(0);
    static PEAK: AtomicUsize = AtomicUsize::new(0);
    struct Count;
    unsafe impl GlobalAlloc for Count {
        unsafe fn alloc(&self, l: Layout) -> *mut u8 {
            unsafe {
                PEAK.fetch_max(LIVE.fetch_add(l.size(), Relaxed) + l.size(), Relaxed);
                System.alloc(l)
            }
        }
        unsafe fn dealloc(&self, p: *mut u8, l: Layout) {
            unsafe {
                LIVE.fetch_sub(l.size(), Relaxed);
                System.dealloc(p, l)
            }
        }
    }
    #[global_allocator]
    static A: Count = Count;
    #[wasm_bindgen::prelude::wasm_bindgen]
    pub fn used() -> f64 {
        LIVE.load(Relaxed) as f64
    }
    #[wasm_bindgen::prelude::wasm_bindgen]
    pub fn peak() -> f64 {
        PEAK.swap(LIVE.load(Relaxed), Relaxed) as f64
    }
}

#[cfg(target_arch = "wasm32")]
mod web {
    use super::session::{Core, Do, Fault, Rules, Said, Session, Source, State};
    use super::*;
    use wasm_bindgen::prelude::*;

    // The host starts one instance per worker with the same memory, then
    // hands each a Rayon thread. No pointers cross the JS boundary.
    #[cfg(target_feature = "atomics")]
    mod threads {
        use parking_lot::{Condvar, Mutex};
        use wasm_bindgen::prelude::*;

        static READY: Condvar = Condvar::new();
        static THREADS: Mutex<Vec<rayon::ThreadBuilder>> = Mutex::new(Vec::new());

        #[wasm_bindgen]
        pub fn start_pool(count: usize) -> Result<(), JsError> {
            rayon::ThreadPoolBuilder::new()
                .num_threads(count)
                .use_current_thread()
                .spawn_handler(|thread| {
                    THREADS.lock().push(thread);
                    READY.notify_one();
                    Ok(())
                })
                .build_global()?;
            Ok(())
        }

        #[wasm_bindgen]
        pub fn run_worker() {
            let mut threads = THREADS.lock();
            while threads.is_empty() {
                READY.wait(&mut threads);
            }
            let thread = threads.pop().unwrap();
            drop(threads);
            thread.run();
        }
    }

    // (what panics here ends the whole worker)
    fn failed(e: anyhow::Error) -> Fault {
        Fault::Failed(format!("{e:#}"))
    }
    impl Core for Engine {
        fn legacy(&self) -> bool {
            self.ground.bundled_detail
        }
        fn plan_files(&self, request: &[u8]) -> Vec<String> {
            self.endpoint_files(request)
        }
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
    use ground::{Edge, House, HouseDoor, Node};
    use kante_core::{slope::EdgeSlope, BBox, DoorAttach, EdgeKind, Footpaths, LatLon, WalkEdge};

    /// Ways from 0 to 1 and 1 to 2 … of the whole map's nodes `from..=to`, each with a point between its ends and a house beside it.
    fn square(from: u32, to: u32) -> Square {
        with_stops(from, to, vec![(from, from)])
    }
    fn with_stops(from: u32, to: u32, stops: Vec<(u32, u32)>) -> Square {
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
        .unpack()
        .unwrap()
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

    /// Of a stop that is on no way of the map.
    pub(crate) fn no_link() -> kante_core::walk::FlatStopLink {
        kante_core::walk::FlatStopLink {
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
        }
    }
    fn engine_with(tt: kante_core::Timetable) -> Engine {
        let map = base::Map {
            cells: Vec::new(),
            lifts: Default::default(),
            walk_bbox: BBox::empty(),
            walks_abroad: false,
            trips: 1,
            near: None,
            text: None,
        };
        let links = kante_answer::state::StopLinks {
            links: vec![no_link(); tt.stops.len()].into(),
            side_strings: Default::default(),
        };
        let paths = Footpaths { off: vec![0; tt.stops.len() + 1].into(), ..Default::default() };
        Engine::of(
            1,
            base::Base {
                indexes: Some((Router::new(Arc::new(tt.clone())).bounds(), Default::default())),
                map,
                tt,
                links,
                paths,
                shapes: Default::default(),
            },
        )
        .unwrap()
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
        assert_eq!(header["format"], 3);
        let old = dir.join(header["release"].as_str().unwrap());
        assert!(Engine::new(&fs::read(old.join("base.bin"))?)?.ground.bundled_detail);
        let header = &header["v4"];
        assert_eq!(header["format"], FORMAT);
        let files = dir.join(header["release"].as_str().unwrap());
        assert_eq!(pb::Meta::decode(fs::read(files.join("meta.pb"))?.as_slice())?, meta);
        let mut local = Engine::new(&fs::read(files.join("base.bin"))?)?;
        assert!(!local.ground.bundled_detail);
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
    fn loading_detail_keeps_the_street_graph() {
        let mut e = engine();
        let cell = (0, 0, 1000);
        e.tiles.push(Loaded { cell, detail: false, tile: with_stops(0, 1, vec![]), asked: e.question });
        e.stale = true;
        e.join().unwrap();
        let graph = e.app.walk.as_ref().unwrap().graph().clone();
        let detail = Tile {
            houses: vec![House { id: 2, origin: LatLon::default(), ring: vec![[0, 0], [1, 0], [0, 1]], doors: vec![] }],
            ..Default::default()
        };
        e.tiles.push(Loaded { cell, detail: true, tile: detail.unpack().unwrap(), asked: e.question });
        e.stale = true;
        e.join().unwrap();
        assert!(Arc::ptr_eq(&graph, e.app.walk.as_ref().unwrap().graph()));
        assert_eq!(e.app.doors.as_ref().unwrap().doors.buildings.len(), 2);
    }

    #[test]
    fn too_much_of_the_map_is_rejected_and_does_not_stay() {
        let mut e = engine();
        e.ways_at_most = 12;
        let bare = |from, to| with_stops(from, to, Vec::new());
        let loaded = |x: i32, tile: Square, asked| Loaded { detail: false, cell: (x, 0, 1), tile, asked };
        // In the middle of a question, with one square of the question before.
        (e.question, e.was) = (5, Some(Default::default()));
        e.tiles = vec![loaded(1, bare(0, 9), 5), loaded(2, bare(20, 25), 5), loaded(3, bare(30, 32), 4)];
        let Answer::Wants(w) = e.ask("Prepare", &[]).unwrap() else { panic!("expected a coverage limit") };
        assert_eq!((w, e.ways, e.tiles.len()), (vec![kante_search::near::OUTSIDE_COVERAGE.to_owned()], 2, 1));
        // The next one is asked as ever, and a pause lets go of what is large.
        assert!(e.was.is_none() && !e.is_too_much(e.question));
        e.tiles = vec![loaded(1, bare(0, WAYS_KEPT as u32 + 1), 5)];
        (e.ways, e.stale) = (WAYS_KEPT + 1, false);
        e.rest();
        assert_eq!((e.ways, e.tiles.len()), (0, 0));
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
