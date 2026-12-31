//! The rules for Android's own tests (apps/android/app/build.gradle), which run on a computer without the engine's library: a question a line in, an
//! answer a line out.
//! `cargo run -p kante-rules --example door`

use std::io::{stdin, stdout, BufRead, Write};

fn main() {
    let mut out = stdout().lock();
    for question in stdin().lock().lines().map_while(Result::ok) {
        let said = kante_rules::answer(&question);
        if writeln!(out, "{said}").and_then(|_| out.flush()).is_err() {
            break;
        }
    }
}
