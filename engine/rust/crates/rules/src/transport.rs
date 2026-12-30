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

/// Only these names have a host-callable session-only equivalent. Look it
/// up explicitly. Never derive a remote permission from this mapping.
pub const LOCAL_METHODS: &[(&str, &str)] = &[
    ("Plan", "CachedPlan"),
    ("PlanWalk", "CachedWalk"),
    ("Vehicles", "CachedVehicles"),
    ("Refresh", "CachedRefresh"),
    ("Due", "CachedDue"),
    ("Match", "CachedMatch"),
    ("GetTrip", "CachedGetTrip"),
    ("Departures", "CachedDepartures"),
    ("Identify", "CachedIdentify"),
    ("Reverse", "CachedReverse"),
];

pub fn requires_live(method: &str) -> bool {
    matches!(method, "Refresh" | "Vehicles")
}

/// Hosts use the same method and freshness policy when starting the session.
#[cfg(not(target_arch = "wasm32"))]
pub(super) fn startup_sessions() -> serde_json::Value {
    let sessions = LOCAL_METHODS.iter().map(|&(method, cached)| {
        let timeout = if method == "Plan" { LOCAL_PLAN_MS } else { LOCAL_QUERY_MS };
        (method, serde_json::json!({"name": cached, "live": requires_live(method), "ms": timeout}))
    });
    serde_json::Value::Object(sessions.map(|(k, v)| (k.to_string(), v)).collect())
}

pub fn session_method(name: &str) -> Option<&'static str> {
    LOCAL_METHODS.iter().find_map(|&(rpc, local)| (local == name).then_some(rpc))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn private_names_never_authorize_remote_calls() {
        for &(rpc, name) in LOCAL_METHODS {
            assert_eq!(session_method(name), Some(rpc));
            assert_eq!(session_method(rpc), None);
            assert_eq!(LOCAL_METHODS.iter().filter(|(m, _)| *m == rpc).count(), 1);
        }
        assert_eq!(session_method("CachedSearch"), None);
        assert_eq!(session_method("CachedGetFormation"), None);
    }
}
