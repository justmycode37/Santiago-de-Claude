//! Journey walks, as distinct from exploring a station. Only facts about
//! the two ends cross this boundary. Names and coordinates stay with the caller.
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};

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

/// When a walk is asked for (s), and how long it may take.
#[derive(Clone, Copy, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Budget {
    pub time: u32,
    pub limit_s: Option<u32>,
}

/// For a walk from where they are, to a ride that leaves then (ms). Only changes reserve the traveller's extra time (s).
/// No limit and zero (the quickest way, even if late) are different requests.
pub(crate) fn budget(now: f64, departure: Option<f64>, change: bool, last: bool, margin_s: f64) -> Budget {
    let margin = if change { margin_s.max(0.) } else { 0. };
    let left = |at: f64| ((at - now) / 1000. - margin).round().max(0.) as u32;
    Budget { time: (now / 1000.) as u32, limit_s: departure.filter(|_| change || !last).map(left) }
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
