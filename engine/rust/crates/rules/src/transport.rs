//! Shared transport contract. All deadlines are milliseconds. The clients
//! also need these names and limits during startup before a rules call can run.
//! tools/shared.mts emits their compile-time equivalents for the three hosts.
pub const RPC_MS: u32 = 8_000;
pub const META_MS: u32 = 4_000;
pub const OPENING_MS: u32 = 15_000;
pub const REOPEN_PLAN_MS: u32 = 60_000;
pub const LOCAL_QUERY_MS: u32 = 10_000;
pub const LOCAL_PLAN_MS: u32 = 60_000;
pub const LOCAL_RETRY_MS: u32 = 3_000;
pub const WAIT_FILES_MS: u32 = 8_000;
pub const WAIT_TRIP_FILES_MS: u32 = 55_000;

/// What an app asks its own engine about trips, vehicles and boards.
#[cfg(not(target_arch = "wasm32"))]
const METHODS: [&str; 12] = [
    "Plan",
    "PlanWalk",
    "Vehicles",
    "Around",
    "Aboard",
    "Refresh",
    "Due",
    "Match",
    "GetTrip",
    "Departures",
    "Identify",
    "Reverse",
];

pub fn requires_live(method: &str) -> bool {
    matches!(method, "Refresh" | "Vehicles" | "Around" | "Aboard")
}

/// Hosts use the same method and freshness policy when starting the session.
#[cfg(not(target_arch = "wasm32"))]
pub(super) fn startup_sessions() -> serde_json::Value {
    let sessions = METHODS.map(|method| {
        let timeout = if method == "Plan" { LOCAL_PLAN_MS } else { LOCAL_QUERY_MS };
        (method.to_string(), serde_json::json!({"live": requires_live(method), "ms": timeout}))
    });
    serde_json::Value::Object(sessions.into_iter().collect())
}
