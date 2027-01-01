//! The Swiss clock. Summer time begins and ends at 01:00 UTC on the last Sundays of March and October.
use chrono::{DateTime, Datelike, Days, NaiveDate, NaiveDateTime, TimeDelta};

fn change(year: i32, month: u32) -> Option<NaiveDateTime> {
    let last = NaiveDate::from_ymd_opt(year, month, 31)?;
    last.checked_sub_days(Days::new(last.weekday().num_days_from_sunday().into()))?.and_hms_opt(1, 0, 0)
}
fn ahead(utc: NaiveDateTime) -> i64 {
    let is_summer = change(utc.year(), 3).zip(change(utc.year(), 10)).is_some_and(|(a, b)| (a..b).contains(&utc));
    if is_summer {
        7200
    } else {
        3600
    }
}
/// What the clocks say at this moment (Unix, s).
pub(super) fn clock(at: i64) -> Option<NaiveDateTime> {
    let utc = DateTime::from_timestamp(at, 0)?.naive_utc();
    utc.checked_add_signed(TimeDelta::seconds(ahead(utc)))
}
pub(super) fn day(at: i64) -> Option<NaiveDate> {
    clock(at).map(|t| t.date())
}
/// When the clocks say so, by whole hours. Of an hour there is twice, the second one.
pub(super) fn moment(day: NaiveDate, hour: u32) -> Option<i64> {
    let local = day.and_hms_opt(hour, 0, 0)?.and_utc().timestamp();
    let utc = DateTime::from_timestamp(local - 3600, 0)?.naive_utc();
    Some(local - ahead(utc))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_clocks_change_twice_a_year() {
        let day = |m, d| NaiveDate::from_ymd_opt(2026, m, d).unwrap();
        // 29 March and 25 October 2026
        for (at, said) in [
            (1_774_745_999, "2026-03-29 01:59:59"),
            (1_774_746_000, "2026-03-29 03:00:00"),
            (1_792_889_999, "2026-10-25 02:59:59"),
            (1_792_890_000, "2026-10-25 02:00:00"),
        ] {
            assert_eq!(clock(at).unwrap().to_string(), said);
        }
        assert_eq!(moment(day(3, 29), 4), Some(1_774_749_600));
        assert_eq!(moment(day(3, 28), 4), Some(1_774_749_600 - 23 * 3600));
        assert_eq!(moment(day(10, 25), 4), Some(1_792_897_200));
        assert_eq!(moment(day(10, 24), 4), Some(1_792_897_200 - 25 * 3600));
    }
}
