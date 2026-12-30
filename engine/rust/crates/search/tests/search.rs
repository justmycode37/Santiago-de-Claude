//! Behaviour of the geocoder on a small hand-made world.

use kante_core::{BBox, LatLon, Station, Timetable};
use kante_search::{
    build_from_raw, Hit, HitKind, PoiInfo, RawData, SearchIndex, CLASS_NATURE, CLASS_PLACE_MAJOR, CLASS_PLACE_MINOR,
    CLASS_POI,
};

const BERN: (f64, f64) = (46.9488, 7.4391);
const ZURICH: (f64, f64) = (47.3782, 8.5402);
const WINTERTHUR: (f64, f64) = (47.4977, 8.7394);
fn ll(lat: f64, lon: f64) -> LatLon {
    LatLon::from_deg(lat, lon)
}
fn names(hits: &[Hit]) -> Vec<&str> {
    hits.iter().map(|h| h.name.as_str()).collect()
}
fn first(ix: &SearchIndex, q: &str) -> Hit {
    ix.search(q, None, 5).into_iter().next().unwrap_or_else(|| panic!("no result for {q:?}"))
}
fn tt_of(rows: &[(&str, &str, f64, f64, u32, bool)]) -> Timetable {
    let stations = rows
        .iter()
        .map(|&(id, name, lat, lon, weight, rail)| Station {
            gtfs_id: id.into(),
            name: name.into(),
            pos: ll(lat, lon),
            didok: 0,
            stops: vec![],
            weight,
            modes: if rail { 1 } else { 4 },
        })
        .collect();
    Timetable { feed_version: "test-feed".into(), stations, ..Timetable::default() }
}
fn world() -> SearchIndex {
    let tt = tt_of(&[
        ("8507000", "Bern", BERN.0, BERN.1, 10_000, true),
        ("8576646", "Bern, Bahnhof", 46.9481, 7.4402, 3_700, false),
        ("8516161", "Bern Wankdorf", 46.9678, 7.4655, 3_400, true),
        ("8590048", "Bern, Bundesplatz", 46.9470, 7.4439, 700, false),
        ("8589775", "Luzern, Bundesplatz", 47.0464, 8.3083, 860, false),
        ("8579896", "Bern, Hirschengraben", 46.9461, 7.4378, 3_000, false),
        ("8590100", "Bern, Kornhausplatz", 46.9489, 7.4474, 900, false),
        ("8503000", "Zürich HB", ZURICH.0, ZURICH.1, 16_000, true),
        ("8503006", "Zürich Oerlikon", 47.4115, 8.5441, 8_800, true),
        ("8591067", "Zürich, Bahnhofstrasse/HB", 47.3762, 8.5395, 2_000, false),
        ("8501008", "Genève", 46.2102, 6.1425, 4_400, true),
        ("8501026", "Genève-Aéroport", 46.2325, 6.1120, 2_000, true),
        ("8506302", "St. Gallen", 47.4232, 9.3699, 5_100, true),
        ("8504415", "Busswil BE", 47.0987, 7.3186, 1_200, true),
        ("8505213", "Bellinzona", 46.1954, 9.0295, 2_500, true),
        ("8500010", "Basel SBB", 47.5474, 7.5896, 4_400, true),
        ("8507364", "Jungfraujoch", 46.5475, 7.9821, 120, true),
        ("8504221", "Neuchâtel", 46.9967, 6.9358, 3_000, true),
    ]);
    let mut raw = RawData::default();
    for n in 1..=40u32 {
        raw.add_addr("Bundesgasse", &n.to_string(), "3011", "Bern", ll(46.9462, 7.4380 + n as f64 * 0.0002));
    }
    for (st, hn, pc, town, lat, lon) in [
        ("Bundesgasse", "3a", "3011", "Bern", 46.9463, 7.4386),
        ("Bundesgasse", "7", "3011", "Bern", 46.94621, 7.43941),
        ("Bundesgasse", "42", "", "", 46.9462, 7.4466),
        ("Schauplatzgasse", "9", "3011", "", 46.9471, 7.4420),
        ("Schauplatzgasse", "11", "", "Bern", 46.9471, 7.4422),
        ("Kornhausplatz", "18", "3011", "Bern", 46.9488, 7.4471),
        ("Kornhausplatz", "12-14", "3011", "Bern", 46.9486, 7.4472),
        ("Bahnhofstrasse", "10", "8001", "Zürich", 47.3681, 8.5400),
        ("Bahnhofstrasse", "12", "8001", "Zürich", 47.3690, 8.5398),
        ("Bahnhofstrasse", "100", "8001", "Zürich", 47.3760, 8.5396),
        ("Bahnhofstrasse", "10", "2502", "Biel/Bienne", 47.1340, 7.2440),
        ("Bahnhofstr.", "10", "3600", "Thun", 46.7560, 7.6290),
        ("Rue du Mont-Blanc", "3", "1201", "Genève", 46.2074, 6.1466),
        ("Rue du 23-Juin", "5", "2900", "Porrentruy", 47.4150, 7.0750),
    ] {
        raw.add_addr(st, hn, pc, town, ll(lat, lon));
    }
    raw.add_street("Zytgloggelaube", &[ll(46.9479, 7.4478), ll(46.9479, 7.4486), ll(46.9479, 7.4494)]);
    raw.add_street("Bundesgasse", &[ll(46.9461, 7.4382), ll(46.9461, 7.4460)]);
    for (name, alt, label, score, class, pc, town, lat, lon, code, tags) in [
        ("Bern", "Berne Berna", "City", 70, CLASS_PLACE_MAJOR, "", "", 46.9485, 7.4522, 4, Some(("place:city", 30))),
        ("Zürich", "Zurich Zurigo", "City", 70, CLASS_PLACE_MAJOR, "", "", 47.3744, 8.5410, 8, None),
        ("Wabern", "", "Village", 52, CLASS_PLACE_MINOR, "", "", 46.9290, 7.4480, 12, None),
        (
            "Zytglogge",
            "Zeitglockenturm Clock Tower",
            "Attraction",
            60,
            CLASS_POI,
            "3011",
            "Bern",
            46.9480,
            7.4478,
            16,
            None,
        ),
        ("Coop", "", "Supermarket", 34, CLASS_POI, "3011", "Bern", 46.9486, 7.4397, 20, None),
        ("Coop", "", "Supermarket", 34, CLASS_POI, "8001", "Zürich", 47.3767, 8.5422, 24, None),
        ("Coop", "", "Supermarket", 34, CLASS_POI, "3600", "Thun", 46.7570, 7.6280, 28, None),
        (
            "Dr. Noyer",
            "apotheke pharmacie",
            "Pharmacy",
            32,
            CLASS_POI,
            "3011",
            "Bern",
            46.9481,
            7.4376,
            32,
            Some(("amenity:pharmacy shop:chemist", 4)),
        ),
        ("Universität Bern", "", "University", 62, CLASS_POI, "3012", "Bern", 46.9511, 7.4379, 36, None),
        ("Zentrum Paul Klee", "", "Museum", 62, CLASS_POI, "3006", "Bern", 46.9491, 7.4743, 40, None),
        ("Paul Klee", "", "Café", 30, CLASS_POI, "1025", "Saint-Sulpice", 46.5182, 6.5680, 44, None),
        (
            "Verkehrshaus der Schweiz",
            "Swiss Museum of Transport",
            "Museum",
            62,
            CLASS_POI,
            "6006",
            "Luzern",
            47.0528,
            8.3365,
            48,
            None,
        ),
        ("McDonald's", "", "Fast food", 28, CLASS_POI, "3011", "Bern", 46.9487, 7.4403, 52, None),
        (
            "Bundeshaus",
            "",
            "Government office",
            48,
            CLASS_POI,
            "",
            "",
            46.9465,
            7.4442,
            56,
            Some(("office:government", 3)),
        ),
        ("Gurten", "", "Peak", 36, CLASS_NATURE, "", "", 46.9173, 7.4438, 60, None),
    ] {
        raw.add_poi(name, alt, label, score, class, pc, town, ll(lat, lon), code);
        if let Some((t, n)) = tags {
            raw.add_poi_tags(t, n);
        }
    }
    let sakura_img = "https://commons.wikimedia.org/wiki/Special:FilePath/Sakura.jpg?width=400";
    let r_info = |cu: &str, di: &str, web: &str, oh: &str, img: &str, wd: &str| PoiInfo {
        cuisine: cu.into(),
        diet: di.into(),
        website: web.into(),
        opening_hours: oh.into(),
        image: img.into(),
        wikidata: wd.into(),
        ..Default::default()
    };
    for (name, sc, pc, town, lat, lon, code, info, kw, tags, nt) in [
        (
            "Da Mario",
            33,
            "3011",
            "Bern",
            46.9490,
            7.4410,
            64,
            r_info("Italian, Pizza", "", "https://damario.example", "Mo-Sa 11:00-23:00", "", ""),
            "italian italienisch pizza pizzeria",
            "amenity:restaurant",
            12,
        ),
        (
            "Napoli",
            30,
            "8001",
            "Zürich",
            47.3770,
            8.5400,
            68,
            r_info("Pizza", "", "", "", "", ""),
            "pizza pizzeria",
            "amenity:restaurant",
            5,
        ),
        (
            "Sakura",
            30,
            "3011",
            "Bern",
            46.9478,
            7.4430,
            72,
            r_info("Sushi, Japanese", "", "", "", sakura_img, "Q4242"),
            "sushi japanese japanese japanisch",
            "amenity:restaurant tourism:hotel",
            8,
        ),
        (
            "Tibits",
            33,
            "3011",
            "Bern",
            46.9486,
            7.4403,
            76,
            r_info("", "Vegan options, Vegetarian", "", "", "", ""),
            "vegan vegetarian vegetarisch",
            "amenity:restaurant",
            6,
        ),
    ] {
        raw.add_poi(name, "", "Restaurant", sc, CLASS_POI, pc, town, ll(lat, lon), code);
        raw.add_poi_info(&info, kw);
        raw.add_poi_tags(tags, nt);
    }
    raw.add_tag_only(
        "",
        "UBS",
        "Cash machine",
        "amenity:atm",
        "",
        "",
        ll(46.9484, 7.4395),
        80,
        &PoiInfo { wheelchair: "yes".into(), ..Default::default() },
    );
    raw.add_tag_only(
        "WC Bahnhof",
        "",
        "Toilets",
        "amenity:toilets",
        "Bahnhofplatz",
        "1",
        ll(46.9483, 7.4392),
        84,
        &PoiInfo::default(),
    );
    raw.add_tag_only("", "", "Car park", "amenity:parking", "", "", ll(46.9500, 7.4380), 88, &PoiInfo::default());
    build_from_raw(&tt, &raw)
}
fn east() -> SearchIndex {
    let tt = tt_of(&[
        ("8506131", "Eschenz", 47.6454, 8.8766, 1_500, true),
        ("8502022", "Eschenbach LU", 47.1324, 8.3228, 1_400, true),
        ("8509613", "Eschen, Dorfplatz", 47.2123, 9.5239, 300, false),
        ("8503135", "Steg", 47.3539, 8.9324, 2_500, true),
        ("8501603", "Gampel-Steg", 46.3065, 7.7476, 2_200, true),
        ("8509627", "Steg FL, Tunnel", 47.1138, 9.5717, 100, false),
        ("8574362", "Planken, Schulhaus", 47.1857, 9.5458, 100, false),
    ]);
    let mut raw = RawData::default();
    for (name, label, score, class, pc, town, lat, lon, code) in [
        ("Eschen", "Village", 52, CLASS_PLACE_MINOR, "9492", "Eschen", 47.2126, 9.5233, 4),
        ("Eschenberg", "Peak", 55, CLASS_NATURE, "", "Winterthur", 47.4813, 8.7353, 8),
        ("Eschenbergturm", "Viewpoint", 52, CLASS_POI, "", "Winterthur", 47.4811, 8.7349, 12),
        ("Steg", "Village", 52, CLASS_PLACE_MINOR, "9497", "Triesenberg", 47.1126, 9.5767, 16),
        ("Steg", "Hamlet", 40, CLASS_PLACE_MINOR, "3616", "Schwarzenegg", 46.7881, 7.7238, 20),
        ("Planken", "Village", 52, CLASS_PLACE_MINOR, "9498", "Planken", 47.1859, 9.5452, 24),
        ("Liechtensteinisches Landesspital", "Hospital", 60, CLASS_POI, "9490", "Vaduz", 47.1347, 9.5227, 28),
        ("Kunstmuseum Liechtenstein", "Museum", 60, CLASS_POI, "9490", "Vaduz", 47.1395, 9.5221, 32),
        ("Kunst Museum Winterthur", "Museum", 60, CLASS_POI, "8400", "Winterthur", 47.5016, 8.7304, 36),
    ] {
        raw.add_poi(name, "", label, score, class, pc, town, ll(lat, lon), code);
    }
    for (hn, lon) in [("11", 8.7400), ("11.1", 8.7403), ("13", 8.7410)] {
        raw.add_addr("Erlenring", hn, "8400", "Winterthur", ll(47.5000, lon));
    }
    build_from_raw(&tt, &raw)
}
#[test]
fn search_ranking_spellings_addresses_and_typos() {
    for q in ["Neuenburg", "neuenburg", "Neuenbur"] {
        assert_eq!(first(&world(), q).name, "Neuchâtel", "{q}");
    }
    let ix = world();
    for (q, want) in [
        ("bern bahnhof", "Bern, Bahnhof"),
        ("bahnhof bern", "Bern, Bahnhof"),
        ("3 rue du mont-blanc genève", "Rue du Mont-Blanc 3"),
        ("genève mont-blanc rue du 3", "Rue du Mont-Blanc 3"),
        ("mcdonalds", "McDonald's"),
        ("mcdonald's bern", "McDonald's"),
        ("bern bah", "Bern, Bahnhof"),
        ("zyt", "Zytglogge"),
        ("geneve aer", "Genève-Aéroport"),
        ("uni bern", "Universität Bern"),
        ("z", "Zürich HB"),
        ("wankdorf", "Bern Wankdorf"),
        ("jungfraujoch", "Jungfraujoch"),
        ("bern hb", "Bern"),
        ("gare genève", "Genève"),
        ("basel hb", "Basel SBB"),
        ("paul klee", "Zentrum Paul Klee"),
        ("zeitglockenturm", "Zytglogge"),
        ("apotheke", "Dr. Noyer"),
        ("pharmacie bern", "Dr. Noyer"),
        ("bundesgasse 3a", "Bundesgasse 3a"),
        ("Bundesgasse 3A bern", "Bundesgasse 3a"),
        ("kornhausplatz 12", "Kornhausplatz 12-14"),
        ("rue du 23 juin 5", "Rue du 23-Juin 5"),
        ("rue du 23 juin", "Rue du 23-Juin"),
        ("bundesgasse 999", "Bundesgasse"),
        ("zurihc hb", "Zürich HB"),
        ("bundesgase 3 bern", "Bundesgasse 3"),
        ("zytgloge", "Zytglogge"),
    ] {
        assert_eq!(first(&ix, q).name, want, "{q}");
    }
    for (qs, want) in [
        (&["zürich hb", "ZURICH HB", "zuerich hb", "zurich hbf", "Zürich Hauptbahnhof", "zurigo hb"][..], "Zürich HB"),
        (&["geneve aero", "Genève-Aéroport", "genf flughafen", "geneva airport"], "Genève-Aéroport"),
        (&["genf", "geneva", "geneve", "Genève"], "Genève"),
        (&["st gallen", "st. gallen", "sankt gallen", "saint gallen", "sankt gal"], "St. Gallen"),
        (
            &[
                "hirschengrabn",
                "hirschengrabenn",
                "hirschengarben",
                "hirschengrabem",
                "xirschengraben",
                "hirshengraben",
                "hirshengr",
            ],
            "Bern, Hirschengraben",
        ),
    ] {
        for q in qs {
            assert_eq!(first(&ix, q).name, want, "{q}");
        }
    }
    for q in
        ["bahnhofstr 10 zurich", "bahnhofstr. 10 zürich", "Bahnhofstrasse 10, 8001 Zürich", "bahnhofstraße 10 zuerich"]
    {
        let h = first(&ix, q);
        assert_eq!((h.name.as_str(), h.detail.as_str()), ("Bahnhofstrasse 10", "8001 Zürich"), "{q}");
    }
    for (q, detail) in [
        ("bahnhofstrasse 10 thun", "3600 Thun"),
        ("coop thun", "Supermarket · Thun"),
        ("bundeshaus", "Government office · Bern"),
        ("gurten", "Peak · Bern"),
        ("wabern", "Village · 3011 Bern"),
        ("bahnhofstrasse 10 8001", "8001 Zürich"),
        ("bahnhofstrasse 10 biel", "2502 Biel/Bienne"),
        ("bundesgasse 42", "3011 Bern"),
        ("schauplatzgasse 9", "3011 Bern"),
        ("schauplatzgasse 11", "3011 Bern"),
    ] {
        assert_eq!(first(&ix, q).detail, detail, "{q}");
    }
    assert!(
        ["xylophon", "", "  ,; "].into_iter().all(|q| ix.search(q, None, 5).is_empty())
            && ix.search("bern", None, 0).is_empty()
    );
    assert_eq!((first(&ix, "bern xylophon").name, ix.search("b", None, 3).len()), (first(&ix, "bern").name, 3));
    let bern = ix.search("bern", None, 6);
    assert_eq!(
        (
            bern[0].name.as_str(),
            bern[0].kind,
            bern[0].id.as_str(),
            bern[0].station,
            bern[0].detail.as_str(),
            bern[1].name.as_str()
        ),
        ("Bern", HitKind::Station, "st:8507000", Some(0), "", "Bern, Bahnhof")
    );
    let city = bern.iter().position(|h| h.kind == HitKind::Poi && h.name == "Bern").expect("city");
    assert!(
        city >= 2
            && bern[city].detail == "City"
            && first(&ix, "hirschengrabn").score < first(&ix, "hirschengraben").score
    );
    for (q, lim, want) in [
        ("zurich", 2, &["Zürich HB", "Zürich Oerlikon"][..]),
        ("be", 2, &["Bern", "Bellinzona"]),
        ("bundesplatz", 2, &["Luzern, Bundesplatz", "Bern, Bundesplatz"]),
        ("bern bahnhof", 2, &["Bern, Bahnhof", "Bern"]),
        ("bellinzona", 5, &["Bellinzona"]),
    ] {
        assert_eq!(names(&ix.search(q, None, lim)), want, "{q}");
    }
    assert_eq!(
        ix.search("zytglogge", None, 5).iter().map(|h| h.kind).collect::<Vec<_>>(),
        [HitKind::Poi, HitKind::Address]
    );
    let (z, v) = (first(&ix, "zytglogge"), ix.search("luzern verkehrshaus", None, 3));
    assert_eq!(
        (z.kind, z.detail.as_str(), z.id.as_str(), z.station, v[0].name.as_str(), v[0].detail.as_str()),
        (HitKind::Poi, "Attraction · Bern", "poi:16", None, "Verkehrshaus der Schweiz", "Museum · Luzern")
    );
    for q in [
        "bundesgasse 3 bern",
        "bundesgasse 3",
        "Bundesgasse 3, 3011 Bern",
        "3 bundesgasse",
        "bern bundesgasse 3",
        "bundesgasse 3 3011",
    ] {
        let h = first(&ix, q);
        assert_eq!(
            (h.kind, h.name.as_str(), h.detail.as_str(), h.id.starts_with("addr:")),
            (HitKind::Address, "Bundesgasse 3", "3011 Bern", true),
            "{q}"
        );
    }
    let (typing, done) = (ix.search("bundesgasse 3", None, 6), ix.search("bundesgasse 3 bern", None, 6));
    assert!(
        names(&typing)[..2] == ["Bundesgasse 3", "Bundesgasse 3a"]
            && typing[2..].iter().all(|h| h.name.starts_with("Bundesgasse 3") && h.name.len() == 14)
    );
    assert!(
        names(&done)[..2] == ["Bundesgasse 3", "Bundesgasse 3a"] && done[2..].iter().all(|h| h.name == "Bundesgasse")
    );
    let k = ix.search("kornhausplatz 18", None, 3);
    assert_eq!(
        (
            k[0].kind,
            k[0].name.as_str(),
            ix.search("bahnhofstrasse 10", None, 5).iter().filter(|h| h.name == "Bahnhofstrasse 10").count(),
            ix.search("bundesgasse 7 bern", None, 5).iter().filter(|h| h.name.starts_with("Bundesgasse 7")).count()
        ),
        (HitKind::Address, "Kornhausplatz 18", 3, 1)
    );
    let s = ix.search("bundesgas", None, 5).into_iter().find(|h| h.kind == HitKind::Address).expect("street");
    assert!(
        (s.name.as_str(), s.detail.as_str()) == ("Bundesgasse", "3011 Bern")
            && s.pos.dist_m(&ll(46.9462, 7.4422)) < 150.0
    );
    let mut towns: Vec<String> = ix
        .search("bahnhofstrasse", None, 10)
        .into_iter()
        .filter(|h| h.kind == HitKind::Address)
        .map(|h| h.detail)
        .collect();
    towns.sort();
    let z = first(&ix, "zytgloggelaube");
    assert_eq!(
        (towns, z.kind, z.detail.as_str()),
        (vec!["2502 Biel/Bienne".into(), "3600 Thun".into(), "8001 Zürich".into()], HitKind::Address, "3011 Bern")
    );
    for q in ["bundesgasse 0", "bundesgasse 00", "bundesgasse 03"] {
        assert!(ix
            .search(q, None, 10)
            .iter()
            .all(|h| !h.name.starts_with("Bundesgasse ") || !h.name[12..].starts_with(|c: char| c.is_ascii_digit())));
    }
}
#[test]
fn proximity_bbox_resolve_reverse_cache_and_edge_cases() {
    let ix = world();
    let (near_bern, near_zurich) = (Some(ll(BERN.0, BERN.1)), Some(ll(ZURICH.0, ZURICH.1)));
    assert_eq!(
        (
            ix.search("coop", near_bern, 3)[0].detail.as_str(),
            ix.search("coop", near_zurich, 3)[0].detail.as_str(),
            ix.search("coop", near_bern, 3).len()
        ),
        ("Supermarket · Bern", "Supermarket · Zürich", 3)
    );
    assert_eq!(
        (
            ix.search("bahnhofstrasse 10", near_zurich, 3)[0].detail.as_str(),
            ix.search("bahnhofstrasse 10", Some(ll(47.1340, 7.2440)), 3)[0].detail.as_str()
        ),
        ("8001 Zürich", "2502 Biel/Bienne")
    );
    assert_eq!(
        (
            ix.search("bundesplatz", near_bern, 3)[0].name.as_str(),
            ix.search("bern", near_zurich, 3)[0].name.as_str(),
            ix.search("genève", near_zurich, 3)[0].name.as_str()
        ),
        ("Bern, Bundesplatz", "Bern", "Genève")
    );
    let b = ix.search("bahnhof", near_bern, 3);
    assert!(names(&b)[..2].contains(&"Bern") && names(&b)[..2].contains(&"Bern, Bahnhof"));
    assert_eq!(
        (
            ix.search("b", near_zurich, 5)[0].name.as_str(),
            ix.search("b", None, 5)[0].name.as_str(),
            ix.search("bundesplatz", None, 1)[0].name.as_str()
        ),
        ("Zürich, Bahnhofstrasse/HB", "Bern", "Luzern, Bundesplatz")
    );
    assert_eq!(
        names(&ix.search_within("bundesplatz", None, Some(BBox::from_deg(46.94, 7.43, 46.95, 7.45)), 1)),
        ["Bern, Bundesplatz"]
    );
    assert!(ix.search_within("bundesplatz", None, Some(BBox::from_deg(45.9, 6.0, 46.0, 6.1)), 5).is_empty());
    let mut seen = 0;
    for q in [
        "bern",
        "zurich hb",
        "bundesgasse 3",
        "bundesgasse",
        "coop",
        "zytglogge",
        "bahnhofstrasse 10",
        "gurten",
        "b",
        "wabern",
        "zytgloggelaube",
    ] {
        for h in ix.search(q, None, 8) {
            let r = ix.resolve(&h.id).unwrap_or_else(|| panic!("resolve {}", h.id));
            assert_eq!(
                (r.kind, &r.id, &r.name, &r.detail, r.pos, r.station),
                (h.kind, &h.id, &h.name, &h.detail, h.pos, h.station)
            );
            seen += 1;
        }
    }
    assert!(seen > 30);
    for bad in [
        "",
        "st:",
        "st:nope",
        "poi:",
        "poi:x",
        "poi:999999",
        "poi:81",
        "addr:",
        "addr:-1",
        "addr:99999998",
        "addr:99999999",
        "coord:1,2",
        "bern",
    ] {
        assert!(ix.resolve(bad).is_none(), "{bad}");
    }
    let (h, s, p) = (
        ix.reverse(ll(46.94622, 7.43862)).expect("house"),
        ix.reverse(ll(46.9479, 7.4490)).expect("street"),
        ix.reverse(ll(46.94818, 7.43768)).expect("place"),
    );
    assert!(
        (h.kind, h.name.as_str(), h.detail.as_str()) == (HitKind::Address, "Bundesgasse 3", "3011 Bern")
            && h.score < 10.0
    );
    assert_eq!(
        (ix.resolve(&h.id).map(|r| r.name), s.name.as_str(), s.detail.as_str()),
        (Some("Bundesgasse 3".into()), "Zytgloggelaube", "3011 Bern")
    );
    assert_eq!(
        (
            ix.reverse(ll(46.9180, 7.4440)).unwrap().name.as_str(),
            ix.reverse(ll(46.9300, 7.4500)).unwrap().name.as_str()
        ),
        ("Gurten", "Wabern")
    );
    assert!(ix.reverse(ll(45.0, 12.0)).is_none() && ix.reverse(LatLon::NONE).is_none());
    assert!((p.name.as_str(), p.kind) == ("Dr. Noyer", HitKind::Poi) && p.score > 5.0 && p.score < 30.0);
    assert_eq!(
        (ix.reverse(ll(46.9464, 7.4442)).map(|h| h.name), ix.reverse(ll(46.94625, 7.4442)).map(|h| h.name)),
        (Some("Bundeshaus".into()), Some("Bundesgasse 31".into()))
    );
    let path = std::path::Path::new(env!("CARGO_TARGET_TMPDIR")).join("search-test.bin");
    kante_search::save(&path, &ix).unwrap();
    let back = kante_search::load(&path).unwrap();
    std::fs::remove_file(&path).ok();
    let bern = ll(BERN.0, BERN.1);
    let kinds = |ix: &SearchIndex| {
        names(&ix.search_tags(&["amenity:restaurant", "amenity:atm"], "", bern, None, 1500.0, 10)).join("|")
    };
    assert!(
        back.has_tags()
            && kinds(&back) == kinds(&ix)
            && (back.feed_version(), back.station_count()) == ("test-feed", 18)
    );
    for q in ["bern", "bundesgasse 3 bern", "coop", "hirschengrabn"] {
        assert_eq!(names(&back.search(q, None, 5)), names(&ix.search(q, None, 5)));
    }
    let st = back.stats();
    assert_eq!(
        (
            st.stations,
            st.places,
            st.houses,
            st.streets,
            back.search("da mario", None, 1)[0].info == ix.search("da mario", None, 1)[0].info
        ),
        (18, 19, 53, 9, true)
    );
    let long = "bern ".repeat(5000);
    for q in [
        "\u{0}\u{1f}",
        "'''",
        "💥💥💥 bern",
        "a b c d e f g h i j k l m n o p",
        "99999999999999999999 bern",
        "bundesgasse 99999",
        long.as_str(),
        "ßßßß",
        "ǅǅ",
        "bern\u{1f}x",
    ] {
        let _ = (ix.search(q, Some(bern), 10), ix.search(q, None, 10));
    }
    for id in ["addr:18446744073709551615", "poi:18446744073709551615", "addr:18446744073709551616"] {
        assert!(ix.resolve(id).is_none());
    }
    let _ = (
        ix.reverse(LatLon { lat: i32::MAX, lon: i32::MIN + 1 }),
        ix.search("bern", Some(LatLon { lat: i32::MAX, lon: i32::MAX }), 5),
    );
    let so =
        kante_search::build(&tt_of(&[("1", "Bern", BERN.0, BERN.1, 5, true), ("2", "", 0.0, 0.0, 1, true)]), &[], None)
            .unwrap();
    let empty = kante_search::build(&Timetable::default(), &[], None).unwrap();
    assert!(
        names(&so.search("ber", None, 5)) == ["Bern"] && so.reverse(bern).is_none() && so.resolve("st:2").is_none()
    );
    assert!(
        empty.search("bern", None, 5).is_empty() && empty.reverse(bern).is_none() && empty.resolve("st:1").is_none()
    );
    assert!(
        SearchIndex::default().search("bern", Some(bern), 5).is_empty()
            && SearchIndex::default().reverse(bern).is_none()
    );
}
fn category_tiles(ix: &SearchIndex) -> (kante_search::near::NearPlaces, std::sync::Arc<kante_core::Ground>) {
    let catalog = ix.near(|_, _| Ok(())).unwrap();
    let mut data = Vec::new();
    ix.kinds(&catalog, |name, tile| {
        data.push((name.to_owned(), tile));
        Ok(())
    })
    .unwrap();
    let ground = std::sync::Arc::new(kante_core::Ground::new([]));
    let mut places = kante_search::near::NearPlaces::new(catalog, ground.clone());
    for (name, tile) in data.into_iter().rev() {
        places.add_kinds(&name, tile).unwrap();
    }
    (places, ground)
}

#[test]
fn category_tiles_match_the_whole_index_including_extra_tags_and_unnamed_places() {
    let (ix, bern) = (world(), ll(BERN.0, BERN.1));
    let (local, ground) = category_tiles(&ix);
    for tags in [
        &["amenity:restaurant"][..],
        &["tourism:hotel"],
        &["amenity:pharmacy", "shop:chemist"],
        &["amenity:atm", "amenity:toilets"],
        &["amenity:parking"],
        &["tourism:hotel", "amenity:restaurant", "tourism:hotel"],
    ] {
        for within in [None, Some(BBox::around(bern, 480.0))] {
            for q in ["", "ubs", "pizza", "pizz", "da", "noyer", "japanisch", "nothing"] {
                for (limit, named) in [(1, 0), (2, 5), (10, 0)] {
                    let full = ix.search_tags_named(tags, q, bern, within, 1500., limit, named);
                    let tiled = local.search_tags_named(tags, q, bern, within, 1500., limit, named);
                    assert_eq!(tiled, full, "{tags:?} {q} {within:?}");
                    assert!(ground.take().is_empty());
                }
            }
        }
    }
}

#[test]
fn a_wide_category_search_declines_before_asking_for_tiles() {
    let mut raw = RawData::default();
    for n in 1..=14 {
        raw.add_poi("Foo", "", "Cafe", 20, CLASS_POI, "", "", ll(46.0 + n as f64 * 0.06, 7.5), n);
        raw.add_poi_tags("amenity:cafe", 1);
    }
    let ix = build_from_raw(&Timetable::default(), &raw);
    let catalog = ix.near(|_, _| Ok(())).unwrap();
    let ground = std::sync::Arc::new(kante_core::Ground::new([]));
    let local = kante_search::near::NearPlaces::new(catalog, ground.clone());
    let wide = BBox::from_deg(45.9, 7., 47.0, 8.);
    assert!(local.search_tags_named(&["amenity:cafe"], "", ll(46.3, 7.5), Some(wide), 1500., 10, 0).is_empty());
    assert_eq!(ground.take(), [kante_search::near::OUTSIDE_COVERAGE]);
}

#[test]
fn cuisines_details_tags_prominence_and_east_world() {
    let (ix, bern, zurich) = (world(), ll(BERN.0, BERN.1), ll(ZURICH.0, ZURICH.1));
    assert_eq!(
        (names(&ix.search("pizza", Some(bern), 5)), names(&ix.search("pizza", Some(zurich), 5))),
        (vec!["Da Mario", "Napoli"], vec!["Napoli", "Da Mario"])
    );
    for (q, want) in [
        ("pizzeria zürich", "Napoli"),
        ("sushi", "Sakura"),
        ("japanisch", "Sakura"),
        ("vegan", "Tibits"),
        ("fast food", "McDonald's"),
    ] {
        assert_eq!(first(&ix, q).name, want, "{q}");
    }
    let found = ix.search("restaurant", Some(bern), 10);
    assert!(
        names(&found)[..3] == ["Tibits", "Da Mario", "Sakura"]
            && names(&found).contains(&"Napoli")
            && !names(&ix.search("pi", Some(bern), 10)).contains(&"Da Mario")
    );
    let h = first(&ix, "da mario");
    let info = h.info.as_deref().expect("details");
    assert_eq!(
        (h.kind, h.icon.as_str(), h.category.as_str(), h.prominence, h.tag.as_str()),
        (HitKind::Poi, "restaurant", "Restaurant", Some(37), "amenity:restaurant")
    );
    assert_eq!(
        (info.cuisine.as_str(), info.website.as_str(), info.opening_hours.as_str(), info.image.as_str()),
        ("Italian, Pizza", "https://damario.example", "Mo-Sa 11:00-23:00", "")
    );
    assert_eq!(ix.resolve(&h.id).and_then(|r| r.info).as_deref(), Some(info));
    let s = first(&ix, "sakura");
    assert_eq!(
        (s.prominence, s.info.as_ref().map(|i| (i.image.as_str(), i.wikidata.as_str()))),
        (Some(58), Some(("https://commons.wikimedia.org/wiki/Special:FilePath/Sakura.jpg?width=400", "Q4242")))
    );
    let z = first(&ix, "zytglogge");
    assert_eq!(
        (
            z.info.is_none(),
            z.prominence,
            z.tag.as_str(),
            first(&ix, "bern hb").prominence,
            first(&ix, "bundesgasse 3").prominence
        ),
        (true, Some(0), "", None, None)
    );
    for (q, ic) in [
        ("zytglogge", "sight"),
        ("dr noyer", "pharmacy"),
        ("gurten", "mountain"),
        ("wabern", "village"),
        ("zürich hb", "station"),
        ("bundesgasse 3", "address"),
    ] {
        assert_eq!(first(&ix, q).icon, ic, "{q}");
    }
    assert!(ix
        .search("coop", None, 5)
        .iter()
        .all(|h| h.icon == "grocery" && h.category == "Supermarket" && h.info.is_none()));
    let restaurants = ix.search_tags(&["amenity:restaurant"], "", bern, None, 1500.0, 10);
    assert!(
        names(&restaurants) == ["Tibits", "Da Mario", "Sakura"]
            && restaurants.windows(2).all(|w| w[0].score <= w[1].score)
    );
    assert!(restaurants.iter().all(|h| h.tag == "amenity:restaurant"));
    let (ch, hotels) =
        (BBox::from_deg(45.8, 5.9, 47.9, 10.5), ix.search_tags(&["tourism:hotel"], "", bern, None, 1500.0, 10));
    assert_eq!((names(&hotels), hotels[0].tag.as_str()), (vec!["Sakura"], "tourism:hotel"));
    for (tags, q, wb, want) in [
        (&["amenity:restaurant"][..], "", Some(ch), &["Tibits", "Da Mario", "Sakura", "Napoli"][..]),
        (&["amenity:restaurant"], "da", None, &["Da Mario"]),
        (&["amenity:restaurant"], "pizza", Some(ch), &["Da Mario", "Napoli"]),
        (&["amenity:pharmacy", "shop:chemist", "amenity:nothing"], "", None, &["Dr. Noyer"]),
        (&["amenity:restaurant"], "pizz", None, &[]),
        (&["amenity:nothing"], "", None, &[]),
        (&["amenity:parking"], "", None, &["Car park"]),
        (&["amenity:atm"], "ubs", None, &["Cash machine (UBS)"]),
    ] {
        assert_eq!(names(&ix.search_tags(tags, q, bern, wb, 1500.0, 10)), want, "{q}");
    }
    assert_eq!(
        (
            ix.search_tags(&["amenity:restaurant"], "", bern, None, 1500.0, 2).len(),
            ix.search_tags(&["amenity:restaurant"], "", LatLon::NONE, None, 1500.0, 10).is_empty()
        ),
        (2, true)
    );
    let (atm, wc) = (
        ix.search_tags(&["amenity:atm"], "", bern, None, 1500.0, 10),
        ix.search_tags(&["amenity:toilets"], "", bern, None, 1500.0, 10),
    );
    assert_eq!(
        (
            atm.len(),
            atm[0].name.as_str(),
            atm[0].category.as_str(),
            atm[0].icon.as_str(),
            atm[0].tag.as_str(),
            atm[0].detail.as_str()
        ),
        (1, "Cash machine (UBS)", "Cash machine", "bank", "amenity:atm", "Cash machine · Bern")
    );
    assert_eq!(
        (
            atm[0].info.as_ref().map(|i| i.wheelchair.as_str()),
            ix.resolve(&atm[0].id).map(|h| h.name),
            wc[0].name.as_str(),
            wc[0].detail.as_str()
        ),
        (Some("yes"), Some("Cash machine (UBS)".into()), "WC Bahnhof", "Toilets · Bahnhofplatz 1, Bern")
    );
    for q in ["wc", "wc bahnhof", "ubs", "cash machine", "car park", "toilets"] {
        assert!(ix
            .search(q, Some(bern), 10)
            .iter()
            .all(|h| h.category != "Toilets" && h.category != "Cash machine" && h.name != "Car park"));
    }
    assert_eq!(ix.stats().places, 19);
    let (eix, w) = (east(), Some(ll(WINTERTHUR.0, WINTERTHUR.1)));
    let (eschen, steg) = (eix.search("Eschen", w, 5), eix.search("steg", w, 4));
    assert!(
        (eschen[0].name.as_str(), eschen[0].detail.as_str()) == ("Eschen", "Village · 9492")
            && names(&eschen).contains(&"Eschenberg")
    );
    assert_eq!(
        (&names(&steg)[..2], steg[0].kind, steg[1].detail.as_str()),
        (&["Steg", "Steg"][..], HitKind::Station, "Village · 9497 Triesenberg")
    );
    assert!(steg[2].detail != "Hamlet · 3616 Schwarzenegg" && first(&eix, "esch").name == "Eschenz");
    let top = |q: &str| eix.search(q, w, 3).into_iter().next().map(|h| (h.name, h.detail)).unwrap_or_default();
    assert_eq!(
        (top("steg liechtenstein"), top("Steg, Liechtenstein").0.as_str()),
        (("Steg".into(), "Village · 9497 Triesenberg".into()), "Steg")
    );
    let planken = |q: &str| names(&eix.search(q, w, 2)).iter().map(|n| n.to_string()).collect::<Vec<_>>();
    assert!(
        planken("planken liechtenstein") == planken("planken")
            && planken("planken liechtens") == planken("planken")
            && planken("planken").contains(&"Planken".into())
    );
    for (q, want) in [
        ("eschen fürstentum liechtenstein", "Eschen"),
        ("kunstmuseum liechtenstein", "Kunstmuseum Liechtenstein"),
        ("liechtensteinisches landesspital", "Liechtensteinisches Landesspital"),
        ("liechtenstein", "Liechtensteinisches Landesspital"),
    ] {
        assert_eq!(top(q).0, want, "{q}");
    }
    let (steg, garage) = (eix.search("steg schweiz", w, 3), eix.reverse(ll(47.5000, 8.74032)).unwrap());
    assert_eq!(
        (steg[0].name.as_str(), steg[0].kind, &names(&steg)[1..]),
        ("Steg", HitKind::Station, &["Gampel-Steg", "Steg"][..])
    );
    assert!(
        (garage.name.as_str(), garage.detail.as_str()) == ("Erlenring 11", "8400 Winterthur")
            && garage.pos.dist_m(&ll(47.5000, 8.7403)) < 1.0
    );
    assert_eq!(
        (
            names(&eix.search("erlenring 11", None, 5)).iter().filter(|n| **n == "Erlenring 11").count(),
            first(&eix, "erlenring 11").pos
        ),
        (1, ll(47.5000, 8.7400))
    );
}
#[test]
fn special_scenarios() {
    let tt = tt_of(&[]);
    let (mut raw, pc, pc2) = (RawData::default(), ll(46.94816, 7.44848), ll(46.9600, 7.4600));
    raw.add_addr("Kramgasse", "49", "3011", "Bern", ll(46.94818, 7.44850));
    raw.add_poi("3011", "", "Postcode", 40, CLASS_POI, "3011", "Bern", pc, (2 << 60) | 3);
    raw.add_poi("Altstadt", "", "Building", 30, CLASS_POI, "", "", ll(46.94817, 7.44849), (1 << 60) | 7);
    raw.add_poi("Buchhandlung", "", "Books", 30, CLASS_POI, "3011", "Bern", ll(46.94830, 7.44848), 8);
    raw.add_poi_tags("shop:books", 5);
    raw.add_poi("3014", "", "Postcode", 40, CLASS_POI, "3014", "Bern", pc2, (2 << 60) | 7);
    raw.add_poi("Café Lorraine", "", "Café", 30, CLASS_POI, "3014", "Bern", ll(46.96011, 7.4600), 12);
    raw.add_poi_tags("amenity:cafe", 5);
    let ix = build_from_raw(&tt, &raw);
    let (h, c) = (ix.reverse(pc).expect("house"), ix.reverse(pc2).expect("café"));
    assert!(
        ix.has_tags()
            && (h.name.as_str(), h.kind, c.name.as_str()) == ("Kramgasse 49", HitKind::Address, "Café Lorraine")
            && c.score > 8.0
            && c.score < 16.0
    );
    let (mut raw, bern) = (RawData::default(), ll(BERN.0, BERN.1));
    for i in 0..5u64 {
        raw.add_tag_only(
            "",
            "",
            "Cash machine",
            "amenity:atm",
            "",
            "",
            ll(BERN.0 + 0.0004 * i as f64, BERN.1),
            100 + 4 * i,
            &PoiInfo::default(),
        );
    }
    raw.add_tag_only(
        "Bancomat BCBE",
        "",
        "Cash machine",
        "amenity:atm",
        "",
        "",
        ll(BERN.0 + 0.0054, BERN.1),
        200,
        &PoiInfo::default(),
    );
    raw.add_tag_only(
        "Postomat",
        "",
        "Cash machine",
        "amenity:atm",
        "",
        "",
        ll(BERN.0 + 0.0081, BERN.1),
        204,
        &PoiInfo::default(),
    );
    let ix = build_from_raw(&tt, &raw);
    let atm = |limit, named| ix.search_tags_named(&["amenity:atm"], "", bern, None, 1500.0, limit, named);
    let (tiles, ground) = category_tiles(&ix);
    assert_eq!(tiles.search_tags_named(&["amenity:atm"], "", bern, None, 1500., 3, 2), atm(3, 2));
    assert!(ground.take().is_empty());
    assert!(
        atm(3, 0).len() == 3
            && atm(3, 0).iter().all(|h| h.name == "Cash machine")
            && ix.search_tags(&["amenity:atm"], "", bern, None, 1500.0, 3).len() == 3
    );
    assert_eq!(
        (names(&atm(3, 1)), &names(&atm(3, 2))[3..], atm(7, 2).len(), atm(7, 5).len()),
        (
            vec!["Cash machine", "Cash machine", "Cash machine", "Bancomat BCBE"],
            &["Bancomat BCBE", "Postomat"][..],
            7,
            7
        )
    );
    let (tt_b, dir) = (
        tt_of(&[("8507000", "Bern", BERN.0, BERN.1, 10_000, true)]),
        std::env::temp_dir().join(format!("kante-search-pictures-{}", std::process::id())),
    );
    std::fs::create_dir_all(&dir).unwrap();
    let path = dir.join("pictures.tsv");
    std::fs::write(&path, "qid\tp18\tp154\tfetched\nQ1\tZytglogge Bern.jpg\t\t2026-12-01\n").unwrap();
    let build = |p: Option<&std::path::Path>| {
        kante_search::build_with(&tt_b, &[], None, &kante_search::Official::default(), p, &mut |_| {}).unwrap()
    };
    assert!(
        build(Some(&path)).sources().iter().any(|s| s == "pictures")
            && !build(None).sources().iter().any(|s| s == "pictures")
    );
    let _ = std::fs::remove_dir_all(&dir);
    let tt_sg = tt_of(&[
        ("8589001", "St. Gallen St. Fiden, Neudorf", 47.43, 9.40, 300, false),
        ("8589002", "St. Gallen Fiden, Neudorf", 47.44, 9.41, 300, false),
    ]);
    let ix = build_from_raw(&tt_sg, &RawData::default());
    for q in ["neudorf", "neudo", "fiden neudorf"] {
        let h = ix.search(q, None, 5);
        assert!(h.len() == 2 && h[0].score == h[1].score);
    }
    let ix = build_from_raw(
        &tt_of(&[
            ("8014441", "Lörrach Hbf", 47.6142, 7.6627, 1_800, true),
            ("8014445", "Lörrach-Stetten", 47.5994, 7.6514, 900, true),
            ("8014443", "Lörrach Museum/Burghof", 47.6155, 7.6667, 600, true),
            ("8014447", "Lörrach-Haagen/Messe", 47.6378, 7.6829, 700, true),
        ]),
        &RawData::default(),
    );
    let l = ix.search("lörrach", Some(ll(47.5596, 7.5886)), 4);
    assert_eq!(
        (
            names(&l)[0],
            l.len(),
            first(&ix, "lörrach stetten").name.as_str(),
            ix.search("lörrach", Some(ll(47.5994, 7.6514)), 4)[0].name.as_str()
        ),
        ("Lörrach Hbf", 4, "Lörrach-Stetten", "Lörrach Hbf")
    );
}
