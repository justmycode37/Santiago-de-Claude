//! Host objects (including geographic provenance, protobuf options and an opaque
//! Choice) stay in the adapter. These instructions project them into a local
//! query. A file grant is always rechecked against the actual assembled message.
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub(super) enum Action {
    Prepare(Trip),
    Launch(Launch),
    Outcome(Outcome),
    Page(Page),
    Choose(Choice),
    Review(Review),
    Replan(Replan),
    Restore(Snapshot),
    Record(Record),
    Open(Open),
    Context(super::recovery::Context),
    Recover(super::recovery::Recovery),
}

impl Action {
    pub(super) fn effect(self) -> Value {
        match self {
            Self::Prepare(q) => q.prepare(),
            Self::Launch(q) => q.launch(),
            Self::Outcome(q) => q.outcome(),
            Self::Page(q) => q.page(),
            Self::Choose(q) => q.choose(),
            Self::Review(q) => json!(q.review()),
            Self::Replan(q) => json!(q.replan()),
            Self::Restore(q) => q.restore(),
            Self::Record(q) => q.record(),
            Self::Open(q) => q.open(),
            Self::Context(q) => q.resolve(),
            Self::Recover(q) => q.resolve(),
        }
    }
}

/// A button can carry a direction or the cursor rendered with a row.
/// A cursor from a different result must never be dispatched.
#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub(super) struct Page {
    earlier: Option<String>,
    later: Option<String>,
    direction: Option<super::Direction>,
    cursor: Option<String>,
}

impl Page {
    fn page(self) -> Value {
        use super::Direction::*;
        for (dir, value) in [(Earlier, self.earlier), (Later, self.later)] {
            let Some(cursor) = value.filter(|v| !v.is_empty()) else { continue };
            if (self.direction.is_some() || self.cursor.is_some())
                && self.direction.is_none_or(|d| d == dir)
                && self.cursor.as_ref().is_none_or(|c| c == &cursor)
            {
                return json!({"cursor":cursor, "earlier":dir == Earlier});
            }
        }
        Value::Null
    }
}

#[derive(Default, Deserialize)]
#[serde(default, deny_unknown_fields, rename_all = "camelCase")]
struct Point {
    id: Option<String>,
    positioned: bool,
    public: bool,
    stay_s: i64,
    exact: Option<bool>,
}

impl Point {
    fn station(&self) -> bool {
        self.id.as_deref().is_some_and(crate::privacy::station)
    }

    fn project(&self, origin: bool, canonical: bool) -> Value {
        let canonical = canonical && self.station();
        let positioned = self.positioned && !canonical;
        let keep_id = !positioned || (!origin && self.station());
        json!({
            "id": self.id.as_ref().filter(|id| keep_id && !id.is_empty()),
            "positioned": positioned, "exact": origin && canonical && (self.positioned || self.exact.unwrap_or(true)),
            "stayS": self.stay_s.clamp(0, i64::from(u32::MAX))
        })
    }
}

#[derive(Default, Deserialize)]
#[serde(default, deny_unknown_fields, rename_all = "camelCase")]
pub(super) struct Trip {
    from: Option<Point>,
    to: Point,
    via: Vec<Point>,
    linked: bool,
    directory: bool,
    onboard: bool,
    next_seq: Option<u32>,
    next_at: Option<f64>,
    now: Option<f64>,
    time: Option<u32>,
    arrive_by: bool,
}

impl Trip {
    fn prepare(self) -> Value {
        // A private via keeps the origin as a position, even if a later attempt
        // can omit that via. Incoming station links use no positions at all.
        let public = |p: &Point| p.station() && (self.linked || p.public);
        let stations = self.from.as_ref().is_some_and(public) && public(&self.to) && self.via.iter().all(public);
        if self.linked && !stations && self.from.as_ref().is_none_or(|p| !p.positioned) {
            return Value::Null;
        }
        let canonical = !self.onboard && (stations || self.directory);
        let via: Vec<_> = self.via.iter().map(|p| p.project(false, canonical)).collect();
        let next = self
            .next_seq
            .filter(|_| self.onboard && self.now.zip(self.next_at).is_some_and(|(now, next)| next >= now - 60.));
        json!({
            "from": self.from.filter(|_| !self.onboard).map(|p| p.project(true, canonical)),
            "to": self.to.project(false, canonical), "via": via, "nextSeq": next,
            "time": self.time, "arriveBy": self.time.is_some() && self.arrive_by
        })
    }
}

#[derive(Default, Deserialize, Serialize)]
#[serde(default, deny_unknown_fields, rename_all = "camelCase")]
struct Preferences {
    window_s: u32,
    less_walking: bool,
    flatter: bool,
    fewer_changes: bool,
    strict_walk: bool,
}

impl Preferences {
    fn ranked(&self) -> bool {
        self.window_s > 0 || self.less_walking || self.flatter || self.fewer_changes
    }
}

#[derive(Default, Deserialize)]
#[serde(default, deny_unknown_fields, rename_all = "camelCase")]
pub(super) struct Choice {
    preferences: Preferences,
    less_outside: bool,
    wanted: Option<String>,
    // Explicit overrides and a bounded search apply even to a saved ride.
    override_preferences: bool,
    after_seq: Option<u32>,
    onboard: bool,
    page: Option<String>,
    shown: bool,
}

impl Choice {
    fn choose(self) -> Value {
        let mut prefs = self.preferences;
        if self.onboard
            || self.after_seq.is_some()
            || (self.wanted.is_some() && !self.override_preferences && prefs.window_s == 0)
        {
            prefs = Preferences::default();
        }
        prefs.strict_walk |= prefs.window_s > 0;
        let page = self.page.filter(|s| !s.is_empty());
        json!({
            "preferences": prefs, "lessOutside": self.less_outside, "wanted": self.wanted,
            "afterSeq": self.after_seq, "page": page, "shown": self.shown && page.is_some()
        })
    }
}

#[derive(Default, Deserialize)]
#[serde(default, deny_unknown_fields, rename_all = "camelCase")]
pub(super) struct Review {
    preferences: Preferences,
    ranked: bool,
    via_count: usize,
    error: Option<String>,
    refused: bool,
    outside: bool,
}

impl Review {
    fn review(self) -> &'static str {
        match self.error {
            Some(message) if message.contains("a via station or place is an end of the journey") => {
                if self.via_count == 1 {
                    "omitVia"
                } else {
                    "viaAtEnd"
                }
            }
            Some(message) if message.contains("two via places in a row") => "adjacentVias",
            Some(_) if self.refused && !self.outside => "noRoute",
            Some(_) => "fail",
            None if !self.ranked && self.preferences.ranked() => "unsupported",
            None => "accept",
        }
    }
}

#[derive(Default, Deserialize)]
#[serde(default, deny_unknown_fields, rename_all = "camelCase")]
pub(super) struct Replan {
    map: bool,
    realtime: bool,
    wanted: bool,
    approximate: bool,
    selected: Option<String>,
    shared: Option<String>,
    blocked: bool,
    failed: bool,
    retryable: bool,
    departures: Vec<f64>,
    now: Option<f64>,
    old: bool,
    paged: bool,
    visible: bool,
    following: bool,
    aboard: bool,
    joined: bool,
}

impl Replan {
    fn replan(self) -> &'static str {
        if self.blocked {
            return "keep";
        }
        if self.map {
            return if self.wanted
                && !self.realtime
                && self.approximate
                && !self.aboard
                && !self.following
                && !self.joined
                && self.selected.is_some()
                && self.selected == self.shared
            {
                "replaceLive"
            } else {
                "keep"
            };
        }
        if self.failed {
            return if self.retryable { "retry" } else { "keep" };
        }
        if self.aboard {
            return "keep";
        }
        if !self.departures.is_empty()
            && self.now.is_some_and(|now| self.departures.iter().all(|t| *t < now))
            && !self.joined
            && !self.following
            && !self.wanted
        {
            return "replace";
        }
        if self.visible && self.old && !self.paged {
            return "refresh";
        }
        "keep"
    }
}

/// Persist a row index only if it can be restored in the same result.
/// The Android snapshot format uses -1 for a direct walk.
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Record {
    list: Vec<super::Row>,
    walk: Option<super::Row>,
    selected: super::Row,
}

impl Record {
    fn record(self) -> Value {
        if let Some(i) = self.list.iter().position(|row| row.same(&self.selected)) {
            return json!(i);
        }
        if self.walk.is_some_and(|walk| walk.same(&self.selected)) {
            return json!(-1);
        }
        Value::Null
    }
}

#[derive(Default, Deserialize)]
#[serde(default, deny_unknown_fields, rename_all = "camelCase")]
pub(super) struct Snapshot {
    list: Vec<String>,
    walk: Option<String>,
    index: Option<i32>,
    selected: Option<String>,
    allowed: bool,
    recorded: bool,
}

impl Snapshot {
    fn restore(self) -> Value {
        let selected = match self.index {
            Some(-1) => self.walk.as_ref(),
            Some(i) => usize::try_from(i).ok().and_then(|i| self.list.get(i)),
            None => self.selected.as_ref().filter(|id| self.list.contains(id) || self.walk.as_ref() == Some(id)),
        };
        json!({"selected":selected,"allowed":selected.is_some() && self.recorded && self.allowed})
    }
}

#[derive(Default, Deserialize)]
#[serde(default, deny_unknown_fields, rename_all = "camelCase")]
pub(super) struct Open {
    shared: Option<String>,
    best: Option<String>,
    linked: bool,
    restoring: bool,
    refresh: bool,
    missing: bool,
    kept: bool,
}

impl Open {
    fn open(self) -> Value {
        let found = self.shared.is_some();
        let selected = self.shared.as_ref().or(if self.linked && !self.restoring { None } else { self.best.as_ref() });
        json!({
            "selected": selected,
            "detail": !self.refresh && found,
            "announceChanges": if self.refresh {found || !self.missing}
                else {found || self.linked || (self.restoring && !self.kept)},
            "renew": !self.refresh && self.restoring && found
        })
    }
}

#[derive(Default, Deserialize)]
#[serde(default, deny_unknown_fields, rename_all = "camelCase")]
pub(super) struct Launch {
    same_query: bool,
    failed: bool,
    idle: bool,
    loading: bool,
    automatic: bool,
    keep: bool,
    announcing: bool,
    better_start: bool,
    following: bool,
    missing_start: bool,
    has_end: bool,
    map_chosen: bool,
    zoom: f64,
    distance_m: Option<f64>,
}

impl Launch {
    fn launch(self) -> Value {
        let retry = self.same_query && (self.failed || self.automatic || self.keep);
        let needed = !self.same_query || self.idle || self.failed || self.better_start;
        let wait = self.following && self.has_end && self.missing_start;
        json!({
            "retry":retry,
            "plan":needed && !wait,
            "announce":!self.automatic || self.failed || (self.loading && self.announcing),
            "mapStart":self.map_chosen && self.zoom >= 11. && self.distance_m.is_some_and(|d| d >= 200.)
        })
    }
}

#[derive(Default, Deserialize)]
#[serde(default, deny_unknown_fields, rename_all = "camelCase")]
pub(super) struct Outcome {
    day: Option<String>,
    valid_from: Option<String>,
    valid_to: Option<String>,
    outside: bool,
    refusal: bool,
    unavailable: bool,
    back: bool,
    no_route: bool,
    following: bool,
    require_live: bool,
    usable: bool,
}

impl Outcome {
    fn outcome(self) -> Value {
        let outside = self.outside
            || self.day.as_ref().is_some_and(|day| {
                self.valid_from.as_ref().is_some_and(|from| !from.is_empty() && day < from)
                    || self.valid_to.as_ref().is_some_and(|to| !to.is_empty() && day > to)
            });
        let restore =
            self.back && !outside && (!self.no_route || self.following || (self.require_live && !self.usable));
        json!({"outside":outside,"restore":restore,"retry":!outside && !self.no_route && !self.refusal && !self.unavailable})
    }
}
