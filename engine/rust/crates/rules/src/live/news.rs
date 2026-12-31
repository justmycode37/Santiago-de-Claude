//! Changes on the selected or followed journey: said once as `news`, or shown for as long as they matter as `alerts`,
//! which a correction takes back. Each UI owns one snapshot per journey and use. Only the inputs cross the bridge,
//! never localized text or station names.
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
    /// Nobody sees the journey itself: what changes from now on is an alert. Seen, all of it is known.
    #[serde(default)]
    unseen: bool,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Default, Deserialize)]
#[serde(default, rename_all = "camelCase")]
struct Ride {
    /// Which departure it is. Another one in its place has nothing to do with what was said of this one.
    key: Option<String>,
    /// They are past it.
    behind: bool,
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
    #[serde(default)]
    key: Option<String>,
    #[serde(default)]
    alert: Option<Told>,
    late: i32,
    platform: Option<String>,
    cancelled: bool,
    skip: Option<Stop>,
}

/// An alert still open. `was`: the platform it left from before.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize, Serialize, Clone)]
struct Told {
    kind: Kind,
    was: Option<String>,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize, Serialize, Copy, Clone, PartialEq, Eq)]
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
struct Alert {
    ride: usize,
    kind: Kind,
    /// The platform it leaves from now, and the one it left from before.
    platform: Option<String>,
    was: Option<String>,
    /// When it no longer matters (ms).
    until: f64,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize)]
pub struct Changes {
    state: Vec<Memory>,
    news: Vec<Change>,
    /// All that are open, in trip order.
    alerts: Vec<Alert>,
    /// One of them is new, or one was taken back: they are to be shown again, the first time with a sound.
    alerted: bool,
    withdrawn: bool,
}

/// Who waits past the planned time still has to hear that nothing comes.
const WAIT_MS: f64 = 120_000.;

impl Memory {
    fn trouble(&self) -> Option<Kind> {
        if self.cancelled {
            return Some(Kind::Cancelled);
        }
        self.skip.map(|s| if s == Stop::From { Kind::From } else { Kind::To })
    }

    /// What is to be shown of the ride from now on, by what was known and shown `before`, until when, and whether it
    /// is new.
    fn alert(&self, r: &Ride, before: &Memory, now: f64) -> Option<(Told, f64, bool)> {
        let trouble = self.trouble();
        let new = match trouble {
            Some(kind) => (before.trouble() != trouble).then_some(Told { kind, was: None }),
            None => before.platform.as_ref().zip(self.platform.as_ref()).and_then(|(was, is)| {
                platform_changed(was, is).then(|| Told { kind: Kind::Platform, was: Some(was.clone()) })
            }),
        };
        let fresh = new.is_some();
        let told = new.or_else(|| before.alert.clone().filter(|t| trouble.is_some() || t.kind == Kind::Platform))?;
        // Where they get off matters until they are there.
        let end = r.arr.filter(|_| told.kind == Kind::To);
        let until = r.dep.map(|t| t + WAIT_MS).into_iter().chain(end).reduce(f64::max)?;
        (until > now).then_some((told, until, fresh))
    }
}

impl News {
    pub(super) fn answer(self) -> Changes {
        // A changed itinerary has no meaningful previous baseline.
        let mut previous = self.state.filter(|s| s.len() == self.rides.len()).unwrap_or_default().into_iter();
        let mut state = Vec::with_capacity(self.rides.len());
        let (mut news, mut alerts) = (vec![], vec![]);
        let (mut alerted, mut withdrawn) = (false, false);
        for (ride, r) in self.rides.into_iter().enumerate() {
            let last = previous.next().filter(|m| m.key == r.key);
            let skip = if r.skip_from && !r.aboard { Some(Stop::From) } else { r.skip_to.then_some(Stop::To) };
            let platform = r.platform.clone().filter(|p| !platform_key(p).is_empty());
            let mut current =
                Memory { key: r.key.clone(), alert: None, late: r.late, platform, cancelled: r.cancelled, skip };
            if let Some(last) = &last {
                // Even after departure, the traveller still needs to hear about
                // their alighting stop being removed while en route.
                let alighting = skip == Some(Stop::To) && last.skip != skip && r.arr.is_some_and(|a| a > self.now);
                if r.dep.is_some_and(|dep| dep >= self.now - 60_000.) || alighting {
                    current.late = last.late;
                    let mut emit = |kind| news.push(Change { ride, kind });
                    if let Some(kind) = current.trouble() {
                        let known = if r.cancelled { last.cancelled } else { last.skip == skip };
                        if !known && !self.off_said {
                            emit(kind);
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
                }
            }
            if let Some(last) = last {
                // A feed that says nothing of the platform for a while has not moved it.
                if current.platform.is_none() {
                    current.platform = last.platform.clone();
                }
                if self.unseen && !r.behind {
                    // What is no longer so is taken back. What no longer matters goes by itself.
                    withdrawn |=
                        current.trouble().is_none() && last.alert.as_ref().is_some_and(|t| t.kind != Kind::Platform);
                    if let Some((told, until, fresh)) = current.alert(&r, &last, self.now) {
                        alerted |= fresh;
                        let platform = current.platform.clone();
                        alerts.push(Alert { ride, kind: told.kind, platform, was: told.was.clone(), until });
                        current.alert = Some(told);
                    }
                }
            }
            state.push(current);
        }
        Changes { state, news, alerts, alerted, withdrawn }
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

    fn alerts(state: &mut Value, now: i32, unseen: bool, rides: Value) -> (Value, bool, bool) {
        let query: News =
            serde_json::from_value(json!({"state":state,"now":now,"rides":rides,"unseen":unseen})).unwrap();
        let result = crate::json(query.answer());
        *state = result["state"].clone();
        let is = |key: &str| result[key] == true;
        let open = result["alerts"].as_array().unwrap().iter();
        let open = open.map(|a| json!([a["ride"], a["kind"], a["platform"], a["was"], a["until"]])).collect();
        (open, is("alerted"), is("withdrawn"))
    }

    #[test]
    fn alerts_stay_open_until_they_are_taken_back_or_no_longer_matter() {
        let mut state = Value::Null;
        let ride = |more: Value| {
            let mut r = json!({"key":"a","dep":200_000,"arr":900_000,"platform":"7"});
            r.as_object_mut().unwrap().extend(more.as_object().unwrap().clone());
            json!([r])
        };
        let mut see = |now, more: Value| alerts(&mut state, now, true, ride(more));
        let none = |withdrawn| (json!([]), false, withdrawn);
        assert_eq!(see(0, json!({})), none(false));
        let moved = json!([[0, "platform", "8", "7", 320_000.]]);
        assert_eq!(see(0, json!({"platform":"8"})), (moved.clone(), true, false));
        assert_eq!(see(0, json!({"platform":"8"})), (moved.clone(), false, false));
        assert_eq!(see(0, json!({"platform":null})), (moved, false, false));
        let back = json!([[0, "platform", "7", "8", 320_000.]]);
        assert_eq!(see(0, json!({})), (back, true, false), "they were sent to the other one");
        // A cancellation comes first. Once it is taken back nothing is left to say.
        let off = json!([[0, "cancelled", "7", null, 320_000.]]);
        assert_eq!(see(0, json!({"cancelled":true})), (off.clone(), true, false));
        assert_eq!(see(319_999, json!({"cancelled":true,"dep":200_000})), (off, false, false));
        assert_eq!(see(0, json!({})), none(true));
        assert_eq!(see(320_000, json!({"cancelled":true})), none(false));
        // Where they get off, all the way there.
        assert_eq!(see(0, json!({})), none(false));
        let to = json!([[0, "to", "7", null, 900_000.]]);
        let gone = json!({"aboard":true,"skipFrom":true,"skipTo":true});
        assert_eq!(see(600_000, gone.clone()), (to, true, false));
        assert_eq!(see(900_000, gone), none(false));
        assert_eq!(see(0, json!({"key":"b","platform":"9"})), none(false), "another departure");
        assert_eq!(see(0, json!({"key":"b","platform":"10","behind":true})), none(false));
    }

    #[test]
    fn what_is_seen_in_the_app_is_no_alert() {
        let mut state = Value::Null;
        let ride = |off: bool| json!([{"dep":200_000,"cancelled":off}]);
        let none = (json!([]), false, false);
        assert_eq!(alerts(&mut state, 0, false, ride(false)), none);
        assert_eq!(alerts(&mut state, 0, false, ride(true)), none);
        assert_eq!(alerts(&mut state, 0, true, ride(true)), none);
        assert_eq!(alerts(&mut state, 0, true, ride(false)), none);
        assert!(alerts(&mut state, 0, true, ride(true)).1);
        assert_eq!(alerts(&mut state, 0, false, ride(true)), none);
        assert_eq!(alerts(&mut state, 0, true, ride(true)), none);
    }
}
