//! Scheduling for one map feed. Hosts attest whether a viewport is public and own the
//! cancellable I/O. No coordinates, vehicle IDs or clock timestamps cross this boundary.
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};

const POLL: u64 = 15_000;
const RETRY: u64 = 2_000;

#[derive(Default, Clone, Copy, PartialEq, Eq, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum Mode {
    #[default]
    Stop,
    Cached,
    Poll,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", rename_all_fields = "camelCase", tag = "event", deny_unknown_fields)]
pub enum Question {
    Select {
        active: bool,
        connected: bool,
        public_view: bool,
        #[serde(default)]
        current: Mode,
    },
    Poll {
        failures: u32,
        ok: bool,
        #[serde(default)]
        empty: bool,
    },
}

impl Question {
    pub fn answer(self) -> Value {
        match self {
            Self::Select { active, connected, public_view, current } => {
                let mode = if !active || !connected {
                    Mode::Stop
                } else if !public_view {
                    Mode::Cached
                } else {
                    Mode::Poll
                };
                json!({"mode":mode, "cancel":current != Mode::Stop && current != mode})
            }
            Self::Poll { failures, ok, empty } => {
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
                json!({"failures":failures,"waitMs":delay})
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
            let a = ask(json!({"event":"select","active":active,"connected":connected,
                "publicView":public,"current":"poll"}));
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
            let p = ask(json!({"event":"poll","ok":ok,"empty":empty,"failures":failures}));
            assert_eq!(p["waitMs"], delay);
        }
    }
}
