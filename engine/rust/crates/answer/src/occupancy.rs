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

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn forecast_lookup_handles_slack_midnight_wrap_and_zero_levels() {
        let mut f = Forecast::default();
        assert!(!f.loaded());

        // Train on day 20_000 with two calls at same UIC: picks closest within SLACK_S (20 min).
        f.calls.extend([
            Call { uic: 8507000, secs: 36_000, first: 1, second: 2 },
            Call { uic: 8507000, secs: 36_600, first: 3, second: 3 },
            // Midnight-crossing call on day 20_000 (00:05 next morning = DAY + 300).
            Call { uic: 8503000, secs: DAY + 300, first: 2, second: 1 },
            // Zero levels mean unknown occupancy and are filtered out.
            Call { uic: 8500010, secs: 40_000, first: 0, second: 0 },
            // Early-morning call on day 20_001 matched from day 20_000 past midnight.
            Call { uic: 8507000, secs: 180, first: 1, second: 0 },
        ]);
        f.trains.insert((11, 20_000, 701), (0, 4));
        f.trains.insert((11, 20_001, 701), (4, 1));
        assert!(f.loaded());

        assert_eq!(f.at(11, 20_000, 701, 8507000, 36_100), Some((1, 2)));
        assert_eq!(f.at(11, 20_000, 701, 8507000, 36_500), Some((3, 3)));
        assert_eq!(f.at(11, 20_000, 701, 8507000, 36_000 - SLACK_S), Some((1, 2)));
        assert_eq!(f.at(11, 20_000, 701, 8507000, 36_000 - SLACK_S - 1), None);

        // Shift -1 (stored on day 20_000 at DAY+300, queried on day 20_001 at 300).
        assert_eq!(f.at(11, 20_001, 701, 8503000, 300), Some((2, 1)));
        // Shift +1 (stored on day 20_001 at 180, queried on day 20_000 at DAY+180).
        assert_eq!(f.at(11, 20_000, 701, 8507000, DAY + 180), Some((1, 0)));

        // Both levels zero -> None.
        assert_eq!(f.at(11, 20_000, 701, 8500010, 40_000), None);
    }
}
