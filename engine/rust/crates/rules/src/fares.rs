//! docs/fares.md
use crate::json;
use kante_fares::{advise, connection, last_paid, quote, shown, spending, Card, LastPaid, Profile, Quote, Ride, Trip};
use serde::Deserialize;
use serde_json::Value;

/// `now` in milliseconds since 1970.
#[derive(Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum Question {
    Advise { trips: Vec<Trip>, profile: Profile, now: i64 },
    Spending { trips: Vec<Trip>, profile: Profile, now: i64 },
    LastPaid { trips: Vec<Trip>, from: String, to: String, now: i64 },
    Shown { quote: Quote, last: Option<LastPaid>, card: Option<Card> },
    Connection { answer: String, rides: Vec<Ride> },
    Quote { answer: String },
}

pub fn answer(question: Question) -> Value {
    match question {
        Question::Advise { trips, profile, now } => json(advise(&trips, &profile, now)),
        Question::Spending { trips, profile, now } => json(spending(&trips, &profile, now)),
        Question::LastPaid { trips, from, to, now } => json(last_paid(&trips, &from, &to, now)),
        Question::Shown { quote, last, card } => json(shown(&quote, last.as_ref(), card)),
        Question::Connection { answer, rides } => json(connection(&answer, &rides)),
        Question::Quote { answer } => json(quote(&answer)),
    }
}
