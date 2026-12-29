//! The examples that this crate and the three apps answer the same way: shared/example-fares/README.md.
use kante_fares::{advise, last_paid, shown, spending, Card, LastPaid, Profile, Quote, Trip};
use serde::{de::DeserializeOwned, Serialize};
use serde_json::{json, Value};

fn examples(of: &str) -> Vec<Value> {
    let file = concat!(env!("CARGO_MANIFEST_DIR"), "/../../../../shared/example-fares/examples.json");
    let all: Value = serde_json::from_str(&std::fs::read_to_string(file).unwrap()).unwrap();
    all[of].as_array().unwrap().clone()
}
fn part<T: DeserializeOwned>(example: &Value, key: &str) -> T {
    serde_json::from_value(example[key].clone()).unwrap_or_else(|e| panic!("{}: {key}: {e}", example["name"]))
}
fn now(example: &Value) -> i64 {
    chrono::DateTime::parse_from_rfc3339(example["now"].as_str().unwrap()).unwrap().timestamp_millis()
}
/// Every example is asked before the test fails, and what is answered can be copied into the file.
fn check(of: &str, answer: impl Fn(&Value) -> Value) {
    let wrong: Vec<String> = examples(of)
        .iter()
        .map(|example| (example, answer(example)))
        .filter(|(example, is)| json(&example["is"]) != *is)
        .map(|(example, is)| format!("{}\n  must be {}\n  is      {is}", example["name"], example["is"]))
        .collect();
    assert!(wrong.is_empty(), "{of}:\n{}", wrong.join("\n"));
}
/// (200 and 200.0 are the same amount)
fn json(x: impl Serialize) -> Value {
    fn plain(v: Value) -> Value {
        match v {
            Value::Number(n) => json!(n.as_f64()),
            Value::Array(a) => a.into_iter().map(plain).collect(),
            Value::Object(o) => o.into_iter().map(|(k, v)| (k, plain(v))).collect(),
            other => other,
        }
    }
    plain(serde_json::to_value(x).unwrap())
}

#[test]
fn what_to_buy() {
    check("advice", |x| {
        let (trips, profile): (Vec<Trip>, Profile) = (part(x, "trips"), part(x, "profile"));
        let mut is = json(advise(&trips, &profile, now(x)));
        let days = spending(&trips, &profile, now(x));
        assert_eq!(days.len(), 30);
        // (the days without a trip cost nothing and are not written down)
        assert!(days.iter().all(|d| d.trips > 0 || json(d.amount) == json!(0.0)));
        is["spending"] = json(days.into_iter().filter(|d| d.trips > 0).collect::<Vec<_>>());
        is
    });
}

#[test]
fn what_the_last_trip_cost() {
    check("lastPaid", |x| {
        let trips: Vec<Trip> = part(x, "trips");
        json(last_paid(&trips, x["from"].as_str().unwrap(), x["to"].as_str().unwrap(), now(x)))
    });
}

#[test]
fn which_price_a_journey_shows() {
    check("shown", |x| {
        let quote: Quote = part(x, "quote");
        let last: Option<LastPaid> = part(x, "last");
        let card: Option<Card> = part(x, "travelcard");
        json(shown(&quote, last.as_ref(), card))
    });
}
