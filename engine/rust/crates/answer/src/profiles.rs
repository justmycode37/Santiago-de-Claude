//! Learned running and waiting times between stations.

use kante_core::{time, StationIdx};
use rustc_hash::FxHashMap;

pub const ALL_DAY: usize = 24;
pub const MISSING: u16 = u16::MAX;
pub type Table = FxHashMap<(StationIdx, StationIdx), [u16; ALL_DAY + 1]>;

pub fn lookup(table: &Table, a: StationIdx, b: StationIdx, date: time::Date, aimed: Option<i64>) -> Option<i64> {
    let rows = table.get(&(a, b))?;
    let hourly = aimed.filter(|_| time::weekday(date) < 5).and_then(time::local_hour).map(|h| rows[h as usize]);
    let secs = hourly.filter(|&s| s != MISSING).unwrap_or(rows[ALL_DAY]);
    (secs != MISSING).then_some(i64::from(secs))
}

#[derive(Default, serde::Serialize, serde::Deserialize)]
pub struct Profiles {
    pub hop: Table,
    pub dwell: Table,
    /// When they were read: other times, another number.
    #[serde(skip)]
    pub version: u64,
}
impl Profiles {
    pub fn hop(&self, a: StationIdx, b: StationIdx, date: time::Date, aimed: Option<i64>) -> Option<i64> {
        lookup(&self.hop, a, b, date, aimed)
    }
    pub fn dwell(&self, a: StationIdx, b: StationIdx, date: time::Date, aimed: Option<i64>) -> Option<i64> {
        lookup(&self.dwell, a, b, date, aimed)
    }
}
