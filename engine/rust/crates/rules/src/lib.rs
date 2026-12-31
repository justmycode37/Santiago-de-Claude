//! The door to the small rules that every app asks on its own device: a question goes in as JSON, the answer comes out as JSON.
//! `{"fares":{"advise":{…}}}` → `{"is":…}`, or `{"wrong":"why"}` for a question nobody can read. README.md
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};

mod application;

#[cfg(feature = "bindings")]
pub fn application_schema() -> Value {
    let mut schema = application::schema();
    schema["planner"] = plan_flow::schema();
    schema["identity"] = identity::schema();
    schema["station"] = station::schema();
    schema["own"] = own::wire::schema();
    schema["rail"] = railway::schema();
    schema["feed"] = vehicle_feed::schema();
    schema["live"] = live::schema();
    schema["join"] = join::schema();
    schema["timeline"] = timeline::schema();
    schema["map-files"] = map_files::schema();
    schema["roads"] = roads::schema();
    schema["tunnels"] = tunnels::schema();
    schema
}

mod architecture;
mod board;
mod boarding;
mod explore;
mod fares;
mod formation;
mod geo;
mod get_off;
mod guidance;
mod hike;
mod hours;
mod identity;
mod incoming;
mod indoor;
mod join;
mod journey;
mod live;
mod map_files;
use kante_line as line;
mod motion;
mod now;
mod own;
mod place_store;
mod plan_flow;
mod preferences;
#[cfg(not(target_arch = "wasm32"))]
pub use preferences::startup_policy;
mod privacy;
mod railway;
mod ranking;
mod reminders;
mod ride;
mod saved_trips;
mod scene;
mod search_intent;
mod share;
mod sight;
mod sign_match;
mod ski_day;
mod slope;
mod station;
mod station_steps;
mod timeline;
mod tracking;
mod trails;
pub mod transport;
mod tunnels;
mod vehicle_feed;
mod vehicle_map;
use vehicle_map::roads;
mod ways;
#[cfg(all(target_arch = "wasm32", feature = "web"))]
mod web;

/// One crate of rules each, with its questions in a file of its own.
#[derive(Deserialize)]
#[serde(rename_all = "kebab-case")]
enum Question {
    Application(Box<application::Question>),
    Architecture(Box<architecture::Question>),
    Board(board::Question),
    Boarding(boarding::Question),
    Explore(explore::Question),
    Fares(fares::Question),
    Formation(formation::Question),
    GetOff(get_off::Question),
    Guidance(guidance::Question),
    Hike(hike::Question),
    Hours(hours::Question),
    Identity(identity::Question),
    Incoming(incoming::Question),
    Indoor(indoor::Question),
    Join(join::Question),
    Live(live::Question),
    Journey(journey::Question),
    Line(line::Question),
    MapFiles(map_files::Question),
    Motion(motion::Question),
    Now(now::Question),
    Own(own::Question),
    PlaceStore(place_store::Question),
    PlanFlow(plan_flow::Question),
    Preferences(preferences::Question),
    Privacy(privacy::Question),
    Railway(railway::Question),
    Ranking(ranking::Question),
    SearchIntent(search_intent::Question),
    Reminders(reminders::Question),
    Ride(ride::Question),
    Roads(roads::Question),
    SavedTrips(Box<saved_trips::Question>),
    Scene(scene::Question),
    Share(share::Question),
    Sight(sight::Question),
    SignMatch(sign_match::Question),
    SkiDay(ski_day::Question),
    Slope(slope::Question),
    Station(station::Question),
    StationSteps(station_steps::Question),
    Timeline(timeline::Question),
    Tracking(tracking::Question),
    Trails(trails::Question),
    Tunnels(tunnels::Question),
    VehicleFeed(vehicle_feed::Question),
    VehicleMap(vehicle_map::Question),
    Ways(ways::Question),
}

/// Keep the existing ABI and buffer lifetime for packed scene data and files of the map. The leading
/// NUL is disjoint from JSON, including JSON with leading whitespace.
pub fn answer_bytes(question: &[u8]) -> Vec<u8> {
    if let Some(body) = question.strip_prefix(b"\0RD1") {
        return roads::packed(body).map(|is| vec![is.into()]).unwrap_or_default();
    }
    match question.strip_prefix(b"\0SC1") {
        Some(body) => scene::prepare(body).unwrap_or_default(),
        None => answer(&String::from_utf8_lossy(question)).into_bytes(),
    }
}

pub fn answer(question: &str) -> String {
    let said = match serde_json::from_str(question) {
        Ok(Question::Application(q)) => Ok(q.answer()),
        Ok(Question::Architecture(q)) => Ok(q.answer()),
        Ok(Question::Board(q)) => Ok(q.answer()),
        Ok(Question::Boarding(q)) => Ok(json(q.next())),
        Ok(Question::Explore(q)) => Ok(json(q.choose())),
        Ok(Question::Fares(q)) => Ok(fares::answer(q)),
        Ok(Question::Formation(q)) => Ok(q.answer()),
        Ok(Question::GetOff(q)) => Ok(get_off::answer(q)),
        Ok(Question::Guidance(q)) => Ok(json(q.next())),
        Ok(Question::Hike(q)) => Ok(q.answer()),
        Ok(Question::Hours(q)) => Ok(q.answer()),
        Ok(Question::Identity(q)) => Ok(q.answer()),
        Ok(Question::Incoming(q)) => Ok(q.answer()),
        Ok(Question::Indoor(q)) => Ok(q.answer()),
        Ok(Question::Live(q)) => Ok(live::answer(q)),
        Ok(Question::Join(q)) => Ok(join::answer(q)),
        Ok(Question::Journey(q)) => Ok(q.answer()),
        Ok(Question::Line(q)) => Ok(q.answer()),
        Ok(Question::MapFiles(q)) => Ok(q.answer()),
        Ok(Question::Motion(q)) => q.answer().map_err(|e| e.to_string()),
        Ok(Question::Now(q)) => Ok(now::answer(q)),
        Ok(Question::Own(q)) => own::answer(q.get()),
        Ok(Question::PlaceStore(q)) => Ok(q.answer()),
        Ok(Question::PlanFlow(q)) => Ok(q.answer()),
        Ok(Question::Preferences(q)) => Ok(json(q.resolve())),
        Ok(Question::Privacy(q)) => Ok(json(q.allowed())),
        Ok(Question::Railway(q)) => Ok(q.answer()),
        Ok(Question::Ranking(q)) => Ok(json(q.rank())),
        Ok(Question::SearchIntent(q)) => Ok(q.answer()),
        Ok(Question::Reminders(q)) => Ok(q.answer()),
        Ok(Question::Ride(q)) => Ok(q.answer()),
        Ok(Question::Roads(q)) => Ok(q.answer()),
        Ok(Question::SavedTrips(q)) => Ok(q.answer()),
        Ok(Question::Scene(q)) => Ok(q.answer()),
        Ok(Question::Share(q)) => Ok(share::answer(q)),
        Ok(Question::Sight(q)) => sight::answer(q),
        Ok(Question::SignMatch(q)) => Ok(q.answer()),
        Ok(Question::SkiDay(q)) => Ok(q.answer()),
        Ok(Question::Slope(q)) => Ok(q.answer()),
        Ok(Question::Station(q)) => q.answer(),
        Ok(Question::StationSteps(q)) => Ok(q.answer()),
        Ok(Question::Timeline(q)) => Ok(q.answer()),
        Ok(Question::Tracking(q)) => Ok(q.answer()),
        Ok(Question::Tunnels(q)) => Ok(q.answer()),
        Ok(Question::Trails(q)) => Ok(q.answer()),
        Ok(Question::VehicleFeed(q)) => Ok(q.answer()),
        Ok(Question::VehicleMap(q)) => Ok(q.answer()),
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
