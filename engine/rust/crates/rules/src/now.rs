//! Decisions for Now. Times are Unix seconds. The app supplies Swiss calendar boundaries.
use serde::Deserialize;
use serde_json::{json, Value};

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Question {
    Hours { hour: Option<u8> },
    Page { now: i64, hour: u8, places: Vec<Target>, trips: Vec<Trip>, all: bool, riding: bool },
    Pick { now: i64, ways: Vec<Way>, night: Option<Night> },
}

#[derive(Deserialize)]
pub struct Way {
    leave: i64,
    arrive: i64,
    ride: Option<i64>,
    changes: u32,
}

#[derive(Deserialize)]
pub struct Night {
    start: i64,
    end: i64,
    page: u8,
    // Only the automatic way home is hidden when a direct walk is short enough.
    walk: Option<i64>,
}

#[derive(Deserialize)]
pub struct Target {
    role: String,
    // Same group for places with the same id or less than 150 m apart.
    group: usize,
    metres: Option<f64>,
    score: Option<f64>,
    hour: Option<u8>,
    pinned: Option<usize>,
}

#[derive(Deserialize)]
pub struct Trip {
    leave: i64,
    arrive: i64,
    group: usize,
    pinned: Option<usize>,
}

pub fn answer(question: Question) -> Value {
    match question {
        Question::Hours { hour } => json!({
            "evening": hour.and_then(evening),
            "end": format!("{DAY_END:02}:00"),
            "arriveBy": "05:00",
        }),
        Question::Pick { now, ways, night } => pick(now, ways, night),
        Question::Page { now, hour, places, trips, all, riding } => page(now, hour, places, trips, all, riding),
    }
}

const DAY_END: u8 = 4;

fn evening(hour: u8) -> Option<i8> {
    match hour {
        17..=23 => Some(0),
        0..DAY_END => Some(-1),
        _ => None,
    }
}

fn minutes(leave: i64, now: i64) -> Option<i64> {
    let left = (leave / 60 * 60).saturating_sub(now);
    (left < 3600).then_some(left.max(0) / 60)
}

fn page(now: i64, hour: u8, places: Vec<Target>, trips: Vec<Trip>, all: bool, riding: bool) -> Value {
    let mut saved: Vec<_> = trips.iter().enumerate().filter(|(_, t)| t.arrive.saturating_add(7200) > now).collect();
    saved.sort_by_key(|(_, t)| (t.pinned.unwrap_or(usize::MAX), t.arrive <= now, t.leave));
    let mut above = Vec::new();
    let mut below = Vec::new();
    for (n, &(i, trip)) in saved.iter().enumerate() {
        if n >= 3 && !all && trip.pinned.is_none() {
            break;
        }
        let left = trip.leave.saturating_sub(now);
        // Zero means to read it just once while on screen.
        let refresh = match left {
            _ if trip.arrive <= now => 0,
            ..3600 => 90,
            3600..21600 => 600,
            21600..129600 => 3600,
            _ => 0,
        };
        let row = json!({
            "index": i, "minutes": minutes(trip.leave, now), "arrived": trip.arrive <= now,
            "left": left <= -30, "refresh": refresh,
        });
        if trip.pinned.is_some() || (trip.arrive > now && left < 10800) {
            above.push(row);
        } else {
            below.push(row);
        }
    }

    let first = if (3..12).contains(&hour) { "work" } else { "home" };
    let mut ranked: Vec<_> = places
        .iter()
        .enumerate()
        .filter(|(_, p)| {
            !p.metres.is_some_and(|d| d < 250.0)
                && (p.role == "home"
                    || p.role == "work"
                    || p.pinned.is_some()
                    || (p.score.unwrap_or_default() >= 1.5
                        && !saved.iter().any(|(_, t)| t.arrive > now && t.group == p.group)))
        })
        .collect();
    let rank = |p: &Target| {
        let gap = hour.abs_diff(p.hour.unwrap_or(hour)) % 24;
        let order = if p.role == first {
            0
        } else if p.role != "recent" {
            1
        } else if gap.min(24 - gap) <= 2 {
            2
        } else {
            3
        };
        (p.pinned.unwrap_or(usize::MAX), order)
    };
    ranked.sort_by(|(_, a), (_, b)| {
        rank(a).cmp(&rank(b)).then_with(|| b.score.unwrap_or_default().total_cmp(&a.score.unwrap_or_default()))
    });
    let mut targets = Vec::new();
    let mut seen = Vec::new();
    for (i, p) in ranked {
        if targets.len() >= 4 && p.pinned.is_none() {
            break;
        }
        if !seen.contains(&p.group) {
            targets.push(i);
            seen.push(p.group);
        }
    }
    let away = !riding && places.iter().any(|p| p.role == "home" && p.metres.is_some_and(|d| d >= 500.0));
    json!({"targets":targets, "above":above, "below":below, "more":saved.len()-above.len()-below.len(),
           "evening": evening(hour).filter(|_| away)})
}

// Only journeys that run are supplied. Keep indices into that same list, including the direct walk.
fn pick(now: i64, mut ways: Vec<Way>, night: Option<Night>) -> Value {
    if let Some(night) = night {
        let duration = |w: &Way| w.arrive.saturating_sub(w.leave);
        if night.walk.is_some_and(|limit| ways.iter().any(|w| w.ride.is_none() && duration(w) <= limit)) {
            return json!({"earlier":false});
        }
        let quickest = ways.iter().filter(|w| w.ride.is_some()).map(duration).min().unwrap_or_default();
        let last = ways
            .iter()
            .enumerate()
            .filter(|(_, w)| {
                w.ride.is_some_and(|t| (night.start..night.end).contains(&t))
                    && duration(w) <= quickest.saturating_add(3600)
            })
            .min_by_key(|(_, w)| (std::cmp::Reverse(w.leave), w.changes));
        let Some((index, w)) = last else {
            return json!({"earlier":night.page < 3 && !ways.iter().any(|w| w.ride.is_some_and(|t| t < night.start))});
        };
        let left = w.leave.saturating_sub(now);
        let gone = w.ride.is_some_and(|t| t <= now);
        return json!({"index":index,"gone":gone,"minutes":(left<=1800).then(||(left.max(0)+59)/60),
                     "refresh":if left<=1800 && !gone {60} else {600}});
    }
    for w in &mut ways {
        if w.ride.is_none() && w.leave < now {
            w.arrive = now.saturating_add(w.arrive.saturating_sub(w.leave));
            w.leave = now;
        }
    }
    let next = ways
        .iter()
        .enumerate()
        .filter(|(_, w)| w.leave >= now.saturating_sub(30))
        .min_by_key(|(_, w)| (w.arrive, std::cmp::Reverse(w.leave)));
    match next {
        Some((i, w)) => json!({"index":i,"minutes":minutes(w.leave,now),"arrive":w.arrive,"refresh":90}),
        None => json!({"refresh":if ways.is_empty() {90} else {20}}),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn ask(input: Value) -> Value {
        answer(serde_json::from_value(input).unwrap())
    }

    #[test]
    fn swiss_hours_belong_to_the_right_evening() {
        assert_eq!(ask(json!({"hours":{}})), json!({"end":"04:00","arriveBy":"05:00","evening":null}));
        let hours = [16, 17, 23, 0, 3, 4].map(|hour| ask(json!({"hours":{"hour":hour}}))["evening"].clone());
        assert_eq!(json!(hours), json!([null, 0, 0, -1, -1, null]));
    }

    #[test]
    fn explicit_last_connection_still_returns_a_ride_beside_a_short_walk() {
        let p = json!({"now":0,"night":{"start":100,"end":500,"page":0},"ways":[
            {"leave":300,"arrive":330,"changes":0},
            {"leave":200,"ride":220,"arrive":290,"changes":0}
        ]});
        assert_eq!(ask(json!({"pick":p}))["index"], 1);
    }

    #[test]
    fn last_departure_breaks_ties_by_changes_then_keeps_engine_order() {
        let mut p = json!({"now":0,"night":{"start":100,"end":500,"page":0,"walk":0},"ways":[
            {"leave":200,"ride":230,"arrive":350,"changes":2},
            {"leave":200,"ride":210,"arrive":390,"changes":1},
            {"leave":200,"ride":210,"arrive":360,"changes":1},
            {"leave":190,"ride":300,"arrive":340,"changes":0}
        ]});
        assert_eq!(ask(json!({"pick":p}))["index"], 1);
        p["ways"].as_array_mut().unwrap().reverse();
        assert_eq!(ask(json!({"pick":p}))["index"], 1);
    }

    #[test]
    fn one_hour_over_the_quickest_ride_in_the_answer_counts() {
        let mut p = json!({"now":0,"night":{"start":100,"end":500,"page":0,"walk":0},"ways":[
            {"leave":100,"ride":100,"arrive":500,"changes":1},
            {"leave":200,"ride":210,"arrive":3900,"changes":2},
            {"leave":210,"ride":220,"arrive":3911,"changes":1},
            {"leave":500,"ride":500,"arrive":600,"changes":0},
            {"leave":300,"arrive":350,"changes":0}
        ]});
        assert_eq!(ask(json!({"pick":p}))["index"], 1);
        p["ways"][1]["arrive"] = json!(3901);
        assert_eq!(ask(json!({"pick":p}))["index"], 0);
    }

    #[test]
    fn start_is_inclusive_and_earlier_pages_stop_at_the_previous_day() {
        let mut p = json!({"now":0,"night":{"start":100,"end":500,"page":2,"walk":0},"ways":[
            {"leave":90,"ride":100,"arrive":400,"changes":0}
        ]});
        assert_eq!(ask(json!({"pick":p}))["index"], 0);
        p["ways"][0]["ride"] = json!(99);
        assert_eq!(ask(json!({"pick":p})), json!({"earlier":false}));
        p["ways"][0]["ride"] = json!(500);
        assert_eq!(ask(json!({"pick":p})), json!({"earlier":true}));
    }

    #[test]
    fn the_first_ride_must_leave_before_four() {
        let result = ask(json!({"pick":{"now":100,"night":{"start":0,"end":400,"page":0,"walk":0},"ways":[
            {"leave":200,"ride":250,"arrive":350,"changes":0},
            {"leave":390,"ride":400,"arrive":450,"changes":0}
        ]}}));
        assert_eq!(result["index"], 0);
    }

    #[test]
    fn only_a_sensible_last_ride_unless_home_is_walkable() {
        let mut p = json!({"now":100,"night":{"start":0,"end":600,"page":0,"walk":300},"ways":[
            {"leave":200,"ride":250,"arrive":350,"changes":0},
            {"leave":200,"ride":240,"arrive":300,"changes":1},
            {"leave":270,"ride":330,"arrive":4200,"changes":0},
            {"leave":100,"arrive":401,"changes":0}
        ]});
        let result = ask(json!({"pick":p}));
        assert_eq!(result["index"], 0);
        assert_eq!(result["minutes"], 2);
        p["now"] = json!(250);
        assert_eq!(ask(json!({"pick":p}))["gone"], true);
        p["night"]["walk"] = json!(301);
        assert_eq!(ask(json!({"pick":p})), json!({"earlier":false}));
        p["ways"] = json!([]);
        assert_eq!(ask(json!({"pick":p}))["earlier"], true);
        p["night"]["page"] = json!(3);
        assert_eq!(ask(json!({"pick":p}))["earlier"], false);
    }

    #[test]
    fn walks_move_with_the_clock_and_unreachable_rides_drop_out() {
        let ways = json!([
            {"leave":69,"ride":150,"arrive":175,"changes":0},
            {"leave":70,"ride":155,"arrive":180,"changes":0},
            {"leave":100,"ride":160,"arrive":180,"changes":0},
            {"leave":10,"arrive":100,"changes":0}
        ]);
        assert_eq!(ask(json!({"pick":{"now":100,"ways":ways}}))["index"], 2);
        let pick = ask(json!({"pick":{"now":131,"ways":ways}}));
        assert_eq!(pick["index"], 3);
        assert_eq!(pick["arrive"], 221);
        assert_eq!(minutes(241, 121), Some(1));
        assert_eq!(minutes(3720, 120), None);
    }

    #[test]
    fn page_uses_swiss_hours_distance_and_saved_destinations() {
        let mut p = json!({"now":10000,"hour":8,"riding":false,"all":false,"places":[
            {"role":"home","group":0,"metres":500},
            {"role":"work","group":1},
            {"role":"recent","group":2,"score":3,"hour":7},
            {"role":"recent","group":3,"score":5,"hour":13},
            {"role":"recent","group":4,"score":2,"hour":8},
            {"role":"recent","group":4,"score":1,"hour":8}
        ],"trips":[
            {"leave":9800,"arrive":9900,"group":0},
            {"leave":10500,"arrive":11000,"group":2},
            {"leave":25000,"arrive":26000,"group":1},
            {"leave":35000,"arrive":36000,"group":1,"pinned":0},
            {"leave":100,"arrive":2800,"group":3}
        ]});
        let am = ask(json!({"page":p}));
        assert_eq!(am["targets"], json!([1, 0, 4, 3]));
        assert_eq!(am["above"][0]["index"], 3);
        assert_eq!(am["above"][0]["refresh"], 3600);
        assert_eq!(am["above"][1]["index"], 1);
        assert_eq!(am["above"][1]["refresh"], 90);
        assert_eq!(am["below"][0]["index"], 2);
        assert_eq!(am["below"][0]["refresh"], 600);
        assert_eq!(am["more"], 1);
        assert!(am["evening"].is_null());
        p["hour"] = json!(2);
        p["all"] = json!(true);
        let night = ask(json!({"page":p}));
        assert_eq!(night["targets"][0], 0);
        assert_eq!(night["evening"], -1);
        assert_eq!(night["below"][1]["arrived"], true);
        assert_eq!(night["below"][1]["refresh"], 0);
        p["riding"] = json!(true);
        assert!(ask(json!({"page":p}))["evening"].is_null());
        p["riding"] = json!(false);
        p["places"][0]["metres"] = json!(249);
        let home = ask(json!({"page":p}));
        assert!(home["evening"].is_null());
        assert_eq!(home["targets"], json!([1, 3, 4]));
    }
}
