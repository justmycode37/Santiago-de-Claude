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
        let at = j
            .legs
            .iter()
            .position(|l| matches!(&l.kind, Some(pb::leg::Kind::Ride(r)) if call_station(r.to.as_ref()) == id));
        out.extend(at.map(|i| (i + 1, min * 60)));
    }
    out
}

/// "8 min to spare", as the apps write what is left at a change.
fn spare(c: &pb::SaidChange) -> String {
    let Some(s) = c.spare_s else { return "Times unknown".into() };
    let text = |s: i32| match s {
        0..60 => format!("{s} s"),
        60 => "1 min".into(),
        61..90 => format!("1 min {} s", s % 60),
        90..3600 => format!("{} min", s / 60),
        _ => format!("{} h {} min", s / 3600, s / 60 % 60),
    };
    match c.level() {
        pb::ChangeLevel::Missed => format!("Missed change — {} too late", text(-s)),
        _ if s < 0 => "Tight connection".into(),
        _ => format!("{} to spare", text(s)),
    }
}

#[test]
fn says_what_the_apps_show() {
    let folder = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../../../shared/example-trips");
    let (mut compared, mut flags, mut changes, mut wrong) = (0, 0, 0, Vec::new());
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
            assert_eq!(j.said.is_none(), example["engine"] == "old", "{name}: only an old engine does not say it");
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
        assert_eq!(offers.len(), shown.len(), "{name}: trips in the list");
        let opened = &example["shows"]["opened"];
        for (n, (o, shown)) in offers.iter().zip(&shown).enumerate() {
            let j = journeys.iter().find(|j| j.id == o.id).unwrap();
            let s = j.said.as_ref().unwrap();
            if opened["trip"].as_u64() == Some(n as u64 + 1) {
                let steps = opened["steps"].as_array().unwrap().iter();
                let must: Vec<_> = steps.filter(|s| !s["change"].is_null()).map(|s| s["spare"].as_str()).collect();
                let is: Vec<_> = s.changes.iter().map(spare).collect();
                changes += is.len();
                if is.iter().map(|s| Some(s.as_str())).ne(must.iter().copied()) {
                    wrong.push(format!("{name}, changes: {must:?} | {is:?}"));
                }
            }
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
        let foot = answers.iter().find_map(|a| a.walk_only.as_ref()?.said.as_ref());
        let shown = &example["shows"]["onFoot"];
        assert_eq!(foot.is_some(), !shown.is_null(), "{name}: on foot");
        if let Some(s) = foot {
            let is = (hm(s.leave), hm(s.arrive));
            if (Some(is.0.as_str()), Some(is.1.as_str())) != (shown["leaves"].as_str(), shown["arrives"].as_str()) {
                wrong.push(format!("{name}, on foot: {shown} | {is:?}"));
            }
        }
    }
    assert!(wrong.is_empty(), "place: what must be shown | what is said\n{}", wrong.join("\n"));
    assert!(compared > 500 && flags >= 4 && changes > 20, "compared {compared}, {flags} flags, {changes} changes");
}
