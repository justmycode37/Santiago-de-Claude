//! Recovery keeps the traveller's constraints. A stale search underneath
//! the open journey must never supply that journey's query or live start.
use serde::{Deserialize, Serialize};

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Default, Deserialize)]
#[serde(default, deny_unknown_fields, rename_all = "camelCase")]
pub(super) struct Context {
    owns_query: bool,
    has_destination: bool,
    has_end: bool,
    has_origin: bool,
    has_start: bool,
    live_start: bool,
    onboard: bool,
    started_aboard: bool,
    drop_onboard: bool,
    clear_missing: bool,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct ResolvedContext {
    available: bool,
    reset: bool,
    drop_onboard: bool,
    pin: bool,
    use_end: bool,
}

impl Context {
    pub(super) fn resolve(self) -> ResolvedContext {
        let available = (self.owns_query && self.has_destination) || self.has_end;
        let reset = !self.owns_query && (available || self.clear_missing);
        let drop = reset || (available && self.drop_onboard && self.onboard);
        let pin = available
            && (reset || !self.has_origin)
            && (drop || !self.onboard)
            && !self.started_aboard
            && self.has_start
            && !self.live_start;
        ResolvedContext {
            available,
            reset,
            drop_onboard: drop,
            pin,
            use_end: available && (!self.owns_query || !self.has_destination),
        }
    }
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Default, Deserialize)]
#[serde(default, deny_unknown_fields, rename_all = "camelCase")]
pub(super) struct Recovery {
    now: i64,
    current: Candidate,
    time: Option<i64>,
    arrive_by: bool,
    earlier: bool,
    loading: bool,
    details_over_list: bool,
    aboard_cancelled: bool,
    less_outside: bool,
    max_walk_min: f64,
    alternatives: Vec<Candidate>,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Default, Deserialize)]
#[serde(default, deny_unknown_fields, rename_all = "camelCase")]
struct Candidate {
    dep: i64,
    arr: i64,
    first: Option<i64>,
    transfers: i64,
    cancelled: bool,
    missed: bool,
    left_out: bool,
    aboard: bool,
    walk_s: Option<i32>,
    long_walk: bool,
    outside_ms: Option<u32>,
    same: bool,
    invalid: bool,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize, PartialEq, Eq)]
#[serde(rename_all = "SCREAMING_SNAKE_CASE")]
enum Reason {
    Ended,
    Cancelled,
    Missed,
    LeftOut,
    None,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
enum RecoveryEffect {
    LeaveNow,
    Earlier,
    Route,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct Recovered {
    reason: Reason,
    effect: RecoveryEffect,
    drop_onboard: bool,
    alternative: Option<usize>,
}

impl Candidate {
    fn reason(&self, now: i64) -> Reason {
        if now > self.arr.saturating_add(120) {
            Reason::Ended
        } else if self.cancelled {
            Reason::Cancelled
        } else if self.missed {
            Reason::Missed
        } else if self.left_out {
            Reason::LeftOut
        } else {
            Reason::None
        }
    }
    fn time(&self, arrive_by: bool) -> i128 {
        if arrive_by {
            -i128::from(self.dep)
        } else {
            i128::from(self.arr)
        }
    }
}

impl Recovery {
    pub(super) fn resolve(self) -> Recovered {
        let reason = self.current.reason(self.now);
        let ended = reason == Reason::Ended;
        let disrupted = reason != Reason::None;
        let effect = if ended || (disrupted && !self.arrive_by && self.time.is_some_and(|at| at <= self.now)) {
            RecoveryEffect::LeaveNow
        } else if disrupted
            && self.arrive_by
            && self.time.is_some()
            && self.earlier
            && !self.loading
            && self.details_over_list
        {
            RecoveryEffect::Earlier
        } else {
            RecoveryEffect::Route
        };
        Recovered { reason, effect, drop_onboard: ended || self.aboard_cancelled, alternative: self.alternative(ended) }
    }

    fn alternative(&self, ended: bool) -> Option<usize> {
        let mut walks = None;
        let mut rides: Vec<_> = self
            .alternatives
            .iter()
            .enumerate()
            .filter(|(i, c)| {
                if c.same
                    || c.invalid
                    || c.reason(self.now) != Reason::None
                    || (!c.aboard && c.first.unwrap_or(c.dep) < self.now.saturating_sub(45))
                {
                    return false;
                }
                if let Some(seconds) = c.walk_s {
                    if seconds >= 0 && f64::from(seconds) <= self.max_walk_min * 60. {
                        walks = Some(*i);
                    }
                    return false;
                }
                true
            })
            .collect();
        if rides.is_empty() {
            return walks;
        }
        if rides.iter().any(|(_, c)| !c.long_walk) {
            rides.retain(|(_, c)| !c.long_walk);
        }
        let fits = |c: &Candidate| {
            if self.arrive_by {
                c.arr <= self.current.arr
            } else {
                c.dep >= self.current.dep.saturating_sub(300)
            }
        };
        let bounded = !ended && rides.iter().any(|(_, c)| fits(c));
        if bounded {
            rides.retain(|(_, c)| fits(c));
        }
        let by_departure = bounded && self.arrive_by;
        let &(index, best) =
            rides.iter().min_by_key(|(_, c)| c.time(by_departure) + i128::from(c.transfers.max(0)) * 180)?;
        if !self.less_outside || rides.iter().any(|(_, c)| c.outside_ms.is_none()) {
            return Some(index);
        }
        rides
            .into_iter()
            .filter(|(_, c)| c.time(by_departure) <= best.time(by_departure) + 600)
            .min_by_key(|(_, c)| {
                let extra = if by_departure { 0 } else { (i128::from(best.dep) - i128::from(c.dep)).max(0) };
                (c.time(by_departure) + extra) * 1000 + 2 * i128::from(c.outside_ms.unwrap_or_default())
            })
            .map(|(i, _)| i)
    }
}
