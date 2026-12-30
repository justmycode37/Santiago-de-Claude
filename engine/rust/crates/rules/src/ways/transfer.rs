//! Journey walks, as distinct from exploring a station. Only facts about
//! the two ends cross this boundary. Names and coordinates stay with the caller.
use serde::Deserialize;
use serde_json::{json, Value};

#[derive(Default, Deserialize)]
#[serde(default)]
pub struct End {
    /// Local model for the adjacent ride, if any.
    key: Option<String>,
    platform: bool,
    position: bool,
    edge: bool,
    /// A street point is available if this ride lies outside the chosen model.
    outside: bool,
}

impl End {
    fn model(&self) -> Option<&str> {
        self.key.as_deref().filter(|key| !key.is_empty())
    }

    fn select(&self, key: &str) -> Option<&'static str> {
        if self.model() != Some(key) {
            return self.outside.then_some("outside");
        }
        // A station centre can locate a missing platform approximately,
        // but must never pin someone to a spot along a known platform.
        if self.platform {
            Some(if self.edge && self.position { "spot" } else { "platform" })
        } else {
            self.position.then_some("position")
        }
    }
}

#[derive(Deserialize)]
pub struct Transfer {
    from: End,
    to: End,
}

impl Transfer {
    pub fn select(self) -> Option<Value> {
        // When two stops have different graphs, use the one to board in.
        // Different UICs may also share a graph (e.g. rail and tram).
        let key = self.to.model().or_else(|| self.from.model())?;
        let from = self.from.select(key)?;
        let to = self.to.select(key)?;
        Some(json!({ "key":key, "from":from, "to":to }))
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Path {
    blocked: bool,
    same: bool,
    points: usize,
    relaxed: bool,
    /// The journey can show the router's accessibility warning alongside its directions.
    with_notice: bool,
}

impl Path {
    pub fn choice(self) -> &'static str {
        if self.blocked {
            "closed"
        } else if self.relaxed && !self.with_notice {
            "warning"
        } else if self.same || self.points < 2 {
            "empty"
        } else {
            "walk"
        }
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Street {
    platform: bool,
    gap_m: f64,
    #[serde(default)]
    to_place: bool,
    /// Distance from the engine's endpoint to the current ride, when applicable.
    offset_m: Option<f64>,
    ride_gap_m: Option<f64>,
}

impl Street {
    pub fn link(self) -> Value {
        // Do not send someone back to an obsolete stop before continuing.
        let ride = self.ride_gap_m.filter(|_| self.offset_m.is_some_and(|m| m > 5.));
        let gap = ride.unwrap_or(self.gap_m);
        // Even a very short final link can carry the destination's door.
        json!({"exact":ride.is_some(), "join":!self.platform && (self.to_place || gap >= 2.)})
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Reroute {
    now_s: f64,
    departure_s: Option<f64>,
    change: bool,
    #[serde(default)]
    final_walk: bool,
    #[serde(default)]
    margin_s: f64,
    #[serde(default)]
    inside_s: f64,
}

impl Reroute {
    pub(crate) fn live(now_ms: f64, departure_ms: Option<f64>, change: bool, final_walk: bool, margin_s: f64) -> Value {
        Self {
            now_s: now_ms / 1000.,
            departure_s: departure_ms.map(|t| t / 1000.),
            change,
            final_walk,
            margin_s,
            inside_s: 0.,
        }
        .request()
    }
    pub fn request(self) -> Value {
        // Only changes reserve the traveller's extra time. An absent limit
        // and zero (take the quickest way even if late) are different requests.
        let limit = self.departure_s.filter(|_| self.change || !self.final_walk).map(|dep| {
            let margin = if self.change { self.margin_s.max(0.) } else { 0. };
            (dep - self.now_s - margin - self.inside_s.max(0.)).round().max(0.) as u32
        });
        json!({"time":self.now_s as u32, "limitS":limit})
    }
}

/// A match beside the displayed indoor walk. The caller measures the graph
/// and tracks time on its own monotonic clock. No readings are retained here.
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Indoor {
    now: f64,
    off_since: Option<f64>,
    joined: bool,
    remaining_m: f64,
    /// Absent when the match is on a different floor from the destination.
    end_m: Option<f64>,
    platform_goal: bool,
    on_goal: bool,
    starts_on_goal: bool,
    other_stairs: bool,
    /// Horizontal uncertainty from a step-counting filter, absent for GPS alone.
    sigma: Option<f64>,
    recent: u32,
}

impl Indoor {
    fn patience(&self) -> f64 {
        // Halfway up a different flight of stairs is decisive unless the
        // matcher has already been switching routes repeatedly.
        if self.other_stairs && self.recent <= 3 {
            return 0.;
        }
        if !self.joined {
            return 4.;
        }
        let extra = (5. * f64::from(self.recent.saturating_sub(3))).min(30.);
        let Some(sigma) = self.sigma else { return 3. + extra };
        let wait = (1.2 + 0.4 * (sigma - 6.).max(0.)).min(5.);
        if sigma > 10. {
            (wait + 5. * f64::from(self.recent)).min(30.)
        } else {
            wait + extra
        }
    }

    pub fn next(self) -> Value {
        let reached = self.remaining_m <= 12.;
        let nearby = self.end_m.is_some_and(|d| d < 100.);
        // GPS can drift to the next track. Someone waiting on the right
        // platform can also walk along it without starting another route.
        if (reached && nearby && (self.sigma.is_none() || !self.platform_goal))
            || (self.on_goal && (reached || self.starts_on_goal))
        {
            return json!({"action":"on"});
        }
        if self.end_m.is_some_and(|d| d < 12.) {
            return json!({"action":"on","offSince":self.off_since});
        }
        let since = self.off_since.unwrap_or(self.now);
        let wait = self.patience();
        if wait == 0. {
            return json!({"action":"route","offSince":self.off_since});
        }
        let action = if self.now - since >= wait {
            "route"
        } else if self.joined {
            "on"
        } else {
            "wait"
        };
        json!({"action":action,"offSince":since})
    }
}
