//! The 162 photos of stop signs (tools/scan-ocr-bench), as the website's reader read them (shared/ar-cases/signs.json), against
//! what really stands on them (tools/scan-ocr-bench/manifest.json).

mod common;
use common::*;
use kante_sight::sign::{reach, read, By, Here, Nearby};
use kante_sight::text::words;
use kante_sight::{Area, Seen};

#[test]
fn photos() {
    let data = Data::load();
    let country = data.country();
    let truth = json("tools/scan-ocr-bench/manifest.json");
    let last = |i: usize| words(data.stops[i].name.rsplit(',').next().unwrap()).concat();
    let full = |i: usize| words(&data.stops[i].name).concat();
    // (a square's tram stop and its bus stop have one sign)
    let same = |a: usize, b: usize| {
        let edges = |i: usize| data.stops[i].edges.iter().map(|e| e.0);
        a == b || (last(a) == last(b) || full(a) == full(b)) && edges(a).any(|x| edges(b).any(|y| metres(x, y) < 500.0))
    };
    let (mut right, mut wrong, mut edges, mut wrong_edges, mut conflicts) = (0, vec![], 0, vec![], vec![]);
    let (mut free_right, mut free_wrong, mut away) = (0, vec![], 0);
    for photo in list(&json("shared/ar-cases/signs.json")) {
        let id = str(&photo["id"]);
        let real = list(&truth["photos"]).iter().find(|p| p["id"] == id).unwrap();
        let stop = data.at[str(&real["uic"])];
        let here = (num(&photo["gps"][0]), num(&photo["gps"][1]));
        let texts: Vec<_> = list(&photo["lines"]).iter().map(seen).collect();
        let aspect = num(&photo["width"]) / num(&photo["height"]);

        let (ids, stops) = data.around(here, reach(15.0));
        let nearby = Nearby::new(&stops);
        let near = Here::At { position: here, nearby: &nearby, likely: Some(0) };
        let got = read(&texts, aspect, near, Some(&country));
        let named = got.stop.as_ref().filter(|_| got.sure).map(|h| ids[h.stop]);
        match named {
            Some(s) if same(s, stop) => right += 1,
            Some(s) => wrong.push(format!("{id}: {} for {}", data.stops[s].name, data.stops[stop].name)),
            None => {
                println!("{id} not enough for {}: {:?}", real["sign"], got.stop.as_ref().map(|h| (&h.name, h.score)))
            }
        }
        if let Some(e) = &got.elsewhere {
            conflicts.push(format!("{id}: {} {:?}", data.stops[e.hit.stop].name, e.hit));
        }
        if let (Some(e), Some(s)) = (&got.edge, &got.stop) {
            let place = &data.stops[ids[s.stop]];
            let label = &place.edges[e.edge].1;
            let about = format!("{id}: {label:?} by {:?}, really {:?}", e.by, real["edge"]);
            if real["edge"].is_string() && *label == str(&real["edge"]) {
                edges += 1;
            } else if e.by == By::Label || real["edge"].is_string() {
                wrong_edges.push(about);
            }
        }

        let got = read(&texts, aspect, Here::Unknown, Some(&country));
        match got.stop.filter(|_| got.sure).map(|h| h.stop) {
            Some(s) if same(s, stop) => free_right += 1,
            Some(s) => free_wrong.push(format!("{id}: {} for {}", data.stops[s].name, data.stops[stop].name)),
            None => {}
        }
        // the same sign, 30 km from where the phone thinks it is
        let there = (here.0 + 0.3, here.1 + 0.2);
        let (_, stops) = data.around(there, reach(15.0));
        let nearby = Nearby::new(&stops);
        let got = read(&texts, aspect, Here::At { position: there, nearby: &nearby, likely: None }, Some(&country));
        assert!(!got.sure, "{id}: a stop 30 km away has this sign's name");
        away += usize::from(got.elsewhere.is_some_and(|e| same(e.hit.stop, stop)));
    }
    println!("{right} right, edges {edges}; without a position {free_right} right; far away noticed {away}");
    assert_eq!([wrong, wrong_edges, conflicts, free_wrong], [const { Vec::<String>::new() }; 4]);
    assert!(right >= 118 && edges >= 2 && free_right >= 59 && away >= 61);
}

/// A sign with nothing but the stop's name, at each of the country's stops: never another stop's name.
#[test]
fn every_stop() {
    let data = Data::load();
    let country = data.country();
    let (mut right, mut free, mut all) = (0, 0, 0);
    // (every 20th: a second, and all of them give the same)
    for stop in data.stops.iter().step_by(20) {
        let (_, stops) = data.around(stop.edges[0].0, reach(15.0));
        let name = stop.name.rsplit(',').next().unwrap().trim();
        let sign = Seen { text: name.into(), at: Area::new(0.2, 0.4, 0.6, 0.1), score: 0.95 };
        let nearby = Nearby::new(&stops);
        let got = read(
            std::slice::from_ref(&sign),
            1.0,
            Here::At { position: stop.edges[0].0, nearby: &nearby, likely: None },
            None,
        );
        all += 1;
        // (and without a position only a name that no other place has)
        let far = read(std::slice::from_ref(&sign), 1.0, Here::Unknown, Some(&country));
        if let Some(hit) = far.stop.filter(|_| far.sure) {
            assert_eq!(data.stops[hit.stop].name, stop.name);
            free += 1;
        }
        if let Some(hit) = got.stop.filter(|_| got.sure) {
            let is = |of: &str| [words(of).concat(), words(of.rsplit(',').next().unwrap()).concat()];
            let read = &stops[hit.stop].name;
            assert!(is(read).iter().any(|r| is(&stop.name).contains(r)), "{} read as {read}", stop.name);
            right += 1;
        }
    }
    println!("{right} of {all}, without a position {free}");
    assert!(right * 100 >= all * 80);
}
