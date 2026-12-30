//! Which stop's row already stands for a via, and when two names are one station.
use super::*;
use crate::geo::dist_m;
use crate::search_intent::{fold, words};
use std::collections::BTreeSet;
use times::Frame;

/// What the timetable and the maps call a town's main station, beside the town's name: "Zürich HB",
/// "Bern, Bahnhof", "Genève, gare Cornavin".
const STATION: [&str; 19] = [
    "bahnhof",
    "hauptbahnhof",
    "hb",
    "hbf",
    "bhf",
    "bf",
    "bahnhofplatz",
    "bahnhofquai",
    "station",
    "gare",
    "stazione",
    "staziun",
    "sbb",
    "cff",
    "ffs",
    "sbbcffffs",
    "cornavin",
    "centrale",
    "main",
];
const SMALL: [&str; 4] = ["de", "la", "du", "di"];
/// The most a station's own stops are apart: its platforms, the forecourt, the trams beside it.
const STATION_M: f64 = 300.;
const SAME_M: f64 = 25.;

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize, Default, Clone)]
#[serde(rename_all = "camelCase", default)]
pub(super) struct End {
    pub(super) title: String,
    pub(super) id: String,
    pub(super) point: Option<Point>,
}

impl End {
    fn metres(&self, o: &Self) -> f64 {
        let at = |p: &Point| Place { lat: p.lat, lon: p.lon };
        self.point.as_ref().zip(o.point.as_ref()).map_or(f64::INFINITY, |(a, b)| dist_m(at(a), at(b)))
    }
    fn is_station(&self) -> bool {
        self.id.starts_with("st:")
    }
    /// A town or a café beside the tracks is no stop of the station.
    fn is_stop(&self) -> bool {
        self.is_station() || words(&fold(&self.title)).any(|w| w != "main" && STATION.contains(&w))
    }
    fn core(&self) -> BTreeSet<String> {
        words(&fold(&without_side(&self.title)))
            .filter(|w| !STATION.contains(w) && !SMALL.contains(w))
            .map(str::to_owned)
            .collect()
    }
    fn same_end(&self, o: &Self) -> bool {
        if self.is_station() && o.is_station() {
            return self.id == o.id;
        }
        !self.id.is_empty() && self.id == o.id || self.metres(o) < SAME_M
    }
    /// The same stop, or another of the same station: "Bern" and "Bern, Bahnhof", but not "Bern, Bärenplatz".
    fn same_station(&self, o: &Self) -> bool {
        self.same_end(o) || self.is_stop() && o.is_stop() && self.metres(o) < STATION_M && self.core() == o.core()
    }
}

/// "Zürich, Sihlquai/HB" names the side of the station the stop is on.
fn without_side(title: &str) -> String {
    let mut out = String::new();
    let mut rest = title;
    while let Some(at) = rest.find("/HB") {
        let (before, after) = (&rest[..at], &rest[at + 1..]);
        let side = before.rfind(|c: char| c.is_whitespace() || c == ',' || c == '/');
        let keep = side.map_or(0, |i| i + before[i..].chars().next().map_or(0, char::len_utf8));
        let whole = !after[2..].starts_with(|c: char| c.is_ascii_alphanumeric() || c == '_');
        if whole && keep < at {
            out.push_str(&before[..keep]);
        } else {
            out.push_str(&rest[..=at]);
        }
        out.push_str("HB");
        rest = &after[2..];
    }
    out + rest
}

/// The places of a trip in order, by index, without one that comes right after itself.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize, Default)]
#[serde(rename_all = "camelCase", default)]
pub struct Distinct {
    places: Vec<End>,
}
impl Distinct {
    pub(super) fn distinct(self) -> Vec<usize> {
        let p = &self.places;
        (0..p.len()).filter(|&i| i == 0 || !p[i - 1].same_station(&p[i])).collect()
    }
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize, Clone, Copy, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub(super) enum Row {
    Start,
    End,
    Board,
    Alight,
}

/// Whose row says the via: the start, the destination, or where the ride of `step` is boarded or left.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct Host {
    pub(super) row: Row,
    pub(super) step: usize,
}

/// None where the via has a row of its own (reached on foot) or the ride goes through it.
pub(super) fn host(
    steps: &[Frame],
    (i, stop): (usize, Option<usize>),
    via: &End,
    origin: Option<&str>,
    destination: Option<&str>,
) -> Option<Host> {
    let s = &steps[i];
    let next_to = |k: usize, side| steps.get(k).is_some_and(|x| x.via == Some(side));
    let before = |i: usize| i.checked_sub(1).map(|k| (Row::Alight, k));
    let rows = match s.kind {
        Kind::Change => [before(i), Some((Row::Board, i + 1))],
        Kind::Ride if stop == Some(0) => [None, Some((Row::Board, i))],
        Kind::Ride if stop.is_some_and(|k| k + 1 == s.stops.len()) => [Some((Row::Alight, i)), None],
        Kind::Ride => [None, None],
        // the walks to it and on from it: the rides right before and after them
        _ => {
            let first = if s.via == Some(Side::From) && i > 0 && next_to(i - 1, Side::To) { i - 1 } else { i };
            let last = if s.via == Some(Side::To) && next_to(i + 1, Side::From) { i + 1 } else { i };
            [before(first), Some((Row::Board, last + 1))]
        }
    };
    let rows: Vec<_> = rows
        .into_iter()
        .flatten()
        .filter_map(|(row, step)| {
            let ride = steps.get(step)?;
            let end = if row == Row::Board { &ride.board } else { &ride.alight };
            Some((Host { row, step }, end.as_ref()?))
        })
        .collect();
    let at = rows
        .iter()
        .position(|(_, e)| via.is_station() && e.id == via.id)
        .or_else(|| rows.iter().position(|(_, e)| e.same_station(via)));
    if let Some(at) = at {
        return rows.into_iter().nth(at).map(|(host, _)| host);
    }
    // (the ends are known by their names only)
    s.via?;
    let name = fold(&via.title);
    let is = |end: Option<&str>| end.is_some_and(|e| fold(e) == name);
    if i == 0 && is(origin) {
        return Some(Host { row: Row::Start, step: 0 });
    }
    let rest = &steps[i..];
    (is(destination) && rest.iter().any(|x| x.final_walk) && rest.iter().all(|x| x.kind != Kind::Ride))
        .then_some(Host { row: Row::End, step: steps.len() - 1 })
}
