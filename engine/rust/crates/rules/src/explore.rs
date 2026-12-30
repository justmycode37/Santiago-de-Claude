//! Explore on the device. Hosts supply civil days and raw catalogue facts.
//! Rust decides whether a visit fits the opening hours and daylight, using
//! minutes on the Swiss wall clock. Estimated travel never promises a journey.
use serde::{Deserialize, Serialize};
use std::collections::{HashMap, HashSet};

#[derive(Deserialize)]
#[serde(untagged)]
pub(super) enum Question {
    Ideas(Outings),
    Find { find: Catalogue },
    Season { season: usize },
    Categories { categories: Vec<String> },
    Ski { ski: Vec<Area> },
}

#[derive(Serialize)]
#[serde(untagged)]
pub(super) enum Answer<'a> {
    Ideas(Vec<Idea<'a>>),
    Find(Vec<usize>),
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
            Self::Find { find } => Answer::Find(find.order()),
            Self::Ideas(q) => Answer::Ideas(q.choose()),
        }
    }
}

/// Catalogue rows keep their platform identity, localized text and opening action.
#[derive(Deserialize)]
pub(super) struct Catalogue {
    topic: Topic,
    query: String,
    free: bool,
    #[serde(default, rename = "includeHidden")]
    include_hidden: bool,
    rows: Vec<Entry>,
}

#[derive(Deserialize)]
#[serde(rename_all = "lowercase")]
enum Topic {
    Ski,
    Mtb,
    Hikes,
    Trips,
    Events,
}

#[derive(Default, Deserialize)]
#[serde(default)]
struct Entry {
    title: String,
    text: String,
    km: Option<f64>,
    accessible: bool,
    category: String,
    alias: String,
    towns: Vec<String>,
}

impl Catalogue {
    fn order(&self) -> Vec<usize> {
        use crate::search_intent::fold;
        let query = fold(&self.query);
        let compact = |s: &str| fold(s).chars().filter(char::is_ascii_alphanumeric).collect::<String>();
        let plain = compact(&query);
        let mut matches = Vec::new();
        for (i, row) in self.rows.iter().enumerate() {
            let eligible = match self.topic {
                Topic::Hikes => self.free == row.accessible,
                Topic::Trips => {
                    (!self.free || row.accessible)
                        && (self.include_hidden || !query.is_empty() || sort_of(&row.category) != "stroll")
                }
                Topic::Ski | Topic::Mtb => !self.free,
                Topic::Events => true,
            };
            if !eligible {
                continue;
            }
            if !query.is_empty() {
                let text = fold(&format!("{} {}", row.title, row.text));
                let direct = query.split_whitespace().all(|word| text.contains(word));
                let area = matches!(self.topic, Topic::Ski | Topic::Mtb)
                    && !plain.is_empty()
                    && (compact(&row.alias).contains(&plain)
                        || (plain.len() >= 3 && row.towns.iter().any(|town| compact(town).starts_with(&plain))));
                if !direct && !area {
                    continue;
                }
            }
            matches.push(i);
        }
        let distance = |i: usize| self.rows[i].km.unwrap_or(f64::INFINITY);
        matches.sort_by(|&a, &b| {
            distance(a).total_cmp(&distance(b)).then_with(|| self.rows[a].title.cmp(&self.rows[b].title))
        });
        matches
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct Outings {
    days: Vec<Day>,
    rows: Vec<Row>,
    step_free: bool,
}

#[derive(Deserialize)]
struct Day {
    date: i32, // days since 1970-01-01
    month: usize,
    offset: i32, // Swiss UTC offset at noon, minutes
    now: i32,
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
    Trip { category: String, hours: Option<String>, outside: bool, air: bool, top: i32, accessible: bool },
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
        Trip { category, hours, outside, air, top, accessible } => {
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
            let hours = hours.as_deref().unwrap_or_default();
            let spans = if *outside { None } else { super::hours::visit(hours, day.date) };
            if *outside || (*air && (hours.is_empty() || spans.as_deref() == Some(&[[0, 2880]]))) {
                idea.sight = true;
                if km < 10.0 && day.now < 540 {
                    idea.at = 540;
                    idea.arrive = true;
                } else {
                    idea.at = day.now.max(480);
                }
                *top <= snow && light(arrival.max(540), 60).is_some()
            } else if let Some(hours) = spans {
                // Do not send somebody to wait through a lunch break when the door is about to close.
                let [opens, closes] = hours.into_iter().find(|&[_, to]| to > arrival)?;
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
        json!({"date":date,"month":month,"now":now,"offset":60,"photos":[]})
    }

    fn ask(days: Value, rows: Value, free: bool) -> Value {
        let q: Question = serde_json::from_value(json!({"days":days,"rows":rows,"stepFree":free})).unwrap();
        serde_json::to_value(q.choose()).unwrap()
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
        let mut rows = json!([{"kind":"trip","id":"door","lat":47,"lon":8,"km":10,"category":"museum","outside":false,"air":false,"accessible":true,"top":0}]);
        let d = day(20816, 12, 480);
        assert_eq!(ask(json!([d]), rows.clone(), true)[0]["check"], true);
        rows[0]["hours"] = json!("10:00-10:59");
        assert_eq!(ask(json!([d]), rows.clone(), true), json!([]));
        rows[0]["hours"] = json!("10:00-11:00");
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
        let mut rows = json!([{"kind":"trip","id":"a","lat":47.12877,"lon":7.4391,"km":20,"category":"museum","outside":false,"air":true,"accessible":false,"top":0}]);
        for (close, expected) in [(1200, 1024), (1560, 1024), (960, 960)] {
            rows[0]["hours"] = json!(format!("08:00-{:02}:00", close / 60));
            assert_eq!(ask(json!([d]), rows.clone(), false)[0]["closes"], expected);
        }
        rows[0]["hours"] = json!("24/7");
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
            (380, json!("10:00-17:00"), true),
            (379, json!("10:00-17:00"), false),
            (920, json!("10:00-17:00"), true),
            (921, json!("10:00-17:00"), false),
            (630, json!("10:00-12:00,13:30-17:00"), false),
            (680, json!("10:00-12:00,13:30-17:00"), true),
        ] {
            d["now"] = json!(now);
            rows[0]["hours"] = hours;
            assert_eq!(!ids(&d, &rows).is_empty(), expected, "{now}");
        }
        rows[0]["hours"] = Value::Null;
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

#[cfg(test)]
mod discovery_tests {
    use serde_json::{json, Value};

    #[test]
    fn catalogue_uses_towns_access_and_stable_distances() {
        let find = |topic: &str, query: &str, free: bool, rows: Value| {
            let q = json!({"explore":{"find":{"topic":topic,"query":query,"free":free,"rows":rows}}});
            let out: Value = serde_json::from_str(&crate::answer(&q.to_string())).unwrap();
            out["is"].clone()
        };
        let rows = json!([{"title":"Parsenn","towns":["davos"]},{"title":"Rinerhorn","km":3,"towns":["davos"]},
            {"title":"Hoch – Ybrig","km":3,"alias":"hochybrig"}]);
        assert_eq!(find("ski", "", false, rows.clone()), json!([2, 1, 0]));
        assert_eq!(find("ski", "dav", false, rows.clone()), json!([1, 0]));
        assert_eq!(find("ski", "da", false, rows.clone()), json!([]));
        assert_eq!(find("ski", "hoch yb", false, rows), json!([2]));
        let visits =
            json!([{"title":"Bärenpark","category":"park"},{"title":"Maison","text":"Gruyère","accessible":true}]);
        assert_eq!(find("trips", "", false, visits.clone()), json!([1]));
        assert_eq!(find("trips", "baren", false, visits.clone()), json!([0]));
        assert_eq!(find("trips", "gruyere maison", true, visits.clone()), json!([1]));
        assert_eq!(find("hikes", "", false, visits), json!([0]));
    }
}
