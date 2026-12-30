//! Shared journey row and detail state. Hosts keep names and formatting.
//! No user location is required for a timetable estimate.
mod news;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Question {
    Summary(Summary),
    News(news::Poll),
    /// Boarding evidence in journey order, once per ride, after grouping through trains.
    Access(Vec<Boarding>),
    Departure {
        /// Seconds until the first action, including an initial walk.
        seconds: f64,
        #[serde(default)]
        aboard: bool,
        #[serde(default)]
        cancelled: bool,
        /// A missed change or a skipped stop. Suppress instructions to set out.
        #[serde(default)]
        blocked: bool,
        /// A departure cannot be estimated when the first walk has no directions.
        #[serde(default)]
        unavailable: bool,
    },
    Progress {
        /// Unix seconds. Ride and stop times use the same clock.
        now: f64,
        rides: Vec<Ride>,
    },
}

/// Civil dates are local day numbers, not elapsed 24-hour periods. Hosts know
/// the timetable zone and supply all three using the same calendar and epoch.
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Summary {
    today: i32,
    start_day: i32,
    end_day: i32,
    #[serde(default)]
    sectors: String,
    #[serde(default)]
    changes: Vec<Change>,
    #[serde(default)]
    missed: bool,
    #[serde(default)]
    long_walk: bool,
    #[serde(default)]
    changed_walk: bool,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Change {
    arr: Option<i64>,
    dep: Option<i64>,
    #[serde(default)]
    stay_s: u32,
}

use kante_ways::identity::sectors;

fn summary(query: Summary) -> Value {
    // A gap is all the time to change trains, including the walk but
    // excluding time the passenger asked to spend at a via. Do not claim
    // a lower bound when even one connection has no reliable times.
    let gap = query
        .changes
        .iter()
        .try_fold(u32::MAX, |shortest, change| {
            let room = change.dep?.checked_sub(change.arr?)?.checked_sub(i64::from(change.stay_s))?;
            Some(shortest.min(u32::try_from(room).ok()?))
        })
        .filter(|&s| !query.missed && !query.changes.is_empty() && s > 0);
    let mut warnings = Vec::new();
    if query.long_walk {
        warnings.push("longWalk");
    }
    if query.changed_walk {
        warnings.push("platform");
    }
    json!({
        "nights": query.end_day.saturating_sub(query.start_day).max(0),
        "showDay": query.start_day != query.today,
        "sectors": sectors(&query.sectors),
        "gapS": gap,
        "minimum": gap.is_some() && query.changes.len() > 1,
        "warnings": warnings,
    })
}

#[derive(Default, Deserialize)]
#[serde(default)]
pub struct Boarding {
    /// QuayAccess number from engine.proto. New or missing values are unverified.
    access: Option<i32>,
    aboard: bool,
    cancelled: bool,
    skipped: bool,
}

/// In increasing order of urgency. "Confirmed" applies only to boarding,
/// never to getting to the platform, leaving the train or the entire journey.
#[derive(Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Serialize)]
#[serde(rename_all = "camelCase")]
enum Access {
    Confirmed,
    Unknown,
    Staff,
    Booking,
    Inaccessible,
}

#[derive(Serialize)]
struct Notice {
    ride: usize,
    kind: Access,
}

fn boarding_notice(rides: &[Boarding]) -> Option<Notice> {
    let mut selected: Option<Notice> = None;
    for (ride, r) in rides.iter().enumerate() {
        if r.aboard || r.cancelled || r.skipped {
            continue;
        }
        let kind = match r.access {
            Some(1) => Access::Confirmed,
            Some(2) => Access::Staff,
            Some(3) => Access::Booking,
            Some(4) => Access::Inaccessible,
            _ => Access::Unknown,
        };
        // Keep the first occurrence of equally urgent advice.
        if selected.as_ref().is_none_or(|s| kind > s.kind) {
            selected = Some(Notice { ride, kind });
        }
    }
    selected
}

#[derive(Deserialize)]
pub struct Ride {
    dep: Option<f64>,
    arr: Option<f64>,
    /// Arrival times after boarding, including the destination. Each skipped
    /// or untimed stop keeps its place as null for indexing the host list.
    stops: Vec<Option<f64>>,
}

#[derive(Debug, PartialEq, Serialize)]
struct Progress {
    ride: usize,
    ahead: usize,
    next: Option<usize>,
}

impl Question {
    pub fn answer(self) -> Value {
        match self {
            Self::Summary(query) => summary(query),
            Self::News(poll) => poll.answer(),
            Self::Access(rides) => super::json(boarding_notice(&rides)),
            Self::Departure { seconds, aboard, cancelled, blocked, unavailable } => {
                let (kind, duration) = if cancelled {
                    ("cancelled", 0)
                } else if aboard {
                    ("aboard", 0)
                } else if unavailable {
                    ("clock", 0)
                } else if seconds < -45. {
                    ("left", (-seconds).round() as i32)
                } else if blocked || seconds >= 3600. {
                    ("clock", 0)
                } else if seconds < 60. {
                    ("now", 0)
                } else {
                    // Never round up the time available to get to the stop.
                    ("soon", seconds as i32 / 60 * 60)
                };
                json!({"kind":kind, "seconds":duration, "gone":cancelled || (!aboard && seconds < -45.)})
            }
            Self::Progress { now, rides } => super::json(progress(now, &rides)),
        }
    }
}

fn progress(now: f64, rides: &[Ride]) -> Option<Progress> {
    // At the instant of arrival the first ride is over. At a through stop
    // the host has already combined the legs into one ride.
    let ride = rides.iter().position(|r| r.dep.zip(r.arr).is_some_and(|(dep, arr)| dep <= now && now < arr))?;
    let mut ahead = 0;
    let mut next = None;
    for (i, at) in rides[ride].stops.iter().enumerate() {
        if at.is_some_and(|at| at > now) {
            next.get_or_insert(i);
            ahead += 1;
        }
    }
    Some(Progress { ride, ahead, next })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn ask(question: Value) -> Value {
        let text = crate::answer(&json!({"journey":question}).to_string());
        let reply: Value = serde_json::from_str(&text).unwrap();
        assert!(reply.get("wrong").is_none(), "{reply}");
        reply["is"].clone()
    }

    #[test]
    fn summary_uses_calendar_days_and_excludes_requested_stopovers() {
        let q = json!({"today": 15, "startDay": 16, "endDay": 17,
            "changes":[{"arr":100,"dep":600},{"arr":1100,"dep":5000,"stayS":3600}],
            "longWalk":true,"changedWalk":true});
        assert_eq!(
            ask(json!({"summary":q})),
            json!({"sectors":"","nights":1,"showDay":true,"gapS":300,
            "minimum":true,"warnings":["longWalk","platform"]})
        );
        let mut q = json!({"today":1,"startDay":1,"endDay":1});
        assert_eq!(
            ask(json!({"summary":q})),
            json!({"sectors":"","nights":0,"showDay":false,"gapS":null,
            "minimum":false,"warnings":[]})
        );
        for change in
            [json!({"arr":60}), json!({"dep":110}), json!({"arr":40,"dep":40}), json!({"arr":60,"dep":100,"stayS":50})]
        {
            q["changes"] = json!([change, {"arr":120,"dep":600}]);
            assert_eq!(ask(json!({"summary":q}))["gapS"], Value::Null);
        }
        for (raw, label) in [("D-F", "D–F"), ("ABC", "A–C"), ("C", "C"), ("1/2", "1/2"), ("C–D", "C–D")] {
            q["sectors"] = json!(raw);
            assert_eq!(ask(json!({"summary":q}))["sectors"], label);
        }
        q["changes"] = json!([{"arr":60,"dep":134}]);
        assert_eq!(ask(json!({"summary":q}))["gapS"], 74);
        assert_eq!(ask(json!({"summary":q}))["minimum"], false);
        q["missed"] = json!(true);
        assert_eq!(ask(json!({"summary":q}))["gapS"], Value::Null);
    }

    #[test]
    fn boarding_needs_explicit_confirmation_and_warns_about_the_most_urgent_stop() {
        for (code, kind) in
            [(0, "unknown"), (1, "confirmed"), (2, "staff"), (3, "booking"), (4, "inaccessible"), (5, "unknown")]
        {
            assert_eq!(ask(json!({"access":[{"access":code}]})), json!({"ride":0,"kind":kind}));
        }
        assert_eq!(ask(json!({"access":[{"access":1},{},{}]})), json!({"ride":1,"kind":"unknown"}));
        assert_eq!(
            ask(json!({"access":[{},{"access":2},{"access":3},{"access":4}]})),
            json!({"ride":3,"kind":"inaccessible"})
        );
        assert_eq!(
            ask(
                json!({"access":[{"access":4,"aboard":true},{"access":4,"cancelled":true},{"access":4,"skipped":true}]})
            ),
            Value::Null
        );
    }

    #[test]
    fn signed_seconds_keep_the_grace_period_and_floor_the_countdown() {
        for (s, kind, duration) in [
            (-90.6, "left", 91),
            (-45.1, "left", 45),
            (-45., "now", 0),
            (59.99, "now", 0),
            (60., "soon", 60),
            (119.99, "soon", 60),
            (3599., "soon", 3540),
            (3600., "clock", 0),
        ] {
            assert_eq!(
                ask(json!({"departure":{"seconds":s}})),
                json!({"kind":kind, "seconds":duration, "gone":s < -45.})
            );
        }
    }

    #[test]
    fn no_departure_advice_for_a_trip_that_cannot_be_made() {
        for (flags, kind) in [
            (json!({"seconds":20,"blocked":true}), "clock"),
            (json!({"seconds":-60,"blocked":true}), "left"),
            (json!({"seconds":-60,"unavailable":true}), "clock"),
            (json!({"seconds":-60,"aboard":true}), "aboard"),
            (json!({"seconds":-60,"cancelled":true}), "cancelled"),
        ] {
            assert_eq!(ask(json!({"departure":flags}))["kind"], kind);
        }
    }

    #[test]
    fn progress_uses_live_stop_indices_and_excludes_transfers() {
        let rides = json!([
            {"dep":10,"arr":40,"stops":[null,20,40]},
            {"dep":50,"arr":80,"stops":[80]}
        ]);
        let at = |now| ask(json!({"progress":{"now":now,"rides":rides}}));
        assert_eq!(at(9), Value::Null);
        assert_eq!(at(10), json!({"ride":0,"ahead":2,"next":1}));
        assert_eq!(at(20), json!({"ride":0,"ahead":1,"next":2}));
        assert_eq!(at(40), Value::Null);
        assert_eq!(at(50), json!({"ride":1,"ahead":1,"next":0}));
        assert_eq!(at(80), Value::Null);
        assert_eq!(ask(json!({"progress":{"now":10,"rides":[{"dep":1,"stops":[]}]}})), Value::Null);
    }
}
