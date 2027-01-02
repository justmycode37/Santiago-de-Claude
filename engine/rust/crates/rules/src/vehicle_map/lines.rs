//! The lines that vehicles are drawn on: the surveyed tracks of trains and trams, and the map's roads under buses. Finding them takes longer
//! than a frame, so it is done elsewhere, one job after another: on a thread of the phone, in a worker of the browser. What goes there and
//! back is bytes, since a worker shares nothing with the page. `Lines` is the map's side: it collects what is to be laid, and has what was.
use super::roads::{self, Match, Open, State, Tile};
use crate::geo::Place;
use crate::own::hop::Hop;
use crate::own::motion::Mode;
use crate::railway::{Going, Rails};
use serde::{Deserialize, Serialize};
use std::collections::{HashMap, HashSet, VecDeque};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, LazyLock, Mutex, MutexGuard};

/// The survey, which track each platform has, and how fast trains may go. The browser has the last in the first.
pub const FILES: [&str; 3] = ["app:rails/rails.bin", "app:rails/platform-tracks.bin", "app:rails/rail-speeds.bin"];
/// Hops laid in one job: whoever waits for a tile of the map does not wait long.
const BATCH: usize = 16;
/// Without a train for so long (s) the survey is let go of: it is large.
const LONG: f64 = 90.;
/// Seconds after which a file that could not be had is asked for again.
const AGAIN: f64 = 20.;

#[derive(Serialize, Deserialize)]
struct Ask {
    /// Whose job it is: each map has tiles of its own.
    map: u64,
    /// The files of the survey come along (`FILES`), before those of the tiles.
    opens: bool,
    /// The survey is not needed any more.
    leaves: bool,
    /// Each with the number of what the map has of it.
    rides: Vec<(Going, u64)>,
    /// A ride that is followed, hop after hop.
    plan: Option<Plan>,
    tiles: Vec<Tile>,
    drop: Vec<Tile>,
    version: u64,
    open: Vec<Open>,
}
/// The ride of a journey, all of its hops, by its vehicle.
#[derive(Clone, PartialEq, Serialize, Deserialize)]
pub struct Plan {
    pub id: String,
    pub hops: Vec<Hop>,
}
#[derive(Serialize, Deserialize)]
enum Laid {
    /// As the map has it.
    Same,
    /// It has no tracks.
    Nowhere,
    On(u64, Box<Going>),
}
#[derive(Serialize, Deserialize)]
struct Said {
    /// The worker has no survey, as it began anew.
    lost: bool,
    rides: Vec<Laid>,
    plan: Option<Plan>,
    /// Those of the tiles that could be read.
    tiles: Vec<bool>,
    open: Vec<Match>,
}

/// What a worker keeps from job to job. The survey is large: all maps have one, until none of them needs it.
#[derive(Default)]
struct Kept {
    rails: Option<Arc<Rails>>,
    /// The maps that need it.
    needed: HashSet<u64>,
    roads: HashMap<u64, roads::Read>,
    /// The maps there are, where they and the worker are one program: a job of one that was closed since leaves nothing here.
    open: HashSet<u64>,
}
impl Kept {
    /// (a browser's worker knows of none, and ends with its page)
    fn is_closed(&self, map: u64) -> bool {
        cfg!(not(target_arch = "wasm32")) && !self.open.contains(&map)
    }
    fn leave(&mut self, map: u64) {
        self.needed.remove(&map);
        if self.needed.is_empty() {
            self.rails = None
        }
    }
}
#[derive(Default)]
struct Desk(Mutex<Kept>);
static DESK: LazyLock<Desk> = LazyLock::new(Desk::default);

/// What a job does, wherever it runs. - `files`: what `Lines::job` gave. - Returns: none where nobody waits for it
pub fn run(files: &[Option<Vec<u8>>]) -> Option<Vec<u8>> {
    DESK.run(files)
}
impl Desk {
    fn kept(&self) -> MutexGuard<'_, Kept> {
        self.0.lock().unwrap_or_else(|e| e.into_inner())
    }
    fn open(&self, map: u64) {
        self.kept().open.insert(map);
    }
    /// A map is closed.
    fn forget(&self, map: u64) {
        let mut kept = self.kept();
        kept.leave(map);
        kept.roads.remove(&map);
        kept.open.remove(&map);
    }
    fn run(&self, files: &[Option<Vec<u8>>]) -> Option<Vec<u8>> {
        let ask: Ask = bincode::deserialize(files.first()?.as_ref()?).ok()?;
        if self.kept().is_closed(ask.map) {
            return None;
        }
        // (nobody waits for the desk while files are read or ways are laid)
        let mut files = files[1..].iter().map(Option::as_deref);
        let mut survey = None;
        if ask.opens {
            let [rails, platforms, speeds] = [files.next()?, files.next()?, files.next()?];
            survey = rails.and_then(|f| Rails::read(f, platforms, speeds)).map(Arc::new)
        }
        let read: Vec<_> = ask.tiles.iter().zip(files).map(|(t, f)| roads::Read::of(*t, f?)).collect();
        let tiles = read.iter().map(Option::is_some).collect();
        let mut rides: Vec<Going> = vec![];
        let had: Vec<u64> = ask.rides.into_iter().map(|(ride, had)| (rides.push(ride), had).1).collect();
        let (rails, lay) = {
            let mut kept = self.kept();
            // (closed since)
            if kept.is_closed(ask.map) {
                return None;
            }
            if survey.is_some() {
                kept.rails = survey
            }
            if ask.leaves {
                kept.leave(ask.map)
            } else if kept.rails.is_some() && (ask.opens || !rides.is_empty() || ask.plan.is_some()) {
                kept.needed.insert(ask.map);
            }
            let rails = kept.rails.clone().filter(|_| !ask.leaves);
            let roads = kept.roads.entry(ask.map).or_default();
            roads.drop(&ask.drop);
            read.into_iter().flatten().for_each(|r| roads.add(r));
            (rails, roads.layer())
        };
        let lost = rails.is_none() && !(rides.is_empty() && ask.plan.is_none());
        let plan = ask.plan.zip(rails.as_ref()).map(|(p, r)| Plan { hops: r.follow(&p.id, p.hops), id: p.id });
        let laid = rails.map(|r| r.lay(&mut rides)).unwrap_or_default();
        let rides = rides.into_iter().zip(laid).zip(had).map(|((ride, is_laid), had)| {
            let n = number(&ride);
            match is_laid {
                false => Laid::Nowhere,
                true if n == had => Laid::Same,
                true => Laid::On(n, Box::new(ride)),
            }
        });
        let said = Said { lost, rides: rides.collect(), plan, tiles, open: lay(ask.open) };
        bincode::serialize(&said).ok()
    }
}
/// Another one where another track was found, or another place to stop.
fn number(ride: &Going) -> u64 {
    use std::hash::{Hash, Hasher};
    let mut h = std::collections::hash_map::DefaultHasher::new();
    // (when the answer was right changes with each)
    let point = ride.point.filter(|_| ride.hop.stands());
    let same = Going { t: None, point, ..ride.clone() };
    bincode::serialize(&same).unwrap_or_default().hash(&mut h);
    h.finish().max(1)
}

/// A file, from when it is asked for.
#[derive(Default)]
enum File {
    #[default]
    Asked,
    Here(Option<Vec<u8>>),
}
#[derive(Default)]
enum Survey {
    /// The worker has none.
    #[default]
    Away,
    Comes([File; 3]),
    /// Sent along with a job.
    Opens,
    Open,
    /// It cannot be had: not before then again.
    Failed(f64),
}
/// What the worker said of a ride, by its number, and where the answer had it then.
struct Had {
    number: u64,
    laid: Going,
    point: Option<Place>,
}
/// What is known of a ride's tracks.
pub enum Found {
    On(Box<Going>),
    Nowhere,
}

/// The number of a map, for who works for several.
struct Map(u64);
impl Default for Map {
    fn default() -> Self {
        static LAST: AtomicU64 = AtomicU64::new(0);
        let map = Self(LAST.fetch_add(1, Ordering::Relaxed) + 1);
        DESK.open(map.0);
        map
    }
}
impl Drop for Map {
    fn drop(&mut self) {
        DESK.forget(self.0)
    }
}

/// What is in the job under way, and the number of the roads' tiles.
struct Away {
    rides: Vec<Going>,
    plan: Option<Plan>,
    tiles: Vec<Tile>,
    version: u64,
}

#[derive(Default)]
pub struct Lines {
    map: Map,
    survey: Survey,
    /// Nothing large is loaded for them: offline, or data is to be saved.
    pub dear: bool,
    /// When somebody was laid last.
    used: f64,
    wait: VecDeque<Going>,
    /// What the worker said last of each, by its number.
    had: HashMap<String, Had>,
    /// The ride that is followed: as it was sent, as long as it is to be laid, and as it lies.
    plan: Option<Plan>,
    lies: Option<Plan>,
    /// Tiles of the map that are waited for, those that have come, and those that are dropped.
    tiles: HashSet<Tile>,
    here: Vec<(Tile, Vec<u8>)>,
    drop: Vec<Tile>,
    away: Option<Away>,
}
impl Lines {
    /// These are to be laid; who waited before does no more.
    pub fn want(&mut self, rides: Vec<Going>) {
        self.wait = rides.into();
    }
    /// This ride is to be laid, all of it. What runs on no rails stays as it was sent.
    pub fn follow(&mut self, plan: Option<Plan>) {
        let is_railed =
            |h: &Hop| matches!(h.mode, Mode::Rail | Mode::Tram | Mode::Metro | Mode::Funicular | Mode::Rack);
        self.lies = None;
        self.plan = plan.filter(|p| p.hops.iter().any(is_railed))
    }
    pub fn followed(&self) -> Option<&Plan> {
        self.lies.as_ref()
    }
    pub fn waiting(&self) -> impl Iterator<Item = &str> {
        self.wait.iter().map(|g| g.id.as_str())
    }
    /// The tracks of who waits for them may still come.
    pub fn may_come(&self, clock: f64) -> bool {
        match self.survey {
            Survey::Failed(at) => clock >= at && !self.dear,
            Survey::Away | Survey::Comes(_) => !self.dear,
            _ => true,
        }
    }
    /// What the worker made of it before, if the hop is still the same.
    pub fn known(&self, ride: &Going) -> Option<Going> {
        let Had { laid: had, point, .. } = self.had.get(&ride.id)?;
        let bare = |r: &Going| {
            let path = |w: &crate::own::hop::HopWay| w.path.as_ref().map(|p| p.text().to_owned());
            let h = &r.hop;
            (h.from, h.to, path(&h.way), h.behind.as_ref().map(path), h.onward.as_ref().map(|o| path(&o.way)))
        };
        // (one that stands does so at a place of its own, which was found with its tracks)
        let is_there = !ride.hop.stands() || *point == ride.point;
        let mut laid = had.clone();
        (is_there && bare(had) == bare(ride)).then(|| {
            // (its tracks under the times of now)
            (laid.t, laid.hop.dep, laid.hop.arr) = (ride.t, ride.hop.dep, ride.hop.arr);
            laid.hop.way.motion = ride.hop.way.motion;
            if let Some((a, b)) = laid.hop.onward.as_mut().zip(ride.hop.onward.as_ref()) {
                (a.dep, a.arr, a.way.motion) = (b.dep, b.arr, b.way.motion)
            }
            laid
        })
    }
    pub fn keep(&mut self, is_known: impl Fn(&str) -> bool) {
        self.had.retain(|id, _| is_known(id));
    }
    /// The roads of what is looked at.
    pub fn look(&mut self, view: &roads::View, roads: &mut State) {
        let change = roads.tiles(view);
        self.tiles.extend(change.ask.iter().map(|w| w.tile));
        self.tiles.retain(|t| !change.drop.contains(t));
        self.here.retain(|(t, _)| !change.drop.contains(t));
        self.drop.extend(change.drop)
    }
    /// Who has gone from the map needs nothing any more.
    pub fn leave(&mut self) {
        self.wait.clear();
        self.used = f64::NEG_INFINITY;
    }

    /// What is to be fetched now.
    pub fn files(&mut self, clock: f64) -> Vec<String> {
        let is_due = match self.survey {
            Survey::Away => true,
            Survey::Failed(at) => clock >= at,
            _ => false,
        };
        if is_due && !(self.wait.is_empty() && self.plan.is_none()) && !self.dear {
            self.survey = Survey::Comes(Default::default())
        }
        let Survey::Comes(files) = &self.survey else { return vec![] };
        let missing = files.iter().zip(FILES).filter(|(f, _)| matches!(f, File::Asked));
        missing.map(|(_, address)| address.to_owned()).collect()
    }
    /// One of them; nothing: it cannot be had. - Returns: whether it was one of these.
    pub fn file(&mut self, address: &str, file: Option<&[u8]>, clock: f64) -> bool {
        let Some(n) = FILES.iter().position(|f| *f == address) else { return false };
        if let Survey::Comes(files) = &mut self.survey {
            files[n] = File::Here(file.map(Into::into));
            // (without the others trains are still on their tracks)
            if n == 0 && file.is_none() {
                self.survey = Survey::Failed(clock + AGAIN)
            }
        }
        true
    }

    /// The tiles of the map it waits for: that loads them anyway.
    pub fn tiles(&self) -> impl Iterator<Item = Tile> + '_ {
        self.tiles.iter().copied()
    }
    /// One of them; nothing: the map has none there now.
    pub fn tile(&mut self, tile: Tile, file: Option<&[u8]>, clock: f64, roads: &mut State) {
        if self.tiles.remove(&tile) {
            match file {
                Some(f) => self.here.push((tile, f.to_vec())),
                None => _ = roads.failed(tile, clock),
            }
        }
    }

    /// The next job, if there is one and none is under way.
    pub fn job(&mut self, clock: f64, roads: &mut State) -> Option<Vec<Option<Vec<u8>>>> {
        if self.away.is_some() {
            return None;
        }
        let mut files = vec![None];
        let mut opens = false;
        if let Survey::Comes(all) = &mut self.survey {
            if all.iter().all(|f| matches!(f, File::Here(_))) {
                opens = true;
                files.extend(std::mem::take(all).map(|f| if let File::Here(f) = f { f } else { None }));
                self.survey = Survey::Opens
            }
        }
        let has_rails = matches!(self.survey, Survey::Opens | Survey::Open);
        let n = if has_rails { self.wait.len().min(BATCH) } else { 0 };
        let rides: Vec<Going> = self.wait.drain(..n).collect();
        let plan = self.plan.take_if(|_| has_rails);
        if n > 0 || plan.is_some() {
            self.used = clock
        }
        let leaves = has_rails && !opens && n == 0 && plan.is_none() && clock - self.used > LONG;
        if leaves {
            self.survey = Survey::Away;
            self.had.clear()
        }
        let here = std::mem::take(&mut self.here);
        let (version, open) = if here.is_empty() && roads.is_due() { roads.batch() } else { (0, vec![]) };
        let drop = std::mem::take(&mut self.drop);
        let has_rides = !rides.is_empty() || plan.is_some();
        if !opens && !leaves && !has_rides && here.is_empty() && open.is_empty() && drop.is_empty() {
            return None;
        }
        let tiles: Vec<Tile> = here.iter().map(|t| t.0).collect();
        files.extend(here.into_iter().map(|t| Some(t.1)));
        let had = |r: &Going| self.had.get(&r.id).map_or(0, |h| h.number);
        let rides_had = rides.iter().map(|r| (r.clone(), had(r))).collect();
        let map = self.map.0;
        let ask =
            Ask { map, opens, leaves, rides: rides_had, plan: plan.clone(), tiles: tiles.clone(), drop, version, open };
        files[0] = bincode::serialize(&ask).ok();
        self.away = Some(Away { rides, plan, tiles, version });
        Some(files)
    }
    /// What it made; nothing: it went wrong. - Returns: the rides that were laid, and whether they are on tracks.
    pub fn made(&mut self, bytes: Option<&[u8]>, clock: f64, roads: &mut State) -> Vec<(String, Found)> {
        let Some(Away { rides, plan, tiles, version }) = self.away.take() else { return vec![] };
        let said = bytes.and_then(|b| bincode::deserialize::<Said>(b).ok());
        let Some(said) = said else {
            self.survey = Survey::Failed(clock + AGAIN);
            self.plan = self.plan.take().or(plan);
            tiles.into_iter().for_each(|t| _ = roads.failed(t, clock));
            return rides.into_iter().map(|r| (r.id, Found::Nowhere)).collect();
        };
        for (tile, is_read) in tiles.into_iter().zip(said.tiles) {
            if is_read {
                roads.there(tile)
            } else {
                roads.failed(tile, clock);
            }
        }
        if !said.open.is_empty() {
            roads.take(version, said.open)
        }
        if said.lost {
            // (just opened, it cannot be read; else it has to be sent once more)
            self.survey = match self.survey {
                Survey::Opens => Survey::Failed(clock + AGAIN),
                _ => Survey::Away,
            };
            self.had.clear();
            self.plan = self.plan.take().or(plan);
            if let Survey::Failed(_) = self.survey {
                return rides.into_iter().map(|r| (r.id, Found::Nowhere)).collect();
            }
            rides.into_iter().rev().for_each(|r| self.wait.push_front(r));
            return vec![];
        }
        if let Survey::Opens = self.survey {
            self.survey = Survey::Open
        }
        // (another one is waited for by now)
        self.lies = said.plan.filter(|_| self.plan.is_none()).or(self.lies.take());
        let mut out = vec![];
        for (ride, laid) in rides.into_iter().zip(said.rides) {
            let found = match laid {
                Laid::Nowhere => Found::Nowhere,
                Laid::On(n, laid) => {
                    let had = Had { number: n, laid: *laid.clone(), point: ride.point };
                    self.had.insert(ride.id.clone(), had);
                    Found::On(laid)
                }
                Laid::Same => match self.known(&ride).or_else(|| Some(self.had.get(&ride.id)?.laid.clone())) {
                    Some(r) => Found::On(r.into()),
                    None => Found::Nowhere,
                },
            };
            out.push((ride.id, found))
        }
        out
    }
    /// Whoever had the job is gone: it is given once more.
    pub fn again(&mut self, clock: f64, roads: &mut State) {
        let Some(Away { rides, plan, tiles, .. }) = self.away.take() else { return };
        self.plan = self.plan.take().or(plan);
        rides.into_iter().rev().for_each(|r| self.wait.push_front(r));
        tiles.into_iter().for_each(|t| _ = roads.failed(t, clock));
        if let Survey::Opens = self.survey {
            self.survey = Survey::Away
        }
    }
}

#[cfg(test)]
pub mod tests {
    use super::*;

    /// What a worker gets of a map that looks at a tile, and the survey with it.
    fn job(map: u64, more: impl FnOnce(&mut Ask)) -> Vec<Option<Vec<u8>>> {
        let (rides, plan, tiles, drop, open) = Default::default();
        let mut ask = Ask { map, opens: false, leaves: false, rides, plan, tiles, drop, version: 0, open };
        more(&mut ask);
        vec![bincode::serialize(&ask).ok()]
    }
    fn survey() -> Option<Vec<u8>> {
        let dir = concat!(env!("CARGO_MANIFEST_DIR"), "/../../../../apps/ios/Santiago/Resources/Data/Map/");
        std::fs::read(format!("{dir}rails.bin")).ok()
    }
    /// A survey and the roads of a tile for it.
    fn whole(map: u64) -> Vec<Option<Vec<u8>>> {
        let mut files = job(map, |a| (a.opens, a.tiles) = (true, vec![[1, 1]]));
        files.extend([survey(), None, None, Some(vec![])]);
        files
    }

    #[test]
    fn a_map_that_goes_takes_nothing_from_another_one() {
        let desk = Desk::default();
        [1, 2].iter().for_each(|map| desk.open(*map));
        assert!([1, 2].iter().all(|map| desk.run(&whole(*map)).is_some()));
        desk.forget(1);
        assert!(desk.kept().rails.is_some() && desk.kept().roads.keys().eq([&2]));
        assert!(desk.run(&job(2, |a| a.leaves = true)).is_some());
        assert!(desk.kept().rails.is_none(), "nobody needs it any more");
    }

    /// The threads of a phone take a job out of their queue though its map was closed since, or while they are at it.
    #[test]
    fn a_job_that_comes_too_late_leaves_nothing_behind() {
        let desk = Desk::default();
        let is_empty = |desk: &Desk| {
            let k = desk.kept();
            k.rails.is_none() && k.needed.is_empty() && k.roads.is_empty() && k.open.is_empty()
        };
        desk.open(1);
        desk.forget(1);
        assert!(desk.run(&whole(1)).is_none() && is_empty(&desk));
        for map in 2..8 {
            desk.open(map);
            std::thread::scope(|s| {
                s.spawn(|| desk.run(&whole(map)));
                std::thread::sleep(std::time::Duration::from_millis(map * 4));
                desk.forget(map)
            });
            assert!(is_empty(&desk), "{map}");
        }
        // (as `Lines` does it when it goes)
        let mut lines = Lines::default();
        let map = lines.map.0;
        lines.want(vec![Going { id: "a".into(), mode: 1, hop: Hop::at([46.95, 7.44].into()), t: None, point: None }]);
        lines.files(0.);
        let (file, mut roads) = (survey(), State::default());
        FILES.iter().for_each(|f| _ = lines.file(f, file.as_deref(), 0.));
        let late = lines.job(0., &mut roads).unwrap();
        drop(lines);
        assert!(run(&late).is_none());
        let kept = DESK.kept();
        assert!(!kept.needed.contains(&map) && !kept.roads.contains_key(&map) && !kept.open.contains(&map));
    }

    /// How many ways of buses a job has found a road for.
    pub fn roads_found(made: &[u8]) -> usize {
        let said: Said = bincode::deserialize(made).unwrap();
        said.open.iter().filter(|m| m.has_road()).count()
    }
    /// One for a worker that has no survey.
    pub fn job_without_survey(lines: &Lines) -> Vec<Option<Vec<u8>>> {
        let hop = Hop::at(Place { lat: 46.95, lon: 7.44 });
        let ride = Going { id: "a".into(), mode: 1, hop, t: None, point: None };
        job(lines.map.0, |a| (a.leaves, a.rides) = (true, vec![(ride, 0)]))
    }
}
