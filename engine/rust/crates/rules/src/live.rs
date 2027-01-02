//! Live journey refresh. All timestamps are seconds. The host retains the trip
//! objects, while Rust selects legs and decides when earlier answers are stale.
mod news;
pub(crate) mod vehicle;
use serde::{Deserialize, Serialize};
pub const POLL_S: u32 = 30;
pub const STILL_S: u32 = 6 * 3600;
pub(crate) const WINDOW: f64 = 1800.;

pub fn active(now: f64, start: f64, end: f64) -> bool {
    now > start - WINDOW && now < end + WINDOW
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Question {
    Poll(Poll),
    News(news::News),
    Advance(vehicle::Advance),
    Riding(vehicle::Riding),
    Vehicle(vehicle::Vehicle),
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Default, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct Poll {
    pub(crate) now: f64,
    pub(crate) start: f64,
    pub(crate) end: f64,
    #[serde(default)]
    pub(crate) legs: Vec<Leg>,
    #[serde(default)]
    pub(crate) early: bool,
    // (the followed one is asked for by `follow`, which knows this of it)
    #[serde(skip)]
    pub(crate) followed: bool,
    #[serde(default)]
    pub(crate) offline: bool,
    #[serde(default)]
    pub(crate) asking: bool,
    #[serde(skip)]
    pub(crate) arrived: bool,
    #[serde(skip)]
    pub(crate) timetable_only: bool,
    #[serde(default)]
    pub(crate) failed: bool,
    #[serde(default)]
    pub(crate) low_power: bool,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub(crate) struct Leg {
    pub(crate) end: f64,
    pub(crate) at: Option<f64>,
    pub(crate) ride_end: Option<f64>,
    #[serde(default)]
    pub(crate) live: bool,
    #[serde(default)]
    pub(crate) planned_live: bool,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Copy, Debug, Default, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub(crate) enum Notice {
    #[default]
    None,
    Offline,
    Stale,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct Schedule {
    pub(crate) active: bool,
    pub(crate) due: Vec<usize>,
    pub(crate) notice: Notice,
    pub(crate) delay_s: f64,
}

impl Poll {
    pub(crate) fn schedule(self) -> Schedule {
        let now = self.now;
        let active = active(now, self.start, self.end);
        let refresh = active || self.early && now < self.start || self.followed && now >= self.end;
        let mut due = Vec::new();
        let mut latest = None::<f64>;
        let mut planned = false;
        for (i, leg) in self.legs.iter().enumerate() {
            // A past scheduled arrival is not evidence of arrival after an offline gap.
            let known = leg.at.map_or(f64::NEG_INFINITY, |t| t.min(now));
            if refresh && leg.end > known - 120. && now - leg.end < STILL_S as f64 {
                due.push(i);
            }
            let end = leg.ride_end.unwrap_or(leg.end);
            if let Some(at) = leg.at.filter(|_| leg.live && end > known) {
                latest = Some(latest.map_or(at, |t| t.max(at)));
            }
            planned |= leg.planned_live && end > now;
        }
        let notice = if !active || self.arrived || (self.asking && !self.offline) {
            Notice::None
        } else if self.offline {
            if self.timetable_only || planned || latest.is_some() {
                Notice::Offline
            } else {
                Notice::None
            }
        } else if self.timetable_only || latest.is_some_and(|at| now - at >= 75.) {
            Notice::Stale
        } else {
            Notice::None
        };
        let interval = POLL_S as f64;
        let delay_s =
            if self.early || self.followed { (self.start - WINDOW - now).clamp(interval, 300.) } else { interval };
        let delay_s = if self.failed { delay_s.max(2. * interval) } else { delay_s };
        Schedule { active, due, notice, delay_s: if self.low_power { 2. * delay_s } else { delay_s } }
    }
}
pub fn answer(question: Question) -> serde_json::Value {
    match question {
        Question::Poll(q) => crate::json(q.schedule()),
        Question::News(q) => crate::json(q.answer()),
        Question::Advance(q) => crate::json(q.answer()),
        Question::Riding(q) => crate::json(q.leg()),
        Question::Vehicle(q) => crate::json(q.place()),
    }
}

#[cfg(feature = "bindings")]
pub fn schema() -> serde_json::Value {
    use schemars::schema_for;
    serde_json::json!({"intent":schema_for!(Question),"actions":{
        "poll":schema_for!(Schedule), "news":schema_for!(news::Changes),
        "advance":schema_for!(Option<vehicle::Moved>), "riding":schema_for!(usize),
        "vehicle":schema_for!(Option<vehicle::Whereabouts>)
    }})
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::{json, Value};
    fn run(input: Value) -> Schedule {
        serde_json::from_value::<Poll>(input).unwrap().schedule()
    }

    #[test]
    fn early_reminders_back_off_and_wake_for_the_live_window() {
        for (start, wait) in [(10_000, 300.), (2000, 200.), (1801, 30.), (0, 30.)] {
            let reply = run(json!({"now":0,"start":start,"end":12000,"early":true,"legs":[{"end":12000}]}));
            assert_eq!(reply.delay_s, wait);
            assert_eq!(reply.due, [0]);
        }
        assert_eq!(run(json!({"now":0,"start":0,"end":200,"failed":true,"lowPower":true})).delay_s, 120.);
    }
    #[test]
    fn offline_gap_does_not_end_a_ride_but_there_is_a_six_hour_limit() {
        let input = json!({"now":30000,"start":0,"end":10000,
        "legs":[{"end":8400},{"end":8401},{"end":9200,"at":9320},{"end":9300,"at":9419}]});
        let reply = Poll { followed: true, ..serde_json::from_value(input).unwrap() }.schedule();
        assert!(!reply.active);
        assert_eq!(reply.due, [1, 3]);
        assert!(!active(-1800., 0., 100.));
        assert!(!active(1900., 0., 100.));
    }
    #[test]
    fn last_relevant_live_report_controls_the_notice() {
        let mut input = json!({"now":100,"start":1,"end":200,"legs":[{"end":50,"rideEnd":200,"at":25,"live":true},{"end":30,"at":80,"live":true}]});
        assert_eq!(run(input.clone()).notice, Notice::Stale);
        input["now"] = json!(99);
        assert_eq!(run(input.clone()).notice, Notice::None);
        let poll = |offline: bool, arrived: bool| {
            let known = serde_json::from_value::<Poll>(input.clone()).unwrap();
            Poll { asking: true, timetable_only: true, offline, arrived, ..known }.schedule().notice
        };
        assert_eq!(poll(false, false), Notice::None);
        assert_eq!(poll(true, false), Notice::Offline);
        assert_eq!(poll(true, true), Notice::None);
        assert_eq!(
            run(json!({"now":1,"start":0,"end":10,"legs":[{"end":10,"plannedLive":true}],"offline":true})).notice,
            Notice::Offline
        );
    }
}
