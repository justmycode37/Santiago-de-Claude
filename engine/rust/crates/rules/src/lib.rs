//! The door to the small rules that every app asks on its own device: a question goes in as JSON, the answer comes out as JSON.
//! `{"fares":{"advise":{…}}}` → `{"is":…}`, or `{"wrong":"why"}` for a question nobody can read. README.md
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};

mod application;
mod boarding;
mod explore;
mod fares;
mod geo;
mod get_off;
mod guidance;
mod hike;
mod join;
mod now;
mod own;
mod ranking;
mod ride;
mod share;
pub mod transport;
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
    Application(Box<application::Question>),
    Boarding(boarding::Question),
    Explore(explore::Question),
    Fares(fares::Question),
    GetOff(get_off::Question),
    Guidance(guidance::Question),
    Hike(hike::Question),
    Join(join::Question),
    Now(now::Question),
    Own(own::Question),
    Ranking(ranking::Question),
    Ride(ride::Question),
    Share(share::Question),
    Sight(sight::Question),
    SkiDay(ski_day::Question),
    Slope(slope::Question),
    Ways(ways::Question),
}

pub fn answer(question: &str) -> String {
    let said = match serde_json::from_str(question) {
        Ok(Question::Application(q)) => Ok(q.answer()),
        Ok(Question::Boarding(q)) => Ok(json(q.next())),
        Ok(Question::Explore(q)) => Ok(json(q.choose())),
        Ok(Question::Fares(q)) => Ok(fares::answer(q)),
        Ok(Question::GetOff(q)) => Ok(get_off::answer(q)),
        Ok(Question::Guidance(q)) => Ok(json(q.next())),
        Ok(Question::Hike(q)) => Ok(q.answer()),
        Ok(Question::Join(q)) => Ok(join::answer(q)),
        Ok(Question::Now(q)) => Ok(now::answer(q)),
        Ok(Question::Own(q)) => own::answer(q),
        Ok(Question::Ranking(q)) => Ok(json(q.rank())),
        Ok(Question::Ride(q)) => Ok(q.answer()),
        Ok(Question::Share(q)) => Ok(share::answer(q)),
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
}
