//! Opening hours for search, place cards and Explore. Input is Swiss wall
//! time. Unknown, explicitly closed and unspecified holiday hours are distinct.
mod calendar;
use calendar::{easter, first, Calendar, WEEK};
use chrono::{Datelike, Days, NaiveDate as Date};
use serde::Deserialize;
use serde_json::{json, Value};
use std::borrow::Cow;
use std::collections::{BTreeMap, VecDeque};
use std::sync::{Arc, Mutex};

const DAY: i32 = 1440;
const NAMES: [&str; 10] = [
    "Monday",
    "Tuesday",
    "Wednesday",
    "Thursday",
    "Friday",
    "Saturday",
    "Sunday",
    "Public holidays",
    "Day before a public holiday",
    "Day after a public holiday",
];
const OFFSETS: [i32; 3] = [0, 1, -1];
type Span = [i32; 2];
type Spans = Vec<Span>;
type Values = BTreeMap<String, String>;

#[derive(Deserialize)]
pub(super) struct Wall {
    year: i32,
    month: u32,
    day: u32,
    #[serde(default)]
    hour: i32,
    #[serde(default)]
    minute: i32,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub(super) enum Question {
    State { value: String, now: Wall },
    Week(String),
    Lines(String),
    Today { lines: Vec<String>, now: Wall },
    Holiday(Wall),
    Weeks { values: Values, now: Wall },
    Intervals { values: Values, now: Wall },
}

impl Wall {
    fn date(&self) -> Option<Date> {
        if !(1000..=9999).contains(&self.year) || !(0..24).contains(&self.hour) || !(0..60).contains(&self.minute) {
            return None;
        }
        Date::from_ymd_opt(self.year, self.month, self.day)
    }
}

impl Question {
    pub(super) fn answer(self) -> Value {
        match self {
            Self::State { value, now } => {
                let (Some(hours), Some(date)) = (parse(&value), now.date()) else { return Value::Null };
                let t = now.hour * 60 + now.minute;
                hours.state(date, t).map_or(Value::Null, |s| s.describe(date, t))
            }
            Self::Week(value) => json!(parse(&value).map(|h| h.week.clone())),
            Self::Lines(value) => json!(parse(&value).map(|h| h.lines()).unwrap_or_default()),
            Self::Today { lines, now } => json!(now.date().and_then(|d| today(&lines, d)).map_or(-1, |i| i as i32)),
            Self::Holiday(now) => json!(now.date().map(|date| match holiday(date) {
                Holiday::All => "all",
                Holiday::Some => "some",
                Holiday::None => "",
            })),
            Self::Weeks { values, now } => json!(weeks(values, &now)),
            Self::Intervals { values, now } => {
                let Some(date) = now.date() else { return json!({}) };
                let result: BTreeMap<_, _> = values
                    .into_iter()
                    .filter_map(|(key, value)| Some((key, visit(&value, date.to_epoch_days())?)))
                    .collect();
                json!(result)
            }
        }
    }
}

fn weekly(value: &str, date: Date) -> Option<(Cow<'_, str>, Arc<Schedule>)> {
    if value.len() > 4096 {
        return None;
    }
    if let Some(week) = parse(value) {
        return Some((Cow::Borrowed(value), week));
    }
    let calendar = Calendar { year: date.year(), month: date.month() as usize, day: date.day() as i32 };
    let reduced = calendar.week(value)?;
    let week = parse(&reduced)?;
    Some((Cow::Owned(reduced), week))
}

fn weeks(values: Values, now: &Wall) -> Values {
    let Some(date) = now.date() else { return Values::new() };
    values.into_iter().filter_map(|(key, value)| Some((key, weekly(&value, date)?.0.into_owned()))).collect()
}

/// The day, and the minutes of it, on a clock in Switzerland at this moment (ms since 1970): an hour ahead of UTC, and in summer two.
pub(super) fn swiss(ms: f64) -> (Date, i32) {
    let utc = (ms / 60_000.).floor() as i64;
    let at = |minutes: i64| (Date::from_epoch_days(minutes.div_euclid(1440) as i32), minutes.rem_euclid(1440) as i32);
    let (day, minute) = at(utc);
    let day = day.unwrap_or_default();
    // (it changes at one in the morning, UTC, on the last Sundays of March and October)
    let changed = |month| {
        let last = Date::from_ymd_opt(day.year(), month, 31).unwrap_or_default();
        let sunday = shift(last, -((weekday(last) as i32 + 1) % 7));
        (day, minute) >= (sunday, 60)
    };
    let (day, minute) = at(utc + if changed(3) && !changed(10) { 120 } else { 60 });
    (day.unwrap_or_default(), minute)
}

/// Whether it is open at this moment, if that can be said, and the line that says so.
pub(super) fn open_at(value: &str, ms: f64) -> Option<(Option<bool>, String)> {
    let hours = parse(value)?;
    let (date, t) = swiss(ms);
    let said = hours.state(date, t)?.describe(date, t);
    Some((said["open"].as_bool(), said["text"].as_str()?.into()))
}

/// A missing or unsupported schedule is unknown, an empty result is closed.
/// The date is a civil day count, independent of the device's local timezone.
pub(super) fn visit(value: &str, day: i32) -> Option<Spans> {
    let date = Date::from_epoch_days(day)?;
    if !(1000..=9999).contains(&date.year()) {
        return None;
    }
    let (_, schedule) = weekly(value, date)?;
    schedule.intervals(date)
}

fn weekday(d: Date) -> usize {
    d.weekday().num_days_from_monday() as usize
}
fn shift(d: Date, n: i32) -> Date {
    if n < 0 {
        d - Days::new((-n) as u64)
    } else {
        d + Days::new(n as u64)
    }
}

#[derive(PartialEq, Eq)]
enum Holiday {
    None,
    Some,
    All,
}

fn holiday(date: Date) -> Holiday {
    let y = date.year();
    let key = date.month() * 100 + date.day();
    let day = date.num_days_from_ce() - 1;
    let sunday = easter(y);
    let delta = day - sunday;
    if matches!(key, 101 | 801 | 1225) || delta == 39 {
        return Holiday::All;
    }
    let first_on = |month, dow: i32| {
        let start = first(y, month);
        start + (dow - start).rem_euclid(7)
    };
    let mut fahrt = first_on(4, 3);
    if sunday - 3 == fahrt {
        fahrt += 7;
    }
    if matches!(key, 102 | 106 | 301 | 319 | 501 | 623 | 629 | 815 | 922 | 925 | 1101 | 1208 | 1226 | 1231)
        || matches!(delta, -2 | 0 | 1 | 49 | 50 | 60)
        || day == fahrt
        || matches!(day - first_on(9, 6), 4 | 14 | 15)
    {
        return Holiday::Some;
    }
    Holiday::None
}

#[derive(Default)]
struct Schedule {
    week: [Spans; 7],
    special: [Option<Spans>; 3],
    // A later weekday selector can conflict with a holiday override.
    later: [bool; 7],
}

fn clock(s: &str) -> Option<i32> {
    let (h, m) = s.split_once(':')?;
    if !(1..=2).contains(&h.len()) || m.len() != 2 || !h.bytes().chain(m.bytes()).all(|b| b.is_ascii_digit()) {
        return None;
    }
    let (h, m) = (h.parse::<i32>().ok()?, m.parse::<i32>().ok()?);
    (m < 60).then_some(h * 60 + m)
}

fn times(s: &str) -> Option<Spans> {
    if s.eq_ignore_ascii_case("off") || s.eq_ignore_ascii_case("closed") {
        return Some(vec![]);
    }
    s.split(',')
        .map(|part| {
            let (a, b) = part.strip_suffix('+').unwrap_or(part).split_once('-')?;
            let (a, b) = (clock(a)?, clock(b)?);
            (a < DAY && b <= 2 * DAY).then_some([a, if b <= a { b + DAY } else { b }])
        })
        .collect()
}

fn put(target: &mut Spans, spans: &[Span], add: bool) {
    if !add || spans.is_empty() {
        target.clear();
    }
    target.extend_from_slice(spans);
    target.sort_unstable();
    target.dedup_by(|b, a| {
        if b[0] > a[1] {
            return false;
        }
        a[1] = a[1].max(b[1]);
        true
    });
}

fn day_name(s: &str) -> Option<usize> {
    WEEK.iter().position(|d| s.starts_with(d))
}
fn starts_day(s: &str) -> bool {
    s.starts_with("PH") || day_name(s).is_some()
}

impl Schedule {
    fn apply(&mut self, mut rule: &str, add: bool, first: bool) -> Option<()> {
        let mut days = [false; 7];
        let mut special = [false; 3];
        if !starts_day(rule) {
            if !first {
                return None;
            }
            days.fill(true);
        } else {
            loop {
                if let Some(rest) = rule.strip_prefix("PH") {
                    let (which, rest) = if let Some(s) = rest.strip_prefix(" -1 day") {
                        (1, s.strip_prefix('s').unwrap_or(s))
                    } else if let Some(s) = rest.strip_prefix(" +1 day") {
                        (2, s.strip_prefix('s').unwrap_or(s))
                    } else {
                        (0, rest)
                    };
                    special[which] = true;
                    rule = rest;
                } else {
                    let from = day_name(rule)?;
                    rule = &rule[2..];
                    let mut to = from;
                    if let Some(rest) = rule.strip_prefix('-') {
                        to = day_name(rest)?;
                        rule = &rest[2..];
                    }
                    for i in 0..=(to + 7 - from) % 7 {
                        days[(from + i) % 7] = true;
                    }
                }
                let Some(next) = rule.strip_prefix(',') else { break };
                rule = next;
            }
        }
        let spans = times(rule.trim())?;
        if special[0] && !add {
            self.later.fill(false);
        }
        for (i, applies) in days.into_iter().enumerate() {
            if applies {
                put(&mut self.week[i], &spans, add);
                self.later[i] = !special[0] && self.special[0].is_some();
            }
        }
        for (i, applies) in special.into_iter().enumerate() {
            if applies {
                put(self.special[i].get_or_insert_default(), &spans, add);
            }
        }
        if special[0] && add {
            self.later.fill(true);
        }
        Some(())
    }

    fn read(value: &str) -> Option<Self> {
        let mut h = Self::default();
        if value == "24/7" {
            h.week.fill(vec![[0, DAY]]);
            return Some(h);
        }
        let normalized = value
            .split_whitespace()
            .collect::<Vec<_>>()
            .join(" ")
            .replace('–', "-")
            .replace(" -", "-")
            .replace("- ", "-")
            .replace("PH-1 day", "PH -1 day");
        let mut first = true;
        for part in normalized.split(';') {
            let mut rule = String::new();
            let mut add = false;
            for piece in part.split(',').map(str::trim) {
                if piece.is_empty() {
                    return None;
                }
                if starts_day(piece)
                    && (rule.contains(':')
                        || rule.to_ascii_lowercase().ends_with("off")
                        || rule.to_ascii_lowercase().ends_with("closed"))
                {
                    h.apply(&rule, add, first)?;
                    first = false;
                    add = true;
                    rule.clear();
                }
                if !rule.is_empty() {
                    rule.push(',');
                }
                rule.push_str(piece);
            }
            h.apply(&rule, add, first)?;
            first = false;
        }
        Some(h)
    }
}

// The same places are evaluated every minute. Bound both cache entries and
// input length, and never retain dates, locations or search identifiers.
type Cache = VecDeque<(String, Option<Arc<Schedule>>)>;
static CACHE: Mutex<Cache> = Mutex::new(VecDeque::new());
fn parse(value: &str) -> Option<Arc<Schedule>> {
    let key = value.trim();
    if key.is_empty() || key.len() > 4096 {
        return None;
    }
    let mut cache = CACHE.lock().ok()?;
    if let Some(i) = cache.iter().position(|(k, _)| k == key) {
        let item = cache.remove(i)?;
        cache.push_front(item);
    } else {
        cache.push_front((key.into(), Schedule::read(key).map(Arc::new)));
        cache.truncate(256);
    }
    cache[0].1.clone()
}

fn hhmm(t: i32) -> String {
    format!("{:02}:{:02}", (t / 60) % 24, t % 60)
}
fn always(spans: &[Span]) -> bool {
    matches!(spans,[[0,b]] if *b>=DAY)
}

fn today(lines: &[String], date: Date) -> Option<usize> {
    let i = weekday(date);
    let hours = |i: usize| lines.get(i)?.split_once(": ").map(|(_, s)| s);
    if lines.len() < 7 {
        return None;
    }
    if holiday(date) == Holiday::All
        && !lines.iter().any(|s| s.starts_with("Public holidays: "))
        && !(0..lines.len()).all(|i| hours(i) == Some("Open 24 hours"))
    {
        return None;
    }
    for (n, offset) in OFFSETS.into_iter().enumerate() {
        let Some(j) = lines.iter().position(|s| s.split_once(": ").is_some_and(|(k, _)| k == NAMES[7 + n])) else {
            continue;
        };
        if hours(i) == hours(j) {
            continue;
        }
        match holiday(shift(date, offset)) {
            Holiday::All => return Some(j),
            Holiday::Some => return None,
            Holiday::None => {}
        }
    }
    Some(i)
}

enum State {
    Always,
    Holiday,
    Open(Option<i32>),
    Closed(Option<i32>),
}

impl State {
    fn describe(&self, date: Date, t: i32) -> Value {
        let (open, next) = match *self {
            Self::Always => return json!({"open":true,"always":true,"text":"Open 24 hours"}),
            Self::Holiday => return json!({"open":null,"text":"Public holiday · hours may differ"}),
            Self::Open(n) => (true, n),
            Self::Closed(n) => (false, n),
        };
        let head = if open { "Open" } else { "Closed" };
        let Some(next) = next else { return json!({"open":open,"text":head}) };
        let verb = if open { "Closes" } else { "Opens" };
        let (day, prefix) = if (open && next - t < DAY) || next < DAY {
            (None, String::new())
        } else if !open && next < 2 * DAY {
            (Some(-1), "tomorrow ".to_owned())
        } else {
            let i = (weekday(date) + (next / DAY) as usize) % 7;
            (Some(i as i32), format!("{} ", &NAMES[i][..3]))
        };
        let time = hhmm(next);
        json!({"open":open,"verb":verb,"day":day,"time":time,"text":format!("{head} · {verb} {prefix}{time}")})
    }
}

impl Schedule {
    fn lines(&self) -> Vec<String> {
        let lines = self.week.iter().map(Some).chain(self.special.iter().map(Option::as_ref));
        NAMES
            .into_iter()
            .zip(lines)
            .filter_map(|(label, spans)| {
                let spans = spans?;
                let text = if spans.is_empty() {
                    "Closed".into()
                } else {
                    spans
                        .iter()
                        .map(|&[a, b]| {
                            if a == 0 && b >= DAY {
                                "Open 24 hours".into()
                            } else {
                                format!("{}–{}", hhmm(a), hhmm(b))
                            }
                        })
                        .collect::<Vec<_>>()
                        .join(", ")
                };
                Some(format!("{label}: {text}"))
            })
            .collect()
    }

    fn unspecified(&self, d: Date) -> bool {
        self.special[0].is_none() && holiday(d) == Holiday::All
    }

    // The flag marks a distinct public holiday schedule. A late closing
    // cannot safely be carried across a change of holiday rules.
    fn on(&self, d: Date) -> Option<(&[Span], bool)> {
        if self.unspecified(d) {
            return None;
        }
        let i = weekday(d);
        let usual = &self.week[i];
        for (n, offset) in OFFSETS.into_iter().enumerate() {
            let Some(spans) = &self.special[n] else { continue };
            if spans == usual {
                continue;
            }
            match holiday(shift(d, offset)) {
                Holiday::None => continue,
                Holiday::All if n != 0 || !self.later[i] => return Some((spans, n == 0)),
                _ => return None,
            }
        }
        Some((usual, false))
    }

    fn state(&self, d: Date, t: i32) -> Option<State> {
        if self.week.iter().all(|s| always(s)) && self.special.iter().flatten().all(|s| always(s)) {
            return Some(State::Always);
        }
        if self.unspecified(d) {
            return Some(State::Holiday);
        }
        let (today, special) = self.on(d)?;
        let yesterday = shift(d, -1);
        let previous = self.on(yesterday);
        if previous.is_none()
            && self.week[weekday(yesterday)].iter().chain(self.special[0].iter().flatten()).any(|[_, b]| *b > t + DAY)
        {
            return None;
        }
        let covers = |s: &[Span], t: i32| s.iter().find(|[a, b]| *a <= t && t < *b).map(|[_, b]| *b);
        let now = covers(today, t);
        let late = previous.and_then(|(s, _)| covers(s, t + DAY)).map(|end| end - DAY);
        if late.is_some() && previous?.1 != special {
            return now.map(|_| State::Open(None));
        }
        if let Some(mut end) = now.max(late) {
            let mut before = special;
            for day in 0..=7 {
                let start = day * DAY;
                if end < start {
                    break;
                }
                let Some((spans, holiday)) = self.on(shift(d, day)) else { return Some(State::Open(None)) };
                if end > start && holiday != before {
                    return Some(State::Open(None));
                }
                if let Some(next) = covers(spans, end - start) {
                    end = start + next;
                }
                before = holiday;
            }
            return Some(if end - t >= 7 * DAY { State::Always } else { State::Open(Some(end)) });
        }
        for day in 0..=7 {
            let Some((spans, _)) = self.on(shift(d, day)) else { break };
            if let Some([a, _]) = spans.iter().find(|[a, _]| day > 0 || *a > t) {
                return Some(State::Closed(Some(day * DAY + a)));
            }
        }
        Some(State::Closed(None))
    }

    fn intervals(&self, date: Date) -> Option<Spans> {
        let usual = &self.week[weekday(date)];
        if !self.week.iter().all(|s| s == &[[0, DAY]]) {
            let uncertain = if date.month() == 12 && date.day() == 24 {
                self.special[1].is_none() && self.special[0].as_ref() != Some(usual)
            } else {
                holiday(date) != Holiday::None && self.special[0].is_none()
            };
            if uncertain {
                return usual.is_empty().then(Vec::new);
            }
        }
        let mut spans = vec![];
        let mut t = 0;
        while t < DAY {
            match self.state(date, t)? {
                State::Always => return Some(vec![[0, 2 * DAY]]),
                State::Closed(None) => break,
                State::Closed(Some(next)) => t = next,
                State::Open(Some(end)) => {
                    spans.push([t, end]);
                    t = end;
                }
                State::Holiday | State::Open(None) => return None,
            }
        }
        Some(spans)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_clock_in_switzerland() {
        let at = |ms: f64| {
            let (day, t) = swiss(ms);
            format!("{day} {}", hhmm(t))
        };
        assert_eq!(at(1_774_745_999_000.), "2026-03-29 01:59");
        assert_eq!(at(1_774_746_000_000.), "2026-03-29 03:00");
        assert_eq!(at(1_792_889_999_000.), "2026-10-25 02:59");
        assert_eq!(at(1_792_890_000_000.), "2026-10-25 02:00");
        assert_eq!(at(1_798_758_000_000.), "2027-01-01 00:00");
        assert_eq!(
            open_at("Mo-Fr 08:00-18:30", 1_763_971_200_000.).unwrap(),
            (Some(true), "Open · Closes 18:30".into())
        );
        assert!(open_at("by arrangement", 0.).is_none());
    }

    #[test]
    fn trimmed_values_share_the_parsed_week() {
        let a = parse("Mo-Fr 08:00-18:00").unwrap();
        let b = parse(" Mo-Fr 08:00-18:00 ").unwrap();
        assert!(Arc::ptr_eq(&a, &b));
    }

    #[test]
    fn wraps_week_and_midnight_without_reading_display_text() {
        let h = parse("Fr-Mo 22:00-02:00; Tu 01:00-03:00").unwrap();
        let tuesday = Date::from_ymd_opt(2026, 11, 24).unwrap();
        assert_eq!(h.intervals(tuesday), Some(vec![[0, 180]]));
        assert_eq!(h.intervals(shift(tuesday, -1)), Some(vec![[0, 120], [1320, 1620]]));
        assert_eq!(h.intervals(shift(tuesday, 1)), Some(vec![]));
    }

    #[test]
    fn incomplete_values_do_not_promise_a_visit() {
        for value in [
            "Mo-Fr 07:00-18:00;",
            "Mo 07:00-",
            "Mo-Fr sunrise-sunset",
            "",
            "Tu 24:00-27:00",
            "PH +2 days off",
            "Mo-Fr 07:00-12:00; 13:00-16:00",
        ] {
            assert!(parse(value).is_none(), "{value}");
        }
        let xmas = Date::from_ymd_opt(2026, 12, 25).unwrap();
        let h = parse("Mo-Fr 08:00-18:00").unwrap();
        assert!(matches!(h.state(xmas, 600), Some(State::Holiday)));
        assert_eq!(h.intervals(xmas), None);
        assert_eq!(today(&h.lines(), xmas), None);
    }
}
