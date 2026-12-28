//! Explore without a timetable. The phone supplies Swiss calendar days, the opening
//! intervals its places reader understands, and enabled catalogues. No journey is
//! promised from a distance estimate. Times here are minutes on the local clock.
use serde::{Deserialize, Serialize};
use std::collections::{HashMap, HashSet};

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct Question {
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
            if *outside {
                if km < 10.0 && day.now < 540 {
                    idea.at = 540;
                    idea.arrive = true;
                } else {
                    idea.at = day.now.max(480);
                }
                *top <= snow && light(day, row, arrival.max(540), 60)
            } else if let Some(hours) = day.hours.get(&row.id) {
                let &(opens, _) =
                    hours.iter().find(|&&(from, to)| from <= arrival + 180 && to >= from.max(arrival) + 60)?;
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
impl Question {
    pub(super) fn choose(&self) -> Vec<Idea<'_>> {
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
