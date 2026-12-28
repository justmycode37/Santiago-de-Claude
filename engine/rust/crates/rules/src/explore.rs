//! Explore without a timetable. The phone supplies Swiss calendar days, the opening
//! intervals its places reader understands, and enabled catalogues. No journey is
//! promised from a distance estimate. Times here are minutes on the local clock.
use serde::{Deserialize, Serialize};
use std::collections::{HashMap, HashSet};

#[derive(Deserialize)]
#[serde(untagged)]
pub(super) enum Question {
    Hours { year: i32, month: usize, day: i32, hours: HashMap<String, String> },
    Ideas(Outings),
}

#[derive(Serialize)]
#[serde(untagged)]
pub(super) enum Answer<'a> {
    Hours(HashMap<&'a str, String>),
    Ideas(Vec<Idea<'a>>),
}

impl Question {
    pub(super) fn choose(&self) -> Answer<'_> {
        match self {
            Self::Ideas(q) => Answer::Ideas(q.choose()),
            Self::Hours { year, month, day, hours } => {
                let on = Calendar { year: *year, month: *month, day: *day };
                Answer::Hours(hours.iter().filter_map(|(id, h)| Some((id.as_str(), on.week(h)?))).collect())
            }
        }
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct Outings {
    days: Vec<Day>,
    rows: Vec<Row>,
    step_free: bool,
}

// As in web/src/explore/seasonal-hours.ts, reduce only the date selectors.
// The existing places reader handles the week, public holidays and clock times.
const MONTHS: [&str; 12] = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];
const WEEK: [&str; 7] = ["Mo", "Tu", "We", "Th", "Fr", "Sa", "Su"];

#[derive(Clone, Copy)]
struct Calendar {
    year: i32,
    month: usize,
    day: i32,
}

// Day zero is a Monday (1 January 1).
fn first(year: i32, month: usize) -> i32 {
    let y = year - 1;
    let leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0);
    365 * y + y / 4 - y / 100
        + y / 400
        + [0, 31, 59, 90, 120, 151, 181, 212, 243, 273, 304, 334, 365][month - 1]
        + i32::from(month > 2 && leap)
}

fn easter(y: i32) -> i32 {
    let (a, b, c) = (y % 19, y / 100, y % 100);
    let h = (19 * a + b - b / 4 - (b - (b + 8) / 25 + 1) / 3 + 15) % 30;
    let l = (32 + 2 * (b % 4) + 2 * (c / 4) - h - c % 4) % 7;
    let n = h + l - 7 * ((a + 11 * h + 22 * l) / 451) + 114;
    first(y, (n / 31) as usize) + n % 31
}

fn nth(year: i32, month: usize, day: &str, n: i32) -> Option<i32> {
    let w = WEEK.iter().position(|&d| d == day)? as i32;
    let start = first(year, month);
    let last = first(year, month + 1) - 1;
    match n {
        1..=5 => Some(start + (w - start).rem_euclid(7) + 7 * (n - 1)),
        -5..=-1 => Some(last - (last - w).rem_euclid(7) + 7 * (n + 1)),
        _ => None,
    }
}

fn number(s: &str) -> Option<(i32, &str)> {
    let rest = s.trim_start_matches(|c: char| c.is_ascii_digit());
    if rest.strip_prefix(':').is_some_and(|r| r.starts_with(|c: char| c.is_ascii_digit())) {
        return None;
    }
    Some((s[..s.len() - rest.len()].parse().ok()?, rest))
}

// A month, day, nth weekday or Easter, optionally shifted by a number of days.
// Remember the month across "Dec 25,26" and "Jun 2-5".
fn point(s: &mut &str, year: i32, month: &mut usize, named: &mut bool) -> Option<(i32, i32)> {
    let mut year = year;
    if let Some((y, rest)) = number(s).filter(|(y, _)| (1000..=9999).contains(y)) {
        year = y;
        *named = true;
        *s = rest.trim_start();
    }
    let (mut from, mut to) = if let Some(rest) = s.strip_prefix("easter") {
        *s = rest;
        (easter(year), easter(year))
    } else {
        let explicit = MONTHS.iter().position(|m| s.starts_with(m));
        if let Some(i) = explicit {
            *month = i + 1;
            *s = s[3..].trim_start();
        }
        if *month == 0 {
            return None;
        }
        let start = first(year, *month);
        let end = first(year, *month + 1) - 1;
        if let Some((d, rest)) = number(s) {
            if !(1..=31).contains(&d) {
                return None;
            }
            *s = rest;
            let at = (start + d - 1).min(end);
            (at, at)
        } else if s.get(2..3) == Some("[") {
            let (n, rest) = s[3..].split_once(']')?;
            let at = nth(year, *month, &s[..2], n.parse().ok()?)?;
            *s = rest;
            (at, at)
        } else if explicit.is_some() {
            (start, end)
        } else {
            return None;
        }
    };
    *s = s.trim_start();
    if s.starts_with(['+', '-']) {
        if let Some((shift, rest)) = number(&s[1..]).filter(|(_, r)| r.starts_with(" day")) {
            let delta = if s.starts_with('-') { -shift } else { shift };
            if shift > 366 {
                return None;
            }
            from += delta;
            to += delta;
            *s = rest[4..].trim_start_matches('s').trim_start();
        }
    }
    Some((from, to))
}

#[derive(PartialEq, Eq, PartialOrd, Ord, Clone, Copy)]
enum Reach {
    Year,
    Season,
    Day,
}

fn starts_date(s: &str) -> bool {
    MONTHS.iter().any(|m| s.starts_with(m)) || s.starts_with("easter") || number(s).is_some_and(|(n, _)| n >= 1000)
}

// A remark about guided tours or last entry leaves the public hours intact.
// A visit by arrangement alone is not a walk-in opening.
fn with_remark<'a>(rest: &'a str, remark: &str, reach: Reach) -> Option<&'a str> {
    if rest.eq_ignore_ascii_case("off") || rest.eq_ignore_ascii_case("closed") {
        return Some("off");
    }
    let notes = [
        "führung",
        "guided",
        "visite guid",
        "visites guid",
        "last entry",
        "letzter einlass",
        "dernière entrée",
        "ultima entrata",
        "sommerzeit",
        "winterzeit",
    ];
    if remark.is_empty() || notes.iter().any(|w| remark.starts_with(w)) {
        return Some(rest);
    }
    if !rest.is_empty() {
        return None;
    }
    if ["geschlossen", "closed", "fermé", "chiuso", "chiusa"].iter().any(|w| remark.contains(w)) {
        return Some("off");
    }
    let booking = [
        "vereinbarung",
        "absprache",
        "anfrage",
        "anmeldung",
        "nur mit einer führung",
        "rendez-vous",
        "sur demande",
        "appointment",
        "booking",
        "appuntamento",
        "prenotazione",
    ];
    booking.iter().any(|w| remark.contains(w)).then_some(if reach == Reach::Year { "" } else { "off" })
}

impl Calendar {
    // None means the date selector could not be read. No match skips the rule.
    fn dates<'a>(self, mut s: &'a str, named: &mut bool) -> Option<(Option<Reach>, &'a str)> {
        if !starts_date(s) {
            return Some((Some(Reach::Year), s));
        }
        let today = first(self.year, self.month) + self.day - 1;
        let mut applies = None;
        let mut month = 0;
        loop {
            let specified = number(s).filter(|(n, _)| (1000..=9999).contains(n));
            let year = specified.map_or(self.year, |(n, _)| n);
            let (a, mut b) = point(&mut s, year, &mut month, named)?;
            let mut reach = if a == b { Reach::Day } else { Reach::Season };
            if let Some(end) = s.strip_prefix('-') {
                let end = end.trim_start();
                s = end;
                let start_month = month;
                b = point(&mut s, year, &mut month, named)?.1;
                if b < a && specified.is_some() {
                    s = end;
                    month = start_month;
                    b = point(&mut s, year + 1, &mut month, named)?.1;
                    if b < a {
                        return None;
                    }
                }
                reach = Reach::Season;
            }
            if (a..=b).contains(&today) || (b < a && (today >= a || today <= b)) {
                applies = applies.max(Some(reach));
            }
            let Some(next) = s.strip_prefix(',') else { break };
            if !starts_date(next) && number(next).is_none() {
                break;
            }
            s = next;
        }
        Some((applies, s.trim_start_matches(':').trim_start()))
    }

    // Keep the other weekdays in a list such as "Tu,Th,Su[1,3]".
    fn weekdays(self, s: &str) -> Option<String> {
        if !s.contains('[') {
            return Some(s.to_owned());
        }
        let (mut head, rest) = s.split_once(' ')?;
        let mut kept = Vec::new();
        while !head.is_empty() {
            if head.get(2..3) == Some("[") {
                let (which, tail) = head[3..].split_once(']')?;
                let mut matches = false;
                for n in which.split(',') {
                    matches |= nth(self.year, self.month, &head[..2], n.parse().ok()?)?
                        == first(self.year, self.month) + self.day - 1;
                }
                if matches {
                    kept.push(&head[..2]);
                }
                head = tail.trim_start_matches(',');
            } else {
                let (day, tail) = head.split_once(',').unwrap_or((head, ""));
                if day.contains('[') {
                    return None;
                }
                kept.push(day);
                head = tail;
            }
        }
        Some(if kept.is_empty() { String::new() } else { format!("{} {rest}", kept.join(",")) })
    }

    // "off" is a known closure. Omit unknown answers so they keep their warning.
    fn week(self, value: &str) -> Option<String> {
        if !(1000..=9999).contains(&self.year) || !(1..=12).contains(&self.month) || !(1..=31).contains(&self.day) {
            return None;
        }
        // Only unread values come here. Do not turn a malformed week into an opening.
        if !value.contains(['"', '[', '|']) && !MONTHS.iter().chain(["easter"].iter()).any(|w| value.contains(w)) {
            return None;
        }
        let mut kept = Vec::new();
        let mut shut = None;
        let mut named = false;
        let mut unsure = false;
        let mut remarks = Vec::new();
        let mut text = String::new();
        for (i, part) in value.split('"').enumerate() {
            if i % 2 == 0 {
                text.push_str(part);
            } else {
                remarks.push(part.to_lowercase());
                text.push('"');
            }
        }
        let text = text.split("||").next()?.replace('–', "-").replace(" [", "[").replace(", ", ",");
        let mut remarks = remarks.into_iter();
        for part in text.split(';') {
            let mut rules: Vec<String> = Vec::new();
            for piece in part.split(',').map(str::trim) {
                if let Some(prev) = rules.last_mut() {
                    if !starts_date(piece) || !(prev.contains(':') || prev.ends_with("off") || prev.ends_with("closed"))
                    {
                        prev.push(',');
                        prev.push_str(piece);
                        continue;
                    }
                }
                rules.push(piece.to_owned());
            }
            for rule in rules {
                let remark = if rule.contains('"') { remarks.next()? } else { String::new() };
                let (reach, rest) = self.dates(rule.trim(), &mut named)?;
                let Some(reach) = reach else { continue };
                if shut.is_some_and(|r| r > reach) {
                    continue;
                }
                let rest = rest.trim_end_matches('"').trim();
                let Some(rest) = with_remark(rest, &remark, reach) else {
                    unsure = true;
                    continue;
                };
                if rest == "off" {
                    kept.clear();
                    shut = Some(reach);
                    unsure = false;
                    continue;
                }
                let weekly = self.weekdays(rest)?;
                if weekly.is_empty() {
                    continue;
                }
                if ["SH", "week", "sun", "dawn", "dusk", "open"].iter().any(|w| weekly.contains(w)) {
                    unsure = true;
                    continue;
                }
                shut = None;
                if WEEK.iter().any(|d| weekly.starts_with(d)) || weekly.starts_with("PH") {
                    kept.push(weekly);
                } else {
                    kept.clear();
                    unsure = false;
                    kept.push(if reach == Reach::Day { format!("Mo-Su,PH {weekly}") } else { weekly });
                }
            }
        }
        if unsure {
            return None;
        }
        if shut.is_some() || kept.iter().all(|h| !h.contains(':') && h != "24/7") {
            return (shut.is_some() || !named).then(|| "off".into());
        }
        Some(kept.join("; "))
    }
}

#[derive(Deserialize)]
struct Day {
    date: i32, // days since 1970-01-01
    month: usize,
    offset: i32, // Swiss UTC offset at noon, minutes
    now: i32,
    // No entry: uncertain. An empty list: known to be shut.
    hours: HashMap<String, Vec<(i32, i32)>>,
    photos: HashSet<String>,
}

#[derive(Deserialize)]
struct Row {
    id: String,
    lat: f64,
    lon: f64,
    km: f64,
    #[serde(flatten)]
    what: What,
}

#[derive(Deserialize)]
#[serde(tag = "kind", rename_all = "lowercase")]
enum What {
    Trip { category: String, outside: bool, air: bool, top: i32, accessible: bool },
    Hike { minutes: i32, top: i32, level: i32, accessible: bool, stops: bool, ends: String },
    Ski { lifts: i32 },
    Mtb { length: f64, lifts: i32 },
    Event { date: i32, start: i32, end: Option<i32>, title: String, tags: Vec<String>, preferred: bool },
}

#[derive(Serialize)]
pub(super) struct Idea<'a> {
    id: &'a str,
    date: i32,
    at: i32,
    arrive: bool,
    check: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    closes: Option<i32>,
    #[serde(skip)]
    row: &'a Row,
    #[serde(skip)]
    score: i32,
    #[serde(skip)]
    group: &'static str,
    #[serde(skip)]
    sort: &'static str,
}

fn lot(id: &str, date: i32) -> u32 {
    let mut h = 2166136261u32;
    for b in format!("{date}|{id}").bytes() {
        h = (h ^ u32::from(b)).wrapping_mul(16777619);
    }
    h = (h ^ (h >> 16)).wrapping_mul(0x85ebca6b);
    h = (h ^ (h >> 13)).wrapping_mul(0xc2b2ae35);
    h ^ (h >> 16)
}

// apps/web/src/explore/daylight.ts, evaluated at the destination on the day of the visit.
fn light(day: &Day, row: &Row, start: i32, duration: i32) -> bool {
    let mean = f64::from(day.date) - 10957.0 - row.lon / 360.0;
    let a = (357.5291 + 0.98560028 * mean).to_radians();
    let centre = 1.9148 * a.sin() + 0.02 * (2.0 * a).sin() + 0.0003 * (3.0 * a).sin();
    let lon = a + (centre + 282.9372).to_radians();
    let noon =
        720.0 + f64::from(day.offset) + 1440.0 * (-row.lon / 360.0 + 0.0053 * a.sin() - 0.0069 * (2.0 * lon).sin());
    let tilt = (lon.sin() * 23.4397_f64.to_radians().sin()).asin();
    let lat = row.lat.to_radians();
    let cosine = ((-0.833_f64).to_radians().sin() - lat.sin() * tilt.sin()) / (lat.cos() * tilt.cos());
    let half = 4.0 * cosine.acos().to_degrees();
    f64::from(start + 30) >= noon - half && f64::from(start + duration) <= noon + half
}

fn event_rank(title: &str, tags: &[String], preferred: bool) -> i32 {
    const SPECIFIC: &[&str] = &[
        "newcomers",
        "language",
        "employment",
        "advice",
        "health",
        "women",
        "lgbtq",
        "deaf",
        "blind-low-vision",
        "adaptive-sport",
    ];
    const PUBLIC: &[&str] = &[
        "markt",
        "market",
        "marche",
        "mercat",
        "konzert",
        "concert",
        "festival",
        "ausstellung",
        "exposition",
        "exhibition",
        "mostra",
        "openair",
        "umzug",
    ];
    if preferred {
        0
    } else if tags.iter().any(|t| SPECIFIC.contains(&t.as_str())) {
        2
    } else if PUBLIC.iter().any(|w| title.contains(w)) {
        0
    } else {
        1
    }
}

fn candidate<'a>(row: &'a Row, day: &Day, free: bool) -> Option<Idea<'a>> {
    use What::*;
    let km = row.km;
    let minutes = (km * 1.3 / 4.5 * 60.0).min(12.0 + km * 1.4).round() as i32;
    let arrival = day.now + minutes;
    let snow = *[0, 1000, 1000, 1000, 1300, 1700, 2200, 3000, 3000, 2800, 2200, 1400, 1100].get(day.month)?;
    let winter = matches!(day.month, 12 | 1..=4);
    let mut idea = Idea {
        row,
        id: &row.id,
        date: day.date,
        at: day.now,
        arrive: false,
        check: false,
        closes: None,
        score: minutes,
        group: "",
        sort: "",
    };
    let valid = match &row.what {
        Ski { lifts } => {
            idea.group = "ski";
            idea.score -= 3 * (*lifts).min(20);
            let limit = match lifts {
                12.. => 150,
                5.. => 90,
                _ => 45,
            };
            winter && !free && *lifts >= 2 && minutes <= limit && arrival <= 14 * 60 + 30
        }
        Mtb { length, lifts } => {
            idea.group = "mtb";
            idea.score -= (length.min(80.0) / 2.0) as i32 + if *lifts > 0 { 20 } else { 0 };
            let limit = if *length >= 40.0 && *lifts > 0 { 120 } else { 60 };
            (5..=10).contains(&day.month)
                && !free
                && *length >= 10.0
                && minutes <= limit
                && light(day, row, arrival, 120)
        }
        Hike { minutes: walk, top, level, accessible, stops, .. } => {
            idea.group = "hike";
            let min = if free { 30 } else { 60 };
            *stops
                && free == *accessible
                && *level < 2
                && *top <= snow
                && (min..=300).contains(walk)
                && minutes <= (*walk).min(90)
                && light(day, row, arrival, walk + 30)
        }
        Event { date, start, end, title, tags, preferred } => {
            idea.group = "event";
            idea.score += 1000 * event_rank(title, tags, *preferred) + (start - day.now).max(0) / 10;
            if *start > day.now {
                idea.at = *start;
                idea.arrive = true;
            }
            *date == day.date && minutes <= 45 && (arrival <= *start || end.is_some_and(|e| arrival + 45 <= e))
        }
        Trip { category, outside, air, top, accessible } => {
            idea.group = "trip";
            idea.sort = match category.as_str() {
                "park" | "fountain" | "bridge" => "stroll",
                "town" => "town",
                "tower" | "viewpoint" => "viewpoint",
                "museum" => "museum",
                "castle" => "castle",
                "zoo" | "aquarium" => "animals",
                _ => "other",
            };
            let limit = if idea.sort == "stroll" {
                30
            } else if day.photos.contains(&row.id) {
                120
            } else {
                90
            };
            if (free && !accessible) || minutes > limit || km < if *outside { 0.3 } else { 8.0 } {
                return None;
            }
            let hours = day.hours.get(&row.id);
            if *outside || (*air && hours.is_some_and(|h| h.as_slice() == [(0, 2880)])) {
                if km < 10.0 && day.now < 540 {
                    idea.at = 540;
                    idea.arrive = true;
                } else {
                    idea.at = day.now.max(480);
                }
                *top <= snow && light(day, row, arrival.max(540), 60)
            } else if let Some(hours) = hours {
                let &(opens, closes) =
                    hours.iter().find(|&&(from, to)| from <= arrival + 180 && to >= from.max(arrival) + 60)?;
                idea.closes = (closes < 2880).then_some(closes);
                if opens > arrival {
                    idea.at = opens;
                    idea.arrive = true;
                }
                !air || light(day, row, arrival.max(opens), 60)
            } else {
                idea.check = true;
                if day.now < 600 {
                    idea.at = 600;
                    idea.arrive = true;
                }
                arrival <= 900 && (!air || light(day, row, arrival, 60))
            }
        }
    };
    valid.then_some(idea)
}

fn conflicts(a: &Row, b: &Row) -> bool {
    match (&a.what, &b.what) {
        (What::Trip { .. }, What::Trip { .. }) => {
            let east = (a.lon - b.lon) * a.lat.to_radians().cos();
            (a.lat - b.lat).hypot(east) * 111.195 < 0.3
        }
        (What::Hike { ends: x, .. }, What::Hike { ends: y, .. }) => {
            x == y || a.id.split('.').next() == b.id.split('.').next()
        }
        (What::Event { title: x, .. }, What::Event { title: y, .. }) => x == y || (a.lat == b.lat && a.lon == b.lon),
        _ => false,
    }
}

// Start from the nearest few of each kind. Draw from that pool once per day,
// then alternate kinds and trip categories before showing a second of either.
impl Outings {
    fn choose(&self) -> Vec<Idea<'_>> {
        let mut chosen: Vec<Idea> = Vec::new();
        let Some(first) = self.days.first() else { return chosen };
        for day in &self.days {
            let ahead = day.date - first.date;
            let weekday = (day.date + 3).rem_euclid(7) + 1;
            let count = match (ahead, weekday) {
                (0, _) => 7,
                (1, _) => 4,
                (2..=6, 6) => 2,
                (2, 7) => 3,
                (3..=6, 7) => 2,
                _ => continue,
            };
            let mut pool: Vec<_> = self.rows.iter().filter_map(|r| candidate(r, day, self.step_free)).collect();
            pool.sort_by(|a, b| a.row.km.total_cmp(&b.row.km));
            let mut seen = HashMap::new();
            let sorts = pool.iter().filter(|i| i.group == "trip").map(|i| i.sort).collect::<HashSet<_>>().len();
            let trip_pool = (8 / sorts.max(1)).max(3);
            let photo = |i: &Idea| day.photos.contains(i.id);
            pool.retain(|i| {
                if chosen.iter().any(|p| p.id == i.id || (p.group == "trip" && conflicts(p.row, i.row))) {
                    return false;
                }
                let n = seen.entry((i.group, i.sort, photo(i))).or_insert(0);
                *n += 1;
                *n <= match i.group {
                    "trip" => trip_pool,
                    "hike" => 8,
                    _ => usize::MAX,
                }
            });
            let start = chosen.len();
            let mut counts = HashMap::new();
            let mut sorts = HashMap::new();
            let kinds = pool.iter().map(|i| i.group).collect::<HashSet<_>>().len();
            let previous = chosen
                .iter()
                .filter(|i| weekday == 7 && i.date == day.date - 1)
                .map(|i| i.group)
                .collect::<HashSet<_>>();
            let order = ["ski", "hike", "event", "trip", "mtb"];
            for turn in 0..count {
                let best = pool
                    .iter()
                    .enumerate()
                    .filter(|(_, i)| !chosen[start..].iter().any(|p| conflicts(p.row, i.row)))
                    .filter(|(_, i)| turn >= 4 || kinds == 1 || counts.get(i.group).copied().unwrap_or(0) < 2)
                    .min_by_key(|(_, i)| {
                        let n = counts.get(i.group).copied().unwrap_or(0);
                        let draw = matches!(i.group, "trip" | "hike");
                        let outdoors = matches!(i.sort, "town" | "viewpoint" | "stroll");
                        (
                            i.check,
                            n,
                            previous.contains(i.group),
                            i.group == "trip" && !photo(i),
                            order.iter().position(|&k| k == i.group),
                            !photo(i),
                            sorts.get(i.sort).copied().unwrap_or(0),
                            i.group == "trip" && outdoors != (n % 2 == 1),
                            lot(i.sort, day.date),
                            if draw { i64::from(lot(i.id, day.date)) } else { i64::from(i.score) },
                        )
                    });
                let Some((index, _)) = best else { break };
                let idea = pool.remove(index);
                *counts.entry(idea.group).or_insert(0) += 1;
                *sorts.entry(idea.sort).or_insert(0) += 1;
                chosen.push(idea);
            }
        }
        chosen
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::{json, Value};

    fn day(date: i32, month: usize, now: i32) -> Value {
        json!({"date":date,"month":month,"now":now,"offset":60,"hours":{},"photos":[]})
    }

    fn ask(days: Value, rows: Value, free: bool) -> Value {
        let q: Question = serde_json::from_value(json!({"days":days,"rows":rows,"stepFree":free})).unwrap();
        serde_json::to_value(q.choose()).unwrap()
    }

    #[test]
    fn seasonal_hours_respect_exceptions_and_leave_uncertain_visits_unconfirmed() {
        let week = |month, day, h| Calendar { year: 2027, month, day }.week(h);
        let winter = "Dec 25,26,31,Jan 01 off; Tu-Su,PH 10:00-17:00; easter +1 day,Aug 01 11:00-17:00";
        assert_eq!(week(12, 26, winter).as_deref(), Some("off"));
        assert_eq!(week(3, 29, winter).as_deref(), Some("Mo-Su,PH 11:00-17:00"));
        let summer = "Mar Su[-1]-Oct Su[-1] -1 day: 09:00-19:00";
        assert_eq!(week(10, 30, summer).as_deref(), Some("09:00-19:00"));
        assert_eq!(week(10, 31, summer).as_deref(), Some("off"));
        assert_eq!(week(1, 17, "Su[1,3] 14:00-17:00").as_deref(), Some("Su 14:00-17:00"));
        assert_eq!(week(1, 10, "Su[1,3] 14:00-17:00").as_deref(), Some("off"));
        assert_eq!(week(1, 10, "2026 Dec-Jan 10:00-16:00").as_deref(), Some("10:00-16:00"));
        assert_eq!(week(1, 10, "2025 Dec-Jan 10:00-16:00"), None);
        assert_eq!(week(3, 2, "Mar-Oct: Mo,We-Su 10:00-17:00, Tu off").as_deref(), Some("Mo,We-Su 10:00-17:00,Tu off"));
        for h in
            ["Tu-Sa 14:00-17:00; Su 10:00-12:00; 14:00-17:00", "Jan 09:00-sunset", "Jan SH off", r#""see website""#]
        {
            assert_eq!(week(1, 10, h), None);
        }
    }

    #[test]
    fn last_two_hours_of_lifts_and_snow_line() {
        let rows = json!([
            {"kind":"ski","id":"ski/1","lat":47,"lon":8,"km":10,"lifts":3},
            {"kind":"hike","id":"hikes/1.01","lat":47,"lon":8,"km":10,"minutes":60,"top":1101,"level":0,"stops":true,"accessible":false,"ends":"A|B"}
        ]);
        let today = |now| ask(json!([day(20816, 12, now)]), rows.clone(), false);
        assert_eq!(today(844)[0]["id"], "ski/1");
        assert_eq!(today(845), json!([]));
        assert_eq!(ask(json!([day(20816, 12, 480)]), rows.clone(), true), json!([]));
        assert_eq!(ask(json!([day(20649, 7, 480)]), rows, false)[0]["id"], "hikes/1.01");
    }

    #[test]
    fn closed_unknown_and_accessible_visits_are_distinct() {
        let rows = json!([{"kind":"trip","id":"door","lat":47,"lon":8,"km":10,"category":"museum","outside":false,"air":false,"accessible":true,"top":0}]);
        let mut d = day(20816, 12, 480);
        assert_eq!(ask(json!([d]), rows.clone(), true)[0]["check"], true);
        d["hours"]["door"] = json!([[600, 659]]);
        assert_eq!(ask(json!([d]), rows.clone(), true), json!([]));
        d["hours"]["door"] = json!([[600, 660]]);
        let visits = ask(json!([d]), rows, true);
        assert_eq!(visits[0]["at"], 600);
        assert_eq!(visits[0]["arrive"], true);
    }

    #[test]
    fn event_must_still_be_worth_going_to() {
        let mut rows = json!([{"kind":"event","id":"ev","lat":47,"lon":8,"km":10,"title":"concert","tags":[],"preferred":false,"date":20816,"start":480,"end":550}]);
        let days = json!([day(20816, 12, 480)]);
        assert_eq!(ask(days.clone(), rows.clone(), false), json!([]));
        rows[0]["end"] = json!(551);
        assert_eq!(ask(days, rows, false)[0]["id"], "ev");
    }

    #[test]
    fn no_repeat_on_saturday_or_sunday_even_at_the_same_door() {
        // Monday 2026-12-28, followed by Tuesday, Saturday and Sunday.
        let days = json!([day(20815, 12, 1320), day(20816, 12, 480), day(20820, 1, 480), day(20821, 1, 480)]);
        let rows:Vec<_>=(0..24).map(|i|json!({"kind":"trip","id":i.to_string(),"lat":47.0+f64::from(i/2)*0.01,"lon":8,"km":10+i,"category":"town","outside":true,"air":false,"accessible":false,"top":0})).collect();
        let ideas = ask(days, json!(rows), false);
        let picks = ideas.as_array().unwrap();
        assert_eq!(
            picks.iter().map(|p| p["date"].as_i64().unwrap()).collect::<Vec<_>>(),
            [20816, 20816, 20816, 20816, 20820, 20820, 20821, 20821]
        );
        assert_eq!(
            picks.iter().map(|p| p["id"].as_str().unwrap().parse::<i32>().unwrap() / 2).collect::<HashSet<_>>().len(),
            8
        );
    }
}
