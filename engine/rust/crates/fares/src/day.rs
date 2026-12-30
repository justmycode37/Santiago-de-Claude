//! Days and instants as the apps write them. Which day it is in Switzerland is worked out here: a table of the world's time zones would be the
//! biggest part of this library.
use chrono::{DateTime, Datelike, Days, NaiveDate, NaiveDateTime, TimeDelta, Timelike, Weekday};

/// The Swiss calendar day of an instant (milliseconds since 1970).
pub fn swiss(ms: i64) -> Option<NaiveDate> {
    swiss_time(ms).map(|t| t.date())
}

/// SBB's day passes hold until 05:00 of the next day.
pub fn is_night(ms: i64) -> bool {
    swiss_time(ms).is_some_and(|t| t.hour() < 5)
}

pub fn swiss_time(ms: i64) -> Option<NaiveDateTime> {
    let utc = DateTime::from_timestamp_millis(ms)?.naive_utc();
    // summer time from the last Sunday of March to that of October, from 01:00 to 01:00 UTC
    let turn = |month| {
        let last = NaiveDate::from_ymd_opt(utc.year(), month, 31)?;
        last.week(Weekday::Sun).first_day().and_hms_opt(1, 0, 0)
    };
    let summer = turn(3)? <= utc && utc < turn(10)?;
    utc.checked_add_signed(TimeDelta::hours(1 + summer as i64))
}

/// "2026-12-28", as it is written in the trips.
pub fn written(day: NaiveDate) -> String {
    day.format("%Y-%m-%d").to_string()
}

/// None: it is not written so.
pub fn read(day: &str) -> Option<NaiveDate> {
    NaiveDate::parse_from_str(day, "%Y-%m-%d").ok().filter(|d| written(*d) == day)
}

/// The last `n` days up to `today`, the oldest first.
pub fn last(n: u64, today: NaiveDate) -> impl Iterator<Item = String> {
    (0..n).rev().filter_map(move |back| today.checked_sub_days(Days::new(back)).map(written))
}

/// "2026-11-23T11:31:00.000Z", "2026-11-23T12:31:00+01:00" or, as transport.opendata.ch writes it, "…+0100", in milliseconds since 1970.
pub fn instant(iso: &str) -> Option<i64> {
    let iso = iso.trim();
    DateTime::parse_from_rfc3339(iso)
        .or_else(|_| DateTime::parse_from_str(iso, "%Y-%m-%dT%H:%M:%S%.f%z"))
        .ok()
        .map(|t| t.timestamp_millis())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_swiss_day_is_that_of_the_time_zones_table() {
        use chrono_tz::Europe::Zurich;
        // every half hour of twelve years, a minute to and at the full one
        let from = 1_735_689_600_000i64;
        for half_hour in 0..(12 * 366 * 48) {
            for ms in [from + half_hour * 1_800_000, from + half_hour * 1_800_000 - 1] {
                let there = DateTime::from_timestamp_millis(ms).unwrap().with_timezone(&Zurich);
                assert_eq!(swiss_time(ms), Some(there.naive_local()), "{there}");
            }
        }
        assert_eq!(swiss(i64::MAX), None);
    }

    #[test]
    fn a_day_is_read_as_it_is_written() {
        assert_eq!(read("2026-12-09").map(written).as_deref(), Some("2026-12-09"));
        for s in ["", "2026-12-9", "2026-13-01", "2026-12-09T11:00:00Z", "soon"] {
            assert_eq!(read(s), None, "{s}");
        }
    }

    #[test]
    fn instants_are_read_as_the_apps_wrote_them() {
        let noon = Some(1_796_814_000_000);
        for s in [
            "2026-12-09T11:00:00.000Z",
            "2026-12-09T12:00:00+01:00",
            "2026-12-09T12:00:00+0100",
            " 2026-12-09T11:00:00Z ",
        ] {
            assert_eq!(instant(s), noon, "{s}");
        }
        assert_eq!(instant("yesterday"), None);
        assert_eq!(instant(""), None);
    }
}
