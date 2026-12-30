//! A traveller's switches are independent. Turning off wheelchair routing
//! must reveal the original stairs choice, even after a settings round trip.
//! Only the derived plan is sent to the engine.
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::collections::BTreeMap;

const PACES: [f64; 5] = [3., 4., 4.7, 5.5, 6.5];
const NORMAL: f64 = PACES[2];
const EXTRA_MAX: i64 = 15;
const WALK_MIN: i64 = 5;
const WALK_MAX: i64 = 60;
const WALK_DEFAULT: i64 = 20;
const VISIBLE_LAYERS: [&str; 3] = ["events", "toilets", "water"];

// kante.v1.Mode in engine/proto/kante/v1/engine.proto. The order is also
// the canonical order for saved trips and for comparing two plan requests.
const MODES: [(&str, &[u8]); 5] = [
    ("train", &[1, 8]),       // rail, rack
    ("tram", &[2, 4]),        // tram, metro
    ("bus", &[3, 10, 11]),    // bus, on demand, other
    ("ship", &[5]),           // boat
    ("cableway", &[7, 6, 9]), // cableway, funicular, lift
];

const EVENTS: [(&str, &[&str]); 5] = [
    ("newcomer", &["newcomers", "language"]),
    ("lowVision", &["blind-low-vision"]),
    ("freeFood", &["free-food"]),
    ("women", &["women"]),
    ("adaptiveSport", &["adaptive-sport"]),
];

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Question {
    // Validate fields independently so a damaged value cannot erase a privacy choice.
    saved: Value,
    #[serde(default)]
    layers: Vec<String>,
    reset: Option<Reset>,
}

#[derive(Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
enum Reset {
    All,
    Travel,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct Answer {
    saved: Settings,
    effective: Effective,
    options: Options,
    pace_index: usize,
    event_tags: Vec<&'static str>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct Settings {
    #[serde(flatten)]
    flags: BTreeMap<&'static str, bool>,
    walk_kmh: f64,
    extra_change_min: u8,
    max_walk_min: u8,
    modes: Option<Vec<&'static str>>,
    map_hidden: Vec<String>,
    appearance: &'static str,
    language: Option<String>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct Effective {
    step_free: bool,
    fewer_stairs: bool,
    no_escalators: bool,
    flatter_changes: bool,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct Options {
    walk_speed: f64,
    stairs: u8,
    escalators: bool,
    wheelchair: bool,
    hills: u8,
    flatter_changes: bool,
    transfer_margin_s: u16,
    max_walk_min: u8,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    modes: Vec<u8>,
}

impl Question {
    pub(super) fn resolve(self) -> Answer {
        let original = &self.saved;
        let reset = self.reset == Some(Reset::All);
        let saved = if reset { &Value::Null } else { original };
        let travel = if self.reset.is_some() { &Value::Null } else { original };
        let mut flags = BTreeMap::new();
        for key in ["fareTracking", "firstPerson", "alternativeSettings", "devOptions"] {
            flags.insert(key, saved[key] == true);
        }
        for key in [
            "autoSpeed",
            "stepFree",
            "wheelchair",
            "fewerStairs",
            "noEscalators",
            "avoidHills",
            "lessWalking",
            "fewerChanges",
            "lessOutside",
        ] {
            flags.insert(key, travel[key] == true);
        }
        for key in ["twoFingerTurn", "alightBuzz", "tripNotice", "stations3dMap", "buildings3d", "map3d", "haptics"] {
            flags.insert(key, saved[key].as_bool().unwrap_or(true));
        }
        flags.insert("flatterChanges", travel["flatterChanges"].as_bool().unwrap_or(true));
        // Only an absent switch on a readable record gets its initial value.
        // A reset preserves a history opt-out, including an unreadable choice.
        let enabled = |v: &Value, key: &str| v.is_object() && v.get(key).is_none_or(|x| x == true);
        flags.insert("searchHistory", enabled(original, "searchHistory"));
        flags.insert("liveVehicles", reset || enabled(saved, "liveVehicles"));

        let mut event_tags = Vec::new();
        for (key, tags) in EVENTS {
            let selected = saved[key] == true;
            flags.insert(key, selected);
            if selected {
                event_tags.extend_from_slice(tags);
            }
        }
        let hidden = saved["mapHidden"].as_array();
        let map_hidden = self
            .layers
            .into_iter()
            .filter(|key| match hidden {
                Some(list) => list.iter().any(|v| v.as_str() == Some(key)),
                None => !VISIBLE_LAYERS.contains(&key.as_str()),
            })
            .collect();
        let appearance = match saved["appearance"].as_str() {
            Some("light") => "light",
            Some("dark") => "dark",
            _ => "system",
        };
        let language = original["language"].as_str().map(str::to_owned);
        let speed = travel["walkKmh"].as_f64().filter(|v| *v > 0.).unwrap_or(NORMAL);
        let pace_index = super::motion::preset(&PACES, speed, None);
        let walk_kmh = PACES[pace_index];
        let extra_change_min =
            travel["extraChangeMin"].as_i64().filter(|v| (0..=EXTRA_MAX).contains(v)).unwrap_or(0) as u8;
        let max_walk_min =
            travel["maxWalkMin"].as_i64().filter(|v| (WALK_MIN..=WALK_MAX).contains(v)).unwrap_or(WALK_DEFAULT) as u8;
        let wheelchair = flags["wheelchair"];
        let step_free = flags["stepFree"] || wheelchair;
        let fewer_stairs = flags["fewerStairs"] || step_free;
        let no_escalators = flags["noEscalators"] || step_free;
        let avoid_hills = flags["avoidHills"];
        let ignore_hills = travel["ignoreHills"] == true && !avoid_hills;
        flags.insert("ignoreHills", ignore_hills);
        let flatter_changes = avoid_hills || (flags["flatterChanges"] && !ignore_hills);
        let mut modes = Vec::new();
        let mut expanded = Vec::new();
        if let Some(selected) = travel["modes"].as_array() {
            for (name, ids) in MODES {
                if selected.iter().any(|v| v == name) {
                    modes.push(name);
                    expanded.extend_from_slice(ids);
                }
            }
        }
        // Empty and full selections both mean all modes, encoded by omission.
        if modes.len() == MODES.len() {
            modes.clear();
            expanded.clear();
        }
        // A slow pace or step-free transfer gets a minute of slack even if no margin was selected.
        let minimum = if step_free || walk_kmh < NORMAL { 1 } else { 0 };
        let options = Options {
            walk_speed: (walk_kmh / 3.6 * 1000.).round() / 1000.,
            // kante.v1.Stairs (never, avoid, ok) and Hills (avoid, ignore, normal).
            stairs: if step_free {
                3
            } else if fewer_stairs {
                2
            } else {
                1
            },
            escalators: !no_escalators,
            wheelchair,
            hills: if avoid_hills {
                3
            } else if ignore_hills {
                1
            } else {
                2
            },
            flatter_changes,
            transfer_margin_s: u16::from(extra_change_min.max(minimum)) * 60,
            max_walk_min,
            modes: expanded,
        };
        Answer {
            saved: Settings {
                flags,
                walk_kmh,
                extra_change_min,
                max_walk_min,
                modes: (!modes.is_empty()).then_some(modes),
                map_hidden,
                appearance,
                language,
            },
            effective: Effective { step_free, fewer_stairs, no_escalators, flatter_changes },
            options,
            pace_index,
            event_tags,
        }
    }
}

pub(crate) const POSITION_FRESH_MS: u32 = 120_000;
pub(crate) const POSITION_RECENT_MS: u32 = 900_000;

/// Values for drawing the controls before a traveller's settings are loaded.
/// Planning is always performed by the live Rust client.
#[cfg(not(target_arch = "wasm32"))]
pub fn startup_policy() -> Value {
    use serde_json::json;
    let defaults = Question { saved: json!({}), layers: vec![], reset: None }.resolve().saved;
    json!({
        "maxFavs":super::place_store::MAX_FAVS,"maxHistory":super::place_store::MAX_HISTORY,
        "halfLifeMs":super::place_store::HALF_LIFE as u64,
        "maxTrips":super::saved_trips::LIMIT,"keepAfterS":super::saved_trips::GRACE as u64,
        "maxExtra":EXTRA_MAX, "minWalk":WALK_MIN, "maxWalk":WALK_MAX,
        "defaults":defaults, "visibleLayers":VISIBLE_LAYERS,"modes":MODES.map(|(name, _)| name),
        "paces":PACES,
        "sessions":super::transport::startup_sessions(),
        "indoorRetentionMs":super::indoor::RETENTION_MS,
        "vehiclePollMs":super::vehicle_feed::POLL,
        "journeyPollS":super::live::POLL_S, "journeyStillS":super::live::STILL_S,
        "boardGraceS":super::board::snapshot::STAYS as u32,
        "boardKeepS":super::board::snapshot::KEEP as u32,
        "boardMaxNearby":super::board::snapshot::MAX_NEARBY,
        "trackingFreshMs":super::tracking::FRESH_FIX_MS,"trackingAccuracyM":super::tracking::USABLE_FIX_M,
        "positionFreshMs":POSITION_FRESH_MS, "positionRecentMs":POSITION_RECENT_MS, "positionWaitMs":5_000, "positionChainMs":2_000,
        "roughPositionM":500, "replanDistanceM":100, "keepPlanDistanceM":1000,
        "settleMs":30_000, "settleM":30, "rideFixM":15, "rideFixS":10, "coarseFixM":500, "coarseFixS":60,
    })
}

#[cfg(test)]
mod tests {
    use serde_json::{json, Value};

    fn ask(input: Value) -> Value {
        let wire = crate::answer(&json!({"preferences":input}).to_string());
        let reply: Value = serde_json::from_str(&wire).unwrap();
        assert!(reply["wrong"].is_null(), "{wire}");
        reply["is"].clone()
    }

    fn normalize(saved: Value) -> Value {
        ask(json!({"saved":saved}))
    }

    #[test]
    fn requires_a_settings_record() {
        for input in [json!({}), json!({"wheelchair":true}), json!({"app":{"saved":{}}})] {
            let response = crate::answer(&json!({"preferences":input}).to_string());
            assert!(serde_json::from_str::<Value>(&response).unwrap()["wrong"].is_string());
        }
    }

    #[test]
    fn app_defaults_and_explicit_choices() {
        let defaults = ask(json!({"saved":{},"layers":["events","water","toilets","food","money"]}));
        assert_eq!(defaults["saved"]["mapHidden"], json!(["food", "money"]));
        assert_eq!(defaults["saved"]["appearance"], "system");
        for key in [
            "searchHistory",
            "alightBuzz",
            "twoFingerTurn",
            "tripNotice",
            "stations3dMap",
            "buildings3d",
            "liveVehicles",
            "map3d",
            "haptics",
        ] {
            assert_eq!(defaults["saved"][key], true);
        }
        for key in ["autoSpeed", "fareTracking", "firstPerson", "newcomer", "alternativeSettings"] {
            assert_eq!(defaults["saved"][key], false);
        }
        for chosen in [true, false] {
            let p = normalize(json!({"liveVehicles":chosen,"extraChangeMin":2,"wheelchair":true}));
            assert_eq!(p["saved"]["liveVehicles"], chosen);
            assert_eq!(p["saved"]["extraChangeMin"], 2);
            assert_eq!(p["saved"]["stepFree"], false);
            assert_eq!(p["effective"]["stepFree"], true);
            assert_eq!(normalize(p["saved"].clone()), p);
        }
    }

    #[test]
    fn damaged_flags_cannot_grant_consent_and_reset_keeps_an_opt_out() {
        for value in [json!(false), json!(0), json!("true"), json!(null), json!({})] {
            let bad = normalize(json!({"searchHistory":value,"liveVehicles":value,"fareTracking":"true",
                "alightBuzz":false,"modes":[null, "bus"],"maxWalkMin":"45","wheelchair":true}));
            for key in ["searchHistory", "liveVehicles", "fareTracking", "alightBuzz"] {
                assert_eq!(bad["saved"][key], false);
            }
            assert_eq!(bad["saved"]["modes"], json!(["bus"]));
            assert_eq!(bad["options"]["wheelchair"], true);
        }
        assert_eq!(normalize(Value::Null)["saved"]["searchHistory"], false);
        let reset = ask(json!({"reset":"all","saved":{"searchHistory":false,"fareTracking":true,
            "autoSpeed":true,"women":true,"mapHidden":[],"appearance":"dark","wheelchair":true,"language":"de"},
            "layers":["food","events"]}));
        assert_eq!(reset["saved"]["searchHistory"], false);
        assert_eq!(reset["saved"]["fareTracking"], false);
        assert_eq!(reset["saved"]["autoSpeed"], false);
        assert_eq!(reset["options"]["wheelchair"], false);
        assert_eq!(reset["eventTags"], json!([]));
        assert_eq!(reset["saved"]["mapHidden"], json!(["food"]));
        assert_eq!(reset["saved"]["appearance"], "system");
        assert_eq!(reset["saved"]["language"], "de");
    }

    #[test]
    fn resetting_travel_leaves_display_community_and_privacy_switches_alone() {
        let app = ask(json!({"reset":"travel","saved":{
            "liveVehicles": false, "searchHistory": false, "fareTracking":true, "women":true,
            "wheelchair":true, "extraChangeMin":2, "maxWalkMin":60, "modes":["bus"], "autoSpeed":true
        }}));
        assert_eq!(app["options"], normalize(json!({}))["options"]);
        assert_eq!(app["saved"]["autoSpeed"], false);
        assert_eq!(app["saved"]["searchHistory"], false);
        assert_eq!(app["saved"]["liveVehicles"], false);
        assert_eq!(app["saved"]["fareTracking"], true);
        assert_eq!(app["eventTags"], json!(["women"]));
    }

    #[test]
    fn map_order_and_explicit_event_tags() {
        let app = ask(json!({"layers":["water","food","events"],"saved":{
            "mapHidden":["events","gone","water","water",null],"appearance":"dark","newcomer":true,
            "lowVision":true,"freeFood":true,"women":true,"adaptiveSport":true,"fareTracking":true}}));
        assert_eq!(app["saved"]["mapHidden"], json!(["water", "events"]));
        assert_eq!(app["saved"]["appearance"], "dark");
        assert_eq!(
            app["eventTags"],
            json!(["newcomers", "language", "blind-low-vision", "free-food", "women", "adaptive-sport"])
        );
        assert_eq!(app["saved"]["fareTracking"], true);
        assert_eq!(ask(json!({"saved":{"mapHidden":[]},"layers":["food"]}))["saved"]["mapHidden"], json!([]));
    }

    #[test]
    fn pace_limits_and_mode_order() {
        let normal = normalize(json!({}));
        assert_eq!(
            normal["options"],
            json!({"walkSpeed":1.306,"stairs":1,"escalators":true,"wheelchair":false,
            "hills":2,"flatterChanges":true,"transferMarginS":0,"maxWalkMin":20})
        );
        for kmh in [0., -1., 4.9] {
            assert_eq!(
                normalize(json!({"walkKmh":kmh,"maxWalkMin":61,"extraChangeMin":-1,"modes":["rocket"]})),
                normal
            );
        }
        assert_eq!(normalize(json!({"walkKmh":3.5}))["saved"]["walkKmh"], 3.);
        assert_eq!(normalize(json!({"walkKmh":5.2}))["saved"]["walkKmh"], 5.5);
        assert_eq!(normalize(json!({"modes":["bus","tram","ship","train","cableway"]})), normal);
        let selected = normalize(json!({"modes":["cableway","bus","bus","gone","train"]}));
        assert_eq!(selected["saved"]["modes"], json!(["train", "bus", "cableway"]));
        assert_eq!(selected["options"]["modes"], json!([1, 8, 3, 10, 11, 7, 6, 9]));
    }

    #[test]
    fn accessibility_and_hill_constraints_are_monotone() {
        for mask in 0..128 {
            let on = |flag| mask & flag != 0;
            let p = normalize(json!({"wheelchair":on(1),"stepFree":on(2),"fewerStairs":on(4),"noEscalators":on(8),
                "ignoreHills":on(16),"avoidHills":on(32),"flatterChanges":on(64)}));
            let options = &p["options"];
            assert_eq!(p["effective"]["stepFree"], on(3));
            assert_eq!(p["effective"]["fewerStairs"], on(7));
            assert_eq!(p["effective"]["noEscalators"], on(11));
            assert_eq!(options["escalators"], !on(11));
            assert_eq!(
                options["stairs"],
                if on(3) {
                    3
                } else if on(4) {
                    2
                } else {
                    1
                }
            );
            assert_eq!(options["transferMarginS"], if on(3) { 60 } else { 0 });
            assert_eq!(
                options["hills"],
                if on(32) {
                    3
                } else if on(16) {
                    1
                } else {
                    2
                }
            );
            assert_eq!(p["saved"]["ignoreHills"], on(16) && !on(32));
            assert_eq!(p["effective"]["flatterChanges"], on(32) || (on(64) && !on(16)));
        }
    }

    #[test]
    fn a_minute_is_a_floor_not_an_addition() {
        for (extra, seconds) in [(0, 60), (1, 60), (15, 900), (16, 60)] {
            let plan = normalize(json!({"walkKmh":4,"extraChangeMin":extra,"maxWalkMin":5}));
            assert_eq!(plan["options"]["transferMarginS"], seconds);
            assert_eq!(plan["options"]["maxWalkMin"], 5);
        }
    }
}
