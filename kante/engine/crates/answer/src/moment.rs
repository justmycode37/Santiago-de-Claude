//! Checked request timestamps (within ~1 year of now).

use kante_core::{hours::WalkTime, time::{self, Date, Secs}};
use serde::Deserialize;
use std::fmt;
#[cfg(not(all(target_arch = "wasm32", target_os = "unknown")))]
pub use std::time::{Instant, SystemTime, UNIX_EPOCH};
#[cfg(all(target_arch = "wasm32", target_os = "unknown"))]
pub use web_time::{Instant, SystemTime, UNIX_EPOCH};

const RANGE_S: u64 = 400 * 86_400;

#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Deserialize)]
#[serde(try_from = "i64")]
pub struct Moment(i64);

#[derive(Debug)]
pub struct OutOfRange;
impl fmt::Display for OutOfRange { fn fmt(&self, f: &mut fmt::Formatter) -> fmt::Result { f.write_str("time out of range") } }
impl std::error::Error for OutOfRange {}
impl From<OutOfRange> for String { fn from(e: OutOfRange) -> String { e.to_string() } }

pub fn now_unix() -> i64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_secs() as i64).unwrap_or(0)
}

impl TryFrom<i64> for Moment {
    type Error = OutOfRange;
    fn try_from(t: i64) -> Result<Moment, OutOfRange> { (t.abs_diff(now_unix()) <= RANGE_S).then_some(Moment(t)).ok_or(OutOfRange) }
}

impl Moment {
    pub fn now() -> Moment { Moment(now_unix()) }
    pub fn unix(self) -> i64 { self.0 }
    pub fn service_time(self) -> (Date, Secs) { time::from_unix(self.0) }
    pub fn walk_time(self) -> WalkTime { WalkTime::from_unix(self.0) }
}
