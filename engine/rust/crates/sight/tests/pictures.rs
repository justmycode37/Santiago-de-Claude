//! Trams and buses filmed in Bern (tools/display-bench): what each single picture says, against what the vehicle really was.

mod common;
use common::*;
use kante_sight::display::{compare, observe, Board, Departure, Observation, One, Shows, Vehicle};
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
    for (set, right, wrong) in [("data", 339, 2), ("data-holdout", 264, 9)] {
        for other in [false, true] {
            let got = count(set, other);
            assert!(got.right >= right && got.wrong <= wrong && got.closed == 0, "{set}: {got:?}");
        }
    }
}

/// Text from `x` on, in one box or with a box for each word.
fn written(text: &str, x: f64, in_words: bool) -> Vec<Seen> {
    const LETTER: f64 = 0.012;
    let seen = |text: &str, from: usize| {
        let at = Area::new(x + from as f64 * LETTER, 0.1, text.chars().count() as f64 * LETTER, 0.05);
        Seen { text: text.into(), at, score: 0.95 }
    };
    if !in_words {
        return vec![seen(text, 0)];
    }
    let mut from = 0;
    let word = |w: &str| {
        from += w.chars().count() + 1;
        seen(w, from - w.chars().count() - 1)
    };
    text.split(' ').map(word).collect()
}

/// Every line and destination of the timetable, shown to somebody waiting at one of its stops: once with it on the board, and once
/// without, where it must not pass for another. In one piece, in words, and beside the display of a line from elsewhere.
/// Two vehicles in one box: whatever is named is one of the two, and never the number of one with the name of the other. (Lines
/// without a number, like "EXT", cannot be told from a name.)
#[test]
fn two_displays() {
    let data = Data::load();
    let (mut all, mut named, mut wrong) = (0, 0, Vec::new());
    for stop in data.stops.iter().step_by(100) {
        let listed = listed(&data, &stop.id);
        for i in 0..listed.len() {
            let two = [&listed[i], &listed[(i + 1) % listed.len()]];
            if two.iter().any(|d| !d.line.contains(|c: char| c.is_ascii_digit())) {
                continue;
            }
            let text = |d: &Departure| format!("{} {}", d.line.to_uppercase(), stop_name(d));
            let (a, b) = (text(two[0]), text(two[1]));
            let mut low = written(&b, 0.6, true);
            low.iter_mut().for_each(|t| t.at.y += 0.03);
            let ways = [
                written(&format!("{a} {b}"), 0.05, false),
                written(&format!("{a} {b}"), 0.05, true),
                [written(&a, 0.05, false), written(&b, 0.6, false)].concat(),
                [written(&a, 0.05, true), low].concat(),
            ];
            for (way, texts) in ways.into_iter().enumerate() {
                let got = compare(&Observation { texts, quality: 1.0 }, &Board::new(&listed, Some(0), &[]));
                all += 1;
                let Shows::One(one) = got.shows else { continue };
                named += 1;
                let is_one =
                    |d: &usize| two.iter().any(|t| t.line == listed[*d].line && stop_name(t) == stop_name(&listed[*d]));
                if got.sure >= 0.35 && !one.departures.iter().any(is_one) {
                    let d = &listed[one.departures[0]];
                    wrong.push(format!("{way}: {a} | {b} as {} {} {:.2}", d.line, d.destination, got.sure));
                }
            }
        }
    }
    wrong.sort();
    wrong.dedup();
    println!("two displays: {named} of {all} named, wrong {}: {wrong:#?}", wrong.len());
    assert!(named * 4 >= all && wrong.is_empty());
}

fn stop_name(d: &Departure) -> &str {
    d.destination.rsplit(',').next().unwrap().trim()
}

/// Every line and destination that leaves from a stop, once.
fn listed(data: &Data, stop: &str) -> Vec<Departure> {
    let mut out: Vec<Departure> = Vec::new();
    for s in data.services(stop) {
        for (line, to) in s.lines.iter().flat_map(|l| s.destinations.iter().map(move |d| (l, d))) {
            if !out.iter().any(|d| d.line == *line && d.destination == *to) {
                out.push(Departure { line: line.clone(), destination: to.clone(), vias: vec![] });
            }
        }
    }
    out
}

#[test]
fn every_destination() {
    let data = Data::load();
    let (mut all, mut right, mut wrong) = (0, 0, [Vec::new(), Vec::new()]);
    for stop in data.stops.iter().step_by(100) {
        let listed = listed(&data, &stop.id);
        for (i, shown) in listed.iter().enumerate() {
            let name = shown.destination.rsplit(',').next().unwrap().trim();
            let own = format!("{} {name}", shown.line.to_uppercase());
            let mut say = |board: &[Departure], is_listed: bool, texts: Vec<Seen>| {
                let got = compare(&Observation { texts, quality: 1.0 }, &Board::new(board, Some(0), &[]));
                if let Shows::One(one) = got.shows {
                    let named = &board[one.departures[0]];
                    let same =
                        named.line == shown.line && words(&named.destination).concat().ends_with(&words(name).concat());
                    right += usize::from(is_listed && same);
                    if got.sure >= 0.35 && !same {
                        wrong[usize::from(is_listed)].push(format!(
                            "{} {name} as {} {} {:.2}",
                            shown.line, named.line, named.destination, got.sure
                        ));
                    }
                }
            };
            let ways = || {
                let beside = [written(&own, 0.05, false), written("987 Nirgendwo", 0.7, false)].concat();
                [written(&own, 0.05, false), written(&own, 0.05, true), beside]
            };
            for texts in ways() {
                say(&listed, true, texts);
            }
            let others: Vec<Departure> =
                listed.iter().enumerate().filter(|(j, _)| *j != i).map(|(_, d)| d.clone()).collect();
            for texts in ways() {
                say(&others, false, texts);
            }
            all += 3;
        }
    }
    wrong.iter_mut().for_each(|w| {
        w.sort();
        w.dedup();
    });
    println!("{right} of {all} named, wrong {} and {}: {wrong:#?}", wrong[1].len(), wrong[0].len());
    assert!(right * 100 >= all * 75 && wrong[1].is_empty() && wrong[0].len() * 200 <= all);
}
