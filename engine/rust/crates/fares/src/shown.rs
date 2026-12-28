//! The price a journey shows beside its ticket.
use crate::{day, stop_key, was_made, Card, Money, Trip};
use serde::{Deserialize, Serialize};

/// The standard second-class fare of a journey, as transport.opendata.ch says it, in CHF.
#[derive(Clone, Copy, Debug, Default, Deserialize, Serialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Quote {
    pub fare: Option<f64>,
    pub half_fare: Option<f64>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "kebab-case")]
pub enum Rate {
    Full,
    HalfFare,
}

#[derive(Clone, Debug, PartialEq, Serialize)]
#[serde(tag = "as", rename_all = "kebab-case", rename_all_fields = "camelCase")]
pub enum Shown {
    /// The fare of today.
    Live { rate: Rate, amount: Money },
    /// Both, for somebody who has not said which travelcard they have.
    Both { full: Money, half: Money },
    /// What the last trip on this way cost, on `date`.
    Saved { rate: Rate, amount: Money, date: String },
    /// They have a GA: "GA" where a price would be.
    Ga,
}

/// What the latest trip on a way cost.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct LastPaid {
    pub fare: Option<Money>,
    pub half_fare: Option<Money>,
    pub date: String,
}

/// Of the trips made from here to there, the latest of which a fare is known. The way back is another way.
pub fn last_paid(trips: &[Trip], from: &str, to: &str, now: i64) -> Option<LastPaid> {
    let today = day::written(day::swiss(now)?);
    let ends = (stop_key(from), stop_key(to));
    if ends.0.is_empty() || ends.1.is_empty() {
        return None;
    }
    let known = |t: &&Trip| {
        t.date <= today
            && day::read(&t.date).is_some()
            && was_made(t, now)
            && (Money::price(t.fare).is_some() || Money::price(t.half_fare).is_some())
            && (stop_key(&t.from), stop_key(&t.to)) == ends
    };
    // (of two at the same time the first in the list, which is the one kept last)
    let latest =
        trips.iter().filter(known).rev().max_by_key(|t| (&t.date, t.departure.as_deref().and_then(day::instant)))?;
    Some(LastPaid {
        fare: Money::price(latest.fare),
        half_fare: Money::price(latest.half_fare),
        date: latest.date.clone(),
    })
}

/// The fare of today at the traveller's rate; else what they paid at it the last time; else the fare of today at the other rate, which is named with it.
pub fn shown(quote: &Quote, last: Option<&LastPaid>, card: Option<Card>) -> Option<Shown> {
    let live = (Money::price(quote.fare), Money::price(quote.half_fare));
    let paid = (last.and_then(|l| l.fare), last.and_then(|l| l.half_fare));
    let known = live.0.or(live.1).or(paid.0).or(paid.1).is_some();
    match (card, live) {
        (Some(Card::Ga), _) => return known.then_some(Shown::Ga),
        (None, (Some(full), Some(half))) => return Some(Shown::Both { full, half }),
        _ => {}
    }
    let of = |(full, half): (Option<Money>, Option<Money>), rate| if rate == Rate::HalfFare { half } else { full };
    let (own, other) = match card {
        Some(Card::HalfFare) => (Rate::HalfFare, Rate::Full),
        _ => (Rate::Full, Rate::HalfFare),
    };
    let today = |rate| of(live, rate).map(|amount| Shown::Live { rate, amount });
    let before = || {
        of(paid, own).map(|amount| Shown::Saved {
            rate: own,
            amount,
            date: last.map(|l| l.date.clone()).unwrap_or_default(),
        })
    };
    today(own).or_else(before).or_else(|| today(other))
}
