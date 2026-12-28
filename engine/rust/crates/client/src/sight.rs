//! The matching of what the AR camera reads (`kante-sight`) as a part of the C library, for the apps of the phones. It has nothing to do
//! with the engine: it needs no session and none of its files.
use kante_sight::door::Door;
use std::ffi::{c_char, CStr};
use std::panic::{catch_unwind, AssertUnwindSafe};

#[repr(C)]
pub struct Text {
    data: *mut u8,
    len: usize,
}

#[no_mangle]
pub extern "C" fn kante_sight_new() -> *mut Door {
    Box::into_raw(Box::default())
}
/// # Safety
/// `door` is what `kante_sight_new` returned, or null, and is not used any more.
#[no_mangle]
pub unsafe extern "C" fn kante_sight_free(door: *mut Door) {
    if !door.is_null() {
        drop(unsafe { Box::from_raw(door) });
    }
}
/// # Safety
/// `door` is what `kante_sight_new` returned, used by one thread at a time; `what` is a C string, `json` has `len` bytes.
#[no_mangle]
pub unsafe extern "C" fn kante_sight_ask(door: *mut Door, what: *const c_char, json: *const u8, len: usize) -> Text {
    let (door, what) = unsafe { (&mut *door, CStr::from_ptr(what)) };
    let json = if len == 0 { &[] } else { unsafe { std::slice::from_raw_parts(json, len) } };
    let said = catch_unwind(AssertUnwindSafe(|| door.ask(what.to_str().unwrap_or(""), json)));
    let said = said.unwrap_or_else(|_| r#"{"error":"a mistake in it"}"#.into()).into_bytes().into_boxed_slice();
    let len = said.len();
    Text { data: Box::into_raw(said).cast(), len }
}
/// # Safety
/// `t` is what `kante_sight_ask` returned, freed once.
#[no_mangle]
pub unsafe extern "C" fn kante_text_free(t: Text) {
    drop(unsafe { Box::from_raw(std::ptr::slice_from_raw_parts_mut(t.data, t.len)) });
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn it_answers_and_is_freed() {
        let door = kante_sight_new();
        let ask = |what: &CStr, json: &str| unsafe {
            let t = kante_sight_ask(door, what.as_ptr(), json.as_ptr(), json.len());
            let said = String::from_utf8(std::slice::from_raw_parts(t.data, t.len).to_vec()).unwrap();
            kante_text_free(t);
            said
        };
        assert_eq!(ask(c"reach", r#"{"accuracy":40}"#), r#"{"metres":180.0}"#);
        assert!(ask(c"reach", "").starts_with(r#"{"error":"#));
        unsafe { kante_sight_free(door) };
        unsafe { kante_sight_free(std::ptr::null_mut()) };
    }
}
