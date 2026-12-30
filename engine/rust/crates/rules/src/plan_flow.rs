//! Lifecycle of one planner. Hosts retain the actual query, opaque cursors and cancellable tasks.
//! Result reconciliation works on local row identities, never the request or entire journey payloads.
mod intent;
mod recovery;
use serde::{Deserialize, Serialize};
#[cfg(any(test, feature = "bindings"))]
use serde_json::json;
use serde_json::Value;
use std::collections::{BTreeMap, BTreeSet};

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Copy, Debug, Default, Deserialize, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
enum Phase {
    #[default]
    Idle,
    Planning,
    Ready,
    Replacing,
    Earlier,
    Later,
    Failed,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Copy, Default, Deserialize, Serialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct State {
    id: u32,
    phase: Phase,
    public_trip: bool,
    earlier: bool,
    later: bool,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Copy, Deserialize)]
#[serde(rename_all = "camelCase")]
enum Event {
    Decide,
    Complete,
    Begin,
    Reconcile,
    Current,
    Start,
    Restore,
    Retry,
    Earlier,
    Later,
    Success,
    Failure,
    Cancel,
    Revoke,
    Refresh,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct Question {
    state: Option<State>,
    #[cfg_attr(feature = "bindings", schemars(skip))]
    action: Option<Box<intent::Action>>,
    event: Event,
    #[serde(default)]
    retry: bool,
    /// An explicit restart can discard the list while retaining a retry's file restrictions.
    #[serde(default)]
    reset_list: bool,
    results: Option<Box<Results>>,
    /// Only a matching outstanding operation can settle or revoke a grant.
    id: Option<u32>,
    #[serde(default)]
    allowed: bool,
    #[serde(default)]
    earlier: bool,
    #[serde(default)]
    later: bool,
}

impl State {
    fn pending(&self) -> bool {
        matches!(self.phase, Phase::Planning | Phase::Replacing | Phase::Earlier | Phase::Later)
    }
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize, Clone, Copy)]
#[serde(rename_all = "camelCase")]
enum Effect {
    Ignore,
    PlanLocal,
    Publish,
    Retain,
    Fail,
    Clear,
    Restrict,
    RefreshLocal,
    Current,
    Coverage,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct Reply {
    state: State,
    accepted: bool,
    remote: bool,
    effect: Effect,
    cancel: Option<u32>,
    rows: Option<Reconciled>,
    /// Drop the previous work handle after aborting it, or after it has settled.
    release: bool,
}

impl Question {
    pub fn answer(self) -> Value {
        match self.event {
            Event::Decide => crate::json(self.action.map(|action| action.effect())),
            Event::Reconcile => crate::json(self.results.as_deref().map(Results::reconcile)),
            _ => crate::json(self.transition()),
        }
    }

    fn transition(mut self) -> Option<Reply> {
        let mut s = self.state.unwrap_or_default();
        let before = s;
        // Completion and publication are one transition. A coverage lookup
        // leaves the ticket outstanding and must come back through this gate.
        let mut rows = None;
        if matches!(self.event, Event::Complete) {
            if self.id != Some(s.id) || !s.pending() {
                return Some(Reply {
                    state: s,
                    accepted: false,
                    remote: false,
                    effect: Effect::Ignore,
                    cancel: None,
                    rows: None,
                    release: false,
                });
            }
            let mut result = self.results.take()?;
            result.direction = match s.phase {
                Phase::Earlier => Some(Direction::Earlier),
                Phase::Later => Some(Direction::Later),
                _ => None,
            };
            let reconciled = result.reconcile();
            if result.lookup_coverage && reconciled.check_boundary {
                return Some(Reply {
                    state: s,
                    accepted: true,
                    remote: false,
                    effect: Effect::Coverage,
                    cancel: None,
                    rows: None,
                    release: false,
                });
            }
            self.earlier = reconciled.cursors.earlier.is_some();
            self.later = reconciled.cursors.later.is_some();
            self.event = if reconciled.usable && (result.direction.is_some() || reconciled.sources.best.is_some()) {
                Event::Success
            } else {
                Event::Failure
            };
            rows = Some(reconciled);
        }
        let accepted = self.reduce(&mut s);
        let remote = accepted
            && s.public_trip
            && self.allowed
            && matches!(
                self.event,
                Event::Begin
                    | Event::Start
                    | Event::Restore
                    | Event::Retry
                    | Event::Earlier
                    | Event::Later
                    | Event::Refresh
            );
        let effect = match self.event {
            _ if !accepted => Effect::Ignore,
            Event::Begin | Event::Start | Event::Retry | Event::Earlier | Event::Later => Effect::PlanLocal,
            Event::Restore | Event::Success => Effect::Publish,
            Event::Failure if s.phase == Phase::Ready => Effect::Retain,
            Event::Failure => Effect::Fail,
            Event::Cancel => Effect::Clear,
            Event::Revoke => Effect::Restrict,
            Event::Refresh => Effect::RefreshLocal,
            _ => Effect::Current,
        };
        let cancel = (accepted && before.pending() && s.id != before.id).then_some(before.id);
        let release = cancel.is_some() || matches!(effect, Effect::Publish | Effect::Fail | Effect::Retain);
        Some(Reply { state: if accepted { s } else { before }, accepted, remote, effect, cancel, rows, release })
    }

    fn reduce(&self, s: &mut State) -> bool {
        use Phase::*;
        let event = match self.event {
            Event::Begin if self.retry && s.phase != Idle => Event::Retry,
            Event::Begin => Event::Start,
            event => event,
        };
        match event {
            Event::Decide | Event::Complete | Event::Begin | Event::Reconcile => unreachable!(),
            Event::Current => return self.id == Some(s.id) && s.pending(),
            Event::Start | Event::Restore | Event::Cancel => {
                let Some(id) = s.id.checked_add(1) else { return false };
                *s = State { id, ..State::default() };
                if !matches!(self.event, Event::Cancel) {
                    // A retry without a previous grant can only start locally.
                    s.public_trip = self.allowed && !(matches!(self.event, Event::Begin) && self.retry);
                    s.phase = Planning;
                    if matches!(self.event, Event::Restore) {
                        s.phase = Ready;
                        (s.earlier, s.later) = (self.earlier, self.later);
                    }
                }
            }
            Event::Retry | Event::Earlier | Event::Later => {
                // Failed replacement keeps the visible list. A page cannot overlap another operation.
                s.phase = match event {
                    Event::Retry if self.reset_list && s.phase != Idle => {
                        s.earlier = false;
                        s.later = false;
                        Planning
                    }
                    Event::Retry if matches!(s.phase, Ready | Earlier | Later | Replacing) => Replacing,
                    Event::Retry if matches!(s.phase, Failed | Planning) => Planning,
                    Event::Earlier if s.phase == Ready && s.earlier => Earlier,
                    Event::Later if s.phase == Ready && s.later => Later,
                    _ => return false,
                };
                let Some(id) = s.id.checked_add(1) else { return false };
                s.id = id;
                s.public_trip &= self.allowed;
            }
            Event::Success | Event::Failure => {
                if self.id != Some(s.id) || !s.pending() {
                    return false;
                }
                if matches!(self.event, Event::Success) {
                    if s.phase != Later {
                        s.earlier = self.earlier;
                    }
                    if s.phase != Earlier {
                        s.later = self.later;
                    }
                    s.phase = Ready;
                } else {
                    s.phase = if s.phase == Planning { Failed } else { Ready };
                }
            }
            Event::Revoke => {
                if self.id != Some(s.id) || s.phase == Idle {
                    return false;
                }
                s.public_trip = false;
            }
            // A temporary selection (onboard, joined or privately restored) can only narrow a grant.
            Event::Refresh => return matches!(s.phase, Ready | Earlier | Later),
        }
        true
    }
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Row {
    id: String,
    #[serde(default)]
    rides: String,
    dep: i64,
    #[serde(default)]
    arr: i64,
    #[serde(default)]
    transfers: i64,
    #[serde(default)]
    missed: bool,
    #[serde(default)]
    cancelled: bool,
    #[serde(default)]
    walk: bool,
    /// A Swiss calendar day supplied by the host for checking timetable coverage.
    day: Option<String>,
}

impl Row {
    fn same(&self, other: &Self) -> bool {
        self.id == other.id || (self.walk && other.walk) || (!self.rides.is_empty() && self.rides == other.rides)
    }
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Copy, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
enum Direction {
    Earlier,
    Later,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Default, Deserialize, Serialize)]
#[serde(rename_all = "camelCase", default, deny_unknown_fields)]
struct Cursors {
    earlier: Option<String>,
    later: Option<String>,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Default, Deserialize)]
#[serde(rename_all = "camelCase", default, deny_unknown_fields)]
struct Results {
    cursors: Cursors,
    previous_cursors: Cursors,
    lookup_coverage: bool,
    previous: Vec<Row>,
    incoming: Vec<Row>,
    /// Absent for an already chosen list, or a refused page with no new choice.
    offers: Option<Vec<String>>,
    shown: Vec<String>,
    direction: Option<Direction>,
    best: Option<String>,
    wanted: Option<String>,
    previous_best: Option<String>,
    previous_wanted: Option<String>,
    selected: Option<Row>,
    aboard: bool,
    arrive_by: bool,
    follow_wanted: bool,
    require_live: bool,
    realtime: bool,
    aliases: BTreeMap<String, String>,
    valid_from: Option<String>,
    valid_to: Option<String>,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct Reconciled {
    cursors: Cursors,
    use_incoming_choice: bool,
    usable: bool,
    sources: Sources,
    // Selection IDs also key the native timelines and saved deep links.
    kept: Option<String>,
    selected: Option<String>,
    aliases: BTreeMap<String, String>,
    moved: BTreeMap<String, String>,
    added: usize,
    check_boundary: bool,
    boundary: Option<String>,
}

/// Offsets into the host's previous rows, then incoming rows, then the selected
/// journey (if any). Unlike an ID, an offset identifies the exact version of a
/// journey, including a walk kept across pages or a ride already in progress.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize)]
struct Sources {
    list: Vec<usize>,
    walk: Option<usize>,
    best: Option<usize>,
    shared: Option<usize>,
    kept: Option<usize>,
    selected: Option<usize>,
}

impl Results {
    fn reconcile(&self) -> Reconciled {
        let page = self.direction.is_some();
        let all: Vec<_> = self.previous.iter().chain(&self.incoming).chain(&self.selected).collect();
        let prev = 0..self.previous.len();
        let next = prev.end..prev.end + self.incoming.len();
        let selected = self.selected.as_ref().map(|_| next.end);
        let old = || prev.clone().filter(|&i| !all[i].walk);
        let fresh = || next.clone().filter(|&i| !all[i].walk);
        let walk = if page { prev.clone() } else { next.clone() }.find(|&i| all[i].walk);

        // An incoming ride has the latest times, but paging never replaces the original direct walk.
        let mut by_id = BTreeMap::new();
        if page {
            by_id.extend(old().map(|i| (&all[i].id, i)));
        }
        by_id.extend(fresh().map(|i| (&all[i].id, i)));
        if let Some(i) = walk {
            by_id.insert(&all[i].id, i);
        }
        let lookup = |id: &String| by_id.get(id).copied();
        let mut list: Vec<_> = match &self.offers {
            Some(offers) => offers.iter().filter_map(lookup).collect(),
            None if page => old().map(|i| by_id[&all[i].id]).collect(),
            None => fresh().map(|i| by_id[&all[i].id]).collect(),
        };
        // Repeated offers resolve to the latest version once, at their first position.
        let mut seen = BTreeSet::new();
        list.retain(|i| seen.insert(*i));
        let best = self.best.as_ref().and_then(lookup).or_else(|| self.previous_best.as_ref().and_then(lookup));
        // Locally refined station walks can invalidate the engine's first choice.
        let preferred = best.and_then(|i| {
            if !all[i].missed {
                return Some(i);
            }
            list.iter()
                .copied()
                .filter(|&j| !all[j].missed && !all[j].cancelled)
                .min_by_key(|&j| {
                    let r = all[j];
                    let time = if self.arrive_by { -i128::from(r.dep) } else { i128::from(r.arr) };
                    time + i128::from(r.transfers.max(0)) * 180
                })
                .or(Some(i))
        });
        let shared = self.wanted.as_ref().and_then(lookup).or_else(|| self.previous_wanted.as_ref().and_then(lookup));
        let wanted = shared.filter(|_| self.follow_wanted);
        let mut sort = false;
        if page {
            // Preserve rows kept by a previous refresh and the one on screen, even if the engine drops them.
            let shown: BTreeSet<_> = self.shown.iter().collect();
            for i in old() {
                let row = all[i];
                let candidate = by_id[&row.id];
                if (!shown.contains(&row.id) || selected.is_some_and(|s| all[s].same(row)))
                    && !list.iter().any(|&j| all[j].same(row) || all[j].same(all[candidate]))
                {
                    list.push(candidate);
                    sort = true;
                }
            }
        }
        let kept = wanted.or_else(|| {
            let i = selected?;
            if self.aboard {
                return Some(i);
            }
            if all[i].walk {
                return walk;
            }
            if let Some(found) = list.iter().copied().find(|&j| all[j].same(all[i])) {
                return Some(found);
            }
            if !page {
                list.push(i);
                sort = true;
            }
            Some(i)
        });
        if sort {
            list.sort_by_key(|&i| all[i].dep);
        }

        let visible = || list.iter().copied().chain(walk).map(|i| all[i]);
        let mut moved = BTreeMap::new();
        for row in &self.previous {
            if let Some(next) = visible().find(|j| j.same(row)) {
                if next.id != row.id {
                    moved.insert(row.id.clone(), next.id.clone());
                }
            }
        }
        if let (Some(row), Some(found)) = (&self.selected, wanted.map(|i| all[i])) {
            if !page && row.id != found.id {
                moved.insert(row.id.clone(), found.id.clone());
            }
        }
        let mut aliases = moved.clone();
        for (id, was) in &self.aliases {
            let target = moved.get(was).unwrap_or(was);
            if id != target && visible().any(|j| j.id == *target) && !visible().any(|j| j.id == *id) {
                aliases.insert(id.clone(), target.clone());
            }
        }
        let added = list.iter().filter(|&&j| !old().any(|i| all[j].same(all[i]))).count();
        let earlier = self.direction == Some(Direction::Earlier);
        let edge =
            if earlier { old().min_by_key(|&i| all[i].dep) } else { old().max_by_key(|&i| all[i].dep) }.map(|i| all[i]);
        let check_boundary = page && added == 0 && edge.is_some();
        let boundary = if check_boundary {
            let day = edge.and_then(|r| r.day.as_ref());
            let limit = if earlier { &self.valid_from } else { &self.valid_to };
            limit.as_ref().filter(|limit| {
                chrono::NaiveDate::parse_from_str(limit, "%Y-%m-%d").is_ok()
                    && day.is_some_and(|d| if earlier { d <= limit } else { d >= limit })
            })
        } else {
            None
        };
        let resolve = |direction| {
            let source = if page && self.direction != Some(direction) {
                &self.previous_cursors
            } else if boundary.is_some() {
                return None;
            } else {
                &self.cursors
            };
            let value = if direction == Direction::Earlier { &source.earlier } else { &source.later };
            value.as_ref().filter(|s| !s.is_empty()).cloned()
        };
        Reconciled {
            cursors: Cursors { earlier: resolve(Direction::Earlier), later: resolve(Direction::Later) },
            use_incoming_choice: self.offers.is_some(),
            // A map refresh cannot replace a visible itinerary with guessed walks or a different trip.
            usable: !self.require_live || (self.realtime && shared.is_some()),
            sources: Sources { list, walk, best, shared, kept, selected: kept.or(preferred) },
            kept: kept.map(|i| all[i].id.clone()),
            selected: kept.or(preferred).map(|i| all[i].id.clone()),
            aliases,
            moved,
            added,
            check_boundary,
            boundary: boundary.cloned(),
        }
    }
}

#[cfg(feature = "bindings")]
pub(super) fn schema() -> Value {
    use schemars::schema_for;
    json!({
        "input": schema_for!(Question),
        "output": schema_for!(Reply),
        "reconciled": schema_for!(Reconciled),
        "intent": schema_for!(intent::Action),
        "actions": {
            "prepare": schema_for!(Option<intent::Prepared>),
            "launch": schema_for!(intent::Start),
            "outcome": schema_for!(intent::OutcomeDecision),
            "page": schema_for!(Option<intent::PageRequest>),
            "choose": schema_for!(intent::Chosen),
            "review": schema_for!(intent::ReviewDecision),
            "replan": schema_for!(intent::ReplanDecision),
            "restore": schema_for!(intent::Restored),
            "record": schema_for!(Option<i32>),
            "open": schema_for!(intent::Opened),
            "context": schema_for!(recovery::ResolvedContext),
            "recover": schema_for!(recovery::Recovered),
        },
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[cfg(feature = "bindings")]
    #[test]
    fn every_intent_has_a_reply_schema() {
        let contract = schema();
        let actions = contract["actions"].as_object().unwrap();
        let variants = contract["intent"]["oneOf"].as_array().unwrap();
        assert_eq!(variants.len(), actions.len());
        for variant in variants {
            let name = variant["required"][0].as_str().unwrap();
            assert!(actions.contains_key(name), "missing reply for {name}");
        }
        assert!(contract["input"]["properties"].get("action").is_none());
        assert_eq!(contract["output"]["properties"]["release"]["type"], "boolean");
    }

    struct Trace(Value);

    impl Trace {
        fn step(&mut self, mut q: Value, accepted: bool, remote: bool) -> u32 {
            q["state"] = self.0.clone();
            let response = crate::answer(&json!({"plan-flow":q}).to_string());
            let answer: Value = serde_json::from_str(&response).unwrap();
            let out = &answer["is"];
            assert_eq!(out["accepted"], accepted, "{q} -> {response}");
            assert_eq!(out["remote"], remote, "{q} -> {response}");
            if !accepted && !self.0.is_null() {
                assert_eq!(self.0, out["state"]);
            }
            self.0 = out["state"].clone();
            self.0["id"].as_u64().unwrap() as u32
        }
    }

    #[test]
    fn cancellation_and_new_trip_discard_late_success_failure_and_revocation() {
        let mut t = Trace(Value::Null);
        let first = t.step(json!({"event":"start","allowed":true}), true, true);
        t.step(json!({"event":"cancel"}), true, false);
        t.step(json!({"event":"retry","allowed":true}), false, false);
        t.step(json!({"event":"success","id":first}), false, false);
        let next = t.step(json!({"event":"start","allowed":true}), true, true);
        for event in ["failure", "success", "revoke"] {
            t.step(json!({"event":event,"id":first}), false, false);
        }
        t.step(json!({"event":"success","id":next}), true, false);
        t.step(json!({"event":"success","id":next}), false, false);
        t.step(json!({"event":"refresh","allowed":false}), true, false);
        t.step(json!({"event":"refresh","allowed":true}), true, true);
    }

    #[test]
    fn page_failure_keeps_both_cursors_but_cannot_restore_permission() {
        let mut t = Trace(Value::Null);
        t.step(json!({"event":"restore","allowed":true,"earlier":true,"later":true}), true, true);
        let page = t.step(json!({"event":"earlier"}), true, false);
        t.step(json!({"event":"later","allowed":true}), false, false);
        t.step(json!({"event":"failure","id":page}), true, false);
        let next = t.step(json!({"event":"earlier","allowed":true}), true, false);
        t.step(json!({"event":"success","id":next}), true, false);
        t.step(json!({"event":"earlier","allowed":true}), false, false);
        let later = t.step(json!({"event":"later","allowed":true}), true, false);
        let retry = t.step(json!({"event":"retry","allowed":true}), true, false);
        t.step(json!({"event":"success","id":later}), false, false);
        t.step(json!({"event":"failure","id":retry}), true, false);
        t.step(json!({"event":"refresh","allowed":true}), true, false);
        t.step(json!({"event":"later","allowed":true}), true, false);
    }

    #[test]
    fn denied_via_or_saved_query_stays_local_after_retry_and_selection_change() {
        for initial in [false, true] {
            let mut t = Trace(Value::Null);
            let id = t.step(json!({"event":"start","allowed":initial}), true, initial);
            if initial {
                t.step(json!({"event":"revoke","id":id}), true, false);
            }
            t.step(json!({"event":"failure","id":id}), true, false);
            t.step(json!({"event":"refresh","allowed":true}), false, false);
            let retry = t.step(json!({"event":"retry","allowed":true}), true, false);
            t.step(json!({"event":"success","id":retry,"later":true}), true, false);
            t.step(json!({"event":"refresh","allowed":true}), true, false);
            t.step(json!({"event":"later","allowed":true}), true, false);
            t.step(json!({"event":"start","allowed":true}), true, true);
        }
    }

    #[test]
    fn absent_capability_or_ticket_never_authorizes_dispatch() {
        let mut t = Trace(Value::Null);
        t.step(json!({"event":"start"}), true, false);
        t.step(json!({"event":"success"}), false, false);
        t.step(json!({"event":"later","allowed":true}), false, false);
        t.0["id"] = json!(u32::MAX);
        t.step(json!({"event":"start","allowed":true}), false, false);
    }

    fn rows(q: Value) -> Value {
        let input = json!({"plan-flow": {"event":"reconcile","results":q}});
        let answer: Value = serde_json::from_str(&crate::answer(&input.to_string())).unwrap();
        assert!(answer["is"].is_object(), "{input} -> {answer}");
        answer["is"].clone()
    }

    #[test]
    fn a_late_page_cannot_settle_a_retry_or_reopen_a_private_trip() {
        let mut t = Trace(Value::Null);
        let id = t.step(json!({"event":"begin","retry":true,"allowed":true}), true, false);
        t.step(json!({"event":"success","id":id,"later":true}), true, false);
        let page = t.step(json!({"event":"later","allowed":true}), true, false);
        t.step(json!({"event":"current","id":page}), true, false);
        let retry = t.step(json!({"event":"begin","retry":true,"allowed":true}), true, false);
        t.step(json!({"event":"current","id":page}), false, false);
        t.step(json!({"event":"success","id":page}), false, false);
        t.step(json!({"event":"failure","id":retry}), true, false);
        t.step(json!({"event":"current","id":retry}), false, false);
        t.step(json!({"event":"later","allowed":true}), true, false);
    }

    #[test]
    fn page_preserves_unknown_rides_and_direct_walk_and_retargets_old_links() {
        let result = rows(json!({
            "direction":"later", "previousCursors":{"earlier":"e"},"cursors":{"later":"l"},
            "previous":[{"id":"kept","dep":10},{"id":"old","dep":20,"rides":"X"},
                        {"id":"gone","dep":30},{"id":"foot","dep":5,"walk":true,"transfers":-1}],
            "aliases":{"original":"old","stale":"gone"},
            "shown":["old","gone"],"selected":{"id":"old","dep":20,"rides":"X"},
            "incoming":[{"id":"new","dep":22,"rides":"X"},{"id":"later","dep":50},
                        {"id":"other-walk","dep":1,"walk":true}],
            "offers":["new","missing","later"],"best":"later","wanted":"new"
        }));
        // The retained row, replacement and later train come from the previous and incoming batches.
        assert_eq!(result["sources"], json!({"list":[0,4,5],"walk":3,"best":5,"shared":4,"kept":4,"selected":4}));
        assert_eq!(result["selected"], "new");
        assert_eq!(result["aliases"], json!({"old":"new","original":"new"}));
        assert_eq!(result["added"], 1);
        assert_eq!(result["cursors"], json!({"earlier":"e","later":"l"}));
    }

    #[test]
    fn earlier_page_uses_latest_train_but_preserves_original_walk_even_with_identical_ids() {
        let q = json!({"direction":"earlier",
            "previous":[{"id":"train","dep":100},{"id":"walk","walk":true,"dep":80}],
            "incoming":[{"id":"train","dep":120},{"id":"walk","walk":true,"dep":60}],
            "offers":["train","train"],"previousBest":"train","wanted":"walk",
            "selected":{"id":"train","dep":100}});
        assert_eq!(rows(q.clone())["sources"], json!({"list":[2],"walk":1,"best":2,"shared":1,"kept":2,"selected":2}));
        let mut aboard = q;
        aboard["aboard"] = json!(true);
        assert_eq!(rows(aboard)["sources"]["kept"], 4);
    }

    #[test]
    fn refresh_keeps_a_departed_ride_but_replaces_a_walk_and_leaves_onboard_separate() {
        let mut q = json!({"incoming":[{"id":"next","dep":40},{"id":"walk","dep":2,"walk":true}],
                           "best":"next","selected":{"id":"left","dep":20}});
        assert_eq!(rows(q.clone())["sources"]["list"], json!([2, 0]));
        q["aboard"] = json!(true);
        let aboard = rows(q.clone());
        assert_eq!(aboard["selected"], "left");
        assert_eq!(aboard["sources"]["list"], json!([0]));
        assert_eq!(aboard["sources"]["kept"], 2);
        q["aboard"] = json!(false);
        q["selected"] = json!({"id":"before","walk":true,"dep":1});
        q["previous"] = json!([q["selected"]]);
        assert_eq!(rows(q.clone())["aliases"], json!({"before":"walk"}));
        assert_eq!(rows(q.clone())["selected"], "walk");
        q["incoming"].as_array_mut().unwrap().pop();
        let gone = rows(q);
        assert!(gone["kept"].is_null());
        assert_eq!(gone["selected"], "next");
    }

    #[test]
    fn repeated_rides_only_end_the_requested_direction_at_a_confirmed_boundary() {
        let mut q = json!({"direction":"earlier","validFrom":"2026-12-01",
            "previousCursors":{"later":"l"},"cursors":{"earlier":"e"},
            "previous":[{"id":"old","dep":10,"day":"2026-12-01","rides":"X"}],
            "shown":["old"],"incoming":[{"id":"live","dep":15,"rides":"X"}],"offers":["live"]});
        let end = rows(q.clone());
        assert_eq!(end["added"], 0);
        assert_eq!(end["cursors"], json!({"earlier":null,"later":"l"}));
        assert_eq!(end["boundary"], "2026-12-01");
        q["validFrom"] = json!("2026-11-30");
        assert!(rows(q.clone())["boundary"].is_null());
        q["validFrom"] = json!("2026-12-01");
        q["incoming"][0]["rides"] = json!("Y");
        let fresh = rows(q);
        assert_eq!(fresh["checkBoundary"], false);
        assert_eq!(fresh["cursors"]["earlier"], "e");
    }

    #[test]
    fn engine_order_and_shared_selection_survive_a_local_missed_change() {
        let mut q = json!({"incoming":[{"id":"best","dep":10,"missed":true},
            {"id":"direct","dep":20,"arr":900},{"id":"change","dep":80,"arr":700,"transfers":1},
            {"id":"cancelled","dep":90,"arr":100,"cancelled":true}],
            "offers":["change","direct","cancelled","best"],"best":"best","wanted":"best"});
        let depart = rows(q.clone());
        assert_eq!(depart["sources"]["list"], json!([2, 1, 3, 0]));
        assert_eq!(depart["selected"], "change");
        q["arriveBy"] = json!(true);
        assert_eq!(rows(q.clone())["selected"], "direct");
        q["followWanted"] = json!(true);
        assert_eq!(rows(q)["selected"], "best");
    }

    #[test]
    fn a_map_refresh_needs_live_data_and_the_requested_ride() {
        let mut q = json!({"requireLive":true, "incoming":[{"id":"ride","dep":1}], "wanted":"ride"});
        assert_eq!(rows(q.clone())["usable"], false);
        q["realtime"] = json!(true);
        assert_eq!(rows(q.clone())["usable"], true);
        q["wanted"] = json!("other");
        assert_eq!(rows(q)["usable"], false);
    }

    #[test]
    fn discovering_the_missing_link_on_a_page_does_not_rename_the_previous_selection() {
        let result = rows(json!({"direction":"later","followWanted":true,"wanted":"found",
            "selected":{"id":"original","dep":0}, "previous":[{"id":"original","dep":0}],
            "incoming":[{"id":"found","dep":10}], "offers":["original","found"]}));
        assert_eq!(result["selected"], "found");
        assert_eq!(result["aliases"], json!({}));
    }
}

#[cfg(test)]
mod planner_tests {
    use super::*;

    fn run(event: Value) -> Value {
        let response: Value = serde_json::from_str(&crate::answer(&json!({"plan-flow":event}).to_string())).unwrap();
        assert!(response.get("wrong").is_none(), "{event} -> {response}");
        response["is"].clone()
    }

    fn decide(action: Value) -> Value {
        run(json!({"event":"decide", "action":action}))
    }

    #[test]
    fn private_via_keeps_the_boarding_position_and_link_never_needs_coordinates() {
        let mut trip = json!({
            "from":{"id":"st:A","positioned":true,"public":true},
            "to":{"id":"st:B","positioned":true,"public":true},
            "via":[{"id":"st:V","positioned":true,"stayS":-5}],
            "arriveBy":true
        });
        let private = decide(json!({"prepare":trip}));
        assert!(private["from"]["id"].is_null());
        assert_eq!(private["from"]["positioned"], true);
        assert_eq!(private["to"]["id"], "st:B");
        assert_eq!(private["via"][0]["stayS"], 0);
        assert_eq!(private["arriveBy"], false);
        trip["linked"] = json!(true);
        trip["time"] = json!(42);
        let link = decide(json!({"prepare":trip}));
        assert_eq!(link["arriveBy"], true);
        assert_eq!(link["from"]["id"], "st:A");
        assert_eq!(link["from"]["exact"], true);
        for point in [&link["from"], &link["to"], &link["via"][0]] {
            assert_eq!(point["positioned"], false);
        }
        trip["to"]["id"] = json!("address:home");
        assert_eq!(decide(json!({"prepare":trip}))["from"]["positioned"], true);
        trip["from"]["positioned"] = json!(false);
        assert!(decide(json!({"prepare":trip})).is_null());
        trip["linked"] = json!(false);
        assert!(decide(json!({"prepare":trip}))["to"]["id"].is_null());
    }

    #[test]
    fn bounded_wanted_walk_and_page_preserve_the_opaque_choice() {
        let mut choice = json!({"lessOutside":true,"preferences":{"lessWalking":true},"wanted":"","shown":true});
        let lookup = decide(json!({"choose":choice}));
        assert_eq!(lookup["wanted"], "");
        assert_eq!(lookup["preferences"]["lessWalking"], false);
        assert_eq!(lookup["shown"], false);
        choice["page"] = json!("cursor");
        choice["preferences"]["windowS"] = json!(1800);
        let page = decide(json!({"choose":choice}));
        assert_eq!(page["shown"], true);
        assert_eq!(page["preferences"]["strictWalk"], true);
        assert_eq!(page["preferences"]["lessWalking"], true);
        assert_eq!(decide(json!({"review":{"preferences":page["preferences"]}})), "unsupported");
        assert_eq!(decide(json!({"review":{"preferences":page["preferences"],"ranked":true}})), "accept");
    }

    #[test]
    fn a_via_can_be_omitted_once_and_out_of_range_is_never_empty() {
        let error = "engine: a via station or place is an end of the journey";
        for (n, effect) in [(1, "omitVia"), (0, "viaAtEnd"), (2, "viaAtEnd")] {
            assert_eq!(decide(json!({"review":{"error":error,"viaCount":n,"refused":true}})), effect);
        }
        assert_eq!(decide(json!({"review":{"error":"two via places in a row","refused":true}})), "adjacentVias");
        assert_eq!(decide(json!({"review":{"error":"","refused":true}})), "noRoute");
        assert_eq!(decide(json!({"review":{"error":"","refused":true,"outside":true}})), "fail");
    }

    #[test]
    fn settle_claims_the_page_direction_and_coverage_never_owns_a_second_ticket() {
        let start = run(json!({"event":"begin","allowed":true}));
        assert_eq!(start["effect"], "planLocal");
        assert_eq!(start["release"], false);
        let first = run(json!({"event":"complete","state":start["state"],"id":1,"results":{
            "incoming":[{"id":"x","dep":20}], "best":"x","cursors":{"earlier":"a","later":"b"}
        }}));
        assert_eq!(first["effect"], "publish");
        assert_eq!(first["release"], true);
        let page = run(json!({"event":"earlier","state":first["state"]}));
        let mut finish = json!({"event":"complete","state":page["state"],"id":2,"results":{
            "previous":[{"id":"x","dep":20,"day":"2027-01-03"}], "previousBest":"x",
            "direction":"later", "previousCursors":{"earlier":"a","later":"b"},
            "cursors":{"earlier":"new","later":"wrong"}, "lookupCoverage":true
        }});
        let deferred = run(finish.clone());
        assert_eq!(deferred["effect"], "coverage");
        assert_eq!(deferred["release"], false);
        assert_eq!(deferred["state"], page["state"]);
        finish["results"]["lookupCoverage"] = json!(false);
        finish["results"]["validFrom"] = json!("2027-01-03");
        let done = run(finish.clone());
        assert_eq!(done["rows"]["cursors"], json!({"earlier":null,"later":"b"}));
        assert_eq!(done["state"]["earlier"], false);
        let retry = run(json!({"event":"begin","state":deferred["state"],"allowed":true,"retry":true}));
        assert_eq!(retry["cancel"], 2);
        assert_eq!(retry["release"], true);
        assert_eq!(retry["remote"], false);
        finish["state"] = retry["state"].clone();
        let ignored = run(finish);
        assert_eq!(ignored["effect"], "ignore");
        assert_eq!(ignored["release"], false);
        let stale = run(json!({"event":"complete","state":retry["state"],"id":3,"results":{
            "incoming":[{"id":"x","dep":30}],"best":"x","requireLive":true,"wanted":"x"
        }}));
        assert_eq!(stale["effect"], "retain");
        assert_eq!(stale["release"], true);
        assert_eq!(stale["state"]["earlier"], true);
        assert_eq!(stale["state"]["later"], true);
    }

    #[test]
    fn restore_requires_a_real_selection_and_a_fresh_grant() {
        let mut snapshot = json!({"list":["a"],"index":-1,"walk":"foot","recorded":true,"allowed":true});
        let mut record = json!({"list":[{"id":"a","dep":1,"rides":"service"}],
            "walk":{"id":"foot","dep":1},"selected":{"id":"changed","dep":3,"rides":"service"}});
        assert_eq!(decide(json!({"record":record})), 0);
        record["selected"] = json!({"id":"foot","dep":1});
        assert_eq!(decide(json!({"record":record})), -1);
        record["selected"] = json!({"id":"unrelated","dep":1});
        assert!(decide(json!({"record":record})).is_null());
        assert_eq!(decide(json!({"restore":snapshot})), json!({"selected":"foot","allowed":true}));
        snapshot["index"] = json!(1);
        assert_eq!(decide(json!({"restore":snapshot})), json!({"selected":null,"allowed":false}));
        snapshot["index"] = json!(0);
        snapshot["allowed"] = json!(false);
        assert_eq!(decide(json!({"restore":snapshot})), json!({"selected":"a","allowed":false}));
        assert!(decide(json!({"open":{"linked":true,"best":"a"}}))["selected"].is_null());
        assert_eq!(decide(json!({"open":{"restoring":true,"best":"a"}}))["selected"], "a");
    }

    #[test]
    fn replan_requires_matching_estimated_rides_and_respects_manual_pages() {
        let mut map = json!({"map":true,"wanted":true,"selected":"x","shared":"x","approximate":true});
        assert_eq!(decide(json!({"replan":map})), "replaceLive");
        for key in ["blocked", "realtime", "following", "aboard", "joined"] {
            map[key] = json!(true);
            assert_eq!(decide(json!({"replan":map})), "keep");
            map[key] = json!(false);
        }
        map["selected"] = json!("y");
        assert_eq!(decide(json!({"replan":map})), "keep");
        assert_eq!(decide(json!({"replan":{"old":true,"visible":true}})), "refresh");
        assert_eq!(decide(json!({"replan":{"old":true,"visible":true,"paged":true}})), "keep");
        for (at, seq) in [(39, Value::Null), (40, json!(3))] {
            assert_eq!(decide(json!({"prepare":{"onboard":true,"nextSeq":3,"nextAt":at,"now":100}}))["nextSeq"], seq);
        }
    }
    #[test]
    fn recovery_obeys_the_open_trips_time_and_rejects_a_foreign_start() {
        let reset = decide(json!({"context":{"hasEnd":true,"hasStart":true,"liveStart":true,
            "hasDestination":true,"hasOrigin":true,"onboard":true}}));
        assert_eq!(reset, json!({"available":true,"dropOnboard":true,"pin":false,"reset":true,"useEnd":true}));
        let mut input = json!({"current":{"dep":200,"arr":600,"missed":true},"time":220,
            "now":201,"earlier":true,"detailsOverList":true});
        assert_eq!(decide(json!({"recover":input}))["effect"], "route");
        input["now"] = json!(220);
        assert_eq!(decide(json!({"recover":input}))["effect"], "leaveNow");
        input["arriveBy"] = json!(true);
        assert_eq!(decide(json!({"recover":input}))["effect"], "earlier");
        input["now"] = json!(721);
        let expired = decide(json!({"recover":input}));
        assert_eq!(expired["effect"], "leaveNow");
        assert_eq!(expired["dropOnboard"], true);
    }

    #[test]
    fn recovery_reasons_keep_their_wire_case_and_precedence() {
        let mut current = json!({"dep":100,"arr":200,"leftOut":true,"cancelled":true,"missed":true});
        for (key, expected) in [("cancelled", "CANCELLED"), ("missed", "MISSED"), ("leftOut", "LEFT_OUT")] {
            let reply = decide(json!({"recover":{"current":current,"now":120}}));
            assert_eq!(reply["reason"], expected);
            current[key] = json!(false);
        }
        assert_eq!(decide(json!({"recover":{"current":current,"now":320}}))["reason"], "NONE");
        assert_eq!(decide(json!({"recover":{"current":current,"now":321}}))["reason"], "ENDED");
    }

    #[test]
    fn alternatives_respect_outdoor_preference_and_departure_grace_for_walks() {
        let mut input = json!({"current":{"dep":100,"arr":610,"cancelled":true},"now":100,
        "maxWalkMin":20,"alternatives":[
            {"dep":200,"arr":800,"outsideMs":500000},
            {"dep":250,"arr":980,"outsideMs":120000},
            {"dep":300,"arr":1500,"outsideMs":0}
        ]});
        assert_eq!(decide(json!({"recover":input}))["alternative"], 0);
        input["lessOutside"] = json!(true);
        assert_eq!(decide(json!({"recover":input}))["alternative"], 1);
        input["alternatives"] = json!([{"dep":54,"arr":600,"walkS":546}]);
        assert!(decide(json!({"recover":input}))["alternative"].is_null());
        input["alternatives"][0]["dep"] = json!(55);
        assert_eq!(decide(json!({"recover":input}))["alternative"], 0);
    }

    #[test]
    fn cursors_and_departures_must_belong_to_a_valid_page() {
        let page = decide(json!({"page":{"earlier":"e","later":"l","cursor":"e"}}));
        assert_eq!(page, json!({"earlier":true,"cursor":"e"}));
        assert!(decide(json!({"page":{"earlier":"e","cursor":"old"}})).is_null());
        assert!(decide(json!({"page":{"later":"","direction":"later"}})).is_null());
        assert_eq!(decide(json!({"replan":{"departures":[10,20],"now":20}})), "keep");
        assert_eq!(decide(json!({"replan":{"departures":[10,20],"now":21}})), "replace");
        assert_eq!(decide(json!({"replan":{"departures":[10,20],"now":21,"wanted":true}})), "keep");
    }

    #[test]
    fn explicit_restart_drops_old_pages_but_never_widens_a_retry_grant() {
        let old = run(json!({"event":"restore","allowed":false,"later":true}));
        let next = run(json!({"event":"begin","state":old["state"],"retry":true,"resetList":true,"allowed":true}));
        assert_eq!(next["remote"], false);
        assert_eq!(next["state"]["later"], false);
        let empty = run(json!({"event":"complete","state":next["state"],"id":2,"results":{}}));
        assert_eq!(empty["effect"], "fail");
        assert_eq!(empty["release"], true);
    }

    #[test]
    fn launch_obeys_following_and_never_uses_an_unselected_map_center() {
        let mut q = json!({"sameQuery":true,"automatic":true,"keep":true,"loading":true,
            "announcing":true,"betterStart":true,"hasEnd":true,"missingStart":true,"following":true,
            "zoom":11,"distanceM":200});
        assert_eq!(decide(json!({"launch":q})), json!({"plan":false,"retry":true,"announce":true,"mapStart":false}));
        q["following"] = json!(false);
        q["mapChosen"] = json!(true);
        let found = decide(json!({"launch":q}));
        assert_eq!(found["mapStart"], true);
        assert_eq!(found["plan"], true);
        q["distanceM"] = json!(199.99);
        assert_eq!(decide(json!({"launch":q}))["mapStart"], false);
    }

    #[test]
    fn failed_queries_keep_the_followed_trip_except_beyond_coverage() {
        let mut q = json!({"day":"2026-12-12","validTo":"2026-12-12","following":true,"back":true,"noRoute":true});
        assert_eq!(decide(json!({"outcome":q})), json!({"outside":false,"restore":true,"retry":false}));
        q["day"] = json!("2026-12-13");
        assert_eq!(decide(json!({"outcome":q})), json!({"outside":true,"restore":false,"retry":false}));
        assert_eq!(decide(json!({"outcome":{"refusal":true}}))["retry"], false);
        assert_eq!(decide(json!({"outcome":{"back":true}}))["retry"], true);
    }
}
