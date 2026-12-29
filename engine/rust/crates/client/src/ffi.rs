//! The engine as a C library, for the apps of the phones: `apps/ios/KanteEngine/include/kante_engine.h` says how it is used.
//! One session is used by one thread at a time; what it works out in parallel runs on threads of its own.
use crate::session::{Core, Do, Fault, Rules, Said, Session, Source};
use crate::{Answer, Engine, FORMAT};
use kante_answer::status::Code;
use std::ffi::{c_char, CStr};
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::path::PathBuf;

pub struct Handle {
    engine: Engine,
    pool: rayon::ThreadPool,
    /// (the last to go)
    _memory: Memory,
}
/// The engine's goes back to the system with it.
struct Memory;
impl Drop for Memory {
    fn drop(&mut self) {
        kante_core::pool::trim(std::time::Duration::ZERO);
        kante_core::pool::released();
    }
}

unsafe fn bytes<'a>(data: *const u8, len: usize) -> &'a [u8] {
    if len == 0 {
        &[]
    } else {
        unsafe { std::slice::from_raw_parts(data, len) }
    }
}
unsafe fn some<'a>(data: *const u8, len: usize) -> Option<&'a [u8]> {
    (!data.is_null()).then(|| unsafe { bytes(data, len) })
}
unsafe fn text<'a>(s: *const c_char) -> &'a str {
    if s.is_null() {
        return "";
    }
    unsafe { CStr::from_ptr(s) }.to_str().unwrap_or("")
}

fn number(code: Code) -> i32 {
    match code {
        Code::InvalidArgument => 3,
        Code::NotFound => 5,
        Code::OutOfRange => 11,
    }
}

fn pool(threads: usize) -> anyhow::Result<rayon::ThreadPool> {
    let pool = rayon::ThreadPoolBuilder::new()
        .num_threads(threads)
        .stack_size(8 << 20)
        .thread_name(|i| format!("kante-{i}"))
        .start_handler(|_| hurry());
    Ok(pool.build()?)
}

/// Somebody waits for the answer: the quick cores.
fn hurry() {
    #[cfg(target_vendor = "apple")]
    {
        extern "C" {
            fn pthread_set_qos_class_self_np(class: u32, relative: i32) -> i32;
        }
        const USER_INITIATED: u32 = 0x19;
        unsafe {
            pthread_set_qos_class_self_np(USER_INITIATED, 0);
        }
    }
}

impl Handle {
    /// On the engine's threads: the caller's own may have a small stack.
    fn run<T: Send>(&mut self, f: impl FnOnce(&mut Engine) -> anyhow::Result<T> + Send) -> Result<T, Fault> {
        let Handle { engine, pool, .. } = self;
        caught(|| pool.install(|| f(engine)))
    }
}
/// What panicked is not to be used any more.
fn caught<T>(f: impl FnOnce() -> anyhow::Result<T>) -> Result<T, Fault> {
    match catch_unwind(AssertUnwindSafe(f)) {
        Ok(r) => r.map_err(|e| Fault::Failed(format!("{e:#}"))),
        Err(_) => Err(Fault::Broken),
    }
}
impl Core for Handle {
    fn ask(&mut self, method: &str, request: &[u8]) -> Result<Answer, Fault> {
        self.run(|e| e.ask(method, request))
    }
    fn ask_roughly(&mut self, request: &[u8]) -> Result<Option<Vec<u8>>, Fault> {
        self.run(|e| e.ask_roughly(request))
    }
    fn add(&mut self, name: &str, data: Option<&[u8]>) -> Result<(), Fault> {
        self.run(|e| e.add(name, data))
    }
    fn live(&mut self, data: Option<&[u8]>, now_s: Option<i64>) -> Result<(), Fault> {
        self.run(|e| e.live(data, now_s))
    }
    fn give_up(&mut self) {
        self.engine.give_up();
    }
    fn rest(&mut self) -> Result<(), Fault> {
        self.run(|e| {
            e.rest();
            Ok(())
        })
    }
    fn lines(&self) -> usize {
        self.engine.lines()
    }
}

fn drop_other_kept(root: &std::path::Path, keep_release: &str) {
    for entry in std::fs::read_dir(root).into_iter().flatten().flatten() {
        let name = entry.file_name();
        let Some(name) = name.to_str() else { continue };
        if name == keep_release || name.len() != 16 || !name.bytes().all(|b| b.is_ascii_hexdigit()) {
            continue;
        }
        let path = entry.path();
        if !path.is_dir() {
            continue;
        }
        for f in std::fs::read_dir(&path).into_iter().flatten().flatten() {
            if f.path().extension().is_some_and(|x| matches!(x.to_str(), Some("kept" | "sum" | "part" | "tmp"))) {
                let _ = std::fs::remove_file(f.path());
            }
        }
    }
}

/// What it unpacks lies in a folder of the app, in one for each release.
pub struct Unpacked {
    folder: PathBuf,
    threads: usize,
    ways: usize,
}
impl Source for Unpacked {
    type Core = Handle;
    fn open(&mut self, release: &str, base: Option<&[u8]>) -> Result<Option<Handle>, Fault> {
        caught(|| {
            anyhow::ensure!(!self.folder.as_os_str().is_empty(), "no folder");
            let folder = self.folder.join(release);
            let release_id = u64::from_str_radix(release, 16)?;
            if let Some(data) = base {
                // Free prior releases' unpacked `.kept` files before unpacking the new release so upgrades do not
                // need two unpacked timetables on disk at once. Prior `base.bin` stays untouched until `Do::Tidy`,
                // so a kill mid-unpack still leaves the prior release recoverable offline.
                if crate::base::peek_release(data).is_ok_and(|own| own == release_id) {
                    drop_other_kept(&self.folder, release);
                }
                // (where it cannot be, all of it is in memory)
                let _ = std::fs::create_dir_all(&folder);
            }
            let pool = pool(self.threads)?;
            let engine = pool.install(|| Engine::in_folder(&folder, release_id, base))?;
            Ok(engine.map(|mut engine| {
                if self.ways > 0 {
                    engine.ways_at_most = self.ways;
                }
                Handle { engine, pool, _memory: Memory }
            }))
        })
    }
    fn forget(&mut self, release: &str) {
        for f in std::fs::read_dir(self.folder.join(release)).into_iter().flatten().flatten() {
            if f.path().extension().is_some_and(|x| matches!(x.to_str(), Some("kept" | "sum" | "part" | "tmp"))) {
                let _ = std::fs::remove_file(f.path());
            }
        }
    }
}

/// `None` after a panic in it: the app closes it.
pub struct Whole(Option<Session<Unpacked>>);
impl Whole {
    fn with<T>(&mut self, f: impl FnOnce(&mut Session<Unpacked>) -> T) -> Option<T> {
        let s = self.0.as_mut()?;
        let r = catch_unwind(AssertUnwindSafe(|| f(s)));
        if r.is_err() {
            let _ = catch_unwind(AssertUnwindSafe(|| self.0 = None));
        }
        r.ok()
    }
}

/// As in the header.
#[repr(i32)]
enum What {
    Wait = 0,
    More,
    Get,
    Drop,
    Note,
    Room,
    Done,
    Refused,
    None,
    Servers,
    State,
    Tidy,
    Log,
    Broken,
}
#[repr(C)]
pub struct Task {
    kind: i32,
    code: i32,
    id: u64,
    ms: i64,
    data: *mut u8,
    len: usize,
}
fn task(d: Do) -> Task {
    let (kind, code, id, ms, data) = match d {
        Do::Wait(till) => (What::Wait, 0, 0, till.unwrap_or(-1), Vec::new()),
        // (`Quiet`: it sleeps here)
        Do::More | Do::Quiet => (What::More, 0, 0, 0, Vec::new()),
        Do::Get { id, path, etag, pause, kept_only } => {
            (What::Get, i32::from(kept_only), id, pause, format!("{path}\n{etag}").into_bytes())
        }
        Do::Drop(path) => (What::Drop, 0, 0, 0, path.into_bytes()),
        Do::Note(what) => (What::Note, 0, 0, 0, what.into_bytes()),
        Do::Room => (What::Room, 0, 0, 0, Vec::new()),
        Do::Answer(id, said) => match said {
            Said::Done { data, live } => (What::Done, live as i32, id, 0, data),
            Said::Refused { code, message } => (What::Refused, number(code), id, 0, message.into_bytes()),
            Said::None => (What::None, 0, id, 0, Vec::new()),
            Said::Servers => (What::Servers, 0, id, 0, Vec::new()),
        },
        Do::State(s) => (What::State, s as i32, 0, 0, Vec::new()),
        Do::Tidy(release) => (What::Tidy, 0, 0, 0, release.into_bytes()),
        Do::Log(what) => (What::Log, 0, 0, 0, what.into_bytes()),
    };
    let data = Box::leak(data.into_boxed_slice());
    Task { kind: kind as i32, code, id, ms, data: data.as_mut_ptr(), len: data.len() }
}

/// # Safety
/// `folder` is a C string, `noted` has `len` bytes or is null.
#[no_mangle]
pub unsafe extern "C" fn kante_session_new(
    folder: *const c_char,
    noted: *const u8,
    len: usize,
    threads: usize,
    ways: usize,
    now: i64,
) -> *mut Whole {
    let (folder, noted) = unsafe { (text(folder), some(noted, len)) };
    let source = Unpacked { folder: folder.into(), threads, ways };
    let rules = Rules { format: FORMAT, sleeps: true };
    Box::into_raw(Box::new(Whole(Some(Session::new(source, rules, noted, false, now)))))
}
/// # Safety
/// `s` is of `kante_session_new` and not freed, and used by one thread at a time; so in all of these.
#[no_mangle]
pub unsafe extern "C" fn kante_session_free(s: *mut Whole) {
    if !s.is_null() {
        let s = unsafe { Box::from_raw(s) };
        let _ = catch_unwind(AssertUnwindSafe(|| drop(s)));
    }
}
/// # Safety
/// See `kante_session_free`.
#[no_mangle]
pub unsafe extern "C" fn kante_session_front(s: *mut Whole, on: bool, now: i64) {
    unsafe { &mut *s }.with(|s| s.front(on, now));
}
/// # Safety
/// See `kante_session_free`.
#[no_mangle]
pub unsafe extern "C" fn kante_session_again(s: *mut Whole, online: bool, now: i64) {
    unsafe { &mut *s }.with(|s| s.again(online, now));
}
/// # Safety
/// See `kante_session_free`.
#[no_mangle]
pub unsafe extern "C" fn kante_session_memory_is_short(s: *mut Whole, now: i64) {
    unsafe { &mut *s }.with(|s| s.memory_is_short(now));
}
/// # Safety
/// `method` is a C string, `request` has `len` bytes.
#[no_mangle]
pub unsafe extern "C" fn kante_session_ask(
    s: *mut Whole,
    id: u64,
    method: *const c_char,
    request: *const u8,
    len: usize,
    alone: bool,
    now: i64,
) {
    let (method, request) = unsafe { (text(method), bytes(request, len)) };
    unsafe { &mut *s }.with(|s| s.ask(id, method, request.into(), alone, now));
}
/// # Safety
/// `request` has `len` bytes.
#[no_mangle]
pub unsafe extern "C" fn kante_session_prepare(s: *mut Whole, request: *const u8, len: usize, wakes: bool, now: i64) {
    let request = unsafe { bytes(request, len) };
    unsafe { &mut *s }.with(|s| s.prepare(request.into(), wakes, now));
}
/// # Safety
/// See `kante_session_free`.
#[no_mangle]
pub unsafe extern "C" fn kante_session_cancel(s: *mut Whole, id: u64, now: i64) {
    unsafe { &mut *s }.with(|s| s.cancel(id, now));
}
/// # Safety
/// See `kante_session_free`.
#[no_mangle]
pub unsafe extern "C" fn kante_session_room(s: *mut Whole, memory: bool, storage: bool) {
    unsafe { &mut *s }.with(|s| s.room(memory, storage));
}
/// # Safety
/// `data` has `len` bytes, `etag` is a C string or null.
#[no_mangle]
pub unsafe extern "C" fn kante_session_got(
    s: *mut Whole,
    id: u64,
    status: u32,
    data: *const u8,
    len: usize,
    etag: *const c_char,
    date: i64,
    came: i64,
    now: i64,
) {
    let (data, etag) = unsafe { (bytes(data, len), text(etag)) };
    unsafe { &mut *s }.with(|s| s.got(id, status, data.into(), etag, date, came, now));
}
/// # Safety
/// See `kante_session_free`.
#[no_mangle]
pub unsafe extern "C" fn kante_session_next(s: *mut Whole, now: i64) -> Task {
    let next = unsafe { &mut *s }.with(|s| task(s.next(now)));
    next.unwrap_or_else(|| Task { kind: What::Broken as i32, ..task(Do::More) })
}
/// The small rules that need neither a session nor its files (crates/rules).
/// # Safety
/// `question` has `len` bytes.
#[no_mangle]
pub unsafe extern "C" fn kante_rules(question: *const u8, len: usize) -> Task {
    let question = String::from_utf8_lossy(unsafe { bytes(question, len) });
    match catch_unwind(|| kante_rules::answer(&question)) {
        Ok(answer) => task(Do::Answer(0, Said::Done { data: answer.into_bytes(), live: false })),
        Err(_) => Task { kind: What::Broken as i32, ..task(Do::More) },
    }
}
/// What a held journey says with the times this device knows better itself (`said::by_own`): a HeldJourney, and a RefreshResponse with the trips.
/// # Safety
/// `journey` has `len` bytes, `trips` has `trips_len`.
#[no_mangle]
pub unsafe extern "C" fn kante_said(journey: *const u8, len: usize, trips: *const u8, trips_len: usize) -> Task {
    use kante_answer::pb;
    use prost::Message;
    let (journey, trips) = unsafe { (bytes(journey, len), bytes(trips, trips_len)) };
    let said = catch_unwind(|| {
        let trips = pb::RefreshResponse::decode(trips).ok()?.trips;
        kante_answer::said::by_own(pb::HeldJourney::decode(journey).ok()?, trips)
    });
    match said {
        Ok(Some(said)) => task(Do::Answer(0, Said::Done { data: said.encode_to_vec(), live: false })),
        _ => Task { kind: What::Broken as i32, ..task(Do::More) },
    }
}
/// # Safety
/// `t` is what `kante_session_next`, `kante_rules` or `kante_said` returned, freed once.
#[no_mangle]
pub unsafe extern "C" fn kante_task_free(t: Task) {
    drop(unsafe { Box::from_raw(std::ptr::slice_from_raw_parts_mut(t.data, t.len)) });
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_journey_nobody_can_read_says_nothing() {
        for junk in [&b""[..], &b"\xff\xff"[..]] {
            let t = unsafe { kante_said(junk.as_ptr(), junk.len(), junk.as_ptr(), junk.len()) };
            assert_eq!(t.kind, What::Broken as i32);
            unsafe { kante_task_free(t) };
        }
    }

    #[test]
    fn the_rules_answer_without_a_session() {
        let question = br#"{"fares":{"shown":{"quote":{"fare":74},"last":null,"card":"ga"}}}"#;
        let t = unsafe { kante_rules(question.as_ptr(), question.len()) };
        assert_eq!((t.kind, unsafe { bytes(t.data, t.len) }), (What::Done as i32, &br#"{"is":{"as":"ga"}}"#[..]));
        unsafe { kante_task_free(t) };
    }

    #[test]
    fn what_is_not_unpacked_yet_wants_the_base() {
        let folder = std::env::temp_dir().join(format!("kante-ffi-{}", std::process::id()));
        let own = folder.join("00000000000000ab");
        std::fs::create_dir_all(&own).unwrap();
        let mut from = Unpacked { folder: folder.clone(), threads: 1, ways: 0 };
        assert!(matches!(from.open("00000000000000ab", None), Ok(None)));
        // So does a damaged one.
        std::fs::write(own.join("base.kept"), b"half of i").unwrap();
        assert!(matches!(from.open("00000000000000ab", None), Ok(None)));
        // A damaged file gives no engine.
        for base in [&b"nothing"[..], b""] {
            assert!(matches!(from.open("00000000000000ab", Some(base)), Err(Fault::Failed(why)) if !why.is_empty()));
        }
        assert!(matches!(from.open("no release", None), Err(Fault::Failed(_))));
        from.folder = PathBuf::new();
        assert!(matches!(from.open("00000000000000ab", None), Err(Fault::Failed(_))));
        std::fs::remove_dir_all(folder).unwrap();
    }

    #[test]
    fn new_release_clears_old_kept_files_but_keeps_old_base_bin() {
        let folder = std::env::temp_dir().join(format!("kante-ffi-upgrade-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&folder);
        let old = folder.join("000000000000000a");
        std::fs::create_dir_all(&old).unwrap();
        for f in ["base.bin", "base.kept", "few.kept", "base.sum", "1-0.part"] {
            std::fs::write(old.join(f), b"old").unwrap();
        }
        let mut from = Unpacked { folder: folder.clone(), threads: 1, ways: 0 };
        // Corrupt/wrong-release data must not remove the old release's kept files.
        assert!(from.open("000000000000000b", Some(b"not a base")).is_err());
        assert!(old.join("base.kept").exists());
        let wrong = kante_answer::file::write(0x0c, |_| Ok(())).unwrap();
        assert!(from.open("000000000000000b", Some(&wrong)).is_err());
        assert!(old.join("base.kept").exists());
        // Valid release header for 0x0b frees old `.kept`/`.sum`/`.part` before unpacking, leaving `base.bin`.
        let truncated_b = kante_answer::file::write(0x0b, |_| Ok(())).unwrap();
        assert!(from.open("000000000000000b", Some(&truncated_b)).is_err());
        assert!(!old.join("base.kept").exists());
        assert!(!old.join("few.kept").exists());
        assert!(!old.join("base.sum").exists());
        assert!(!old.join("1-0.part").exists());
        assert!(old.join("base.bin").exists());
        std::fs::remove_dir_all(folder).unwrap();
    }

    #[test]
    fn a_panic_does_not_leave_the_library() {
        assert!(matches!(caught::<()>(|| panic!("a test's own")), Err(Fault::Broken)));
        assert!(matches!(caught::<()>(|| anyhow::bail!("why")), Err(Fault::Failed(why)) if why == "why"));
    }

    #[test]
    fn the_app_does_what_it_is_told() {
        let folder = std::env::temp_dir().join(format!("kante-session-{}", std::process::id()));
        std::fs::create_dir_all(&folder).unwrap();
        let path = std::ffi::CString::new(folder.to_str().unwrap()).unwrap();
        let next = |s, now| {
            let t = unsafe { kante_session_next(s, now) };
            let text = String::from_utf8(unsafe { bytes(t.data, t.len) }.to_vec()).unwrap();
            let it = (t.kind, t.code, t.id, t.ms, text);
            unsafe { kante_task_free(t) };
            it
        };
        let next = |s, now| loop {
            let it = next(s, now);
            if it.0 != What::More as i32 {
                break it;
            }
        };
        let none = || String::new();
        unsafe {
            let s = kante_session_new(path.as_ptr(), std::ptr::null(), 0, 1, 0, 1000);
            assert_eq!(next(s, 1000), (What::Wait as i32, 0, 0, -1, none()));
            kante_session_front(s, true, 1000);
            assert_eq!(next(s, 1000), (What::Get as i32, 0, 1, 6000, "client/release.json\n".into()));
            assert_eq!(next(s, 1000), (What::Wait as i32, 0, 0, 8000, none()));
            let own = folder.join("00000000000000ab");
            std::fs::create_dir_all(&own).unwrap();
            for f in ["base.kept", "base.sum", "base.bin"] {
                std::fs::write(own.join(f), b"half of i").unwrap();
            }
            let release = br#"{"format":2,"release":"00000000000000ab"}"#;
            kante_session_got(s, 1, 200, release.as_ptr(), release.len(), std::ptr::null(), 0, 1100, 1100);
            assert_eq!(next(s, 1100).0, What::Room as i32);
            kante_session_room(s, true, true);
            let base = "client/00000000000000ab/base.bin";
            assert_eq!(next(s, 1100), (What::Get as i32, 0, 2, 20_000, format!("{base}\n")));
            // (what it had unpacked is no good either)
            assert_eq!(std::fs::read_dir(&own).unwrap().count(), 1);
            // What came is no timetable: it says so, and is closed.
            kante_session_got(s, 2, 200, b"nothing".as_ptr(), 7, c"tag".as_ptr(), 0, 1200, 1200);
            assert_eq!(next(s, 1200).0, What::Room as i32);
            kante_session_room(s, true, true);
            assert_eq!(next(s, 1200), (What::Drop as i32, 0, 0, 0, base.into()));
            assert_eq!(next(s, 1200).0, What::Log as i32);
            assert_eq!(next(s, 1200), (What::State as i32, 0, 0, 0, none()));
            kante_session_ask(s, 7, c"Plan".as_ptr(), std::ptr::null(), 0, false, 1300);
            assert_eq!(next(s, 1300), (What::None as i32, 0, 7, 0, none()));
            // A mistake in it does not leave the library either.
            (*s).with(|_| panic!("a test's own"));
            assert_eq!(next(s, 1300).0, What::Broken as i32);
            kante_session_front(s, false, 1300);
            assert_eq!(next(s, 1300).0, What::Broken as i32);
            kante_session_free(s);
        }
        std::fs::remove_dir_all(folder).unwrap();
    }
}
