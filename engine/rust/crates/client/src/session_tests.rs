//! With a made-up engine, server and clock: nothing here waits.
use super::*;
use std::cell::RefCell;
use std::collections::BTreeMap;
use std::rc::Rc;

const A: &str = "00000000000000aa";
const B: &str = "00000000000000bb";
const MB_FREE: (bool, bool) = (true, true);

/// The server, and what the engine does and is asked.
struct World {
    release: Vec<u8>,
    /// Status and content by path, else 200 and "file". How long an answer takes, by path, else 10 ms.
    says: BTreeMap<String, (u32, &'static str)>,
    takes: BTreeMap<String, i64>,
    is_off: bool,
    etag: &'static str,
    room: (bool, bool),
    /// What the engine wants for a question, and what else it does with it.
    wants: Vec<&'static str>,
    lines: usize,
    /// It has footpaths for few stairs, too.
    paths: bool,
    /// Nothing more can be kept; the app does not notice.
    is_full: bool,
    is_silent: bool,
    bad: Option<&'static str>,
    prepared: Option<Vec<u8>>,
    /// The trip asked for is known by its rides.
    is_known: bool,
    breaks: bool,
    /// What it unpacked is there.
    kept: Vec<String>,
    is_base_bad: bool,
    /// Only that of this release is.
    bad_release: Option<&'static str>,
    is_over: bool,
    works: i64,
    clock: Option<i64>,
    opened: usize,
    given_up: usize,
    rested: usize,
    misused: usize,
}
type Shared = Rc<RefCell<World>>;

struct Fake {
    w: Shared,
    has: Vec<String>,
    /// What this question wanted already.
    was: Vec<String>,
    live: bool,
    broken: bool,
}
impl Fake {
    fn used(&mut self) -> Result<(), Fault> {
        let mut w = self.w.borrow_mut();
        if self.broken {
            w.misused += 1;
        }
        self.broken |= w.breaks;
        if self.broken {
            Err(Fault::Broken)
        } else {
            Ok(())
        }
    }
}
impl Core for Fake {
    fn ask(&mut self, method: &str, request: &[u8]) -> Result<Answer, Fault> {
        self.used()?;
        let mut w = self.w.borrow_mut();
        if method == crate::suggest::METHOD && !w.wants.iter().any(|n| n.starts_with("suggest/")) {
            return Ok(crate::suggest::miss());
        }
        let is_unseen = method == UNSEEN || method == BARE;
        let method = cached_method(method).unwrap_or(method);
        let missing: Vec<String> = w
            .wants
            .iter()
            .filter(|n| n.starts_with("suggest/") == (method == crate::suggest::METHOD))
            .map(|n| n.to_string())
            .filter(|n| !self.has.contains(n) && !(is_unseen && n.starts_with(LINES)))
            .collect();
        if !missing.is_empty() && missing.iter().all(|m| self.was.contains(m)) {
            return Err(Fault::Failed("did not help".into()));
        }
        self.was = missing.clone();
        Ok(if missing.is_empty() {
            if method == "Prepare" {
                w.prepared = Some(request.to_vec());
            }
            Answer::Done(
                format!("{method} {}{}", self.has.join(","), if self.live { " live" } else { "" }).into_bytes(),
            )
        } else {
            Answer::Wants(missing)
        })
    }
    fn ask_roughly(&mut self, _: &[u8]) -> Result<Option<Vec<u8>>, Fault> {
        self.used()?;
        let live = if self.live { " live" } else { "" };
        Ok(self.w.borrow().is_known.then(|| format!("roughly{live}").into_bytes()))
    }
    fn estimate(&mut self, _: &[u8], lines: bool) -> Result<Answer, Fault> {
        self.used()?;
        self.was.clear();
        let w = self.w.borrow();
        let is_set = |n: &&&str| n.starts_with(PATHS) || lines && n.starts_with(LINES);
        let missing: Vec<String> =
            w.wants.iter().filter(is_set).map(|n| n.to_string()).filter(|n| !self.has.contains(n)).collect();
        let live = if self.live { " live" } else { "" };
        Ok(if missing.is_empty() {
            Answer::Done(format!("estimated {}{live}", self.has.join(",")).into_bytes())
        } else {
            Answer::Wants(missing)
        })
    }
    fn add(&mut self, name: &str, data: Option<&[u8]>) -> Result<(), Fault> {
        if data == Some(b"bad") || self.w.borrow().bad == Some(name) {
            return Err(Fault::Failed("bad".into()));
        }
        self.has.push(name.into());
        Ok(())
    }
    fn live(&mut self, data: Option<&[u8]>, now: Option<i64>) -> Result<(), Fault> {
        self.used()?;
        if data == Some(b"other") {
            return Err(Fault::Failed("of another timetable".into()));
        }
        self.live = data.is_some();
        self.w.borrow_mut().clock = now;
        Ok(())
    }
    fn give_up(&mut self) {
        let mut w = self.w.borrow_mut();
        w.misused += self.broken as usize;
        w.given_up += 1;
        self.was.clear();
    }
    fn rest(&mut self) -> Result<(), Fault> {
        self.w.borrow_mut().rested += 1;
        self.used()
    }
    fn set(&self) -> Vec<String> {
        let w = self.w.borrow();
        let paths = ["footpaths/step-free", "footpaths/few"].iter().filter(|_| w.paths).map(|p| p.to_string());
        paths.chain((0..w.lines).map(|n| format!("shapes/{n}"))).collect()
    }
    fn is_over(&self) -> bool {
        self.w.borrow().is_over
    }
}
fn is_of_set(path: &str) -> bool {
    path.contains(LINES) || path.contains(PATHS)
}
struct From(Shared);
impl Source for From {
    type Core = Fake;
    fn open(&mut self, release: &str, base: Option<&[u8]>) -> Result<Option<Fake>, Fault> {
        let mut w = self.0.borrow_mut();
        if base.is_none() && !w.kept.iter().any(|k| k == release) {
            return Ok(None);
        }
        if w.is_base_bad || w.bad_release == Some(release) {
            return Err(Fault::Failed("bad".into()));
        }
        w.kept = vec![release.into()];
        w.opened += 1;
        Ok(Some(Fake { w: self.0.clone(), has: Vec::new(), was: Vec::new(), live: false, broken: false }))
    }
    fn forget(&mut self, release: &str) {
        self.0.borrow_mut().kept.retain(|k| k != release);
    }
}

/// An app that does what it is told.
struct App {
    w: Shared,
    s: Session<From>,
    t: i64,
    ids: u64,
    /// When what comes: a file by its number.
    coming: Vec<(i64, u64, u32, Vec<u8>)>,
    /// The timetable on its way, and when it comes.
    base: Option<(String, i64)>,
    asked: Vec<String>,
    disk: Vec<String>,
    /// The lines that are on their way, by the number of the file.
    landing: BTreeMap<u64, String>,
    said: BTreeMap<u64, (i64, Said)>,
    state: Vec<State>,
    /// It could not be opened, or was closed again.
    failed: usize,
    dropped: Vec<String>,
    noted: Vec<String>,
    quiet: usize,
    paths: Vec<Paths>,
}
impl App {
    fn new(sleeps: bool) -> App {
        Self::with(sleeps, None, false)
    }
    fn with(sleeps: bool, noted: Option<&str>, again: bool) -> App {
        let w = Rc::new(RefCell::new(World {
            release: release(A),
            says: BTreeMap::new(),
            takes: BTreeMap::new(),
            is_off: false,
            etag: "a",
            room: MB_FREE,
            wants: vec![],
            lines: 0,
            paths: false,
            is_full: false,
            is_silent: false,
            bad: None,
            prepared: None,
            is_known: false,
            breaks: false,
            kept: vec![],
            is_base_bad: false,
            bad_release: None,
            is_over: false,
            works: 0,
            clock: None,
            opened: 0,
            given_up: 0,
            rested: 0,
            misused: 0,
        }));
        let t = 1_000_000;
        let s = Session::new(From(w.clone()), Rules { format: 2, sleeps }, noted.map(str::as_bytes), again, t);
        App {
            w,
            s,
            t,
            ids: 0,
            coming: vec![],
            base: None,
            asked: vec![],
            disk: vec![],
            landing: BTreeMap::new(),
            said: BTreeMap::new(),
            state: vec![],
            failed: 0,
            dropped: vec![],
            noted: vec![],
            quiet: 0,
            paths: vec![],
        }
    }
    fn open() -> App {
        let mut a = App::new(true);
        a.s.front(true, a.t);
        a.run(100);
        assert_eq!(a.state, [State::Open]);
        a
    }
    fn w(&self) -> std::cell::RefMut<'_, World> {
        self.w.borrow_mut()
    }
    fn opened_and_misused(&self) -> (usize, usize) {
        let w = self.w();
        (w.opened, w.misused)
    }
    fn times(&self, path: &str) -> usize {
        self.asked.iter().filter(|p| p.contains(path)).count()
    }
    fn is(&self) -> State {
        *self.state.last().unwrap()
    }
    /// All that is to be done now. True: it waits for something, a file or the time.
    fn do_all(&mut self) -> Option<i64> {
        self.do_until(None)
    }
    /// No further than to this answer.
    fn until_told(&mut self, id: u64) {
        self.do_until(Some(id));
    }
    fn do_until(&mut self, told: Option<u64>) -> Option<i64> {
        for _ in 0..1000 {
            if told.is_some_and(|id| self.said.contains_key(&id)) {
                return None;
            }
            match self.s.next(self.t) {
                Do::Wait(till) => {
                    // Nothing may be forgotten: who waits, waits for something.
                    assert!(
                        till.is_some() || self.s.line.is_empty() && self.s.work.is_none(),
                        "a question waits for nothing"
                    );
                    return till;
                }
                Do::More => self.t += self.w.borrow().works,
                Do::Get { id, path, kept_only: true, .. } => {
                    let hit = self.disk.contains(&path);
                    self.coming.push((self.t + 1, id, if hit { 200 } else { 0 }, vec![]));
                }
                // (what is kept is not asked for, as in all three apps)
                Do::Get { id, path, .. } if is_of_set(&path) && self.disk.contains(&path) => {
                    self.coming.push((self.t + 1, id, 200, b"file".to_vec()));
                }
                Do::Get { id, path, etag, .. } => {
                    let w = self.w.borrow();
                    let (status, data) = match w.says.get(&path) {
                        _ if w.is_off => (0, vec![]),
                        Some(&(status, data)) => (status, data.into()),
                        None if path == "client/release.json" => (200, w.release.clone()),
                        None if path == "live/now" && etag == w.etag => (304, vec![]),
                        None => (200, b"file".to_vec()),
                    };
                    let mut till = self.t + w.takes.get(&path).unwrap_or(&10);
                    if path.ends_with("base.bin") {
                        // (not fetched twice)
                        if let Some((_, t)) = self.base.as_ref().filter(|b| b.0 == path && b.1 > self.t) {
                            self.coming.push((*t, id, status, data));
                            continue;
                        }
                        till = till.max(self.t + 1);
                        self.base = Some((path.clone(), till));
                    }
                    self.coming.push((till, id, status, data));
                    if is_of_set(&path) {
                        self.landing.insert(id, path.clone());
                    }
                    self.asked.push(path);
                }
                Do::Room => {
                    let (memory, storage) = self.w.borrow().room;
                    self.s.room(memory, storage);
                }
                Do::Answer(id, said) => assert!(self.said.insert(id, (self.t, said)).is_none(), "answered twice"),
                Do::State(State::Closed) if self.state.last().is_none_or(|&s| s == State::Closed) => self.failed += 1,
                Do::State(s) => self.state.push(s),
                Do::Drop(path) => {
                    self.disk.retain(|p| *p != path);
                    self.dropped.push(path);
                }
                Do::Note(what) => self.noted.push(what),
                Do::Quiet => self.quiet += 1,
                Do::Paths(p) => self.paths.push(p),
                Do::Tidy(_) | Do::Log(_) => {}
            }
        }
        panic!("it does not come to an end");
    }
    /// So long goes by.
    fn run(&mut self, ms: i64) {
        let end = self.t + ms;
        loop {
            let till = self.do_all();
            let next = self.coming.iter().map(|c| c.0).chain(till).min().filter(|&t| t <= end);
            let Some(t) = next else { break };
            assert!(till.is_none_or(|x| x > self.t) || !self.coming.is_empty(), "it waits for what has been");
            self.t = self.t.max(t);
            if let Some(n) = self.coming.iter().position(|c| c.0 <= self.t) {
                let (came, id, mut status, data) = self.coming.swap_remove(n);
                let etag = self.w.borrow().etag;
                if let Some(path) = self.landing.remove(&id).filter(|_| status == 200) {
                    let (is_full, is_silent) = (self.w.borrow().is_full, self.w.borrow().is_silent);
                    match is_full {
                        false => self.disk.push(path),
                        true if is_silent => {}
                        true => status = NOT_KEPT,
                    }
                }
                self.s.got(id, status, data, etag, 5_000, came, self.t);
            }
        }
        self.t = self.t.max(end);
    }
    fn ask(&mut self, method: &str, alone: bool) -> u64 {
        self.ids += 1;
        self.s.ask(self.ids, method, vec![], alone, self.t);
        self.ids
    }
    /// The answer, and how long it took.
    fn answer(&mut self, method: &str, alone: bool) -> (String, i64) {
        let (id, t) = (self.ask(method, alone), self.t);
        self.run(1000);
        self.told(id, t)
    }
    fn told(&self, id: u64, t: i64) -> (String, i64) {
        let Some((at, said)) = self.said.get(&id) else { return ("nothing yet".into(), 0) };
        let text = match said {
            Said::Done { data, live, .. } => {
                let text = String::from_utf8(data.clone()).unwrap();
                assert_eq!(text.ends_with(" live"), *live);
                text
            }
            other => format!("{other:?}"),
        };
        (text, at - t)
    }
}
fn release(name: &str) -> Vec<u8> {
    format!("{{\"format\": 2, \"release\":\"{name}\",\"trips\":\"1\",\"more\":[1]}}").into_bytes()
}

#[test]
fn preparing_a_trip_never_downloads_live_data_or_missing_pieces() {
    use kante_answer::pb::{plan_request::Start, Coord, PlaceRef, PlanRequest};
    use prost::Message;

    let place = PlaceRef { pos: Some(Coord { lat_e7: 470_123_456, lon_e7: 80_123_456 }), ..Default::default() };
    let here = PlanRequest { start: Some(Start::From(place.clone())), ..Default::default() }.encode_to_vec();
    let found = PlanRequest { to: Some(place), ..Default::default() }.encode_to_vec();
    let mut a = App::open();
    a.asked.clear();
    a.w().wants = vec!["ground/1"];
    a.s.prepare(here, false, a.t);
    a.run(100);
    assert!(a.asked.is_empty(), "{:?}", a.asked);
    assert_eq!(a.w().given_up, 1);
    assert!(a.said.is_empty());

    // A search result can also be a personal place, even when it can wake the engine.
    a.s.prepare(found.clone(), true, a.t);
    a.run(100);
    assert!(a.asked.is_empty(), "{:?}", a.asked);
    assert_eq!(a.w().given_up, 2);

    // An explicit trip loads the piece. The next search can use it even when live data is old.
    assert_eq!(a.answer("Plan", false).0, "Plan ground/1 live");
    a.asked.clear();
    a.run(LIVE);
    a.s.prepare(found.clone(), true, a.t);
    a.run(100);
    assert!(a.asked.is_empty(), "{:?}", a.asked);
    assert_eq!(a.w().prepared, Some(found));
}

#[test]
fn preparing_a_trip_can_wake_only_with_the_kept_timetable() {
    let mut a = App::open();
    a.asked.clear();
    a.run(SLEEP);
    a.s.prepare(vec![], true, a.t);
    a.run(100);
    assert!(a.asked.is_empty(), "{:?}", a.asked);
    assert_eq!(a.w().prepared, Some(vec![]));

    a.run(SLEEP);
    a.w().kept.clear();
    a.s.prepare(vec![], true, a.t);
    a.run(100);
    assert!(a.asked.is_empty(), "{:?}", a.asked);
    assert_eq!(a.is(), State::Asleep);
    assert_eq!(a.answer("Plan", false).0, "Plan  live");
    assert_eq!(a.times("base.bin"), 1);
}

#[test]
fn preparing_a_trip_does_not_download_a_replacement_if_the_engine_breaks() {
    let mut a = App::open();
    a.asked.clear();
    a.w().breaks = true;
    a.s.prepare(vec![], true, a.t);
    a.run(100);
    assert!(a.asked.is_empty(), "{:?}", a.asked);
    assert_eq!(a.is(), State::Closed);
}

const CACHED: [(&str, &str); 10] = [
    ("CachedPlan", "Plan"),
    ("CachedWalk", "PlanWalk"),
    ("CachedVehicles", "Vehicles"),
    ("CachedRefresh", "Refresh"),
    ("CachedDue", "Due"),
    ("CachedMatch", "Match"),
    ("CachedGetTrip", "GetTrip"),
    ("CachedDepartures", "Departures"),
    ("CachedIdentify", "Identify"),
    ("CachedReverse", "Reverse"),
];

#[test]
fn private_questions_reopen_kept_files_and_fetch_only_common_live_data() {
    for (method, core) in CACHED {
        check_cached(method, core);
    }
}

fn check_cached(method: &str, core: &str) {
    let mut closed = App::new(true);
    assert_eq!(closed.answer(method, true).0, "Later");
    assert!(closed.asked.is_empty());
    let mut a = App::open();
    a.asked.clear();
    assert_eq!(a.answer(method, false).0, format!("{core}  live"));
    let without = if core == "Plan" { "estimated  live" } else { "None" };
    a.w().wants = vec![kante_search::near::OUTSIDE_COVERAGE];
    assert_eq!(a.answer(method, true).0, without);
    a.w().wants = vec!["ground/1"];
    assert_eq!(a.answer(method, true).0, without);
    let id = a.ask(method, true);
    a.s.cancel(id, a.t);
    a.run(SLEEP + CHECK);
    assert!(!a.said.contains_key(&id));
    assert_eq!(a.w().given_up, if core == "Plan" { 0 } else { 2 });
    assert!(a.w().prepared.is_none());
    assert_eq!(a.is(), State::Asleep);
    assert_eq!(a.asked, ["live/now"]);
    a.asked.clear();
    a.disk.push(format!("client/{A}/ground/1.bin"));
    a.w().wants.push("live/profiles");
    assert_eq!(a.answer(method, true).0, format!("{core} ground/1,live/profiles live"));
    assert_eq!(a.asked, ["live/now", "live/profiles"]);
    assert_eq!(a.is(), State::Open);
    a.run(SLEEP + CHECK);
    a.w().kept.clear();
    a.asked.clear();
    assert_eq!(a.answer(method, true).0, "None");
    assert!(a.asked.is_empty(), "{:?}", a.asked);
    assert_eq!(a.is(), State::Asleep);
    a.w().wants.pop();
    assert_eq!(a.answer(core, false).0, format!("{core} ground/1 live"));
    a.asked.clear();
    assert_eq!(a.answer(method, true).0, format!("{core} ground/1 live"));
    assert!(a.asked.is_empty());
}

fn line(release: &str, n: usize) -> String {
    format!("client/{release}/shapes/{n}.bin")
}
/// With the lines cut in `all` pieces, of which the question wants one. `more`: what else is so when it opens.
fn with_lines(all: usize, piece: &'static str, more: impl FnOnce(&mut App)) -> App {
    let mut a = App::new(true);
    a.w().lines = all;
    a.w().wants = vec![piece];
    more(&mut a);
    a.s.front(true, a.t);
    a.until_open();
    a
}
impl App {
    fn until_open(&mut self) {
        for _ in 0..100 {
            if self.state.last() == Some(&State::Open) {
                return;
            }
            self.run(1);
        }
        panic!("not open");
    }
    /// The lines that the server was asked for since the last time.
    fn lines_asked(&mut self) -> Vec<String> {
        std::mem::take(&mut self.asked).into_iter().filter(|p| p.contains(LINES)).collect()
    }
}

#[test]
fn all_the_lines_are_loaded_whatever_is_asked_and_kept() {
    let questions = ["CachedVehicles", "CachedPlan", "CachedGetTrip", "Prepare", ""];
    // Whatever is kept already, also when it is just the piece that is wanted.
    for kept in [vec![], vec![0], vec![5], vec![0, 1, 2, 3, 4, 5], vec![0, 1, 2, 3, 4, 6]] {
        let asked = |piece: &'static str, method: &str| {
            let mut a = with_lines(7, piece, |a| a.disk = kept.iter().map(|&n| line(A, n)).collect());
            match method {
                "" => {}
                PREPARE => a.s.prepare(vec![], true, a.t),
                _ => _ = a.ask(method, true),
            }
            a.run(1_000);
            let is_line = piece.starts_with(LINES);
            assert_eq!(a.answer("CachedVehicles", true).0.starts_with(&format!("Vehicles {piece}")), is_line);
            a.lines_asked()
        };
        let missing: Vec<_> = (0..7).filter(|n| !kept.contains(n)).map(|n| line(A, n)).collect();
        for method in questions {
            assert_eq!(asked("shapes/0", method), missing);
            assert_eq!(asked("shapes/5", method), missing);
            assert_eq!(asked("ground/1", method), missing);
        }
    }
}

#[test]
fn lines_that_failed_go_on_with_any_question_and_not_at_once() {
    let asked = |then: &'static str| {
        let mut a = with_lines(20, "shapes/18", |a| _ = a.w().says.insert(line(A, 5), (503, "")));
        assert_eq!(a.answer("CachedVehicles", true).0, "Later");
        let few = a.lines_asked();
        assert!(few.len() < 12, "{few:?}");
        assert_eq!(a.answer("CachedVehicles", true).0, "Later");
        assert!(a.lines_asked().is_empty());
        a.w().says.clear();
        a.run(NO_SET);
        // (one that misses nothing, or wants none of them, brings the same)
        a.w().wants = vec![then];
        a.disk.push(format!("client/{A}/ground/1.bin"));
        a.answer("CachedVehicles", true);
        a.lines_asked()
    };
    assert_eq!(asked("shapes/18")[0], line(A, 5));
    assert_eq!(asked("shapes/18"), asked("shapes/0"));
    assert_eq!(asked("shapes/18"), asked("ground/1"));
}

#[test]
fn lines_that_cannot_be_kept_are_loaded_once() {
    let mut a = with_lines(7, "shapes/3", |a| (a.w().is_full, a.w().is_silent) = (true, true));
    a.run(1_000);
    // (it looks as if they had been cleared: once more, and no more)
    for n in 0..5 {
        assert_eq!(a.answer("CachedVehicles", true).0, if n == 0 { "Later" } else { "None" });
        a.run(NO_SET);
    }
    assert_eq!(a.lines_asked().len(), 14);
    // Where the app says so it stops with the first ones, and they are not noted as whole.
    let mut a = with_lines(7, "shapes/3", |a| a.w().is_full = true);
    a.run(1_000);
    for _ in 0..5 {
        a.answer("CachedVehicles", true);
        a.run(NO_SET);
    }
    assert_eq!(a.lines_asked().len(), SET_AT_ONCE);
    assert!(!a.noted.iter().any(|n| n.contains(WHOLE)));
}

/// Four are on their way: one cannot be kept, another one does not come. It waits for as long as the first of them has to, whichever is told first.
#[test]
fn of_several_failures_the_longest_pause_counts() {
    for is_full_first in [true, false] {
        let mut a = App::new(true);
        a.w().lines = 7;
        a.s.front(true, a.t);
        a.until_open();
        let ways: Vec<u64> = std::mem::take(&mut a.landing).into_keys().collect();
        a.coming.clear();
        assert_eq!(ways.len(), SET_AT_ONCE);
        let mut said = [(ways[0], NOT_KEPT), (ways[1], 0)];
        if !is_full_first {
            said.reverse();
        }
        for (id, status) in said {
            a.s.got(id, status, vec![], "", 0, a.t, a.t);
            a.t += 1_000;
        }
        for &id in &ways[2..] {
            a.s.got(id, 200, vec![], "", 0, a.t, a.t);
        }
        a.asked.clear();
        while a.t < 1_000_000 + CHECK - NO_SET {
            a.s.again(true, a.t);
            a.answer("CachedVehicles", true);
            a.run(NO_SET);
        }
        assert!(a.lines_asked().is_empty(), "{is_full_first}");
        a.run(2 * NO_SET);
        a.answer("CachedVehicles", true);
        assert_eq!(a.lines_asked().len(), 7, "{is_full_first}");
    }
}

#[test]
fn no_lines_in_the_background() {
    let mut a = with_lines(9, "shapes/8", |_| {});
    a.ask("CachedVehicles", true);
    a.run(12);
    a.s.front(false, a.t);
    let few = a.lines_asked();
    assert!(!few.is_empty() && few.len() < 9, "{few:?}");
    for _ in 0..3 {
        assert_eq!(a.answer("CachedRefresh", true).0, "Refresh  live");
        a.run(NO_SET);
    }
    assert!(a.lines_asked().is_empty());
    // It goes on in front, by itself.
    a.s.front(true, a.t);
    a.run(1_000);
    assert!((0..9).all(|n| a.disk.contains(&line(A, n))), "{:?}", a.disk);
}

#[test]
fn a_line_that_is_no_good_takes_the_others_with_it() {
    let all: Vec<_> = (0..5).map(|n| line(A, n)).collect();
    let mut a = with_lines(5, "shapes/3", |a| {
        a.disk = (0..5).map(|n| line(A, n)).collect();
        a.w().bad = Some("shapes/3");
    });
    assert_eq!(a.answer("CachedVehicles", true).0, "Later");
    assert_eq!(a.dropped, all);
    // (and not again and again, if it does not get better)
    for _ in 0..5 {
        a.answer("CachedVehicles", true);
        a.run(NO_SET);
    }
    assert_eq!(a.lines_asked(), all);
}

#[test]
fn the_lines_of_the_next_release_do_not_wait_for_those_of_the_old_one() {
    let mut a = with_lines(9, "shapes/8", |a| {
        for n in 0..9 {
            a.w().takes.insert(line(A, n), 20_000);
            a.w().says.insert(line(A, n), (404, ""));
        }
    });
    a.run(1);
    assert_eq!(a.lines_asked().len(), SET_AT_ONCE);
    a.t += CHECK;
    a.w().release = release(B);
    a.s.front(true, a.t);
    a.run(200);
    let asked = a.lines_asked();
    assert_eq!(
        asked.iter().filter(|p| p.contains(B)).cloned().collect::<Vec<_>>(),
        (0..9).map(|n| line(B, n)).collect::<Vec<_>>()
    );
    a.run(25_000);
    assert_eq!(a.answer("CachedVehicles", true).0, "Vehicles shapes/8 live");
}

/// Another start does not read all of it again. Where the system took it away, all of it comes again, not the piece that is missed.
#[test]
fn a_set_that_is_whole_is_noted() {
    let mut a = with_lines(6, "shapes/2", |a| a.w().paths = true);
    a.run(1_000);
    assert_eq!(a.asked.iter().filter(|p| is_of_set(p)).count(), 8);
    let noted = a.noted.last().unwrap().clone();
    assert!(read_release(noted.as_bytes()).is_some_and(|r| r.set && r.format == 2 && r.release == A), "{noted}");
    for (is_there, times) in [(true, 0), (false, 8)] {
        let mut b = App::with(true, Some(&noted), false);
        (b.w().lines, b.w().paths, b.w().wants) = (6, true, vec!["shapes/2"]);
        b.disk = if is_there { a.disk.clone() } else { vec![] };
        b.s.front(true, b.t);
        b.run(1_000);
        assert_eq!(b.asked.iter().filter(|p| is_of_set(p)).count(), 0);
        b.answer("CachedVehicles", true);
        assert_eq!(b.answer("CachedVehicles", true).0, "Vehicles shapes/2 live");
        assert_eq!(b.asked.iter().filter(|p| is_of_set(p)).count(), times);
    }
}

#[test]
fn a_trip_does_not_wait_for_the_lines() {
    let slow = |a: &mut App| (0..6).for_each(|n| _ = a.w().takes.insert(line(A, n), 20_000));
    let mut a = with_lines(6, "shapes/2", slow);
    a.disk.push(format!("client/{A}/ground/1.bin"));
    a.w().wants = vec!["ground/1", "shapes/2"];
    assert_eq!(a.answer("CachedPlan", true).0, "Plan ground/1 live");
    // (guessed only where the map is missing)
    a.w().wants = vec!["ground/2", "shapes/2"];
    assert_eq!(a.answer("CachedPlan", true).0, "estimated ground/1 live");
    a.run(60_000);
    assert_eq!(a.answer("CachedPlan", true).0, "estimated shapes/2 live");
    assert_eq!(a.times("ground"), 0);
}

#[test]
fn stairs_are_never_guessed() {
    let paths = ["footpaths/step-free", "footpaths/few"];
    let file = |name: &str| format!("client/{A}/{name}.bin");
    for name in paths {
        let mut a = App::new(true);
        (a.w().paths, a.w().lines) = (true, 6);
        for name in paths {
            a.w().takes.insert(file(name), 9_000);
        }
        a.s.front(true, a.t);
        a.until_open();
        a.w().wants = vec!["ground/1", name];
        let (t, id) = (a.t, a.ask("CachedPlan", true));
        a.run(5_000);
        assert_eq!(a.told(id, t).0, "nothing yet");
        // (nobody else waits for it)
        a.w().wants.clear();
        assert_eq!(a.answer("CachedDepartures", true).0, "Departures  live");
        a.w().wants = vec!["ground/1", name];
        a.run(9_000);
        assert_eq!(a.told(id, t).0, format!("estimated {name} live"));
        // Both, in the same order, whichever is wanted; and no piece of the map.
        let asked: Vec<_> =
            a.asked.iter().filter(|p| p.contains("client/") && !p.contains("release")).take(3).collect();
        assert_eq!(asked, [&format!("client/{A}/base.bin"), &file(paths[0]), &file(paths[1])]);
        assert_eq!(a.times("ground"), 0);
    }
    // They do not come: not ready yet, when its time is up. It is tried again meanwhile.
    let mut a = App::new(true);
    a.w().paths = true;
    a.w().says.insert(file(paths[1]), (503, ""));
    a.s.front(true, a.t);
    a.until_open();
    a.w().wants = vec![paths[1]];
    let (t, id) = (a.t, a.ask("CachedPlan", true));
    a.run(70_000);
    assert_eq!(a.told(id, t), ("PathsHeld".into(), TRIP_WAITS));
    assert_eq!(a.times(paths[1]), 4);
    // They cannot be kept: there is no answer, and they are not loaded again and again.
    for is_silent in [true, false] {
        let mut a = App::new(true);
        (a.w().paths, a.w().is_full, a.w().is_silent) = (true, true, is_silent);
        a.s.front(true, a.t);
        a.run(1_000);
        a.w().wants = vec![paths[0]];
        for _ in 0..3 {
            assert_eq!(a.answer("CachedPlan", true).0, "PathsHeld");
            a.run(NO_SET);
        }
        // (what is not told of a full disk looks as if it had been cleared: once more, and no more)
        let times = if is_silent { 4 } else { 2 };
        assert_eq!((a.times("footpaths/"), a.paths.last()), (times, Some(&Paths::Held)));
        // There is room again when the app comes back.
        a.w().is_full = false;
        a.s.front(false, a.t);
        a.s.front(true, a.t);
        a.run(1_000);
        if !is_silent {
            assert_eq!(a.paths.last(), Some(&Paths::There));
            assert_eq!(a.answer("CachedPlan", true).0, "Plan footpaths/step-free live");
        }
    }
}

/// The system cleared what the app kept while that was suspended.
#[test]
fn a_set_that_was_cleared_is_loaded_again() {
    for method in ["CachedPlan", "CachedWalk"] {
        let mut a = App::new(true);
        (a.w().paths, a.w().lines) = (true, 3);
        a.s.front(true, a.t);
        a.run(1_000);
        a.w().wants = vec!["footpaths/step-free"];
        let first: Vec<_> = a.asked.iter().filter(|p| is_of_set(p)).cloned().collect();
        assert_eq!((first.len(), a.noted.last().unwrap().contains(WHOLE)), (5, true));
        for is_first in [true, false] {
            a.s.front(false, a.t);
            a.disk.clear();
            a.w().kept.clear();
            (a.asked, a.noted, a.paths) = (vec![], vec![], vec![]);
            a.s.front(true, a.t);
            a.run(1_000);
            let said = a.answer(method, true).0;
            let again: Vec<_> = a.asked.iter().filter(|p| is_of_set(p)).cloned().collect();
            if is_first {
                // The trip waits for them; whatever else is asked again.
                let is_trip = method == "CachedPlan";
                assert_eq!(said, if is_trip { "Plan footpaths/step-free live" } else { "PathsLater" });
                assert!(a.answer(method, true).0.ends_with(" footpaths/step-free live"));
                assert_eq!((&again, a.paths.last()), (&first, Some(&Paths::There)));
                assert!(a.noted.iter().any(|n| !n.contains(WHOLE)) && a.noted.last().unwrap().contains(WHOLE));
            } else {
                // Not again and again.
                assert_eq!((said.as_str(), again.len(), a.paths.last()), ("PathsHeld", 0, Some(&Paths::Held)));
            }
        }
    }
}

#[test]
fn it_says_when_the_footpaths_are_there() {
    let files = ["footpaths/step-free", "footpaths/few"].map(|n| format!("client/{A}/{n}.bin"));
    // One that is slow, and one that fails at first.
    let mut a = App::new(true);
    (a.w().paths, a.w().lines) = (true, 3);
    a.w().takes.insert(files[0].clone(), 70_000);
    a.s.front(true, a.t);
    a.until_open();
    a.w().wants = vec!["footpaths/step-free"];
    let (t, id) = (a.t, a.ask("CachedPlan", true));
    a.run(60_000);
    assert_eq!((a.told(id, t), a.paths.as_slice()), (("PathsLater".into(), TRIP_WAITS), [Paths::Loading].as_slice()));
    a.run(20_000);
    assert_eq!((a.paths.as_slice(), a.times("step-free")), ([Paths::Loading, Paths::There].as_slice(), 1));
    assert_eq!(a.answer("CachedPlan", true).0, "Plan footpaths/step-free live");
    let noted = a.noted.last().unwrap().clone();

    let mut a = App::new(true);
    a.w().paths = true;
    a.w().says.insert(files[1].clone(), (0, ""));
    a.s.front(true, a.t);
    a.run(1_000);
    assert_eq!(a.paths, [Paths::Loading, Paths::Held]);
    // It goes on by itself when there is a connection again.
    a.w().says.clear();
    a.s.again(true, a.t);
    a.run(1_000);
    assert_eq!(a.paths[2..], [Paths::Loading, Paths::There]);
    // Another start has them from the beginning.
    let mut a = App::with(true, Some(&noted), false);
    (a.w().paths, a.w().lines) = (true, 3);
    a.s.front(true, a.t);
    a.run(1_000);
    assert_eq!((a.paths, a.asked.iter().filter(|p| is_of_set(p)).count()), (vec![Paths::There], 0));
}

/// It came just as the question looked for it: whichever is told first.
#[test]
fn a_footpath_file_that_comes_while_it_is_looked_for() {
    for is_first in [true, false] {
        let mut a = App::new(true);
        a.w().paths = true;
        a.s.front(true, a.t);
        a.w().wants = vec!["footpaths/step-free"];
        let id = a.ask("CachedPlan", true);
        let (mut came, mut missed) = (vec![], None);
        while missed.is_none() {
            match a.s.next(a.t) {
                Do::Room => a.s.room(true, true),
                Do::Get { id, kept_only: true, .. } => missed = Some(id),
                Do::Get { id, path, .. } if is_of_set(&path) => came.push((id, path)),
                Do::Get { id, path, .. } if path.ends_with(".json") => {
                    a.s.got(id, 200, release(A), "", 0, a.t, a.t);
                }
                Do::Get { id, .. } => a.s.got(id, 200, b"file".to_vec(), "", 0, a.t, a.t),
                Do::Wait(_) => panic!("it does not look for it"),
                _ => {}
            }
        }
        let miss = |a: &mut App| a.s.got(missed.unwrap(), 0, vec![], "", 0, a.t, a.t);
        if !is_first {
            miss(&mut a);
        }
        for (id, path) in came {
            a.disk.push(path);
            a.s.got(id, 200, vec![], "", 0, a.t, a.t);
        }
        if is_first {
            miss(&mut a);
        }
        a.run(1_000);
        assert_eq!(a.told(id, 0).0, "Plan footpaths/step-free live", "{is_first}");
    }
}

#[test]
fn no_live_data_and_live_data_that_is_late() {
    let late = |a: &App, id: u64| matches!(a.said[&id].1, Said::Done { live: false, late: true, .. });
    for method in ["CachedDepartures", "CachedGetTrip"] {
        // (it is waited for as with held rides)
        for (takes, status, is_live, is_late) in
            [(4_000, 200, true, false), (8_000, 200, false, true), (10, 503, false, true), (10, 404, false, false)]
        {
            let mut a = App::open();
            a.w().takes.insert("live/now".into(), takes);
            a.w().says.insert("live/now".into(), (status, "file"));
            let (t, id) = (a.t, a.ask(method, true));
            a.run(4_600);
            let (said, after) = a.told(id, t);
            // By the timetable at least, always.
            assert!(said.starts_with(&method["Cached".len()..]) && after <= HELD, "{said} {after}");
            assert_eq!((said.ends_with(" live"), late(&a, id)), (is_live, is_late), "{takes} {status}");
        }
    }
    // Of another timetable: there is none for this one.
    let mut a = App::open();
    a.w().says.insert("live/now".into(), (200, "other"));
    let id = a.ask("CachedDepartures", true);
    a.run(1_000);
    assert!(!late(&a, id) && a.told(id, 0).0 == "Departures ");
}

#[test]
fn personal_questions_keep_live_data_new() {
    let mut a = App::open();
    a.answer("CachedDepartures", true);
    a.run(LIVE);
    assert_eq!(a.answer("CachedDepartures", true), ("Departures  live".into(), 0));
    assert_eq!(a.times("live/now"), 2);
    a.answer("CachedPlan", true);
    assert_eq!(a.times("live/now"), 2);
}

/// Whatever kept it closed: back in front it looks again, and says how it is.
#[test]
fn back_in_front_it_says_in_each_case_how_it_is() {
    type Cause = (&'static str, fn(&mut World), fn(&mut World), bool);
    let causes: [Cause; 6] = [
        ("storage", |w| w.room = (true, false), |w| w.room = MB_FREE, true),
        ("memory", |w| w.room = (false, true), |w| w.room = MB_FREE, true),
        (
            "format",
            |w| w.release = br#"{"format":3,"release":"00000000000000aa"}"#.to_vec(),
            |w| w.release = release(A),
            true,
        ),
        ("none", |w| _ = w.says.insert("client/release.json".into(), (404, "")), |w| w.says.clear(), true),
        // (the same bad file is not loaded each time)
        ("bad", |w| w.is_base_bad = true, |w| w.is_base_bad = false, false),
        ("bad, another", |w| w.is_base_bad = true, |w| (w.is_base_bad, w.release) = (false, release(B)), true),
    ];
    for (name, cause, over, opens) in causes {
        let mut a = App::new(true);
        cause(&mut a.w());
        a.s.front(true, a.t);
        a.run(8_000);
        let back = |a: &mut App| {
            a.s.front(false, a.t);
            a.run(1_000);
            a.failed = 0;
            a.s.front(true, a.t);
            let id = a.ask("CachedPlan", true);
            a.run(8_000);
            (a.failed > 0, a.told(id, 0).0)
        };
        let (is_said, said) = back(&mut a);
        assert!(is_said && ["None", "Later"].contains(&said.as_str()) && a.state.is_empty(), "{name}: {said}");
        over(&mut a.w());
        let (is_said, said) = back(&mut a);
        assert_eq!((is_said, said.as_str()), if opens { (false, "Plan  live") } else { (true, "None") }, "{name}");
        assert!(a.times("base.bin") <= 2, "{name}");
        // After a while also that.
        a.run(CHECK);
        let (_, said) = back(&mut a);
        assert_eq!(said, "Plan  live", "{name}");
    }
    // Broken twice.
    let mut a = App::open();
    a.w().breaks = true;
    a.answer("Plan", true);
    a.answer("Plan", true);
    a.run(1_000);
    a.w().breaks = false;
    assert_eq!(a.is(), State::Closed);
    for _ in 0..2 {
        a.s.front(false, a.t);
        a.run(0);
        a.failed = 0;
        a.s.front(true, a.t);
        assert_eq!(a.answer("CachedPlan", true).0, "None");
        assert_eq!((a.failed, a.is()), (1, State::Closed));
        // (also without a connection)
        a.w().is_off = true;
    }
    a.w().is_off = false;
    a.run(CHECK);
    a.s.front(false, a.t);
    a.s.front(true, a.t);
    a.run(1_000);
    assert_eq!(a.is(), State::Open);
}

/// The server got another release while the app loaded the timetable of the one before.
#[test]
fn a_timetable_that_is_gone_is_looked_up_once_more() {
    let base = format!("client/{A}/base.bin");
    let mut a = App::new(true);
    a.w().says.insert(base.clone(), (404, ""));
    a.w().takes.insert(base.clone(), 5_000);
    a.s.front(true, a.t);
    let id = a.ask("CachedPlan", true);
    a.run(1_000);
    a.w().release = release(B);
    a.run(5_000);
    assert_eq!((a.failed, a.state.as_slice(), a.told(id, 0).0.as_str()), (0, [State::Open].as_slice(), "Plan  live"));
    assert_eq!((a.times("release.json"), a.times(A), a.times(B)), (2, 1, 1));
    // It is still the same one: it is tried once more, and then said.
    let mut a = App::new(true);
    a.w().says.insert(base, (404, ""));
    a.s.front(true, a.t);
    let id = a.ask("CachedPlan", true);
    a.run(1_000);
    assert_eq!((a.failed, a.state.len(), a.told(id, 0).0.as_str()), (1, 0, "Later"));
    assert_eq!((a.times("release.json"), a.times("base.bin")), (2, 2));
}

#[test]
fn back_in_front_the_app_hears_that_the_timetable_is_loading() {
    for (status, opens) in [(200, true), (0, false)] {
        let mut a = App::new(true);
        let base = format!("client/{A}/base.bin");
        a.w().takes.insert(base.clone(), 60_000);
        a.w().says.insert(base, (status, "file"));
        a.s.front(true, a.t);
        a.run(1_000);
        a.s.front(false, a.t);
        a.run(1_000);
        a.s.front(true, a.t);
        let mut is_told = false;
        for _ in 0..20 {
            match a.s.next(a.t) {
                Do::Room => a.s.room(true, true),
                Do::Get { id, path, .. } if path.ends_with("base.bin") => {
                    is_told = true;
                    a.coming.push((a.base.as_ref().unwrap().1, id, status, b"file".to_vec()));
                }
                Do::Get { id, .. } => a.s.got(id, 200, release(A), "", 0, a.t, a.t),
                Do::Wait(_) => break,
                _ => {}
            }
        }
        assert!(is_told);
        a.failed = 0;
        a.run(60_000);
        assert_eq!((a.state.contains(&State::Open), a.failed, a.times("base.bin")), (opens, !opens as usize, 1));
    }
}

/// The newest release is no good: the one of before goes on meanwhile, where it is still here and not over.
#[test]
fn the_timetable_of_before_goes_on_while_a_newer_one_is_no_good() {
    let base = |r: &str| format!("client/{r}/base.bin");
    // (unpacked; only its file; nothing of it; over)
    for (is_unpacked, is_file, is_over) in
        [(true, false, false), (false, true, false), (false, false, false), (true, true, true)]
    {
        let goes_on = (is_unpacked || is_file) && !is_over;
        let mut a = App::open();
        if !is_unpacked {
            a.w().kept.clear();
        }
        if is_file {
            a.disk.push(base(A));
        }
        (a.w().release, a.w().bad_release, a.w().is_over) = (release(B), Some(B), is_over);
        a.run(CHECK);
        a.ask("Plan", false);
        a.run(5_000);
        for _ in 0..3 {
            let about = format!("{is_unpacked} {is_file} {is_over}");
            assert_eq!(a.is(), if goes_on { State::Open } else { State::Closed }, "{about}");
            assert_eq!(a.answer("CachedPlan", true).0, if goes_on { "Plan  live" } else { "None" }, "{about}");
            // B is not loaded again and again, and A not at all.
            assert_eq!((a.times(&base(B)), a.times(&base(A))), (1, 1), "{about}");
            a.s.front(false, a.t);
            a.run(1_000);
            a.failed = 0;
            a.s.front(true, a.t);
            a.run(5_000);
            assert_eq!(a.failed, !goes_on as usize, "{about}");
        }
        assert_eq!(a.dropped, [base(B)]);
        // Nothing of A was tidied away, and another start begins with it.
        assert!(!a.noted.iter().any(|n| n.contains(B)));
        // After a while the newer one is tried again.
        a.w().bad_release = None;
        a.run(CHECK);
        a.s.front(false, a.t);
        a.s.front(true, a.t);
        a.run(5_000);
        assert_eq!((a.is(), a.s.release.as_deref(), a.times(&base(B))), (State::Open, Some(B), 2));
    }
    // Another start, with A noted: it is not said that it is closed.
    let mut a = App::with(true, Some(std::str::from_utf8(&release(A)).unwrap()), false);
    (a.w().release, a.w().bad_release, a.w().kept) = (release(B), Some(B), vec![A.into()]);
    a.s.front(true, a.t);
    a.run(5_000);
    assert_eq!((a.is(), a.s.release.as_deref(), a.failed), (State::Open, Some(A), 0));
    // It sleeps and wakes as ever.
    a.run(SLEEP);
    a.answer("CachedPlan", true);
    assert_eq!((a.is(), a.failed, a.times(&base(B))), (State::Open, 0, 1));
}

#[test]
fn a_slow_connection_gets_the_timetable_too() {
    let mut a = App::new(true);
    a.w().takes.insert(format!("client/{A}/base.bin"), 20 * 60_000);
    a.s.front(true, a.t);
    a.run(21 * 60_000);
    assert_eq!((a.is(), a.times("base.bin")), (State::Open, 1));
    // The app says when nothing came for a while.
    let mut a = App::new(true);
    a.w().says.insert(format!("client/{A}/base.bin"), (0, ""));
    a.s.front(true, a.t);
    a.run(1_000);
    assert_eq!((a.failed, a.state.len()), (1, 0));
}

/// The first minute after the app was installed.
#[test]
fn a_private_question_waits_for_the_timetable() {
    let mut a = App::new(true);
    a.w().takes.insert("client/release.json".into(), 3_000);
    a.w().takes.insert(format!("client/{A}/base.bin"), 20_000);
    a.w().wants = vec!["ground/1"];
    a.s.front(true, a.t);
    let (t, trip, other) = (a.t, a.ask("CachedPlan", true), a.ask("CachedRefresh", true));
    a.run(1_000);
    assert!(a.said.is_empty());
    a.run(30_000);
    assert_eq!(a.told(trip, t).0, "estimated  live");
    assert_eq!(a.told(other, t), ("Later".into(), WAITS));
    // It takes longer than anybody waits.
    let mut a = App::new(true);
    a.w().takes.insert(format!("client/{A}/base.bin"), 100_000);
    a.s.front(true, a.t);
    let (t, trip) = (a.t, a.ask("CachedPlan", true));
    a.run(101_000);
    assert_eq!((a.told(trip, t), a.is()), (("Later".into(), TRIP_WAITS), State::Open));
    // There is no connection: later, at once from the second time on.
    let mut a = App::new(true);
    a.w().is_off = true;
    a.s.front(true, a.t);
    assert_eq!(a.answer("CachedPlan", true).0, "Later");
    assert_eq!(a.answer("CachedPlan", true), ("Later".into(), 0));
    // The server has nothing for this program, or there is no room: that does not pass.
    let mut a = App::new(true);
    a.w().release = br#"{"format":3,"release":"00000000000000aa"}"#.to_vec();
    a.s.front(true, a.t);
    assert_eq!(a.answer("CachedPlan", true).0, "None");
    assert_eq!(a.answer("CachedPlan", true).0, "None");
    for room in [(true, false), (false, true)] {
        let mut a = App::new(true);
        a.w().room = room;
        a.s.front(true, a.t);
        assert_eq!(a.answer("CachedPlan", true).0, "None");
    }
}

#[test]
fn a_trip_goes_without_the_map_but_not_without_what_else_there_is() {
    let mut a = App::open();
    a.asked.clear();
    // A kept piece that is no good, and learned times that do not come.
    a.disk.push(format!("client/{A}/ground/1.bin"));
    (a.w().wants, a.w().bad) = (vec!["ground/1"], Some("ground/1"));
    assert_eq!(a.answer("CachedPlan", true).0, "estimated  live");
    assert_eq!(a.dropped, [format!("client/{A}/ground/1.bin")]);
    a.w().bad = None;
    a.disk.push(format!("client/{A}/ground/2.bin"));
    a.w().wants = vec!["ground/2", "live/profiles"];
    a.w().says.insert("live/profiles".into(), (503, ""));
    assert_eq!(a.answer("CachedPlan", true).0, "Plan ground/2,live/profiles live");
    assert_eq!(a.times("ground"), 0);
}

#[test]
fn cached_questions_do_not_download_a_replacement_if_the_engine_breaks() {
    for (method, _) in CACHED {
        let mut a = App::open();
        a.asked.clear();
        a.w().breaks = true;
        assert_eq!(a.answer(method, true).0, "Later");
        assert_eq!(a.asked, ["live/now"]);
        assert_eq!(a.is(), State::Closed);
    }
}

#[test]
fn category_tiles_need_no_vehicle_feed_and_missing_ones_do_not_expire_the_release() {
    for status in [200, 404] {
        let mut a = App::open();
        let path = "client/00000000000000aa/kinds/938_99.bin";
        a.w().wants = vec!["kinds/938_99"];
        a.w().says.insert(path.into(), (status, "data"));
        let answer = a.answer("Search", true);
        assert_eq!(answer.0, if status == 404 { "None" } else { "Search kinds/938_99" });
        assert_eq!(a.asked[2..], [path]);
    }
}

#[test]
fn missing_optional_suggestion_uses_text_shards_even_during_cold_start() {
    for status in [0, 404, 503] {
        let mut a = App::new(true);
        a.s.front(true, a.t);
        let page = format!("client/{A}/suggest/1.bin");
        a.w().wants = vec!["suggest/1", "search/a"];
        a.w().says.insert(page.clone(), (status, ""));
        assert_eq!(a.answer("Search", true).0, "Search search/a");
        assert_eq!(a.asked[2..], [page, format!("client/{A}/search/a.bin")]);
        assert_eq!(a.is(), State::Open);
    }
}

#[test]
fn timetable_cannot_substitute_for_live_vehicle_or_refresh_data() {
    for method in ["Vehicles", "CachedVehicles", "Refresh", "CachedRefresh"] {
        let mut a = App::open();
        a.w().says.insert("live/now".into(), (404, ""));
        assert_eq!(a.answer(method, true).0, "None", "{method}");
    }
}

#[test]
fn loads_what_a_question_wants() {
    let mut a = App::open();
    assert_eq!(a.asked, ["client/release.json", "client/00000000000000aa/base.bin"]);
    assert_eq!(a.noted, [r#"{"format":2,"release":"00000000000000aa"}"#]);
    a.w().wants = vec!["ground/1", "live/profiles", "occupancy/20451"];
    a.w().says.insert("live/occupancy/20451".into(), (404, ""));
    assert_eq!(a.answer("Plan", false).0, "Plan ground/1,live/profiles,occupancy/20451 live");
    let asked = ["live/now", "client/00000000000000aa/ground/1.bin", "live/profiles", "live/occupancy/20451"];
    assert_eq!(a.asked[2..], asked);
    // Unsupported files and failed downloads are local misses.
    a.w().wants = vec![kante_search::near::OUTSIDE_COVERAGE];
    assert_eq!(a.answer("Search", false).0, "None");
    a.w().wants = vec!["ground/2"];
    a.w().says.insert("client/00000000000000aa/ground/2.bin".into(), (503, ""));
    assert_eq!(a.answer("Plan", false).0, "None");
    assert_eq!(a.w().given_up, 2);
}

#[test]
fn not_more_files_at_a_time_than_it_should() {
    let mut a = App::open();
    let names: Vec<&'static str> = (0..60).map(|n| &*Box::leak(format!("ground/{n}").into_boxed_str())).collect();
    a.w().wants = names;
    a.ask("Plan", true);
    a.run(5);
    assert_eq!(a.times("ground"), 0); // (the live data first)
    a.run(10);
    assert_eq!(a.times("ground"), 24);
    a.run(100);
    assert_eq!((a.times("ground"), a.said.len()), (60, 1));
}

#[test]
fn live_data_is_as_old_as_when_it_came() {
    let mut a = App::open();
    assert_eq!(a.answer("Plan", false).0, "Plan  live");
    a.run(10_000);
    a.answer("Plan", false);
    assert_eq!(a.times("live/now"), 1);
    // Hardly older than it may be: asked for, but not waited for.
    a.run(20_000);
    a.w().takes.insert("live/now".into(), 500);
    assert_eq!(a.answer("Plan", false), ("Plan  live".into(), 0));
    assert_eq!(a.times("live/now"), 2);
    // It comes while a long question is at work, and is not newer for that; the server's clock has gone on.
    a.run(30_000);
    (a.w().etag, a.w().wants) = ("b", vec!["ground/1"]);
    a.w().takes.insert("client/00000000000000aa/ground/1.bin".into(), 20_500);
    let t = a.t;
    let long = a.ask("Plan", false);
    a.run(20_600);
    assert_eq!(a.told(long, t).1, 20_500);
    assert_eq!(a.w().clock, Some(5_020));
    assert_eq!(a.t - a.s.live.came, 20_100);
}

#[test]
fn one_request_that_fails_does_not_take_the_delays_away() {
    [503, 429].into_iter().for_each(delays_stay_after);
}
fn delays_stay_after(status: u32) {
    let mut a = App::open();
    a.answer("Plan", false);
    a.w().says.insert("live/now".into(), (status, ""));
    a.run(39_000);
    assert_eq!(a.answer("Plan", false).0, "Plan  live");
    assert_eq!(a.answer("Plan", false).0, "Plan  live");
    assert_eq!(a.times("live/now"), 2);
    // After a minute they are old.
    a.run(20_000);
    assert_eq!(a.answer("Plan", false).0, "None");
    assert_eq!(a.answer("Plan", true).0, "Plan ");
    let tried = a.times("live/now");
    assert_eq!(a.answer("Plan", false), ("None".into(), 0));
    assert_eq!(a.times("live/now"), tried);
    a.w().says.clear();
    a.run(15_000);
    assert_eq!(a.answer("Plan", false).0, "Plan  live");
}

#[test]
fn without_a_server_live_data_is_not_waited_for_long() {
    let mut a = App::open();
    a.w().takes.insert("live/now".into(), 4_000);
    assert_eq!(a.answer("Plan", true), ("Plan ".into(), 700));
    // Too old is none, also while the new is on its way.
    a.run(5_000);
    assert_eq!(a.answer("Plan", false).0, "Plan  live");
    a.run(61_000);
    a.w().is_off = true;
    assert_eq!(a.answer("Plan", true), ("Plan ".into(), 700));
}

#[test]
fn a_private_trip_without_the_map_is_estimated_and_a_walk_is_not() {
    let mut a = App::open();
    a.asked.clear();
    for wants in [vec!["ground/1"], vec!["near/3", "ground/2"], vec![kante_search::near::OUTSIDE_COVERAGE]] {
        a.w().wants = wants;
        assert_eq!(a.answer("CachedPlan", false).0, "estimated  live");
        assert_eq!(a.answer("CachedWalk", false).0, "None");
    }
    assert_eq!(a.asked, ["live/now"]);
}

#[test]
fn without_a_server_a_known_trip_needs_no_map() {
    let mut a = App::open();
    a.run(61_000);
    a.w().is_off = true;
    for wants in [vec!["ground/1", "ground/2"], vec![kante_search::near::OUTSIDE_COVERAGE]] {
        a.w().wants = wants;
        a.w().is_known = false;
        assert_eq!(a.answer("Plan", true).0, "None");
        a.w().is_known = true;
        assert_eq!(a.answer("Plan", true).0, "roughly");
        // (a server that is there knows the ways)
        assert_eq!(a.answer("Plan", false).0, "None");
        assert_eq!(a.answer("Reach", true).0, "None");
    }
    // One of the files is there, and the other is not.
    (a.w().is_off, a.w().wants) = (false, vec!["ground/1", "ground/2"]);
    a.w().says.insert("client/00000000000000aa/ground/2.bin".into(), (0, ""));
    assert_eq!(a.answer("Plan", true), ("roughly".into(), 10));
}

#[test]
fn a_question_that_can_go_does_not_wait_for_one_that_cannot() {
    let mut a = App::open();
    a.w().takes.insert("live/now".into(), 3_000);
    let first = a.ask("Plan", false);
    a.run(100);
    let (t, alone) = (a.t, a.ask("Departures", true));
    a.run(800);
    assert_eq!(a.told(alone, t), ("Departures ".into(), 700));
    a.run(3_000);
    assert_eq!(a.told(first, t).0, "Plan  live");
}

#[test]
fn live_data_of_another_timetable_is_a_hint() {
    let mut a = App::open();
    a.run(61_000);
    a.w().says.insert("live/now".into(), (200, "other"));
    a.w().release = release(B);
    assert_eq!(a.answer("Plan", false).0, "None");
    a.w().says.clear();
    a.run(15_000);
    assert_eq!((a.s.release.as_deref(), a.is()), (Some(B), State::Open));
    assert_eq!(a.answer("Plan", false).0, "Plan  live");
}

#[test]
fn rests_then_sleeps_and_wakes_with_the_next_question() {
    let mut a = App::open();
    a.w().wants = vec!["ground/1"];
    a.answer("Plan", false);
    a.run(3_000);
    assert_eq!(a.w().rested, 0);
    a.run(2_000);
    assert_eq!((a.w().rested, a.is()), (1, State::Open));
    a.run(60_000);
    assert_eq!((a.w().rested, a.is(), a.s.core.is_none()), (1, State::Asleep, true));
    // (nothing is asked of the server for that)
    let asked = a.asked.len();
    assert_eq!(a.answer("Plan", false).0, "Plan ground/1 live");
    assert_eq!((a.is(), a.asked.len() - asked, a.w().opened), (State::Open, 2, 2));
    // Not for something that may never be asked for.
    a.run(70_000);
    a.s.prepare(vec![], false, a.t);
    a.run(1_000);
    assert_eq!(a.is(), State::Asleep);
    a.s.prepare(vec![], true, a.t);
    a.run(1_000);
    assert_eq!(a.is(), State::Open);
    // Without a connection as well.
    a.run(70_000);
    a.w().is_off = true;
    assert_eq!(a.answer("Plan", true).0, "None"); // (`ground/1` is not kept by this app)
    a.w().wants.clear();
    a.run(70_000);
    assert_eq!(a.answer("Plan", true).0, "Plan ");
}

#[test]
fn where_sleeping_gives_nothing_back_it_only_says_so() {
    let mut a = App::new(false);
    a.s.front(true, a.t);
    a.run(200_000);
    assert_eq!((a.quiet, a.w().rested, a.is()), (1, 1, State::Open));
    a.answer("Plan", false);
    a.run(100_000);
    assert_eq!((a.quiet, a.w().opened), (2, 1));
}

#[test]
fn what_it_unpacked_is_gone_when_it_wakes() {
    let mut a = App::open();
    a.run(70_000);
    a.w().kept.clear();
    assert_eq!(a.answer("Plan", false).0, "Plan  live");
    assert_eq!(a.times("base.bin"), 2);
    a.run(70_000);
    a.w().room = (false, true);
    assert_eq!(a.answer("Plan", false).0, "None");
    assert_eq!(a.is(), State::Closed);
}

#[test]
fn memory_is_short() {
    let mut a = App::open();
    a.answer("Plan", false);
    a.s.memory_is_short(a.t);
    a.run(1_000);
    assert_eq!((a.w().rested, a.is()), (1, State::Open));
    a.s.memory_is_short(a.t);
    a.run(1_000);
    assert_eq!(a.is(), State::Closed);
    a.s.again(true, a.t);
    assert_eq!(a.answer("Plan", false).0, "None");
    assert_eq!(a.is(), State::Closed);
    a.s.front(true, a.t);
    a.run(100);
    assert_eq!(a.is(), State::Open);
}

#[test]
fn locked_phone_refreshes_held_rides_without_exposing_them_or_keeping_the_engine() {
    let mut a = App::open();
    a.s.front(false, a.t);
    a.asked.clear();
    let first = a.ask("CachedRefresh", true);
    let second = a.ask("CachedRefresh", true);
    assert_eq!(a.answer("CachedPlan", true).0, "None");
    for id in [first, second] {
        assert_eq!(a.told(id, 0).0, "Refresh  live");
    }
    assert_eq!(a.asked, ["live/now"]);
    assert_eq!(a.is(), State::Closed);
    assert!(a.s.core.is_none());
    a.asked.clear();
    a.w().kept.clear();
    assert_eq!(a.answer("CachedRefresh", true).0, "None");
    assert!(a.asked.is_empty());
    a.w().kept.push(A.into());
    a.s.memory_is_short(a.t);
    a.s.memory_is_short(a.t);
    assert_eq!(a.answer("CachedRefresh", true).0, "None");
    assert!(a.asked.is_empty());
}

#[test]
fn a_locked_phone_hears_of_delays_though_it_cannot_read_the_lines() {
    let mut a = with_lines(3, "shapes/1", |_| {});
    a.s.front(false, a.t);
    a.lines_asked();
    for _ in 0..3 {
        assert_eq!(a.answer("CachedRefresh", true).0, "Refresh  live");
        a.run(30_000);
    }
    assert!(a.lines_asked().is_empty());
    // In front they are wanted.
    a.s.front(true, a.t);
    a.run(100);
    assert_eq!(a.answer("CachedRefresh", true).0, "Refresh shapes/1 live");
}

#[test]
fn held_rides_wait_for_live_data_that_is_slow() {
    for is_locked in [true, false] {
        for (takes, expected) in
            [(650, "Refresh  live"), (1_500, "Refresh  live"), (3_500, "Refresh  live"), (8_000, "None")]
        {
            let mut a = App::open();
            a.run(61_000);
            a.w().takes.insert("live/now".into(), takes);
            if is_locked {
                a.s.front(false, a.t);
            }
            let (t, id) = (a.t, a.ask("CachedRefresh", true));
            a.run(10_000);
            let (said, after) = a.told(id, t);
            assert_eq!(said, expected, "locked {is_locked}, {takes} ms");
            assert!(after <= HELD, "{after}");
        }
    }
}

#[test]
fn locked_while_it_opens_or_short_of_memory_held_rides_are_heard_of_later() {
    let noted = r#"{"format":2,"release":"00000000000000aa"}"#;
    let mut a = App::with(true, Some(noted), false);
    a.w().kept = vec![A.into()];
    a.s.front(true, a.t);
    a.s.front(false, a.t);
    assert_eq!(a.answer("CachedRefresh", true).0, "Refresh  live");
    a.s.memory_is_short(a.t);
    a.s.memory_is_short(a.t);
    assert_eq!(a.answer("CachedRefresh", true).0, "None");
    a.run(SHORT);
    assert_eq!(a.answer("CachedRefresh", true).0, "Refresh  live");
    assert_eq!((a.is(), a.times("base.bin")), (State::Closed, 0));
    // Where there was no timetable yet none is loaded.
    let mut a = App::new(true);
    a.s.front(true, a.t);
    a.s.front(false, a.t);
    a.run(1_000);
    assert_eq!(a.answer("CachedRefresh", true).0, "Later");
    assert_eq!(a.times("base.bin"), 0);
}

#[test]
fn in_the_background_it_is_closed() {
    let mut a = App::open();
    a.w().wants = vec!["ground/1"];
    a.w().takes.insert("client/00000000000000aa/ground/1.bin".into(), 5_000);
    let (one, two) = (a.ask("Plan", false), a.ask("Plan", false));
    a.run(100);
    a.s.front(false, a.t);
    a.run(0);
    assert_eq!((a.told(one, 0).0, a.told(two, 0).0, a.is()), ("None".into(), "None".into(), State::Closed));
    a.run(10_000);
    // Back again: at once, with what is there.
    a.w().is_off = true;
    a.s.front(true, a.t);
    a.run(0);
    assert_eq!((a.is(), a.times("release.json")), (State::Open, 1));
}

#[test]
fn another_start_needs_no_server() {
    let mut a = App::with(true, Some(r#"{"release": "00000000000000aa", "feed":"x", "format":2}"#), false);
    (a.w().is_off, a.w().kept) = (true, vec![A.into()]);
    a.s.front(true, a.t);
    let private = a.ask("CachedPlan", true);
    // Who asks before it is open waits for it, if there is no server to ask.
    let (one, other) = (a.ask("Plan", true), a.ask("Plan", false));
    a.run(10);
    assert_eq!((a.is(), a.told(one, a.t).0, a.told(other, a.t).0), (State::Open, "Plan ".into(), "None".into()));
    assert_eq!(a.told(private, a.t).0, "Plan ");
    // It does not open: he is told so.
    let mut a = App::with(true, Some(r#"{"format":2,"release":"00000000000000aa"}"#), false);
    a.w().is_off = true;
    a.s.front(true, a.t);
    let one = a.ask("Plan", true);
    a.run(1_000);
    assert_eq!((a.state.len(), a.told(one, a.t).0), (0, "None".into()));
    // Nothing of another format, or that is none.
    for noted in [r#"{"format":1,"release":"00000000000000aa"}"#, r#"{"format":2,"release":"../../etc"}"#, "<html>", ""]
    {
        let mut a = App::with(true, Some(noted), true);
        a.w().is_off = true;
        a.s.front(true, a.t);
        a.run(10_000);
        assert_eq!((a.state.len(), a.w().opened), (0, 0));
    }
}

#[test]
fn in_the_place_of_another_one_it_is_asked_at_once() {
    let mut a = App::with(false, Some(r#"{"format":2,"release":"00000000000000aa"}"#), true);
    a.w().is_off = true;
    a.w().kept = vec![A.into()];
    a.s.front(true, a.t);
    assert_eq!(a.answer("Plan", true).0, "Plan ");
    assert_eq!(a.times("release.json"), 0);
    a.w().is_off = false;
    a.run(70_000);
    a.answer("Plan", false);
    assert_eq!(a.times("release.json"), 1);
}

#[test]
fn takes_the_new_release_and_the_old_one_answers_until_then() {
    let mut a = App::open();
    a.w().release = release(B);
    a.w().takes.insert("client/00000000000000bb/base.bin".into(), 5_000);
    a.run(31 * 60_000);
    assert_eq!(a.answer("Plan", false).0, "Plan  live");
    a.run(2_000);
    assert_eq!((a.answer("Plan", false).0, a.s.release.as_deref()), ("Plan  live".into(), Some(A)));
    a.run(5_000);
    assert_eq!((a.answer("Plan", false).0, a.s.release.as_deref()), ("Plan  live".into(), Some(B)));
    assert_eq!((a.w().opened, a.noted.len()), (3, 2)); // (it slept before)
    assert_eq!(a.state, [State::Open, State::Asleep, State::Open, State::Open], "told of each");
}

#[test]
fn the_one_of_last_time_is_gone_everywhere() {
    let mut a = App::with(false, Some(r#"{"format":2,"release":"00000000000000aa"}"#), false);
    a.w().release = release(B);
    a.w().says.insert("client/00000000000000aa/base.bin".into(), (404, ""));
    a.s.front(true, a.t);
    // The server's newest is known before the old one is tried.
    let mut id = 0;
    loop {
        match a.s.next(a.t) {
            Do::Get { id: n, .. } => id = n,
            Do::Room => break a.s.room(true, true),
            _ => {}
        }
    }
    a.s.got(id, 200, release(B), "", 0, a.t, a.t);
    a.run(100);
    assert_eq!((a.state.as_slice(), a.failed, a.s.release.as_deref()), ([State::Open].as_slice(), 0, Some(B)));
}

#[test]
fn a_server_that_has_nothing_is_not_asked_all_the_time() {
    for says in [(404, ""), (200, r#"{"format":3,"release":"00000000000000aa"}"#)] {
        let mut a = App::new(true);
        a.w().says.insert("client/release.json".into(), says);
        for _ in 0..5 {
            a.s.front(true, a.t);
            assert_eq!(a.answer("Plan", false).0, "None");
            a.s.again(true, a.t);
            a.run(100_000);
            a.s.front(false, a.t);
        }
        // (once each time that the app comes to the front)
        assert_eq!((a.asked.len(), a.w().opened), (5, 0));
        a.run(30 * 60_000);
        a.w().says.clear();
        a.s.front(true, a.t);
        a.run(100);
        assert_eq!(a.is(), State::Open);
    }
}

#[test]
fn opened_later_where_it_could_not_be_at_the_start() {
    let mut a = App::new(true);
    a.w().is_off = true;
    a.s.front(true, a.t);
    a.run(1_000);
    a.w().is_off = false;
    assert_eq!(a.answer("Plan", false).0, "None");
    a.run(1_000);
    assert!(a.state.is_empty() && a.failed == 1 && a.times("release.json") == 1); // (not with every question)
    a.s.again(true, a.t);
    a.run(100);
    assert_eq!(a.is(), State::Open);
    // The page of a network that wants a sign-in is no release.
    a.w().release = b"<html>".to_vec();
    a.run(31 * 60_000);
    assert_eq!(a.answer("Plan", false).0, "Plan  live");
    assert_eq!(a.w().opened, 2);
}

#[test]
fn a_bad_timetable_or_no_storage() {
    let mut a = App::new(true);
    a.w().is_base_bad = true;
    a.s.front(true, a.t);
    a.run(1_000);
    assert_eq!(a.dropped, ["client/00000000000000aa/base.bin"]);
    for _ in 0..10 {
        a.run(61_000);
        a.s.again(true, a.t);
        a.ask("Plan", false);
    }
    assert_eq!((a.times("base.bin"), a.state.len()), (1, 0));
    let mut a = App::new(true);
    a.w().room = (true, false);
    a.s.front(true, a.t);
    a.run(1_000);
    assert_eq!((a.times("base.bin"), a.w().opened), (0, 0));
    // What is unpacked already needs none.
    let mut a = App::with(true, Some(r#"{"format":2,"release":"00000000000000aa"}"#), false);
    (a.w().room, a.w().kept) = ((true, false), vec![A.into()]);
    a.s.front(true, a.t);
    a.run(1_000);
    assert_eq!(a.is(), State::Open);
}

#[test]
fn what_broke_is_not_used_again() {
    let mut a = App::open();
    a.w().breaks = true;
    let (one, two) = (a.ask("Plan", true), a.ask("Plan", true));
    a.run(0);
    a.run(11);
    a.w().breaks = false;
    a.run(100);
    assert_eq!((a.told(one, 0).0, a.told(two, 0).0), ("None".into(), "None".into()));
    assert_eq!((a.is(), a.opened_and_misused()), (State::Open, (2, 0)));
    assert_eq!(a.answer("Plan", false).0, "Plan  live");
    // Soon after once more: it is left alone for a while.
    a.w().breaks = true;
    a.run(6_000);
    a.w().breaks = false;
    for _ in 0..5 {
        a.run(61_000);
        a.s.again(true, a.t);
    }
    assert_eq!((a.is(), a.opened_and_misused()), (State::Closed, (2, 0)));
    a.run(30 * 60_000);
    a.s.again(false, a.t);
    a.run(100);
    assert_eq!(a.is(), State::Open);
}

#[test]
fn a_file_that_is_no_good_is_not_kept() {
    let mut a = App::open();
    a.w().wants = vec!["ground/1"];
    a.w().says.insert("client/00000000000000aa/ground/1.bin".into(), (200, "bad"));
    assert_eq!(a.answer("Plan", false).0, "None");
    assert_eq!(a.dropped, ["client/00000000000000aa/ground/1.bin"]);
    a.w().says.clear();
    assert_eq!(a.answer("Plan", false).0, "Plan ground/1 live");
}

#[test]
fn what_nobody_waits_for_stops_and_what_is_on_its_way_is_not_asked_for_twice() {
    let mut a = App::open();
    a.w().wants = vec!["ground/1"];
    a.w().takes.insert("client/00000000000000aa/ground/1.bin".into(), 2_000);
    let first = a.ask("Plan", false);
    a.run(100);
    a.s.cancel(first, a.t);
    let (t, second) = (a.t, a.ask("Plan", false));
    a.run(3_000);
    assert_eq!(a.told(second, t), ("Plan ground/1 live".into(), 1_910));
    assert_eq!((a.times("ground"), a.said.len(), a.w().given_up), (1, 1, 1));
    // Also what is got ready gives way.
    a.w().wants = vec!["ground/3"];
    a.w().takes.insert("client/00000000000000aa/ground/3.bin".into(), 2_000);
    a.s.prepare(vec![], true, a.t);
    a.run(100);
    a.w().wants.clear();
    let before = a.answer("Departures", false).1;
    assert_eq!(before, 0);
    // A file that never comes is not waited for for ever.
    a.w().wants = vec!["ground/2"];
    a.w().takes.insert("client/00000000000000aa/ground/2.bin".into(), i64::MAX / 4);
    let (t, id) = (a.t, a.ask("Plan", false));
    a.run(40_000);
    assert_eq!(a.told(id, t), ("None".into(), 30_000));
}

/// The server was quicker: the next time there may be none.
#[test]
fn the_files_of_a_trip_are_loaded_also_when_nobody_waits_for_it() {
    let ground = |a: &mut App, n: &'static str, takes: i64| {
        a.w().takes.insert(format!("client/{A}/{n}.bin"), takes);
        a.w().wants.push(n);
    };
    let mut a = App::open();
    a.w().wants = vec!["ground/1"];
    let id = a.ask("Plan", false);
    a.run(0);
    a.s.cancel(id, a.t);
    // (only the next round says that this is needed too)
    a.run(5);
    ground(&mut a, "ground/2", 1_000);
    a.run(100);
    assert_eq!(a.times("ground"), 2);
    // Whoever asks comes first, and then it goes on: what it had asked for is not asked for again.
    a.w().wants.clear();
    let (t, id) = (a.t, a.ask("Departures", false));
    a.until_told(id);
    assert_eq!(a.told(id, t).1, 0);
    a.w().wants = vec!["ground/1", "ground/2", "ground/3"];
    a.run(5_000);
    assert_eq!((a.times("ground/2"), a.times("ground/3"), a.said.len()), (1, 1, 1));
    // Also when it had still waited for live data; but only of the last one, and of nothing else.
    a.run(61_000);
    a.w().takes.insert("live/now".into(), 500);
    let (one, two) = (a.ask("Plan", false), a.ask("GetTrip", false));
    a.run(100);
    a.s.cancel(one, a.t);
    a.s.cancel(two, a.t);
    a.w().wants = vec!["ground/4"];
    a.run(5_000);
    assert_eq!((a.times("ground/4"), a.said.len()), (1, 1));
    let id = a.ask("GetTrip", false);
    a.w().wants = vec!["ground/5"];
    a.run(0);
    a.s.cancel(id, a.t);
    a.w().wants = vec!["ground/6"];
    a.run(5_000);
    assert_eq!(a.times("ground/6"), 0);
    // Then it sleeps as ever; in the background nothing is loaded.
    a.run(61_000);
    assert_eq!(a.is(), State::Asleep);
    let id = a.ask("Plan", false);
    a.s.cancel(id, a.t);
    a.s.front(false, a.t);
    a.w().wants = vec!["ground/7"];
    a.run(5_000);
    assert_eq!((a.times("ground/7"), a.is()), (0, State::Closed));
}

/// (the server answered it)
#[test]
fn a_trip_that_is_only_loaded_is_in_nobodys_way_and_is_not_forgotten() {
    let mut a = App::open();
    // A question that came while the trip was at work.
    a.w().wants = vec!["ground/1"];
    a.w().takes.insert(format!("client/{A}/ground/1.bin"), 10_000);
    let trip = a.ask("Plan", false);
    a.run(20);
    let (t, id) = (a.t, a.ask("Departures", false));
    a.run(20);
    a.w().wants.clear();
    a.s.cancel(trip, a.t);
    a.run(0);
    assert_eq!(a.told(id, t).1, 20);
    a.w().wants = vec!["ground/2"];
    a.run(1_000);
    // One that was answered by the server while there was no live data here.
    a.run(61_000);
    a.w().says.insert("live/now".into(), (503, ""));
    a.w().wants = vec!["ground/3"];
    assert_eq!(a.answer("Plan", false).0, "None");
    a.run(5_000);
    assert_eq!(a.times("ground/3"), 1);
    // One that was answered before the engine had woken up.
    a.run(61_000);
    assert_eq!(a.is(), State::Asleep);
    a.w().wants = vec!["ground/4"];
    let id = a.ask("Plan", false);
    a.s.cancel(id, a.t);
    a.run(5_000);
    assert_eq!((a.times("ground/4"), a.is()), (1, State::Open));
    a.run(61_000);
    assert_eq!(a.is(), State::Asleep);
}

#[test]
fn the_next_release_is_not_followed_by_the_old_one() {
    let mut a = App::open();
    a.w().release = release(B);
    a.w().takes.insert("client/00000000000000bb/base.bin".into(), 100_000);
    a.run(31 * 60_000);
    a.answer("Plan", false);
    // The old one stays until then, however quiet it is.
    a.run(80_000);
    assert_eq!((a.is(), a.answer("Plan", false).0), (State::Open, "Plan  live".into()));
    a.run(60_000);
    assert_eq!((a.noted.len(), a.s.release.as_deref()), (2, Some(B)));
}

#[test]
fn the_next_release_needs_memory_too() {
    let mut a = App::open();
    a.run(31 * 60_000);
    a.w().release = release(B);
    a.w().room = (true, true);
    a.w().takes.insert("client/00000000000000bb/base.bin".into(), 5_000);
    a.answer("Plan", false);
    let opened = a.w().opened;
    a.w().room = (false, true);
    a.run(10_000);
    assert_eq!((a.is(), a.w().opened), (State::Closed, opened));
}

#[test]
fn storage_that_was_used_up_meanwhile() {
    let mut a = App::new(true);
    a.w().takes.insert("client/00000000000000aa/base.bin".into(), 5_000);
    a.s.front(true, a.t);
    a.run(1_000);
    a.w().room = (true, false);
    a.run(5_000);
    assert_eq!((a.state.len(), a.w().opened, a.times("base.bin")), (0, 0, 1));
}

#[test]
fn what_is_on_its_way_for_others_does_not_hold_up_a_question() {
    let mut a = App::open();
    let names: Vec<&'static str> = (0..30).map(|n| &*Box::leak(format!("ground/{n}").into_boxed_str())).collect();
    for n in &names {
        a.w().takes.insert(format!("client/{A}/{n}.bin"), 20_000);
    }
    a.w().wants = names;
    let first = a.ask("Plan", false);
    a.run(100);
    a.s.cancel(first, a.t);
    a.w().wants = vec!["near/1"];
    assert_eq!(a.answer("Plan", false), ("Plan near/1 live".into(), 10));
}

#[test]
fn a_name_that_is_no_file() {
    let mut a = App::open();
    for name in ["../../etc/x", "/x", "ground//1", "ground/", "a b", ".x", ""] {
        a.w().wants = vec![name];
        assert_eq!(a.answer("Plan", false).0, "None");
    }
    assert_eq!(a.times("client/"), 2);
}

#[test]
fn an_answer_says_what_it_was_made_of() {
    let mut a = App::open();
    a.answer("Plan", false);
    a.run(30_000);
    a.w().wants = vec!["ground/1", "live/profiles"];
    a.w().takes.insert("client/00000000000000aa/ground/1.bin".into(), 500);
    a.w().says.insert("live/now".into(), (404, ""));
    // (told checks that it says so if it is live)
    assert_eq!(a.answer("Plan", false).0, "Plan ground/1,live/profiles live");
    a.w().wants = vec![];
    assert_eq!(a.answer("Plan", false).0, "None");
}

#[test]
fn a_bad_timetable_comes_once() {
    let mut a = App::with(true, Some(r#"{"format":2,"release":"00000000000000aa"}"#), false);
    a.w().is_base_bad = true;
    a.w().takes.insert("client/release.json".into(), 500);
    a.w().takes.insert("client/00000000000000aa/base.bin".into(), 1_000);
    a.s.front(true, a.t);
    a.run(29 * 60_000);
    a.s.again(true, a.t);
    a.run(5_000);
    assert_eq!(a.times("base.bin"), 1);
}

#[test]
fn not_the_timetable_of_last_time_first() {
    let noted = Some(r#"{"format":2,"release":"00000000000000aa"}"#);
    let mut a = App::with(true, noted, false);
    a.w().release = release(B);
    a.w().takes.insert("client/release.json".into(), 500);
    a.s.front(true, a.t);
    a.run(1_000);
    assert_eq!(a.asked, ["client/release.json", "client/00000000000000bb/base.bin"]);
    // But that where the server does not answer: the app may have it.
    let mut a = App::with(true, noted, false);
    a.w().says.insert("client/release.json".into(), (0, ""));
    a.s.front(true, a.t);
    a.run(1_000);
    assert_eq!((a.is(), a.s.release.as_deref()), (State::Open, Some(A)));
    // And at once what is unpacked.
    let mut a = App::with(true, noted, false);
    a.w().kept = vec![A.into()];
    a.w().takes.insert("client/release.json".into(), 500);
    a.s.front(true, a.t);
    a.run(0);
    assert_eq!(a.is(), State::Open);
}

#[test]
fn a_timetable_on_its_way_still_comes() {
    let mut a = App::new(true);
    a.w().takes.insert("client/00000000000000aa/base.bin".into(), 5_000);
    a.s.front(true, a.t);
    a.run(1_000);
    a.s.front(false, a.t);
    a.run(1_000);
    a.s.front(true, a.t);
    a.run(4_000);
    assert_eq!((a.is(), a.times("base.bin")), (State::Open, 1));
}

#[test]
fn a_live_file_is_of_the_live_data_there_is() {
    let mut a = App::open();
    a.w().wants = vec!["live/profiles"];
    a.w().takes.insert("live/profiles".into(), 3_000);
    let first = a.ask("Plan", false);
    a.run(100);
    a.s.cancel(first, a.t);
    a.s.front(false, a.t);
    a.s.front(true, a.t);
    a.run(0);
    assert_eq!(a.answer("Plan", false).0, "nothing yet");
    assert_eq!(a.times("live/profiles"), 2);
}

#[test]
fn a_question_without_the_server_does_not_take_live_data_from_the_others() {
    let mut a = App::new(false);
    a.s.front(true, a.t);
    a.run(100);
    a.answer("Plan", false);
    a.run(61_000);
    a.w().takes.insert("live/now".into(), 1_000);
    let (t, one, alone) = (a.t, a.ask("Plan", false), a.ask("Plan", true));
    a.run(5_000);
    assert_eq!(a.told(alone, t), ("Plan ".into(), 700));
    assert_eq!(a.told(one, t), ("Plan  live".into(), 2_000));
}

#[test]
fn memory_is_short_while_it_sleeps() {
    let mut a = App::open();
    a.answer("Plan", false);
    a.run(55_000);
    a.s.memory_is_short(a.t);
    a.run(6_000);
    assert_eq!(a.is(), State::Asleep);
    a.s.memory_is_short(a.t);
    assert_eq!(a.answer("Plan", false).0, "None");
    assert_eq!(a.is(), State::Closed);
}

#[test]
fn what_was_called_off_gets_no_answer() {
    let mut a = App::open();
    let (one, two) = (a.ask("Plan", false), a.ask("Plan", false));
    a.s.front(false, a.t);
    a.s.cancel(two, a.t);
    a.run(100);
    assert_eq!((a.told(one, 0).0, a.told(two, 0).0), ("None".into(), "nothing yet".into()));
}

/// Whatever happens in whatever order: nobody waits for nothing (`do_all`), nobody is answered twice, what broke is not used, and in the end it answers.
#[test]
fn whatever_happens() {
    for seed in 0..3000u64 {
        let mut x = seed.wrapping_mul(0x9e37_79b9_7f4a_7c15) | 1;
        let mut dice = |n: u64| {
            x ^= x << 13;
            x ^= x >> 7;
            x ^= x << 17;
            x % n
        };
        let mut a = App::new(dice(2) == 0);
        (a.w().lines, a.w().paths) = (6, dice(2) == 0);
        a.s.front(true, a.t);
        let mut asked = Vec::new();
        for _ in 0..40 {
            match dice(17) {
                0 => a.s.front(dice(3) > 0, a.t),
                1 => a.s.memory_is_short(a.t),
                14 => a.w().is_known ^= true,
                2 => a.s.again(dice(2) == 0, a.t),
                3 => a.w().is_off ^= true,
                4 => a.w().release = release(if dice(2) == 0 { A } else { B }),
                5 => a.w().breaks = dice(4) == 0,
                6 => a.w().kept.clear(),
                7 => a.w().room = (dice(4) > 0, dice(4) > 0),
                8 => {
                    let says = [(404, ""), (503, ""), (200, "bad"), (200, "other"), (0, "")][dice(5) as usize];
                    let path = [
                        "live/now",
                        "client/00000000000000aa/ground/1.bin",
                        "client/release.json",
                        "client/00000000000000aa/footpaths/few.bin",
                    ][dice(4) as usize];
                    a.w().says.insert(path.into(), says);
                }
                9 => a.w().says.clear(),
                10 => {
                    a.w().wants = [
                        vec![],
                        vec!["ground/1"],
                        vec!["live/profiles"],
                        vec![kante_search::near::OUTSIDE_COVERAGE],
                        vec!["shapes/4"],
                        vec!["footpaths/few", "ground/1"],
                    ][dice(6) as usize]
                        .clone()
                }
                11 => a.s.prepare(vec![], dice(2) == 0, a.t),
                12 if !asked.is_empty() => {
                    let id = asked.swap_remove(dice(asked.len() as u64) as usize);
                    a.s.cancel(id, a.t);
                }
                13 => {
                    let takes = [10, 500, 6_000, 100_000][dice(4) as usize];
                    a.w().takes.insert("client/00000000000000aa/ground/1.bin".into(), takes);
                    a.w().takes.insert("live/now".into(), takes);
                }
                15 => asked.push(a.ask(["CachedRefresh", "CachedVehicles", "CachedPlan"][dice(3) as usize], true)),
                _ => asked.push(a.ask("Plan", dice(3) == 0)),
            }
            a.run([0, 0, 5, 300, 2_000, 30_000, 70_000][dice(7) as usize]);
        }
        a.run(300_000);
        for id in asked {
            assert!(a.said.contains_key(&id), "seed {seed}: no answer to {id}");
        }
        assert_eq!(a.w().misused, 0, "seed {seed}");
        {
            let mut w = a.w();
            (w.is_off, w.breaks, w.room, w.wants) = (false, false, MB_FREE, vec![]);
            (w.says, w.takes) = Default::default();
        }
        a.s.front(true, a.t);
        a.run(31 * 60_000);
        a.s.front(true, a.t);
        a.run(1_000);
        let said = a.answer("Plan", false).0;
        assert!(said.starts_with("Plan ") && said.ends_with(" live"), "seed {seed}: {said}");
    }
}

#[test]
fn malformed_or_conflicting_release_headers_do_not_activate_files() {
    for bad in [
        r#"{"format":2,"release":"00000000000000aa""#,
        r#"{"format":2,"format":3,"release":"00000000000000aa"}"#,
        r#"{"format":2,"release":"00000000000000aa","set":"false"}"#,
    ] {
        assert!(read_release(bad.as_bytes()).is_none());
    }
}
