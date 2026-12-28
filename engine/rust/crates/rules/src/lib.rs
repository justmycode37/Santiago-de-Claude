//! The door to the small rules that every app asks on its own device: a question goes in as JSON, the answer comes out as JSON.
//! `{"fares":{"advise":{…}}}` → `{"is":…}`, or `{"wrong":"why"}` for a question nobody can read. README.md
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};

mod fares;
#[cfg(target_arch = "wasm32")]
mod web;

/// One crate of rules each, with its questions in a file of its own.
#[derive(Deserialize)]
#[serde(rename_all = "kebab-case")]
enum Question {
    Fares(fares::Question),
}

pub fn answer(question: &str) -> String {
    let said = match serde_json::from_str(question) {
        Ok(Question::Fares(q)) => fares::answer(q),
        Err(e) => return json!({ "wrong": e.to_string() }).to_string(),
    };
    json!({ "is": said }).to_string()
}

fn json(answer: impl Serialize) -> Value {
    serde_json::to_value(answer).expect("an answer has no maps but those with names")
}

#[cfg(test)]
mod tests {
    use super::*;

    fn ask(question: Value) -> Value {
        serde_json::from_str(&answer(&question.to_string())).unwrap()
    }

    #[test]
    fn a_question_has_an_answer_or_a_reason() {
        let quote =
            json!({"fares": {"shown": {"quote": {"fare": 74, "halfFare": 37}, "last": null, "card": "half-fare"}}});
        assert_eq!(ask(quote), json!({"is": {"as": "live", "rate": "half-fare", "amount": 37.0}}));
        assert_eq!(ask(json!({"fares": {"shown": {"quote": {}, "last": null, "card": null}}})), json!({"is": null}));
        for unknown in [json!({"fares": {"cheaper": {}}}), json!({"weather": {}}), json!({"fares": {"advise": {}}})] {
            assert!(ask(unknown.clone())["wrong"].is_string(), "{unknown}");
        }
        assert!(answer("<html>").contains("wrong"));
    }
}
