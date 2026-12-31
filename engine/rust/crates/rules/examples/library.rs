//! The rules for the iPhone's logic tests, which run on a Mac without the engine's library (apps/ios/scripts/test-logic.sh): a small library of their own, for
//! the test's own process. `cargo build -p kante-rules --example library`

/// # Safety
/// `question` has `len` bytes, and `said` takes how many the answer has. `rules_free` takes the answer back.
#[no_mangle]
pub unsafe extern "C" fn rules_answer(question: *const u8, len: usize, said: *mut usize) -> *mut u8 {
    let question = unsafe { std::slice::from_raw_parts(question, len) };
    match std::panic::catch_unwind(|| kante_rules::answer_bytes(question)) {
        Ok(answer) => {
            unsafe { *said = answer.len() };
            Box::into_raw(answer.into_boxed_slice()).cast()
        }
        Err(_) => std::ptr::null_mut(),
    }
}

/// # Safety
/// `answer` and `len` are what `rules_answer` gave, freed once.
#[no_mangle]
pub unsafe extern "C" fn rules_free(answer: *mut u8, len: usize) {
    drop(unsafe { Box::from_raw(std::ptr::slice_from_raw_parts_mut(answer, len)) });
}
