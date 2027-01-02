//! Which trip is moving with the traveller? Fixes and confirmation use milliseconds,
//! stop times and scores use seconds. `watch`: another one than planned while a journey is followed (`follow`).
//! `find`: for who is in a vehicle already, whichever it is. The engine on the device asks it, and which trips to read before (`pick`).
pub mod find;
mod fixes;
mod line;
pub mod pick;
#[cfg(test)]
mod tests;
mod trip;
pub mod watch;

pub use crate::geo::Place;
pub use fixes::Fix;
use fixes::{heading, motion, pace, recent};
pub use line::Point;
use serde::{Deserialize, Serialize};
#[cfg(test)]
use serde_json::{json, Value};
use std::collections::HashSet;
pub use trip::{Around, Call, Whole};
pub(super) use trip::{Candidate, Stop};
use trip::{Match, Trip};

const RIVAL_S: f64 = 40.0;

#[derive(Clone, Debug, PartialEq)]
struct Seen {
    key: String,
    at: f64,
    n: u32,
}

#[derive(Copy, Clone)]
#[cfg_attr(test, derive(Serialize), serde(tag = "kind", rename_all = "lowercase"))]
enum Decision<'a> {
    None,
    Unsure,
    Planned { key: &'a str, strong: bool },
    Ride { index: usize, r#match: Match<'a> },
}

impl Decision<'_> {
    fn confirm(self, seen: Option<Seen>, at: f64) -> Option<Seen> {
        let Self::Ride { r#match: m, .. } = self else { return None };
        let Some(last) = seen.filter(|s| s.key == m.key && at - s.at <= 90_000.) else {
            return Some(Seen { key: m.key.into(), at, n: 1 });
        };
        if at - last.at < 15_000. {
            return Some(last);
        }
        Some(Seen { at, n: last.n.saturating_add(1), ..last })
    }
}

fn detect<'a>(cands: &'a [Candidate], win: &[Fix], now: f64, crowded: bool) -> (Decision<'a>, Decision<'a>) {
    use Decision::*;
    let crowded = crowded || cands.iter().any(|c| c.unknown);
    let mut planned = HashSet::new();
    let best = cands
        .iter()
        .filter(|c| c.planned)
        .filter_map(|c| {
            let m = Trip::new(c)?.track(win, now)?;
            planned.insert(m.key);
            Some(m)
        })
        .min_by(|a, b| a.score.total_cmp(&b.score));
    let local = best.map_or(None, |m| Planned { key: m.key, strong: m.score < RIVAL_S });
    if matches!(local, Planned { strong: true, .. }) {
        return (local, local);
    }
    if crowded {
        return (local, Unsure);
    }
    // Only a planned section that still fits takes precedence over its full trip.
    let fits: Vec<_> = cands
        .iter()
        .enumerate()
        .filter(|(_, c)| !c.planned && !planned.contains(c.key.as_str()))
        .filter_map(|(i, c)| Some((i, Trip::new(c)?.track(win, now)?)))
        .collect();
    let Some(&(index, m)) = fits.iter().min_by(|a, b| a.1.score.total_cmp(&b.1.score)) else {
        return (local, local);
    };
    let decision = if best.is_some_and(|p| p.score <= m.score) {
        local
    } else if best.is_some_and(|p| p.score - m.score < RIVAL_S)
        || fits.iter().any(|(_, other)| other.key != m.key && other.score - m.score < RIVAL_S)
    {
        Unsure
    } else {
        Ride { index, r#match: m }
    };
    (local, decision)
}
