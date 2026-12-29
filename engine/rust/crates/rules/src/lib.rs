//! The door to the small rules that every app asks on its own device: a question goes in as JSON, the answer comes out as JSON.
//! `{"fares":{"advise":{…}}}` → `{"is":…}`, or `{"wrong":"why"}` for a question nobody can read. README.md
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};

mod explore;
mod fares;
mod guidance;
mod hike;
mod join;
mod now;
mod ranking;
mod ride;
mod share;
mod sides;
mod sight;
mod ski_day;
mod slope;
mod ways;
#[cfg(target_arch = "wasm32")]
mod web;

/// One crate of rules each, with its questions in a file of its own.
#[derive(Deserialize)]
#[serde(rename_all = "kebab-case")]
enum Question {
    Explore(explore::Question),
    Fares(fares::Question),
    Guidance(guidance::Question),
    Hike(hike::Question),
    Join(join::Question),
    Now(now::Question),
    Ranking(ranking::Question),
    Ride(ride::Question),
    Share(share::Question),
    Sides(sides::Question),
    Sight(sight::Question),
    SkiDay(ski_day::Question),
    Slope(slope::Question),
    Ways(ways::Question),
}

pub fn answer(question: &str) -> String {
    let said = match serde_json::from_str(question) {
        Ok(Question::Explore(q)) => Ok(json(q.choose())),
        Ok(Question::Fares(q)) => Ok(fares::answer(q)),
        Ok(Question::Guidance(q)) => Ok(json(q.next())),
        Ok(Question::Hike(q)) => Ok(q.answer()),
        Ok(Question::Join(q)) => Ok(join::answer(q)),
        Ok(Question::Now(q)) => Ok(now::answer(q)),
        Ok(Question::Ranking(q)) => Ok(json(q.rank())),
        Ok(Question::Ride(q)) => Ok(q.answer()),
        Ok(Question::Share(q)) => Ok(share::answer(q)),
        Ok(Question::Sides(q)) => Ok(json(q.next())),
        Ok(Question::Sight(q)) => sight::answer(q),
        Ok(Question::SkiDay(q)) => Ok(q.answer()),
        Ok(Question::Slope(q)) => Ok(q.answer()),
        Ok(Question::Ways(q)) => ways::answer(q),
        Err(e) => Err(e.to_string()),
    };
    match said {
        Ok(is) => json!({ "is": is }),
        Err(why) => json!({ "wrong": why }),
    }
    .to_string()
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

    #[test]
    fn each_camera_keeps_its_own() {
        let camera = |camera: u32, what: &str, with: Value| {
            ask(json!({ "sight": { "camera": camera, "ask": what, "with": with } }))
        };
        let seen = json!({ "texts": [["9 Wabern", 0.9, 0.2, 0.2, 0.3, 0.05]], "quality": 1 });
        for (n, wanted) in [(901, 0), (902, 1)] {
            let departures = json!([{ "line": "9", "destination": "Wabern" }, { "line": "10", "destination": "Rüti" }]);
            let made = camera(n, "departures", json!({ "departures": departures, "wanted": wanted }));
            assert_eq!(made["is"]["displays"], json!(["9|wabern", "10|ruti"]));
        }
        assert_eq!(camera(901, "compare", seen.clone())["is"]["shows"], "wanted");
        assert_eq!(camera(902, "compare", seen.clone())["is"]["shows"], "other");
        assert_eq!(ask(json!({ "sight": { "camera": 901, "ask": "forget" } })), json!({ "is": null }));
        assert_eq!(camera(901, "compare", seen)["wrong"], "no departures given");
    }

    #[test]
    fn dispatch_accepts_all_fourteen_modules_with_is_envelope() {
        let cases: [(&str, Value); 14] = [
            ("explore", json!({ "explore": { "season": 1 } })),
            ("fares", json!({ "fares": { "shown": { "quote": { "fare": 74 }, "last": null, "card": "ga" } } })),
            (
                "guidance",
                json!({
                    "guidance": {
                        "state": null,
                        "step": 0,
                        "version": 0,
                        "now": 1000,
                        "event": { "reply": { "id": 99, "result": "drop" } }
                    }
                }),
            ),
            (
                "hike",
                json!({
                    "hike": {
                        "line": [[0, 0, 0], [0.009, 0, 1]],
                        "gap": 0,
                        "heights": [],
                        "speed": 4.7,
                        "fix": { "ll": [0, 0], "acc": 5, "t": 1000 },
                        "now": 1000
                    }
                }),
            ),
            ("join", json!({ "join": { "change": { "by": 1000, "arr": 800, "walkS": 120 } } })),
            ("now", json!({ "now": { "hours": { "hour": 19 } } })),
            ("ranking", json!({ "ranking": { "text": "bern" } })),
            ("ride", json!({ "ride": { "ask": "detect", "fixes": [], "now": 1000 } })),
            ("share", json!({ "share": { "read": { "link": "not-a-link", "now": 1000 } } })),
            (
                "sides",
                json!({
                    "sides": {
                        "method": "Other",
                        "ready": true,
                        "awayForMs": null,
                        "event": "start"
                    }
                }),
            ),
            ("sight", json!({ "sight": { "camera": 9901, "ask": "forget" } })),
            ("ski-day", json!({ "ski-day": { "usual": { "hour": 8 } } })),
            (
                "slope",
                json!({
                    "slope": {
                        "at": { "origin": [7.44, 46.95], "p": [7.44, 46.95], "acc": 5.0, "age": 1000.0, "metres": 2.0 }
                    }
                }),
            ),
            ("ways", json!({ "ways": { "ask": { "id": 0, "what": "closed" } } })),
        ];

        for (name, question) in cases {
            let reply = ask(question);
            let obj = reply.as_object().unwrap_or_else(|| panic!("{name}: expected JSON object, got {reply}"));
            assert_eq!(obj.len(), 1, "{name}: expected single-key envelope, got {reply}");
            assert!(obj.contains_key("is"), "{name}: expected 'is' key, got {reply}");
            assert!(!obj.contains_key("wrong"), "{name}: unexpected 'wrong' key in {reply}");
        }

        // Spot-check concrete values on kebab-case and representative modules.
        assert_eq!(ask(json!({ "ski-day": { "usual": { "hour": 8 } } })), json!({ "is": { "days": 1, "hour": 9 } }));
        assert_eq!(
            ask(json!({ "join": { "change": { "by": 1000, "arr": 800, "walkS": 120 } } })),
            json!({ "is": { "fits": true, "by": 880 } })
        );
        assert_eq!(
            ask(json!({ "ways": { "ask": { "id": 0, "what": "closed" } } })),
            json!({ "is": { "expired": true } })
        );
    }

    #[test]
    fn dispatch_returns_clean_wrong_envelope_on_malformed_or_unknown_input() {
        let bad_inputs = [
            "",
            "{",
            "<html>",
            "null",
            "[]",
            "{}",
            "42",
            r#"{"unknown-module":{}}"#,
            r#"{"ski_day":{"usual":{"hour":8}}}"#,
            r#"{"join":{"noSuchVariant":{}}}"#,
            r#"{"now":"bad"}"#,
            r#"{"ways":{"ask":{"id":"not-a-number","what":"closed"}}}"#,
            r#"{"sight":{"camera":9902,"ask":"compare","with":{"texts":[],"quality":1}}}"#,
        ];

        for raw in bad_inputs {
            let reply: Value =
                serde_json::from_str(&answer(raw)).unwrap_or_else(|e| panic!("invalid JSON for {raw:?}: {e}"));
            let obj = reply.as_object().unwrap_or_else(|| panic!("expected object for {raw:?}, got {reply}"));
            assert_eq!(obj.len(), 1, "expected single-key envelope for {raw:?}, got {reply}");
            assert!(
                obj.get("wrong").and_then(Value::as_str).is_some_and(|s| !s.is_empty()),
                "expected non-empty 'wrong' string for {raw:?}, got {reply}"
            );
            assert!(!obj.contains_key("is"), "unexpected 'is' key for {raw:?}: {reply}");
        }
        assert_eq!(ask(json!({ "sight": { "camera": 9902, "ask": "forget" } })), json!({ "is": null }));
    }
}
