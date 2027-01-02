//! Scheduling for one map feed. Hosts own the cancellable I/O. No coordinates, vehicle IDs or clock timestamps cross this boundary.
use serde::{Deserialize, Serialize};
#[cfg(any(test, feature = "bindings"))]
use serde_json::json;
use serde_json::Value;

pub const POLL: u64 = 15_000;
const RETRY: u64 = 2_000;

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Default, Clone, Copy, PartialEq, Eq, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum Mode {
    #[default]
    Stop,
    Poll,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Question {
    Select(Select),
    Poll(Poll),
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct Select {
    active: bool,
    connected: bool,
    current: Mode,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct Poll {
    failures: u32,
    ok: bool,
    empty: bool,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize)]
struct Selection {
    mode: Mode,
    cancel: bool,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct Delay {
    failures: u32,
    wait_ms: u64,
}

#[cfg(feature = "bindings")]
pub fn schema() -> Value {
    use schemars::schema_for;
    json!({"intent":schema_for!(Question),"actions":{"select":schema_for!(Selection),"poll":schema_for!(Delay)}})
}

/// How long until the next question (ms), by how the last ones went.
pub fn next(failures: &mut u32, ok: bool, empty: bool) -> u64 {
    let warming = empty && ok;
    *failures = if ok && !warming { 0 } else { failures.saturating_add(1).min(10) };
    match () {
        _ if !ok => (RETRY << (*failures - 1)).min(2500),
        _ if warming && *failures <= 3 => 2500,
        _ => POLL,
    }
}

impl Question {
    pub fn answer(self) -> Value {
        match self {
            Self::Select(Select { active, connected, current }) => {
                let mode = if active && connected { Mode::Poll } else { Mode::Stop };
                crate::json(Selection { mode, cancel: current != Mode::Stop && current != mode })
            }
            Self::Poll(Poll { failures, ok, empty }) => {
                let mut failures = failures;
                let delay = next(&mut failures, ok, empty);
                crate::json(Delay { failures, wait_ms: delay })
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn ask(input: Value) -> Value {
        let reply = crate::answer(&json!({"vehicle-feed":input}).to_string());
        let out: Value = serde_json::from_str(&reply).unwrap();
        assert!(out.get("wrong").is_none(), "{reply}");
        out["is"].clone()
    }

    #[test]
    fn snapshots_are_polled_while_the_map_is_active_and_connected() {
        for (active, connected, mode) in [(true, true, "poll"), (false, true, "stop"), (true, false, "stop")] {
            let a = ask(json!({"select":{"active":active,"connected":connected,"current":"poll"}}));
            assert_eq!(a, json!({"mode":mode,"cancel":mode!="poll"}));
        }
    }

    #[test]
    fn unsuccessful_polls_are_bounded_and_empty_local_startup_is_short() {
        for (ok, empty, failures, delay) in [
            (false, true, 0, 2000),
            (false, true, 5, 2500),
            (true, true, 2, 2500),
            (true, true, 3, 15000),
            (true, false, 3, 15000),
        ] {
            let p = ask(json!({"poll":{"ok":ok,"empty":empty,"failures":failures}}));
            assert_eq!(p["waitMs"], delay);
        }
    }
}
