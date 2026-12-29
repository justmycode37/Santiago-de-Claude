//! How long one picture takes: `cargo run --release -p kante-sight --example speed`.

#[path = "../tests/common/mod.rs"]
mod common;
use common::*;
use kante_sight::display::{compare, observe, Board, Departure, Vehicle};
use kante_sight::sign::{reach, read, Here, Nearby};
use kante_sight::{Area, Seen};
use std::hint::black_box;
use std::time::Instant;

/// The middle and the slowest of all, each the best of five tries.
fn report<T>(what: &str, items: &[T], mut run: impl FnMut(&T)) {
    let mut times: Vec<f64> = items
        .iter()
        .map(|i| {
            let once = |_| {
                let start = Instant::now();
                run(i);
                start.elapsed().as_secs_f64() * 1e3
            };
            (0..5).map(once).fold(f64::INFINITY, f64::min)
        })
        .collect();
    times.sort_by(f64::total_cmp);
    println!(
        "{what}: {:.3} ms, slowest {:.3} ms ({} times)",
        times[times.len() / 2],
        times[times.len() - 1],
        times.len()
    );
}

fn main() {
    let data = Data::load();
    report("the country's stops made ready", &[()], |_| drop(black_box(data.country())));
    let country = data.country();

    let photos = json("shared/ar-cases/signs.json");
    let photos: Vec<_> = list(&photos)
        .iter()
        .map(|p| {
            let here = (num(&p["gps"][0]), num(&p["gps"][1]));
            let (_, stops) = data.around(here, reach(180.0));
            let texts: Vec<Seen> = list(&p["lines"]).iter().map(seen).collect();
            (here, stops, texts, num(&p["width"]) / num(&p["height"]))
        })
        .collect();
    report("the stops around made ready", &photos, |p| drop(black_box(Nearby::new(&p.1))));
    let photos: Vec<_> =
        photos.iter().map(|(here, stops, texts, aspect)| (*here, Nearby::new(stops), texts, *aspect)).collect();
    report("a sign with its position", &photos, |(position, nearby, texts, aspect)| {
        let here = Here::At { position: *position, nearby, likely: Some(0) };
        drop(black_box(read(texts, *aspect, here, Some(&country))));
    });
    report("a sign without a position", &photos, |(_, _, texts, aspect)| {
        drop(black_box(read(texts, *aspect, Here::Unknown, Some(&country))));
    });

    let bern = json("tools/display-bench/data/bern-board.json");
    let mut departures: Vec<Departure> = list(&bern["candidates"])
        .iter()
        .map(|c| Departure { line: str(&c["line"]).into(), destination: str(&c["destination"]).into(), vias: vec![] })
        .collect();
    let few = departures.len();
    // (a large station: as many as an app keeps)
    for i in 0..200 - few {
        let mut d = departures[i % few].clone();
        d.line = format!("{}", 100 + i);
        departures.push(d);
    }
    let boards = [&departures[..few], &departures[..]];
    report("a board made ready", &boards, |d| drop(black_box(Board::new(d, Some(0), &[]))));
    let ocr = json("tools/display-bench/data/bern-video-ocr.json");
    let area = |b: &serde_json::Value| Area::new(num(&b[0]), num(&b[1]), num(&b[2]), num(&b[3]));
    let vehicles: Vec<_> = list(&ocr["frames"])
        .iter()
        .flat_map(|f| list(&f["vehicles"]))
        .map(|v| {
            let text = |t: &serde_json::Value| Seen {
                text: str(&t["text"]).into(),
                at: area(&t["box"]),
                score: num(&t["score"]),
            };
            let texts: Vec<Seen> = list(&v["texts"]).iter().map(text).collect();
            (texts, Vehicle { at: area(&v["box"]), score: num(&v["score"]) })
        })
        .filter(|v| !v.0.is_empty())
        .collect();
    for board in boards {
        let ready = Board::new(board, Some(0), &[]);
        report(&format!("a display against {} departures", board.len()), &vehicles, |(texts, vehicle)| {
            drop(black_box(compare(&observe(texts, *vehicle, &[]), &ready)));
        });
    }
}
