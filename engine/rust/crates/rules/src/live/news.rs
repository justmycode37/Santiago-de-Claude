//! Spoken changes on the selected or followed journey. Each UI owns one snapshot per
//! journey. Only the inputs cross the bridge, never localized text or station names.
use kante_ways::identity::{platform_changed, platform_key};
use serde::{Deserialize, Serialize};
#[cfg(test)]
use serde_json::{json, Value};

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct News {
    /// Milliseconds on the same clock as dep and arr.
    now: f64,
    state: Option<Vec<Memory>>,
    rides: Vec<Ride>,
    /// An existing notification already describes cancelled or skipped stops.
    #[serde(default)]
    off_said: bool,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Default, Deserialize)]
#[serde(default, rename_all = "camelCase")]
struct Ride {
    dep: Option<f64>,
    arr: Option<f64>,
    late: i32,
    platform: Option<String>,
    cancelled: bool,
    aboard: bool,
    skip_from: bool,
    skip_to: bool,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize, Serialize, Copy, Clone, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
enum Stop {
    From,
    To,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize, Serialize)]
struct Memory {
    late: i32,
    platform: Option<String>,
    cancelled: bool,
    skip: Option<Stop>,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
enum Kind {
    Cancelled,
    From,
    To,
    Platform,
    Timing,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize)]
struct Change {
    ride: usize,
    kind: Kind,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize)]
pub struct Changes {
    state: Vec<Memory>,
    news: Vec<Change>,
}

impl News {
    pub(super) fn answer(self) -> Changes {
        // A changed itinerary has no meaningful previous baseline.
        let mut previous = self.state.filter(|s| s.len() == self.rides.len()).unwrap_or_default().into_iter();
        let mut state = Vec::with_capacity(self.rides.len());
        let mut news = vec![];
        for (ride, r) in self.rides.into_iter().enumerate() {
            let skip = if r.skip_from && !r.aboard { Some(Stop::From) } else { r.skip_to.then_some(Stop::To) };
            let platform = r.platform.filter(|p| !platform_key(p).is_empty());
            let mut current = Memory { late: r.late, platform, cancelled: r.cancelled, skip };
            if let Some(last) = previous.next() {
                // Even after departure, the traveller still needs to hear about
                // their alighting stop being removed while en route.
                let alighting = skip == Some(Stop::To) && last.skip != skip && r.arr.is_some_and(|a| a > self.now);
                if r.dep.is_some_and(|dep| dep >= self.now - 60_000.) || alighting {
                    current.late = last.late;
                    let mut emit = |kind| news.push(Change { ride, kind });
                    if r.cancelled {
                        if !last.cancelled && !self.off_said {
                            emit(Kind::Cancelled);
                        }
                    } else if let Some(stop) = skip {
                        if last.skip != skip && !self.off_said {
                            emit(match stop {
                                Stop::From => Kind::From,
                                Stop::To => Kind::To,
                            });
                        }
                    } else {
                        if let (Some(was), Some(now)) = (&last.platform, &current.platform) {
                            if platform_changed(was, now) {
                                emit(Kind::Platform);
                            }
                        }
                        // Small shifts accumulate against the last spoken delay.
                        if last.late.abs_diff(r.late) >= 2 {
                            emit(Kind::Timing);
                            current.late = r.late;
                        }
                    }
                    if current.platform.is_none() {
                        current.platform = last.platform;
                    }
                }
            }
            state.push(current);
        }
        Changes { state, news }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    fn poll(state: &mut Value, rides: Value, off_said: bool) -> Vec<String> {
        let query: News =
            serde_json::from_value(json!({"state":state,"now":100000,"rides":rides,"offSaid":off_said})).unwrap();
        let result = crate::json(query.answer());
        *state = result["state"].clone();
        result["news"]
            .as_array()
            .unwrap()
            .iter()
            .map(|n| format!("{}:{}", n["ride"], n["kind"].as_str().unwrap()))
            .collect()
    }

    #[test]
    fn delay_is_relative_to_last_announcement_and_platform_survives_missing_reports() {
        let mut state = Value::Null;
        let mut update =
            |late, platform| poll(&mut state, json!([{"dep":40000,"late":late,"platform":platform}]), false);
        assert!(update(0, "7").is_empty());
        assert!(update(1, "Track 7AB").is_empty());
        assert!(update(1, "–").is_empty());
        assert_eq!(update(2, "8"), ["0:platform", "0:timing"]);
        assert!(update(3, "8").is_empty());
        assert_eq!(update(0, "8"), ["0:timing"]);
    }

    #[test]
    fn boarded_skips_cancellations_and_notification_suppression() {
        let mut state = Value::Null;
        let mut update = |skip, cancelled, notified| {
            poll(
                &mut state,
                json!([
                    {"dep":39999,"arr":120000,"aboard":true,"skipFrom":true,"skipTo":skip,"late":20},
                    {"dep":200000,"cancelled":cancelled,"late":if cancelled { 10 } else {0}},
                    {"dep":300000,"skipFrom":skip,"skipTo":skip}
                ]),
                notified,
            )
        };
        assert!(update(false, false, false).is_empty());
        assert_eq!(update(true, true, false), ["0:to", "1:cancelled", "2:from"]);
        assert!(update(true, true, false).is_empty());
        assert!(update(false, false, false).is_empty());
        assert!(update(true, true, true).is_empty());
        assert!(update(true, true, false).is_empty());
        assert!(poll(&mut state, json!([{"dep":200000,"late":40}]), false).is_empty());
        assert!(poll(&mut state, json!([{"late":60,"cancelled":true}]), false).is_empty());
    }
}
