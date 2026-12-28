//! Trams and buses filmed in Bern (tools/display-bench): what each single picture says, against what the vehicle really was.

mod common;
use common::*;
use kante_sight::display::{compare, observe, Board, Departure, One, Shows, Vehicle};
use kante_sight::text::words;
use kante_sight::{Area, Seen};
use serde_json::Value;
use std::collections::HashMap;

#[derive(Debug, Default, PartialEq)]
struct Count {
    pictures: usize,
    right: usize,
    wrong: usize,
    closed: usize,
}

/// `other`: one waits for another ride than the one that comes.
fn count(set: &str, other: bool) -> Count {
    let file = |name: &str| json(&format!("tools/display-bench/{set}/bern-{name}.json"));
    let (board, ocr, events, labels) = (file("board"), file("video-ocr"), file("video-events"), file("video-labels"));
    let departure = |c: &Value| Departure {
        line: str(&c["line"]).into(),
        destination: str(&c["destination"]).into(),
        vias: vec![],
    };
    let listed: Vec<Departure> = list(&board["candidates"]).iter().map(departure).collect();
    let frames: HashMap<&str, &Value> = list(&ocr["frames"]).iter().map(|f| (str(&f["image"]), f)).collect();
    let area = |b: &Value| Area::new(num(&b[0]), num(&b[1]), num(&b[2]), num(&b[3]));
    let mut out = Count::default();
    for label in list(&labels["labels"]) {
        let real = departure(label);
        let is_none = real.line == "-";
        // (the ride one waits for is the one that comes, or some other where the vehicle is none of the board's)
        let mut all = if is_none { vec![] } else { vec![real.clone()] };
        all.extend(listed.iter().cloned());
        let is_real =
            |d: &Departure| d.line == real.line && words(&d.destination).last() == words(&real.destination).last();
        let wanted = if other { all.iter().position(|d| !is_real(d)).unwrap() } else { 0 };
        let ready = Board::new(&all, Some(wanted), &[]);
        let is_right = |one: &One| !is_none && one.departures.iter().any(|&d| is_real(&all[d]));
        let event = list(&events["events"]).iter().find(|e| e["id"] == label["event"]).unwrap();
        for image in list(&event["frames"]) {
            let Some(frame) = frames.get(str(image)) else { continue };
            let vehicles = list(&frame["vehicles"]);
            let Some(own) = (0..vehicles.len())
                .rev()
                .max_by(|&a, &b| num(&vehicles[a]["box"][3]).total_cmp(&num(&vehicles[b]["box"][3])))
            else {
                continue;
            };
            let text = |t: &Value| Seen { text: str(&t["text"]).into(), at: area(&t["box"]), score: num(&t["score"]) };
            let texts: Vec<Seen> = list(&vehicles[own]["texts"]).iter().map(text).collect();
            if texts.is_empty() {
                continue;
            }
            out.pictures += 1;
            let others: Vec<Area> =
                (0..vehicles.len()).filter(|&i| i != own).map(|i| area(&vehicles[i]["box"])).collect();
            let vehicle = Vehicle { at: area(&vehicles[own]["box"]), score: num(&vehicles[own]["score"]) };
            let got = compare(&observe(&texts, vehicle, &others), &ready);
            match got.shows {
                Shows::OutOfService => out.closed += 1,
                Shows::One(one) if got.sure >= 0.35 && is_right(&one) => out.right += 1,
                // (it is the wanted one)
                Shows::NotWanted(kinds) if !is_none && !other => {
                    out.wrong += 1;
                    println!("{set} {} {}: not wanted {kinds:?}", real.line, real.destination);
                }
                Shows::One(one) if got.sure >= 0.35 => {
                    out.wrong += 1;
                    println!("{set} {} {}: {one:?}", real.line, real.destination);
                }
                _ => {}
            }
        }
    }
    println!("{set}, another ride wanted: {other}: {out:?}");
    out
}

/// The website's rules read 316 right and 2 wrong, and 204 right and 8 wrong. Those wrong are nearly all of a second vehicle in the
/// picture; the ninth is a "not the wanted one" about such a one, which was not counted for the website.
#[test]
fn as_good_as_the_website() {
    for (set, right, wrong) in [("data", 318, 2), ("data-holdout", 205, 9)] {
        for other in [false, true] {
            let got = count(set, other);
            assert!(got.right >= right && got.wrong <= wrong && got.closed == 0, "{set}: {got:?}");
        }
    }
}
