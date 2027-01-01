//! What goes on round the engine in an app, once for the browser, the iPhone and Android: when it opens, sleeps and closes, whose question is next, which
//! files are fetched and which are no good, and how old live data may be.
//!
//! It does nothing by itself. The app tells it what happened (`ask`, `got`, `front`, …) and then does what `next` says until that is `Wait`: fetching, files,
//! memory and storage are the app's. All of it by one thread at a time, and one call of the engine for each `next`, so that what happened meanwhile (somebody
//! no longer waits for his answer) can be told between two. Times are in ms on a clock that goes on while the phone sleeps, and never back.
use crate::Answer;
use std::collections::VecDeque;

/// Live data is asked for again after this, but not waited for before `LIVE_OLD`: older is none.
const LIVE: i64 = 25_000;
const LIVE_OLD: i64 = 60_000;
/// There was none: not asked again before.
const NO_LIVE: i64 = 15_000;
const LIVE_PAUSE: i64 = 4_000;
/// Where the server does not answer, there is hardly any live data either: not waited for longer.
const ALONE: i64 = 700;
/// But held rides, departures and a ride are asked for just because of it.
const HELD: i64 = 4_500;
/// Whether there is a new release is looked up so often, and after something that hints at one.
const CHECK: i64 = 30 * 60_000;
const HINT: i64 = 60_000;
const CHECK_PAUSE: i64 = 6_000;
/// The longest pause in a file, which the app looks after; how long all of a piece is waited for that a question needs. The timetable may take as long as it
/// goes on coming, on a slow connection too: that limit is only for an app that never says what came of it.
const FILE_PAUSE: i64 = 20_000;
const FILE: i64 = 30_000;
const LARGE: i64 = 60 * 60_000;
/// The app's word for a file that came and could not be written.
const NOT_KEPT: u32 = 507;
const FILES_AT_ONCE: usize = 64;
/// Without them a ride is drawn straight from stop to stop.
const LINES: &str = "shapes/";
/// A question waits so long for the timetable: a trip, and any other.
const TRIP_WAITS: i64 = kante_rules::transport::WAIT_TRIP_FILES_MS as i64;
const WAITS: i64 = kante_rules::transport::WAIT_FILES_MS as i64;
const ROUNDS: usize = 40;
/// Nobody asked for so long: it gives back what it can, then all.
const REST: i64 = 5_000;
const SLEEP: i64 = 60_000;
/// Memory is short twice within this: closed until the app comes to the front again.
const SHORT: i64 = 60_000;
/// It broke twice within this: closed for `CHECK`.
const BREAKS: i64 = 10 * 60_000;
const TRIP: &str = "Plan";
const PREPARE: &str = "Prepare";
const REFRESH: &str = "Refresh";
const NEVER: i64 = i64::MIN / 2;

pub enum Fault {
    Failed(String),
    /// It is not to be used any more.
    Broken,
}

/// The engine, and in the tests one that is made up.
pub trait Core {
    /// `lines`: it may want those the vehicles run on.
    fn ask(&mut self, method: &str, request: &[u8], lines: bool) -> Result<Answer, Fault>;
    /// Predict missing files for a question at `t = 0` so they can be fetched in parallel with live data.
    fn prefetch(&mut self, _method: &str, _request: &[u8], _lines: bool, _want_occupancy: bool) -> Vec<String> {
        Vec::new()
    }
    /// A `Plan` without the map, its walks guessed.
    fn estimate(&mut self, request: &[u8], lines: bool) -> Result<Answer, Fault>;
    fn add(&mut self, name: &str, data: Option<&[u8]>) -> Result<(), Fault>;
    fn live(&mut self, data: Option<&[u8]>, now_s: Option<i64>) -> Result<(), Fault>;
    fn give_up(&mut self);
    fn rest(&mut self) -> Result<(), Fault>;
    /// Its timetable ended before today.
    fn is_over(&self) -> bool;
}

pub trait Source {
    type Core: Core;
    /// With the file `base` of the release; without it `None` where nothing that it unpacked is kept.
    fn open(&mut self, release: &str, base: Option<&[u8]>) -> Result<Option<Self::Core>, Fault>;
    /// What it unpacked is no good.
    fn forget(&mut self, release: &str);
}

#[derive(Debug, PartialEq, Clone)]
pub enum Said {
    /// `live`: with the server's live data, not by the timetable alone.
    /// `late`: it is not, but there may be some: it did not come in time, or the server did not answer. (Else the server has none for this timetable.)
    Done {
        data: Vec<u8>,
        live: bool,
        late: bool,
    },
    Refused {
        code: kante_answer::status::Code,
        message: String,
    },
    /// Something is missing that cannot be had now: a file, or live data (unless `alone`).
    None,
    /// Not ready yet: the timetable is still to come, so it is worth asking again.
    Later,
}

#[derive(Debug, PartialEq, Clone, Copy)]
pub enum State {
    Closed,
    Open,
    /// Nobody asked for a while: it has no memory, and opens with the next question.
    Asleep,
}

/// What the app is to do.
#[derive(Debug, PartialEq, Clone)]
pub enum Do {
    /// Nothing, until something happens or it is so late.
    Wait(Option<i64>),
    /// To ask again as soon as what happened meanwhile is told.
    More,
    /// To fetch `path` from the server and say what came (`got`). `client/<release>/<name>.bin` never changes: it is kept, also when it comes too late, and
    /// taken from there; asked for again while it is on its way, it is not fetched twice. `etag`: the version there is.
    Get {
        id: u64,
        path: String,
        etag: String,
        pause: i64,
        /// Read storage only. On a miss report status 0, never contact the server.
        kept_only: bool,
    },
    /// A kept file that is no good is to go.
    Drop(String),
    /// To be kept for the next start: `Session::new` wants it.
    Note(String),
    /// Whether there is memory and storage (`room`).
    Room,
    Answer(u64, Said),
    /// (`Closed` also each time that it could not be opened)
    State(State),
    /// What is kept of other releases may go, and of very many files those not used for long.
    Tidy(String),
    /// Nobody has asked for a while, and the engine does not sleep here (`Rules::sleeps`).
    Quiet,
    Log(String),
}

pub struct Rules {
    pub format: u32,
    /// Closing gives its memory back. (In a browser it does not.)
    pub sleeps: bool,
}

struct Question {
    id: u64,
    method: String,
    request: Vec<u8>,
    /// A timetable answer is permitted when the live feed is absent.
    alone: bool,
    /// Nor is there all of the map that it takes: the next round is without.
    shards: bool,
    rough: bool,
    /// Nor are the lines: they are only drawn.
    bare: bool,
    /// Nobody waits for it: something is got ready.
    ahead: bool,
    asked: i64,
    /// When there was an engine for it.
    since: i64,
    rounds: usize,
    /// Speculative t=0 prefetch was triggered for this question.
    prefetched: bool,
    /// The files it waits for; what came of each.
    files: Vec<(String, Option<Option<Vec<u8>>>)>,
}

impl Question {
    /// When it no longer waits for what is not ready yet.
    fn waits_till(&self) -> i64 {
        self.asked + if self.method == TRIP { TRIP_WAITS } else { WAITS }
    }
    /// When it no longer waits for live data.
    fn is_patient_till(&self) -> i64 {
        let is_about_delays = matches!(self.method.as_str(), REFRESH | "Departures" | "GetTrip");
        self.since + if is_about_delays { HELD } else { ALONE }
    }
    fn ahead(method: &str, request: Vec<u8>, asked: i64) -> Question {
        Question {
            id: 0,
            method: method.into(),
            request,
            alone: true,
            shards: false,
            rough: false,
            bare: false,
            ahead: true,
            asked,
            since: asked,
            rounds: 0,
            prefetched: false,
            files: Vec::new(),
        }
    }
}

#[derive(PartialEq, Clone)]
enum For {
    Release,
    Live {
        had: bool,
    },
    Base(String),
    File(String),
    /// Only if it is kept already: the phone is locked.
    Kept(String),
    /// Speculatively prefetched at t=0: `(engine_name, full_path)`. Failures never fail a question.
    Prefetch(String, String),
}
struct Get {
    id: u64,
    what: For,
    till: i64,
}

struct Live {
    /// When what the engine has came; when it was last tried in vain.
    came: i64,
    failed: i64,
    there: bool,
    /// The server has none for this timetable.
    none: bool,
    etag: String,
    /// What the engine gets as soon as it is not at a question; `None`: from here on the timetable alone.
    next: Option<Option<News>>,
}
struct News {
    data: Vec<u8>,
    /// The server's clock then (unix s, 0: not said).
    date: i64,
    etag: String,
    came: i64,
}
const NO: Live = Live { came: NEVER, failed: NEVER, there: false, none: false, etag: String::new(), next: None };

enum Opening {
    No,
    /// Is there room? With `base` when that has come.
    Room(String, Option<Vec<u8>>),
    /// The file is needed, but the server is still being asked for its newest release. Is there storage?
    Check(String, bool),
    Base(String),
    Came(String, Vec<u8>),
    Now(String, Option<Vec<u8>>, bool),
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum Visibility {
    Inactive,
    Foreground,
    Background,
}

pub struct Session<S: Source> {
    source: S,
    rules: Rules,
    now: i64,
    out: VecDeque<Do>,
    core: Option<S::Core>,
    state: State,
    visibility: Visibility,
    /// What it is of, or was when it was open last (perhaps at another start).
    release: Option<String>,
    checked: i64,
    /// The server has something for it, or did not say.
    may_open: bool,
    wanted: Option<String>,
    opening: Opening,
    live: Live,
    gets: Vec<Get>,
    /// Speculatively prefetched files waiting to be fed to `core` after `take_live()`.
    prefetched: Vec<(String, Option<Vec<u8>>)>,
    ids: u64,
    line: VecDeque<Question>,
    work: Option<Question>,
    /// A trip nobody waits for any more (its caller cancelled): what it needs is still loaded when there is nothing else to do, for the time without the server.
    left: Option<Vec<u8>>,
    /// When it had something to do last; whether it has rested since.
    busy: i64,
    is_rested: bool,
    is_quiet: bool,
    short: i64,
    broke: i64,
    /// A release that is no good here, and since when: not loaded again before `CHECK`.
    bad: Option<(String, i64)>,
    /// The timetable of this release was gone: the server was asked at once which one it has now.
    gone: Option<String>,
}

fn is_of_now(name: &str) -> bool {
    name.starts_with("live/") || name.starts_with("occupancy/")
}
/// Of a file: the app makes a path of it.
fn is_name(name: &str) -> bool {
    let is_part = |p: &str| {
        !p.is_empty() && !p.starts_with('.') && p.bytes().all(|b| b.is_ascii_alphanumeric() || b"_-.".contains(&b))
    };
    name.split('/').all(is_part)
}
fn is_release(name: &str) -> bool {
    name.len() == 16 && name.bytes().all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f'))
}
/// The same release header is stored with the cached timetable. Supports dual-published
/// `{"format":3,"release":"...","v4":{"format":4,"release":"..."}}` for zero-downtime cutover.
#[derive(serde::Deserialize)]
struct Release {
    format: u32,
    release: String,
    #[serde(default)]
    v4: Option<Box<Release>>,
}

fn read_release(json: &[u8], want_format: u32) -> Option<(u32, String)> {
    let r: Release = serde_json::from_slice(json).ok()?;
    if r.format == want_format {
        return Some((r.format, r.release));
    }
    if let Some(sub) = r.v4 {
        if sub.format == want_format {
            return Some((sub.format, sub.release));
        }
    }
    Some((r.format, r.release))
}

impl<S: Source> Session<S> {
    /// `noted`: what `Do::Note` said another time. `again`: in the place of another one that has just ended, whose files are there: it can be asked at once.
    pub fn new(source: S, rules: Rules, noted: Option<&[u8]>, again: bool, now: i64) -> Self {
        let header =
            noted.and_then(|b| read_release(b, rules.format)).filter(|(f, r)| *f == rules.format && is_release(r));
        let noted = header.map(|(_, r)| r);
        let is_there = again && noted.is_some();
        Session {
            source,
            now,
            out: VecDeque::new(),
            core: None,
            state: if is_there { State::Asleep } else { State::Closed },
            visibility: Visibility::Inactive,
            // (whether there is a newer one is found out a minute later)
            checked: if is_there { now - CHECK + HINT } else { NEVER },
            release: noted,
            may_open: true,
            wanted: None,
            opening: Opening::No,
            live: NO,
            gets: Vec::new(),
            prefetched: Vec::new(),
            ids: 0,
            line: VecDeque::new(),
            work: None,
            left: None,
            busy: now,
            is_rested: false,
            is_quiet: false,
            short: NEVER,
            broke: NEVER,
            bad: None,
            gone: None,
            rules,
        }
    }

    // ---- what happened

    /// The app is on the screen: it opens. In the background it is given up, with its memory.
    pub fn front(&mut self, on: bool, now: i64) {
        self.now = now;
        if !on {
            if self.visibility == Visibility::Foreground {
                // (one that was just opening is there for the held rides)
                let is_none = self.state == State::Closed && !self.is_at_it();
                self.visibility = if is_none { Visibility::Inactive } else { Visibility::Background };
            }
            return self.close();
        }
        let is_back = std::mem::replace(&mut self.visibility, Visibility::Foreground) != Visibility::Foreground;
        if is_back {
            (self.short, self.busy) = (NEVER, now);
        }
        // Why it could not be opened may be over by now, storage above all: what comes of this is said in any case.
        let was_off = is_back && !self.may_open;
        if was_off || now - self.checked > CHECK || self.release.is_none() && self.may_open {
            self.check();
        }
        // (the one of last time, until there is a newer one)
        if self.may_open && !was_off && self.state != State::Open {
            self.want(self.release.clone());
        }
    }

    /// It is being opened, or another one is.
    fn is_at_it(&self) -> bool {
        self.wanted.is_some() || !matches!(self.opening, Opening::No)
    }

    /// It is worth another try before long, where it is closed.
    pub fn may_open(&self) -> bool {
        self.may_open
    }

    /// It should be open but is not, for want of a connection perhaps. `online`: the device has one again.
    pub fn again(&mut self, online: bool, now: i64) {
        self.now = now;
        let pause = match (self.may_open, online) {
            (false, _) => CHECK,
            (true, false) => HINT,
            (true, true) => 0,
        };
        let is_at_it = self.is_at_it();
        if self.visibility == Visibility::Foreground
            && self.state == State::Closed
            && !is_at_it
            && now - self.checked > pause
        {
            self.check();
        }
    }

    /// Memory is short: it gives back what it can, and is closed until the app comes to the front again if that was not enough.
    pub fn memory_is_short(&mut self, now: i64) {
        self.now = now;
        if now - std::mem::replace(&mut self.short, now) < SHORT {
            // (while the phone is locked it is closed after each question anyway: held rides may ask again later)
            if self.visibility != Visibility::Background {
                self.visibility = Visibility::Inactive;
            }
            return self.close();
        }
        if self.core.is_none() {
            return;
        }
        self.nothing_ahead();
        self.left = None;
        if self.work.is_some() {
            self.answer_work(Said::None);
        }
        self.rest();
    }

    /// `id`: of the app, for `Do::Answer` and `cancel`.
    pub fn ask(&mut self, id: u64, method: &str, request: Vec<u8>, alone: bool, now: i64) {
        self.now = now;
        // While locked, wake only for held rides. Never open a new timetable or accept a planner request.
        if self.visibility == Visibility::Background {
            let is_short = self.now - self.short < SHORT;
            if method != REFRESH || !self.may_open || self.release.is_none() || is_short {
                return self.out.push_back(Do::Answer(id, Said::None));
            }
            if self.state == State::Closed {
                self.set(State::Asleep);
            }
        }
        if self.state == State::Closed {
            self.again(false, now);
            // (it waits for a timetable that is opening, also while it is found out which)
            if !alone || !(self.is_at_it() || self.is_checking()) {
                let said = if alone { self.not_open_said() } else { Said::None };
                return self.out.push_back(Do::Answer(id, said));
            }
        }
        if self.visibility != Visibility::Background {
            self.nothing_ahead();
            if now - self.checked > CHECK {
                self.check();
            }
        }
        if method != "Search" {
            self.want_live();
        }
        if method == TRIP && self.left.as_ref() == Some(&request) {
            self.left = None;
        }
        let bare = self.visibility == Visibility::Background;
        self.line.push_back(Question {
            id,
            method: method.into(),
            request,
            alone,
            shards: false,
            rough: false,
            // (the files of the lines cannot be read while the phone is locked, and nobody sees them then)
            bare,
            ahead: false,
            asked: now,
            since: now,
            rounds: 0,
            prefetched: false,
            files: Vec::new(),
        });
    }

    /// Loads and works out ahead what a trip from or to the places of a `PlanRequest` needs. A question stops it. `wakes`: also when it is asleep.
    pub fn prepare(&mut self, request: Vec<u8>, wakes: bool, now: i64) {
        self.now = now;
        if self.visibility == Visibility::Background
            || self.state == State::Closed
            || self.state == State::Asleep && !wakes
        {
            return;
        }
        self.nothing_ahead();
        self.want_live();
        self.line.push_back(Question::ahead(PREPARE, request, now));
    }

    /// Nobody waits for this answer any more: there is none. (What is on its way for it still comes, and is kept. Of a trip also the rest is loaded: `left`.)
    pub fn cancel(&mut self, id: u64, now: i64) {
        self.now = now;
        self.out.retain(|d| !matches!(d, Do::Answer(i, _) if *i == id));
        if let Some(n) = self.line.iter().position(|q| !q.ahead && q.id == id) {
            let q = self.line.remove(n).unwrap();
            self.leave(q.method, q.request);
        }
        if let Some(q) = self.work.as_mut().filter(|q| !q.ahead && q.id == id) {
            if q.method == TRIP && self.line.is_empty() {
                return (q.ahead, q.alone) = (true, true);
            }
            // (somebody else waits)
            let (method, request) = (std::mem::take(&mut q.method), std::mem::take(&mut q.request));
            self.drop_work();
            self.leave(method, request);
        }
    }
    fn leave(&mut self, method: String, request: Vec<u8>) {
        if method == TRIP {
            self.left = Some(request);
        }
    }

    pub fn room(&mut self, memory: bool, storage: bool) {
        if let Opening::Room(release, base) = std::mem::replace(&mut self.opening, Opening::No) {
            // (the one that is open goes before the next is opened, and it is asked again then)
            if !memory && self.core.is_none() {
                return self.not_open("too little memory is free", false);
            }
            self.opening = Opening::Now(release, base, storage);
        }
    }

    /// What came of a `Do::Get`. `status` 0: the server did not answer. `date`: its clock then (unix s, 0: not said). `came`: when it began to come,
    /// which may be a while before the engine had time to hear of it.
    #[allow(clippy::too_many_arguments)]
    pub fn got(&mut self, id: u64, status: u32, data: Vec<u8>, etag: &str, date: i64, came: i64, now: i64) {
        self.now = now;
        let Some(at) = self.gets.iter().position(|g| g.id == id) else { return };
        let what = self.gets.swap_remove(at).what;
        // (one that is not only to be kept is of use all the same)
        let status = match what {
            For::Base(_) | For::File(_) | For::Prefetch(..) if status == NOT_KEPT && !data.is_empty() => 200,
            _ => status,
        };
        match what {
            For::Release => self.got_release(status, &data),
            For::Live { had } => self.got_live(had, status, data, etag, date, came.min(now)),
            // (asked for once more while it was on its way: only the last one says that it failed)
            For::Base(release) if status != 200 && self.is_base_on_its_way(&release) => {}
            For::Base(release) => match &self.opening {
                Opening::Base(r) if *r == release => {
                    if status == 200 {
                        self.opening = Opening::Came(release, data);
                    } else if status == NOT_KEPT {
                        self.opening = Opening::No;
                        self.no_storage();
                    } else {
                        self.opening = Opening::No;
                        if self.wanted.is_none() && self.is_put_back(&release) {
                            return self.no_put_back();
                        }
                        // (not closed over the one of last time while there is a newer one)
                        if self.wanted.is_some() {
                        } else if status == 404 && self.gone.as_ref() != Some(&release) {
                            // A newer release has just taken its place: who asked waits for that.
                            self.gone = Some(release);
                            self.check();
                        } else {
                            self.not_open(&format!("the timetable did not come ({status})"), true);
                            if status == 404 {
                                self.hint();
                            }
                        }
                    }
                }
                _ => {}
            },
            For::File(path) | For::Kept(path) => {
                let is_ours = |name: &str| self.path(name) == path;
                let Some(n) =
                    self.work.as_ref().and_then(|q| q.files.iter().position(|f| f.1.is_none() && is_ours(&f.0)))
                else {
                    return;
                };
                let is_live = path.starts_with("live/");
                let file = match status {
                    200 => Some(data),
                    // (neither the learned times nor the forecasts are worth the answer)
                    _ if is_live => None,
                    _ => {
                        if status == 404 && !path.contains("/kinds/") && !path.contains("/suggest/") {
                            // Older releases lack the optional category layer.
                            self.hint();
                        }
                        self.log(&format!("{path} did not come ({status})"));
                        return self.misses(n);
                    }
                };
                self.work.as_mut().unwrap().files[n].1 = Some(file);
            }
            For::Prefetch(name, _) => {
                if status == 200 {
                    self.prefetched.push((name, Some(data)));
                } else if is_of_now(&name) {
                    self.prefetched.push((name, None));
                }
            }
        }
    }

    // ---- what is to be done

    pub fn next(&mut self, now: i64) -> Do {
        self.now = now;
        for id in self.gets.iter().filter(|g| g.till <= now).map(|g| g.id).collect::<Vec<_>>() {
            self.got(id, 0, Vec::new(), "", 0, now, now);
        }
        self.time_is_up();
        if self.out.is_empty() && self.work_on() {
            self.out.push_back(Do::More);
        }
        self.out.pop_front().unwrap_or_else(|| Do::Wait(self.wakes_at()))
    }

    /// At most one call of the engine. False: there is nothing to do now.
    fn work_on(&mut self) -> bool {
        if self.work.is_none() {
            if self.visibility == Visibility::Background && self.line.is_empty() && self.state != State::Closed {
                self.close();
                return true;
            }
            if self.state == State::Asleep && !(self.line.is_empty() && self.left.is_none()) && !self.is_at_it() {
                self.wanted = self.release.clone();
            }
            if self.open() || self.take_live() || self.drain_prefetched() {
                return true;
            }
            if self.core.is_some() && self.begin() {
                return true;
            }
            if self.core.is_some() && self.work.is_none() && self.line.is_empty() {
                if let Some(request) = self.left.take() {
                    self.line.push_back(Question::ahead(TRIP, request, self.now));
                    return true;
                }
            }
        }
        if self.work.is_some() {
            if self.drain_prefetched() {
                return true;
            }
            let wait_prefetch = self.work.as_ref().is_some_and(|q| {
                q.rounds == 0 && q.prefetched && self.now < q.waits_till() && self.has_prefetch_in_flight()
            });
            if wait_prefetch {
                return false;
            }
            if self.out.is_empty() && !self.fetch() {
                self.round();
                return true;
            }
            return false;
        }
        if self.core.is_none() || !self.line.is_empty() {
            return false;
        }
        if !self.is_rested && self.now - self.busy >= REST {
            self.rest();
            return true;
        }
        if !self.is_quiet && self.now - self.busy >= SLEEP && matches!(self.opening, Opening::No) {
            self.is_quiet = true;
            if self.rules.sleeps {
                (self.core, self.live) = (None, NO);
                self.set(State::Asleep);
            } else {
                self.out.push_back(Do::Quiet);
            }
            return true;
        }
        false
    }

    fn wakes_at(&self) -> Option<i64> {
        let files = self.gets.iter().map(|g| g.till);
        let alone = self.line.iter().filter(|q| q.alone).map(|q| q.is_patient_till()).filter(|&t| t > self.now);
        let later = self.line.iter().filter(|q| self.is_not_ready(q)).map(|q| q.waits_till());
        let is_idle = self.core.is_some() && self.work.is_none() && self.line.is_empty();
        let pause = match (self.is_rested, self.is_quiet) {
            _ if !is_idle => None,
            (false, _) => Some(self.busy + REST),
            // (it stays while the next one is on its way)
            (true, false) if matches!(self.opening, Opening::No) => Some(self.busy + SLEEP),
            _ => None,
        };
        files.chain(alone).chain(later).chain(pause).min()
    }

    // ---- open and closed

    fn set(&mut self, state: State) {
        if std::mem::replace(&mut self.state, state) != state || state == State::Closed {
            self.out.push_back(Do::State(state));
        }
    }
    fn log(&mut self, what: &str) {
        self.out.push_back(Do::Log(what.into()));
    }

    fn close(&mut self) {
        self.answer_all(true);
        (self.core, self.live, self.wanted, self.opening, self.left) = (None, NO, None, Opening::No, None);
        self.prefetched.clear();
        // (files still come, to be kept)
        self.gets.retain(|g| matches!(g.what, For::File(_) | For::Base(_)));
        self.set(State::Closed);
    }
    /// (another release may still be wanted) `may`: it may well be before long.
    fn not_open(&mut self, why: &str, may: bool) {
        self.log(&format!("Not open: {why}"));
        if self.core.is_none() {
            self.answer_all(may);
            self.set(State::Closed);
        }
    }
    /// What a question hears where it is closed: that may pass, or not.
    fn not_open_said(&self) -> Said {
        if self.may_open && self.now - self.short >= SHORT {
            Said::Later
        } else {
            Said::None
        }
    }
    fn answer_all(&mut self, may: bool) {
        let said = if may { self.not_open_said() } else { Said::None };
        if self.work.is_some() {
            self.answer_work(said.clone());
        }
        for q in std::mem::take(&mut self.line).into_iter().filter(|q| !q.ahead) {
            self.out.push_back(Do::Answer(q.id, said.clone()));
        }
    }
    /// It waits for the timetable.
    fn is_not_ready(&self, q: &Question) -> bool {
        !q.ahead && self.core.is_none()
    }
    fn time_is_up(&mut self) {
        while let Some(n) = self.line.iter().position(|q| self.is_not_ready(q) && q.waits_till() <= self.now) {
            let q = self.line.remove(n).unwrap();
            self.out.push_back(Do::Answer(q.id, Said::Later));
        }
    }

    /// It is not to be relied on any more, nor is what it unpacked: a new one, unless that happens again and again.
    fn is_broken(&mut self) {
        self.log("It broke");
        let release = self.release.clone();
        self.core = None;
        let is_again = self.now - std::mem::replace(&mut self.broke, self.now) < BREAKS;
        if is_again && release.is_some() {
            (self.may_open, self.checked) = (false, self.now);
            self.bad = release.clone().map(|r| (r, self.now));
        }
        self.close();
        let Some(release) = release else { return };
        self.source.forget(&release);
        if is_again {
            // (left alone for a while)
        } else if self.visibility == Visibility::Foreground {
            self.wanted = Some(release);
        }
    }

    fn get(&mut self, what: For, path: String, etag: String, pause: i64, within: i64) {
        self.ids += 1;
        // (the server may not have the one of last time any more: what is here has to do)
        let kept_only = match &what {
            For::Base(release) => self.is_put_back(release),
            what => matches!(what, For::Kept(_)),
        };
        self.gets.push(Get { id: self.ids, what, till: self.now + within });
        self.out.push_back(Do::Get { id: self.ids, path, etag, pause, kept_only });
    }
    fn is_checking(&self) -> bool {
        self.gets.iter().any(|g| g.what == For::Release)
    }
    fn check(&mut self) {
        if !self.is_checking() {
            (self.checked, self.may_open) = (self.now, true);
            self.get(For::Release, "client/release.json".into(), String::new(), CHECK_PAUSE, CHECK_PAUSE + 1000);
        }
    }
    /// Perhaps the server has another release by now.
    fn hint(&mut self) {
        if self.now - self.checked > HINT {
            self.check();
        }
    }
    fn got_release(&mut self, status: u32, data: &[u8]) {
        if self.visibility != Visibility::Foreground {
            return;
        }
        // (what is no release is the page of a network that wants a sign-in)
        let next = match (status, read_release(data, self.rules.format)) {
            (200, Some((f, r))) => (f, r),
            (404, _) => (0, String::new()),
            _ => {
                if self.state == State::Closed {
                    match self.release.clone() {
                        Some(r) if self.is_bad(&r) => self.is_off("the timetable is no good"),
                        Some(r) => self.want(Some(r)),
                        None => self.not_open("the server does not answer", true),
                    }
                }
                return;
            }
        };
        if next.0 != self.rules.format || !is_release(&next.1) {
            self.may_open = false;
            self.log(&format!("Not open: the server has files of format {} (0: none)", next.0));
            return self.close();
        }
        if self.is_bad(&next.1) {
            // (the one of before is open, or sleeps)
            if self.state == State::Closed {
                self.put_back();
            }
            return;
        }
        if self.state == State::Closed || self.release.as_ref() != Some(&next.1) {
            if matches!(&self.opening, Opening::Check(r, _) if *r != next.1) {
                self.opening = Opening::No;
            }
            self.want(Some(next.1));
        }
    }
    fn is_bad(&self, release: &str) -> bool {
        self.bad.as_ref().is_some_and(|(r, at)| r == release && self.now - at < CHECK)
    }
    /// The one of before, in the place of a newer one that is no good.
    fn is_put_back(&self, release: &str) -> bool {
        self.release.as_deref() == Some(release)
            && self.bad.as_ref().is_some_and(|(r, _)| r != release && self.is_bad(r))
    }
    /// The newest release is no good: the one of before goes on for so long, where it is still here.
    fn put_back(&mut self) {
        match self.release.clone() {
            Some(r) if self.is_put_back(&r) => {
                (self.may_open, self.checked) = (true, self.now);
                self.log("The newest timetable is no good: the one of before is opened again");
                self.want(Some(r));
            }
            _ => self.is_off("the timetable is no good"),
        }
    }
    /// Nor is that one: it is not looked for again.
    fn no_put_back(&mut self) {
        (self.core, self.release) = (None, None);
        self.is_off("the timetable is no good, nor is there another one");
    }
    /// It cannot be opened for a while, or not with what there is.
    fn is_off(&mut self, why: &str) {
        (self.may_open, self.checked) = (self.core.is_some(), self.now);
        self.not_open(why, false);
    }
    fn no_storage(&mut self) {
        self.is_off("too little storage is free");
    }
    fn want(&mut self, release: Option<String>) {
        let on_its_way = match &self.opening {
            Opening::No => None,
            Opening::Room(r, _)
            | Opening::Check(r, _)
            | Opening::Base(r)
            | Opening::Came(r, _)
            | Opening::Now(r, ..) => Some(r),
        };
        if release.as_ref() != on_its_way {
            self.wanted = release;
        }
    }

    /// One step on the way to an engine. The old one answers until the new timetable is here; there are never two in memory.
    fn open(&mut self) -> bool {
        if matches!(self.opening, Opening::No) {
            let is_there = self.core.is_some();
            let Some(release) = self.wanted.take().filter(|r| !is_there || self.release.as_ref() != Some(r)) else {
                return false;
            };
            // (what it unpacked another time is enough, unless one is open: that stays until the file is here)
            self.opening = Opening::Room(release, None);
            self.out.push_back(Do::Room);
            return true;
        }
        let (release, base, storage) = match std::mem::replace(&mut self.opening, Opening::No) {
            Opening::Now(release, base, storage) => (release, base, storage),
            Opening::Check(release, storage) if !self.is_checking() => (release, None, storage),
            Opening::Came(release, base) => {
                (self.core, self.live) = (None, NO);
                self.prefetched.clear();
                self.gets.retain(|g| !matches!(g.what, For::Prefetch(..)));
                // (it may have become less while the file came)
                self.opening = Opening::Room(release, Some(base));
                self.out.push_back(Do::Room);
                return true;
            }
            other => {
                self.opening = other;
                return false;
            }
        };
        if self.core.is_none() && (base.is_none() || storage) {
            match self.source.open(&release, base.as_deref()) {
                Ok(Some(core)) if core.is_over() && self.is_put_back(&release) => {
                    drop(core);
                    self.no_put_back();
                    return true;
                }
                Ok(Some(core)) => {
                    self.core = Some(core);
                    self.is_open(release);
                    return true;
                }
                _ if base.is_some() => {
                    // (not tried again soon: it is 14 MB each time)
                    self.source.forget(&release);
                    self.out.push_back(Do::Drop(format!("client/{release}/base.bin")));
                    if self.is_put_back(&release) {
                        self.no_put_back();
                    } else {
                        self.bad = Some((release, self.now));
                        self.put_back();
                    }
                    return true;
                }
                _ if self.visibility == Visibility::Background => {
                    // The kept timetable is gone. A locked phone does not load another one.
                    if let Some(q) = self.line.pop_front().filter(|q| !q.ahead) {
                        self.out.push_back(Do::Answer(q.id, Said::None));
                    }
                    return true;
                }
                _ => self.source.forget(&release),
            }
        }
        if !storage {
            self.no_storage();
            return true;
        }
        // (not 14 MB of a release that is over)
        if self.is_checking() {
            self.opening = Opening::Check(release, storage);
            return true;
        }
        self.opening = Opening::Base(release.clone());
        // (it may still be on its way since the app was in front last: that is not fetched twice, and the app hears that it is being loaded)
        let path = format!("client/{release}/base.bin");
        self.get(For::Base(release), path, String::new(), FILE_PAUSE, LARGE);
        true
    }
    fn is_base_on_its_way(&self, release: &str) -> bool {
        self.gets.iter().any(|g| matches!(&g.what, For::Base(r) if r == release))
    }
    fn is_open(&mut self, release: String) {
        (self.busy, self.is_rested, self.is_quiet) = (self.now, false, false);
        if self.state == State::Closed || self.release.as_ref() != Some(&release) {
            self.note(&release);
            self.out.push_back(Do::Tidy(release.clone()));
        }
        self.release = Some(release);
        let now = self.now;
        self.line.iter_mut().for_each(|q| q.since = now);
        // (also in place of another one: what was got ready is gone)
        self.state = State::Open;
        self.out.push_back(Do::State(State::Open));
    }

    fn note(&mut self, release: &str) {
        let format = self.rules.format;
        self.out.push_back(Do::Note(format!("{{\"format\":{format},\"release\":\"{release}\"}}")));
    }

    fn rest(&mut self) {
        self.is_rested = true;
        if let Some(Err(Fault::Broken)) = self.core.as_mut().map(|c| c.rest()) {
            self.is_broken();
        }
    }

    // ---- live data

    fn is_live_on_its_way(&self) -> bool {
        self.live.next.is_some() || self.gets.iter().any(|g| matches!(g.what, For::Live { .. }))
    }
    fn is_live_fresh(&self) -> bool {
        self.live.there && self.now - self.live.came < LIVE_OLD
    }
    /// Asked for where it is needed, and old enough.
    fn want_live(&mut self) {
        let (age, since) = (self.now - self.live.came, self.now - self.live.failed);
        let is_due =
            if self.live.there { age >= LIVE_OLD || age >= LIVE && since >= NO_LIVE } else { since >= NO_LIVE };
        if is_due && !self.is_live_on_its_way() {
            self.get_live();
        }
    }
    fn get_live(&mut self) {
        let what = For::Live { had: self.live.there };
        let path = if self.rules.format >= 4 { "live/v4/now" } else { "live/now" };
        self.get(what, path.into(), self.live.etag.clone(), LIVE_PAUSE, LIVE_PAUSE + 1000);
    }
    fn got_live(&mut self, had: bool, status: u32, data: Vec<u8>, etag: &str, date: i64, came: i64) {
        match status {
            200 => (self.live.next, self.live.none) = (Some(Some(News { data, date, etag: etag.into(), came })), false),
            304 if had && self.live.there => self.live.came = came,
            // (what it had then it has no more)
            304 if had => self.get_live(),
            // (one request that failed does not take away what is not old yet)
            0 | 429 | 500.. if self.is_live_fresh() => self.live.failed = self.now,
            0 | 429 | 500.. => self.no_live(),
            _ => {
                self.live.none = true;
                self.no_live();
                self.hint();
            }
        }
    }
    /// From here on the timetable alone, but for the question it is at.
    fn no_live(&mut self) {
        self.live.failed = self.now;
        if self.live.there {
            self.live.next = Some(None);
        }
    }
    /// The engine gets what came.
    fn take_live(&mut self) -> bool {
        let Some(core) = &mut self.core else { return false };
        let Some(news) = self.live.next.take() else { return false };
        // (what still comes for a question that was called off is of those before)
        self.gets.retain(|g| !matches!(&g.what, For::File(path) if path.starts_with("live/")));
        let Some(News { data, date, etag, came }) = news else {
            self.live = Live { failed: self.live.failed, none: self.live.none, ..NO };
            if let Err(Fault::Broken) = core.live(None, None) {
                self.is_broken();
            }
            return true;
        };
        // The server's clock now: what it said when it answered, and the time since then.
        let clock = (date > 0).then(|| date + (self.now - came) / 1000);
        match core.live(Some(&data), clock) {
            Ok(()) => (self.live.came, self.live.etag, self.live.there) = (came, etag, true),
            Err(Fault::Broken) => self.is_broken(),
            Err(Fault::Failed(why)) => {
                self.log(&format!("Live data: {why}"));
                self.live.none = true;
                self.no_live();
                self.hint();
            }
        }
        true
    }

    fn start_prefetch(&mut self, request: &[u8], lines: bool) {
        let Some(core) = &mut self.core else { return };
        let want_occ = !self.live.none;
        let names = core.prefetch(TRIP, request, lines, want_occ);
        let mut issued = 0usize;
        for name in names {
            if issued >= FILES_AT_ONCE {
                break;
            }
            if !is_name(&name) {
                continue;
            }
            let path = self.path(&name);
            let in_flight = self
                .gets
                .iter()
                .any(|g| matches!(&g.what, For::File(p) | For::Kept(p) | For::Prefetch(_, p) if p == &path));
            if in_flight {
                continue;
            }
            self.get(For::Prefetch(name, path.clone()), path, String::new(), FILE_PAUSE, FILE);
            issued += 1;
        }
    }

    fn has_prefetch_in_flight(&self) -> bool {
        self.gets.iter().any(|g| matches!(g.what, For::Prefetch(..)))
    }

    fn drain_prefetched(&mut self) -> bool {
        if self.core.is_none() || self.prefetched.is_empty() {
            return false;
        }
        let live_pending = self.is_live_on_its_way();
        let mut deferred = Vec::new();
        let mut did = false;
        for (name, data) in std::mem::take(&mut self.prefetched) {
            if is_of_now(&name) {
                if live_pending {
                    deferred.push((name, data));
                    continue;
                }
                if !self.live.there {
                    continue;
                }
            }
            let Some(core) = &mut self.core else {
                self.prefetched.clear();
                return did;
            };
            did = true;
            match core.add(&name, data.as_deref()) {
                Ok(()) => {}
                Err(Fault::Broken) => {
                    self.prefetched.clear();
                    self.is_broken();
                    return true;
                }
                Err(Fault::Failed(_)) => {
                    if !is_of_now(&name) {
                        self.out.push_back(Do::Drop(self.path(&name)));
                    }
                }
            }
        }
        self.prefetched = deferred;
        did
    }

    // ---- questions

    /// The first one that need not wait for live data. True: the engine had something else to do before.
    fn begin(&mut self) -> bool {
        let mut n = 0;
        while n < self.line.len() {
            if self.line[n].method == TRIP
                && !self.line[n].prefetched
                && !self.line[n].ahead
                && self.visibility != Visibility::Background
                && self.core.is_some()
            {
                let req = self.line[n].request.clone();
                let lines = !self.line[n].bare;
                self.line[n].prefetched = true;
                self.start_prefetch(&req, lines);
            }
            // Place indexes are fixed for a release. A delayed vehicle feed
            // must not delay a local category or name lookup.
            if self.line[n].method != "Search" && !self.is_live_fresh() {
                self.want_live();
                let q = &self.line[n];
                if self.is_live_on_its_way() && !(q.alone && self.now >= q.is_patient_till()) {
                    n += 1;
                    continue;
                }
                if !q.alone || kante_rules::transport::requires_live(&q.method) {
                    let q = self.line.remove(n).unwrap();
                    self.out.push_back(Do::Answer(q.id, Said::None));
                    self.leave(q.method, q.request);
                    self.has_worked();
                    continue;
                }
                if self.live.there {
                    // (too old for an answer that says it is live)
                    self.live.next = Some(None);
                    return self.take_live();
                }
            }
            self.work = self.line.remove(n);
            return false;
        }
        false
    }

    fn path(&self, name: &str) -> String {
        match name {
            _ if name.starts_with("live/") => name.into(),
            _ if is_of_now(name) => {
                if self.rules.format >= 4 {
                    format!("live/v4/{name}")
                } else {
                    format!("live/{name}")
                }
            }
            _ => format!("client/{}/{name}.bin", self.release.as_deref().unwrap_or_default()),
        }
    }
    /// Asks for the files that the question still waits for. False: they are all here.
    fn fetch(&mut self) -> bool {
        let Some(q) = &self.work else { return false };
        let is_locked = self.visibility == Visibility::Background;
        let missing: Vec<_> = q.files.iter().filter(|f| f.1.is_none()).map(|f| self.path(&f.0)).collect();
        // (what is still on its way for others does not count)
        for path in missing.iter().take(FILES_AT_ONCE) {
            let what =
                if is_locked && path != "live/profiles" { For::Kept(path.clone()) } else { For::File(path.clone()) };
            if self.gets.iter().any(|g| g.what == what) {
                continue;
            }
            self.get(what, path.clone(), String::new(), FILE_PAUSE, FILE);
        }
        !missing.is_empty()
    }

    /// The question it is at misses its `n`th file.
    fn misses(&mut self, n: usize) {
        let Some(q) = &mut self.work else { return };
        if q.files[n].0.starts_with(LINES) {
            q.files.remove(n);
            q.bare = true;
        } else if !self.goes_without() {
            self.answer_work(Said::None);
        }
    }

    /// The map that a trip takes cannot be had: it is asked for without.
    fn goes_without(&mut self) -> bool {
        let Some(q) = self.work.as_mut() else { return false };
        // The optional exact page is the first stage of the same local
        // search. A missing page must not lose the original text query.
        if q.method == "Search" && !q.shards && q.alone {
            q.shards = true;
            q.files.clear();
            return true;
        }
        if q.rough || !q.alone || q.ahead || q.method != TRIP {
            return false;
        }
        (q.rough, q.files) = (true, Vec::new());
        true
    }

    /// The files that came go to the engine, and it is asked again.
    fn round(&mut self) {
        let Some(q) = &mut self.work else { return };
        let files = std::mem::take(&mut q.files);
        for (name, file) in files {
            let Some(core) = &mut self.core else { return };
            match core.add(&name, file.flatten().as_deref()) {
                Ok(()) => {}
                Err(Fault::Broken) => return self.is_broken(),
                Err(Fault::Failed(_)) => {
                    self.log(&format!("{name} is no good"));
                    if !is_of_now(&name) {
                        self.out.push_back(Do::Drop(self.path(&name)));
                    }
                    if name.starts_with(LINES) {
                        self.work.as_mut().unwrap().bare = true;
                        continue;
                    }
                    if self.goes_without() {
                        return;
                    }
                    return self.answer_work(Said::None);
                }
            }
        }
        let (Some(core), Some(q)) = (&mut self.core, &mut self.work) else { return };
        let live = self.live.there;
        let late = !live && !self.live.none;
        let suggest = q.method == "Search" && !q.shards;
        let method = match q.method.as_str() {
            // Try an exact packed result before consulting local text shards.
            _ if suggest => crate::suggest::METHOD,
            m => m,
        };
        let answer = if q.rough { core.estimate(&q.request, !q.bare) } else { core.ask(method, &q.request, !q.bare) };
        let said = match answer {
            Ok(Answer::Done(data)) => Said::Done { data, live, late },
            Ok(Answer::Refused(s)) => Said::Refused { code: s.code, message: s.message },
            Ok(Answer::Wants(names)) if names.iter().any(|n| n == kante_search::near::OUTSIDE_COVERAGE) => {
                if self.goes_without() {
                    return;
                }
                Said::None
            }
            Ok(Answer::Wants(names)) if q.rounds < ROUNDS && names.iter().all(|n| is_name(n)) => {
                q.rounds += 1;
                // (of what changes with the day there is nothing without live data)
                q.files = names
                    .into_iter()
                    .map(|n| (!live && is_of_now(&n), n))
                    .map(|(no, n)| (n, no.then_some(None)))
                    .collect();
                return;
            }
            Ok(Answer::Wants(_)) | Err(Fault::Failed(_)) => {
                self.log("It failed");
                Said::None
            }
            Err(Fault::Broken) => return self.is_broken(),
        };
        self.answer_work(said);
    }

    fn has_worked(&mut self) {
        (self.busy, self.is_rested, self.is_quiet) = (self.now, false, false);
    }
    fn answer_work(&mut self, said: Said) {
        let Some(q) = self.work.take() else { return };
        if !matches!(said, Said::Done { .. } | Said::Refused { .. }) {
            if let Some(core) = &mut self.core {
                core.give_up();
            }
        }
        self.has_worked();
        if !q.ahead {
            self.out.push_back(Do::Answer(q.id, said));
        }
    }
    fn drop_work(&mut self) {
        self.work.as_mut().unwrap().ahead = true;
        self.answer_work(Said::None);
    }
    /// Somebody asks: what is got ready stops. (A trip that was left goes on after it, with the files it has by now.)
    fn nothing_ahead(&mut self) {
        if let Some(n) = self.line.iter().position(|q| q.ahead) {
            let q = self.line.remove(n).unwrap();
            self.leave(q.method, q.request);
        }
        if let Some(q) = self.work.as_ref().filter(|q| q.ahead) {
            self.leave(q.method.clone(), q.request.clone());
            self.drop_work();
        }
    }
}

#[cfg(test)]
#[path = "session_tests.rs"]
mod tests;
