//! The engine as a C library, for the iPhone app: `apps/ios/KanteEngine/include/kante_engine.h` says how it is used.
//! One engine is used by one thread at a time; what it works out in parallel runs on threads of its own.
use crate::session::{Core, Do, Fault, Rules, Said, Session, Source};
use crate::{Answer, Engine, FORMAT};
use kante_answer::status::Code;
use std::ffi::{c_char, CStr};
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::path::{Path, PathBuf};

/// As in the header.
#[repr(i32)]
pub enum Kind {
    Done = 0,
    Wants = 1,
    Refused = 2,
    Failed = 3,
    Broken = 4,
}

#[repr(C)]
pub struct Reply {
    kind: i32,
    code: i32,
    data: *mut u8,
    len: usize,
}
// (whoever has it has the bytes alone)
unsafe impl Send for Reply {}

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

fn reply(kind: Kind, code: i32, data: Vec<u8>) -> Reply {
    let data = Box::leak(data.into_boxed_slice());
    Reply { kind: kind as i32, code, data: data.as_mut_ptr(), len: data.len() }
}
fn failed(e: anyhow::Error) -> Reply {
    reply(Kind::Failed, 0, format!("{e:#}").into_bytes())
}
/// What panicked is not to be used any more.
fn whole(f: impl FnOnce() -> Reply) -> Reply {
    catch_unwind(AssertUnwindSafe(f)).unwrap_or_else(|_| reply(Kind::Broken, 0, Vec::new()))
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

/// On the engine's threads: the caller's own may have a small stack.
unsafe fn with(h: *mut Handle, f: impl FnOnce(&mut Engine) -> Reply + Send) -> Reply {
    let Handle { engine, pool, .. } = unsafe { &mut *h };
    whole(|| pool.install(|| f(engine)))
}
fn number(code: Code) -> i32 {
    match code {
        Code::InvalidArgument => 3,
        Code::NotFound => 5,
        Code::OutOfRange => 11,
    }
}

#[no_mangle]
pub extern "C" fn kante_format() -> u32 {
    FORMAT
}

/// # Safety
/// `base` has `len` bytes; `out` is where the engine goes.
#[no_mangle]
pub unsafe extern "C" fn kante_new(base: *const u8, len: usize, threads: usize, out: *mut *mut Handle) -> Reply {
    let base = unsafe { bytes(base, len) };
    let (r, h) = made(threads, || Engine::new(base).map(Some));
    unsafe { *out = h };
    r
}

/// # Safety
/// `folder` and `release` are C strings; `base` has `len` bytes, or is null; `out` is where the engine goes.
#[no_mangle]
pub unsafe extern "C" fn kante_open(
    folder: *const c_char,
    release: *const c_char,
    base: *const u8,
    len: usize,
    threads: usize,
    ways: usize,
    out: *mut *mut Handle,
) -> Reply {
    let (folder, release, base) = unsafe { (text(folder), text(release), some(base, len)) };
    let (r, h) = made(threads, || {
        anyhow::ensure!(!folder.is_empty(), "no folder");
        let mut e = Engine::in_folder(Path::new(folder), u64::from_str_radix(release, 16)?, base)?;
        if let (Some(e), true) = (&mut e, ways > 0) {
            e.ways_at_most = ways;
        }
        Ok(e)
    });
    unsafe { *out = h };
    r
}

fn made(threads: usize, open: impl FnOnce() -> anyhow::Result<Option<Engine>> + Send) -> (Reply, *mut Handle) {
    let mut made = None;
    let r = whole(|| {
        match pool(threads)
            .and_then(|pool| Ok(pool.install(open)?.map(|engine| Handle { engine, pool, _memory: Memory })))
        {
            Ok(Some(h)) => {
                made = Some(h);
                reply(Kind::Done, 0, Vec::new())
            }
            Ok(None) => reply(Kind::Wants, 0, b"base".to_vec()),
            Err(e) => failed(e),
        }
    });
    (r, made.map_or(std::ptr::null_mut(), |h| Box::into_raw(Box::new(h))))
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

/// # Safety
/// `h` is of `kante_new` or `kante_open` and not freed; so in all of these.
#[no_mangle]
pub unsafe extern "C" fn kante_free(h: *mut Handle) {
    if !h.is_null() {
        let h = unsafe { Box::from_raw(h) };
        let _ = catch_unwind(AssertUnwindSafe(|| drop(h)));
    }
}

/// # Safety
/// See `kante_free`.
#[no_mangle]
pub unsafe extern "C" fn kante_trips(h: *const Handle) -> u64 {
    unsafe { &*h }.engine.trips()
}

/// # Safety
/// `method` is a C string, `request` has `len` bytes.
#[no_mangle]
pub unsafe extern "C" fn kante_ask(h: *mut Handle, method: *const c_char, request: *const u8, len: usize) -> Reply {
    let (method, request) = unsafe { (text(method), bytes(request, len)) };
    unsafe {
        with(h, |e| match e.ask(method, request) {
            Ok(Answer::Done(m)) => reply(Kind::Done, 0, m),
            Ok(Answer::Wants(w)) => reply(Kind::Wants, 0, w.join("\n").into_bytes()),
            Ok(Answer::Refused(s)) => reply(Kind::Refused, number(s.code), s.message.into_bytes()),
            Err(e) => failed(e),
        })
    }
}

/// # Safety
/// `name` is a C string; `data` has `len` bytes, or is null.
#[no_mangle]
pub unsafe extern "C" fn kante_add(h: *mut Handle, name: *const c_char, data: *const u8, len: usize) -> Reply {
    let (name, data) = unsafe { (text(name), some(data, len)) };
    unsafe { with(h, |e| e.add(name, data).map_or_else(failed, |()| reply(Kind::Done, 0, Vec::new()))) }
}

/// # Safety
/// `data` has `len` bytes, or is null.
#[no_mangle]
pub unsafe extern "C" fn kante_live(h: *mut Handle, data: *const u8, len: usize, now: i64) -> Reply {
    let data = unsafe { some(data, len) };
    unsafe {
        with(h, |e| e.live(data, (now > 0).then_some(now)).map_or_else(failed, |()| reply(Kind::Done, 0, Vec::new())))
    }
}

/// # Safety
/// See `kante_free`.
#[no_mangle]
pub unsafe extern "C" fn kante_give_up(h: *mut Handle) {
    let _ = catch_unwind(AssertUnwindSafe(|| unsafe { &mut *h }.engine.give_up()));
}

/// # Safety
/// See `kante_free`.
#[no_mangle]
pub unsafe extern "C" fn kante_rest(h: *mut Handle) -> Reply {
    unsafe {
        with(h, |e| {
            e.rest();
            reply(Kind::Done, 0, Vec::new())
        })
    }
}

/// # Safety
/// `r` is what one of these returned, freed once.
#[no_mangle]
pub unsafe extern "C" fn kante_reply_free(r: Reply) {
    drop(unsafe { Box::from_raw(std::ptr::slice_from_raw_parts_mut(r.data, r.len)) });
}

// ---- with all that goes on round it (session.rs)

impl Handle {
    fn run<T: Send>(&mut self, f: impl FnOnce(&mut Engine) -> anyhow::Result<T> + Send) -> Result<T, Fault> {
        let Handle { engine, pool, .. } = self;
        caught(|| pool.install(|| f(engine)))
    }
}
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
            if base.is_some() {
                // (where it cannot be, all of it is in memory)
                let _ = std::fs::create_dir_all(&folder);
            }
            let release = u64::from_str_radix(release, 16)?;
            let pool = pool(self.threads)?;
            let engine = pool.install(|| Engine::in_folder(&folder, release, base))?;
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
            if f.path().extension().is_some_and(|x| x == "kept" || x == "sum") {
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
    Began,
    Done,
    Refused,
    None,
    Servers,
    NoLive,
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
        Do::Get { id, path, etag, pause } => (What::Get, 0, id as u64, pause, format!("{path}\n{etag}").into_bytes()),
        Do::Drop(path) => (What::Drop, 0, 0, 0, path.into_bytes()),
        Do::Note(what) => (What::Note, 0, 0, 0, what.into_bytes()),
        Do::Room => (What::Room, 0, 0, 0, Vec::new()),
        Do::Began(id) => (What::Began, 0, id, 0, Vec::new()),
        Do::Answer(id, said) => match said {
            Said::Done { data, live } => (What::Done, live as i32, id, 0, data),
            Said::Refused { code, message } => (What::Refused, number(code), id, 0, message.into_bytes()),
            Said::None => (What::None, 0, id, 0, Vec::new()),
            Said::Servers => (What::Servers, 0, id, 0, Vec::new()),
            Said::NoLive => (What::NoLive, 0, id, 0, Vec::new()),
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
    unsafe { &mut *s }.with(|s| s.got(id as u32, status, data.into(), etag, date, came, now));
}
/// # Safety
/// See `kante_session_free`.
#[no_mangle]
pub unsafe extern "C" fn kante_session_next(s: *mut Whole, now: i64) -> Task {
    let next = unsafe { &mut *s }.with(|s| task(s.next(now)));
    next.unwrap_or(Task { kind: What::Broken as i32, ..task(Do::More) })
}
/// # Safety
/// `t` is what `kante_session_next` returned, freed once.
#[no_mangle]
pub unsafe extern "C" fn kante_task_free(t: Task) {
    drop(unsafe { Box::from_raw(std::ptr::slice_from_raw_parts_mut(t.data, t.len)) });
}

#[cfg(test)]
mod tests {
    use super::*;

    fn said(r: Reply) -> (i32, String) {
        let text = String::from_utf8(unsafe { bytes(r.data, r.len) }.to_vec()).unwrap();
        let kind = r.kind;
        unsafe { kante_reply_free(r) };
        (kind, text)
    }

    #[test]
    fn a_damaged_file_gives_no_engine() {
        let mut out = std::ptr::dangling_mut::<Handle>();
        let (kind, why) = said(unsafe { kante_new(b"nothing".as_ptr(), 7, 1, &mut out) });
        assert!(kind == Kind::Failed as i32 && !why.is_empty() && out.is_null());
        let (kind, _) = said(unsafe { kante_new(std::ptr::null(), 0, 1, &mut out) });
        assert!(kind == Kind::Failed as i32 && out.is_null());
        unsafe { kante_free(out) };
    }

    #[test]
    fn what_is_not_unpacked_yet_wants_the_base() {
        let folder = std::env::temp_dir().join(format!("kante-ffi-{}", std::process::id()));
        std::fs::create_dir_all(&folder).unwrap();
        let path = std::ffi::CString::new(folder.to_str().unwrap()).unwrap();
        let open = |release: &CStr, base: Option<&[u8]>| {
            let mut out = std::ptr::dangling_mut::<Handle>();
            let (data, len) = base.map_or((std::ptr::null(), 0), |b| (b.as_ptr(), b.len()));
            let r = said(unsafe { kante_open(path.as_ptr(), release.as_ptr(), data, len, 1, 0, &mut out) });
            assert!(out.is_null());
            r
        };
        assert_eq!(open(c"00000000000000ab", None), (Kind::Wants as i32, "base".into()));
        // So does a damaged one.
        std::fs::write(folder.join("base.kept"), b"half of i").unwrap();
        assert_eq!(open(c"00000000000000ab", None), (Kind::Wants as i32, "base".into()));
        assert_eq!(open(c"00000000000000ab", Some(b"nothing")).0, Kind::Failed as i32);
        assert_eq!(open(c"no release", None).0, Kind::Failed as i32);
        let mut out = std::ptr::dangling_mut::<Handle>();
        let none = std::ptr::null();
        let (kind, _) = said(unsafe { kante_open(none, c"ab".as_ptr(), std::ptr::null(), 0, 1, 0, &mut out) });
        assert!(kind == Kind::Failed as i32 && out.is_null());
        std::fs::remove_dir_all(folder).unwrap();
    }

    #[test]
    fn a_panic_does_not_leave_the_library() {
        assert_eq!(said(whole(|| panic!("a test's own"))), (Kind::Broken as i32, String::new()));
        assert_eq!(said(whole(|| failed(anyhow::anyhow!("why")))), (Kind::Failed as i32, "why".into()));
        assert_eq!(said(reply(Kind::Wants, 0, b"a\nb".to_vec())), (Kind::Wants as i32, "a\nb".into()));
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
