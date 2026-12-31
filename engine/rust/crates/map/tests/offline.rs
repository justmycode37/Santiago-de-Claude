//! What the phones load ahead is what the engine asks for: without one of a tile's files it would never be built.
use kante_map::Style;
use serde_json::{json, Value};

fn ask(question: Value) -> Value {
    let said: Value =
        serde_json::from_str(&kante_rules::answer(&json!({ "map-files": question }).to_string())).unwrap();
    said["is"].clone()
}

#[test]
fn every_file_of_the_drawn_map_is_kept_and_all_of_its_tiles_are_loaded_ahead() {
    let round = ask(json!({ "place": { "at": { "lat": 46.9488, "lon": 7.4391 }, "now": 0 } }));
    let ahead: Vec<&str> =
        round["start"][0]["files"].as_array().unwrap().iter().map(|f| f["address"].as_str().unwrap()).collect();
    let shelf = |address: String| {
        let kept = ask(json!({ "file": { "address": &address, "located": true } }));
        kept["shelf"].as_str().unwrap_or_else(|| panic!("{address} is not kept")).to_owned()
    };
    for name in ["light", "dark", "satellite"] {
        let style = Style::read(name).unwrap();
        for s in &style.sources {
            // (Bern's, from the farthest zoom to the nearest with tiles of its own)
            for (z, x, y) in [(5, 16, 11), (10, 533, 360), (14, 8530, 5765)] {
                assert!(z <= s.deepest);
                let fill = |(key, n): (&str, u32), a: String| a.replace(key, &n.to_string());
                let address =
                    [("{z}", z.into()), ("{x}", x), ("{y}", y)].into_iter().fold(s.address.clone(), |a, k| fill(k, a));
                assert!(ahead.contains(&address.as_str()), "{name}: {address}");
                assert_eq!(shelf(address), "located");
            }
            assert_eq!(s.deepest, 14);
        }
        assert_eq!(shelf(format!("{}@2x.png", style.sprite)), "common");
        let letters = style.letters.replace("{fontstack}", "Frutiger%20Neue%20Regular").replace("{range}", "0-255");
        assert_eq!(shelf(letters), "common");
        if let Some(p) = style.photos {
            assert_eq!(shelf(p.address.replace("{z}/{x}/{y}", "20/545000/369000")), "located");
        }
    }
    assert_eq!(shelf("https://tiles.mapterhorn.com/12/2132/1441.webp".into()), "located");
}
