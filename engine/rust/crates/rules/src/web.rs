//! For the browser, without any made-up glue: apps/web/src/rules.ts writes the question where `room` says, and reads the answer where `ask` says.
use std::cell::RefCell;

thread_local! {
    /// The question, then its answer, until the next one.
    static TEXT: RefCell<Vec<u8>> = const { RefCell::new(Vec::new()) };
}

/// Room for a question of so many bytes.
#[no_mangle]
pub extern "C" fn room(len: usize) -> *mut u8 {
    TEXT.with_borrow_mut(|text| {
        text.clear();
        text.resize(len, 0);
        text.as_mut_ptr()
    })
}

/// Answers what was written there; `len` says how long the answer is.
#[no_mangle]
pub extern "C" fn ask() -> *const u8 {
    TEXT.with_borrow_mut(|text| {
        let said = crate::answer(&String::from_utf8_lossy(text));
        *text = said.into_bytes();
        text.as_ptr()
    })
}

#[no_mangle]
pub extern "C" fn len() -> usize {
    TEXT.with_borrow(Vec::len)
}
