//! How full trains are expected to be.

use crate::state::App;
use kante_core::{
    time::{Date, Secs, DAY},
    TripIdx,
};
use rustc_hash::{FxHashMap, FxHashSet};
use serde::{Deserialize, Serialize};

pub type Level = u8;
const SLACK_S: Secs = 20 * 60;

#[derive(Clone, Copy, Serialize, Deserialize)]
pub struct Call {
    pub uic: u32,
    pub secs: Secs,
    pub first: Level,
    pub second: Level,
}

/// Calls by operator, day and train number.
#[derive(Default, Serialize, Deserialize)]
pub struct Forecast {
    pub trains: FxHashMap<(u32, Date, u32), (u32, u32)>,
    pub calls: Vec<Call>,
    pub days: Option<(Date, Date)>,
    /// Where the days are loaded one by one (in a browser): those that are.
    #[serde(skip)]
    pub have: Option<FxHashSet<Date>>,
    /// When it was read: another forecast, another number.
    #[serde(skip)]
    pub version: u64,
}

impl Forecast {
    pub fn loaded(&self) -> bool {
        !self.trains.is_empty()
    }
    pub fn at(&self, operator: u32, date: Date, number: u32, uic: u32, secs: Secs) -> Option<(Level, Level)> {
        let mut best: Option<(Secs, Call)> = None;
        for shift in [0, 1, -1] {
            let Some(&(off, len)) = self.trains.get(&(operator, date + shift, number)) else { continue };
            let want = secs - shift * DAY;
            for c in &self.calls[off as usize..(off + len) as usize] {
                let d = (c.secs - want).abs();
                if c.uic == uic && d <= SLACK_S && best.is_none_or(|(b, _)| d < b) {
                    best = Some((d, *c));
                }
            }
        }
        best.map(|(_, c)| (c.first, c.second)).filter(|&(a, b)| a != 0 || b != 0)
    }
}

impl App {
    pub fn occupancy_at(&self, trip: TripIdx, date: Date, pos: usize) -> Option<(Level, Level)> {
        let (f, stops) = (self.occupancy.read().clone(), self.trip_stops(trip));
        if (!f.loaded() && f.have.is_none()) || pos + 1 >= stops.len() {
            return None;
        }
        let tt = &self.tt;
        let number = tt.str(tt.trips[trip as usize].short_name).parse::<u32>().ok()?;
        let operator = tt.agencies.get(tt.trip_line(trip).agency as usize)?.gtfs_id.parse::<u32>().ok()?;
        let uic = tt.stations[self.stop_station(stops[pos]) as usize].didok;
        if uic == 0 {
            return None;
        }
        if let (Some(have), Some(ground), Some((from, to))) = (&f.have, &self.ground, f.days) {
            for d in (date - 1).max(from)..=(date + 1).min(to) {
                if !have.contains(&d) {
                    ground.want(format!("occupancy/{d}"));
                }
            }
        }
        f.at(operator, date, number, uic, tt.dep(trip, pos))
    }
}
