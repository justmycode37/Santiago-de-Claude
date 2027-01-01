//! Decisions for Now. Times are Unix seconds. The app supplies Swiss calendar boundaries.
use crate::geo::{dist_km, Place};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Question {
    Hours {
        hour: Option<u8>,
    },
    Page {
        now: i64,
        #[serde(flatten)]
        targets: Targets,
        trips: Vec<Trip>,
        all: bool,
        riding: bool,
    },
    Targets(Targets),
    Same {
        a: End,
        b: End,
    },
    Order {
        old: Vec<String>,
        cards: Vec<Visible>,
    },
    Options(Options),
    Pick {
        now: i64,
        ways: Vec<Way>,
        night: Option<Night>,
    },
}

#[derive(Deserialize)]
pub struct Way {
    pub leave: i64,
    pub arrive: i64,
    pub ride: Option<i64>,
    pub changes: u32,
}

#[derive(Deserialize)]
pub struct Night {
    start: i64,
    end: i64,
    page: u8,
    // Only the automatic way home is hidden when a direct walk is short enough.
    walk: Option<i64>,
}

// The order refers to the host's unchanged snapshot. No labels or search text
// are needed. A pinned route can keep a history source under a different name.
#[derive(Deserialize)]
pub struct Targets {
    hour: u8,
    here: Option<Place>,
    places: Vec<Target>,
    #[serde(default)]
    pins: Vec<Pin>,
    #[serde(default)]
    journeys: Vec<End>,
}

#[derive(Deserialize)]
#[serde(untagged)]
pub enum End {
    Point { at: Place, id: Option<String> },
    // Older page callers supplied a local equivalence class and distance.
    Group { group: usize, metres: Option<f64> },
}

impl End {
    fn same(&self, other: &Self) -> bool {
        match (self, other) {
            (Self::Point { at: a, id }, Self::Point { at: b, id: other }) => {
                id.as_ref().is_some_and(|s| !s.is_empty() && Some(s) == other.as_ref()) || dist_km(*a, *b) < 0.150
            }
            (Self::Group { group: a, .. }, Self::Group { group: b, .. }) => a == b,
            _ => false,
        }
    }

    fn distance(&self, here: Option<Place>) -> Option<f64> {
        match self {
            Self::Point { at, .. } => here.map(|h| dist_km(h, *at) * 1000.),
            Self::Group { metres, .. } => *metres,
        }
    }
}

#[derive(Clone, Copy, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
enum Role {
    Home,
    Work,
    Recent,
}

#[derive(Deserialize)]
#[serde(tag = "kind", rename_all = "camelCase")]
enum Pin {
    Home,
    Work,
    Route { p: End },
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Target {
    role: Role,
    #[serde(flatten)]
    to: End,
    from: Option<End>,
    score: Option<f64>,
    hour: Option<u8>,
    t: Option<f64>,
    // Android stores pins by card key, including separate keys for the way back.
    pinned: Option<usize>,
    back_pin: Option<usize>,
}

#[derive(Deserialize)]
pub struct Trip {
    leave: i64,
    arrive: i64,
    #[serde(flatten)]
    to: End,
    pinned: Option<usize>,
}

#[derive(Clone, Copy, Serialize)]
struct Card<'a> {
    #[serde(skip)]
    to: &'a End,
    #[serde(skip)]
    role: Role,
    index: Option<usize>,
    back: bool,
    pin: Option<usize>,
    pinned: bool,
}

impl Targets {
    fn cards(&self) -> Vec<Card<'_>> {
        let first = if (3..12).contains(&self.hour) { Role::Work } else { Role::Home };
        let here = |p: &End| p.distance(self.here).is_some_and(|d| d < 250.);
        let own = |p: &End| self.places.iter().any(|s| s.role != Role::Recent && s.to.same(p));
        let rank = |p: &Target| {
            let gap = self.hour.abs_diff(p.hour.unwrap_or(self.hour)) % 24;
            match p.role {
                r if r == first => 0,
                Role::Home | Role::Work => 1,
                Role::Recent if gap.min(24 - gap) <= 2 => 2,
                Role::Recent => 3,
            }
        };
        let mut ranked: Vec<_> = self.places.iter().enumerate().collect();
        ranked.sort_by(|(_, a), (_, b)| {
            rank(a)
                .cmp(&rank(b))
                .then_with(|| b.score.unwrap_or_default().total_cmp(&a.score.unwrap_or_default()))
                .then_with(|| b.t.unwrap_or_default().total_cmp(&a.t.unwrap_or_default()))
        });

        let mut usual: Vec<Card> = Vec::new();
        let mut pinned = Vec::new();
        for (i, p) in ranked {
            let back = p.role == Role::Recent && here(&p.to);
            let Some(to) = (if back { p.from.as_ref() } else { Some(&p.to) }) else { continue };
            if here(to) || (p.role == Role::Recent && own(to)) {
                continue;
            }
            let card = Card { to, role: p.role, index: Some(i), back, pin: None, pinned: false };
            if let Some(order) = if back { p.back_pin } else { p.pinned } {
                pinned.push((order, card));
            }
            if p.role == Role::Recent && p.score.unwrap_or_default() < 1.5 {
                continue;
            }
            if !usual.iter().any(|c| c.to.same(to)) {
                usual.push(card);
            }
        }
        for (i, pin) in self.pins.iter().enumerate() {
            let found = usual.iter().copied().find(|c| match pin {
                Pin::Home => c.role == Role::Home,
                Pin::Work => c.role == Role::Work,
                Pin::Route { p } => c.to.same(p),
            });
            // A place that became Home or Work inherits that card. Otherwise
            // the pinned name and position survive even without history.
            if let Pin::Route { p } = pin {
                if found.is_none_or(|c| c.role == Role::Recent) {
                    if !here(p) && !own(p) {
                        pinned.push((
                            i,
                            Card {
                                to: p,
                                role: Role::Recent,
                                index: found.and_then(|c| c.index),
                                back: false,
                                pin: Some(i),
                                pinned: true,
                            },
                        ));
                    }
                    continue;
                }
            }
            if let Some(card) = found {
                pinned.push((i, card));
            }
        }
        pinned.sort_by_key(|&(order, _)| order);
        let mut cards: Vec<Card> = Vec::new();
        for (_, card) in pinned {
            if !cards.iter().any(|c| c.to.same(card.to)) {
                cards.push(Card { pinned: true, ..card });
            }
        }
        for card in usual {
            if cards.len() >= 4 {
                break;
            }
            if !cards.iter().any(|c| c.to.same(card.to))
                && !(card.role == Role::Recent && self.journeys.iter().any(|p| p.same(card.to)))
            {
                cards.push(card);
            }
        }
        cards
    }
}

#[derive(Deserialize)]
pub struct Visible {
    id: String,
    pinned: bool,
}

fn order(old: Vec<String>, cards: Vec<Visible>) -> Value {
    let mut indices: Vec<_> = (0..cards.len()).collect();
    indices.sort_by_key(|&i| {
        if cards[i].pinned {
            0
        } else {
            1 + old.iter().position(|id| id == &cards[i].id).unwrap_or(old.len())
        }
    });
    json!(indices)
}

pub fn answer(question: Question) -> Value {
    match question {
        Question::Hours { hour } => json!({
            "evening": hour.and_then(evening),
            "end": format!("{DAY_END:02}:00"),
            "arriveBy": format!("{NIGHT_END:02}:00"),
        }),
        Question::Options(options) => options.read(),
        Question::Pick { now, ways, night } => pick(now, ways, night),
        Question::Page { now, targets, trips, all, riding } => page(now, targets, trips, all, riding),
        Question::Targets(targets) => json!(targets.cards()),
        Question::Same { a, b } => json!(a.same(&b)),
        Question::Order { old, cards } => order(old, cards),
    }
}

pub(super) const DAY_END: u8 = 4;
/// The last connection is looked for by who is there at this hour.
pub(super) const NIGHT_END: u8 = 5;

fn evening(hour: u8) -> Option<i8> {
    match hour {
        17..=23 => Some(0),
        0..DAY_END => Some(-1),
        _ => None,
    }
}

fn minutes(leave: i64, now: i64) -> Option<i64> {
    super::reminders::minutes(leave as f64, now as f64)
}

fn page(now: i64, mut targets: Targets, trips: Vec<Trip>, all: bool, riding: bool) -> Value {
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

    let away = !riding
        && targets
            .places
            .iter()
            .any(|p| p.role == Role::Home && p.to.distance(targets.here).is_some_and(|d| d >= 500.));
    let more = saved.len() - above.len() - below.len();
    targets.journeys.extend(trips.into_iter().filter(|t| t.arrive > now).map(|t| t.to));
    let cards = targets.cards();
    let indices: Vec<_> = cards.iter().filter_map(|c| c.index).collect();
    let back: Vec<_> = cards.iter().filter(|c| c.back).filter_map(|c| c.index).collect();
    json!({"targets":indices, "back":back, "above":above, "below":below, "more":more,
           "evening": evening(targets.hour).filter(|_| away)})
}

pub(super) enum Last {
    Is(usize),
    /// None of these. Whether there may be one before them.
    Earlier(bool),
}
/// The last sensible ride of a night: of those that leave in it, and take an hour longer than the quickest at most.
pub(super) fn last(ways: &[Way], night: std::ops::Range<i64>, page: u8) -> Last {
    let duration = |w: &Way| w.arrive.saturating_sub(w.leave);
    let quickest = ways.iter().filter(|w| w.ride.is_some()).map(duration).min().unwrap_or_default();
    ways.iter()
        .enumerate()
        .filter(|(_, w)| w.ride.is_some_and(|t| night.contains(&t)) && duration(w) <= quickest.saturating_add(3600))
        .min_by_key(|(_, w)| (std::cmp::Reverse(w.leave), w.changes))
        .map_or_else(
            || Last::Earlier(page < 3 && !ways.iter().any(|w| w.ride.is_some_and(|t| t < night.start))),
            |(i, _)| Last::Is(i),
        )
}

// Only journeys that run are supplied. Keep indices into that same list, including the direct walk.
fn pick(now: i64, ways: Vec<Way>, night: Option<Night>) -> Value {
    if let Some(night) = night {
        let duration = |w: &Way| w.arrive.saturating_sub(w.leave);
        if night.walk.is_some_and(|limit| ways.iter().any(|w| w.ride.is_none() && duration(w) <= limit)) {
            return json!({"earlier":false});
        }
        let index = match last(&ways, night.start..night.end, night.page) {
            Last::Is(index) => index,
            Last::Earlier(earlier) => return json!({"earlier":earlier}),
        };
        let w = &ways[index];
        let ride = w.ride.unwrap_or(w.leave);
        return json!({"index":index, "gone":ride <= now,
            "minutes":super::reminders::home_minutes(w.leave as f64, now as f64),
            "refresh":super::reminders::home_refresh(w.leave as f64, ride as f64, now as f64)});
    }
    let choice = next(
        now as f64,
        ways.iter().map(|w| Times { leave: w.leave as f64, arrive: w.arrive as f64, walk: w.ride.is_none() }),
    );
    match choice {
        Some(w) => {
            json!({"index":w.index,"minutes":minutes(w.leave as i64,now),"arrive":w.arrive as i64,"refresh":FRESH_S})
        }
        None => json!({"refresh":if ways.is_empty() { FRESH_S } else { REST_S }}),
    }
}

pub(super) const FRESH_S: i64 = 90;
pub(super) const REST_S: i64 = 20;
pub(super) const MOVED_M: f64 = 200.;

#[derive(Deserialize)]
struct Times {
    leave: f64,
    arrive: f64,
    walk: bool,
}

#[derive(Serialize)]
struct Choice {
    index: usize,
    leave: f64,
    arrive: f64,
}

// Preserve fractional clock samples. Just after the grace period a missed
// ride must disappear, even when the host redraws before the next second.
fn next(now: f64, ways: impl Iterator<Item = Times>) -> Option<Choice> {
    ways.enumerate()
        .map(|(index, w)| {
            let shift = if w.walk { (now - w.leave).max(0.) } else { 0. };
            Choice { index, leave: w.leave + shift, arrive: w.arrive + shift }
        })
        .filter(|w| w.leave >= now - 30.)
        .min_by(|a, b| a.arrive.total_cmp(&b.arrive).then_with(|| b.leave.total_cmp(&a.leave)))
}

#[derive(Deserialize)]
pub struct Options {
    now: f64,
    ways: Vec<Times>,
    asked: Option<f64>,
    tried: Option<f64>,
    moved: Option<f64>,
    shown: Option<Context>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
enum Location {
    Looking,
    Missing,
    Rough,
    Exact,
}

#[derive(Deserialize)]
struct Context {
    place: Location,
    known: bool,
    precise: bool,
    // Distance from the last answer's origin to the centre of a rough fix and its radius.
    offset: Option<f64>,
    within: Option<f64>,
    online: bool,
    failed: bool,
}

impl Options {
    fn read(self) -> Value {
        let empty = self.ways.is_empty();
        let choice = next(self.now, self.ways.into_iter());
        let rest = self.tried.map(|t| (self.now - t).abs()).unwrap_or(f64::INFINITY);
        let moved = self.moved.unwrap_or_default();
        let age = self.asked.map(|t| self.now - t);
        let due = (moved > MOVED_M && rest >= 15.)
            || (rest >= REST_S as f64
                && age.is_none_or(|s| s.abs() >= FRESH_S as f64 || (!empty && choice.is_none() && s >= 5.)));
        let Some(c) = self.shown else { return json!({"choice":choice,"due":due}) };
        let unknown = match c.place {
            Location::Rough => "rough",
            Location::Missing => "notFound",
            _ => "finding",
        };
        let rough = matches!(c.place, Location::Rough);
        let outside = rough && !c.offset.zip(c.within).is_some_and(|(d, r)| d <= r);
        let says = if !c.known && (!c.precise || outside) {
            unknown
        } else if let (Some(age), Some(choice)) = (age, choice.filter(|_| moved < 1000.)) {
            let why = if !c.online {
                Some("offline")
            } else if c.failed {
                Some("failed")
            } else if !c.known || age.abs() > 180. {
                Some("old")
            } else {
                None
            };
            return json!({"says":"option","choice":choice,"why":why,"dim":moved > MOVED_M || (!c.known && rough)});
        } else if !c.online {
            "offline"
        } else if !c.known {
            unknown
        } else if c.failed {
            "failed"
        } else if self.asked.is_some() && empty && moved <= MOVED_M {
            "noWay"
        } else {
            "searching"
        };
        json!({"says":says})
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
        assert_eq!(result["minutes"], 1); // whole minutes to the displayed departure minute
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

    #[test]
    fn ranking_across_midnight_uses_frequency_then_recency_and_keeps_source_indices() {
        let cards = ask(json!({"targets":{"hour":1,"places":[
            {"role":"recent","at":[46.0,7],"score":8,"hour":22},
            {"role":"recent","at":[46.1,7],"score":2,"hour":23,"t":10},
            {"role":"recent","at":[46.2,7],"score":2,"hour":2,"t":12},
            {"role":"recent","at":[46.3,7],"score":1.49,"hour":1},
            {"role":"recent","at":[46.4,7],"score":1.5,"hour":1},
            {"role":"recent","at":[46.5,7],"score":3,"hour":12}
        ]}}));
        let indices: Vec<_> = cards.as_array().unwrap().iter().map(|c| &c["index"]).collect();
        assert_eq!(json!(indices), json!([2, 1, 4, 0]));
    }

    #[test]
    fn pins_keep_history_sources_and_follow_new_home_even_with_a_trip_there() {
        let mut q = json!({"hour":9,"places":[
            {"role":"home","at":[47,8],"id":"home"},
            {"role":"work","at":[47.1,8]},
            {"role":"recent","at":[47.2,8],"score":2},
            {"role":"recent","at":[47.3,8],"score":3}
        ],"pins":[
            {"kind":"route","p":{"at":[47.201,8]}},
            {"kind":"route","p":{"at":[48,8],"id":"home"}},
            {"kind":"home"},
            {"kind":"route","p":{"at":[47.4,8]}}
        ],"journeys":[{"at":[47.2,8]},{"at":[47.3,8]},{"at":[47,8]}]});
        assert_eq!(
            ask(json!({"targets":q})),
            json!([
                {"index":2,"pin":0,"back":false,"pinned":true},
                {"index":0,"pin":null,"back":false,"pinned":true},
                {"index":null,"pin":3,"back":false,"pinned":true},
                {"index":1,"pin":null,"back":false,"pinned":false}
            ])
        );
        q["here"] = json!([47, 8]);
        assert_eq!(ask(json!({"targets":q})).as_array().unwrap().len(), 3);
        q["pins"] = json!([]);
        let unpinned = ask(json!({"targets":q}));
        assert_eq!(unpinned.as_array().unwrap().len(), 1);
        assert_eq!(unpinned[0]["index"], 1);
    }

    #[test]
    fn return_pins_only_apply_to_the_matching_direction_and_the_origin_must_be_away() {
        let mut q = json!({"hour":10,"now":0,"all":false,"riding":false,"here":[47,8],"places":[
            {"role":"home","at":[47.1,8]},
            {"role":"recent","at":[47,8],"from":{"at":[47.2,8]},"score":1,"backPin":0},
            {"role":"recent","at":[47,8],"from":{"at":[47.001,8]},"score":9},
            {"role":"recent","at":[47,8],"from":{"at":[47.101,8]},"score":9}
        ],"trips":[{"leave":2,"arrive":3,"at":[47.2,8]}]});
        let page = ask(json!({"page":q}));
        assert_eq!(page["targets"], json!([1, 0]));
        assert_eq!(page["back"], json!([1]));
        q["here"] = json!([47.2, 8]);
        assert_eq!(ask(json!({"page":q}))["targets"], json!([0, 2]));
    }

    #[test]
    fn visible_order_keeps_pins_first_then_survivors_then_newcomers() {
        assert_eq!(
            ask(json!({"order":{"old":["work","gone","home"],"cards":[
                {"id":"new","pinned":false},{"id":"home","pinned":false},
                {"id":"pin","pinned":true},{"id":"work","pinned":false}
            ]}})),
            json!([2, 3, 1, 0])
        );
        let pins: Vec<_> = (0..6).map(|i| json!({"kind":"route","p":{"at":[47,i]}})).collect();
        let cards = ask(json!({"targets":{"hour":8,"places":[],"pins":pins}}));
        assert_eq!(cards.as_array().unwrap().len(), 6);
    }

    #[test]
    fn fractional_clock_drops_the_ride_and_moves_the_walk_without_changing_its_duration() {
        let mut q = json!({"now":130,"ways":[
            {"leave":100,"arrive":190,"walk":false},
            {"leave":90,"arrive":180,"walk":true}
        ]});
        assert_eq!(ask(json!({"options":q}))["choice"]["index"], 0);
        q["now"] = json!(130.25);
        assert_eq!(ask(json!({"options":q}))["choice"], json!({"index":1,"leave":130.25,"arrive":220.25}));
    }

    #[test]
    fn refresh_respects_the_clock_movement_and_empty_answers() {
        let mut q = json!({"now":100,"ways":[],"asked":50,"tried":85,"moved":201});
        assert_eq!(ask(json!({"options":q}))["due"], true);
        q["moved"] = json!(200);
        assert_eq!(ask(json!({"options":q}))["due"], false);
        q["tried"] = json!(80);
        assert_eq!(ask(json!({"options":q}))["due"], false);
        q["ways"] = json!([{"leave":69,"arrive":200,"walk":false}]);
        assert_eq!(ask(json!({"options":q}))["due"], true);
        q["asked"] = json!(96);
        assert_eq!(ask(json!({"options":q}))["due"], false);
        q["asked"] = json!(190);
        assert_eq!(ask(json!({"options":q}))["due"], true);
    }

    #[test]
    fn an_imprecise_location_cannot_reveal_a_cached_answer_and_offline_precedes_failure() {
        let mut q = json!({"now":100,"asked":0,"ways":[{"leave":110,"arrive":210,"walk":false}],
            "shown":{"place":"rough","precise":false,"known":false,"offset":800,"within":800,"online":false,"failed":true}});
        assert_eq!(ask(json!({"options":q})), json!({"says":"rough"}));
        q["shown"]["precise"] = json!(true);
        let shown = ask(json!({"options":q}));
        assert_eq!(shown["why"], "offline");
        assert_eq!(shown["dim"], true);
        q["shown"]["offset"] = json!(801);
        assert_eq!(ask(json!({"options":q})), json!({"says":"rough"}));
        q["shown"]["known"] = json!(true);
        q["moved"] = json!(1000);
        assert_eq!(ask(json!({"options":q})), json!({"says":"offline"}));
        q["shown"]["online"] = json!(true);
        assert_eq!(ask(json!({"options":q})), json!({"says":"failed"}));
    }
}
