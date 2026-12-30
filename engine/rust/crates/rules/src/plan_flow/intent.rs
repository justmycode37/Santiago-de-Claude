//! Host objects (including geographic provenance, protobuf options and an opaque
//! Choice) stay in the adapter. These instructions project them into a local
//! query. A file grant is always rechecked against the actual assembled message.
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub(super) enum Action {
    Prepare(Trip),
    Choose(Choice),
    Review(Review),
    Replan(Replan),
    Restore(Snapshot),
    Open(Open),
}

impl Action {
    pub(super) fn effect(self) -> Value {
        match self {
            Self::Prepare(q) => q.prepare(),
            Self::Choose(q) => q.choose(),
            Self::Review(q) => json!(q.review()),
            Self::Replan(q) => json!(q.replan()),
            Self::Restore(q) => q.restore(),
            Self::Open(q) => q.open(),
        }
    }
}

#[derive(Default, Deserialize)]
#[serde(default, deny_unknown_fields, rename_all = "camelCase")]
struct Point {
    id: Option<String>,
    positioned: bool,
    public: bool,
    stay_s: i64,
}

impl Point {
    fn station(&self) -> bool {
        self.id
            .as_deref()
            .and_then(|s| s.strip_prefix("st:"))
            .is_some_and(|s| !s.is_empty() && !s.contains(|c: char| c.is_whitespace() || c.is_control()))
    }

    fn project(&self, origin: bool, canonical: bool) -> Value {
        let canonical = canonical && self.station();
        let positioned = self.positioned && !canonical;
        let keep_id = !positioned || (!origin && self.station());
        json!({
            "id": self.id.as_ref().filter(|id| keep_id && !id.is_empty()),
            "positioned": positioned, "exact": origin && canonical,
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
    gone: bool,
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
        if self.gone && !self.joined && !self.following && !self.wanted {
            return "replace";
        }
        if self.visible && self.old && !self.paged {
            return "refresh";
        }
        "keep"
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
        let selected =
            self.shared.as_ref().or_else(|| if self.linked && !self.restoring { None } else { self.best.as_ref() });
        json!({
            "selected": selected,
            "detail": !self.refresh && found,
            "announceChanges": if self.refresh {found || !self.missing}
                else {found || self.linked || (self.restoring && !self.kept)},
            "renew": !self.refresh && self.restoring && found
        })
    }
}
