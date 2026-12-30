//! One value per visible board or Now card. The host owns the task, clock and
//! payload. Only the ticket returned by Start can publish a result. All times
//! here are elapsed seconds, independent of a journey's simulated wall clock.
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};

#[derive(Clone, Copy, Debug, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub enum Event {
    View,
    Start,
    Success,
    Failure,
    Cancel,
    Forget,
}

#[derive(Clone, Copy, Default, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
enum Kind {
    Board,
    Nearby,
    #[default]
    Now,
    Saved,
}

#[derive(Default, Deserialize, Serialize)]
#[serde(default, rename_all = "camelCase")]
pub struct State {
    ticket: u32,
    pending: bool,
    failed: u32,
    retry_at: Option<f64>,
    settled_at: Option<f64>,
    answered_at: Option<f64>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Flow {
    event: Event,
    now: f64,
    state: Option<State>,
    ticket: Option<u32>,
    #[serde(default)]
    kind: Kind,
    // Supplied by the corresponding journey or saved-card rule, if dynamic.
    interval: Option<f64>,
    due: Option<bool>,
    #[serde(default)]
    force: bool,
    #[serde(default)]
    hidden: bool,
    #[serde(default)]
    offline: bool,
    #[serde(default)]
    refused: bool,
    #[serde(default)]
    reconnect: bool,
    // Explicit false means a previously successful board no longer has rows.
    kept: Option<bool>,
    distance: Option<f64>,
    #[serde(default)]
    evening: bool,
    #[serde(default)]
    precision_changed: bool,
    #[serde(default)]
    back: bool,
    #[serde(default)]
    missing: bool,
    #[serde(default)]
    timetable: bool,
    #[serde(default)]
    saving: bool,
    #[serde(default)]
    allow_store: bool,
}

impl Flow {
    pub fn answer(self) -> Value {
        let mut state = self.state.unwrap_or_default();
        let board = matches!(self.kind, Kind::Board | Kind::Nearby);
        // Local boards still have a timetable offline. The other Now cards
        // retain their previous picture until a new live check is possible.
        let nearby = self.kind == Kind::Nearby;
        let distance = self.distance.unwrap_or_default();
        let moved = match self.kind {
            Kind::Nearby => self.precision_changed || distance > 65.,
            Kind::Now if self.evening => distance >= crate::reminders::HOME_METRES,
            Kind::Now => distance > crate::now::MOVED_M,
            _ => false,
        };
        let current = state.pending && self.ticket == Some(state.ticket);
        let missed = match self.event {
            Event::Failure if current => true,
            Event::Success if current => false,
            Event::Forget => false,
            _ => state.failed > 0,
        };
        let mut normal = if board {
            super::REFRESH_MS / 1000.
        } else if self.kind == Kind::Now && missed {
            crate::now::REST_S as f64
        } else {
            crate::now::FRESH_S as f64
        };
        if nearby && self.saving {
            normal *= 2.;
        }
        if nearby && self.timetable {
            normal /= 2.;
        }
        let interval = if nearby && self.back {
            if self.missing {
                0.
            } else {
                5.
            }
        } else {
            self.interval.unwrap_or(normal)
        };
        let active = !self.hidden && (board || !self.offline) && !(self.kind == Kind::Saved && interval <= 0.);
        let age = |at: f64| (self.now - at).max(0.);
        let wait = |state: &State| {
            if !active {
                return None;
            }
            if moved || self.force || (nearby && self.back && self.missing) {
                return Some(0.);
            }
            if state.pending {
                return None;
            }
            let regular = match self.due {
                Some(true) => Some(0.),
                Some(false) => None,
                None => match state.settled_at {
                    None => Some(0.),
                    Some(t) if interval > 0. => Some((interval - age(t)).max(0.)),
                    _ => None,
                },
            };
            let retry = state.retry_at.map(|t| (t - self.now).max(0.));
            if self.reconnect && state.failed > 0 {
                Some(0.)
            } else {
                regular.into_iter().chain(retry).reduce(f64::min)
            }
        };
        let mut accepted = false;
        match self.event {
            Event::Forget => state = State { ticket: state.ticket, ..State::default() },
            Event::Start if wait(&state) == Some(0.) => {
                state.ticket = state.ticket.wrapping_add(1).max(1);
                state.pending = true;
                state.retry_at = None;
                accepted = true;
            }
            Event::Cancel if current || self.ticket.is_none() => {
                accepted = state.pending;
                if state.pending {
                    state.pending = false;
                    // Returning to the page must not wait out a cancelled attempt.
                    state.settled_at = None;
                    state.retry_at = None;
                }
            }
            Event::Success | Event::Failure if current => {
                state.pending = false;
                state.settled_at = Some(self.now);
                accepted = true;
                if self.event == Event::Success {
                    state.answered_at = Some(self.now);
                    state.failed = 0;
                    state.retry_at = None;
                } else {
                    state.failed = state.failed.saturating_add(1);
                    if self.refused {
                        state.failed = state.failed.max(2);
                    }
                    state.retry_at = if self.refused || self.kind == Kind::Board {
                        None
                    } else {
                        match state.failed {
                            1 => Some(self.now + 2.),
                            2 => Some(self.now + 6.),
                            _ => None,
                        }
                    };
                }
            }
            _ => {}
        }
        let retry = state.retry_at.filter(|_| active && !state.pending).map(|t| (t - self.now).max(0.));
        let previous = self.kept.unwrap_or(state.answered_at.is_some());
        let stale =
            previous && (state.failed > 0 || state.answered_at.is_some_and(|t| age(t) > super::RECENT_MS / 1000.));
        let replace = accepted && self.event == Event::Success;
        json!({
            "state": state,
            "moved": moved,
            "interval": interval,
            "accepted": accepted,
            "replace": replace,
            "store": replace && self.allow_store,
            "stale": stale,
            "said": state.failed >= 2 || (state.failed > 0 && (self.offline || self.kind == Kind::Board)),
            "retryIn": retry,
            "wait": wait(&state),
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn event(state: &mut Value, mut q: Value) -> Value {
        q["state"] = state.take();
        let answer = serde_json::from_value::<Flow>(q).unwrap().answer();
        *state = answer["state"].clone();
        answer
    }

    #[test]
    fn superseded_and_cancelled_callbacks_cannot_replace_or_persist() {
        let s = &mut Value::Null;
        assert_eq!(event(s, json!({"event":"start","now":0}))["state"]["ticket"], 1);
        assert_eq!(event(s, json!({"event":"start","now":1}))["accepted"], false);
        assert_eq!(event(s, json!({"event":"start","now":1,"force":true}))["state"]["ticket"], 2);
        for action in ["success", "failure", "cancel"] {
            let a = event(s, json!({"event":action,"now":2,"ticket":1,"allowStore":true}));
            assert_eq!(a["accepted"], false);
            assert_eq!(a["store"], false);
            assert_eq!(s["pending"], true);
        }
        let a = event(s, json!({"event":"success","now":3,"ticket":2}));
        assert_eq!((a["replace"].as_bool(), a["store"].as_bool()), (Some(true), Some(false)));
        event(s, json!({"event":"start","now":5,"force":true}));
        assert_eq!(event(s, json!({"event":"cancel","now":5}))["wait"], 0.);
        assert_eq!(event(s, json!({"event":"success","now":6,"ticket":3}))["accepted"], false);
        event(s, json!({"event":"forget","now":6}));
        event(s, json!({"event":"start","now":7}));
        assert_eq!(s["ticket"], 4);
        assert_eq!(event(s, json!({"event":"success","now":8,"ticket":4,"allowStore":true}))["store"], true);
    }

    #[test]
    fn local_boards_continue_offline_and_failures_keep_the_last_answer() {
        let s = &mut Value::Null;
        for kind in ["saved", "now"] {
            assert_eq!(event(s, json!({"kind":kind,"event":"start","offline":true,"now":0}))["accepted"], false);
        }
        assert_eq!(
            event(s, json!({"kind":"board","event":"start","now":0,"hidden":true,"force":true}))["accepted"],
            false
        );
        event(s, json!({"kind":"board","event":"start","now":1,"offline":true}));
        let ok = event(s, json!({"kind":"board","event":"success","ticket":1,"now":3}));
        assert_eq!(ok["wait"], 30.);
        assert_eq!(event(s, json!({"kind":"board","event":"view","now":32}))["wait"], 1.);
        event(s, json!({"kind":"board","event":"start","now":33}));
        let missed = event(s, json!({"kind":"board","event":"failure","ticket":2,"now":34,"allowStore":true}));
        assert_eq!(missed["stale"], true);
        assert_eq!(missed["store"], false);
        assert_eq!(missed["wait"], 30.);
        assert_eq!(event(s, json!({"kind":"board","event":"view","reconnect":true,"now":35}))["wait"], 0.);
    }

    #[test]
    fn changing_areas_supersedes_work_and_idle_cards_stay_idle() {
        let s = &mut Value::Null;
        let active = event(s, json!({"kind":"nearby","event":"start","now":0,"saving":true}));
        assert_eq!(active["interval"], 60.);
        let same = event(s, json!({"kind":"nearby","event":"start","now":1,"distance":65.}));
        assert_eq!(same["accepted"], false);
        let moved = event(s, json!({"kind":"nearby","event":"start","now":1,"distance":66.}));
        assert_eq!(moved["state"]["ticket"], 2);
        let partial = event(s, json!({"kind":"nearby","event":"success","now":2,"ticket":2,"timetable":true}));
        assert_eq!(partial["wait"], 15.);
        assert_eq!(event(s, json!({"kind":"nearby","event":"view","now":3,"back":true}))["wait"], 4.);
        assert_eq!(event(s, json!({"kind":"nearby","event":"view","now":3,"back":true,"missing":true}))["wait"], 0.);
        assert_eq!(event(s, json!({"kind":"nearby","event":"view","now":3,"precisionChanged":true}))["wait"], 0.);
        assert_eq!(
            event(s, json!({"kind":"saved","event":"start","now":3,"force":true,"interval":0}))["accepted"],
            false
        );
        event(s, json!({"event":"start","now":3,"force":true}));
        assert_eq!(event(s, json!({"event":"failure","now":4,"ticket":3,"kept":false}))["stale"], false);
    }

    #[test]
    fn plans_share_the_now_origin_and_missed_answer_policy() {
        let s = &mut Value::Null;
        for (distance, evening, moved) in
            [(200., false, false), (201., false, true), (499., true, false), (500., true, true)]
        {
            let q = json!({"kind":"now","event":"view","now":1,"distance":distance,"evening":evening});
            assert_eq!(event(s, q)["moved"], moved);
        }
        event(s, json!({"kind":"now","event":"start","now":1}));
        let failure = event(s, json!({"kind":"now","event":"failure","ticket":1,"refused":true,"now":2}));
        assert_eq!(failure["wait"], 20.);
        assert_eq!(event(s, json!({"event":"view","now":4}))["wait"], 18.);
        assert_eq!(event(s, json!({"event":"view","now":4,"interval":90}))["wait"], 88.);
        event(s, json!({"event":"start","now":22}));
        assert_eq!(event(s, json!({"event":"success","ticket":2,"now":23}))["wait"], 90.);
    }

    #[test]
    fn bounded_retries_offline_visibility_and_refusal() {
        let s = &mut Value::Null;
        for (n, t, delay) in [(1, 0., Some(2.)), (2, 2., Some(6.)), (3, 8., None)] {
            assert_eq!(event(s, json!({"event":"start","now":t}))["accepted"], true);
            let missed = event(s, json!({"event":"failure","ticket":n,"now":t,"due":false}));
            assert_eq!(missed["said"], n >= 2);
            assert_eq!(missed["retryIn"].as_f64(), delay);
            assert_eq!(event(s, json!({"event":"view","now":t,"offline":true}))["said"], true);
        }
        event(s, json!({"event":"start","force":true,"now":10}));
        event(s, json!({"event":"success","now":11,"ticket":4}));
        event(s, json!({"event":"start","force":true,"now":12}));
        let refusal = event(s, json!({"event":"failure","now":13,"ticket":5,"refused":true}));
        assert_eq!(refusal["said"], true);
        assert_eq!(refusal["retryIn"], Value::Null);
    }
}
