//! Sensor subscription is a resource owned by the application. Native hosts
//! advertise available consumers and apply the resulting platform settings.
use serde::{Deserialize, Serialize};
use serde_json::Value;

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Copy, Default, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
enum Tracking {
    #[default]
    Off,
    Coarse,
    Ride,
    Precise,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize, Default)]
#[serde(default, rename_all = "camelCase", deny_unknown_fields)]
pub(crate) struct Demand {
    tracking: Tracking,
    needs: Vec<String>,
    foreground: bool,
    settled: bool,
    // A host with one sheet covering the map supplies its visible screen.
    screen: Option<String>,
    ready: bool,
    locating: bool,
    measuring: bool,
    picking: bool,
    category: bool,
    locked: bool,
    facing: bool,
    has_fix: bool,
    offscreen: bool,
    covered: bool,
    camera_sensor: bool,
    blocked: bool,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Copy, Serialize, PartialEq)]
#[serde(rename_all = "camelCase")]
enum Mode {
    Off,
    Auto,
    Balanced,
    Fast,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Copy, Serialize, PartialEq)]
#[serde(rename_all = "camelCase")]
enum Accuracy {
    Best,
    TenMetres,
    HundredMetres,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Copy, Serialize, PartialEq)]
#[serde(rename_all = "camelCase")]
enum Spacing {
    Ride,
    Coarse,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct Subscription {
    runs: bool,
    mode: Mode,
    background: bool,
    compass: bool,
    accuracy: Accuracy,
    spacing: Option<Spacing>,
    filter_m: Option<u32>,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize)]
pub(super) struct Acceptance {
    follows: bool,
    display: bool,
    fresh: bool,
    recent: bool,
    tracking: bool,
    remember: bool,
}

impl Demand {
    pub(super) fn plan(self) -> Value {
        use Tracking::*;
        let has = |name: &str| self.needs.iter().any(|s| s == name);
        let screen = self.screen.as_deref();
        let camera = has("camera") || matches!(screen, Some("station" | "ar"));
        let recording = has("record");
        let resting = has("recordAtRest");
        let tracking = self.tracking;
        let background = tracking != Off || recording || resting;
        let tracking_now = tracking == Precise || self.locating;
        let active = self.measuring || matches!(screen, Some("nearby" | "onboard")) || camera;
        let available = match screen {
            Some(
                "settings" | "addons" | "language" | "privacy" | "onboarding" | "options" | "explore" | "saved"
                | "fares",
            ) => false,
            Some("search" | "start") => self.category,
            _ => true,
        };
        let enabled = !self.blocked
            && if self.foreground {
                tracking_now || screen.is_none() || self.ready && (self.picking || self.measuring || available)
            } else {
                background
            };
        let visible = !self.covered && (!self.offscreen || self.locked || self.facing);
        let compass = enabled
            && self.foreground
            && if camera { !self.camera_sensor } else { has("compass") || self.has_fix && visible };
        let precise = active
            || has("map")
            || has("way")
            || has("measure")
            || self.locked
            || self.picking
            || self.category
            || screen == Some("now")
            || (screen.is_some() && !self.offscreen && !self.covered);
        let (accuracy, spacing, filter) = match tracking {
            _ if !enabled => (Accuracy::Best, None, None),
            Ride => (Accuracy::TenMetres, Some(Spacing::Ride), None),
            _ if recording || tracking_now => (Accuracy::Best, None, None),
            Coarse if !resting => (Accuracy::HundredMetres, Some(Spacing::Coarse), None),
            _ if !self.foreground => (Accuracy::HundredMetres, None, None),
            _ if !self.settled || precise => (Accuracy::Best, None, None),
            _ if has("vehicle") => (Accuracy::TenMetres, None, None),
            _ => (Accuracy::HundredMetres, None, Some(25)),
        };
        let mode = if !enabled {
            Mode::Off
        } else if tracking_now || active {
            Mode::Fast
        } else if accuracy == Accuracy::Best || accuracy == Accuracy::TenMetres {
            Mode::Auto
        } else {
            Mode::Balanced
        };
        crate::json(Subscription { runs: enabled, mode, background, compass, accuracy, spacing, filter_m: filter })
    }
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize, Default)]
#[serde(rename_all = "camelCase")]
pub(crate) struct Observation {
    accuracy: f64,
    // A first observation, or a re-read of the visible fix, has no predecessor.
    old_accuracy: Option<f64>,
    gap_ms: Option<f64>,
    distance: Option<f64>,
    // A tracker may have received a more recent observation than the visible marker.
    since_latest_ms: Option<f64>,
    age_ms: Option<f64>,
    since_saved_ms: Option<f64>,
    #[serde(default)]
    simulated: bool,
}

impl Observation {
    pub(super) fn accept(self) -> Value {
        use crate::{
            preferences::{POSITION_FRESH_MS, POSITION_RECENT_MS},
            tracking::{FRESH_FIX_MS, USABLE_FIX_M},
        };
        let age = self.age_ms.unwrap_or_default();
        // A simulator supplies explicit positions, never evidence for the next real launch.
        // A browser cache may locate the marker but cannot renew the age of a fix.
        let recent = self.simulated || (-5000. ..f64::from(POSITION_RECENT_MS)).contains(&age);
        let fresh = recent && (self.simulated || age < f64::from(POSITION_FRESH_MS));
        let tracking =
            recent && (self.simulated || age < f64::from(FRESH_FIX_MS)) && self.accuracy < f64::from(USABLE_FIX_M);
        let ordered = self.since_latest_ms.is_none_or(|ms| ms >= 0.);
        let (follows, display) = match self.old_accuracy {
            Some(old) if !self.simulated => {
                let gap = self.gap_ms.unwrap_or_default();
                let coarser = self.accuracy > old * 2. + 30.;
                let follows = (gap > 0. || gap == 0. && self.accuracy < old) && (gap >= 12_000. || !coarser);
                (
                    follows,
                    follows && (!coarser || gap >= 90_000. || self.distance.is_some_and(|m| m > self.accuracy + old)),
                )
            }
            _ => (true, true),
        };
        let follows = follows && ordered && recent;
        let display = follows && display;
        let remember = display && fresh && !self.simulated && self.since_saved_ms.is_none_or(|ms| ms > 30_000.);
        crate::json(Acceptance { follows, display, fresh, recent, tracking, remember })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;
    fn plan(q: Value) -> Value {
        serde_json::from_value::<Demand>(q).unwrap().plan()
    }
    #[test]
    fn location_permission_beats_tracking_and_a_pending_request() {
        let blocked =
            plan(json!({"blocked":true,"tracking":"precise","locating":true,"foreground":true,"needs":["compass"]}));
        assert_eq!(blocked["runs"], false);
        assert_eq!(blocked["compass"], false);
        assert_eq!(blocked["mode"], "off");
    }

    #[test]
    fn a_cached_position_never_becomes_a_fresh_fix_by_being_replayed() {
        let fix = |age, accuracy| Observation { age_ms: Some(age), accuracy, ..Observation::default() }.accept();
        for age in [-5001., 900_000., 86_400_000.] {
            let expired = fix(age, 10.);
            for key in ["display", "follows", "fresh", "recent", "tracking", "remember"] {
                assert_eq!(expired[key], false);
            }
        }
        assert_eq!(fix(540_000., 10.)["display"], true);
        assert_eq!(fix(540_000., 10.)["remember"], false);
        assert_eq!(fix(120_000., 10.)["fresh"], false);
        assert_eq!(fix(90_000., 10.)["tracking"], false);
        assert_eq!(fix(89_999., 399.)["tracking"], true);
        assert_eq!(fix(0., 400.)["tracking"], false);
        assert_eq!(fix(0., 900.)["fresh"], true);
        assert_eq!(fix(0., 5.)["remember"], true);
        let sim =
            Observation { simulated: true, age_ms: Some(900_000.), accuracy: 8., ..Observation::default() }.accept();
        assert_eq!(sim["fresh"], true);
        assert_eq!(sim["remember"], false);
    }

    #[test]
    fn observations_remember_only_new_displayed_measurements() {
        let mut q = json!({"accuracy":10,"oldAccuracy":15,"distance":1,"gapMs":0,"sinceLatestMs":-1});
        let ask = |v: &Value| serde_json::from_value::<Observation>(v.clone()).unwrap().accept();
        assert_eq!(ask(&q)["display"], false);
        q["sinceLatestMs"] = json!(0);
        assert_eq!(ask(&q)["display"], true);
        q["sinceSavedMs"] = json!(5000);
        assert_eq!(ask(&q)["remember"], false);
        q["accuracy"] = json!(15);
        assert_eq!(ask(&q)["follows"], false);
    }

    #[test]
    fn no_background_gps_without_live_consumer() {
        assert_eq!(plan(json!({"needs":["map","compass"]}))["runs"], false);
        let ride = plan(json!({"tracking":"ride","needs":["record","compass"]}));
        assert_eq!(ride["spacing"], "ride");
        assert_eq!(ride["compass"], false);
        assert_eq!(ride["background"], true);
        assert_eq!(plan(json!({"tracking":"coarse","needs":["recordAtRest"]}))["spacing"], Value::Null);
    }
    #[test]
    fn foreground_demand_prioritizes_a_pending_request() {
        let mut q = json!({"foreground":true,"screen":"settings","ready":true,"settled":true});
        assert_eq!(plan(q.clone())["mode"], "off");
        q["locating"] = json!(true);
        assert_eq!(plan(q)["mode"], "fast");
        assert_eq!(
            plan(json!({"foreground":true,"screen":"map","ready":true,"settled":true,"offscreen":true}))["mode"],
            "balanced"
        );
    }
    /// Which vehicle they sit in is told from the fixes, also where nothing else on the screen wants good ones.
    #[test]
    fn who_goes_in_a_vehicle_gets_better_fixes_only_in_front() {
        let mut q =
            json!({"foreground":true,"screen":"map","ready":true,"settled":true,"offscreen":true,"needs":["vehicle"]});
        let going = plan(q.clone());
        assert_eq!((&going["mode"], &going["accuracy"]), (&json!("auto"), &json!("tenMetres")));
        q["foreground"] = json!(false);
        assert_eq!(plan(q.clone())["runs"], false);
        (q["foreground"], q["screen"]) = (json!(true), json!("settings"));
        assert_eq!(plan(q)["runs"], false);
    }
    #[test]
    fn coarse_samples_can_reach_the_tracker_without_moving_the_marker() {
        let fix = |gap_ms, distance| {
            Observation {
                gap_ms: Some(gap_ms),
                old_accuracy: Some(5.),
                accuracy: 100.,
                distance: Some(distance),
                ..Observation::default()
            }
            .accept()
        };
        assert_eq!(fix(11999., 500.)["follows"], false);
        assert_eq!(fix(12000., 50.)["follows"], true);
        assert_eq!(fix(12000., 50.)["display"], false);
        assert_eq!(fix(12000., 106.)["display"], true);
    }
}
