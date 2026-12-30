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
/// The longest pause in a file, which the app looks after; how long all of a piece is waited for that a question needs. What everybody loads may take as long
/// as it goes on coming, on a slow connection too: that limit is only for an app that never says what came of it.
const FILE_PAUSE: i64 = 20_000;
const FILE: i64 = 30_000;
const LARGE: i64 = 60 * 60_000;
/// The app's word for a file that came and could not be written.
const NOT_KEPT: u32 = 507;
const FILES_AT_ONCE: usize = 24;
/// The footpaths for few stairs and none, and the lines that the vehicles run on, are few files, which are loaded all or not at all (`Session::whole_set`): so
/// many at a time, after a failure not again before (where there is no room for them, not before `CHECK` or until the app comes to the front again), and no more
/// often than this from the start.
const LINES: &str = "shapes/";
const PATHS: &str = "footpaths/";
const SET_AT_ONCE: usize = 4;
const NO_SET: i64 = 15_000;
const SET_AT_MOST: usize = 2;
/// A question that only takes what is kept waits so long for the timetable, or for a file of the set: a trip, and any other.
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
const REFRESH: &str = "CachedRefresh";
/// The same while the phone is locked, when the files that tell where one was cannot be read: without the lines, which nobody sees then.
pub(super) const UNSEEN: &str = "UnseenRefresh";
/// A `CachedPlan` without the lines, which are not there yet.
pub(super) const BARE: &str = "BarePlan";
const NEVER: i64 = i64::MIN / 2;

// A fix, a saved place or the first search result can select a revealing piece of the map.
pub(super) fn cached_method(method: &str) -> Option<&str> {
    match method {
        BARE => Some(TRIP),
        UNSEEN => Some("Refresh"),
        PREPARE => Some(PREPARE),
        _ => kante_rules::transport::session_method(method),
    }
}

pub enum Fault {
    Failed(String),
    /// It is not to be used any more.
    Broken,
}

/// The engine, and in the tests one that is made up.
pub trait Core {
    fn ask(&mut self, method: &str, request: &[u8]) -> Result<Answer, Fault>;
    /// A `Plan` without the map: of a trip known by its rides.
    fn ask_roughly(&mut self, request: &[u8]) -> Result<Option<Vec<u8>>, Fault>;
    /// Any `Plan` without the map, its walks guessed. `lines`: it may want those the vehicles run on.
    fn estimate(&mut self, request: &[u8], lines: bool) -> Result<Answer, Fault>;
    fn add(&mut self, name: &str, data: Option<&[u8]>) -> Result<(), Fault>;
    fn live(&mut self, data: Option<&[u8]>, now_s: Option<i64>) -> Result<(), Fault>;
    fn give_up(&mut self);
    fn rest(&mut self) -> Result<(), Fault>;
    /// The files that are loaded all or not at all, in this order: `footpaths/…`, then `shapes/0` and so on.
    fn set(&self) -> Vec<String>;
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
    /// To a question that only takes what is kept: not ready yet. The timetable or a file that everybody loads is still to come, so it is worth asking again.
    Later,
    /// The same, and all that is missing are the footpaths for few stairs and none: they are being loaded.
    PathsLater,
    /// They are missing, and are not being loaded now: that failed, or there is no room for them. `Do::Paths` says when they are there.
    PathsHeld,
}

#[derive(Debug, PartialEq, Clone, Copy)]
pub enum State {
    Closed,
    Open,
    /// Nobody asked for a while: it has no memory, and opens with the next question.
    Asleep,
}

/// The footpaths for few stairs and none: without them there is no trip for who asks for that.
#[derive(Debug, PartialEq, Clone, Copy)]
pub enum Paths {
    Held,
    Loading,
    There,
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
    /// Each time that this changes while it is open. (With `There` a trip is worth asking for again.)
    Paths(Paths),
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
    /// The lines are not there yet: it goes without.
    bare: bool,
    /// The file of the set that it waits for.
    awaits: Option<usize>,
    /// It has looked for one twice: that may have come just as it looked.
    again: bool,
    /// Nobody waits for it: something is got ready.
    ahead: bool,
    asked: i64,
    /// When there was an engine for it.
    since: i64,
    rounds: usize,
    /// The files it waits for; what came of each.
    files: Vec<(String, Option<Option<Vec<u8>>>)>,
}

impl Question {
    fn is_cached(&self) -> bool {
        cached_method(&self.method).is_some()
    }
    /// When it no longer waits for what is not ready yet.
    fn waits_till(&self) -> i64 {
        self.asked + if cached_method(&self.method) == Some(TRIP) { TRIP_WAITS } else { WAITS }
    }
    /// When it no longer waits for live data.
    fn is_patient_till(&self) -> i64 {
        let is_about_delays = matches!(self.method.as_str(), REFRESH | "CachedDepartures" | "CachedGetTrip");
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
            awaits: None,
            again: false,
            ahead: true,
            asked,
            since: asked,
            rounds: 0,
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
    Kept(String),
    /// One file of a release's set: only to be kept.
    Set(String, usize),
}
struct Get {
    id: u64,
    what: For,
    till: i64,
}

/// The set of a release, and which of its files is the next to be asked for.
struct Set {
    release: String,
    names: Vec<String>,
    next: usize,
    /// How often it began with the first one. (0: another start had them all.)
    times: usize,
    /// Not after a failure, until a next question; when that was.
    goes: bool,
    failed: i64,
    pause: i64,
    /// Which of the footpaths, its first files, are here.
    paths: Vec<bool>,
}
impl Set {
    fn is_full(&self, now: i64) -> bool {
        self.pause == CHECK && now - self.failed < CHECK
    }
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
    ids: u64,
    line: VecDeque<Question>,
    work: Option<Question>,
    /// A trip nobody waits for any more (its caller cancelled): what it needs is still loaded when there is nothing else to do, for the time without the server.
    left: Option<Vec<u8>>,
    set: Option<Set>,
    paths: Option<Paths>,
    /// Of this release all of the set was loaded.
    whole: Option<String>,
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
/// Noted where all of the set was loaded.
const WHOLE: &str = "\"set\":true";
/// The same release header is stored with the cached timetable.
#[derive(serde::Deserialize)]
struct Release {
    format: u32,
    release: String,
    #[serde(default)]
    set: bool,
}

fn read_release(json: &[u8]) -> Option<Release> {
    serde_json::from_slice(json).ok()
}

impl<S: Source> Session<S> {
    /// `noted`: what `Do::Note` said another time. `again`: in the place of another one that has just ended, whose files are there: it can be asked at once.
    pub fn new(source: S, rules: Rules, noted: Option<&[u8]>, again: bool, now: i64) -> Self {
        let header = noted.and_then(read_release).filter(|r| r.format == rules.format && is_release(&r.release));
        let is_whole = header.as_ref().is_some_and(|r| r.set);
        let noted = header.map(|r| r.release);
        let is_there = again && noted.is_some();
        let whole = noted.clone().filter(|_| is_whole);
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
            ids: 0,
            line: VecDeque::new(),
            work: None,
            left: None,
            set: None,
            paths: None,
            whole,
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
            if let Some(s) = self.set.as_mut().filter(|s| s.pause == CHECK) {
                s.failed = NEVER;
            }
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
        if online {
            if let Some(s) = self.set.as_mut().filter(|s| s.pause == NO_SET) {
                s.failed = NEVER;
            }
            if self.core.is_some() {
                self.go_on_with_set();
            }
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
        let cached = cached_method(method).is_some();
        // A private question can wake a kept timetable, or wait for one that is opening or of which the server is just being asked.
        if cached {
            if self.state == State::Closed && !self.is_at_it() && !self.is_checking() {
                let said = self.not_open_said();
                return self.out.push_back(Do::Answer(id, said));
            }
            self.go_on_with_set();
            if self.core.is_some() {
                self.want_live();
            }
        } else if self.state == State::Closed {
            self.again(false, now);
            if !alone || !(self.is_at_it() || self.is_checking()) {
                return self.out.push_back(Do::Answer(id, Said::None));
            }
        } else {
            self.nothing_ahead();
            if now - self.checked > CHECK {
                self.check();
            }
            if method != "Search" {
                self.want_live();
            }
            if method == TRIP && self.left.as_ref() == Some(&request) {
                self.left = None;
            }
        }
        self.line.push_back(Question {
            id,
            method: method.into(),
            request,
            alone: alone || cached,
            shards: false,
            rough: false,
            bare: false,
            awaits: None,
            again: false,
            ahead: false,
            asked: now,
            since: now,
            rounds: 0,
            files: Vec::new(),
        });
    }

    /// Prepare a possible trip using only local data. `wakes` allows reopening a timetable still on the device.
    pub fn prepare(&mut self, request: Vec<u8>, wakes: bool, now: i64) {
        self.now = now;
        if self.visibility == Visibility::Background
            || self.state == State::Closed
            || self.state == State::Asleep && !wakes
        {
            return;
        }
        self.nothing_ahead();
        self.line.push_back(Question::ahead(PREPARE, request, now));
    }

    fn current_method(&self) -> Option<&str> {
        self.work.as_ref().or(self.line.front()).map(|q| q.method.as_str())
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
            For::Base(_) | For::File(_) if status == NOT_KEPT && !data.is_empty() => 200,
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
            For::Set(release, n) => self.got_of_set(release, n, status),
            For::Kept(_) if self.current_method().and_then(cached_method).is_none() => (),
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
                    404 if is_live => None,
                    // (the learned times are not worth the walks)
                    _ if is_live && self.work.as_ref().is_some_and(|q| q.is_cached()) => None,
                    _ => {
                        if is_live {
                            // (whether there is any live data still is found out before the next question)
                            self.live.came = NEVER;
                        } else if status == 404 && !path.contains("/kinds/") && !path.contains("/suggest/") {
                            // Older releases lack the optional category layer.
                            self.hint();
                        }
                        self.log(&format!("A file did not come ({status})"));
                        return self.misses(n);
                    }
                };
                self.work.as_mut().unwrap().files[n].1 = Some(file);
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
        if self.out.is_empty() {
            self.next_of_set();
        }
        self.tell_paths();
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
            if self.open() || self.take_live() {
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
        let again = self.set.as_ref().filter(|s| !s.goes && self.line.iter().any(|q| q.awaits.is_some()));
        let again = again.map(|s| s.failed + s.pause).filter(|&t| t > self.now);
        let is_idle = self.core.is_some() && self.work.is_none() && self.line.is_empty();
        let pause = match (self.is_rested, self.is_quiet) {
            _ if !is_idle => None,
            (false, _) => Some(self.busy + REST),
            // (it stays while the next one is on its way)
            (true, false) if matches!(self.opening, Opening::No) => Some(self.busy + SLEEP),
            _ => None,
        };
        files.chain(alone).chain(later).chain(again).chain(pause).min()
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
        self.paths = None;
        (self.core, self.live, self.wanted, self.opening, self.left) = (None, NO, None, Opening::No, None);
        // (the set goes on with the next question, or when it is open again)
        if let Some(s) = &mut self.set {
            let first = self.gets.iter().filter_map(|g| match &g.what {
                For::Set(release, n) if *release == s.release => Some(*n),
                _ => None,
            });
            (s.next, s.goes) = (first.min().unwrap_or(s.next).min(s.next), false);
        }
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
    /// What a question that only takes what is kept hears where it is closed: that may pass, or not.
    fn not_open_said(&self) -> Said {
        if self.may_open && self.now - self.short >= SHORT {
            Said::Later
        } else {
            Said::None
        }
    }
    fn answer_all(&mut self, may: bool) {
        let cached = if may { self.not_open_said() } else { Said::None };
        let said = |q: &Question| if q.is_cached() { cached.clone() } else { Said::None };
        if let Some(said) = self.work.as_ref().map(said) {
            self.answer_work(said);
        }
        for q in std::mem::take(&mut self.line).into_iter().filter(|q| !q.ahead) {
            self.out.push_back(Do::Answer(q.id, said(&q)));
        }
    }
    /// It waits for the timetable, or for a file that everybody loads.
    fn is_not_ready(&self, q: &Question) -> bool {
        q.is_cached() && !q.ahead && (self.core.is_none() || q.awaits.is_some())
    }
    fn time_is_up(&mut self) {
        while let Some(n) = self.line.iter().position(|q| self.is_not_ready(q) && q.waits_till() <= self.now) {
            let q = self.line.remove(n).unwrap();
            let said = if q.awaits.is_some() { self.paths_said() } else { Said::Later };
            self.out.push_back(Do::Answer(q.id, said));
        }
    }

    /// It is not to be relied on any more, nor is what it unpacked: a new one, unless that happens again and again.
    fn is_broken(&mut self) {
        let cached = self.current_method().and_then(cached_method).is_some();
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
        } else if !cached {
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
        let next = match (status, read_release(data)) {
            (200, Some(r)) => (r.format, r.release),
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
                _ if self.state == State::Asleep && self.current_method().and_then(cached_method).is_some() => {
                    // The kept timetable is gone. Stay asleep until an actual question needs it.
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
        self.line.iter_mut().filter(|q| q.is_cached()).for_each(|q| q.since = now);
        self.whole_set();
        // (also in place of another one: what was got ready is gone)
        self.state = State::Open;
        self.out.push_back(Do::State(State::Open));
    }

    fn note(&mut self, release: &str) {
        let format = self.rules.format;
        let whole = if self.whole.as_deref() == Some(release) { format!(",{WHOLE}") } else { String::new() };
        self.out.push_back(Do::Note(format!("{{\"format\":{format},\"release\":\"{release}\"{whole}}}")));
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
        self.get(what, "live/now".into(), self.live.etag.clone(), LIVE_PAUSE, LIVE_PAUSE + 1000);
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

    // ---- questions

    /// The first one that need not wait for live data. True: the engine had something else to do before.
    fn begin(&mut self) -> bool {
        let mut n = 0;
        while n < self.line.len() {
            if self.line[n].awaits.is_some() {
                n += 1;
                continue;
            }
            // Place indexes are fixed for a release. A delayed vehicle feed
            // must not delay a local category or name lookup.
            if self.line[n].method != "Search" && !self.is_live_fresh() {
                if self.line[n].method != PREPARE {
                    self.want_live();
                }
                let q = &self.line[n];
                if self.is_live_on_its_way() && !(q.alone && self.now >= q.is_patient_till()) {
                    n += 1;
                    continue;
                }
                let method = cached_method(&q.method).unwrap_or(&q.method);
                if !q.alone || kante_rules::transport::requires_live(method) {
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
            _ if is_of_now(name) => format!("live/{name}"),
            _ => format!("client/{}/{name}.bin", self.release.as_deref().unwrap_or_default()),
        }
    }
    /// Asks for the files that the question still waits for. False: they are all here.
    fn fetch(&mut self) -> bool {
        let Some(q) = &self.work else { return false };
        let private = q.is_cached();
        let missing: Vec<_> = q.files.iter().filter(|f| f.1.is_none()).map(|f| self.path(&f.0)).collect();
        // (what is still on its way for others does not count)
        for path in missing.iter().take(FILES_AT_ONCE) {
            let what =
                if private && path != "live/profiles" { For::Kept(path.clone()) } else { For::File(path.clone()) };
            if self.gets.iter().any(|g| g.what == what) {
                continue;
            }
            self.get(what, path.clone(), String::new(), FILE_PAUSE, FILE);
        }
        !missing.is_empty()
    }

    // ---- the set

    /// The footpaths and the lines. One of these files is never fetched because a question misses it, as that would tell which one it was: all of them are
    /// loaded, always in the same order, whatever is asked and whatever is kept already. That begins as soon as the timetable is open, once for a release.
    fn whole_set(&mut self) {
        let (Some(core), Some(release)) = (&self.core, &self.release) else { return };
        if self.set.as_ref().is_none_or(|s| s.release != *release) {
            let (release, names) = (release.clone(), core.set());
            let (next, times) = if self.whole.as_ref() == Some(&release) { (names.len(), 0) } else { (0, 1) };
            let paths = names.iter().take_while(|n| n.starts_with(PATHS)).map(|_| times == 0).collect();
            self.set = Some(Set { release, names, next, times, goes: false, failed: NEVER, pause: NO_SET, paths });
        }
        self.go_on_with_set();
    }
    /// What was begun is brought to its end by any question that only takes what is kept, not only by one that misses something. (Not while the phone is
    /// locked: nothing can be kept.)
    fn go_on_with_set(&mut self) {
        if let Some(s) = &mut self.set {
            s.goes |= self.visibility == Visibility::Foreground && self.now - s.failed >= s.pause;
        }
    }
    fn next_of_set(&mut self) {
        if self.line.iter().any(|q| q.awaits.is_some()) {
            self.go_on_with_set();
        }
        // (the pieces of the map that somebody waits for come first)
        if self.work.as_ref().is_some_and(|q| !q.is_cached() && !q.ahead && q.files.iter().any(|f| f.1.is_none())) {
            return;
        }
        let Some(s) = self.set.as_mut().filter(|s| s.goes && self.release.as_ref() == Some(&s.release)) else {
            return;
        };
        let on_their_way = self.gets.iter().filter(|g| matches!(&g.what, For::Set(r, _) if *r == s.release)).count();
        let from = s.next;
        s.next = s.names.len().min(from + SET_AT_ONCE.saturating_sub(on_their_way));
        let (release, names) = (s.release.clone(), s.names[from..s.next].to_vec());
        for (n, name) in names.iter().enumerate() {
            let path = self.path(name);
            self.get(For::Set(release.clone(), from + n), path, String::new(), FILE_PAUSE, LARGE);
        }
    }
    fn paths_now(&self) -> Option<Paths> {
        // (also while it sleeps: who was told that they are on their way waits to hear of them)
        let is_there = self.state != State::Closed && self.visibility == Visibility::Foreground;
        let release = self.release.as_ref().filter(|_| is_there)?;
        let s = self.set.as_ref().filter(|s| s.release == *release && !s.paths.is_empty())?;
        let is_coming = |n: usize| self.is_on_its_way(release, Some(n)) || s.goes && s.next <= n;
        let mut missing = (0..s.paths.len()).filter(|&n| !s.paths[n]).peekable();
        Some(if missing.peek().is_none() {
            Paths::There
        } else if missing.all(is_coming) {
            Paths::Loading
        } else {
            Paths::Held
        })
    }
    fn tell_paths(&mut self) {
        if let Some(p) = self.paths_now().filter(|p| self.paths != Some(*p)) {
            self.paths = Some(p);
            self.out.push_back(Do::Paths(p));
        }
    }
    fn paths_said(&self) -> Said {
        if self.paths_now() == Some(Paths::Held) {
            Said::PathsHeld
        } else {
            Said::PathsLater
        }
    }
    fn is_on_its_way(&self, release: &str, n: Option<usize>) -> bool {
        self.gets.iter().any(|g| matches!(&g.what, For::Set(r, i) if r == release && n.is_none_or(|n| n == *i)))
    }
    fn got_of_set(&mut self, release: String, n: usize, status: u32) {
        let is_last = !self.is_on_its_way(&release, None);
        let Some(s) = self.set.as_mut().filter(|s| s.release == release) else { return };
        if status != 200 {
            // (not loaded again and again where it cannot be written)
            let pause = if status == NOT_KEPT { CHECK } else { NO_SET };
            (s.next, s.goes) = (s.next.min(n), false);
            // (of several that were on their way the one that has to wait longest counts)
            if self.now + pause >= s.failed + s.pause {
                (s.failed, s.pause) = (self.now, pause);
            }
            if status == 404 {
                self.hint();
            }
            while let Some(i) = self.line.iter().position(|q| status == NOT_KEPT && q.awaits.is_some()) {
                let q = self.line.remove(i).unwrap();
                self.out.push_back(Do::Answer(q.id, Said::PathsHeld));
            }
            return;
        }
        if let Some(is_here) = s.paths.get_mut(n) {
            *is_here = true;
        }
        let is_whole = is_last && s.next == s.names.len();
        for q in self.line.iter_mut().filter(|q| q.awaits == Some(n)) {
            q.awaits = None;
        }
        if is_whole && self.whole.as_ref() != Some(&release) {
            self.whole = Some(release.clone());
            self.note(&release);
        }
    }
    /// Whether a file of the set that is not kept is still to come. Where another start had them all, they are loaded once more.
    fn will_come(&mut self, name: &str) -> Option<usize> {
        self.whole_set();
        let n = self.set.as_ref()?.names.iter().position(|x| x == name)?;
        if self.set.as_ref()?.times == 0 {
            self.set_again();
        }
        let s = self.set.as_ref()?;
        let (is_next, release) = (n >= s.next, s.release.clone());
        (is_next || self.is_on_its_way(&release, Some(n))).then_some(n)
    }
    /// One file is no good. Fetched alone it would tell that it was needed: all go.
    fn drop_set(&mut self) {
        let names = self.core.as_ref().map_or_else(Vec::new, |c| c.set());
        for name in names {
            self.out.push_back(Do::Drop(self.path(&name)));
        }
        self.set_again();
    }
    /// It is not all here any more: from the first one on, unless that was done so often already. (What is still kept the app takes from there.)
    fn set_again(&mut self) -> bool {
        let Some(s) = self.set.as_mut() else { return false };
        s.paths.fill(false);
        let may = s.times < SET_AT_MOST;
        if may {
            (s.next, s.times) = (0, s.times + 1);
        }
        if let Some(release) = self.whole.take() {
            self.note(&release);
        }
        may
    }

    /// The question it is at misses its `n`th file.
    fn misses(&mut self, n: usize) {
        let Some(q) = &self.work else { return };
        let (name, cached, is_trip) = (q.files[n].0.clone(), q.is_cached(), cached_method(&q.method) == Some(TRIP));
        if cached && !q.ahead && (name.starts_with(LINES) || name.starts_with(PATHS)) {
            let is_path = name.starts_with(PATHS);
            let mut coming = self.will_come(&name);
            // It came and is gone again: the system cleared what was kept, while the app was suspended for example. (A trip has looked twice by then.)
            let is_sure = !is_trip || name.starts_with(LINES) || self.work.as_ref().is_some_and(|q| q.again);
            if coming.is_none() && is_sure && self.set_again() {
                coming = self.will_come(&name);
            }
            let q = self.work.as_mut().unwrap();
            if is_trip && name.starts_with(LINES) {
                q.files.remove(n);
                q.bare = true;
                return;
            }
            let Some(at) = coming else {
                if is_trip && !std::mem::replace(&mut q.again, true) {
                    q.files.clear();
                    // (it begins anew: else the same file wanted twice is a mistake)
                    if let Some(core) = &mut self.core {
                        core.give_up();
                    }
                    return;
                }
                if !is_path {
                    return self.answer_work(Said::None);
                }
                return self.answer_work(Said::PathsHeld);
            };
            if is_path && self.set.as_ref().is_some_and(|s| s.is_full(self.now)) {
                return self.answer_work(Said::PathsHeld);
            }
            if is_trip {
                // Which stairs there are is never guessed: it waits until everybody's footpaths are here.
                (q.awaits, q.files) = (Some(at), Vec::new());
                let q = self.work.take();
                self.line.extend(q);
                if let Some(core) = &mut self.core {
                    core.give_up();
                }
                return self.has_worked();
            }
            let said = if is_path { self.paths_said() } else { Said::Later };
            return self.answer_work(said);
        }
        if !self.goes_without() {
            self.answer_work(Said::None);
        }
    }

    /// The map that a trip takes cannot be had, or is not fetched for it: it is asked for without.
    fn goes_without(&mut self) -> bool {
        let Some(q) = self.work.as_mut() else { return false };
        // The optional exact page is the first stage of the same local
        // search. A missing page must not lose the original text query.
        if q.method == "Search" && !q.shards && q.alone {
            q.shards = true;
            q.files.clear();
            return true;
        }
        if q.rough || !q.alone || q.ahead || cached_method(&q.method).unwrap_or(&q.method) != TRIP {
            return false;
        }
        (q.rough, q.files) = (true, Vec::new());
        true
    }

    /// The files that came go to the engine, and it is asked again.
    fn round(&mut self) {
        let Some(q) = &mut self.work else { return };
        let (cached, files) = (q.is_cached(), std::mem::take(&mut q.files));
        for (name, file) in files {
            let Some(core) = &mut self.core else { return };
            match core.add(&name, file.flatten().as_deref()) {
                Ok(()) => {}
                Err(Fault::Broken) => return self.is_broken(),
                Err(Fault::Failed(_)) => {
                    // (not which: the pieces of the map tell where one was)
                    self.log("A file was no good");
                    if name.starts_with(LINES) || cached && name.starts_with(PATHS) {
                        self.drop_set();
                        let may = cached && self.will_come(&name).is_some();
                        return self.answer_work(match name.starts_with(PATHS) {
                            true if cached => self.paths_said(),
                            _ if may => Said::Later,
                            _ => Said::None,
                        });
                    }
                    if !is_of_now(&name) {
                        self.out.push_back(Do::Drop(self.path(&name)));
                    }
                    if (cached || name.starts_with("suggest/")) && self.goes_without() {
                        return;
                    }
                    return self.answer_work(Said::None);
                }
            }
        }
        let (Some(core), Some(q)) = (&mut self.core, &mut self.work) else { return };
        let live = self.live.there;
        let late = !live && !self.live.none;
        if q.rough && !cached {
            let said = match core.ask_roughly(&q.request) {
                Ok(Some(data)) => Said::Done { data, live, late },
                Ok(None) | Err(Fault::Failed(_)) => Said::None,
                Err(Fault::Broken) => return self.is_broken(),
            };
            return self.answer_work(said);
        }
        let is_unseen = q.method == REFRESH && self.visibility == Visibility::Background;
        let suggest = q.method == "Search" && !q.shards;
        let method = match q.method.as_str() {
            // Try an exact packed result before consulting local text shards.
            _ if suggest => crate::suggest::METHOD,
            _ if is_unseen => UNSEEN,
            _ if cached && q.bare => BARE,
            m => m,
        };
        let answer = if q.rough { core.estimate(&q.request, !q.bare) } else { core.ask(method, &q.request) };
        let said = match answer {
            Ok(Answer::Done(data)) => Said::Done { data, live, late },
            Ok(Answer::Refused(s)) => Said::Refused { code: s.code, message: s.message },
            Ok(Answer::Wants(_)) if q.method == PREPARE => Said::None,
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
