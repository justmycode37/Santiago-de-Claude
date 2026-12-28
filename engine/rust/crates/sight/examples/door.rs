//! The door for the apps' own tests, which run on a computer without the engine's library: a line in ("sign {…}"), a line out.
//! `cargo run -p kante-sight --example door`

use std::io::{stdin, stdout, BufRead, Write};

fn main() {
    let (mut door, mut out) = (kante_sight::door::Door::default(), stdout().lock());
    for line in stdin().lock().lines().map_while(Result::ok) {
        let (what, json) = line.split_once(' ').unwrap_or((&line, ""));
        let said = door.ask(what, json.as_bytes());
        if writeln!(out, "{said}").and_then(|_| out.flush()).is_err() {
            break;
        }
    }
}
