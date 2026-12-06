//! A moment a client asks about: the one way a time from a request gets into the engine.
//!
//! Every time a request carries (a query's `time`/`t`, a plan's or walk's `time`, a plan page's time) is a
//! [`Moment`], whose only constructor checks it: within about a year of now. Further out there is no timetable,
//! and `kante_core::time::from_unix` (which panics on a time chrono cannot place) and the date arithmetic must
//! not be handed a time a client made up. Request types hold a `Moment`, not an `i64`, so a new endpoint cannot
//! forget the check: as a field it is checked when the request is read (serde), and a request read another way
//! (protobuf) gets one through `Moment::try_from`.

use kante_core::hours::WalkTime;
use kante_core::time::{self, Date, Secs};
use serde::Deserialize;
use std::fmt;

/// How far from now a moment may be asked about.
const RANGE_S: u64 = 400 * 86_400;

/// Unix seconds, within [`RANGE_S`] of now.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Deserialize)]
#[serde(try_from = "i64")]
pub struct Moment(i64);

/// A time too far from now to ask about.
#[derive(Debug)]
pub struct OutOfRange;

impl fmt::Display for OutOfRange {
    fn fmt(&self, f: &mut fmt::Formatter) -> fmt::Result {
        f.write_str("time out of range")
    }
}

impl std::error::Error for OutOfRange {}

impl From<OutOfRange> for String {
    fn from(e: OutOfRange) -> String {
        e.to_string()
    }
}

pub fn now_unix() -> i64 {
    std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_secs() as i64).unwrap_or(0)
}

impl TryFrom<i64> for Moment {
    type Error = OutOfRange;
    fn try_from(t: i64) -> Result<Moment, OutOfRange> {
        if t.abs_diff(now_unix()) > RANGE_S {
            return Err(OutOfRange);
        }
        Ok(Moment(t))
    }
}

impl Moment {
    pub fn now() -> Moment {
        Moment(now_unix())
    }

    /// Unix seconds.
    pub fn unix(self) -> i64 {
        self.0
    }

    /// The service date and the seconds since its start ([`time::from_unix`]).
    pub fn service_time(self) -> (Date, Secs) {
        time::from_unix(self.0)
    }

    /// The local time in Switzerland, for opening hours.
    pub fn walk_time(self) -> WalkTime {
        WalkTime::from_unix(self.0)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_moments_near_now_are_taken() {
        let now = now_unix();
        for t in [now, now - 86_400, now + 300 * 86_400] {
            assert_eq!(Moment::try_from(t).map(Moment::unix).ok(), Some(t));
        }
        // far off, and the ends of i64 (whose distance from now does not fit an i64)
        for t in [now + 500 * 86_400, now - 500 * 86_400, i64::MAX, i64::MIN, 99_999_999_999_999] {
            assert!(Moment::try_from(t).is_err(), "{t}");
        }
    }

    #[test]
    fn a_request_with_a_time_out_of_range_is_not_read() {
        #[derive(Deserialize)]
        struct P {
            t: Option<Moment>,
        }
        let read = |s: &str| serde_json::from_str::<P>(s).map(|p| p.t.map(Moment::unix));
        assert_eq!(read("{}").unwrap(), None);
        let now = now_unix();
        assert_eq!(read(&format!("{{\"t\":{now}}}")).unwrap(), Some(now));
        let e = read("{\"t\":99999999999999}").unwrap_err().to_string();
        assert!(e.contains("time out of range"), "{e}");
    }
}
