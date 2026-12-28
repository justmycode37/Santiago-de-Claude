//! The engine as a C library, for the iPhone app: `apps/ios/KanteEngine/include/kante_engine.h` says how it is used.
//! One engine is used by one thread at a time; what it works out in parallel runs on threads of its own.
use crate::{Answer, Engine, FORMAT};
use kante_answer::status::Code;
use std::ffi::{c_char, CStr};
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::path::Path;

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
    let Handle { engine, pool } = unsafe { &mut *h };
    whole(|| pool.install(|| f(engine)))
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
        let pool = rayon::ThreadPoolBuilder::new()
            .num_threads(threads)
            .stack_size(8 << 20)
            .thread_name(|i| format!("kante-{i}"))
            .start_handler(|_| hurry())
            .build();
        match pool
            .map_err(anyhow::Error::from)
            .and_then(|pool| Ok(pool.install(open)?.map(|engine| Handle { engine, pool })))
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
        let _ = catch_unwind(AssertUnwindSafe(|| {
            drop(h);
            kante_core::pool::trim(std::time::Duration::ZERO);
            kante_core::pool::released();
        }));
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
            Ok(Answer::Refused(s)) => reply(
                Kind::Refused,
                match s.code {
                    Code::InvalidArgument => 3,
                    Code::NotFound => 5,
                    Code::OutOfRange => 11,
                },
                s.message.into_bytes(),
            ),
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
}
