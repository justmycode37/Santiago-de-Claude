//! Adapt the same keys used by the station graph and the planner for host lookups.
use crate::search_intent::{fold, words};
use kante_ways::{floor_number, identity::*};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Question {
    Platform(String),
    Quay([String; 2]),
    Refs(Vec<String>),
    Changed([String; 2]),
    Same([String; 2]),
    Uic(Vec<String>),
    StationIds(String),
    Candidates(String),
    Ticket(String),
    Model(String),
    FloorNumbers(FloorNumbers),
}

/// What the signs call these places of a station. A host shows no other number.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
pub struct FloorNumbers {
    /// The levels of the station with their numbers.
    floors: Vec<Floor>,
    /// Levels, or places on the stairs between two.
    at: Vec<f64>,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
struct Floor {
    id: f64,
    number: f64,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct Platform {
    key: String,
    num: String,
    sectors: String,
    sector_key: String,
    keys: Vec<String>,
    prefixed: bool,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize)]
struct Quay {
    num: String,
    sectors: String,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize)]
struct Model {
    folded: String,
    keys: Vec<String>,
}

#[cfg(feature = "bindings")]
pub fn schema() -> Value {
    use schemars::schema_for;
    json!({"intent":schema_for!(Question),"actions":{
        "platform":schema_for!(Platform),"quay":schema_for!(Quay),
        "refs":schema_for!(Vec<String>),"changed":schema_for!(bool),"same":schema_for!(bool),
        "uic":schema_for!(Option<String>),"stationIds":schema_for!(Vec<String>),"candidates":schema_for!(Vec<String>),
        "ticket":schema_for!(Option<String>),"model":schema_for!(Model),
        "floorNumbers":schema_for!(Vec<f64>)
    }})
}
impl Question {
    pub fn answer(self) -> Value {
        match self {
            Self::Platform(raw) => {
                let (num, spec) = split_platform(&raw);
                crate::json(Platform {
                    key: platform_key(&raw),
                    num: num.to_owned(),
                    sectors: sectors(spec),
                    sector_key: sector_key(&raw),
                    keys: sign_keys(&raw),
                    prefixed: prefixed(&raw),
                })
            }
            Self::Quay([label, explicit]) => {
                let (num, embedded) = split_platform(&label);
                let spec = if explicit.trim().is_empty() { embedded } else { &explicit };
                crate::json(Quay { num: num.to_owned(), sectors: sectors(spec) })
            }
            Self::Refs(raw) => json!(platform_groups(&raw).into_iter().map(|(key, _)| key).collect::<Vec<_>>()),
            Self::Same([a, b]) => json!(same_platform(&a, &b)),
            Self::Changed([was, now]) => json!(platform_changed(&was, &now)),
            Self::Uic(ids) => json!(ids.iter().find_map(|id| station_uic(id))),
            Self::StationIds(uic) => json!(station_ids(&uic)),
            Self::Candidates(id) => {
                // GTFS also supplies non-SLOID parents such as st:Parent1.
                match id.strip_prefix("st:Parent").filter(|s| !s.is_empty()) {
                    Some(child) => json!([id, format!("st:{child}")]),
                    None => json!([id]),
                }
            }
            Self::Ticket(id) => json!(ticket_number(&id)),
            Self::Model(name) => model(&name),
            Self::FloorNumbers(FloorNumbers { floors, at }) => {
                let mut floors: Vec<_> = floors.iter().map(|f| (f.id, f.number)).collect();
                floors.sort_by(|a, b| a.0.total_cmp(&b.0));
                json!(at.into_iter().map(|l| floor_number(&floors, l)).collect::<Vec<_>>())
            }
        }
    }
}

/// Only suggest model keys. The installed catalog determines which exist.
fn model(raw: &str) -> Value {
    let folded = words(&fold(raw)).collect::<Vec<_>>().join(" ");
    let name = folded.as_str();
    let alias = match name {
        "berne" => Some("bern"),
        "bern europaplatz" | "bern europaplatz bahnhof" => Some("europaplatz"),
        "bern wankdorf" | "bern wankdorf bahnhof" => Some("wankdorf"),
        "bern brunnen westside" | "bern brunnen westside bahnhof" | "brunnen westside" => Some("bruennen"),
        "bern bumpliz nord" | "bumpliz nord" => Some("buempliz-nord"),
        "zurich hauptbahnhof" | "zurich bahnhofquai hb" | "zurich bahnhofplatz hb" | "zurich bahnhofstrasse hb" => {
            Some("zurich")
        }
        "basel bahnhof sbb" => Some("basel"),
        "lucerne" => Some("luzern"),
        "geneva" | "genf" | "geneve gare cornavin" | "geneve cornavin" | "ginevra" => Some("geneve"),
        "zurich hardbrucke" => Some("hardbruecke"),
        "zurich oerlikon"
        | "zurich stadelhofen"
        | "zurich enge"
        | "zurich wiedikon"
        | "zurich wipkingen"
        | "zurich tiefenbrunnen"
        | "zurich altstetten" => name.strip_prefix("zurich "),
        _ => None,
    };
    let mut keys: Vec<String> = alias.into_iter().map(str::to_owned).collect();
    keys.push(name.replace(' ', "-"));
    if let Some((bare, "sbb" | "hb" | "hbf" | "bahnhof" | "bhf" | "gare" | "stazione" | "station" | "bf")) =
        name.rsplit_once(' ')
    {
        keys.push(bare.replace(' ', "-"));
    }
    crate::json(Model { folded, keys })
}

#[cfg(test)]
mod tests {
    use super::*;
    fn ask(question: Value) -> Value {
        let said: Value = serde_json::from_str(&crate::answer(&json!({"identity":question}).to_string())).unwrap();
        assert!(said.get("is").is_some(), "{said}");
        said["is"].clone()
    }

    #[test]
    fn same_answers_for_boards_routing_and_search() {
        for label in
            ["Platform 7A-D", "Track 7 A–D", "Gleis 7 Sektoren A-D", "Voie 7 Secteurs A-D", "Binario 7 settori A-D"]
        {
            let p = ask(json!({"platform": label}));
            assert_eq!(p["key"], "7");
            assert_eq!(p["num"], "7");
            assert_eq!(p["sectors"], "A–D");
            assert_eq!(ask(json!({"changed":["7B", label]})), false);
        }
        assert_eq!(ask(json!({"platform":"Secteur 7B"}))["sectorKey"], "B");
        assert_eq!(ask(json!({"quay":["Track 7A", "BC"]})), json!({"num":"7","sectors":"B–C"}));
        assert_eq!(ask(json!({"quay":["Kante H", "A"]})), json!({"num":"H","sectors":"A"}));
        assert_eq!(ask(json!({"refs":["Track 10","Platform 2","Gleis 2A","Kante B",""]})), json!(["2", "10", "B"]));
        assert_eq!(ask(json!({"uic":["unknown", "ch:1:sloid:7000:3:12"]})), "8507000");
        assert_eq!(ask(json!({"uic":["8503000", "ch:1:sloid:7000:3:12"]})), "8503000");
        assert_eq!(ask(json!({"ticket":"st:Parentch:1:sloid:7000"})), Value::Null);
        assert_eq!(ask(json!({"ticket":"08507000"})), "8507000");
        let ids = json!(["st:Parentch:1:sloid:3000", "st:ch:1:sloid:3000"]);
        assert_eq!(ask(json!({"stationIds":"8503088"})), ids);
        assert_eq!(ask(json!({"candidates":ids[0]})), ids);
        assert_eq!(ask(json!({"candidates":ids[1]})), json!([ids[1]]));
        assert_eq!(ask(json!({"candidates":"st:Parent1"})), json!(["st:Parent1", "st:1"]));
        assert_eq!(ask(json!({"candidates":"st:otherParent"})), json!(["st:otherParent"]));
        for (name, key) in [
            ("Zürich, Bahnhofquai/HB", "zurich"),
            ("Genève Gare Cornavin", "geneve"),
            ("Zürich Hardbrücke", "hardbruecke"),
            ("Luzern Bahnhof", "luzern"),
            ("Bern HB", "bern"),
        ] {
            assert!(model(name)["keys"].as_array().unwrap().contains(&json!(key)));
        }
    }
}
