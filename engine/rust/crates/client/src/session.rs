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
/// But held rides are asked for just because of it.
const HELD: i64 = 4_500;
/// Whether there is a new release is looked up so often, and after something that hints at one.
const CHECK: i64 = 30 * 60_000;
const HINT: i64 = 60_000;
const CHECK_PAUSE: i64 = 6_000;
/// The longest pause in a file; how long all of it is waited for, and the timetable.
const FILE_PAUSE: i64 = 20_000;
const FILE: i64 = 30_000;
const BASE: i64 = 180_000;
const FILES_AT_ONCE: usize = 24;
/// The lines that the vehicles run on are cut in few pieces, which are loaded all or not at all (`Session::all_lines`): so many at a time, after a
/// failure not again before, and no more often than this from the start.
const LINES: &str = "shapes/";
const LINES_AT_ONCE: usize = 4;
const NO_LINES: i64 = 15_000;
const LINES_AT_MOST: usize = 2;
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
const NEVER: i64 = i64::MIN / 2;

// A fix, a saved place or the first search result can select a revealing piece of the map.
pub(super) fn cached_method(method: &str) -> Option<&str> {
    match method {
        "CachedPlan" => Some(TRIP),
        "CachedWalk" => Some("PlanWalk"),
        "CachedVehicles" => Some("Vehicles"),
        REFRESH | UNSEEN => Some("Refresh"),
        "CachedDue" => Some("Due"),
        "CachedMatch" => Some("Match"),
        "CachedGetTrip" => Some("GetTrip"),
        "CachedDepartures" => Some("Departures"),
        "CachedIdentify" => Some("Identify"),
        "CachedReverse" => Some("Reverse"),
        PREPARE => Some(PREPARE),
        _ => None,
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
    fn add(&mut self, name: &str, data: Option<&[u8]>) -> Result<(), Fault>;
    fn live(&mut self, data: Option<&[u8]>, now_s: Option<i64>) -> Result<(), Fault>;
    fn give_up(&mut self);
    fn rest(&mut self) -> Result<(), Fault>;
    /// How many pieces the lines are cut in: `shapes/0` and so on.
    fn lines(&self) -> usize;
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
    Done {
        data: Vec<u8>,
        live: bool,
    },
    Refused {
        code: kante_answer::status::Code,
        message: String,
    },
    /// Something is missing that cannot be had now: a file, or live data (unless `alone`).
    None,
    /// Only the server can answer this.
    Servers,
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
    /// The server does not answer: by the timetable alone where there is no live data.
    alone: bool,
    /// Nor is there all of the map that it takes: the next round is without.
    rough: bool,
    /// Nobody waits for it: something is got ready.
    ahead: bool,
    asked: i64,
    rounds: usize,
    /// The files it waits for; what came of each.
    files: Vec<(String, Option<Option<Vec<u8>>>)>,
}

impl Question {
    /// When it no longer waits for live data.
    fn is_patient_till(&self) -> i64 {
        self.asked + if self.method == REFRESH { HELD } else { ALONE }
    }
    fn ahead(method: &str, request: Vec<u8>, asked: i64) -> Question {
        Question {
            id: 0,
            method: method.into(),
            request,
            alone: true,
            rough: false,
            ahead: true,
            asked,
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
    /// One of all the lines of a release: only to be kept.
    Line(String, usize),
}
struct Get {
    id: u64,
    what: For,
    till: i64,
}

/// All the lines of a release: the next piece to be asked for, and how many there are.
struct Lines {
    release: String,
    next: usize,
    all: usize,
    /// How often it began with the first one.
    times: usize,
    /// Not after a failure, until a next question; when that was.
    goes: bool,
    failed: i64,
}

struct Live {
    /// When what the engine has came; when it was last tried in vain.
    came: i64,
    failed: i64,
    there: bool,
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
const NO: Live = Live { came: NEVER, failed: NEVER, there: false, etag: String::new(), next: None };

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
    /// A trip nobody waits for any more (the server was quicker): what it needs is still loaded when there is nothing else to do, for the time without the server.
    left: Option<Vec<u8>>,
    lines: Option<Lines>,
    /// When it had something to do last; whether it has rested since.
    busy: i64,
    is_rested: bool,
    is_quiet: bool,
    short: i64,
    broke: i64,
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
/// Of the server's `client/release.json`, or of what was noted.
fn read_release(json: &[u8]) -> Option<(u32, String)> {
    let json = std::str::from_utf8(json).ok()?;
    let value = |key: &str| {
        let rest = json.split_once(&format!("\"{key}\""))?.1;
        Some(rest.trim_start().strip_prefix(':')?.trim_start())
    };
    let format = value("format")?;
    let format = &format[..format.find(|c: char| !c.is_ascii_digit())?];
    Some((format.parse().ok()?, value("release")?.strip_prefix('"')?.split_once('"')?.0.into()))
}

impl<S: Source> Session<S> {
    /// `noted`: what `Do::Note` said another time. `again`: in the place of another one that has just ended, whose files are there: it can be asked at once.
    pub fn new(source: S, rules: Rules, noted: Option<&[u8]>, again: bool, now: i64) -> Self {
        let noted = noted.and_then(read_release).filter(|r| r.0 == rules.format && is_release(&r.1)).map(|r| r.1);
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
            ids: 0,
            line: VecDeque::new(),
            work: None,
            left: None,
            lines: None,
            busy: now,
            is_rested: false,
            is_quiet: false,
            short: NEVER,
            broke: NEVER,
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
        if std::mem::replace(&mut self.visibility, Visibility::Foreground) != Visibility::Foreground {
            (self.short, self.busy) = (NEVER, now);
        }
        // (not asked each time what a server has that has nothing for it)
        if now - self.checked > CHECK || self.release.is_none() && self.may_open {
            self.check();
        }
        // (the one of last time, until there is a newer one)
        if self.may_open && self.state != State::Open {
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
        let cached = cached_method(method).is_some();
        // A private question can wake a kept timetable or wait for one already opening.
        if cached {
            if self.state == State::Closed && !self.is_at_it() {
                return self.out.push_back(Do::Answer(id, Said::None));
            }
            self.go_on_with_lines();
        } else if self.state == State::Closed && !(alone && self.is_at_it()) {
            self.again(false, now);
            return self.out.push_back(Do::Answer(id, Said::None));
        } else {
            self.nothing_ahead();
            if now - self.checked > CHECK {
                self.check();
            }
            self.want_live();
            if method == TRIP && self.left.as_ref() == Some(&request) {
                self.left = None;
            }
        }
        self.line.push_back(Question {
            id,
            method: method.into(),
            request,
            alone: alone || cached,
            rough: false,
            ahead: false,
            asked: now,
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
                return self.not_open("too little memory is free");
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
        match self.gets.swap_remove(at).what {
            For::Release => self.got_release(status, &data),
            For::Live { had } => self.got_live(had, status, data, etag, date, came.min(now)),
            For::Base(release) => match &self.opening {
                Opening::Base(r) if *r == release => {
                    if status == 200 {
                        self.opening = Opening::Came(release, data);
                    } else {
                        self.opening = Opening::No;
                        // (not closed over the one of last time while there is a newer one)
                        if self.wanted.is_none() {
                            self.not_open(&format!("the timetable did not come ({status})"));
                        }
                    }
                }
                _ => {}
            },
            For::Line(release, n) => {
                if let Some(l) = self.lines.as_mut().filter(|l| status != 200 && l.release == release) {
                    (l.next, l.goes, l.failed) = (l.next.min(n), false, now);
                    if status == 404 {
                        self.hint();
                    }
                }
            }
            For::Kept(_) if self.current_method().and_then(cached_method).is_none() => return,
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
                    _ => {
                        if is_live {
                            // (whether there is any live data still is found out before the next question)
                            self.live.came = NEVER;
                        } else if status == 404 {
                            self.hint();
                        }
                        self.log(&format!("A file did not come ({status})"));
                        if !self.goes_without() {
                            self.answer_work(Said::None);
                        }
                        return;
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
        if self.out.is_empty() {
            self.next_lines();
        }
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
        let is_idle = self.core.is_some() && self.work.is_none() && self.line.is_empty();
        let pause = match (self.is_rested, self.is_quiet) {
            _ if !is_idle => None,
            (false, _) => Some(self.busy + REST),
            // (it stays while the next one is on its way)
            (true, false) if matches!(self.opening, Opening::No) => Some(self.busy + SLEEP),
            _ => None,
        };
        files.chain(alone).chain(pause).min()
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
        self.answer_all();
        (self.core, self.live, self.wanted, self.opening, self.left) = (None, NO, None, Opening::No, None);
        // (the lines go on with the next question)
        if let Some(l) = &mut self.lines {
            let first = self.gets.iter().filter_map(|g| match &g.what {
                For::Line(release, n) if *release == l.release => Some(*n),
                _ => None,
            });
            (l.next, l.goes) = (first.min().unwrap_or(l.next).min(l.next), false);
        }
        // (files still come, to be kept)
        self.gets.retain(|g| matches!(g.what, For::File(_) | For::Base(_)));
        self.set(State::Closed);
    }
    /// (another release may still be wanted)
    fn not_open(&mut self, why: &str) {
        self.log(&format!("Not open: {why}"));
        if self.core.is_none() {
            self.answer_all();
            self.set(State::Closed);
        }
    }
    fn answer_all(&mut self) {
        if self.work.is_some() {
            self.answer_work(Said::None);
        }
        for q in std::mem::take(&mut self.line).into_iter().filter(|q| !q.ahead) {
            self.out.push_back(Do::Answer(q.id, Said::None));
        }
    }

    /// It is not to be relied on any more, nor is what it unpacked: a new one, unless that happens again and again.
    fn is_broken(&mut self) {
        let cached = self.current_method().and_then(cached_method).is_some();
        self.log("It broke");
        let release = self.release.clone();
        self.core = None;
        self.close();
        let Some(release) = release else { return };
        self.source.forget(&release);
        if self.now - std::mem::replace(&mut self.broke, self.now) < BREAKS {
            (self.may_open, self.checked) = (false, self.now);
        } else if !cached {
            self.wanted = Some(release);
        }
    }

    fn get(&mut self, what: For, path: String, etag: String, pause: i64, within: i64) {
        self.ids += 1;
        let kept_only = matches!(what, For::Kept(_));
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
            (200, Some(r)) => r,
            (404, _) => (0, String::new()),
            _ => {
                if self.state == State::Closed {
                    self.want(self.release.clone());
                    if self.release.is_none() {
                        self.not_open("the server does not answer");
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
        if self.state == State::Closed || self.release.as_ref() != Some(&next.1) {
            if matches!(&self.opening, Opening::Check(r, _) if *r != next.1) {
                self.opening = Opening::No;
            }
            self.want(Some(next.1));
        }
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
                Ok(Some(core)) => {
                    self.core = Some(core);
                    self.is_open(release);
                    return true;
                }
                _ if base.is_some() => {
                    // (not tried again soon: it is 14 MB each time)
                    self.source.forget(&release);
                    self.out.push_back(Do::Drop(format!("client/{release}/base.bin")));
                    (self.may_open, self.checked) = (false, self.now);
                    self.not_open("the timetable is no good");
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
            (self.may_open, self.checked) = (self.core.is_some(), self.now);
            self.not_open("too little storage is free");
            return true;
        }
        // (not 14 MB of a release that is over)
        if self.is_checking() {
            self.opening = Opening::Check(release, storage);
            return true;
        }
        self.opening = Opening::Base(release.clone());
        // (it may still be on its way since the app was in front last)
        if !self.gets.iter().any(|g| g.what == For::Base(release.clone())) {
            let path = format!("client/{release}/base.bin");
            self.get(For::Base(release), path, String::new(), FILE_PAUSE, BASE);
        }
        true
    }
    fn is_open(&mut self, release: String) {
        (self.busy, self.is_rested, self.is_quiet) = (self.now, false, false);
        if self.state == State::Closed || self.release.as_ref() != Some(&release) {
            let format = self.rules.format;
            self.out.push_back(Do::Note(format!("{{\"format\":{format},\"release\":\"{release}\"}}")));
            self.out.push_back(Do::Tidy(release.clone()));
        }
        self.release = Some(release);
        // (also in place of another one: what was got ready is gone)
        self.state = State::Open;
        self.out.push_back(Do::State(State::Open));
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
            200 => self.live.next = Some(Some(News { data, date, etag: etag.into(), came })),
            304 if had && self.live.there => self.live.came = came,
            // (what it had then it has no more)
            304 if had => self.get_live(),
            // (one request that failed does not take away what is not old yet)
            0 | 429 | 500.. if self.is_live_fresh() => self.live.failed = self.now,
            0 | 429 | 500.. => self.no_live(),
            _ => {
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
            self.live = Live { failed: self.live.failed, ..NO };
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
            if !self.is_live_fresh() {
                if self.line[n].method != PREPARE {
                    self.want_live();
                }
                let q = &self.line[n];
                if self.is_live_on_its_way() && !(q.alone && self.now >= q.is_patient_till()) {
                    n += 1;
                    continue;
                }
                if !q.alone {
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
        let private = cached_method(&q.method).is_some();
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

    /// A question that only takes what is kept wants some of the lines. One piece is never fetched for it, as that would tell which one it was: all of them
    /// are, always in the same order, whatever is kept already, and the question is answered when it is asked again.
    fn all_lines(&mut self) {
        let (Some(core), Some(release)) = (&self.core, &self.release) else { return };
        if self.lines.as_ref().is_none_or(|l| l.release != *release) {
            let (release, all) = (release.clone(), core.lines());
            self.lines = Some(Lines { release, next: 0, all, times: 1, goes: false, failed: NEVER });
        }
        self.go_on_with_lines();
    }
    /// What was begun is brought to its end by any such question, not only by one that misses something. (Not while the phone is locked: nothing can be kept.)
    fn go_on_with_lines(&mut self) {
        if let Some(l) = &mut self.lines {
            l.goes |= self.visibility == Visibility::Foreground && self.now - l.failed >= NO_LINES;
        }
    }
    fn next_lines(&mut self) {
        let Some(l) = self.lines.as_mut().filter(|l| l.goes && self.release.as_ref() == Some(&l.release)) else {
            return;
        };
        let on_their_way = self.gets.iter().filter(|g| matches!(&g.what, For::Line(r, _) if *r == l.release)).count();
        let from = l.next;
        l.next = l.all.min(from + LINES_AT_ONCE.saturating_sub(on_their_way));
        let (release, till) = (l.release.clone(), l.next);
        for n in from..till {
            let path = self.path(&format!("{LINES}{n}"));
            self.get(For::Line(release.clone(), n), path, String::new(), FILE_PAUSE, FILE);
        }
    }
    /// One piece is no good. Fetched alone it would tell that it was needed: all go.
    fn drop_lines(&mut self) {
        for n in 0..self.core.as_ref().map_or(0, |c| c.lines()) {
            self.out.push_back(Do::Drop(self.path(&format!("{LINES}{n}"))));
        }
        if let Some(l) = self.lines.as_mut().filter(|l| l.times < LINES_AT_MOST) {
            (l.next, l.times) = (0, l.times + 1);
        }
    }

    /// The server is away, and the map that a trip takes cannot be had: it is asked for without.
    fn goes_without(&mut self) -> bool {
        let Some(q) = self.work.as_mut() else { return false };
        if !q.alone || q.ahead || cached_method(&q.method).unwrap_or(&q.method) != TRIP {
            return false;
        }
        (q.rough, q.files) = (true, Vec::new());
        true
    }

    /// The files that came go to the engine, and it is asked again.
    fn round(&mut self) {
        let (Some(core), Some(q)) = (&mut self.core, &mut self.work) else { return };
        for (name, file) in std::mem::take(&mut q.files) {
            match core.add(&name, file.flatten().as_deref()) {
                Ok(()) => {}
                Err(Fault::Broken) => return self.is_broken(),
                Err(Fault::Failed(_)) => {
                    // (not which: the pieces of the map tell where one was)
                    self.log("A file was no good");
                    if name.starts_with(LINES) {
                        self.drop_lines();
                    } else if !is_of_now(&name) {
                        self.out.push_back(Do::Drop(self.path(&name)));
                    }
                    return self.answer_work(Said::None);
                }
            }
        }
        let live = self.live.there;
        if q.rough {
            let said = match core.ask_roughly(&q.request) {
                Ok(Some(data)) => Said::Done { data, live },
                Ok(None) | Err(Fault::Failed(_)) => Said::None,
                Err(Fault::Broken) => return self.is_broken(),
            };
            return self.answer_work(said);
        }
        let cached = cached_method(&q.method).is_some();
        let is_unseen = q.method == REFRESH && self.visibility == Visibility::Background;
        let said = match core.ask(if is_unseen { UNSEEN } else { &q.method }, &q.request) {
            Ok(Answer::Done(data)) => Said::Done { data, live },
            Ok(Answer::Refused(s)) => Said::Refused { code: s.code, message: s.message },
            Ok(Answer::Wants(_)) if q.method == PREPARE => Said::None,
            Ok(Answer::Wants(names)) if names.iter().any(|n| n == kante_search::near::ELSEWHERE) => {
                if self.goes_without() {
                    return;
                }
                if cached {
                    Said::None
                } else {
                    Said::Servers
                }
            }
            Ok(Answer::Wants(names)) if q.rounds < ROUNDS && names.iter().all(|n| is_name(n)) => {
                q.rounds += 1;
                let wants_lines = cached && !q.ahead && names.iter().any(|n| n.starts_with(LINES));
                // (of what changes with the day there is nothing without live data)
                q.files = names
                    .into_iter()
                    .map(|n| (!live && is_of_now(&n), n))
                    .map(|(no, n)| (n, no.then_some(None)))
                    .collect();
                if wants_lines {
                    self.all_lines();
                }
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
