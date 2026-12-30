//! Scheduling for one map feed. Hosts attest whether a viewport is public and own the
//! cancellable I/O. No coordinates, vehicle IDs or clock timestamps cross this boundary.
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
    Cached,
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
    public_view: bool,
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

impl Question {
    pub fn answer(self) -> Value {
        match self {
            Self::Select(Select { active, connected, public_view, current }) => {
                let mode = if !active || !connected {
                    Mode::Stop
                } else if !public_view {
                    Mode::Cached
                } else {
                    Mode::Poll
                };
                crate::json(Selection { mode, cancel: current != Mode::Stop && current != mode })
            }
            Self::Poll(Poll { failures, ok, empty }) => {
                let warming = empty && ok;
                let failures = if ok && !warming { 0 } else { failures.saturating_add(1).min(10) };
                let delay = if !ok {
                    let ceiling = 2500;
                    (RETRY << (failures - 1)).min(ceiling)
                } else if warming && failures <= 3 {
                    2500
                } else {
                    POLL
                };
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
    fn only_local_snapshots_are_selected() {
        for (active, connected, public, mode) in [
            (true, true, true, "poll"),
            (true, true, false, "cached"),
            (false, true, true, "stop"),
            (true, false, true, "stop"),
        ] {
            let a = ask(json!({"select":{"active":active,"connected":connected,
                "publicView":public,"current":"poll"}}));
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
