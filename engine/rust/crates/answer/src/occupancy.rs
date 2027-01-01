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

#[derive(Clone, Copy)]
pub struct CompactCall {
    pub secs: Secs,
    pub uic_idx: u16,
    pub levels: u8,
}

/// Compact per-day occupancy forecast for the local client (zero HashMap, ~8 B/call).
#[derive(Default)]
pub struct CompactDay {
    pub date: Date,
    pub uics: Vec<u32>,
    /// Sorted by `(operator, number)` -> `(call_off, call_len)`.
    pub trains: Vec<(u32, u32, u32, u16)>,
    pub calls: Vec<CompactCall>,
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
    /// Global `(min_secs, max_secs)` of calls across the forecast, so clients skip adjacent days when impossible.
    #[serde(skip)]
    pub secs_range: Option<(Secs, Secs)>,
    /// Compact client-side day storage (replaces `trains`/`calls` in local clients).
    #[serde(skip)]
    pub compact: Vec<CompactDay>,
    /// When it was read: another forecast, another number.
    #[serde(skip)]
    pub version: u64,
}

impl Forecast {
    pub fn loaded(&self) -> bool {
        !self.trains.is_empty() || !self.compact.is_empty()
    }
    pub fn compute_secs_range(&self) -> Option<(Secs, Secs)> {
        if let Some(r) = self.secs_range {
            return Some(r);
        }
        if self.calls.is_empty() {
            return None;
        }
        let (mut lo, mut hi) = (Secs::MAX, Secs::MIN);
        for c in &self.calls {
            lo = lo.min(c.secs);
            hi = hi.max(c.secs);
        }
        Some((lo, hi))
    }
    pub fn add_compact(&mut self, day: CompactDay) {
        if let Some(existing) = self.compact.iter_mut().find(|d| d.date == day.date) {
            *existing = day;
        } else {
            self.compact.push(day);
        }
    }
    pub fn at(&self, operator: u32, date: Date, number: u32, uic: u32, secs: Secs) -> Option<(Level, Level)> {
        if !self.compact.is_empty() {
            let mut best: Option<(Secs, Level, Level)> = None;
            for shift in [0, 1, -1] {
                let d = date + shift;
                let Some(day) = self.compact.iter().find(|x| x.date == d) else { continue };
                let Ok(uic_idx) = day.uics.binary_search(&uic) else { continue };
                let uic_idx = uic_idx as u16;
                let Ok(ti) = day.trains.binary_search_by_key(&(operator, number), |t| (t.0, t.1)) else { continue };
                let (_, _, off, len) = day.trains[ti];
                let want = secs - shift * DAY;
                for c in &day.calls[off as usize..off as usize + len as usize] {
                    if c.uic_idx == uic_idx {
                        let diff = (c.secs - want).abs();
                        if diff <= SLACK_S && best.is_none_or(|(b, _, _)| diff < b) {
                            best = Some((diff, c.levels >> 4, c.levels & 0x0f));
                        }
                    }
                }
            }
            return best.map(|(_, a, b)| (a, b)).filter(|&(a, b)| a != 0 || b != 0);
        }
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
        let dep = tt.dep(trip, pos);
        if let (Some(have), Some(ground), Some((from, to))) = (&f.have, &self.ground, f.days) {
            let range = f.secs_range;
            for shift in [-1i32, 0, 1] {
                let d = date + shift;
                if d < from || d > to || have.contains(&d) {
                    continue;
                }
                if let Some((smin, smax)) = range {
                    let want = dep - shift * DAY;
                    if want < smin - SLACK_S || want > smax + SLACK_S {
                        continue;
                    }
                }
                ground.want(format!("occupancy/{d}"));
            }
        }
        f.at(operator, date, number, uic, dep)
    }
}
