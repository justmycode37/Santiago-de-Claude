//! Explore on the device. The app supplies Swiss calendar days, the opening
//! intervals its places reader understands, and enabled catalogues. No journey is
//! promised from a distance estimate. Times here are minutes on the local clock.
use serde::{Deserialize, Serialize};
use std::collections::{HashMap, HashSet};

#[derive(Deserialize)]
#[serde(untagged)]
pub(super) enum Question {
    Hours { year: i32, month: usize, day: i32, hours: HashMap<String, String> },
    Ideas(Outings),
    Season { season: usize },
    Categories { categories: Vec<String> },
    Ski { ski: Vec<Area> },
}

#[derive(Serialize)]
#[serde(untagged)]
pub(super) enum Answer<'a> {
    Hours(HashMap<&'a str, String>),
    Ideas(Vec<Idea<'a>>),
    Season { winter: bool, snow: Option<i32> },
    Categories(Vec<&'static str>),
    Ski(Vec<Option<i32>>),
}

impl Question {
    pub(super) fn choose(&self) -> Answer<'_> {
        match self {
            Self::Season { season } => Answer::Season { winter: winter(*season), snow: snow(*season) },
            Self::Categories { categories } => Answer::Categories(categories.iter().map(|c| sort_of(c)).collect()),
            Self::Ski { ski } => Answer::Ski(ski.iter().map(|a| ski_score(a.lifts, guess(a.km))).collect()),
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

// Reduce only the date selectors.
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
    photos: Option<HashSet<String>>,
    // A cover or shelf requests one day at a time, after checking actual journeys.
    count: Option<usize>,
    #[serde(default)]
    kept: Vec<String>,
    #[serde(default)]
    last: HashSet<String>,
    #[serde(default)]
    beside: Vec<[f64; 2]>,
    far: Option<bool>,
}

#[derive(Deserialize)]
pub(super) struct Area {
    lifts: i32,
    km: f64,
}

#[derive(Deserialize)]
struct Row {
    id: String,
    lat: f64,
    lon: f64,
    km: f64,
    // Minutes needed and earliest arrival on this day's clock.
    travel: Option<(i32, i32)>,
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
    sight: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    sunset: Option<i32>,
    #[serde(skip_serializing_if = "Option::is_none")]
    closes: Option<i32>,
    #[serde(skip)]
    row: &'a Row,
    #[serde(skip)]
    score: f64,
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

// Swiss clock minutes at the destination, using the UTC offset at noon.
fn daylight(day: &Day, row: &Row) -> Option<(f64, f64)> {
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
    half.is_finite().then_some((noon - half, noon + half))
}

fn winter(month: usize) -> bool {
    matches!(month, 12 | 1..=4)
}

fn snow(month: usize) -> Option<i32> {
    [0, 1000, 1000, 1000, 1300, 1700, 2200, 3000, 3000, 2800, 2200, 1400, 1100].get(month).copied()
}

fn guess(km: f64) -> i32 {
    (km * 1.3 / 4.5 * 60.0).min(12.0 + km * 1.4).round() as i32
}

fn ski_score(lifts: i32, minutes: i32) -> Option<i32> {
    let limit = match lifts {
        12.. => 150,
        5.. => 90,
        2.. => 45,
        _ => return None,
    };
    (minutes <= limit).then_some(minutes - 3 * lifts.min(20))
}

fn sort_of(category: &str) -> &'static str {
    match category {
        "park" | "fountain" | "bridge" => "stroll",
        "town" => "town",
        "tower" | "viewpoint" => "viewpoint",
        "museum" => "museum",
        "castle" => "castle",
        "zoo" | "aquarium" => "animals",
        _ => "other",
    }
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
    let (minutes, planned) = row.travel.unwrap_or_else(|| (guess(km), 0));
    let arrival = planned.max(day.now + minutes);
    let snow = snow(day.month)?;
    let light = |start: i32, duration: i32| {
        let (rise, set) = daylight(day, row)?;
        (f64::from(start + 30) >= rise && f64::from(start + duration) <= set).then_some(set as i32)
    };
    let far = day.far.unwrap_or_else(|| day.photo(row));
    if matches!(row.what, Trip { .. } | Hike { .. }) && km > if far { 110.0 } else { 80.0 } {
        return None;
    }
    let mut idea = Idea {
        row,
        id: &row.id,
        date: day.date,
        at: day.now,
        arrive: false,
        check: false,
        closes: None,
        sight: false,
        sunset: None,
        score: f64::from(minutes),
        group: "",
        sort: "",
    };
    let valid = match &row.what {
        Ski { lifts } => {
            idea.group = "ski";
            idea.score = f64::from(ski_score(*lifts, minutes)?);
            winter(day.month) && !free && arrival <= 14 * 60 + 30
        }
        Mtb { length, lifts } => {
            idea.group = "mtb";
            idea.score -= length.min(80.0) / 2.0 + if *lifts > 0 { 20.0 } else { 0.0 };
            let limit = if *length >= 40.0 && *lifts > 0 { 120 } else { 60 };
            (5..=10).contains(&day.month)
                && !free
                && *length >= 10.0
                && minutes <= limit
                && light(arrival, 120).is_some()
        }
        Hike { minutes: walk, top, level, accessible, stops, .. } => {
            idea.group = "hike";
            let min = if free { 30 } else { 60 };
            if !stops
                || free != *accessible
                || *level >= 2
                || *top > snow
                || !(min..=300).contains(walk)
                || minutes > (*walk).min(90)
            {
                return None;
            }
            idea.sunset = light(arrival, walk + 30);
            idea.sunset.is_some()
        }
        Event { date, start, end, title, tags, preferred } => {
            idea.group = "event";
            idea.score +=
                1000.0 * f64::from(event_rank(title, tags, *preferred)) + f64::from((start - day.now).max(0)) / 10.0;
            if *start > day.now {
                idea.at = *start;
                idea.arrive = true;
            }
            *date == day.date && minutes <= 45 && (arrival <= *start || end.is_some_and(|e| arrival + 45 <= e))
        }
        Trip { category, outside, air, top, accessible } => {
            idea.group = "trip";
            idea.sort = sort_of(category);
            let limit = if idea.sort == "stroll" {
                30
            } else if far {
                120
            } else {
                90
            };
            if (free && !accessible) || minutes > limit || km < if *outside { 0.3 } else { 8.0 } {
                return None;
            }
            let hours = day.hours.get(&row.id);
            if *outside || (*air && hours.is_some_and(|h| h.as_slice() == [(0, 2880)])) {
                idea.sight = true;
                if km < 10.0 && day.now < 540 {
                    idea.at = 540;
                    idea.arrive = true;
                } else {
                    idea.at = day.now.max(480);
                }
                *top <= snow && light(arrival.max(540), 60).is_some()
            } else if let Some(hours) = hours {
                // Do not send somebody to wait through a lunch break when the door is about to close.
                let &(opens, closes) = hours.iter().find(|&&(_, to)| to > arrival)?;
                if opens > arrival + 180 || closes < opens.max(arrival) + 60 {
                    return None;
                }
                idea.closes = (closes < 2880).then_some(closes);
                if opens > arrival {
                    idea.at = opens;
                    idea.arrive = true;
                }
                if *air {
                    idea.closes = Some(closes.min(light(arrival.max(opens), 60)?));
                }
                true
            } else {
                idea.check = true;
                if day.now < 600 {
                    idea.at = 600;
                    idea.arrive = true;
                }
                arrival <= 900 && (!air || light(arrival, 60).is_some())
            }
        }
    };
    valid.then_some(idea)
}

fn nearby(a: &Row, lon: f64, lat: f64) -> bool {
    let east = (a.lon - lon) * ((a.lat + lat) / 2.0).to_radians().cos();
    (a.lat - lat).hypot(east).to_radians() * 6371000.0 < 300.0
}

impl Day {
    fn photo(&self, row: &Row) -> bool {
        self.photos.as_ref().is_none_or(|p| p.contains(&row.id)) || self.kept.contains(&row.id)
    }

    fn place(&self, id: &str) -> usize {
        self.kept.iter().position(|p| p == id).unwrap_or(usize::MAX)
    }

    // Pick the nearest few per category and photo availability. Those already
    // shown keep their place even after moving away from the original pool.
    fn ranked<'a>(&self, mut list: Vec<Idea<'a>>, size: usize) -> Vec<Idea<'a>> {
        if size > 0 {
            list.sort_by(|a, b| a.row.km.total_cmp(&b.row.km));
            let mut seen = [0; 2];
            list.retain_mut(|i| {
                let n = &mut seen[usize::from(self.photo(i.row))];
                *n += 1;
                i.score = f64::from(lot(i.id, self.date));
                *n <= size || self.place(i.id) != usize::MAX
            });
        }
        list.sort_by(|a, b| {
            let key = |i: &Idea| (size > 0 && !self.photo(i.row), self.place(i.id));
            key(a).cmp(&key(b)).then_with(|| a.score.total_cmp(&b.score)).then(a.id.cmp(b.id))
        });
        list
    }

    // Alternate doors and open-air places before repeating a category.
    fn visits<'a>(&self, trips: HashMap<&str, Vec<Idea<'a>>>) -> Vec<Idea<'a>> {
        let size = (8 / trips.len().max(1)).max(3);
        let (mut open, mut doors): (Vec<_>, Vec<_>) = trips
            .into_iter()
            .filter(|(_, list)| !list.is_empty())
            .map(|(sort, list)| (sort, self.ranked(list, size).into_iter()))
            .partition(|(sort, _)| matches!(*sort, "town" | "viewpoint" | "stroll"));
        for lists in [&mut open, &mut doors] {
            lists.sort_by_key(|(s, _)| (lot(s, self.date), *s));
        }
        let mut mixed = Vec::new();
        for _ in 0..8 {
            let start = mixed.len();
            for i in 0..doors.len().max(open.len()) {
                for list in [&mut doors, &mut open] {
                    if let Some(idea) = list.get_mut(i).and_then(|(_, l)| l.next()) {
                        mixed.push(idea);
                    }
                }
            }
            mixed[start..].sort_by_key(|i| i.check);
        }
        mixed.sort_by_key(|i| self.place(i.id) == usize::MAX);
        let mut out: Vec<Idea> = Vec::new();
        for idea in mixed {
            if !out.iter().any(|p| nearby(idea.row, p.row.lon, p.row.lat)) {
                out.push(idea);
            }
        }
        out
    }

    fn select<'a>(&self, rows: &'a [Row], free: bool, earlier: &[Idea], count: usize) -> Vec<Idea<'a>> {
        let mut groups = HashMap::new();
        let mut trips = HashMap::new();
        for row in rows {
            if let What::Trip { category, accessible, .. } = &row.what {
                if (free && !accessible)
                    || self.beside.iter().any(|&[lon, lat]| nearby(row, lon, lat))
                    || earlier.iter().any(|p| p.group == "trip" && nearby(row, p.row.lon, p.row.lat))
                {
                    continue;
                }
                trips.entry(sort_of(category)).or_insert_with(Vec::new);
            }
            if earlier.iter().any(|p| p.id == row.id) {
                continue;
            }
            let Some(i) = candidate(row, self, free) else { continue };
            if i.group == "trip" {
                trips.entry(i.sort).or_default().push(i);
            } else {
                groups.entry(i.group).or_insert_with(Vec::new).push(i);
            }
        }
        let mut order =
            if winter(self.month) { ["ski", "event", "hike", "trip"] } else { ["hike", "event", "trip", "mtb"] };
        order.sort_by_key(|k| {
            self.last.contains(*k)
                || (self.date + 3).rem_euclid(7) == 6
                    && earlier.iter().any(|p| p.date == self.date - 1 && p.group == *k)
        });
        groups.insert("trip", self.visits(trips));
        let mut lists = Vec::new();
        for k in order {
            let Some(mut list) = groups.remove(k) else { continue };
            if k != "trip" {
                list = self.ranked(list, if k == "hike" { 8 } else { 0 });
                let mut titles = HashSet::new();
                let mut pins = Vec::new();
                let mut marks = HashSet::new();
                list.retain(|i| match &i.row.what {
                    What::Hike { ends, .. } => {
                        // Mark both even when a stage of the route was already picked.
                        let route = marks.insert(i.id.split('.').next().unwrap());
                        marks.insert(ends.as_str()) && route
                    }
                    What::Event { title, .. } => {
                        let pin = (i.row.lon, i.row.lat);
                        if pins.contains(&pin) || !titles.insert(title) {
                            return false;
                        }
                        pins.push(pin);
                        true
                    }
                    _ => true,
                });
            }
            if !list.is_empty() {
                lists.push(list);
            }
        }
        // Covers cap repetitions. The combined Android feed has additional slots below the cover.
        let limit = if self.count.is_none() {
            count
        } else if lists.len() == 1 {
            4
        } else {
            2
        };
        let mut chosen = Vec::new();
        let mut counts = [0; 4];
        for own in [true, false] {
            for _ in 0..limit {
                for (index, list) in lists.iter_mut().enumerate() {
                    if chosen.len() >= count || counts[index] >= limit {
                        continue;
                    }
                    if let Some(at) = list.iter().position(|i| self.photo(i.row) == own) {
                        chosen.push(list.remove(at));
                        counts[index] += 1;
                    }
                }
            }
        }
        chosen.sort_by_key(|i| i.check);
        chosen
    }
}

impl Outings {
    fn choose(&self) -> Vec<Idea<'_>> {
        let mut chosen = Vec::new();
        let Some(first) = self.days.first() else { return chosen };
        for day in &self.days {
            let count = match (day.date - first.date, (day.date + 3).rem_euclid(7) + 1) {
                (0, _) => day.count.unwrap_or(7),
                (1, _) => 4,
                (2..=6, 6) => 2,
                (2, 7) => 3,
                (3..=6, 7) => 2,
                _ => continue,
            };
            chosen.extend(day.select(&self.rows, self.step_free, &chosen, count));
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

    #[test]
    fn calendar_examples() {
        let check = |text: &str, examples: &[(i32, &str)]| {
            for &(date, expected) in examples {
                let day = Calendar { year: date / 10000, month: (date / 100 % 100) as usize, day: date % 100 };
                assert_eq!(day.week(text).as_deref().unwrap_or("?"), expected, "{date}: {text}");
            }
        };
        check(
            "Apr-Oct 10:00-18:00; Nov-Mar 10:00-17:00",
            &[
                (20270114, "10:00-17:00"),
                (20270331, "10:00-17:00"),
                (20270401, "10:00-18:00"),
                (20271031, "10:00-18:00"),
                (20271101, "10:00-17:00"),
                (20271231, "10:00-17:00"),
            ],
        );
        check("Apr-Oct: Mo-Su,PH 10:00-18:00; Nov-Mar: Mo-Su,PH 11:00-17:00", &[(20270114, "Mo-Su,PH 11:00-17:00")]);
        check(
            "Mar, Apr, Sep, Oct: 08:00-18:00; May-Aug: 08:00-18:30; Jan, Feb, Nov, Dec: 08:00-17:30",
            &[(20270228, "08:00-17:30"), (20270430, "08:00-18:00"), (20270601, "08:00-18:30")],
        );
        check("May-Oct : We,Th,Sa,Su 15:00-17:00", &[(20270715, "We,Th,Sa,Su 15:00-17:00"), (20270114, "off")]);
        check(
            "Mar-Nov We-Fr 14:00-18:00; Mar-Nov Sa,Su 11:00-18:00",
            &[(20270715, "We-Fr 14:00-18:00; Sa,Su 11:00-18:00"), (20270214, "off")],
        );
        check("08:00-18:00; Oct-Mar 08:00-17:00", &[(20270715, "08:00-18:00"), (20270114, "08:00-17:00")]);
        check(
            "Jun-Oct 14:00-17:00; Jul 15-Aug 31 11:00-17:00; Mo off",
            &[(20270620, "14:00-17:00; Mo off"), (20270715, "11:00-17:00; Mo off"), (20270114, "off")],
        );
        check("Su[1] 14:00-17:00; Aug off", &[(20270801, "off"), (20270704, "Su 14:00-17:00")]);
        check(
            "Dec 21-Mar 20: Mo-Th 09:00-18:00; Dec 21-Mar 20: Fr-Su 09:00-22:00; Mar 21-Dec 20: Mo-Su 09:00-sunset",
            &[
                (20261220, "?"),
                (20261221, "Mo-Th 09:00-18:00; Fr-Su 09:00-22:00"),
                (20270114, "Mo-Th 09:00-18:00; Fr-Su 09:00-22:00"),
                (20270321, "?"),
            ],
        );
        check(
            "Tu-Su 10:00-17:00; Apr 1-Oct 15: Mo 13:00-17:00, Tu-Su 10:00-17:00; Dec 25 - Jan 15: closed",
            &[(20261225, "off"), (20270114, "off"), (20270116, "Tu-Su 10:00-17:00")],
        );
        check(
            "Apr 01-Oct 24: Mo-Su 08:00-19:00; Oct 25-Mar 31: Mo-Su 08:00-17:00",
            &[(20271024, "Mo-Su 08:00-19:00"), (20271025, "Mo-Su 08:00-17:00")],
        );
        check(
            "Apr 01 -Nov 01 Mo-Sa 09:00-11:30, 13:30-17:00; Nov 02 -Mar 31 Mo-Sa 09:00-11:30",
            &[(20271101, "Mo-Sa 09:00-11:30,13:30-17:00"), (20271102, "Mo-Sa 09:00-11:30")],
        );
        check(
            "Tu, Th, Sa, Su[1] 14:00-17:00; Nov 1-Dec 27, Apr 30-May 31: closed",
            &[
                (20261224, "off"),
                (20270501, "off"),
                (20261229, "Tu,Th,Sa 14:00-17:00"),
                (20270103, "Tu,Th,Sa,Su 14:00-17:00"),
            ],
        );
        check(
            "Apr-Oct Tu-Su, PH10:00-18:00; Nov-Mar Tu-Su, PH 10:00-17:00; Dec 24, 25, 31 off; Jan 01 off",
            &[(20261224, "off"), (20261231, "off"), (20270101, "off"), (20261227, "Tu-Su,PH 10:00-17:00")],
        );
        check(
            "Dec 25,26,31,Jan 01 off; Tu-Su,PH 10:00-17:00; easter +1 day,easter +50 days,Aug 01 10:00-17:00",
            &[
                (20261225, "off"),
                (20270101, "off"),
                (20270114, "Tu-Su,PH 10:00-17:00"),
                (20270329, "Mo-Su,PH 10:00-17:00"),
                (20270517, "Mo-Su,PH 10:00-17:00"),
                (20270801, "Mo-Su,PH 10:00-17:00"),
            ],
        );
        check(
            "easter -7 days-Nov 01: Tu-Sa 10:00-12:00,13:30-17:00; easter -7 days-Nov 01: Su,PH 11:00-17:00",
            &[(20270320, "off"), (20270321, "Tu-Sa 10:00-12:00,13:30-17:00; Su,PH 11:00-17:00")],
        );
        check(
            "Oct Su[-1]-Mar Su[-1] -1 day: Mo-Su,PH 09:00-16:00; Mar Su[-1]-Oct Su[-1] -1 day: Mo-Su,PH 09:00-19:00",
            &[
                (20270114, "Mo-Su,PH 09:00-16:00"),
                (20270327, "Mo-Su,PH 09:00-16:00"),
                (20270328, "Mo-Su,PH 09:00-19:00"),
                (20271031, "Mo-Su,PH 09:00-16:00"),
            ],
        );
        check(
            "Apr-Oct: Su[1,3] 14:00-17:00",
            &[(20270404, "Su 14:00-17:00"), (20270411, "off"), (20270418, "Su 14:00-17:00")],
        );
        check(
            "Tu-Su 10:00-17:00; We [1] 10:00-20:00; Mo off",
            &[(20270106, "Tu-Su 10:00-17:00; We 10:00-20:00; Mo off"), (20270113, "Tu-Su 10:00-17:00; Mo off")],
        );
        check(
            "Apr-Oct 09:00-18:00 \"Sommerzeit\"; Nov-Mar 10:00-17:00 \"Winterzeit\"; Dec 25 off; Jan 1 off",
            &[(20270114, "10:00-17:00"), (20261225, "off")],
        );
        check("Tu-Su 10:00-17:00 \"Führungen und Extraöffnungen auf Anfrage\"", &[(20270114, "Tu-Su 10:00-17:00")]);
        check("Apr-Oct 10:00-17:00; Nov-Mar \"Gebäude geschlossen, Gebiet zugänglich\"", &[(20270114, "off")]);
        check(
            "Feb 1-Dec 15: Su 14:00-17:00 || \"Führungen jederzeit auf Anfrage\"",
            &[(20270114, "off"), (20270207, "Su 14:00-17:00")],
        );
        check(
            "Su[1] 14:00-16:00; Jun-Oct \"nur auf Voranmeldung\"",
            &[(20270704, "off"), (20270502, "Su 14:00-16:00")],
        );
        check(
            "2026 Apr 17-2026 Nov 29 Tu,We,Fr,Sa,Su 12:00-18:00; 2026 Apr 17-2026 Nov 29 Th 12:00-20:00; Mo off",
            &[(20260715, "Tu,We,Fr,Sa,Su 12:00-18:00; Th 12:00-20:00; Mo off")],
        );
        check("Dec 25 off; Nov-Mar Mo-Su,PH 11:00-17:00", &[(20261225, "off"), (20261227, "Mo-Su,PH 11:00-17:00")]);
        check("Dec 25 off; Tu-Su,PH 11:00-17:00", &[(20261225, "off")]);
        check("Nov-Mar off; Dec 25 11:00-17:00", &[(20261225, "Mo-Su,PH 11:00-17:00"), (20261227, "off")]);
        check("Dec 24-26 off; Dec 26 11:00-17:00", &[(20261224, "off"), (20261226, "Mo-Su,PH 11:00-17:00")]);
        check("Oct-Mar off; Jan 10:00-16:00", &[(20270114, "10:00-16:00"), (20270214, "off")]);
        for h in [
            "\"nach Vereinbarung\"",
            "\"sur rendez-vous\"",
            "\"on appointment\"",
            "closed \"Aktuell geschlossen. Private Führungen sind auf Anfrage möglich.\"",
        ] {
            check(h, &[(20270114, "off")]);
        }
        for h in [
            "open \"select days only, see website\"",
            "\"je nach Ausstellung verschieden, siehe birsfeldermuseum.ch\"",
            "Mo-Tu,Th-Fr,Su off; We,Sa 14:00-17:00; SH off",
            "Mo-Su 10:00-sunset",
            "week 1-20 Mo-Fr 10:00-12:00",
            "Jan-Foo 10:00-12:00",
            "Mar 40-May 10 10:00-12:00",
            "10:00",
            "",
            "2023 Apr 01-Oct 29: Tu-Su 10:00-17:00; Mo off",
            "2026 Apr 17-2026 Nov 29 Tu,We,Fr,Sa,Su 12:00-18:00; 2026 Apr 17-2026 Nov 29 Th 12:00-20:00; Mo off",
        ] {
            check(h, &[(20270114, "?")]);
        }
    }

    #[test]
    fn daylight_at_bern_and_no_sun_at_the_pole() {
        let mut row: Row =
            serde_json::from_value(json!({"kind":"ski","id":"test","lifts":2,"km":0,"lon":7.4391,"lat":46.9489}))
                .unwrap();
        for (date, offset, rise, set) in [(20832, 60, 491., 1026.), (20990, 120, 333., 1289.), (20897, 60, 393., 1122.)]
        {
            let mut d: Day = serde_json::from_value(day(date, 1, 540)).unwrap();
            d.offset = offset;
            let (a, b) = daylight(&d, &row).unwrap();
            assert!((a - rise).abs() <= 4. && (b - set).abs() <= 4.);
        }
        row.lat = 78.;
        row.lon = 20.;
        assert!(daylight(&serde_json::from_value(day(20832, 1, 540)).unwrap(), &row).is_none());
    }

    fn cover() -> Value {
        let mut d = day(20832, 1, 540);
        d["count"] = json!(4);
        d["photos"] = Value::Null;
        d["far"] = json!(false);
        d
    }

    fn ids(d: &Value, rows: &Value) -> Vec<String> {
        ask(json!([d]), rows.clone(), false)
            .as_array()
            .unwrap()
            .iter()
            .map(|i| i["id"].as_str().unwrap().to_owned())
            .collect()
    }

    #[test]
    fn cover_order_photos_and_real_journeys() {
        let mut rows = json!([
            {"kind":"ski","id":"a","lat":47,"lon":8,"km":50,"lifts":24},
            {"kind":"ski","id":"b","lat":47,"lon":8,"km":52,"lifts":20},
            {"kind":"ski","id":"c","lat":47,"lon":8,"km":54,"lifts":20},
            {"kind":"hike","id":"walk","lat":47,"lon":8,"km":5,"minutes":120,"top":700,"level":0,"stops":true,"accessible":false,"ends":"A|B"},
            {"kind":"event","id":"event","lat":47,"lon":8,"km":1,"title":"wool","tags":[],"preferred":false,"date":20832,"start":840},
            {"kind":"trip","id":"town","lat":47,"lon":8,"km":10,"category":"town","outside":true,"air":false,"accessible":false,"top":0}
        ]);
        let mut d = cover();
        assert_eq!(ids(&d, &rows), ["a", "event", "walk", "town"]);
        d["count"] = json!(2);
        d["last"] = json!(["ski", "event"]);
        assert_eq!(ids(&d, &rows), ["walk", "town"]);
        d["photos"] = json!(["b", "event"]);
        assert_eq!(ids(&d, &rows), ["b", "event"]);
        rows[0]["travel"] = json!([200, 740]);
        rows[1]["travel"] = json!([50, 871]);
        d = cover();
        assert_eq!(ids(&d, &rows), ["c", "event", "walk", "town"]);
        rows[3]["travel"] = json!([60, 900]);
        rows[5]["top"] = json!(1900);
        assert_eq!(ids(&d, &rows), ["c", "event"]);
    }

    #[test]
    fn nearby_pool_rotates_but_keeps_valid_cards_and_avoids_neighbours() {
        let rows:Vec<_>=(0..30).map(|i|json!({"kind":"trip","id":format!("trip:t{i}"),"lat":47.0+f64::from(i)*0.01,"lon":8,"km":10+i,"category":"town","outside":true,"air":false,"accessible":false,"top":0})).collect();
        let mut rows = json!(rows);
        let mut d = cover();
        let first = ids(&d, &rows);
        assert_eq!(first.len(), 4);
        d["now"] = json!(780);
        assert_eq!(ids(&d, &rows), first);
        d["date"] = json!(20833);
        assert_ne!(ids(&d, &rows), first);
        d["kept"] = json!(first);
        for (i, r) in rows.as_array_mut().unwrap().iter_mut().enumerate() {
            r["km"] = json!(40 - i);
        }
        assert_eq!(ids(&d, &rows), first);
        d["beside"] = json!([[8, rows[0]["lat"]]]);
        d["kept"] = json!(["trip:t0"]);
        assert!(!ids(&d, &rows).contains(&"trip:t0".to_owned()));
    }

    #[test]
    fn events_favour_chosen_tags_and_count_a_venue_or_series_once() {
        let mut rows = json!([
            {"kind":"event","id":"wool","lat":47,"lon":8,"km":1,"title":"wool","tags":[],"preferred":false,"date":20832,"start":840},
            {"kind":"event","id":"group","lat":47,"lon":9,"km":0.5,"title":"group","tags":["women"],"preferred":false,"date":20832,"start":840},
            {"kind":"event","id":"market","lat":47,"lon":7,"km":15,"title":"berner wochenmarkt","tags":[],"preferred":false,"date":20832,"start":600}
        ]);
        assert_eq!(ids(&cover(), &rows), ["market", "wool", "group"]);
        rows[1]["preferred"] = json!(true);
        assert_eq!(ids(&cover(), &rows)[0], "group");
        rows[0]["lon"] = json!(9);
        rows[2]["title"] = json!("group");
        assert_eq!(ids(&cover(), &rows), ["group"]);
    }

    #[test]
    fn outdoor_visits_end_at_dusk_even_if_open_overnight() {
        let mut d = cover();
        let rows = json!([{"kind":"trip","id":"a","lat":47.12877,"lon":7.4391,"km":20,"category":"museum","outside":false,"air":true,"accessible":false,"top":0}]);
        for (close, expected) in [(1200, 1024), (1560, 1024), (960, 960)] {
            d["hours"]["a"] = json!([[480, close]]);
            assert_eq!(ask(json!([d]), rows.clone(), false)[0]["closes"], expected);
        }
        d["hours"]["a"] = json!([[0, 2880]]);
        assert_eq!(ask(json!([d]), rows.clone(), false)[0]["sight"], true);
        d["now"] = json!(975);
        assert!(ids(&d, &rows).is_empty());
    }

    #[test]
    fn hikes_and_bikes_need_light_stops_and_the_right_season() {
        let hike = json!({"kind":"hike","id":"38.01","lat":47,"lon":8,"km":5,"minutes":120,"top":700,"level":0,"stops":true,"accessible":false,"ends":"A|B"});
        let mut other = hike.clone();
        other["id"] = json!("38.02");
        other["ends"] = json!("B|C");
        assert_eq!(ids(&cover(), &json!([hike, other])).len(), 1);
        other["id"] = json!("39.01");
        other["ends"] = json!("A|B");
        assert_eq!(ids(&cover(), &json!([hike, other])).len(), 1);
        for (key, bad) in [
            ("minutes", json!(420)),
            ("level", json!(2)),
            ("stops", json!(false)),
            ("top", json!(1800)),
            ("accessible", json!(true)),
        ] {
            let mut h = hike.clone();
            h[key] = bad;
            assert!(ids(&cover(), &json!([h])).is_empty(), "{key}");
        }
        let bikes = json!([{"kind":"mtb","id":"trails","km":40,"lat":47,"lon":8,"length":80,"lifts":3},
            {"kind":"mtb","id":"few","km":3,"lat":47,"lon":8,"length":4,"lifts":0}]);
        assert!(ids(&cover(), &bikes).is_empty());
        assert_eq!(ids(&day(20990, 6, 540), &bikes), ["trails"]);
        assert!(ids(&day(20990, 6, 1170), &bikes).is_empty());
    }

    #[test]
    fn a_mix_of_categories_and_uncertain_doors_last() {
        let rows:Vec<_>=["museum","museum","museum","museum","museum","town","park","fountain","castle"].into_iter().enumerate()
            .map(|(i,c)|json!({"kind":"trip","category":c,"id":i.to_string(),"lat":47.0+f64::from(i as i32)*0.01,"lon":8,"km":10,"outside":i!=8,"air":false,"top":0,"accessible":true})).collect();
        for date in 20830..=20840 {
            let mut d = cover();
            d["date"] = json!(date);
            let list = ids(&d, &json!(rows));
            assert_eq!(list.len(), 4);
            assert_eq!(list.last().unwrap(), "8");
            assert!(list.contains(&"5".to_owned()));
            assert_ne!(list.contains(&"6".to_owned()), list.contains(&"7".to_owned()));
        }
    }

    #[test]
    fn visits_allow_one_hour_and_at_most_three_hours_wait() {
        let mut d = cover();
        let mut rows = json!([{"kind":"trip","id":"a","lat":47,"lon":8,"km":20,"category":"museum","outside":false,"air":false,"accessible":true,"top":0}]);
        for (now, hours, expected) in [
            (380, json!([[600, 1020]]), true),
            (379, json!([[600, 1020]]), false),
            (920, json!([[600, 1020]]), true),
            (921, json!([[600, 1020]]), false),
            (630, json!([[600, 720], [810, 1020]]), false),
            (680, json!([[600, 720], [810, 1020]]), true),
        ] {
            d["now"] = json!(now);
            d["hours"]["a"] = hours;
            assert_eq!(!ids(&d, &rows).is_empty(), expected, "{now}");
        }
        d["hours"] = json!({});
        d["now"] = json!(540);
        let answer = ask(json!([d]), rows.clone(), false);
        assert_eq!(answer[0]["at"], 600);
        assert_eq!(answer[0]["check"], true);
        d["now"] = json!(861);
        assert!(ids(&d, &rows).is_empty());
        rows[0]["km"] = json!(3);
        assert!(ids(&cover(), &rows).is_empty());
    }

    #[test]
    fn morning_targets_stroll_radius_and_photo_distance() {
        let mut d = cover();
        d["now"] = json!(390);
        let mut rows = json!([{"kind":"trip","id":"a","lat":47,"lon":8,"km":5,"category":"town","outside":true,"air":false,"accessible":false,"top":0}]);
        for (km, at, arrive) in [(5, 540, true), (20, 480, false)] {
            rows[0]["km"] = json!(km);
            let list = ask(json!([d]), rows.clone(), false);
            assert_eq!(list[0]["at"], at);
            assert_eq!(list[0]["arrive"], arrive);
        }
        rows[0]["category"] = json!("bridge");
        for (km, valid) in [(0.1, false), (2., true), (25., false)] {
            rows[0]["km"] = json!(km);
            assert_eq!(!ids(&d, &rows).is_empty(), valid);
        }
        rows[0]["category"] = json!("town");
        rows[0]["km"] = json!(70);
        rows[0]["travel"] = json!([110, 650]);
        assert!(ids(&d, &rows).is_empty());
        d["far"] = json!(true);
        assert_eq!(ids(&d, &rows), ["a"]);
    }

    #[test]
    fn area_scores_and_a_shelf_of_photos() {
        let q: Question = serde_json::from_value(json!({"ski":[
            {"lifts":24,"km":54},{"lifts":60,"km":56},{"lifts":10,"km":38},
            {"lifts":10,"km":70},{"lifts":24,"km":120},{"lifts":1,"km":5}
        ]}))
        .unwrap();
        assert_eq!(serde_json::to_value(q.choose()).unwrap(), json!([28, 30, 35, null, null, null]));
        let mut rows:Vec<_>=(0..6).map(|i|json!({"kind":"trip","id":i.to_string(),"lat":47.0+f64::from(i)*0.01,"lon":8,"km":10+i,"category":"town","outside":true,"air":false,"accessible":false,"top":0})).collect();
        rows.push(json!({"kind":"ski","id":"ski","lat":47,"lon":8,"km":10,"lifts":3}));
        rows.push(json!({"kind":"hike","id":"walk","lat":47,"lon":8,"km":5,"minutes":120,"top":700,"level":0,"stops":true,"accessible":false,"ends":"A|B"}));
        let mut d = cover();
        d["photos"] = json!(["0", "1", "2", "3", "4", "5"]);
        let list = ids(&d, &json!(rows));
        assert_eq!(list[2..], ["ski", "walk"]);
        d["photos"] = json!(["walk", "5"]);
        assert_eq!(ids(&d, &json!(rows))[..3], ["walk", "5", "ski"]);
        d["kept"] = json!(["1"]);
        assert_eq!(ids(&d, &json!(rows))[..2], ["walk", "1"]);
    }
}
