//! The written cases, one for each rule: shared/ar-cases/displays.json and sign-rules.json.

mod common;
use common::*;
use kante_sight::display::{compare, observe, Board, Departure, Shows, Vehicle};
use kante_sight::sign::{read, By, Country, Here, Nearby, Service, Stop};
use kante_sight::Area;
use serde_json::{json, Value};

fn area(v: &Value) -> Area {
    Area::new(num(&v[0]), num(&v[1]), num(&v[2]), num(&v[3]))
}
fn strings(v: &Value) -> Vec<String> {
    list(v).iter().map(|s| str(s).to_owned()).collect()
}
fn all_pass(wrong: Vec<String>) {
    assert!(wrong.is_empty(), "\n{}", wrong.join("\n"));
}

#[test]
fn displays() {
    let bern = json!([
        ["9", "Wabern, Tram-Endstation"],
        ["9", "Bern, Wankdorf Bahnhof"],
        ["10", "Ostermundigen, Rüti"],
        ["10", "Köniz, Schliern"]
    ]);
    let mut wrong = Vec::new();
    for c in list(&json("shared/ar-cases/displays.json")) {
        let rows = if c["board"] == "bern" { &bern } else { &c["board"] };
        let departure =
            |d: &Value| Departure { line: str(&d[0]).into(), destination: str(&d[1]).into(), vias: strings(&d[2]) };
        let departures: Vec<Departure> = list(rows).iter().map(departure).collect();
        let board = Board::new(&departures, c["wanted"].as_u64().map(|w| w as usize), &strings(&c["before"]));
        let vehicle = match &c["vehicle"] {
            Value::Null => Vehicle { at: Area::new(0.0, 0.0, 1.0, 1.0), score: 1.0 },
            v => Vehicle { at: area(v), score: num(&v[4]) },
        };
        let texts: Vec<_> = list(&c["texts"]).iter().map(seen).collect();
        let others: Vec<Area> = list(&c["others"]).iter().map(area).collect();
        let got = compare(&observe(&texts, vehicle, &others), &board);
        let mut shows = match &got.shows {
            Shows::Nothing => json!({"shows": "nothing"}),
            Shows::OutOfService => json!({"shows": "out_of_service"}),
            Shows::One(one) => {
                let mut v = json!({"shows": "one", "is": one.departures});
                if one.wanted {
                    v["wanted_one"] = true.into();
                }
                if let Some(stop) = one.ends_before {
                    v["ends_before"] = stop.into();
                }
                v
            }
            Shows::NotWanted(kinds) => json!({"shows": "not_wanted", "kinds": kinds}),
            Shows::EndsBefore(stop) => json!({"shows": "ends_before", "ends_before": stop}),
            Shows::Unlisted => json!({"shows": "unlisted"}),
            Shows::Unclear => json!({"shows": "unclear"}),
        };
        for key in ["is", "wanted_one", "ends_before", "kinds", "shows"] {
            if shows[key].take() != c[key] {
                wrong.push(format!("{}: {got:?}", c["why"]));
                break;
            }
        }
        // (whoever says something is at least a bit sure of it, and the rest is not)
        let says = !matches!(got.shows, Shows::Nothing | Shows::Unlisted | Shows::Unclear);
        assert!(if says { got.sure >= 0.35 && got.sure <= 1.0 } else { got.sure == 0.0 }, "{}: {got:?}", c["why"]);
    }
    all_pass(wrong);
}

#[test]
fn signs() {
    let service = |edge, lines: &[&str], to: &[&str]| Service {
        edge: Some(edge),
        lines: lines.iter().map(|l| l.to_string()).collect(),
        destinations: to.iter().map(|d| d.to_string()).collect(),
    };
    let stop = |name: &str, distance| Stop { name: name.into(), distance, ..Stop::default() };
    let zytglogge = Stop {
        edges: vec!["A".into(), "B".into()],
        services: vec![
            service(0, &["9", "10"], &["Köniz, Schliern", "Bern, Bümpliz", "Bern, Guisanplatz"]),
            service(1, &["10"], &["Ostermundigen, Rüti", "Ostermundigen", "Bern, Guisanplatz"]),
        ],
        ..stop("Bern, Zytglogge", 6.0)
    };
    let around = |which: &str| match which {
        "station" => vec![stop("Bern, Bahnhof", 10.0)],
        "short" => vec![stop("Bern, Rubin", 10.0)],
        "canton" => vec![stop("Roche VD", 10.0)],
        "wankdorf" => vec![stop("Bern, Wankdorf", 10.0), stop("Bern, Wankdorf Center", 40.0)],
        _ => vec![zytglogge.clone()],
    };
    let country = [
        ("Bern, Zytglogge", (7.44, 46.95)),
        ("Belp", (7.498, 46.89)),
        ("Köniz", (7.41, 46.92)),
        ("Bern, Rubin", (7.45, 46.95)),
        ("Muri, Rubin", (7.49, 46.93)),
    ];
    let known = Country::new(country);
    let mut wrong = Vec::new();
    for c in list(&json("shared/ar-cases/sign-rules.json")) {
        let stops = around(str(&c["stops"]));
        let nearby = Nearby::new(&stops);
        let is_known = c.get("here").is_none();
        let likely = c["likely"].as_u64().map(|i| i as usize);
        let here = if is_known { Here::At { position: (7.44, 46.95), nearby: &nearby, likely } } else { Here::Unknown };
        let texts: Vec<_> = list(&c["texts"]).iter().map(seen).collect();
        let got = read(&texts, 1.0, here, Some(&known));
        let name = |i: usize| if is_known { stops[i].name.as_str() } else { country[i].0 };
        let same = json!(got.stop.as_ref().map(|h| name(h.stop))) == c["stop"]
            && got.sure == c["sure"].as_bool().unwrap_or(false)
            && json!(got.elsewhere.as_ref().map(|e| country[e.hit.stop].0)) == c["elsewhere"]
            && json!(got.edge.as_ref().map(|e| e.edge)) == c["edge"]
            && got.edge.as_ref().is_some_and(|e| e.maybe) == c["maybe"].as_bool().unwrap_or(false)
            && c["lines"].as_u64().is_none_or(|n| n as usize == got.lines)
            && c["by"].as_str().is_none_or(|b| got.edge.as_ref().is_some_and(|e| e.by == By::Destination(b.into())));
        if !same {
            wrong.push(format!("{}: {got:?}", c["why"]));
        }
    }
    all_pass(wrong);
}
