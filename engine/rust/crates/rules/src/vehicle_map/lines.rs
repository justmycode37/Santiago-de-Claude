//! The lines that vehicles are drawn on: the surveyed tracks of trains and trams, and the map's roads under buses. Finding them takes longer
//! than a frame, so it is done elsewhere, one job after another: on a thread of the phone, in a worker of the browser. What goes there and
//! back is bytes, since a worker shares nothing with the page. `Lines` is the map's side: it collects what is to be laid, and has what was.
use super::roads::{self, Match, Open, Tile};
use crate::geo::Place;
use crate::railway::{Going, Rails};
use serde::{Deserialize, Serialize};
use std::collections::{HashMap, VecDeque};
use std::sync::{Arc, Mutex};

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
    /// The files of the survey come along (`FILES`), before those of the tiles.
    opens: bool,
    /// The survey is not needed any more.
    leaves: bool,
    /// Each with the number of what the map has of it.
    rides: Vec<(Going, u64)>,
    tiles: Vec<Tile>,
    drop: Vec<Tile>,
    version: u64,
    open: Vec<Open>,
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
    /// Those of the tiles that could be read.
    tiles: Vec<bool>,
    open: Vec<Match>,
}

static RAILS: Mutex<Option<Arc<Rails>>> = Mutex::new(None);
fn rails() -> std::sync::MutexGuard<'static, Option<Arc<Rails>>> {
    RAILS.lock().unwrap_or_else(|e| e.into_inner())
}

/// What a job does, wherever it runs. - `files`: what `Lines::job` gave
pub fn run(files: &[Option<Vec<u8>>]) -> Option<Vec<u8>> {
    let ask: Ask = bincode::deserialize(files.first()?.as_ref()?).ok()?;
    let mut files = files[1..].iter().map(Option::as_deref);
    if ask.leaves {
        *rails() = None
    }
    if ask.opens {
        let [survey, platforms, speeds] = [files.next()?, files.next()?, files.next()?];
        let read = survey.and_then(|f| Rails::read(f, platforms, speeds));
        *rails() = read.map(Arc::new)
    }
    let here = rails().clone();
    roads::drop(&ask.drop);
    let tiles = ask.tiles.iter().zip(files).map(|(t, f)| f.is_some_and(|f| roads::read(*t, f))).collect();
    let had: Vec<u64> = ask.rides.iter().map(|r| r.1).collect();
    let mut rides: Vec<Going> = ask.rides.into_iter().map(|r| r.0).collect();
    let lost = here.is_none() && !rides.is_empty();
    let laid = here.map(|r| r.lay(&mut rides)).unwrap_or_default();
    let rides = rides.into_iter().zip(laid).zip(had).map(|((ride, is_laid), had)| {
        let n = number(&ride);
        match is_laid {
            false => Laid::Nowhere,
            true if n == had => Laid::Same,
            true => Laid::On(n, Box::new(ride)),
        }
    });
    let said = Said { lost, rides: rides.collect(), tiles, open: roads::matched(ask.open) };
    bincode::serialize(&said).ok()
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
    On(Going),
    Nowhere,
}

#[derive(Default)]
pub struct Lines {
    survey: Survey,
    /// Nothing large is loaded for them: offline, or data is to be saved.
    pub dear: bool,
    /// When somebody was laid last.
    used: f64,
    wait: VecDeque<Going>,
    /// What the worker said last of each, by its number.
    had: HashMap<String, Had>,
    /// Tiles asked for, those that have come, and those that are dropped.
    tiles: HashMap<String, Tile>,
    here: Vec<(Tile, Vec<u8>)>,
    drop: Vec<Tile>,
    /// The rides, tiles and number of the tiles of the job under way.
    away: Option<(Vec<Going>, Vec<Tile>, u64)>,
}
impl Lines {
    /// These are to be laid; who waited before does no more.
    pub fn want(&mut self, rides: Vec<Going>) {
        self.wait = rides.into();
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
    pub fn look(&mut self, view: &roads::View) {
        let change = roads::shared().tiles(view);
        for w in change.ask {
            self.tiles.insert(w.address, w.tile);
        }
        self.tiles.retain(|_, t| !change.drop.contains(t));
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
        if is_due && !self.wait.is_empty() && !self.dear {
            self.survey = Survey::Comes(Default::default())
        }
        let mut out: Vec<String> = self.tiles.keys().cloned().collect();
        if let Survey::Comes(files) = &self.survey {
            let missing = files.iter().zip(FILES).filter(|(f, _)| matches!(f, File::Asked));
            out.extend(missing.map(|(_, address)| address.to_owned()))
        }
        out
    }
    /// One of them; nothing: it cannot be had. - Returns: whether it was one of these.
    pub fn file(&mut self, address: &str, file: Option<&[u8]>, clock: f64) -> bool {
        if let Some(tile) = self.tiles.remove(address) {
            match file {
                Some(f) => self.here.push((tile, f.to_vec())),
                None => _ = roads::shared().failed(tile, clock),
            }
            return true;
        }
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

    /// The next job, if there is one and none is under way.
    pub fn job(&mut self, clock: f64) -> Option<Vec<Option<Vec<u8>>>> {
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
        if n > 0 {
            self.used = clock
        }
        let leaves = has_rails && !opens && n == 0 && clock - self.used > LONG;
        if leaves {
            self.survey = Survey::Away;
            self.had.clear()
        }
        let here = std::mem::take(&mut self.here);
        let (version, open) = {
            let mut roads = roads::shared();
            if here.is_empty() && roads.is_due() {
                roads.batch()
            } else {
                (0, vec![])
            }
        };
        let drop = std::mem::take(&mut self.drop);
        if !opens && !leaves && rides.is_empty() && here.is_empty() && open.is_empty() && drop.is_empty() {
            return None;
        }
        let tiles: Vec<Tile> = here.iter().map(|t| t.0).collect();
        files.extend(here.into_iter().map(|t| Some(t.1)));
        let had = |r: &Going| self.had.get(&r.id).map_or(0, |h| h.number);
        let rides_had = rides.iter().map(|r| (r.clone(), had(r))).collect();
        let ask = Ask { opens, leaves, rides: rides_had, tiles: tiles.clone(), drop, version, open };
        files[0] = bincode::serialize(&ask).ok();
        self.away = Some((rides, tiles, version));
        Some(files)
    }
    /// What it made; nothing: it went wrong. - Returns: the rides that were laid, and whether they are on tracks.
    pub fn made(&mut self, bytes: Option<&[u8]>, clock: f64) -> Vec<(String, Found)> {
        let Some((rides, tiles, version)) = self.away.take() else { return vec![] };
        let said = bytes.and_then(|b| bincode::deserialize::<Said>(b).ok());
        let Some(said) = said else {
            self.survey = Survey::Failed(clock + AGAIN);
            tiles.into_iter().for_each(|t| _ = roads::shared().failed(t, clock));
            return rides.into_iter().map(|r| (r.id, Found::Nowhere)).collect();
        };
        {
            let mut roads = roads::shared();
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
        }
        if said.lost {
            // (just opened, it cannot be read; else it has to be sent once more)
            self.survey = match self.survey {
                Survey::Opens => Survey::Failed(clock + AGAIN),
                _ => Survey::Away,
            };
            self.had.clear();
            if let Survey::Failed(_) = self.survey {
                return rides.into_iter().map(|r| (r.id, Found::Nowhere)).collect();
            }
            rides.into_iter().rev().for_each(|r| self.wait.push_front(r));
            return vec![];
        }
        if let Survey::Opens = self.survey {
            self.survey = Survey::Open
        }
        let mut out = vec![];
        for (ride, laid) in rides.into_iter().zip(said.rides) {
            let found = match laid {
                Laid::Nowhere => Found::Nowhere,
                Laid::On(n, laid) => {
                    let had = Had { number: n, laid: *laid.clone(), point: ride.point };
                    self.had.insert(ride.id.clone(), had);
                    Found::On(*laid)
                }
                Laid::Same => match self.known(&ride).or_else(|| Some(self.had.get(&ride.id)?.laid.clone())) {
                    Some(r) => Found::On(r),
                    None => Found::Nowhere,
                },
            };
            out.push((ride.id, found))
        }
        out
    }
    /// Something is on its way.
    pub fn is_busy(&self) -> bool {
        self.away.is_some()
    }
}

#[cfg(test)]
pub mod tests {
    use super::*;
    use crate::own::hop::Hop;

    /// One for a worker that has no survey.
    pub fn job_without_survey() -> Vec<Option<Vec<u8>>> {
        let hop = Hop::at(Place { lat: 46.95, lon: 7.44 });
        let rides = vec![(Going { id: "a".into(), mode: 1, hop, t: None, point: None }, 0)];
        let (tiles, drop, open) = Default::default();
        let ask = Ask { opens: false, leaves: true, rides, tiles, drop, version: 0, open };
        vec![bincode::serialize(&ask).ok()]
    }
}
