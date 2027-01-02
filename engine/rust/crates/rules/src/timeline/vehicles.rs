//! How a ride goes on: as another line, on another vehicle, or along part of a trip.
use super::*;
use crate::geo::bearing;

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize, Default, Clone, PartialEq)]
#[serde(rename_all = "camelCase", default)]
struct Shown {
    label: String,
    headsign: String,
}

/// The legs of a through ride, as each is shown.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize, Default)]
#[serde(rename_all = "camelCase", default)]
pub struct Turns {
    legs: Vec<Shown>,
}
impl Turns {
    /// The legs where the vehicle goes on as another line or to another place while you stay on board.
    pub(super) fn turns(self) -> Vec<usize> {
        (1..self.legs.len()).filter(|&n| self.legs[n] != self.legs[n - 1]).collect()
    }
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize, Default, PartialEq)]
#[serde(rename_all = "camelCase", default)]
struct Vehicle {
    trip: String,
    date: String,
    mode: i32,
    category: String,
    name: String,
}
impl Vehicle {
    fn line(&self) -> (i32, &str, &str) {
        (self.mode, &self.category, &self.name)
    }
}

/// The traveller is on `trip` in place of the vehicle planned for a ride.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize, Default)]
#[serde(rename_all = "camelCase", default)]
pub struct Swap {
    legs: usize,
    was: Vehicle,
    trip: Vehicle,
    cancelled: bool,
    stops: Vec<Station>,
    calls: Vec<Station>,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct Span {
    first: usize,
    last: usize,
}
impl Swap {
    /// The calls of `trip` to board and to get off at: another vehicle of the line, with the same stops between.
    /// None: it is none, or the same one, or they stay seated while it goes on as another trip.
    pub(super) fn swap(self) -> Option<Span> {
        let want: Vec<_> = self.stops.iter().filter(|s| !s.skipped).map(|s| &s.id).collect();
        let calls: Vec<_> = self.calls.iter().enumerate().filter(|(_, s)| !s.skipped).collect();
        let same = self.trip.trip == self.was.trip && self.trip.date == self.was.date;
        if self.legs != 1 || self.cancelled || same || self.trip.line() != self.was.line() {
            return None;
        }
        let ids: Vec<_> = calls.iter().map(|(_, s)| &s.id).collect();
        let k = same_stops(&want, &ids)?;
        Some(Span { first: calls[k].0, last: calls[k + want.len() - 1].0 })
    }
}
/// Where in the stations a trip serves are all those a ride does, one right after the other. A ride has one to board at
/// and another to get off at, and each is known. Both the followed trip and the one on show ask here.
pub(crate) fn same_stops(ride: &[&String], trip: &[&String]) -> Option<usize> {
    if ride.len() < 2 || ride.iter().any(|id| id.is_empty()) {
        return None;
    }
    trip.windows(ride.len()).position(|w| w == ride)
}

/// Part of a trip, from the call `from` to the call `to` (by `seq`), and of its drawn path.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize, Default)]
#[serde(rename_all = "camelCase", default)]
pub struct Cut {
    calls: Vec<u32>,
    from: u32,
    to: u32,
    path_at: Vec<u32>,
    straight_hops: Vec<u32>,
    /// How many points the path has.
    points: usize,
    /// The calls that must be in it: one restored since the plan is only on the live trip's path.
    stops: Vec<u32>,
    /// Where the calls are, for the direction it leaves in.
    places: Vec<Option<Point>>,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct Piece {
    pub(super) first: usize,
    last: usize,
    pub(super) track: Option<Track>,
    /// Which way it leaves, in whole degrees. The one of a ride from another stop says nothing here.
    bearing: Option<f64>,
}
/// Points `first` to `last` of the path, with the place in them of each call.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct Track {
    pub(super) first: usize,
    pub(super) last: usize,
    pub(super) path_at: Vec<usize>,
    straight_hops: Vec<usize>,
}
impl Cut {
    pub(super) fn new(
        calls: Vec<u32>,
        (from, to): (u32, u32),
        path_at: Vec<u32>,
        points: usize,
        stops: Vec<u32>,
    ) -> Self {
        Self { calls, from, to, path_at, points, stops, ..Default::default() }
    }
    pub(super) fn cut(self) -> Option<Piece> {
        let find = |seq| self.calls.iter().position(|&s| s == seq);
        let (first, last) = (find(self.from)?, find(self.to)?);
        if last <= first {
            return None;
        }
        let mut places =
            self.places.iter().take(last + 1).skip(first).flatten().map(|p| Place { lat: p.lat, lon: p.lon });
        let bearing = places.next().zip(places.next()).map(|(a, b)| bearing(a, b).round() % 360.);
        Some(Piece { first, last, track: self.track(first, last), bearing })
    }
    /// None without a usable path: the calls are then joined by straight lines.
    fn track(&self, first: usize, last: usize) -> Option<Track> {
        let at = self.path_at.get(first..=last).filter(|_| self.path_at.len() == self.calls.len())?;
        let at: Vec<_> = at.iter().map(|&p| p as usize).collect();
        let (lo, hi) = (at[0], at[at.len() - 1]);
        let calls = &self.calls[first..=last];
        if self.stops.iter().any(|s| !calls.contains(s)) {
            return None;
        }
        if hi <= lo || hi >= self.points || at.windows(2).any(|w| w[0] > w[1]) {
            return None;
        }
        Some(Track {
            first: lo,
            last: hi,
            path_at: at.iter().map(|p| p - lo).collect(),
            straight_hops: self
                .straight_hops
                .iter()
                .map(|&h| h as usize)
                .filter(|h| (first..last).contains(h))
                .map(|h| h - first)
                .collect(),
        })
    }
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize, Default, Clone, Copy)]
#[serde(rename_all = "camelCase", default)]
struct Passing {
    arr: Option<f64>,
    dep: Option<f64>,
}

/// A plan from on board `trip`. The engine lets its first ride begin at a stop still to come.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize, Default)]
#[serde(rename_all = "camelCase", default)]
pub struct Aboard {
    /// The trip `from` the call passed last `to` where the ride ends.
    trip: Cut,
    /// When it is at each of its calls, in seconds.
    times: Vec<Passing>,
    /// The call the engine lets the ride begin at.
    board: u32,
    /// The journey's own times.
    dep: f64,
    arr: f64,
}
/// The first ride goes along `ride`, and the journey sets out (and is to be left for) at `dep`.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct Underway {
    ride: Piece,
    dep: f64,
    duration_s: f64,
}
impl Aboard {
    /// None: it begins there already, or the trip does not have that part. The plan is good as it is.
    pub(super) fn along(self) -> Option<Underway> {
        if self.trip.from >= self.board {
            return None;
        }
        let ride = self.trip.cut()?;
        let at = self.times.get(ride.first).and_then(|t| t.dep.or(t.arr));
        let dep = at.map_or(self.dep, |t| t.min(self.dep));
        Some(Underway { ride, dep, duration_s: (self.arr - dep).max(0.) })
    }
}
