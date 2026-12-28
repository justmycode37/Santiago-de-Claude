//! What the engine says of the example trips is what every app must show of them (shared/example-trips/README.md).

use kante_answer::{pb, said};
use prost::Message;
use serde_json::Value;
use std::{fs, path::Path};

/// "08:10" in Swiss time: the examples are in winter, but for the night the clock goes forward.
fn hm(unix: u32) -> String {
    const SUMMER_2027: u32 = 1_806_195_600; // 28 March 2027, 01:00 UTC
    let s = (unix + if unix < SUMMER_2027 { 3600 } else { 7200 }) % 86_400;
    format!("{:02}:{:02}", s / 3600, s / 60 % 60)
}

fn call_station(c: Option<&pb::StopCall>) -> &str {
    c.and_then(|c| c.quay.as_ref()).map_or("", |q| q.station_id.as_str())
}

/// The stays an example asks for, at the change they belong to: before its walk, or its ride.
fn stays(example: &Value, j: &pb::Journey) -> Vec<(usize, i64)> {
    let mut out = Vec::new();
    for via in example["via"].as_array().into_iter().flatten() {
        let (Some(id), Some(min)) = (via["id"].as_str(), via["stayMin"].as_i64()) else { continue };
        let at = j.legs.iter().position(
            |l| matches!(&l.kind, Some(pb::leg::Kind::Ride(r)) if call_station(r.to.as_ref()) == id && !r.stay_on_board),
        );
        out.extend(at.map(|i| (i + 1, min * 60)));
    }
    out
}

#[test]
fn says_what_the_apps_show() {
    let folder = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../../../shared/example-trips");
    let (mut compared, mut flags, mut wrong) = (0, 0, Vec::new());
    let mut names: Vec<_> = fs::read_dir(&folder).unwrap().map(|e| e.unwrap().path()).filter(|p| p.is_dir()).collect();
    names.sort();
    for dir in names {
        let example: Value = serde_json::from_slice(&fs::read(dir.join("example.json")).unwrap()).unwrap();
        let answers: Vec<pb::PlanResponse> = (1..)
            .map_while(|n| fs::read(dir.join(format!("answer-{n}.bin"))).ok())
            .map(|b| pb::PlanResponse::decode(&b[..]).unwrap())
            .collect();
        let name = dir.file_name().unwrap().to_string_lossy().into_owned();
        let journeys: Vec<&pb::Journey> = answers.iter().flat_map(|a| a.journeys.iter().chain(&a.walk_only)).collect();
        for j in &journeys {
            if let Some(stored) = &j.said {
                let now = said::say(&j.legs, j.dep, j.arr, &stays(&example, j));
                assert_eq!(
                    *stored, now,
                    "{name}: the stored answers are from before a change here (npm run examples -- make)"
                );
            }
        }
        // (an old server's list is each app's own choice; what is heard later is not in the answer)
        let choice = answers.last().and_then(|a| a.choice.as_ref());
        if example.get("later").is_some() || choice.is_none() {
            continue;
        }
        let offers = &choice.unwrap().offers;
        let shown = example["shows"]["trips"].as_array().cloned().unwrap_or_default();
        for (o, shown) in offers.iter().zip(&shown) {
            let j = journeys.iter().find(|j| j.id == o.id).unwrap();
            let s = said::say(&j.legs, j.dep, j.arr, &stays(&example, j));
            let board = s.rides.first().map(|r| &j.legs[r.first_leg as usize].kind);
            let boards = match board {
                Some(Some(pb::leg::Kind::Ride(r))) => r.from.as_ref().and_then(|c| c.dep),
                _ => None,
            };
            let worst = s.changes.iter().map(|c| c.level).max().unwrap_or(0);
            let cancelled = s.rides.iter().any(|r| r.cancelled);
            let mut check = |what: &str, is: Option<String>, must: &Value| {
                compared += 1;
                if is.as_deref() != must.as_str() && !must.is_null() || must.is_null() && is.is_some() {
                    wrong.push(format!("{name}, {} {what}: {must} | {is:?}", o.id));
                }
            };
            check("leaves", Some(hm(s.leave)), &shown["leaves"]);
            check("arrives", Some(hm(s.arrive)), &shown["arrives"]);
            check("boards", boards.filter(|_| s.be_there.is_some() && !cancelled).map(hm), &shown["boards"]);
            check(
                "late",
                s.late_min.map(|m| m.to_string()),
                &shown["late"].as_i64().map_or(Value::Null, |m| Value::String(m.to_string())),
            );
            let flag = match pb::ChangeLevel::try_from(worst) {
                Ok(pb::ChangeLevel::Missed) => Some("Missed connection"),
                Ok(pb::ChangeLevel::Tight) => Some("Tight connection"),
                _ => None,
            };
            flags += usize::from(flag.is_some());
            check("flag", flag.map(str::to_string), &shown["flag"]);
            check(
                "cancelled",
                cancelled.then(|| "Cancelled".to_string()),
                &match shown["says"].as_str() {
                    Some("Cancelled") => shown["says"].clone(),
                    _ => Value::Null,
                },
            );
        }
    }
    assert!(wrong.is_empty(), "place: what must be shown | what is said\n{}", wrong.join("\n"));
    assert!(compared > 500 && flags >= 4, "compared {compared}, {flags} flags");
}
