//! docs/shared-trips.md
use crate::json;
use kante_share::{read, write, Trip};
use serde::Deserialize;
use serde_json::Value;

/// `now` in seconds since 1970; `link` is what comes after the "#".
#[derive(Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum Question {
    Write { trip: Trip },
    Send { trip: Trip },
    Read { link: String, now: u32 },
}

pub fn answer(question: Question) -> Value {
    match question {
        Question::Send { trip } => json(kante_share::send(&trip)),
        Question::Write { trip } => json(write(&trip)),
        Question::Read { link, now } => json(read(&link, now)),
    }
}
