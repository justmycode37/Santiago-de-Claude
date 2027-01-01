//! The rules write the engine's question without its schema (`kante-rules`, plan/request.rs). Here both are there: every field arrives where the engine
//! reads it, and the engine's choice comes back as it was.
use base64::{prelude::BASE64_STANDARD, Engine as _};
use kante_answer::pb;
use prost::Message;
use serde_json::{json, Value};

fn step(q: Value) -> Value {
    let said: Value = serde_json::from_str(&kante_rules::answer(&json!({"plan":{"step":q}}).to_string())).unwrap();
    said["is"].clone()
}
fn question(r: &Value) -> pb::PlanRequest {
    pb::PlanRequest::decode(&*BASE64_STANDARD.decode(r["ask"]["request"].as_str().unwrap()).unwrap()).unwrap()
}

#[test]
fn a_question_of_the_rules_is_one_of_the_engine() {
    let options = pb::PlanOptions {
        max_walk_min: Some(15.),
        transfer_margin_s: Some(-120),
        hills: pb::Hills::Avoid as i32,
        ..Default::default()
    };
    let trip = json!({
        "from":{"lat":47.5,"lon":8.25},"to":{"lat":46.5,"lon":-7.25,"station":"st:B"},
        "via":[{"place":{"lat":46.75,"lon":7.5,"station":"st:V"},"stayS":300}],
        "time":1_790_000_000u32,"arriveBy":true,"windowS":1800,
        "prefer":{"lessWalking":true,"fewerChanges":true,"lessOutside":true},
        "options":BASE64_STANDARD.encode(options.encode_to_vec()),
    });
    let r = step(json!({"id":1,"now":1,"trip":trip,"did":{"plan":{"link":{"rides":"T|D|1|2"}}}}));
    let coord = |lat_e7, lon_e7| Some(pb::Coord { lat_e7, lon_e7, ..Default::default() });
    let place = |id: Option<&str>, pos| pb::PlaceRef { id: id.map(Into::into), pos, ..Default::default() };
    let wanted = pb::PlanRequest {
        start: Some(pb::plan_request::Start::From(place(None, coord(475_000_000, 82_500_000)))),
        to: Some(place(Some("st:B"), coord(465_000_000, -72_500_000))),
        time: Some(1_790_000_000),
        arrive_by: true,
        options: Some(pb::PlanOptions { hills: pb::Hills::Normal as i32, ..options }),
        via: vec![pb::Via {
            stay_s: 300,
            place: Some(place(Some("st:V"), coord(467_500_000, 75_000_000))),
            ..Default::default()
        }],
        choose: Some(pb::Choose {
            less_outside: true,
            less_walking: true,
            fewer_changes: true,
            strict_walk: true,
            window_s: 1800,
            wanted: Some(pb::Wanted { rides: "T|D|1|2".into() }),
            ..Default::default()
        }),
        ..Default::default()
    };
    assert_eq!(question(&r), wanted);

    let choice = pb::Choice {
        offers: vec![pb::Offer { id: "a".into(), outside_ms: 7, ..Default::default() }],
        best: Some("a".into()),
        wanted: Some("a".into()),
        ranked: true,
        ..Default::default()
    };
    let answer = json!({
        "id":r["ask"]["id"],"rows":[{"key":1,"id":"a","rides":"T|D|1|2","dep":1,"arr":2}],"later":"next",
        "choice":BASE64_STANDARD.encode(choice.encode_to_vec()),
    });
    let r = step(json!({"id":1,"now":1,"did":{"answer":answer}}));
    assert_eq!((&r["show"]["best"], &r["show"]["wanted"], &r["open"]), (&json!(1), &json!(1), &json!(1)));
    let page = question(&step(json!({"id":1,"now":1,"did":{"more":"later"}})));
    assert_eq!((page.page.as_deref(), page.choose.unwrap().shown), (Some("next"), Some(choice)));
}

#[test]
fn one_from_on_board_is_too() {
    let trip = json!({
        "aboard":{"trip":"T","date":"2026-09-21","nextSeq":4,"nextAt":100,"afterSeq":3},
        "to":{"lat":46.5,"lon":7.25},"options":"",
    });
    let q = question(&step(json!({"id":2,"now":1,"trip":trip,"did":{"plan":{}}})));
    let vehicle = pb::OnboardRef {
        trip_id: "T".into(),
        service_date: "2026-09-21".into(),
        next_seq: Some(4),
        ..Default::default()
    };
    assert_eq!(q.start, Some(pb::plan_request::Start::Onboard(vehicle)));
    assert_eq!(q.choose.unwrap().after_seq, Some(3));
}
