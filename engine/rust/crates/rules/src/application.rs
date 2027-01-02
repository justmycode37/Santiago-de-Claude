//! The application boundary. A host supplies a snapshot and one event, executes
//! the returned effects in order, and renders the new state. IDs point into
//! host-owned views, so no photos, itinerary payloads or native resources cross
//! the boundary. A snapshot belongs to one window, never to the process.
mod history;
mod navigation;
mod position;

use serde::Deserialize;
use serde_json::Value;

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub(super) enum Question {
    Transition(navigation::Transition),
    History(history::Request),
    Arrival(history::Arrival),
    Location(position::Demand),
    Observation(position::Observation),
}

impl Question {
    pub(super) fn answer(self) -> Value {
        match self {
            Self::Transition(t) => t.run(),
            Self::History(h) => crate::json(h.plan()),
            Self::Arrival(h) => crate::json(h.arrive()),
            Self::Location(demand) => demand.plan(),
            Self::Observation(fix) => fix.accept(),
        }
    }
}

#[cfg(test)]
mod tests {
    use serde_json::{json, Value};

    fn ask(q: Value) -> Value {
        let text = crate::answer(&json!({"application":q}).to_string());
        let mut reply: Value = serde_json::from_str(&text).unwrap();
        assert!(reply.get("wrong").is_none(), "{text}");
        reply["is"].take()
    }
    fn run(state: &mut Value, event: Value) -> Value {
        let mut reply = ask(json!({"transition":{"state":state,"event":event}}));
        *state = reply["state"].take();
        reply["effects"].take()
    }

    #[test]
    fn back_can_be_intercepted_only_when_revealing_an_existing_ancestor() {
        for (want, under) in [(json!(["map"]), true), (json!(["new"]), false)] {
            assert_eq!(
                ask(json!({"arrival":{"current":["map","card"], "want":want,
                    "forward":-1,"wasFlat":false,"flat":false}})),
                json!({"kind":"close","close":if under {1} else {2},"under":under})
            );
        }
    }

    #[test]
    fn moving_a_trip_preserves_screen_identity_and_the_return_tab() {
        let mut state = json!({"page":"explore","stacks":[[],[{"kind":"board","id":7}],[]]});
        let open = json!({"type":"open","card":{"id":8,"kind":"results"}});
        run(&mut state, open.clone());
        run(&mut state, open);
        run(&mut state, json!({"type":"toMap"}));
        assert_eq!(state["origin"], "explore");
        assert_eq!(state["stacks"][1], json!([{"kind":"results","id":8}]));
        run(&mut state, json!({"type":"open","card":{"id":9,"kind":"mapOnly"}}));
        run(&mut state, json!({"type":"returnTrip"}));
        assert_eq!(state["page"], "explore");
        assert!(state["origin"].is_null());
        assert_eq!(state["stacks"], json!([[],[],[{"kind":"results","id":8}]]));
    }

    #[test]
    fn restore_keeps_newer_views_and_reclaims_the_single_trip() {
        let mut s =
            json!({"stacks":[[{"id":1,"kind":"results"},{"id":2,"kind":"place"}],[{"id":3,"kind":"place"}],[]]});
        run(
            &mut s,
            json!({"type":"restore","cards":[{"id":4,"kind":"details"},{"id":3,"kind":"place"}],"origin":"now"}),
        );
        assert_eq!(
            s["stacks"],
            json!([[{"id":2,"kind":"place"}],[{"id":4,"kind":"details"},{"id":3,"kind":"place"}],[]])
        );
        assert_eq!(s["origin"], "now");
    }

    #[test]
    fn interrupted_back_does_not_clear_a_plan_and_a_guide_has_one_visit() {
        let mut s = json!({"page":"map","stacks":[[],[{"id":0,"kind":"follow"},{"id":1,"kind":"results"}],[]]});
        let before = s["stacks"].clone();
        assert_eq!(run(&mut s, json!({"type":"back","waiting":true})), json!(["cancelLocation"]));
        assert_eq!(s["stacks"], before);
        assert_eq!(
            run(&mut s, json!({"type":"back"})),
            json!(["clearResults", "returnOuting", "follow", "discardViewport"])
        );
        run(&mut s, json!({"type":"open","card":{"id":2,"kind":"follow"}}));
        assert_eq!(s["stacks"][1], json!([{"id":2,"kind":"follow"}]));
    }

    #[test]
    fn choosing_a_start_on_the_map_keeps_the_saved_viewport() {
        let state = json!({"page":"map","stacks":[[],[{"kind":"start","id":0}],[]]});
        let mut pin = state.clone();
        assert_eq!(run(&mut pin, json!({"type":"back","choosingStart":true})), json!(["clearSearch"]));
        assert_eq!(pin["stacks"][1], json!([]));
        let mut cancel = state;
        assert_eq!(run(&mut cancel, json!({"type":"back"})), json!(["clearSearch", "returnOuting", "discardViewport"]));
    }

    #[test]
    fn back_navigates_to_board_and_restores_its_camera() {
        let mut s = json!({"page":"map","stacks":[[],[{"id":0,"kind":"board"},{"id":1,"kind":"service"}],[]]});
        assert_eq!(run(&mut s, json!({"type":"back"})), json!(["clearService", "fitBoard", "discardViewport"]));
        assert_eq!(s["stacks"][1][0]["id"], 0);
    }

    #[test]
    fn invalid_or_removed_visits_cannot_be_reopened_by_forward() {
        assert_eq!(
            ask(json!({"arrival":{"current":["p"],"want":["p","a"],"forward":1,"wasFlat":true,"flat":false}})),
            json!({"kind":"stale","n":1,"under":false})
        );
        assert_eq!(
            ask(
                json!({"history":{"pos":3,"flat":false,"floor":0,"first":0,"current":["a","b","c"],"want":["a","d"],"equal":1}})
            ),
            json!([{"op":"back","n":1},{"op":"replace","depth":2,"pos":2,"floor":0}])
        );
    }
}

#[cfg(feature = "bindings")]
pub(super) fn schema() -> Value {
    // The response types below are also the types serialized by the reducers.
    serde_json::json!({
        "input": schemars::schema_for!(Question),
        "models": [
            schemars::schema_for!(kante_line::Shown),
            schemars::schema_for!(kante_line::Palette),
            schemars::schema_for!(kante_line::RouteEdges),
        ],
        "history": schemars::schema_for!(history::HistoryEffect),
        "arrival": schemars::schema_for!(history::ArrivalEffect),
        "transition": schemars::schema_for!(navigation::Update),
        "location": schemars::schema_for!(position::Subscription),
        "observation": schemars::schema_for!(position::Acceptance),
    })
}
